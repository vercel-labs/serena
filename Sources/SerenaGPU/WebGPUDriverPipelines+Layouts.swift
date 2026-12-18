internal import CWebGPU
import SerenaRender

extension WebGPUPipelineCache {
  func buildInstancedPipeline(
    label: String,
    layout: PipelineLayoutHandle,
    module: ShaderModuleHandle,
    vertexEntry: String,
    fragmentEntry: String,
    attributes: [WGPUVertexAttribute],
    targetFormat: WGPUTextureFormat,
    blendMode: WebGPUBlendMode
  ) throws(SerenaGPUError) -> RenderPipelineHandle {
    context.pushValidationScope()
    let blend = Self.makeBlendState(for: blendMode)
    let created: RenderPipelineHandle? = withExtendedLifetime(context) {
      attributes.withUnsafeBufferPointer { attrBuf in
        var vbl = unsafe WGPUVertexBufferLayout(
          nextInChain: nil,
          stepMode: WGPUVertexStepMode_Instance,
          arrayStride: UInt64(MemoryLayout<GPUInstance>.stride),
          attributeCount: attrBuf.count,
          attributes: attrBuf.baseAddress
        )
        return withUnsafePointer(to: &vbl) { vblPtr in
          unsafe Self.createPipelineRaw(
            context: context,
            label: label,
            layout: layout,
            module: module,
            vertexEntry: vertexEntry,
            fragmentEntry: fragmentEntry,
            vertexBuffers: (vblPtr, 1),
            topology: WGPUPrimitiveTopology_TriangleStrip,
            constants: [],
            targetFormat: targetFormat,
            blend: blend
          )
        }
      }
    }
    if let err = context.popValidationScope() {
      if let created {
        withExtendedLifetime(context) {
          unsafe context.procs.renderPipelineRelease(created.opaque)
        }
      }
      throw .deviceError("RenderPipeline \(label) validation failed: \(err)")
    }
    guard let created else {
      throw .deviceError("RenderPipeline \(label) creation returned null")
    }
    return created
  }

  func buildFullscreenPipeline(
    label: String,
    layout: PipelineLayoutHandle,
    module: ShaderModuleHandle,
    fragmentEntry: String,
    constants: [(String, Double)],
    targetFormat: WGPUTextureFormat,
    blendMode: WebGPUBlendMode
  ) throws(SerenaGPUError) -> RenderPipelineHandle {
    context.pushValidationScope()
    let blend = Self.makeBlendState(for: blendMode)
    let created: RenderPipelineHandle? = withExtendedLifetime(context) {
      unsafe Self.createPipelineRaw(
        context: context,
        label: label,
        layout: layout,
        module: module,
        vertexEntry: "vs",
        fragmentEntry: fragmentEntry,
        vertexBuffers: (nil, 0),
        topology: WGPUPrimitiveTopology_TriangleList,
        constants: constants,
        targetFormat: targetFormat,
        blend: blend
      )
    }
    if let err = context.popValidationScope() {
      if let created {
        withExtendedLifetime(context) {
          unsafe context.procs.renderPipelineRelease(created.opaque)
        }
      }
      throw .deviceError("Fullscreen pipeline \(label) validation failed: \(err)")
    }
    guard let created else {
      throw .deviceError("Fullscreen pipeline \(label) creation returned null")
    }
    return created
  }

