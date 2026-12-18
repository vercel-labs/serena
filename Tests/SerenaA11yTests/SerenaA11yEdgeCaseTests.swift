import SerenaA11y
import SerenaCore
import SerenaLayout
import Testing

@Suite("FocusAndModalEdgeCases")
struct FocusAndModalEdgeCaseTests {
  @Test("Disabled ancestors block descendant focus, 2D navigation, and modal trapping")
  func disabledAncestorInheritance() {
    let before = SemanticNode(
      id: 2,
      role: .button,
      bounds: LayoutRect(x: 0, y: 0, width: 80, height: 32),
      states: [.focusable]
    )
    let insideDisabled = SemanticNode(
      id: 4,
      role: .button,
      bounds: LayoutRect(x: 80, y: 0, width: 80, height: 32),
      states: [.focusable]
    )
    let disabledModal = SemanticNode(
      id: 5,
      role: .dialog,
      states: [.modal, .disabled],
      children: [6]
    )
    let disabledModalChild = SemanticNode(id: 6, role: .button, states: [.focusable])
    let disabledGroup = SemanticNode(
      id: 3,
      role: .group,
      states: [.disabled],
      children: [4]
    )
    let after = SemanticNode(
      id: 7,
      role: .button,
      bounds: LayoutRect(x: 180, y: 0, width: 80, height: 32),
      states: [.focusable]
    )
    let root = SemanticNode(id: 1, role: .window, children: [2, 3, 5, 7])
    let tree = SemanticTree(
      rootID: 1,
      nodeList: [
        root,
        before,
        disabledGroup,
        insideDisabled,
        disabledModal,
        disabledModalChild,
        after,
      ]
    )

    #expect(tree.isInteractive(2) == true)
    #expect(tree.isInteractive(4) == false)
    #expect(tree.isInteractive(5) == false)
    #expect(tree.isInteractive(6) == false)
    #expect(disabledModal.isModalScope == false)
    #expect(tree.topmostModalScopeID() == nil)
    #expect(FocusNavigator.focusableOrder(in: tree) == [2, 7])
    #expect(FocusNavigator.nextFocusable(from: 2, direction: .right, in: tree) == 7)

    var state = FocusMachineState()
    var seq = AttemptSequence()
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(tree))
    #expect(FocusStateMachine.step(state: &state, sequence: &seq, event: .focus(4)).isEmpty)
    #expect(FocusStateMachine.step(state: &state, sequence: &seq, event: .enterModal(5)).isEmpty)
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .tabNext)
    #expect(state.focusedNodeID == 2)
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .tabNext)
    #expect(state.focusedNodeID == 7)
  }

  @Test("2D directional scoring prefers touching controls (gap == 0) over separated controls")
  func touchingControlsDirectionalScoring() {
    let source = SemanticNode(
      id: 2,
      role: .button,
      bounds: LayoutRect(x: 100, y: 100, width: 100, height: 40),
      states: [.focusable]
    )
    let touchRight = SemanticNode(
      id: 3,
      role: .button,
      bounds: LayoutRect(x: 200, y: 100, width: 100, height: 40),
      states: [.focusable]
    )
    let gapRight = SemanticNode(
      id: 4,
      role: .button,
      bounds: LayoutRect(x: 205, y: 100, width: 100, height: 40),
      states: [.focusable]
    )
    let touchLeft = SemanticNode(
      id: 5,
      role: .button,
      bounds: LayoutRect(x: 0, y: 100, width: 100, height: 40),
      states: [.focusable]
    )
    let gapLeft = SemanticNode(
      id: 6,
      role: .button,
      bounds: LayoutRect(x: -5, y: 100, width: 100, height: 40),
      states: [.focusable]
    )
    let touchDown = SemanticNode(
      id: 7,
      role: .button,
      bounds: LayoutRect(x: 100, y: 140, width: 100, height: 40),
      states: [.focusable]
    )
    let gapDown = SemanticNode(
      id: 8,
      role: .button,
      bounds: LayoutRect(x: 100, y: 145, width: 100, height: 40),
      states: [.focusable]
    )
    let root = SemanticNode(id: 1, role: .window, children: [2, 3, 4, 5, 6, 7, 8])
    let tree = SemanticTree(
      rootID: 1,
      nodeList: [root, source, touchRight, gapRight, touchLeft, gapLeft, touchDown, gapDown]
    )

    #expect(FocusNavigator.nextFocusable(from: 2, direction: .right, in: tree) == 3)
    #expect(FocusNavigator.nextFocusable(from: 2, direction: .left, in: tree) == 5)
    #expect(FocusNavigator.nextFocusable(from: 2, direction: .down, in: tree) == 7)
  }

  @Test("Empty modal unmount restores trigger focus and .modal removal releases trapping")
  func emptyModalUnmountAndDemotion() {
    let trigger = SemanticNode(id: 2, role: .button, states: [.focusable])
    let outside = SemanticNode(id: 3, role: .button, states: [.focusable])
    let emptyModal = SemanticNode(id: 10, role: .dialog, states: [.modal])
    let baseTree = SemanticTree(
      rootID: 1,
      nodeList: [SemanticNode(id: 1, role: .window, children: [2, 3]), trigger, outside]
    )
    let emptyModalTree = SemanticTree(
      rootID: 1,
      nodeList: [
        SemanticNode(id: 1, role: .window, children: [2, 3, 10]),
        trigger,
        outside,
        emptyModal,
      ]
    )

    var state = FocusMachineState()
    var seq = AttemptSequence()
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(baseTree))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .focus(2))

    // Empty modal steals focus -> unfocused; unmounting restores trigger from previousFocus == nil.
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(emptyModalTree))
    #expect(state.focus == .unfocused)
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(baseTree))
    #expect(state.focus == .focused(nodeID: 2, scopeID: nil))

    // Removing .modal flag from an implicit modal pops it and releases trapping.
    let demotedDialog = SemanticNode(id: 10, role: .dialog, states: [], children: [11])
    let modalBtn = SemanticNode(id: 11, role: .button, states: [.focusable])
    let implicitModalTree = SemanticTree(
      rootID: 1,
      nodeList: [
        SemanticNode(id: 1, role: .window, children: [2, 3, 10]),
        trigger,
        outside,
        SemanticNode(id: 10, role: .dialog, states: [.modal], children: [11]),
        modalBtn,
      ]
    )
    let demotedTree = SemanticTree(
      rootID: 1,
      nodeList: [
        SemanticNode(id: 1, role: .window, children: [2, 3, 10]),
        trigger,
        outside,
        demotedDialog,
        modalBtn,
      ]
    )
    _ = FocusStateMachine.step(
      state: &state,
      sequence: &seq,
      event: .treeUpdated(implicitModalTree)
    )
    #expect(state.focus == .focused(nodeID: 11, scopeID: 10))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(demotedTree))
    #expect(state.activeScopeID == nil)
    #expect(state.focus == .focused(nodeID: 11, scopeID: nil))
  }

  @Test("Repeated enterModal deduplicates stack and exitModal exits only activeScopeID")
  func dedupEnterModalAndNestedActiveExit() {
    let trigger = SemanticNode(id: 2, role: .button, states: [.focusable])
    let outerPanel = SemanticNode(id: 20, role: .group, children: [21, 30])
    let outerBtn = SemanticNode(id: 21, role: .button, states: [.focusable])
    let innerModal = SemanticNode(id: 30, role: .dialog, states: [.modal], children: [31])
    let innerBtn = SemanticNode(id: 31, role: .button, states: [.focusable])
    let nestedTree = SemanticTree(
      rootID: 1,
      nodeList: [
        SemanticNode(id: 1, role: .window, children: [2, 20]),
        trigger,
        outerPanel,
        outerBtn,
        innerModal,
        innerBtn,
      ]
    )
    var state = FocusMachineState()
    var seq = AttemptSequence()
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(nestedTree))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .enterModal(20))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .enterModal(20))
    #expect(state.modalStack.filter { $0.scopeID == 20 }.count == 1)
    #expect(state.activeScopeID == 30)

    // Exiting exits inner active scope (30) without popping explicit outer scope (20).
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .exitModal)
    #expect(state.activeScopeID == 20)
    #expect(state.focusedNodeID == 21)

    // Dismissed scopes are filtered even if still present in modalStack.
    let dismissedCheck = FocusNavigator.activeModalScope(
      in: nestedTree,
      modalStack: [ModalScopeRecord(scopeID: 20, restoreFocusID: 2, isExplicit: true)],
      dismissed: [20, 30]
    )
    #expect(dismissedCheck == nil)
  }
}

