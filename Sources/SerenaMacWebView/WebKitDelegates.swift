#if os(macOS)
  internal import SerenaHostSPI
  private import SerenaMacWindow
  internal import WebKit

  extension WKNavigationAction {
    internal var portable: WebViewNavigationRequest? {
      guard let url = request.url else { return nil }
      return .init(
        url: url, isMainFrame: targetFrame?.isMainFrame ?? true,
        isLinkActivated: navigationType == .linkActivated,
        isPopup: targetFrame == nil, shouldPerformDownload: shouldPerformDownload
      )
    }
  }

  extension URLResponse {
    fileprivate func portable(
      canShow: Bool, filename: String? = nil
    ) -> WebViewNavigationResponse? {
      guard let url else { return nil }
      let header = (self as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
      let kind = header?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces)
      return .init(
        url: url, mimeType: mimeType, suggestedFilename: filename ?? suggestedFilename,
        isAttachment: kind?.lowercased() == "attachment", canShowMIMEType: canShow
      )
    }
  }

  @MainActor
  private final class WebKitDecision<Value: Sendable> {
    private var continuation: CheckedContinuation<Value?, Never>?
    private var task: Task<Void, Never>?

    func run(_ operation: @escaping @Sendable () async -> Value) async -> Value? {
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          self.continuation = continuation
          guard !Task.isCancelled else { return cancel() }
          task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await operation()
            self?.finish(result)
          }
        }
      } onCancel: {
        MacThread0Trampoline.performOnMainThread { self.cancel() }
      }
    }

    func cancel() {
      task?.cancel()
      finish(nil)
    }

    private func finish(_ result: Value?) {
      let pending = continuation
      continuation = nil
      task = nil
      pending?.resume(returning: result)
    }
  }

  extension MacWebViewDelegateProxy {
    fileprivate func decide<Value: Sendable>(
      _ operation: @escaping @Sendable (WebViewDelegates) async -> Value
    ) async -> Value? {
      guard let delegates = surface?.configuration.delegates else { return nil }
      let decision = WebKitDecision<Value>()
      let key = ObjectIdentifier(decision)
      decisions[key] = { decision.cancel() }
      defer { decisions[key] = nil }
      let value = await decision.run { await operation(delegates) }
      return surface?.isDestroyed == false ? value : nil
    }

    private func dialog(_ value: WebViewJavaScriptDialog, frame: WebViewFrameInfo) async -> String?
    {
      await decide { await $0.onJavaScriptDialog(value, frame) } ?? nil
    }
  }

  extension MacWebViewDelegateProxy: WKUIDelegate {
    func webView(
      _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
      for action: WKNavigationAction, windowFeatures _: WKWindowFeatures
    ) -> WKWebView? {
      guard let surface, !surface.isDestroyed, let request = action.portable,
        surface.isNavigationAllowed(url: request.url, isMainFrame: true, allowBlank: true)
      else { return nil }
      switch surface.configuration.popupPolicy {
      case .block: return nil
      case .openInCurrentTab:
        webView.load(action.request)
        return nil
      case .createChildController:
        return surface.uiBox.resources?.popup?(configuration, request)
      }
    }

    func webViewDidClose(_: WKWebView) {
      surface?.configuration.delegates.onCloseRequest()
    }

    func webView(
      _: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo
    ) async {
      _ = await dialog(.alert(message), frame: frame.portable)
    }

    func webView(
      _: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
      await dialog(.confirm(message), frame: frame.portable) != nil
    }

    func webView(
      _: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
      initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
      await dialog(.prompt(prompt, defaultText: defaultText), frame: frame.portable)
    }

    func webView(
      _: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
      initiatedByFrame frame: WKFrameInfo
    ) async -> [URL]? {
      let info = frame.portable
      let multiple = parameters.allowsMultipleSelection
      let selection = await decide { await $0.onFileUploadPanel(info, multiple) }
      guard let urls = selection ?? nil, urls.allSatisfy(\.isFileURL)
      else { return nil }
      return parameters.allowsMultipleSelection ? urls : Array(urls.prefix(1))
    }

    func webView(
      _: WKWebView, decideMediaCapturePermissionsFor _: WKSecurityOrigin,
      initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
      let media: WebViewMediaType
      switch type {
      case .microphone: media = .microphone
      case .camera: media = .camera
      case .cameraAndMicrophone: media = .cameraAndMicrophone
      @unknown default: return .deny
      }
      let info = frame.portable
      let result = await decide { await $0.onMediaPermissionRequest(info, media) }
      return result == true && surface?.isDestroyed == false ? .grant : .deny
    }

    func webView(
      _: WKWebView, respondTo challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
      let space = challenge.protectionSpace
      let request = WebViewAuthenticationChallenge(
        host: space.host, port: space.port, scheme: space.protocol, realm: space.realm,
        method: space.authenticationMethod, isProxy: space.isProxy(),
        previousFailureCount: challenge.previousFailureCount
      )
      let decision = await decide { await $0.onAuthenticationChallenge(request) }
      guard surface?.isDestroyed == false else { return (.cancelAuthenticationChallenge, nil) }
      switch decision {
      case .performDefaultHandling: return (.performDefaultHandling, nil)
      case .credentials(let user, let password):
        return (.useCredential, URLCredential(user: user, password: password, persistence: .none))
      case .cancel, nil: return (.cancelAuthenticationChallenge, nil)
      }
    }
  }

  extension MacWebViewDelegateProxy: WKDownloadDelegate {
    func webView(
      _: WKWebView, decidePolicyFor response: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
      guard let surface, !surface.isDestroyed,
        let request = response.response.portable(canShow: response.canShowMIMEType),
        surface.isNavigationAllowed(
          url: request.url, isMainFrame: response.isForMainFrame, allowBlank: true
        )
      else { return .cancel }
      switch surface.configuration.delegates.decideNavigationResponse(request) {
      case .allow: return .allow
      case .cancel: return .cancel
      case .download: return .download
      }
    }

    func webView(
      _: WKWebView, navigationAction _: WKNavigationAction, didBecome download: WKDownload
    ) {
      download.delegate = self
    }

    func webView(
      _: WKWebView, navigationResponse _: WKNavigationResponse, didBecome download: WKDownload
    ) {
      download.delegate = self
    }

    func download(
      _: WKDownload, decidedPolicyForHTTPRedirection _: HTTPURLResponse, newRequest: URLRequest
    ) async -> WKDownload.RedirectPolicy {
      guard let surface, !surface.isDestroyed,
        surface.isNavigationAllowed(url: newRequest.url, isMainFrame: true, allowBlank: false)
      else { return .cancel }
      return .allow
    }

    func download(
      _ download: WKDownload, decideDestinationUsing response: URLResponse,
      suggestedFilename: String
    ) async -> URL? {
      guard let info = response.portable(canShow: false, filename: suggestedFilename)
      else { return nil }
      let key = ObjectIdentifier(download)
      let token = WebViewDownload(response: info) { [weak self, weak download] completed in
        MacThread0Trampoline.performOnMainThread {
          // Keep the instance alive while using its identity as a dictionary key.
          guard let download else { return completed() }
          self?.downloads.removeValue(forKey: key)
          download.cancel { _ in completed() }
        }
      }
      downloads[key] = Transfer(token: token)
      let destination = await decide { await $0.onDownloadStart(token) }
      guard let url = destination ?? nil, surface?.isDestroyed == false else {
        downloads.removeValue(forKey: key)?.token.decline()
        return nil
      }
      guard let partial = token.start(at: url) else {
        downloads[key] = nil
        return nil
      }
      let changed: @Sendable (Progress, NSKeyValueObservedChange<Int64>) -> Void = { value, _ in
        token.progress(received: value.completedUnitCount, total: value.totalUnitCount)
      }
      let progress = download.progress
      downloads[key]?.observers = [
        progress.observe(\.completedUnitCount, options: [.initial, .new], changeHandler: changed),
        progress.observe(\.totalUnitCount, options: [.new], changeHandler: changed),
      ]
      return partial
    }

    func downloadDidFinish(_ download: WKDownload) {
      downloads.removeValue(forKey: ObjectIdentifier(download))?.token.finish()
    }

    func download(_ download: WKDownload, didFailWithError _: any Error, resumeData _: Data?) {
      downloads.removeValue(forKey: ObjectIdentifier(download))?.token.fail()
    }
  }
#endif
