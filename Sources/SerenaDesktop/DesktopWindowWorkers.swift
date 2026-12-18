internal import SerenaA11y
internal import SerenaCore
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI
private import Synchronization

internal final class DesktopErrorBox: Sendable {
  private struct State: Sendable {
    var error: (any Error)?
    var teardownStarted: Bool = false
  }

  private let storage = Mutex(State())

  internal func markTeardownStarted() {
    storage.withLock { $0.teardownStarted = true }
  }

  internal func storeError(_ error: any Error) {
    if error is CancellationError { return }
    storage.withLock { current in
      guard !current.teardownStarted, current.error == nil else { return }
      current.error = error
    }
  }

  internal func take() -> (any Error)? {
    storage.withLock { current in
      let existing = current.error
      current.error = nil
      return existing
    }
  }
}

extension DesktopWindowLoop {
  /// Thread 0 retains each handle and cancels and joins it before releasing the window or session.
  internal static func startSessionTask(
    controller: DesktopAppController,
    reportingTo errorBox: DesktopErrorBox,
    operation: @escaping @Sendable () async throws -> Void
  ) -> Task<Void, Never> {
    Task(priority: .userInitiated) {
      do {
        try await operation()
      } catch {
        errorBox.storeError(error)
        controller.requestStop()
      }
    }
  }
}

extension DesktopWindowContext {
  var shouldStop: Bool {
    if controller.isStopRequested || shellControls.isCloseRequested {
      return true
    }
    if controller.isCloseRequested(for: windowID) {
      return true
    }
    if let maxFrames = options.maxFrames,
      statsStore.framesPresented >= maxFrames
    {
      return true
    }
    if let maxDuration = options.maxDurationSeconds,
      elapsedSeconds() >= maxDuration
    {
      return true
    }
    return !host.windowState.isOpen
  }

  /// Wake an idle render lane even when hiding generates no resize or redraw event.
  func updateRenderVisibility(_ event: ScenePhaseMachine.Event) {
    guard shellControls.updateRenderVisibility(event) else { return }
    if !shellControls.geometrySnapshot().hasSurfacePaused { appChannel.signalWindowUnpaused() }
    renderChannel.requestPresent()
  }

  @RenderActor
  func resizeSurface(width: Int, height: Int) {
    guard width >= 1 && height >= 1 else { return }
    try? appState.renderPipeline.resizeSurface(width: width, height: height)
  }
}

/// The app and render lanes for one window share its channels, clock and display-link pacer.
/// Thread 0 retains the task handle in the window slot and joins it before detaching the surface.
internal struct DesktopWindowWorkers: Sendable {
  private let context: DesktopWindowContext
  private let presentOverride: (@RenderActor @Sendable () throws -> DesktopPresentRecordOutcome)?

  init(
    context: DesktopWindowContext,
    presentOverride: (@RenderActor @Sendable () throws -> DesktopPresentRecordOutcome)? = nil
  ) {
    self.context = context
    self.presentOverride = presentOverride
  }

  func start(reportingTo workerErrorBox: DesktopErrorBox) -> Task<Void, Never> {
    DesktopWindowLoop.startSessionTask(controller: context.controller, reportingTo: workerErrorBox)
    {
      do {
        // A failed lane cancels its sibling even when that lane is idle on its channel.
        try await withThrowingDiscardingTaskGroup { group in
          group.addTask { try await runAppActorWorker() }
          group.addTask { try await runRenderActorWorker() }
        }
      } catch is CancellationError {
        // Expected on clean window or session shutdown.
      }
    }
  }

  @AppActor
  private func runAppActorWorker() async throws {
    let initialReadiness = context.appState.queryReadiness()
    let hasInitialWork =
      context.appChannel.hasPendingWork || initialReadiness.needsCommit
      || initialReadiness.needsPresent || (context.a11yBridge?.hasPendingActions ?? false)
    if hasInitialWork {
      let initial = context.appChannel.drainPending() ?? DesktopAppWorkBatch(dirtyObserved: true)
      if try await processAppBatch(initial) { return }
    }

    for await _ in context.appChannel.signals {
      if Task.isCancelled || context.shouldStop { return }
      while let batch = context.appChannel.drainPending() {
        if try await processAppBatch(batch) { return }
      }
    }
  }

