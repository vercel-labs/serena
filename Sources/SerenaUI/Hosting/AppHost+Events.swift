public import SerenaA11y
package import SerenaCore
public import SerenaHostSPI
internal import SerenaRuntime

extension SerenaAppHost {
  private var keyboardRouter: KeyboardRouter {
    KeyboardRouter(
      tables: tables, gestureHost: pointerArena.gestureHost, textSelection: textSelection,
      session: session, subtreeCache: subtreeCache
    )
  }

  /// Routes a platform `HostEvent` to pointer hit-testing, `FocusStateMachine`, `TextEdit`, IME,
  /// scroll physics, or environment state.
  public func dispatch(_ event: HostEvent, at timestamp: Double? = nil) async throws {
    try await dispatch(event, at: timestamp, inDesktopBatch: false)
  }

  package func dispatch(
    _ event: HostEvent, at timestamp: Double?, inDesktopBatch: Bool
  ) async throws {
    let resolvedTime = resolveTimestamp(timestamp ?? Self.eventTimestamp(event))
    geometry.geometryReaderRetriesByNodeID.removeAll(keepingCapacity: true)
    pointerArena.help.dismissIfNeeded(for: event)
    switch event {
    case .fileDrop(let drop):
      await routeFileDrag(.init(position: drop.position, kinds: drop.kinds), action: .deliver(drop))
      notifyWakeNeeded()
    case .fileDropBegan(let token, let drag):
      await routeFileDrag(drag, action: .reserve(token))
      notifyWakeNeeded()
    case .fileDropResolved(let token, let drop):
      resolveFileDrop(token, drop: drop)
      notifyWakeNeeded()
    case .fileDragHover(let drag):
      await routeFileDrag(drag, action: .hover)
      notifyWakeNeeded()
    case .fileDragLeave:
      lifecycle.drag.cancel()
      notifyWakeNeeded()
    case .modifiersChanged(let flags):
      updateHeldModifiers(flags)
    case .pointer(let pointer):
      await dispatchPointer(pointer, at: resolvedTime, inDesktopBatch: inDesktopBatch)
      notifyWakeNeeded()
    case .key(let key):
      if handleSettingsShortcut(key) { return }
      if key.isDown { pointerArena.releaseMenuHover(actions: tables.actionsByNodeID) }
      let previousFocus = tables.focusState.focusedNodeID
      await keyboardRouter.handleKey(
        key, at: resolvedTime, clipboard: clipboard,
        serialize: serializeSelection, writeClipboard: { clipboard.write($0) },
        markHighlightChanged: {
          subtreeCache.tracker.markRootDirty()
          needsPresent = true
        },
        dispatchEscape: { handleWindowEscape(key, editing: $0) }
      )
      if key.isDown,
        [.tab, .arrowUp, .arrowDown, .arrowLeft, .arrowRight, .home, .end].contains(key.code)
      {
        await revealKeyboardFocus(after: previousFocus, inDesktopBatch: inDesktopBatch)
      }
      await reportTextSelection()
      notifyWakeNeeded()
    case .scroll(let scroll):
      try await dispatchScroll(scroll, at: resolvedTime, inDesktopBatch: inDesktopBatch)
    case .ime(let ime):
      keyboardRouter.handleIME(ime, at: resolvedTime)
      notifyWakeNeeded()
    case .nativeSurfaceFocused, .nativeSurfaceShortcut:
      dispatchNativeSurfaceInput(event)
    case .focusChange(let isWindowFocused):
      if !isWindowFocused {
        await handleWindowFocusLost(at: resolvedTime, inDesktopBatch: inDesktopBatch)
      }
      notifyWakeNeeded()
    case .magnify(let magnify):
      await handleMagnifyEvent(magnify, at: resolvedTime)
      onMagnify?(magnify)
      notifyWakeNeeded()
    default:
      dispatchWindowOrEnvironmentEvent(event)
    }
  }

