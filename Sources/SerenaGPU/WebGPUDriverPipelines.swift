internal import CWebGPU
import SerenaRender

internal enum WebGPUBlendMode: UInt8, Hashable, Sendable {
  case sourceOver = 0
  case additive = 1
  case dualSourceLCD = 2
  case none = 3
  case dstIn = 4
  case dstOut = 5
  case dstOver = 6
  case unitClamp = 7
}

internal struct UberPipelineKey: Hashable, Sendable {
  let variant: ActiveUberVariant
  let blendMode: WebGPUBlendMode
  let pinnedKind: PrimitiveKind?
  let formatRaw: UInt32
  var classicRectShadow: Bool = false
}

/// `@safe` cache of WebGPU bind group layouts, pipeline layouts, shader modules, samplers, and
/// render pipelines for all Serena shader variants and post-processing passes.
@safe
internal final class WebGPUPipelineCache {
  let context: WebGPUContext
  let linearSampler: SamplerHandle

  // Bind group layouts
  let uberClassicBGL: BindGroupLayoutHandle
  let uberWindfoilBGL: BindGroupLayoutHandle
  let backdropBlurBGL: BindGroupLayoutHandle
  let backdropCompositeGroup1BGL: BindGroupLayoutHandle
  let layerBlurBGL: BindGroupLayoutHandle
  let presentBlitBGL: BindGroupLayoutHandle
  let clearColorBGL: BindGroupLayoutHandle
  let effectBGL: BindGroupLayoutHandle

  // Pipeline layouts
  let uberClassicLayout: PipelineLayoutHandle
  let uberWindfoilLayout: PipelineLayoutHandle
  let backdropBlurLayout: PipelineLayoutHandle
  let backdropCompositeLayout: PipelineLayoutHandle
  let layerBlurLayout: PipelineLayoutHandle
  let presentBlitLayout: PipelineLayoutHandle
  let clearColorLayout: PipelineLayoutHandle
  let effectLayout: PipelineLayoutHandle

  // Cached modules and pipelines
  private(set) var shaderModules: [String: ShaderModuleHandle] = [:]
  private(set) var uberPipelines: [UberPipelineKey: RenderPipelineHandle] = [:]
  private var backdropDownPipeline: RenderPipelineHandle?
  private var backdropUpPipeline: RenderPipelineHandle?
  private var backdropCompositePipeline: RenderPipelineHandle?
  private var layerBlurPipelines: [UInt32: RenderPipelineHandle] = [:]
  private var presentBlitPipelines: [UInt32: RenderPipelineHandle] = [:]
  private var clearColorPipeline: RenderPipelineHandle?
  private var effectPipeline: RenderPipelineHandle?
  private var customEffectPipelines: [UInt64: RenderPipelineHandle] = [:]

