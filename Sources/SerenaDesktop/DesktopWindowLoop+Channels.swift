internal import SerenaA11y
internal import SerenaAccessKit
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI
private import Synchronization

extension WindowState {
  internal var isSurfacePaused: Bool { pixelWidth < 1 || pixelHeight < 1 }
}

/// Thread-safe wake proxy delegating wakes to whichever open window OS Thread 0 currently blocks
/// on, preserving any wake emitted before attachment or during primary-window failover.
internal final class ActiveWakeProxy: WindowWakeHandle, Sendable {
  private struct State: Sendable {
    var primary: (any WindowWakeHandle)?
    var pendingWakeBeforeAttach: Bool = false
  }

  private let state = Mutex(State())

  internal func setPrimary(_ handle: (any WindowWakeHandle)?) {
    let shouldWake = state.withLock { current -> Bool in
      current.primary = handle
      if handle != nil && current.pendingWakeBeforeAttach {
        current.pendingWakeBeforeAttach = false
        return true
      }
      return false
    }
    if shouldWake {
      handle?.wake()
    }
  }

  internal func wake() {
    let target = state.withLock { current -> (any WindowWakeHandle)? in
      if let primary = current.primary {
        return primary
      }
      current.pendingWakeBeforeAttach = true
      return nil
    }
    target?.wake()
  }
}

/// Compact per-window shell-control snapshot read in O(1) on OS Thread 0 without actor hops.
internal struct DesktopShellControlSnapshot: Sendable, Equatable {
  var revision: UInt64 = 0
  var textInputActive = false
  var textInputResetID: UInt64 = 0
  var textInputArea: TextInputArea?
  var activeCursorStyle: CursorStyle = .default
  var windowDragRegions: [LayoutRect] = []
  var desiredContentSize: SIMD2<Float>?
  var nativeSurfacePlacements: [NativeSurfacePlacement] = []
  var isCloseRequested: Bool = false
  var surface = SurfaceLifecycleMachine.State.window(paused: false, recovery: .idle)
  var pendingReconfigure: Bool { surface.pendingReconfigure }
  var bringToFrontGeneration: UInt64 = 0
}

internal struct DesktopShellWindowGeometry: Sendable {
  let pixelWidth: Int
  let pixelHeight: Int
  let scaleFactor: Float
  let isWindowOpen: Bool
  let hasSurfacePaused: Bool
}

internal struct DesktopPresentRecordOutcome: Sendable {
  let hitMaxFrames: Bool
  let shouldRetryReconfigure: Bool
  let retryCount: Int
}

/// Thread-safe O(1) per-window control store bridging OS Thread 0, `@AppActor`, and `@RenderActor`.
/// All wake signals execute strictly outside the internal mutex so lock inversion is impossible.
internal final class DesktopShellControlStore: Sendable {
  private struct Storage: Sendable {
    var snapshot = DesktopShellControlSnapshot()
    var settingsEscape = false
    var presentation = StateMachineRunner<ScenePhaseMachine>(initialState: .init())
    var pendingSemanticTree: DesktopTextPresentation?
    var trackedEditors: DesktopTextPresentation?
    var textInputAnchor: TextInputAnchor?
    var pixelWidth: Int
    var pixelHeight: Int
    var scaleFactor: Float
    var isWindowOpen: Bool
  }

  private let storage: Mutex<Storage>
  private let wakeHandle: any WindowWakeHandle

  internal init(initialWindowState: WindowState, wakeHandle: any WindowWakeHandle) {
    var initial = Storage(
      pixelWidth: initialWindowState.pixelWidth,
      pixelHeight: initialWindowState.pixelHeight,
      scaleFactor: initialWindowState.scaleFactor,
      isWindowOpen: initialWindowState.isOpen
    )
    initial.snapshot.surface.send(
      .visibility(paused: initialWindowState.isSurfacePaused)
    )
    self.storage = Mutex(initial)
    self.wakeHandle = wakeHandle
  }

  func requestSettingsEscape() {
    storage.withLock { $0.settingsEscape = true }
    wakeHandle.wake()
  }

  func takeSettingsEscape() -> Bool {
    storage.withLock {
      let result = $0.settingsEscape
      $0.settingsEscape = false
      return result
    }
  }

