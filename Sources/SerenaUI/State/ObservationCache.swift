import SerenaA11y
package import SerenaCore
package import SerenaHostSPI
package import SerenaLayout
package import SerenaRuntime
import SerenaText
import Synchronization

/// Thread-safe, `Mutex`-backed compact dirty bitset and generation fence for SE-0506
/// `withObservationTracking(options: .didSet)` invalidations across `ObservedSubtree` slots.
internal final class SubtreeDirtyTracker: Sendable {
  private struct State: Sendable {
    var dirtyWords: [UInt64] = []
    var activeWords: [UInt64] = []
    var generations: [ObservationGeneration] = []
    var parents: [Int?] = []
    var freeSlots: [Int] = []
    var rootDirty = true
    var rootGeneration = ObservationGeneration()
    var hasScrollDirty = false
    var hasNonScrollDirty = true
    var invalidationCount: UInt64 = 0
    var externalInvalidationEpoch: UInt64 = 0
    var onDirty: (@Sendable () -> Void)?
    var pendingRootTransaction: AnimationTransaction?
    var pendingSlotTransactions: [Int: AnimationTransaction] = [:]
    var pendingCompletionBoxes: [AnimationCompletionBox] = []
  }

  private let state = Mutex(State())

  internal var externalInvalidationEpoch: UInt64 {
    state.withLock { $0.externalInvalidationEpoch }
  }

  internal func setOnDirty(_ handler: (@Sendable () -> Void)?) {
    state.withLock { $0.onDirty = handler }
  }

  internal var hasAnyDirty: Bool {
    state.withLock { current in
      if current.rootDirty {
        return true
      }
      for idx in current.dirtyWords.indices {
        if (current.dirtyWords[idx] & current.activeWords[idx]) != 0 {
          return true
        }
      }
      return false
    }
  }

  internal var totalInvalidations: UInt64 {
    state.withLock { $0.invalidationCount }
  }

  internal var activeSlotCount: Int {
    state.withLock { current in
      current.activeWords.reduce(0) { $0 + $1.nonzeroBitCount }
    }
  }

  internal func allocateSlot(parent: Int?) -> Int {
    state.withLock { current in
      let slot: Int
      if let recycled = current.freeSlots.popLast() {
        slot = recycled
        current.parents[slot] = parent
      } else {
        slot = current.generations.count
        current.generations.append(ObservationGeneration())
        current.parents.append(parent)
        let wordIndex = slot >> 6
        if wordIndex >= current.dirtyWords.count {
          current.dirtyWords.append(0)
          current.activeWords.append(0)
        }
      }
      let mask = UInt64(1) << UInt64(slot & 63)
      current.activeWords[slot >> 6] |= mask
      current.dirtyWords[slot >> 6] |= mask
      return slot
    }
  }

  internal func beginTracking(slot: Int, parent: Int?) -> UInt64 {
    state.withLock { current in
      guard slot >= 0 && slot < current.generations.count else {
        return 0
      }
      let wordIndex = slot >> 6
      let mask = UInt64(1) << UInt64(slot & 63)
      current.parents[slot] = parent
      current.activeWords[wordIndex] |= mask
      current.dirtyWords[wordIndex] &= ~mask
      return current.generations[slot].begin()
    }
  }

  internal func markDirty(slot: Int, expectedGeneration: UInt64) {
    let isScrollOnly = ScrollDirtyScope.isActive
    let handler: (@Sendable () -> Void)? = state.withLock { current in
      guard slot >= 0 && slot < current.generations.count,
        Self.isActive(slot, in: current.activeWords),
        current.generations[slot].consume(expectedGeneration)
      else {
        return nil
      }
      Self.propagateDirty(from: slot, in: &current)
      current.rootDirty = true
      if isScrollOnly {
        current.hasScrollDirty = true
      } else {
        current.hasNonScrollDirty = true
      }
      current.invalidationCount &+= 1
      current.externalInvalidationEpoch &+= 1
      if let tx = AnimationTransaction.current {
        current.pendingSlotTransactions[slot] = tx
        current.pendingRootTransaction = tx
        if let box = tx.completionBox {
          box.markAttached()
          current.pendingCompletionBoxes.append(box)
        }
      }
      return current.onDirty
    }
    handler?()
  }