  @AppActor
  private func processAppBatch(_ batch: DesktopAppWorkBatch) async throws -> Bool {
    if Task.isCancelled || context.shouldStop { return true }
    var shouldPresent = false
    var surfaceResized = false
    var scenePhaseChanged = false
    context.appState.syncRefreshRate(context.displayLinkPacer.maximumRefreshHz)

    // Finish the presented frame before dispatching any coalesced input. Otherwise
    // the preceding frame's wake can consume the next gesture's pending hover update.
    if batch.virtualScrollSyncNeeded && !context.shellControls.geometrySnapshot().hasSurfacePaused {
      await context.appState.syncVirtualScrollIfNeeded()
    }

    if !batch.events.isEmpty {
      for case .scenePhaseChange(let phase) in batch.events {
        context.updateRenderVisibility(.appBackgroundedChanged(phase == .background))
      }
      context.statsStore.addEventsDispatched(batch.events.count)
      let outcome = try await context.appState.dispatchBatch(
        batch.events, textInputResetID: batch.textInputResetID,
        elapsedSeconds: context.elapsedSeconds
      )
      if outcome.closeRequested {
        context.renderChannel.finish()
        context.shellControls.markCloseRequested()
        return true
      }
      if outcome.bringToFrontRequested {
        context.shellControls.requestBringToFront()
      }
      surfaceResized = outcome.surfaceResized
      shouldPresent = shouldPresent || outcome.needsPresent
      scenePhaseChanged = outcome.scenePhaseChanged
    }

    if let bridge = context.a11yBridge {
      let actions = bridge.drainPendingActions()
      if !actions.isEmpty {
        let dispatched = await context.appState.dispatchAccessibilityActions(actions)
        context.statsStore.addA11yActionsDispatched(dispatched)
      }
    }

    if batch.motionCompletionsPending {
      await context.appState.drainMotionCompletions()
    }

    if batch.keyframeStepNeeded {
      let geom = context.shellControls.geometrySnapshot()
      if !geom.hasSurfacePaused {
        if await context.appState.stepActiveKeyframesIfNeeded(at: context.elapsedSeconds()) {
          shouldPresent = true
        }
      }
    }

    return await commitAndPublishAppState(
      shouldPresent: shouldPresent,
      surfaceResized: surfaceResized,
      scenePhaseChanged: scenePhaseChanged
    )
  }

  @AppActor
  private func commitAndPublishAppState(
    shouldPresent initialPresent: Bool,
    surfaceResized: Bool,
    scenePhaseChanged: Bool
  ) async -> Bool {
    let readiness = context.appState.queryReadiness()
    if readiness.isCloseRequested {
      context.renderChannel.finish()
      context.shellControls.markCloseRequested()
      return true
    }

    var shouldPresent = initialPresent
    let geom = context.shellControls.geometrySnapshot()
    let surfaceReady = !geom.hasSurfacePaused && !context.host.windowState.isSurfacePaused
    let collectA11y = context.a11yBridge != nil
    let needsLayout = surfaceReady || scenePhaseChanged || context.descriptor.contentSizing != .none
    var committedTree: SemanticTree?
    if needsLayout && readiness.needsCommit {
      // Keep the accessibility snapshot current even if a hidden panel only needs measurement.
      committedTree = await context.appState.commitScene(
        at: context.elapsedSeconds(), collectSemanticTree: collectA11y
      )
      shouldPresent = true
    } else if readiness.hasUnobservedCommit {
      committedTree = context.appState.consumeUnobservedSemanticTree(
        collectSemanticTree: collectA11y)
      shouldPresent = true
    }
    if surfaceReady
      && (context.appState.consumePendingPresent() || context.appState.hasActiveKeyframesSnapshot())
    {
      shouldPresent = true
    }

    let controls = context.appState.queryShellControls(for: context.descriptor)
    if await context.appState.caretBlink.sync(in: context, session: controls.textInput) {
      shouldPresent = true
    }
    context.shellControls.publishAppControls(
      textInput: controls.textInput,
      textInputResetID: controls.textInputResetID,
      cursorStyle: controls.activeCursorStyle,
      dragRegions: controls.windowDragRegions,
      desiredContentSize: controls.desiredContentSize,
      nativeSurfacePlacements: controls.nativeSurfacePlacements,
      closeRequested: readiness.isCloseRequested,
      semanticTree: committedTree, semanticCommitID: controls.semanticCommitID
    )

    if surfaceResized && geom.pixelWidth > 0 && geom.pixelHeight > 0 {
      context.shellControls.resetReconfigureRetries()
      context.renderChannel.requestResizeAndPresent(
        width: geom.pixelWidth, height: geom.pixelHeight, clearReconfigureRetry: true
      )
    } else if shouldPresent || !surfaceReady {
      context.renderChannel.requestPresent()
    }
    return false
  }
}