  private static func createPipelineRaw(
    context: WebGPUContext,
    label: String,
    layout: PipelineLayoutHandle,
    module: ShaderModuleHandle,
    vertexEntry: String,
    fragmentEntry: String,
    vertexBuffers: (UnsafePointer<WGPUVertexBufferLayout>?, Int),
    topology: WGPUPrimitiveTopology,
    constants: [(String, Double)],
    targetFormat: WGPUTextureFormat,
    blend: WGPUBlendState?
  ) -> RenderPipelineHandle? {
    unsafe WGPUStringBridge.withStringView(label) { labelView in
      unsafe WGPUStringBridge.withStringView(vertexEntry) { vsView in
        unsafe WGPUStringBridge.withStringView(fragmentEntry) { fsView in
          unsafe Self.withConstantEntries(constants) { constPtr, constCount in
            var blendCopy = blend ?? WGPUBlendState()
            let hasBlend = blend != nil
            return withUnsafePointer(to: &blendCopy) { blendPtr in
              var colorTarget = unsafe WGPUColorTargetState(
                nextInChain: nil,
                format: targetFormat,
                blend: hasBlend ? blendPtr : nil,
                writeMask: WGPUColorWriteMask_All
              )
              return withUnsafePointer(to: &colorTarget) { targetPtr in
                var fragment = unsafe WGPUFragmentState(
                  nextInChain: nil,
                  module: module.opaque,
                  entryPoint: fsView,
                  constantCount: constCount,
                  constants: constPtr,
                  targetCount: 1,
                  targets: targetPtr
                )
                return withUnsafePointer(to: &fragment) { fragPtr in
                  var desc = unsafe Self.makePipelineDescriptor(
                    label: labelView, layout: layout, module: module, vsView: vsView,
                    vertexBuffers: vertexBuffers, topology: topology, fragment: fragPtr
                  )
                  guard
                    let raw = unsafe context.procs.deviceCreateRenderPipeline(
                      context.device.opaque, &desc)
                  else { return nil }
                  return unsafe RenderPipelineHandle(raw)
                }
              }
            }
          }
        }
      }
    }
  }

  private static func makePipelineDescriptor(
    label: WGPUStringView,
    layout: PipelineLayoutHandle,
    module: ShaderModuleHandle,
    vsView: WGPUStringView,
    vertexBuffers: (UnsafePointer<WGPUVertexBufferLayout>?, Int),
    topology: WGPUPrimitiveTopology,
    fragment: UnsafePointer<WGPUFragmentState>
  ) -> WGPURenderPipelineDescriptor {
    unsafe WGPURenderPipelineDescriptor(
      nextInChain: nil,
      label: label,
      layout: layout.opaque,
      vertex: WGPUVertexState(
        nextInChain: nil,
        module: module.opaque,
        entryPoint: vsView,
        constantCount: 0,
        constants: nil,
        bufferCount: vertexBuffers.1,
        buffers: vertexBuffers.0
      ),
      primitive: WGPUPrimitiveState(
        nextInChain: nil,
        topology: topology,
        stripIndexFormat: WGPUIndexFormat_Undefined,
        frontFace: WGPUFrontFace_CCW,
        cullMode: WGPUCullMode_None,
        unclippedDepth: wgpuFalse
      ),
      depthStencil: nil,
      multisample: WGPUMultisampleState(
        nextInChain: nil, count: 1, mask: 0xFFFF_FFFF, alphaToCoverageEnabled: wgpuFalse),
      fragment: fragment
    )
  }

  private static func withConstantEntries<R>(
    _ constants: [(String, Double)],
    _ body: (UnsafePointer<WGPUConstantEntry>?, Int) -> R
  ) -> R {
    if constants.isEmpty {
      return body(nil, 0)
    }
    func step(
      index: Int,
      built: inout [WGPUConstantEntry],
      body: (UnsafePointer<WGPUConstantEntry>?, Int) -> R
    ) -> R {
      if index == constants.count {
        return built.withUnsafeBufferPointer { buf in
          unsafe body(buf.baseAddress, buf.count)
        }
      }
      let (name, value) = constants[index]
      return unsafe WGPUStringBridge.withStringView(name) { view in
        unsafe built.append(WGPUConstantEntry(nextInChain: nil, key: view, value: value))
        return unsafe step(index: index + 1, built: &built, body: body)
      }
    }
    var entries: [WGPUConstantEntry] = unsafe []
    unsafe entries.reserveCapacity(constants.count)
    return unsafe step(index: 0, built: &entries, body: body)
  }

