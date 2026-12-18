internal import CWebGPU
internal import SerenaCore
internal import SerenaRender

/// `@safe` owned `WGPUBuffer` handle released deterministically in `deinit`.
@safe
internal final class OwnedGPUBuffer: GPUAllocation {
  let owner: GPUResourceOwner
  var gpuBytes: GPUMemoryBytes { GPUMemoryBytes(buffers: UInt64(size)) }
  let context: WebGPUContext
  let buffer: BufferHandle
  let size: Int
  let usage: WGPUBufferUsage

  init(
    context: WebGPUContext,
    owner: GPUResourceOwner,
    label: String,
    size: Int,
    usage: WGPUBufferUsage
  ) throws(SerenaGPUError) {
    guard size >= 0 && size <= Int.max - 3 else {
      throw .deviceError("Invalid WGPUBuffer size: \(size)")
    }
    let alignedSize = max(((size + 3) / 4) * 4, 16)
    let created: BufferHandle? = withExtendedLifetime(context) {
      unsafe WGPUStringBridge.withStringView(label) { labelView in
        var desc = unsafe WGPUBufferDescriptor(
          nextInChain: nil,
          label: labelView,
          usage: usage,
          size: UInt64(alignedSize),
          mappedAtCreation: wgpuFalse
        )
        guard let raw = unsafe context.procs.deviceCreateBuffer(context.device.opaque, &desc)
        else {
          return nil
        }
        return unsafe BufferHandle(raw)
      }
    }
    guard let created else {
      throw .deviceError("Failed to allocate WGPUBuffer \(label) (\(alignedSize) bytes)")
    }
    self.context = context
    self.buffer = created
    self.size = alignedSize
    self.usage = usage
    self.owner = owner
    owner.allocate(gpuBytes)
  }

  func write(offset: Int = 0, bytes: RawSpan) {
    let count = bytes.byteCount
    guard count > 0, offset >= 0, count <= size, offset <= size - count else { return }
    withExtendedLifetime(context) {
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        unsafe context.procs.queueWriteBuffer(
          context.queue.opaque, buffer.opaque, UInt64(offset), base, count)
      }
    }
  }

  deinit {
    defer { owner.release(gpuBytes) }
    withExtendedLifetime(context) {
      unsafe context.procs.bufferRelease(buffer.opaque)
    }
  }
}

/// `@safe` owned `WGPUTexture` + default `WGPUTextureView` released deterministically in `deinit`.
@safe
internal final class OwnedGPUTexture: GPUTextureAllocation {
  let owner: GPUResourceOwner
  let gpuBytes: GPUMemoryBytes
  let context: WebGPUContext
  let texture: TextureHandle
  let view: TextureViewHandle
  let width: Int
  let height: Int
  let format: WGPUTextureFormat

  init(
    context: WebGPUContext, owner: GPUResourceOwner, external: TextureHandle,
    view: TextureViewHandle, descriptor: ExternalTextureDescriptor
  ) {
    self.context = context
    self.owner = owner
    self.texture = external
    self.view = view
    self.width = descriptor.width
    self.height = descriptor.height
    self.format = descriptor.pixelFormat.webGPU
    self.gpuBytes = GPUMemoryBytes(
      textures: UInt64(width * height * descriptor.pixelFormat.bytesPerPixel))
    owner.allocate(gpuBytes)
  }

  init(
    context: WebGPUContext,
    owner: GPUResourceOwner,
    label: String,
    width: Int,
    height: Int,
    format: WGPUTextureFormat,
    usage: WGPUTextureUsage
  ) throws(SerenaGPUError) {
    let maxDim = context.maxTextureDimension2D
    guard width >= 1 && height >= 1 && width <= maxDim && height <= maxDim else {
      throw .deviceError(
        "WGPUTexture \(label) dimensions out of bounds: \(width)x\(height) (max \(maxDim))")
    }
    let bpp: UInt64
    switch format {
    case WGPUTextureFormat_R8Unorm: bpp = 1
    case WGPUTextureFormat_RGBA8Unorm, WGPUTextureFormat_RGBA8UnormSrgb: bpp = 4
    case WGPUTextureFormat_BGRA8Unorm, WGPUTextureFormat_BGRA8UnormSrgb: bpp = 4
    case WGPUTextureFormat_RGBA16Float: bpp = 8
    case WGPUTextureFormat_RGBA32Uint: bpp = 16
    default: throw .deviceError("Unknown texture footprint for format \(format.rawValue)")
    }
    let createdTex: TextureHandle? = withExtendedLifetime(context) {
      unsafe WGPUStringBridge.withStringView(label) { labelView in
        var desc = unsafe WGPUTextureDescriptor(
          nextInChain: nil,
          label: labelView,
          usage: usage,
          dimension: WGPUTextureDimension_2D,
          size: WGPUExtent3D(width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1),
          format: format,
          mipLevelCount: 1,
          sampleCount: 1,
          viewFormatCount: 0,
          viewFormats: nil
        )
        guard let raw = unsafe context.procs.deviceCreateTexture(context.device.opaque, &desc)
        else {
          return nil
        }
        return unsafe TextureHandle(raw)
      }
    }
    guard let createdTex else {
      throw .deviceError("Failed to create WGPUTexture \(label) (\(width)x\(height))")
    }
    let createdView: TextureViewHandle? = withExtendedLifetime(context) {
      guard let raw = unsafe context.procs.textureCreateView(createdTex.opaque, nil) else {
        return nil
      }
      return unsafe TextureViewHandle(raw)
    }
    guard let createdView else {
      withExtendedLifetime(context) {
        unsafe context.procs.textureRelease(createdTex.opaque)
      }
      throw .deviceError("Failed to create WGPUTextureView \(label)")
    }
    self.context = context
    self.texture = createdTex
    self.view = createdView
    self.width = width
    self.height = height
    self.format = format
    self.owner = owner
    self.gpuBytes = GPUMemoryBytes(textures: UInt64(width) * UInt64(height) * bpp)
    owner.allocate(gpuBytes)
  }

