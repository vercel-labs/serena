import SerenaA11y
import SerenaAccessKit
import SerenaCore
import SerenaLayout
import Synchronization
import Testing

@Suite("AccessKitLiveDriver")
struct AccessKitLiveDriverTests {
  @Test("Safe probing when libaccesskit is absent reports honest non-native capability")
  func safeProbeWhenAbsent() {
    let missingPaths = [
      "/nonexistent/serena-p8/libaccesskit_missing.dylib",
      "",
      "libaccesskit.dylib\0injected",
    ]
    let driver = AccessKitLiveDriver(candidatePaths: missingPaths)

    #expect(driver.isNativeDeliveryCapable == false)
    #expect(driver.loadedPath == nil)
    #expect(driver.probedCandidates == missingPaths)
    #expect(driver.symbols == .empty)
    #expect(driver.symbols.hasAllBuilderSymbols == false)
    #expect(driver.symbols.hasAllPlatformAdapterSymbols == false)
    #expect(driver.symbols.isComplete == false)
    #expect(driver.isAttachedToNativeAdapter == false)
    #expect(driver.nativeDeliveryCount == 0)
    #expect(driver.isClosed == false)

    let defaultDriver = AccessKitLiveDriver()
    #if os(WASI)
      #expect(defaultDriver.probedCandidates.isEmpty)
    #else
      #expect(!defaultDriver.probedCandidates.isEmpty)
    #endif
    if !defaultDriver.symbols.isComplete {
      #expect(defaultDriver.isNativeDeliveryCapable == false)
    }

    let partialBuilders = Self.makeSymbolTable(hasNodeSetBounds: false)
    #expect(partialBuilders.hasAllBuilderSymbols == false)
    #expect(partialBuilders.hasAllPlatformAdapterSymbols == true)
    #expect(partialBuilders.isComplete == false)

    let missingSetSelected = Self.makeSymbolTable(hasNodeSetSelected: false)
    #expect(missingSetSelected.hasAllBuilderSymbols == false)
    #expect(missingSetSelected.isComplete == false)

    let partialPlatform = Self.makeSymbolTable(hasPlatformAdapterUpdateIfActive: false)
    #expect(partialPlatform.hasAllBuilderSymbols == true)
    #expect(partialPlatform.hasAllPlatformAdapterSymbols == false)
    #expect(partialPlatform.isComplete == false)

    let missingActionRequestFree = Self.makeSymbolTable(hasActionRequestFree: false)
    #expect(missingActionRequestFree.hasAllBuilderSymbols == true)
    #expect(missingActionRequestFree.hasActionRequestFree == false)
    #expect(missingActionRequestFree.hasAllPlatformAdapterSymbols == true)
    #expect(missingActionRequestFree.isComplete == false)

    let missingQueuedRaise = Self.makeSymbolTable(
      hasPlatformQueuedEventsRaise: false,
      requiresPlatformQueuedEventsRaise: true
    )
    #expect(missingQueuedRaise.hasAllBuilderSymbols == true)
    #expect(missingQueuedRaise.hasAllPlatformAdapterSymbols == false)
    #expect(missingQueuedRaise.isComplete == false)
  }

  @Test("AccessKitRoleCode maps every role to exact upstream accesskit::Role C-ABI discriminants")
  func exhaustiveNativeAccessKitRoleDiscriminants() {
    let expected: [(AccessKitRoleCode, UInt8)] = [
      (.unknown, 0),
      (.textRun, 1),
      (.window, 133),
      (.group, 78),
      (.button, 18),
      (.switchControl, 29),
      (.checkBox, 15),
      (.radioButton, 16),
      (.label, 3),
      (.textInput, 17),
      (.multilineTextInput, 31),
      (.link, 5),
      (.list, 24),
      (.listItem, 7),
      (.scrollView, 108),
      (.slider, 113),
      (.dialog, 66),
      (.menu, 30),
      (.menuItem, 11),
      (.tabList, 121),
      (.tab, 120),
      (.image, 4),
      (.heading, 80),
      (.toolbar, 127),
      (.separator, 115),
      (.table, 25),
      (.row, 6),
      (.cell, 2),
      (.genericContainer, 14),
      (.webView, 132),
    ]
    #expect(expected.count == AccessKitRoleCode.allCases.count)
    for (role, discriminant) in expected {
      #expect(role.nativeAccessKitRole == discriminant)
    }
  }

