import SerenaCore
import SerenaDesktop
import SerenaHost
import SerenaHostSPI
import SerenaUI
import Synchronization
import Testing

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

private enum LifecycleSpikeError: Error, Equatable {
  case expectedSDKFailure
}

@MainActor
private final class SpikeMainActorSDK {
  func fetchAsync(tag: String) async throws -> String {
    MainActor.preconditionIsolated()
    let reply = await Task.detached(priority: .userInitiated) { () -> String in
      try? await Task.sleep(for: .milliseconds(3))
      return "sdk:\(tag)"
    }.value
    MainActor.preconditionIsolated()
    return reply
  }
}

private struct LifecycleSpikeApp: App {
  var body: some Scene {
    Window("Primary", id: "primary", width: 200, height: 140) { Text("Primary") }
    Window("Detail", id: "detail", width: 200, height: 140, autoOpen: false) { Text("Detail") }
  }
}

@Suite("Main-actor SDKs during live desktop transitions")
struct MainThreadLifecycleSpikeTests {
  #if !os(WASI)
    @Test(
      "SDL boots, serves MainActor & suspended bridge calls, handles cancel, then joins SDK work"
    )
    func lifecycle() async throws {
      guard SDL3DynamicLoader().isAvailable else { return }
      // SDL owns one process-wide driver. The watchdog also bounds any native wait regression.
      try await #require(processExitsWith: .success) {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
          _ = alarm(10)
        #endif
        try await Self.exercise()
      }
    }
  #endif

  private static func exercise() async throws {
    let steps = Mutex<[String]>([])
    let hosts = Mutex<[SDL3WindowHost]>([])
    let thread = SpikeDedicatedShellThread(name: "test.lifecycle")
    defer { thread.executor.stop() }
    let hooks = DesktopLoopHooks(
      onWindowBootstrap: { handle in
        guard handle.windowID == "detail" else { return }
        await MainActor.run { steps.withLock { $0.append("detail") } }
        let sdk = await MainActor.run { SpikeMainActorSDK() }
        let sdkReply = try await sdk.fetchAsync(tag: "detail")
        precondition(sdkReply == "sdk:detail")
        try await MainThreadBridge.runAsync {
          MainActor.preconditionIsolated()
          try await Task.sleep(for: .milliseconds(2))
          MainActor.preconditionIsolated()
          steps.withLock { $0.append("SDK") }
        }
        try await Self.exerciseErrorAndCancel()
        for host in hosts.withLock({ $0 }) {
          host.enqueueSynthetic(.liveResizeChange(true))
          host.enqueueSynthetic(.resize(width: 242, height: 145))
          host.enqueueSynthetic(.liveResizeChange(false))
          host.enqueueSynthetic(.closeRequested)
        }
      },
      onBeforeEventLoopStart: { _, _ in
        await MainActor.run { steps.withLock { $0.append("start") } }
      },
      onAfterEventLoopExit: {
        await MainActor.run { steps.withLock { $0.append("exit") } }
        try? await MainThreadBridge.runAsync {
          MainActor.preconditionIsolated()
          await Task.yield()
          steps.withLock { $0.append("exit-async") }
        }
        precondition(MainThreadBridge.run { steps.withLock { $0.append("joined") } })
      })
    let (_, stats) = try await thread.run {
      try DesktopAppLauncher.run(
        makeApp: {
          await MainActor.run { steps.withLock { $0.append("resolve") } }
          return LifecycleSpikeApp()
        },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, videoDriverOverride: "dummy",
          enableAccessibility: false, useMockLaunchContext: true),
        hooks: hooks,
        windowFactory: { config in
          let host = try SDL3WindowHost(
            config: config, visible: false, videoDriverOverride: "dummy")
          hosts.withLock { $0.append(host) }
          return host
        },
        onWindowsReady: { handles in
          await handles[0].appHost.environment.openWindow(id: "detail")
        })
    }
    precondition(stats.windowsOpened == 2 && stats.eventsDispatched >= 4)
    precondition(hosts.withLock { $0.allSatisfy { !$0.windowState.isOpen } })
    let expected = ["resolve", "start", "detail", "SDK", "exit", "exit-async", "joined"]
    precondition(steps.withLock { $0 } == expected)
    precondition(!MainThreadBridge.run { preconditionFailure("Late command ran after teardown") })
  }

  private static func exerciseErrorAndCancel() async throws {
    do {
      _ = try await MainThreadBridge.runAsync { () async throws -> Int in
        MainActor.preconditionIsolated()
        await Task.yield()
        throw LifecycleSpikeError.expectedSDKFailure
      }
      preconditionFailure("Expected error propagation from MainThreadBridge.runAsync")
    } catch let error as LifecycleSpikeError {
      precondition(error == .expectedSDKFailure)
    }

    let entered = Mutex(false)
    let task = Task {
      try await MainThreadBridge.runAsync {
        MainActor.preconditionIsolated()
        entered.withLock { $0 = true }
        try await Task.sleep(for: .seconds(5))
      }
    }
    for _ in 0..<200 where !entered.withLock({ $0 }) {
      try await Task.sleep(for: .milliseconds(2))
    }
    precondition(entered.withLock { $0 })
    task.cancel()
    do {
      try await task.value
      preconditionFailure("Expected CancellationError")
    } catch is CancellationError {
      // Expected cooperative cancellation.
    }
  }
}
