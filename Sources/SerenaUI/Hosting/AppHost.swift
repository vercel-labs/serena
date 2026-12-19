private import Observation
public import SerenaA11y
public import SerenaCore
public import SerenaHostSPI
public import SerenaLayout
import SerenaMotion
public import SerenaRuntime
public import SerenaText

/// Re-exported alias for `SerenaRuntime.AppActor` so downstream modules importing `SerenaUI` can
/// annotate `@AppActor`-isolated APIs under `InternalImportsByDefault` across debug and WMO builds.
public typealias UIActor = AppActor

/// Owns view evaluation, subtree observation, and layout commits on `@AppActor`.
/// The host coordinates input, lifecycle, preferences, and native surfaces. It sends
/// committed scene changes to `@RenderActor` for presentation.
@AppActor
public final class SerenaAppHost<Root: View> {
  public var root: Root {
    didSet {
      invalidateAllSubtrees()
    }
  }
  package let session: AppSession
  public let clock: VirtualClock
  public internal(set) var environment: EnvironmentValues
  public internal(set) var scale: Float
  public internal(set) var isTransparent: Bool = false
  package var displayOverrides = SceneDisplayOverrides()
  package var themeResolver: (@Sendable (ColorScheme, Bool) -> Theme)?
  package var onReduceTransparency: (@Sendable (Bool) -> Void)?
  internal var opaqueBackdropTint: Color?
  public internal(set) var semanticTree: SemanticTree {
    get { tables.semanticTree(session: session, subtreeCache: subtreeCache) }
    set {
      tables.storedSemanticTree = newValue
      tables.semanticTreeNeedsRebuild = false
    }
  }
  public internal(set) var isCloseRequested: Bool = false
  package var onSettingsShortcut: (@AppActor () -> Void)?
  package var onSettingsEscape: (@AppActor () -> Void)?
  /// Lifetime identity independent of scene names, native handles, and inspector connections.
  package private(set) lazy var inspectionWindowID = String(
    UInt128.random(in: .min ... .max), radix: 16
  )
  private var commitsInFlight = 0
  package var hasPendingSemanticChanges: Bool { commitsInFlight > 0 || needsCommit }
  /// Commit classification (`full`, `delta`, or `remount`) of the most recent scene commit.
  package internal(set) var lastCommitKind: CommitKind = .full
  /// Whether render-side visual state (such as a `ScrollView` scroll offset) awaits presentation.
  public internal(set) var needsPresent: Bool = false
  /// Clipboard shared by editing shortcuts and the root environment.
  public var clipboard: any ClipboardStore {
    get { environment.clipboard }
    set {
      environment.clipboard = newValue
      invalidateAllSubtrees()
    }
  }
  package var nativeDropBridge: (any NativeDropBridge)?
  /// Optional callback invoked when OS file or text drops are dispatched to this host.
  public var onFileDrop: (@AppActor (FileDropEvent) -> Void)? {
    didSet { lifecycle.drag.windowObserverChanged() }
  }
  /// Optional callback invoked when pinch-to-zoom magnification events are dispatched to this host.
  public var onMagnify: (@AppActor (MagnifyEvent) -> Void)?
  /// Optional callback invoked when a deep link returns `.handled` and requests foreground focus.
  public var onBringToFrontRequested: (@AppActor () -> Void)?
  /// Outcome of the most recently dispatched incoming deep link on this host.
  public internal(set) var lastOpenURLResult: OpenURLAction.Result?

  // MARK: - Owned @AppActor Collaborators

  internal let subtreeCache = SubtreeCacheStore()
  internal let tables = CommitTableIndex()
  internal let lifecycle = LifecycleCoordinator()
  internal let geometry = GeometryPreferenceStore()
  internal let textSelection = TextSelectionCoordinator()
  internal let pointerArena = PointerArena()
  internal let nativeSurfaceState = NativeSurfaceHostState()
  internal let motionState = MotionHostState()
  internal let systemFontTaskStore = SystemFontTaskStore()
  private var fontObservation: FontRegistry.Observation?
  internal let defaultFontResolutionPolicy: FontResolutionPolicy

