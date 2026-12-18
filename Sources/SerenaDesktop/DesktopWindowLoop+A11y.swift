internal import SerenaA11y
internal import SerenaAccessKit
internal import SerenaCore
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaUI
private import Synchronization

#if os(macOS)
  private import Darwin
  private import SerenaMacShell
#endif

// MARK: - Per-Window Accessibility Bridge

internal struct DesktopChannelWakeHandle: WindowWakeHandle, Sendable {
  let onWake: @Sendable () -> Void
  func wake() { onWake() }
}

internal final class DesktopA11yActionQueue: Sendable {
  private struct State: Sendable {
    var pending: [AccessKitIncomingAction] = []
    var wakeHandle: (any WindowWakeHandle)?
    var isClosed = false
  }

  internal static let maxPendingActions = 4_096
  private let state: Mutex<State>

  internal init(wakeHandle: any WindowWakeHandle) {
    self.state = Mutex(State(wakeHandle: wakeHandle))
  }

  internal var hasPending: Bool {
    state.withLock { !$0.isClosed && !$0.pending.isEmpty }
  }

  internal func enqueue(_ action: AccessKitIncomingAction) {
    let wakeHandle: (any WindowWakeHandle)? = state.withLock { current in
      guard !current.isClosed, current.pending.count < Self.maxPendingActions else { return nil }
      let wasEmpty = current.pending.isEmpty
      current.pending.append(action)
      return wasEmpty ? current.wakeHandle : nil
    }
    wakeHandle?.wake()
  }

  internal func drain() -> [AccessKitIncomingAction] {
    state.withLock { current in
      guard !current.isClosed, !current.pending.isEmpty else { return [] }
      var drained: [AccessKitIncomingAction] = []
      swap(&drained, &current.pending)
      return drained
    }
  }

  internal func close() {
    state.withLock { current in
      current.isClosed = true
      current.pending.removeAll(keepingCapacity: false)
      current.wakeHandle = nil
    }
  }
}

/// Thread-safe per-window bridge pairing `AccessKitAdapter` incremental diffs with
/// `AccessKitLiveDriver` action delivery and ordered teardown before `window.close()`.
internal final class DesktopAccessibilityBridge: Sendable {
  private struct State: Sendable {
    var adapter: AccessKitAdapter
    var announcementID: SemanticNodeID?
    var isTornDown: Bool = false
    var focused: Bool?
    var frame: LayoutRect?
    var window: WindowState?
    var queue: DesktopA11yActionQueue
  }

  private let driver: AccessKitLiveDriver
  private let ownsDriver: Bool
  private let wakeHandle: any WindowWakeHandle
  private let state: Mutex<State>

  internal init(
    driver: AccessKitLiveDriver,
    ownsDriver: Bool,
    wakeHandle: any WindowWakeHandle
  ) {
    let queue = DesktopA11yActionQueue(wakeHandle: wakeHandle)
    self.driver = driver
    self.ownsDriver = ownsDriver
    self.wakeHandle = wakeHandle
    let adapter = AccessKitAdapter(
      liveDriver: driver,
      onAction: { incoming in
        queue.enqueue(incoming)
      }
    )
    self.state = Mutex(State(adapter: adapter, queue: queue))
  }

  /// Read the snapshot and sequence atomically; the app's tree can be ahead of the OS pump.
  var submittedSnapshot: (sequence: UInt64, tree: SemanticTree)? {
    state.withLock { current in
      guard !current.isTornDown, let tree = current.adapter.previousTree,
        let update = current.adapter.lastUpdate
      else { return nil }
      return (update.sequenceNumber, tree)
    }
  }

  internal var hasPendingActions: Bool {
    state.withLock { !$0.isTornDown && $0.queue.hasPending }
  }

  internal func drainPendingActions() -> [AccessKitIncomingAction] {
    state.withLock { $0.isTornDown ? [] : $0.queue.drain() }
  }

