import Observation
import Serena
import SerenaKit

/// Primary Appearance settings pane showcasing visual Light/Dark/Auto mode cards, accent color
/// swatches, portal-routed `Picker(.menu)`, ticked `Slider`, `Stepper`, compact macOS `Toggle`s,
/// icon-indented separators, `NavigationLink` drill-downs, and `DisclosureGroup`.
struct AppearanceSettingsPane: View {
  @Bindable var model: SettingsModel
  @Environment(\.theme) private var theme

  var body: some View {
    Form {
      Section {
        appearanceModeRow()
        accentColorRow()
        Toggle("Allow wallpaper tinting in windows", isOn: $model.allowWallpaperTinting)
          .frame(minHeight: 24)
          .id("settings-wallpaper-tinting")
      }

      interfaceAndScrollingSection()
      behaviorAndSystemSection()
    }
    .formStyle(.grouped)
    .id("settings-appearance-pane")
  }

  @AppActor
  private func interfaceAndScrollingSection() -> some View {
    Section("Interface & Scrolling") {
      Picker("Sidebar icon size", selection: $model.sidebarIconSize) {
        Text("Small").tag("Small")
        Text("Medium").tag("Medium")
        Text("Large").tag("Large")
      }
      .pickerStyle(.menu)
      .id("settings-sidebar-size-picker")

      Picker("Show scroll bars", selection: $model.scrollBarMode) {
        Text("Automatically based on mouse or trackpad").tag("Automatically")
        Text("When scrolling").tag("When scrolling")
        Text("Always").tag("Always")
      }
      .pickerStyle(.menu)
      .id("settings-scrollbar-picker")

      Picker("Default web browser", selection: $model.defaultBrowser) {
        Text("Safari").tag("Safari")
        Text("Arc").tag("Arc")
        Text("Google Chrome").tag("Google Chrome")
        Text("Firefox").tag("Firefox")
      }
      .pickerStyle(.menu)
      .id("settings-browser-picker")

      Slider(
        value: $model.textSizeScale,
        in: 0...4,
        step: 1,
        ticks: [0, 1, 2, 3, 4]
      ) {
        Text("Text size")
      }
      .id("settings-text-size-slider")

      Stepper("Repeat delay", value: $model.repeatDelay, in: 1...6)
        .id("settings-repeat-delay-stepper")
    }
  }

