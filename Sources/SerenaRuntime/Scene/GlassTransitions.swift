import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

extension NodeEffectSpec {
  /// A presence track keeps exiting glass and its children alive. The transaction supplies
  /// the curve in each direction. With no animation the endpoint is reached immediately.
  internal var glassPresence: Transition {
    guard usesGlassPresence else { return .identity }
    let absent = TransitionEndpoint(opacity: 0, curve: .instant, hasExplicitCurve: false)
    return Transition(enter: absent, exit: absent)
  }

  internal var usesGlassPresence: Bool {
    kind == .liquidGlass && glassContainerID != nil && glassTransition != .identity
  }
}

/// Bind a neighbor at a commit boundary, then sample both shapes from the same motion clock.
/// Only glass in an active transition requires per-frame lookups. Members persist across
/// incremental commits where a stationary sibling can be absent from the delta.
internal struct GlassTransitions {
  private enum Match {
    case neighbor(NodeID, GlassShapeKind)
    case replacement(Frame, container: NodeID?, key: GlassEffectKey?)
    case superseded
  }

  private var members: Set<NodeID> = []
  private var matches: [NodeID: Match] = [:]

  internal mutating func update(_ payload: PresentedNodePayload) {
    if payload.visual.effectSpec?.usesGlassPresence == true {
      members.insert(payload.nodeID)
    } else {
      remove(payload.nodeID)
    }
  }

  internal mutating func remove(_ id: NodeID) {
    guard !members.isEmpty, members.remove(id) != nil else { return }
    matches.removeValue(forKey: id)
  }

  internal mutating func reconcile(payloads: PayloadTable, motion: borrowing MotionScene) {
    if motion.reducedMotion {
      matches.removeAll(keepingCapacity: true)
      return
    }
    guard members.count > 1 || !matches.isEmpty else { return }
    for id in members {
      guard let phase = motion.phase(of: id.motionID), phase != .present,
        let payload = payloads[id], let spec = payload.visual.effectSpec,
        spec.glassTransition == .matchedGeometry
      else {
        if !matches.isEmpty { matches.removeValue(forKey: id) }
        continue
      }
      // A replacement can outlive the source node's exit track. Its frozen handoff
      // geometry belongs to the entering surface until the entrance settles.
      switch matches[id] {
      case .replacement(_, let container, let key)
      where phase == .entering && container == spec.glassContainerID && key == spec.glassEffectID:
        continue
      case .superseded where phase == .exiting:
        continue
      default:
        matches.removeValue(forKey: id)
      }
      if let match = closest(
        to: payload, spec: spec, phase: phase, payloads: payloads, motion: motion
      ) {
        if let frame = match.replacement {
          matches[id] = .replacement(
            frame, container: spec.glassContainerID, key: spec.glassEffectID)
          matches[match.id] = .superseded
        } else if let shape = payloads[match.id]?.visual.effectSpec?.glassShape {
          matches[id] = .neighbor(match.id, shape)
        }
      }
    }
  }

  /// Test insertion in destination layout and removal in the outgoing layout. When the
  /// same named shape moves to a different structural path, keep one continuous surface.
  private func closest(
    to payload: PresentedNodePayload, spec: NodeEffectSpec, phase: PresencePhase,
    payloads: PayloadTable, motion: borrowing MotionScene
  ) -> (id: NodeID, replacement: Frame?)? {
    let origin = Frame(payload, shape: spec.glassShape)
    var nearest: NodeID?
    var minimum = Double(spec.glassContainerSpacing)
    var replacement: (NodeID, Frame)?
    for peer in members where peer != payload.nodeID {
      guard let other = payloads[peer], let otherSpec = other.visual.effectSpec,
        otherSpec.glassContainerID == spec.glassContainerID,
        otherSpec.glassEffectID?.namespace == spec.glassEffectID?.namespace,
        otherSpec.glassUnionID == spec.glassUnionID
      else { continue }
      let peerPhase = motion.phase(of: peer.motionID)
      if phase == .entering, peerPhase == .exiting || peerPhase == nil, spec.glassEffectID != nil,
        otherSpec.glassEffectID == spec.glassEffectID,
        otherSpec.glassTransition == .matchedGeometry,
        replacement == nil || peer.rawValue < (replacement?.0.rawValue ?? .max)
      {
        let frame =
          motion.presentedNode(id: peer.motionID).map {
            Frame($0, shape: otherSpec.glassShape)
          } ?? Frame(other, shape: otherSpec.glassShape)
        replacement = (peer, frame)
        continue
      }
      guard peerPhase == .present, spec.style == otherSpec.style else { continue }
      let anchor: Frame
      if phase == .exiting, let old = motion.presentedNode(id: peer.motionID) {
        anchor = Frame(old, shape: otherSpec.glassShape)
      } else {
        anchor = Frame(other, shape: otherSpec.glassShape)
      }
      let distance = origin.distance(to: anchor)
      if distance < minimum
        || (distance == minimum && (nearest == nil || peer.rawValue < (nearest?.rawValue ?? .max)))
      {
        minimum = distance
        nearest = peer
      }
    }
    if let replacement { return replacement }
    return nearest.map { ($0, nil) }
  }