  static func makeBlendState(for mode: WebGPUBlendMode) -> WGPUBlendState? {
    switch mode {
    case .none:
      return nil
    case .sourceOver:
      return WGPUBlendState(
        color: WGPUBlendComponent(
          operation: WGPUBlendOperation_Add,
          srcFactor: WGPUBlendFactor_One,
          dstFactor: WGPUBlendFactor_OneMinusSrcAlpha
        ),
        alpha: WGPUBlendComponent(
          operation: WGPUBlendOperation_Add,
          srcFactor: WGPUBlendFactor_One,
          dstFactor: WGPUBlendFactor_OneMinusSrcAlpha
        )
      )
    case .additive, .unitClamp:
      let component = WGPUBlendComponent(
        operation: mode == .additive ? WGPUBlendOperation_Add : WGPUBlendOperation_Min,
        srcFactor: WGPUBlendFactor_One, dstFactor: WGPUBlendFactor_One
      )
      return WGPUBlendState(color: component, alpha: component)
    case .dstOver, .dstIn, .dstOut:
      let dst: WGPUBlendFactor =
        switch mode {
        case .dstOver: WGPUBlendFactor_One
        case .dstIn: WGPUBlendFactor_SrcAlpha
        default: WGPUBlendFactor_OneMinusSrcAlpha
        }
      let component = WGPUBlendComponent(
        operation: WGPUBlendOperation_Add,
        srcFactor: mode == .dstOver ? WGPUBlendFactor_OneMinusDstAlpha : WGPUBlendFactor_Zero,
        dstFactor: dst
      )
      return WGPUBlendState(color: component, alpha: component)
    case .dualSourceLCD:
      return WGPUBlendState(
        color: WGPUBlendComponent(
          operation: WGPUBlendOperation_Add,
          srcFactor: WGPUBlendFactor_One,
          dstFactor: WGPUBlendFactor_OneMinusSrc1
        ),
        alpha: WGPUBlendComponent(
          operation: WGPUBlendOperation_Add,
          srcFactor: WGPUBlendFactor_One,
          dstFactor: WGPUBlendFactor_OneMinusSrcAlpha
        )
      )
    }
  }

  static func uberInstanceAttributes() -> [WGPUVertexAttribute] {
    unsafe [
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 0, shaderLocation: 0),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 16, shaderLocation: 1),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 32, shaderLocation: 2),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 48, shaderLocation: 3),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 64, shaderLocation: 4),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 80, shaderLocation: 5),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 96, shaderLocation: 6),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Uint32x4, offset: 112, shaderLocation: 7),
    ]
  }

  static func backdropInstanceAttributes() -> [WGPUVertexAttribute] {
    unsafe [
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 0, shaderLocation: 0),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 16, shaderLocation: 1),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 32, shaderLocation: 2),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Float32x4, offset: 96, shaderLocation: 6),
      WGPUVertexAttribute(
        nextInChain: nil, format: WGPUVertexFormat_Uint32x4, offset: 112, shaderLocation: 7),
    ]
  }
}

extension WebGPUPipelineCache {
  private static func emptyLayoutEntry(
    binding: UInt32,
    visibility: WGPUShaderStage
  ) -> WGPUBindGroupLayoutEntry {
    unsafe WGPUBindGroupLayoutEntry(
      nextInChain: nil,
      binding: binding,
      visibility: visibility,
      bindingArraySize: 0,
      buffer: WGPUBufferBindingLayout(
        nextInChain: nil,
        type: WGPUBufferBindingType_BindingNotUsed,
        hasDynamicOffset: wgpuFalse,
        minBindingSize: 0
      ),
      sampler: WGPUSamplerBindingLayout(
        nextInChain: nil, type: WGPUSamplerBindingType_BindingNotUsed),
      texture: WGPUTextureBindingLayout(
        nextInChain: nil,
        sampleType: WGPUTextureSampleType_BindingNotUsed,
        viewDimension: WGPUTextureViewDimension_Undefined,
        multisampled: wgpuFalse
      ),
      storageTexture: WGPUStorageTextureBindingLayout(
        nextInChain: nil,
        access: WGPUStorageTextureAccess_BindingNotUsed,
        format: WGPUTextureFormat_Undefined,
        viewDimension: WGPUTextureViewDimension_Undefined
      )
    )
  }

