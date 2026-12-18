internal import CWebGPU
import SerenaRender

extension WebGPURenderer {
  func renderAllIsolatedLayers(
    encoder: CommandEncoderHandle,
    frame: FrameRenderContext,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    try frame.layers.renderIsolated(isRendered: isLayerTargetRendered) {
      scope, targetID, target, rect, childRange throws(SerenaGPUError) in
      try renderLayer(
        encoder: encoder, scope: scope, targetID: targetID, target: target, rect: rect,
        childRange: childRange, parentBackdrop: nil, frame: frame,
        ephemeralTextures: &ephemeralTextures,
        ephemeralBindGroups: &ephemeralBindGroups)
    }
  }

  private func renderLayer(
    encoder: CommandEncoderHandle, scope: PlannedLayerScope, targetID: UInt64,
    target: OwnedGPUTexture,
    rect: SIMD4<Float>, childRange: Range<Int>,
    parentBackdrop: GPUBackdropSource<OwnedGPUTexture>?, frame: FrameRenderContext,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let targetW = clampedInt(rect.z, min: 1, max: target.width)
    let targetH = clampedInt(rect.w, min: 1, max: target.height)
    activeLayerPassCount &+= 1
    try encodeTargetRange(
      encoder: encoder,
      target: target,
      targetOrigin: SIMD2(rect.x, rect.y),
      targetSize: SIMD2(Float(targetW), Float(targetH)),
      range: childRange, parentBackdrop: parentBackdrop,
      scissor: PixelRect(x0: 0, y0: 0, x1: targetW, y1: targetH),
      clearTarget: true,
      clearColor: .zero,
      isMainTarget: false,
      frame: frame,
      ephemeralTextures: &ephemeralTextures,
      ephemeralBindGroups: &ephemeralBindGroups
    )
    let sigma = scope.effectiveBlurSigma
    if sigma > 0.05 {
      try encodeLayerGaussianBlur(
        encoder: encoder,
        target: target,
        width: targetW,
        height: targetH,
        sigma: sigma,
        ephemeralTextures: &ephemeralTextures,
        ephemeralBindGroups: &ephemeralBindGroups
      )
    }
    if let shadow = frame.instances[scope.beginIndex].alphaShadow {
      try encodeLayerShadow(
        encoder: encoder, target: target, width: targetW, height: targetH, shadow: shadow,
        ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups)
    }
    markLayerTargetRendered(targetID, size: SIMD2(targetW, targetH))
  }
}

