import SerenaA11y
import SerenaHostSPI
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

@Suite("DesktopAppLauncher Edge Cases & Regressions", .serialized)
struct DesktopWindowLoopRegressionTests {
  @Test("NamedScene-only app synthesizes a window and respects maxFrames and maxDurationSeconds")
  func namedSceneFallbackAndLimits() async throws {
    let openedConfig = Mutex<WindowConfig?>(nil)
    let statsMaxFrames = try await runOffCooperativePool(name: "test.desktop.maxframes") {
      try DesktopAppLauncher.run(
        makeApp: { NamedOnlyApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false,
          maxFrames: 1, useMockLaunchContext: true
        ),
        windowFactory: { cfg in
          openedConfig.withLock { $0 = cfg }
          return MockDesktopWindowHost(config: cfg)
        }
      )
    }
    let cfg = try #require(openedConfig.withLock { $0 })
    #expect(cfg.title == "catalog-preview")
    #expect(cfg.width == 480)
    #expect(cfg.height == 320)
    #expect(statsMaxFrames.windowsOpened == 1)
    #expect(statsMaxFrames.framesPresented == 1)
    #expect(statsMaxFrames.idleWaits == 0)

    // The session clock includes bootstrap, so the deadline can precede the first frame.
    let limitMilliseconds = 150
    let lifetimes = Mutex<[Duration]>([])
    let statsDuration = try await runOffCooperativePool(name: "test.desktop.maxdur") {
      try DesktopAppLauncher.run(
        makeApp: { NamedOnlyApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false,
          maxDurationSeconds: Double(limitMilliseconds) / 1_000, useMockLaunchContext: true
        ),
        windowFactory: { config in
          let opened = ContinuousClock.now
          return MockDesktopWindowHost(
            config: config,
            onBeforeClose: { lifetimes.withLock { $0.append(opened.duration(to: .now)) } }
          )
        }
      )
    }
    #expect(statsDuration.windowsOpened == 1)
    let durations = lifetimes.withLock { $0 }
    #expect(durations.count == 1)
    let lifetime = try #require(durations.first)
    #expect(lifetime >= .milliseconds(limitMilliseconds))
  }