  @AppActor
  private func behaviorAndSystemSection() -> some View {
    Section("Behavior & System") {
      Toggle("Auto-hide menu bar", isOn: $model.autoHideMenuBar)
        .frame(minHeight: 24)
        .id("settings-autohide-menubar")
      SwitchRow(
        "Reduce motion",
        description: "Limit animations and movement in the interface.",
        isOn: $model.reduceMotion
      )
      .switchAppearance(.outlinedWhenOff)
      .id("settings-reduce-motion")

      LabeledContent {
        Text("SerenaMetal · 120 Hz")
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(theme.palette.foregroundMuted)
      } label: {
        HStack(alignment: .center, spacing: 10) {
          SettingsIconBadge(
            symbolName: "sparkles",
            fillColor: Color.srgb(red: 0.45, green: 0.36, blue: 0.94)
          )
          Text("Graphics Engine")
        }
      }
      .listRowSeparatorInsets(leading: 36, trailing: 0)
      .id("settings-graphics-engine-row")

      NavigationLink(value: SettingsRoute.aboutMac) {
        HStack(alignment: .center, spacing: 10) {
          SettingsIconBadge(
            symbolName: "laptopcomputer",
            fillColor: Color.srgb(red: 0.44, green: 0.47, blue: 0.54)
          )
          Text("About This Mac")
        }
      }
      .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
      .listRowSeparatorInsets(leading: 36, trailing: 0)
      .accessibilityLabel("About This Mac")
      .id("settings-link-about")

      NavigationLink(value: SettingsRoute.softwareUpdate) {
        HStack(alignment: .center, spacing: 10) {
          SettingsIconBadge(
            symbolName: "gearshape.fill",
            fillColor: Color.srgb(red: 0.56, green: 0.56, blue: 0.58)
          )
          Text("Software Update")
          Spacer()
          Text("1")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Color.white)
            .padding(horizontal: 6, vertical: 1)
            .background(Color.srgb(red: 0.95, green: 0.25, blue: 0.24))
            .cornerRadius(theme.radii.pill)
        }
      }
      .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
      .listRowSeparatorInsets(leading: 36, trailing: 0)
      .accessibilityLabel("Software Update")
      .id("settings-link-update")

      DisclosureGroup("Advanced Display Options", isExpanded: $model.advancedDisplayExpanded) {
        Toggle("True Tone", isOn: $model.trueTone)
          .frame(minHeight: 24)
          .id("settings-advanced-truetone")
        Toggle("Reference HDR Mode", isOn: $model.hdrReferenceMode)
          .frame(minHeight: 24)
          .id("settings-advanced-hdr")
      }
      .id("settings-advanced-display-disclosure")
    }
  }

  @AppActor
  private func appearanceModeRow() -> some View {
    LabeledContent("Appearance") {
      HStack(alignment: .center, spacing: 12) {
        ForEach(AppearanceMode.allCases, id: \.self) { mode in
          appearancePreviewCard(mode)
        }
      }
    }
    .id("settings-appearance-mode-row")
  }

  @AppActor
  private func appearancePreviewCard(_ mode: AppearanceMode) -> some View {
    let selected = model.appearanceMode == mode
    return Button {
      model.appearanceMode = mode
    } label: {
      VStack(alignment: .center, spacing: 5) {
        miniDesktopThumbnail(mode: mode, selected: selected)
        Text(mode.title)
          .font(.system(size: 11.5, weight: selected ? .semiBold : .regular))
          .foregroundStyle(selected ? theme.palette.foreground : theme.palette.foregroundMuted)
      }
    }
    .buttonStyle(.plain)
    .cursor(.pointer)
    .accessibilityLabel("\(mode.title) Appearance")
    .id("settings-mode-\(mode.rawValue)")
  }

  @AppActor
  private func miniDesktopThumbnail(mode: AppearanceMode, selected: Bool) -> some View {
    let lightTop = Color.srgb(red: 0.72, green: 0.86, blue: 0.99)
    let lightBot = Color.srgb(red: 0.95, green: 0.80, blue: 0.86)
    let darkTop = Color.srgb(red: 0.14, green: 0.19, blue: 0.34)
    let darkBot = Color.srgb(red: 0.30, green: 0.18, blue: 0.42)
    let windowFill: Color =
      mode == .dark
      ? Color.srgb(red: 0.16, green: 0.17, blue: 0.21)
      : Color.srgb(red: 0.98, green: 0.98, blue: 0.99)
    let sidebarFill: Color =
      mode == .dark
      ? Color.srgb(red: 0.21, green: 0.22, blue: 0.27)
      : Color.srgb(red: 0.91, green: 0.92, blue: 0.95)
    let bgGradient: LinearGradient =
      switch mode {
      case .light:
        LinearGradient(
          colors: [lightTop, lightBot], startPoint: .topLeading, endPoint: .bottomTrailing
        )
      case .dark:
        LinearGradient(
          colors: [darkTop, darkBot], startPoint: .topLeading, endPoint: .bottomTrailing
        )
      case .auto:
        LinearGradient(
          colors: [lightTop, darkTop], startPoint: .leading, endPoint: .trailing
        )
      }
    return ZStack(alignment: .center) {
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .fill(bgGradient)
        .frame(width: 64, height: 42)
      HStack(alignment: .center, spacing: 0) {
        Box().frame(width: 14, height: 24).background(sidebarFill)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 2) {
            Circle().fill(Color.srgb(red: 0.98, green: 0.38, blue: 0.36)).frame(width: 4, height: 4)
            Circle().fill(Color.srgb(red: 0.98, green: 0.74, blue: 0.24)).frame(width: 4, height: 4)
            Circle().fill(Color.srgb(red: 0.28, green: 0.80, blue: 0.36)).frame(width: 4, height: 4)
          }
          Box()
            .frame(width: 24, height: 4)
            .background(model.accentSwatch.color.scaledOpacity(by: 0.75))
            .cornerRadius(2)
          Box()
            .frame(width: 18, height: 3)
            .background(theme.palette.foregroundSubtle.scaledOpacity(by: 0.35))
            .cornerRadius(1.5)
        }
        .padding(4)
        .frame(width: 34, height: 24)
        .background(windowFill)
      }
      .cornerRadius(4)
      .border(Color.black.scaledOpacity(by: 0.16), width: 0.75)
    }
    .frame(width: 64, height: 42)
    .overlay {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(
          selected ? theme.palette.accent : theme.palette.border,
          lineWidth: selected ? 2.5 : 1
        )
    }
    .cornerRadius(8)
  }

  @AppActor
  private func accentColorRow() -> some View {
    LabeledContent("Accent color") {
      HStack(alignment: .center, spacing: 2) {
        ForEach(AccentSwatch.allCases) { swatch in
          let selected = model.accentSwatch == swatch
          Button {
            model.accentSwatch = swatch
          } label: {
            ZStack(alignment: .center) {
              Circle()
                .fill(swatch.color)
                .frame(width: 18, height: 18)
              if selected {
                Circle()
                  .fill(Color.white)
                  .frame(width: 6, height: 6)
              }
            }
            .frame(width: 18, height: 18)
          }
          .buttonStyle(.plain)
          .frame(width: 24, height: 24)
          .cursor(.pointer)
          .accessibilityLabel("\(swatch.title) Accent")
          .id("settings-accent-\(swatch.rawValue)")
        }
      }
    }
    .id("settings-accent-color-row")
  }
}

