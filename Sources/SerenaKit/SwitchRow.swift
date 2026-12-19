private import SerenaCore
public import SerenaUI

extension SwitchAppearance {
  /// A flat thumb with an inset outline on the light scheme's off track.
  /// Track and thumb fills continue to follow the enclosing scope and theme.
  public static let outlinedWhenOff = SwitchAppearance(
    offOutline: .init(light: .srgb(red: 0.34, green: 0.37, blue: 0.42)),
    thumbShadow: ElevationToken.none
  )
}

/// A single switch whose title and wrapping description both activate it.
/// Place an independent action such as Help beside the row as a sibling.
public struct SwitchRow: View {
  private let title: String
  private let description: String
  private let isOn: Binding<Bool>
  @Environment(\.theme) private var theme

  /// Uses the title as the accessible name and the description as the spoken hint.
  public init(_ title: String, description: String, isOn: Binding<Bool>) {
    self.title = title
    self.description = description
    self.isOn = isOn
  }

  public var body: some View {
    Toggle(isOn: isOn) {
      VStack(alignment: .leading, spacing: theme.spacing.xs) {
        Text(title)
        Text(description)
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
          .lineLimit(nil)
      }
      .flexShrink(1)
    }
    .accessibilityLabel(title)
    .accessibilityHint(description)
  }
}
