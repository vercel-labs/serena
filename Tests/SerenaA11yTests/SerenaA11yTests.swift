import SerenaA11y
import SerenaCore
import SerenaLayout
import Testing

@Suite("SemanticTree")
struct SemanticTreeTests {
  @Test("Queries by ID, key, role, parent, visibility, and hidden subtrees")
  func queriesAndVisibility() {
    let hiddenChild = SemanticNode(
      id: 5,
      key: "hidden-btn",
      role: .button,
      label: "Secret",
      states: [.focusable]
    )
    let hiddenGroup = SemanticNode(
      id: 4,
      role: .group,
      states: [.hidden],
      children: [5]
    )
    let saveBtn = SemanticNode(
      id: 2,
      key: "save",
      role: .button,
      label: "Save",
      bounds: LayoutRect(x: 10, y: 20, width: 80, height: 32),
      states: [.focusable],
      supportedActions: [.press, .focus]
    )
    let cancelBtn = SemanticNode(
      id: 3,
      key: "cancel",
      role: .button,
      label: "Cancel",
      bounds: LayoutRect(x: 100, y: 20, width: 80, height: 32),
      states: [.focusable, .disabled]
    )
    let root = SemanticNode(
      id: 1,
      key: "root",
      role: .window,
      label: "Editor",
      children: [2, 3, 4]
    )
    let tree = SemanticTree(
      rootID: 1,
      focusedID: 2,
      nodeList: [root, saveBtn, cancelBtn, hiddenGroup, hiddenChild]
    )

    #expect(tree.node(for: 2)?.label == "Save")
    #expect(tree.node(forKey: "cancel")?.id == 3)
    #expect(tree.node(forKey: "missing") == nil)
    #expect(tree.nodes(withRole: .button).map(\.id) == [2, 3, 5])
    #expect(tree.parent(of: 1) == nil)
    #expect(tree.parent(of: 5) == 4)
    #expect(tree.isVisible(2) == true)
    #expect(tree.isVisible(4) == false)
    #expect(tree.isVisible(5) == false)
    #expect(saveBtn.isFocusable == true)
    #expect(cancelBtn.isFocusable == false)
  }

  @Test("Cycle-safe traversal handles self-loops, back-edges, diamonds, and dangling children")
  func cycleSafeTraversal() {
    let n1 = SemanticNode(id: 1, role: .window, children: [2, 3, 999])
    let n2 = SemanticNode(id: 2, role: .group, children: [2, 4, 1])
    let n3 = SemanticNode(id: 3, role: .group, children: [4, 2])
    let n4 = SemanticNode(id: 4, role: .button, label: "Leaf", children: [1])
    let tree = SemanticTree(rootID: 1, nodeList: [n1, n2, n3, n4])

    let visited = tree.preOrderNodes().map(\.id)
    #expect(visited == [1, 2, 4, 3])
    #expect(tree.isInSubtree(4, of: 2) == true)
    #expect(tree.isInSubtree(999, of: 1) == false)
  }

  @Test("SemanticTreeDiff computes minimal deterministic added, updated, removed, and focus diffs")
  func treeDiffMinimalUpdates() {
    let prov = SourceProvenance(fileID: "App/View.swift", line: 10, column: 3)
    let n1 = SemanticNode(id: 1, role: .window, provenance: prov, children: [2, 3])
    let n2 = SemanticNode(id: 2, role: .button, label: "One", provenance: prov)
    let n3 = SemanticNode(id: 3, role: .button, label: "Two", provenance: prov)
    let treeA = SemanticTree(rootID: 1, focusedID: 2, nodeList: [n1, n2, n3])

    let initial = SemanticTreeDiff.diff(from: nil, to: treeA)
    #expect(initial.added.map(\.id) == [1, 2, 3])
    #expect(initial.updated.isEmpty)
    #expect(initial.removed.isEmpty)
    #expect(initial.rootChanged == true)
    #expect(initial.focusChanged == true)

    let same = SemanticTreeDiff.diff(from: treeA, to: treeA)
    #expect(same.isEmpty == true)

    let n1b = SemanticNode(id: 1, role: .window, provenance: prov, children: [2, 4])
    let n2b = SemanticNode(id: 2, role: .button, label: "One Updated", provenance: prov)
    let n4 = SemanticNode(id: 4, role: .text, label: "New", provenance: prov)
    let treeB = SemanticTree(rootID: 1, focusedID: 4, nodeList: [n1b, n2b, n4])

    let delta = SemanticTreeDiff.diff(from: treeA, to: treeB)
    #expect(delta.isEmpty == false)
    #expect(delta.added.map(\.id) == [4])
    #expect(delta.updated.map(\.id) == [1, 2])
    #expect(delta.removed == [3])
    #expect(delta.rootChanged == false)
    #expect(delta.focusChanged == true)
    #expect(delta.oldFocusedID == 2)
    #expect(delta.newFocusedID == 4)
  }
}

