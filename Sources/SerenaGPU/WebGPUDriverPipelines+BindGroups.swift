internal import CWebGPU
internal import SerenaRender

/// Bind groups are built alongside their layouts. The frame retains each result until submission.
extension WebGPUPipelineCache {
  private func bufferBGEntry(binding: UInt32, slice: UniformSlice) -> WGPUBindGroupEntry {
    unsafe WGPUBindGroupEntry(
      nextInChain: nil,
      binding: binding,
      buffer: slice.buffer.opaque,
      offset: slice.offset,
      size: slice.size,
      sampler: nil,
      textureView: nil
    )
  }

  private func textureBGEntry(binding: UInt32, view: TextureViewHandle) -> WGPUBindGroupEntry {
    unsafe WGPUBindGroupEntry(
      nextInChain: nil,
      binding: binding,
      buffer: nil,
      offset: 0,
      size: 0,
      sampler: nil,
      textureView: view.opaque
    )
  }

  private func samplerBGEntry(binding: UInt32, sampler: SamplerHandle) -> WGPUBindGroupEntry {
    unsafe WGPUBindGroupEntry(
      nextInChain: nil,
      binding: binding,
      buffer: nil,
      offset: 0,
      size: 0,
      sampler: sampler.opaque,
      textureView: nil
    )
  }

  /// The driver borrows the inline entries only during creation. The group lives through submit.
  private func createBindGroup<let Count: Int>(
    label: String,
    layout: BindGroupLayoutHandle,
    entries: borrowing InlineArray<Count, WGPUBindGroupEntry>
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    let created: BindGroupHandle? = unsafe entries.span.withUnsafeBufferPointer { buf in
      withExtendedLifetime(context) {
        unsafe WGPUStringBridge.withStringView(label) { labelView in
          var desc = unsafe WGPUBindGroupDescriptor(
            nextInChain: nil,
            label: labelView,
            layout: layout.opaque,
            entryCount: buf.count,
            entries: buf.baseAddress
          )
          guard let raw = unsafe context.procs.deviceCreateBindGroup(context.device.opaque, &desc)
          else {
            return nil
          }
          return unsafe BindGroupHandle(raw)
        }
      }
    }
    guard let created else {
      throw .deviceError("Failed to create BindGroup \(label)")
    }
    return OwnedBindGroup(context: context, bindGroup: created)
  }

  func makeUberBindGroup(
    outlineView: TextureViewHandle?,
    globalsSlice: UniformSlice,
    glyphView: TextureViewHandle,
    imageView: TextureViewHandle,
    projectionSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    let globals = unsafe bufferBGEntry(binding: 0, slice: globalsSlice)
    let glyph = unsafe textureBGEntry(binding: 1, view: glyphView)
    let image = unsafe textureBGEntry(binding: 2, view: imageView)
    let projection = unsafe bufferBGEntry(binding: 3, slice: projectionSlice)
    if let outlineView {
      return try unsafe createBindGroup(
        label: "serena.bg.uber", layout: uberWindfoilBGL,
        entries: [globals, glyph, image, projection, textureBGEntry(binding: 4, view: outlineView)])
    }
    return try unsafe createBindGroup(
      label: "serena.bg.uber", layout: uberClassicBGL, entries: [globals, glyph, image, projection])
  }

  func makeBackdropBlurBindGroup(
    srcView: TextureViewHandle,
    fineView: TextureViewHandle,
    levelSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.backdrop.blur",
      layout: backdropBlurBGL,
      entries: [
        textureBGEntry(binding: 0, view: srcView),
        textureBGEntry(binding: 1, view: fineView),
        samplerBGEntry(binding: 2, sampler: linearSampler),
        bufferBGEntry(binding: 3, slice: levelSlice),
      ]
    )
  }

  func makeBackdropCompositeBindGroup(
    blurredView: TextureViewHandle,
    levelSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.backdrop.composite",
      layout: backdropCompositeGroup1BGL,
      entries: [
        textureBGEntry(binding: 0, view: blurredView),
        samplerBGEntry(binding: 1, sampler: linearSampler),
        bufferBGEntry(binding: 2, slice: levelSlice),
      ]
    )
  }

  func makeLayerBlurBindGroup(
    sourceView: TextureViewHandle,
    uniformSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.layer.blur",
      layout: layerBlurBGL,
      entries: [
        textureBGEntry(binding: 0, view: sourceView),
        samplerBGEntry(binding: 1, sampler: linearSampler),
        bufferBGEntry(binding: 2, slice: uniformSlice),
      ]
    )
  }

  func makePresentBlitBindGroup(
    sourceView: TextureViewHandle,
    modeSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.present.blit",
      layout: presentBlitBGL,
      entries: [
        textureBGEntry(binding: 0, view: sourceView),
        bufferBGEntry(binding: 1, slice: modeSlice),
      ]
    )
  }

  func makeClearColorBindGroup(clearSlice: UniformSlice) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.clear.color",
      layout: clearColorBGL,
      entries: [bufferBGEntry(binding: 0, slice: clearSlice)]
    )
  }

  func makeEffectBindGroup(
    passSlice: UniformSlice,
    payloadSlice: UniformSlice,
    backdropView: TextureViewHandle,
    blurredView: TextureViewHandle,
    effectSlice: UniformSlice, auxiliary0: TextureViewHandle, auxiliary1: TextureViewHandle
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.effect",
      layout: effectBGL,
      entries: [
        bufferBGEntry(binding: 0, slice: passSlice),
        bufferBGEntry(binding: 1, slice: payloadSlice),
        textureBGEntry(binding: 2, view: backdropView),
        textureBGEntry(binding: 3, view: blurredView),
        samplerBGEntry(binding: 4, sampler: linearSampler),
        bufferBGEntry(binding: 5, slice: effectSlice),
        textureBGEntry(binding: 6, view: auxiliary0),
        textureBGEntry(binding: 7, view: auxiliary1),
      ]
    )
  }
}

extension WebGPUPipelineCache {
  static func createEffectBGL(
    context: WebGPUContext
  ) throws(SerenaGPUError) -> BindGroupLayoutHandle {
    let vsFs = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment
    return try unsafe createBGL(
      context: context,
      label: "serena.bgl.effect",
      entries: [
        bufferEntry(binding: 0, visibility: vsFs),
        bufferEntry(binding: 1, visibility: vsFs),
        texture2DEntry(binding: 2, sampleType: WGPUTextureSampleType_Float),
        texture2DEntry(binding: 3, sampleType: WGPUTextureSampleType_Float),
        samplerEntry(binding: 4),
        bufferEntry(
          binding: 5, visibility: WGPUShaderStage_Fragment,
          type: WGPUBufferBindingType_ReadOnlyStorage),
        texture2DEntry(binding: 6, sampleType: WGPUTextureSampleType_Float),
        texture2DEntry(binding: 7, sampleType: WGPUTextureSampleType_Float),
      ]
    )
  }
}
