import Observation
import Serena
import SerenaKit

/// Top-level macOS System Settings replica with unified titlebar, `.windowDragRegion()`,
/// continuous-squircle icon sidebar, and `NavigationStack` detail forms.
struct SettingsView: View {
  @Bindable var model: SettingsModel
  @Environment(\.theme) private var envTheme
  @Environment(\.safeAreaInsets) private var safeArea

  var body: some View {
    let activeTheme = resolvedAccentTheme(from: envTheme)
    VStack(alignment: .leading, spacing: 0) {
      unifiedTitlebar(theme: activeTheme)
      Divider()

      NavigationSplitView(
        columnVisibility: $model.columnVisibility,
        showsHeaderBar: false
      ) {
        SettingsSidebarPane(model: model)
          .navigationSplitViewColumnWidth(min: 215, ideal: 245, max: 300)
      } detail: {
        NavigationStack(path: $model.navigationPath) {
          activeDetailPane()
            .navigationDestination(for: SettingsRoute.self) { route in
              switch route {
              case .aboutMac: AboutMacSubPane()
              case .softwareUpdate: SoftwareUpdateSubPane(model: model)
              }
            }
        }
        .frame(width: .percent(1.0), height: .percent(1.0))
        .background(activeTheme.palette.canvas)
      }
      .navigationSplitViewStyle(.balanced)
      .frame(height: .auto, minHeight: .points(0))
      .flexGrow(1)
      .flexShrink(1)
      .fillCrossAxis()
      .id("settings-split-view")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(activeTheme.palette.canvas)
    .preferredTheme(activeTheme)
    .onChange(of: model.activePane) { _, _ in
      if !model.navigationPath.isEmpty {
        model.navigationPath.removeAll()
      }
    }
    .sheet(isPresented: $model.isResetSheetPresented) {
      ResetDefaultsSheetView(model: model)
    }
    .id("serena-settings-root")
    .accessibilityLabel("System Settings")
  }

  @AppActor
  private func resolvedAccentTheme(from base: Theme) -> Theme {
    var updated: Theme =
      switch model.appearanceMode {
      case .light: .light
      case .dark: .dark
      case .auto: base
      }
    let accent = model.accentSwatch.color
    updated.palette.accent = accent
    updated.palette.focusRing = accent
    let isDark = updated.colorScheme == .dark
    updated.palette.selection = accent.scaledOpacity(by: isDark ? 0.34 : 0.16)
    updated.palette.accentSubtle = accent.scaledOpacity(by: isDark ? 0.24 : 0.12)
    return updated
  }

  @AppActor
  private func unifiedTitlebar(theme: Theme) -> some View {
    let activeTitle = model.navigationPath.last?.title ?? model.activePane.title
    return HStack(alignment: .center, spacing: 10) {
      if safeArea.leading > 0 {
        Box().frame(width: safeArea.leading, height: 1).flexShrink(0)
      }

      Button {
        model.toggleSidebar()
      } label: {
        Image(systemName: "sidebar.left", size: 14)
          .foregroundStyle(theme.palette.foregroundMuted)
          .frame(width: 16, height: 16)
      }
      .buttonStyle(.plain)
      .padding(horizontal: 7, vertical: 5)
      .background(theme.palette.surfaceSubtle)
      .border(theme.palette.border.scaledOpacity(by: 0.7), width: 1)
      .cornerRadius(theme.radii.sm)
      .accessibilityLabel("Toggle Sidebar")
      .cursor(.pointer)
      .id("settings-toolbar-sidebar")

      HStack(alignment: .center, spacing: 8) {
        SettingsIconBadge(pane: model.activePane)
        Text(activeTitle)
          .font(.system(size: 14, weight: .semiBold))
          .foregroundStyle(theme.palette.foreground)
          .fixedSize(horizontal: true, vertical: false)
          .id("settings-titlebar-heading")
      }
      .padding(horizontal: 6, vertical: 4)
      .windowDragRegion()
      .id("settings-titlebar-drag")

      Box()
        .frame(minWidth: 40, minHeight: 28)
        .flexGrow(1)
        .windowDragRegion()

      Button {
        model.isResetSheetPresented = true
      } label: {
        Text("Reset Defaults…")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(theme.palette.foreground)
      }
      .buttonStyle(.plain)
      .padding(horizontal: 10, vertical: 5)
      .background(theme.palette.surfaceSubtle)
      .border(theme.palette.border.scaledOpacity(by: 0.8), width: 1)
      .cornerRadius(theme.radii.sm)
      .cursor(.pointer)
      .flexShrink(0)
      .accessibilityLabel("Reset Defaults")
      .id("settings-reset-button")
    }
    .padding(horizontal: 14, vertical: 0)
    .frame(height: 44)
    .background(theme.palette.surface)
    .fillCrossAxis()
    .flexShrink(0)
    .id("settings-titlebar")
  }

  @AppActor
  private func activeDetailPane() -> AnyView {
    switch model.activePane {
    case .appearance: AnyView(AppearanceSettingsPane(model: model))
    case .general: AnyView(GeneralSettingsPane(model: model))
    case .sound: AnyView(SoundSettingsPane(model: model))
    case .displays: AnyView(DisplaysSettingsPane(model: model))
    case .privacy: AnyView(PrivacySettingsPane(model: model))
    default: AnyView(ConnectivityAndSystemPane(model: model, pane: model.activePane))
    }
  }
}

/// Searchable macOS System Settings sidebar with Apple Account card and squircle badges.
struct SettingsSidebarPane: View {
  @Bindable var model: SettingsModel
  @Environment(\.theme) private var theme

