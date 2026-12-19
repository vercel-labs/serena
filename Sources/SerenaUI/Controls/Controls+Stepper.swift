private import SerenaA11y
private import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Stepper

/// Increment/decrement control generic over `Label` and any `Strideable` value (as well as
/// callback-driven `onIncrement`/`onDecrement` initializers). Press and hold either arrow
/// to repeat that action, or move to the other arrow to reverse direction.
public struct Stepper<Label: View>: View {
  private typealias StepEvaluation = (
    formatted: String?,
    canDec: Bool,
    canInc: Bool,
    inc: @AppActor () -> Void,
    dec: @AppActor () -> Void
  )

  internal let labelView: Label
  private let inferredTitle: String?
  private let evaluator: @AppActor (Bool) -> StepEvaluation
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.isInForm) private var isInForm
  @State private var lastDirectionUp = true

  public init<V: Strideable & Sendable>(
    _ title: String,
    value: Binding<V>,
    in bounds: ClosedRange<V>,
    step: V.Stride = 1
  ) where Label == Text, V.Stride: Sendable {
    self.inferredTitle = title
    self.labelView = Text(title)
    self.evaluator = Self.makeStrideableEvaluator(value: value, bounds: bounds, step: step)
  }

  public init<V: Strideable & Sendable>(
    value: Binding<V>,
    in bounds: ClosedRange<V>,
    step: V.Stride = 1,
    @ViewBuilder label: () -> Label
  ) where V.Stride: Sendable {
    let built = label()
    self.inferredTitle = (built as? Text)?.content
    self.labelView = built
    self.evaluator = Self.makeStrideableEvaluator(value: value, bounds: bounds, step: step)
  }

  public init(
    onIncrement: (@AppActor () -> Void)?,
    onDecrement: (@AppActor () -> Void)?,
    @ViewBuilder label: () -> Label
  ) {
    let built = label()
    self.inferredTitle = (built as? Text)?.content
    self.labelView = built
    self.evaluator = { disabled in
      (
        formatted: nil,
        canDec: !disabled && onDecrement != nil,
        canInc: !disabled && onIncrement != nil,
        inc: { @AppActor in onIncrement?() },
        dec: { @AppActor in onDecrement?() }
      )
    }
  }

  public init(
    _ title: String,
    onIncrement: (@AppActor () -> Void)?,
    onDecrement: (@AppActor () -> Void)?
  ) where Label == Text {
    self.init(onIncrement: onIncrement, onDecrement: onDecrement) { Text(title) }
  }

  @AppActor
  public var body: some View {
    let disabled = !isEnabled
    let state = evaluator(disabled)
    let foreground = disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
    let increment = { @AppActor in adjust(up: true) }
    let decrement = { @AppActor in adjust(up: false) }
    let row = HStack(alignment: .center, spacing: theme.spacing.sm) {
      labelView.foregroundStyle(foreground)
      Spacer()
      if let formatted = state.formatted {
        Text(formatted)
          .font(theme.typography.callout)
          .foregroundStyle(foreground)
          .flexShrink(0)
      }
      StepperArrows(
        canIncrement: state.canInc, canDecrement: state.canDec,
        increment: increment, decrement: decrement
      )
    }
    let control =
      row
      .updatingStyle { patch in
        if isInForm {
          patch.layout.alignSelf = .stretch
          patch.assigned.insert(.alignSelf)
        }
      }
      .controlSemantics(
        role: .group, label: inferredTitle, value: state.formatted,
        disabled: disabled, focusable: !disabled
      )
      .updatingStyle { patch in
        guard !disabled else { return }
        patch.onIncrement = increment
        patch.onDecrement = decrement
        patch.onKeyDown = { key in
          switch key.code {
          case .arrowUp: increment()
          case .arrowDown: decrement()
          case .space: adjust(up: lastDirectionUp)
          default: return false
          }
          return true
        }
      }
    return AdjustableControl(content: control, part: .stepper)
  }

  @AppActor
  private func adjust(up: Bool) {
    let current = evaluator(false)
    guard up ? current.canInc : current.canDec else { return }
    if up != lastDirectionUp { lastDirectionUp = up }
    if up { current.inc() } else { current.dec() }
  }

  private static func makeStrideableEvaluator<V: Strideable & Sendable>(
    value: Binding<V>,
    bounds: ClosedRange<V>,
    step: V.Stride
  ) -> @AppActor (Bool) -> StepEvaluation where V.Stride: Sendable {
    if let dBinding = value as? Binding<Double>, let dBounds = bounds as? ClosedRange<Double>,
      let dStep = step as? Double
    {
      let safeBounds = ControlMath.sanitizeBounds(dBounds)
      let safeStep = ControlMath.sanitizeStep(dStep) ?? 1.0
      return makeFloatingEvaluator(binding: dBinding, bounds: safeBounds, step: safeStep)
    }
    if let fBinding = value as? Binding<Float>, let fBounds = bounds as? ClosedRange<Float>,
      let fStep = step as? Float
    {
      let safeBounds = ControlMath.sanitizeBounds(
        Double(fBounds.lowerBound)...Double(fBounds.upperBound)
      )
      let safeStep = ControlMath.sanitizeStep(Double(fStep)) ?? 1.0
      let proxy = Binding<Double>(
        get: { Double(fBinding.wrappedValue) },
        set: { fBinding.wrappedValue = Float($0) }
      )
      return makeFloatingEvaluator(binding: proxy, bounds: safeBounds, step: safeStep)
    }
    let safeStep: V.Stride = step > 0 ? step : 1
    return { disabled in
      let cur = min(max(value.wrappedValue, bounds.lowerBound), bounds.upperBound)
      let inc: @AppActor () -> Void = {
        let v = min(max(value.wrappedValue, bounds.lowerBound), bounds.upperBound)
        if Self.withinStep(v, bounds.upperBound, step: safeStep) {
          value.wrappedValue = bounds.upperBound
        } else {
          value.wrappedValue = v.advanced(by: safeStep)
        }
      }
      let dec: @AppActor () -> Void = {
        let v = min(max(value.wrappedValue, bounds.lowerBound), bounds.upperBound)
        if Self.withinStep(bounds.lowerBound, v, step: safeStep) {
          value.wrappedValue = bounds.lowerBound
        } else {
          value.wrappedValue = v.advanced(by: -safeStep)
        }
      }
      return (
        formatted: String(describing: cur),
        canDec: !disabled && cur > bounds.lowerBound,
        canInc: !disabled && cur < bounds.upperBound,
        inc: inc,
        dec: dec
      )
    }
  }

  private static func withinStep<V: Strideable>(_ low: V, _ high: V, step: V.Stride) -> Bool {
    // A full integer range can be wider than its signed Stride. The unsigned
    // difference of the ordered bit patterns represents that distance exactly.
    func reaches<I: FixedWidthInteger>(_ lower: I, _ count: Int) -> Bool {
      guard let upper = high as? I else { return false }
      let distance =
        I.Magnitude(truncatingIfNeeded: upper) &- I.Magnitude(truncatingIfNeeded: lower)
      return distance <= count
    }
    if let lower = low as? any FixedWidthInteger, let count = step as? Int {
      return reaches(lower, count)
    }
    return low.distance(to: high) <= step
  }

  private static func makeFloatingEvaluator(
    binding: Binding<Double>,
    bounds: ClosedRange<Double>,
    step: Double
  ) -> @AppActor (Bool) -> StepEvaluation {
    return { disabled in
      let cur = ControlMath.clampAndSnap(binding.wrappedValue, in: bounds, step: nil)
      let eps = min(step, bounds.upperBound - bounds.lowerBound) * 1e-6
      let adjust: @AppActor (Double) -> Void = { delta in
        let v = ControlMath.clampAndSnap(binding.wrappedValue, in: bounds, step: nil)
        binding.wrappedValue = ControlMath.clampAndSnap(v + delta, in: bounds, step: nil)
      }
      return (
        formatted: ControlMath.formatNumber(cur),
        canDec: !disabled && cur > bounds.lowerBound + eps,
        canInc: !disabled && cur < bounds.upperBound - eps,
        inc: { adjust(step) },
        dec: { adjust(-step) }
      )
    }
  }
}

