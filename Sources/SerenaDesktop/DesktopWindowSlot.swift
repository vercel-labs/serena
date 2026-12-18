internal import SerenaCore
internal import SerenaDesktopServices
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaUI

/// Thread 0 owns the worker handle and the shell state applied to this window. Only the
/// immutable context crosses into the app and render lanes.
internal struct DesktopWindowSlot {
  let context: DesktopWindowContext
  var lastForwardedWindowRedraw = false
  private(set) var workersTask: Task<Void, Never>?
  private(set) var isTextInputActive = false
  private(set) var appliedTextInputResetID: UInt64 = 0
  private var lastAppliedRevision: UInt64 = 0
  private var lastTextInputArea: TextInputArea?
  private var hasWindowTextInputArea = false
  private var lastCursorStyle: CursorStyle = .default
  private var lastDragRegions: [LayoutRect] = []
  private var lastRequestedContentSize: SIMD2<Float>?
  private var lastBringToFrontGeneration: UInt64 = 0

  init(context: DesktopWindowContext) {
    self.context = context
  }

  var hasPendingShellUpdates: Bool {
    let pendingEscape =
      context.descriptor.isSettings && !context.host.hasAttachedSheet
      && context.shellControls.hasPendingSettingsEscape
    return pendingEscape
      || context.appState.backdrop.hasPending
      || context.shellControls.hasPendingUpdate(since: lastAppliedRevision)
      || context.nativeSurfaceReconciler.hasPendingCommands
  }

  mutating func startWorkers(reportingTo errorBox: DesktopErrorBox) {
    workersTask = DesktopWindowWorkers(context: context).start(reportingTo: errorBox)
  }

  @discardableResult
  mutating func applyPendingShellUpdates() -> DesktopShellControlSnapshot {
    context.appState.backdrop.applyPending(on: context.host)
    let (snapshot, pendingTree) = context.shellControls.takeShellUpdate()
    let hasPendingNativeCommands = context.nativeSurfaceReconciler.hasPendingCommands
    let childTookFocus =
      isTextInputActive && context.host.nativeSurfaceMonitor?.hasFocusedChild == true
    if snapshot.revision != lastAppliedRevision || pendingTree != nil || childTookFocus
      || hasPendingNativeCommands
    {
      lastAppliedRevision = snapshot.revision
      applyShellControls(snapshot)
      context.nativeSurfaceReconciler.reconcile(snapshot.nativeSurfacePlacements)
      if let desiredSize = snapshot.desiredContentSize,
        context.descriptor.contentSizing != .none
      {
        applyContentSizingIfNeeded(desiredSize)
      }
      if snapshot.bringToFrontGeneration != lastBringToFrontGeneration {
        lastBringToFrontGeneration = snapshot.bringToFrontGeneration
        context.host.raise()
        if context.host.videoDriverName == "cocoa" {
          MacOpenURLBridge.bringAppToFront()
        }
      }
      if let tree = pendingTree, context.a11yBridge?.submit(tree) == true {
        context.statsStore.incrementA11yUpdatesSubmitted()
      }
    }
    return snapshot
  }

  private mutating func applyContentSizingIfNeeded(_ desiredSize: SIMD2<Float>) {
    if let lastRequested = lastRequestedContentSize,
      abs(desiredSize.x - lastRequested.x) <= 0.5 && abs(desiredSize.y - lastRequested.y) <= 0.5
    {
      return
    }
    let ws = context.host.windowState
    lastRequestedContentSize = desiredSize
    guard abs(desiredSize.x - ws.width) > 0.5 || abs(desiredSize.y - ws.height) > 0.5 else {
      return
    }
    let currentFrame = context.host.windowFrame()
    let nextFrame = LayoutRect(
      x: currentFrame.x,
      y: currentFrame.y,
      width: desiredSize.x,
      height: desiredSize.y
    )
    context.host.setFrame(nextFrame)
    let updatedWS = context.host.windowState
    _ = context.shellControls.updateWindowGeometry(updatedWS)
    if !updatedWS.isSurfacePaused {
      context.renderChannel.requestResizeAndPresent(
        width: updatedWS.pixelWidth,
        height: updatedWS.pixelHeight,
        clearReconfigureRetry: true
      )
    }
  }

  private mutating func applyShellControls(_ snapshot: DesktopShellControlSnapshot) {
    let window = context.host
    let wantsTextInput =
      snapshot.textInputActive && window.nativeSurfaceMonitor?.hasFocusedChild != true
    if isTextInputActive
      && (!wantsTextInput || appliedTextInputResetID != snapshot.textInputResetID)
    {
      window.stopTextInput()
      isTextInputActive = false
      lastTextInputArea = nil
    }
    appliedTextInputResetID = snapshot.textInputResetID
    if wantsTextInput {
      let area = snapshot.textInputArea
      if lastTextInputArea != area || (!isTextInputActive && area == nil && hasWindowTextInputArea)
      {
        // Withdraw the candidate area while clipped or unmounted without ending composition.
        window.setTextInputArea(rect: area?.rect ?? .zero, cursorOffset: area?.cursorOffset ?? 0)
        lastTextInputArea = area
        hasWindowTextInputArea = area != nil
      }
      if !isTextInputActive {
        window.startTextInput()
        isTextInputActive = true
      }
    }
    if snapshot.activeCursorStyle != lastCursorStyle {
      window.setCursor(snapshot.activeCursorStyle)
      lastCursorStyle = snapshot.activeCursorStyle
    }
    if snapshot.windowDragRegions != lastDragRegions {
      window.setDragRegions(snapshot.windowDragRegions)
      lastDragRegions = snapshot.windowDragRegions
    }
  }

  func forwardPendingReconfigureIfNeeded(snapshot: DesktopShellControlSnapshot) {
    guard snapshot.pendingReconfigure else { return }
    let ws = context.host.windowState
    _ = context.shellControls.updateWindowGeometry(ws)
    context.shellControls.clearPendingReconfigure()
    if !ws.isSurfacePaused && context.usedHardwareSurface {
      context.renderChannel.requestResizeAndPresent(
        width: ws.pixelWidth, height: ws.pixelHeight, clearReconfigureRetry: false
      )
    }
  }
}
