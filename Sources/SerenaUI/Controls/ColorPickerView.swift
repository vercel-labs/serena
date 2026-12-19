private import SerenaA11y
public import SerenaCore
private import SerenaMotion
internal import SerenaRuntime
private import SerenaText

/// Perceptually uniform cylindrical OKLCH color (`L` in `0...1`, `C >= 0`, `H` in `0..<360`,
/// `alpha` in `0...1`) with CSS Color 4 chroma-reduction sRGB gamut mapping and hex codecs.
@frozen
public struct OKLCHColor: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Perceptual lightness in `[0, 1]`.
  public var lightness: Double
  /// Perceptual chroma (`>= 0`, typically `0...0.37` inside sRGB).
  public var chroma: Double
  /// Hue angle in degrees `[0, 360)`.
  public var hue: Double
  /// Opacity in `[0, 1]`.
  public var alpha: Double

  public init(lightness: Double, chroma: Double, hue: Double, alpha: Double = 1.0) {
    self.lightness = lightness.isFinite ? min(max(lightness, 0.0), 1.0) : 0.0
    self.chroma = chroma.isFinite ? min(max(chroma, 0.0), 0.4) : 0.0
    self.hue = Self.wrapHue(hue)
    self.alpha = alpha.isFinite ? min(max(alpha, 0.0), 1.0) : 1.0
  }

  /// Converts a premultiplied linear `Color` into perceptual `OKLCHColor`.
  public init(_ color: Color) {
    let clampedAlpha = color.alpha.isFinite ? min(max(Double(color.alpha), 0.0), 1.0) : 0.0
    guard clampedAlpha > 1e-6 else {
      self.init(lightness: 0.0, chroma: 0.0, hue: 0.0, alpha: 0.0)
      return
    }
    let invA = 1.0 / clampedAlpha
    let r = color.red.isFinite ? min(max(Double(color.red) * invA, 0.0), 1.0) : 0.0
    let g = color.green.isFinite ? min(max(Double(color.green) * invA, 0.0), 1.0) : 0.0
    let b = color.blue.isFinite ? min(max(Double(color.blue) * invA, 0.0), 1.0) : 0.0
    let (capL, okA, okB) = OKLabColor.linearToOKLab(r: r, g: g, b: b)
    let c = Self.hypot(okA, okB)
    let h = c > 1e-6 ? Self.wrapHue(SerenaMath.atan2(okB, okA) * 180.0 / Double.pi) : 0.0
    self.init(lightness: capL, chroma: c, hue: h, alpha: clampedAlpha)
  }

  /// Parses `#RGB`, `#RGBA`, `#RRGGBB`, or `#RRGGBBAA` (with or without leading `#`).
  public init?(hex: String) {
    guard let color = Self.parseHex(hex) else { return nil }
    self.init(color)
  }

  /// Converts `OKLCHColor` to a premultiplied linear sRGB `Color` using chroma-preserving binary
  /// search gamut mapping so out-of-gamut chromas preserve lightness and hue cleanly.
  public func toColor() -> Color {
    let l = lightness.isFinite ? min(max(lightness, 0.0), 1.0) : 0.0
    let c = chroma.isFinite ? min(max(chroma, 0.0), 0.4) : 0.0
    let a = alpha.isFinite ? min(max(alpha, 0.0), 1.0) : 1.0
    guard a > 1e-6 else { return .clear }
    if l <= 1e-6 {
      return Color(red: 0, green: 0, blue: 0, alpha: Float(a))
    }
    if l >= 1.0 - 1e-6 {
      return Color(red: Float(a), green: Float(a), blue: Float(a), alpha: Float(a))
    }

    let rad = Self.wrapHue(hue) * Double.pi / 180.0
    let cosH = SerenaMath.cos(rad)
    let sinH = SerenaMath.sin(rad)
    let direct = OKLabColor.oklabToLinear(l: l, a: c * cosH, b: c * sinH)
    let rgb: (r: Double, g: Double, b: Double)
    if Self.isInSRGBGamut(direct) {
      rgb = direct
    } else {
      var lo = 0.0
      var hi = c
      for _ in 0..<18 {
        let mid = (lo + hi) * 0.5
        let candidate = OKLabColor.oklabToLinear(l: l, a: mid * cosH, b: mid * sinH)
        if Self.isInSRGBGamut(candidate) {
          lo = mid
        } else {
          hi = mid
        }
      }
      rgb = OKLabColor.oklabToLinear(l: l, a: lo * cosH, b: lo * sinH)
    }
    let cr = min(max(rgb.r, 0.0), 1.0) * a
    let cg = min(max(rgb.g, 0.0), 1.0) * a
    let cb = min(max(rgb.b, 0.0), 1.0) * a
    return Color(red: Float(cr), green: Float(cg), blue: Float(cb), alpha: Float(a))
  }

  /// Parses `#RGB`, `#RGBA`, `#RRGGBB`, or `#RRGGBBAA` into a premultiplied linear `Color`.
  public static func parseHex(_ hex: String) -> Color? {
    var trimmed = hex.trimmingASCIIWhitespace()
    if trimmed.hasPrefix("#") { trimmed.removeFirst() }
    let bytes = Array(trimmed.utf8)
    let r: UInt8
    let g: UInt8
    let b: UInt8
    let a: UInt8
    switch bytes.count {
    case 3, 4:
      guard let n0 = hexNibble(bytes[0]), let n1 = hexNibble(bytes[1]), let n2 = hexNibble(bytes[2])
      else { return nil }
      r = n0 * 17
      g = n1 * 17
      b = n2 * 17
      if bytes.count == 4 {
        guard let n3 = hexNibble(bytes[3]) else { return nil }
        a = n3 * 17
      } else {
        a = 255
      }
    case 6, 8:
      guard let b0 = hexByte(bytes[0], bytes[1]),
        let b1 = hexByte(bytes[2], bytes[3]),
        let b2 = hexByte(bytes[4], bytes[5])
      else { return nil }
      r = b0
      g = b1
      b = b2
      if bytes.count == 8 {
        guard let b3 = hexByte(bytes[6], bytes[7]) else { return nil }
        a = b3
      } else {
        a = 255
      }
    default:
      return nil
    }
    let alpha = Float(a) / 255.0
    return Color(
      red: exactSRGBToLinear(Float(r) / 255.0) * alpha,
      green: exactSRGBToLinear(Float(g) / 255.0) * alpha,
      blue: exactSRGBToLinear(Float(b) / 255.0) * alpha,
      alpha: alpha
    )
  }

  /// Formats any premultiplied linear `Color` as uppercase `#RRGGBB` or `#RRGGBBAA`.
  public static func formatHex(_ color: Color, includeAlpha: Bool = false) -> String {
    let a = color.alpha.isFinite ? min(max(Double(color.alpha), 0.0), 1.0) : 0.0
    let invA = a > 1e-6 ? 1.0 / a : 0.0
    let lr = color.red.isFinite ? min(max(Double(color.red) * invA, 0.0), 1.0) : 0.0
    let lg = color.green.isFinite ? min(max(Double(color.green) * invA, 0.0), 1.0) : 0.0
    let lb = color.blue.isFinite ? min(max(Double(color.blue) * invA, 0.0), 1.0) : 0.0
    let rByte = UInt8(min(max((linearToSRGB(lr) * 255.0).rounded(), 0.0), 255.0))
    let gByte = UInt8(min(max((linearToSRGB(lg) * 255.0).rounded(), 0.0), 255.0))
    let bByte = UInt8(min(max((linearToSRGB(lb) * 255.0).rounded(), 0.0), 255.0))
    let aByte = UInt8(min(max((a * 255.0).rounded(), 0.0), 255.0))
    let rgb = "#\(byteHex(rByte))\(byteHex(gByte))\(byteHex(bByte))"
    return includeAlpha ? rgb + byteHex(aByte) : rgb
  }

  /// Uppercase `#RRGGBB` string representation of this color.
  public var hexString: String { Self.formatHex(toColor(), includeAlpha: false) }

  /// Formats this color as `#RRGGBB` or `#RRGGBBAA`.
  public func hexString(includeAlpha: Bool) -> String {
    Self.formatHex(toColor(), includeAlpha: includeAlpha)
  }

  private static func isInSRGBGamut(_ rgb: (r: Double, g: Double, b: Double)) -> Bool {
    rgb.r >= -1e-6 && rgb.r <= 1.0 + 1e-6 && rgb.g >= -1e-6 && rgb.g <= 1.0 + 1e-6
      && rgb.b >= -1e-6 && rgb.b <= 1.0 + 1e-6
  }

  private static func hypot(_ a: Double, _ b: Double) -> Double {
    let ax = abs(a)
    let bx = abs(b)
    let hi = max(ax, bx)
    guard hi > 0 else { return 0 }
    let lo = min(ax, bx) / hi
    return hi * (1.0 + lo * lo).squareRoot()
  }

  private static func exactSRGBToLinear(_ c: Float) -> Float {
    let clamped = min(max(Double(c), 0.0), 1.0)
    if clamped <= 0.04045 { return Float(clamped / 12.92) }
    return Float(SerenaMath.pow((clamped + 0.055) / 1.055, 2.4))
  }

  private static func linearToSRGB(_ c: Double) -> Double {
    let clamped = min(max(c, 0.0), 1.0)
    if clamped <= 0.003_130_8 { return clamped * 12.92 }
    return 1.055 * SerenaMath.pow(clamped, 1.0 / 2.4) - 0.055
  }

  private static func wrapHue(_ degrees: Double) -> Double {
    guard degrees.isFinite else { return 0.0 }
    let rem = degrees.truncatingRemainder(dividingBy: 360.0)
    return rem < 0 ? rem + 360.0 : rem
  }

  private static func hexNibble(_ b: UInt8) -> UInt8? {
    switch b {
    case 0x30...0x39: return b - 0x30
    case 0x41...0x46: return b - 0x41 + 10
    case 0x61...0x66: return b - 0x61 + 10
    default: return nil
    }
  }

  private static func hexByte(_ hi: UInt8, _ lo: UInt8) -> UInt8? {
    guard let h = hexNibble(hi), let l = hexNibble(lo) else { return nil }
    return (h << 4) | l
  }

  private static func byteHex(_ byte: UInt8) -> String {
    let digits: [Character] = [
      "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F",
    ]
    return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
  }
}