@Suite("DiffJSONAndWireEdgeCases")
struct DiffJSONAndWireEdgeCaseTests {
  @Test("Diff is NaN-idempotent, reachable-only, cycle-free, and updates old/new focused nodes")
  func diffAccuracyAndFocusSync() {
    let prov = SourceProvenance(fileID: "App/Diff.swift", line: 12, column: 3)
    let root = SemanticNode(
      id: 1,
      role: .window,
      bounds: LayoutRect(x: .nan, y: -0.0, width: 100, height: 100),
      provenance: prov,
      children: [2, 3, 2, 999]
    )
    let n2 = SemanticNode(
      id: 2,
      role: .button,
      states: [.focusable],
      provenance: prov,
      children: [1]
    )
    let n3 = SemanticNode(
      id: 3,
      role: .button,
      states: [.focusable, .focused],
      provenance: prov
    )
    let detached = SemanticNode(id: 77, role: .text, label: "Orphan", provenance: prov)

    let treeA = SemanticTree(
      rootID: 1,
      focusedID: 2,
      nodeList: [root, n2, n3, detached]
    )

    // Identical NaN tree is diff-idempotent.
    #expect(SemanticTreeDiff.diff(from: treeA, to: treeA).isEmpty == true)

    // Initial diff excludes detached node 77 and sanitizes cyclic/duplicate/dangling children.
    let initial = SemanticTreeDiff.diff(from: nil, to: treeA)
    #expect(initial.added.map(\.id) == [1, 2, 3])
    #expect(initial.added.first(where: { $0.id == 1 })?.children == [2, 3])
    #expect(initial.added.first(where: { $0.id == 2 })?.children.isEmpty == true)
    // Stale .focused on non-focused node 3 is stripped in canonical diff and JSON.
    #expect(initial.added.first(where: { $0.id == 3 })?.states.contains(.focused) == false)
    let jsonA = SemanticTreeJSON.encode(treeA, includeProvenance: false, includeBounds: false)
    #expect(jsonA.contains("{\"id\":3,\"role\":\"button\",\"states\":[\"focusable\"]}"))

    // Moving focus 2 -> 3 includes BOTH old (2) and new (3) focused nodes in diff.updated.
    var treeB = treeA
    treeB.focusedID = 3
    let focusDiff = SemanticTreeDiff.diff(from: treeA, to: treeB)
    #expect(focusDiff.focusChanged == true)
    #expect(focusDiff.updated.map(\.id) == [2, 3])
    #expect(focusDiff.updated.first(where: { $0.id == 2 })?.states.contains(.focused) == false)
    #expect(focusDiff.updated.first(where: { $0.id == 3 })?.states.contains(.focused) == true)
  }