@Suite("SemanticTreeJSON")
struct SemanticTreeJSONTests {
  @Test("Deterministic JSON output includes #fileID:#line provenance and respects flags")
  func deterministicOutputAndProvenance() {
    let provA = SourceProvenance(fileID: "Demo/Buttons.swift", line: 42, column: 7)
    let provB = SourceProvenance(fileID: "Demo/Buttons.swift", line: 58, column: 11)
    let child = SemanticNode(
      id: 2,
      key: "submit",
      role: .button,
      label: "Submit",
      bounds: LayoutRect(x: 12.5, y: -0.0, width: 100, height: 36.25),
      states: [.focusable],
      supportedActions: [.press, .custom("archive")],
      liveRegion: .polite,
      setIndex: 1,
      setSize: 3,
      textSelection: 0..<6,
      provenance: provB
    )
    let root = SemanticNode(
      id: 1,
      role: .window,
      label: "Main",
      bounds: LayoutRect(x: 0, y: 0, width: 800, height: 600),
      provenance: provA,
      children: [2]
    )
    let tree1 = SemanticTree(rootID: 1, focusedID: 2, nodeList: [root, child])
    let tree2 = SemanticTree(rootID: 1, focusedID: 2, nodeList: [child, root])

    let json1 = SemanticTreeJSON.encode(tree1, includeProvenance: true, includeBounds: true)
    let json2 = SemanticTreeJSON.encode(tree2, includeProvenance: true, includeBounds: true)
    #expect(json1 == json2)
    #expect(json1.contains("\"provenance\":\"Demo/Buttons.swift:42:7\""))
    #expect(json1.contains("\"provenance\":\"Demo/Buttons.swift:58:11\""))
    #expect(json1.contains("\"bounds\":{\"x\":12.5,\"y\":0,\"width\":100,\"height\":36.25}"))
    #expect(json1.contains("\"states\":[\"focusable\",\"focused\"]"))
    #expect(json1.contains("\"actions\":[\"press\",\"custom:archive\"]"))
    #expect(json1.contains("\"liveRegion\":\"polite\""))
    #expect(json1.contains("\"textSelection\":{\"start\":0,\"end\":6}"))

    let stripped = SemanticTreeJSON.encode(tree1, includeProvenance: false, includeBounds: false)
    #expect(!stripped.contains("\"provenance\""))
    #expect(!stripped.contains("\"bounds\""))

    // Auto-captured #fileID:#line provenance from call site.
    let autoLine = #line + 1
    let autoNode = SemanticNode(id: 9, role: .button, label: "Auto")
    let autoTree = SemanticTree(rootID: 9, nodeList: [autoNode])
    let autoJSON = SemanticTreeJSON.encode(autoTree, includeProvenance: true, includeBounds: false)
    #expect(autoJSON.contains("SerenaA11yTests.swift:\(autoLine):"))
  }

