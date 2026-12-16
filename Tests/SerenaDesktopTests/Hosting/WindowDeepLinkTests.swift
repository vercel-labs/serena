import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

private struct Phase47RaiseTestApp: App {
  let onURL: @AppActor (URL) -> OpenURLAction.Result

  init() {
    self.onURL = { _ in .systemAction }
  }

  init(onURL: @escaping @AppActor (URL) -> OpenURLAction.Result) {
    self.onURL = onURL
  }

  var body: some Scene {
    WindowGroup(id: "main") {
      Text("Raise Test").id("raise-text")
        .onOpenURL(perform: onURL)
    }
  }
}

@Suite("Deep link window activation")
struct WindowDeepLinkTests {
  enum DeepLinkArrival: Sendable, CaseIterable {
    case beforeBootstrap, afterReady
  }

  @Test(
    "DesktopWindowLoop calls windowHost.raise() when HostEvent.openURL returns .handled",
    arguments: DeepLinkArrival.allCases)
  func desktopWindowLoopRaisesWindowOnHandledDeepLink(_ arrival: DeepLinkArrival) async throws {
    let createdHost = Mutex<MockDesktopWindowHost?>(nil)
    let receivedURLs = Mutex<[String]>([])
    let handledURLs = Mutex<[String]>([])
    let controller = DesktopAppController()
    let enqueue: @Sendable (any LiveWindowHost) -> Void = { host in
      host.enqueueSynthetic(.openURL("myapp://discard"))
      host.enqueueSynthetic(.openURL("myapp://handle/42"))
    }

    _ = try await runOffCooperativePool(name: "test.p47.deepLinkRaise") {
      try DesktopAppLauncher.run(
        makeApp: {
          Phase47RaiseTestApp { url in
            receivedURLs.withLock { $0.append(url.absoluteString) }
            if url.absoluteString.hasPrefix("myapp://handle") {
              handledURLs.withLock { $0.append(url.absoluteString) }
              return .handled
            }
            return .discarded
          }
        },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false,
          // This watchdog covers bootstrap as well as the event loop. Only raise ends the test.
          maxDurationSeconds: 120, useMockLaunchContext: true
        ),
        hooks: DesktopLoopHooks(
          initialSize: (160, 100),
          onBeforeEventLoopStart: { _, _ in
            #expect(receivedURLs.withLock { $0.isEmpty })
          }),
        controller: controller,
        windowFactory: { config in
          let mock = MockDesktopWindowHost(config: config, onRaise: { controller.requestStop() })
          createdHost.withLock { $0 = mock }
          if arrival == .beforeBootstrap { enqueue(mock) }
          return mock
        },
        onWindowsReady: { handles in
          guard arrival == .afterReady else { return }
          let first = try #require(handles.first)
          enqueue(first.host)
          controller.wake()
        }
      )
    }

    #expect(receivedURLs.withLock { $0 } == ["myapp://discard", "myapp://handle/42"])
    #expect(handledURLs.withLock { $0 } == ["myapp://handle/42"])
    #expect(createdHost.withLock { $0?.raiseCount ?? 0 } == 1)
  }
}
