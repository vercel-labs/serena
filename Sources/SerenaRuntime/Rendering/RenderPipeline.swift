package import SerenaCore
package import SerenaLayout
package import SerenaMotion
package import SerenaRender

internal struct PreparedRenderFrame {
  let frameStart: ContinuousClock.Instant
  let sceneEncodeMs: Double
  let timestamp: Double
  let activeScrollCount: Int
  let exitedIDs: [MotionNodeID]
  let traceNodes: [PresentedNode]
  let globals: GlobalsUniform
}

/// `@RenderActor`-isolated presentation pipeline pinned to Serena's dedicated render thread.
///
/// Orchestrates `MotionScene`, `ScrollCoordinator`, `RetainedSceneTree`, `SceneEncoder`,
/// `RenderPipelineBackend`, and `MotionTrace`, advancing springs, scrolls, and lock-free `Live<T>`
/// bindings at 120 Hz without calling back into `@AppActor`.
@RenderActor
package final class RenderPipeline {
  internal var motionScene: MotionScene
  internal let scroll = ScrollCoordinator()
  internal let sceneTree = RetainedSceneTree()
  internal let encoder = SceneEncoder()
  internal let caretBlink = CaretBlink()
  internal let backend: any RenderPipelineBackend
  internal var surfaceTarget: GPUSurfaceTarget?
  internal var readbackSource: FrameReadback = .offscreen
  internal var readbackTextures = ReadbackTextures()
  internal var surfaceResourcesHidden = false
  package internal(set) var renderedCommitID: UInt64 = 0
  internal var renderedScale: Float = 1
  internal var motionTrace: MotionTrace
  internal var profilerRing = FrameProfilerRing(capacity: 120)
  internal var pendingLowerMs = 0.0
  internal var pendingLayoutMs = 0.0
  internal var latestCommitID: UInt64 = 0
  private var frameCounter: UInt64 = 0
  internal var lastTimestamp: Double?
  internal var viewport: SIMD2<Float>
  internal var scale: Float = 1.0
  internal var clearColor: Color
  private var installedGlyphPages: [GlyphPage] = []
  private var installedAtlasRevision: UInt64 = 0
  private var installedOutlineCount: Int = 0
  private var installedOutlineGeneration: UInt64 = 0
  private let traceLaunch: String
  private let traceHz: Double

  package init(
    width: Int = 800,
    height: Int = 600,
    clearColor: Color = .black,
    preferNativeWebGPU: Bool = true,
    reducedMotion: Bool = false,
    traceLaunch: String = "serena",
    traceHz: Double = 120.0,
    backend: (any RenderPipelineBackend)? = nil
  ) {
    let safeW = min(max(width, 0), 8_192)
    let safeH = min(max(height, 0), 8_192)
    self.viewport = SIMD2(Float(safeW), Float(safeH))
    self.clearColor = clearColor
    self.traceLaunch = traceLaunch
    self.traceHz = traceHz
    self.motionScene = MotionScene(capacity: 64, reducedMotion: reducedMotion)
    self.backend =
      backend
      ?? RenderBackendRegistry.makeBackend(
        RenderBackendRequest(
          width: safeW, height: safeH, clearColor: clearColor.simd,
          preferNativeGPU: preferNativeWebGPU
        )
      )
      ?? NullRenderPipelineBackend(width: safeW, height: safeH, clearColor: clearColor.simd)
    self.surfaceTarget = nil
    self.motionTrace = MotionTrace(
      launch: traceLaunch, width: Double(safeW), height: Double(safeH), hz: traceHz, scale: 1.0
    )
  }

  package var lastCommitID: UInt64 { latestCommitID }
  package var renderedFrameCount: UInt64 { frameCounter }
  package var trace: MotionTrace { motionTrace }
  package var hitEntries: [HitEntry] { sceneTree.hitEntries(viewport: viewport) }
  package var mountedMotionNodeCount: Int { motionScene.mountedCount }
  package var exitingMotionNodeCount: Int { motionScene.exitingCount }
  package var hasPendingMotionCompletions: Bool { motionScene.completionEventCount > 0 }
  package var adapterInfo: WebGPUAdapterInfo { backend.adapterInfo }
  package var lastFramePlan: GPUFramePlan { backend.lastFramePlan }
  package var lastSubmitTimings: GPUSubmitTimings { backend.lastSubmitTimings }
  package var glyphPageCount: Int { backend.glyphPageCount }
  package var imageCount: Int { backend.imageCount }
  package var lastEffectPayloads: [GPUEffectPayload] { encoder.effects.snapshotPayloads() }

  package var effectRegistry: EffectRegistry? {
    get { backend.effectRegistry }
    set {
      readbackSource.invalidateSurface()
      backend.effectRegistry = newValue
    }
  }

  package func presentedNode(for nodeID: NodeID) -> PresentedNode? {
    motionScene.presentedNode(id: nodeID.motionID)
  }

  package func presencePhase(for nodeID: NodeID) -> PresencePhase? {
    motionScene.phase(of: nodeID.motionID)
  }

  /// Drains accumulated `MotionCompletionEvent`s emitted by `MotionScene` since the last call.
  package func drainMotionCompletions() -> [MotionCompletionEvent] {
    motionScene.drainCompletionEvents()
  }

  @discardableResult
  package func setPointerPosition(_ position: SIMD2<Float>?, pressed: Bool = false) -> Bool {
    encoder.setPointerPosition(position, pressed: pressed)
  }

  package func resetTrace(hz: Double? = nil) {
    motionTrace = MotionTrace(
      launch: traceLaunch, width: Double(viewport.x), height: Double(viewport.y),
      hz: hz ?? traceHz, scale: Double(scale)
    )
  }

  /// Applies `commit` on `@RenderActor`, returning `false` without mutating state if an
  /// incremental delta commit's base commit ID no longer matches `latestCommitID`.
  package func applyIfMatchingBase(_ commit: consuming SceneCommit) -> Bool {
    if let baseID = commit.incrementalBaseCommitID, baseID != latestCommitID {
      return false
    }
    _ = apply(commit)
    return true
  }

  /// Applies a linearly transferred `SceneCommit`, reconciling `MotionScene`, scroll containers,
  /// glyph atlas resources, and retained node payloads on the dedicated render thread.
  @discardableResult
  package func apply(_ commit: consuming SceneCommit) -> UInt64 {
    let safeViewport = SceneCommit.sanitizeViewport(commit.viewport)
    let safeScale = SceneCommit.sanitizeScale(commit.scale)
    let safeTimestamp = SceneCommit.sanitizeTimestamp(
      commit.timestamp, fallback: lastTimestamp ?? 0.0
    )
    let isIncremental =
      commit.incrementalBaseCommitID.map { $0 == latestCommitID } ?? false

    applyDisplayPreferences(commit)
    latestCommitID = commit.commitID
    viewport = safeViewport
    scale = safeScale
    pendingLowerMs = commit.lowerMs
    pendingLayoutMs = commit.layoutMs

    syncMotionTraceHeaderIfNeeded()

    let incomingNodes = commit.nodes
    commit.nodes = []
    let incomingTargets = commit.targets
    commit.targets = []
    if isIncremental {
      sceneTree.applyIncrementalCommit(
        rootNodeID: commit.incrementalRootNodeID,
        nodes: incomingNodes,
        removedIDs: commit.removedNodeIDs,
        targets: incomingTargets,
        loopAttachments: commit.loopAttachments,
        animateInsertions: commit.animateInsertions,
        exitAnimation: commit.commitExitAnimation,
        completionTokens: commit.commitCompletionTokens,
        at: safeTimestamp,
        motionScene: &motionScene,
        scroll: scroll
      )
    } else {
      sceneTree.applyFullCommit(
        nodes: incomingNodes,
        hitEntries: commit.hitEntries,
        targets: incomingTargets,
        loopAttachments: commit.loopAttachments,
        animateInsertions: commit.animateInsertions,
        exitAnimation: commit.commitExitAnimation,
        completionTokens: commit.commitCompletionTokens,
        at: safeTimestamp,
        motionScene: &motionScene,
        scroll: scroll
      )
    }
    // Only after reconciliation do we know which exiting subtrees still use installed records.
    syncBackendResources(
      clearColor: commit.clearColor,
      glyphPages: commit.atlasGlyphPages,
      atlasRevision: commit.atlasRevision,
      imagePages: commit.atlasImagePages,
      outlineStore: commit.outlineStore,
      outlineStoreGeneration: commit.outlineStoreGeneration
    )
    return DedicatedThreadExecutor.currentThreadNumericID()
  }

  /// Advances `MotionScene` and `ScrollCoordinator` to `timestamp`, encodes GPU instances, submits
  /// them to `RenderPipelineBackend`, updates hit entries, and returns `FrameStats`.
  package func renderFrame(
    at timestamp: Double,
    recordTrace: Bool = false,
    readback: Bool = true
  ) throws(SerenaGPUError) -> FrameStats {
    let hadSurface = surfaceTarget != nil
    let composite = !hadSurface && encoder.chrome.layer == nil && encoder.chrome.publish != nil
    encoder.chrome.presenting = composite
    let prepared = prepareRenderFrame(at: timestamp, recordTrace: recordTrace)
    encoder.chrome.presenting = false
    if hadSurface { backend.invalidateDamage() }
    defer {
      if hadSurface { backend.invalidateDamage() }
      if surfaceResourcesHidden { backend.trimGPUResources(hidden: true) }
    }
    try Self.submitInstances(
      backend: backend, globals: prepared.globals, instances: encoder.instanceBuffer,
      effects: encoder.effects, readback: readback
    )
    if composite { encoder.chrome.publishRegions() }
    readbackSource = .offscreen
    return finishRenderFrame(prepared, recordTrace: recordTrace)
  }

  /// Performs top-to-bottom pixel-to-provenance picking at `point` (in logical points).
  package func pick(at point: SIMD2<Float>) -> PickResult {
    sceneTree.pick(at: point, viewport: viewport)
  }

  /// A field's independently panned text leaf may not be under the pointer. Snapshot its
  /// presentation with the pick so a render-only frame cannot change the coordinate space.
  package func pickPointer(
    at point: SIMD2<Float>, lastPosition: SIMD2<Float>?, pressed: Bool, includePresentation: Bool
  ) -> (PickResult, [HitEntry], needsPresent: Bool) {
    let redraw = setPointerPosition(lastPosition, pressed: pressed)
    return (pick(at: point), includePresentation ? hitEntries : [], redraw)
  }

  /// Exports recorded `MotionTrace` frames as motion-lint JSONL.
  package func exportTraceJSONL() -> String {
    motionTrace.toJSONL()
  }
}

