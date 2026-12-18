import SerenaCore
import SerenaHostSPI
import SerenaUI
import Synchronization
import Testing

#if os(macOS)
  import AppKit
  import AudioToolbox
  @testable import SerenaDesktop
  @testable import SerenaMacShell
  @testable import SerenaMacWindow
#elseif os(Linux) || os(Windows)
  import CSerenaDesktopServices
  @testable import SerenaDesktopServices
#endif

@Suite("Desktop OS services", .serialized)
struct DesktopServicesSpikeTests {
  #if os(Linux) || os(Windows)
    @Test
    func nativeDisplayEventABI() {
      var values = SerenaDisplayOptions()
      #expect(NativeDisplayObserver.hostEvent(values) == .accessibilityDisplayChange(.init()))
      values.event = SERENA_SYSTEM_WAKE
      #expect(NativeDisplayObserver.hostEvent(values) == .systemWake)
      values.event = SERENA_DISPLAYS_DID_WAKE
      #expect(NativeDisplayObserver.hostEvent(values) == .displaysDidWake)
    }
  #endif
  #if os(macOS)
    @Test @MainActor
    func workspaceNotificationsHaveWindowLifetime() {
      let center = NotificationCenter()
      let events = Mutex<[HostEvent]>([])
      var monitor: MacDisplayObserver? = MacDisplayObserver(
        workspaceCenter: center, read: { (.init(), .light) },
        send: { event in events.withLock { $0.append(event) } })
      #expect(monitor != nil)
      center.post(name: NSWorkspace.didWakeNotification, object: nil)
      center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
      monitor = nil
      center.post(name: NSWorkspace.didWakeNotification, object: nil)
      #expect(events.withLock { $0 } == [.systemWake, .displaysDidWake])
    }

    @Test @MainActor
    func badgeThroughEnvironmentAndNativePump() {
      let tile = NSApplication.shared.dockTile
      let original = tile.badgeLabel
      defer { tile.badgeLabel = original }
      let runtime = DesktopFeedback(live: true, identifier: "org.serena.spike")
      var env = EnvironmentValues()
      runtime.apply(to: &env)
      env.appBadge.setBadge("42")
      runtime.pollEvents()
      #expect(tile.badgeLabel == "42")
      env.appBadge.setBadge(nil)
      runtime.pollEvents()
      #expect(tile.badgeLabel?.isEmpty != false)
      runtime.shutdown()
      #expect(tile.badgeLabel == original)
    }

    @Test(.enabled(if: SerenaConfiguration.environmentVariable("SERENA_SERVICES_SPIKE") == "1"))
    func readOnlyKeychainProbe() async throws {
      let controls = try #require(MacKeychainInteraction.system)
      let before = try #require(controls.read() as Bool?)
      try MacKeychainInteraction.perform(suppress: true, using: controls) {
        #expect(controls.read() == false)
      }
      #expect(controls.read() == before)
      #expect(try !MacKeychainInteraction.authenticationUIFail().isEmpty)
      let service = "org.serena.spike.\(UUID().uuidString)"
      let store = MacKeychainStore(allowUserInteraction: false)
      do {
        let secret = try await store.getSecret(service: service, account: "missing")
        #expect(secret == nil)
      } catch CredentialStoreError.authenticationFailed {
        // A locked Keychain must report the interaction failure without showing a prompt.
      }
      #expect(controls.read() == before)
      let blocked = MacKeychainStore(policy: .init(), interaction: nil)
      await #expect(throws: CredentialStoreError.self) {
        _ = try await blocked.getSecret(service: service, account: "missing")
      }
    }

    @Test(.enabled(if: SerenaConfiguration.environmentVariable("SERENA_SERVICES_SPIKE") == "1"))
    func systemSoundCreationPlaybackAndDisposal() async throws {
      let url = URL.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
      try Self.quietCAF().write(to: url, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: url) }
      let driver = MacSoundEffects()
      defer { driver.shutdown() }
      let completed = Mutex(false)
      let sounds = SoundEffects(
        play: { file in driver.play(file) { completed.withLock { $0 = true } } },
        beep: driver.beep)
      sounds.play(url)
      var id = try #require(await driver.cachedSound(for: url))
      var isUI: UInt32 = 0
      var size: UInt32 = 4
      let status = unsafe AudioServicesGetProperty(
        kAudioServicesPropertyIsUISound, 4, &id, &size, &isUI)
      #expect(status == 0)
      #expect(isUI == 1)
      for _ in 0..<300 {
        if completed.withLock({ $0 }) { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(completed.withLock { $0 })
      sounds.play(url)
      #expect(await driver.cachedSound(for: url) == id)
      driver.shutdown()
      sounds.play(url)
      #expect(await driver.cachedSound(for: url) == nil)
    }

    /// 40 ms of mono signed PCM at 44.1 kHz, peak amplitude 8 / 32768.
    private static func quietCAF() -> Data {
      var bytes = Array("caff".utf8)
      func bigEndian<T: FixedWidthInteger>(_ value: T) {
        for index in (0..<(T.bitWidth / 8)).reversed() {
          bytes.append(UInt8(truncatingIfNeeded: value >> (8 * index)))
        }
      }
      bigEndian(UInt32(0x0001_0000))
      bytes += "desc".utf8
      bigEndian(UInt64(32))
      bigEndian(Double(44_100).bitPattern)
      bytes += "lpcm".utf8
      for value: UInt32 in [0, 2, 1, 1, 16] { bigEndian(value) }
      bytes += "data".utf8
      bigEndian(UInt64(4 + 1764 * 2))
      bigEndian(UInt32(0))
      for index in 0..<1764 {
        bigEndian(Int16(index % 100 < 50 ? 8 : -8))
      }
      return Data(bytes)
    }
  #elseif os(Windows)
    @Test
    func credentialManagerRejectsOversizedPayloadBeforeWriting() async {
      let store = WindowsCredentialStore()
      await #expect(throws: CredentialStoreError.self) {
        try await store.setSecret(
          [UInt8](repeating: 0, count: 65_536), service: "org.serena.spike", account: "size")
      }
    }
  #elseif os(Linux)
    /// Run under dbus-run-session with GIO installed to exercise a real session bus.
    @Test(.enabled(if: SerenaConfiguration.environmentVariable("SERENA_SERVICES_SPIKE") == "1"))
    func launcherConnectionLifetime() throws {
      try "application://org.serena.spike.desktop".withCString { name in
        let bus = unsafe serena_badge_update(0, name, 15, 1)
        try #require(bus != 0)
        let cleared = unsafe serena_badge_update(bus, name, 0, 0)
        defer { serena_badge_close(cleared) }
        #expect(cleared == bus)
      }
    }
  #endif
}
