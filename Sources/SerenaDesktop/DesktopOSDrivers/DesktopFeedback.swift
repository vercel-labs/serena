internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaUI
private import Synchronization

#if os(macOS)
  private import SerenaMacShell
#elseif os(Linux) || os(Windows)
  private import SerenaDesktopServices
#endif

/// Only the latest badge matters when several app windows update in one pump cycle.
internal final class DesktopFeedback: Sendable {
  private struct State: Sendable {
    var wake: (@Sendable () -> Void)?
    var pending: String?
    var changed = false
    var closed = false
  }

  private let state = Mutex(State())
  private let badgeDriver: (any AppBadgeDriver)?
  #if os(macOS)
    private let audio: MacSoundEffects?
  #endif

  init(live: Bool, identifier: String) {
    #if os(macOS)
      badgeDriver = live ? MacAppBadge() : nil
      audio = live ? MacSoundEffects() : nil
    #elseif os(Linux) || os(Windows)
      badgeDriver =
        live ? NativeAppBadge(identifier: AppMetadata.sanitizeIdentifier(identifier)) : nil
    #else
      badgeDriver = nil
    #endif
  }

  init(badgeDriver: any AppBadgeDriver) {
    self.badgeDriver = badgeDriver
    #if os(macOS)
      audio = nil
    #endif
  }

  /// Register before first show, including when AccessKit is disabled.
  func observeTaskbar(on host: any LiveWindowHost) {
    #if os(Windows)
      guard host.videoDriverName == "windows", let driver = badgeDriver as? NativeAppBadge
      else { return }
      if let window = host.nativeWindowHandle {
        driver.observe(window: window.bitPattern)
      } else if case .win32(_, let hwnd) = try? host.extractNativeSurface() {
        driver.observe(window: hwnd.bitPattern)
      }
    #endif
  }

  func install(wake: @escaping @Sendable () -> Void) {
    state.withLock { if !$0.closed { $0.wake = wake } }
  }

  func apply(to env: inout EnvironmentValues) {
    if badgeDriver != nil {
      env.appBadge = AppBadge { [weak self] label in
        let wake = self?.state.withLock { current -> (@Sendable () -> Void)? in
          guard !current.closed else { return nil }
          current.pending = label
          current.changed = true
          return current.wake
        }
        wake?()
      }
    }
    #if os(macOS)
      if let audio {
        env.soundEffects = SoundEffects(play: { audio.play($0) }, beep: audio.beep)
      }
    #endif
  }

  /// Called by the same native pump that owns shutdown.
  func pollEvents() {
    let change = state.withLock { current -> (Bool, String?) in
      defer { current.changed = false }
      return (current.changed && !current.closed, current.pending)
    }
    if change.0 { badgeDriver?.setBadge(change.1) }
  }

  func shutdown() {
    let closed = state.withLock {
      defer { $0 = State(closed: true) }
      return $0.closed
    }
    guard !closed else { return }
    badgeDriver?.shutdown()
    #if os(macOS)
      audio?.shutdown()
    #endif
  }
}
