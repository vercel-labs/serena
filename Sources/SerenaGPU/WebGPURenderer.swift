internal import CWebGPU
import SerenaRender

internal struct FrameRenderContext {
  let globals: GlobalsUniform
  let globalsSlice: UniformSlice
  let instances: [GPUInstance]
  let effects: EffectFrame
  let effectSlice: UniformSlice?
  let instanceBuffer: OwnedGPUBuffer
  let variant: ActiveUberVariant
  let pinnedEnabled: Bool
  let clearColor: SIMD4<Float>
  let layers: GPUPreparedLayers<OwnedGPUTexture>
}

/// `@safe` real WebGPU frame execution engine supporting offscreen readback and live swapchain
/// presentation with `RGBA16Float` linear targets, isolated layers, and dual-filter blurs.
@safe
internal final class WebGPURenderer {
  let context: WebGPUContext
  let pipelines: WebGPUPipelineCache
  let resources: WebGPUResourcePool
  let uniformArena: FrameUniformArena
  var validateSwapchainFrames = false
  var useClassicRectShadowFastPath: Bool
  var effectRegistry: EffectRegistry?
  var failedCustomEffectKeys: Set<UInt64> = []
  var failedCustomEffectCount: Int { failedCustomEffectKeys.count }
  var lastSubmitTimings: GPUSubmitTimings = .zero
  var activeDrawCallCount = 0
  var activeLayerPassCount = 0
  var activeCommandBufferCount = 0
  var submissions: [GPUFrameResources<OwnedGPUTexture, OwnedGPUBuffer>] = []
  private var renderedLayerSizes: [UInt64: SIMD2<Int>] = [:]
  private var mainSurface = SurfaceLifecycleMachine.State.unconfigured
  private var hasValidOffscreenTarget: Bool = false

  init(context: WebGPUContext) throws(SerenaGPUError) {
    self.context = context
    self.useClassicRectShadowFastPath = context.isD3D12Backend
    self.pipelines = try WebGPUPipelineCache(context: context)
    self.resources = try WebGPUResourcePool(context: context)
    self.uniformArena = try FrameUniformArena(context: context, owner: resources.owner)
  }

  deinit { collectSubmissions(wait: true) }

  func validateAllWGSLShaders() throws(SerenaGPUError) -> [String] {
    try pipelines.validateAllWGSLShaders()
  }

  func compileVariant(_ variant: ActiveUberVariant) throws(SerenaGPUError) {
    try pipelines.compileVariantShader(variant)
  }

  func invalidateRetainedState() {
    resources.instanceUpload.invalidate()
    mainSurface.send(.invalidate)
    // Damage invalidates the linear render target, not an already resolved RGBA8 readback.
    renderedLayerSizes.removeAll(keepingCapacity: true)
  }

  static func sanitizeColor(_ color: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(
      color.x.isFinite ? color.x : 0.0,
      color.y.isFinite ? color.y : 0.0,
      color.z.isFinite ? color.z : 0.0,
      color.w.isFinite ? color.w : 0.0
    )
  }

  func isLayerTargetRendered(_ targetID: UInt64, size: SIMD2<Int>) -> Bool {
    renderedLayerSizes[targetID] == size
  }

  func markLayerTargetRendered(_ targetID: UInt64, size: SIMD2<Int>) {
    renderedLayerSizes[targetID] = size
  }

  /// Renders one frame on the GPU and reads back `RGBA8Framebuffer` via 256B-aligned staging.
  func renderOffscreen(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effects: EffectFrame = []
  ) throws(SerenaGPUError) -> RGBA8Framebuffer {
    try executeOffscreen(
      width: width, height: height, clearColor: clearColor, globals: globals, instances: instances,
      layerPlan: layerPlan, retainedLayerIDs: retainedLayerIDs, keptDraw: keptDraw,
      variant: variant, pinnedEnabled: pinnedEnabled, effects: effects, readback: true
    ) ?? RGBA8Framebuffer(width: max(width, 0), height: max(height, 0))
  }