  internal var activePresentationEscapeHandlers: [PresentationEscapeHandler] = []
  internal var activeOpenURLHandlers: [CollectedOpenURLHandler] = []
  internal var activeWakeHandlers: [SystemWakeHandler] = []
  internal var pendingBringToFront: Bool = false
  internal var onWakeNeeded: (@Sendable () -> Void)?
  internal var lastTimestamp: Double = 0.0
  internal var pendingBackgroundStorageFlush: Bool = false

  deinit {
    lifecycle.cancelAll()
    systemFontTaskStore.cancelAll()
  }

  package init(
    root: Root,
    session: AppSession,
    viewport: SIMD2<Float> = SIMD2(800, 600),
    safeAreaInsets: EdgeInsets = .zero,
    scale: Float = 1.0,
    theme: Theme = .light,
    reducedMotion: Bool = false,
    clock: VirtualClock = VirtualClock(),
    fontResolutionPolicy: FontResolutionPolicy? = nil,
    systemFontCatalog: SystemFontCatalog? = nil,
    transparent: Bool = false,
    appStorageProvider: (any AppStorageProvider)? = nil
  ) {
    self.root = root
    self.session = session
    self.isTransparent = transparent
    if transparent { session.clearColor = .clear }
    if let systemFontCatalog { session.systemFontCatalog = systemFontCatalog }
    if let fontResolutionPolicy { session.fontResolutionPolicy = fontResolutionPolicy }
    self.defaultFontResolutionPolicy = session.fontResolutionPolicy
    self.clock = clock
    self.scale = (scale.isFinite && scale > 0) ? scale : 1.0
    var env = EnvironmentValues(
      theme: theme,
      colorScheme: theme.colorScheme,
      reducedMotion: reducedMotion,
      viewportSize: viewport,
      safeAreaInsets: safeAreaInsets
    )
    env.clipboard = MemoryClipboard()
    env.appStorageProvider = appStorageProvider ?? MemoryAppStorageProvider()
    self.environment = env
    textSelection.scrollHost = subtreeCache.scrollHost
    fontObservation = FontRegistry.observe { [weak self] in
      Task { @AppActor [weak self] in
        guard let self, self.session.syncRegisteredFonts() else { return }
        needsPresent = true
        subtreeCache.tracker.markRootDirty()
        onWakeNeeded?()
      }
    }
  }

  /// Convenience factory spinning up `AppSession` and `@RenderActor RenderPipeline` for `root`.
  public static func start(
    root: Root,
    width: Int = 800,
    height: Int = 600,
    safeAreaInsets: EdgeInsets = .zero,
    scale: Float = 1.0,
    theme: Theme = .light,
    reducedMotion: Bool = false,
    clock: VirtualClock = VirtualClock(),
    preferNativeWebGPU: Bool = false,
    glyphRenderMode: GlyphRenderMode = .atlasR8,
    traceLaunch: String = "serena",
    traceHz: Double = 120.0,
    fontResolutionPolicy: FontResolutionPolicy = .bundledOnly,
    systemFontCatalog: SystemFontCatalog = .shared,
    transparent: Bool = false,
    appStorageProvider: (any AppStorageProvider)? = nil
  ) async -> SerenaAppHost<Root> {
    let initialClear = transparent ? Color.clear : theme.palette.canvas
    let pipeline = await RenderPipeline(
      width: width,
      height: height,
      clearColor: initialClear,
      preferNativeWebGPU: preferNativeWebGPU,
      reducedMotion: reducedMotion,
      traceLaunch: traceLaunch,
      traceHz: traceHz
    )
    let session = AppSession(
      pipeline: pipeline,
      clearColor: initialClear,
      glyphRenderMode: glyphRenderMode,
      fontResolutionPolicy: fontResolutionPolicy,
      systemFontCatalog: systemFontCatalog
    )
    return SerenaAppHost(
      root: root,
      session: session,
      viewport: SIMD2(Float(max(width, 0)), Float(max(height, 0))),
      safeAreaInsets: safeAreaInsets,
      scale: scale,
      theme: theme,
      reducedMotion: reducedMotion,
      clock: clock,
      transparent: transparent,
      appStorageProvider: appStorageProvider
    )
  }

