private import SerenaA11y
private import SerenaCore
internal import SerenaRuntime
private import SerenaText

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

// MARK: - Link

/// Interactive hyperlink control backed by `@Environment(\.openURL)` and strict
/// `SerenaURLSanitizer` validation, plus additive `onOpen:` custom handlers.
public struct Link<Label: View>: View, DirectStateBindable {
  private enum Destination {
    case url(URL, onOpen: (@AppActor (URL) -> Void)?)
    case rawString(String, onOpen: (@AppActor (String) -> Void)?)
  }

  internal let labelView: Label
  private let inferredTitle: String?
  private let destination: Destination
  @State private var hovered = false
  @Environment(\.theme) private var theme
  @Environment(\.tintColor) private var tint
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.openURL) private var openURL

  public init(_ title: String, destination: URL) where Label == Text {
    self.inferredTitle = title
    self.labelView = Text(title)
    self.destination = .url(destination, onOpen: nil)
  }

  public init(destination: URL, @ViewBuilder label: () -> Label) {
    let built = label()
    self.inferredTitle = (built as? Text)?.content
    self.labelView = built
    self.destination = .url(destination, onOpen: nil)
  }

  public init(
    _ title: String,
    destination: URL,
    onOpen: @escaping @AppActor (URL) -> Void
  ) where Label == Text {
    self.inferredTitle = title
    self.labelView = Text(title)
    self.destination = .url(destination, onOpen: onOpen)
  }

  public init(
    destination: URL,
    onOpen: @escaping @AppActor (URL) -> Void,
    @ViewBuilder label: () -> Label
  ) {
    let built = label()
    self.inferredTitle = (built as? Text)?.content
    self.labelView = built
    self.destination = .url(destination, onOpen: onOpen)
  }

  public init(
    _ title: String,
    destination: String,
    onOpen: (@AppActor (String) -> Void)? = nil
  ) where Label == Text {
    self.inferredTitle = title
    self.labelView = Text(title)
    self.destination = .rawString(destination, onOpen: onOpen)
  }

  /// Validates and trims `raw`, permitting `https://`, `http://`, `mailto:`, and safe single-slash,
  /// relative, or fragment paths while rejecting dangerous schemes and control characters.
  public static func sanitizeURL(_ raw: String) -> String? {
    SerenaURLSanitizer.sanitize(raw)
  }

  /// Validates `url` through `SerenaURLSanitizer`, returning `nil` for disallowed schemes or hosts.
  public static func sanitizeURL(_ url: URL) -> URL? {
    guard let safe = SerenaURLSanitizer.sanitize(url.absoluteString) else { return nil }
    return URL(string: safe)
  }

  @AppActor
  internal func bindDirectState(in binder: inout DirectStateBinder) {
    binder.bind(_hovered)
  }

  @AppActor
  public var body: some View {
    let enabled = isEnabled
    let envOpenURL = openURL
    let safeString: String?
    let press: (@AppActor () -> Void)?
    switch destination {
    case .url(let url, let customHandler):
      let validated = Self.sanitizeURL(url)
      safeString = validated?.absoluteString
      if enabled, let validated {
        press = { @AppActor in
          if let customHandler {
            customHandler(validated)
          } else {
            envOpenURL(validated)
          }
        }
      } else {
        press = nil
      }
    case .rawString(let raw, let customHandler):
      safeString = Self.sanitizeURL(raw)
      if enabled, let safe = safeString {
        press = { @AppActor in
          if let customHandler {
            customHandler(safe)
          } else if let parsed = URL(string: safe) {
            envOpenURL(parsed)
          }
        }
      } else {
        press = nil
      }
    }

    return
      labelView
      .textSelection(.disabled)
      .underline(hovered && press != nil && inferredTitle != nil)
      .foregroundStyle(enabled ? theme.controlAccent(tint) : theme.palette.foregroundSubtle)
      .controlSemantics(
        role: .link,
        label: inferredTitle,
        value: safeString,
        disabled: !enabled,
        focusable: enabled && safeString != nil,
        onPress: press
      )
      // Continuous handlers coexist with client onHover and receive an end on disable.
      .onContinuousHover { phase in
        let active = phase != .ended
        if hovered != active { hovered = active }
      }
  }
}

// MARK: - Label

/// Default pill badge icon view used by `Label(_:badge:)`.
public struct LabelBadgeView: View {
  internal let badge: String
  @Environment(\.theme) private var theme
  public init(_ badge: String) { self.badge = badge }

  @AppActor
  public var body: some View {
    Text(badge)
      .font(theme.typography.caption)
      .fontWeight(.semiBold)
      .foregroundStyle(theme.palette.accent)
      .padding(horizontal: 6, vertical: 2)
      .background(theme.palette.accentSubtle)
      .cornerRadius(theme.radii.pill)
  }
}

/// Generic title + icon composition control honoring `@Environment(\.labelStyle)` (`.automatic`,
/// `.iconOnly`, `.titleOnly`, `.titleAndIcon`, and custom `LabelStyle`).
public struct Label<Title: View, Icon: View>: View {
  internal let titleView: Title
  internal let iconView: Icon
  internal let spacing: Float
  private let inferredTitle: String?
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.labelStyle) private var labelStyle

  public init(
    spacing: Float = 6,
    @ViewBuilder title: () -> Title,
    @ViewBuilder icon: () -> Icon
  ) {
    let builtTitle = title()
    self.titleView = builtTitle
    self.inferredTitle = (builtTitle as? Text)?.content
    self.iconView = icon()
    self.spacing = spacing.isFinite ? max(spacing, 0) : 6
  }

  public init(_ title: String, systemImage: String, spacing: Float = 6)
  where Title == Text, Icon == Image {
    self.inferredTitle = title
    self.titleView = Text(title)
    self.iconView = Image(systemName: systemImage, size: 16)
    self.spacing = spacing.isFinite ? max(spacing, 0) : 6
  }

  public init(_ title: String, spacing: Float = 6, @ViewBuilder icon: () -> Icon)
  where Title == Text {
    self.inferredTitle = title
    self.titleView = Text(title)
    self.iconView = icon()
    self.spacing = spacing.isFinite ? max(spacing, 0) : 6
  }

  public init(_ title: String, badge: String, spacing: Float = 6)
  where Title == Text, Icon == LabelBadgeView {
    self.inferredTitle = title
    self.titleView = Text(title)
    self.iconView = LabelBadgeView(badge)
    self.spacing = spacing.isFinite ? max(spacing, 0) : 6
  }

  @AppActor
  public var body: some View {
    let fg = isEnabled ? theme.palette.foreground : theme.palette.foregroundSubtle
    let styledTitle = AnyView(titleView.foregroundStyle(fg))
    let styledIcon = AnyView(iconView)
    let config = LabelStyleConfiguration(title: styledTitle, icon: styledIcon)

    let content: AnyView =
      switch labelStyle.builtInKind {
      case .automatic, .titleAndIcon:
        AnyView(
          HStack(alignment: .center, spacing: spacing) {
            styledIcon
            styledTitle
          }
        )
      case .iconOnly:
        styledIcon
      case .titleOnly:
        styledTitle
      case nil:
        labelStyle.makeBody(configuration: config)
      }

    return
      content
      .accessibilityRole(.group)
      .updatingStyle { patch in
        if let inferredTitle {
          patch.label = inferredTitle
          patch.assigned.insert(.label)
        }
      }
  }
}
