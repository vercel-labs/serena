#if os(macOS) || os(Linux)
  import SerenaA11y
  import SerenaCore
  import SerenaLayout
  import Synchronization
  import Testing

  @testable import SerenaAccessKit

  @Suite("AccessKitLiveDriver Native C-ABI Mock")
  struct AccessKitLiveDriverMockTests {
    @Test("Mock C dylib verifies upstream ABI actions, 0.0 numeric value, free tracking, teardown")
    func mockDylibEndToEndNativeDeliveryAndTeardown() throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "complete",
        config: MockDylibConfig()
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      let received = Mutex<[AccessKitIncomingAction]>([])
      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      #expect(driver.isNativeDeliveryCapable == true)
      #expect(driver.symbols.hasActionRequestFree == true)
      #expect(driver.symbols.isComplete == true)
      #expect(driver.loadedPath == artifacts.dylibPath)

      #if os(macOS)
        #expect(driver.attachNativeAdapter(windowHandle: 0) == false)
      #endif
      #expect(driver.attachNativeAdapter(windowHandle: 0x1000) == true)
      #expect(driver.isAttachedToNativeAdapter == true)

      var adapter = AccessKitAdapter(
        liveDriver: driver,
        onAction: { incoming in
          received.withLock { $0.append(incoming) }
        }
      )
      #expect(adapter.isNativeLibraryAvailable == true)

      let submitted = adapter.submit(Self.makeNativeTestTree())
      let update = try #require(submitted)
      #expect(update.nodes.count == 3)
      #expect(adapter.stats.nativeDeliveries == 1)
      #expect(adapter.stats.headlessDeliveries == 0)
      #expect(driver.nativeDeliveryCount == 1)

      Self.assertExpectedNativeActions(received.withLock { $0 })

      driver.close()
      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      try Self.assertExpectedNativeLog(log)
    }

    @Test("Every activation receives a full snapshot and counts as native delivery")
    func repeatedActivation() throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "initonce",
        config: MockDylibConfig(invokeInitTwice: true)
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      var encoder = AccessKitAdapter()
      let submittedInitial = encoder.submit(Self.makeNativeTestTree())
      let initial = try #require(submittedInitial)

      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      defer { driver.close() }
      #expect(driver.attachNativeAdapter(windowHandle: 0x1200, initialUpdate: initial) == true)
      #expect(driver.nativeDeliveryCount == 2)

      driver.close()
      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      #expect(log.contains("INIT_BUILD_1_OK"))
      #expect(log.contains("INIT_BUILD_2_NONNIL"))
    }

    @Test("Dynamic dylib missing accesskit_node_set_selected is rejected and skipped in discovery")
    func missingNodeSetSelectedRejectedAndSkipped() throws {
      let partial = try MockDylibHarness.buildMockDylib(
        tag: "nosetsel", config: MockDylibConfig(includeNodeSetSelected: false)
      )
      let complete = try MockDylibHarness.buildMockDylib(tag: "setselok", config: MockDylibConfig())
      defer {
        MockDylibHarness.cleanup(paths: [
          partial.dylibPath, partial.logPath, partial.sourcePath,
          complete.dylibPath, complete.logPath, complete.sourcePath,
        ])
      }
      let rejected = AccessKitLiveDriver(candidatePaths: [partial.dylibPath])
      #expect(!rejected.symbols.hasNodeSetSelected && !rejected.symbols.hasAllBuilderSymbols)
      #expect(!rejected.symbols.isComplete && !rejected.isNativeDeliveryCapable)
      #expect(!rejected.attachNativeAdapter(windowHandle: 0x1650))
      #expect(!AccessKitDynamicLoader.probe(candidatePaths: [partial.dylibPath]).isAvailable)

      let fallback = AccessKitLiveDriver(candidatePaths: [partial.dylibPath, complete.dylibPath])
      defer { fallback.close() }
      #expect(fallback.loadedPath == complete.dylibPath && fallback.symbols.hasNodeSetSelected)
      #expect(fallback.isNativeDeliveryCapable)
    }

    @Test("Native delivery encodes selected, selectable unselected, transitions, and omission")
    func nativeSelectionDeliveryTransitionsAndNonSelectableOmission() throws {
      let mock = try MockDylibHarness.buildMockDylib(
        tag: "selstate", config: MockDylibConfig(emitSampleActionsOnUpdate: false)
      )
      defer { MockDylibHarness.cleanup(paths: [mock.dylibPath, mock.logPath, mock.sourcePath]) }

      let driver = AccessKitLiveDriver(candidatePaths: [mock.dylibPath])
      defer { driver.close() }
      var adapter = AccessKitAdapter(liveDriver: driver)
      var tree = Self.makeSelectionTestTree()
      #expect(adapter.submit(tree, attachingWindow: 0x1800) != nil)

      tree.nodes[3]?.states.remove(.selected)
      tree.nodes[4]?.states.insert(.selected)
      tree.nodes[5]?.supportedActions = [.select]
      tree.nodes[8]?.states.remove(.selected)
      let submittedDelta = adapter.submit(tree)
      let delta = try #require(submittedDelta)
      #expect(delta.nodes.map(\.id) == [3, 4, 5, 8])

      tree.nodes[5]?.supportedActions = []
      let submittedRevert = adapter.submit(tree)
      #expect(try #require(submittedRevert).nodes.map(\.id) == [5])

      let lines = MockDylibHarness.readTextFile(path: mock.logPath)
        .split(separator: "\n").map(String.init)
      let updates = lines.filter { $0.hasPrefix("UPDATE ") }
      #expect(updates == ["UPDATE cap=8 focus=3", "UPDATE cap=4 focus=3", "UPDATE cap=1 focus=3"])
      let secondIdx = try #require(lines.firstIndex(of: "UPDATE cap=4 focus=3"))
      let thirdIdx = try #require(lines.firstIndex(of: "UPDATE cap=1 focus=3"))
      let row: (String, String) -> String = { "NODE \($0) x0=0.0 y0=0.0 x1=0.0 y1=0.0 \($1)" }
      #expect(
        lines[..<secondIdx].filter { $0.hasPrefix("NODE ") } == [
          row("id=1 role=133", "label=Main value= disabled=0 selected=none"),
          row("id=2 role=24", "label=Folders value= disabled=0 selected=none"),
          row("id=3 role=7", "label=Inbox value= disabled=0 selected=true"),
          row("id=4 role=7", "label=Drafts value= disabled=0 selected=false"),
          row("id=5 role=7", "label=Static value= disabled=0 selected=none"),
          row("id=6 role=7", "label=Locked value= disabled=1 selected=true"),
          row("id=7 role=18", "label=Compose value= disabled=0 selected=none"),
          row("id=8 role=120", "label=Mail value= disabled=0 selected=true"),
        ]
      )
      #expect(
        lines[secondIdx..<thirdIdx].filter { $0.hasPrefix("NODE ") } == [
          row("id=3 role=7", "label=Inbox value= disabled=0 selected=false"),
          row("id=4 role=7", "label=Drafts value= disabled=0 selected=true"),
          row("id=5 role=7", "label=Static value= disabled=0 selected=false"),
          row("id=8 role=120", "label=Mail value= disabled=0 selected=none"),
        ]
      )
      #expect(
        lines[thirdIdx...].filter { $0.hasPrefix("NODE ") }
          == [row("id=5 role=7", "label=Static value= disabled=0 selected=none")]
      )
    }

    @Test("Dynamic dylib missing accesskit_action_request_free is rejected")
    func missingActionRequestFreeSymbolRejected() throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "noactfree",
        config: MockDylibConfig(includeActionRequestFree: false)
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      #expect(driver.symbols.hasAllBuilderSymbols == true)
      #expect(driver.symbols.hasActionRequestFree == false)
      #expect(driver.symbols.isComplete == false)
      #expect(driver.isNativeDeliveryCapable == false)
      #expect(driver.attachNativeAdapter(windowHandle: 0x1600) == false)
    }

    @Test("Discovery skips incomplete libraries and keeps the selected one through adapter free")
    func retriesAfterIncompleteLibrary() throws {
      let partial = try MockDylibHarness.buildMockDylib(
        tag: "partial",
        config: MockDylibConfig(includeActionRequestFree: false)
      )
      defer {
        MockDylibHarness.cleanup(paths: [partial.dylibPath, partial.logPath, partial.sourcePath])
      }
      let complete = try MockDylibHarness.buildMockDylib(tag: "retry", includeQueuedRaise: true)
      defer {
        MockDylibHarness.cleanup(paths: [complete.dylibPath, complete.logPath, complete.sourcePath])
      }

      let driver = AccessKitLiveDriver(
        candidatePaths: [complete.dylibPath + "\0invalid", partial.dylibPath, complete.dylibPath]
      )
      #expect(driver.loadedPath == complete.dylibPath)
      #expect(driver.attachNativeAdapter(windowHandle: 0x1700))
      #expect(!MockDylibHarness.readTextFile(path: complete.logPath).contains("DYLIB_UNLOAD"))
      driver.close()
      let log = MockDylibHarness.readTextFile(path: complete.logPath)
      #expect(log.contains("ADAPTER_FREE"))
      #expect(!MockDylibHarness.readTextFile(path: partial.logPath).contains("ADAPTER_NEW"))
    }

    @Test("decodeTranslatedAction preserves 0.0 numeric payload even alongside string value")
    func decodeTranslatedActionPreservesZeroNumericPayload() {
      let decodedBoth = AccessKitNativeDelivery.decodeActionPayloadForTesting(
        action: UInt8(AccessKitCActionCode.setValue.rawValue),
        target: 42,
        hasData: true,
        stringValue: "zero",
        hasNumericValue: true,
        numericValue: 0.0
      )
      #expect(decodedBoth.actionCode == AccessKitCActionCode.setValue.rawValue)
      #expect(decodedBoth.targetID == 42)
      #expect(decodedBoth.textValue == "zero")
      #expect(decodedBoth.numericValue == 0.0)

      let decodedStringOnly = AccessKitNativeDelivery.decodeActionPayloadForTesting(
        action: UInt8(AccessKitCActionCode.setValue.rawValue),
        target: 43,
        hasData: true,
        stringValue: "zero",
        hasNumericValue: false,
        numericValue: 0.0
      )
      #expect(decodedStringOnly.textValue == "zero")
      #expect(decodedStringOnly.numericValue == nil)

      let decodedZeroOnly = AccessKitNativeDelivery.decodeActionPayloadForTesting(
        action: UInt8(AccessKitCActionCode.setValue.rawValue),
        target: 44,
        hasData: true,
        stringValue: nil,
        hasNumericValue: true,
        numericValue: 0.0
      )
      #expect(decodedZeroOnly.textValue == nil)
      #expect(decodedZeroOnly.numericValue == 0.0)
    }

    #if os(macOS)
      @Test("macOS rejects mock dylib missing accesskit_macos_queued_events_raise")
      func macOSRequiresQueuedEventsRaiseSymbol() throws {
        let artifacts = try MockDylibHarness.buildMockDylib(
          tag: "noraise",
          config: MockDylibConfig(includeQueuedRaise: false)
        )
        defer {
          MockDylibHarness.cleanup(
            paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
          )
        }

        let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
        #expect(driver.symbols.hasAllBuilderSymbols == true)
        #expect(driver.symbols.hasActionRequestFree == true)
        #expect(driver.symbols.hasPlatformAdapterNew == true)
        #expect(driver.symbols.hasPlatformAdapterUpdateIfActive == true)
        #expect(driver.symbols.hasPlatformAdapterFree == true)
        #expect(driver.symbols.requiresPlatformQueuedEventsRaise == true)
        #expect(driver.symbols.hasPlatformQueuedEventsRaise == false)
        #expect(driver.symbols.isComplete == false)
        #expect(driver.isNativeDeliveryCapable == false)
        #expect(driver.attachNativeAdapter(windowHandle: 0x3000) == false)
      }
    #endif
  }

  extension AccessKitLiveDriverMockTests {
    static func assertExpectedNativeActions(_ actions: [AccessKitIncomingAction]) {
      #expect(
        actions == [
          AccessKitIncomingAction(targetID: 2, action: .press),
          AccessKitIncomingAction(
            targetID: 3,
            action: .setValue,
            stringValue: "hello-native",
            numericValue: nil
          ),
          AccessKitIncomingAction(
            targetID: 4,
            action: .setValue,
            stringValue: nil,
            numericValue: 42.5
          ),
          AccessKitIncomingAction(
            targetID: 5,
            action: .setValue,
            stringValue: nil,
            numericValue: 0.0
          ),
          AccessKitIncomingAction(
            targetID: 6,
            action: .custom("7"),
            stringValue: nil,
            numericValue: 7.0
          ),
          AccessKitIncomingAction(
            targetID: 2,
            action: .scrollIntoView,
            stringValue: nil,
            numericValue: nil
          ),
        ]
      )
    }

    static func assertExpectedNativeLog(_ log: String) throws {
      #expect(log.contains("ADAPTER_NEW"))
      #expect(log.contains("UPDATE cap=3 focus=2"))
      #expect(
        log.contains("NODE id=1 role=133 x0=0.0 y0=0.0 x1=800.0 y1=600.0 label=Main")
      )
      #expect(
        log.contains("NODE id=2 role=18 x0=10.0 y0=20.0 x1=110.0 y1=56.0 label=Submit")
      )
      #expect(
        log.contains("NODE id=3 role=17 x0=10.0 y0=64.0 x1=230.0 y1=96.0 label=Query value=init")
      )
      #expect(log.contains("TREE root=1"))
      #expect(log.contains("ACTION_LEAK_CHECK allocated=6 freed=6"))
      #expect(!log.contains("ACTION_LEAK\n"))
      #if os(macOS)
        #expect(log.contains("RAISE_EVENTS"))
      #endif
      #expect(!log.contains("CONCURRENT_RACE"))
      #expect(!log.contains("DOUBLE_SUBCLASS"))

      let lines = log.split(separator: "\n").map(String.init)
      let freeIdx = try #require(lines.firstIndex(of: "ADAPTER_FREE"))
      if let unloadIdx = lines.firstIndex(of: "DYLIB_UNLOAD") {
        #expect(freeIdx < unloadIdx)
      }
    }

    static func makeNativeTestTree() -> SemanticTree {
      let prov = SourceProvenance(fileID: "App/Native.swift", line: 8, column: 2)
      let root = SemanticNode(
        id: 1,
        role: .window,
        label: "Main",
        bounds: LayoutRect(x: 0, y: 0, width: 800, height: 600),
        provenance: prov,
        children: [2, 3]
      )
      let button = SemanticNode(
        id: 2,
        role: .button,
        label: "Submit",
        bounds: LayoutRect(x: 10, y: 20, width: 100, height: 36),
        states: [.focusable],
        supportedActions: [.press, .focus],
        provenance: prov
      )
      let field = SemanticNode(
        id: 3,
        role: .textField,
        label: "Query",
        value: "init",
        bounds: LayoutRect(x: 10, y: 64, width: 220, height: 32),
        states: [.focusable],
        supportedActions: [.focus, .setValue],
        provenance: prov
      )
      return SemanticTree(rootID: 1, focusedID: 2, nodeList: [root, button, field])
    }

    static func makeSelectionTestTree() -> SemanticTree {
      let p = SourceProvenance(fileID: "App/Selection.swift", line: 1, column: 1)
      return SemanticTree(
        rootID: 1, focusedID: 3,
        nodeList: [
          SemanticNode(id: 1, role: .window, label: "Main", provenance: p, children: [2, 7, 8]),
          SemanticNode(
            id: 2, role: .list, label: "Folders", provenance: p, children: [3, 4, 5, 6]),
          SemanticNode(
            id: 3, role: .listItem, label: "Inbox", states: [.focusable, .selected],
            supportedActions: [.select, .focus], provenance: p),
          SemanticNode(
            id: 4, role: .listItem, label: "Drafts", states: [.focusable],
            supportedActions: [.select, .focus], provenance: p),
          SemanticNode(id: 5, role: .listItem, label: "Static", provenance: p),
          SemanticNode(
            id: 6, role: .listItem, label: "Locked", states: [.selected, .disabled], provenance: p),
          SemanticNode(
            id: 7, role: .button, label: "Compose", states: [.focusable],
            supportedActions: [.press, .focus], provenance: p),
          SemanticNode(
            id: 8, role: .tab, label: "Mail", states: [.focusable, .selected],
            supportedActions: [.press, .focus], provenance: p),
        ]
      )
    }
  }
#endif
