#if os(macOS) || os(Linux)
  import SerenaA11y
  import Testing

  @testable import SerenaAccessKit

  @Suite("Native AccessKit activation")
  struct AccessKitActivationTests {
    @Test("Delayed activation receives the latest full tree, then a single-node delta")
    func delayedActivation() throws {
      let mock = try MockDylibHarness.buildMockDylib(
        tag: "delayed",
        config: MockDylibConfig(delayedActivation: true, emitSampleActionsOnUpdate: false)
      )
      defer { MockDylibHarness.cleanup(paths: [mock.dylibPath, mock.logPath, mock.sourcePath]) }
      let driver = AccessKitLiveDriver(candidatePaths: [mock.dylibPath])
      defer { driver.close() }
      var adapter = AccessKitAdapter(liveDriver: driver)
      var tree = AccessKitLiveDriverMockTests.makeNativeTestTree()
      adapter.submit(tree, attachingWindow: 0x1000)
      #expect(driver.isAttachedToNativeAdapter)
      tree.nodes[2]?.label = "Latest button"
      adapter.submit(tree)
      #expect(adapter.stats.updatesEmitted == 2)
      #expect(adapter.stats.nativeDeliveries == 0)
      #expect(adapter.stats.headlessDeliveries == 0)
      driver.updateWindowState(focused: true, bounds: nil)
      tree.focusedID = 3
      adapter.submit(tree)
      #expect(adapter.stats.nativeDeliveries == 1)
      driver.updateWindowState(focused: false, bounds: nil)
      tree.nodes[3]?.value = "edit"
      adapter.submit(tree)
      #expect(adapter.stats.updatesEmitted == 4)
      #expect(adapter.stats.nativeDeliveries == 2)
      #expect(adapter.stats.headlessDeliveries == 0)
      let log = MockDylibHarness.readTextFile(path: mock.logPath)
      #expect(log.contains("UPDATE cap=3 focus=3"))
      #expect(log.contains("label=Latest button"))
      #expect(!log.contains("label=Submit"))
      #expect(log.contains("TREE root=1"))
      #expect(log.contains("UPDATE cap=1 focus=3"))
      #expect(log.contains("value=edit"))
      #expect(log.contains("FOCUS_ON"))
      #expect(log.contains("FOCUS_OFF"))
      #if os(macOS)
        #expect(log.split(separator: "\n").count(where: { $0 == "RAISE_EVENTS" }) == 5)
      #endif
    }

    @Test("Offscreen focus maps to the root on activation and on removal, then restores")
    func offscreenFocus() throws {
      let mock = try MockDylibHarness.buildMockDylib(
        tag: "offscreen", config: MockDylibConfig(emitSampleActionsOnUpdate: false)
      )
      defer { MockDylibHarness.cleanup(paths: [mock.dylibPath, mock.logPath, mock.sourcePath]) }
      let driver = AccessKitLiveDriver(candidatePaths: [mock.dylibPath])
      defer { driver.close() }
      var adapter = AccessKitAdapter(liveDriver: driver)
      var tree = AccessKitLiveDriverMockTests.makeNativeTestTree()
      tree.nodes[1]?.children = [3]
      let activation = adapter.submit(tree, attachingWindow: 0x1000)
      #expect(activation?.focusedID == nil)
      #expect(tree.focusedID == 2)
      tree.nodes[1]?.children = [2, 3]
      let restore = adapter.submit(tree)
      #expect(restore?.focusedID == 2)
      #expect(restore?.focusChanged == true)
      tree.nodes.removeValue(forKey: 2)
      let removal = adapter.submit(tree)
      #expect(removal?.focusedID == nil)
      #expect(removal?.focusChanged == true)
      #expect(adapter.previousTree?.focusedID == 2)
      let log = MockDylibHarness.readTextFile(path: mock.logPath)
      let updates = log.split(separator: "\n").filter { $0.hasPrefix("UPDATE ") }
      #expect(updates == ["UPDATE cap=2 focus=1", "UPDATE cap=2 focus=2", "UPDATE cap=1 focus=1"])
    }

    @Test("Single-tree action request layouts are rejected before attachment")
    func rejectIncompatibleABI() throws {
      let mock = try MockDylibHarness.buildMockDylib(
        tag: "singletree", config: MockDylibConfig(multiTreeABI: false)
      )
      defer { MockDylibHarness.cleanup(paths: [mock.dylibPath, mock.logPath, mock.sourcePath]) }
      let driver = AccessKitLiveDriver(candidatePaths: [mock.dylibPath])
      #expect(!driver.isNativeDeliveryCapable)
      #expect(!driver.attachNativeAdapter(windowHandle: 0x1000))
      #expect(!AccessKitDynamicLoader.probe(candidatePaths: [mock.dylibPath]).isAvailable)
    }

    @Test("Hiding an ancestor removes its focused button and reveal restores native focus")
    func hiddenSubtree() throws {
      let mock = try MockDylibHarness.buildMockDylib(
        tag: "visibility", config: MockDylibConfig(emitSampleActionsOnUpdate: false)
      )
      defer { MockDylibHarness.cleanup(paths: [mock.dylibPath, mock.logPath, mock.sourcePath]) }
      let driver = AccessKitLiveDriver(candidatePaths: [mock.dylibPath])
      defer { driver.close() }
      var adapter = AccessKitAdapter(liveDriver: driver)
      var tree = SemanticTree(
        rootID: 1, focusedID: 3,
        nodeList: [
          SemanticNode(id: 1, role: .window, children: [2]),
          SemanticNode(id: 2, role: .group, children: [3]),
          SemanticNode(id: 3, role: .button, label: "Private", supportedActions: [.press]),
        ]
      )
      adapter.submit(tree, attachingWindow: 0x1000)
      tree.nodes[2]?.states.insert(.hidden)
      let hidden = adapter.submit(tree)
      #expect(hidden?.removedNodeIDs == [2, 3])
      #expect(hidden?.focusedID == nil)
      tree.nodes[3]?.label = "Never visible"
      let suppressed = adapter.submit(tree)
      #expect(suppressed == nil)
      tree.nodes[3]?.label = "Revealed"
      tree.nodes[2]?.states.remove(.hidden)
      let revealed = adapter.submit(tree)
      #expect(revealed?.focusedID == 3)
      #expect(revealed?.nodes.count == 3)
      let log = MockDylibHarness.readTextFile(path: mock.logPath)
      #expect(log.contains("UPDATE cap=1 focus=1"))
      #expect(!log.contains("Never visible"))
      #expect(log.contains("label=Revealed"))
    }

    @Test("Deactivation invalidates the native baseline without discarding app focus")
    func deactivateAndReactivate() throws {
      let mock = try MockDylibHarness.buildMockDylib(
        tag: "reactivate", config: MockDylibConfig(emitSampleActionsOnUpdate: false)
      )
      defer { MockDylibHarness.cleanup(paths: [mock.dylibPath, mock.logPath, mock.sourcePath]) }
      let driver = AccessKitLiveDriver(candidatePaths: [mock.dylibPath])
      defer { driver.close() }
      var adapter = AccessKitAdapter(liveDriver: driver)
      var tree = AccessKitLiveDriverMockTests.makeNativeTestTree()
      adapter.submit(tree, attachingWindow: 0x1000)
      let token = try #require(driver.nativeOpLock.withLock { $0.activeToken })
      let callbacks = try #require(AccessKitCallbacks.context(token))
      callbacks.deactivate()
      #expect(callbacks.actionTarget == nil)
      tree.nodes[2]?.label = "Resumed"
      adapter.submit(tree)
      #expect(callbacks.actionTarget === driver)
      #expect(adapter.stats.nativeDeliveries == 2)
      let log = MockDylibHarness.readTextFile(path: mock.logPath)
      let updates = log.split(separator: "\n").filter { $0.hasPrefix("UPDATE ") }
      #expect(updates == ["UPDATE cap=3 focus=2", "UPDATE cap=3 focus=2"])
      #expect(log.contains("label=Resumed"))
    }

    @Test("A revealed provider receives a complete snapshot including edits made while hidden")
    func restoreCurrentTree() throws {
      let mock = try MockDylibHarness.buildMockDylib(
        tag: "panel", config: MockDylibConfig(emitSampleActionsOnUpdate: false)
      )
      defer { MockDylibHarness.cleanup(paths: [mock.dylibPath, mock.logPath, mock.sourcePath]) }
      let driver = AccessKitLiveDriver(candidatePaths: [mock.dylibPath])
      defer { driver.close() }
      var adapter = AccessKitAdapter(liveDriver: driver)
      var tree = AccessKitLiveDriverMockTests.makeNativeTestTree()
      adapter.submit(tree, attachingWindow: 0x1000)
      driver.detachNativeAdapter()
      tree.nodes[2]?.label = "Edited while hidden"
      tree.focusedID = 3
      adapter.submit(tree)
      #expect(adapter.stats.nativeDeliveries == 1)
      adapter.attachCurrentTree(windowHandle: 0x1000)
      #expect(adapter.stats.nativeDeliveries == 2)
      let log = MockDylibHarness.readTextFile(path: mock.logPath)
      #expect(log.contains("UPDATE cap=3 focus=3"))
      #expect(log.contains("label=Edited while hidden"))
      #expect(log.split(separator: "\n").count(where: { $0 == "TREE root=1" }) == 2)
    }

    @Test("Callbacks from a freed provider are released without reaching a reused window")
    func actionAfterReopen() throws {
      let mock = try MockDylibHarness.buildMockDylib(
        tag: "retired",
        config: MockDylibConfig(fireRetiredActionOnReopen: true, emitSampleActionsOnUpdate: false)
      )
      defer { MockDylibHarness.cleanup(paths: [mock.dylibPath, mock.logPath, mock.sourcePath]) }
      let driver = AccessKitLiveDriver(candidatePaths: [mock.dylibPath])
      driver.setActionCallback { _ in Issue.record("Retired provider delivered an action") }
      #expect(driver.attachNativeAdapter(windowHandle: 0x1000))
      driver.detachNativeAdapter()
      #expect(driver.attachNativeAdapter(windowHandle: 0x1000))
      driver.close()
      let log = MockDylibHarness.readTextFile(path: mock.logPath)
      #expect(log.contains("ACTION_FREE target=42"))
      #expect(log.contains("ACTION_LEAK_CHECK allocated=1 freed=1"))
    }

    @Test("Late requests use the allocator from their own pinned image")
    func distinctImageAllocators() throws {
      let config = MockDylibConfig(fireActionOnFree: true)
      let first = try MockDylibHarness.buildMockDylib(tag: "first", config: config)
      defer { MockDylibHarness.cleanup(paths: [first.dylibPath, first.logPath, first.sourcePath]) }
      let second = try MockDylibHarness.buildMockDylib(tag: "second", config: config)
      defer {
        MockDylibHarness.cleanup(paths: [second.dylibPath, second.logPath, second.sourcePath])
      }
      let a = AccessKitLiveDriver(candidatePaths: [first.dylibPath])
      let b = AccessKitLiveDriver(candidatePaths: [second.dylibPath])
      #expect(a.attachNativeAdapter(windowHandle: 0x1000))
      #expect(b.attachNativeAdapter(windowHandle: 0x2000))
      a.close()
      b.close()
      for path in [first.logPath, second.logPath] {
        let log = MockDylibHarness.readTextFile(path: path)
        #expect(log.contains("ACTION_LEAK_CHECK allocated=1 freed=1"))
        #expect(!log.contains("DYLIB_UNLOAD"))
      }
    }
  }
#endif
