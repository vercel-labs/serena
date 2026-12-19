private import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
internal import SerenaMotion
internal import SerenaRuntime
private import SerenaText

// MARK: - Per-Host Scroll State & Runtime Coordinator

internal struct VirtualRowIdentity {
  let index: Int
  let key: AnyHashable?
}

internal struct VirtualListIdentityState {
  let count: Int
  let materializedRange: Range<Int>
  let rowKeyProvider: (@AppActor (Int) -> AnyHashable)?
  let resolveKey: (@AppActor (AnyHashable) -> Int?)?
  let mountedRowsByNodeID: [NodeID: VirtualRowIdentity]
}

@AppActor
internal final class ScrollHostBucket {
  internal var hostID: ObjectIdentifier { ObjectIdentifier(self) }
  internal var proxyRegistries: [UInt64: ScrollProxyRegistry] = [:]
  internal var proxyStack: [ScrollProxyRegistry] = []
  internal var scrollRegistrations: [NodeID: ScrollRuntimeCoordinator.Registration] = [:]
  internal var insetOverlays: [NodeID: ScrollInsetOverlay] = [:]
  internal var stickyStates: [NodeID: StickySectionState] = [:]
  internal var activeScrollAxes: [NodeID: ScrollAxisLock] = [:]
  internal var retainedControllers: [NodeID: ListController] = [:]
  internal var textSelectionLists: [NodeID: ListSelectionRows] = [:]
  internal var selectedKeys: [NodeID: (cursor: AnyHashable, anchor: AnyHashable)] = [:]
  internal var selectionCursors: [NodeID: (cursor: Int?, anchor: Int?)] = [:]
  internal var autoMeasureLists:
    [NodeID: (controller: ListController, rows: [(nodeID: NodeID, index: Int)])] = [:]
  internal var observerChainStack: [[StructuralPath]] = []
  internal var activeMomentumScrollNodeID: NodeID?
  internal var lastVirtualSyncTargetByNodeID: [NodeID: Double] = [:]
  internal var virtualListIdentities: [NodeID: VirtualListIdentityState] = [:]

  internal init() {}

  internal func recordVirtualListIdentity(
    id: NodeID, count: Int, range: Range<Int>,
    keyProvider: (@AppActor (Int) -> AnyHashable)?, children: [LoweredNode],
    resolveKey: (@AppActor (AnyHashable) -> Int?)? = nil
  ) {
    if keyProvider != nil, let keys = selectedKeys[id], let controller = retainedControllers[id] {
      selectionCursors[id] = (
        controller.rowIndex(for: keys.cursor), controller.rowIndex(for: keys.anchor)
      )
    }
    var mounted: [NodeID: VirtualRowIdentity] = [:]
    mounted.reserveCapacity(children.count)
    for child in children {
      guard let index = child.semantic.setIndex else { continue }
      mounted[child.descriptor.id] = VirtualRowIdentity(index: index, key: keyProvider?(index))
    }
    virtualListIdentities[id] = VirtualListIdentityState(
      count: count, materializedRange: range,
      rowKeyProvider: keyProvider, resolveKey: resolveKey, mountedRowsByNodeID: mounted
    )
  }
}

@AppActor
internal enum ScrollRuntimeCoordinator {
  internal typealias ObserverEval =
    @AppActor (ScrollGeometry, (any Sendable)?) -> (
      nextValue: any Sendable, fire: (@AppActor () -> Void)?
    )

  internal struct PendingProxyScroll {
    var targetID: AnyHashable
    var anchor: ScrollAnchor
    var animated: Bool
    var revision: UInt64
  }

  internal struct Registration {
    var positionBinding: Binding<ScrollPosition>?
    var lastAppliedRevision: UInt64 = 0
    var lastAppliedSnapshot: ScrollPosition?
    var hasAppliedInitialPosition = false
    var pendingProxyScroll: PendingProxyScroll?
    var lastAppliedProxyRevision: UInt64 = 0
    var phaseChange: (@AppActor (ScrollPhase, ScrollPhase) -> Void)?
    var lastSyncedGeometry: ScrollGeometry?
    var targetBehavior = ScrollTargetBehavior.free
    var axisLock = ScrollAxisLock.vertical
    var childKeys: [String: NodeID] = [:]
    var snapChildNodeIDs: [NodeID] = []
    var handledIndicators = false
    var isIndexedList = false
    var scrollDisabled = false
    var onListCommand: (@AppActor (ScrollPosition) -> SIMD2<Double>?)?
    var observers: [(path: StructuralPath, eval: ObserverEval)] = []
    var lastValues: [StructuralPath: any Sendable] = [:]
  }

