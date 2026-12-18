#if os(Linux)
  import SerenaCore
  import SerenaHostSPI
  import Synchronization
  import Testing

  @testable import SerenaDesktopServices

  #if canImport(FoundationEssentials)
    import FoundationEssentials
  #else
    import Foundation
  #endif

  /// Run scripts/test-desktop-wake.py after building SerenaSpikeTests. Its private bus
  /// holds both login1 and Mutter names and reports when the listener connections vanish.
  @Suite("Private D-Bus wake delivery")
  struct LinuxWakeSpikeTests {
    private static let fixture = SerenaConfiguration.environmentVariable("SERENA_WAKE_SPIKE_DIR")

    @Test(.enabled(if: Self.fixture != nil))
    func queuedSignalsDuringSelfRelease() async throws {
      let directory = try #require(Self.fixture)
      let gate = OSConditionLock()
      let owner = Mutex<NativeDisplayObserver?>(nil)
      let events = Mutex<[HostEvent]>([])
      let active = owner.withLock { listener in
        listener = NativeDisplayObserver { event in
          events.withLock { $0.append(event) }
          guard event == .systemWake else { return }
          // Hold dispatch while the sender queues additional signals on both connections.
          gate.withLock {
            _ = FileManager.default.createFile(atPath: directory + "/blocked", contents: nil)
            gate.wait(timeoutMilliseconds: 10_000) {
              !FileManager.default.fileExists(atPath: directory + "/queued")
            }
          }
          owner.withLock { $0 = nil }
        }
        return listener?.isObserving == true
      }
      try #require(active)
      for _ in 0..<500 {
        if FileManager.default.fileExists(atPath: directory + "/queued") { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      gate.withLock { gate.broadcast() }
      try #require(FileManager.default.fileExists(atPath: directory + "/queued"))
      for _ in 0..<500 {
        if FileManager.default.fileExists(atPath: directory + "/released") { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(FileManager.default.fileExists(atPath: directory + "/released"))
      #expect(owner.withLock { $0 == nil })
      #expect(events.withLock { $0 } == [.systemWake])
    }
  }
#endif