  /// Renders one frame on the GPU into the offscreen target and waits for GPU completion,
  /// skipping CPU RGBA8 readback.
  func renderOffscreenGPUOnly(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effects: EffectFrame = []
  ) throws(SerenaGPUError) {
    _ = try executeOffscreen(
      width: width, height: height, clearColor: clearColor, globals: globals, instances: instances,
      layerPlan: layerPlan, retainedLayerIDs: retainedLayerIDs, keptDraw: keptDraw,
      variant: variant, pinnedEnabled: pinnedEnabled, effects: effects,
      readback: false
    )
  }

  /// Lazily copies and reads back the most recently rendered offscreen target, if resident.
  func readbackLastOffscreenTarget() throws(SerenaGPUError) -> RGBA8Framebuffer? {
    guard hasValidOffscreenTarget, let readbackTex = resources.readbackTarget else {
      return nil
    }
    let width = readbackTex.width
    let height = readbackTex.height
    let (_, readbackBuf, paddedRow) = try resources.ensureReadbackResources(
      width: width, height: height)
    guard let encoder = createCommandEncoder(label: "serena.cmd.lazyReadback") else {
      throw .deviceError("wgpuDeviceCreateCommandEncoder returned null")
    }
    defer {
      withExtendedLifetime(context) {
        unsafe context.procs.commandEncoderRelease(encoder.opaque)
      }
    }
    encodeCopyTextureToBuffer(
      encoder: encoder, texture: readbackTex.texture, buffer: readbackBuf.buffer,
      width: width, height: height, bytesPerRow: paddedRow
    )
    try submitEncoder(encoder)
    return try readbackFramebuffer(width: width, height: height)
  }

  private func executeOffscreen(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effects: EffectFrame,
    readback: Bool
  ) throws(SerenaGPUError) -> RGBA8Framebuffer? {
    lastSubmitTimings = .zero
    hasValidOffscreenTarget = false
    guard width > 0 && height > 0 else {
      return nil
    }

    collectSubmissions(wait: true)
    let frameStart = GPUClock.now()
    resetFrameCounters()
    var ephemeralTextures: [OwnedGPUTexture] = []
    var ephemeralBindGroups: [OwnedBindGroup] = []
    defer {
      ephemeralBindGroups.removeAll()
      ephemeralTextures.removeAll()
    }

    _ = context.errorSink.drain()
    context.pushValidationScope()
    var scopePopped = false
    defer {
      if !scopePopped { _ = context.popValidationScope() }
    }

    let stageTimings = try encodeMainLinearTarget(
      width: width, height: height, clearColor: Self.sanitizeColor(clearColor), globals: globals,
      instances: instances, layerPlan: layerPlan, retainedLayerIDs: retainedLayerIDs,
      keptDraw: keptDraw, variant: variant, pinnedEnabled: pinnedEnabled,
      effects: effects,
      ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
    ) { encoder, bindGroups throws(SerenaGPUError) in
      try encodeOffscreenReadbackPass(
        encoder: encoder, width: width, height: height, encodeSRGB: globals.flags.x <= 0.5,
        copyToReadbackBuffer: readback, ephemeralBindGroups: &bindGroups
      )
    }

    let validateStart = GPUClock.now()
    context.poll(wait: true)
    scopePopped = true
    try checkValidationAndUncaptured(label: "WebGPU render validation error")
    hasValidOffscreenTarget = true

    let readbackStart = GPUClock.now()
    let framebuffer = readback ? try readbackFramebuffer(width: width, height: height) : nil
    let frameEnd = GPUClock.now()

    let validationMs = GPUClock.elapsedMs(since: validateStart, to: readbackStart)
    let readbackMs = readback ? GPUClock.elapsedMs(since: readbackStart, to: frameEnd) : 0.0
    lastSubmitTimings = GPUSubmitTimings(
      uploadMs: stageTimings.uploadMs,
      encodeMs: stageTimings.encodeMs,
      submitMs: stageTimings.submitMs + validationMs,
      readbackMs: readbackMs,
      totalGpuMs: GPUClock.elapsedMs(since: frameStart, to: frameEnd),
      commandBufferCount: activeCommandBufferCount,
      drawCallCount: activeDrawCallCount,
      layerPassCount: activeLayerPassCount,
      instanceCount: instances.count,
      instanceBytesUploaded: resources.instanceBytesUploaded,
      wasSkipped: false
    )
    return framebuffer
  }