private struct StepperArrows: PrimitiveView, ViewLowerable {
  let canIncrement: Bool
  let canDecrement: Bool
  let increment: @AppActor () -> Void
  let decrement: @AppActor () -> Void

  @AppActor
  func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let height = session.environment.controlSize.segmentHeight
    let width = (height * 5 / 6).rounded()
    let theme = session.environment.theme
    var patch = StylePatch()
    patch.layout.direction = .column
    patch.layout.width = .points(width)
    patch.layout.height = .points(height)
    patch.layout.flexShrink = 0
    patch.visual.background = theme.controlSurface(pressed: false)
    patch.visual.cornerRadius = width / 4
    patch.visual.clipToBounds = true
    if let overlayPatch { patch.formMerge(with: overlayPatch) }
    let group = session.resolvePath(path, key: patch.id)
    let buttons = [true, false].map { up in
      let buttonPath = group.child(up ? 0 : 1)
      let enabled = up ? canIncrement : canDecrement
      let pressed = enabled && session.pressedNodeID == buttonPath.nodeID
      let size = SIMD2(width, height / 2)
      var child = StylePatch(role: .button, label: up ? "Increment" : "Decrement")
      child.layout.width = .points(size.x)
      child.layout.height = .points(size.y)
      child.layout.flexShrink = 0
      child.visual.background = pressed ? theme.controlSurface(pressed: true) : .clear
      child.visual.canvasPrimitives = Self.arrow(
        up: up, enabled: enabled, size: size, theme: theme
      )
      child.disabled = !enabled
      child.focusable = false
      child.assigned.insert(.focusable)
      child.onPress = up ? increment : decrement
      var node = session.makeLeafNode(
        path: buttonPath, patch: child, text: nil, provenance: SourceProvenance()
      )
      node.action?.preservesFocusOnPress = true
      node.action?.segmentGroupID = group.nodeID
      node.action?.inputHandlers.repeatsPress = true
      return node
    }
    var node = session.makeContainerNode(
      path: group, patch: patch, provenance: SourceProvenance(), children: buttons
    )
    node.markControlFocusTarget()
    return [node]
  }

  private static func arrow(
    up: Bool, enabled: Bool, size: SIMD2<Float>, theme: Theme
  ) -> [CanvasPrimitive] {
    let ink = enabled ? theme.palette.foreground : theme.palette.foregroundSubtle
    let arm = size.x * 0.235
    let centerX = size.x / 2
    let y = size.y * (up ? 0.54 : 0.46)
    let dy = arm * (up ? 0.5 : -0.5)
    let tip = SIMD2(centerX, y - dy)
    let stroke = size.x * 0.09
    var shapes: [CanvasPrimitive] = [
      .line(from: SIMD2(centerX - arm, y + dy), to: tip, width: stroke, color: ink),
      .line(from: tip, to: SIMD2(centerX + arm, y + dy), width: stroke, color: ink),
    ]
    if up {
      shapes.append(
        .capsule(
          origin: SIMD2(3, size.y - 1), size: SIMD2(size.x - 6, 1),
          fill: theme.palette.foregroundSubtle.scaledOpacity(by: 0.55)
        )
      )
    }
    return shapes
  }
}
