import Observation
import Serena
import SerenaKit
import SerenaRender

/// 24×24 continuous-squircle colored badge with optional `.glowEffect(.soft)` when selected.
struct LauncherAppBadge: View {
  let item: LauncherItem
  let isSelected: Bool

  var body: some View {
    let badge = ZStack(alignment: .center) {
      RoundedRectangle(cornerRadius: 6.5, style: .continuous)
        .fill(
          LinearGradient(
            colors: [item.badgeStart, item.badgeEnd],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        )
        .frame(width: 24, height: 24)
      Image(systemName: item.symbolName, size: 13)
        .foregroundStyle(Color.white)
    }
    .frame(width: 24, height: 24)
    .flexShrink(0)

    if isSelected {
      badge.glowEffect(color: item.badgeStart, radius: 10, intensity: 0.65, style: .soft)
    } else {
      badge
    }
  }
}

/// Bottom Raycast-style status footer with brand mark, primary action button, and Actions popover.
struct LauncherFooterBar: View {
  @Bindable var model: LauncherModel
  let isDark: Bool
  @Environment(\.theme) private var theme

  var body: some View {
    let footerBg: Color =
      isDark
      ? Color.srgb(red: 0.05, green: 0.06, blue: 0.10, alpha: 0.38)
      : Color.srgb(red: 0.92, green: 0.94, blue: 0.98, alpha: 0.45)
    let mutedFg: Color =
      isDark
      ? Color.srgb(red: 0.68, green: 0.74, blue: 0.86)
      : Color.srgb(red: 0.32, green: 0.38, blue: 0.50)

    HStack(alignment: .center, spacing: 10) {
      brandStatus(mutedFg: mutedFg)

      Spacer()

      Button {
        model.runSelectedCommand()
      } label: {
        HStack(alignment: .center, spacing: 6) {
          Text("Open Command")
            .font(.system(size: 12, weight: .semiBold))
            .foregroundStyle(theme.palette.foreground)
            .fixedSize(horizontal: true, vertical: false)
          Keycap("↩")
        }
        .padding(horizontal: 6, vertical: 3)
      }
      .buttonStyle(.plain)
      .cursor(.pointer)
      .accessibilityLabel("Open Command")
      .id("launcher-open-btn")

      Box()
        .frame(width: 1, height: 14)
        .background(mutedFg.scaledOpacity(by: 0.3))

      Button {
        model.toggleActions()
      } label: {
        HStack(alignment: .center, spacing: 6) {
          Text("Actions")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(mutedFg)
            .fixedSize(horizontal: true, vertical: false)
          Keycap("⌘K")
        }
        .padding(horizontal: 6, vertical: 3)
      }
      .buttonStyle(.plain)
      .cursor(.pointer)
      .accessibilityLabel("Actions")
      .popover(isPresented: $model.isActionsOpen, arrowEdge: .bottom) {
        LauncherActionsPopoverView(model: model, isDark: isDark)
      }
      .id("launcher-actions-btn")
    }
    .padding(horizontal: 14, vertical: 0)
    .frame(width: .percent(1.0), height: .points(40))
    .background(footerBg)
  }

