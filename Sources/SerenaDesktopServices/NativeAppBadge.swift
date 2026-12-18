#if os(Linux) || os(Windows)
  private import CSerenaDesktopServices
  package import SerenaHostSPI
  private import Synchronization

  #if os(Linux)
    /// Keep one sender for the entire launcher entry lifetime. Only a worker connects to the
    /// session bus, so even an unresponsive bus doesn't hold up a native window or shutdown.
    @safe
    package final class NativeAppBadge: AppBadgeDriver {
      private struct State: Sendable {
        var bus: UInt = 0
        var pending: String?
        var changed = false
        var running = false
        var closed = false
      }

      private let state = Mutex(State())
      private let uri: String

      package init(identifier: String) {
        uri = "application://\(identifier).desktop"
      }

      deinit {
        serena_badge_close(state.withLock { $0.bus })
      }

      package func setBadge(_ label: String?) {
        let start = state.withLock { current in
          guard !current.closed else { return false }
          current.pending = label
          current.changed = true
          defer { current.running = true }
          return !current.running
        }
        if start { Task.detached { [self] in drain() } }
      }

      private func drain() {
        var bus = state.withLock { $0.bus }
        while true {
          let request = state.withLock { current in
            if !current.changed || current.closed {
              current.bus = current.closed ? 0 : bus
              current.running = false
            }
            current.changed = false
            return (current.running, current.closed, current.pending)
          }
          guard request.0 else {
            if request.1 { serena_badge_close(bus) }
            return
          }
          let count = request.2.map { max(Int64($0) ?? 1, 0) } ?? 0
          bus = uri.withCString { name in
            unsafe serena_badge_update(bus, name, count, request.2 == nil ? 0 : 1)
          }
        }
      }

      package func shutdown() {
        let bus = state.withLock { current in
          current.closed = true
          if current.running { return UInt(0) }
          defer { current.bus = 0 }
          return current.bus
        }
        if bus != 0 { Task.detached { serena_badge_close(bus) } }
      }
    }
  #else
    /// The subclass owns a Swift reference until WM_NCDESTROY or session shutdown.
    @safe
    package struct NativeAppBadge: AppBadgeDriver {
      private let badges = TaskbarBadges(
        apply: Self.applyOverlay, detach: { serena_badge_unwatch($0) })

      package init(identifier _: String) {}

      package func observe(window: UInt) {
        guard badges.register(window) else { return }
        let owner = unsafe Unmanaged.passRetained(badges)
        let token = unsafe UInt(bitPattern: owner.toOpaque())
        let installed = serena_badge_watch(window, token) { token, window, event in
          guard let raw = unsafe UnsafeRawPointer(bitPattern: token) else { return }
          let listener = unsafe Unmanaged<TaskbarBadges>.fromOpaque(raw)
          if event == SERENA_TASKBAR_CLOSED {
            unsafe listener.takeRetainedValue().remove(window)
          } else {
            let badges = unsafe listener.takeUnretainedValue()
            badges.setReady(event == SERENA_TASKBAR_READY, window: window)
          }
        }
        if installed == 0 {
          badges.remove(window)
          unsafe owner.release()
        }
      }

      private static func applyOverlay(_ window: UInt, label: String?) {
        let text = label ?? ""
        let compact =
          text.count > 3 && text.allSatisfy(\.isNumber)
          ? "99+" : String(text.prefix(3))
        let icon = Array(compact.utf16) + [0]
        let description = Array(text.utf16) + [0]
        icon.withUnsafeBufferPointer { glyphs in
          description.withUnsafeBufferPointer { full in
            unsafe serena_badge_update(window, glyphs.baseAddress, full.baseAddress)
          }
        }
      }

      package func setBadge(_ label: String?) { badges.setBadge(label) }
      package func shutdown() { badges.shutdown() }
    }
  #endif
#endif