  /// Keep the matched glass fully opaque so it can blend in the container's optical pass.
  /// The foreground fades independently. An unpaired surface materializes in place.
  internal func resolve(
    _ node: inout PresentedNode, payload: PresentedNodePayload, motion: borrowing MotionScene
  ) -> Bool {
    guard node.phase != .present, let match = matches[payload.nodeID] else { return true }
    let source: Frame
    switch match {
    case .superseded: return false
    case .replacement(let frame, _, _): source = frame
    case .neighbor(let peer, let shape):
      guard let anchor = motion.presentedNode(id: peer.motionID) else { return true }
      source = Frame(anchor, shape: shape)
    }
    let progress = node.revealProgress
    let fraction = Float(1 - progress)
    let destination = Frame(node, shape: payload.visual.effectSpec?.glassShape)
    let bounds = destination.rect.simd + (source.rect.simd - destination.rect.simd) * fraction
    let shift = (source.center - destination.center) * fraction
    let origin = SIMD2(bounds.x, bounds.y) - SIMD2(Float(node.offset.x), Float(node.offset.y))
    guard origin.x.isFinite, origin.y.isFinite, bounds.z.isFinite, bounds.w.isFinite,
      shift.x.isFinite, shift.y.isFinite
    else { return true }
    node.rect = LayoutRect(x: origin.x, y: origin.y, width: bounds.z, height: bounds.w)
    node.transitionOffset += SIMD2(Double(shift.x), Double(shift.y))
    node.cornerRadii = source.interpolatedRadii(to: destination, progress: progress)
    node.opacity = progress > 0 ? node.opacity / progress : Double(payload.visual.opacity)
    return true
  }

  /// A non-nil fade identifies a matched shape whose bounds and radii are already resolved.
  internal func contentFade(for id: NodeID, presentation: PresentedNode) -> Float? {
    guard presentation.phase != .present, let match = matches[id] else { return nil }
    if case .neighbor = match { return Float(presentation.revealProgress) }
    return 1
  }
}

extension GlassTransitions {
  private struct Frame {
    let rect: LayoutRect
    let radii: SIMD4<Double>
    let radius: Double
    var center: SIMD2<Float> { rect.origin + rect.size * 0.5 }

    init(_ payload: PresentedNodePayload, shape: GlassShapeKind) {
      let r = payload.visual.cornerRadii
      self.init(
        rect: payload.layoutRect, offset: payload.visual.offset,
        radii: SIMD4(Double(r.x), Double(r.y), Double(r.z), Double(r.w)), shape: shape
      )
    }

    init(_ presented: PresentedNode, shape: GlassShapeKind?) {
      self.init(
        rect: presented.rect, offset: SIMD2(Float(presented.offset.x), Float(presented.offset.y)),
        radii: presented.cornerRadii, shape: shape
      )
    }

    private init(
      rect: LayoutRect, offset: SIMD2<Float>, radii: SIMD4<Double>, shape: GlassShapeKind?
    ) {
      var bounds = shape?.bounds(in: rect) ?? rect
      bounds.x += offset.x
      bounds.y += offset.y
      self.rect = bounds
      let half = Double(min(bounds.width, bounds.height)) * 0.5
      if shape == .capsule || shape == .circle {
        self.radii = SIMD4(repeating: shape == .capsule && radii.x < 0 ? -half : half)
      } else {
        self.radii = radii.clamped(
          lowerBound: SIMD4(repeating: -half), upperBound: SIMD4(repeating: half))
      }
      self.radius = abs(self.radii.x)
    }

    /// A negative radius selects a continuous corner, so only its magnitude interpolates.
    func interpolatedRadii(to target: Frame, progress: Double) -> SIMD4<Double> {
      var result = SIMD4<Double>.zero
      for i in 0..<4 {
        let a = radii[i]
        let b = target.radii[i]
        let magnitude = abs(a) * (1 - progress) + abs(b) * progress
        let continuous = (progress < 0.5 || b == 0) && a != 0 ? a < 0 : b < 0
        result[i] = continuous ? -magnitude : magnitude
      }
      return result
    }

    /// Euclidean gap between rounded boxes. Measure their inset rectangles and subtract
    /// the two corner radii so diagonally adjacent circles don't match too early.
    func distance(to peer: Frame) -> Double {
      let r = radius + peer.radius
      func gap(_ a: Float, _ b: Float, _ w: Float, _ h: Float) -> Double {
        let d = Double(b) - Double(a)
        return max(0, max(d - Double(w), -d - Double(h)) + r)
      }
      let x = gap(rect.x, peer.rect.x, rect.width, peer.rect.width)
      let y = gap(rect.y, peer.rect.y, rect.height, peer.rect.height)
      return max(0, (x * x + y * y).squareRoot() - r)
    }
  }
}
