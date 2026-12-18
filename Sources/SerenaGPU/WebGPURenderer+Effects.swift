internal import CWebGPU
import SerenaRender

// MARK: - PrimitiveKind.effect Encoding (Draw-Phase & Backdrop-Phase)

extension WebGPURenderer {
  func encodeEffectWithBackdrop(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    parentBackdrop: GPUBackdropSource<OwnedGPUTexture>?,
    scissor: PixelRect,
    effectIndex: Int,
    payload: GPUEffectPayload,
    projection: SIMD4<Float>,
    frame: FrameRenderContext,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    guard payload.isDrawable else { return }
    let maxW = clampedInt(targetSize.x, min: 0, max: target.width)
    let maxH = clampedInt(targetSize.y, min: 0, max: target.height)
    let source =
      parentBackdrop
      ?? GPUBackdropSource(
        texture: target, origin: targetOrigin, size: targetSize)
    let cap = payload.backdropCaptureRegion(
      targetOrigin: source.origin,
      targetWidth: clampedInt(source.size.x, min: 0, max: source.texture.width),
      targetHeight: clampedInt(source.size.y, min: 0, max: source.texture.height)
    )
    guard cap.width > 0 && cap.height > 0 else { return }

    let backdropTex = try resources.makeScratchLinearTarget(
      label: "serena.tex.effect.backdrop", width: cap.width, height: cap.height
    )
    ephemeralTextures.append(backdropTex)
    copyTextureRegion(
      encoder: encoder,
      src: source.texture.texture,
      srcX: cap.x0,
      srcY: cap.y0,
      dst: backdropTex.texture,
      width: cap.width,
      height: cap.height
    )
    let blurredTex: OwnedGPUTexture =
      if cap.blurSigma > 0.05 {
        try runDualFilterPyramid(
          encoder: encoder, regionTex: backdropTex, sigma: cap.blurSigma,
          ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
        )
      } else {
        backdropTex
      }
    let place = SIMD4<Float>(
      source.origin.x + Float(cap.x0), source.origin.y + Float(cap.y0),
      Float(cap.width), Float(cap.height)
    )
    guard
      let pass = beginRenderPass(
        encoder: encoder, view: target.view, loadOp: WGPULoadOp_Load, clearColor: .zero)
    else {
      throw .deviceError("Failed to begin backdrop effect render pass")
    }
    defer { endAndReleasePass(pass) }
    setPassViewport(pass: pass, width: maxW, height: maxH)
    setPassScissor(
      pass: pass, rect: scissor, targetWidth: target.width, targetHeight: target.height
    )
    try drawEffectInActivePass(
      pass: pass,
      effectIndex: effectIndex,
      payload: payload,
      backdropView: backdropTex.view,
      blurredView: blurredTex.view,
      backdropPlace: place,
      projection: projection,
      frame: frame,
      ephemeralBindGroups: &ephemeralBindGroups
    )
  }

  func drawEffectInActivePass(
    pass: RenderPassEncoderHandle,
    effectIndex: Int,
    payload: GPUEffectPayload,
    backdropView: TextureViewHandle,
    blurredView: TextureViewHandle,
    backdropPlace: SIMD4<Float>,
    projection: SIMD4<Float>,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    guard payload.isDrawable else { return }
    let pipe = try resolveEffectPipeline(for: payload)
    let inst = frame.instances[effectIndex]
    let passUniform = EffectPassUniform(
      globals: frame.globals,
      projection: projection,
      backdropPlace: backdropPlace,
      fade: inst.fade
    )
    let passSlice = try uniformArena.write(passUniform)
    let payloadSlice = try uniformArena.write(payload)
    guard let effectSlice = frame.effectSlice else {
      throw .deviceError("Missing WebGPU effect arena")
    }
    func auxiliary(_ slot: Int) -> TextureViewHandle {
      let texture = payload.auxiliary(slot).flatMap { resources.external[$0]?.texture }
      return (texture ?? resources.dummyImageTexture).view
    }
    let bg = try pipelines.makeEffectBindGroup(
      passSlice: passSlice,
      payloadSlice: payloadSlice,
      backdropView: backdropView,
      blurredView: blurredView,
      effectSlice: effectSlice, auxiliary0: auxiliary(0), auxiliary1: auxiliary(1)
    )
    ephemeralBindGroups.append(bg)
    withExtendedLifetime(context) {
      unsafe context.procs.renderPassEncoderSetPipeline(pass.opaque, pipe.opaque)
      unsafe context.procs.renderPassEncoderSetBindGroup(
        pass.opaque, 0, bg.bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderDraw(pass.opaque, 6, 1, 0, 0)
    }
    activeDrawCallCount &+= 1
  }

  private func resolveEffectPipeline(
    for payload: GPUEffectPayload
  ) throws(SerenaGPUError) -> RenderPipelineHandle {
    if payload.kind == .custom && payload.customShaderID != 0,
      let custom = effectRegistry?.shader(for: payload.customShaderID)
        ?? EffectRegistry.shared.shader(for: payload.customShaderID),
      let wgslBody = custom.wgslFunction
    {
      let failKey = custom.pipelineKey
      if !failedCustomEffectKeys.contains(failKey) {
        do {
          return try pipelines.customEffect(key: custom.pipelineKey, wgslBody: wgslBody)
        } catch {
          failedCustomEffectKeys.insert(failKey)
        }
      }
    }
    return try pipelines.effect()
  }
}