  internal func markSlotDirtyUnconditionally(_ slot: Int) {
    state.withLock { current in
      guard slot >= 0 && slot < current.generations.count,
        Self.isActive(slot, in: current.activeWords)
      else {
        return
      }
      Self.propagateDirty(from: slot, in: &current)
      current.rootDirty = true
      current.hasNonScrollDirty = true
    }
  }

  /// Marks `slot` and `rootDirty` for a `GeometryReader` convergence retry without bumping
  /// `externalInvalidationEpoch`, allowing the host's retry cap to break oscillating layouts.
  internal func markForGeometryRetry(slots: [Int]) {
    let handler: (@Sendable () -> Void)? = state.withLock { current in
      for slot in slots where slot >= 0 && slot < current.generations.count {
        if Self.isActive(slot, in: current.activeWords) {
          Self.propagateDirty(from: slot, in: &current)
        }
      }
      current.rootDirty = true
      current.hasNonScrollDirty = true
      return current.onDirty
    }
    handler?()
  }

  internal enum SlotStatus {
    case clean, dirty, transferred
  }

  internal func status(slot: Int, parent: Int?) -> SlotStatus {
    state.withLock { current in
      guard slot >= 0 && slot < current.generations.count,
        Self.isActive(slot, in: current.activeWords)
      else { return .dirty }
      guard current.parents[slot] == parent else { return .transferred }
      let mask = UInt64(1) << UInt64(slot & 63)
      return (current.dirtyWords[slot >> 6] & mask) == 0 ? .clean : .dirty
    }
  }

  /// Retires an unmounted slot, fencing stale callbacks, clearing its dirty bit, and recycling it.
  internal func retireSlot(_ slot: Int) {
    state.withLock { current in
      guard slot >= 0 && slot < current.generations.count else {
        return
      }
      let wordIndex = slot >> 6
      let mask = UInt64(1) << UInt64(slot & 63)
      guard (current.activeWords[wordIndex] & mask) != 0 else {
        return
      }
      current.generations[slot].retire()
      current.parents[slot] = nil
      current.dirtyWords[wordIndex] &= ~mask
      current.activeWords[wordIndex] &= ~mask
      current.pendingSlotTransactions.removeValue(forKey: slot)
      current.freeSlots.append(slot)
    }
  }

  /// Marks every currently active allocated slot dirty (never unallocated or retired bits).
  internal func markAllDirty() {
    let handler: (@Sendable () -> Void)? = state.withLock { current in
      for idx in current.dirtyWords.indices {
        current.dirtyWords[idx] = current.activeWords[idx]
      }
      current.rootDirty = true
      current.hasNonScrollDirty = true
      current.externalInvalidationEpoch &+= 1
      if let tx = AnimationTransaction.current {
        current.pendingRootTransaction = tx
        if let box = tx.completionBox {
          box.markAttached()
          current.pendingCompletionBoxes.append(box)
        }
      }
      return current.onDirty
    }
    handler?()
  }

  internal func markSlotDirtyUnchecked(_ slot: Int) {
    let handler: (@Sendable () -> Void)? = state.withLock { current in
      guard slot >= 0 && slot < current.generations.count else {
        return nil
      }
      guard Self.isActive(slot, in: current.activeWords) else {
        return nil
      }
      Self.propagateDirty(from: slot, in: &current)
      current.hasNonScrollDirty = true
      current.invalidationCount &+= 1
      return current.onDirty
    }
    handler?()
  }