  /// Renders one frame directly onto a live swapchain texture view with zero CPU readback stall.
  func renderToTextureView(
    destinationView: TextureViewHandle,
    destinationFormat: WGPUTextureFormat,
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effects: EffectFrame = []
  ) throws(SerenaGPUError) {
    lastSubmitTimings = .zero
    guard width > 0 && height > 0 else { return }

    let frameStart = GPUClock.now()
    resetFrameCounters()
    var ephemeralTextures: [OwnedGPUTexture] = []
    var ephemeralBindGroups: [OwnedBindGroup] = []
    defer {
      ephemeralBindGroups.removeAll()
      ephemeralTextures.removeAll()
    }

    collectSubmissions(wait: false)
    let validate = validateSwapchainFrames
    if validate {
      _ = context.errorSink.drain()
      context.pushValidationScope()
    }
    var scopePopped = !validate
    defer {
      if !scopePopped { _ = context.popValidationScope() }
    }

    let isHardwareSRGB =
      destinationFormat == WGPUTextureFormat_BGRA8UnormSrgb
      || destinationFormat == WGPUTextureFormat_RGBA8UnormSrgb
    let manualSRGB = !isHardwareSRGB && (globals.flags.x <= 0.5)

    let stageTimings = try encodeMainLinearTarget(
      width: width, height: height, clearColor: Self.sanitizeColor(clearColor), globals: globals,
      instances: instances, layerPlan: layerPlan, retainedLayerIDs: retainedLayerIDs,
      keptDraw: keptDraw, variant: variant, pinnedEnabled: pinnedEnabled,
      effects: effects,
      ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
    ) { encoder, bindGroups throws(SerenaGPUError) in
      try encodePresentBlit(
        encoder: encoder, source: mainTargetView(width: width, height: height),
        destinationView: destinationView, destinationFormat: destinationFormat, width: width,
        height: height, encodeSRGB: manualSRGB, ephemeralBindGroups: &bindGroups
      )
    }

    trackSubmission(plan: layerPlan, scratch: ephemeralTextures)
    var validationMs = 0.0
    if validate {
      let validateStart = GPUClock.now()
      scopePopped = true
      try checkValidationAndUncaptured(label: "WebGPU surface render validation error")
      validationMs = GPUClock.elapsedMs(since: validateStart)
    }
    lastSubmitTimings = GPUSubmitTimings(
      uploadMs: stageTimings.uploadMs,
      encodeMs: stageTimings.encodeMs,
      submitMs: stageTimings.submitMs + validationMs,
      readbackMs: 0.0,
      totalGpuMs: GPUClock.elapsedMs(since: frameStart),
      commandBufferCount: activeCommandBufferCount,
      drawCallCount: activeDrawCallCount,
      layerPassCount: activeLayerPassCount,
      instanceCount: instances.count,
      instanceBytesUploaded: resources.instanceBytesUploaded,
      wasSkipped: false
    )
  }

  private func resetFrameCounters() {
    activeDrawCallCount = 0
    activeLayerPassCount = 0
    activeCommandBufferCount = 0
  }

  private func checkValidationAndUncaptured(label: String) throws(SerenaGPUError) {
    if let err = context.popValidationScope() {
      throw .deviceError("\(label): \(err)")
    }
    let uncaptured = context.errorSink.drain()
    if !uncaptured.isEmpty {
      throw .deviceError(uncaptured.joined(separator: "; "))
    }
  }

