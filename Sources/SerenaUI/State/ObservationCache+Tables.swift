import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaRuntime

/// Combined descriptor, semantic specification, and interactive metadata for one lowered node.
///
/// Rare interactive/lifecycle/layout fields live behind `LoweredNodeExtras?` (`8` bytes inline),
/// and `descriptor.children` stays empty until materialized at commit time so nested subtrees
/// retain only a single `NodeDescriptor` per logical node.
internal struct LoweredNode {
  private static let flagExplicitlyUnfocusable: UInt8 = 1 << 0
  private static let flagFocusEffectSet: UInt8 = 1 << 1
  private static let flagFocusEffectDisabled: UInt8 = 1 << 2
  private static let flagEnvironmentDisabled: UInt8 = 1 << 3
  private static let flagControlFocusTarget: UInt8 = 1 << 4
  private static let flagFieldDecoration: UInt8 = 1 << 5
  private static let flagStyledEditor: UInt8 = 1 << 6

  var descriptor: NodeDescriptor {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var semantic: SemanticNodeSpec {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  private var _extras: LoweredNodeExtras?
  var extras: LoweredNodeExtras? {
    get { _extras }
    set {
      if subtreeCacheID != 0 { subtreeCacheID = 0 }
      _extras = newValue
    }
  }
  var children: [LoweredNode] {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  /// Non-zero monotonic token stamped on untouched `ObservedSubtree` root nodes; automatically
  /// resets to `0` if any field on this `LoweredNode` is mutated after stamping.
  var subtreeCacheID: UInt64 = 0
  private var packedFlags: UInt8 = 0 {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }

  init(
    descriptor: NodeDescriptor,
    semantic: SemanticNodeSpec,
    action: ActionRecord? = nil,
    explicitlyUnfocusable: Bool = false,
    focusEffectDisabledOverride: Bool? = nil,
    children: [LoweredNode] = []
  ) {
    self.descriptor = descriptor
    self.semantic = semantic
    self.children = children
    var flags: UInt8 = 0
    if explicitlyUnfocusable { flags |= Self.flagExplicitlyUnfocusable }
    if let override = focusEffectDisabledOverride {
      flags |= Self.flagFocusEffectSet
      if override { flags |= Self.flagFocusEffectDisabled }
    }
    self.packedFlags = flags
    if let action {
      let ext = LoweredNodeExtras()
      ext.action = action
      self._extras = ext
    } else {
      self._extras = nil
    }
  }

  private mutating func setFlag(_ flag: UInt8, to value: Bool) {
    packedFlags = value ? packedFlags | flag : packedFlags & ~flag
  }

  var explicitlyUnfocusable: Bool {
    get { (packedFlags & Self.flagExplicitlyUnfocusable) != 0 }
    set { setFlag(Self.flagExplicitlyUnfocusable, to: newValue) }
  }

  var isControlFocusTarget: Bool { packedFlags & Self.flagControlFocusTarget != 0 }
  var isFieldDecoration: Bool { packedFlags & Self.flagFieldDecoration != 0 }
  var isStyledEditor: Bool { packedFlags & Self.flagStyledEditor != 0 }

  mutating func markControlFocusTarget() { packedFlags |= Self.flagControlFocusTarget }
  mutating func markFieldDecoration() { packedFlags |= Self.flagFieldDecoration }
  mutating func markStyledEditor() { packedFlags |= Self.flagStyledEditor }

  var environmentDisabled: Bool {
    get { (packedFlags & Self.flagEnvironmentDisabled) != 0 }
    set { setFlag(Self.flagEnvironmentDisabled, to: newValue) }
  }

  var focusEffectDisabledOverride: Bool? {
    get {
      guard (packedFlags & Self.flagFocusEffectSet) != 0 else { return nil }
      return (packedFlags & Self.flagFocusEffectDisabled) != 0
    }
    set {
      setFlag(Self.flagFocusEffectSet, to: newValue != nil)
      setFlag(Self.flagFocusEffectDisabled, to: newValue == true)
    }
  }

  var action: ActionRecord? {
    get { extras?.action }
    set {
      if extras == nil && newValue == nil { return }
      ensureExtras().action = newValue
    }
  }

  var focusRegistrations: [FocusBindingRegistration] {
    get { extras?.focusRegistrations ?? [] }
    set {
      if extras == nil && newValue.isEmpty { return }
      ensureExtras().focusRegistrations = newValue
    }
  }

  var lifecycle: NodeLifecycleSpec? {
    get { extras?.lifecycle }
    set {
      if extras == nil && newValue == nil { return }
      ensureExtras().lifecycle = newValue
    }
  }

  var geometryReaderReport: GeometryReaderReport? {
    get { extras?.geometryReaderReport }
    set {
      if extras == nil && newValue == nil { return }
      ensureExtras().geometryReaderReport = newValue
    }
  }

  var geometryChangeObservers: [GeometryChangeObserver] {
    get { extras?.geometryChangeObservers ?? [] }
    set {
      if extras == nil && newValue.isEmpty { return }
      ensureExtras().geometryChangeObservers = newValue
    }
  }

  var selectionTag: AnyHashable? {
    get { extras?.selectionTag }
    set {
      if extras == nil && newValue == nil { return }
      ensureExtras().selectionTag = newValue
    }
  }

  var maskNodes: [LoweredNode] {
    get { extras?.maskNodes ?? [] }
    set {
      if extras == nil && newValue.isEmpty { return }
      ensureExtras().maskNodes = newValue
    }
  }

  var matchedGeometry: MatchedGeometrySpec? {
    get { extras?.matchedGeometry }
    set {
      if extras == nil && newValue == nil { return }
      ensureExtras().matchedGeometry = newValue
    }
  }

  var reorderContainer: ReorderContainerSpec? {
    get { extras?.reorderContainer }
    set {
      if extras == nil && newValue == nil { return }
      ensureExtras().reorderContainer = newValue
    }
  }

  var listRowStyle: ListRowStyleSpec? {
    get { extras?.listRowStyle }
    set {
      if extras == nil && newValue == nil { return }
      ensureExtras().listRowStyle = newValue
    }
  }

  internal mutating func ensureExtras() -> LoweredNodeExtras {
    if subtreeCacheID != 0 {
      subtreeCacheID = 0
    }
    if _extras == nil {
      let created = LoweredNodeExtras()
      _extras = created
      return created
    }
    if !isKnownUniquelyReferenced(&_extras), let current = _extras {
      _extras = current.copy()
    }
    if let resolved = _extras {
      return resolved
    }
    let created = LoweredNodeExtras()
    _extras = created
    return created
  }

  /// Materializes the recursive `NodeDescriptor` tree for `AppSession`, skipping child expansion
  /// on untouched cached subtrees already retained in `AppSession` (`canSkipSubtree`).
  internal func materializeDescriptor(
    canSkipSubtree: ((NodeID, UInt64) -> Bool)? = nil
  ) -> NodeDescriptor {
    var result = descriptor
    let token = descriptor.cacheToken
    if let canSkipSubtree, token != 0, canSkipSubtree(result.id, token) {
      return result
    }
    if !children.isEmpty {
      result.children = children.map { $0.materializeDescriptor(canSkipSubtree: canSkipSubtree) }
    }
    if let masks = extras?.maskNodes, !masks.isEmpty {
      result.maskDescriptor = masks.map { $0.materializeDescriptor(canSkipSubtree: nil) }
    }
    if token != 0 {
      result.cacheToken = token
    }
    return result
  }
}

/// Lightweight previous-commit token summary retained only to diff unmounted node IDs and keys
/// without pinning full `CachedSubtreeTables` or `LoweredNode` subtrees after cache eviction.
internal struct PreviousSubtreeTableSummary {
  let liveNodeIDs: [NodeID]
  let keys: [(key: String, nodeID: NodeID)]
}

/// Precomputed host lookup tables for one untouched `ObservedSubtree` root `LoweredNode`,
/// sharing `rootNode` directly with `CachedSubtreeEntry` instead of duplicating `SemanticNodeSpec`
/// arrays.
@AppActor
internal final class CachedSubtreeTables {
  let rootNode: LoweredNode
  let liveNodeIDs: [NodeID]
  let actions: [(nodeID: NodeID, action: ActionRecord)]
  let keys: [(key: String, nodeID: NodeID)]
  let focusRegistrations: [(nodeID: NodeID, registrations: [FocusBindingRegistration])]
  let lifecycles: [(nodeID: NodeID, spec: NodeLifecycleSpec)]
  let geometryReaderReports: [(nodeID: NodeID, report: GeometryReaderReport)]
  let geometryChangeObservers: [(nodeID: NodeID, observers: [GeometryChangeObserver])]
  let matchedEntries: [(nodeID: NodeID, spec: MatchedGeometrySpec)]
  let reorderContainers: [(containerID: NodeID, spec: ReorderContainerSpec)]
  let reorderItems: [(containerID: NodeID, nodeID: NodeID)]
  let keyboardShortcuts:
    [(nodeID: NodeID, shortcut: KeyboardShortcut, handler: @AppActor () -> Void)]
  let selectableTextNodeIDs: [NodeID]
  let windowDragRegionNodeIDs: [NodeID]
  let nativeSurfaces: [NativeSurfaceMountEntry]
  let hasFocusableOrModal: Bool

  init(
    rootNode: LoweredNode,
    liveNodeIDs: [NodeID],
    actions: [(nodeID: NodeID, action: ActionRecord)],
    keys: [(key: String, nodeID: NodeID)],
    focusRegistrations: [(nodeID: NodeID, registrations: [FocusBindingRegistration])],
    lifecycles: [(nodeID: NodeID, spec: NodeLifecycleSpec)],
    geometryReaderReports: [(nodeID: NodeID, report: GeometryReaderReport)],
    geometryChangeObservers: [(nodeID: NodeID, observers: [GeometryChangeObserver])],
    matchedEntries: [(nodeID: NodeID, spec: MatchedGeometrySpec)],
    reorderContainers: [(containerID: NodeID, spec: ReorderContainerSpec)],
    reorderItems: [(containerID: NodeID, nodeID: NodeID)],
    keyboardShortcuts:
      [(nodeID: NodeID, shortcut: KeyboardShortcut, handler: @AppActor () -> Void)],
    selectableTextNodeIDs: [NodeID],
    windowDragRegionNodeIDs: [NodeID],
    nativeSurfaces: [NativeSurfaceMountEntry],
    hasFocusableOrModal: Bool
  ) {
    self.rootNode = rootNode
    self.liveNodeIDs = liveNodeIDs
    self.actions = actions
    self.keys = keys
    self.focusRegistrations = focusRegistrations
    self.lifecycles = lifecycles
    self.geometryReaderReports = geometryReaderReports
    self.geometryChangeObservers = geometryChangeObservers
    self.matchedEntries = matchedEntries
    self.reorderContainers = reorderContainers
    self.reorderItems = reorderItems
    self.keyboardShortcuts = keyboardShortcuts
    self.selectableTextNodeIDs = selectableTextNodeIDs
    self.windowDragRegionNodeIDs = windowDragRegionNodeIDs
    self.nativeSurfaces = nativeSurfaces
    self.hasFocusableOrModal = hasFocusableOrModal
  }

  var summary: PreviousSubtreeTableSummary {
    PreviousSubtreeTableSummary(liveNodeIDs: liveNodeIDs, keys: keys)
  }

  static func build(from rootNode: LoweredNode) -> CachedSubtreeTables {
    var acc = Builder()
    var stack: [(node: LoweredNode, isMask: Bool)] = [(rootNode, false)]
    while let current = stack.popLast() {
      if let page = current.node.extras?.inactivePage {
        acc.liveNodeIDs.append(contentsOf: page.liveIDs)
        acc.lifecycles.append(contentsOf: page.lifecycles)
        if !current.isMask { acc.nativeSurfaces.append(contentsOf: page.surfaces) }
        continue
      }
      acc.append(node: current.node, isMask: current.isMask)
      if let masks = current.node.extras?.maskNodes, !masks.isEmpty {
        for maskNode in masks.reversed() {
          stack.append((maskNode, true))
        }
      }
      for child in current.node.children.reversed() {
        stack.append((child, current.isMask))
      }
    }
    return acc.finish(rootNode: rootNode)
  }

  @AppActor
  private struct Builder {
    var liveNodeIDs: [NodeID] = []
    var actions: [(nodeID: NodeID, action: ActionRecord)] = []
    var keys: [(key: String, nodeID: NodeID)] = []
    var focusRegistrations: [(nodeID: NodeID, registrations: [FocusBindingRegistration])] = []
    var lifecycles: [(nodeID: NodeID, spec: NodeLifecycleSpec)] = []
    var geometryReaderReports: [(nodeID: NodeID, report: GeometryReaderReport)] = []
    var geometryChangeObservers: [(nodeID: NodeID, observers: [GeometryChangeObserver])] = []
    var matchedEntries: [(nodeID: NodeID, spec: MatchedGeometrySpec)] = []
    var reorderContainers: [(containerID: NodeID, spec: ReorderContainerSpec)] = []
    var reorderItems: [(containerID: NodeID, nodeID: NodeID)] = []
    var keyboardShortcuts:
      [(nodeID: NodeID, shortcut: KeyboardShortcut, handler: @AppActor () -> Void)] = []
    var selectableTextNodeIDs: [NodeID] = []
    var windowDragRegionNodeIDs: [NodeID] = []
    var nativeSurfaces: [NativeSurfaceMountEntry] = []
    var hasFocusableOrModal = false

    mutating func append(node: LoweredNode, isMask: Bool) {
      let id = node.descriptor.id
      liveNodeIDs.append(id)
      if !isMask {
        let sem = node.semantic
        if sem.states.contains(.focusable) || sem.states.contains(.modal) {
          hasFocusableOrModal = true
        }
      }
      if let ext = node.extras {
        appendExtras(ext, node: node, id: id, isMask: isMask)
      }
      if let key = node.descriptor.key { keys.append((key: key, nodeID: id)) }
      if let semKey = node.semantic.key { keys.append((key: semKey, nodeID: id)) }
    }

    private mutating func appendExtras(
      _ ext: LoweredNodeExtras,
      node: LoweredNode,
      id: NodeID,
      isMask: Bool
    ) {
      if let action = ext.action {
        actions.append((nodeID: id, action: action))
        if action.isTextSelectable && !action.disabled {
          selectableTextNodeIDs.append(id)
        }
        if action.isWindowDragRegion && !isMask && !node.semantic.states.contains(.hidden)
          && node.descriptor.style.display != .none && !node.descriptor.visual.isVisuallyHidden
        {
          windowDragRegionNodeIDs.append(id)
        }
        if !action.textLinkRanges.isEmpty && !action.disabled {
          hasFocusableOrModal = true
        }
        if let reorderItem = action.reorderItem {
          reorderItems.append((containerID: reorderItem.containerID, nodeID: id))
        }
        if !action.disabled, let shortcut = action.keyboardShortcut,
          let handler =
            action.primaryActivationHandler
            ?? CachedSubtreeTables.firstDescendantPressAction(in: node)
        {
          keyboardShortcuts.append((nodeID: id, shortcut: shortcut, handler: handler))
        }
      }
      if !ext.focusRegistrations.isEmpty {
        focusRegistrations.append((nodeID: id, registrations: ext.focusRegistrations))
      }
      if let lifecycle = ext.lifecycle { lifecycles.append((nodeID: id, spec: lifecycle)) }
      if let report = ext.geometryReaderReport {
        geometryReaderReports.append((nodeID: id, report: report))
      }
      if !ext.geometryChangeObservers.isEmpty {
        geometryChangeObservers.append((nodeID: id, observers: ext.geometryChangeObservers))
      }
      if let matched = ext.matchedGeometry { matchedEntries.append((nodeID: id, spec: matched)) }
      if let reorderContainer = ext.reorderContainer {
        reorderContainers.append(
          (containerID: reorderContainer.containerID, spec: reorderContainer)
        )
      }
      if let nativeSurface = ext.nativeSurface, !isMask {
        nativeSurfaces.append(nativeSurface)
      }
    }

    func finish(rootNode: LoweredNode) -> CachedSubtreeTables {
      CachedSubtreeTables(
        rootNode: rootNode,
        liveNodeIDs: liveNodeIDs, actions: actions, keys: keys,
        focusRegistrations: focusRegistrations, lifecycles: lifecycles,
        geometryReaderReports: geometryReaderReports,
        geometryChangeObservers: geometryChangeObservers, matchedEntries: matchedEntries,
        reorderContainers: reorderContainers, reorderItems: reorderItems,
        keyboardShortcuts: keyboardShortcuts, selectableTextNodeIDs: selectableTextNodeIDs,
        windowDragRegionNodeIDs: windowDragRegionNodeIDs,
        nativeSurfaces: nativeSurfaces, hasFocusableOrModal: hasFocusableOrModal
      )
    }
  }

  internal static func firstDescendantPressAction(
    in root: LoweredNode
  ) -> (@AppActor () -> Void)? {
    var stack = Array(root.children.reversed())
    while let node = stack.popLast() {
      if node.extras?.inactivePage != nil { continue }
      if let onPress = node.action?.onPress, node.action?.disabled != true {
        return onPress
      }
      for child in node.children.reversed() {
        stack.append(child)
      }
    }
    return nil
  }

  internal func forEachNonMaskSemanticSpec(_ body: (SemanticNodeSpec) -> Void) {
    var stack: [LoweredNode] = [rootNode]
    while let current = stack.popLast() {
      if current.extras?.inactivePage != nil { continue }
      body(current.semantic)
      for child in current.children.reversed() {
        stack.append(child)
      }
    }
  }
}

/// Cached evaluation result for one `ObservedSubtree` boundary.
internal struct CachedSubtreeEntry {
  var slotIndex: Int
  let observation: LoweringObservation
  var environmentDependencies: [EnvironmentDependency]
  var liveEnvironment: EnvironmentScopeLayer
  var nodes: [LoweredNode]
  var subtreeTokens: [UInt64]
  var childPaths: [StructuralPath]
  var containedStatePaths: [StructuralPath]
  var containedNodeIDs: Set<NodeID>
  var registrations: SubtreeRegistrations
  var inputs: [BuilderInput]
}

extension SubtreeCacheStore {
  internal func allocateSubtreeCacheToken() -> UInt64 {
    let token = nextSubtreeCacheToken
    nextSubtreeCacheToken &+= 1
    if nextSubtreeCacheToken == 0 {
      nextSubtreeCacheToken = 1
    }
    return token
  }

  internal func stampAndCacheSubtreeNodes(
    _ nodes: [LoweredNode]
  ) -> (nodes: [LoweredNode], tokens: [UInt64]) {
    var stamped = nodes
    var tokens: [UInt64] = []
    tokens.reserveCapacity(nodes.count)
    for idx in stamped.indices {
      let token = allocateSubtreeCacheToken()
      stamped[idx].descriptor.cacheToken = token
      stamped[idx].subtreeCacheID = token
      let tables = CachedSubtreeTables.build(from: stamped[idx])
      tablesByToken[token] = tables
      tokens.append(token)
    }
    return (stamped, tokens)
  }

  internal func releaseSubtreeTokens(_ tokens: [UInt64]) {
    for token in tokens {
      tablesByToken.removeValue(forKey: token)
    }
  }

  internal func storeEvaluatedSubtree(
    slotPath: StructuralPath,
    slotIndex: Int, observation: LoweringObservation,
    debugID: String?,
    countEvaluation: Bool,
    inputs: [BuilderInput],
    dependencies: [EnvironmentDependency],
    subtreeLayer: EnvironmentScopeLayer,
    loweredNodes: [LoweredNode],
    childPaths: [StructuralPath],
    statePaths: [StructuralPath],
    registrations: SubtreeRegistrations
  ) -> [LoweredNode] {
    if let previousEntry = entriesByPath[slotPath] {
      releaseSubtreeTokens(previousEntry.subtreeTokens)
    }
    let (stampedNodes, subtreeTokens) = stampAndCacheSubtreeNodes(loweredNodes)
    var contained: Set<NodeID> = []
    for token in subtreeTokens {
      if let ids = tablesByToken[token]?.liveNodeIDs {
        contained.reserveCapacity(contained.count + ids.count)
        for id in ids { contained.insert(id) }
      }
    }
    for overlay in registrations.overlays {
      LoweringSession.collectNodeIDs(overlay.node, into: &contained)
    }
    if countEvaluation {
      totalSubtreeEvaluations += 1
      if let debugID { evaluationCountByDebugID[debugID, default: 0] += 1 }
    }
    entriesByPath[slotPath] = CachedSubtreeEntry(
      slotIndex: slotIndex,
      observation: observation,
      environmentDependencies: dependencies,
      liveEnvironment: subtreeLayer,
      nodes: stampedNodes,
      subtreeTokens: subtreeTokens,
      childPaths: childPaths,
      containedStatePaths: statePaths,
      containedNodeIDs: contained,
      registrations: registrations,
      inputs: inputs
    )
    return stampedNodes
  }
}
