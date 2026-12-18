internal import CWebGPU
internal import SerenaRender

/// A source owns the code behind its symbols. It must supply the exact C signatures declared
/// by the WebGPU headers and keep addresses valid for the lifetime of the source.
internal protocol WebGPUSymbolSource: Sendable {
  var path: String { get }

  @unsafe
  func symbolPointer(named name: String) -> UnsafeMutableRawPointer?
}

internal struct WebGPUMissingSymbol: Error, Equatable {
  let library: String
  let symbol: String
}

extension WebGPUSymbolSource {
  /// The destination type must be the C function pointer type for this exact name.
  @unsafe
  fileprivate func optional<T>(_ name: String) -> T? {
    guard let raw = unsafe symbolPointer(named: name) else { return nil }
    return unsafe unsafeBitCast(raw, to: T.self)
  }

  @unsafe
  fileprivate func require<T>(_ name: String) throws(WebGPUMissingSymbol) -> T {
    guard let proc: T = unsafe optional(name) else {
      throw WebGPUMissingSymbol(library: path, symbol: name)
    }
    return proc
  }
}

/// A complete WebGPU procedure table owns the native code it calls. A context retains
/// this provider through the release of its last handle, including failed initialization.
@safe
internal final class WebGPUProvider: Sendable {
  private let source: any WebGPUSymbolSource
  let kind: WebGPUBackendKind
  var path: String { source.path }
  let textureImport: TextureImport?

  // Instance & extensions
  let createInstance: WGPUProcCreateInstance
  let instanceRelease: WGPUProcInstanceRelease
  let instanceRequestAdapter: WGPUProcInstanceRequestAdapter
  let instanceProcessEvents: WGPUProcInstanceProcessEvents
  let devicePoll: SerenaWGPUProcDevicePoll
  let setLogLevel: SerenaWGPUProcSetLogLevel?

  // Adapter
  let adapterGetInfo: WGPUProcAdapterGetInfo
  let adapterInfoFreeMembers: WGPUProcAdapterInfoFreeMembers
  let adapterGetLimits: WGPUProcAdapterGetLimits
  let adapterHasFeature: WGPUProcAdapterHasFeature
  let adapterRequestDevice: WGPUProcAdapterRequestDevice
  let adapterRelease: WGPUProcAdapterRelease

  // Device
  let deviceGetQueue: WGPUProcDeviceGetQueue
  let deviceGetLimits: WGPUProcDeviceGetLimits
  let deviceHasFeature: WGPUProcDeviceHasFeature
  let devicePushErrorScope: WGPUProcDevicePushErrorScope
  let devicePopErrorScope: WGPUProcDevicePopErrorScope
  let deviceCreateShaderModule: WGPUProcDeviceCreateShaderModule
  let deviceCreateBindGroupLayout: WGPUProcDeviceCreateBindGroupLayout
  let deviceCreatePipelineLayout: WGPUProcDeviceCreatePipelineLayout
  let deviceCreateRenderPipeline: WGPUProcDeviceCreateRenderPipeline
  let deviceCreateBuffer: WGPUProcDeviceCreateBuffer
  let deviceCreateTexture: WGPUProcDeviceCreateTexture
  let deviceCreateSampler: WGPUProcDeviceCreateSampler
  let deviceCreateBindGroup: WGPUProcDeviceCreateBindGroup
  let deviceCreateCommandEncoder: WGPUProcDeviceCreateCommandEncoder
  let deviceRelease: WGPUProcDeviceRelease

  // Queue
  let queueSubmit: WGPUProcQueueSubmit
  let queueWriteBuffer: WGPUProcQueueWriteBuffer
  let queueWriteTexture: WGPUProcQueueWriteTexture
  let queueRelease: WGPUProcQueueRelease

  // Buffer
  let bufferMapAsync: WGPUProcBufferMapAsync
  let bufferGetConstMappedRange: WGPUProcBufferGetConstMappedRange
  let bufferUnmap: WGPUProcBufferUnmap
  let bufferRelease: WGPUProcBufferRelease

  // Texture / View / Sampler
  let textureCreateView: WGPUProcTextureCreateView
  let textureRelease: WGPUProcTextureRelease
  let textureViewRelease: WGPUProcTextureViewRelease
  let samplerRelease: WGPUProcSamplerRelease

  // Pipeline / BindGroup / ShaderModule
  let shaderModuleRelease: WGPUProcShaderModuleRelease
  let bindGroupLayoutRelease: WGPUProcBindGroupLayoutRelease
  let pipelineLayoutRelease: WGPUProcPipelineLayoutRelease
  let bindGroupRelease: WGPUProcBindGroupRelease
  let renderPipelineRelease: WGPUProcRenderPipelineRelease

