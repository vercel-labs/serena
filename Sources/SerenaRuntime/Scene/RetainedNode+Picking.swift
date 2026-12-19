package import SerenaCore
package import SerenaLayout

/// Paint-order hit-test entry in logical viewport points.
package struct HitEntry: Sendable, Equatable {
  package var nodeID: NodeID
  package var key: String?
  package var role: String
  package var label: String?
  package var rect: LayoutRect
  package var clipRect: LayoutRect
  package var instanceRange: Range<Int>
  package var provenance: SourceProvenance
  package var transform: HitTransform
  package var ancestorClips: [HitClip]
  internal let isSticky: Bool

  package init(
    nodeID: NodeID,
    key: String? = nil,
    role: String = "view",
    label: String? = nil,
    rect: LayoutRect,
    clipRect: LayoutRect,
    instanceRange: Range<Int>,
    provenance: SourceProvenance,
    transform: HitTransform = .identity,
    ancestorClips: [HitClip] = [],
    isSticky: Bool = false
  ) {
    self.nodeID = nodeID
    self.key = key
    self.role = role
    self.label = label
    self.rect = rect
    self.clipRect = clipRect
    self.instanceRange = instanceRange
    self.provenance = provenance
    self.transform = transform
    self.ancestorClips = ancestorClips
    self.isSticky = isSticky
  }

  /// Returns `true` when `point` (in viewport logical points) falls within this node's
  /// inverse-transformed `rect`, `clipRect`, and every enclosing ancestor clip.
  package func contains(_ point: SIMD2<Float>) -> Bool {
    guard point.x.isFinite && point.y.isFinite else {
      return false
    }
    if transform.isIdentity && ancestorClips.isEmpty {
      return Self.rectContains(rect, point: point) && Self.rectContains(clipRect, point: point)
    }
    for ancestor in ancestorClips {
      let ancPoint: SIMD2<Float>
      if ancestor.transform.isIdentity {
        ancPoint = point
      } else if let inv = ancestor.transform.inverse {
        ancPoint = inv.apply(to: point)
      } else {
        return false
      }
      guard ancPoint.x.isFinite && ancPoint.y.isFinite,
        Self.rectContains(ancestor.rect, point: ancPoint)
      else {
        return false
      }
    }
    let localPoint: SIMD2<Float>
    if transform.isIdentity {
      localPoint = point
    } else if let inv = transform.inverse {
      localPoint = inv.apply(to: point)
    } else {
      return false
    }
    guard localPoint.x.isFinite && localPoint.y.isFinite else {
      return false
    }
    return Self.rectContains(rect, point: localPoint)
      && Self.rectContains(clipRect, point: localPoint)
  }

  private static func rectContains(_ r: LayoutRect, point: SIMD2<Float>) -> Bool {
    guard r.width > 0 && r.height > 0 else {
      return false
    }
    return point.x >= r.x && point.x < (r.x + r.width)
      && point.y >= r.y && point.y < (r.y + r.height)
  }
}

/// Single hit entry inside a top-to-bottom `PickResult` stack.
package struct PickHit: Sendable, Equatable {
  package let nodeID: NodeID
  package let key: String?
  package let role: String
  package let label: String?
  package let provenance: SourceProvenance
  package let instanceIndices: Range<Int>
  package let rect: LayoutRect
  package let transform: HitTransform

  /// A hit-testable pin covers the scrolled content behind it.
  package let isSticky: Bool

  package init(_ entry: HitEntry) {
    isSticky = entry.isSticky
    nodeID = entry.nodeID
    key = entry.key
    role = entry.role
    label = entry.label
    provenance = entry.provenance
    instanceIndices = entry.instanceRange
    rect = entry.rect
    transform = entry.transform
  }
}

/// Ordered top-to-bottom pixel-to-provenance hit stack at a logical `(x, y)` point.
package struct PickResult: Sendable, Equatable {
  package let point: SIMD2<Float>
  /// Frontmost (last-painted) hit first.
  package let hits: [PickHit]

  package init(point: SIMD2<Float>, hits: [PickHit]) {
    self.point = point
    self.hits = hits
  }

  package var isEmpty: Bool { hits.isEmpty }
  package var topHit: PickHit? { hits.first }
  package var nodeID: NodeID? { hits.first?.nodeID }
  package var key: String? { hits.first?.key }
  package var provenance: SourceProvenance? { hits.first?.provenance }
  package var instanceIndices: Range<Int>? { hits.first?.instanceIndices }
  package var rect: LayoutRect? { hits.first?.rect }
}

/// Structured `@AppActor` node summary with resolved layout rect and `SourceProvenance`.
package struct RuntimeNodeSnapshot: Sendable, Equatable {
  package let nodeID: NodeID
  package let layoutNodeID: LayoutNodeID
  package let key: String?
  package let role: String
  package let label: String?
  package let text: String?
  package let rect: LayoutRect
  package let provenance: SourceProvenance
  package let scrollEnabled: Bool
  package let children: [RuntimeNodeSnapshot]

  package init(
    nodeID: NodeID,
    layoutNodeID: LayoutNodeID,
    key: String?,
    role: String,
    label: String?,
    text: String?,
    rect: LayoutRect,
    provenance: SourceProvenance,
    scrollEnabled: Bool,
    children: [RuntimeNodeSnapshot]
  ) {
    self.nodeID = nodeID
    self.layoutNodeID = layoutNodeID
    self.key = key
    self.role = role
    self.label = label
    self.text = text
    self.rect = rect
    self.provenance = provenance
    self.scrollEnabled = scrollEnabled
    self.children = children
  }
}
