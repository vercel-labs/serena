internal import CWebGPU

internal let wgpuFalse: WGPUBool = 0
internal let wgpuTrue: WGPUBool = 1

internal enum InstanceTag {}
internal enum AdapterTag {}
internal enum DeviceTag {}
internal enum QueueTag {}
internal enum BufferTag {}
internal enum TextureTag {}
internal enum TextureViewTag {}
internal enum SamplerTag {}
internal enum ShaderModuleTag {}
internal enum BindGroupLayoutTag {}
internal enum PipelineLayoutTag {}
internal enum BindGroupTag {}
internal enum RenderPipelineTag {}
internal enum CommandEncoderTag {}
internal enum CommandBufferTag {}
internal enum RenderPassEncoderTag {}
internal enum SurfaceTag {}

/// Zero-cost `@safe` phantom-typed wrapper around an opaque `webgpu.h` C handle (`OpaquePointer`).
///
/// Keeps all handle storage, collections, and Swift value passing memory-safe while isolating
/// raw `OpaquePointer` bridging strictly to C FFI call sites.
@safe
internal struct WGPUHandle<Tag>: BitwiseCopyable, @unchecked Sendable, Equatable, Hashable {
  private let raw: OpaquePointer

  @unsafe
  init(_ raw: OpaquePointer) {
    unsafe self.raw = unsafe raw
  }

  @unsafe
  var opaque: OpaquePointer {
    unsafe raw
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    unsafe lhs.raw == rhs.raw
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(UInt(bitPattern: unsafe raw))
  }
}

internal typealias InstanceHandle = WGPUHandle<InstanceTag>
internal typealias AdapterHandle = WGPUHandle<AdapterTag>
internal typealias DeviceHandle = WGPUHandle<DeviceTag>
internal typealias QueueHandle = WGPUHandle<QueueTag>
internal typealias BufferHandle = WGPUHandle<BufferTag>
internal typealias TextureHandle = WGPUHandle<TextureTag>
internal typealias TextureViewHandle = WGPUHandle<TextureViewTag>
internal typealias SamplerHandle = WGPUHandle<SamplerTag>
internal typealias ShaderModuleHandle = WGPUHandle<ShaderModuleTag>
internal typealias BindGroupLayoutHandle = WGPUHandle<BindGroupLayoutTag>
internal typealias PipelineLayoutHandle = WGPUHandle<PipelineLayoutTag>
internal typealias BindGroupHandle = WGPUHandle<BindGroupTag>
internal typealias RenderPipelineHandle = WGPUHandle<RenderPipelineTag>
internal typealias CommandEncoderHandle = WGPUHandle<CommandEncoderTag>
internal typealias CommandBufferHandle = WGPUHandle<CommandBufferTag>
internal typealias RenderPassEncoderHandle = WGPUHandle<RenderPassEncoderTag>
internal typealias SurfaceHandle = WGPUHandle<SurfaceTag>

/// `@safe` helpers for bridging Swift `String` values to and from `WGPUStringView`.
@safe
internal enum WGPUStringBridge {
  static var empty: WGPUStringView {
    unsafe WGPUStringView(data: nil, length: 0)
  }

  static func withStringView<R>(_ string: String, _ body: (WGPUStringView) throws -> R) rethrows
    -> R
  {
    let utf8Count = string.utf8.count
    return try string.withCString { cStr in
      let view = unsafe WGPUStringView(data: cStr, length: utf8Count)
      return try unsafe body(view)
    }
  }

  static func toSwiftString(_ view: WGPUStringView) -> String {
    guard let ptr = unsafe view.data else { return "" }
    let rawLength = unsafe view.length
    if UInt(bitPattern: rawLength) == UInt.max {
      return unsafe String(cString: ptr)
    }
    guard rawLength > 0 else { return "" }
    return unsafe ptr.withMemoryRebound(to: UInt8.self, capacity: rawLength) { u8Ptr in
      let buf = unsafe UnsafeBufferPointer(start: u8Ptr, count: rawLength)
      return unsafe String(decoding: buf, as: UTF8.self)
    }
  }

  internal static func decodeForTesting(_ string: String?, useStrlenSentinel: Bool) -> String {
    guard let string else {
      let len = useStrlenSentinel ? Int(bitPattern: UInt.max) : 0
      return unsafe toSwiftString(WGPUStringView(data: nil, length: len))
    }
    return string.withCString { cStr in
      let len = useStrlenSentinel ? Int(bitPattern: UInt.max) : string.utf8.count
      return unsafe toSwiftString(WGPUStringView(data: cStr, length: len))
    }
  }
}