  internal static func registerContainer(
    in bucket: ScrollHostBucket,
    id: NodeID,
    axis: ScrollAxisLock,
    cfg: ScrollLayoutHelpers.NodeConfig,
    keys: [String: NodeID],
    snapChildIDs: [NodeID]
  ) {
    var r = bucket.scrollRegistrations[id] ?? Registration()
    r.axisLock = axis
    r.isIndexedList = false
    r.onListCommand = nil
    if cfg.handled || cfg.updatePosition {
      if cfg.position == nil {
        r.positionBinding = nil
        r.hasAppliedInitialPosition = false
        r.lastAppliedSnapshot = nil
        r.lastAppliedRevision = 0
      } else {
        r.positionBinding = cfg.position
      }
    }
    if cfg.handled {
      r.targetBehavior = cfg.targetBehavior
      r.childKeys = keys
      r.snapChildNodeIDs = snapChildIDs
      r.handledIndicators = true
    } else {
      if cfg.updateTargetBehavior { r.targetBehavior = cfg.targetBehavior }
      if !keys.isEmpty { r.childKeys = keys }
      if !snapChildIDs.isEmpty { r.snapChildNodeIDs = snapChildIDs }
    }
    bucket.scrollRegistrations[id] = r
  }

  internal static func registerIndexedList(
    in bucket: ScrollHostBucket,
    id: NodeID,
    axis: ScrollAxisLock,
    position: Binding<ScrollPosition>?,
    targetBehavior: ScrollTargetBehavior,
    onListCommand: @escaping @AppActor (ScrollPosition) -> SIMD2<Double>?
  ) {
    var r = bucket.scrollRegistrations[id] ?? Registration()
    r.axisLock = axis
    r.isIndexedList = true
    r.targetBehavior = targetBehavior
    r.onListCommand = onListCommand
    if position == nil {
      r.positionBinding = nil
      r.hasAppliedInitialPosition = false
      r.lastAppliedSnapshot = nil
      r.lastAppliedRevision = 0
    } else {
      r.positionBinding = position
    }
    bucket.scrollRegistrations[id] = r
  }

  internal static func needsProgrammaticApply(
    _ current: ScrollPosition,
    _ reg: Registration
  ) -> Bool {
    guard !current.isPositionedByUser else { return false }
    if !reg.hasAppliedInitialPosition {
      return current.hasExplicitTarget || current.commandRevision != 0
    }
    if current.commandRevision != reg.lastAppliedRevision {
      return true
    }
    if let prev = reg.lastAppliedSnapshot, prev != current, current.hasExplicitTarget {
      return true
    }
    return false
  }

  internal static func recordProxyScroll(
    in bucket: ScrollHostBucket,
    id: NodeID,
    targetID: AnyHashable,
    anchor: ScrollAnchor,
    animated: Bool
  ) {
    var r = bucket.scrollRegistrations[id] ?? Registration()
    let nextRev = (r.pendingProxyScroll?.revision ?? r.lastAppliedProxyRevision) &+ 1
    r.pendingProxyScroll = PendingProxyScroll(
      targetID: targetID,
      anchor: anchor,
      animated: animated,
      revision: nextRev
    )
    bucket.scrollRegistrations[id] = r
  }

  internal static func registerObserver(
    in bucket: ScrollHostBucket,
    path p: StructuralPath,
    eval: @escaping ObserverEval,
    for id: NodeID
  ) {
    var r = bucket.scrollRegistrations[id] ?? Registration()
    if let i = r.observers.firstIndex(where: { $0.path == p }) {
      r.observers[i] = (p, eval)
    } else {
      r.observers.append((p, eval))
    }
    bucket.scrollRegistrations[id] = r
  }

  internal static func pruneObservers(
    in bucket: ScrollHostBucket,
    for id: NodeID,
    keeping active: Set<StructuralPath>
  ) {
    guard var r = bucket.scrollRegistrations[id] else { return }
    r.observers.removeAll { !active.contains($0.path) }
    r.lastValues = r.lastValues.filter { active.contains($0.key) }
    bucket.scrollRegistrations[id] = r
  }

