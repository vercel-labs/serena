#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

public enum WebViewPopupPolicy: Sendable, Hashable {
  case block, openInCurrentTab, createChildController
}

public enum WebViewNavigationDecision: Sendable, Hashable {
  case allow, cancel, openExternal, download
}

public enum WebViewResponseDecision: Sendable, Hashable {
  case allow, cancel, download
}

public struct WebViewNavigationRequest: Sendable, Hashable {
  public let url: URL
  public let isMainFrame: Bool
  public let isLinkActivated: Bool
  public let isPopup: Bool
  public let shouldPerformDownload: Bool

  public init(
    url: URL, isMainFrame: Bool = true, isLinkActivated: Bool = false,
    isPopup: Bool = false, shouldPerformDownload: Bool = false
  ) {
    self.url = url
    self.isMainFrame = isMainFrame
    self.isLinkActivated = isLinkActivated
    self.isPopup = isPopup
    self.shouldPerformDownload = shouldPerformDownload
  }
}

public struct WebViewNavigationResponse: Sendable, Hashable {
  public let url: URL
  public let mimeType: String?
  public let suggestedFilename: String?
  public let isAttachment: Bool
  public let canShowMIMEType: Bool

  public init(
    url: URL, mimeType: String?, suggestedFilename: String?,
    isAttachment: Bool, canShowMIMEType: Bool
  ) {
    self.url = url
    self.mimeType = mimeType
    self.suggestedFilename = suggestedFilename
    self.isAttachment = isAttachment
    self.canShowMIMEType = canShowMIMEType
  }
}

public enum WebViewJavaScriptDialog: Sendable, Hashable {
  case alert(String)
  case confirm(String)
  case prompt(String, defaultText: String?)
}

public enum WebViewMediaType: Sendable, Hashable {
  case microphone, camera, cameraAndMicrophone
}

/// The protection space of a single request. A subresource or proxy may have a
/// different origin from the visible page. No proposed credential is exposed.
public struct WebViewAuthenticationChallenge: Sendable, Hashable {
  public let host: String
  public let port: Int
  public let scheme: String?
  public let realm: String?
  public let method: String
  public let isProxy: Bool
  public let previousFailureCount: Int

  public init(
    host: String, port: Int, scheme: String?, realm: String?, method: String,
    isProxy: Bool, previousFailureCount: Int
  ) {
    self.host = host
    self.port = port
    self.scheme = scheme
    self.realm = realm
    self.method = method
    self.isProxy = isProxy
    self.previousFailureCount = previousFailureCount
  }
}

public enum WebViewAuthenticationDecision: Sendable, Hashable {
  case performDefaultHandling, cancel
  case credentials(user: String, password: String)
}

/// Thread-safe hooks. Decision callbacks run synchronously on the native event thread.
/// The navigation allowlist and file scope still apply when a callback returns `.allow`.
public final class WebViewDelegates: Sendable, Hashable {
  public let decideNavigation: @Sendable (WebViewNavigationRequest) -> WebViewNavigationDecision
  package let hasCustomResponsePolicy: Bool
  public let decideNavigationResponse:
    @Sendable (WebViewNavigationResponse) -> WebViewResponseDecision
  /// Explicit handoff for approved custom links. Only a link gesture can leave the web view.
  public let onOpenExternal: (@Sendable (URL) -> Void)?
  public let onCloseRequest: @Sendable () -> Void
  /// Nil cancels. Return an empty string to acknowledge an alert or accept a confirmation.
  public let onJavaScriptDialog:
    @Sendable (WebViewJavaScriptDialog, WebViewFrameInfo) async -> String?
  public let onFileUploadPanel: @Sendable (WebViewFrameInfo, Bool) async -> [URL]?
  public let onMediaPermissionRequest: @Sendable (WebViewFrameInfo, WebViewMediaType) async -> Bool
  public let onAuthenticationChallenge:
    @Sendable (WebViewAuthenticationChallenge) async -> WebViewAuthenticationDecision
  public let onDownloadStart: @Sendable (WebViewDownload) async -> URL?

  public init(
    decideNavigation: @escaping @Sendable (WebViewNavigationRequest) -> WebViewNavigationDecision =
      { $0.shouldPerformDownload ? .download : .allow },
    decideNavigationResponse:
      (@Sendable (WebViewNavigationResponse) -> WebViewResponseDecision)? = nil,
    onOpenExternal: (@Sendable (URL) -> Void)? = nil,
    onCloseRequest: @escaping @Sendable () -> Void = {},
    onJavaScriptDialog:
      @escaping @Sendable (WebViewJavaScriptDialog, WebViewFrameInfo) async -> String? =
      { _, _ in nil },
    onFileUploadPanel: @escaping @Sendable (WebViewFrameInfo, Bool) async -> [URL]? =
      { _, _ in nil },
    onMediaPermissionRequest:
      @escaping @Sendable (WebViewFrameInfo, WebViewMediaType) async -> Bool = { _, _ in false },
    onAuthenticationChallenge:
      @escaping @Sendable (WebViewAuthenticationChallenge) async -> WebViewAuthenticationDecision =
      { _ in .performDefaultHandling },
    onDownloadStart: @escaping @Sendable (WebViewDownload) async -> URL? = { _ in nil }
  ) {
    self.decideNavigation = decideNavigation
    self.hasCustomResponsePolicy = decideNavigationResponse != nil
    self.decideNavigationResponse =
      decideNavigationResponse ?? { $0.isAttachment || !$0.canShowMIMEType ? .download : .allow }
    self.onOpenExternal = onOpenExternal
    self.onCloseRequest = onCloseRequest
    self.onJavaScriptDialog = onJavaScriptDialog
    self.onFileUploadPanel = onFileUploadPanel
    self.onMediaPermissionRequest = onMediaPermissionRequest
    self.onAuthenticationChallenge = onAuthenticationChallenge
    self.onDownloadStart = onDownloadStart
  }

  public static let `default` = WebViewDelegates()
  public static func == (lhs: WebViewDelegates, rhs: WebViewDelegates) -> Bool { lhs === rhs }
  public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
