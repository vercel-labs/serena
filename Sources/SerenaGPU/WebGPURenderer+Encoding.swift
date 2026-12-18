internal import CWebGPU
internal import SerenaRender

extension WebGPURenderer {
  func createCommandEncoder(label: String) -> CommandEncoderHandle? {
    withExtendedLifetime(context) {
      unsafe WGPUStringBridge.withStringView(label) { view in
        var desc = unsafe WGPUCommandEncoderDescriptor(nextInChain: nil, label: view)
        guard
          let raw = unsafe context.procs.deviceCreateCommandEncoder(context.device.opaque, &desc)
        else { return nil }
        return unsafe CommandEncoderHandle(raw)
      }
    }
  }

  func finishCommandEncoder(_ encoder: CommandEncoderHandle) -> CommandBufferHandle? {
    withExtendedLifetime(context) {
      var desc = unsafe WGPUCommandBufferDescriptor(
        nextInChain: nil, label: WGPUStringBridge.empty)
      guard let raw = unsafe context.procs.commandEncoderFinish(encoder.opaque, &desc) else {
        return nil
      }
      return unsafe CommandBufferHandle(raw)
    }
  }

  func beginRenderPass(
    encoder: CommandEncoderHandle,
    view: TextureViewHandle,
    loadOp: WGPULoadOp,
    clearColor: SIMD4<Float>
  ) -> RenderPassEncoderHandle? {
    let safeClear = Self.sanitizeColor(clearColor)
    return withExtendedLifetime(context) {
      var colorAttachment = unsafe WGPURenderPassColorAttachment(
        nextInChain: nil,
        view: view.opaque,
        depthSlice: UInt32.max,
        resolveTarget: nil,
        loadOp: loadOp,
        storeOp: WGPUStoreOp_Store,
        clearValue: WGPUColor(
          r: Double(safeClear.x),
          g: Double(safeClear.y),
          b: Double(safeClear.z),
          a: Double(safeClear.w)
        )
      )
      return withUnsafePointer(to: &colorAttachment) { attachPtr in
        var desc = unsafe WGPURenderPassDescriptor(
          nextInChain: nil,
          label: WGPUStringBridge.empty,
          colorAttachmentCount: 1,
          colorAttachments: attachPtr,
          depthStencilAttachment: nil,
          occlusionQuerySet: nil,
          timestampWrites: nil
        )
        guard
          let raw = unsafe context.procs.commandEncoderBeginRenderPass(encoder.opaque, &desc)
        else { return nil }
        return unsafe RenderPassEncoderHandle(raw)
      }
    }
  }

  func endAndReleasePass(_ pass: RenderPassEncoderHandle) {
    withExtendedLifetime(context) {
      unsafe context.procs.renderPassEncoderEnd(pass.opaque)
      unsafe context.procs.renderPassEncoderRelease(pass.opaque)
    }
  }

  func setPassViewport(pass: RenderPassEncoderHandle, width: Int, height: Int) {
    withExtendedLifetime(context) {
      unsafe context.procs.renderPassEncoderSetViewport(
        pass.opaque, 0, 0, Float(max(width, 1)), Float(max(height, 1)), 0.0, 1.0)
    }
  }

  func setPassScissor(
    pass: RenderPassEncoderHandle,
    rect: PixelRect,
    targetWidth: Int,
    targetHeight: Int
  ) {
    let boundW = max(targetWidth, 0)
    let boundH = max(targetHeight, 0)
    let x0 = min(max(rect.x0, 0), boundW)
    let y0 = min(max(rect.y0, 0), boundH)
    let x1 = min(max(rect.x1, x0), boundW)
    let y1 = min(max(rect.y1, y0), boundH)
    withExtendedLifetime(context) {
      unsafe context.procs.renderPassEncoderSetScissorRect(
        pass.opaque, UInt32(x0), UInt32(y0), UInt32(x1 - x0), UInt32(y1 - y0))
    }
  }

  func encodePresentBlit(
    encoder: CommandEncoderHandle,
    source: TextureViewHandle,
    destinationView: TextureViewHandle,
    destinationFormat: WGPUTextureFormat,
    width: Int,
    height: Int,
    encodeSRGB: Bool,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let modeSlice = try uniformArena.write(SIMD4<Float>(encodeSRGB ? 1.0 : 0.0, 0, 0, 0))
    let bg = try pipelines.makePresentBlitBindGroup(sourceView: source, modeSlice: modeSlice)
    ephemeralBindGroups.append(bg)
    let pipe = try pipelines.presentBlit(format: destinationFormat)
    guard
      let pass = beginRenderPass(
        encoder: encoder, view: destinationView, loadOp: WGPULoadOp_Clear, clearColor: .zero)
    else {
      throw .deviceError("Failed to begin present blit render pass")
    }
    defer { endAndReleasePass(pass) }
    setPassViewport(pass: pass, width: width, height: height)
    setPassScissor(
      pass: pass, rect: PixelRect(x0: 0, y0: 0, x1: width, y1: height),
      targetWidth: width, targetHeight: height
    )
    withExtendedLifetime(context) {
      unsafe context.procs.renderPassEncoderSetPipeline(pass.opaque, pipe.opaque)
      unsafe context.procs.renderPassEncoderSetBindGroup(
        pass.opaque, 0, bg.bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderDraw(pass.opaque, 3, 1, 0, 0)
    }
    activeDrawCallCount &+= 1
  }

  func encodeCopyTextureToBuffer(
    encoder: CommandEncoderHandle,
    texture: TextureHandle,
    buffer: BufferHandle,
    width: Int,
    height: Int,
    bytesPerRow: Int
  ) {
    withExtendedLifetime(context) {
      var src = unsafe WGPUTexelCopyTextureInfo(
        texture: texture.opaque,
        mipLevel: 0,
        origin: WGPUOrigin3D(x: 0, y: 0, z: 0),
        aspect: WGPUTextureAspect_All
      )
      var dst = unsafe WGPUTexelCopyBufferInfo(
        layout: WGPUTexelCopyBufferLayout(
          offset: 0,
          bytesPerRow: UInt32(bytesPerRow),
          rowsPerImage: UInt32(height)
        ),
        buffer: buffer.opaque
      )
      var extent = WGPUExtent3D(
        width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
      unsafe context.procs.commandEncoderCopyTextureToBuffer(encoder.opaque, &src, &dst, &extent)
    }
  }
}
