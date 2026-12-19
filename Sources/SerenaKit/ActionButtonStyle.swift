private import SerenaCore
public import SerenaUI

/// A prominent action that paints the label's bounds without adding padding.
///
/// Size the label with padding or a frame. The button retains its focus ring, keyboard
/// shortcuts and activation behavior. Destructive actions use the theme's danger color.
public struct ActionButtonStyle: ButtonStyle, Equatable {
  private let cornerRadius: Float

  /// Creates a rounded surface with a radius in points. Use zero for square corners.
  public init(cornerRadius: Float = 8) {
    self.cornerRadius = cornerRadius.isFinite ? max(0, cornerRadius) : 8
  }

  public func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    ActionButtonSurface(configuration: configuration, cornerRadius: cornerRadius)
  }
}

private struct ActionButtonSurface: View {
  let configuration: ButtonStyleConfiguration
  let cornerRadius: Float

  @Environment(\.theme) private var theme
  @Environment(\.tintColor) private var tint
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.increaseContrast) private var increaseContrast
  @State private var hovered = false

  var body: some View {
    let palette = theme.palette
    let accent = configuration.role == .destructive ? palette.danger : tint ?? palette.accent
    let surface = isEnabled ? accent : palette.surfaceInteractive
    let preferred = isEnabled ? palette.foregroundOnAccent : palette.foregroundMuted
    let colors = ActionColors(
      surface: surface, canvas: palette.canvas, preferred: preferred,
      increasedContrast: increaseContrast,
      feedback: isEnabled ? (configuration.isPressed ? 0.22 : hovered ? 0.1 : 0) : 0)
    configuration.label
      .foregroundStyle(colors.foreground)
      .background(colors.background)
      .cornerRadius(cornerRadius)
      .onHover { hovered = $0 }
  }
}

private struct ActionColors {
  let foreground: Color
  let background: Color

  init(
    surface: Color, canvas: Color, preferred: Color, increasedContrast: Bool, feedback: Double
  ) {
    // Composite translucent tints once so the painted surface matches the contrast calculation.
    let rgb = surface.simd + canvas.simd * (1 - surface.alpha)
    var fill = Color(red: rgb.x, green: rgb.y, blue: rgb.z)
    let luminance = fill.relativeLuminance
    let darkLabel =
      Color.black.contrastRatio(against: fill) > Color.white.contrastRatio(against: fill)
    if increasedContrast {
      // At 7:1 black text needs luminance >= 0.30 and white text needs <= 0.10.
      if darkLabel && luminance < 0.30 {
        fill = fill.mix(with: .white, by: (0.30 - luminance) / (1 - luminance), in: .linearSRGB)
      } else if !darkLabel && luminance > 0.10 {
        fill = fill.mix(with: .black, by: 1 - 0.10 / luminance, in: .linearSRGB)
      }
    }
    // Increase contrast on midtones. Leave room for feedback even at pure black and white.
    let brighten = darkLabel ? luminance < 0.60 : luminance < 0.04
    let amount = brighten && !darkLabel ? feedback * 0.25 : feedback
    background = fill.mix(with: brighten ? .white : .black, by: amount, in: .linearSRGB)
    let target: Double = increasedContrast ? 7 : 4.5
    foreground =
      preferred.contrastRatio(against: background) >= target
      ? preferred : (darkLabel ? .black : .white)
  }
}