  internal func markRootDirty(expectedGeneration: UInt64? = nil) {
    let isScrollOnly = ScrollDirtyScope.isActive
    let handler: (@Sendable () -> Void)? = state.withLock { current in
      if let expectedGeneration, !current.rootGeneration.consume(expectedGeneration) { return nil }
      current.rootDirty = true
      if isScrollOnly {
        current.hasScrollDirty = true
      } else {
        current.hasNonScrollDirty = true
      }
      current.invalidationCount &+= 1
      current.externalInvalidationEpoch &+= 1
      if let tx = AnimationTransaction.current {
        current.pendingRootTransaction = tx
        if let box = tx.completionBox {
          box.markAttached()
          current.pendingCompletionBoxes.append(box)
        }
      }
      return current.onDirty
    }
    handler?()
  }

  /// Consumes dirty-source flags for the upcoming commit, reporting whether any scroll-offset
  /// update occurred (`hadScrollDirty`) and whether all invalidations came strictly from scroll
  /// offsets (`isScrollOnly` -> `CommitKind.remount`).
  internal func consumeScrollDirtyFlags() -> (isScrollOnly: Bool, hadScrollDirty: Bool) {
    state.withLock { current in
      let hadScroll = current.hasScrollDirty
      let isScrollOnly = hadScroll && !current.hasNonScrollDirty
      current.hasScrollDirty = false
      current.hasNonScrollDirty = false
      return (isScrollOnly, hadScroll)
    }
  }

  internal func peekPendingTransactions() -> (
    root: AnimationTransaction?,
    bySlot: [Int: AnimationTransaction]
  ) {
    state.withLock { ($0.pendingRootTransaction, $0.pendingSlotTransactions) }
  }

  internal func consumePendingTransactions() -> (
    root: AnimationTransaction?,
    bySlot: [Int: AnimationTransaction],
    completions: [AnimationCompletionBox]
  ) {
    state.withLock { current in
      let result = (
        current.pendingRootTransaction,
        current.pendingSlotTransactions,
        current.pendingCompletionBoxes
      )
      current.pendingRootTransaction = nil
      current.pendingSlotTransactions.removeAll(keepingCapacity: true)
      current.pendingCompletionBoxes.removeAll(keepingCapacity: true)
      return result
    }
  }

  internal func restoreRootDirty() {
    state.withLock { current in
      current.rootDirty = true
      current.hasNonScrollDirty = true
    }
  }

  internal func beginRootTracking() -> UInt64 {
    state.withLock { current in
      current.rootDirty = false
      return current.rootGeneration.begin()
    }
  }

  internal func finishTracking(slot: Int?) {
    state.withLock { current in
      if let slot {
        current.generations[slot].finish()
      } else {
        current.rootGeneration.finish()
      }
    }
  }

  private static func isActive(_ slot: Int, in activeWords: [UInt64]) -> Bool {
    (activeWords[slot >> 6] & (UInt64(1) << UInt64(slot & 63))) != 0
  }

  private static func propagateDirty(from slot: Int, in state: inout State) {
    var cursor: Int? = slot
    var hops = 0
    let limit = state.generations.count
    while let idx = cursor, idx >= 0 && idx < limit && hops <= limit {
      if isActive(idx, in: state.activeWords) {
        state.dirtyWords[idx >> 6] |= (UInt64(1) << UInt64(idx & 63))
      }
      cursor = state.parents[idx]
      hops += 1
    }
  }
}

/// Selection granularity captured when starting a pointer drag inside a `TextField`.
internal enum TextSelectionDragGranularity: Sendable, Equatable {
  case character(anchor: Int)
  case word(originRange: Range<Int>)
  case line(originRange: Range<Int>)
}

/// Explicit state for active primary-button pointer text selection on `SerenaAppHost`.
internal enum TextSelectionDragState: Sendable, Equatable {
  case idle
  case active(
    fieldNodeID: NodeID, textNodeID: NodeID, windowToLayout: HitTransform,
    granularity: TextSelectionDragGranularity
  )
}

