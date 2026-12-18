internal import CWebGPU
internal import SerenaCore
public import SerenaRender

/// The rendering window's active WebGPU device and queue. Both addresses are borrowed and
/// remain valid only for the handle's lifetime. Never destroy or release these objects.
@safe
public final class ExternalWebGPUDeviceHandle: Sendable {
  private let context: WebGPUContext
  private let owner: GPUResourceOwner
  public let descriptor: ExternalTextureDescriptor

  internal init(
    context: WebGPUContext, owner: GPUResourceOwner, descriptor: ExternalTextureDescriptor
  ) {
    self.context = context
    self.owner = owner
    self.descriptor = descriptor
  }

  /// Borrowed WGPUDevice. Use the same wgpu-native binary as the renderer.
  public var deviceAddress: UInt { UInt(bitPattern: unsafe context.device.opaque) }

  /// Borrowed WGPUQueue. Submit producer work here before calling publish(id:).
  public var queueAddress: UInt { UInt(bitPattern: unsafe context.queue.opaque) }

  /// Creates a sampleable render attachment suitable for writeTexture and custom render passes.
  public func makeTexture() throws(ExternalTextureError) -> ExternalWebGPUTextureHandle {
    guard
      let texture = try? OwnedGPUTexture(
        context: context, owner: owner, label: "serena.external",
        width: descriptor.width, height: descriptor.height, format: descriptor.pixelFormat.webGPU,
        usage: WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding
          | WGPUTextureUsage_CopyDst)
    else { throw .deviceUnavailable }
    return ExternalWebGPUTextureHandle(texture, descriptor: descriptor)
  }

  /// Retains a borrowed WGPUTexture and creates a view on this device.
  ///
  /// The caller guarantees a live texture from this exact device and wgpu-native library.
  /// It must remain undestroyed while registered and through completion of GPU reads.
  /// Matching single-sample 2D dimensions, format and TextureBinding usage are required.
  /// Include CopyDst if the producer will use writeTexture(bytes:).
  @unsafe
  public func importTexture(retaining address: UInt) throws(ExternalTextureError)
    -> ExternalWebGPUTextureHandle
  {
    guard let raw = unsafe OpaquePointer(bitPattern: address) else {
      throw .incompatibleTexture
    }
    let handle = unsafe TextureHandle(raw)
    guard let queries = context.procs.textureImport,
      let usage = compatibleUsage(handle, queries: queries),
      let view = unsafe context.procs.textureCreateView(raw, nil)
    else { throw .incompatibleTexture }
    unsafe queries.addRef(raw)
    let texture = OwnedGPUTexture(
      context: context, owner: owner, external: handle, view: unsafe TextureViewHandle(view),
      descriptor: descriptor)
    return ExternalWebGPUTextureHandle(
      texture, descriptor: descriptor, writable: usage & WGPUTextureUsage_CopyDst != 0)
  }

  private func compatibleUsage(
    _ texture: TextureHandle, queries: WebGPUProvider.TextureImport
  ) -> WGPUTextureUsage? {
    let flags = unsafe queries.usage(texture.opaque)
    guard
      unsafe queries.width(texture.opaque) == descriptor.width
        && queries.height(texture.opaque) == descriptor.height
        && queries.format(texture.opaque) == descriptor.pixelFormat.webGPU
        && queries.dimension(texture.opaque) == WGPUTextureDimension_2D
        && queries.layers(texture.opaque) == 1 && queries.samples(texture.opaque) == 1
        && flags & WGPUTextureUsage_TextureBinding != 0
    else { return nil }
    return flags
  }
}

/// Owns a same-device WebGPU texture and a sampleable view. Release producer references when
/// closing a window or replacing a stream. Command submissions independently retain their reads.
@safe
public final class ExternalWebGPUTextureHandle: Sendable {
  internal let resource: OwnedGPUTexture
  public let descriptor: ExternalTextureDescriptor

  private let writable: Bool

  fileprivate init(
    _ resource: OwnedGPUTexture, descriptor: ExternalTextureDescriptor, writable: Bool = true
  ) {
    self.writable = writable
    self.resource = resource
    self.descriptor = descriptor
  }

  /// Borrowed WGPUTexture. Keep the Swift handle alive and never drop or destroy this reference.
  public var textureAddress: UInt { UInt(bitPattern: unsafe resource.texture.opaque) }

  /// Borrowed WGPUTextureView valid for the lifetime of this handle.
  public var viewAddress: UInt { UInt(bitPattern: unsafe resource.view.opaque) }