extension RenderPipeline {
  // MARK: - Scroll Public API Delegation

  package func scrollOffset(for nodeID: NodeID) -> SIMD2<Double>? {
    scroll.scrollOffset(for: nodeID)
  }

  package func scrollGeometry(for nodeID: NodeID) -> ScrollGeometry? {
    scroll.scrollGeometry(for: nodeID)
  }

  package func allScrollGeometries() -> [NodeID: ScrollGeometry] {
    scroll.allScrollGeometries()
  }

  package func scrollBarOverlayState(for nodeID: NodeID) -> ScrollBarOverlayState? {
    scroll.scrollBarOverlayState(for: nodeID)
  }

  package nonisolated static func computeScrollBarThumb(
    containerRect rect: LayoutRect,
    contentSize: SIMD2<Double>,
    offset: SIMD2<Double>,
    axis: ScrollBarAxis,
    axisLock: ScrollAxisLock = .none,
    style: ScrollIndicatorStyle = .init()
  ) -> LayoutRect? {
    ScrollCoordinator.computeScrollBarThumb(
      containerRect: rect, contentSize: contentSize, offset: offset, axis: axis, axisLock: axisLock,
      style: style
    )
  }

  package func scroll(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    velocity: SIMD2<Double> = .zero
  ) {
    scroll.scroll(nodeID: nodeID, delta: delta, velocity: velocity)
  }