  var body: some View {
    let paneSelection = Binding<SettingsPane?>(
      get: { model.selectedPane },
      set: { next in
        model.selectedPane = next
        if !model.navigationPath.isEmpty {
          model.navigationPath.removeAll()
        }
      }
    )
    VStack(alignment: .leading, spacing: 8) {
      SearchField(
        "Search", text: $model.searchQuery, id: "settings-sidebar-search",
        clearLabel: "Clear Settings Search"
      )
      .margin(.init(leading: 10, trailing: 10))
      .fillCrossAxis()
      appleAccountCard()

      List(selection: paneSelection) {
        ForEach(model.filteredPanes) { pane in
          HStack(alignment: .center, spacing: 9) {
            SettingsIconBadge(pane: pane)
            Text(pane.title)
              .font(
                .system(
                  size: 13,
                  weight: model.activePane == pane ? .semiBold : .regular
                )
              )
              .foregroundStyle(theme.palette.foreground)
              .lineLimit(1)
            Spacer()
          }
          .fillCrossAxis()
          .accessibilityLabel(pane.title)
          .tag(pane)
          .id("settings-sidebar-\(pane.rawValue)")
        }
      }
      .listStyle(.sidebar)
      .flexGrow(1)
      .fillCrossAxis()
      .id("settings-sidebar-list")
    }
    .padding(top: 10, leading: 0, bottom: 8, trailing: 0)
    .fillCrossAxis()
    .flexGrow(1)
    .id("settings-sidebar-pane")
  }

  @AppActor
  private func appleAccountCard() -> some View {
    HStack(alignment: .center, spacing: 10) {
      ZStack(alignment: .center) {
        Circle()
          .fill(
            LinearGradient(
              colors: [
                Color.srgb(red: 0.24, green: 0.56, blue: 0.99),
                Color.srgb(red: 0.44, green: 0.34, blue: 0.92),
              ],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          .frame(width: 36, height: 36)
        Text("AP")
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(Color.white)
      }
      .frame(width: 36, height: 36)
      .flexShrink(0)

      VStack(alignment: .leading, spacing: 1) {
        Text("Avery Park")
          .font(.system(size: 13, weight: .semiBold))
          .foregroundStyle(theme.palette.foreground)
          .lineLimit(1)
        Text("Apple Account, iCloud+")
          .font(.system(size: 11, weight: .regular))
          .foregroundStyle(theme.palette.foregroundMuted)
          .lineLimit(1)
      }
      .flexShrink(1)
      Spacer()
    }
    .padding(horizontal: 10, vertical: 8)
    .background(theme.palette.surface.scaledOpacity(by: 0.8))
    .border(theme.palette.border.scaledOpacity(by: 0.65), width: 1)
    .cornerRadius(theme.radii.md)
    .padding(horizontal: 10, vertical: 0)
    .fillCrossAxis()
    .id("settings-profile-card")
  }
}

/// 20×20 Apple continuous-squircle semantic icon badge used across sidebar & form rows.
struct SettingsIconBadge: View {
  let symbolName: String
  let fillColor: Color
  let multiTone: Bool

  init(pane: SettingsPane) {
    self.symbolName = pane.symbolName
    self.fillColor = pane.badgeColor
    self.multiTone = pane.usesMultiToneBadge
  }

  init(symbolName: String, fillColor: Color, multiTone: Bool = false) {
    self.symbolName = symbolName
    self.fillColor = fillColor
    self.multiTone = multiTone
  }

  var body: some View {
    ZStack(alignment: .center) {
      if multiTone {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(
            LinearGradient(
              colors: [
                Color.srgb(red: 0.14, green: 0.64, blue: 0.99),
                Color.srgb(red: 0.56, green: 0.34, blue: 0.96),
                Color.srgb(red: 0.96, green: 0.34, blue: 0.56),
              ],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          .frame(width: 20, height: 20)
      } else {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(fillColor)
          .frame(width: 20, height: 20)
      }
      Image(systemName: symbolName, size: 11)
        .foregroundStyle(Color.white)
    }
    .frame(width: 20, height: 20)
    .flexShrink(0)
  }
}