  internal static func evaluateObservers(
    in bucket: ScrollHostBucket,
    for id: NodeID,
    geometry: ScrollGeometry
  ) {
    guard var r = bucket.scrollRegistrations[id], !r.observers.isEmpty else { return }
    let validPaths = Set(r.observers.map(\.path))
    r.lastValues = r.lastValues.filter { validPaths.contains($0.key) }
    var cbs: [@AppActor () -> Void] = []
    for item in r.observers {
      let res = item.eval(geometry, r.lastValues[item.path])
      r.lastValues[item.path] = res.nextValue
      if let fire = res.fire { cbs.append(fire) }
    }
    bucket.scrollRegistrations[id] = r
    for cb in cbs { cb() }
  }

  internal static func unregister(in bucket: ScrollHostBucket, id: NodeID) {
    bucket.scrollRegistrations.removeValue(forKey: id)
    bucket.selectedKeys.removeValue(forKey: id)
  }
}

// MARK: - Scroll Layout Helpers

@AppActor
internal enum ScrollLayoutHelpers {
  internal struct NodeConfig {
    let position: Binding<ScrollPosition>?
    let updatePosition: Bool
    let indicators: ScrollIndicatorVisibility?
    let targetBehavior: ScrollTargetBehavior
    let updateTargetBehavior: Bool
    let handled: Bool
  }

  internal static func activeProxyRegistry(in session: LoweringSession) -> ScrollProxyRegistry? {
    let bucket = session.scrollHost
    return bucket.proxyStack.last ?? session.environment[ScrollProxyRegistryKey.self]
  }

  internal static func configure(
    _ node: inout LoweredNode,
    _ cfg: NodeConfig,
    session: LoweringSession
  ) {
    let id = node.descriptor.id
    let bucket = session.scrollHost
    let existingReg = bucket.scrollRegistrations[id]
    let already = existingReg?.handledIndicators == true
    let activeProxy = cfg.handled ? Self.activeProxyRegistry(in: session) : nil
    let needMetrics =
      cfg.handled || (cfg.indicators != nil && cfg.indicators != .hidden && !already)
    let (view, content) = needMetrics ? Self.metrics(node, session) : (.zero, .zero)
    var keys: [String: NodeID] = [:]
    if cfg.position != nil || activeProxy != nil {
      Self.collectKeys(node.children, &keys)
    }
    let snapChildIDs = cfg.handled ? Self.collectSnapChildIDs(node.children) : []
    if let posBinding = cfg.position {
      let current = posBinding.wrappedValue
      _ = current.commandRevision
      _ = current.point
      _ = current.edge
      _ = current.id
    }
    if session.isCommit {
      ScrollRuntimeCoordinator.registerContainer(
        in: bucket,
        id: id,
        axis: node.descriptor.scrollAxisLock,
        cfg: cfg,
        keys: keys,
        snapChildIDs: snapChildIDs
      )
      if let reg = activeProxy {
        reg.registerResolver(key: id) { [weak bucket] keyID, anchor, animated in
          guard let bucket, let key = keyID.base as? String, keys[key] != nil else {
            return false
          }
          ScrollRuntimeCoordinator.recordProxyScroll(
            in: bucket, id: id, targetID: keyID, anchor: anchor, animated: animated
          )
          return true
        }
      }
    }
    if let ind = cfg.indicators, cfg.handled || !already {
      node.descriptor.scrollShowsIndicators = (ind != .hidden)
      let currentOff: SIMD2<Double> =
        cfg.position?.wrappedValue.point
        ?? existingReg?.lastSyncedGeometry.map {
          SIMD2(Double($0.contentOffset.x), Double($0.contentOffset.y))
        }
        ?? .zero
      Self.appendIndicator(&node, ind, (view, content, currentOff), cfg.handled ? 1 : 2, session)
    }
    if session.isCommit {
      Self.attachCleanup(&node, id, session)
    }
  }

  @discardableResult
  internal static func attachObserver(
    _ obsPath: StructuralPath,
    to nodes: inout [LoweredNode],
    session: LoweringSession,
    eval: @escaping ScrollRuntimeCoordinator.ObserverEval
  ) -> NodeID? {
    let bucket = session.scrollHost
    guard
      let i = nodes.firstIndex(where: {
        $0.descriptor.scrollEnabled || bucket.insetOverlays[$0.descriptor.id] != nil
      })
    else { return nil }
    let wrapper = nodes[i].descriptor.id
    let id = bucket.insetOverlays[wrapper]?.scrollID ?? wrapper
    observeContainer(id, in: &nodes[i])
    ScrollRuntimeCoordinator.registerObserver(in: bucket, path: obsPath, eval: eval, for: id)
    Self.attachCleanup(&nodes[i], id, session)
    return id
  }

