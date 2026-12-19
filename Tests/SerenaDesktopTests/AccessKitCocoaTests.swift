#if os(macOS)
  import SerenaA11y
  import SerenaAccessKit
  import SerenaCore
  import SerenaHost
  import SerenaHostSPI
  import SerenaKit
  import SerenaLayout
  import SerenaUI
  import Testing

  @testable import SerenaDesktop
  @testable import SerenaMacWindow

  @Suite("AccessKit NSAccessibility round trip")
  struct AccessKitCocoaTests {
    @Test(
      "Two hidden SDL windows expose separate native buttons, including after reopen",
      .enabled(if: SerenaConfiguration.environmentVariable("SERENA_TEST_ACCESSKIT_COCOA") == "1")
    )
    func hiddenWindowActions() async throws {
      try await MainActor.run {
        let first = try HiddenWindow()
        defer { first.close() }
        let second = try HiddenWindow()
        defer { second.close() }
        try first.press(named: "Updated")
        #expect(!second.bridge.hasPendingActions)
        first.close()
        #expect(first.stats.makeStats().a11yNativeDeliveries >= 1)
        #expect(first.stats.makeStats().a11yHeadlessDeliveries == 0)
        let reopened = try HiddenWindow()
        defer { reopened.close() }
        try reopened.press(named: "Updated")
        try second.press(named: "Updated")
        #expect(!first.bridge.hasPendingActions)
      }
    }

    @Test(
      "An NSAccessibility press invokes each bound button exactly once",
      .enabled(if: SerenaConfiguration.environmentVariable("SERENA_TEST_ACCESSKIT_COCOA") == "1"),
      .serialized, arguments: [false, true]
    )
    @AppActor
    func boundButton(styled: Bool) async throws {
      let model = LoopCounterModel()
      let scene = WindowSceneDescriptor(
        id: "counter", title: "Counter", width: 240, height: 140, isGroup: false,
        makeRoot: {
          let button = Button("Count") { model.clicks += 1 }
            .id("increment-counter").accessibilityLabel("Count")
          return styled ? AnyView(button.buttonStyle(ActionButtonStyle())) : AnyView(button)
        }, applyEnvironment: { _ in }
      )
      let (state, _) = await DesktopWindowLoop.startWindowAppState(
        descriptor: scene, width: 240, height: 140, safeAreaInsets: .zero, scale: 1,
        preferNativeWebGPU: false, clipboard: MemoryClipboard(), openWindowAction: .default,
        displayRefreshHz: 60, appChannel: DesktopAppWorkChannel(),
        renderChannel: DesktopRenderSignalChannel()
      )
      let commit = await state.commitScene(at: 0, collectSemanticTree: true)
      let tree = try #require(commit)
      let button = try #require(tree.node(forKey: "increment-counter"))
      let actions = try await MainActor.run {
        let window = try HiddenWindow()
        defer { window.close() }
        var focused = tree
        focused.focusedID = button.id
        #expect(window.bridge.submit(focused))
        return try window.press(named: "Count", target: button.id)
      }
      let dispatched = await state.dispatchAccessibilityActions(actions)
      #expect(dispatched == 1)
      #expect(model.clicks == 1)
      await state.clearWakeAndDetachSurface()
    }

    @MainActor
    private final class HiddenWindow {
      let host: SDL3WindowHost
      let driver = AccessKitLiveDriver()
      let bridge: DesktopAccessibilityBridge
      let stats = DesktopSessionStatsStore(windowsOpened: 1, videoDriver: "cocoa")

      init() throws {
        host = try SDL3WindowHost(
          config: WindowConfig(title: "Accessibility test", width: 240, height: 140),
          visible: false, videoDriverOverride: "cocoa"
        )
        bridge = DesktopAccessibilityBridge(
          driver: driver, ownsDriver: true, wakeHandle: host.wakeHandle
        )
        #expect(driver.loadedPath == "<bundled:accesskit-c>")
        var tree = SemanticTree(
          rootID: 10,
          nodeList: [
            SemanticNode(
              id: 10, role: .button, label: "Initial",
              bounds: LayoutRect(x: 4, y: 4, width: 100, height: 40),
              states: [.focusable], supportedActions: [.press, .focus]
            )
          ]
        )
        #expect(bridge.install(on: host, tree: tree))
        #expect(driver.isAttachedToNativeAdapter)
        tree.nodes[10]?.label = "Updated"
        tree.focusedID = 10
        #expect(bridge.submit(tree))
      }

      @discardableResult
      func press(named name: String, target: SemanticNodeID = 10) throws
        -> [AccessKitIncomingAction]
      {
        let handle = try #require(host.nativeWindowHandle)
        driver.updateWindowState(focused: true, bounds: nil)
        #expect(MacWindowAccessibilityProbe.focusedButton(in: handle, named: name))
        #expect(MacWindowAccessibilityProbe.pressButton(in: handle, named: name))
        #expect(driver.nativeDeliveryCount >= 1)
        let actions = bridge.drainPendingActions()
        #expect(actions.contains(.init(targetID: target, action: .press)))
        return actions
      }

      func close() {
        bridge.teardown(recording: stats)
        #expect(!driver.isAttachedToNativeAdapter)
        host.close()
      }
    }
  }
#endif