  /// Installs on the window owner, after the initial app commit and before raising an HWND.
  func install(on host: any LiveWindowHost, tree: SemanticTree?) -> Bool {
    let window = host.windowState
    let handle = Self.adapterHandle(for: host)
    let encoded = state.withLock { current in
      guard !current.isTornDown, current.window == nil else { return false }
      current.window = window
      if Self.isUnixWindow(host), !window.isVisible {
        current.queue.close()
        current.adapter.onAction = nil
      }
      let initial = Self.windowTree(tree, window: window)
      return current.adapter.submit(initial, attachingWindow: handle) != nil
    }
    updateWindow(host, window: window)
    return encoded
  }

  private static func adapterHandle(for host: any LiveWindowHost) -> UInt? {
    #if os(macOS)
      guard host.videoDriverName == "cocoa", pthread_main_np() != 0 else { return nil }
      return host.nativeWindowHandle?.bitPattern
    #elseif os(Windows)
      guard host.videoDriverName == "windows", !host.windowState.isVisible else { return nil }
      if let handle = host.nativeWindowHandle { return handle.bitPattern }
      // Software windows also need a real HWND; a GPU surface is not required.
      guard case .win32(_, let hwnd) = try? host.extractNativeSurface() else { return nil }
      return hwnd.bitPattern
    #elseif os(Linux)
      // AT-SPI creates one adapter per window without a window pointer.
      return isUnixWindow(host) && host.windowState.isVisible ? 0 : nil
    #else
      return nil
    #endif
  }

  private static func isUnixWindow(_ host: any LiveWindowHost) -> Bool {
    host.videoDriverName == "x11" || host.videoDriverName == "wayland"
  }

  /// AT-SPI has no native window handle to signal visibility. Retire its provider and
  /// mailbox together, and reattach from the latest semantic state on reveal.
  private func setUnixVisibility(_ visible: Bool, current: inout State) {
    current.focused = nil
    current.frame = nil
    if visible {
      let queue = DesktopA11yActionQueue(wakeHandle: wakeHandle)
      current.queue = queue
      current.adapter.onAction = { queue.enqueue($0) }
      #if os(Linux)
        current.adapter.attachCurrentTree(windowHandle: 0)
      #endif
    } else {
      current.queue.close()
      current.adapter.onAction = nil
      driver.detachNativeAdapter()
    }
  }

  func updateWindow(_ host: any LiveWindowHost, window: WindowState) {
    let frame = host.videoDriverName == "x11" ? host.windowFrame() : nil
    let changes: (Bool?, LayoutRect?) = state.withLock { current in
      guard !current.isTornDown else { return (nil, nil) }
      if Self.isUnixWindow(host), current.window?.isVisible != window.isVisible {
        setUnixVisibility(window.isVisible, current: &current)
      }
      current.window = window
      let focus = current.focused == window.isFocused ? nil : window.isFocused
      let bounds = current.frame == frame ? nil : frame
      current.focused = window.isFocused
      current.frame = frame
      return (focus, bounds)
    }
    if changes.0 != nil || changes.1 != nil {
      driver.updateWindowState(focused: changes.0, bounds: changes.1)
    }
  }

  /// Preserve an interactive view root as a child of the platform window. Even a paused
  /// surface without a first layout has a valid activation snapshot.
  private static func windowTree(_ content: SemanticTree?, window: WindowState) -> SemanticTree {
    var tree = content ?? SemanticTree(rootID: 0)
    var id = SemanticNodeID(0)
    while tree.nodes[id] != nil { id = SemanticNodeID(id.rawValue &+ 1) }
    let children = tree.nodes[tree.rootID] == nil ? [] : [tree.rootID]
    tree.nodes[id] = SemanticNode(
      id: id, role: .window, label: window.title,
      bounds: LayoutRect(x: 0, y: 0, width: window.width, height: window.height),
      children: children
    )
    tree.rootID = id
    return tree
  }