/// General settings pane with Handoff, AirDrop, Default Browser, and About/Update drill-downs.
struct GeneralSettingsPane: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Form {
      Section("Device & Updates") {
        NavigationLink(value: SettingsRoute.aboutMac) {
          HStack(alignment: .center, spacing: 10) {
            SettingsIconBadge(
              symbolName: "laptopcomputer",
              fillColor: Color.srgb(red: 0.44, green: 0.47, blue: 0.54)
            )
            Text("About")
          }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowSeparatorInsets(leading: 36, trailing: 0)
        .accessibilityLabel("About")

        NavigationLink(value: SettingsRoute.softwareUpdate) {
          HStack(alignment: .center, spacing: 10) {
            SettingsIconBadge(
              symbolName: "gearshape.fill",
              fillColor: Color.srgb(red: 0.56, green: 0.56, blue: 0.58)
            )
            Text("Software Update")
          }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowSeparatorInsets(leading: 36, trailing: 0)
        .accessibilityLabel("Software Update")
      }

      Section("AirDrop & Handoff") {
        Picker("AirDrop", selection: $model.airDropPolicy) {
          Text("Receiving Off").tag("Receiving Off")
          Text("Contacts Only").tag("Contacts Only")
          Text("Everyone").tag("Everyone")
        }
        .pickerStyle(.menu)
        Toggle("Allow Handoff between this Mac and iCloud devices", isOn: $model.allowHandoff)
          .frame(minHeight: 24)
        Picker("Default web browser", selection: $model.defaultBrowser) {
          Text("Safari").tag("Safari")
          Text("Arc").tag("Arc")
          Text("Google Chrome").tag("Google Chrome")
        }
        .pickerStyle(.menu)
      }
    }
    .formStyle(.grouped)
    .id("settings-general-pane")
  }
}

/// Sound settings pane with ticked alert volume slider, device pickers, and UI sound toggles.
struct SoundSettingsPane: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Form {
      Section("Sound Effects") {
        Picker("Alert sound", selection: $model.alertSound) {
          Text("Boop").tag("Boop")
          Text("Breeze").tag("Breeze")
          Text("Crystal").tag("Crystal")
          Text("Submerge").tag("Submerge")
        }
        .pickerStyle(.menu)
        .id("settings-sound-alert-picker")

        Slider(
          value: $model.alertVolume,
          in: 0...1,
          step: 0.05,
          ticks: [0, 0.25, 0.5, 0.75, 1.0]
        ) {
          Text("Alert volume")
        }
        .id("settings-sound-volume-slider")

        Toggle("Play sound on startup", isOn: $model.playStartupSound)
          .frame(minHeight: 24)
        Toggle("Play user interface sound effects", isOn: $model.playUISoundEffects)
          .frame(minHeight: 24)
        Toggle("Play feedback when volume is changed", isOn: $model.playVolumeFeedback)
          .frame(minHeight: 24)
      }

      Section("Output & Input") {
        Picker("Output device", selection: $model.outputDevice) {
          Text("MacBook Pro Speakers").tag("MacBook Pro Speakers")
          Text("Studio Display Audio").tag("Studio Display Audio")
          Text("AirPods Max").tag("AirPods Max")
        }
        .pickerStyle(.menu)
        LabeledContent("Sample Rate", value: "48.0 kHz · 24-bit")
      }
    }
    .formStyle(.grouped)
    .id("settings-sound-pane")
  }
}

/// Displays settings pane with brightness ticks, True Tone, ProMotion picker, and DisclosureGroup.
struct DisplaysSettingsPane: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Form {
      Section("Built-in Liquid Retina XDR Display") {
        Slider(
          value: $model.brightness,
          in: 0...1,
          step: 0.05,
          ticks: [0, 0.25, 0.5, 0.75, 1.0]
        ) {
          Text("Brightness")
        }
        .id("settings-displays-brightness")

        Toggle("Automatically adjust brightness", isOn: $model.autoBrightness)
          .frame(minHeight: 24)
        Toggle("True Tone", isOn: $model.trueTone)
          .frame(minHeight: 24)
          .id("settings-displays-truetone")

        Picker("Color profile", selection: $model.colorProfile) {
          Text("Apple XDR Display (P3-1600 nits)").tag("Apple XDR Display (P3-1600 nits)")
          Text("Display P3").tag("Display P3")
          Text("sRGB IEC61966-2.1").tag("sRGB IEC61966-2.1")
        }
        .pickerStyle(.menu)

        Picker("Refresh rate", selection: $model.refreshRate) {
          Text("ProMotion (120 Hz)").tag("ProMotion (120 Hz)")
          Text("60 Hertz").tag("60 Hertz")
          Text("48 Hertz").tag("48 Hertz")
        }
        .pickerStyle(.menu)
      }

      Section {
        DisclosureGroup("Advanced Display Options", isExpanded: $model.advancedDisplayExpanded) {
          Toggle("Night Shift schedule", isOn: $model.nightShiftEnabled)
            .frame(minHeight: 24)
          Toggle("Reference HDR Mode", isOn: $model.hdrReferenceMode)
            .frame(minHeight: 24)
          LabeledContent("Metal Swapchain", value: "CAMetalLayer · presentsWithTransaction")
        }
        .id("settings-displays-advanced")
      }
    }
    .formStyle(.grouped)
    .id("settings-displays-pane")
  }
}