extension DesktopWindowWorkers {
  private static let reconfigureRetryBaseMilliseconds: Int32 = 16
  private static let maxReconfigureRetryMilliseconds: Int32 = 64

  private static func reconfigureRetryDelayMilliseconds(retryCount: Int) -> Int32 {
    let step = Int32(max(retryCount, 1))
    return min(reconfigureRetryBaseMilliseconds * step, maxReconfigureRetryMilliseconds)
  }

  @RenderActor
  private func runRenderActorWorker() async throws {
    let hasMotion =
      context.appState.renderPipeline.hasActiveAnimations
      || context.appState.hasActiveKeyframesSnapshot()
    if hasMotion || context.renderChannel.hasPendingWork {
      try await drainRenderPresentationBurst(
        initialTrigger: context.renderChannel.drainPending()
      )
    } else {
      context.appState.renderPipeline.trimGPUResources(
        hidden: context.shellControls.geometrySnapshot().hasSurfacePaused)
    }

    for await _ in context.renderChannel.signals {
      if Task.isCancelled || context.shouldStop { return }
      guard let trigger = context.renderChannel.drainPending() else { continue }
      try await drainRenderPresentationBurst(initialTrigger: trigger)
    }
  }

  @RenderActor
  internal func drainRenderPresentationBurst(
    initialTrigger: DesktopRenderTrigger?,
    deadlineClock: some Clock<Duration> = ContinuousClock()
  ) async throws {
    let pipeline = context.appState.renderPipeline
    let clock = ContinuousClock()
    var pendingTrigger = initialTrigger
    var retryingReconfigure = false
    while !Task.isCancelled && !context.shouldStop {
      let frameStart = clock.now
      // A hidden window still consumes pending surface configuration, never a presentation.
      let shouldPresentThisPass = applyPendingRenderTrigger(
        pendingTrigger: &pendingTrigger, pipeline: pipeline
      )
      let ws = context.host.windowState
      if !ws.isOpen || ws.isSurfacePaused
        || context.shellControls.geometrySnapshot().hasSurfacePaused
      {
        pipeline.trimGPUResources(hidden: true)
        context.displayLinkPacer.stopImmediately()
        return
      }
      let demand = context.appState.hasActiveKeyframesSnapshot() ? .animation : pipeline.frameDemand
      let requested = shouldPresentThisPass || retryingReconfigure
      let nowSec: Double
      if !requested, case .deadline(let due) = demand {
        let start = deadlineClock.now
        nowSec = context.elapsedSeconds()
        if nowSec < due {
          // A momentum sample can extend the deadline without requesting a present.
          // Recheck visibility, pending input and demand after every wake.
          let remaining = min(due, context.options.maxDurationSeconds ?? due) - nowSec
          guard remaining > 0 else { return }
          let deadline = start.advanced(by: .seconds(min(remaining, 1)))
          context.displayLinkPacer.setDemand(.none, now: nowSec)
          guard await context.renderChannel.waitForWork(until: deadline, clock: deadlineClock)
          else { return }
          continue
        }
      } else {
        nowSec = context.elapsedSeconds()
      }
      let paced = demand.requiresTick || (demand == .nativeInput && requested)
      context.displayLinkPacer.setDemand(paced ? .interactive : .none, now: nowSec)
      if !requested && !demand.requiresTick {
        context.displayLinkPacer.pollCoasting(now: nowSec)
        if context.renderChannel.hasPendingWork {
          await Task.yield()
          continue
        }
        pipeline.trimGPUResources(hidden: false)
        return
      }
      retryingReconfigure = false

      let outcome = try presentOverride?() ?? presentSingleRenderFrame(pipeline: pipeline, ws: ws)
      if outcome.hitMaxFrames {
        context.controller.requestStop()
        context.appChannel.finish()
        return
      }
      signalAppFollowUpWorkIfNeeded(pipeline: pipeline)
      if outcome.shouldRetryReconfigure {
        retryingReconfigure = true
        let delay = Self.reconfigureRetryDelayMilliseconds(retryCount: outcome.retryCount)
        try? await Task.sleep(for: .milliseconds(Int(delay)))
        continue
      }
      if pipeline.frameDemand == .idle && !context.appState.hasActiveKeyframesSnapshot() {
        if context.renderChannel.hasPendingWork {
          // A live producer can refill the channel every frame. Let queued scene commits run.
          await Task.yield()
          continue
        }
        context.displayLinkPacer.setDemand(.none, now: context.elapsedSeconds())
        pipeline.trimGPUResources(hidden: false)
        return
      }
      await paceNextAnimationFrame(frameStart: frameStart)
    }
  }