  @Test("Iterative JSON encoding handles 5000-node deep tree without stack overflow")
  func deepTreeIterativeJSON() {
    let depth = 5_000
    var list: [SemanticNode] = []
    list.reserveCapacity(depth)
    let prov = SourceProvenance(fileID: "App/Deep.swift", line: 1, column: 1)
    for idx in 1...depth {
      let children: [SemanticNodeID] = idx < depth ? [SemanticNodeID(UInt64(idx + 1))] : []
      list.append(
        SemanticNode(
          id: SemanticNodeID(UInt64(idx)),
          role: .group,
          provenance: prov,
          children: children
        )
      )
    }
    let tree = SemanticTree(rootID: 1, nodeList: list)
    let json = SemanticTreeJSON.encode(tree, includeProvenance: false, includeBounds: false)
    #expect(json.contains("\"id\":1"))
    #expect(json.contains("\"id\":5000"))
  }

  @Test(
    "Wire format serializes customActionNames, canonicalizes -0.0, and clamps negative metadata")
  func wireCustomActionsSanitizationAndStats() {
    let prov = SourceProvenance(fileID: "App/Wire.swift", line: 5, column: 1)
    let node = SemanticNode(
      id: 1,
      role: .button,
      label: "Menu",
      bounds: LayoutRect(x: -0.0, y: -0.0, width: -10.0, height: -0.0),
      states: [.focusable, .focused],
      supportedActions: [.press, .custom("archive"), .custom("pin")],
      setIndex: -5,
      setSize: -2,
      textSelection: (-3)..<(-1),
      provenance: prov
    )
    let tree = SemanticTree(rootID: 1, focusedID: nil, nodeList: [node])
    var adapter = AccessKitAdapter()

    guard let update = adapter.submit(tree), let rec = update.nodes.first else {
      Issue.record("Expected encoded update")
      return
    }

    // Stale .focused stripped when tree.focusedID == nil; -0.0 canonicalized to +0.0.
    #expect((rec.statesBits & SemanticStates.focused.rawValue) == 0)
    #expect(rec.bounds.x.bitPattern == Float(0.0).bitPattern)
    #expect(rec.bounds.y.bitPattern == Float(0.0).bitPattern)
    #expect(rec.bounds.width.bitPattern == Float(0.0).bitPattern)
    #expect(rec.bounds.height.bitPattern == Float(0.0).bitPattern)

    // Negative setIndex/setSize/textSelection clamped >= 0 (never conflated with -1 sentinel).
    #expect(rec.setIndex == 0)
    #expect(rec.setSize == 0)
    #expect(rec.selectionStart == 0)
    #expect(rec.selectionEnd == 0)

    // Wire bytes include customActionSlices table + exact UTF-8 bytes in stringTable.
    let expectedSize =
      AccessKitEncodedUpdate.wireHeaderByteCount
      + update.nodes.count * AccessKitEncodedUpdate.wireRecordByteCount
      + (update.removedNodeIDs.count + update.childIDs.count + update.customActionSlices.count) * 8
      + update.stringTable.count
    #expect(update.wireBytes.count == expectedSize)
    #expect(readUInt32LE(update.wireBytes, offset: 44) == 2)
    #expect(update.customActionSlices.count == 2)
    #expect(update.string(for: update.customActionSlices[0]) == "archive")
    #expect(update.string(for: update.customActionSlices[1]) == "pin")

    // Invalid/absent slices decode safely.
    #expect(update.string(for: .absent) == nil)
    #expect(update.string(for: AccessKitStringSlice(offset: 99_999, length: 4)) == nil)

    // Honest stats and deactivate clearing lastUpdate.
    #expect(adapter.stats.headlessDeliveries == 1)
    #expect(adapter.stats.nativeDeliveries == 0)
    #expect(adapter.stats.nativeAvailable == adapter.isNativeLibraryAvailable)
    adapter.deactivate()
    #expect(adapter.lastUpdate == nil)
    #expect(adapter.previousTree == nil)

    // Loader rejects interior NUL bytes safely.
    let nulPath = "libaccesskit.dylib\0injected"
    let nulLoader = AccessKitDynamicLoader(candidatePaths: [nulPath])
    #expect(nulLoader.isAvailable == false)
    #expect(nulLoader.hasSymbol("accesskit_node_new\0evil") == false)
    #if os(WASI)
      #expect(AccessKitDynamicLoader().probeResult.probedCandidates.isEmpty)
    #else
      #expect(!AccessKitDynamicLoader().probeResult.probedCandidates.isEmpty)
    #endif
  }

  private func readUInt32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | (UInt32(bytes[offset + 1]) << 8)
      | (UInt32(bytes[offset + 2]) << 16)
      | (UInt32(bytes[offset + 3]) << 24)
  }
}