  private func encodeOffscreenReadbackPass(
    encoder: CommandEncoderHandle,
    width: Int,
    height: Int,
    encodeSRGB: Bool,
    copyToReadbackBuffer: Bool,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let (readbackTex, readbackBuf, paddedRow) = try resources.ensureReadbackResources(
      width: width, height: height)
    try encodePresentBlit(
      encoder: encoder, source: mainTargetView(width: width, height: height),
      destinationView: readbackTex.view, destinationFormat: WGPUTextureFormat_RGBA8Unorm,
      width: width, height: height, encodeSRGB: encodeSRGB,
      ephemeralBindGroups: &ephemeralBindGroups
    )
    if copyToReadbackBuffer {
      encodeCopyTextureToBuffer(
        encoder: encoder, texture: readbackTex.texture, buffer: readbackBuf.buffer,
        width: width, height: height, bytesPerRow: paddedRow
      )
    }
  }

  private func readbackFramebuffer(
    width: Int,
    height: Int
  ) throws(SerenaGPUError) -> RGBA8Framebuffer {
    let (_, readbackBuf, paddedRow) = try resources.ensureReadbackResources(
      width: width, height: height)
    let raw = try context.readMappedBuffer(readbackBuf.buffer, size: paddedRow * height)
    let pixels = TextureRowPadding.unpadRows(
      raw, rowBytes: width * 4, height: height, paddedRow: paddedRow)
    guard pixels.count == width * height * 4 else {
      throw .deviceError("Readback byte count mismatch: got \(pixels.count)")
    }
    return RGBA8Framebuffer(width: width, height: height, bytes: pixels)
  }

  private func mainTargetView(width: Int, height: Int) throws(SerenaGPUError) -> TextureViewHandle {
    try resources.ensureMainLinearTarget(width: width, height: height).view
  }
}

extension WebGPURenderer {
  private func buildFrameContext(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effects: EffectFrame
  ) throws(SerenaGPUError) -> FrameRenderContext {
    try resources.prepareExternalImages(instances, effects: effects)
    var gpuGlobals = globals
    gpuGlobals.viewport = SIMD2(Float(width), Float(height))
    let globalsSlice = try uniformArena.write(gpuGlobals)
    let prepared = try GPUPreparedLayers<OwnedGPUTexture>(
      instances: instances, composites: &resources.composites, layerPlan: layerPlan,
      maxDim: context.maxTextureDimension2D
    ) { id, w, h throws(SerenaGPUError) in
      try resources.ensureLayerTarget(targetID: id, width: w, height: h)
    }
    let instBuf = try resources.uploadInstances(instances, composites: resources.composites)
    return FrameRenderContext(
      globals: gpuGlobals, globalsSlice: globalsSlice,
      instances: resources.instanceUpload.instances,
      effects: effects,
      effectSlice: try resources.uploadEffectArena(effects),
      instanceBuffer: instBuf, variant: variant, pinnedEnabled: pinnedEnabled,
      clearColor: clearColor, layers: prepared
    )
  }