  init(context: WebGPUContext) throws(SerenaGPUError) {
    var sampler: SamplerHandle?
    var bgls: [BindGroupLayoutHandle] = []
    var pls: [PipelineLayoutHandle] = []
    var committed = false
    defer {
      if !committed {
        Self.releaseHandles(context: context, sampler: sampler, bgls: bgls, pls: pls)
      }
    }

    let createdSampler = try Self.createLinearSampler(context: context)
    sampler = createdSampler

    func trackBGL(_ h: BindGroupLayoutHandle) -> BindGroupLayoutHandle {
      bgls.append(h)
      return h
    }
    func trackPL(_ h: PipelineLayoutHandle) -> PipelineLayoutHandle {
      pls.append(h)
      return h
    }

    let classicBGL = trackBGL(try Self.createUberBGL(context: context, includeOutlines: false))
    let windfoilBGL = trackBGL(try Self.createUberBGL(context: context, includeOutlines: true))
    let blurBGL = trackBGL(try Self.createBackdropBlurBGL(context: context))
    let compBGL = trackBGL(try Self.createBackdropCompositeBGL(context: context))
    let layerBGL = trackBGL(try Self.createLayerBlurBGL(context: context))
    let presentBGL = trackBGL(try Self.createPresentBlitBGL(context: context))
    let clearBGL = trackBGL(try Self.createClearColorBGL(context: context))
    let effBGL = trackBGL(try Self.createEffectBGL(context: context))

    let classicPL = trackPL(
      try Self.createPipelineLayout(
        context: context, label: "serena.pl.uber.classic", layouts: [classicBGL]))
    let windfoilPL = trackPL(
      try Self.createPipelineLayout(
        context: context, label: "serena.pl.uber.windfoil", layouts: [windfoilBGL]))
    let blurPL = trackPL(
      try Self.createPipelineLayout(
        context: context, label: "serena.pl.backdrop.blur", layouts: [blurBGL]))
    let compPL = trackPL(
      try Self.createPipelineLayout(
        context: context, label: "serena.pl.backdrop.composite", layouts: [classicBGL, compBGL]))
    let layerPL = trackPL(
      try Self.createPipelineLayout(
        context: context, label: "serena.pl.layer.blur", layouts: [layerBGL]))
    let presentPL = trackPL(
      try Self.createPipelineLayout(
        context: context, label: "serena.pl.present.blit", layouts: [presentBGL]))
    let clearPL = trackPL(
      try Self.createPipelineLayout(
        context: context, label: "serena.pl.clear.color", layouts: [clearBGL]))
    let effPL = trackPL(
      try Self.createPipelineLayout(
        context: context, label: "serena.pl.effect", layouts: [effBGL]))

    self.context = context
    self.linearSampler = createdSampler
    self.uberClassicBGL = classicBGL
    self.uberWindfoilBGL = windfoilBGL
    self.backdropBlurBGL = blurBGL
    self.backdropCompositeGroup1BGL = compBGL
    self.layerBlurBGL = layerBGL
    self.presentBlitBGL = presentBGL
    self.clearColorBGL = clearBGL
    self.effectBGL = effBGL
    self.uberClassicLayout = classicPL
    self.uberWindfoilLayout = windfoilPL
    self.backdropBlurLayout = blurPL
    self.backdropCompositeLayout = compPL
    self.layerBlurLayout = layerPL
    self.presentBlitLayout = presentPL
    self.clearColorLayout = clearPL
    self.effectLayout = effPL
    committed = true
  }

  private static func releaseHandles(
    context: WebGPUContext,
    sampler: SamplerHandle?,
    bgls: [BindGroupLayoutHandle],
    pls: [PipelineLayoutHandle]
  ) {
    let procs = context.procs
    withExtendedLifetime(context) {
      for pl in pls.reversed() { unsafe procs.pipelineLayoutRelease(pl.opaque) }
      for bgl in bgls.reversed() { unsafe procs.bindGroupLayoutRelease(bgl.opaque) }
      if let s = sampler { unsafe procs.samplerRelease(s.opaque) }
    }
  }