  /// Insert a live node under the platform root without changing focus or app node identity.
  /// Clear its label before an identical repeat so screen readers receive a fresh delta.
  internal func announce(_ announcement: AccessibilityAnnouncement) {
    state.withLock { current in
      guard !current.isTornDown, var tree = current.adapter.previousTree else { return }
      var id = current.announcementID ?? SemanticNodeID(UInt64.max)
      if current.announcementID == nil {
        while tree.nodes[id] != nil { id = SemanticNodeID(id.rawValue &- 1) }
        current.announcementID = id
        tree.nodes[tree.rootID]?.children.append(id)
      }
      let priority: LiveRegionPoliteness = announcement.priority == .high ? .assertive : .polite
      tree.nodes[id] = SemanticNode(id: id, role: .text, label: "", liveRegion: priority)
      _ = current.adapter.submit(tree)
      tree.nodes[id]?.label = announcement.text
      _ = current.adapter.submit(tree)
    }
  }

  @discardableResult
  internal func submit(_ tree: SemanticTree) -> Bool {
    state.withLock { current in
      guard !current.isTornDown, let window = current.window else { return false }
      current.announcementID = nil
      return current.adapter.submit(Self.windowTree(tree, window: window)) != nil
    }
  }

  internal func teardown(recording stats: DesktopSessionStatsStore) {
    let shouldTeardown = state.withLock { current -> Bool in
      guard !current.isTornDown else { return false }
      current.isTornDown = true
      current.adapter.deactivate()
      return true
    }
    guard shouldTeardown else { return }
    state.withLock { current in
      current.queue.close()
      current.adapter.onAction = nil
    }
    driver.clearActionCallback()
    if ownsDriver {
      driver.close()
    } else {
      driver.detachNativeAdapter()
    }
    stats.addAccessibilityDeliveries(state.withLock { $0.adapter.stats })
  }
}

extension DesktopWindowContext {
  func refreshAccessibilityWindow() {
    a11yBridge?.updateWindow(host, window: host.windowState)
  }
}

// MARK: - Event Coalescing, Geometry, & Timing Utilities

extension DesktopWindowLoop {
  static func installWindowAccessibility(_ context: DesktopWindowContext) {
    guard context.host.windowState.isOpen, !context.shellControls.isCloseRequested else { return }
    if let bridge = context.a11yBridge,
      bridge.install(on: context.host, tree: context.shellControls.takeBootstrapTree())
    {
      context.statsStore.incrementA11yUpdatesSubmitted()
    }
    #if os(Windows)
      if context.options.visible, context.descriptor.initiallyVisible,
        !context.host.windowState.isVisible
      {
        context.host.setVisible(true)
      }
    #endif
  }

  internal static func validateOptions(_ options: DesktopLaunchOptions) throws {
    if let maxFrames = options.maxFrames, maxFrames < 0 {
      throw DesktopAppError.invalidConfiguration("maxFrames must be non-negative")
    }
    if let maxDuration = options.maxDurationSeconds, !maxDuration.isFinite || maxDuration <= 0.0 {
      throw DesktopAppError.invalidConfiguration("maxDurationSeconds must be positive and finite")
    }
  }

