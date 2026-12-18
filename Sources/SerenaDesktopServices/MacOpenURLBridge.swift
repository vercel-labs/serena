private import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Cross-platform deep-link Apple Event ingress bridge delegating to `SerenaMacShell` on macOS
/// and acting as a clean no-op elsewhere.
package final class MacOpenURLBridge: Sendable {
  private let driver: (any OpenURLIngressDriver)?

  package init() {
    #if os(macOS)
      self.driver = MacOpenURLIngressDriver()
    #else
      self.driver = nil
    #endif
  }

  deinit {
    uninstall()
  }

  /// Whether the macOS Apple Event `kAEGetURL` handler is currently installed by this bridge.
  package var isInstalled: Bool {
    driver?.isInstalled ?? false
  }

  /// Installs the macOS `kAEGetURL` Apple Event handler and wake callback.
  /// Returns `false` on non-macOS platforms or if native installation fails.
  @discardableResult
  package func install(wake: @escaping @Sendable () -> Void) -> Bool {
    driver?.install(wake: wake) ?? false
  }

  /// Removes the Apple Event handler, clears the wake callback, and drains buffered URLs.
  package func uninstall() {
    driver?.uninstall()
  }

  /// Pops the oldest buffered UTF-8 URL from the macOS Apple Event queue, or returns `nil`.
  package func pollNext() -> String? {
    driver?.pollNext()
  }

  /// Drains all currently buffered UTF-8 URLs in FIFO order.
  package func pollAll() -> [String] {
    driver?.pollAll() ?? []
  }

  /// Enqueues `url` through the native macOS mutex ring queue and wake callback path for
  /// deterministic testing without invoking LaunchServices.
  @discardableResult
  package func enqueueForTesting(_ url: String) -> Bool {
    driver?.enqueueForTesting(url) ?? false
  }

  /// Safely activates the running macOS application on the main thread when a deep link is handled.
  package static func bringAppToFront() {
    #if os(macOS)
      MacOpenURLIngressDriver.activateApplication()
    #endif
  }
}