  static func bufferEntry(
    binding: UInt32, visibility: WGPUShaderStage,
    type: WGPUBufferBindingType = WGPUBufferBindingType_Uniform
  ) -> WGPUBindGroupLayoutEntry {
    var e = unsafe emptyLayoutEntry(binding: binding, visibility: visibility)
    unsafe e.buffer.type = type
    return unsafe e
  }

  static func texture2DEntry(
    binding: UInt32,
    sampleType: WGPUTextureSampleType
  ) -> WGPUBindGroupLayoutEntry {
    var e = unsafe emptyLayoutEntry(binding: binding, visibility: WGPUShaderStage_Fragment)
    unsafe e.texture.sampleType = sampleType
    unsafe e.texture.viewDimension = WGPUTextureViewDimension_2D
    return unsafe e
  }

  static func samplerEntry(binding: UInt32) -> WGPUBindGroupLayoutEntry {
    var e = unsafe emptyLayoutEntry(binding: binding, visibility: WGPUShaderStage_Fragment)
    unsafe e.sampler.type = WGPUSamplerBindingType_Filtering
    return unsafe e
  }

  static func createBGL(
    context: WebGPUContext,
    label: String,
    entries: [WGPUBindGroupLayoutEntry]
  ) throws(SerenaGPUError) -> BindGroupLayoutHandle {
    let created: BindGroupLayoutHandle? = withExtendedLifetime(context) {
      entries.withUnsafeBufferPointer { buf in
        unsafe WGPUStringBridge.withStringView(label) { labelView in
          var desc = unsafe WGPUBindGroupLayoutDescriptor(
            nextInChain: nil,
            label: labelView,
            entryCount: buf.count,
            entries: buf.baseAddress
          )
          guard
            let raw = unsafe context.procs.deviceCreateBindGroupLayout(context.device.opaque, &desc)
          else {
            return nil
          }
          return unsafe BindGroupLayoutHandle(raw)
        }
      }
    }
    guard let created else {
      throw .deviceError("Failed to create BindGroupLayout \(label)")
    }
    return created
  }

  static func createUberBGL(
    context: WebGPUContext,
    includeOutlines: Bool
  ) throws(SerenaGPUError) -> BindGroupLayoutHandle {
    let vsFs = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment
    var entries: [WGPUBindGroupLayoutEntry] = unsafe [
      bufferEntry(binding: 0, visibility: vsFs),
      texture2DEntry(binding: 1, sampleType: WGPUTextureSampleType_Float),
      texture2DEntry(binding: 2, sampleType: WGPUTextureSampleType_Float),
      bufferEntry(binding: 3, visibility: vsFs),
    ]
    if includeOutlines {
      unsafe entries.append(texture2DEntry(binding: 4, sampleType: WGPUTextureSampleType_Uint))
    }
    let label = includeOutlines ? "serena.bgl.uber.windfoil" : "serena.bgl.uber.classic"
    return try unsafe createBGL(context: context, label: label, entries: entries)
  }

  static func createBackdropBlurBGL(
    context: WebGPUContext
  ) throws(SerenaGPUError) -> BindGroupLayoutHandle {
    try unsafe createBGL(
      context: context,
      label: "serena.bgl.backdrop.blur",
      entries: [
        texture2DEntry(binding: 0, sampleType: WGPUTextureSampleType_Float),
        texture2DEntry(binding: 1, sampleType: WGPUTextureSampleType_Float),
        samplerEntry(binding: 2),
        bufferEntry(binding: 3, visibility: WGPUShaderStage_Fragment),
      ]
    )
  }

