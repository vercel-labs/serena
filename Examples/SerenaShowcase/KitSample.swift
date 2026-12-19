import Serena
import SerenaKit

/// Every interaction is owned by the control. Focus and hover only update the readout.
struct KitSample: View {
  @Bindable var model: KitSampleModel
  let prefix: String
  let styled: Bool
  let disabled: Bool
  @Environment(\.theme) private var theme
  @FocusState private var focus: String?
  @State private var hover: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 18) {
        HStack(alignment: .center, spacing: 12) {
          action
            .id("\(prefix)-action")
            .onHover { track("Send", inside: $0) }
            .focused($focus, equals: "Send")
          Text("\(model.sendCount) sent")
            .foregroundStyle(theme.palette.foregroundMuted)
            .id("\(prefix)-sent")
        }
        Toggle("Auto-sync", isOn: $model.sync)
          .id("\(prefix)-switch")
          .onHover { track("Sync", inside: $0) }
          .focused($focus, equals: "Sync")
        HStack(alignment: .center, spacing: 8) {
          SwitchRow("Badges", description: "Show unread counts.", isOn: $model.badges)
            .id("\(prefix)-row")
            .onHover { track("Badges", inside: $0) }
            .focused($focus, equals: "Badges")
            .flexGrow(1)
            .flexShrink(1)
          Button("Help") { model.showHelp.toggle() }
            .buttonStyle(.borderless)
            .accessibilityLabel("Badge help")
            .id("\(prefix)-help")
            .onHover { track("Help", inside: $0) }
            .focused($focus, equals: "Help")
            .flexShrink(0)
        }
        .fillCrossAxis()
      }
      .fillCrossAxis()
      .switchAppearance(styled ? .outlinedWhenOff : .standard)
      .disabled(disabled)
      if model.showHelp {
        Text("The badge counts unread messages across all inboxes.")
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("\(prefix)-hint")
      }
      HStack(alignment: .center, spacing: 6) {
        Text("Sync \(model.syncWrites) · Badges \(model.badgeWrites)")
        Spacer()
        Text(status).id("\(prefix)-input")
      }
      .fillCrossAxis()
      .font(theme.typography.caption)
      .foregroundStyle(theme.palette.foregroundMuted)
    }
  }

  @AppActor
  @ViewBuilder
  private var action: some View {
    if styled {
      Button {
        model.sendCount += 1
      } label: {
        Text("Send test").padding(horizontal: theme.spacing.lg, vertical: theme.spacing.sm)
      }
      .buttonStyle(ActionButtonStyle())
      .tint(theme.palette.foreground)
      .accessibilityLabel("Send test")
    } else {
      Button("Send test") { model.sendCount += 1 }
    }
  }

  @AppActor
  private func track(_ name: String, inside: Bool) {
    if inside {
      hover = name
    } else if hover == name {
      hover = nil
    }
  }

  @AppActor
  private var status: String {
    if disabled { return "Disabled" }
    if let hover { return "Hover · \(hover)" }
    if let focus { return "Focus · \(focus)" }
    return "Idle"
  }
}
