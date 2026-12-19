import Serena
import SerenaCode
import SerenaKit
import SerenaMarkdown
import SerenaMermaid

/// Semantic badge tint variants used inside `SerenaStudio`.
enum StudioBadgeVariant: UInt8, Sendable, Equatable {
  case neutral
  case accent
  case success
  case warning
}

/// Compact pill badge helper local to `SerenaStudio`.
struct StudioBadge: View {
  let label: String
  let variant: StudioBadgeVariant
  @Environment(\.theme) private var theme

  init(_ label: String, variant: StudioBadgeVariant = .neutral) {
    self.label = label
    self.variant = variant
  }

  var body: some View {
    let (bg, fg): (Color, Color) =
      switch variant {
      case .neutral: (theme.palette.surfaceInteractive, theme.palette.foregroundMuted)
      case .accent: (theme.palette.accentSubtle, theme.palette.accent)
      case .success: (theme.palette.success.scaledOpacity(by: 0.18), theme.palette.success)
      case .warning: (theme.palette.warning.scaledOpacity(by: 0.18), theme.palette.warning)
      }
    Text(label)
      .lineLimit(1)
      .font(theme.typography.caption)
      .fontWeight(.semiBold)
      .foregroundStyle(fg)
      .padding(horizontal: 7, vertical: 2)
      .background(bg)
      .cornerRadius(theme.radii.pill)
  }
}

/// Bordered surface card helper local to `SerenaStudio`.
struct StudioCard<Content: View>: View {
  let padding: Float
  let content: Content
  @Environment(\.theme) private var theme

  init(padding: Float = 10, @ViewBuilder content: () -> Content) {
    self.padding = padding
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      content
    }
    .padding(padding)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
  }
}

/// Severity level for `StudioToastItem` notifications.
enum StudioToastSeverity: UInt8, Sendable, Equatable {
  case info
  case success
  case warning
}

/// Transient toast notification item rendered by `StudioToastStack`.
struct StudioToastItem: Identifiable, Sendable, Equatable {
  let id: String
  let title: String
  let message: Message
  let severity: StudioToastSeverity

  enum Message: Sendable, Equatable {
    case text(String)
    case loopback

    func resolved(with status: StudioLoopbackStatus) -> String {
      switch self {
      case .text(let text): text
      case .loopback: "GET /health 200 OK in \(status.formattedLatency)"
      }
    }
  }
}

/// Bottom-trailing toast overlay local to `SerenaStudio`.
struct StudioToastStack: View {
  let items: [StudioToastItem]
  let loopbackStatus: StudioLoopbackStatus
  let onDismiss: @AppActor (String) -> Void
  @Environment(\.theme) private var theme

  var body: some View {
    if !items.isEmpty {
      VStack(alignment: .trailing, spacing: 0) {
        Spacer()
        HStack(alignment: .bottom, spacing: 0) {
          Spacer()
          VStack(alignment: .leading, spacing: theme.spacing.xs) {
            ForEach(items) { item in
              toastRow(item)
            }
          }
          .frame(width: 284)
          .padding(.bottom, 40)
          .padding(.trailing, 16)
        }
        .fillCrossAxis()
      }
      .frame(width: .percent(1.0), height: .percent(1.0))
    }
  }

  @AppActor
  private func toastRow(_ item: StudioToastItem) -> some View {
    let accent: Color =
      switch item.severity {
      case .info: theme.palette.accent
      case .success: theme.palette.success
      case .warning: theme.palette.warning
      }
    return Toast(
      item.title, message: item.message.resolved(with: loopbackStatus),
      dismissID: "toast-dismiss-\(item.id)", dismissLabel: "Dismiss \(item.title)"
    ) { onDismiss(item.id) }
    .tint(accent)
    .fillCrossAxis()
    .id("toast-\(item.id)")
  }
}

/// Tree node model for `OutlineGroup` in `SerenaStudio`'s explorer sidebar.
struct StudioExplorerItem: Identifiable, Sendable, Equatable {
  let id: String
  let label: String
  let badge: String?
  let children: [StudioExplorerItem]?

  init(
    id: String,
    label: String,
    badge: String? = nil,
    children: [StudioExplorerItem]? = nil
  ) {
    self.id = id
    self.label = label
    self.badge = badge
    self.children = children
  }
}

/// Sort direction for the 50,000-row virtualized events table.
enum StudioSortDirection: UInt8, Sendable, Equatable {
  case ascending
  case descending

  var toggled: Self { self == .ascending ? .descending : .ascending }
}

/// Active sort column and direction for Studio's events table.
struct StudioTableSort: Sendable, Equatable {
  let columnID: String
  let direction: StudioSortDirection
}

/// Compact segmented tab bar for `StudioTab` selection in `SerenaStudio`'s header.
struct StudioTabBar: View {
  let activeTab: StudioTab
  let onSelect: @AppActor (StudioTab) -> Void
  @Environment(\.theme) private var theme

  var body: some View {
    HStack(alignment: .center, spacing: 4) {
      ForEach(StudioTab.allCases, id: \.rawValue) { tab in
        let isSelected = tab == activeTab
        Button(tab.title) { onSelect(tab) }
          .padding(horizontal: 10, vertical: 5)
          .fontSize(12)
          .fontWeight(isSelected ? .semiBold : .regular)
          .background(isSelected ? theme.palette.accent : .clear)
          .foregroundStyle(
            isSelected ? theme.palette.foregroundOnAccent : theme.palette.foregroundMuted
          )
          .cornerRadius(theme.radii.sm)
          .id("studio-tabs.tab.\(tab.rawValue)")
      }
    }
    .padding(3)
    .background(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
  }
}

/// Single command palette entry local to `SerenaStudio`.
struct StudioCommandItem: Identifiable {
  let id: String
  let title: String
  let shortcut: String
  let action: @AppActor () -> Void
}

/// Pluggable fenced code block renderer wiring `SerenaMermaid` and `SerenaCode` into
/// `MarkdownView`.
enum StudioMarkdownBlocks {
  static let renderer: MarkdownCodeBlockRenderer = { infoString, code in
    if infoString.lowercasedASCII() == "mermaid" {
      let diagram = MermaidParser.parse(code)
      if !diagram.isEmpty {
        return AnyView(MermaidDiagramView(diagram: diagram))
      }
    }
    let language = CodeLanguage.fromInfoString(infoString)
    return AnyView(
      CodeView(
        code,
        language: language,
        showLineNumbers: true,
        fontSize: 12.5,
        lineHeight: 19
      )
    )
  }
}
