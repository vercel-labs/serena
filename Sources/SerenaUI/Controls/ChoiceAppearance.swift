internal import SerenaCore
internal import SerenaRuntime

extension Theme {
  private var standardPalette: Palette { colorScheme == .dark ? .dark : .light }

  /// Resolve standard control colors independently of general-purpose backgrounds.
  /// Explicit tints and custom palette entries still drive the control.
  internal func controlAccent(_ tint: Color?) -> Color {
    if let tint { return tint }
    guard palette.accent == standardPalette.accent else { return palette.accent }
    return colorScheme == .dark ? .srgb(red: 0.067, green: 0.49, blue: 1) : .blue
  }

  internal func controlSurface(pressed: Bool) -> Color {
    if pressed && palette.surfacePressed != standardPalette.surfacePressed {
      return palette.surfacePressed
    }
    if palette.surfaceInteractive != standardPalette.surfaceInteractive {
      return pressed ? palette.surfacePressed : palette.surfaceInteractive
    }
    let level: Float = colorScheme == .dark ? (pressed ? 69 : 48) : (pressed ? 197 : 236)
    return .srgb(red: level / 255, green: level / 255, blue: level / 255)
  }

  internal func controlFill(pressed: Bool) -> Color {
    if palette.controlTrack != standardPalette.controlTrack {
      return pressed ? palette.surfacePressed : palette.controlTrack
    }
    let level: Float = colorScheme == .dark ? (pressed ? 72 : 53) : (pressed ? 207 : 230)
    return .srgb(red: level / 255, green: level / 255, blue: level / 255)
  }

  internal var controlMark: Color {
    palette.foregroundOnAccent == standardPalette.foregroundOnAccent
      ? .white : palette.foregroundOnAccent
  }

  internal func choiceFill(selected: Bool, pressed: Bool, tint: Color?) -> Color {
    guard selected else { return controlFill(pressed: pressed) }
    let accent = controlAccent(tint)
    return pressed ? accent.mix(with: .black, by: 0.09) : accent
  }
}

extension ControlSize {
  internal var choiceDiameter: Float {
    switch self {
    case .mini: 12
    case .small: 14
    case .regular: 16
    case .large: 20
    }
  }

  internal var segmentHeight: Float {
    switch self {
    case .mini: 18
    case .small: 20
    case .regular: 24
    case .large: 30
    }
  }
}

extension NodeVisual {
  /// Keyboard focus uses the native desktop stroke without changing layout or hit bounds.
  internal mutating func applyControlFocus(in environment: EnvironmentValues) {
    let theme = environment.theme
    let dark = theme.colorScheme == .dark
    let standard: Palette = dark ? .dark : .light
    if theme.palette.focusRing != standard.focusRing {
      focusRingColor = theme.palette.focusRing
    } else if dark || environment.tintColor != nil || theme.palette.accent != standard.accent {
      focusRingColor = theme.controlAccent(environment.tintColor).scaledOpacity(by: 0.6)
    } else {
      focusRingColor = .srgb(red: 0, green: 0.5, blue: 0.95, alpha: 0.7)
    }
    focusRingOutset = 3
    focusRingWidth = 3.5
  }
}

extension LoweredNode {
  /// Keep keyboard focus and the full hit area on the labeled control, drawing its ring
  /// around the actual indicator after the usual focus and environment checks.
  internal mutating func moveControlFocus(toChild index: Int, in environment: EnvironmentValues) {
    guard descriptor.visual.focusRingWidth > 0, descriptor.visual.focusRingColor.alpha > 0,
      children.indices.contains(index)
    else { return }
    focusEffectDisabledOverride = true
    descriptor.visual.focusRingWidth = 0
    descriptor.visual.focusRingColor = .clear
    children[index].descriptor.visual.applyControlFocus(in: environment)
  }
}
