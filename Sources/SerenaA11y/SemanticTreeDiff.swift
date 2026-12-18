private import SerenaLayout

/// Reachable, visible nodes with a cycle-free child list and matching focus state.
/// A virtualized row can keep its logical focus while absent from this projection.
package struct SemanticTreeProjection: Sendable {
  package let nodes: [SemanticNodeID: SemanticNode]
  package let rootID: SemanticNodeID
  package let focusedID: SemanticNodeID?

  package init(_ tree: SemanticTree) {
    let nodes = Self.canonicalReachableNodes(in: tree)
    self.nodes = nodes
    self.rootID = tree.rootID
    self.focusedID = tree.focusedID.flatMap { nodes[$0]?.id }
  }

  private struct WalkFrame {
    let id: SemanticNodeID
    var nextChildIndex: Int
    var cleanChildren: [SemanticNodeID]
  }

  /// Iterative cycle-safe pre-order spanning-tree projection of reachable nodes.
  private static func canonicalReachableNodes(
    in tree: SemanticTree
  ) -> [SemanticNodeID: SemanticNode] {
    guard let root = tree.nodes[tree.rootID], !root.states.contains(.hidden) else {
      // Native consumers require a root even when the entire app surface is hidden.
      return [tree.rootID: SemanticNode(id: tree.rootID, role: .window)]
    }
    var visited: Set<SemanticNodeID> = [tree.rootID]
    var stack: [WalkFrame] = [WalkFrame(id: tree.rootID, nextChildIndex: 0, cleanChildren: [])]
    var result: [SemanticNodeID: SemanticNode] = [:]
    result.reserveCapacity(tree.nodes.count)

    while !stack.isEmpty {
      let topIdx = stack.count - 1
      let currentID = stack[topIdx].id
      guard let rawNode = tree.nodes[currentID] else {
        stack.removeLast()
        continue
      }
      if stack[topIdx].nextChildIndex < rawNode.children.count {
        let childID = rawNode.children[stack[topIdx].nextChildIndex]
        stack[topIdx].nextChildIndex += 1
        if let child = tree.nodes[childID], !child.states.contains(.hidden),
          visited.insert(childID).inserted
        {
          stack[topIdx].cleanChildren.append(childID)
          stack.append(WalkFrame(id: childID, nextChildIndex: 0, cleanChildren: []))
        }
      } else {
        let finished = stack.removeLast()
        var canonical = rawNode
        canonical.children = finished.cleanChildren
        canonical.states =
          tree.focusedID == rawNode.id
          ? rawNode.states.union(.focused)
          : rawNode.states.subtracting(.focused)
        result[currentID] = canonical
      }
    }
    return result
  }
}

/// Minimal deterministic delta between two `SemanticTree` snapshots.
///
/// Diffing operates strictly over reachable nodes from `rootID` with deduplicated, cycle-free
/// spanning-tree children, bit-aware `NaN`/`-0.0` bounds comparison, and synchronized `.focused`
/// states so focus changes emit minimal updates for both old and new focused nodes.
package struct SemanticTreeDiff: Sendable, Equatable {
  package let added: [SemanticNode]
  package let updated: [SemanticNode]
  package let removed: [SemanticNodeID]
  package let rootChanged: Bool
  package let oldRootID: SemanticNodeID?
  package let newRootID: SemanticNodeID
  package let focusChanged: Bool
  package let oldFocusedID: SemanticNodeID?
  package let newFocusedID: SemanticNodeID?

  /// Whether no reachable nodes, root ID, or focus changed between snapshots.
  package var isEmpty: Bool {
    added.isEmpty && updated.isEmpty && removed.isEmpty && !rootChanged && !focusChanged
  }

  /// A consumer can invalidate an unchanged node when its own derived children change.
  package static func diff(
    from previous: SemanticTreeProjection?, to next: SemanticTreeProjection,
    additionalChange: (SemanticNodeID) -> Bool = { _ in false }
  ) -> Self {
    let before = previous?.nodes ?? [:]
    var added: [SemanticNode] = []
    var updated: [SemanticNode] = []
    if previous == nil { added.reserveCapacity(next.nodes.count) }

    for (id, node) in next.nodes {
      guard let previousNode = before[id] else {
        added.append(node)
        continue
      }
      if !nodesEqual(previousNode, node) || additionalChange(id) {
        updated.append(node)
      }
    }

    added.sort { $0.id < $1.id }
    updated.sort { $0.id < $1.id }
    let removed = before.keys.filter { next.nodes[$0] == nil }.sorted()
    return Self(
      added: added,
      updated: updated,
      removed: removed,
      rootChanged: previous?.rootID != next.rootID,
      oldRootID: previous?.rootID,
      newRootID: next.rootID,
      focusChanged: previous?.focusedID != next.focusedID,
      oldFocusedID: previous?.focusedID,
      newFocusedID: next.focusedID
    )
  }

  private static func normalizedFloatBits(_ value: Float) -> UInt32 {
    if value.isNaN { return Float.nan.bitPattern }
    if value == 0.0 { return Float(0.0).bitPattern }
    return value.bitPattern
  }

  private static func boundsEqual(_ lhs: LayoutRect, _ rhs: LayoutRect) -> Bool {
    normalizedFloatBits(lhs.x) == normalizedFloatBits(rhs.x)
      && normalizedFloatBits(lhs.y) == normalizedFloatBits(rhs.y)
      && normalizedFloatBits(lhs.width) == normalizedFloatBits(rhs.width)
      && normalizedFloatBits(lhs.height) == normalizedFloatBits(rhs.height)
  }

  private static func valuesEqual(_ lhs: SemanticNode, _ rhs: SemanticNode) -> Bool {
    // Selection and layout refer to UTF-8 offsets. Canonically equivalent spellings
    // can move those offsets even when Swift considers the strings equal.
    if lhs.textSelection != nil, let a = lhs.value, let b = rhs.value {
      return a.utf8.elementsEqual(b.utf8)
    }
    return lhs.value == rhs.value
  }

  private static func nodesEqual(_ lhs: SemanticNode, _ rhs: SemanticNode) -> Bool {
    lhs.id == rhs.id
      && lhs.key == rhs.key
      && lhs.role == rhs.role
      && lhs.label == rhs.label
      && lhs.description == rhs.description
      && boundsEqual(lhs.bounds, rhs.bounds)
      && lhs.states == rhs.states
      && lhs.supportedActions == rhs.supportedActions
      && lhs.liveRegion == rhs.liveRegion
      && lhs.setIndex == rhs.setIndex
      && lhs.setSize == rhs.setSize
      && lhs.textSelection == rhs.textSelection
      && valuesEqual(lhs, rhs)
      && lhs.textLayout == rhs.textLayout
      && lhs.provenance == rhs.provenance
      && lhs.children == rhs.children
  }
}