/// Registered interactive callbacks and edit bindings for one lowered `NodeID`.
package struct ActionRecord {
  package var nodeID: NodeID
  package var key: String?
  package var disabled: Bool
  package var scrollEnabled: Bool
  package var onPress: (@AppActor () -> Void)?
  package var onHover: (@AppActor (Bool) -> Void)?
  package var onTextChange: (@AppActor (String) -> Void)?
  package var onPointer: (@AppActor (PointerEvent, LayoutRect) -> Void)?
  package var onKeyDown: (@AppActor (KeyEvent) -> Bool)?
  package var onIncrement: (@AppActor () -> Void)?
  package var onDecrement: (@AppActor () -> Void)?
  package var onContextMenu: (@AppActor () -> Void)?
  package var multiTap: MultiTapHandler?
  package var interactionExtras: ActionInteractionExtras?
  internal var textFieldBinding: TextFieldBinding?
  internal var editableTextLeaves: [EditableLeafMapping] = []
  internal var preservesFocusOnPress = false
  internal var onVirtualScroll: (@AppActor (Float) -> Void)?
  internal var virtualScrollRowHeight: Double = 0.0
  internal var virtualScrollBaseOffset: Double = 0.0

  package var gestures: [GestureAttachment] {
    get { interactionExtras?.gestures ?? [] }
    set { ensureExtras().gestures = newValue }
  }

  package var keyboardShortcut: KeyboardShortcut? {
    get { interactionExtras?.keyboardShortcut }
    set { ensureExtras().keyboardShortcut = newValue }
  }

  package var draggable: DraggableSpec? {
    get { interactionExtras?.draggable }
    set { ensureExtras().draggable = newValue }
  }

  package var dropDestination: DropDestinationSpec? {
    get { interactionExtras?.dropDestination }
    set { ensureExtras().dropDestination = newValue }
  }

  package var reorderItem: ReorderItemSpec? {
    get { interactionExtras?.reorderItem }
    set { ensureExtras().reorderItem = newValue }
  }

  internal var isTextSelectable: Bool {
    get { interactionExtras?.isTextSelectable ?? false }
    set { ensureExtras().isTextSelectable = newValue }
  }

  internal var textLinkRanges: [TextLinkRange] {
    get { interactionExtras?.textLinkRanges ?? [] }
    set { ensureExtras().textLinkRanges = newValue }
  }

  package var isWindowDragRegion: Bool {
    get { interactionExtras?.isWindowDragRegion ?? false }
    set { ensureExtras().isWindowDragRegion = newValue }
  }

  package var cursorStyle: CursorStyle? {
    get { interactionExtras?.cursorStyle }
    set { ensureExtras().cursorStyle = newValue }
  }

  internal var onScrollSwipe: (@AppActor (ScrollEvent, LayoutRect) -> Bool)? {
    get { interactionExtras?.onScrollSwipe }
    set { ensureExtras().onScrollSwipe = newValue }
  }

  internal var onSwipePointer: (@AppActor (PointerEvent, LayoutRect) -> Bool)? {
    get { interactionExtras?.onSwipePointer }
    set { ensureExtras().onSwipePointer = newValue }
  }

  internal var helpTooltip: HelpTooltipState? {
    get { interactionExtras?.helpTooltip }
    set { ensureExtras().helpTooltip = newValue }
  }

  internal var segmentGroupID: NodeID? {
    get { interactionExtras?.segmentGroupID }
    set { ensureExtras().segmentGroupID = newValue }
  }

  internal var onMenuHighlight: (@AppActor (Bool) -> Void)? {
    get { interactionExtras?.onMenuHighlight }
    set { ensureExtras().onMenuHighlight = newValue }
  }

  internal var hasHoverCallback: Bool { onHover != nil || onMenuHighlight != nil }
  internal var hasHover: Bool { hasHoverCallback || helpTooltip != nil }

  internal var inputHandlers: InputHandlers {
    get { interactionExtras?.inputHandlers ?? InputHandlers() }
    set { ensureExtras().inputHandlers = newValue }
  }

  internal var onSelect: (@AppActor () -> Void)? {
    get { interactionExtras?.onSelect }
    set { ensureExtras().onSelect = newValue }
  }

  internal var primaryActivationHandler: (@AppActor () -> Void)? {
    if let onPress { return onPress }
    if textLinkRanges.count == 1, let link = textLinkRanges.first, link.isDestination {
      return { link.onOpen?(link.url) }
    }
    if let multiTap { return multiTap.action }
    return onSelect
  }

  private mutating func ensureExtras() -> ActionInteractionExtras {
    if !isKnownUniquelyReferenced(&interactionExtras), let current = interactionExtras {
      interactionExtras = current.copy()
    }
    if let resolved = interactionExtras {
      return resolved
    }
    let created = ActionInteractionExtras()
    interactionExtras = created
    return created
  }

  internal var textEditBinding: TextEditBinding? { textFieldBinding?.editBinding }
}

