public import Observation
private import SerenaA11y
internal import SerenaCore
public import SerenaEdit
private import SerenaLayout
public import SerenaRuntime
private import SerenaText

// MARK: - Button

/// Interactive push button wired to focus navigation, pointer clicks, semantic `.press`,
/// `@Environment(\.buttonStyle)`, `@Environment(\.buttonSizing)`, and `ButtonRole`.
public struct Button<Label: View>: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  internal let role: ButtonRole?
  internal let inferredLabel: String?
  internal let provenance: SourceProvenance
  internal let labelView: Label
  internal let action: @AppActor () -> Void

  public init(
    role: ButtonRole? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    action: @escaping @AppActor () -> Void,
    @ViewBuilder label: () -> Label
  ) {
    self.role = role
    self.inferredLabel = nil
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.labelView = label()
    self.action = action
  }

  public init(
    _ title: String,
    role: ButtonRole? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    action: @escaping @AppActor () -> Void
  ) where Label == Text {
    self.role = role
    self.inferredLabel = title
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.labelView = Text(title, fileID: fileID, line: line, column: column)
    self.action = action
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let style = session.environment.buttonStyle
    let sizing = session.environment.buttonSizing
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true ? (overlayPatch?.disabled ?? false) : false
    let effectiveDisabled = explicitDisabled || !session.environment.isEnabled

    if let kind = style.builtInKind {
      return lowerBuiltIn(
        kind: kind,
        sizing: sizing,
        theme: theme,
        disabled: effectiveDisabled,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    }
    return lowerCustomStyle(
      style: style,
      sizing: sizing,
      disabled: effectiveDisabled,
      in: &session,
      path: path,
      overlayPatch: overlayPatch
    )
  }

  @AppActor
  private func lowerBuiltIn(
    kind: BuiltInButtonStyleKind,
    sizing: ButtonSizing,
    theme: Theme,
    disabled: Bool,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let accent =
      role == .destructive
      ? theme.palette.danger : (session.environment.tintColor ?? theme.palette.accent)
    let glass = kind.glass(accent: accent, disabled: disabled)
    let shape = kind.borderShape(in: session.environment)
    var base = makeBuiltInBasePatch(
      kind: kind,
      glass: glass,
      shape: shape,
      sizing: sizing,
      theme: theme,
      accent: accent,
      disabled: disabled,
      session: session
    )
    if let overlayPatch { base.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: base.id)
    let isPressed = session.pressedNodeID == nodePath.nodeID
    var report: GeometryReaderReport?
    if let shape {
      report = shape.outline.apply(shape, to: &base, nodeID: nodePath.nodeID, session: session)
    }
    if glass?.isInteractive == true {
      Glass.applyPressFeedback(to: &base, nodeID: nodePath.nodeID, children: [], session: session)
    } else if isPressed && !disabled && !base.assigned.contains(.opacity) {
      base.visual.opacity = 0.85
    }

    let defaultFG = kind.labelColor(
      role: role, theme: theme, accent: accent, tint: session.environment.tintColor,
      disabled: disabled)
    // A foreground modifier outside buttonStyle reaches the control through its environment.
    let foreground =
      base.foregroundStyle
      ?? (glass != nil && !disabled ? session.environment.foregroundStyle : nil)
    let resolvedFG =
      foreground?.resolve(in: session.environment).primaryColor ?? base.textColor ?? defaultFG
    let children = lowerLabelChildren(
      nodePath: nodePath,
      resolvedFG: resolvedFG,
      in: &session
    )
    var node = session.makeContainerNode(
      path: nodePath, patch: base, provenance: provenance, children: children)
    node.geometryReaderReport = report
    return [node]
  }

  @AppActor
  private func lowerCustomStyle(
    style: AnyButtonStyle,
    sizing: ButtonSizing,
    disabled: Bool,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = .center
    base.layout.justifyContent = .center
    applySizing(sizing, to: &base, session: session)
    base.role = .button
    base.label = inferredLabel
    base.disabled = disabled
    base.focusable = !disabled
    base.onPress = disabled ? nil : action
    if let overlayPatch { base.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: base.id)
    let isPressed = !disabled && session.pressedNodeID == nodePath.nodeID
    let config = ButtonStyleConfiguration(
      label: AnyView(labelView),
      role: role,
      isPressed: isPressed
    )
    let bodyView = style.makeBody(configuration: config)
    let children = session.withTextSelectionDisabled { session in
      session.withContainerDepth { session in
        session.lowerView(bodyView, path: nodePath.child(0), overlayPatch: nil)
      }
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: base,
        provenance: provenance,
        children: children
      )
    ]
  }

  @AppActor
  private func makeBuiltInBasePatch(
    kind: BuiltInButtonStyleKind,
    glass: Glass?,
    shape: ButtonBorderShape?,
    sizing: ButtonSizing,
    theme: Theme,
    accent: Color,
    disabled: Bool,
    session: LoweringSession
  ) -> StylePatch {
    var base =
      glass?.makeGlassPatch(
        in: session.environment, shape: shape?.outline.kind ?? .capsule) ?? StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = .center
    base.layout.justifyContent = .center
    let hPad: Float = sizing == .fitted ? theme.spacing.sm : theme.spacing.lg
    if shape == .circle { base.layout.aspectRatio = 1 }
    switch kind {
    case .glass, .glassProminent:
      base.layout.padding = kind.glassPadding(
        spacing: theme.spacing, size: session.environment.controlSize, sizing: sizing,
        isCircle: shape == .circle)
    case .automatic, .borderedProminent:
      base.layout.padding = EdgeInsets(
        top: theme.spacing.sm, leading: hPad, bottom: theme.spacing.sm, trailing: hPad
      )
      base.visual.background = disabled ? theme.palette.surfaceSubtle : accent
      base.visual.cornerRadius = theme.radii.md
    case .bordered:
      base.layout.padding = EdgeInsets(
        top: theme.spacing.sm, leading: hPad, bottom: theme.spacing.sm, trailing: hPad
      )
      base.visual.background =
        disabled
        ? theme.palette.surfaceSubtle
        : (role == .destructive
          ? theme.palette.danger.scaledOpacity(by: 0.14) : theme.palette.surfaceInteractive)
      base.visual.borderColor = role == .destructive ? theme.palette.danger : theme.palette.border
      base.visual.borderWidth = 1
      base.layout.border = .all(1)
      base.visual.cornerRadius = theme.radii.md
    case .borderless:
      base.layout.padding = EdgeInsets(
        top: theme.spacing.xs, leading: theme.spacing.sm,
        bottom: theme.spacing.xs, trailing: theme.spacing.sm
      )
      base.visual.background = .clear
    case .plain:
      base.visual.background = .clear
    }
    applySizing(sizing, to: &base, session: session)
    base.role = .button
    base.label = inferredLabel
    base.disabled = disabled
    base.focusable = !disabled
    base.onPress = disabled ? nil : action
    return base
  }

  @AppActor
  private func applySizing(
    _ sizing: ButtonSizing,
    to patch: inout StylePatch,
    session: LoweringSession
  ) {
    guard sizing == .flexible else { return }
    patch.expandWidth = true
    patch.assigned.insert(.expandWidth)
    StyledView.resolveExpansion(in: &patch, session: session)
    patch.expandWidth = false
    patch.assigned.remove(.expandWidth)
  }

  @AppActor
  private func lowerLabelChildren(
    nodePath: StructuralPath,
    resolvedFG: Color,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    if inferredLabel != nil {
      var textPatch = StylePatch()
      textPatch.textColor = resolvedFG
      textPatch.assigned.insert(.textColor)
      return session.withTextSelectionDisabled { session in
        session.withContainerDepth { session in
          session.lowerView(labelView, path: nodePath.child(0), overlayPatch: textPatch)
        }
      }
    }
    var scopedEnv = session.environment
    scopedEnv.foregroundStyle = AnyShapeStyle(resolvedFG)
    scopedEnv.textSelectionEnabled = false
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [.foregroundStyle, EnvironmentValues.textSelectionEnabledKeyID],
      apply: {
        $0.foregroundStyle = AnyShapeStyle(resolvedFG)
        $0.textSelectionEnabled = false
      },
      body: { session in
        session.withContainerDepth { session in
          session.lowerView(labelView, path: nodePath.child(0), overlayPatch: nil)
        }
      }
    )
  }
}

