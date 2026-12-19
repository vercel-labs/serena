import Observation
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI
@testable import SerenaWebView

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Scoped document and pooled tab boundaries")
struct WebViewSandboxTests {
  @AppActor
  private func mount(_ tab: WebViewController, driver: HeadlessWebViewDriver) {
    var callbacks: [@AppActor () -> Void] = []
    tab.sync(
      desiredContent: tab.desiredContent, configuration: tab.configuration, driver: driver,
      parentWindow: nil, reconciler: nil, makeWakeClosure: { {} },
      onNavigationChange: nil, onScriptMessage: nil, syncExternalURL: nil,
      postCommitCallbacks: &callbacks
    )
  }

  @Test("File scope resolves percent escapes and links before checking directory boundaries")
  @AppActor
  func containment() async throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let docs = folder.appendingPathComponent("docs", isDirectory: true)
    let sibling = folder.appendingPathComponent("docs-evil", isDirectory: true)
    try fm.createDirectory(at: docs, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
    let file = docs.appendingPathComponent("hello world.html")
    let outside = sibling.appendingPathComponent("external.html")
    try Data("<title>In scope</title>".utf8).write(to: file)
    try Data("<title>Outside</title>".utf8).write(to: outside)
    let scope = try WebViewFileScope(directory: docs)
    #expect(try scope.validate(file).lastPathComponent == "hello world.html")
    #expect(try scope.validate(docs).path == scope.directory.path)
    let fragment = try #require(URL(string: file.absoluteString + "#part"))
    #expect(try scope.validate(fragment).fragment == "part")
    for tail in [
      "../docs-evil/external.html", "%2e%2e/docs-evil/external.html",
      "hello%20world.html%00", "hello%20world.html%2f..%2fexternal.html",
    ] {
      let url = try #require(URL(string: docs.absoluteString + tail))
      #expect(throws: NativeSurfaceError.self) { try scope.validate(url) }
    }
    #expect(throws: NativeSurfaceError.self) { try scope.validate(outside) }
    #if !os(Windows)
      let alias = docs.appendingPathComponent("escape")
      try fm.createSymbolicLink(at: alias, withDestinationURL: sibling)
      #expect(throws: NativeSurfaceError.self) {
        try scope.validate(alias.appendingPathComponent("external.html"))
      }
    #endif
    let tab = WebViewController(content: .localFile(url: file, readAccessDirectory: docs))
    defer { tab.close() }
    mount(tab, driver: HeadlessWebViewDriver())
    #expect(tab.title == "In scope")
    #expect(throws: NativeSurfaceError.self) {
      try WebViewContent.html("", baseURL: file.absoluteString).validated(for: .init())
    }
    tab.load(
      .html(
        "<title>Scoped base</title>", baseURL: file.absoluteString,
        readAccessDirectory: docs))
    #expect(tab.title == "Scoped base")
    await #expect(throws: NativeSurfaceError.self) {
      try await tab.evaluateJavaScript("window.location = \"\(outside.absoluteString)\"")
    }
    #expect(tab.title == "Scoped base")
  }

  @Test("Typed scripts, navigation, zoom, snapshots and cancellation")
  @AppActor
  func roundTrip() async throws {
    let driver = HeadlessWebViewDriver()
    let tab = WebViewController()
    tab.load(.html("<title>First</title>"))
    tab.setPageZoom(1.5)
    mount(tab, driver: driver)
    #expect(tab.pageZoom == 1.5)
    tab.load(.url("https://example.org"))
    #expect(tab.canGoBack && !tab.canGoForward)
    tab.goBack()
    #expect(tab.title == "First" && tab.canGoForward)
    tab.goForward()
    #expect(tab.url?.host == "example.org")
    tab.reload(ignoreCache: true)
    #expect(driver.reloadCount(for: tab.handle) == 1)
    tab.setDrawsBackground(false)
    tab.setObscuredContentInsets(.init(top: 10))
    tab.stopLoading()
    let expected = WebViewJSValue.object(["a": .bool(true), "b": .int(1), "c": .double(0.5)])
    let value = try await tab.callAsyncJavaScript(
      "return value;", arguments: ["value": expected], in: .named("private")
    )
    #expect(value == expected)
    #expect(try await tab.evaluateJavaScript(#"{"a":true,"b":1,"c":0.5}"#) == expected)
    let image = try await tab.captureSnapshot(rect: .init(x: 3, y: 6, width: 27, height: 39))
    #expect(image.width == 27 && image.height == 39 && image.bytes.count == 27 * 39 * 4)
    let task = Task { try await tab.evaluateJavaScript("true") }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    tab.close()
    await #expect(throws: NativeSurfaceError.self) { try await tab.evaluateJavaScript("true") }
    #expect(driver.activeSurfaceCount == 0)
  }

  @Test("A privileged handler cannot fall back to the page world")
  func worlds() async throws {
    let record = Mutex<WebViewFrameInfo?>(nil)
    let handler = WebViewScriptMessageHandler(name: "bridge", world: .named("secure")) { message in
      record.withLock { $0 = message.frameInfo }
      return message.body
    }
    let config = WebViewConfiguration(scriptMessageHandlers: [handler])
    #expect(throws: NativeSurfaceError.self) { try config.validate(for: []) }
    let driver = HeadlessWebViewDriver()
    let handle = try driver.createWebView(parentWindow: nil, configuration: config, wake: nil)
    defer { driver.destroySurface(handle) }
    let frame = WebViewFrameInfo(isMainFrame: false, origin: "https://example.org", url: nil)
    let request = WebViewScriptRequest(name: "bridge", body: .int(1), frameInfo: frame)
    await #expect(throws: NativeSurfaceError.self) {
      try await driver.simulateMessage(request, world: .page, in: handle)
    }
    #expect(record.withLock { $0 } == nil)
    let reply = try await driver.simulateMessage(request, world: .named("secure"), in: handle)
    #expect(reply == .int(1))
    #expect(record.withLock { $0 } == frame)
  }

  @Test("Malformed rule lists block the first and every later load")
  @AppActor
  func invalidRules() {
    let driver = HeadlessWebViewDriver()
    let tab = WebViewController(configuration: .init(contentRuleList: "invalid"))
    mount(tab, driver: driver)
    tab.load(.url("https://example.org"))
    #expect(tab.lastError == .ruleCompilationFailed)
    #expect(driver.activeSurfaceCount == 0)
    #expect(tab.url == nil)
  }

  @Test("Headless rules block first and subsequent loads with ordered exceptions")
  @AppActor
  func blockRules() {
    let rules = """
      [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
       {"trigger":{"url-filter":"^https://example.org/safe$"},
        "action":{"type":"ignore-previous-rules"}}]
      """
    let driver = HeadlessWebViewDriver()
    let tab = WebViewController(
      content: .url("https://example.org/first"), configuration: .init(contentRuleList: rules)
    )
    defer { tab.close() }
    mount(tab, driver: driver)
    #expect(tab.lastError != nil && tab.url == nil)
    tab.load(.url("https://example.org/safe"))
    #expect(tab.lastError == nil && tab.url?.path == "/safe")
    tab.load(.url("https://example.org/later"))
    #expect(tab.lastError != nil && tab.url?.path == "/safe")
    let unsupported = WebViewController(
      configuration: .init(
        contentRuleList: #"[{"trigger":{"url-filter":".*"},"action":{"type":"make-https"}}]"#
      )
    )
    mount(unsupported, driver: driver)
    #expect(unsupported.lastError == .ruleCompilationFailed)
    unsupported.close()
  }

  @Test("Navigation isolates script contexts and snapshots cap extreme dimensions")
  @AppActor
  func clearWorlds() async throws {
    let driver = HeadlessWebViewDriver()
    let tab = WebViewController()
    defer { tab.close() }
    mount(tab, driver: driver)
    tab.load(.url("https://example.org/page"))
    for action in [tab.goBack, tab.goForward, { tab.reload() }] {
      _ = try await tab.evaluateJavaScript("window.privateKey = 42", in: .named("secure"))
      action()
      await #expect(throws: NativeSurfaceError.self) {
        try await tab.evaluateJavaScript("window.privateKey", in: .named("secure"))
      }
    }
    let huge = LayoutRect(width: .greatestFiniteMagnitude, height: 1)
    var placement = NativeSurfacePlacement(id: tab.surfaceID, rect: huge, clipRect: huge)
    driver.updatePlacement(placement, for: tab.handle)
    let image = try await tab.captureSnapshot()
    #expect(image.width == 4096 && image.height == 1)
    placement.rect.width = .nan
    driver.updatePlacement(placement, for: tab.handle)
    await #expect(throws: NativeSurfaceError.self) { try await tab.captureSnapshot() }
  }

  @Test("Progress never regresses, final status reflects publication, and late events are ignored")
  func downloadUpdates() async throws {
    let fm = FileManager.default
    let target = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: target) }
    let response = WebViewNavigationResponse(
      url: target, mimeType: nil, suggestedFilename: nil, isAttachment: true,
      canShowMIMEType: false
    )
    let download = WebViewDownload(response: response, stop: { $0() })
    var stream = download.updates.makeAsyncIterator()
    let partial = try #require(download.start(at: target))
    let start = await stream.next()
    #expect(start == .downloading(received: 0, total: nil))
    download.progress(received: 8, total: 18)
    download.progress(received: 2, total: -1)
    let progress = await stream.next()
    #expect(progress == .downloading(received: 8, total: 18))
    try Data("downloaded".utf8).write(to: partial)
    try Data("existing".utf8).write(to: target)
    download.finish()
    download.progress(received: 100, total: 200)
    download.fail()
    download.cancel()
    let failure = await stream.next()
    #expect(failure == .failed)
    let end = await stream.next()
    #expect(end == nil)
    #expect(!fm.fileExists(atPath: partial.path))
    #expect(try Data(contentsOf: target) == Data("existing".utf8))

    try fm.removeItem(at: target)
    let success = WebViewDownload(response: response, stop: { $0() })
    let staged = try #require(success.start(at: target))
    try Data("downloaded".utf8).write(to: staged)
    success.finish()
    success.cancel()
    var completed = success.updates.makeAsyncIterator()
    let result = await completed.next()
    #expect(result == .finished(target))

    let declined = WebViewDownload(response: response, stop: { $0() })
    declined.decline()
    var cancelled = declined.updates.makeAsyncIterator()
    let decision = await cancelled.next()
    #expect(decision == .cancelled)
    #expect(declined.start(at: target.appendingPathExtension("other")) == nil)
  }

  @Test("Named profiles reject a nil UUID")
  func namedProfile() throws {
    let zero = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
    #expect(WebViewDataStore.persistent(identifier: zero) == nil)
    #expect(WebViewDataStore.ephemeral().persistentIdentifier == nil)
    #if !os(macOS)
      #expect(WebViewDataStore.persistent(identifier: UUID()) == nil)
    #endif
  }

  @Test("Attachment policy and download cancellation clean only the owned partial file")
  func downloads() throws {
    let fm = FileManager.default
    let target = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: target) }
    let response = WebViewNavigationResponse(
      url: target, mimeType: "text/plain", suggestedFilename: "doc.txt",
      isAttachment: true, canShowMIMEType: true
    )
    #expect(WebViewDelegates.default.decideNavigationResponse(response) == .download)
    let cancellations = Mutex(0)
    for finish in ["cancel", "fail", "publish"] {
      let download = WebViewDownload(response: response) { complete in
        cancellations.withLock { $0 += 1 }
        complete()
      }
      let partial = try #require(download.start(at: target))
      try Data("content".utf8).write(to: partial)
      switch finish {
      case "cancel": download.cancel()
      case "fail": download.fail()
      default: download.finish()
      }
      download.cancel()
      #expect(!fm.fileExists(atPath: partial.path))
      #expect(fm.fileExists(atPath: target.path) == (finish == "publish"))
    }
    #expect(cancellations.withLock { $0 } == 1)
    let callback = Mutex<(@Sendable () -> Void)?>(nil)
    let late = WebViewDownload(response: response) { done in callback.withLock { $0 = done } }
    let partial = try #require(late.start(at: target.appendingPathExtension("late")))
    late.cancel()
    try Data("late writer".utf8).write(to: partial)
    let newer = WebViewDownload(response: response, stop: { $0() })
    let next = try #require(newer.start(at: target.appendingPathExtension("late")))
    try Data("new writer".utf8).write(to: next)
    let done = try #require(callback.withLock { $0 })
    done()
    #expect(!fm.fileExists(atPath: partial.path))
    #expect(try Data(contentsOf: next) == Data("new writer".utf8))
    newer.cancel()
    let duplicate = WebViewDownload(response: response, stop: { $0() })
    #expect(duplicate.start(at: target) == nil)
    #expect(try Data(contentsOf: target) == Data("content".utf8))
  }

  @Test("One mount swaps four pooled controllers without releasing any document")
  @AppActor
  func pool() async throws {
    ensureTestGPUBackendRegistered()
    let driver = HeadlessWebViewDriver()
    let token = WebViewDataStore.ephemeral()
    let tabs = (0..<4).map {
      WebViewController(
        content: .html("<title>Tab \($0)</title>"), configuration: .init(dataStore: token))
    }
    let model = TabSelection(tabs: tabs)
    let host = await SerenaAppHost.start(
      root: DocumentPool(model: model).webViewDriver(driver),
      width: 320, height: 240, theme: .light, reducedMotion: true
    )
    for step in 0..<8 {
      model.index = step % 4
      _ = try await host.commitAndRender(at: Double(step) / 10)
      let tab = tabs[step % 4]
      #expect(tab.title == "Tab \(step % 4)")
      #expect(tab.handle.rawValue == UInt64(step % 4 + 1))
      #expect(driver.configuration(for: tab.handle)?.dataStore === token)
      #expect(driver.activeSurfaceCount == min(4, step + 1))
      for item in tabs where item.handle.isValid {
        #expect(driver.lastPlacement(for: item.handle)?.isHidden == (item !== tab))
      }
    }
    for tab in tabs { tab.close() }
    #expect(driver.activeSurfaceCount == 0)
  }
}

@AppActor
@Observable
private final class TabSelection {
  var index = 0
  let tabs: [WebViewController]
  init(tabs: [WebViewController]) { self.tabs = tabs }
}

private struct DocumentPool: View {
  let model: TabSelection
  var body: some View { WebView(controller: model.tabs[model.index]) }
}
