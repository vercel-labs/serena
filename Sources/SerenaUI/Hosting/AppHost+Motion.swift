internal import SerenaA11y
internal import SerenaCore
internal import SerenaMotion
internal import SerenaRuntime

/// `@AppActor` collaborator owning pending animation completion callbacks and active keyframe
/// animator drivers for a `SerenaAppHost`.
@AppActor
internal final class MotionHostState {
  internal var pendingCompletions: [UInt64: @AppActor () -> Void] = [:]
  internal var activeKeyframeDrivers: [any KeyframeDriverHandle] = []

  internal var hasActiveKeyframes: Bool {
    activeKeyframeDrivers.contains { $0.isActive }
  }

  internal func registerCommitCompletions(
    txBoxes: [AnimationCompletionBox],
    activeTransaction: AnimationTransaction?,
    loweredCompletions: [(token: UInt64, callback: @AppActor () -> Void)]
  ) -> [UInt64] {
    var tokens: [UInt64] = []
    var seen: Set<UInt64> = []

    func register(token: UInt64, callback: @escaping @AppActor () -> Void) {
      guard token != 0, seen.insert(token).inserted else { return }
      pendingCompletions[token] = callback
      tokens.append(token)
    }

    for box in txBoxes { register(token: box.token, callback: box.callback) }
    if let activeBox = activeTransaction?.completionBox {
      activeBox.markAttached()
      register(token: activeBox.token, callback: activeBox.callback)
    }
    for entry in loweredCompletions { register(token: entry.token, callback: entry.callback) }
    return tokens
  }

  internal func drainCompletions(session: AppSession) async {
    let events = await session.drainMotionCompletions()
    guard !events.isEmpty else { return }
    for event in events {
      if let callback = pendingCompletions.removeValue(forKey: event.token) {
        callback()
      }
    }
  }

  internal func advanceActiveKeyframes(
    to timestamp: Double,
    tracker: SubtreeDirtyTracker
  ) -> Bool {
    guard !activeKeyframeDrivers.isEmpty else { return false }
    var needsAdvance = false
    var dirtySlots: [Int] = []
    var needsRootDirty = false
    for driver in activeKeyframeDrivers where driver.advance(to: timestamp) {
      needsAdvance = true
      if let slot = driver.ownerSubtreeSlot {
        dirtySlots.append(slot)
      } else {
        needsRootDirty = true
      }
    }
    guard needsAdvance else { return false }
    if needsRootDirty { tracker.markRootDirty() }
    for slot in dirtySlots { tracker.markSlotDirtyUnchecked(slot) }
    return true
  }
}

extension SerenaAppHost {
  internal func lowerForCommit(
    activeTransaction: AnimationTransaction?,
    slotTransactions: [Int: AnimationTransaction],
    at timestamp: Double,
    protectedStatePath: StructuralPath? = nil
  ) -> (LoweredNode, LoweredRootResult) {
    let result = evaluateAndLowerRoot(
      commitMode: true, slotTransactions: slotTransactions,
      currentTime: timestamp, protectedStatePath: protectedStatePath
    )
    var node = result.node
    if let activeTransaction {
      AnimationTransactionApplier.stamp(
        activeTransaction, reducedMotion: environment.reducedMotion, onto: &node
      )
    }
    return (node, result)
  }