  package var pipeline: RenderPipeline { session.pipeline }
  public var focusedNodeID: SemanticNodeID? { tables.focusState.focusedNodeID }
  public var needsCommit: Bool { subtreeCache.tracker.hasAnyDirty }

  public func setClipboardText(_ text: String) {
    clipboard.write(.plainText(text))
  }

  public var selectedReadOnlyText: String? {
    textSelection.selectedReadOnlyText(
      orderedSelectableNodeIDs: tables.orderedSelectableTextNodeIDs,
      session: session
    )
  }

  package func consumeNeedsPresent() -> Bool {
    let pending = needsPresent
    needsPresent = false
    return pending
  }

  package var subtreeEvaluationCount: Int { subtreeCache.totalSubtreeEvaluations }

  package func evaluationCount(forSubtree id: String) -> Int {
    subtreeCache.evaluationCountByDebugID[id] ?? 0
  }

  public func invalidateAllSubtrees() {
    subtreeCache.invalidateAll()
  }

  public func setTheme(_ theme: Theme) {
    environment.theme = theme
    session.clearColor = windowClearColor
    subtreeCache.tracker.markRootDirty()
  }
}

// MARK: - Lowering, Commit, & Rendering

extension SerenaAppHost {
  package func lowerDescriptor() -> NodeDescriptor {
    let pending = subtreeCache.tracker.peekPendingTransactions()
    var lowered = evaluateAndLowerRoot(commitMode: false, slotTransactions: pending.bySlot).node
    if let tx = AnimationTransaction.current ?? pending.root {
      AnimationTransactionApplier.stamp(
        tx, reducedMotion: environment.reducedMotion, onto: &lowered
      )
    }
    return lowered.materializeDescriptor(canSkipSubtree: nil)
  }

  package func buildSceneCommit(at timestamp: Double? = nil) -> SceneCommit {
    var unusedRoot: LoweredNode?
    return buildSceneCommitInternal(at: timestamp, forPipeline: false, resyncRoot: &unusedRoot)
  }

