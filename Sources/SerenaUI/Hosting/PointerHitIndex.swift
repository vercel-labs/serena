internal import SerenaA11y
internal import SerenaCore
internal import SerenaRuntime

/// The renderer drops visually hidden nodes and subtrees opting out of hit testing. A painted
/// accessibility decoration can still track the pointer and an explicit shortcut can still
/// receive a click. Keyboard focus and semantic actions require an exposed node.
internal struct PointerHitIndex {
  private struct Route {
    let parent: SemanticNodeID?
    let hidden: Bool
  }

  let scope: SemanticNodeID?
  let floatingScope: SemanticNodeID?
  private let routes: [SemanticNodeID: Route]
  private let focusRoutes: [SemanticNodeID: Route]

  init(tree: SemanticTree, scope: SemanticNodeID?, floatingScope: SemanticNodeID? = nil) {
    self.scope = scope
    self.floatingScope = floatingScope
    focusRoutes = Self.index(tree, from: scope)
    if let floatingScope {
      routes = Self.index(tree, from: floatingScope)
    } else {
      routes = focusRoutes
    }
  }

  private static func index(
    _ tree: SemanticTree, from scope: SemanticNodeID?
  ) -> [SemanticNodeID: Route] {
    if let scope, !tree.isInteractive(scope) { return [:] }
    var routes: [SemanticNodeID: Route] = [:]
    if scope == nil { routes.reserveCapacity(tree.nodes.count) }
    var path: [SemanticNodeID] = []
    var hiddenDepth = Int.max
    tree.traversePreOrder(from: scope, skipDisabledSubtrees: true) { node, depth in
      path.removeLast(path.count - depth)
      if depth <= hiddenDepth {
        hiddenDepth = node.states.contains(.hidden) ? depth : Int.max
      }
      routes[node.id] = Route(parent: path.last, hidden: hiddenDepth != Int.max)
      path.append(node.id)
    }
    return routes
  }

  func allowsSemanticAction(_ id: SemanticNodeID) -> Bool {
    focusRoutes[id]?.hidden == false || (floatingScope != nil && routes[id]?.hidden == false)
  }

  func allowsPointer(_ id: SemanticNodeID) -> Bool {
    routes[id] != nil
  }

  func filter(_ hits: [PickHit], tree: SemanticTree) -> [PickHit] {
    var result: [PickHit] = []
    result.reserveCapacity(hits.count)
    var occluder: SemanticNodeID?
    for hit in hits {
      let id = SemanticNodeID(hit.nodeID.rawValue)
      guard let node = tree.node(for: id) else { continue }
      // A decoration or pinned header covers its siblings. Keep its frontmost children
      // and let events bubble to ancestors, including the enclosing scroll view.
      if let occluder, !isAncestor(id, of: occluder) { continue }
      guard let route = routes[id] else { break }
      if route.hidden || hit.isSticky { occluder = id }
      result.append(hit)
      // The panel and its backdrop are siblings. A hit inside the panel must not dismiss it.
      if node.isModalScope || (floatingScope != nil && route.parent == floatingScope) { break }
    }
    return result
  }

  private func isAncestor(_ candidate: SemanticNodeID, of id: SemanticNodeID) -> Bool {
    var cursor = routes[id]?.parent
    while let current = cursor {
      if current == candidate { return true }
      cursor = routes[current]?.parent
    }
    return false
  }
}

extension CommitTableIndex {
  /// Share routes across hits until either the semantic snapshot or a scope changes.
  internal func pointerRoutes(in tree: SemanticTree) -> PointerHitIndex {
    let scope = focusState.activeScopeID
    if let pointerIndex, pointerIndex.scope == scope,
      pointerIndex.floatingScope == floatingPointerScope
    {
      return pointerIndex
    }
    let index = PointerHitIndex(tree: tree, scope: scope, floatingScope: floatingPointerScope)
    pointerIndex = index
    return index
  }

  internal func allowsPointer(
    _ id: SemanticNodeID, session: AppSession, subtreeCache: SubtreeCacheStore
  ) -> Bool {
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    return pointerRoutes(in: tree).allowsPointer(id)
  }
}
