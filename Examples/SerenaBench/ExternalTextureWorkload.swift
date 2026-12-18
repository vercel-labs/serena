private import SerenaCore
internal import SerenaRender
private import SerenaRuntime
private import SerenaUI
private import Synchronization

/// The registration and layout stay fixed. Each measured tick publishes, wakes the mounted
/// consumer and re-encodes the clipped quad at a new scroll position.
internal final class ExternalTextureWorkload {
  private final class Counter: Sendable {
    let wakes = Atomic<UInt64>(0)
  }

  let id: ExternalTextureID
  private let image: ResolvedNodeImage
  private let wakes = Counter()

  init() {
    let descriptor = ExternalTextureDescriptor(width: 256, height: 256, pixelFormat: .bgra8Unorm)
    let fallback = RGBA8Framebuffer(width: 256, height: 256, clear: .white)
    guard
      let id = try? ExternalTextureRegistry.shared.register(
        descriptor: descriptor, fallback: { fallback }),
      let stream = ExternalTextureRegistry.shared.texture(id)
    else { preconditionFailure("External texture benchmark registration failed") }
    let view = ExternalTextureView(id: id)
    guard
      let image = ResolvedNodeImage(
        texture: view.id, contentMode: view.contentMode, nearest: view.nearest)
    else { preconditionFailure("Unresolved external texture benchmark image") }
    self.id = id
    self.image = image
    _ = stream.wake.add { [wakes] in _ = wakes.wakes.wrappingAdd(1, ordering: .relaxed) }
  }

  deinit {
    ExternalTextureRegistry.shared.unregister(id: id)
  }

  func encode(scrollY: Float, into instances: inout UniqueArray<GPUInstance>) {
    ExternalTextureRegistry.shared.publish(id: id)
    image.emit(
      rectPx: SIMD4(8, 64 - scrollY, 256, 256), radiiPx: SIMD4(repeating: 8),
      clipPx: SIMD4(0, 0, 300, 240), clipFade: .zero, opacity: 0.9, into: &instances)
    let range = (instances.count - 1)..<instances.count
    precondition(instances[range.lowerBound].externalTextureID == id)
    var draws = 0
    PinnedSpanPlanner.forEachDraw(instances: instances.span, range: range) { draw, kind in
      precondition(draw == range && kind == nil)
      draws += 1
    }
    precondition(draws == 1)
    precondition(wakes.wakes.load(ordering: .relaxed) > 0)
  }
}
