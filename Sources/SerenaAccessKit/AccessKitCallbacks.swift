internal import SerenaA11y
internal import Synchronization

/// C userdata is a generation, never an address of Swift storage. Native accessibility
/// providers can outlive the window. A late request still belongs to the library that
/// allocated it, but must not reach any window (even one reusing the same native handle).
@safe
internal enum AccessKitCallbacks {
  private struct Registry: Sendable {
    var generation: UInt = 0
    var live: [UInt: AccessKitActionTrampolineBox] = [:]
    // Pin one image per distinct allocator, not one context per window. Platform classes,
    // providers and background threads can retain code from that image after adapter_free.
    var images: [AccessKitNativeOpCoordinator.Library] = []
  }

  private static let registry = Mutex(Registry())
  private static let indexBits = 12
  private static let indexMask = (1 << indexBits) - 1

  static func register(
    _ box: AccessKitActionTrampolineBox, library: AccessKitNativeOpCoordinator.Library
  ) -> UInt? {
    registry.withLock { state in
      guard state.generation < UInt.max >> indexBits else { return nil }
      let key = library.procs.actionRequestFreeAddress
      let index =
        state.images.firstIndex { $0.procs.actionRequestFreeAddress == key } ?? state.images.count
      guard index <= indexMask else { return nil }
      if index == state.images.count { state.images.append(library) }
      state.generation += 1
      let token = (state.generation << indexBits) | UInt(index)
      state.live[token] = box
      return token
    }
  }

  static func unregister(_ token: UInt) {
    let box = registry.withLock { $0.live.removeValue(forKey: token) }
    withExtendedLifetime(box) {}
  }

  static func context(_ token: UInt) -> AccessKitActionTrampolineBox? {
    registry.withLock { $0.live[token] }
  }

  @unsafe
  static func freeLateRequest(_ request: UnsafeMutableRawPointer, token: UInt) {
    let image = registry.withLock { $0.images[Int(token & UInt(indexMask))] }
    unsafe image.procs.actionRequestFree(request)
  }
}

/// Activation may run on a Unix worker while the window owner publishes a commit. Keep a
/// single immutable snapshot available, encoding a full tree only when activation needs it.
internal final class AccessKitActionTrampolineBox: Sendable {
  private enum Snapshot: Sendable {
    case initial(AccessKitEncodedUpdate)
    case committed(SemanticTree, UInt64)

    var fullUpdate: AccessKitEncodedUpdate {
      switch self {
      case .initial(let update): update
      case .committed(let tree, let sequence):
        .encode(.init(from: nil, to: tree), sequenceNumber: sequence)
      }
    }
  }

  private struct State: Sendable {
    weak var driver: AccessKitLiveDriver?
    var latest: Snapshot?
    var active = false
  }

  private let state: Mutex<State>
  let procs: AccessKitNativeProcs

  init(
    driver: AccessKitLiveDriver, initialUpdate: AccessKitEncodedUpdate?, procs: AccessKitNativeProcs
  ) {
    state = Mutex(State(driver: driver, latest: initialUpdate.map(Snapshot.initial)))
    self.procs = procs
  }

  private var driver: AccessKitLiveDriver? { state.withLock { $0.driver } }

  var actionTarget: AccessKitLiveDriver? {
    state.withLock { $0.active ? $0.driver : nil }
  }

  func publish(_ update: AccessKitEncodedUpdate, tree: SemanticTree?) {
    state.withLock { current in
      if let tree {
        current.latest = .committed(tree, update.sequenceNumber)
      } else if update.isInitialTree {
        current.latest = .initial(update)
      }
    }
  }

  func deactivate() { state.withLock { $0.active = false } }

  @unsafe
  func activate() -> UnsafeMutableRawPointer? {
    guard let snapshot = state.withLock({ $0.latest }), let driver else { return nil }
    let update = snapshot.fullUpdate
    guard
      let built = unsafe AccessKitNativeDelivery.buildNativeTreeUpdate(
        from: update, procs: procs
      )
    else { return nil }
    state.withLock { $0.active = true }
    driver.nativeOpLock.withLock { $0.nativeDeliveryCount &+= 1 }
    return unsafe built
  }

  /// The update factory cannot return null. If the adapter was activated without an
  /// initial tree, or lost a baseline, its first factory call must also be a full update.
  func updateForFactory(_ delta: AccessKitEncodedUpdate) -> AccessKitEncodedUpdate {
    let snapshot: Snapshot? = state.withLock { current in
      defer { current.active = true }
      return current.active || delta.isInitialTree ? nil : current.latest
    }
    return snapshot?.fullUpdate ?? delta
  }
}
