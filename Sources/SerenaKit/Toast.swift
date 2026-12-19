private import SerenaCore
public import SerenaUI

/// A compact status message with a polite announcement and one dismiss action.
///
/// Use `.tint(_:)` to color the leading marker. The caller places the toast and decides
/// when to remove it, including whether to set an expiration time.
public struct Toast: View {
  private let title: String
  private let message: String
  private let dismissID: String
  private let dismissLabel: String
  private let onDismiss: @UIActor () -> Void
  @Environment(\.theme) private var theme
  @Environment(\.tintColor) private var tint

  /// Supply a stable identifier and accessible name for this toast's dismiss button.
  public init(
    _ title: String, message: String, dismissID: String, dismissLabel: String,
    onDismiss: @escaping @UIActor () -> Void
  ) {
    self.title = title
    self.message = message
    self.dismissID = dismissID
    self.dismissLabel = dismissLabel
    self.onDismiss = onDismiss
  }

  public var body: some View {
    let palette = theme.palette
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      Box()
        .frame(width: 4, height: 30)
        .background(tint ?? palette.accent)
        .cornerRadius(2)
        .flexShrink(0)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .lineLimit(1)
          .fontWeight(.semiBold)
          .foregroundStyle(palette.foreground)
        Text(message)
          .lineLimit(1)
          .foregroundStyle(palette.foregroundMuted)
      }
      .font(theme.typography.caption)
      .frame(minWidth: 0)
      .flexShrink(1)
      .flexGrow(1)
      .accessibilityLabel("\(title). \(message)")
      .liveRegion(.polite)
      Button(action: onDismiss) {
        Image(systemName: "xmark.circle.fill", size: 14)
          .foregroundStyle(palette.foregroundMuted)
          .frame(width: 24, height: 24)
      }
      .buttonStyle(.borderless)
      .flexShrink(0)
      .accessibilityLabel(dismissLabel)
      .id(dismissID)
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .background(palette.surface)
    .border(palette.border, width: 1)
    .cornerRadius(theme.radii.md)
  }
}
