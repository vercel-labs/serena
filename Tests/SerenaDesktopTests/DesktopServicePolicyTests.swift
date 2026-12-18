import SerenaHostSPI
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

#if os(macOS)
  @testable import SerenaMacShell
#elseif os(Windows)
  @testable import SerenaHost
#endif

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

private final class BadgeSpy: AppBadgeDriver {
  let labels = Mutex<[String?]>([])
  let stops = Mutex(0)
  func setBadge(_ label: String?) { labels.withLock { $0.append(label) } }
  func shutdown() { stops.withLock { $0 += 1 } }
}

@Suite("Desktop service policies")
struct DesktopServicePolicyTests {
  @Test @AppActor
  func customSchemeOptInAndEnvironmentRoute() async throws {
    let preferences = "x-apple.systempreferences:com.apple.preference.security?Privacy"
    let slack = "SLACK://channel?team=abc&id=123"
    let mock = MockDesktopLauncherDriver()
    let restricted = OSDesktopServices(driver: mock)
    #expect(await restricted.openURL(preferences) == .rejectedUnsafeURL)
    #expect(!restricted.openURLDetached(slack))
    let options = DesktopLaunchOptions(
      launcherPolicy: .init(allowedCustomSchemes: [
        "slack://", "X-Apple.SystemPreferences:", "javascript", "file:", "data", "vbscript",
        "bad:payload", "c", "1bad",
      ])
    )
    #expect(options.launcherPolicy.allowedCustomSchemes == ["slack", "x-apple.systempreferences"])
    let runtime = DesktopShellServicesRuntime(
      commandMenus: [], useLiveOSDrivers: false, launcherPolicy: options.launcherPolicy)
    defer { runtime.shutdown() }
    var env = EnvironmentValues()
    runtime.apply(to: &env)
    let driver = try #require(env.desktopServices.driver as? MockDesktopLauncherDriver)
    #expect(env.openURL(preferences) == .systemAction)
    #expect(await env.desktopServices.openURL(slack) == .launched)
    #expect(env.openURL("https://example.org") == .systemAction)
    for unsafeURL in [
      "slackx://channel", "javascript:1", "data:text/html,x", "vbscript:1", "file:///foo",
      "c:/windows", "bad:payload", "SLACK://", "slack:\\host", "slack://a%00b", "slack:bad\nurl",
      "slack://\u{85}bad", "payload?slack://channel", "//slack:abc", "mailto:", "https:///path",
    ] {
      #expect(env.openURL(unsafeURL) == .discarded)
      #expect(await env.desktopServices.openURL(unsafeURL) == .rejectedUnsafeURL)
    }
    #expect(driver.openedURLs == [preferences, slack, "https://example.org"])
    #expect(mock.openedURLs.isEmpty)
    #if os(macOS)
      #expect(!MacDesktopLauncher.validateExternalURL(preferences))
      #expect(MacDesktopLauncher.validateExternalURL(preferences, policy: options.launcherPolicy))
    #endif
  }

  @Test
  func badgeCoalescesClearsAndCannotOutliveSession() async {
    let badge = BadgeSpy()
    let runtime = DesktopFeedback(badgeDriver: badge)
    let wakes = Mutex(0)
    runtime.install { wakes.withLock { $0 += 1 } }
    var env = EnvironmentValues()
    runtime.apply(to: &env)
    let handle = env.appBadge
    await Task.detached {
      handle.setBadge("1")
      handle.setBadge("2")
      handle.setBadge("bad\0data")
    }.value
    #expect(badge.labels.withLock { $0.isEmpty })
    #expect(wakes.withLock { $0 } == 2)
    runtime.pollEvents()
    runtime.pollEvents()
    handle.setBadge("")
    runtime.pollEvents()
    handle.setBadge("3")
    runtime.shutdown()
    runtime.shutdown()
    handle.setBadge("4")
    runtime.pollEvents()
    #expect(wakes.withLock { $0 } == 4)
    #expect(badge.labels.withLock { $0 } == ["2", nil])
    #expect(badge.stops.withLock { $0 } == 1)
  }