  internal static func selectWindowDescriptors(
    from catalog: SceneCatalog
  ) throws -> [WindowSceneDescriptor] {
    if catalog.hasSettings
      && catalog.windows.contains(where: { $0.id == "settings" && !$0.isSettings })
    {
      throw DesktopAppError.invalidConfiguration(
        "Settings and another window both use the settings scene ID")
    }
    if catalog.windows.contains(where: { !$0.isSettings }) {
      let autoOpen = catalog.windows.filter { $0.autoOpenOnLaunch && $0.makeRootForValue == nil }
      if !autoOpen.isEmpty {
        return autoOpen
      }
      if catalog.runsAsDaemon {
        return []
      }
      throw DesktopAppError.noScenesDeclared
    }
    if catalog.runsAsDaemon {
      return []
    }
    if let first = catalog.namedScenes.first {
      let resolvedName = first.name.isEmpty ? "Serena" : first.name
      let resolvedID = first.name.isEmpty ? "main" : first.name
      if catalog.hasSettings && resolvedID == "settings" {
        throw DesktopAppError.invalidConfiguration("Settings conflicts with the named launch scene")
      }
      let synthesized = WindowSceneDescriptor(
        id: resolvedID,
        title: resolvedName,
        width: first.width ?? 1280,
        height: first.height ?? 800,
        themeResolver: first.themeResolver,
        isGroup: false,
        presentMode: first.presentMode,
        explicitTheme: first.explicitTheme,
        colorScheme: first.colorScheme,
        themePreference: first.themePreference,
        provenance: first.provenance,
        makeRoot: first.makeRoot,
        applyEnvironment: first.applyEnvironment
      )
      return [synthesized]
    }
    throw DesktopAppError.noScenesDeclared
  }

  internal static func allocateUniqueWindowID(
    _ declared: String,
    used: inout Set<String>
  ) -> String {
    let base = declared.isEmpty ? "main" : declared
    if used.insert(base).inserted {
      return base
    }
    var suffix = 2
    while true {
      let candidate = "\(base)#\(suffix)"
      if used.insert(candidate).inserted {
        return candidate
      }
      suffix += 1
    }
  }

  internal static func drainPeerEvents(_ host: any LiveWindowHost) -> [HostEvent] {
    if let buffered = host as? any BufferedMultiWindowHost {
      return buffered.drainBufferedEvents()
    }
    return host.pollEvents()
  }

  internal static func hasBufferedEvents(in slots: [DesktopWindowSlot]) -> Bool {
    for slot in slots {
      if let buffered = slot.context.host as? any BufferedMultiWindowHost,
        buffered.hasBufferedEvents
      {
        return true
      }
    }
    return false
  }

  internal static func forwardPumpedEventsAndState(
    events: [HostEvent],
    slot: inout DesktopWindowSlot
  ) {
    let ctx = slot.context
    let ws = ctx.host.windowState
    ctx.appState.windowBridge.refresh(ctx.host)
    ctx.a11yBridge?.updateWindow(ctx.host, window: ws)
    let previousHz = ctx.displayLinkPacer.maximumRefreshHz
    ctx.displayLinkPacer.updateEnvironment(isFocused: ws.isFocused, now: ctx.elapsedSeconds())
    if previousHz != ctx.displayLinkPacer.maximumRefreshHz { ctx.appChannel.signalDirty() }
    let wasPaused = ctx.shellControls.updateWindowGeometry(ws)
    let isNowPaused = ws.isSurfacePaused
    if wasPaused != isNowPaused {
      if !isNowPaused { ctx.appChannel.signalWindowUnpaused() }
      ctx.renderChannel.requestPresent()
    }
    if !events.isEmpty {
      var latestLiveResize: Bool?
      for event in events {
        if case .liveResizeChange(let active) = event {
          latestLiveResize = active
        }
      }
      if let latestLiveResize {
        ctx.renderChannel.setPresentsWithTransaction(latestLiveResize)
      }
      ctx.appChannel.pushEvents(events, textInputResetID: slot.appliedTextInputResetID)
    }
    if ws.needsRedraw && !isNowPaused {
      if !slot.lastForwardedWindowRedraw || events.isEmpty {
        slot.lastForwardedWindowRedraw = true
        ctx.renderChannel.requestPresent()
      }
    } else {
      slot.lastForwardedWindowRedraw = false
    }
  }

  internal static func extractNativeSurfaceOrNil(
    window: any LiveWindowHost
  ) -> NativeSurfaceDescriptor? {
    try? window.extractNativeSurface()
  }

