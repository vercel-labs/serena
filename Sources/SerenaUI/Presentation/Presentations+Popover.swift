internal import SerenaA11y
package import SerenaCore
internal import SerenaHostSPI
public import SerenaLayout
internal import SerenaMotion
internal import SerenaRuntime

// MARK: - Popover Anchor Types

/// Source rectangle used by `PopoverAttachmentAnchor.rect(_:)` relative to the modified anchor
/// view's committed layout bounds.
public enum AnchorRectSource: Sendable, Equatable, Hashable {
  case bounds
  case rect(LayoutRect)
}

/// Anchor attachment descriptor for `.popover(...)` positioning against the modified view's
/// committed `LayoutRect`.
public enum PopoverAttachmentAnchor: Sendable, Equatable, Hashable {
  case rect(AnchorRectSource)
  case point(UnitPoint)

  internal func resolvedAnchorRect(from bounds: LayoutRect) -> LayoutRect {
    switch self {
    case .rect(.bounds):
      return bounds
    case .rect(.rect(let sub)):
      let dx = sub.x.isFinite ? sub.x : 0
      let dy = sub.y.isFinite ? sub.y : 0
      let w = sub.width.isFinite ? max(sub.width, 0) : 0
      let h = sub.height.isFinite ? max(sub.height, 0) : 0
      return LayoutRect(x: bounds.x + dx, y: bounds.y + dy, width: w, height: h)
    case .point(let unit):
      return LayoutRect(
        x: bounds.x + bounds.width * unit.x,
        y: bounds.y + bounds.height * unit.y,
        width: 0,
        height: 0
      )
    }
  }
}

// MARK: - Popover Presentation Modifier

/// Auto-anchored declarative popover modifier that reads the modified view's committed `LayoutRect`
/// via `LoweringSession.previousLayoutRect(for:)` and resolves collision-aware viewport placement
/// through `AnchorGeometry.resolve`.
package struct PopoverModifierView<
  Base: View,
  PopoverContent: View