  internal var hasPendingSettingsEscape: Bool {
    storage.withLock { $0.settingsEscape }
  }

  internal func hasPendingUpdate(since revision: UInt64) -> Bool {
    storage.withLock { current in
      current.snapshot.revision != revision || current.pendingSemanticTree != nil
    }
  }

  internal var isCloseRequested: Bool {
    storage.withLock { $0.snapshot.isCloseRequested }
  }

  internal func geometrySnapshot() -> DesktopShellWindowGeometry {
    storage.withLock { current in
      DesktopShellWindowGeometry(
        pixelWidth: current.pixelWidth,
        pixelHeight: current.pixelHeight,
        scaleFactor: current.scaleFactor,
        isWindowOpen: current.isWindowOpen,
        hasSurfacePaused: current.snapshot.surface.isPaused
          || current.presentation.state.currentPhase == .background
      )
    }
  }

  /// Positive pixel dimensions survive minimization and panel hiding. A resize alone cannot
  /// restore visibility: both the scene and its panel must become visible again.
  internal func updateRenderVisibility(_ event: ScenePhaseMachine.Event) -> Bool {
    storage.withLock { current in
      let previous = current.presentation.state.currentPhase
      current.presentation.send(event)
      return current.presentation.state.currentPhase != previous
    }
  }

  /// Updates window geometry and open state from Thread 0; returns `true` if previously paused.
  @discardableResult
  internal func updateWindowGeometry(_ ws: WindowState) -> Bool {
    let paused = ws.isSurfacePaused
    return storage.withLock { current in
      let wasPaused = current.snapshot.surface.isPaused
      current.pixelWidth = ws.pixelWidth
      current.pixelHeight = ws.pixelHeight
      current.scaleFactor = ws.scaleFactor
      current.isWindowOpen = ws.isOpen
      current.snapshot.surface.send(.visibility(paused: paused))
      return wasPaused
    }
  }

  /// Updates cached pixel geometry immediately from a modal live-resize watch callback.
  internal func updateLiveResizeSize(logicalWidth: Float, logicalHeight: Float) {
    storage.withLock { current in
      let scale = current.scaleFactor
      let pxW = WindowConfig.pixelDimension(logicalWidth, scale: scale)
      let pxH = WindowConfig.pixelDimension(logicalHeight, scale: scale)
      current.pixelWidth = pxW
      current.pixelHeight = pxH
      current.snapshot.surface.send(.visibility(paused: pxW < 1 || pxH < 1))
    }
  }

  /// Never publish an unscrolled layout position between an app commit and its presentation.
  /// Sampling hits outside the lock also keeps the shell's critical section constant-time.
  @RenderActor
  internal func publishPresentedTextInput(
    in pipeline: RenderPipeline, status: SurfaceFrameStatus, suppressWake: Bool = false
  ) {
    guard status == .presented || status == .suboptimalPresented else { return }
    let (anchor, editors) = storage.withLock { ($0.textInputAnchor, $0.trackedEditors) }
    guard anchor != nil || editors != nil else { return }
    let commitID = pipeline.lastCommitID
    let area = anchor?.presented(in: pipeline)
    let frame = editors?.changedFrame(in: pipeline)
    let shouldWake = storage.withLock { current -> Bool in
      var changed = false
      if let anchor, anchor.commitID == commitID, current.snapshot.textInputActive,
        current.textInputAnchor == anchor, current.snapshot.textInputArea != area
      {
        current.snapshot.textInputArea = area
        changed = true
      }
      // A newer app commit can win the race while we sample the frame outside the lock.
      if let frame, current.trackedEditors?.commitID == frame.commitID {
        current.trackedEditors = frame
        current.pendingSemanticTree = frame
        changed = true
      }
      if changed { current.snapshot.revision &+= 1 }
      return changed && !suppressWake
    }
    if shouldWake { wakeHandle.wake() }
  }

