import SerenaCore
import SerenaHost
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop

@Suite("Desktop render deadline timing")
struct DesktopRenderWaitSpikeTests {
  private final class WaitClock: Clock {
    let sleeps = Atomic<Int>(0)
    var now: ContinuousClock.Instant { .now }
    var minimumResolution: Duration { ContinuousClock().minimumResolution }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
      sleeps.wrappingAdd(1, ordering: .relaxed)
      try await ContinuousClock().sleep(until: deadline, tolerance: tolerance)
    }
  }

  private struct Sample {
    let waits: Int
    let delay: Duration
  }

  @Test(
    "Measure expiry and request latency at the render worker",
    .enabled(if: SerenaConfiguration.environmentVariable("SERENA_RENDER_WAIT_SPIKE") == "1"))
  @RenderActor
  func renderWait() async throws {
    var expiries: [Sample] = []
    var interruptions: [Sample] = []
    for _ in 0..<16 { expiries.append(try await Self.trial(interruptAfter: nil)) }
    for index in 0..<64 {
      // Visit each offset in 12...75 ms once to exercise different refresh phases.
      let offset = 12 + (index * 23) % 64
      interruptions.append(try await Self.trial(interruptAfter: .milliseconds(offset)))
    }
    Self.report("Deadline overshoot", expiries)
    Self.report("Request to present entry", interruptions)
  }

  @RenderActor
  private static func trial(interruptAfter delay: Duration?) async throws -> Sample {
    let state = try await DesktopScrollTests().makeHoldingState()
    do {
      let sample = try await measure(state, interruptAfter: delay)
      await state.clearWakeAndDetachSurface()
      return sample
    } catch {
      await state.clearWakeAndDetachSurface()
      throw error
    }
  }

  @RenderActor
  private static func measure(
    _ state: DesktopWindowAppState, interruptAfter delay: Duration?
  ) async throws -> Sample {
    try #require(state.renderPipeline.frameDemand == .deadline(0.87))
    let clock = WaitClock()
    // Simulate the full 750 ms hold from the native gesture end at 0.12 s.
    let holdStart = 0.12
    let start = clock.now
    let context = await DesktopScrollTests().makeContext(state, coast: 0.15) {
      holdStart + start.duration(to: clock.now) / .seconds(1)
    }
    context.displayLinkPacer.setDemand(.interactive, now: holdStart)
    defer { context.displayLinkPacer.invalidate() }
    var entry: ContinuousClock.Instant?
    let workers = DesktopWindowWorkers(context: context) {
      entry = .now
      return DesktopPresentRecordOutcome(
        hitMaxFrames: true, shouldRetryReconfigure: false, retryCount: 0)
    }
    let origin = try await withThrowingTaskGroup(of: ContinuousClock.Instant.self) { group in
      if let delay {
        group.addTask {
          try await Task.sleep(until: start + delay, tolerance: .zero, clock: .continuous)
          let request = clock.now
          context.renderChannel.requestPresent()
          return request
        }
      }
      try await workers.drainRenderPresentationBurst(initialTrigger: nil, deadlineClock: clock)
      return try await group.next() ?? start + .milliseconds(750)
    }
    let presented = try #require(entry)
    try #require(presented >= origin)
    return Sample(waits: clock.sleeps.load(ordering: .relaxed), delay: presented - origin)
  }

  private static func report(_ label: String, _ samples: [Sample]) {
    let delays = samples.map(\.delay).sorted()
    let waits = samples.reduce(0) { $0 + $1.waits }
    let mid = delays.count / 2
    let median = (delays[mid - 1] + delays[mid]) / 2
    let p95 = delays[(delays.count * 95 - 1) / 100]
    let times = [median, p95, delays[delays.count - 1]].map { ($0 / .microseconds(1)).rounded() }
    print("\(label) n=\(samples.count) waits=\(waits) p50/p95/max µs=\(times)")
  }
}