  @Test
  func soundEffectsRequireLocalAudioFiles() throws {
    let calls = Mutex<[String]>([])
    var env = EnvironmentValues()
    env.soundEffects = SoundEffects(
      play: { url in calls.withLock { $0.append(url.lastPathComponent) } },
      beep: { calls.withLock { $0.append("alert") } })
    for name in ["one.CAF", "two.aiff", "three.wav", "four.mp3", "missing"] {
      env.soundEffects.play(URL(fileURLWithPath: "/tmp/\(name)"))
    }
    for path in ["https://example.org/ping.caf", "file://remote/ping.wav", "file:///a%00b.caf"] {
      env.soundEffects.play(try #require(URL(string: path)))
    }
    env.soundEffects.beep()
    #expect(calls.withLock { $0 } == ["one.CAF", "two.aiff", "three.wav", "alert"])
  }

  @Test
  func credentialFactoryUsesPlatformAndValidatesBeforeIO() async throws {
    let policy = CredentialStorePolicy(
      accessibility: .whenUnlockedThisDeviceOnly, allowUserInteraction: false,
      useDataProtectionKeychain: true)
    let options = DesktopLaunchOptions(credentialStorePolicy: policy)
    let store = SecureCredentialStoreFactory.makeDefault(policy: options.credentialStorePolicy)
    #if os(macOS)
      let mac = try #require(store as? MacKeychainStore)
      #expect(mac.policy == policy)
      #expect(!DesktopLaunchOptions().credentialStorePolicy.allowUserInteraction)
    #elseif os(Windows)
      #expect(store is WindowsCredentialStore)
      let target = try WindowsCredentialStore.target(service: "s:", account: "a")
      #expect(try WindowsCredentialStore.target(service: "s", account: ":a") != target)
      #expect(try WindowsCredentialStore.target(service: "S:", account: "a") != target)
    #elseif os(Linux)
      #expect(store is LinuxSecretStore)
    #else
      #expect(store is UnsupportedCredentialStore)
    #endif
    #if os(macOS) || os(Windows) || os(Linux)
      await #expect(throws: CredentialStoreError.invalidIdentifier) {
        _ = try await store.getSecret(service: "bad\0", account: "a")
      }
    #endif
  }
}

#if os(macOS)
  @Suite("Login Keychain prompt suppression", .serialized)
  struct KeychainInteractionTests {
    @Test
    func unavailableOrFaultyControlsBlockAccess() async {
      let blocked = MacKeychainStore(policy: .init(), interaction: nil)
      await #expect(
        throws: CredentialStoreError.unavailable("Cannot query Keychain interaction policy")
      ) {
        _ = try await blocked.getSecret(service: "test", account: "test")
      }
      let failedGet = MacKeychainInteraction(read: { nil }, write: { _ in true })
      let failedSet = MacKeychainInteraction(read: { true }, write: { $0 })
      let unchanged = MacKeychainInteraction(read: { true }, write: { _ in true })
      for control in [failedGet, failedSet, unchanged] {
        #expect(throws: CredentialStoreError.self) {
          try MacKeychainInteraction.perform(suppress: true, using: control) {
            Issue.record("A failed interaction guard must not reach Security")
          }
        }
      }
    }

    @Test
    func priorPolicySurvivesFailuresAndConcurrentAccess() async throws {
      let enabled = Mutex(true)
      let control = MacKeychainInteraction(
        read: { enabled.withLock { $0 } },
        write: { flag in
          enabled.withLock { $0 = flag }
          return true
        })
      try await withThrowingTaskGroup(of: Void.self) { group in
        for index in 0..<100 {
          group.addTask {
            let suppress = index.isMultiple(of: 2)
            try MacKeychainInteraction.perform(suppress: suppress, using: control) {
              #expect(enabled.withLock { $0 } == !suppress)
            }
          }
        }
        try await group.waitForAll()
      }
      #expect(throws: CredentialStoreError.authenticationFailed) {
        try MacKeychainInteraction.perform(suppress: true, using: control) {
          () throws(CredentialStoreError) in
          #expect(!enabled.withLock { $0 })
          throw .authenticationFailed
        }
      }
      #expect(enabled.withLock { $0 })
      enabled.withLock { $0 = false }
      try MacKeychainInteraction.perform(suppress: true, using: control) {
        #expect(!enabled.withLock { $0 })
      }
      #expect(!enabled.withLock { $0 })
    }
  }
#endif
