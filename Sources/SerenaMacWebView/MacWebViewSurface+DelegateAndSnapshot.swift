#if os(macOS)
  internal import AppKit
  internal import SerenaCore
  internal import SerenaHostSPI
  internal import SerenaLayout
  private import SerenaMacWindow
  private import Synchronization
  internal import WebKit

  // MARK: - Weak-Proxy Delegate

  @MainActor
  internal final class MacWebViewDelegateProxy: NSObject, WKNavigationDelegate,
    WKScriptMessageHandler
  {
    weak var surface: MacWebViewSurface?

    struct Transfer {
      let token: WebViewDownload
      var observers: [NSKeyValueObservation] = []
    }

    var downloads: [ObjectIdentifier: Transfer] = [:]
    var decisions: [ObjectIdentifier: @MainActor () -> Void] = [:]

    init(surface: MacWebViewSurface) {
      self.surface = surface
      super.init()
    }

    func detach() {
      surface = nil
      for cancel in decisions.values { cancel() }
      decisions.removeAll()
      for transfer in downloads.values { transfer.token.cancel() }
      downloads.removeAll()
    }

    func userContentController(
      _: WKUserContentController,
      didReceive message: WKScriptMessage
    ) {
      guard let surface else { return }
      let bodyString = Self.stringifyScriptBody(message.body)
      surface.enqueueScriptMessage(name: message.name, body: bodyString)
    }

    func webView(
      _ webView: WKWebView,
      decidePolicyFor navigationAction: WKNavigationAction,
      decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
      guard let surface else {
        decisionHandler(.cancel)
        return
      }
      let isMain =
        (navigationAction.targetFrame == nil || navigationAction.targetFrame?.isMainFrame == true)
      guard let request = navigationAction.portable else { return decisionHandler(.cancel) }
      let decision = surface.configuration.delegates.decideNavigation(request)
      if decision == .cancel { return decisionHandler(.cancel) }
      if decision == .openExternal {
        if request.isLinkActivated, OpenURLValidator.validate(request.url.absoluteString) != nil {
          if let open = surface.configuration.delegates.onOpenExternal {
            open(request.url)
          } else if (try? WebViewHostValidator.validateURL(request.url.absoluteString)) != nil {
            NSWorkspace.shared.open(request.url)
          }
        }
        return decisionHandler(.cancel)
      }
      let allowed = surface.isNavigationAllowed(
        url: navigationAction.request.url,
        isMainFrame: isMain,
        allowBlank: true
      )
      if !allowed {
        let message =
          isMain
          ? "Navigation blocked by host/scheme policy"
          : "Subframe navigation blocked by scheme policy"
        surface.syncNavigationState(from: webView, error: message, setError: true, notifyWake: true)
      }
      decisionHandler(allowed ? (decision == .download ? .download : .allow) : .cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation _: WKNavigation!) {
      surface?.syncNavigationState(from: webView, error: nil, setError: true, notifyWake: true)
    }

    func webView(_ webView: WKWebView, didFinish _: WKNavigation!) {
      surface?.syncNavigationState(from: webView, error: nil, setError: false, notifyWake: true)
    }

    func webView(_ webView: WKWebView, didFail _: WKNavigation!, withError error: any Error) {
      handleNavigationFailure(webView: webView, error: error)
    }

    func webView(
      _ webView: WKWebView,
      didFailProvisionalNavigation _: WKNavigation!,
      withError error: any Error
    ) {
      handleNavigationFailure(webView: webView, error: error)
    }

    private func handleNavigationFailure(webView: WKWebView, error: any Error) {
      guard let surface else { return }
      let nsError = error as NSError
      if nsError.code == NSURLErrorCancelled { return }
      surface.syncNavigationState(
        from: webView,
        error: nsError.localizedDescription,
        setError: true,
        notifyWake: true
      )
    }

    private static func stringifyScriptBody(_ raw: Any) -> String {
      if let str = raw as? String { return str }
      if let num = raw as? NSNumber { return num.stringValue }
      if raw is NSNull { return "" }
      if JSONSerialization.isValidJSONObject(raw),
        let data = try? JSONSerialization.data(withJSONObject: raw, options: []),
        let json = String(data: data, encoding: .utf8)
      {
        return json
      }
      return String(describing: raw)
    }
  }

  // MARK: - Policy, State Sync, Script Queue, & Async Snapshot

  extension MacWebViewSurface {
    @MainActor
    internal func observeNavigation(_ view: WKWebView, resources: UIResources) {
      let changed: @Sendable () -> Void = { [weak self] in
        MacThread0Trampoline.performOnMainThread {
          guard let self, let view = self.uiBox.resources?.webView else { return }
          self.syncNavigationState(from: view, error: nil, setError: false, notifyWake: true)
        }
      }
      resources.observations = [
        view.observe(\.estimatedProgress) { _, _ in changed() },
        view.observe(\.title) { _, _ in changed() },
        view.observe(\.url) { _, _ in changed() },
        view.observe(\.isLoading) { _, _ in changed() },
        view.observe(\.underPageBackgroundColor) { _, _ in changed() },
      ]
    }

    @MainActor
    internal func syncNavigationState(
      from webView: WKWebView,
      error: String?,
      setError: Bool,
      notifyWake: Bool
    ) {
      let isLoading = webView.isLoading
      let canGoBack = webView.canGoBack
      let canGoForward = webView.canGoForward
      let currentURL = webView.url?.absoluteString
      let title = webView.title ?? ""
      let progress = webView.estimatedProgress
      let zoom = webView.pageZoom
      let color = webView.underPageBackgroundColor.usingColorSpace(.sRGB).map {
        Color.srgb(
          red: Float($0.redComponent), green: Float($0.greenComponent),
          blue: Float($0.blueComponent), alpha: Float($0.alphaComponent)
        )
      }
      let wakeToFire: (@Sendable () -> Void)? = state.withLock { current in
        current.navigation.isLoading = isLoading
        current.navigation.canGoBack = canGoBack
        current.navigation.canGoForward = canGoForward
        current.navigation.currentURL = currentURL
        current.navigation.title = title
        current.navigation.estimatedProgress = progress
        current.navigation.pageZoom = zoom
        current.navigation.underPageBackgroundColor = color
        if setError {
          current.navigation.lastError = error
        }
        return (notifyWake && !current.isDestroyed) ? current.wake : nil
      }
      wakeToFire?()
    }

    internal func enqueueScriptMessage(name: String, body: String) {
      guard !name.isEmpty,
        name.utf8.count <= Self.maxMessageNameBytes,
        body.utf8.count <= Self.maxMessageBodyBytes,
        !name.utf8.contains(0),
        !body.utf8.contains(0)
      else {
        return
      }
      let wakeToFire: (@Sendable () -> Void)? = state.withLock { current in
        guard !current.isDestroyed else { return nil }
        if current.messages.count >= Self.messageQueueCapacity {
          current.messages.removeFirst()
        }
        current.messages.append(WebViewScriptMessage(name: name, body: body))
        return current.wake
      }
      wakeToFire?()
    }

    @MainActor
    internal func isNavigationAllowed(
      url: URL?,
      isMainFrame: Bool,
      allowBlank: Bool
    ) -> Bool {
      guard let url, let rawScheme = url.scheme else { return false }
      let scheme = rawScheme.lowercasedASCII()
      if scheme == "file" {
        guard let scope = uiBox.resources?.fileScope else { return false }
        return (try? scope.validate(url)) != nil
      }
      if scheme == "about" {
        let abs = url.absoluteString.lowercasedASCII()
        if isMainFrame {
          return allowBlank && abs == "about:blank"
        }
        return abs == "about:blank" || abs == "about:srcdoc"
      }
      guard scheme == "http" || scheme == "https" else { return false }
      if url.user != nil || url.password != nil { return false }

      let abs = url.absoluteString
      guard let sepRange = abs.range(of: "://") else { return false }
      let rest = abs[sepRange.upperBound...]
      let authEnd = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
      let authority = rest[..<authEnd]
      guard !authority.isEmpty, !authority.contains("@"), !authority.contains("\\") else {
        return false
      }
      guard let rawHost = url.host, !rawHost.isEmpty else { return false }
      let hostCandidate: String
      if rawHost.contains(":") && !rawHost.hasPrefix("[") {
        hostCandidate = "[\(rawHost)]"
      } else {
        hostCandidate = rawHost
      }
      guard WebViewHostValidator.isHostAllowed(hostCandidate, allowedHosts: []) else {
        return false
      }
      if !isMainFrame || !enforceAllowedHosts {
        return true
      }
      guard !normalizedAllowedHosts.isEmpty else { return false }
      return WebViewHostValidator.isHostAllowed(
        hostCandidate,
        allowedHosts: normalizedAllowedHosts
      )
    }

    internal func captureSnapshot(
      maxWidth: Int,
      maxHeight: Int, rect: LayoutRect? = nil
    ) async -> NativeSurfaceSnapshot? {
      let capW = Self.clampedDimension(maxWidth)
      let capH = Self.clampedDimension(maxHeight)
      let gate = SnapshotOnceContinuation()
      let token: UInt64? = state.withLock { current in
        guard !current.isDestroyed else { return nil }
        let id = current.nextSnapshotToken
        current.nextSnapshotToken &+= 1
        current.pendingSnapshots[id] = gate
        return id
      }
      guard let token else { return nil }

      let cleanup: @Sendable () -> Void = { [weak self] in
        self?.state.withLock { _ = $0.pendingSnapshots.removeValue(forKey: token) }
      }
      let timeoutTask = Task {
        try? await Task.sleep(for: .seconds(Self.snapshotTimeoutSeconds))
        cleanup()
        gate.finish(nil)
      }
      defer {
        timeoutTask.cancel()
        cleanup()
      }

      let box = uiBox
      return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          gate.install(continuation)
          if Task.isCancelled || self.isDestroyed {
            cleanup()
            gate.finish(nil)
            return
          }
          MacThread0Trampoline.performOnMainThread { [weak self] in
            guard let self, !self.isDestroyed, let webView = box.resources?.webView else {
              cleanup()
              gate.finish(nil)
              return
            }
            var bounds = webView.bounds
            if let rect {
              bounds = bounds.intersection(
                CGRect(
                  x: CGFloat(rect.x), y: CGFloat(rect.y),
                  width: CGFloat(rect.width), height: CGFloat(rect.height)
                )
              )
            }
            guard bounds.size.width >= 1.0, bounds.size.height >= 1.0 else {
              cleanup()
              gate.finish(nil)
              return
            }
            let config = WKSnapshotConfiguration()
            config.rect = bounds
            if capW > 0 && bounds.size.width > CGFloat(capW) {
              config.snapshotWidth = NSNumber(value: capW)
            }
            webView.takeSnapshot(with: config) { image, _ in
              let snapshot: NativeSurfaceSnapshot? =
                if let image, !self.isDestroyed {
                  Self.rasterizeImageToRGBA8(image, maxWidth: capW, maxHeight: capH)
                } else {
                  nil
                }
              cleanup()
              gate.finish(snapshot)
            }
          }
        }
      } onCancel: {
        cleanup()
        gate.finish(nil)
      }
    }

    @MainActor
    private static func rasterizeImageToRGBA8(
      _ image: NSImage,
      maxWidth: Int,
      maxHeight: Int
    ) -> NativeSurfaceSnapshot? {
      var srcW = 0
      var srcH = 0
      for rep in image.representations {
        if rep.pixelsWide > srcW { srcW = rep.pixelsWide }
        if rep.pixelsHigh > srcH { srcH = rep.pixelsHigh }
      }
      if srcW <= 0 || srcH <= 0 {
        srcW = Int(image.size.width.rounded())
        srcH = Int(image.size.height.rounded())
      }
      guard srcW > 0, srcH > 0 else { return nil }

      let capW = clampedDimension(maxWidth)
      let capH = clampedDimension(maxHeight)
      let scale = min(Double(capW) / Double(srcW), Double(capH) / Double(srcH), 1.0)
      let destW = min(capW, max(1, Int((Double(srcW) * scale).rounded())))
      let destH = min(capH, max(1, Int((Double(srcH) * scale).rounded())))
      let (pixels, overflow) = destW.multipliedReportingOverflow(by: destH)
      guard !overflow, pixels > 0, pixels <= NativeSurfaceSnapshot.maxPixelCount else {
        return nil
      }

      guard
        let bitmap = unsafe NSBitmapImageRep(
          bitmapDataPlanes: nil,
          pixelsWide: destW,
          pixelsHigh: destH,
          bitsPerSample: 8,
          samplesPerPixel: 4,
          hasAlpha: true,
          isPlanar: false,
          colorSpaceName: .calibratedRGB,
          bitmapFormat: [],
          bytesPerRow: destW * 4,
          bitsPerPixel: 32
        ),
        let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap)
      else {
        return nil
      }

      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = graphicsContext
      graphicsContext.imageInterpolation = .high
      image.draw(
        in: NSRect(x: 0, y: 0, width: destW, height: destH),
        from: .zero,
        operation: .copy,
        fraction: 1.0
      )
      graphicsContext.flushGraphics()
      NSGraphicsContext.restoreGraphicsState()

      let byteCount = pixels * 4
      guard let dataPtr = unsafe bitmap.bitmapData else { return nil }
      var rgba = unsafe Array(UnsafeBufferPointer(start: dataPtr, count: byteCount))
      for pixelIndex in 0..<pixels {
        let base = pixelIndex * 4
        let alpha = rgba[base + 3]
        if alpha == 0 || alpha == 255 { continue }
        let a = UInt32(alpha)
        let half = a >> 1
        for channel in 0..<3 {
          let unpremul = (UInt32(rgba[base + channel]) * 255 + half) / a
          rgba[base + channel] = UInt8(min(unpremul, 255))
        }
      }
      return NativeSurfaceSnapshot(width: destW, height: destH, rgba: rgba)
    }

    private static func clampedDimension(_ value: Int) -> Int {
      (value > 0 && value <= maxSnapshotDimension) ? value : maxSnapshotDimension
    }
  }
#endif