  internal static func coalesceScrollEvents(_ events: [HostEvent]) -> [HostEvent] {
    guard events.count > 1 else { return events }
    var coalesced: [HostEvent] = []
    coalesced.reserveCapacity(events.count)
    for event in events {
      if case .scroll(let next) = event,
        case .scroll(let previous)? = coalesced.last,
        Self.canCoalesceScroll(previous, with: next),
        let mergedDelta = Self.finiteScrollDeltaSum(previous.delta, next.delta)
      {
        coalesced[coalesced.count - 1] = .scroll(
          ScrollEvent(
            position: next.position,
            delta: mergedDelta,
            phase: next.phase,
            momentumPhase: next.momentumPhase,
            isPrecise: next.isPrecise,
            isDirectionInvertedFromDevice: next.isDirectionInvertedFromDevice,
            velocity: next.velocity,
            hasNativePhases: next.hasNativePhases,
            modifiers: next.modifiers,
            timestamp: next.timestamp
          )
        )
      } else {
        coalesced.append(event)
      }
    }
    return coalesced
  }

  private static func canCoalesceScroll(_ previous: ScrollEvent, with next: ScrollEvent) -> Bool {
    let isIncremental: Bool
    switch previous.phase {
    case .changed, .discrete:
      isIncremental = true
    case .momentum:
      isIncremental = previous.momentumPhase == .changed
    case .mayBegin, .began, .ended, .cancelled:
      isIncremental = false
    }
    // Direction determines which nested scroller owns the gesture. Reversals also
    // need separate steps at the bounds, where rubber-banding is not additive.
    let a = previous.delta
    let b = next.delta
    return isIncremental && (abs(a.x) > abs(a.y)) == (abs(b.x) > abs(b.y))
      && (a.x == 0 || b.x == 0 || a.x.sign == b.x.sign)
      && (a.y == 0 || b.y == 0 || a.y.sign == b.y.sign)
      && previous.position == next.position
      && previous.modifiers == next.modifiers && previous.phase == next.phase
      && previous.momentumPhase == next.momentumPhase
      && previous.isPrecise == next.isPrecise
      && previous.isDirectionInvertedFromDevice == next.isDirectionInvertedFromDevice
      && previous.hasNativePhases == next.hasNativePhases
  }

  private static func finiteScrollDeltaSum(
    _ lhs: SIMD2<Float>,
    _ rhs: SIMD2<Float>
  ) -> SIMD2<Float>? {
    guard lhs.x.isFinite, lhs.y.isFinite, rhs.x.isFinite, rhs.y.isFinite else { return nil }
    let sumX = lhs.x + rhs.x
    let sumY = lhs.y + rhs.y
    guard sumX.isFinite, sumY.isFinite else { return nil }
    return SIMD2(sumX, sumY)
  }

  internal static func sanitizeDimension(_ value: Float, fallback: Int) -> Int {
    guard value.isFinite else { return min(max(fallback, 1), 16_384) }
    let rounded = value.rounded()
    if rounded <= 1.0 { return 1 }
    if rounded >= 16_384.0 { return 16_384 }
    return Int(rounded)
  }

  internal static func elapsedSeconds(
    since start: ContinuousClock.Instant,
    clock: ContinuousClock
  ) -> Double {
    let components = start.duration(to: clock.now).components
    let seconds = Double(components.seconds) + Double(components.attoseconds) * 1e-18
    return seconds.isFinite ? max(seconds, 0.0) : 0.0
  }
}

extension DesktopWindowLoop {
  internal static func postAnnouncement(
    _ item: AccessibilityAnnouncement, slots: [DesktopWindowSlot]
  ) {
    #if os(macOS)
      if slots.contains(where: { $0.context.host.videoDriverName == "cocoa" }) {
        MacAccessibilityAnnouncement.post(item.text, priority: item.priority.rawValue)
        return
      }
    #endif
    let slot =
      slots.first { $0.context.host.windowState.isFocused }
      ?? slots.first { $0.context.host.windowState.isVisible }
    slot?.context.a11yBridge?.announce(item)
  }
}
