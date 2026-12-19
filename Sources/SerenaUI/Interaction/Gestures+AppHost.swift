internal import SerenaA11y
internal import SerenaCore
package import SerenaHostSPI
package import SerenaLayout
internal import SerenaRuntime

// MARK: - Scoped & Fallback Recognizers

@AppActor
internal final class EnvironmentScopedGestureRecognizer: AnyGestureRecognizer {
  internal let base: any AnyGestureRecognizer
  private let layer: EnvironmentScopeLayer

  internal var isTerminal: Bool { base.isTerminal }
  internal var hasRecognized: Bool { base.hasRecognized }

  internal init(base: any AnyGestureRecognizer, layer: EnvironmentScopeLayer) {
    self.base = base
    self.layer = layer
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    layer.withCurrent {
      base.handle(input, spaceOrigin: spaceOrigin)
    }
  }

  internal func reset() {
    base.reset()
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    if let scopedPrev = previous as? EnvironmentScopedGestureRecognizer {
      base.adoptInFlightState(from: scopedPrev.base)
    } else {
      base.adoptInFlightState(from: previous)
    }
  }
}

@AppActor
internal final class NoOpGestureRecognizer: AnyGestureRecognizer {
  internal var isTerminal: Bool { true }
  internal var hasRecognized: Bool { false }
  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    .failed
  }
  internal func reset() {}
}

// MARK: - Compact Extras Boxes

/// Heap-allocated optional interaction extensions keeping `ActionRecord` compact on Debug stacks.
package final class ActionInteractionExtras {
  package var gestures: [GestureAttachment]
  package var keyboardShortcut: KeyboardShortcut?
  package var draggable: DraggableSpec?
  package var dropDestination: DropDestinationSpec?
  package var reorderItem: ReorderItemSpec?
  internal var isTextSelectable: Bool
  internal var textLinkRanges: [TextLinkRange]
  package var isWindowDragRegion: Bool
  package var cursorStyle: CursorStyle?
  internal var onScrollSwipe: (@AppActor (ScrollEvent, LayoutRect) -> Bool)?
  internal var onSwipePointer: (@AppActor (PointerEvent, LayoutRect) -> Bool)?
  internal var helpTooltip: HelpTooltipState?
  internal var inputHandlers = InputHandlers()
  internal var onSelect: (@AppActor () -> Void)?
  internal var segmentGroupID: NodeID?
  internal var onMenuHighlight: (@AppActor (Bool) -> Void)?

  package init(
    gestures: [GestureAttachment] = [],
    keyboardShortcut: KeyboardShortcut? = nil,
    draggable: DraggableSpec? = nil,
    dropDestination: DropDestinationSpec? = nil,
    reorderItem: ReorderItemSpec? = nil,
    isTextSelectable: Bool = false,
    textLinkRanges: [TextLinkRange] = [],
    isWindowDragRegion: Bool = false,
    cursorStyle: CursorStyle? = nil,
    onScrollSwipe: (@AppActor (ScrollEvent, LayoutRect) -> Bool)? = nil,
    onSwipePointer: (@AppActor (PointerEvent, LayoutRect) -> Bool)? = nil
  ) {
    self.gestures = gestures
    self.keyboardShortcut = keyboardShortcut
    self.draggable = draggable
    self.dropDestination = dropDestination
    self.reorderItem = reorderItem
    self.isTextSelectable = isTextSelectable
    self.textLinkRanges = textLinkRanges
    self.isWindowDragRegion = isWindowDragRegion
    self.cursorStyle = cursorStyle
    self.onScrollSwipe = onScrollSwipe
    self.onSwipePointer = onSwipePointer
  }

  package func copy() -> ActionInteractionExtras {
    let clone = ActionInteractionExtras(
      gestures: gestures,
      keyboardShortcut: keyboardShortcut,
      draggable: draggable,
      dropDestination: dropDestination,
      reorderItem: reorderItem,
      isTextSelectable: isTextSelectable,
      textLinkRanges: textLinkRanges,
      isWindowDragRegion: isWindowDragRegion,
      cursorStyle: cursorStyle,
      onScrollSwipe: onScrollSwipe,
      onSwipePointer: onSwipePointer
    )
    clone.helpTooltip = helpTooltip
    clone.inputHandlers = inputHandlers
    clone.onSelect = onSelect
    clone.segmentGroupID = segmentGroupID
    clone.onMenuHighlight = onMenuHighlight
    return clone
  }
}