  private static func observeContainer(_ target: NodeID, in node: inout LoweredNode) {
    if node.descriptor.id == target {
      node.descriptor.observesScrollGeometry = true
    } else if !node.children.isEmpty {
      observeContainer(target, in: &node.children[0])
    }
  }

  /// Prevents auto-sized flex descendants aligned with `axisLock` from shrinking to fit the
  /// scroll viewport, keeping `LoweredNode.children` and `NodeDescriptor.children` synchronized.
  internal static func preventScrollAxisShrink(
    in nodes: inout [LoweredNode],
    axisLock: ScrollAxisLock
  ) {
    let preventsColumn = axisLock != .horizontal
    let preventsRow = axisLock != .vertical
    for i in nodes.indices where nodes[i].descriptor.style.position != .absolute {
      nodes[i].descriptor.style.flexShrink = 0
      let style = nodes[i].descriptor.style
      guard style.display == .flex, !nodes[i].descriptor.scrollEnabled else { continue }
      let matchesAxis =
        (preventsColumn && style.direction == .column && style.height == .auto)
        || (preventsRow && style.direction == .row && style.width == .auto)
      if matchesAxis {
        Self.preventScrollAxisShrink(in: &nodes[i].children, axisLock: axisLock)
      }
    }
  }

  internal static func estimateVerticalExtent(of nodes: [LoweredNode]) -> Float {
    nodes.reduce(Float(0)) {
      $1.descriptor.style.position == .absolute ? $0 : $0 + Self.estimateNode($1, false)
    }
  }

  internal static func estimateNode(_ node: LoweredNode, _ horiz: Bool) -> Float {
    let s = node.descriptor.style
    let m = Self.edgeSum(s.margin, horiz)
    if case .points(let pts) = (horiz ? s.width : s.height), pts.isFinite {
      return max(0, pts) + m
    }
    let p = Self.edgeSum(s.padding, horiz) + Self.edgeSum(s.border, horiz)
    let flow = node.children.filter { $0.descriptor.style.position != .absolute }
    if flow.isEmpty {
      let text = horiz ? nil : node.descriptor.text
      return (text.map { max(16, $0.1.fontSize * $0.1.lineHeightMultiple) } ?? 0) + p + m
    }
    let gap = max(0, horiz ? s.columnGap : s.rowGap)
    let safeGap = gap.isFinite ? gap : 0
    let inner =
      (horiz ? s.direction == .row : s.direction != .row)
      ? flow.reduce(0) { $0 + Self.estimateNode($1, horiz) }
        + safeGap * Float(max(0, flow.count - 1))
      : (flow.map { Self.estimateNode($0, horiz) }.max() ?? 0)
    return inner + p + m
  }

  private static func edgeSum(_ e: EdgeInsets, _ horiz: Bool) -> Float {
    horiz ? max(0, e.leading) + max(0, e.trailing) : max(0, e.top) + max(0, e.bottom)
  }

  private static func metrics(
    _ node: LoweredNode,
    _ session: LoweringSession
  ) -> (SIMD2<Float>, SIMD2<Float>) {
    let prev = session.previousLayoutRect(for: node.descriptor.id)
    let fb = session.environment.viewportSize
    let s = node.descriptor.style
    let resolve: (Dimension, Float?, Float) -> Float = { d, m, f in
      if case .points(let p) = d, p.isFinite && p >= 0 { return p }
      if let m, m.isFinite && m >= 0 { return m }
      return f.isFinite ? max(f, 0) : 0
    }
    let view = SIMD2(resolve(s.width, prev?.width, fb.x), resolve(s.height, prev?.height, fb.y))
    if let sRect = prev {
      var (maxR, maxB, any) = (view.x, view.y, false)
      for c in node.children where c.descriptor.label != "scroll-indicator" {
        if let r = session.previousLayoutRect(for: c.descriptor.id) {
          any = true
          maxR = max(maxR, r.x + r.width - sRect.x)
          maxB = max(maxB, r.y + r.height - sRect.y)
        }
      }
      if any { return (view, SIMD2(maxR, maxB)) }
    }
    let horiz = node.descriptor.scrollAxisLock == .horizontal
    let est = node.children.reduce(Float(0)) {
      $1.descriptor.style.position == .absolute ? $0 : $0 + Self.estimateNode($1, horiz)
    }
    return (view, horiz ? SIMD2(max(view.x, est), view.y) : SIMD2(view.x, max(view.y, est)))
  }

