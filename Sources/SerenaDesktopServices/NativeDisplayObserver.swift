#if os(Linux) || os(Windows)
  internal import CSerenaDesktopServices
  private import SerenaCore
  internal import SerenaHostSPI

  /// Only the callback token crosses the ABI. Both drivers join on external teardown.
  /// A final release inside send stops new callbacks and defers cleanup to listener exit.
  @safe
  internal final class NativeDisplayObserver: Sendable {
    private final class Callback: Sendable {
      let send: @Sendable (HostEvent) -> Void
      init(_ send: @escaping @Sendable (HostEvent) -> Void) { self.send = send }
    }

    let initial: AccessibilityDisplayOptions
    private let handle: UInt
    private let callback: Callback

    var isObserving: Bool { handle != 0 }

    init(reportInitial: Bool = false, send: @escaping @Sendable (HostEvent) -> Void) {
      let callback = Callback(send)
      self.callback = callback
      let token = unsafe UInt(bitPattern: Unmanaged.passUnretained(callback).toOpaque())
      let connection = serena_display_observe(token, reportInitial ? 1 : 0) { token, values in
        guard let pointer = unsafe UnsafeRawPointer(bitPattern: token) else { return }
        let receiver = unsafe Unmanaged<Callback>.fromOpaque(pointer).takeUnretainedValue()
        if let value = NativeDisplayObserver.hostEvent(values) {
          receiver.send(value)
        }
      }
      handle = connection.handle
      initial = Self.decode(connection.initial)
    }

    deinit {
      withExtendedLifetime(callback) { serena_display_stop(handle) }
    }

    internal static func hostEvent(_ values: SerenaDisplayOptions) -> HostEvent? {
      switch values.event {
      case SERENA_DISPLAY_OPTIONS_CHANGED: .accessibilityDisplayChange(decode(values))
      case SERENA_SYSTEM_WAKE: .systemWake
      case SERENA_DISPLAYS_DID_WAKE: .displaysDidWake
      default: nil
      }
    }

    private static func decode(_ raw: SerenaDisplayOptions) -> AccessibilityDisplayOptions {
      let accent = raw.accent_argb
      let color = Color.srgb(
        red: Float((accent >> 16) & 255) / 255, green: Float((accent >> 8) & 255) / 255,
        blue: Float(accent & 255) / 255)
      return AccessibilityDisplayOptions(
        reducedMotion: raw.reduced_motion != 0,
        reduceTransparency: raw.reduce_transparency != 0,
        increaseContrast: raw.increase_contrast != 0,
        voiceOverEnabled: raw.screen_reader != 0,
        systemAccentColor: accent == 0 ? .blue : color)
    }
  }
#endif