extension BuiltInButtonStyleKind {
  internal func labelColor(
    role: ButtonRole?,
    theme: Theme,
    accent: Color,
    tint: Color?,
    disabled: Bool
  ) -> Color {
    if disabled { return theme.palette.foregroundSubtle }
    switch self {
    case .glass:
      return role == .destructive ? theme.palette.danger : (tint ?? theme.palette.foreground)
    case .glassProminent:
      let foreground = theme.palette.foregroundOnAccent
      if foreground.contrastRatio(against: accent) >= 4.5 { return foreground }
      return accent.relativeLuminance > 0.18 ? .black : .white
    case .automatic, .borderedProminent:
      return theme.palette.foregroundOnAccent
    case .bordered:
      return role == .destructive ? theme.palette.danger : theme.palette.foreground
    case .borderless:
      return accent
    case .plain:
      return role == .destructive ? theme.palette.danger : theme.palette.foreground
    }
  }
}

extension LoweringSession {
  @AppActor
  internal mutating func withTextSelectionDisabled<R>(
    _ body: (inout LoweringSession) -> R
  ) -> R {
    guard environment.textSelectionEnabled else {
      return body(&self)
    }
    var scopedEnv = environment
    scopedEnv.textSelectionEnabled = false
    return withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [EnvironmentValues.textSelectionEnabledKeyID],
      apply: { $0.textSelectionEnabled = false },
      body: body
    )
  }
}

