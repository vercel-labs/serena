import Observation
import Serena
import SerenaKit
import SerenaMotion

/// Full-desktop ambient wallpaper showcase framing `LauncherView` so physical `LiquidGlass`
/// refraction, Fresnel rims, and frosted backdrops visibly bend colorful wallpaper behind it.
struct LauncherShowcaseBackdropView: View {
  @Bindable var model: LauncherModel
  let isDark: Bool

  var body: some View {
    ZStack(alignment: .center) {
      wallpaperBackdrop()
      ambientMenuBar()
      VStack(alignment: .center, spacing: 0) {
        LauncherView(model: model)
      }
      .padding(top: 26, leading: 0, bottom: 0, trailing: 0)
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .id("launcher-showcase-root")
  }

  @AppActor
  private func wallpaperBackdrop() -> some View {
    let colors: [Color] =
      isDark
      ? [
        Color.srgb(red: 0.04, green: 0.06, blue: 0.15),
        Color.srgb(red: 0.11, green: 0.18, blue: 0.44),
        Color.srgb(red: 0.26, green: 0.09, blue: 0.34),
        Color.srgb(red: 0.06, green: 0.25, blue: 0.38),
      ]
      : [
        Color.srgb(red: 0.80, green: 0.88, blue: 0.99),
        Color.srgb(red: 0.94, green: 0.82, blue: 0.96),
        Color.srgb(red: 0.78, green: 0.94, blue: 0.95),
        Color.srgb(red: 0.97, green: 0.89, blue: 0.82),
      ]
    return ZStack(alignment: .center) {
      MeshGradient(colors: colors, speed: 0.28, intensity: 0.24)
        .frame(width: .percent(1.0), height: .percent(1.0))

      ambientOrb(
        colors: [
          Color.srgb(red: 0.18, green: 0.76, blue: 1.0, alpha: isDark ? 0.72 : 0.58),
          Color.srgb(red: 0.18, green: 0.46, blue: 0.98, alpha: isDark ? 0.30 : 0.20),
          Color.clear,
        ],
        diameter: 460,
        offset: (-250, -135)
      )
      ambientOrb(
        colors: [
          Color.srgb(red: 1.0, green: 0.28, blue: 0.58, alpha: isDark ? 0.68 : 0.52),
          Color.srgb(red: 0.66, green: 0.22, blue: 0.96, alpha: isDark ? 0.28 : 0.18),
          Color.clear,
        ],
        diameter: 440,
        offset: (265, -90)
      )
      ambientOrb(
        colors: [
          Color.srgb(red: 0.98, green: 0.56, blue: 0.22, alpha: isDark ? 0.52 : 0.44),
          Color.srgb(red: 0.92, green: 0.26, blue: 0.50, alpha: isDark ? 0.18 : 0.12),
          Color.clear,
        ],
        diameter: 420,
        offset: (-140, 210)
      )
      ambientOrb(
        colors: [
          Color.srgb(red: 0.14, green: 0.90, blue: 0.72, alpha: isDark ? 0.48 : 0.36),
          Color.clear,
        ],
        diameter: 370,
        offset: (220, 190)
      )
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
  }

  @AppActor
  private func ambientOrb(
    colors: [Color],
    diameter: Float,
    offset: (Float, Float)
  ) -> some View {
    Circle()
      .fill(
        RadialGradient(
          colors: colors,
          center: .center,
          startRadius: 10,
          endRadius: diameter * 0.5
        )
      )
      .frame(width: diameter, height: diameter)
      .offset(x: offset.0, y: offset.1)
  }

  @AppActor
  private func ambientMenuBar() -> some View {
    let fg: Color =
      isDark
      ? Color.srgb(red: 0.95, green: 0.96, blue: 1.0, alpha: 0.92)
      : Color.srgb(red: 0.10, green: 0.12, blue: 0.18, alpha: 0.88)
    let barBg: Color =
      isDark
      ? Color.srgb(red: 0.06, green: 0.08, blue: 0.14, alpha: 0.44)
      : Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.46)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 14) {
        HStack(alignment: .center, spacing: 6) {
          Image(systemName: "bolt.fill", size: 12)
            .foregroundStyle(fg)
          Text("Serena")
            .font(.system(size: 12.5, weight: .bold))
            .foregroundStyle(fg)
        }
        Text("File").font(.system(size: 12.5, weight: .medium)).foregroundStyle(fg)
        Text("Edit").font(.system(size: 12.5, weight: .medium)).foregroundStyle(fg)
        Text("Extensions").font(.system(size: 12.5, weight: .medium)).foregroundStyle(fg)
        Text("Window").font(.system(size: 12.5, weight: .medium)).foregroundStyle(fg)
        Spacer()
        HStack(alignment: .center, spacing: 11) {
          Image(systemName: "magnifyingglass", size: 12)
            .foregroundStyle(Color.srgb(red: 0.36, green: 0.74, blue: 1.0))
          Image(systemName: "wifi", size: 12).foregroundStyle(fg)
          Image(systemName: "battery.100", size: 13).foregroundStyle(fg)
          Text("Thu 9:41 AM")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(fg)
        }
      }
      .padding(horizontal: 16, vertical: 0)
      .frame(width: .percent(1.0), height: .points(28))
      .background(barBg)
      Spacer()
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
  }
}

