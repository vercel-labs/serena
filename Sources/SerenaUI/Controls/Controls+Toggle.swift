private import SerenaA11y
internal import SerenaCore
private import SerenaLayout
public import SerenaMotion
internal import SerenaRuntime

/// Interactive binary control supporting `Binding<Bool>` and `@Environment(\.toggleStyle)`
/// (`.automatic`/`.switch`, `.checkbox`, `.button`, and custom `ToggleStyle`).
public struct Toggle<Label: View>: PrimitiveView, ViewLowerable {
  internal let isOn: Binding<Bool>
  internal let inferredLabel: String?
  internal let defaultMotion: MotionCurve
  internal let provenance: SourceProvenance
  internal let labelView: Label

  public init(
    isOn: Binding<Bool>,
    motion: MotionCurve = .spring(.snappy),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder label: () -> Label
  ) {
    self.isOn = isOn
    self.inferredLabel = nil
    self.defaultMotion = motion
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.labelView = label()
  }

  public init(
    _ title: String,
    isOn: Binding<Bool>,
    motion: MotionCurve = .spring(.snappy),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) where Label == Text {
    self.isOn = isOn
    self.inferredLabel = title
    self.defaultMotion = motion
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.labelView = Text(title, fileID: fileID, line: line, column: column)
  }

