internal import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
private import SerenaRuntime

/// Both painting and pointer tracking use the distance between the two thumb centers.
internal struct SliderMetrics {
  let height: Float
  let knob: SIMD2<Float>
  let thickness: Float

  init(_ size: ControlSize) {
    let scale: Float =
      switch size {
      case .mini: 0.7
      case .small: 0.85
      case .regular: 1
      case .large: 1.2
      }
    height = (24 * scale).rounded()
    knob = SIMD2((20 * scale).rounded(), (16 * scale).rounded())
    thickness = (6 * scale).rounded()
  }

  func center(_ fraction: Float, width: Float) -> Float {
    min(knob.x, width) / 2 + max(width - knob.x, 0) * fraction
  }
}

private enum SliderDrag: PureStateMachine {
  enum State: Sendable, Equatable {
    case idle
    case tracking(origin: Double, travel: Double, start: Double)
  }

  struct Event: Sendable {
    let pointer: PointerEvent
    let rect: LayoutRect
    let thumbWidth: Float
    let fraction: Double
  }

  enum Effect: Sendable {
    case editing(Bool)
    case setFraction(Double)
  }

  static func step(state: inout State, event: Event) -> Effects<Effect> {
    let pointer = event.pointer
    let x = Double(pointer.position.x)
    guard pointer.phase == .cancelled || (pointer.button ?? .primary) == .primary
    else { return .none }
    switch pointer.phase {
    case .down:
      let travel = Double(event.rect.width - event.thumbWidth)
      guard x.isFinite, event.rect.x.isFinite, travel.isFinite, travel > 0 else { return .none }
      let radius = Double(event.thumbWidth) / 2
      let local = x - Double(event.rect.x) - radius
      let grabbed = abs(local - travel * event.fraction) <= radius
      let start = grabbed ? event.fraction : local / travel
      // Keep the point originally grabbed, including when the pointer leaves the control.
      state = .tracking(origin: x, travel: travel, start: start)
      return grabbed ? .one(.editing(true)) : .two(.editing(true), .setFraction(start))
    case .moved, .up, .cancelled:
      guard case .tracking(let origin, let travel, let start) = state else { return .none }
      var effects: Effects<Effect> = .none
      if pointer.phase != .cancelled, x.isFinite {
        effects.append(.setFraction(start + (x - origin) / travel))
      }
      if pointer.phase != .moved {
        state = .idle
        effects.append(.editing(false))
      }
      return effects
    case .entered, .exited:
      return .none
    }
  }
}

internal struct SliderTrack: View, DirectStateBindable {
  let metrics: SliderMetrics
  let fraction: Double
  let ticks: [Float]
  let disabled: Bool
  let editing: @AppActor (Bool) -> Void
  let publish: @AppActor (Double) -> Void
  @State private var drag = SliderDrag.State.idle
  @Environment(\.theme) private var theme
  @Environment(\.tintColor) private var tint

  @AppActor
  func bindDirectState(in binder: inout DirectStateBinder) {
    binder.bind(_drag)
  }

  @AppActor
  var body: some View {
    let pressed = !disabled && drag != .idle
    let fill = disabled ? theme.palette.foregroundSubtle : theme.controlAccent(tint)
    let rail = theme.controlFill(pressed: false)
    let tick = theme.colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.48)
    let fraction = Float(fraction)
    return Canvas { context, size in
      let y = size.y * 0.5
      let origin = SIMD2<Float>(0, y - metrics.thickness / 2)
      let center = metrics.center(fraction, width: size.x)
      context.fillCapsule(origin: origin, size: SIMD2(size.x, metrics.thickness), color: rail)
      context.fillCapsule(origin: origin, size: SIMD2(center, metrics.thickness), color: fill)
      for value in ticks {
        context.fillCircle(
          center: SIMD2(metrics.center(value, width: size.x), y + metrics.knob.y / 2 - 1),
          radius: 1, color: tick
        )
      }
    }
    .frame(width: .percent(1), height: .points(metrics.height))
    .overlay {
      HStack(alignment: .center, spacing: 0) {
        Box().flexGrow(fraction)
        AdjustableControl(content: thumb(pressed: pressed), part: .thumb)
        Box().flexGrow(1 - fraction)
      }
      .frame(width: .percent(1), height: .points(metrics.height))
      .allowsHitTesting(false)
    }
    .updatingStyle { patch in
      if !disabled { patch.onPointer = handle }
    }
  }

  @AppActor
  private func thumb(pressed: Bool) -> some View {
    Box()
      .background(pressed ? .clear : theme.palette.controlThumb)
      .cornerRadius(metrics.knob.y / 2)
      .glassEffect(pressed ? .clear : .identity, in: Capsule(), shadow: false)
      .frame(width: metrics.knob.x, height: metrics.knob.y)
      .flexShrink(0)
      .shadow(color: .black.opacity(pressed ? 0.22 : 0.18), radius: 5, y: pressed ? 5 : 1)
      .scaleEffect(pressed ? 1.32 : 1)
  }

  @AppActor
  private func handle(_ event: PointerEvent, _ rect: LayoutRect) {
    var state = drag
    let effects = SliderDrag.step(
      state: &state,
      event: .init(pointer: event, rect: rect, thumbWidth: metrics.knob.x, fraction: fraction)
    )
    if state != drag { drag = state }
    effects.forEachEffect { effect in
      switch effect {
      case .editing(let active): editing(active)
      case .setFraction(let next): publish(min(max(next, 0), 1))
      }
    }
  }
}
