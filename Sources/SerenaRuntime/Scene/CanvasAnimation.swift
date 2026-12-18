internal import SerenaCore
internal import SerenaMotion

/// The app supplies a value snapshot and a pure geometry builder. Origin and sampled
/// primitives belong to each renderer, so a cached descriptor can feed independent scenes.
package final class CanvasAnimation: Sendable, Equatable {
  package typealias Frame = (primitives: [CanvasPrimitive], clip: [CanvasPrimitive]?)
  internal let type: ObjectIdentifier
  internal let target: [Double]
  internal let generation: UInt64
  internal let draw: @RenderActor @Sendable ([Double]) -> Frame

  package init(
    type: ObjectIdentifier, target: [Double],
    draw: @escaping @RenderActor @Sendable ([Double]) -> Frame
  ) {
    self.type = type
    self.target = target
    self.draw = draw
    var hash = Hasher()
    hash.combine(type)
    hash.combine(target)
    self.generation = UInt64(truncatingIfNeeded: hash.finalize()) | 1
  }

  package static func == (lhs: CanvasAnimation, rhs: CanvasAnimation) -> Bool {
    lhs === rhs
  }
}

/// A shape and a text leaf are mutually exclusive, so both can use the content transition
/// lane. The existing motion store owns delay, easing, repeats and transaction completions.
@RenderActor
internal final class CanvasTransition {
  let origin: [Double]
  private var lanes: [Double]
  private var lastFrame: (progress: Double, frame: CanvasAnimation.Frame)?

  init(origin: [Double]) {
    self.origin = origin
    lanes = Array(repeating: 0, count: origin.count)
  }

  func clearFrame() { lastFrame = nil }

  func values(toward target: [Double], progress: Double) -> [Double] {
    guard progress.isFinite, progress != 1 else { return target }
    if progress == 0 { return origin }
    for i in origin.indices {
      let result = origin[i] * (1 - progress) + target[i] * progress
      lanes[i] = result.isFinite ? result : target[i]
    }
    return lanes
  }

  func frame(_ animation: CanvasAnimation, progress: Double) -> CanvasAnimation.Frame {
    if let lastFrame, lastFrame.progress == progress { return lastFrame.frame }
    let frame = animation.draw(values(toward: animation.target, progress: progress))
    lastFrame = (progress, frame)
    return frame
  }
}

extension PresentedNodePayload {
  @RenderActor
  internal mutating func sampleCanvas(progress: Double) {
    guard let transition = cold.value?.canvasTransition, let animation = visual.canvasAnimation
    else { return }
    if progress == 1 {
      transition.clearFrame()
      return
    }
    let frame = transition.frame(animation, progress: progress)
    visual.canvasPrimitives = frame.primitives
    if let clip = frame.clip { visual.clipShapePrimitives = clip }
  }
}

extension RetainedSceneTree {
  internal func resolvingCanvas(
    _ payload: PresentedNodePayload, motionScene: borrowing MotionScene
  ) -> PresentedNodePayload {
    let id = payload.nodeID
    guard let next = payload.visual.canvasAnimation,
      let previous = payloadsByID[id], let old = previous.visual.canvasAnimation,
      old.type == next.type, old.target.count == next.target.count
    else { return payload }
    let prior = previous.cold.value?.canvasTransition
    let progress = motionScene.store.value(node: id.motionID, property: .contentTransition) ?? 1
    let origin: [Double]?
    if next.target == old.target {
      origin =
        progress == 1
          && !motionScene.store.isActive(
            node: id.motionID, property: .contentTransition
          ) ? nil : prior?.origin
    } else {
      origin = prior?.values(toward: old.target, progress: progress) ?? old.target
    }
    var updated = payload
    if let origin {
      let transition = CanvasTransition(origin: origin)
      updated.cold.mutate(default: .empty) { $0.canvasTransition = transition }
    }
    return updated
  }
}