  internal func evaluateAndLowerRoot(
    commitMode: Bool,
    slotTransactions: [Int: AnimationTransaction] = [:],
    currentTime: Double? = nil,
    snapshot: Bool = false,
    protectedStatePath: StructuralPath? = nil
  ) -> LoweredRootResult {
    let sessionRef = session
    let recorder = commitMode ? EnvironmentAccessRecorder() : nil
    let geometry = self.geometry
    func makeSession() -> LoweringSession {
      var lowering = LoweringSession(
        environment: environment,
        scale: scale,
        focusedNodeID: tables.effectiveFocusedNodeID,
        showsFocusRing: tables.showsFocusRing,
        pressedNodeID: pointerArena.displayedPressedNodeID(in: tables),
        cache: subtreeCache,
        isCommit: commitMode,
        accessRecorder: recorder,
        layoutRectLookup: { sessionRef.lastLayoutRect(for: $0) },
        activeSlotTransactions: slotTransactions,
        currentTime: currentTime ?? lastTimestamp
      )
      lowering.isSnapshot = snapshot
      lowering.visualRectLookup = { geometry.visualRect($0, session: sessionRef) }
      return lowering
    }
    var lowering = makeSession()
    var rootNode: LoweredNode
    var protectedPathWasVisited = false
    if commitMode {
      var probes = ScrollLayoutProgress()
      while true {
        let lowered = lowerTrackedRoot(in: &lowering)
        rootNode = wrapRootWithPresentations(lowered, lowering: &lowering)
        if snapshot { lowering.recordPreferenceGeometry(in: [rootNode]) }
        guard measureProposals(in: rootNode, lowering: &lowering, progress: &probes) else {
          break
        }
        var next = makeSession()
        next.measuredChanges = lowering.measuredChanges
        next.evaluatedSlots = lowering.evaluatedSlots
        next.collectedPostCommitCallbacks = lowering.collectedPostCommitCallbacks
        next.effects = lowering.effects
        lowering = next
      }
      subtreeCache.pruneUnvisited(keeping: lowering.visitedSubtreePaths)
      if let protectedStatePath {
        protectedPathWasVisited = lowering.visitedStatePaths.contains(protectedStatePath)
        lowering.visitedStatePaths.insert(protectedStatePath)
      }
      let reconciler = subtreeCache.nativeSurfaceReconciler
      subtreeCache.viewStateStore.pruneUnvisited(keeping: lowering.visitedStatePaths) { entry in
        PresentationPortalHelpers.enqueuePrunedDismissIfNeeded(entry, into: &lowering)
        NativeSurfaceLifecycleHelpers.dismantlePrunedEntryIfNeeded(entry, reconciler: reconciler)
      }
    } else {
      let lowered = EnvironmentValues.$current.withValue(environment) {
        EnvironmentValues.$activeRecorder.withValue(nil) {
          lowering.lowerView(root, path: .root, overlayPatch: nil)
        }
      }
      rootNode = wrapRootWithPresentations(lowered, lowering: &lowering)
    }
    return LoweredRootResult(
      node: rootNode, preferenceObservers: lowering.collectedPreferenceObservers,
      visitedPreferenceKeys: lowering.visitedPreferenceObserverKeys,
      presentationOverlays: lowering.collectedPresentationOverlays,
      presentationEscapeHandlers: lowering.collectedPresentationOverlays.map(\.escapeHandler),
      openURLHandlers: lowering.collectedOpenURLHandlers,
      wakeHandlers: lowering.collectedWakeHandlers,
      postCommitCallbacks: lowering.finalCallbacks,
      coordinateSpaces: lowering.collectedCoordinateSpaces,
      animationCompletions: lowering.finalAnimationCompletions,
      activeKeyframes: lowering.collectedActiveKeyframes,
      protectedPathWasVisited: protectedPathWasVisited
    )
  }

  private func lowerTrackedRoot(in lowering: inout LoweringSession) -> [LoweredNode] {
    let tracker = subtreeCache.tracker
    let generation = tracker.beginRootTracking()
    let observation = LoweringObservation()
    let nodes = EnvironmentValues.$current.withValue(environment) {
      EnvironmentValues.$activeRecorder.withValue(lowering.accessRecorder) {
        observation.track {
          lowering.lowerView(root, path: .root, overlayPatch: nil)
        } onChange: { [weak tracker] in
          tracker?.markRootDirty(expectedGeneration: generation)
        }
      }
    }
    tracker.finishTracking(slot: nil)
    // Nested access lists include descendant markers. Keep every retiring marker alive until
    // the new root is armed, so a child's cancellation cannot disarm its enclosing watch.
    subtreeCache.rootObservation = observation
    lowering.retiringObservations.removeAll()
    return nodes
  }

  /// Drains completed `MotionCompletionEvent`s from `@RenderActor` and invokes registered
  /// `withAnimation(_:completion:)` and `PhaseAnimator` callbacks on `@AppActor`.
  public func drainMotionCompletions() async {
    await motionState.drainCompletions(session: session)
  }

  package var hasActiveKeyframeAnimators: Bool {
    motionState.hasActiveKeyframes
  }

  @discardableResult
  package func stepActiveKeyframesIfNeeded(at timestamp: Double) async -> Bool {
    guard motionState.advanceActiveKeyframes(to: timestamp, tracker: subtreeCache.tracker) else {
      return false
    }
    _ = await commit(at: timestamp)
    return true
  }
}

extension SerenaAppHost {
  /// Resolve all geometry in the capture itself. Snapshot hosts never mount a live window
  /// or deliver appearance, task, preference observer, or post-commit callbacks.
  package func snapshotCommit() -> SceneCommit {
    let lowered = evaluateAndLowerRoot(commitMode: true, currentTime: 0, snapshot: true)
    return session.buildCommit(
      root: lowered.node.materializeDescriptor(), viewport: environment.viewportSize,
      scale: scale, at: 0, clearColor: .clear, animateInsertions: false
    )
  }
}