  internal func buildSceneCommitInternal(
    at timestamp: Double? = nil,
    forPipeline: Bool,
    resyncRoot: inout LoweredNode?
  ) -> SceneCommit {
    let resolvedTime = resolveTimestamp(timestamp)
    pointerArena.help.advance(to: resolvedTime)
    pointerArena.gestureHost.repeatingPress.advance(to: resolvedTime)
    if session.syncRegisteredFonts() { subtreeCache.tracker.markRootDirty() }
    geometry.resetExternalRetriesIfNeeded(
      externalEpoch: subtreeCache.tracker.externalInvalidationEpoch
    )
    let scrollFlags = subtreeCache.tracker.consumeScrollDirtyFlags()
    let isScrollRemount = scrollFlags.isScrollOnly && session.commitCount > 0
    let preCommitFocus = tables.capturePreCommitFocusSnapshot(
      hadScrollDirty: scrollFlags.hadScrollDirty && session.commitCount > 0,
      session: session, subtreeCache: subtreeCache
    )
    let loweredFocus = tables.effectiveFocusedNodeID
    let outgoingEdit = tables.textEditBinding(for: loweredFocus)
    let loweredPressed = pointerArena.displayedPressedNodeID(in: tables)
    let pendingTx = subtreeCache.tracker.consumePendingTransactions()
    let activeTransaction = AnimationTransaction.current ?? pendingTx.root
    let (loweredRoot, loweredResult) = lowerForCommit(
      activeTransaction: activeTransaction, slotTransactions: pendingTx.bySlot,
      at: resolvedTime, protectedStatePath: preCommitFocus?.statePath
    )

    motionState.activeKeyframeDrivers = loweredResult.activeKeyframes
    let commitTokens = motionState.registerCommitCompletions(
      txBoxes: pendingTx.completions, activeTransaction: activeTransaction,
      loweredCompletions: loweredResult.animationCompletions
    )
    var matchedEntries: [(nodeID: NodeID, spec: MatchedGeometrySpec)] = []
    let tableSummary = tables.collect(
      from: loweredRoot, subtreeCache: subtreeCache, lifecycle: lifecycle, geometry: geometry,
      gestureHost: pointerArena.gestureHost, nativeSurfaceState: nativeSurfaceState,
      matchedEntries: &matchedEntries
    )
    let matchedFollowerLinks = buildMatchedGeometryFollowerLinks(from: matchedEntries)
    let liveNodeIDs = tables.cachedLiveNodeIDs
    pointerArena.gestureHost.coordinateSpaceNodeIDs = loweredResult.coordinateSpaces
    let protectedNode = tables.resolveProtectedNodeIDForCommit(
      preCommitFocus: preCommitFocus, liveNodeIDs: liveNodeIDs,
      protectedPathWasVisited: loweredResult.protectedPathWasVisited, subtreeCache: subtreeCache
    )
    pruneHostStateForCommit(liveNodeIDs: liveNodeIDs, preservingNodeID: protectedNode)

    let sessionRef = session
    let materializedRoot = loweredRoot.materializeDescriptor(
      canSkipSubtree: forPipeline ? { sessionRef.canReuseSubtree(nodeID: $0, token: $1) } : nil
    )
    var sceneCommit = buildSessionSceneCommit(
      root: materializedRoot, at: resolvedTime, forPipeline: forPipeline,
      isScrollRemount: isScrollRemount,
      commitExitAnimation: activeTransaction?.resolvedSpec(
        reducedMotion: environment.reducedMotion
      ),
      commitCompletionTokens: commitTokens, matchedGeometryLinks: matchedFollowerLinks
    )
    lastCommitKind = sceneCommit.kind
    tables.reconcileSemanticAndFocusAfterCommit(
      tableSummary: tableSummary, loweredFocus: loweredFocus, loweredPressed: loweredPressed,
      liveNodeIDs: liveNodeIDs, preCommitFocus: preCommitFocus, outgoingEdit: outgoingEdit,
      protectedPathWasVisited: loweredResult.protectedPathWasVisited,
      session: session, subtreeCache: subtreeCache, textSelection: textSelection
    )
    reconcilePostCommitSubsystems(
      liveNodeIDs: liveNodeIDs, loweredRoot: loweredRoot, loweredResult: loweredResult,
      matchedEntries: matchedEntries, matchedFollowerLinks: matchedFollowerLinks
    )
    sceneCommit.surfaceTransparent = isTransparent
    sceneCommit.reducedMotion = environment.reducedMotion
    sceneCommit.hasNativeChildren = nativeSurfacePlacements.contains { $0.isEffectivelyVisible }
    if forPipeline { resyncRoot = loweredRoot }
    return sceneCommit
  }