  private func dispatchScroll(
    _ scroll: ScrollEvent, at resolvedTime: Double, inDesktopBatch: Bool
  ) async throws {
    let inline = inDesktopBatch ? false : !(await session.hasAttachedSurface)
    try await pointerArena.handleScroll(
      scroll, at: resolvedTime, renderInline: inline, tables: tables, session: session,
      subtreeCache: subtreeCache, markNeedsPresent: { needsPresent = true },
      refreshNativeSurfaces: { await refreshNativeSurfaceScrollPlacementsIfNeeded() }
    )
    // The desktop worker already owns the wake and drains changes after presentation.
    // Silent phase transitions still need delivery when there is no frame to present.
    if !inDesktopBatch || !needsPresent { await deliverScrollUpdates(presented: inline) }
    if !inDesktopBatch { notifyWakeNeeded() }
  }

  private func handleWindowFocusLost(at time: Double, inDesktopBatch: Bool) async {
    await cancelIndicatorInteraction(at: time, inDesktopBatch: inDesktopBatch)
    pointerArena.gestureHost.consumesNextTextCommit = false
    updateHeldModifiers([])
    lifecycle.drag.cancel()
    await pointerArena.handleWindowFocusLost(
      at: time, tables: tables, textSelection: textSelection,
      session: session, subtreeCache: subtreeCache, markNeedsPresent: { needsPresent = true }
    )
  }

  private func handleSettingsShortcut(_ key: KeyEvent) -> Bool {
    guard let onSettingsShortcut, key.isDown, !key.isRepeat,
      KeyboardShortcut(.comma).matches(key)
    else { return false }
    onSettingsShortcut()
    return true
  }

  private func handleWindowEscape(_ key: KeyEvent, editing: Bool) -> Bool {
    if dispatchEscapeToActivePresentation() { return true }
    guard let onSettingsEscape, !editing, !key.isRepeat, tables.focusState.activeScopeID == nil,
      !activePresentationEscapeHandlers.contains(where: { $0.isActiveModalBarrier?() == true })
    else { return false }
    onSettingsEscape()
    return true
  }

  private func dispatchNativeSurfaceInput(_ event: HostEvent) {
    switch event {
    case .nativeSurfaceFocused:
      pointerArena.gestureHost.consumesNextTextCommit = false
      if tables.focusState.focusedNodeID != nil {
        tables.stepFocus(
          .blur, session: session, subtreeCache: subtreeCache, textSelection: textSelection
        )
        notifyWakeNeeded()
      }
    case .nativeSurfaceShortcut(let key):
      _ = tables.visitWindowInput(session: session, subtreeCache: subtreeCache) { handlers in
        handlers.keys.contains { $0.handle(key, priority: .intercept, child: true) }
      }
      notifyWakeNeeded()
    default: break
    }
  }

  /// Controller-driven teardown can bypass the native close event.
  package func markWindowClosed() {
    pointerArena.help.dismiss()
    lifecycle.drag.cancel()
    isCloseRequested = true
  }

  private func resolveAppearance(_ scheme: ColorScheme) {
    let current = environment.theme
    if let themeResolver {
      setTheme(themeResolver(scheme, environment.increaseContrast))
    } else if current == .preset(for: current.colorScheme) {
      setTheme(.preset(for: scheme))
    } else {
      var custom = current
      custom.colorScheme = scheme
      setTheme(custom)
    }
  }

