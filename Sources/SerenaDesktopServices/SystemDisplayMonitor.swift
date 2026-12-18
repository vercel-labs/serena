package import SerenaHostSPI

#if os(macOS)
  private import SerenaMacWindow
#endif

/// Per-window observation lifetime. The desktop pump owns this alongside the live window.
package final class SystemDisplayMonitor: Sendable {
  package let initial: AccessibilityDisplayOptions
  package let theme: HostTheme?
  private let observation: any Sendable

  private init(_ initial: AccessibilityDisplayOptions, theme: HostTheme?, observation: any Sendable)
  {
    self.initial = initial
    self.theme = theme
    self.observation = observation
  }

  package static func install(
    driver: String, send: @escaping @Sendable (HostEvent) -> Void
  ) -> SystemDisplayMonitor? {
    #if os(macOS)
      guard driver == "cocoa", let monitor = MacDisplayObserver.install(send: send) else {
        return nil
      }
      return SystemDisplayMonitor(
        monitor.initial, theme: monitor.appearance, observation: monitor)
    #elseif os(Linux) || os(Windows)
      guard driver == "windows" || driver == "wayland" || driver == "x11" else { return nil }
      let monitor = NativeDisplayObserver(send: send)
      return SystemDisplayMonitor(monitor.initial, theme: nil, observation: monitor)
    #else
      return nil
    #endif
  }
}