/// Heap-allocated optional lowering extensions keeping `LoweredNode` compact.
internal final class LoweredNodeExtras {
  var action: ActionRecord?
  var focusRegistrations: [FocusBindingRegistration] = []
  var lifecycle: NodeLifecycleSpec?
  var geometryReaderReport: GeometryReaderReport?
  var geometryChangeObservers: [GeometryChangeObserver] = []
  var selectionTag: AnyHashable?
  var maskNodes: [LoweredNode] = []
  var matchedGeometry: MatchedGeometrySpec?
  var reorderContainer: ReorderContainerSpec?
  var layoutPriority: Double?
  var gridRow: CollectedGridRow?
  var gridCell: GridCellMetadata?
  var alignmentGuides: AlignmentGuideSpec?
  var listRowStyle: ListRowStyleSpec?
  var nativeSurface: NativeSurfaceMountEntry?
  var inactivePage: InactivePage?

  func copy() -> LoweredNodeExtras {
    let clone = LoweredNodeExtras()
    clone.action = action
    clone.focusRegistrations = focusRegistrations
    clone.lifecycle = lifecycle
    clone.geometryReaderReport = geometryReaderReport
    clone.geometryChangeObservers = geometryChangeObservers
    clone.selectionTag = selectionTag
    clone.maskNodes = maskNodes
    clone.matchedGeometry = matchedGeometry
    clone.reorderContainer = reorderContainer
    clone.layoutPriority = layoutPriority
    clone.gridRow = gridRow
    clone.gridCell = gridCell
    clone.alignmentGuides = alignmentGuides
    clone.listRowStyle = listRowStyle
    clone.nativeSurface = nativeSurface
    clone.inactivePage = inactivePage
    return clone
  }
}

// MARK: - Gesture & Interaction Host State

@AppActor
internal final class GestureHostState {
  internal struct ActiveRecognizerEntry {
    let nodeID: NodeID
    let attachmentIndex: Int
    let priority: GesturePriority
    var recognizer: any AnyGestureRecognizer
  }

  internal struct PersistentRecognizerKey: Hashable {
    let nodeID: NodeID
    let attachmentIndex: Int
  }

  internal enum DragDropSession {
    case idle
    case armed(sourceNodeID: NodeID, startPos: SIMD2<Float>)
    case dragging(
      sourceNodeID: NodeID,
      payload: AnyDragPayload,
      targets: [NodeID: DropDestinationSpec]
    )
  }

  internal enum ReorderDragSession {
    case idle
    case armed(containerID: NodeID, item: AnySendableHashable, startPos: SIMD2<Float>)
    case dragging(containerID: NodeID, item: AnySendableHashable)
  }

  internal var persistentRecognizers: [PersistentRecognizerKey: any AnyGestureRecognizer] = [:]
  internal var activeRecognizers: [ActiveRecognizerEntry] = []
  internal var lastPointerPosition: SIMD2<Float> = .zero
  internal var suppressChildPress = false {
    didSet { if suppressChildPress { repeatingPress.stop() } }
  }
  internal let repeatingPress = RepeatingPress()

  internal var consumesNextTextCommit = false
  internal var orderedKeyboardShortcuts: [(nodeID: NodeID, shortcut: KeyboardShortcut)] = []
  internal var shortcutActionByNodeID: [NodeID: @AppActor () -> Void] = [:]

  internal var dragDropSession: DragDropSession = .idle
  internal var reorderContainersByID: [NodeID: ReorderContainerSpec] = [:]
  internal var reorderItemsByContainerID: [NodeID: [NodeID]] = [:]
  internal var reorderDragSession: ReorderDragSession = .idle

  internal var coordinateSpaceNodeIDs: [CoordinateSpace: NodeID] = [:]

  internal func resetForCommit() {
    orderedKeyboardShortcuts.removeAll(keepingCapacity: true)
    shortcutActionByNodeID.removeAll(keepingCapacity: true)
    reorderContainersByID.removeAll(keepingCapacity: true)
    reorderItemsByContainerID.removeAll(keepingCapacity: true)
    coordinateSpaceNodeIDs.removeAll(keepingCapacity: true)
  }

