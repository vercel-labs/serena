internal import CAccessKit
package import SerenaA11y
private import SerenaCore
package import SerenaLayout

/// The adapter moves from the idle phase to one operation owner for the duration of FFI.
/// Callbacks can see its generation during delivery. Reentrant detach or close leaves
/// teardown to the same owner.
@safe
internal final class AccessKitNativeOpCoordinator: Sendable {
  struct Library: Sendable {
    let box: AccessKitLibraryBox
    let procs: AccessKitNativeProcs
  }

  fileprivate struct Operation: ~Copyable {
    let library: Library
    var adapter: AccessKitNativeAdapter?

    mutating func freeAdapter() {
      if let adapter = adapter.take() {
        AccessKitNativeDelivery.freeAdapter(adapter, libraryBox: library.box, procs: library.procs)
      }
    }

    borrowing func deliver(
      _ body: @Sendable (Library, borrowing AccessKitNativeAdapter) -> Bool
    ) -> Bool {
      switch adapter {
      case .some(let adapter): body(library, adapter)
      case .none: preconditionFailure("Missing adapter during delivery")
      }
    }
  }

  enum Phase: Sendable {
    case idle
    case attaching(UInt64)
    case delivering(UInt64, token: UInt)
    case detaching(UInt64)
    case closing(UInt64)
    case closed

    var owner: UInt64? {
      switch self {
      case .idle, .closed: nil
      case .attaching(let id), .delivering(let id, _), .detaching(let id), .closing(let id): id
      }
    }

    var isClosed: Bool {
      switch self {
      case .closing, .closed: true
      default: false
      }
    }
  }

  struct Slot: ~Copyable {
    fileprivate(set) var phase: Phase = .idle
    fileprivate var adapter: AccessKitNativeAdapter? = nil
    fileprivate(set) var library: Library?
    var actionCallback: AccessKitActionCallback?
    var nativeDeliveryCount: UInt64 = 0

    var libraryBox: AccessKitLibraryBox? { library?.box }
    var nativeProcs: AccessKitNativeProcs? { library?.procs }

    var activeToken: UInt? {
      switch phase {
      case .idle:
        switch adapter {
        case .some(let adapter): adapter.token
        case .none: nil
        }
      case .delivering(_, let token): token
      default: nil
      }
    }
  }

  private let condition: OSConditionLock<Slot>

  init(loaded: AccessKitLibraryLoader.LoadedLibrary, onAction: AccessKitActionCallback?) {
    var slot = Slot(actionCallback: onAction)
    if let box = loaded.libraryBox, let procs = loaded.nativeProcs {
      slot.library = Library(box: box, procs: procs)
    }
    self.condition = OSConditionLock(slot)
  }

  func withLock<R: ~Copyable>(
    _ body: (inout sending Slot) -> sending R
  ) -> sending R {
    condition.withState(body)
  }

  fileprivate enum Request { case attach, deliver, detach }

  /// Reentrant calls see the active phase. Only an idle caller can take ownership.
  fileprivate func begin(_ request: Request) -> sending Operation? {
    let thread = NativeWorker.currentThreadID
    return condition.withState(
      waitingWhile: { slot in
        guard let owner = slot.phase.owner else { return false }
        return owner != thread && !slot.phase.isClosed
      },
      { slot in
        guard let library = slot.library, !slot.phase.isClosed else { return nil }
        guard case .idle = slot.phase else {
          if request == .detach { slot.phase = .detaching(thread) }
          return nil
        }
        switch request {
        case .attach:
          slot.phase = .attaching(thread)
        case .deliver:
          guard let token = slot.activeToken else { return nil }
          slot.phase = .delivering(thread, token: token)
        case .detach:
          guard slot.activeToken != nil else { return nil }
          slot.phase = .detaching(thread)
        }
        return Operation(library: library, adapter: slot.adapter.take())
      })
  }

  /// Close fences new operations and callbacks together, even when another thread owns the FFI.
  /// Only that owner may finish the teardown. A reentrant close must never wait for itself.
  func close() {
    let thread = NativeWorker.currentThreadID
    var callback: AccessKitActionCallback?
    let work = withLock { slot -> Operation? in
      guard !slot.phase.isClosed else { return nil }
      swap(&callback, &slot.actionCallback)
      if let owner = slot.phase.owner {
        slot.phase = .closing(owner)
        return nil
      }
      guard let library = slot.library else {
        slot.phase = .closed
        return nil
      }
      slot.phase = .closing(thread)
      return Operation(library: library, adapter: slot.adapter.take())
    }
    // A callback capture's deinitializer can reenter the driver.
    withExtendedLifetime(callback) {}
    if let work {
      finish(work)
      return
    }
    condition.withState(
      waitingWhile: { slot in
        switch slot.phase {
        case .closing(let owner): owner != thread
        default: false
        }
      },
      { _ in }
    )
  }