  private func reconcilePostCommitSubsystems(
    liveNodeIDs: Set<NodeID>,
    loweredRoot: LoweredNode,
    loweredResult: LoweredRootResult,
    matchedEntries: [(nodeID: NodeID, spec: MatchedGeometrySpec)],
    matchedFollowerLinks: [NodeID: MatchedGeometryFollowerLink]
  ) {
    geometry.indexTransforms(
      in: loweredRoot, reorderItems: pointerArena.gestureHost.reorderItemsByContainerID
    )
    if !geometry.hasScrollAncestors {
      geometry.reconcileGeometry(
        liveNodeIDs: liveNodeIDs, session: session, subtreeCache: subtreeCache
      )
    }
    subtreeCache.scrollHost.pruneLayouts(keeping: liveNodeIDs)
    reconcileMatchedGeometryAfterCommit(
      entries: matchedEntries, resolvedSameCommitLinks: matchedFollowerLinks
    )
    reconcileLifecycleAndBackgroundStorage(liveNodeIDs: liveNodeIDs)
    geometry.reconcilePreferences(from: loweredResult)
    reconcilePresentationsAfterCommit(from: loweredResult)
    reconcilePressAfterCommit()
    reconcileOSDragAfterCommit(in: loweredRoot)
    reconcileOpenURLHandlersAfterCommit(from: loweredResult)
    activeWakeHandlers = loweredResult.wakeHandlers
    reconcileNativeSurfacesAfterCommit(
      rootNode: loweredRoot, overlays: loweredResult.presentationOverlays
    )
    schedulePendingSystemFontLoads()
  }

  private func pruneHostStateForCommit(
    liveNodeIDs: Set<NodeID>,
    preservingNodeID: NodeID? = nil
  ) {
    subtreeCache.previouslyMountedNodeIDs = liveNodeIDs
    subtreeCache.pruneTextFieldStatePaths(keeping: liveNodeIDs, preserving: preservingNodeID)
    subtreeCache.pruneRetainedPickerMenuStates(keeping: liveNodeIDs)
    pointerArena.prune(keeping: liveNodeIDs, actions: tables.actionsByNodeID)
    subtreeCache.scrollHost.lastVirtualSyncTargetByNodeID =
      subtreeCache.scrollHost.lastVirtualSyncTargetByNodeID.filter { nodeID, target in
        guard liveNodeIDs.contains(nodeID),
          let record = tables.actionsByNodeID[nodeID],
          record.onVirtualScroll != nil
        else { return false }
        return record.virtualScrollBaseOffset == target
      }
    if case .active(let fieldNodeID, _, _, _) = textSelection.editableDragState,
      !liveNodeIDs.contains(fieldNodeID)
        || tables.actionsByNodeID[fieldNodeID]?.textEditBinding == nil
        || tables.actionsByNodeID[fieldNodeID]?.disabled == true
    {
      textSelection.editableDragState = .idle
    }
    textSelection.pruneReadOnlySelection(
      keeping: liveNodeIDs,
      orderedSelectableNodeIDs: tables.orderedSelectableTextNodeIDs,
      accentColor: environment.theme.palette.accent,
      session: session
    )
  }

  private func buildSessionSceneCommit(
    root: NodeDescriptor,
    at timestamp: Double,
    forPipeline: Bool,
    isScrollRemount: Bool,
    commitExitAnimation: MotionAnimationSpec?,
    commitCompletionTokens: [UInt64],
    matchedGeometryLinks: [NodeID: MatchedGeometryFollowerLink]
  ) -> SceneCommit {
    let effectiveClearColor = windowClearColor
    if forPipeline {
      let cache = subtreeCache
      return session.buildCommitForPipeline(
        root: root, viewport: environment.viewportSize, scale: scale, at: timestamp,
        clearColor: effectiveClearColor, commitExitAnimation: commitExitAnimation,
        commitCompletionTokens: commitCompletionTokens, matchedGeometryLinks: matchedGeometryLinks,
        isScrollRemount: isScrollRemount,
        expandSkippedSubtree: { _, token in
          cache.tablesByToken[token]?.rootNode.materializeDescriptor(canSkipSubtree: nil)
        }
      )
    }
    return session.buildCommit(
      root: root, viewport: environment.viewportSize, scale: scale, at: timestamp,
      clearColor: effectiveClearColor, commitExitAnimation: commitExitAnimation,
      commitCompletionTokens: commitCompletionTokens, matchedGeometryLinks: matchedGeometryLinks,
      isScrollRemount: isScrollRemount
    )
  }