  internal func prune(keeping liveNodeIDs: Set<NodeID>, actions: [NodeID: ActionRecord]) {
    persistentRecognizers = persistentRecognizers.filter { key, recognizer in
      guard liveNodeIDs.contains(key.nodeID),
        let record = actions[key.nodeID],
        !record.disabled,
        key.attachmentIndex < record.gestures.count,
        !recognizer.isTerminal
      else { return false }
      return true
    }
    var refreshedActive: [ActiveRecognizerEntry] = []
    refreshedActive.reserveCapacity(activeRecognizers.count)
    for entry in activeRecognizers {
      guard liveNodeIDs.contains(entry.nodeID),
        let record = actions[entry.nodeID],
        !record.disabled,
        entry.attachmentIndex < record.gestures.count,
        !entry.recognizer.isTerminal
      else { continue }
      let fresh = record.gestures[entry.attachmentIndex].buildRecognizer()
      fresh.adoptInFlightState(from: entry.recognizer)
      let key = PersistentRecognizerKey(
        nodeID: entry.nodeID,
        attachmentIndex: entry.attachmentIndex
      )
      persistentRecognizers[key] = fresh
      refreshedActive.append(
        ActiveRecognizerEntry(
          nodeID: entry.nodeID,
          attachmentIndex: entry.attachmentIndex,
          priority: entry.priority,
          recognizer: fresh
        )
      )
    }
    activeRecognizers = refreshedActive
    pruneDragDrop(liveNodeIDs, actions: actions)
    switch reorderDragSession {
    case .idle:
      break
    case .armed(let cid, let item, _), .dragging(let cid, let item):
      let live = reorderItemsByContainerID[cid]?.contains {
        actions[$0]?.reorderItem?.itemID == item
      }
      if reorderContainersByID[cid] == nil || live != true { reorderDragSession = .idle }
    }
  }

  private func pruneDragDrop(_ liveNodeIDs: Set<NodeID>, actions: [NodeID: ActionRecord]) {
    func hasSource(_ id: NodeID) -> Bool {
      liveNodeIDs.contains(id) && actions[id]?.disabled == false && actions[id]?.draggable != nil
    }
    switch dragDropSession {
    case .idle:
      break
    case .armed(let source, _):
      if !hasSource(source) { dragDropSession = .idle }
    case .dragging(let source, let payload, let targets):
      let active = hasSource(source)
      var retained: [NodeID: DropDestinationSpec] = [:]
      for (id, old) in targets {
        if active, liveNodeIDs.contains(id), let record = actions[id], !record.disabled,
          let current = record.dropDestination, current.acceptsTypeID == payload.typeID
        {
          retained[id] = current
        } else {
          old.isTargeted?(false)
        }
      }
      dragDropSession =
        active
        ? .dragging(sourceNodeID: source, payload: payload, targets: retained) : .idle
    }
  }

  internal func cancelAll() {
    repeatingPress.stop()
    for entry in activeRecognizers { entry.recognizer.reset() }
    activeRecognizers.removeAll(keepingCapacity: true)
    suppressChildPress = false
    let previous = dragDropSession
    dragDropSession = .idle
    reorderDragSession = .idle
    if case .dragging(_, _, let targets) = previous {
      for target in targets.values { target.isTargeted?(false) }
    }
  }
}

// MARK: - Host Gesture Routing

extension SerenaAppHost {
  /// Advances time-based active gestures (such as `LongPressGesture`) to `timestamp`.
  public func advanceGestures(at timestamp: Double) {
    let resolved = resolveTimestamp(timestamp)
    pointerArena.advanceGestures(at: resolved, session: session)
  }

  /// Dispatches an explicit pinch magnification gesture phase at `position`.
  public func dispatchMagnify(
    delta: Float,
    at position: SIMD2<Float>,
    phase: GestureInputPhase = .changed,
    timestamp: Double? = nil
  ) async {
    let resolved = resolveTimestamp(timestamp)
    let result = await session.pipeline.pick(at: position)
    let activeHits = effectiveHits(from: result.hits)
    pointerArena.routeContinuousGesture(
      .magnify(delta: delta, position: position, phase: phase, timestamp: resolved),
      hits: activeHits,
      actions: tables.actionsByNodeID,
      session: session
    )
    notifyWakeNeeded()
  }

  /// Dispatches an explicit 2D rotation gesture delta at `position`.
  public func dispatchRotate(
    angleDelta: Angle,
    at position: SIMD2<Float>,
    phase: GestureInputPhase = .changed,
    timestamp: Double? = nil
  ) async {
    let resolved = resolveTimestamp(timestamp)
    let result = await session.pipeline.pick(at: position)
    let activeHits = effectiveHits(from: result.hits)
    pointerArena.routeContinuousGesture(
      .rotate(delta: angleDelta, position: position, phase: phase, timestamp: resolved),
      hits: activeHits,
      actions: tables.actionsByNodeID,
      session: session
    )
    notifyWakeNeeded()
  }

  internal func handleMagnifyEvent(_ magnify: MagnifyEvent, at timestamp: Double) async {
    await dispatchMagnify(
      delta: magnify.delta,
      at: magnify.position,
      phase: magnify.phase,
      timestamp: timestamp
    )
  }
}