  deinit {
    defer { owner.release(gpuBytes) }
    withExtendedLifetime(context) {
      unsafe context.procs.textureViewRelease(view.opaque)
      unsafe context.procs.textureRelease(texture.opaque)
    }
  }
}

/// `@safe` owned `WGPUBindGroup` handle released deterministically in `deinit`.
@safe
internal struct OwnedBindGroup: ~Copyable, Sendable {
  let context: WebGPUContext
  let bindGroup: BindGroupHandle

  deinit {
    withExtendedLifetime(context) {
      unsafe context.procs.bindGroupRelease(bindGroup.opaque)
    }
  }
}

/// The renderer owns every group until submission and validation finish, including when
/// encoding throws. Only empty storage survives a frame, up to 1,024 slots
/// (16 KiB of owner payload on 64-bit hosts).
internal struct FrameBindGroups: ~Copyable {
  static let retentionLimit = 1_024
  private var groups = UniqueArray<OwnedBindGroup>()

  var count: Int { groups.count }
  var capacity: Int { groups.capacity }

  mutating func store(_ group: consuming OwnedBindGroup) -> BindGroupHandle {
    let handle = group.bindGroup
    groups.append(group)
    return handle
  }

  mutating func endFrame() {
    if groups.capacity > Self.retentionLimit {
      groups = UniqueArray()
    } else {
      groups.removeAll()
    }
  }
}

internal struct UniformSlice: Sendable {
  let buffer: BufferHandle
  let offset: UInt64
  let size: UInt64
}

/// Chunked 256-byte-aligned uniform ring guaranteeing stable `WGPUBuffer` addresses across all
/// passes recorded into a single frame's command buffer without ever invalidating earlier bind
/// groups.
@safe
internal final class FrameUniformArena {
  static let alignment = 256
  static let initialChunkBytes = 65_536

  let context: WebGPUContext
  let owner: GPUResourceOwner
  private(set) var chunks: [OwnedGPUBuffer] = []
  private var currentChunkIndex: Int = 0
  private var cursor: Int = 0

  init(context: WebGPUContext, owner: GPUResourceOwner) throws(SerenaGPUError) {
    self.context = context
    self.owner = owner
    let initial = try OwnedGPUBuffer(
      context: context, owner: owner,
      label: "serena.buf.uniformArena.0",
      size: Self.initialChunkBytes,
      usage: WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst
    )
    self.chunks = [initial]
  }

  func reset() {
    if chunks.count > 1, let largest = chunks.max(by: { $0.size < $1.size }) {
      chunks = [largest]
    }
    currentChunkIndex = 0
    cursor = 0
  }

  func write<T: BitwiseCopyable>(_ value: T) throws(SerenaGPUError) -> UniformSlice {
    let rawSize = MemoryLayout<T>.size
    let paddedSize = max(((rawSize + 15) / 16) * 16, 16)
    var bytes = [UInt8](repeating: 0, count: paddedSize)
    var copy = value
    withUnsafeBytes(of: &copy) { raw in
      for i in 0..<rawSize {
        bytes[i] = unsafe raw[i]
      }
    }
    return try writeBytes(bytes)
  }

  func writeBytes(_ bytes: [UInt8]) throws(SerenaGPUError) -> UniformSlice {
    let bindingSize = max(((bytes.count + 15) / 16) * 16, 16)
    let slotBytes = ((bindingSize + Self.alignment - 1) / Self.alignment) * Self.alignment
    if cursor + slotBytes > chunks[currentChunkIndex].size {
      let nextSize = max(chunks[currentChunkIndex].size * 2, slotBytes * 4)
      let fresh = try OwnedGPUBuffer(
        context: context, owner: owner,
        label: "serena.buf.uniformArena.\(chunks.count)",
        size: nextSize,
        usage: WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst
      )
      chunks.append(fresh)
      currentChunkIndex = chunks.count - 1
      cursor = 0
    }
    let offset = cursor
    let chunk = chunks[currentChunkIndex]
    if bytes.count == bindingSize {
      chunk.write(offset: offset, bytes: bytes.span.bytes)
    } else {
      var padded = bytes
      padded.append(contentsOf: repeatElement(UInt8(0), count: bindingSize - bytes.count))
      chunk.write(offset: offset, bytes: padded.span.bytes)
    }
    cursor += slotBytes
    return UniformSlice(buffer: chunk.buffer, offset: UInt64(offset), size: UInt64(bindingSize))
  }
}