// MARK: - TextFieldController

/// `@AppActor @Observable` controller wrapping `SerenaEdit.TextEdit` for `TextField`,
/// `SecureField`, and `TextEditor` multi-cursor editing, undo/redo, and `Binding` retention.
@AppActor
@Observable
public final class TextFieldController {
  @ObservationIgnored private var _edit: TextEdit
  @ObservationIgnored internal var editorGeometry: EditorGeometry?
  @ObservationIgnored internal private(set) var platformResetID: UInt64 = 0

  public init(text: String = "") { self._edit = TextEdit(text: text) }
  public init(edit: TextEdit) {
    self._edit = edit
    self.platformResetID = edit.platformResetID
  }

  internal func syncExternalTextSilently(_ newText: String) {
    guard !_edit.committedText.utf8.elementsEqual(newText.utf8) else { return }
    var updated = TextEdit(text: newText)
    if _edit.isComposing {
      updated.resetIMEComposition()
      platformResetID = updated.platformResetID
    }
    updated.setCaret(min(_edit.selection.head, newText.utf8.count))
    _edit = updated
  }

  public var edit: TextEdit {
    get {
      access(keyPath: \.edit)
      return _edit
    }
    set { commitEdit(newValue) }
  }

  public var text: String {
    access(keyPath: \.text)
    return _edit.text
  }

  public var selection: TextSelection {
    access(keyPath: \.selection)
    return _edit.selection
  }

  public var selections: [TextSelection] {
    access(keyPath: \.selection)
    return _edit.selections
  }

  public var canUndo: Bool {
    access(keyPath: \.canUndo)
    return _edit.canUndo
  }

  public var canRedo: Bool {
    access(keyPath: \.canRedo)
    return _edit.canRedo
  }

  public func apply(_ command: EditCommand, timestamp: Duration? = nil) {
    var updated = _edit
    updated.apply(command, timestamp: timestamp)
    commitEdit(updated)
  }

  public func setText(_ newText: String, timestamp: Duration? = nil) {
    var updated = _edit
    updated.apply(.selectAll, timestamp: timestamp)
    updated.apply(.insertText(newText), timestamp: timestamp)
    commitEdit(updated)
  }

  private func commitEdit(_ newValue: TextEdit) {
    let previous = _edit
    guard newValue != previous else { return }
    let textChanged = !newValue.text.utf8.elementsEqual(previous.text.utf8)
    let selectionChanged = newValue.selectionSet != previous.selectionSet
    let undoChanged = newValue.canUndo != previous.canUndo
    let redoChanged = newValue.canRedo != previous.canRedo

    if textChanged { _$observationRegistrar.willSet(self, keyPath: \.text) }
    if selectionChanged { _$observationRegistrar.willSet(self, keyPath: \.selection) }
    if undoChanged { _$observationRegistrar.willSet(self, keyPath: \.canUndo) }
    if redoChanged { _$observationRegistrar.willSet(self, keyPath: \.canRedo) }
    _$observationRegistrar.willSet(self, keyPath: \.edit)

    // Keep a pending native discard alive when replacing the complete document in one turn.
    platformResetID = max(platformResetID, newValue.platformResetID)
    _edit = newValue

    _$observationRegistrar.didSet(self, keyPath: \.edit)
    if redoChanged { _$observationRegistrar.didSet(self, keyPath: \.canRedo) }
    if undoChanged { _$observationRegistrar.didSet(self, keyPath: \.canUndo) }
    if selectionChanged { _$observationRegistrar.didSet(self, keyPath: \.selection) }
    if textChanged { _$observationRegistrar.didSet(self, keyPath: \.text) }
  }
}