  @RenderActor
  private func applyPendingRenderTrigger(
    pendingTrigger: inout DesktopRenderTrigger?,
    pipeline: RenderPipeline
  ) -> Bool {
    guard let trigger = pendingTrigger ?? context.renderChannel.drainPending() else {
      return false
    }
    pendingTrigger = nil
    if let liveResize = trigger.pendingPresentsWithTransaction {
      pipeline.setPresentsWithTransaction(liveResize)
    }
    if trigger.clearReconfigureRetry {
      context.shellControls.resetReconfigureRetries()
    }
    if let size = trigger.pendingResize, context.usedHardwareSurface,
      size.width >= 1 && size.height >= 1
    {
      context.resizeSurface(width: size.width, height: size.height)
    }
    return trigger.presentRequested || trigger.liveValueChanged || trigger.pendingResize != nil
  }

  @RenderActor
  private func signalAppFollowUpWorkIfNeeded(pipeline: RenderPipeline) {
    if pipeline.hasPendingScrollUpdates
      || pipeline.hasPendingVirtualScrollSync(
        thresholds: context.appState.virtualScrollThresholdSnapshot()
      )
    {
      context.appChannel.signalVirtualScrollSync()
    }
    if pipeline.hasPendingMotionCompletions {
      context.appChannel.signalMotionCompletions()
    }
    if context.appState.hasActiveKeyframesSnapshot() {
      context.appChannel.signalKeyframeStep()
    }
  }

  @RenderActor
  private func paceNextAnimationFrame(frameStart: ContinuousClock.Instant) async {
    #if !os(macOS)
      let mode = context.descriptor.presentMode
      if context.usedHardwareSurface && (mode == .fifo || mode == .fifoRelaxed) {
        await Task.yield()
        return
      }
    #endif
    await context.displayLinkPacer.waitForNextFrame(after: frameStart)
  }

  @RenderActor
  private func presentSingleRenderFrame(
    pipeline: RenderPipeline,
    ws: WindowState
  ) throws -> DesktopPresentRecordOutcome {
    let now = context.elapsedSeconds()
    let scanoutTimestamp = context.displayLinkPacer.nextPresentationTimestamp(now: now)
    let (_, status) = try pipeline.renderAndPresentFrame(at: scanoutTimestamp, recordTrace: false)
    context.shellControls.publishPresentedTextInput(in: pipeline, status: status)
    context.host.present(
      framebuffer: HostFramebuffer(
        width: 0, height: 0, bytes: [], scaleFactor: ws.scaleFactor, timestamp: scanoutTimestamp
      )
    )
    return context.shellControls.recordPresentStatus(
      status,
      usedHardwareSurface: context.usedHardwareSurface,
      statsStore: context.statsStore,
      maxFrames: context.options.maxFrames
    )
  }
}