  package func fling(nodeID: NodeID, velocity: SIMD2<Double>) {
    scroll.fling(nodeID: nodeID, velocity: velocity)
  }

  package func setScrollOffset(
    for nodeID: NodeID,
    offset: SIMD2<Float>,
    animated: Bool = false
  ) {
    if scroll.setScrollOffset(
      for: nodeID, offset: offset, animated: animated, fallbackTimestamp: lastTimestamp ?? 0.0
    ) {
      backend.invalidateDamage()
    }
  }

  package func applyScrollSnap(for nodeID: NodeID, targetOffset: SIMD2<Float>) {
    if scroll.applyScrollSnap(
      for: nodeID, targetOffset: targetOffset, fallbackTimestamp: lastTimestamp ?? 0.0
    ) {
      backend.invalidateDamage()
    }
  }

  @discardableResult
  package func handleScrollGesture(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    phase: ScrollGesturePhase,
    momentumPhase: ScrollGestureMomentumPhase = .none,
    isPrecise: Bool, hasNativePhases: Bool = false,
    deferUntilPresented: Bool = false,
    timestamp: Double
  ) -> Bool {
    let changed = scroll.handleScrollGesture(
      nodeID: nodeID, delta: delta, phase: phase, momentumPhase: momentumPhase,
      isPrecise: isPrecise, hasNativePhases: hasNativePhases,
      hasAttachedSurface: hasAttachedSurface, timestamp: timestamp,
      fallbackTimestamp: lastTimestamp ?? 0.0
    )
    if changed && deferUntilPresented { scroll.awaitingScrollPresentation = true }
    if changed { backend.invalidateDamage() }
    return changed
  }

