import SerenaA11y
import SerenaAccessKit
import Synchronization
import Testing

@Suite("AccessKit native operation lifecycle")
struct AccessKitLifecycleTests {
  private final class CallbackCapture: Sendable {
    let onRelease: @Sendable () -> Void
    init(onRelease: @escaping @Sendable () -> Void) { self.onRelease = onRelease }
    deinit { onRelease() }
  }

  @Test("Callback replacement and close release captures outside the coordinator lock")
  func callbackReleaseReentry() {
    let driver = AccessKitLiveDriver(candidatePaths: [])
    let observed = Mutex<[Bool]>([])
    func install() {
      let capture = CallbackCapture {
        let closed = driver.isClosed
        observed.withLock { $0.append(closed) }
      }
      driver.setActionCallback { _ in withExtendedLifetime(capture) {} }
    }
    install()
    install()
    driver.close()
    driver.setActionCallback { _ in Issue.record("Registered after close") }
    #expect(observed.withLock { $0 } == [false, true])
    #expect(!driver.hasActionCallback)
    #expect(driver.isClosed)
  }

  #if os(macOS) || os(Linux)
    @Test("Actions from retiring adapters cannot cancel a replacement or reach the new window")
    func retireReplacement() throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "cancelreplacement", config: MockDylibConfig(fireActionOnFree: true)
      )
      defer {
        MockDylibHarness.cleanup(paths: [
          artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath,
        ])
      }
      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      #expect(driver.attachNativeAdapter(windowHandle: 0x1400))
      driver.setActionCallback { _ in Issue.record("Callback from retired adapter") }
      #expect(driver.attachNativeAdapter(windowHandle: 0x1600))
      #expect(driver.isAttachedToNativeAdapter)
      driver.close()
      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      let lines = log.split(separator: "\n")
      #expect(lines.count(where: { $0 == "ADAPTER_NEW" }) == 2)
      #expect(lines.count(where: { $0 == "ADAPTER_FREE_DONE" }) == 2)
      #expect(!log.contains("CONCURRENT_RACE"))
    }

    @Test("Reentrant detach and close suppress subsequent native requests")
    func closeDuringDeferredFree() throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "escalateclose", config: MockDylibConfig(fireActionOnFree: true)
      )
      defer {
        MockDylibHarness.cleanup(paths: [
          artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath,
        ])
      }
      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      var encoder = AccessKitAdapter()
      let submitted = encoder.submit(AccessKitLiveDriverMockTests.makeNativeTestTree())
      let update = try #require(submitted)
      #expect(driver.attachNativeAdapter(windowHandle: 0x1800))
      driver.setActionCallback { incoming in
        driver.detachNativeAdapter()
        #expect(incoming.targetID == SemanticNodeID(2))
        driver.close()
        driver.detachNativeAdapter()
        driver.close()
        #expect(driver.isClosed)
        #expect(!driver.isNativeDeliveryCapable)
        #expect(!driver.hasActionCallback)
        #expect(!driver.isAttachedToNativeAdapter)
      }
      #expect(driver.deliverUpdate(update))
      #expect(driver.nativeDeliveryCount == 1)
      #expect(driver.isClosed)
      #expect(!driver.attachNativeAdapter(windowHandle: 0x1900))
      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      #expect(log.split(separator: "\n").count(where: { $0 == "ADAPTER_FREE_DONE" }) == 1)
      #expect(log.contains("ACTION_LEAK_CHECK allocated=7 freed=7"))
      #expect(!log.contains("CONCURRENT_RACE"))
    }
  #endif
}
