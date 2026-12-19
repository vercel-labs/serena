import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaTesting
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class StepperState {
  var count = 2
  var mounted = true
  var disabled = false
}

private struct ConditionalStepper: View {
  @Bindable var model: StepperState

  var body: some View {
    VStack {
      if model.mounted {
        Stepper("Copies", value: $model.count, in: 0...10)
          .frame(width: 180).id("stepper").disabled(model.disabled)
      }
    }
  }
}

@AppActor
@Suite("Stepper hold ownership")
struct StepperOwnershipTests {
  private func send(
    _ phase: PointerPhase, to session: HeadlessSession<some View>
  ) async throws {
    let tree = session.host.semanticTree
    let arrow = try #require(tree.nodes.values.first { $0.label == "Increment" })
    let time = session.clock.now.seconds
    let event = PointerEvent(
      position: arrow.bounds.origin + arrow.bounds.size / 2, button: .primary,
      phase: phase, timestamp: time
    )
    try await session.host.dispatch(.pointer(event), at: time)
  }

  @Test("A parent long press takes ownership before the first repeated step")
  func parentGesture() async throws {
    let model = StepperState()
    var holds = 0
    let session = try await HeadlessSession(width: 220, height: 60) {
      ConditionalStepper(model: model)
        .frame(width: 220, height: 60)
        .background(Color.white)
        .highPriorityGesture(
          LongPressGesture(minimumDuration: 0.3).onEnded { _ in holds += 1 }
        )
    }
    try await send(.down, to: session)
    #expect(model.count == 3)
    try await session.advance(by: .milliseconds(350), fps: 20)
    session.host.advanceGestures(at: session.clock.now.seconds)
    #expect(holds == 1)
    try await session.advance(by: .milliseconds(400), fps: 20)
    try await send(.up, to: session)
    #expect(model.count == 3 && holds == 1)
  }

  @Test("Removing or disabling a held stepper ends the original gesture", arguments: [true, false])
  func invalidation(removal: Bool) async throws {
    let model = StepperState()
    let session = try await HeadlessSession(width: 220, height: 60) {
      ConditionalStepper(model: model)
    }
    try await send(.down, to: session)
    #expect(model.count == 3)
    model.mounted = !removal
    model.disabled = !removal
    try await session.advance(by: .milliseconds(100), fps: 20)
    model.mounted = true
    model.disabled = false
    try await session.advance(by: .milliseconds(650), fps: 20)
    #expect(model.count == 3)
    try await send(.up, to: session)
    #expect(model.count == 3)
    try await send(.down, to: session)
    try await send(.up, to: session)
    #expect(model.count == 4)
  }
}
