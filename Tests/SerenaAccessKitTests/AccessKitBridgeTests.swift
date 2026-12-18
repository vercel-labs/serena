import SerenaA11y
import SerenaAccessKit
import SerenaCore
import SerenaLayout
import Testing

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