  @AppActor
  private func brandStatus(mutedFg: Color) -> some View {
    HStack(alignment: .center, spacing: 7) {
      ZStack(alignment: .center) {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(
            LinearGradient(
              colors: [
                Color.srgb(red: 1.0, green: 0.36, blue: 0.36),
                Color.srgb(red: 0.68, green: 0.30, blue: 1.0),
              ],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          .frame(width: 18, height: 18)
        Image(systemName: "bolt.fill", size: 10)
          .foregroundStyle(Color.white)
      }
      .frame(width: 18, height: 18)

      Text(model.statusMessage ?? "Serena Launcher")
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(mutedFg)
        .lineLimit(1)
        .id("launcher-footer-status")
    }
  }
}

/// Raycast-style Actions popover hosting a `NavigationStack` for command action drill-down.
struct LauncherActionsPopoverView: View {
  @Bindable var model: LauncherModel
  let isDark: Bool
  @Environment(\.theme) private var theme

  var body: some View {
    let title = model.selectedItem?.title ?? "Command"
    NavigationStack(path: $model.actionNavPath) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .center, spacing: 8) {
          Text("Actions for \(title)")
            .font(.system(size: 11.5, weight: .semiBold))
            .foregroundStyle(theme.palette.foregroundMuted)
            .lineLimit(1)
          Spacer()
          Button {
            model.toggleActions()
          } label: {
            Image(systemName: "xmark.circle.fill", size: 13)
              .foregroundStyle(theme.palette.foregroundMuted)
          }
          .buttonStyle(.plain)
          .frame(width: 24, height: 24)
          .cursor(.pointer)
          .accessibilityLabel("Close Actions")
          .id("launcher-actions-close")
        }
        .padding(horizontal: 8, vertical: 1)

        Divider()

        ForEach(model.actionsForSelected, id: \.id) { action in
          actionRow(action)
        }
      }
      .padding(8)
      .navigationDestination(for: String.self) { route in
        actionDetailPane(route: route, commandTitle: title)
      }
    }
    .frame(width: 288, height: 252)
    .id("launcher-actions-popover")
  }

  @AppActor
  private func actionRow(_ action: LauncherAction) -> some View {
    Button {
      if let route = action.detailRoute {
        model.actionNavPath.append(route)
      } else if action.id == "copy-answer" {
        model.copyCalculatorAnswer()
        model.toggleActions()
      } else {
        model.runSelectedCommand()
      }
    } label: {
      HStack(alignment: .center, spacing: 9) {
        Image(systemName: action.symbolName, size: 13)
          .foregroundStyle(theme.palette.accent)
          .frame(width: 16, height: 16)
        Text(action.title)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(theme.palette.foreground)
          .lineLimit(1)
        Spacer()
        if action.detailRoute != nil {
          Image(systemName: "chevron.right", size: 11)
            .foregroundStyle(theme.palette.foregroundMuted)
        } else {
          Keycap(action.shortcut)
        }
      }
      .padding(horizontal: 8, vertical: 6)
      .cornerRadius(7)
    }
    .buttonStyle(.plain)
    .cursor(.pointer)
    .accessibilityLabel(action.title)
    .id("launcher-action-\(action.id)")
  }

  @AppActor
  private func actionDetailPane(route: String, commandTitle: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 6) {
        Button {
          if !model.actionNavPath.isEmpty {
            model.actionNavPath.removeLast()
          }
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "chevron.left", size: 11)
              .foregroundStyle(theme.palette.accent)
            Text("Back")
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(theme.palette.accent)
          }
        }
        .buttonStyle(.plain)
        .frame(minWidth: 24, minHeight: 24)
        .cursor(.pointer)
        .accessibilityLabel("Back")
        .id("launcher-actions-back")
        Spacer()
        Text(route == "hotkey" ? "Global Hotkey" : "Extension Details")
          .font(.system(size: 12, weight: .semiBold))
          .foregroundStyle(theme.palette.foreground)
      }

      Divider()

      if route == "hotkey" {
        VStack(alignment: .leading, spacing: 6) {
          Text(commandTitle)
            .font(.system(size: 13, weight: .semiBold))
            .foregroundStyle(theme.palette.foreground)
          Text("Active summon shortcut: ⌘Space (non-activating OverlayPanel)")
            .font(.system(size: 11.5, weight: .regular))
            .foregroundStyle(theme.palette.foregroundMuted)
          HStack(spacing: 6) {
            Keycap("⌘")
            Keycap("Space")
          }
        }
        .id("launcher-hotkey-detail")
      } else {
        VStack(alignment: .leading, spacing: 6) {
          Text(commandTitle)
            .font(.system(size: 13, weight: .semiBold))
            .foregroundStyle(theme.palette.foreground)
          Text("Backed by SerenaMetal LiquidGlass, 120 Hz MotionScene, and fitHeight autosizing.")
            .font(.system(size: 11.5, weight: .regular))
            .foregroundStyle(theme.palette.foregroundMuted)
        }
        .id("launcher-ext-detail")
      }
      Spacer()
    }
    .padding(10)
  }
}