  @discardableResult
  public func commit(at timestamp: Double? = nil) async -> UInt64 {
    // Lowering can clear dirty bits before the render actor accepts this commit.
    commitsInFlight += 1
    defer {
      commitsInFlight -= 1
      updateEditorGeometry()
    }
    let resolvedTime = resolveTimestamp(timestamp)
    var loweredRoot: LoweredNode?
    let sceneCommit = buildSceneCommitInternal(
      at: resolvedTime, forPipeline: true, resyncRoot: &loweredRoot
    )
    let commitID = sceneCommit.commitID
    if await session.pipeline.applyIfMatchingBase(sceneCommit) {
      session.markPipelineCommitApplied(commitID)
      await applyPendingProgrammaticScrollPositions()
      await finalizeNativeSurfacesAfterCommit(at: resolvedTime)
      if !motionState.pendingCompletions.isEmpty { await drainMotionCompletions() }
      return commitID
    }
    let fullRoot =
      loweredRoot?.materializeDescriptor(canSkipSubtree: nil) ?? NodeDescriptor(id: NodeID(1))
    var fullCommit = session.buildFullResyncCommit(root: fullRoot)
    fullCommit.surfaceTransparent = isTransparent
    fullCommit.reducedMotion = environment.reducedMotion
    fullCommit.hasNativeChildren = nativeSurfacePlacements.contains { $0.isEffectivelyVisible }
    let fullID = fullCommit.commitID
    lastCommitKind = fullCommit.kind
    await session.pipeline.apply(fullCommit)
    session.markPipelineCommitApplied(fullID)
    await applyPendingProgrammaticScrollPositions()
    await finalizeNativeSurfacesAfterCommit(at: resolvedTime)
    if !motionState.pendingCompletions.isEmpty { await drainMotionCompletions() }
    return fullID
  }

  @discardableResult
  public func commitAndRender(
    at timestamp: Double? = nil,
    recordTrace: Bool = false,
    readback: Bool = true
  ) async throws -> FrameStats {
    let resolvedTime = resolveTimestamp(timestamp)
    _ = await commit(at: resolvedTime)
    needsPresent = false
    let stats = try await session.pipeline.renderFrame(
      at: resolvedTime, recordTrace: recordTrace, readback: readback
    )
    if !motionState.pendingCompletions.isEmpty { await drainMotionCompletions() }
    await deliverScrollUpdates(presented: true)
    return stats
  }

  @discardableResult
  public func renderFrame(
    at timestamp: Double,
    recordTrace: Bool = false,
    readback: Bool = true
  ) async throws -> FrameStats {
    let resolvedTime = resolveTimestamp(timestamp)
    let showHelp = pointerArena.help.advance(to: resolvedTime)
    let repeated = pointerArena.gestureHost.repeatingPress.advance(to: resolvedTime)
    if !(await stepActiveKeyframesIfNeeded(at: resolvedTime)), showHelp || repeated {
      _ = await commit(at: resolvedTime)
    }
    needsPresent = false
    let stats = try await session.pipeline.renderFrame(
      at: resolvedTime, recordTrace: recordTrace, readback: readback
    )
    await refreshNativeSurfaceScrollPlacementsIfNeeded()
    if !motionState.pendingCompletions.isEmpty { await drainMotionCompletions() }
    await deliverScrollUpdates(presented: true)
    return stats
  }

  internal func resolveTimestamp(_ explicit: Double?) -> Double {
    if let explicit, explicit.isFinite {
      lastTimestamp = explicit
      return explicit
    }
    let clockTime = clock.now.seconds
    if clockTime.isFinite {
      lastTimestamp = max(lastTimestamp, clockTime)
      return lastTimestamp
    }
    return lastTimestamp
  }
}
