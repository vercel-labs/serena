internal import SerenaA11y
internal import SerenaCore
private import SerenaEdit
internal import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - SecureField

/// Single-line password input masking displayed and semantic values with `"•"` bullets while
/// blocking clipboard copy/cut shortcuts (`isSecure: true`).
public struct SecureField: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  private enum Backing {
    case controller(TextFieldController, onChange: (@AppActor (String) -> Void)?)
    case binding(Binding<String>)
  }

  internal let label: String?
  internal let placeholder: String
  internal let provenance: SourceProvenance
  private let backing: Backing

  public init(
    _ title: String,
    text: Binding<String>,
    prompt: Text? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = title.isEmpty ? nil : title
    self.placeholder = prompt?.content ?? title
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .binding(text)
  }

  public init(
    _ placeholder: String,
    controller: TextFieldController,
    label: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onChange: (@AppActor (String) -> Void)? = nil
  ) {
    self.label = label
    self.placeholder = placeholder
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
    var finalPatch = StylePatch.textField(
      kind: kind, theme: session.environment.theme, disabled: disabled,
      label: label ?? (placeholder.isEmpty ? nil : placeholder)
    )
    if let overlayPatch { finalPatch.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: finalPatch.id)
    let nodeID = nodePath.nodeID
    if kind != .plain && session.focusedNodeID == SemanticNodeID(nodeID.rawValue) {
      finalPatch.visual.applyControlFocus(in: session.environment)
    }

    let (secretText, editBinding) = resolveEditState(
      nodePath: nodePath,
      extraOnChange: finalPatch.onTextChange,
      session: &session
    )
    let masked = String(repeating: "•", count: secretText.count)

    finalPatch.value = masked
    finalPatch.textSelection = nil

    let textChild = makeMaskedChild(
      maskedText: masked,
      isEmptySecret: secretText.isEmpty,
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
        if let submitAction = session.environment.submitAction {
          { submitAction() }
        } else {
          nil
        }
      session.attachTextEditBinding(
        editBinding,
        textNodeID: textChild.descriptor.id,
        isMultiline: false,
        isSecure: true,
        onSubmit: onSubmit,
        to: nodeID,
        into: &node
      )
    }
    return [node]
  }

  @AppActor
  private func makeMaskedChild(
    maskedText: String,
    isEmptySecret: Bool,
    patch: StylePatch,
    path: StructuralPath,
    session: LoweringSession
  ) -> LoweredNode {
    let showingPlaceholder = isEmptySecret && !placeholder.isEmpty
    let displayText = showingPlaceholder ? placeholder : maskedText
    var textStyle = session.editableTextStyle(
      patch: patch, showingPlaceholder: showingPlaceholder)
    textStyle.maxLines = 1
    return session.makeLeafNode(
      path: path,
      patch: StylePatch(role: .text, label: displayText),
      text: (displayText, textStyle),
      provenance: provenance
    )
  }

  @AppActor
  private func resolveEditState(
    nodePath: StructuralPath,
    extraOnChange: (@AppActor (String) -> Void)?,
    session: inout LoweringSession
  ) -> (String, TextEditBinding) {
    switch backing {
    case .controller(let controller, let onChange):
      let current = controller.edit
      let combined: (@AppActor (String) -> Void)? =
        if onChange != nil || extraOnChange != nil {
          { updated in
            onChange?(updated)
            extraOnChange?(updated)
          }
        } else {
          nil
        }
      return (current.text, .init(controller: controller, onChange: combined))
    case .binding(let textBinding):
      let statePath = nodePath.child(tag: 0x2A, value: 0)
      let controller = session.retainTextFieldController(
        at: statePath,
        externalText: textBinding.wrappedValue,
        nodeID: nodePath.nodeID
      )
      let current = controller.edit
      let combined: @AppActor (String) -> Void = { updated in
        textBinding.wrappedValue = updated
        extraOnChange?(updated)
      }
      return (current.text, .init(controller: controller, onChange: combined))
    }
  }
}

// MARK: - Shared Internal Control Helpers

internal enum ControlMath {
  static func sanitizeBounds(_ raw: ClosedRange<Double>) -> ClosedRange<Double> {
    raw.lowerBound.isFinite && raw.upperBound.isFinite && (raw.upperBound - raw.lowerBound).isFinite
      ? raw : 0.0...1.0
  }

  static func sanitizeStep(_ raw: Double?) -> Double? {
    raw.flatMap { ($0.isFinite && $0 > 0.0) ? $0 : nil }
  }