>: PrimitiveView, ViewLowerable {
  package let base: Base
  package let attachmentAnchor: PopoverAttachmentAnchor
  package let arrowEdge: Edge?
  package let provenance: SourceProvenance
  private let resolveActive: @AppActor () -> (identity: AnyHashable?, content: PopoverContent)?
  private let isCurrentlyPresented: @AppActor () -> Bool
  private let setDismissed: @AppActor () -> Void

  internal init(
    base: Base,
    isPresented: Binding<Bool>,
    attachmentAnchor: PopoverAttachmentAnchor,
    arrowEdge: Edge?,
    fileID: StaticString,
    line: UInt,
    column: UInt,
    content: @escaping @AppActor () -> PopoverContent
  ) {
    self.base = base
    self.attachmentAnchor = attachmentAnchor
    self.arrowEdge = arrowEdge
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.resolveActive = { isPresented.wrappedValue ? (nil, content()) : nil }
    self.isCurrentlyPresented = { isPresented.wrappedValue }
    self.setDismissed = { isPresented.wrappedValue = false }
  }

  internal init<Item: Identifiable & Sendable>(
    base: Base,
    item: Binding<Item?>,
    attachmentAnchor: PopoverAttachmentAnchor,
    arrowEdge: Edge?,
    fileID: StaticString,
    line: UInt,
    column: UInt,
    content: @escaping @AppActor (Item) -> PopoverContent
  ) {
    self.base = base
    self.attachmentAnchor = attachmentAnchor
    self.arrowEdge = arrowEdge
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.resolveActive = {
      guard let current = item.wrappedValue else { return nil }
      return (AnyHashable(current.id), content(current))
    }
    self.isCurrentlyPresented = { item.wrappedValue != nil }
    self.setDismissed = { item.wrappedValue = nil }
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let baseNodes = session.lowerView(base, path: path, overlayPatch: overlayPatch)
    guard let active = resolveActive() else {
      return baseNodes
    }

    let checkPresented = isCurrentlyPresented
    let clearPresented = setDismissed
    let dismissAction: @AppActor () -> Void = {
      guard checkPresented() else { return }
      clearPresented()
    }
    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let viewport = PresentationPortalHelpers.viewportRect(in: session)
    let fallbackAnchor = LayoutRect(
      x: viewport.width * 0.5,
      y: viewport.height * 0.5,
      width: 0,
      height: 0
    )
    let committedBounds =
      PresentationPortalHelpers.anchorBounds(for: baseNodes, in: session) ?? fallbackAnchor
    let effectiveAnchor = attachmentAnchor.resolvedAnchorRect(from: committedBounds)

    let insertIndex = session.collectedPresentationOverlays.count
    let overlayNode = lowerPopoverOverlay(
      active: active,
      anchorRect: effectiveAnchor,
      anchorKey: anchorKey,
      viewport: viewport,
      dismiss: dismissAction,
      path: path.child(tag: 0x52, value: 1),
      in: &session
    )
    let entry = PresentationOverlayEntry(
      node: overlayNode,
      escapeHandler: PresentationEscapeHandler(
        onEscape: {
          guard checkPresented() else { return false }
          dismissAction()
          return true
        }
      ),
      popoverAnchor: baseNodes.first?.semantic.id
    )
    session.collectedPresentationOverlays.insert(entry, at: insertIndex)
    return baseNodes
  }

  @AppActor
  private func lowerPopoverOverlay(
    active: (identity: AnyHashable?, content: PopoverContent),
    anchorRect: LayoutRect,
    anchorKey: String?,
    viewport: LayoutRect,
    dismiss: @escaping @AppActor () -> Void,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let theme = session.environment.theme
    let prefix = anchorKey.map { "\($0).popover" } ?? "popover"
    let envDismiss = DismissAction(dismiss)
    var scopedEnv = session.environment
    scopedEnv.dismiss = envDismiss
    scopedEnv.navigationStackContext = nil
    let navKeyID = EnvironmentKeyID.custom(ObjectIdentifier(NavigationStackContextKey.self))

    let panelPath = path.child(tag: 0x52, value: 4)
    let baseContentPath = path.child(tag: 0x52, value: 3)
    let contentPath =
      active.identity.map { baseContentPath.child(id: $0) } ?? baseContentPath
    let contentNodes = session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [.dismiss, navKeyID],
      apply: { env in
        env.dismiss = envDismiss
        env.navigationStackContext = nil
      },
      body: { s in
        s.withContainerDepth { inner in
          inner.withParentStackAxis(.vertical) { inner in
            inner.lowerView(active.content, path: contentPath, overlayPatch: nil)
          }
        }
      }
    )

    let maxW = max(viewport.width - 16, 120)
    let maxH = max(viewport.height - 16, 80)
    let resolvedPanelPath = session.resolvePath(panelPath, key: prefix)
    let resolved = resolvePopoverPlacement(
      contentNodes: contentNodes,
      panelNodeID: resolvedPanelPath.nodeID,
      anchorRect: anchorRect,
      viewport: viewport,
      maxW: maxW,
      maxH: maxH,
      theme: theme,
      in: session
    )
    var backdrop = PresentationPortalHelpers.makeBackdropNode(
      path: path.child(tag: 0x52, value: 2),
      key: "\(prefix).backdrop",
      color: .clear,
      dismissOnPrimary: true,
      onDismiss: dismiss,
      provenance: provenance,
      in: session
    )
    // Keep the current focus owner until dismissal can return it to the anchor.
    backdrop.action?.preservesFocusOnPress = true
    let panel = makePopoverPanel(
      path: resolvedPanelPath,
      key: prefix,
      origin: SIMD2(resolved.rect.x, resolved.rect.y),
      maxW: maxW,
      maxH: maxH,
      theme: theme,
      children: contentNodes,
      in: session
    )
    return PresentationPortalHelpers.makeFloatingOverlayRoot(
      path: path,
      key: "\(prefix).overlay",
      viewport: viewport,
      children: [backdrop, panel],
      provenance: provenance,
      in: session
    )
  }

  @AppActor
  private func resolvePopoverPlacement(
    contentNodes: [LoweredNode],
    panelNodeID: NodeID,
    anchorRect: LayoutRect,
    viewport: LayoutRect,
    maxW: Float,
    maxH: Float,
    theme: Theme,
    in session: LoweringSession
  ) -> ResolvedAnchorRect {
    let pad = theme.spacing.md * 2 + 2
    let estimatedSize = PresentationPortalHelpers.estimateContentSize(
      nodes: contentNodes,
      paddingH: pad,
      paddingV: pad,
      defaultWidth: min(max(anchorRect.width, 200), maxW),
      defaultHeight: 88,
      maxWidth: maxW,
      maxHeight: maxH
    )
    let measured = session.previousLayoutRect(for: panelNodeID)
    let panelSize: SIMD2<Float> =
      if let measured, measured.width > 0, measured.height > 0 {
        SIMD2(measured.width, measured.height)
      } else {
        estimatedSize
      }
    return AnchorGeometry.resolve(
      anchor: anchorRect,
      contentSize: panelSize,
      viewport: viewport,
      placement: resolvedPlacement,
      offset: 6,
      margin: 8
    )
  }

  private var resolvedPlacement: AnchorPlacement {
    switch arrowEdge {
    case .top: .topCenter
    case .bottom, .none: .bottomCenter
    case .leading: .leadingCenter
    case .trailing: .trailingCenter
    }
  }

  @AppActor
  private func makePopoverPanel(
    path: StructuralPath,
    key: String,
    origin: SIMD2<Float>,
    maxW: Float,
    maxH: Float,
    theme: Theme,
    children: [LoweredNode],
    in session: LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch(role: .dialog, label: "Popover")
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.position = .absolute
    patch.layout.insets = PositionInsets(top: origin.y, left: origin.x)
    patch.layout.padding = .all(theme.spacing.md)
    patch.layout.border = .all(1)
    patch.layout.minWidth = .points(min(140, maxW))
    patch.layout.maxWidth = .points(maxW)
    patch.layout.maxHeight = .points(maxH)
    patch.layout.flexShrink = 0
    patch.visual = NodeVisual(
      background: theme.palette.surfaceElevated,
      borderColor: theme.palette.border,
      borderWidth: 1,
      cornerRadii: SIMD4(repeating: theme.radii.md),
      layerIsolation: true,
      shadow: .init(
        color: theme.elevation.md.color,
        sigma: theme.elevation.md.sigma,
        offset: theme.elevation.md.offset
      )
    )
    patch.id = key
    patch.focusable = false
    patch.onPointer = { _, _ in }
    patch.onPress = {}
    if !session.environment.reducedMotion {
      patch.transition = Transition(
        opacity: 0.72, enterCurve: .easeOut(duration: 0.09), exitCurve: .easeOut(duration: 0.07)
      )
      patch.assigned.insert(.transition)
    }
    patch.assigned.formUnion([
      .display, .direction, .alignItems, .position, .insets, .padding, .borderLayout, .minWidth,
      .maxWidth, .maxHeight, .flexShrink, .background, .border, .cornerRadii, .shadow,
      .layerIsolation, .id, .role, .label, .focusable, .onPointer, .onPress,
    ])
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: children
    )
  }
}

extension View {
  /// Presents an auto-anchored floating popover positioned via `AnchorGeometry.resolve` against
  /// this view's committed `LayoutRect`, with Escape, outside-click, and `@Environment(\.dismiss)`
  /// dismissal.
  public func popover<Content: View>(
    isPresented: Binding<Bool>,
    attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
    arrowEdge: Edge? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) -> some View {
    PopoverModifierView(
      base: self,
      isPresented: isPresented,
      attachmentAnchor: attachmentAnchor,
      arrowEdge: arrowEdge,
      fileID: fileID,
      line: line,
      column: column,
      content: content
    )
  }

  /// Presents an auto-anchored floating popover backed by an optional `Identifiable` item binding.
  public func popover<Item: Identifiable & Sendable, Content: View>(
    item: Binding<Item?>,
    attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
    arrowEdge: Edge? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor (Item) -> Content
  ) -> some View {
    PopoverModifierView(
      base: self,
      item: item,
      attachmentAnchor: attachmentAnchor,
      arrowEdge: arrowEdge,
      fileID: fileID,
      line: line,
      column: column,
      content: content
    )
  }
}