  // CommandEncoder / RenderPassEncoder / CommandBuffer
  let commandEncoderBeginRenderPass: WGPUProcCommandEncoderBeginRenderPass
  let commandEncoderCopyTextureToBuffer: WGPUProcCommandEncoderCopyTextureToBuffer
  let commandEncoderCopyTextureToTexture: WGPUProcCommandEncoderCopyTextureToTexture
  let commandEncoderFinish: WGPUProcCommandEncoderFinish
  let commandEncoderRelease: WGPUProcCommandEncoderRelease
  let commandBufferRelease: WGPUProcCommandBufferRelease
  let renderPassEncoderSetPipeline: WGPUProcRenderPassEncoderSetPipeline
  let renderPassEncoderSetBindGroup: WGPUProcRenderPassEncoderSetBindGroup
  let renderPassEncoderSetVertexBuffer: WGPUProcRenderPassEncoderSetVertexBuffer
  let renderPassEncoderSetScissorRect: WGPUProcRenderPassEncoderSetScissorRect
  let renderPassEncoderSetViewport: WGPUProcRenderPassEncoderSetViewport
  let renderPassEncoderDraw: WGPUProcRenderPassEncoderDraw
  let renderPassEncoderEnd: WGPUProcRenderPassEncoderEnd
  let renderPassEncoderRelease: WGPUProcRenderPassEncoderRelease

  let surface: Surface

  init(source: any WebGPUSymbolSource, kind: WebGPUBackendKind) throws(WebGPUMissingSymbol) {
    self.source = source
    self.kind = kind
    unsafe createInstance = try unsafe source.require("wgpuCreateInstance")
    unsafe instanceRelease = try unsafe source.require("wgpuInstanceRelease")
    unsafe instanceRequestAdapter = try unsafe source.require("wgpuInstanceRequestAdapter")
    unsafe instanceProcessEvents = try unsafe source.require("wgpuInstanceProcessEvents")
    unsafe devicePoll = try unsafe source.require("wgpuDevicePoll")
    setLogLevel = unsafe source.optional("wgpuSetLogLevel")
    unsafe adapterGetInfo = try unsafe source.require("wgpuAdapterGetInfo")
    unsafe adapterInfoFreeMembers = try unsafe source.require("wgpuAdapterInfoFreeMembers")
    unsafe adapterGetLimits = try unsafe source.require("wgpuAdapterGetLimits")
    unsafe adapterHasFeature = try unsafe source.require("wgpuAdapterHasFeature")
    unsafe adapterRequestDevice = try unsafe source.require("wgpuAdapterRequestDevice")
    unsafe adapterRelease = try unsafe source.require("wgpuAdapterRelease")
    unsafe deviceGetQueue = try unsafe source.require("wgpuDeviceGetQueue")
    unsafe deviceGetLimits = try unsafe source.require("wgpuDeviceGetLimits")
    unsafe deviceHasFeature = try unsafe source.require("wgpuDeviceHasFeature")
    unsafe devicePushErrorScope = try unsafe source.require("wgpuDevicePushErrorScope")
    unsafe devicePopErrorScope = try unsafe source.require("wgpuDevicePopErrorScope")
    unsafe deviceCreateShaderModule = try unsafe source.require("wgpuDeviceCreateShaderModule")
    unsafe deviceCreateBindGroupLayout = try unsafe source.require(
      "wgpuDeviceCreateBindGroupLayout")
    unsafe deviceCreatePipelineLayout = try unsafe source.require("wgpuDeviceCreatePipelineLayout")
    unsafe deviceCreateRenderPipeline = try unsafe source.require("wgpuDeviceCreateRenderPipeline")
    unsafe deviceCreateBuffer = try unsafe source.require("wgpuDeviceCreateBuffer")
    unsafe deviceCreateTexture = try unsafe source.require("wgpuDeviceCreateTexture")
    unsafe deviceCreateSampler = try unsafe source.require("wgpuDeviceCreateSampler")
    unsafe deviceCreateBindGroup = try unsafe source.require("wgpuDeviceCreateBindGroup")
    unsafe deviceCreateCommandEncoder = try unsafe source.require("wgpuDeviceCreateCommandEncoder")
    unsafe deviceRelease = try unsafe source.require("wgpuDeviceRelease")
    unsafe queueSubmit = try unsafe source.require("wgpuQueueSubmit")
    unsafe queueWriteBuffer = try unsafe source.require("wgpuQueueWriteBuffer")
    unsafe queueWriteTexture = try unsafe source.require("wgpuQueueWriteTexture")
    unsafe queueRelease = try unsafe source.require("wgpuQueueRelease")
    unsafe bufferMapAsync = try unsafe source.require("wgpuBufferMapAsync")
    unsafe bufferGetConstMappedRange = try unsafe source.require("wgpuBufferGetConstMappedRange")
    unsafe bufferUnmap = try unsafe source.require("wgpuBufferUnmap")
    unsafe bufferRelease = try unsafe source.require("wgpuBufferRelease")
    unsafe textureCreateView = try unsafe source.require("wgpuTextureCreateView")
    unsafe textureRelease = try unsafe source.require("wgpuTextureRelease")
    unsafe textureViewRelease = try unsafe source.require("wgpuTextureViewRelease")
    unsafe samplerRelease = try unsafe source.require("wgpuSamplerRelease")
    unsafe shaderModuleRelease = try unsafe source.require("wgpuShaderModuleRelease")
    unsafe bindGroupLayoutRelease = try unsafe source.require("wgpuBindGroupLayoutRelease")
    unsafe pipelineLayoutRelease = try unsafe source.require("wgpuPipelineLayoutRelease")
    unsafe bindGroupRelease = try unsafe source.require("wgpuBindGroupRelease")
    unsafe renderPipelineRelease = try unsafe source.require("wgpuRenderPipelineRelease")
    unsafe commandEncoderBeginRenderPass = try unsafe source.require(
      "wgpuCommandEncoderBeginRenderPass")
    unsafe commandEncoderCopyTextureToBuffer =
      try unsafe source.require("wgpuCommandEncoderCopyTextureToBuffer")
    unsafe commandEncoderCopyTextureToTexture =
      try unsafe source.require("wgpuCommandEncoderCopyTextureToTexture")
    unsafe commandEncoderFinish = try unsafe source.require("wgpuCommandEncoderFinish")
    unsafe commandEncoderRelease = try unsafe source.require("wgpuCommandEncoderRelease")
    unsafe commandBufferRelease = try unsafe source.require("wgpuCommandBufferRelease")
    unsafe renderPassEncoderSetPipeline = try unsafe source.require(
      "wgpuRenderPassEncoderSetPipeline")
    unsafe renderPassEncoderSetBindGroup = try unsafe source.require(
      "wgpuRenderPassEncoderSetBindGroup")
    unsafe renderPassEncoderSetVertexBuffer =
      try unsafe source.require("wgpuRenderPassEncoderSetVertexBuffer")
    unsafe renderPassEncoderSetScissorRect =
      try unsafe source.require("wgpuRenderPassEncoderSetScissorRect")
    unsafe renderPassEncoderSetViewport = try unsafe source.require(
      "wgpuRenderPassEncoderSetViewport")
    unsafe renderPassEncoderDraw = try unsafe source.require("wgpuRenderPassEncoderDraw")
    unsafe renderPassEncoderEnd = try unsafe source.require("wgpuRenderPassEncoderEnd")
    unsafe renderPassEncoderRelease = try unsafe source.require("wgpuRenderPassEncoderRelease")
    surface = try Surface.load(source)
    textureImport = try? TextureImport.load(source)
  }