/// Raycast-class floating command palette with Liquid Glass material, instant calculator banner,
/// categorized command rows, 120 Hz springy matched-geometry selection pill, and Actions popover.
struct LauncherView: View {
  @Bindable var model: LauncherModel
  @Namespace private var selectionNS
  @Environment(\.theme) private var theme
  @Environment(\.globalShortcuts) private var globalShortcuts
  @Environment(\.togglePanel) private var togglePanel

  var body: some View {
    let isDark = theme.colorScheme == .dark
    let paletteTint: Color =
      isDark
      ? Color.srgb(red: 0.08, green: 0.09, blue: 0.14, alpha: 0.62)
      : Color.srgb(red: 0.96, green: 0.97, blue: 0.99, alpha: 0.68)

    VStack(alignment: .leading, spacing: 0) {
      searchHeader(isDark: isDark)
      hairlineDivider(isDark: isDark)

      if let calc = model.activeCalculator {
        calculatorBanner(calc, isDark: isDark)
      }

      commandListArea(isDark: isDark)
      hairlineDivider(isDark: isDark)
      LauncherFooterBar(model: model, isDark: isDark)
    }
    .frame(width: 680)
    .glassEffect(
      .regular.tint(paletteTint).interactive(),
      in: RoundedRectangle(cornerRadius: 16, style: .continuous)
    )
    .shadow(
      color: Color.srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: isDark ? 0.56 : 0.22),
      radius: 28,
      x: 0,
      y: 16
    )
    .onAppear {
      model.registerGlobalHotkey(in: globalShortcuts, togglePanel: togglePanel)
    }
    .onKeyDown { key in
      handlePaletteKey(key)
    }
    .id("serena-launcher-palette")
    .accessibilityLabel("Serena Launcher Command Palette")
  }

  @AppActor
  private func handlePaletteKey(_ key: KeyEvent) -> Bool {
    guard key.isDown else { return false }
    switch key.code {
    case .arrowDown:
      model.moveSelection(delta: 1)
      return true
    case .arrowUp:
      model.moveSelection(delta: -1)
      return true
    case .enter:
      model.runSelectedCommand()
      return true
    case .escape:
      if model.isActionsOpen {
        model.toggleActions()
      } else {
        #if os(macOS)
          togglePanel(id: "launcher")
        #else
          model.query = ""
        #endif
      }
      return true
    case .k where key.modifiers.contains(.meta):
      model.toggleActions()
      return true
    default:
      return false
    }
  }

  @AppActor
  private func searchHeader(isDark: Bool) -> some View {
    let iconColor: Color =
      isDark
      ? Color.srgb(red: 0.64, green: 0.72, blue: 0.88)
      : Color.srgb(red: 0.34, green: 0.40, blue: 0.52)
    let countBg: Color =
      isDark
      ? Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.09)
      : Color.srgb(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.07)
    let countFg: Color =
      isDark
      ? Color.srgb(red: 0.76, green: 0.82, blue: 0.94)
      : Color.srgb(red: 0.28, green: 0.34, blue: 0.46)

    return HStack(alignment: .center, spacing: 12) {
      Image(systemName: "magnifyingglass", size: 17)
        .foregroundStyle(iconColor)
        .frame(width: 20, height: 20)
        .flexShrink(0)

      TextField("Search apps, commands, or calculate…", text: $model.query)
        .textFieldStyle(.plain)
        .font(.system(size: 16.5, weight: .regular))
        .foregroundStyle(theme.palette.foreground)
        .flexGrow(1)
        .flexShrink(1)
        .onKeyDown { key in handlePaletteKey(key) }
        .id("launcher-search-field")

      HStack(alignment: .center, spacing: 6) {
        Text("\(model.filteredItems.count) results")
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(countFg)
          .contentTransition(.numericText())
          .animation(.snappy(duration: 0.20), value: model.filteredItems.count)
          .padding(horizontal: 8, vertical: 3)
          .background(countBg)
          .cornerRadius(999)
          .fixedSize(horizontal: true, vertical: false)
          .id("launcher-result-count")

        Keycap("⌘K")
      }
      .flexShrink(0)
    }
    .padding(horizontal: 16, vertical: 13)
    .frame(width: .percent(1.0), height: .points(54))
  }

  @AppActor
  private func calculatorBanner(_ calc: CalculatorAnswer, isDark: Bool) -> some View {
    let cardBg: Color =
      isDark
      ? Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.07)
      : Color.srgb(red: 0.08, green: 0.12, blue: 0.22, alpha: 0.05)
    let borderCol: Color =
      isDark
      ? Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14)
      : Color.srgb(red: 0.08, green: 0.12, blue: 0.22, alpha: 0.12)
    let subtleFg: Color =
      isDark
      ? Color.srgb(red: 0.66, green: 0.74, blue: 0.88)
      : Color.srgb(red: 0.34, green: 0.40, blue: 0.52)

    return HStack(alignment: .center, spacing: 14) {
      HStack(alignment: .center, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(calc.expression)
            .font(.system(size: 13, weight: .medium, design: .monospaced))
            .foregroundStyle(subtleFg)
          Text("Expression")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(subtleFg.scaledOpacity(by: 0.75))
        }

        Image(systemName: "arrow.right", size: 13)
          .foregroundStyle(subtleFg.scaledOpacity(by: 0.7))

        VStack(alignment: .leading, spacing: 1) {
          Text(calc.result)
            .font(.system(size: 21, weight: .bold, design: .monospaced))
            .foregroundStyle(theme.palette.foreground)
            .contentTransition(.numericText())
            .id("launcher-calc-result")
          Text(calc.unitNote)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Color.srgb(red: 0.34, green: 0.82, blue: 0.98))
        }
      }
      .flexGrow(1)

      copyAnswerButton()
    }
    .padding(horizontal: 14, vertical: 10)
    .background(cardBg)
    .border(borderCol, width: 1)
    .cornerRadius(11)
    .padding(top: 10, leading: 12, bottom: 4, trailing: 12)
    .fillCrossAxis()
    .id("launcher-calc-banner")
  }

  @AppActor
  private func copyAnswerButton() -> some View {
    Button {
      model.copyCalculatorAnswer()
    } label: {
      HStack(alignment: .center, spacing: 6) {
        Image(
          systemName: model.copiedAnswer ? "checkmark.circle.fill" : "doc.on.clipboard",
          size: 12
        )
        .foregroundStyle(Color.white)
        Text(model.copiedAnswer ? "Copied" : "Copy Answer")
          .font(.system(size: 12, weight: .semiBold))
          .foregroundStyle(Color.white)
          .fixedSize(horizontal: true, vertical: false)
        Keycap("⌘↩", colorScheme: .dark)
      }
      .padding(horizontal: 11, vertical: 6)
      .background(
        LinearGradient(
          colors: [
            Color.srgb(red: 0.32, green: 0.48, blue: 1.0, alpha: 0.88),
            Color.srgb(red: 0.56, green: 0.34, blue: 0.98, alpha: 0.88),
          ],
          startPoint: .leading,
          endPoint: .trailing
        )
      )
      .cornerRadius(9)
      .shimmerEffect(
        color: .white,
        speed: 0.38,
        angle: 0.42,
        intensity: 0.36,
        bandWidth: 0.28
      )
    }
    .buttonStyle(.plain)
    .cursor(.pointer)
    .accessibilityLabel("Copy Answer")
    .id("launcher-copy-calc")
  }
}