  deinit {
    let procs = context.procs
    withExtendedLifetime(context) {
      for pipeline in uberPipelines.values {
        unsafe procs.renderPipelineRelease(pipeline.opaque)
      }
      if let p = backdropDownPipeline { unsafe procs.renderPipelineRelease(p.opaque) }
      if let p = backdropUpPipeline { unsafe procs.renderPipelineRelease(p.opaque) }
      if let p = backdropCompositePipeline { unsafe procs.renderPipelineRelease(p.opaque) }
      for pipeline in layerBlurPipelines.values {
        unsafe procs.renderPipelineRelease(pipeline.opaque)
      }
      for pipeline in presentBlitPipelines.values {
        unsafe procs.renderPipelineRelease(pipeline.opaque)
      }
      if let p = clearColorPipeline { unsafe procs.renderPipelineRelease(p.opaque) }
      if let p = effectPipeline { unsafe procs.renderPipelineRelease(p.opaque) }
      for pipeline in customEffectPipelines.values {
        unsafe procs.renderPipelineRelease(pipeline.opaque)
      }
      for mod in shaderModules.values {
        unsafe procs.shaderModuleRelease(mod.opaque)
      }
      unsafe procs.pipelineLayoutRelease(effectLayout.opaque)
      unsafe procs.pipelineLayoutRelease(clearColorLayout.opaque)
      unsafe procs.pipelineLayoutRelease(presentBlitLayout.opaque)
      unsafe procs.pipelineLayoutRelease(layerBlurLayout.opaque)
      unsafe procs.pipelineLayoutRelease(backdropCompositeLayout.opaque)
      unsafe procs.pipelineLayoutRelease(backdropBlurLayout.opaque)
      unsafe procs.pipelineLayoutRelease(uberWindfoilLayout.opaque)
      unsafe procs.pipelineLayoutRelease(uberClassicLayout.opaque)
      unsafe procs.bindGroupLayoutRelease(effectBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(clearColorBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(presentBlitBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(layerBlurBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(backdropCompositeGroup1BGL.opaque)
      unsafe procs.bindGroupLayoutRelease(backdropBlurBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(uberWindfoilBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(uberClassicBGL.opaque)
      unsafe procs.samplerRelease(linearSampler.opaque)
    }
  }
}

extension WebGPUPipelineCache {
  /// Compiles every WGSL shader variant through real Naga inside validation error scopes.
  func validateAllWGSLShaders() throws(SerenaGPUError) -> [String] {
    var shaders: [(String, String)] = [
      ("classic", ShaderComposer.classicWGSL()),
      ("windfoil", ShaderComposer.windfoilWGSL()),
      ("backdropBlur", ShadersWGSL.backdropBlurWGSL),
      ("backdropComposite", ShaderComposer.backdropCompositeWGSL()),
      ("layerBlur", ShadersWGSL.layerBlurWGSL),
      ("blit", ShadersWGSL.blitWGSL),
      ("presentBlit", ShadersWGSL.presentBlitWGSL),
      ("clear", ShadersWGSL.clearWGSL),
      ("clearColor", ShadersWGSL.clearColorWGSL),
      ("effect", ShaderComposer.effectWGSL()),
    ]
    for kind in ShaderComposer.pinnedKinds {
      if let pinned = ShaderComposer.pinnedKindWGSL(for: kind) {
        shaders.append(("pinned.\(kind)", pinned))
      }
    }
    if context.supportsDualSourceBlending {
      shaders.append(("lcdDualSource", ShaderComposer.lcdDualSourceWGSL()))
    }
    if context.isD3D12Backend {
      shaders.append(("classicRectShadow", ShaderComposer.classicRectShadowWGSL()))
    }
    var validated: [String] = []
    validated.reserveCapacity(shaders.count)
    for (name, code) in shaders {
      _ = try shaderModule(key: name, wgsl: code)
      validated.append(name)
    }
    return validated
  }

  func compileVariantShader(_ variant: ActiveUberVariant) throws(SerenaGPUError) {
    switch variant {
    case .classic:
      _ = try shaderModule(key: "classic", wgsl: ShaderComposer.classicWGSL())
    case .windfoil:
      _ = try shaderModule(key: "windfoil", wgsl: ShaderComposer.windfoilWGSL())
    case .lcdDualSource:
      guard context.supportsDualSourceBlending else {
        throw .shaderCompilationFailed(
          shader: "lcdDualSource", message: "Dual-source blending unsupported on adapter")
      }
      _ = try shaderModule(key: "lcdDualSource", wgsl: ShaderComposer.lcdDualSourceWGSL())
    }
  }

  static func isClassicRectShadowRun(_ instances: Span<GPUInstance>) -> Bool {
    guard !instances.isEmpty else { return false }
    for idx in 0..<instances.count {
      let inst = instances[idx]
      let kind = inst.params.y
      if (kind != PrimitiveKind.rect.shaderValue && kind != PrimitiveKind.shadow.shaderValue)
        || inst.fade != .zero
      {
        return false
      }
    }
    return true
  }

  func uberPipeline(
    variant: ActiveUberVariant,
    blendMode: WebGPUBlendMode,
    pinnedKind: PrimitiveKind?,
    targetFormat: WGPUTextureFormat = WGPUTextureFormat_RGBA16Float,
    classicRectShadowRun: Span<GPUInstance> = Span()
  ) throws(SerenaGPUError) -> RenderPipelineHandle {
    let effectiveVariant: ActiveUberVariant =
      (variant == .lcdDualSource && blendMode != .dualSourceLCD) ? .windfoil : variant
    let effectivePinned =
      (effectiveVariant == .windfoil && blendMode == .sourceOver) ? pinnedKind : nil
    let baseKey = UberPipelineKey(
      variant: effectiveVariant,
      blendMode: blendMode,
      pinnedKind: effectivePinned,
      formatRaw: UInt32(truncatingIfNeeded: targetFormat.rawValue)
    )
    // Full cached pipeline takes precedence; avoids compact builds after general or fallback.
    if let existing = uberPipelines[baseKey] {
      return existing
    }
    var key = baseKey
    if effectiveVariant == .classic,
      blendMode == .sourceOver,
      Self.isClassicRectShadowRun(classicRectShadowRun)
    {
      key.classicRectShadow = true
      if let existing = uberPipelines[key] {
        return existing
      }
    }
    let pipeline: RenderPipelineHandle
    if key.classicRectShadow {
      do {
        pipeline = try buildUberPipeline(key: key, targetFormat: targetFormat)
      } catch {
        key = baseKey
        pipeline = try buildUberPipeline(key: key, targetFormat: targetFormat)
      }
    } else {
      pipeline = try buildUberPipeline(key: key, targetFormat: targetFormat)
    }
    uberPipelines[key] = pipeline
    return pipeline
  }

  private func buildUberPipeline(
    key: UberPipelineKey,
    targetFormat: WGPUTextureFormat
  ) throws(SerenaGPUError) -> RenderPipelineHandle {
    let module = try uberShaderModule(
      variant: key.variant, pinnedKind: key.pinnedKind, classicRectShadow: key.classicRectShadow)
    let layout = key.variant == .classic ? uberClassicLayout : uberWindfoilLayout
    let tag = key.classicRectShadow ? "classicRectShadow" : "\(key.variant)"
    return try unsafe buildInstancedPipeline(
      label: "serena.pipe.uber.\(tag).\(key.blendMode)",
      layout: layout,
      module: module,
      vertexEntry: "vs",
      fragmentEntry: key.blendMode == .unitClamp ? "fs_unit_clamp" : "fs",
      attributes: unsafe Self.uberInstanceAttributes(),
      targetFormat: targetFormat,
      blendMode: key.blendMode
    )
  }

  func backdropDown() throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = backdropDownPipeline { return existing }
    let mod = try shaderModule(key: "backdropBlur", wgsl: ShadersWGSL.backdropBlurWGSL)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.backdrop.down",
      layout: backdropBlurLayout,
      module: mod,
      fragmentEntry: "fs_down",
      constants: [],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .none
    )
    backdropDownPipeline = pipe
    return pipe
  }

  func backdropUp() throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = backdropUpPipeline { return existing }
    let mod = try shaderModule(key: "backdropBlur", wgsl: ShadersWGSL.backdropBlurWGSL)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.backdrop.up",
      layout: backdropBlurLayout,
      module: mod,
      fragmentEntry: "fs_up",
      constants: [],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .none
    )
    backdropUpPipeline = pipe
    return pipe
  }

  func backdropComposite() throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = backdropCompositePipeline { return existing }
    let mod = try shaderModule(
      key: "backdropComposite", wgsl: ShaderComposer.backdropCompositeWGSL())
    let pipe = try unsafe buildInstancedPipeline(
      label: "serena.pipe.backdrop.composite",
      layout: backdropCompositeLayout,
      module: mod,
      vertexEntry: "vs",
      fragmentEntry: "fs",
      attributes: unsafe Self.backdropInstanceAttributes(),
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .sourceOver
    )
    backdropCompositePipeline = pipe
    return pipe
  }

  func layerBlur(mode: UInt32 = 0) throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = layerBlurPipelines[mode] { return existing }
    let mod = try shaderModule(key: "layerBlur", wgsl: ShadersWGSL.layerBlurWGSL)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.layerBlur.\(mode)",
      layout: layerBlurLayout,
      module: mod,
      fragmentEntry: "fs",
      constants: [("MODE", Double(mode))],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: mode == 3 ? .dstOver : .none
    )
    layerBlurPipelines[mode] = pipe
    return pipe
  }

  func presentBlit(format: WGPUTextureFormat) throws(SerenaGPUError) -> RenderPipelineHandle {
    let formatKey = UInt32(truncatingIfNeeded: format.rawValue)
    if let existing = presentBlitPipelines[formatKey] { return existing }
    let mod = try shaderModule(key: "presentBlit", wgsl: ShadersWGSL.presentBlitWGSL)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.present.blit.\(formatKey)",
      layout: presentBlitLayout,
      module: mod,
      fragmentEntry: "fs",
      constants: [],
      targetFormat: format,
      blendMode: .none
    )
    presentBlitPipelines[formatKey] = pipe
    return pipe
  }

  func clearColor() throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = clearColorPipeline { return existing }
    let mod = try shaderModule(key: "clearColor", wgsl: ShadersWGSL.clearColorWGSL)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.clear.color",
      layout: clearColorLayout,
      module: mod,
      fragmentEntry: "fs",
      constants: [],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .none
    )
    clearColorPipeline = pipe
    return pipe
  }

  func effect() throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = effectPipeline { return existing }
    let mod = try shaderModule(key: "effect", wgsl: ShaderComposer.effectWGSL())
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.effect",
      layout: effectLayout,
      module: mod,
      fragmentEntry: "fs",
      constants: [],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .sourceOver
    )
    effectPipeline = pipe
    return pipe
  }

  func customEffect(
    key: UInt64,
    wgslBody: String
  ) throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = customEffectPipelines[key] { return existing }
    let wgsl = ShadersWGSL.customEffectWGSL(body: wgslBody)
    let mod = try shaderModule(key: "customEffect.\(key)", wgsl: wgsl)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.customEffect.\(key)",
      layout: effectLayout,
      module: mod,
      fragmentEntry: "fs",
      constants: [],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .sourceOver
    )
    customEffectPipelines[key] = pipe
    return pipe
  }

  func shaderModule(key: String, wgsl: String) throws(SerenaGPUError) -> ShaderModuleHandle {
    if let cached = shaderModules[key] { return cached }
    let created = try context.createShaderModule(label: "serena.shader.\(key)", wgsl: wgsl)
    shaderModules[key] = created
    return created
  }

  private func uberShaderModule(
    variant: ActiveUberVariant,
    pinnedKind: PrimitiveKind?,
    classicRectShadow: Bool
  ) throws(SerenaGPUError) -> ShaderModuleHandle {
    if classicRectShadow {
      return try shaderModule(
        key: "classicRectShadow", wgsl: ShaderComposer.classicRectShadowWGSL())
    }
    if variant == .windfoil, let kind = pinnedKind,
      let code = ShaderComposer.pinnedKindWGSL(for: kind)
    {
      return try shaderModule(key: "pinned.\(kind)", wgsl: code)
    }
    switch variant {
    case .classic:
      return try shaderModule(key: "classic", wgsl: ShaderComposer.classicWGSL())
    case .windfoil:
      return try shaderModule(key: "windfoil", wgsl: ShaderComposer.windfoilWGSL())
    case .lcdDualSource:
      return try shaderModule(key: "lcdDualSource", wgsl: ShaderComposer.lcdDualSourceWGSL())
    }
  }
}