  /// Enqueues tightly packed bytes in descriptor pixel order, followed by publish(id:) by the
  /// producer when the whole frame is ready. RGBA16Float uses four half-floats per pixel.
  public func writeTexture(bytes: [UInt8]) throws(ExternalTextureError) {
    let row = descriptor.width * descriptor.pixelFormat.bytesPerPixel
    guard writable, bytes.count == row * descriptor.height else { throw .invalidUpload }
    WebGPUResourcePool.writeTexture2D(
      context: resource.context, texture: resource.texture, width: descriptor.width,
      height: descriptor.height, bytesPerRow: row, bytes: bytes)
  }
}

private final class WebGPUProducer: ExternalTextureResource {
  let make: @Sendable (ExternalWebGPUDeviceHandle) -> ExternalWebGPUTextureHandle?

  init(_ make: @escaping @Sendable (ExternalWebGPUDeviceHandle) -> ExternalWebGPUTextureHandle?) {
    self.make = make
  }

  func retire() {}
}

extension ExternalTextureRegistry {
  /// Creates the producer binding lazily on each rendering device. The closure may run again
  /// after a window is hidden or remounted. Return nil to select the optional CPU fallback.
  public func register(
    descriptor: ExternalTextureDescriptor, fallback: ExternalTextureFallback? = nil,
    webGPU: @escaping @Sendable (ExternalWebGPUDeviceHandle) -> ExternalWebGPUTextureHandle?
  ) throws(ExternalTextureError) -> ExternalTextureID {
    try descriptor.validate()
    return insert(descriptor: descriptor, resource: WebGPUProducer(webGPU), fallback: fallback)
  }
}

extension ExternalTextureDescriptor.PixelFormat {
  internal var webGPU: WGPUTextureFormat {
    switch self {
    case .bgra8Unorm: WGPUTextureFormat_BGRA8Unorm
    case .bgra8UnormSRGB: WGPUTextureFormat_BGRA8UnormSrgb
    case .rgba8Unorm: WGPUTextureFormat_RGBA8Unorm
    case .rgba8UnormSRGB: WGPUTextureFormat_RGBA8UnormSrgb
    case .rgba16Float: WGPUTextureFormat_RGBA16Float
    }
  }
}

extension WebGPUResourcePool {
  internal struct ExternalImage {
    var generation: UInt64
    let texture: OwnedGPUTexture?
    let producer: Bool
  }

  var externalImages: GPUExternalImages<OwnedGPUTexture> {
    var images = GPUExternalImages<OwnedGPUTexture>()
    for image in external.values {
      if let texture = image.texture { images.append(texture) }
    }
    return images
  }

  func prepareExternalImages(_ instances: Span<GPUInstance>, effects: EffectFrame)
    throws(SerenaGPUError)
  {
    externalGeneration &+= 1
    try effects.visitTextures(in: instances) { id throws(SerenaGPUError) in
      guard external[id]?.generation != externalGeneration
      else { return }
      let previous = external[id]
      // Mark the attempt before calling either provider. A failed frame stays transparent
      // across every occurrence of this ID and never samples a prior successful upload.
      external[id] = ExternalImage(generation: externalGeneration, texture: nil, producer: false)
      guard let entry = ExternalTextureRegistry.shared.texture(id) else { return }
      let d = entry.descriptor
      guard d.width <= context.maxTextureDimension2D, d.height <= context.maxTextureDimension2D
      else { return }
      if let previous, previous.producer {
        external[id] = ExternalImage(
          generation: externalGeneration, texture: previous.texture, producer: true)
        return
      }
      if let source = entry.resource as? WebGPUProducer,
        let handle = source.make(
          ExternalWebGPUDeviceHandle(context: context, owner: owner, descriptor: d)),
        handle.descriptor == d, handle.resource.context === context
      {
        external[id] = ExternalImage(
          generation: externalGeneration, texture: handle.resource, producer: true)
      } else if let image = entry.fallbackFrame() {
        let target: OwnedGPUTexture
        if let existing = previous?.texture {
          target = existing
        } else {
          target = try OwnedGPUTexture(
            context: context, owner: owner, label: "serena.external.fallback",
            width: image.width, height: image.height,
            format: d.pixelFormat.hardwareSRGB
              ? WGPUTextureFormat_RGBA8UnormSrgb
              : WGPUTextureFormat_RGBA8Unorm,
            usage: WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst)
        }
        Self.writeTexture2D(
          context: context, texture: target.texture, width: image.width,
          height: image.height, bytesPerRow: image.width * 4, bytes: image.bytes)
        external[id] = ExternalImage(
          generation: externalGeneration, texture: target, producer: false)
      }
    }
    for (id, item) in external where item.generation != externalGeneration { external[id] = nil }
  }
}