  @Test("RFC 8259 string escaping covers all control characters < 0x20, quotes, and slashes")
  func rfc8259ControlCharacterEscaping() {
    var allControls = ""
    for code in UInt32(0x00)..<UInt32(0x20) {
      if let scalar = Unicode.Scalar(code) {
        allControls.unicodeScalars.append(scalar)
      }
    }
    let payload = "A\"B\\C" + allControls + "Z"
    let escaped = SemanticTreeJSON.escapeString(payload)

    #expect(escaped.hasPrefix("\"A\\\"B\\\\C"))
    #expect(escaped.hasSuffix("Z\""))
    #expect(escaped.contains("\\u0000"))
    #expect(escaped.contains("\\u0001"))
    #expect(escaped.contains("\\u0007"))
    #expect(escaped.contains("\\b"))
    #expect(escaped.contains("\\t"))
    #expect(escaped.contains("\\n"))
    #expect(escaped.contains("\\u000b"))
    #expect(escaped.contains("\\f"))
    #expect(escaped.contains("\\r"))
    #expect(escaped.contains("\\u001b"))
    #expect(escaped.contains("\\u001f"))

    for scalar in escaped.unicodeScalars {
      #expect(scalar.value >= 0x20)
    }
  }

  @Test("JSON encoder sanitizes non-finite bounds and breaks cycles safely")
  func nonFiniteBoundsAndCycleSafety() {
    let a = SemanticNode(
      id: 1,
      role: .window,
      bounds: LayoutRect(x: .nan, y: .infinity, width: -.infinity, height: -0.0),
      children: [2]
    )
    let b = SemanticNode(id: 2, role: .button, label: "Loop", children: [1])
    let tree = SemanticTree(rootID: 1, nodeList: [a, b])

    let json = SemanticTreeJSON.encode(tree, includeProvenance: false, includeBounds: true)
    #expect(json.contains("\"bounds\":{\"x\":0,\"y\":0,\"width\":0,\"height\":0}"))
    #expect(!json.contains("nan"))
    #expect(!json.contains("inf"))
    #expect(json.contains("\"label\":\"Loop\""))
  }
}

@Suite("FocusNavigation")
struct FocusNavigationTests {
  @Test("Tab and Shift-Tab wrap cleanly while skipping disabled and hidden subtrees")
  func tabWrappingSkipsDisabledAndHidden() {
    let b1 = SemanticNode(id: 2, role: .button, label: "First", states: [.focusable])
    let bDisabled = SemanticNode(
      id: 3,
      role: .button,
      label: "Disabled",
      states: [.focusable, .disabled]
    )
    let hiddenChild = SemanticNode(id: 5, role: .button, label: "InHidden", states: [.focusable])
    let hiddenContainer = SemanticNode(id: 4, role: .group, states: [.hidden], children: [5])
    let bLast = SemanticNode(id: 6, role: .button, label: "Last", states: [.focusable])
    let root = SemanticNode(id: 1, role: .window, children: [2, 3, 4, 6])
    let tree = SemanticTree(
      rootID: 1,
      nodeList: [root, b1, bDisabled, hiddenContainer, hiddenChild, bLast]
    )

    var state = FocusMachineState()
    var seq = AttemptSequence()

    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(tree))
    #expect(state.focus == .unfocused)