/// Interactive perceptual OKLCH color picker with preset swatches, lightness/chroma/hue/opacity
/// sliders, live swatch preview, and `#RRGGBB`/`#RRGGBBAA` hex readout.
public struct ColorPicker: View {
  public static let defaultSwatches: [Color] = [
    OKLCHColor(lightness: 0.62, chroma: 0.22, hue: 25).toColor(),
    OKLCHColor(lightness: 0.72, chroma: 0.18, hue: 65).toColor(),
    OKLCHColor(lightness: 0.84, chroma: 0.16, hue: 100).toColor(),
    OKLCHColor(lightness: 0.68, chroma: 0.18, hue: 145).toColor(),
    OKLCHColor(lightness: 0.68, chroma: 0.14, hue: 195).toColor(),
    OKLCHColor(lightness: 0.60, chroma: 0.20, hue: 250).toColor(),
    OKLCHColor(lightness: 0.58, chroma: 0.22, hue: 300).toColor(),
    OKLCHColor(lightness: 0.64, chroma: 0.21, hue: 350).toColor(),
    .white,
    .gray,
    Color.srgb(red: 0.22, green: 0.24, blue: 0.28),
    .black,
  ]

  internal let label: String
  internal let selection: Binding<Color>
  internal let swatches: [Color]
  internal let supportsOpacity: Bool
  internal let keyPrefix: String?
  internal let provenance: SourceProvenance
  @State private var rememberedHue: Double = 250.0
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    _ label: String = "Color",
    selection: Binding<Color>,
    swatches: [Color] = Self.defaultSwatches,
    supportsOpacity: Bool = true,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.selection = selection
    self.swatches = swatches
    self.supportsOpacity = supportsOpacity
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "colorpicker"
    let currentColor = selection.wrappedValue
    let rawLch = OKLCHColor(currentColor)
    let lch =
      rawLch.chroma <= 1e-4
      ? OKLCHColor(
        lightness: rawLch.lightness,
        chroma: rawLch.chroma,
        hue: rememberedHue,
        alpha: rawLch.alpha
      )
      : rawLch
    let hexText = OKLCHColor.formatHex(currentColor, includeAlpha: supportsOpacity)
    let disabled = !isEnabled