  private static func collectKeys(_ nodes: [LoweredNode], _ table: inout [String: NodeID]) {
    for n in nodes {
      if let k = n.descriptor.key { table[k] = n.descriptor.id }
      Self.collectKeys(n.children, &table)
    }
  }

  private static func collectSnapChildIDs(_ nodes: [LoweredNode]) -> [NodeID] {
    let flow = nodes.filter {
      $0.descriptor.style.position != .absolute && $0.descriptor.label != "scroll-indicator"
    }
    if flow.count == 1, !flow[0].descriptor.scrollEnabled {
      let nested = flow[0].children.filter {
        $0.descriptor.style.position != .absolute && $0.descriptor.label != "scroll-indicator"
      }
      if nested.count >= 2 { return nested.map(\.descriptor.id) }
    }
    return flow.map(\.descriptor.id)
  }

  private static func appendIndicator(
    _ node: inout LoweredNode,
    _ visibility: ScrollIndicatorVisibility,
    _ geom: (view: SIMD2<Float>, content: SIMD2<Float>, offset: SIMD2<Double>),
    _ tag: UInt64,
    _ session: LoweringSession
  ) {
    guard visibility != .hidden else { return }
    let horiz = node.descriptor.scrollAxisLock == .horizontal
    let (vExt, cExt) = horiz ? (geom.view.x, geom.content.x) : (geom.view.y, geom.content.y)
    guard vExt > 12, visibility == .visible || cExt > vExt + 0.5 else { return }
    let indMargins = session.environment[ContentMarginsEnvironmentKey.self]
    let leadMargin =
      indMargins.hasIndicators
      ? (horiz ? indMargins.indicators.leading : indMargins.indicators.top) : 0
    let trailMargin =
      indMargins.hasIndicators
      ? (horiz ? indMargins.indicators.trailing : indMargins.indicators.bottom) : 0
    let track = max(1, vExt - 8 - leadMargin - trailMargin)
    let len = min(track, max(24, track * (cExt > vExt ? vExt / cExt : 1)))
    let maxS = max(0, cExt - vExt)
    let off = horiz ? geom.offset.x : geom.offset.y
    let frac = maxS > 0 ? Float(min(max(off / Double(maxS), 0.0), 1.0)) : 0
    let pos = 4 + leadMargin + (track - len) * frac
    let pin: StickyPinSpec? =
      horiz
      ? nil
      : StickyPinSpec(
        scrollContainerID: node.descriptor.id,
        pinTop: pos,
        minContentY: 0,
        maxContentY: Double(max(cExt, vExt)) + Double(pos) + Double(len)
      )
    var patch = StylePatch(role: .generic, label: "scroll-indicator", focusable: false)
    patch.layout.position = .absolute
    patch.layout.insets =
      horiz ? PositionInsets(bottom: 3, left: pos) : PositionInsets(top: pos, right: 3)
    patch.layout.width = .points(horiz ? len : 4)
    patch.layout.height = .points(horiz ? 4 : len)
    patch.visual.background = .clear
    patch.visual.cornerRadii = SIMD4(repeating: 2)
    patch.visual.opacity = 0.0
    patch.visual.zIndex = 20
    patch.visual.stickyPin = pin
    let p = StructuralPath(rawHash: node.descriptor.id.rawValue).child(tag: 0x39, value: tag)
    let pr = SourceProvenance()
    let thumb = session.makeLeafNode(path: p, patch: patch, text: nil, provenance: pr)
    node.children.append(thumb)
    node.semantic.childIDs.append(thumb.semantic.id)
  }

  private static func attachCleanup(
    _ node: inout LoweredNode,
    _ id: NodeID,
    _ session: LoweringSession
  ) {
    let bucket = session.scrollHost
    let registry = session.environment[ScrollProxyRegistryKey.self]
    var spec = node.lifecycle ?? NodeLifecycleSpec()
    spec.onDisappearHandlers.append { [weak bucket, weak registry] in
      guard let bucket else { return }
      ScrollRuntimeCoordinator.unregister(in: bucket, id: id)
      registry?.unregisterResolver(key: id)
    }
    node.lifecycle = spec
  }
}
