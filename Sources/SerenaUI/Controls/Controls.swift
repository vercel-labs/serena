private import SerenaA11y
public import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Slider

/// Interactive continuous or stepped horizontal slider generic over any `BinaryFloatingPoint`,
/// supporting optional `label`, `minimumValueLabel`/`maximumValueLabel`, visual tick marks,
/// `onEditingChanged` drag lifecycle, keyboard/semantic adjustment, and lock-free `Live<Float>`.
public struct Slider<Label: View, ValueLabel: View>: View {
  private let doubleBinding: Binding<Double>
  private let inBindingPrecision: @Sendable (Double) -> Double
  internal let bounds: ClosedRange<Double>
  internal let step: Double?
  internal let ticks: [Double]
  internal let liveProgress: Live<Float>?
  internal let onEditingChanged: @AppActor (Bool) -> Void
  internal let labelView: Label
  internal let minimumValueLabel: ValueLabel
  internal let maximumValueLabel: ValueLabel
  private let inferredLabel: String?
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.controlSize) private var controlSize
  @Environment(\.isInForm) private var isInForm

  public init<V: BinaryFloatingPoint & Sendable>(
    value: Binding<V>,
    in bounds: ClosedRange<V> = 0...1,
    step: V.Stride? = nil,
    ticks: [V] = [],
    liveProgress: Live<Float>? = nil,
    onEditingChanged: @escaping @AppActor (Bool) -> Void = { _ in },
    @ViewBuilder label: () -> Label,
    @ViewBuilder minimumValueLabel: () -> ValueLabel,
    @ViewBuilder maximumValueLabel: () -> ValueLabel
  ) where V.Stride: BinaryFloatingPoint {
    let doubleBounds = ControlMath.sanitizeBounds(
      Double(bounds.lowerBound)...Double(bounds.upperBound)
    )
    self.doubleBinding = Binding<Double>(
      get: { Double(value.wrappedValue) },
      set: { value.wrappedValue = V($0) }
    )
    self.inBindingPrecision = { Double(V($0)) }
    self.bounds = doubleBounds
    self.step = ControlMath.sanitizeStep(step.map { Double($0) })
    self.ticks = ticks.compactMap { raw in
      let d = Double(raw)
      return (d.isFinite && d >= doubleBounds.lowerBound && d <= doubleBounds.upperBound) ? d : nil
    }.sorted()
    self.liveProgress = liveProgress
    self.onEditingChanged = onEditingChanged
    let builtLabel = label()
    self.labelView = builtLabel
    self.inferredLabel = (builtLabel as? Text)?.content
    self.minimumValueLabel = minimumValueLabel()
    self.maximumValueLabel = maximumValueLabel()
  }

  public init<V: BinaryFloatingPoint & Sendable>(
    value: Binding<V>,
    in bounds: ClosedRange<V> = 0...1,
    step: V.Stride? = nil,
    ticks: [V] = [],
    liveProgress: Live<Float>? = nil,
    onEditingChanged: @escaping @AppActor (Bool) -> Void = { _ in },
    @ViewBuilder label: () -> Label
  ) where V.Stride: BinaryFloatingPoint, ValueLabel == EmptyView {
    self.init(
      value: value,
      in: bounds,
      step: step,
      ticks: ticks,
      liveProgress: liveProgress,
      onEditingChanged: onEditingChanged,
      label: label,
      minimumValueLabel: { EmptyView() },
      maximumValueLabel: { EmptyView() }
    )
  }

  public init<V: BinaryFloatingPoint & Sendable>(
    value: Binding<V>,
    in bounds: ClosedRange<V> = 0...1,
    step: V.Stride? = nil,
    ticks: [V] = [],
    liveProgress: Live<Float>? = nil,
    onEditingChanged: @escaping @AppActor (Bool) -> Void = { _ in }
  ) where V.Stride: BinaryFloatingPoint, Label == EmptyView, ValueLabel == EmptyView {
    self.init(
      value: value,
      in: bounds,
      step: step,
      ticks: ticks,
      liveProgress: liveProgress,
      onEditingChanged: onEditingChanged,
      label: { EmptyView() },
      minimumValueLabel: { EmptyView() },
      maximumValueLabel: { EmptyView() }
    )
  }

  @AppActor
  public var body: some View {
    let disabled = !isEnabled
    let current = snapped(doubleBinding.wrappedValue)
    let span = bounds.upperBound - bounds.lowerBound
    let fraction = span > 0 ? (current - bounds.lowerBound) / span : 0
    liveProgress?.set(Float(fraction))
    let metrics = SliderMetrics(controlSize)
    let track = SliderTrack(
      metrics: metrics, fraction: fraction, ticks: tickFractions,
      disabled: disabled || span == 0, editing: onEditingChanged,
      publish: { publish(bounds.lowerBound + $0 * span) }
    )
    let foreground = disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
    let content: AnyView
    if isInForm && Label.self != EmptyView.self {
      content = AnyView(
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          labelView.foregroundStyle(foreground)
          Spacer()
          labeledTrack(track).frame(width: 180).flexShrink(0)
        }
        .fillCrossAxis()
      )
    } else {
      content = AnyView(
        VStack(alignment: .leading, spacing: theme.spacing.xs / 2) {
          if Label.self != EmptyView.self {
            labelView.font(theme.typography.callout).foregroundStyle(foreground)
          }
          labeledTrack(track)
        }
        .frame(minWidth: metrics.knob.x)
        .fillCrossAxis()
        .flexShrink(0)
      )
    }
    let control =
      content
      .controlSemantics(
        role: .slider, label: inferredLabel, value: ControlMath.formatNumber(current),
        disabled: disabled, focusable: !disabled
      )
      .updatingStyle { patch in
        guard !disabled else { return }
        patch.onIncrement = { adjust(1) }
        patch.onDecrement = { adjust(-1) }
        patch.onKeyDown = { key in
          switch key.code {
          case .arrowRight, .arrowUp: adjust(1)
          case .arrowLeft, .arrowDown: adjust(-1)
          case .home: publish(bounds.lowerBound)
          case .end: publish(bounds.upperBound)
          default: return false
          }
          return true
        }
      }
    return AdjustableControl(content: control, part: .slider)
  }

  @ViewBuilder
  @AppActor
  private func labeledTrack(_ track: SliderTrack) -> some View {
    if ValueLabel.self != EmptyView.self {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        minimumValueLabel.font(theme.typography.caption).flexShrink(0)
        track.flexGrow(1)
        maximumValueLabel.font(theme.typography.caption).flexShrink(0)
      }
      .fillCrossAxis()
    } else {
      track
    }
  }

  private var tickFractions: [Float] {
    if !ticks.isEmpty { return ticks.map { ControlMath.fraction(for: $0, in: bounds) } }
    guard let step else { return [] }
    let count = (bounds.upperBound - bounds.lowerBound) / step
    guard count >= 1 && count <= 100 else { return [] }
    return (0...Int(count)).map { Float(Double($0) / count) }
  }

  private func snapped(_ value: Double) -> Double {
    let clamped = ControlMath.clampAndSnap(value, in: bounds, step: step)
    return bounds.upperBound - value < abs(value - clamped) ? bounds.upperBound : clamped
  }

  @AppActor
  private func publish(_ value: Double) {
    let next = snapped(value)
    if doubleBinding.wrappedValue != inBindingPrecision(next) { doubleBinding.wrappedValue = next }
    liveProgress?.set(ControlMath.fraction(for: next, in: bounds))
  }

  @AppActor
  private func adjust(_ direction: Double) {
    let current = snapped(doubleBinding.wrappedValue)
    let span = bounds.upperBound - bounds.lowerBound
    if let step, direction < 0, current == bounds.upperBound {
      // The last interval can be shorter than a whole step.
      let units = (span / step).rounded(.up)
      if units.isFinite {
        let candidate = bounds.lowerBound + max(0, units - 1) * step
        // A near-integral quotient can round the preceding tick onto the upper
        // endpoint, especially for Float bindings promoted to Double.
        if inBindingPrecision(candidate) < current {
          publish(candidate)
          return
        }
      }
    }
    publish(current + direction * (step ?? (span * 0.05)))
  }
}

// MARK: - Checkbox

/// Theme-driven binary checkbox with crisp GPU `CanvasPrimitive` checkmark segments.
public struct Checkbox: View {
  internal let title: String
  internal let isOn: Binding<Bool>
  internal let isDisabled: Bool
  public init(_ title: String, isOn: Binding<Bool>, disabled: Bool = false) {
    self.title = title
    self.isOn = isOn
    self.isDisabled = disabled
  }

  @AppActor
  public var body: some View {
    Toggle(title, isOn: isOn).toggleStyle(.checkbox).disabled(isDisabled)
  }
}
