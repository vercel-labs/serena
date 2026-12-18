internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

/// An interactive Liquid Glass button with an optional custom tint or material variant.
public struct GlassButtonStyle: ButtonStyle, Sendable, Hashable {
  internal let glass: Glass

  public init() { glass = .regular }

  public init(_ glass: Glass) { self.glass = glass }

  @AppActor
  public func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    GlassButtonLabel(configuration: configuration, kind: .glass(glass))
  }
}

/// A prominent Liquid Glass button that uses the current tint for its surface.
public struct GlassProminentButtonStyle: ButtonStyle, Sendable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    GlassButtonLabel(configuration: configuration, kind: .glassProminent)
  }
}

extension ButtonStyle where Self == GlassButtonStyle {
  /// Uses interactive regular glass.
  public static var glass: Self { Self() }

  /// Uses the specified glass variant and tint.
  public static func glass(_ glass: Glass) -> Self { Self(glass) }
}

extension ButtonStyle where Self == GlassProminentButtonStyle {
  /// Uses tinted glass to emphasize the action.
  public static var glassProminent: Self { Self() }
}

extension BuiltInButtonStyleKind {
  internal func glass(accent: Color, disabled: Bool) -> Glass? {
    let material: Glass
    switch self {
    case .glass(let glass):
      guard glass.variant != .identity else { return nil }
      material = glass
    case .glassProminent:
      material = .regular.tint(accent)
    default:
      return nil
    }
    return disabled ? material.tint(nil).interactive(false) : material.interactive()
  }

  internal func borderShape(in environment: EnvironmentValues) -> ButtonBorderShape? {
    switch self {
    case .plain, .borderless: return nil
    case .glass(let glass) where glass.variant == .identity: return nil
    case .glass, .glassProminent: return environment.buttonBorderShape
    default:
      let shape = environment.buttonBorderShape
      return shape == .automatic ? nil : shape
    }
  }

  internal func glassPadding(
    spacing: Spacing, size: ControlSize, sizing: ButtonSizing, isCircle: Bool
  ) -> EdgeInsets {
    let vertical: Float =
      switch size {
      case .mini: spacing.xxs
      case .small: spacing.xs
      case .regular: spacing.sm
      case .large: spacing.md
      }
    let horizontal = isCircle || sizing == .fitted ? vertical : vertical + spacing.sm
    return EdgeInsets(
      top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
  }
}

/// Delegated styles draw only the label. The enclosing button owns its action and semantics.
private struct GlassButtonLabel: View {
  let configuration: ButtonStyleConfiguration
  let kind: BuiltInButtonStyleKind

  var body: some View {
    let environment = EnvironmentValues.current
    let theme = environment.theme
    let disabled = !environment.isEnabled
    let accent =
      configuration.role == .destructive
      ? theme.palette.danger : (environment.tintColor ?? theme.palette.accent)
    let glass = kind.glass(accent: accent, disabled: disabled) ?? .identity
    let shape = environment.buttonBorderShape
    let padding = kind.glassPadding(
      spacing: theme.spacing, size: environment.controlSize, sizing: environment.buttonSizing,
      isCircle: shape == .circle)
    let foreground = kind.labelColor(
      role: configuration.role, theme: theme, accent: accent, tint: environment.tintColor,
      disabled: disabled)
    let labelStyle = disabled ? nil : environment.foregroundStyle
    let grouped = environment.glassContainerID != nil && !environment.reduceTransparency
    let pressed = configuration.isPressed && !disabled && !grouped
    configuration.label
      .foregroundStyle(labelStyle ?? AnyShapeStyle(foreground))
      .padding(padding)
      .glassEffect(glass, in: shape)
      .scaleEffect(pressed && !environment.reducedMotion ? 1.04 : 1)
      .opacity(pressed && environment.reducedMotion ? 0.85 : 1)
  }
}