  internal func publishAppControls(
    textInput: TextInputSessionState,
    textInputResetID: UInt64 = 0,
    cursorStyle: CursorStyle,
    dragRegions: [LayoutRect] = [],
    desiredContentSize: SIMD2<Float>? = nil,
    nativeSurfacePlacements: [NativeSurfacePlacement] = [],
    closeRequested: Bool,
    semanticTree: SemanticTree?,
    semanticCommitID: UInt64? = nil,
    suppressWake: Bool = false
  ) {
    let semantic = semanticTree.map {
      DesktopTextPresentation($0, commitID: semanticCommitID ?? textInput.anchor?.commitID ?? 0)
    }
    let shouldWake = storage.withLock { current -> Bool in
      var changed = false
      func update<T: Equatable>(_ target: inout T, _ value: T) {
        if target != value {
          target = value
          changed = true
        }
      }
      let resetID = textInput.isActive ? textInputResetID : 0
      let sessionChanged = current.snapshot.textInputResetID != resetID
      let previousField = current.textInputAnchor?.fieldNodeID
      current.textInputAnchor = textInput.anchor
      let activeChanged = current.snapshot.textInputActive != textInput.isActive
      let staleArea =
        current.snapshot.textInputArea != nil
        && (textInput.anchor == nil
          || (previousField != nil && previousField != textInput.anchor?.fieldNodeID))
      if activeChanged || sessionChanged || staleArea {
        current.snapshot.textInputResetID = resetID
        current.snapshot.textInputActive = textInput.isActive
        current.snapshot.textInputArea = nil
        changed = true
      }
      update(&current.snapshot.activeCursorStyle, cursorStyle)
      update(&current.snapshot.windowDragRegions, dragRegions)
      update(&current.snapshot.desiredContentSize, desiredContentSize)
      update(&current.snapshot.nativeSurfacePlacements, nativeSurfacePlacements)
      if closeRequested && !current.snapshot.isCloseRequested {
        current.snapshot.isCloseRequested = true
        changed = true
      }
      if let semantic {
        let tracked = semantic.tracksEditors && semantic.commitID > 0
        current.trackedEditors = tracked ? semantic : nil
        // Visible editors wait for matching presentation geometry. A hidden window may
        // receive measurement commits without ever presenting them.
        let wait =
          tracked && !current.snapshot.surface.isPaused
          && current.presentation.state.currentPhase != .background
        current.pendingSemanticTree = wait ? nil : semantic
        if !wait { changed = true }
      }
      if changed { current.snapshot.revision &+= 1 }
      return changed && !suppressWake
    }
    if shouldWake { wakeHandle.wake() }
  }

  internal func markCloseRequested(suppressWake: Bool = false) {
    let shouldWake = storage.withLock { current -> Bool in
      guard !current.snapshot.isCloseRequested else { return false }
      current.snapshot.isCloseRequested = true
      current.snapshot.revision &+= 1
      return !suppressWake
    }
    if shouldWake { wakeHandle.wake() }
  }

  internal func requestBringToFront(suppressWake: Bool = false) {
    storage.withLock { current in
      current.snapshot.bringToFrontGeneration &+= 1
      current.snapshot.revision &+= 1
    }
    if !suppressWake { wakeHandle.wake() }
  }

  /// Thread 0 installs accessibility before applying any controls that can focus the window.
  internal func takeBootstrapTree() -> SemanticTree? {
    let pending = storage.withLock { current in
      defer { current.pendingSemanticTree = nil }
      return current.pendingSemanticTree ?? current.trackedEditors
    }
    return pending?.tree
  }

  internal func takeShellUpdate() -> (snapshot: DesktopShellControlSnapshot, tree: SemanticTree?) {
    let (snapshot, pending) = storage.withLock { current in
      defer { current.pendingSemanticTree = nil }
      return (current.snapshot, current.pendingSemanticTree)
    }
    return (snapshot, pending?.tree)
  }

  internal func clearPendingReconfigure() {
    storage.withLock { current in
      _ = current.snapshot.surface.send(.reconfigureConsumed)
    }
  }

  internal func resetReconfigureRetries() {
    storage.withLock { current in
      _ = current.snapshot.surface.send(.resetRetries)
    }
  }