  @Test("All AccessKit C action codes translate cleanly to SemanticAction payloads")
  func actionCodeRoundTripMapping() {
    let received = Mutex<[AccessKitIncomingAction]>([])
    let driver = AccessKitLiveDriver(
      candidatePaths: ["/nonexistent/libaccesskit.so"],
      onAction: { incoming in
        received.withLock { $0.append(incoming) }
      }
    )

    let cases: [(AccessKitCActionCode, SemanticAction, String?)] = [
      (.click, .press, nil),
      (.focus, .focus, nil),
      (.blur, .blur, nil),
      (.setValue, .setValue, "Serena UI"),
      (.increment, .increment, nil),
      (.decrement, .decrement, nil),
      (.scrollIntoView, .scrollIntoView, nil),
      (.collapse, .collapse, nil),
      (.expand, .expand, nil),
      (.showContextMenu, .showContextMenu, nil),
      (.customAction, .custom("archive"), "archive"),
    ]

    for (index, item) in cases.enumerated() {
      let target = UInt64(100 + index)
      let translated = driver.translateActionCode(
        item.0.rawValue,
        targetID: target,
        textValue: item.2
      )
      #expect(
        translated
          == AccessKitIncomingAction(
            targetID: SemanticNodeID(target),
            action: item.1,
            stringValue: item.2
          )
      )
      #expect(driver.dispatchRawAction(code: item.0.rawValue, targetID: target, textValue: item.2))
    }

    let snapshot = received.withLock { $0 }
    #expect(snapshot.count == cases.count)
    #expect(snapshot.first?.action == .press)
    #expect(snapshot.first?.targetID == SemanticNodeID(100))
  }

  @Test("Numeric action payloads and custom-action numeric ID fallback handle edge values safely")
  func numericPayloadAndCustomActionIDFallback() {
    let driver = AccessKitLiveDriver(candidatePaths: ["/nonexistent/libaccesskit.so"])

    let numericAction = driver.translateActionCode(
      AccessKitCActionCode.setValue.rawValue,
      targetID: 55,
      textValue: "75",
      numericValue: 75.5
    )
    #expect(numericAction?.numericValue == 75.5)

    let nanAction = driver.translateActionCode(
      AccessKitCActionCode.setValue.rawValue,
      targetID: 56,
      textValue: nil,
      numericValue: .nan
    )
    #expect(nanAction?.numericValue == nil)
    #expect(driver.translateActionCode(999, targetID: 1, textValue: nil) == nil)
    #expect(driver.dispatchRawAction(code: 999, targetID: 1) == false)

    let customZero = driver.translateActionCode(
      AccessKitCActionCode.customAction.rawValue,
      targetID: 10,
      textValue: nil,
      numericValue: 0.0
    )
    #expect(
      customZero == AccessKitIncomingAction(targetID: 10, action: .custom("0"), numericValue: 0.0)
    )

    let customNeg = driver.translateActionCode(
      AccessKitCActionCode.customAction.rawValue,
      targetID: 11,
      textValue: nil,
      numericValue: -3.0
    )
    #expect(
      customNeg == AccessKitIncomingAction(targetID: 11, action: .custom("-3"), numericValue: -3.0)
    )

    for invalid: Double? in [nil, .nan, .infinity, 1e20, 1.5] {
      #expect(
        driver.translateActionCode(
          AccessKitCActionCode.customAction.rawValue,
          targetID: 12,
          textValue: nil,
          numericValue: invalid
        ) == nil
      )
    }
  }
}