  private func encodeMainLinearTarget(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effects: EffectFrame,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup],
    postMainPass: (CommandEncoderHandle, inout [OwnedBindGroup]) throws(SerenaGPUError) -> Void
  ) throws(SerenaGPUError) -> (uploadMs: Double, encodeMs: Double, submitMs: Double) {
    let uploadStart = GPUClock.now()
    uniformArena.reset()
    let mainTarget = try resources.ensureMainLinearTarget(width: width, height: height)
    if mainSurface.width != width || mainSurface.height != height {
      resources.instanceUpload.invalidate()
      mainSurface.send(.configured(width: width, height: height))
    }
    let frame = try buildFrameContext(
      width: width, height: height, clearColor: clearColor, globals: globals,
      instances: instances, layerPlan: layerPlan, variant: variant, pinnedEnabled: pinnedEnabled,
      effects: effects
    )
    let uploadEnd = GPUClock.now()
    guard let encoder = createCommandEncoder(label: "serena.cmd.frame") else {
      throw .deviceError("wgpuDeviceCreateCommandEncoder returned null")
    }
    defer {
      withExtendedLifetime(context) {
        unsafe context.procs.commandEncoderRelease(encoder.opaque)
      }
    }

    try renderAllIsolatedLayers(
      encoder: encoder, frame: frame,
      ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
    )
    if case .partial(let rects) = keptDraw, !mainSurface.needsFreshPresent {
      try encodePartialMainPass(
        encoder: encoder, target: mainTarget, rects: rects, frame: frame,
        instances: instances, ephemeralBindGroups: &ephemeralBindGroups
      )
    } else {
      try encodeTargetRange(
        encoder: encoder, target: mainTarget, targetOrigin: .zero,
        targetSize: SIMD2(Float(width), Float(height)), range: 0..<instances.count,
        scissor: PixelRect(x0: 0, y0: 0, x1: width, y1: height), clearTarget: true,
        clearColor: clearColor, isMainTarget: true, frame: frame,
        ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
      )
    }
    try postMainPass(encoder, &ephemeralBindGroups)
    let encodeEnd = GPUClock.now()
    try submitEncoder(encoder)
    let submitEnd = GPUClock.now()

    mainSurface.send(.frame(.presented))
    pruneLayerTargets(keeping: layerPlan.layerTargetsToKeep(including: retainedLayerIDs))
    return (
      uploadMs: GPUClock.elapsedMs(since: uploadStart, to: uploadEnd),
      encodeMs: GPUClock.elapsedMs(since: uploadEnd, to: encodeEnd),
      submitMs: GPUClock.elapsedMs(since: encodeEnd, to: submitEnd)
    )
  }

  func pruneLayerTargets(keeping keepIDs: Set<UInt64>) {
    let evicted = resources.pruneUnusedLayerTargets(keeping: keepIDs)
    for id in evicted { renderedLayerSizes.removeValue(forKey: id) }
  }

  private func submitEncoder(_ encoder: CommandEncoderHandle) throws(SerenaGPUError) {
    guard let commandBuffer = finishCommandEncoder(encoder) else {
      throw .deviceError("wgpuCommandEncoderFinish returned null")
    }
    withExtendedLifetime(context) {
      var cb: WGPUCommandBuffer? = unsafe commandBuffer.opaque
      withUnsafePointer(to: &cb) { ptr in
        unsafe context.procs.queueSubmit(context.queue.opaque, 1, ptr)
      }
      unsafe context.procs.commandBufferRelease(commandBuffer.opaque)
    }
    activeCommandBufferCount &+= 1
  }

  private func encodePartialMainPass(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    rects: [PixelRect],
    frame: FrameRenderContext,
    instances: Span<GPUInstance>,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    guard !rects.isEmpty else { return }
    let projSlice = try uniformArena.write(SIMD4<Float>.zero)
    let clearSlice = try uniformArena.write(frame.clearColor)
    let clearBG = try pipelines.makeClearColorBindGroup(clearSlice: clearSlice)
    ephemeralBindGroups.append(clearBG)
    let clearPipe = try pipelines.clearColor()

    guard
      let pass = beginRenderPass(
        encoder: encoder, view: target.view, loadOp: WGPULoadOp_Load, clearColor: .zero)
    else {
      throw .deviceError("Failed to begin partial-damage render pass")
    }
    defer { endAndReleasePass(pass) }

    setPassViewport(pass: pass, width: target.width, height: target.height)
    try GPUFramePasses.renderDamage(
      instances: instances, rects: rects,
      width: target.width, height: target.height
    ) { clamped, ranges throws(SerenaGPUError) in
      setPassScissor(
        pass: pass, rect: clamped, targetWidth: target.width, targetHeight: target.height)
      withExtendedLifetime(context) {
        unsafe context.procs.renderPassEncoderSetPipeline(pass.opaque, clearPipe.opaque)
        unsafe context.procs.renderPassEncoderSetBindGroup(
          pass.opaque, 0, clearBG.bindGroup.opaque, 0, nil)
        unsafe context.procs.renderPassEncoderDraw(pass.opaque, 3, 1, 0, 0)
      }
      activeDrawCallCount &+= 1
      for subRange in ranges {
        try drawRangeInsideActivePass(
          pass: pass, range: subRange, projectionSlice: projSlice,
          isMainTarget: true, frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      }
    }
  }
}
