import SerenaCore
import Testing

@testable import SerenaDesktop

@Suite("Desktop render deadlines", .timeLimit(.minutes(1)))
struct DesktopRenderChannelTests {
  @Test("Drained pulses cannot mask work, and cancelling a timer preserves the stream")
  func coalescedWork() async throws {
    let channel = DesktopRenderSignalChannel()
    let clock = VirtualClock()
    let deadline = clock.now.advanced(by: .seconds(1))
    var outer = channel.signals.makeAsyncIterator()
    channel.requestPresent()
    _ = await outer.next()
    _ = channel.drainPending()

    // A burst directly drains the payload while its pulse remains buffered.
    channel.requestPresent()
    _ = channel.drainPending()
    async let wake = channel.waitForWork(until: deadline, clock: clock)
    await clock.waitForWaiters(count: 1)
    channel.signalLiveValueChanged()
    channel.requestResizeAndPresent(width: 80, height: 60, clearReconfigureRetry: true)
    channel.requestResizeAndPresent(width: 160, height: 90, clearReconfigureRetry: false)
    channel.setPresentsWithTransaction(true)
    let interrupted = await wake
    #expect(interrupted)
    #expect(clock.waiterCount == 0)
    let trigger = try #require(channel.drainPending())
    #expect(trigger.liveValueChanged)
    #expect(trigger.presentRequested)
    #expect(trigger.pendingResize?.width == 160)
    #expect(trigger.pendingResize?.height == 90)
    #expect(trigger.clearReconfigureRetry)
    #expect(trigger.pendingPresentsWithTransaction == true)

    async let next = channel.waitForWork(until: deadline, clock: clock)
    await clock.waitForWaiters(count: 1)
    clock.advance(to: deadline)
    let expired = await next
    #expect(expired)
    #expect(!channel.hasPendingWork)
    #expect(clock.waiterCount == 0)

    channel.requestPresent()
    #expect(await outer.next() != nil)
    #expect(channel.drainPending()?.presentRequested == true)
  }

  @Test("Pending work survives consumption of its wake pulse")
  func pendingWork() async {
    let channel = DesktopRenderSignalChannel()
    let clock = VirtualClock()
    channel.requestPresent()
    var iterator = channel.signals.makeAsyncIterator()
    _ = await iterator.next()
    #expect(await channel.waitForWork(until: clock.now.advanced(by: .seconds(1)), clock: clock))
    #expect(channel.drainPending()?.presentRequested == true)
    #expect(clock.waiterCount == 0)
  }

  @Test("Finish and worker cancellation both release the sleeper", arguments: [false, true])
  func shutdown(cancel: Bool) async {
    let channel = DesktopRenderSignalChannel()
    let clock = VirtualClock()
    await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        await channel.waitForWork(until: clock.now.advanced(by: .seconds(1)), clock: clock)
      }
      await clock.waitForWaiters(count: 1)
      if cancel {
        group.cancelAll()
      } else {
        channel.finish()
      }
      #expect(await group.next() == false)
    }
    #expect(clock.waiterCount == 0)
    #expect(!channel.hasPendingWork)
  }

  @Test(
    "Clock failure preserves a simultaneous request and later signals", arguments: [false, true])
  func failedClock(request: Bool) async {
    struct FailingClock: Clock {
      let onFailure: @Sendable () -> Void
      let now = VirtualClock.Instant(offset: .zero)
      let minimumResolution = Duration.nanoseconds(1)
      func sleep(until deadline: VirtualClock.Instant, tolerance: Duration?) async throws {
        onFailure()
        throw CancellationError()
      }
    }

    let channel = DesktopRenderSignalChannel()
    let clock = FailingClock {
      if request { channel.requestPresent() }
    }
    let deadline = clock.now.advanced(by: .seconds(1))
    let ready = await channel.waitForWork(until: deadline, clock: clock)
    #expect(ready == request)
    #expect((channel.drainPending()?.presentRequested == true) == request)
    channel.requestPresent()
    var iterator = channel.signals.makeAsyncIterator()
    #expect(await iterator.next() != nil)
    #expect(channel.drainPending()?.presentRequested == true)
  }
}
