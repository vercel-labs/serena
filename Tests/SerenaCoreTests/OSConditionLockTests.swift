import SerenaCore
import Testing

@Suite("OSConditionLock protected state")
struct OSConditionLockTests {
  private struct Ticket: ~Copyable {
    var number: Int
  }

  private struct State: ~Copyable {
    var ticket: Ticket? = nil
    var revision = 1
    var observedRevision = 0
  }

  @Test("An occupied slot returns the incoming ticket and preserves its own")
  func returnOwnership() {
    let condition = OSConditionLock(State(ticket: Ticket(number: 7)))
    let rejected = condition.withState(transferring: Ticket(number: 11)) {
      (state: inout sending State, incoming: consuming sending Ticket) -> sending Ticket? in
      guard state.ticket == nil else { return incoming }
      state.ticket = consume incoming
      return nil
    }
    let original = condition.withState { $0.ticket.take() }
    guard let rejected, let original else {
      Issue.record("Missing ticket")
      return
    }
    #expect(rejected.number == 11)
    #expect(original.number == 7)
    #expect(condition.withState { $0.ticket == nil })
  }

  #if !os(WASI)
    @Test("A waiter rechecks protected state after a wake without a ticket")
    func recheckAfterWake() throws {
      let condition = OSConditionLock(State())
      let worker = try #require(
        NativeWorker(name: "condition-test") {
          let ticket = condition.withState(
            waitingWhile: { state in
              state.observedRevision = state.revision
              condition.broadcast()
              return state.ticket == nil
            },
            { $0.ticket.take() }
          )
          guard var ticket else {
            Issue.record("Wait ended before publication")
            return
          }
          ticket.number += 1
          condition.withState(transferring: ticket) {
            (state: inout sending State, ticket: consuming sending Ticket) in
            state.ticket = consume ticket
          }
        }
      )
      condition.withState(
        waitingWhile: { $0.observedRevision < 1 },
        { state in
          state.revision = 2
          condition.signal()
        }
      )
      condition.withState(waitingWhile: { $0.observedRevision < 2 }, { _ in })
      condition.withState(transferring: Ticket(number: 41)) {
        (state: inout sending State, ticket: consuming sending Ticket) in
        state.ticket = consume ticket
        condition.signal()
      }
      worker.join()
      guard let completed = condition.withState({ $0.ticket.take() }) else {
        Issue.record("Worker lost the ticket")
        return
      }
      #expect(completed.number == 42)
    }
  #endif
}