  package func markVirtualScrollSynced(nodeID: NodeID, offset: Double) {
    scroll.markVirtualScrollSynced(nodeID: nodeID, offset: offset)
  }

  package func virtualScrollSyncSnapshot(for nodeIDs: [NodeID]? = nil) -> [VirtualScrollSyncEntry] {
    scroll.virtualScrollSyncSnapshot(for: nodeIDs)
  }

  package var hasPendingVirtualScrollSync: Bool {
    hasPendingVirtualScrollSync(thresholds: [:])
  }

  package func hasPendingVirtualScrollSync(thresholds: [NodeID: Double]) -> Bool {
    scroll.hasPendingVirtualScrollSync(thresholds: thresholds, payloadsByID: sceneTree.payloadsByID)
  }

  package func scrollSnapKinematics(
    for nodeID: NodeID
  ) -> (offset: SIMD2<Double>, projectedOffset: SIMD2<Double>, velocity: SIMD2<Double>)? {
    scroll.scrollSnapKinematics(for: nodeID)
  }
}

extension RenderPipeline {
  // MARK: - Frame Preparation & Backend Resource Sync

  internal func prepareRenderFrame(
    at timestamp: Double,
    recordTrace: Bool
  ) -> PreparedRenderFrame {
    readbackSource = .unavailable
    let frameStart = FrameProfilerClock.now()
    let (safeTimestamp, dt) = advanceTimestamp(to: timestamp)
    _ = motionScene.tick(at: safeTimestamp)
    let exitedIDs = motionScene.drainExitedNodes()
    sceneTree.removeUnmountedNodes(exitedIDs, scroll: scroll)
    let activeScrollCount = scroll.step(dt: dt, now: safeTimestamp)

    sceneTree.nextHitsScratch.removeAll(keepingCapacity: true)
    var traceNodes: [PresentedNode] = []
    encoder.caretVisible = caretBlink.isVisible
    encoder.encode(
      sceneTree: sceneTree, motionScene: motionScene, scroll: scroll,
      viewport: viewport, scale: scale, timestamp: safeTimestamp,
      recordTrace: recordTrace, hits: &sceneTree.nextHitsScratch, traceNodes: &traceNodes
    )
    caretBlink.didEncode(hasCaret: encoder.hasCaret)
    swap(&sceneTree.latestHitEntries, &sceneTree.nextHitsScratch)
    sceneTree.hitEntriesNeedRebuild = false

    let globals = GlobalsUniform(viewport: offscreenPixelSize, splitTime: .zero)
    return PreparedRenderFrame(
      frameStart: frameStart,
      sceneEncodeMs: FrameProfilerClock.elapsedMs(since: frameStart),
      timestamp: safeTimestamp,
      activeScrollCount: activeScrollCount,
      exitedIDs: exitedIDs,
      traceNodes: traceNodes,
      globals: globals
    )
  }

  internal func finishRenderFrame(
    _ prepared: PreparedRenderFrame,
    recordTrace: Bool
  ) -> FrameStats {
    renderedCommitID = latestCommitID
    renderedScale = scale
    frameCounter &+= 1
    if recordTrace {
      motionTrace.recordFrame(
        at: prepared.timestamp, nodes: prepared.traceNodes, exited: prepared.exitedIDs
      )
    }
    recordFrameProfile(prepared: prepared)
    return buildFrameStats(
      timestamp: prepared.timestamp, activeScrollCount: prepared.activeScrollCount
    )
  }

  private static func submitInstances(
    backend: any RenderPipelineBackend,
    globals: GlobalsUniform,
    instances: borrowing UniqueArray<GPUInstance>,
    effects: EffectFrame,
    readback: Bool
  ) throws(SerenaGPUError) {
    if readback {
      try backend.submit(
        globals: globals, instances: instances.span, effects: effects
      )
    } else {
      try backend.submitWithoutReadback(
        globals: globals, instances: instances.span, effects: effects
      )
    }
  }

  /// Motion, scroll timers, shader payloads, and frame statistics share one monotonic clock.
  private func advanceTimestamp(to timestamp: Double) -> (now: Double, dt: Double) {
    let sample = SceneCommit.sanitizeTimestamp(timestamp, fallback: lastTimestamp ?? 0.0)
    let previous = lastTimestamp ?? sample
    let now = max(previous, sample)
    lastTimestamp = now
    return (now, min(now - previous, .greatestFiniteMagnitude))
  }