    VStack(alignment: .leading, spacing: theme.spacing.sm) {
      previewHeader(color: currentColor, hexText: hexText, prefix: prefix)
      if !swatches.isEmpty {
        swatchGrid(prefix: prefix, disabled: disabled)
      }
      channelSliders(lch: lch, prefix: prefix, disabled: disabled)
        .fillCrossAxis()
    }
    .padding(theme.spacing.sm)
    .flexShrink(0)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .accessibilityRole(.group)
    .accessibilityLabel(label)
    .accessibilityValue(hexText)
    .id(prefix)
  }

  @AppActor
  private func previewHeader(color: Color, hexText: String, prefix: String) -> some View {
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      Box()
        .frame(width: 28, height: 28)
        .background(color)
        .border(theme.palette.borderStrong, width: 1)
        .cornerRadius(theme.radii.sm)
        .id("\(prefix).preview")
      VStack(alignment: .leading, spacing: 2) {
        Text(label).font(theme.typography.callout).fontWeight(.semiBold)
        Text(hexText)
          .font(theme.typography.mono)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("\(prefix).hex")
      }
      Spacer()
    }
  }

  @AppActor
  private func swatchGrid(prefix: String, disabled: Bool) -> some View {
    let columns = 6
    let rowCount = (swatches.count + columns - 1) / columns
    let binding = selection
    return VStack(alignment: .leading, spacing: 4) {
      ForEach(0..<rowCount, id: \.self) { row in
        HStack(alignment: .center, spacing: 4) {
          ForEach(0..<columns, id: \.self) { col in
            let idx = row * columns + col
            if idx < swatches.count {
              let swatch = swatches[idx]
              let swatchHex = OKLCHColor.formatHex(swatch, includeAlpha: false)
              Box()
                .frame(width: 24, height: 24)
                .background(swatch)
                .border(theme.palette.borderStrong, width: 1)
                .cornerRadius(theme.radii.sm)
                .accessibilityRole(.button)
                .accessibilityLabel("Swatch \(swatchHex)")
                .disabled(disabled)
                .focusable(!disabled)
                .id("\(prefix).swatch.\(idx)")
                .onPress {
                  guard !disabled else { return }
                  let parsed = OKLCHColor(swatch)
                  if parsed.chroma > 1e-4 { rememberedHue = parsed.hue }
                  binding.wrappedValue = swatch
                }
            }
          }
        }
      }
    }
  }

  @AppActor
  private func channelSliders(lch: OKLCHColor, prefix: String, disabled: Bool) -> some View {
    let binding = selection
    let lBinding = Binding<Double>(
      get: { lch.lightness },
      set: { next in
        var updated = lch
        updated.lightness = next
        binding.wrappedValue = updated.toColor()
      }
    )
    let cBinding = Binding<Double>(
      get: { lch.chroma },
      set: { next in
        var updated = lch
        updated.chroma = next
        binding.wrappedValue = updated.toColor()
      }
    )
    let hBinding = Binding<Double>(
      get: { lch.hue },
      set: { next in
        rememberedHue = next
        var updated = lch
        updated.hue = next
        binding.wrappedValue = updated.toColor()
      }
    )
    let aBinding = Binding<Double>(
      get: { lch.alpha },
      set: { next in
        var updated = lch
        updated.alpha = next
        binding.wrappedValue = updated.toColor()
      }
    )

    return VStack(alignment: .leading, spacing: theme.spacing.xs) {
      Slider(value: lBinding, in: 0.0...1.0) {
        Text("Lightness \(Int((lch.lightness * 100.0).rounded()))%")
      }
      .disabled(disabled)
      .id("\(prefix).lightness")

      Slider(value: cBinding, in: 0.0...0.37) {
        Text("Chroma \(Int((lch.chroma * 100.0).rounded()))")
      }
      .disabled(disabled)
      .id("\(prefix).chroma")

      Slider(value: hBinding, in: 0.0...360.0) {
        Text("Hue \(Int(lch.hue.rounded()))\u{00B0}")
      }
      .disabled(disabled)
      .id("\(prefix).hue")

      if supportsOpacity {
        Slider(value: aBinding, in: 0.0...1.0) {
          Text("Opacity \(Int((lch.alpha * 100.0).rounded()))%")
        }
        .disabled(disabled)
        .id("\(prefix).opacity")
      }
    }
  }
}
