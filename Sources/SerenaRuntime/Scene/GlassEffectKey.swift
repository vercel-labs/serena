import SerenaLayout

/// A namespaced effect identity. Preserve the concrete type and equality of arbitrary
/// user IDs, including types whose hashes or printable descriptions collide.
package final class GlassEffectKey: Hashable, Sendable {
  internal let namespace: UInt64
  private let value: any Hashable & Sendable
  private let typeID: ObjectIdentifier
  private let hash: Int

  package init<ID: Hashable & Sendable>(namespace: UInt64, id: ID) {
    self.namespace = namespace
    self.value = id
    self.typeID = ObjectIdentifier(ID.self)
    self.hash = id.hashValue
  }

  package static func == (lhs: GlassEffectKey, rhs: GlassEffectKey) -> Bool {
    if lhs === rhs { return true }
    guard lhs.namespace == rhs.namespace, lhs.typeID == rhs.typeID, lhs.hash == rhs.hash
    else { return false }
    func matches<T: Hashable>(_ value: T) -> Bool { (rhs.value as? T) == value }
    return matches(lhs.value)
  }

  package func hash(into hasher: inout Hasher) {
    hasher.combine(namespace)
    hasher.combine(typeID)
    hasher.combine(hash)
  }
}

package enum GlassTransitionMode: UInt8, BitwiseCopyable, Hashable, Sendable {
  case matchedGeometry
  case materialize
  case identity
}

package enum GlassShapeKind: UInt8, BitwiseCopyable, Hashable, Sendable {
  case capsule
  case circle
  case rectangle
  case roundedRect
  case other
}

extension GlassShapeKind {
  internal func bounds(in rect: LayoutRect) -> LayoutRect {
    guard self == .circle else { return rect }
    let side = min(rect.width, rect.height)
    return LayoutRect(
      x: rect.x + (rect.width - side) * 0.5, y: rect.y + (rect.height - side) * 0.5,
      width: side, height: side
    )
  }

  internal func radii(in bounds: SIMD4<Float>, signedLike radius: Float) -> SIMD4<Float> {
    let r = min(bounds.z, bounds.w) * 0.5
    return SIMD4(repeating: self == .capsule && radius < 0 ? -r : r)
  }
}