/// Pre-layout semantic metadata produced during view lowering.
internal struct SemanticNodeSpec {
  var id: SemanticNodeID
  var key: String?
  var role: SemanticRole
  var label: String?
  var value: String?
  var description: String?
  var states: SemanticStates
  var supportedActions: [SemanticAction]
  var liveRegion: LiveRegionPoliteness
  var setIndex: Int?
  var setSize: Int?
  var textSelection: Range<Int>?
  var provenance: SourceProvenance
  var childIDs: [SemanticNodeID]
}

/// Persistent SE-0506 `Observation` subtree cache owned by `SerenaAppHost`.
@AppActor
internal final class SubtreeCacheStore {
  internal let tracker = SubtreeDirtyTracker()
  internal var rootObservation: LoweringObservation?
  internal let viewStateStore = ViewStateStore()
  internal let scrollHost = ScrollHostBucket()
  internal var entriesByPath: [StructuralPath: CachedSubtreeEntry] = [:]
  internal var tablesByToken: [UInt64: CachedSubtreeTables] = [:]
  internal var nextSubtreeCacheToken: UInt64 = 1
  internal var evaluationCountByDebugID: [String: Int] = [:]
  internal var totalSubtreeEvaluations: Int = 0
  internal var textFieldStatePathsByNodeID: [NodeID: StructuralPath] = [:]
  internal var retainedPickerMenuStates: [NodeID: PickerMenuState] = [:]
  internal var previousFocusedNodeID: SemanticNodeID?
  internal var previousPressedNodeID: NodeID?
  internal var previouslyMountedNodeIDs: Set<NodeID> = []
  internal var matchedGeometrySourceRects: [MatchedGeometryKey: LayoutRect] = [:]
  internal var scopedAppStorageProviders: [ObjectIdentifier: WeakAppStorageProviderBox] = [:]
  internal var canvasTextSystem: TextSystem?
  internal var nativeSurfaceSnapshots: [NativeSurfaceID: NodeImage] = [:]
  internal weak var nativeSurfaceReconciler: NativeSurfaceReconciler?
  internal var nativeSurfaceParentWindow: NativeSurfaceHandle?
  internal var hostServices: [ObjectIdentifier: any Sendable] = [:]

  internal func measureCanvasText(_ text: String, style: TextStyle) -> SIMD2<Float> {
    measureLayoutText(text, style: style, maxWidth: nil)
  }

  internal func invalidateAll() {
    tracker.markAllDirty()
  }

  internal func markSubtreesContaining(_ nodeID: NodeID) {
    for entry in entriesByPath.values where entry.containedNodeIDs.contains(nodeID) {
      tracker.markSlotDirtyUnconditionally(entry.slotIndex)
    }
    tracker.markRootDirty()
  }

  internal func markSubtreesContainingForGeometryRetry(_ nodeID: NodeID) {
    let slots = entriesByPath.values.compactMap { entry in
      entry.containedNodeIDs.contains(nodeID) ? entry.slotIndex : nil
    }
    tracker.markForGeometryRetry(slots: slots)
  }
}
