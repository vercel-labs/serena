public import SerenaCore

/// Paint overrides for the built-in switch. Omitted parts inherit from the enclosing scope,
/// falling back to the local theme. Use ``standard`` to clear inherited overrides.
@frozen
public struct SwitchAppearance: BitwiseCopyable, Equatable, Sendable {
  /// A stroke drawn inside the off track. A clear color omits it in that scheme.
  @frozen
  public struct OffOutline: BitwiseCopyable, Equatable, Sendable {
    public let light: Color
    public let dark: Color
    public let width: Float

    /// Width is in points and is limited to the space between the thumb and the track edge.
    public init(light: Color, dark: Color = .clear, width: Float = 1) {
      self.light = light
      self.dark = dark
      self.width = width.isFinite ? max(0, width) : 0
    }
  }

  private let offOutline: OffOutline?
  private let offTrack: Color?
  private let onTrack: Color?
  private let thumb: Color?
  private let thumbShadow: ElevationToken?
  fileprivate var resetsInheritance = false

  /// Overrides individual switch parts. An explicit tint takes precedence over `onTrack`.
  /// Pass `ElevationToken.none` for a flat thumb.
  public init(
    offOutline: OffOutline? = nil,
    offTrack: Color? = nil,
    onTrack: Color? = nil,
    thumb: Color? = nil,
    thumbShadow: ElevationToken? = nil
  ) {
    self.offOutline = offOutline
    self.offTrack = offTrack
    self.onTrack = onTrack
    self.thumb = thumb
    self.thumbShadow = thumbShadow
  }

  /// Restores the theme's switch paints while preserving the local tint.
  public static let standard: Self = {
    var value = Self()
    value.resetsInheritance = true
    return value
  }()

  fileprivate func inheriting(from parent: Self) -> Self {
    Self(
      offOutline: offOutline ?? parent.offOutline,
      offTrack: offTrack ?? parent.offTrack,
      onTrack: onTrack ?? parent.onTrack,
      thumb: thumb ?? parent.thumb,
      thumbShadow: thumbShadow ?? parent.thumbShadow
    )
  }

  internal func resolve(isOn: Bool, theme: Theme, in environment: EnvironmentValues) -> (
    track: Color, thumb: Color, shadow: ElevationToken, outline: Color, width: Float
  ) {
    var track =
      isOn
      ? environment.tintColor ?? onTrack ?? theme.palette.controlTrackActive
      : offTrack ?? theme.palette.controlTrack
    var knob = thumb ?? theme.palette.controlThumb
    let shadow = thumbShadow ?? theme.elevation.sm
    var outline = Color.clear
    var width: Float = 0
    if !isOn, let offOutline, offOutline.width > 0 {
      outline = environment.colorScheme == .light ? offOutline.light : offOutline.dark
      if outline.alpha > 0 { width = offOutline.width }
    }
    if track.alpha < 1 || knob.alpha < 1 || (width > 0 && outline.alpha < 1),
      environment.reduceTransparency
    {
      track = track.opaque(over: theme.palette.surface)
      knob = knob.opaque(over: track)
      if width > 0 { outline = outline.opaque(over: track) }
    }
    if width > 0, environment.increaseContrast {
      let background = track.opaque(over: theme.palette.surface)
      if outline.contrastRatio(against: background) < 3 {
        outline = Color.black.contrastRatio(against: background) >= 3 ? .black : .white
      }
    }
    return (track, knob, shadow, outline, width)
  }
}

private enum SwitchAppearanceKey: EnvironmentKey {
  static let defaultValue = SwitchAppearance.standard
}

extension EnvironmentValues {
  internal fileprivate(set) var switchAppearance: SwitchAppearance {
    get { self[SwitchAppearanceKey.self] }
    set { self[SwitchAppearanceKey.self] = newValue }
  }
}

extension View {
  /// Applies paint to descendant automatic and switch-style toggles. Control size, label
  /// placement, focus, input handling and accessibility stay with the built-in toggle.
  /// Checkbox, button and custom toggle bodies keep their own appearance.
  public func switchAppearance(
    _ appearance: SwitchAppearance,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    EnvironmentTransformView(
      shadowedKeys: [.custom(ObjectIdentifier(SwitchAppearanceKey.self))],
      content: self, fileID: fileID, line: line, column: column
    ) { environment in
      environment.switchAppearance =
        appearance.resetsInheritance
        ? .standard : appearance.inheriting(from: environment.switchAppearance)
    }
  }
}