  @safe
  struct Surface: Sendable {
    let create: WGPUProcInstanceCreateSurface
    let getCapabilities: WGPUProcSurfaceGetCapabilities
    let freeCapabilities: WGPUProcSurfaceCapabilitiesFreeMembers
    let configure: WGPUProcSurfaceConfigure
    let unconfigure: WGPUProcSurfaceUnconfigure
    let getCurrentTexture: WGPUProcSurfaceGetCurrentTexture
    let present: WGPUProcSurfacePresent
    let release: WGPUProcSurfaceRelease

    fileprivate static func load(_ source: any WebGPUSymbolSource) throws(WebGPUMissingSymbol)
      -> Self
    {
      try unsafe Self(
        create: source.require("wgpuInstanceCreateSurface"),
        getCapabilities: source.require("wgpuSurfaceGetCapabilities"),
        freeCapabilities: source.require("wgpuSurfaceCapabilitiesFreeMembers"),
        configure: source.require("wgpuSurfaceConfigure"),
        unconfigure: source.require("wgpuSurfaceUnconfigure"),
        getCurrentTexture: source.require("wgpuSurfaceGetCurrentTexture"),
        present: source.require("wgpuSurfacePresent"),
        release: source.require("wgpuSurfaceRelease")
      )
    }
  }

  /// Importing producer-owned textures requires all metadata queries and a retain operation.
  @safe
  struct TextureImport: Sendable {
    let addRef: WGPUProcTextureAddRef
    let width: WGPUProcTextureGetWidth
    let height: WGPUProcTextureGetHeight
    let format: WGPUProcTextureGetFormat
    let dimension: WGPUProcTextureGetDimension
    let layers: WGPUProcTextureGetDepthOrArrayLayers
    let samples: WGPUProcTextureGetSampleCount
    let usage: WGPUProcTextureGetUsage

    fileprivate static func load(_ source: any WebGPUSymbolSource) throws(WebGPUMissingSymbol)
      -> Self
    {
      try unsafe Self(
        addRef: source.require("wgpuTextureAddRef"),
        width: source.require("wgpuTextureGetWidth"),
        height: source.require("wgpuTextureGetHeight"),
        format: source.require("wgpuTextureGetFormat"),
        dimension: source.require("wgpuTextureGetDimension"),
        layers: source.require("wgpuTextureGetDepthOrArrayLayers"),
        samples: source.require("wgpuTextureGetSampleCount"),
        usage: source.require("wgpuTextureGetUsage")
      )
    }
  }
}