    // Attempting to focus disabled or hidden nodes is rejected.
    #expect(FocusStateMachine.step(state: &state, sequence: &seq, event: .focus(3)).isEmpty)
    #expect(FocusStateMachine.step(state: &state, sequence: &seq, event: .focus(5)).isEmpty)
    #expect(state.focus == .unfocused)

    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .tabNext)
    #expect(state.focus == .focused(nodeID: 2, scopeID: nil))

    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .tabNext)
    #expect(state.focus == .focused(nodeID: 6, scopeID: nil))

    // Wraps back to first.
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .tabNext)
    #expect(state.focus == .focused(nodeID: 2, scopeID: nil))

    // Shift-Tab wraps backward to last.
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .tabPrevious)
    #expect(state.focus == .focused(nodeID: 6, scopeID: nil))

    let blurEffects = FocusStateMachine.step(state: &state, sequence: &seq, event: .blur)
    #expect(state.focus == .unfocused)
    #expect(blurEffects.count == 1)
  }

  @Test("Modal focus trapping wraps strictly inside topmost modal and restores on exit or unmount")
  func modalTrappingEscapeAndUnmountRecovery() {
    let trigger = SemanticNode(id: 2, role: .button, label: "Open Dialog", states: [.focusable])
    let outside = SemanticNode(id: 3, role: .button, label: "Outside", states: [.focusable])
    let modalOk = SemanticNode(id: 11, role: .button, label: "OK", states: [.focusable])
    let modalCancel = SemanticNode(id: 12, role: .button, label: "Cancel", states: [.focusable])
    let dialog = SemanticNode(
      id: 10,
      role: .dialog,
      label: "Confirm",
      states: [.modal],
      children: [11, 12]
    )

    let baseRoot = SemanticNode(id: 1, role: .window, children: [2, 3])
    let baseTree = SemanticTree(rootID: 1, nodeList: [baseRoot, trigger, outside])
    let modalRoot = SemanticNode(id: 1, role: .window, children: [2, 3, 10])
    let modalTree = SemanticTree(
      rootID: 1,
      nodeList: [modalRoot, trigger, outside, dialog, modalOk, modalCancel]
    )

    var state = FocusMachineState()
    var seq = AttemptSequence()

    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(baseTree))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .focus(2))
    #expect(state.focus == .focused(nodeID: 2, scopeID: nil))

    // Opening modal via tree update traps focus strictly inside dialog [11, 12].
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(modalTree))
    #expect(state.focus == .focused(nodeID: 11, scopeID: 10))

    // Focusing an outside node while trapped is rejected.
    #expect(FocusStateMachine.step(state: &state, sequence: &seq, event: .focus(3)).isEmpty)
    #expect(state.focus == .focused(nodeID: 11, scopeID: 10))

    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .tabNext)
    #expect(state.focus == .focused(nodeID: 12, scopeID: 10))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .tabNext)
    #expect(state.focus == .focused(nodeID: 11, scopeID: 10))

    // Exiting modal restores focus to the trigger button (2).
    let exitEffects = FocusStateMachine.step(state: &state, sequence: &seq, event: .exitModal)
    #expect(!exitEffects.isEmpty)
    #expect(state.focus == .focused(nodeID: 2, scopeID: nil))

    // Re-entering explicitly, then unmounting modal via treeUpdated restores trigger (2).
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .enterModal(10))
    #expect(state.focus == .focused(nodeID: 11, scopeID: 10))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(baseTree))
    #expect(state.focus == .focused(nodeID: 2, scopeID: nil))

    // Nested modals trap inside inner modal; exiting inner returns to outer modal.
    let innerBtn = SemanticNode(id: 21, role: .button, label: "Confirm", states: [.focusable])
    let innerDialog = SemanticNode(
      id: 20,
      role: .dialog,
      states: [.modal],
      children: [21]
    )
    let nestedRoot = SemanticNode(id: 1, role: .window, children: [2, 10, 20])
    let nestedTree = SemanticTree(
      rootID: 1,
      nodeList: [nestedRoot, trigger, dialog, modalOk, modalCancel, innerDialog, innerBtn]
    )
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(modalTree))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .tabNext)
    #expect(state.focus == .focused(nodeID: 12, scopeID: 10))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(nestedTree))
    #expect(state.focus == .focused(nodeID: 21, scopeID: 20))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .exitModal)
    #expect(state.focus == .focused(nodeID: 12, scopeID: 10))
  }

  @Test("Unmounting focused node recovers deterministically to next, previous, or unfocused")
  func deterministicUnmountRecovery() {
    let n2 = SemanticNode(id: 2, role: .button, states: [.focusable])
    let n3 = SemanticNode(id: 3, role: .button, states: [.focusable])
    let n4 = SemanticNode(id: 4, role: .button, states: [.focusable])
    let tree3 = SemanticTree(
      rootID: 1,
      nodeList: [SemanticNode(id: 1, role: .window, children: [2, 3, 4]), n2, n3, n4]
    )

    var state = FocusMachineState()
    var seq = AttemptSequence()
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(tree3))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .focus(3))

    // Remove middle node (3) -> moves to next sibling (4).
    let tree2 = SemanticTree(
      rootID: 1,
      nodeList: [SemanticNode(id: 1, role: .window, children: [2, 4]), n2, n4]
    )
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(tree2))
    #expect(state.focus == .focused(nodeID: 4, scopeID: nil))

    // Remove last node (4) -> moves back to previous sibling (2).
    let tree1 = SemanticTree(
      rootID: 1,
      nodeList: [SemanticNode(id: 1, role: .window, children: [2]), n2]
    )
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(tree1))
    #expect(state.focus == .focused(nodeID: 2, scopeID: nil))

    // Remove final node (2) -> becomes unfocused.
    let tree0 = SemanticTree(rootID: 1, nodeList: [SemanticNode(id: 1, role: .window)])
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(tree0))
    #expect(state.focus == .unfocused)
  }

  @Test("2D directional focus navigation moves accurately across a grid and respects modals")
  func directionalFocusNavigation2D() {
    let tl = SemanticNode(
      id: 2,
      role: .button,
      bounds: LayoutRect(x: 0, y: 0, width: 100, height: 40),
      states: [.focusable]
    )
    let tr = SemanticNode(
      id: 3,
      role: .button,
      bounds: LayoutRect(x: 120, y: 0, width: 100, height: 40),
      states: [.focusable]
    )
    let bl = SemanticNode(
      id: 4,
      role: .button,
      bounds: LayoutRect(x: 0, y: 60, width: 100, height: 40),
      states: [.focusable]
    )
    let br = SemanticNode(
      id: 5,
      role: .button,
      bounds: LayoutRect(x: 120, y: 60, width: 100, height: 40),
      states: [.focusable]
    )
    let root = SemanticNode(id: 1, role: .window, children: [2, 3, 4, 5])
    let grid = SemanticTree(rootID: 1, nodeList: [root, tl, tr, bl, br])

    #expect(FocusNavigator.nextFocusable(from: 2, direction: .right, in: grid) == 3)
    #expect(FocusNavigator.nextFocusable(from: 2, direction: .down, in: grid) == 4)
    #expect(FocusNavigator.nextFocusable(from: 2, direction: .left, in: grid) == nil)
    #expect(FocusNavigator.nextFocusable(from: 2, direction: .up, in: grid) == nil)
    #expect(FocusNavigator.nextFocusable(from: 5, direction: .left, in: grid) == 4)
    #expect(FocusNavigator.nextFocusable(from: 5, direction: .up, in: grid) == 3)

    // State machine `.move` follows the same 2D geometry.
    var state = FocusMachineState()
    var seq = AttemptSequence()
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .treeUpdated(grid))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .focus(2))
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .move(.right))
    #expect(state.focusedNodeID == 3)
    _ = FocusStateMachine.step(state: &state, sequence: &seq, event: .move(.down))
    #expect(state.focusedNodeID == 5)

    // Modal scope traps 2D directional focus so arrows cannot escape to background controls.
    let modalBox = SemanticNode(id: 20, role: .dialog, states: [.modal], children: [3, 5])
    let modalGridRoot = SemanticNode(id: 1, role: .window, children: [2, 4, 20])
    let modalGrid = SemanticTree(rootID: 1, nodeList: [modalGridRoot, tl, bl, modalBox, tr, br])
    #expect(FocusNavigator.nextFocusable(from: 3, direction: .left, in: modalGrid) == nil)
    #expect(FocusNavigator.nextFocusable(from: 3, direction: .down, in: modalGrid) == 5)
  }
}

