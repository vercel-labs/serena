private import SerenaCore
private import Synchronization

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

private enum WebViewDownloadMachine: StateMachine {
  struct Destination: Sendable {
    let partial: URL
    let final: URL
  }
  enum State: Sendable {
    case pending
    case downloading(Destination, Int64, Int64?)
    case terminal
  }
  enum Event: Sendable {
    case start(Destination)
    case progress(Int64, Int64)
    case decline
    case finish
    case cancel
    case fail
  }
  enum Effect: Sendable {
    case write(URL)
    case publish(Destination)
    case failed(URL?)
    case declined
    case update(Int64, Int64?)
    case cancel(URL?)
  }

  static func step(
    state: inout State, sequence _: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.pending, .start(let target)):
      state = .downloading(target, 0, nil)
      return .one(.write(target.partial))
    case (.downloading(let target, let count, let size), .progress(let received, let total)):
      let size = total > 0 ? total : size
      let bytes = max(count, received)
      state = .downloading(target, bytes, size)
      return .one(.update(bytes, size))
    case (.downloading(let target, _, _), .finish):
      state = .terminal
      return .one(.publish(target))
    case (.pending, .cancel):
      state = .terminal
      return .one(.cancel(nil))
    case (.downloading(let target, _, _), .cancel):
      state = .terminal
      return .one(.cancel(target.partial))
    case (.downloading(let target, _, _), .fail):
      state = .terminal
      return .one(.failed(target.partial))
    case (.pending, .fail):
      state = .terminal
      return .one(.failed(nil))
    case (.pending, .decline):
      state = .terminal
      return .one(.declined)
    default: return .none
    }
  }
}

/// A pending or running download. Canceling never removes the user's final destination.
public final class WebViewDownload: Sendable {
  public enum Status: Sendable, Hashable {
    case downloading(received: Int64, total: Int64?)
    case finished(URL)
    case failed
    case cancelled
  }

  public let response: WebViewNavigationResponse
  /// One consumer can follow the latest byte counts through the terminal status.
  /// A finished destination has been published successfully. Cancel explicitly
  /// to stop the transfer when the consumer goes away.
  public let updates: AsyncStream<Status>
  private let events: AsyncStream<Status>.Continuation
  private let machine = Mutex(StateMachineRunner<WebViewDownloadMachine>(initialState: .pending))
  package typealias Stop = @Sendable (@escaping @Sendable () -> Void) -> Void
  private let stop: Stop

  package init(response: WebViewNavigationResponse, stop: @escaping Stop) {
    (updates, events) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    self.response = response
    self.stop = stop
  }

  public func cancel() {
    if case .one(.cancel(let path)) = machine.withLock({ $0.send(.cancel) }) {
      // WebKit can create the destination after cancellation is requested. Remove the partial
      // only once the native writer confirms that it has stopped.
      stop { [events] in
        if let path { try? FileManager.default.removeItem(at: path) }
        events.yield(.cancelled)
        events.finish()
      }
    }
  }

  package func start(at url: URL) -> URL? {
    guard url.isFileURL, !FileManager.default.fileExists(atPath: url.path) else {
      fail()
      return nil
    }
    let partial = url.deletingLastPathComponent().appendingPathComponent(
      ".serena-\(UUID().uuidString).part"
    )
    let event = WebViewDownloadMachine.Event.start(.init(partial: partial, final: url))
    guard case .one(.write(let path)) = machine.withLock({ $0.send(event) }) else { return nil }
    events.yield(.downloading(received: 0, total: nil))
    return path
  }

  package func progress(received: Int64, total: Int64) {
    machine.withLock { state in
      if case .one(.update(let bytes, let size)) = state.send(.progress(received, total)) {
        events.yield(.downloading(received: bytes, total: size))
      }
    }
  }

  package func decline() {
    if case .one(.declined) = machine.withLock({ $0.send(.decline) }) {
      events.yield(.cancelled)
      events.finish()
    }
  }

  package func finish() {
    if case .one(.publish(let target)) = machine.withLock({ $0.send(.finish) }) {
      do {
        try FileManager.default.moveItem(at: target.partial, to: target.final)
        events.yield(.finished(target.final))
      } catch {
        try? FileManager.default.removeItem(at: target.partial)
        events.yield(.failed)
      }
      events.finish()
    }
  }

  package func fail() {
    if case .one(.failed(let path)) = machine.withLock({ $0.send(.fail) }) {
      if let path { try? FileManager.default.removeItem(at: path) }
      events.yield(.failed)
      events.finish()
    }
  }
}