  private func dispatchWindowOrEnvironmentEvent(_ event: HostEvent) {
    switch event {
    case .resize(let width, let height):
      environment.viewportSize = SIMD2(
        width.isFinite ? max(width, 0) : 0,
        height.isFinite ? max(height, 0) : 0
      )
      subtreeCache.tracker.markRootDirty()
    case .scaleChange(let newScale):
      if newScale.isFinite && newScale > 0 {
        scale = min(max(newScale, 0.25), 16.0)
        subtreeCache.invalidateAll()
      }
    case .closeRequested:
      markWindowClosed()
      notifyWakeNeeded()
    case .themeChange(let hostTheme):
      resolveAppearance(ColorScheme(hostTheme))
    case .accessibilityDisplayChange(let incoming):
      let options = displayOverrides.effective(incoming, in: environment)
      let contrastChanged = environment.increaseContrast != options.increaseContrast
      let transparencyChanged = environment.reduceTransparency != options.reduceTransparency
      applySceneEnvironment { $0.applyDisplayOptions(options) }
      if contrastChanged { resolveAppearance(environment.colorScheme) }
      if transparencyChanged { onReduceTransparency?(options.reduceTransparency) }
    case .safeAreaChange(let insets):
      let sanitized = EnvironmentValues.sanitizeInsets(insets)
      if environment.safeAreaInsets != sanitized {
        environment.safeAreaInsets = sanitized
        subtreeCache.tracker.markRootDirty()
        notifyWakeNeeded()
      }
    case .liveResizeChange:
      break
    case .scenePhaseChange(let phase):
      if phase != .active {
        pointerArena.gestureHost.consumesNextTextCommit = false
        updateHeldModifiers([])
      }
      handleScenePhaseChange(phase)
    case .openURL(let urlString):
      _ = dispatchOpenURL(urlString)
    case .systemWake, .displaysDidWake:
      guard !isCloseRequested else { return }
      let kind: SystemWakeEvent = event == .systemWake ? .system : .displays
      for handler in activeWakeHandlers { handler(kind) }
      notifyWakeNeeded()
    case .nativeSurfaceFocused, .nativeSurfaceShortcut, .pointer, .key, .modifiersChanged,
      .scroll, .ime, .focusChange, .magnify, .fileDrop,
      .fileDragHover, .fileDragLeave, .fileDropBegan, .fileDropResolved:
      break
    }
  }

  /// Triggers an accessibility/agent `SemanticAction` on the node matching stable author `key`.
  @discardableResult
  public func invokeSemanticAction(
    _ action: SemanticAction,
    on key: String,
    value: String? = nil
  ) async -> Bool {
    guard let nodeID = tables.keyToNodeID[key] else { return false }
    return invokeSemanticAction(action, on: nodeID, value: value)
  }

  /// Triggers an accessibility/agent `SemanticAction` on `semanticID`.
  @discardableResult
  public func invokeSemanticAction(
    _ action: SemanticAction,
    on semanticID: SemanticNodeID,
    value: String? = nil
  ) async -> Bool {
    invokeSemanticAction(action, on: NodeID(semanticID.rawValue), value: value)
  }

  /// Keep validation and dispatch in a single AppActor turn for revision-guarded callers.
  @discardableResult
  package func invokeSemanticAction(
    _ action: SemanticAction,
    on nodeID: NodeID,
    value: String? = nil
  ) -> Bool {
    let semanticID = SemanticNodeID(nodeID.rawValue)
    guard semanticTree.node(for: semanticID) != nil else { return false }
    pointerArena.help.dismiss()
    if action == .blur {
      guard tables.focusState.focusedNodeID == semanticID else { return false }
      tables.stepFocus(
        .blur, session: session, subtreeCache: subtreeCache, textSelection: textSelection
      )
      notifyWakeNeeded()
      return true
    }
    if action == .scrollIntoView {
      let visible =
        semanticTree.isVisible(semanticID)
        && tables.isWithinActiveModalScope(
          semanticID, session: session, subtreeCache: subtreeCache
        )
      if visible { notifyWakeNeeded() }
      return visible
    }
    guard
      tables.isEffectivelyInteractive(semanticID, session: session, subtreeCache: subtreeCache)
    else { return false }
    geometry.geometryReaderRetriesByNodeID.removeAll(keepingCapacity: true)
    return tables.dispatchInteractiveSemanticAction(
      action,
      nodeID: nodeID,
      semanticID: semanticID,
      value: value,
      session: session,
      subtreeCache: subtreeCache,
      textSelection: textSelection,
      notifyWake: { notifyWakeNeeded() }
    )
  }

  internal func effectiveHits(from hits: [PickHit]) -> [PickHit] {
    tables.effectiveHits(from: hits, session: session, subtreeCache: subtreeCache)
  }

  private static func eventTimestamp(_ event: HostEvent) -> Double? {
    switch event {
    case .pointer(let p): return p.timestamp > 0 ? p.timestamp : nil
    case .key(let k): return k.timestamp > 0 ? k.timestamp : nil
    case .scroll(let s): return s.timestamp > 0 ? s.timestamp : nil
    default: return nil
    }
  }
}