extension LauncherView {
  @AppActor
  private func commandListArea(isDark: Bool) -> some View {
    let pillFill: Color =
      isDark
      ? Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.15)
      : Color.srgb(red: 0.16, green: 0.38, blue: 0.94, alpha: 0.15)
    let pillBorder: Color =
      isDark
      ? Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.24)
      : Color.srgb(red: 0.16, green: 0.38, blue: 0.94, alpha: 0.30)
    let activeID = model.effectiveSelectedID

    return ZStack(alignment: .topLeading) {
      if activeID != nil {
        Box()
          .frame(width: 660, height: 38)
          .background(pillFill)
          .border(pillBorder, width: 1)
          .cornerRadius(9)
          .matchedGeometryEffect(id: "selection", in: selectionNS, isSource: false)
          .motion(.spring(.snappy))
          .animation(.snappy(duration: 0.22, extraBounce: 0.08), value: activeID ?? "")
          .id("launcher-selection-pill")
      }

      VStack(alignment: .leading, spacing: 2) {
        if model.groupedItems.isEmpty {
          HStack(alignment: .center, spacing: 8) {
            Image(systemName: "magnifyingglass", size: 15)
              .foregroundStyle(theme.palette.foregroundMuted)
            Text("No commands matching \"\(model.query)\"")
              .font(.system(size: 13.5, weight: .medium))
              .foregroundStyle(theme.palette.foregroundMuted)
          }
          .padding(horizontal: 16, vertical: 24)
          .id("launcher-empty-state")
        } else {
          ForEach(model.groupedItems, id: \.category) { group in
            categoryHeader(group.category.rawValue, isDark: isDark)
            ForEach(group.items, id: \.id) { item in
              commandRow(item, isSelected: item.id == activeID, isDark: isDark)
            }
          }
        }
      }
      .padding(horizontal: 10, vertical: 6)
      .frame(width: .percent(1.0))
    }
    .frame(width: .percent(1.0))
  }

  @AppActor
  private func categoryHeader(_ title: String, isDark: Bool) -> some View {
    let color: Color =
      isDark
      ? Color.srgb(red: 0.62, green: 0.68, blue: 0.80)
      : Color.srgb(red: 0.38, green: 0.44, blue: 0.56)
    return Text(title)
      .font(.system(size: 11, weight: .semiBold))
      .foregroundStyle(color)
      .padding(top: 5, leading: 10, bottom: 2, trailing: 10)
  }

  @AppActor
  private func commandRow(_ item: LauncherItem, isSelected: Bool, isDark: Bool) -> some View {
    let subtitleColor: Color =
      isDark
      ? Color.srgb(red: 0.68, green: 0.74, blue: 0.86, alpha: isSelected ? 0.92 : 0.74)
      : Color.srgb(red: 0.32, green: 0.38, blue: 0.50, alpha: isSelected ? 0.95 : 0.78)
    let tagBg: Color =
      isDark
      ? Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: isSelected ? 0.18 : 0.07)
      : Color.srgb(red: 0.06, green: 0.10, blue: 0.18, alpha: isSelected ? 0.12 : 0.06)
    let tagFg: Color =
      if isSelected {
        isDark
          ? Color.srgb(red: 0.96, green: 0.98, blue: 1.0)
          : Color.srgb(red: 0.10, green: 0.14, blue: 0.24)
      } else {
        subtitleColor
      }

    return Button {
      model.selectItem(item.id)
    } label: {
      HStack(alignment: .center, spacing: 11) {
        LauncherAppBadge(item: item, isSelected: isSelected)

        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(item.title)
            .font(.system(size: 13.5, weight: isSelected ? .semiBold : .medium))
            .foregroundStyle(theme.palette.foreground)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)

          Text(item.subtitle)
            .font(.system(size: 12, weight: .regular))
            .foregroundStyle(subtitleColor)
            .lineLimit(1)
            .flexShrink(1)
        }
        .flexShrink(1)

        Spacer()

        HStack(alignment: .center, spacing: 6) {
          Text(item.accessoryTag)
            .font(.system(size: 11, weight: isSelected ? .semiBold : .medium))
            .foregroundStyle(tagFg)
            .padding(horizontal: 8, vertical: 2)
            .background(tagBg)
            .cornerRadius(5)
            .fixedSize(horizontal: true, vertical: false)

          Keycap(item.shortcutHint)
        }
        .flexShrink(0)
      }
      .padding(horizontal: 10, vertical: 0)
      .frame(width: .percent(1.0), height: .points(38))
      .matchedGeometryEffect(
        id: isSelected ? "selection" : "row-idle-\(item.id)",
        in: selectionNS,
        isSource: true
      )
    }
    .buttonStyle(.plain)
    .frame(width: .percent(1.0), height: .points(38))
    .fillCrossAxis()
    .cursor(.pointer)
    .accessibilityLabel(item.title)
    .id("launcher-row-\(item.id)")
  }

  @AppActor
  private func hairlineDivider(isDark: Bool) -> some View {
    Box()
      .frame(width: .percent(1.0), height: .points(1))
      .background(
        isDark
          ? Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.11)
          : Color.srgb(red: 0.08, green: 0.12, blue: 0.22, alpha: 0.11)
      )
  }
}
