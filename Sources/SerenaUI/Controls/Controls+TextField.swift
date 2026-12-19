private import SerenaA11y
internal import SerenaCore
private import SerenaEdit
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

/// Interactive text input wired to `SerenaEdit.TextEdit`, supporting SwiftUI `Binding<String>`
/// (backed by a `ViewStateStore`-retained `TextFieldController`), `@Environment(\.textFieldStyle)`,
/// `.onSubmit` / `.submitLabel`, horizontal/vertical axis, and additive `TextFieldController`
/// multi-cursor / undo-redo binding.
public struct TextField: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  internal enum Backing {
    case controller(TextFieldController, onChange: (@AppActor (String) -> Void)?)
    case binding(Binding<String>)
  }

  internal let label: String?
  internal let placeholder: String
  internal let axis: Axis
  internal let provenance: SourceProvenance
  internal let backing: Backing

  /// SwiftUI-aligned initializer backed by `Binding<String>` and a `ViewStateStore`-retained
  /// `TextFieldController` preserving cursor and selection state across rebuilds.
  public init(
    _ title: String,
    text: Binding<String>,
    prompt: Text? = nil,
    axis: Axis = .horizontal,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = title.isEmpty ? nil : title
    self.placeholder = prompt?.content ?? title
    self.axis = axis
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .binding(text)
  }

  /// Additive controller-backed initializer exposing multi-cursor selections and undo/redo.
  public init(
    _ label: String? = nil,
    controller: TextFieldController,
    placeholder: String = "",
    axis: Axis = .horizontal,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onChange: (@AppActor (String) -> Void)? = nil
  ) {
    self.label = label
    self.placeholder = placeholder
    self.axis = axis
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .controller(controller, onChange: onChange)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let fieldStyle = session.environment.textFieldStyle
    let submitLabel = session.environment.submitLabel
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true ? (overlayPatch?.disabled ?? false) : false
    let effectiveDisabled = explicitDisabled || !session.environment.isEnabled

    if let kind = fieldStyle.builtInKind {
      return lowerBuiltIn(
        kind: kind,
        disabled: effectiveDisabled,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    }

    let (outerOverlay, innerOverlay) = TextFieldOverlaySplitter.split(overlayPatch)
    let fixedInnerPath = path.child(tag: 0x2B, value: 0)
    let resolvedInnerPath = session.resolvePath(fixedInnerPath, key: innerOverlay?.id)
    let isFocused = session.focusedNodeID == SemanticNodeID(resolvedInnerPath.nodeID.rawValue)
    let plainInner = StyledInnerField(
      field: self,
      fixedPath: fixedInnerPath,
      innerOverlay: innerOverlay
    )
    let config = TextFieldStyleConfiguration(
      field: AnyView(plainInner),
      isFocused: isFocused,
      isDisabled: effectiveDisabled,
      submitLabel: submitLabel
    )
    return session.lowerFieldDecoration(
      fieldStyle.makeBody(configuration: config),
      path: path,
      overlayPatch: outerOverlay
    )
  }

  @AppActor
  private func lowerBuiltIn(
    kind: BuiltInTextFieldStyleKind,
    disabled: Bool,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let isMultiline = axis == .vertical
    var finalPatch = StylePatch.textField(
      kind: kind, theme: session.environment.theme, disabled: disabled,
      label: label ?? (placeholder.isEmpty ? nil : placeholder), isMultiline: isMultiline
    )
    if let overlayPatch { finalPatch.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: finalPatch.id)
    let nodeID = nodePath.nodeID
    if kind != .plain && session.focusedNodeID == SemanticNodeID(nodeID.rawValue) {
      finalPatch.visual.applyControlFocus(in: session.environment)
    }

    let (currentText, selectionRange, editBinding) = resolveEditState(
      nodePath: nodePath,
      extraOnChange: finalPatch.onTextChange,
      session: &session
    )
    finalPatch.value = currentText
    finalPatch.textSelection = selectionRange

    let textChild = makeTextChild(
      currentText: currentText,
      isMultiline: isMultiline,
      patch: finalPatch,
      path: nodePath.child(0),
      session: session
    )
    var node = session.makeContainerNode(
      path: nodePath,
      patch: finalPatch,
      provenance: provenance,
      children: [textChild]
    )
    if !disabled {
      let onSubmit: (@AppActor () -> Void)? =
        if !isMultiline, let submitAction = session.environment.submitAction {
          { submitAction() }
        } else {
          nil
        }
      session.attachTextEditBinding(
        editBinding,
        textNodeID: textChild.descriptor.id,
        isMultiline: isMultiline,
        isSecure: false,
        onSubmit: onSubmit,
        to: nodeID,
        into: &node
      )
    }
    return [node]
  }

  @AppActor
  private func makeTextChild(
    currentText: String,
    isMultiline: Bool,
    patch: StylePatch,
    path: StructuralPath,
    session: LoweringSession
  ) -> LoweredNode {
    let showingPlaceholder = currentText.isEmpty && !placeholder.isEmpty
    let displayString = showingPlaceholder ? placeholder : currentText
    var textStyle = session.editableTextStyle(
      patch: patch, showingPlaceholder: showingPlaceholder)
    textStyle.maxLines = isMultiline ? nil : 1
    var childPatch = StylePatch(role: .text, label: displayString)
    if isMultiline { childPatch.layout.alignSelf = .stretch }
    return session.makeLeafNode(
      path: path,
      patch: childPatch,
      text: (displayString, textStyle),
      provenance: provenance
    )
  }

  @AppActor
  private func resolveEditState(
    nodePath: StructuralPath,
    extraOnChange: (@AppActor (String) -> Void)?,
    session: inout LoweringSession
  ) -> (String, Range<Int>, TextEditBinding) {
    switch backing {
    case .controller(let controller, let onChange):
      let current = controller.edit
      let combinedChange: (@AppActor (String) -> Void)? =
        if onChange != nil || extraOnChange != nil {
          { updated in
            onChange?(updated)
            extraOnChange?(updated)
          }
        } else {
          nil
        }
      return (
        current.text,
        current.selection.range,
        .init(controller: controller, onChange: combinedChange)
      )
    case .binding(let textBinding):
      let external = textBinding.wrappedValue
      let statePath = nodePath.child(tag: 0x2A, value: 0)
      let controller = session.retainTextFieldController(
        at: statePath, externalText: external, nodeID: nodePath.nodeID
      )
      let current = controller.edit
      let combinedChange: @AppActor (String) -> Void = { updated in
        textBinding.wrappedValue = updated
        extraOnChange?(updated)
      }
      return (
        current.text,
        current.selection.range,
        .init(controller: controller, onChange: combinedChange)
      )
    }
  }
}