  static func createBackdropCompositeBGL(
    context: WebGPUContext
  ) throws(SerenaGPUError) -> BindGroupLayoutHandle {
    try unsafe createBGL(
      context: context,
      label: "serena.bgl.backdrop.composite",
      entries: [
        texture2DEntry(binding: 0, sampleType: WGPUTextureSampleType_Float),
        samplerEntry(binding: 1),
        bufferEntry(binding: 2, visibility: WGPUShaderStage_Fragment),
      ]
    )
  }

  static func createLayerBlurBGL(
    context: WebGPUContext
  ) throws(SerenaGPUError) -> BindGroupLayoutHandle {
    try unsafe createBGL(
      context: context,
      label: "serena.bgl.layer.blur",
      entries: [
        texture2DEntry(binding: 0, sampleType: WGPUTextureSampleType_Float),
        samplerEntry(binding: 1),
        bufferEntry(binding: 2, visibility: WGPUShaderStage_Fragment),
      ]
    )
  }

  static func createPresentBlitBGL(
    context: WebGPUContext
  ) throws(SerenaGPUError) -> BindGroupLayoutHandle {
    try unsafe createBGL(
      context: context,
      label: "serena.bgl.present.blit",
      entries: [
        texture2DEntry(binding: 0, sampleType: WGPUTextureSampleType_Float),
        bufferEntry(binding: 1, visibility: WGPUShaderStage_Fragment),
      ]
    )
  }

  static func createClearColorBGL(
    context: WebGPUContext
  ) throws(SerenaGPUError) -> BindGroupLayoutHandle {
    try unsafe createBGL(
      context: context,
      label: "serena.bgl.clear.color",
      entries: [bufferEntry(binding: 0, visibility: WGPUShaderStage_Fragment)]
    )
  }

  static func createPipelineLayout(
    context: WebGPUContext,
    label: String,
    layouts: [BindGroupLayoutHandle]
  ) throws(SerenaGPUError) -> PipelineLayoutHandle {
    let created: PipelineLayoutHandle? = withExtendedLifetime(context) {
      let opts: [WGPUBindGroupLayout?] = unsafe layouts.map { unsafe Optional($0.opaque) }
      return opts.withUnsafeBufferPointer { buf in
        unsafe WGPUStringBridge.withStringView(label) { labelView in
          var desc = unsafe WGPUPipelineLayoutDescriptor(
            nextInChain: nil,
            label: labelView,
            bindGroupLayoutCount: buf.count,
            bindGroupLayouts: buf.baseAddress,
            immediateSize: 0
          )
          guard
            let raw = unsafe context.procs.deviceCreatePipelineLayout(context.device.opaque, &desc)
          else {
            return nil
          }
          return unsafe PipelineLayoutHandle(raw)
        }
      }
    }
    guard let created else {
      throw .deviceError("Failed to create PipelineLayout \(label)")
    }
    return created
  }

  static func createLinearSampler(
    context: WebGPUContext
  ) throws(SerenaGPUError) -> SamplerHandle {
    let created: SamplerHandle? = withExtendedLifetime(context) {
      unsafe WGPUStringBridge.withStringView("serena.sampler.linear") { labelView in
        var desc = unsafe WGPUSamplerDescriptor(
          nextInChain: nil,
          label: labelView,
          addressModeU: WGPUAddressMode_ClampToEdge,
          addressModeV: WGPUAddressMode_ClampToEdge,
          addressModeW: WGPUAddressMode_ClampToEdge,
          magFilter: WGPUFilterMode_Linear,
          minFilter: WGPUFilterMode_Linear,
          mipmapFilter: WGPUMipmapFilterMode_Nearest,
          lodMinClamp: 0.0,
          lodMaxClamp: 32.0,
          compare: WGPUCompareFunction_Undefined,
          maxAnisotropy: 1
        )
        guard let raw = unsafe context.procs.deviceCreateSampler(context.device.opaque, &desc)
        else {
          return nil
        }
        return unsafe SamplerHandle(raw)
      }
    }
    guard let created else {
      throw .deviceError("Failed to create linear sampler")
    }
    return created
  }
}