  static func clampAndSnap(_ raw: Double, in b: ClosedRange<Double>, step: Double?) -> Double {
    guard !raw.isNaN else { return b.lowerBound == 0.0 ? 0.0 : b.lowerBound }
    let clamped = min(max(raw, b.lowerBound), b.upperBound)
    guard let step, step.isFinite, step > 0.0 else { return clamped == 0.0 ? 0.0 : clamped }
    let steps = ((clamped - b.lowerBound) / step).rounded()
    guard steps.isFinite else { return clamped == 0.0 ? 0.0 : clamped }
    let snapped = min(max(b.lowerBound + steps * step, b.lowerBound), b.upperBound)
    return snapped == 0.0 ? 0.0 : snapped
  }

  static func fraction(for value: Double, in b: ClosedRange<Double>) -> Float {
    let span = b.upperBound - b.lowerBound
    guard span.isFinite, span > 0.0, !value.isNaN else { return 0.0 }
    let clamped = min(max(value, b.lowerBound), b.upperBound)
    let ratio = (clamped - b.lowerBound) / span
    return ratio.isFinite ? Float(min(max(ratio, 0.0), 1.0)) : 0.0
  }

  static func formatNumber(_ value: Double) -> String {
    guard value.isFinite else { return "0" }
    let norm = value == 0.0 ? 0.0 : value
    let rounded = norm.rounded()
    if abs(norm - rounded) < 1e-6 && abs(rounded) < 1e12 { return String(Int64(rounded)) }
    var text = String((norm * 10_000.0).rounded() / 10_000.0)
    if text.contains(".") {
      while text.last == "0" { text.removeLast() }
      if text.last == "." { text.removeLast() }
    }
    return text
  }

  static func progressFraction(value: Double, total: Double) -> Float {
    guard !value.isNaN, total.isFinite, total > 0.0, value > 0.0 else { return 0.0 }
    if value >= total { return 1.0 }
    let r = value / total
    return r.isFinite ? Float(min(max(r, 0.0), 1.0)) : 1.0
  }

  static func sinCos(_ radians: Float) -> (sin: Float, cos: Float) {
    guard radians.isFinite else { return (0.0, 1.0) }
    let twoPi: Float = 6.28318530718
    let pi: Float = 3.14159265359
    let halfPi: Float = 1.57079632679
    var x = radians.truncatingRemainder(dividingBy: twoPi)
    if x > pi { x -= twoPi } else if x < -pi { x += twoPi }
    var sign: Float = 1.0
    if x > halfPi {
      x = pi - x
      sign = -1.0
    } else if x < -halfPi {
      x = -pi - x
      sign = -1.0
    }
    let x2 = x * x
    return (
      x * (1.0 + x2 * (-1.0 / 6.0 + x2 * (1.0 / 120.0 - x2 / 5040.0))),
      sign * (1.0 + x2 * (-0.5 + x2 * (1.0 / 24.0 - x2 / 720.0)))
    )
  }
}

extension View {
  internal func controlSemantics(
    role: SemanticRole,
    label: String? = nil,
    value: String? = nil,
    checked: Bool? = nil,
    disabled: Bool = false,
    focusable: Bool? = nil,
    onPress: (@AppActor () -> Void)? = nil
  ) -> StyledView {
    updatingStyle { patch in
      patch.role = role
      patch.disabled = disabled
      patch.assigned.formUnion([.role, .disabled])
      if let label {
        patch.label = label
        patch.assigned.insert(.label)
      }
      if let value {
        patch.value = value
        patch.assigned.insert(.value)
      }
      if let checked {
        patch.checked = checked
        patch.assigned.insert(.checked)
      }
      if let focusable {
        patch.focusable = focusable
        patch.assigned.insert(.focusable)
      }
      if let onPress {
        patch.onPress = onPress
        patch.assigned.insert(.onPress)
      }
    }
  }

  internal func optionSemantics(
    role: SemanticRole, label: String, selected: Bool, disabled: Bool,
    index: Int, count: Int,
    onPress: @escaping @AppActor () -> Void,
    onKeyDown: @escaping @AppActor (KeyEvent) -> Bool
  ) -> StyledView {
    controlSemantics(
      role: role,
      label: label,
      checked: selected,
      disabled: disabled,
      focusable: !disabled,
      onPress: disabled ? nil : onPress
    )
    .updatingStyle { patch in
      patch.setIndex = index
      patch.setSize = count
      patch.assigned.formUnion([.setIndex, .setSize])
      if !disabled { patch.onKeyDown = onKeyDown }
    }
  }
}