  public init(
    isOn: Binding<Bool>,
    motion: MotionCurve = .spring(.snappy),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) where Label == EmptyView {
    self.isOn = isOn
    self.inferredLabel = nil
    self.defaultMotion = motion
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.labelView = EmptyView()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let style = session.environment.toggleStyle
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true ? (overlayPatch?.disabled ?? false) : false
    let disabled = explicitDisabled || !session.environment.isEnabled
    let currentOn = isOn.wrappedValue

    switch style.builtInKind {
    case .automatic, .switch:
      return lowerSwitch(
        isOn: currentOn,
        disabled: disabled,
        theme: theme,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .checkbox:
      return lowerCheckbox(
        isOn: currentOn,
        disabled: disabled,
        theme: theme,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .button:
      return lowerButtonPill(
        isOn: currentOn,
        disabled: disabled,
        theme: theme,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case nil:
      var base = StylePatch()
      base.layout.display = .flex
      base.layout.direction = .row
      base.layout.alignItems = .center
      base.role = .group
      base.label = inferredLabel
      base.disabled = disabled
      if let overlayPatch { base.formMerge(with: overlayPatch) }
      let nodePath = session.resolvePath(path, key: base.id)
      let effectiveBinding = disabled ? Binding.constant(currentOn) : isOn
      let config = ToggleStyleConfiguration(label: AnyView(labelView), isOn: effectiveBinding)
      let children = session.withContainerDepth { session in
        session.lowerView(
          style.makeBody(configuration: config),
          path: nodePath.child(0),
          overlayPatch: nil
        )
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
  }

  @AppActor
  private func lowerSwitch(
    isOn currentOn: Bool,
    disabled: Bool,
    theme: Theme,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let isInForm = session.environment.isInForm
    let controlSize = session.environment.controlSize
    let explicitOverlayMotion = overlayPatch?.assigned.contains(.motion) == true
    let hasExplicitMotion = explicitOverlayMotion || defaultMotion != .spring(.snappy)
    let effectiveMotion =
      explicitOverlayMotion ? (overlayPatch?.motion ?? defaultMotion) : defaultMotion
    let switchMotion: MotionAnimationSpec =
      if explicitOverlayMotion, let overlaySpec = overlayPatch?.motionSpec {
        overlaySpec
      } else {
        MotionAnimationSpec(curve: effectiveMotion, animatesLayout: hasExplicitMotion)
      }
    let binding = self.isOn
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = .center
    base.layout.columnGap = theme.spacing.sm
    base.layout.rowGap = theme.spacing.sm
    if isInForm {
      base.layout.alignSelf = .stretch
    }
    base.motionSpec = switchMotion
    base.role = .switchControl
    base.label = inferredLabel
    base.value = currentOn ? "on" : "off"
    base.checked = currentOn
    base.disabled = disabled
    base.focusable = !disabled
    if !disabled { base.onPress = { binding.wrappedValue.toggle() } }
    if let overlayPatch { base.formMerge(with: overlayPatch) }

    let nodePath = session.resolvePath(path, key: base.id)
    let trackNode = makeTrackNode(
      isOn: currentOn, isInForm: isInForm, controlSize: controlSize,
      parentPath: nodePath, parentKey: base.id, theme: theme,
      motionSpec: switchMotion, session: &session
    )
    let fg = disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
    let labelMotion = hasExplicitMotion ? switchMotion : nil
    var children: [LoweredNode] = []
    if isInForm && Label.self != EmptyView.self {
      appendLabelChildren(
        to: &children, parentPath: nodePath, fgColor: fg,
        explicitMotionSpec: labelMotion, session: &session
      )
      var spacerPatch = StylePatch(role: .generic)
      spacerPatch.layout.flexGrow = 1
      spacerPatch.layout.flexShrink = 1
      children.append(
        session.makeLeafNode(
          path: nodePath.child(tag: 0x1F, value: 0), patch: spacerPatch,
          text: nil, provenance: provenance
        )
      )
      children.append(trackNode)
    } else {
      children.append(trackNode)
      appendLabelChildren(
        to: &children, parentPath: nodePath, fgColor: fg,
        explicitMotionSpec: labelMotion, session: &session
      )
    }
    return [
      session.makeContainerNode(
        path: nodePath, patch: base, provenance: provenance, children: children
      )
    ]
  }
}

extension Toggle {
  @AppActor
  fileprivate func lowerCheckbox(
    isOn currentOn: Bool,
    disabled: Bool,
    theme: Theme,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let s = session.environment.controlSize.choiceDiameter
    let binding = self.isOn
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = .center
    base.layout.columnGap = 5
    base.role = .checkbox
    base.label = inferredLabel
    base.value = currentOn ? "checked" : "unchecked"
    base.checked = currentOn
    base.disabled = disabled
    base.focusable = !disabled
    if !disabled { base.onPress = { binding.wrappedValue.toggle() } }
    if let overlayPatch { base.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: base.id)

    let fill = theme.choiceFill(
      selected: currentOn, pressed: !disabled && session.pressedNodeID == nodePath.nodeID,
      tint: session.environment.tintColor
    )
    var prims: [CanvasPrimitive] = [
      .rect(
        origin: .zero, size: SIMD2(s, s), fill: fill,
        cornerRadii: SIMD4(repeating: s * 0.3125)
      )
    ]
    if currentOn {
      let width = s * 0.14
      let joint = SIMD2(s * 0.42, s * 0.70)
      let mark = theme.controlMark
      prims.append(.line(from: SIMD2(s * 0.25, s * 0.51), to: joint, width: width, color: mark))
      prims.append(.line(from: joint, to: SIMD2(s * 0.74, s * 0.28), width: width, color: mark))
    }
    var boxPatch = StylePatch(role: .generic)
    boxPatch.layout.width = .points(s)
    boxPatch.layout.height = .points(s)
    boxPatch.layout.flexShrink = 0
    boxPatch.visual.cornerRadius = s * 0.3125
    boxPatch.visual.canvasPrimitives = prims
    boxPatch.visual.opacity = disabled ? 0.45 : 1
    var children = [
      session.makeLeafNode(
        path: nodePath.child(0), patch: boxPatch, text: nil, provenance: provenance
      )
    ]
    let fg = disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
    appendLabelChildren(to: &children, parentPath: nodePath, fgColor: fg, session: &session)
    var node = session.makeContainerNode(
      path: nodePath, patch: base, provenance: provenance, children: children)
    node.moveControlFocus(toChild: 0, in: session.environment)
    return [node]
  }

  @AppActor
  fileprivate func lowerButtonPill(
    isOn currentOn: Bool,
    disabled: Bool,
    theme: Theme,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let accent = session.environment.tintColor ?? theme.palette.accent
    let binding = self.isOn
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = .center
    base.layout.justifyContent = .center
    base.layout.padding = EdgeInsets(
      top: theme.spacing.xs,
      leading: theme.spacing.md,
      bottom: theme.spacing.xs,
      trailing: theme.spacing.md
    )
    base.visual.background =
      disabled
      ? theme.palette.surfaceSubtle : (currentOn ? accent : theme.palette.surfaceInteractive)
    base.visual.borderColor = currentOn ? accent : theme.palette.border
    base.visual.borderWidth = 1
    base.layout.border = .all(1)
    base.visual.cornerRadius = theme.radii.pill
    base.role = .button
    base.label = inferredLabel
    base.value = currentOn ? "on" : "off"
    base.checked = currentOn
    base.disabled = disabled
    base.focusable = !disabled
    if !disabled { base.onPress = { binding.wrappedValue.toggle() } }
    if let overlayPatch { base.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: base.id)
    let fg: Color =
      disabled
      ? theme.palette.foregroundSubtle
      : (currentOn ? theme.palette.foregroundOnAccent : theme.palette.foreground)
    var children: [LoweredNode] = []
    appendLabelChildren(to: &children, parentPath: nodePath, fgColor: fg, session: &session)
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
  fileprivate func appendLabelChildren(
    to children: inout [LoweredNode],
    parentPath: StructuralPath,
    fgColor: Color,
    explicitMotionSpec: MotionAnimationSpec? = nil,
    session: inout LoweringSession
  ) {
    guard Label.self != EmptyView.self else { return }
    var labelPatch = StylePatch()
    labelPatch.textColor = fgColor
    labelPatch.assigned.insert(.textColor)
    var lowered = session.withTextSelectionDisabled { session in
      session.withContainerDepth { session in
        session.lowerView(labelView, path: parentPath.child(1), overlayPatch: labelPatch)
      }
    }
    if let explicitMotionSpec {
      for idx in lowered.indices {
        ValueAnimationView<EmptyView, Int>.stampMotionSpec(
          explicitMotionSpec, overrideExisting: false, onto: &lowered[idx]
        )
      }
    }
    children.append(contentsOf: lowered)
  }

  private static func switchMetrics(
    isInForm: Bool,
    controlSize: ControlSize
  ) -> (trackW: Float, trackH: Float, knobSize: Float, inset: Float) {
    switch controlSize {
    case .mini:
      return (32, 18, 14, 2)
    case .small:
      return (38, 22, 18, 2)
    case .regular:
      return isInForm ? (38, 22, 18, 2) : (44, 26, 20, 3)
    case .large:
      return (52, 30, 24, 3)
    }
  }

  @AppActor
  fileprivate func makeTrackNode(
    isOn currentOn: Bool,
    isInForm: Bool,
    controlSize: ControlSize,
    parentPath: StructuralPath,
    parentKey: String?,
    theme: Theme,
    motionSpec switchMotion: MotionAnimationSpec,
    session: inout LoweringSession
  ) -> LoweredNode {
    let trackKey = parentKey.map { "\($0).track" }
    let knobKey = parentKey.map { "\($0).knob" }
    let trackPath = session.resolvePath(parentPath.child(0), key: trackKey)
    let knobPath = session.resolvePath(trackPath.child(0), key: knobKey)
    let m = Self.switchMetrics(isInForm: isInForm, controlSize: controlSize)
    let knobTravel = currentOn ? (m.trackW - m.inset * 2 - m.knobSize) : 0
    let paint = session.environment.switchAppearance.resolve(
      isOn: currentOn, theme: theme, in: session.environment
    )

    var knobPatch = StylePatch()
    knobPatch.id = knobKey
    knobPatch.layout.position = .absolute
    knobPatch.layout.insets = PositionInsets(top: m.inset, left: m.inset)
    knobPatch.layout.width = .points(m.knobSize)
    knobPatch.layout.height = .points(m.knobSize)
    knobPatch.visual.offset = SIMD2(knobTravel, 0)
    knobPatch.visual.background = paint.thumb
    knobPatch.visual.cornerRadius = m.knobSize * 0.5
    knobPatch.visual.shadowColor = paint.shadow.color
    knobPatch.visual.shadowSigma = paint.shadow.sigma
    knobPatch.visual.shadowOffset = paint.shadow.offset
    knobPatch.motionSpec = switchMotion
    knobPatch.role = .generic
    let knobNode = session.makeLeafNode(
      path: knobPath,
      patch: knobPatch,
      text: nil,
      provenance: provenance
    )

    var trackPatch = StylePatch()
    trackPatch.id = trackKey
    trackPatch.layout.display = .flex
    trackPatch.layout.width = .points(m.trackW)
    trackPatch.layout.height = .points(m.trackH)
    trackPatch.layout.flexShrink = 0
    trackPatch.visual.background = paint.track
    trackPatch.visual.borderColor = paint.outline
    trackPatch.visual.borderWidth = min(paint.width, m.inset)
    trackPatch.visual.cornerRadius = m.trackH * 0.5
    trackPatch.motionSpec = switchMotion
    trackPatch.role = .generic
    return session.makeContainerNode(
      path: trackPath,
      patch: trackPatch,
      provenance: provenance,
      children: [knobNode]
    )
  }
}
