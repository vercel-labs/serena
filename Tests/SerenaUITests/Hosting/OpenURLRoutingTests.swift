import Observation
import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRender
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

private struct OpenURLReaderHarness: View {
  @Environment(\.openURL) private var openURL
  @Environment(\.revealFile) private var revealFile
  let onCapture: @AppActor (OpenURLAction, RevealFileAction) -> Void

  var body: some View {
    onCapture(openURL, revealFile)
    return Text("env-reader").id("env-reader")
  }
}

@AppActor
@Observable
private final class Phase47DeepLinkToggleModel {
  var showInner: Bool = true
  var unrelatedTick: Int = 0
}

private struct Phase47CachedDeepLinkView: View {
  let model: Phase47DeepLinkToggleModel
  let onInner: @AppActor (URL) -> OpenURLAction.Result
  let onOuter: @AppActor (URL) -> OpenURLAction.Result

  var body: some View {
    VStack {
      Text("tick:\(model.unrelatedTick)").id("tick")
      if model.showInner {
        ObservedSubtree(id: "deep-link-inner") {
          Text("inner").id("inner-node")
            .onOpenURL(perform: onInner)
        }
      }
    }
    .onOpenURL(perform: onOuter)
  }
}

@Suite(".onOpenURL Routing, OpenURLAction.Result, @Environment(\\.revealFile), & ABI")
struct OpenURLRoutingTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("ABI size invariants hold after adding OpenURLAction.Result and revealFile")
  func abiSizeInvariants() {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
    #expect(MemoryLayout<GPUInstance>.size == 128)
  }

  @Test(".onOpenURL String, URL, & Result overloads propagate innermost-to-outermost cleanly")
  @AppActor
  func onOpenURLPropagationAndShortCircuit() async throws {
    @AppActor
    final class RoutingProbe {
      var log: [String] = []
      var innerResult: OpenURLAction.Result = .handled
      var outerResult: OpenURLAction.Result = .handled
      var bringToFrontCount = 0
    }
    let probe = RoutingProbe()

    let host = await SerenaAppHost.start(
      root: VStack {
        Text("leaf").id("leaf")
          .onOpenURL { (url: URL) -> OpenURLAction.Result in
            probe.log.append("inner:\(url.absoluteString)")
            return probe.innerResult
          }
      }
      .onOpenURL { (url: URL) -> OpenURLAction.Result in
        probe.log.append("outer:\(url.absoluteString)")
        return probe.outerResult
      },
      width: 320,
      height: 200,
      preferNativeWebGPU: false
    )
    host.onBringToFrontRequested = { probe.bringToFrontCount += 1 }
    await host.commit()

    // 1. Inner .handled stops propagation and triggers bring-to-front.
    probe.innerResult = .handled
    #expect(host.dispatchOpenURL("myapp://notes/1") == .handled)
    #expect(probe.log == ["inner:myapp://notes/1"])
    #expect(probe.bringToFrontCount == 1)
    #expect(host.consumeBringToFrontRequested())
    #expect(!host.consumeBringToFrontRequested())

    // 2. Inner .discarded stops propagation and does NOT trigger bring-to-front.
    probe.log.removeAll()
    probe.innerResult = .discarded
    #expect(host.dispatchOpenURL("myapp://notes/2") == .discarded)
    #expect(probe.log == ["inner:myapp://notes/2"])
    #expect(probe.bringToFrontCount == 1)
    #expect(!host.consumeBringToFrontRequested())

    // 3. Inner .systemAction propagates to outer .handled.
    probe.log.removeAll()
    probe.innerResult = .systemAction
    probe.outerResult = .handled
    let url3 = try #require(URL(string: "myapp://notes/3"))
    #expect(host.dispatchOpenURL(url3) == .handled)
    #expect(probe.log == ["inner:myapp://notes/3", "outer:myapp://notes/3"])
    #expect(probe.bringToFrontCount == 2)
    #expect(host.consumeBringToFrontRequested())

    // 4. All .systemAction returns .systemAction without bringing window to front.
    probe.log.removeAll()
    probe.outerResult = .systemAction
    #expect(host.dispatchOpenURL("myapp://notes/4") == .systemAction)
    #expect(probe.log == ["inner:myapp://notes/4", "outer:myapp://notes/4"])
    #expect(probe.bringToFrontCount == 2)

    // 5. Unsafe schemes are rejected before invoking any handler.
    probe.log.removeAll()
    #expect(host.dispatchOpenURL("javascript:alert(1)") == .discarded)
    #expect(host.dispatchOpenURL("file:///etc/passwd") == .discarded)
    #expect(host.dispatchOpenURL("myapp://bad\0nul") == .discarded)
    #expect(probe.log.isEmpty)
  }

  @Test(".onOpenURL Void String and Void URL overloads handle incoming HostEvent.openURL")
  @AppActor
  func voidOverloadsAndHostEventDispatch() async throws {
    var receivedStrings: [String] = []
    var receivedURLs: [URL] = []

    let stringHost = await SerenaAppHost.start(
      root: Text("str").onOpenURL { (raw: String) in receivedStrings.append(raw) },
      width: 200,
      height: 100,
      preferNativeWebGPU: false
    )
    await stringHost.commit()
    try await stringHost.dispatch(.openURL("myapp://string/1"))
    #expect(stringHost.lastOpenURLResult == .handled)
    #expect(receivedStrings == ["myapp://string/1"])
    #expect(stringHost.consumeBringToFrontRequested())

    let urlHost = await SerenaAppHost.start(
      root: Text("url").onOpenURL { (url: URL) in receivedURLs.append(url) },
      width: 200,
      height: 100,
      preferNativeWebGPU: false
    )
    urlHost.applySceneEnvironment { env in
      env.appMetadata = AppMetadata(
        identifier: "com.acme.allowed", displayName: "Allowed", urlSchemes: ["acme"]
      )
    }
    await urlHost.commit()
    try await urlHost.dispatch(.openURL("acme://doc/9"))
    try await urlHost.dispatch(.openURL("other://doc/10"))
    #expect(receivedURLs.map(\.absoluteString) == ["acme://doc/9"])
    #expect(urlHost.lastOpenURLResult == .discarded)
  }

  @Test(".onOpenURL survives ObservedSubtree cache reuse and unmounts cleanly")
  @AppActor
  func onOpenURLSurvivesObservedSubtreeReuse() async throws {
    let model = Phase47DeepLinkToggleModel()
    var hits: [String] = []
    let host = await SerenaAppHost.start(
      root: Phase47CachedDeepLinkView(
        model: model,
        onInner: { url in
          hits.append("inner:\(url.absoluteString)")
          return .handled
        },
        onOuter: { url in
          hits.append("outer:\(url.absoluteString)")
          return .handled
        }
      ),
      width: 240,
      height: 160,
      preferNativeWebGPU: false
    )
    await host.commit()
    let evalsAfterFirst = host.evaluationCount(forSubtree: "deep-link-inner")
    #expect(evalsAfterFirst == 1)

    // Mutate unrelated root state so ObservedSubtree is reused from cache.
    model.unrelatedTick += 1
    await host.commit()
    #expect(host.evaluationCount(forSubtree: "deep-link-inner") == 1)

    #expect(host.dispatchOpenURL("myapp://cached") == .handled)
    #expect(hits == ["inner:myapp://cached"])

    // Unmount inner subtree; outer handler now handles URLs.
    hits.removeAll()
    model.showInner = false
    await host.commit()
    #expect(host.dispatchOpenURL("myapp://after-unmount") == .handled)
    #expect(hits == ["outer:myapp://after-unmount"])
  }

  @Test("@Environment(\\.openURL) & @Environment(\\.revealFile) delegate safely with sanitization")
  @AppActor
  func environmentOpenURLAndRevealFile() async throws {
    let mockDriver = MockDesktopLauncherDriver()
    let services = OSDesktopServices(driver: mockDriver)
    var capturedOpen: OpenURLAction?
    var capturedReveal: RevealFileAction?

    let host = await SerenaAppHost.start(
      root: OpenURLReaderHarness { open, reveal in
        capturedOpen = open
        capturedReveal = reveal
      }
      .environment(\.desktopServices, services),
      width: 240,
      height: 120,
      preferNativeWebGPU: false
    )
    await host.commit()

    let openURL = try #require(capturedOpen)
    let revealFile = try #require(capturedReveal)

    // openURL returns .systemAction for valid external URLs and .discarded for unsafe ones.
    #expect(openURL("https://swift.org/download") == .systemAction)
    #expect(openURL(try #require(URL(string: "mailto:team@serena.dev"))) == .systemAction)
    #expect(openURL("javascript:alert(1)") == .discarded)
    #expect(openURL("file:///etc/passwd") == .discarded)
    #expect(openURL("https://example.com/\nctrl") == .discarded)
    #expect(mockDriver.openedURLs == ["https://swift.org/download", "mailto:team@serena.dev"])

    // Custom String -> Result OpenURLAction works cleanly.
    let customOpen = OpenURLAction { (raw: String) -> OpenURLAction.Result in
      raw.hasPrefix("https://allowed.dev") ? .handled : .discarded
    }
    #expect(customOpen("https://allowed.dev/a") == .handled)
    #expect(customOpen("https://blocked.dev/b") == .discarded)

    // revealFile delegates valid paths & local file URLs, rejects traversal/control/remote URLs.
    #expect(await revealFile("/tmp/report..v2.pdf") == .launched)
    #expect(await revealFile(URL(fileURLWithPath: "/tmp/export.png")) == .launched)
    #expect(
      await revealFile(try #require(URL(string: "file://localhost/tmp/local-ok.txt"))) == .launched
    )
    #expect(
      await revealFile(try #require(URL(string: "file://evil.example/share/a.txt"))) == .invalidPath
    )
    #expect(await revealFile("") == .invalidPath)
    #expect(await revealFile("/tmp/../etc/passwd") == .invalidPath)
    #expect(await revealFile("a\\..\\b") == .invalidPath)
    #expect(await revealFile("/tmp/bad\0nul") == .invalidPath)
    #expect(await revealFile("/tmp/bad\nline") == .invalidPath)
    #expect(await revealFile(try #require(URL(string: "https://example.com/a"))) == .invalidPath)
    #expect(
      mockDriver.revealedPaths == ["/tmp/report..v2.pdf", "/tmp/export.png", "/tmp/local-ok.txt"]
    )

    // Explicit .environment(\.revealFile, ...) override takes precedence over desktopServices.
    let customReveals = Mutex<[String]>([])
    var overriddenReveal: RevealFileAction?
    let overrideHost = await SerenaAppHost.start(
      root: OpenURLReaderHarness { _, reveal in overriddenReveal = reveal }
        .environment(\.desktopServices, services)
        .environment(
          \.revealFile,
          RevealFileAction { path in
            customReveals.withLock { $0.append(path) }
          }),
      width: 240,
      height: 120,
      preferNativeWebGPU: false
    )
    await overrideHost.commit()
    let customReveal = try #require(overriddenReveal)
    #expect(await customReveal("/tmp/custom.txt") == .launched)
    #expect(customReveals.withLock { $0 } == ["/tmp/custom.txt"])
    #expect(
      mockDriver.revealedPaths == ["/tmp/report..v2.pdf", "/tmp/export.png", "/tmp/local-ok.txt"]
    )
  }

  @Test("DesktopShellServicesRuntime filters, caps, drains, and clears queued open URLs")
  func desktopShellRuntimeOpenURLQueueLifecycle() {
    let runtime = DesktopShellServicesRuntime(
      commandMenus: [],
      useLiveOSDrivers: false,
      explicitMetadata: AppMetadata(
        identifier: "com.acme.queue", displayName: "Queue", urlSchemes: ["acme"]
      )
    )
    runtime.enqueueIncomingOpenURLs([
      "acme://note/1",
      "javascript:alert(1)",
      "other://blocked/2",
      "ACME://note/3",
    ])
    #expect(runtime.hasPendingOpenURLs)
    #expect(runtime.drainPendingOpenURLs() == ["acme://note/1", "ACME://note/3"])
    #expect(!runtime.hasPendingOpenURLs)
    #expect(runtime.drainPendingOpenURLs().isEmpty)

    // Bounded to maxLaunchURLCount (64).
    let flood = (0..<80).map { "acme://flood/\($0)" }
    runtime.enqueueIncomingOpenURLs(flood)
    let drained = runtime.drainPendingOpenURLs()
    #expect(drained.count == OpenURLValidator.maxLaunchURLCount)
    #expect(drained.first == "acme://flood/0")
    #expect(drained.last == "acme://flood/63")

    // Post-shutdown rejects further enqueues and drains empty.
    runtime.enqueueIncomingOpenURLs(["acme://before-shutdown"])
    runtime.shutdown()
    runtime.enqueueIncomingOpenURLs(["acme://after-shutdown"])
    #expect(!runtime.hasPendingOpenURLs)
    #expect(runtime.drainPendingOpenURLs().isEmpty)
  }
}