  @Test("maxDurationSeconds greatestFiniteMagnitude clamps safely without integer overflow")
  func maxDurationGreatestFiniteMagnitudeClampsSafely() async throws {
    let controller = DesktopAppController()
    let stats = try await runOffCooperativePool(name: "test.desktop.clamp") {
      try DesktopAppLauncher.run(
        makeApp: { SingleWindowLoopApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false,
          maxDurationSeconds: .greatestFiniteMagnitude, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { _ in
          try? await Task.sleep(for: .milliseconds(15))
          controller.requestStop()
        }
      )
    }
    #expect(stats.windowsOpened == 1)
    #expect(stats.framesPresented >= 1)
  }

  @Test("Scene .environment and .preferredTheme propagate to live SerenaAppHost")
  func sceneEnvironmentAndThemePropagation() async throws {
    let observedLabel = Mutex<String?>(nil)
    let observedTheme = Mutex<Theme?>(nil)
    let controller = DesktopAppController()
    _ = try await runOffCooperativePool(name: "test.desktop.env") {
      try DesktopAppLauncher.run(
        makeApp: { StyledDesktopLoopApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, enableAccessibility: false,
          useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { handles in
          let handle = try #require(handles.first)
          let theme = await handle.appHost.environment.theme
          let tree = await handle.appHost.semanticTree
          let label = tree.nodes.values.first(where: { $0.key == "styled-env-probe" })?.label
          observedTheme.withLock { $0 = theme }
          observedLabel.withLock { $0 = label }
          controller.requestStop()
        }
      )
    }
    #expect(observedTheme.withLock { $0 } == StyledDesktopLoopApp.customDarkTheme)
    #expect(observedLabel.withLock { $0 } == "injected-tag|small|dark")
  }

  @Test("maxFrames 0 and pre-launch requestStop exit cleanly without entering the loop")
  func maxFramesZeroAndPreLaunchStop() async throws {
    let zeroStats = try await runOffCooperativePool(name: "test.desktop.zero") {
      try DesktopAppLauncher.run(
        makeApp: { SingleWindowLoopApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, enableAccessibility: false, maxFrames: 0,
          useMockLaunchContext: true
        ),
        windowFactory: { MockDesktopWindowHost(config: $0) }
      )
    }
    #expect(zeroStats.windowsOpened == 1)
    #expect(zeroStats.framesPresented == 0)
    #expect(zeroStats.idleWaits == 0)

    let preStopped = DesktopAppController()
    preStopped.requestStop()
    let readyInvoked = Mutex(false)
    let hostBox = Mutex<MockDesktopWindowHost?>(nil)
    _ = try await runOffCooperativePool(name: "test.desktop.prestop") {
      try DesktopAppLauncher.run(
        makeApp: { SingleWindowLoopApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, enableAccessibility: false,
          useMockLaunchContext: true
        ),
        controller: preStopped,
        windowFactory: { cfg in
          let mock = MockDesktopWindowHost(config: cfg)
          hostBox.withLock { $0 = mock }
          return mock
        },
        onWindowsReady: { _ in readyInvoked.withLock { $0 = true } }
      )
    }
    #expect(!readyInvoked.withLock { $0 })
    #expect(hostBox.withLock { $0?.closeCount } == 1)
  }

  @Test("Pre-launch requestClose and bootstrap closeRequested prune windows before onWindowsReady")
  func preLaunchCloseAndBootstrapClosePrunedBeforeReady() async throws {
    let preClosed = DesktopAppController()
    preClosed.requestClose(windowID: "primary")
    let readyFromController = Mutex<[String]>([])
    let controllerHosts = Mutex<[MockDesktopWindowHost]>([])
    _ = try await runOffCooperativePool(name: "test.desktop.preclose") {
      try DesktopAppLauncher.run(
        makeApp: { MultiWindowLoopApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, enableAccessibility: false,
          useMockLaunchContext: true
        ),
        controller: preClosed,
        windowFactory: { cfg in
          let mock = MockDesktopWindowHost(config: cfg)
          controllerHosts.withLock { $0.append(mock) }
          return mock
        },
        onWindowsReady: { handles in
          readyFromController.withLock { $0 = handles.map(\.windowID) }
          preClosed.requestStop()
        }
      )
    }
    #expect(readyFromController.withLock { $0 } == ["inspector"])
    #expect(controllerHosts.withLock { $0.allSatisfy { $0.closeCount == 1 } })

    // Window 1 already receives `.closeRequested` during bootstrap -> pruned before onWindowsReady.
    let bootController = DesktopAppController()
    let readyAfterBootstrap = Mutex<[String]>([])
    let bootHosts = Mutex<[MockDesktopWindowHost]>([])
    _ = try await runOffCooperativePool(name: "test.desktop.bootclose") {
      try DesktopAppLauncher.run(
        makeApp: { MultiWindowLoopApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, enableAccessibility: false,
          useMockLaunchContext: true
        ),
        controller: bootController,
        windowFactory: { cfg in
          let mock = MockDesktopWindowHost(config: cfg)
          if cfg.title == "Primary" {
            mock.enqueueSynthetic(.closeRequested)
          }
          bootHosts.withLock { $0.append(mock) }
          return mock
        },
        onWindowsReady: { handles in
          readyAfterBootstrap.withLock { $0 = handles.map(\.windowID) }
          bootController.requestStop()
        }
      )
    }
    #expect(readyAfterBootstrap.withLock { $0 } == ["inspector"])
    #expect(bootHosts.withLock { $0.allSatisfy { $0.closeCount == 1 } })
  }

  @Test("EmptyScene and invalid launch options fail fast with structured DesktopAppError")
  func emptySceneAndInvalidOptionsErrors() async {
    await #expect(throws: DesktopAppError.noScenesDeclared) {
      try await runOffCooperativePool(name: "test.desktop.empty") {
        try DesktopAppLauncher.run(
          makeApp: { EmptyLoopApp() },
          options: DesktopLaunchOptions(
            preferNativeWebGPU: false, visible: false, enableAccessibility: false,
            useMockLaunchContext: true
          ),
          windowFactory: { MockDesktopWindowHost(config: $0) }
        )
      }
    }

    await #expect(throws: DesktopAppError.invalidConfiguration("maxFrames must be non-negative")) {
      try await runOffCooperativePool(name: "test.desktop.negframes") {
        try DesktopAppLauncher.run(
          makeApp: { SingleWindowLoopApp() },
          options: DesktopLaunchOptions(
            preferNativeWebGPU: false, visible: false, enableAccessibility: false, maxFrames: -1,
            useMockLaunchContext: true
          ),
          windowFactory: { MockDesktopWindowHost(config: $0) }
        )
      }
    }

    await #expect(
      throws: DesktopAppError.invalidConfiguration("maxDurationSeconds must be positive and finite")
    ) {
      try await runOffCooperativePool(name: "test.desktop.nandur") {
        try DesktopAppLauncher.run(
          makeApp: { SingleWindowLoopApp() },
          options: DesktopLaunchOptions(
            preferNativeWebGPU: false,
            visible: false,
            enableAccessibility: false,
            maxDurationSeconds: .nan, useMockLaunchContext: true
          ),
          windowFactory: { MockDesktopWindowHost(config: $0) }
        )
      }
    }
  }

  @Test("Partial window open failure and callback error tear down already-opened windows cleanly")
  func partialOpenFailureAndCallbackErrorCleanup() async throws {
    let firstWindowBox = Mutex<MockDesktopWindowHost?>(nil)
    let creationCount = Mutex(0)
    await #expect(throws: TestWindowError.secondWindowFailed) {
      try await runOffCooperativePool(name: "test.desktop.partial") {
        try DesktopAppLauncher.run(
          makeApp: { MultiWindowLoopApp() },
          options: DesktopLaunchOptions(
            preferNativeWebGPU: false, visible: false, enableAccessibility: false,
            useMockLaunchContext: true
          ),
          windowFactory: { cfg in
            let idx = creationCount.withLock { current -> Int in
              let next = current
              current += 1
              return next
            }
            if idx == 1 {
              throw TestWindowError.secondWindowFailed
            }
            let mock = MockDesktopWindowHost(config: cfg)
            firstWindowBox.withLock { $0 = mock }
            return mock
          }
        )
      }
    }
    let firstWindow = try #require(firstWindowBox.withLock { $0 })
    #expect(firstWindow.closeCount == 1)
    #expect(!firstWindow.windowState.isOpen)

    let callbackHostBox = Mutex<MockDesktopWindowHost?>(nil)
    await #expect(throws: TestWindowError.callbackFailed) {
      try await runOffCooperativePool(name: "test.desktop.cberr") {
        try DesktopAppLauncher.run(
          makeApp: { SingleWindowLoopApp() },
          options: DesktopLaunchOptions(
            preferNativeWebGPU: false, visible: false, enableAccessibility: false,
            useMockLaunchContext: true
          ),
          windowFactory: { cfg in
            let mock = MockDesktopWindowHost(config: cfg)
            callbackHostBox.withLock { $0 = mock }
            return mock
          },
          onWindowsReady: { _ in
            throw TestWindowError.callbackFailed
          }
        )
      }
    }
    let callbackHost = try #require(callbackHostBox.withLock { $0 })
    #expect(callbackHost.closeCount == 1)
  }
}