@Suite("AccessKitBridge")
struct AccessKitBridgeTests {
  @Test("All SemanticRole cases map to non-unknown AccessKitRoleCode values")
  func exhaustiveRoleMapping() {
    var mapped: Set<AccessKitRoleCode> = []
    for role in SemanticRole.allCases {
      let code = AccessKitRoleCode(semanticRole: role)
      #expect(code != .unknown)
      mapped.insert(code)
    }
    #expect(mapped.count == SemanticRole.allCases.count)
  }

  @Test("AccessKitDynamicLoader safely probes missing libraries without link failure")
  func dynamicLoaderSafeProbe() {
    let missingPath = "/nonexistent/serena-test/libaccesskit_missing.so"
    let probe = AccessKitDynamicLoader.probe(candidatePaths: [missingPath])
    #expect(probe.isAvailable == false)
    #expect(probe.loadedPath == nil)
    #expect(probe.symbols == nil)
    #expect(probe.probedCandidates == [missingPath])

    let loader = AccessKitDynamicLoader(candidatePaths: [missingPath])
    #expect(loader.isAvailable == false)
    #expect(loader.canDeliverNativeUpdates() == false)
    #expect(loader.hasSymbol("accesskit_node_new") == false)

    let defaultProbe = AccessKitDynamicLoader.probe()
    #if os(WASI)
      #expect(defaultProbe.probedCandidates.isEmpty)
    #else
      #expect(!defaultProbe.probedCandidates.isEmpty)
    #endif
  }