extension WebGPURenderer {
  func encodeTargetRange(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    range: Range<Int>,
    parentBackdrop: GPUBackdropSource<OwnedGPUTexture>? = nil,
    scissor: PixelRect,
    clearTarget: Bool,
    clearColor: SIMD4<Float>,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let projValue =
      isMainTarget
      ? SIMD4<Float>.zero
      : SIMD4<Float>(targetOrigin.x, targetOrigin.y, targetSize.x, targetSize.y)
    let projSlice = try uniformArena.write(projValue)
    try frame.layers.encodeTarget(
      range: range, clear: clearTarget, instances: frame.instances,
      effects: frame.effects
    ) { step throws(SerenaGPUError) in
      switch step {
      case .layer(let scope, let id, let texture, let rect, let children):
        try renderLayer(
          encoder: encoder, scope: scope, targetID: id, target: texture, rect: rect,
          childRange: children,
          parentBackdrop: GPUBackdropSource(
            texture: target, origin: targetOrigin, size: targetSize),
          frame: frame, ephemeralTextures: &ephemeralTextures,
          ephemeralBindGroups: &ephemeralBindGroups)
      case .draw(let subRange, let clear):
        try runTargetSubPass(
          encoder: encoder, target: target, targetSize: targetSize, scissor: scissor,
          subRange: subRange, clear: clear, clearColor: clearColor,
          projValue: projValue, projSlice: projSlice,
          isMainTarget: isMainTarget, frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      case .blur(let cursor):
        try encodeBackdropBlurAndComposite(
          encoder: encoder, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
          scissor: scissor, backdropIndex: cursor, projectionSlice: projSlice, frame: frame,
          ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
        )
      case .effect(let cursor, let payload):
        try encodeEffectWithBackdrop(
          encoder: encoder, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
          parentBackdrop: cursor == range.lowerBound ? parentBackdrop : nil,
          scissor: scissor, effectIndex: cursor, payload: payload, projection: projValue,
          frame: frame, ephemeralTextures: &ephemeralTextures,
          ephemeralBindGroups: &ephemeralBindGroups
        )
      }
    }
  }

  func runTargetSubPass(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    targetSize: SIMD2<Float>,
    scissor: PixelRect,
    subRange: Range<Int>,
    clear: Bool,
    clearColor: SIMD4<Float>,
    projValue: SIMD4<Float>,
    projSlice: UniformSlice,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let loadOp = clear ? WGPULoadOp_Clear : WGPULoadOp_Load
    guard
      let pass = beginRenderPass(
        encoder: encoder, view: target.view, loadOp: loadOp, clearColor: clearColor)
    else {
      throw .deviceError("Failed to begin target render pass")
    }
    defer { endAndReleasePass(pass) }
    setPassViewport(
      pass: pass,
      width: clampedInt(targetSize.x, min: 1, max: target.width),
      height: clampedInt(targetSize.y, min: 1, max: target.height)
    )
    setPassScissor(
      pass: pass, rect: scissor, targetWidth: target.width, targetHeight: target.height)
    if !subRange.isEmpty {
      try drawRangeInsideActivePass(
        pass: pass, range: subRange, projection: projValue, projectionSlice: projSlice,
        isMainTarget: isMainTarget, frame: frame,
        ephemeralBindGroups: &ephemeralBindGroups
      )
    }
  }

  func drawRangeInsideActivePass(
    pass: RenderPassEncoderHandle,
    range: Range<Int>,
    projection: SIMD4<Float> = .zero,
    projectionSlice: UniformSlice,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    try frame.layers.encodeActivePass(
      range: range, instances: frame.instances, effects: frame.effects
    ) { draw throws(SerenaGPUError) in
      switch draw {
      case .external(let index, let id):
        guard let texture = resources.external[id]?.texture else { return }
        try drawPrimitiveRun(
          pass: pass, range: index..<(index + 1), glyphPage: 0, imagePage: 0,
          projectionSlice: projectionSlice, isMainTarget: isMainTarget,
          frame: frame, ephemeralBindGroups: &ephemeralBindGroups, external: texture)
      case .primitives(let range, let glyphPage, let imagePage):
        try drawPrimitiveRun(
          pass: pass, range: range, glyphPage: glyphPage, imagePage: imagePage,
          projectionSlice: projectionSlice, isMainTarget: isMainTarget,
          frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      case .composite(let index, let texture, let mode):
        try drawLayerComposite(
          pass: pass, compositeInstanceIndex: index, layerTexture: texture,
          projectionSlice: projectionSlice, mode: mode,
          frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      case .effect(let index, let slot):
        try drawEffectInActivePass(
          pass: pass, effectIndex: index, payload: frame.effects[slot],
          backdropView: resources.dummyImageTexture.view,
          blurredView: resources.dummyImageTexture.view,
          backdropPlace: SIMD4(0.0, 0.0, 1.0, 1.0),
          projection: projection, frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      }
    }
  }

  private func drawPrimitiveRun(
    pass: RenderPassEncoderHandle,
    range: Range<Int>,
    glyphPage: Int,
    imagePage: Int,
    projectionSlice: UniformSlice,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup],
    external: OwnedGPUTexture? = nil
  ) throws(SerenaGPUError) {
    guard !range.isEmpty && !frame.instances.isEmpty else { return }
    let blendMode: WebGPUBlendMode
    if frame.variant == .lcdDualSource && isMainTarget {
      blendMode = .dualSourceLCD
    } else {
      blendMode = .sourceOver
    }
    let effectiveVariant: ActiveUberVariant =
      (frame.variant == .lcdDualSource && blendMode != .dualSourceLCD) ? .windfoil : frame.variant
    let bg = try pipelines.makeUberBindGroup(
      outlineView: effectiveVariant == .classic ? nil : resources.activeOutlineView,
      globalsSlice: frame.globalsSlice,
      glyphView: resources.glyphView(at: glyphPage),
      imageView: external?.view ?? resources.imageView(at: imagePage),
      projectionSlice: projectionSlice
    )
    ephemeralBindGroups.append(bg)
    let instBufSize = UInt64(frame.instanceBuffer.size)
    withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.renderPassEncoderSetBindGroup(
        pass.opaque, 0, bg.bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderSetVertexBuffer(
        pass.opaque, 0, frame.instanceBuffer.buffer.opaque, 0, instBufSize)
    }
    let useCompact = useClassicRectShadowFastPath && isMainTarget && effectiveVariant == .classic
    try PinnedSpanPlanner.forEachDraw(
      instances: frame.instances.span, range: range,
      pinnedAvailable: frame.pinnedEnabled && effectiveVariant == .windfoil,
      isMainFrameTarget: isMainTarget, isLCDDualSource: blendMode == .dualSourceLCD
    ) { draw, pinnedKind throws(SerenaGPUError) in
      let pipe = try pipelines.uberPipeline(
        variant: effectiveVariant, blendMode: blendMode, pinnedKind: pinnedKind,
        classicRectShadowRun: useCompact ? frame.instances.span.extracting(draw) : Span()
      )
      issueInstancedDraw(pass: pass, pipeline: pipe, range: draw)
    }
  }

  private func drawLayerComposite(
    pass: RenderPassEncoderHandle,
    compositeInstanceIndex: Int,
    layerTexture: OwnedGPUTexture,
    projectionSlice: UniformSlice,
    mode: LayerBlendMode,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let effectiveVariant: ActiveUberVariant =
      frame.variant == .lcdDualSource ? .windfoil : frame.variant
    let bg = try pipelines.makeUberBindGroup(
      outlineView: effectiveVariant == .classic ? nil : resources.activeOutlineView,
      globalsSlice: frame.globalsSlice,
      glyphView: resources.dummyGlyphTexture.view,
      imageView: layerTexture.view,
      projectionSlice: projectionSlice
    )
    ephemeralBindGroups.append(bg)
    let blendMode: WebGPUBlendMode =
      switch mode {
      case .normal: .sourceOver
      case .plusLighter: .additive
      case .destinationIn: .dstIn
      case .destinationOut: .dstOut
      }
    let pipe = try pipelines.uberPipeline(
      variant: effectiveVariant, blendMode: blendMode, pinnedKind: nil)
    let instBufSize = UInt64(frame.instanceBuffer.size)
    withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.renderPassEncoderSetBindGroup(
        pass.opaque, 0, bg.bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderSetVertexBuffer(
        pass.opaque, 0, frame.instanceBuffer.buffer.opaque, 0, instBufSize)
    }
    issueInstancedDraw(
      pass: pass, pipeline: pipe, range: compositeInstanceIndex..<(compositeInstanceIndex + 1))
    // Float attachments keep overrange sums. Saturate this quad in the same pass
    // before the next blend or the enclosing group's opacity can observe them.
    if mode == .plusLighter {
      let clamp = try pipelines.uberPipeline(
        variant: effectiveVariant, blendMode: .unitClamp, pinnedKind: nil)
      issueInstancedDraw(
        pass: pass, pipeline: clamp, range: compositeInstanceIndex..<(compositeInstanceIndex + 1))
    }
  }

  private func issueInstancedDraw(
    pass: RenderPassEncoderHandle,
    pipeline: RenderPipelineHandle,
    range: Range<Int>
  ) {
    guard !range.isEmpty else { return }
    withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.renderPassEncoderSetPipeline(pass.opaque, pipeline.opaque)
      unsafe context.procs.renderPassEncoderDraw(
        pass.opaque, 4, UInt32(range.count), 0, UInt32(range.lowerBound))
    }
    activeDrawCallCount &+= 1
  }
}