  /// Atomically publish the candidate or keep ownership through a deferred free. No other
  /// thread can observe the adapter once teardown starts, even if `freeAdapter` calls back.
  @discardableResult
  fileprivate func finish(_ work: consuming sending Operation, delivered: Bool = false) -> Bool {
    let attached = work.adapter != nil
    let pending = condition.withState(transferring: work) {
      (slot: inout sending Slot, work: consuming sending Operation) -> sending Operation? in
      if delivered { slot.nativeDeliveryCount &+= 1 }
      switch slot.phase {
      case .attaching, .delivering:
        slot.adapter = work.adapter
        slot.phase = .idle
        condition.broadcast()
        return nil
      case .detaching, .closing:
        return work
      case .idle, .closed:
        preconditionFailure("No native operation in progress")
      }
    }
    guard var pending else { return attached }
    pending.freeAdapter()
    withExtendedLifetime(pending.library) {
      withLock { slot in
        if slot.phase.isClosed {
          slot.library = nil
          slot.phase = .closed
        } else {
          slot.phase = .idle
        }
        condition.broadcast()
      }
    }
    return false
  }
}

extension AccessKitLiveDriver {
  /// Attaches a live platform OS accessibility adapter and routes its actions to the driver.
  @discardableResult
  package func attachNativeAdapter(
    windowHandle: UInt = 0,
    initialUpdate: AccessKitEncodedUpdate? = nil
  ) -> Bool {
    guard var work = nativeOpLock.begin(.attach) else { return false }
    work.freeAdapter()
    if case .attaching = nativeOpLock.withLock({ $0.phase }) {
      work.adapter = AccessKitNativeDelivery.createAdapter(
        driver: self,
        windowHandle: windowHandle,
        initialUpdate: initialUpdate,
        libraryBox: work.library.box,
        procs: work.library.procs
      )
    }
    return nativeOpLock.finish(work)
  }

  /// Detaches any attached native OS accessibility adapter without unloading the library.
  package func detachNativeAdapter() {
    if let work = nativeOpLock.begin(.detach) { nativeOpLock.finish(work) }
  }

  /// Counts a delivery only when the native OS adapter executes the tree update factory.
  @discardableResult
  package func deliverUpdate(
    _ update: AccessKitEncodedUpdate, tree: SemanticTree? = nil
  ) -> Bool {
    withAttachedAdapter { library, adapter in
      adapter.callbacks.publish(update, tree: tree)
      return AccessKitNativeDelivery.pushUpdate(
        update, libraryBox: library.box, procs: library.procs, adapter: adapter
      )
    }
  }

  /// The macOS adapter returns owned events. Unix uses a void function; Windows handles
  /// window focus inside its window procedure, not through the subclassing API.
  package func updateWindowState(focused: Bool?, bounds: LayoutRect?) {
    _ = withAttachedAdapter { library, adapter in
      #if os(Linux)
        if let bounds, let setBounds = unsafe library.procs.setBounds {
          let rect = serena_accesskit_rect(
            x0: Double(bounds.x), y0: Double(bounds.y),
            x1: Double(bounds.x) + Double(bounds.width),
            y1: Double(bounds.y) + Double(bounds.height)
          )
          unsafe setBounds(adapter.pointer, rect, rect)
        }
        if let focused { unsafe library.procs.focus?(adapter.pointer, focused) }
      #elseif os(macOS)
        if let focused, let focus = unsafe library.procs.focus,
          let events = unsafe focus(adapter.pointer, focused)
        {
          unsafe library.procs.platformQueuedEventsRaise?(events)
        }
      #endif
      return false
    }
  }

  private func withAttachedAdapter(
    _ deliver:
      @Sendable (AccessKitNativeOpCoordinator.Library, borrowing AccessKitNativeAdapter) -> Bool
  ) -> Bool {
    guard let work = nativeOpLock.begin(.deliver) else { return false }
    let delivered = work.deliver(deliver)
    nativeOpLock.finish(work, delivered: delivered)
    return delivered
  }
}
