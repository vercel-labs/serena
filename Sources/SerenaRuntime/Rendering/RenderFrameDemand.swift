/// The desktop worker paces submitted frames and waits for input or a session deadline
/// while a gesture timeout or indicator hold is the only pending work.
package enum RenderFrameDemand: Equatable, Sendable {
  case idle
  case nativeInput
  case deadline(Double)
  case animation

  package var requiresTick: Bool {
    switch self {
    case .idle, .nativeInput: false
    case .deadline, .animation: true
    }
  }

  internal mutating func wake(by deadline: Double) {
    if case .deadline(let earlier) = self, earlier <= deadline { return }
    self = .deadline(deadline)
  }
}