extension AccessKitLiveDriverTests {
  @Test("Callbacks execute outside the lock and close isolates subsequent operations")
  func reentrantCallbackAndCloseIsolation() {
    let driver = AccessKitLiveDriver(candidatePaths: ["/nonexistent/libaccesskit.so"])
    let reentered = Mutex(false)
    driver.setActionCallback { _ in
      driver.clearActionCallback()
      reentered.withLock { $0 = true }
    }
    #expect(driver.hasActionCallback == true)
    #expect(
      driver.dispatchIncomingAction(AccessKitIncomingAction(targetID: 1, action: .press)) == true
    )
    #expect(reentered.withLock { $0 } == true)
    #expect(driver.hasActionCallback == false)
    #expect(
      driver.dispatchIncomingAction(AccessKitIncomingAction(targetID: 1, action: .press)) == false
    )

    driver.close()
    driver.close()
    #expect(driver.isClosed == true)
    #expect(driver.isNativeDeliveryCapable == false)
    driver.setActionCallback { _ in Issue.record("Closed driver must not invoke callback") }
    #expect(driver.hasActionCallback == false)
    #expect(
      driver.dispatchIncomingAction(AccessKitIncomingAction(targetID: 1, action: .focus)) == false
    )
  }

  @Test("Concurrent callback registration, clearing, and action dispatch stay thread-safe")
  func concurrentCallbackRegistrationAndDispatch() async {
    let driver = AccessKitLiveDriver(candidatePaths: ["/nonexistent/libaccesskit.dylib"])
    let counter = Atomic<Int>(0)

    await withTaskGroup(of: Void.self) { group in
      for worker in 0..<8 {
        group.addTask {
          for step in 0..<40 {
            if (worker + step).isMultiple(of: 3) {
              driver.setActionCallback { _ in
                counter.wrappingAdd(1, ordering: .relaxed)
              }
            } else if (worker + step).isMultiple(of: 5) {
              driver.clearActionCallback()
            } else {
              _ = driver.dispatchRawAction(
                code: AccessKitCActionCode.click.rawValue,
                targetID: UInt64(step + 1)
              )
            }
          }
        }
      }
    }

    driver.setActionCallback { _ in
      counter.wrappingAdd(1, ordering: .relaxed)
    }
    let beforeFinal = counter.load(ordering: .acquiring)
    #expect(driver.dispatchRawAction(code: AccessKitCActionCode.focus.rawValue, targetID: 7))
    #expect(counter.load(ordering: .acquiring) == beforeFinal + 1)
    driver.clearActionCallback()
    #expect(driver.hasActionCallback == false)
  }

  @Test("AccessKitAdapter wires liveDriver and onAction with honest delivery stats")
  func adapterWithLiveDriverAndActionRouting() {
    let (tree1, tree2) = Self.makeSampleTrees()
    let driver = AccessKitLiveDriver(candidatePaths: ["/nonexistent/libaccesskit.dylib"])
    let captured = Mutex<[AccessKitIncomingAction]>([])
    var adapter = AccessKitAdapter(
      liveDriver: driver,
      onAction: { action in
        captured.withLock { $0.append(action) }
      }
    )

    #expect(adapter.isNativeLibraryAvailable == false)
    #expect(adapter.liveDriver === driver)

    let first = adapter.submit(tree1)
    #expect(first?.isInitialTree == true)
    #expect(first?.nodes.count == 3)
    #expect(adapter.stats.nativeAvailable == false)
    #expect(adapter.stats.nativeDeliveries == 0)
    #expect(adapter.stats.headlessDeliveries == 1)
    #expect(driver.nativeDeliveryCount == 0)

    let second = adapter.submit(tree2)
    #expect(second?.isInitialTree == false)
    #expect(second?.nodes.map(\.id) == [2, 3])
    #expect(adapter.stats.nativeDeliveries == 0)
    #expect(adapter.stats.headlessDeliveries == 2)

    #expect(driver.dispatchRawAction(code: AccessKitCActionCode.click.rawValue, targetID: 2))
    #expect(
      driver.dispatchRawAction(
        code: AccessKitCActionCode.setValue.rawValue,
        targetID: 3,
        textValue: "typed"
      )
    )
    #expect(
      adapter.dispatchIncomingAction(
        AccessKitIncomingAction(targetID: 2, action: .scrollIntoView)
      )
    )
    #expect(
      captured.withLock { $0 } == [
        AccessKitIncomingAction(targetID: 2, action: .press),
        AccessKitIncomingAction(targetID: 3, action: .setValue, stringValue: "typed"),
        AccessKitIncomingAction(targetID: 2, action: .scrollIntoView),
      ]
    )

    adapter.onAction = nil
    #expect(driver.hasActionCallback == false)
    #expect(
      driver.dispatchRawAction(code: AccessKitCActionCode.blur.rawValue, targetID: 3) == false)

    let directHits = Mutex(0)
    let standalone = AccessKitAdapter(onAction: { _ in directHits.withLock { $0 += 1 } })
    #expect(
      standalone.dispatchIncomingAction(AccessKitIncomingAction(targetID: 9, action: .expand))
    )
    #expect(directHits.withLock { $0 } == 1)
  }

  private static func makeSymbolTable(
    hasNodeSetBounds: Bool = true,
    hasNodeSetSelected: Bool = true,
    hasActionRequestFree: Bool = true,
    hasPlatformAdapterUpdateIfActive: Bool = true,
    hasPlatformQueuedEventsRaise: Bool = true,
    requiresPlatformQueuedEventsRaise: Bool = false
  ) -> AccessKitLiveSymbolTable {
    AccessKitLiveSymbolTable(
      hasNodeNew: true,
      hasNodeSetLive: true,
      hasNodeSetLabel: true,
      hasNodePushChild: true,
      hasNodeSetBounds: hasNodeSetBounds,
      hasNodeAddAction: true,
      hasNodeSetValue: true,
      hasNodeSetDisabled: true,
      hasNodeSetSelected: hasNodeSetSelected,
      hasTextRunSymbols: true,
      hasTreeNew: true,
      hasTreeUpdateWithCapacityAndFocus: true,
      hasTreeUpdatePushNode: true,
      hasTreeUpdateSetTree: true,
      hasTreeUpdateFree: true,
      hasActionRequestFree: hasActionRequestFree,
      hasPlatformAdapterNew: true,
      hasPlatformAdapterUpdateIfActive: hasPlatformAdapterUpdateIfActive,
      hasPlatformAdapterFree: true,
      hasPlatformQueuedEventsRaise: hasPlatformQueuedEventsRaise,
      requiresPlatformQueuedEventsRaise: requiresPlatformQueuedEventsRaise
    )
  }

  private static func makeSampleTrees() -> (SemanticTree, SemanticTree) {
    let prov = SourceProvenance(fileID: "App/Demo.swift", line: 12, column: 3)
    let root = SemanticNode(
      id: 1,
      role: .window,
      label: "Demo",
      provenance: prov,
      children: [2, 3]
    )
    let button = SemanticNode(
      id: 2,
      key: "submit",
      role: .button,
      label: "Submit",
      bounds: LayoutRect(x: 16, y: 16, width: 100, height: 36),
      states: [.focusable],
      supportedActions: [.press, .focus],
      provenance: prov
    )
    let field = SemanticNode(
      id: 3,
      key: "query",
      role: .textField,
      label: "Query",
      value: "initial",
      bounds: LayoutRect(x: 16, y: 64, width: 220, height: 32),
      states: [.focusable],
      supportedActions: [.focus, .setValue],
      provenance: prov
    )
    var updatedField = field
    updatedField.value = "next"
    return (
      SemanticTree(rootID: 1, focusedID: 2, nodeList: [root, button, field]),
      SemanticTree(rootID: 1, focusedID: 3, nodeList: [root, button, updatedField])
    )
  }
}