  @Test("AccessKitAdapter encodes minimal incremental updates, wire bytes, and delivery stats")
  func adapterIncrementalEncodingAndStats() {
    let prov = SourceProvenance(fileID: "App/Panel.swift", line: 20, column: 5)
    let root = SemanticNode(id: 1, role: .window, label: "App", provenance: prov, children: [2, 3])
    let input = SemanticNode(
      id: 2,
      key: "search",
      role: .textField,
      label: "Search",
      value: "hello",
      bounds: LayoutRect(x: 10, y: 10, width: 200, height: 30),
      states: [.focusable],
      supportedActions: [.focus, .setValue, .custom("clear")],
      textSelection: 0..<5,
      provenance: prov
    )
    let btn = SemanticNode(id: 3, role: .button, label: "Go", provenance: prov)
    let tree1 = SemanticTree(rootID: 1, focusedID: 2, nodeList: [root, input, btn])

    let loader = AccessKitDynamicLoader(candidatePaths: ["/nonexistent/libaccesskit.dylib"])
    var adapter = AccessKitAdapter(loader: loader)

    // 1. Initial full tree update.
    let update1 = adapter.submit(tree1)
    #expect(update1 != nil)
    #expect(update1?.isInitialTree == true)
    #expect(update1?.sequenceNumber == 1)
    #expect(update1?.nodes.count == 3)
    #expect(update1?.wireBytes.prefix(4).elementsEqual([0x53, 0x41, 0x31, 0x31]) == true)

    if let update1, let inputRec = update1.nodes.first(where: { $0.id == 2 }) {
      #expect(inputRec.roleCode == .textInput)
      #expect(update1.string(for: inputRec.key) == "search")
      #expect(update1.string(for: inputRec.label) == "Search")
      #expect(update1.string(for: inputRec.value) == "hello")
      #expect(inputRec.actionMask.contains(.setValue))
      #expect(inputRec.actionMask.contains(.hasCustomActions))
      #expect(Array(update1.customActions(for: inputRec)) == ["clear"])
      #expect(inputRec.selectionStart == 0 && inputRec.selectionEnd == 5)
    } else {
      Issue.record("Expected encoded record for node 2")
    }

    // 2. Identical submission is a no-op.
    #expect(adapter.submit(tree1) == nil)
    #expect(adapter.stats.noopSubmissions == 1)

    // 3. Incremental update: mutate node 2 value, remove node 3, update root children.
    let root2 = SemanticNode(id: 1, role: .window, label: "App", provenance: prov, children: [2])
    var input2 = input
    input2.value = "hello world"
    let tree2 = SemanticTree(rootID: 1, focusedID: 2, nodeList: [root2, input2])

    let update2 = adapter.submit(tree2)
    #expect(update2?.isInitialTree == false)
    #expect(update2?.sequenceNumber == 2)
    #expect(update2?.nodes.map(\.id) == [1, 2])
    #expect(update2?.removedNodeIDs == [3])
    #expect(adapter.stats.updatesEmitted == 2)
    #expect(adapter.stats.headlessDeliveries == 2)
    #expect(adapter.stats.totalNodesRemoved == 1)

    // 4. Deactivate suppresses updates; reactivate sends fresh initial tree.
    adapter.deactivate()
    #expect(adapter.submit(tree2) == nil)
    adapter.activate()
    let update3 = adapter.submit(tree2)
    #expect(update3?.isInitialTree == true)
    #expect(update3?.sequenceNumber == 3)
  }
}