  private func buildFrameStats(timestamp: Double, activeScrollCount: Int) -> FrameStats {
    let plan = backend.lastFramePlan
    let damageRectCount: Int =
      switch plan.keptDraw {
      case .partial(let rects): rects.count
      case .whole: 1
      }
    let activeMotion = max(
      max(motionScene.store.activeTrackCount, motionScene.exitingCount),
      motionScene.hasActiveLoops ? 1 : 0
    )
    return FrameStats(
      frameIndex: frameCounter,
      timestamp: timestamp,
      commitID: latestCommitID,
      instanceCount: encoder.instanceBuffer.count,
      activeAnimations: activeMotion + activeScrollCount,
      renderThreadID: DedicatedThreadExecutor.currentThreadNumericID(),
      damageRectCount: damageRectCount,
      stagedBytes: plan.stagedBytes,
      wasWholeRedraw: plan.keptDraw.isWhole
    )
  }

  private func syncBackendResources(
    clearColor: Color,
    glyphPages: [GlyphPage],
    atlasRevision: UInt64,
    imagePages: [RGBA8Framebuffer]?,
    outlineStore: WindfoilOutlineStore?,
    outlineStoreGeneration: UInt64 = 0
  ) {
    backend.clearColor = clearColor.simd
    syncGlyphPages(glyphPages, atlasRevision: atlasRevision)
    syncImagePages(imagePages)
    let nextOutlineCount = outlineStore?.records.count ?? 0
    let generationChanged = outlineStoreGeneration != installedOutlineGeneration
    let releaseExitRecords =
      sceneTree.exitingNodeIDs.isEmpty
      && (backend.outlineStore?.records.count ?? 0) > installedOutlineCount
    if generationChanged || nextOutlineCount != installedOutlineCount || releaseExitRecords {
      readbackSource.invalidateSurface()
      backend.outlineStore = sceneTree.preservingExitOutlines(
        outlineStore, from: backend.outlineStore,
        stablePrefixCount: generationChanged ? 0 : min(installedOutlineCount, nextOutlineCount)
      )
      // Track the app-owned prefix only; appended exit records move when this prefix grows.
      installedOutlineCount = nextOutlineCount
      installedOutlineGeneration = outlineStoreGeneration
      backend.invalidateDamage()
    } else if outlineStore != nil && backend.outlineStore == nil {
      readbackSource.invalidateSurface()
      backend.outlineStore = outlineStore
    }
  }

  private func syncMotionTraceHeaderIfNeeded() {
    if motionTrace.frameCount == 0 {
      motionTrace = MotionTrace(
        launch: traceLaunch, width: Double(viewport.x), height: Double(viewport.y),
        hz: traceHz, scale: Double(scale)
      )
    }
  }

  private func syncGlyphPages(_ glyphPages: [GlyphPage], atlasRevision: UInt64) {
    if atlasRevision != 0 && atlasRevision == installedAtlasRevision { return }
    if atlasRevision != 0 && glyphPages.isEmpty { return }
    if atlasRevision == 0 && glyphPages == installedGlyphPages { return }
    readbackSource.invalidateSurface()
    if glyphPages.count < installedGlyphPages.count {
      installedGlyphPages.removeLast(installedGlyphPages.count - glyphPages.count)
      backend.truncateGlyphPages(to: glyphPages.count)
    }
    for idx in 0..<glyphPages.count {
      let page = glyphPages[idx]
      if idx < installedGlyphPages.count {
        if installedGlyphPages[idx] != page {
          backend.replaceGlyphPage(at: idx, page)
          installedGlyphPages[idx] = page
        }
      } else {
        _ = backend.registerGlyphPage(page)
        installedGlyphPages.append(page)
      }
    }
    installedAtlasRevision = atlasRevision
  }

  private func syncImagePages(_ imagePages: [RGBA8Framebuffer]?) {
    guard let imagePages else { return }
    if backend.imageCount > 0 { readbackSource.invalidateSurface() }
    if imagePages.count < backend.imageCount {
      backend.truncateImages(to: imagePages.count)
    }
    for idx in 0..<imagePages.count {
      let page = imagePages[idx]
      if idx < backend.imageCount {
        backend.replaceImage(at: idx, page)
      } else {
        _ = backend.registerImage(page)
      }
    }
  }
}
