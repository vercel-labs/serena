private import SerenaCore
public import SerenaUI

/// A compact, noninteractive key legend. The enclosing control owns the shortcut.
public struct Keycap: View {
  private let label: String
  private let scheme: ColorScheme?
  @Environment(\.theme) private var theme
  @Environment(\.increaseContrast) private var contrast

  /// Pass a scheme for a legend drawn on a contrasting surface, such as a selected row.
  public init(_ label: String, colorScheme: ColorScheme? = nil) {
    self.label = label
    scheme = colorScheme
  }

  public var body: some View {
    let dark = (scheme ?? theme.colorScheme) == .dark
    let base: Color = dark ? .white : .srgb(red: 0.08, green: 0.12, blue: 0.22)
    let ink: Color =
      dark
      ? .srgb(red: 0.86, green: 0.90, blue: 0.98)
      : .srgb(red: 0.22, green: 0.26, blue: 0.36)
    let foreground: Color = contrast ? (dark ? .white : .black) : ink
    let edge = contrast ? foreground : base.scaledOpacity(by: dark ? 0.16 : 0.14)
    Text(label)
      .font(.system(size: 11, weight: .semiBold, design: .monospaced))
      .foregroundStyle(foreground)
      .padding(horizontal: 9, vertical: 2)
      .background(base.scaledOpacity(by: dark ? 0.10 : 0.08))
      .border(edge, width: 1)
      .cornerRadius(5)
      .lineLimit(1)
      .flexShrink(0)
  }
}
