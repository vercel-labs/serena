#if os(macOS) && canImport(NIOPosix)
  #if canImport(FoundationEssentials)
    import FoundationEssentials
  #else
    import Foundation
  #endif
  import AppKit
  import NIOCore
  import NIOPosix
  import SerenaHostSPI
  import SerenaLayout
  import SerenaRender
  import SerenaRuntime
  import SerenaUI
  import Synchronization
  import Testing
  import WebKit

  @testable import SerenaMacWebView
  @testable import SerenaWebView

  /// Count connections, including failed WebSocket upgrades and CORS preflights. Closing a socket
  /// immediately lets each script report completion without any external network dependency.
  private final class ConnectionCounter: Sendable {
    let count = Mutex(0)
    func listen() async throws -> any Channel {
      try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .childChannelInitializer { [count = self] channel in
          count.count.withLock { $0 += 1 }
          return channel.close()
        }
        .bind(host: "127.0.0.1", port: 0).get()
    }
  }

  /// Advertise a longer response than we send, keeping the download open for cancellation.
  private final class AttachmentResponder: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    func channelRead(context: ChannelHandlerContext, data _: NIOAny) {
      let headers =
        "HTTP/1.1 200 OK\r\nContent-Length: 10485760\r\n"
        + "Content-Disposition: attachment; filename=example.bin\r\n"
        + "Content-Type: application/octet-stream\r\n\r\n"
      var response = context.channel.allocator.buffer(capacity: 131072)
      response.writeString(headers)
      response.writeRepeatingByte(1, count: 65536)
      context.writeAndFlush(NIOAny(response), promise: nil)
    }
  }

  private final class SignInResponder: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    func channelRead(context: ChannelHandlerContext, data _: NIOAny) {
      let headers =
        "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"private\"\r\n"
        + "Content-Length: 0\r\nConnection: close\r\n\r\n"
      var response = context.channel.allocator.buffer(capacity: headers.utf8.count)
      response.writeString(headers)
      context.writeAndFlush(NIOAny(response), promise: nil)
    }
  }

  @AppActor
  @Suite("Live WebKit document sandbox", .serialized)
  struct WebViewSandboxSpikeTests {
    private func mount(
      _ tab: WebViewController, driver: MacWebViewDriver,
      reconciler: NativeSurfaceReconciler
    ) async {
      var callbacks: [@AppActor () -> Void] = []
      tab.sync(
        desiredContent: tab.desiredContent, configuration: tab.configuration,
        driver: driver, parentWindow: nil, reconciler: reconciler,
        makeWakeClosure: { {} }, onNavigationChange: nil, onScriptMessage: nil,
        syncExternalURL: nil, postCommitCallbacks: &callbacks
      )
      let rect = LayoutRect(x: 0, y: 0, width: 320, height: 240)
      let placement = NativeSurfacePlacement(id: tab.surfaceID, rect: rect, clipRect: rect)
      await MainActor.run { reconciler.reconcile([placement]) }
    }

    private func wait(
      _ tab: WebViewController, until condition: () -> Bool
    ) async throws {
      for _ in 0..<300 {
        tab.pollEventsNow()
        if condition() { return }
        if let error = tab.lastError { throw error }
        try await Task.sleep(for: .milliseconds(25))
      }
      throw NativeSurfaceError.creationFailed("Timed out waiting for \(tab.lastNavigationState)")
    }

    @Test("First-load fetch and WebSocket cannot reach either loopback listener")
    func firstLoad() async throws {
      let http = ConnectionCounter()
      let socket = ConnectionCounter()
      let a = try await http.listen()
      defer { a.close(promise: nil) }
      let b = try await socket.listen()
      defer { b.close(promise: nil) }
      let url = "http://127.0.0.1:\(try #require(a.localAddress?.port))"
      let ws = "ws://127.0.0.1:\(try #require(b.localAddress?.port))"
      let script = """
        <script>
        const http = fetch('\(url)/first').catch(() => {});
        const sock = new Promise(done => {
          const ws = new WebSocket('\(ws)/first');
          ws.onclose = ws.onerror = () => done();
        });
        Promise.all([http,sock]).then(() => document.title = 'Settled');
        </script>
        """
      let rules = """
        [{"trigger":{"url-filter":"^http://127"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^ws://127"},"action":{"type":"block"}}]
        """
      for blocked in [true, false] {
        let driver = MacWebViewDriver()
        let reconciler = NativeSurfaceReconciler()
        let tab = WebViewController(
          content: .html(script, baseURL: url),
          configuration: .init(dataStore: .ephemeral(), contentRuleList: blocked ? rules : nil)
        )
        defer { tab.close() }
        await mount(tab, driver: driver, reconciler: reconciler)
        try await wait(tab) { tab.title == "Settled" }
        let surface = try #require(driver.lookupSurface(tab.handle))
        await MainActor.run {
          reconciler.drainPendingCommands()
          #expect(surface.uiBox.resources?.containerView?.isHidden == false)
        }
        #expect(http.count.withLock { $0 > 0 } == !blocked)
        #expect(socket.count.withLock { $0 > 0 } == !blocked)
      }
    }

    @Test("Scoped files and fragments reject sibling links and out-of-scope page navigation")
    func files() async throws {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let docs = root.appendingPathComponent("docs")
      let evil = root.appendingPathComponent("docs-evil")
      try fm.createDirectory(at: docs, withIntermediateDirectories: true)
      defer { try? fm.removeItem(at: root) }
      try fm.createDirectory(at: evil, withIntermediateDirectories: true)
      let local = docs.appendingPathComponent("doc one.html")
      let external = evil.appendingPathComponent("other.html")
      try Data("<title>Scoped</title><div id='jump'>go</div>".utf8).write(to: local)
      try Data("<title>Outside</title>".utf8).write(to: external)
      let link = docs.appendingPathComponent("link.html")
      try fm.createSymbolicLink(at: link, withDestinationURL: external)
      let tab = WebViewController(content: .localFile(url: local, readAccessDirectory: docs))
      let driver = MacWebViewDriver()
      let reconciler = NativeSurfaceReconciler()
      defer { tab.close() }
      await mount(tab, driver: driver, reconciler: reconciler)
      try await wait(tab) { tab.title == "Scoped" }
      _ = try await tab.evaluateJavaScript("window.location.hash='jump'")
      try await wait(tab) { tab.url?.fragment == "jump" }
      for target in [link, external, URL(fileURLWithPath: "/etc/passwd")] {
        _ = try await tab.callAsyncJavaScript(
          "window.location = target; return true",
          arguments: ["target": .string(target.absoluteString)]
        )
        try await Task.sleep(for: .milliseconds(100))
        tab.pollEventsNow()
        #expect(tab.title == "Scoped")
        #expect(tab.url?.lastPathComponent == "doc one.html")
      }
      tab.load(
        .html("<title>Base</title>", baseURL: local.absoluteString, readAccessDirectory: docs))
      await MainActor.run { reconciler.drainPendingCommands() }
      try await wait(tab) { tab.title == "Base" }
    }

    @Test("Document-start protection, isolated-world typed replies, and teardown mid-reply")
    func scripts() async throws {
      let seen = Mutex<[WebViewScriptRequest]>([])
      let cancelled = Mutex(false)
      let world = WebViewContentWorld.named("document")
      let handler = WebViewScriptMessageHandler(name: "secure", world: world) { request in
        seen.withLock { $0.append(request) }
        if request.body == .string("hold") {
          do { try await Task.sleep(for: .seconds(60)) } catch {
            cancelled.withLock { $0 = true }
            throw error
          }
        }
        return request.body
      }
      let tab = WebViewController(
        content: .html(
          "<title>Ready</title><iframe srcdoc='<p>frame</p>'></iframe>",
          baseURL: "https://example.org/"
        ),
        configuration: .init(
          dataStore: .ephemeral(), disableWebRTC: true, scriptMessageHandlers: [handler]
        )
      )
      let driver = MacWebViewDriver()
      let reconciler = NativeSurfaceReconciler()
      defer { tab.close() }
      await mount(tab, driver: driver, reconciler: reconciler)
      try await wait(tab) { tab.title == "Ready" && !tab.isLoading }
      let rtc = try await tab.evaluateJavaScript(
        "[typeof RTCPeerConnection,typeof frames[0].RTCPeerConnection,"
          + "typeof window.webkit?.messageHandlers?.secure]"
      )
      #expect(rtc == .array(Array(repeating: .string("undefined"), count: 3)))
      let payload = WebViewJSValue.object([
        "bool": .bool(true), "int": .int(1), "real": .double(1.5),
      ])
      let reply = try await tab.callAsyncJavaScript(
        "return await window.webkit.messageHandlers.secure.postMessage(value)",
        arguments: ["value": payload], in: world
      )
      #expect(reply == payload)
      let received = try #require(seen.withLock { $0.first })
      #expect(received.frameInfo.isMainFrame)
      #expect(received.frameInfo.origin == "https://example.org")
      tab.setPageZoom(1.25)
      tab.setDrawsBackground(false)
      tab.setObscuredContentInsets(.init(top: 2))
      try await wait(tab) { tab.pageZoom == 1.25 }
      let image = try await tab.captureSnapshot(rect: .init(x: 0, y: 0, width: 48, height: 20))
      #expect(image.width * 20 == image.height * 48)
      let outstanding = Task {
        try await tab.callAsyncJavaScript(
          "return await window.webkit.messageHandlers.secure.postMessage('hold')", in: world
        )
      }
      try await wait(tab) { seen.withLock { $0.count == 2 } }
      tab.close()
      await #expect(throws: CancellationError.self) { try await outstanding.value }
      try await wait(tab) { cancelled.withLock { $0 } }
    }

    @Test("Synchronous child construction preserves window.opener and rejection destroys the child")
    func popups() async throws {
      let driver = MacWebViewDriver()
      let reconciler = NativeSurfaceReconciler()
      let tab = WebViewController(
        content: .html("<title>Parent</title>"),
        configuration: .init(dataStore: .ephemeral(), popupPolicy: .createChildController)
      )
      @AppActor final class Handoff {
        var child: WebViewController?
        var accepted = true
      }
      let result = Handoff()
      tab.onPopupCreated = { popup, request in
        #expect(request.isPopup)
        result.child = popup
        return result.accepted
      }
      defer {
        tab.close()
        result.child?.close()
      }
      await mount(tab, driver: driver, reconciler: reconciler)
      try await wait(tab) { tab.title == "Parent" }
      for allow in [true, false] {
        result.accepted = allow
        result.child = nil
        let opened = try await tab.evaluateJavaScript(
          "window.open('about:blank','_blank') !== null")
        #expect(opened == .bool(true))
        try await wait(tab) { result.child != nil }
        let popup = try #require(result.child)
        if allow {
          await mount(popup, driver: driver, reconciler: reconciler)
          #expect(try await popup.evaluateJavaScript("window.opener !== null") == .bool(true))
          popup.close()
        } else {
          #expect(popup.isClosed && !popup.handle.isValid)
        }
      }
      result.accepted = true
      result.child = nil
      _ = try await tab.evaluateJavaScript("window.open('about:blank','_blank') !== null")
      try await wait(tab) { result.child != nil }
      let unmounted = try #require(result.child)
      #expect(unmounted.handle.isValid)
      await MainActor.run { reconciler.destroyAll() }
      #expect(!unmounted.handle.isValid)
    }

    @Test("A queued hide cannot supersede a pooled tab returning to the same rectangle")
    func delayedHide() async throws {
      let driver = MacWebViewDriver()
      let reconciler = NativeSurfaceReconciler()
      let tab = WebViewController(content: .html("<title>Pooled</title>"))
      defer { tab.close() }
      await mount(tab, driver: driver, reconciler: reconciler)
      try await wait(tab) { tab.title == "Pooled" }
      let surface = try #require(driver.lookupSurface(tab.handle))
      let delayed = surface.delivery(for: .detach)
      tab.detach()
      await mount(tab, driver: driver, reconciler: reconciler)
      await MainActor.run {
        delayed()
        #expect(surface.uiBox.resources?.containerView?.isHidden == false)
      }
    }

    @Test("Four detached tabs preserve their page state and release their handlers on close")
    func pool() async throws {
      let store = WebViewDataStore.ephemeral()
      let driver = MacWebViewDriver()
      let reconciler = NativeSurfaceReconciler()
      let tabs = (0..<4).map { number in
        WebViewController(
          content: .html("<title>Tab \(number)</title>"),
          configuration: .init(scriptMessageNames: ["bridge"], dataStore: store)
        )
      }
      defer { for tab in tabs { tab.close() } }
      var probes: [@MainActor @Sendable () -> Bool] = []
      for (index, tab) in tabs.enumerated() {
        await mount(tab, driver: driver, reconciler: reconciler)
        try await wait(tab) { tab.title == "Tab \(index)" }
        _ = try await tab.evaluateJavaScript("window.marker = \(index)")
        let surface = try #require(driver.lookupSurface(tab.handle))
        let released: @MainActor @Sendable () -> Bool = try await MainActor.run {
          let delegate = try #require(surface.uiBox.resources?.delegateProxy)
          return { [weak delegate] in delegate == nil }
        }
        probes.append(released)
        tab.detach()
        await MainActor.run {
          #expect(surface.uiBox.resources?.webView?.acceptsFirstResponder == false)
        }
      }
      for (index, tab) in tabs.enumerated() {
        await mount(tab, driver: driver, reconciler: reconciler)
        let mounted = try #require(driver.lookupSurface(tab.handle))
        await MainActor.run {
          #expect(mounted.uiBox.resources?.containerView?.isHidden == false)
        }
        #expect(try await tab.evaluateJavaScript("window.marker") == .int(index))
        tab.detach()
      }
      for tab in tabs { tab.close() }
      // Each native teardown is dispatched to the main thread. Let WebKit release the
      // callback's last autoreleased reference before asserting that every handler is gone.
      for probe in probes {
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await probe()), ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await probe())
      }
    }

  }

  extension WebViewSandboxSpikeTests {
    @Test("Response policy turns an attachment into a cancellable download")
    func download() async throws {
      let fm = FileManager.default
      let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try fm.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { try? fm.removeItem(at: directory) }
      let partial = { (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] }
      let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .childChannelInitializer { channel in
          channel.eventLoop.makeCompletedFuture {
            try channel.pipeline.syncOperations.addHandler(AttachmentResponder())
          }
        }.bind(host: "127.0.0.1", port: 0).get()
      defer { channel.close(promise: nil) }
      let address = "http://127.0.0.1:\(try #require(channel.localAddress?.port))/attachment"
      let active = Mutex<WebViewDownload?>(nil)
      let responses = Mutex<[WebViewNavigationResponse]>([])
      let delegates = WebViewDelegates(
        decideNavigationResponse: { response in
          responses.withLock { $0.append(response) }
          return .download
        },
        onDownloadStart: { download in
          active.withLock { $0 = download }
          return directory.appendingPathComponent("result.bin")
        })
      let tab = WebViewController(
        content: .url(address),
        configuration: .init(dataStore: .ephemeral(), delegates: delegates)
      )
      defer { tab.close() }
      await mount(tab, driver: MacWebViewDriver(), reconciler: NativeSurfaceReconciler())
      try await wait(tab) { active.withLock { $0 != nil } && !partial().isEmpty }
      #expect(responses.withLock { $0.first?.isAttachment } == true)
      let download = try #require(active.withLock { $0 })
      #expect(download.response.suggestedFilename == "example.bin")
      #expect(!partial().contains("result.bin"))
      let latest = Mutex<WebViewDownload.Status?>(nil)
      let ended = Mutex(false)
      let consumer = Task {
        for await status in download.updates { latest.withLock { $0 = status } }
        ended.withLock { $0 = true }
      }
      defer { consumer.cancel() }
      try await wait(tab) {
        guard case .downloading(let bytes, _) = latest.withLock({ $0 }) else { return false }
        return bytes > 0
      }
      download.cancel()
      try await wait(tab) { partial().isEmpty && ended.withLock { $0 } }
      #expect(latest.withLock { $0 } == .cancelled)
    }

    @Test("Opted-in custom link requests are handed to the application")
    func customScheme() async throws {
      let observed = Mutex<[URL]>([])
      let delegates = WebViewDelegates(
        decideNavigation: { request in request.url.scheme == "hub-file" ? .openExternal : .allow },
        onOpenExternal: { url in observed.withLock { $0.append(url) } })
      let tab = WebViewController(
        content: .html("<title>Link</title><a href='hub-file:chapter' id='go'>go</a>"),
        configuration: .init(delegates: delegates)
      )
      defer { tab.close() }
      await mount(tab, driver: MacWebViewDriver(), reconciler: NativeSurfaceReconciler())
      try await wait(tab) { tab.title == "Link" }
      _ = try await tab.evaluateJavaScript("document.getElementById('go').click()")
      try await wait(tab) { observed.withLock { !$0.isEmpty } }
      #expect(observed.withLock { $0.first?.absoluteString } == "hub-file:chapter")
      #expect(tab.title == "Link")
    }

    #if WebKitPrivateSPI
      @Test("Private background configuration is guarded and reversible")
      func privateBackground() async throws {
        let driver = MacWebViewDriver()
        let tab = WebViewController(content: .html("<title>SPI</title>"))
        defer { tab.close() }
        await mount(tab, driver: driver, reconciler: NativeSurfaceReconciler())
        try await wait(tab) { tab.title == "SPI" }
        let surface = try #require(driver.lookupSurface(tab.handle))
        for enabled in [false, true] {
          tab.setDrawsBackground(enabled)
          try await Task.sleep(for: .milliseconds(30))
          try await MainActor.run {
            let view = try #require(surface.uiBox.resources?.webView)
            try #require(
              view.responds(to: NSSelectorFromString("_drawsBackground"))
                || view.responds(to: NSSelectorFromString("drawsBackground"))
            )
            #expect(view.value(forKey: "drawsBackground") as? Bool == enabled)
          }
        }
      }
    #endif

    @Test("Closing a page cancels an outstanding dialog and its script evaluation")
    func cancelDialog() async throws {
      let started = Mutex(false)
      let cancelled = Mutex(false)
      let delegates = WebViewDelegates(onJavaScriptDialog: { _, _ in
        started.withLock { $0 = true }
        do { try await Task.sleep(for: .seconds(60)) } catch { cancelled.withLock { $0 = true } }
        return nil
      })
      let tab = WebViewController(
        content: .html("<title>Dialog</title>"),
        configuration: .init(dataStore: .ephemeral(), delegates: delegates)
      )
      defer { tab.close() }
      await mount(tab, driver: MacWebViewDriver(), reconciler: NativeSurfaceReconciler())
      try await wait(tab) { tab.title == "Dialog" }
      let script = Task { try await tab.evaluateJavaScript("window.confirm('Confirm')") }
      try await wait(tab) { started.withLock { $0 } }
      tab.close()
      await #expect(throws: CancellationError.self) { try await script.value }
      try await wait(tab) { cancelled.withLock { $0 } }
    }

    @Test("HTTP authentication exposes the actual protection space")
    func protectionSpace() async throws {
      let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .childChannelInitializer { channel in
          channel.eventLoop.makeCompletedFuture {
            try channel.pipeline.syncOperations.addHandler(SignInResponder())
          }
        }.bind(host: "127.0.0.1", port: 0).get()
      defer { channel.close(promise: nil) }
      let port = try #require(channel.localAddress?.port)
      let received = Mutex<WebViewAuthenticationChallenge?>(nil)
      let delegates = WebViewDelegates(onAuthenticationChallenge: { challenge in
        received.withLock { $0 = challenge }
        return .cancel
      })
      let tab = WebViewController(
        content: .url("http://127.0.0.1:\(port)/sign-in"),
        configuration: .init(dataStore: .ephemeral(), delegates: delegates)
      )
      defer { tab.close() }
      await mount(tab, driver: MacWebViewDriver(), reconciler: NativeSurfaceReconciler())
      try await wait(tab) { received.withLock { $0 != nil } }
      let challenge = try #require(received.withLock { $0 })
      #expect(challenge.host == "127.0.0.1")
      #expect(challenge.port == port)
      #expect(challenge.scheme == "http")
      #expect(challenge.realm == "private")
      #expect(challenge.method == NSURLAuthenticationMethodHTTPBasic)
      #expect(!challenge.isProxy)
      #expect(challenge.previousFailureCount == 0)
    }

    @Test("A named WebKit store shares cookies across tokens and isolates other profiles")
    func namedStores() async throws {
      let first = UUID()
      let second = UUID()
      func exercise() async throws {
        let session = try #require(WebViewDataStore.persistent(identifier: first))
        let other = try #require(WebViewDataStore.persistent(identifier: second))
        let cookie = WebViewCookie(
          name: "preference", value: "blue", domain: "example.org", expires: .distantFuture)
        try await session.cookieStore.setCookie(cookie)
        let reopened = try #require(WebViewDataStore.persistent(identifier: first))
        #expect(await reopened.cookieStore.allCookies().contains { $0.name == cookie.name })
        #expect(await other.cookieStore.allCookies().isEmpty)
      }
      try await exercise()
      try await WKWebsiteDataStore.remove(forIdentifier: first)
      try await WKWebsiteDataStore.remove(forIdentifier: second)
    }

    @Test("An unmounted ephemeral session supports cookies independently of the default store")
    func cookies() async throws {
      let session = WebViewDataStore.ephemeral()
      let cookie = WebViewCookie(name: "token", value: "value", domain: "example.org")
      try await session.cookieStore.setCookie(cookie)
      #expect(await session.cookieStore.allCookies().contains(cookie))
      #expect(await WebViewDataStore.ephemeral().cookieStore.allCookies().isEmpty)
      try await session.cookieStore.deleteCookie(cookie)
      #expect(await session.cookieStore.allCookies().isEmpty)
    }
  }
#endif