  internal func recordPresentStatus(
    _ status: SurfaceFrameStatus,
    usedHardwareSurface: Bool,
    statsStore: DesktopSessionStatsStore,
    maxFrames: Int?,
    suppressWake: Bool = false
  ) -> DesktopPresentRecordOutcome {
    let retry = storage.withLock { current -> Int? in
      let effects = current.snapshot.surface.send(.frame(status, hardware: usedHardwareSurface))
      guard case .one(.retryReconfigure(let count)) = effects else { return nil }
      current.snapshot.revision &+= 1
      return count
    }
    if retry != nil && !suppressWake { wakeHandle.wake() }
    let presented = status == .presented || status == .suboptimalPresented
    return DesktopPresentRecordOutcome(
      hitMaxFrames: presented && statsStore.recordPresentedFrame(maxFrames: maxFrames),
      shouldRetryReconfigure: retry != nil,
      retryCount: retry ?? 0
    )
  }
}

/// Shared multi-window telemetry counter store aggregated into `DesktopWindowStats`.
internal final class DesktopSessionStatsStore: Sendable {
  private struct State: Sendable {
    var windowsOpened: Int
    var framesPresented: Int = 0
    var eventsDispatched: Int = 0
    var idleWaits: Int = 0
    var usedHardwareSurface: Bool = false
    var videoDriver: String
    var a11yUpdatesSubmitted: Int = 0
    var a11yHeadlessDeliveries: Int = 0
    var a11yNativeDeliveries: Int = 0
    var a11yActionsDispatched: Int = 0
  }

  private let state: Mutex<State>

  internal init(windowsOpened: Int, videoDriver: String) {
    self.state = Mutex(State(windowsOpened: windowsOpened, videoDriver: videoDriver))
  }

  internal var framesPresented: Int {
    state.withLock { $0.framesPresented }
  }

  internal func markUsedHardwareSurface() {
    state.withLock { $0.usedHardwareSurface = true }
  }

  internal func incrementWindowsOpened() {
    state.withLock { $0.windowsOpened += 1 }
  }

  internal func recordPresentedFrame(maxFrames: Int?) -> Bool {
    state.withLock { current in
      current.framesPresented += 1
      return maxFrames.map { current.framesPresented >= $0 } ?? false
    }
  }

  internal func addEventsDispatched(_ count: Int) {
    guard count > 0 else { return }
    state.withLock { $0.eventsDispatched += count }
  }

  internal func incrementIdleWaits() {
    state.withLock { $0.idleWaits += 1 }
  }

  internal func incrementA11yUpdatesSubmitted() {
    state.withLock { $0.a11yUpdatesSubmitted += 1 }
  }

  internal func addAccessibilityDeliveries(_ totals: AccessKitDeliveryStats) {
    state.withLock { current in
      current.a11yHeadlessDeliveries += Int(clamping: totals.headlessDeliveries)
      current.a11yNativeDeliveries += Int(clamping: totals.nativeDeliveries)
    }
  }

  internal func addA11yActionsDispatched(_ count: Int) {
    guard count > 0 else { return }
    state.withLock { $0.a11yActionsDispatched += count }
  }

  internal func makeStats() -> DesktopWindowStats {
    state.withLock { current in
      DesktopWindowStats(
        windowsOpened: current.windowsOpened,
        framesPresented: current.framesPresented,
        eventsDispatched: current.eventsDispatched,
        idleWaits: current.idleWaits,
        usedHardwareSurface: current.usedHardwareSurface,
        videoDriver: current.videoDriver,
        a11yUpdatesSubmitted: current.a11yUpdatesSubmitted,
        a11yHeadlessDeliveries: current.a11yHeadlessDeliveries,
        a11yNativeDeliveries: current.a11yNativeDeliveries,
        a11yActionsDispatched: current.a11yActionsDispatched
      )
    }
  }
}

internal final class DesktopChannelRegistry: Sendable {
  private struct Entry: Sendable {
    let appChannel: DesktopAppWorkChannel
    let renderChannel: DesktopRenderSignalChannel
  }

  private let entries = Mutex<[String: Entry]>([:])

  internal func register(
    windowID: String,
    appChannel: DesktopAppWorkChannel,
    renderChannel: DesktopRenderSignalChannel
  ) {
    entries.withLock {
      $0[windowID] = Entry(appChannel: appChannel, renderChannel: renderChannel)
    }
  }

  internal func unregister(windowID: String) {
    entries.withLock { _ = $0.removeValue(forKey: windowID) }
  }

  internal func finishAll() {
    let snapshot = entries.withLock { Array($0.values) }
    for entry in snapshot {
      entry.appChannel.finish()
      entry.renderChannel.finish()
    }
  }
}