extension StylePatch {
  internal static func textField(
    kind: BuiltInTextFieldStyleKind, theme: Theme, disabled: Bool,
    label: String?, isMultiline: Bool = false
  ) -> Self {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = isMultiline ? .column : .row
    base.layout.alignItems = isMultiline ? .stretch : .center
    base.layout.minWidth = .points(160)
    base.layout.minHeight = .points(isMultiline ? 44 : 26)
    switch kind {
    case .automatic, .roundedBorder:
      let dark = theme.colorScheme == .dark
      let standard: Palette = dark ? .dark : .light
      let palette = theme.palette
      let level: Float = dark ? 42 / 255 : 235 / 255
      let surface: Color =
        dark && palette.surface == standard.surface
        ? .srgb(red: 23 / 255, green: 23 / 255, blue: 23 / 255) : palette.surface
      base.layout.padding = EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6)
      base.layout.border = .all(1)
      base.visual.background = disabled ? palette.surfaceSubtle : surface
      base.visual.cornerRadius = theme.radii.sm
      base.visual.borderWidth = 1
      base.visual.borderColor =
        palette.border == standard.border
        ? .srgb(red: level, green: level, blue: level) : palette.border
    case .plain:
      base.layout.padding = EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0)
    }
    base.role = isMultiline ? .multilineTextField : .textField
    base.label = label
    base.disabled = disabled
    base.focusable = !disabled
    return base
  }
}

// MARK: - Custom TextFieldStyle Helpers

internal enum TextFieldOverlaySplitter {
  private static let innerFields: StylePatchFields = [
    .id,
    .role,
    .label,
    .value,
    .description,
    .disabled,
    .focusable,
    .accessibilityTraits,
    .accessibilityIdentifier,
    .liveRegion,
    .textColor,
    .fontSize,
    .fontWeight,
    .foregroundStyle,
    .onTextChange,
    .onKeyDown,
  ]

  static func split(_ patch: StylePatch?) -> (outer: StylePatch?, inner: StylePatch?) {
    guard let patch, !patch.assigned.isEmpty else { return (nil, nil) }
    let innerMask = patch.assigned.intersection(innerFields)
    let outerMask = patch.assigned.subtracting(innerFields)

    var innerPatch: StylePatch?
    if !innerMask.isEmpty {
      var masked = patch
      masked.assigned = innerMask
      var clean = StylePatch()
      clean.formMerge(with: masked)
      innerPatch = clean
    }

    var outerPatch: StylePatch?
    if !outerMask.isEmpty {
      var masked = patch
      masked.assigned = outerMask
      var clean = StylePatch()
      clean.formMerge(with: masked)
      outerPatch = clean
    }

    return (outerPatch, innerPatch)
  }
}

extension LoweringSession {
  /// Keep the decoration boundary distinct from any other fields supplied by the style.
  internal mutating func lowerFieldDecoration<Decoration: View>(
    _ decoration: Decoration, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nodes = lowerView(decoration, path: path, overlayPatch: overlayPatch)
    for index in nodes.indices { nodes[index].markFieldDecoration() }
    return nodes
  }
}

internal struct StyledInnerField<Field: View>: PrimitiveView, ViewLowerable {
  let field: Field
  let fixedPath: StructuralPath
  let innerOverlay: StylePatch?

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let combined: StylePatch? =
      switch (overlayPatch, innerOverlay) {
      case (let stylePatch?, let callerPatch?): stylePatch.merged(with: callerPatch)
      case (nil, let callerPatch?): callerPatch
      case (let stylePatch?, nil): stylePatch
      case (nil, nil): nil
      }
    var scopedEnv = session.environment
    scopedEnv.textFieldStyle = .plainSingleton
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [EnvironmentValues.textFieldStyleKeyID],
      apply: { $0.textFieldStyle = .plainSingleton },
      body: { session in
        var nodes = session.lowerView(field, path: fixedPath, overlayPatch: combined)
        if nodes.count == 1 { nodes[0].markStyledEditor() }
        return nodes
      }
    )
  }
}
