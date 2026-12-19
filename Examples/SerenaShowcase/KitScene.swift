import Observation
import Serena

@AppActor
@Observable
final class KitSceneModel {
  enum Finish: String, CaseIterable, Sendable {
    case native = "Native"
    case styled = "SerenaKit"
    case both = "Both"
  }

  var finish = Finish.native
  var scheme: ColorScheme?
  var disabled = false
  var inForm = false
  let native = KitSampleModel()
  let styled = KitSampleModel()
}

@AppActor
@Observable
final class KitSampleModel {
  let controls = KitControlsModel()
  var sendCount = 0
  var sync = false { didSet { syncWrites += 1 } }
  var badges = false { didSet { badgeWrites += 1 } }
  private(set) var syncWrites = 0
  private(set) var badgeWrites = 0
  var showHelp = false
  var sheet = StateMachineRunner<SampleSheet>(initialState: nil)

  enum SampleSheet: StateMachine {
    enum Event: Sendable {
      case open
      case close(Attempt)
    }

    static func step(
      state: inout Attempt?, sequence: inout AttemptSequence, event: Event
    ) -> Effects<Never> {
      switch event {
      case .open: state = sequence.next()
      case .close(let attempt) where state == attempt: state = nil
      default: break
      }
      return .none
    }
  }
}

struct KitScene: View {
  @Bindable var model: KitSceneModel
  @Environment(\.theme) private var sceneTheme
  @Environment(\.viewportSize) private var viewport
  @Environment(\.controlSize) private var size
  @Environment(\.increaseContrast) private var contrast

  @AppActor
  private var theme: Theme {
    guard let scheme = model.scheme, scheme != sceneTheme.colorScheme else { return sceneTheme }
    return .preset(for: scheme)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header.flexShrink(0)
      if model.inForm {
        Form { samples }
          .frame(minHeight: 0)
          .flexGrow(1)
          .flexShrink(1)
          .id("kit-form")
      } else {
        ScrollView(.vertical) {
          samples.padding(theme.spacing.lg).fillCrossAxis()
        }
        .frame(minHeight: 0)
        .flexGrow(1)
        .flexShrink(1)
        .fillCrossAxis()
        .id("kit-scroll")
      }
    }
    .font(.system(size: 13))
    .frame(width: .percent(1), height: .percent(1))
    .background(theme.palette.canvas)
    .accessibilityLabel("Control comparison")
    .id("kit-root")
    .preferredTheme(theme)
  }

  @AppActor
  private var header: some View {
    VStack(alignment: .leading, spacing: 14) {
      if viewport.x >= 530 {
        HStack(alignment: .center) {
          title
          Spacer()
          selector.frame(width: 264)
        }
        .fillCrossAxis()
      } else {
        title
        selector.fillCrossAxis()
      }
      HStack(alignment: .center, spacing: 18) {
        Checkbox("Form", isOn: $model.inForm).id("kit-use-form")
        Checkbox("Disabled", isOn: $model.disabled).id("kit-disabled")
        Checkbox(
          "Dark",
          isOn: Binding(
            get: { theme.colorScheme == .dark },
            set: { model.scheme = $0 ? .dark : .light }
          )
        )
        .id("kit-dark")
      }
    }
    .padding(horizontal: theme.spacing.lg, vertical: 16)
    .fillCrossAxis()
    .id("kit-header")
  }

  @AppActor
  private var title: some View {
    let scheme = theme.colorScheme == .dark ? "Dark" : "Light"
    let details = contrast ? " · high contrast" : ""
    return VStack(alignment: .leading, spacing: 4) {
      Text("Control comparison")
        .font(.system(size: 22, weight: .semiBold))
        .foregroundStyle(theme.palette.foreground)
        .accessibilityRole(.heading)
      Text("\(scheme) · \(size)\(details)")
        .font(theme.typography.callout)
        .foregroundStyle(theme.palette.foregroundMuted)
        .id("kit-environment")
    }
  }

  @AppActor
  private var selector: some View {
    Picker(
      "Control style", selection: $model.finish,
      options: KitSceneModel.Finish.allCases.map { PickerOption(value: $0, label: $0.rawValue) }
    )
    .pickerStyle(.segmented)
    .id("kit-finish")
  }

  @AppActor
  @ViewBuilder
  private var samples: some View {
    if model.finish == .both && viewport.x >= 620 {
      let width = (viewport.x - 2 * theme.spacing.lg - 16) / 2
      HStack(alignment: .top, spacing: 16) {
        column(styled: false).frame(width: width)
        column(styled: true).frame(width: width)
      }
      .fillCrossAxis()
    } else {
      VStack(alignment: .leading, spacing: 16) {
        if model.finish != .styled { column(styled: false).fillCrossAxis() }
        if model.finish != .native { column(styled: true).fillCrossAxis() }
      }
      .fillCrossAxis()
    }
  }

  @AppActor
  private func column(styled: Bool) -> some View {
    let prefix = styled ? "kit-styled" : "kit-native"
    return KitColumn(
      model: styled ? model.styled : model.native, prefix: prefix, styled: styled,
      disabled: model.disabled, inForm: model.inForm
    )
    .id("\(prefix)-column")
    .preferredTheme(styled ? theme.comparisonTheme(contrast: contrast) : theme)
  }
}

private struct KitColumn: View {
  let model: KitSampleModel
  let prefix: String
  let styled: Bool
  let disabled: Bool
  let inForm: Bool
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewport

  var body: some View {
    let attempt = model.sheet.state
    let presented = Binding<Bool>(
      get: { model.sheet.state != nil },
      set: { if !$0, let attempt { model.sheet.send(.close(attempt)) } }
    )
    VStack(alignment: .leading, spacing: 20) {
      HStack(alignment: .center) {
        heading
        Spacer()
        Button("Open sheet") { model.sheet.send(.open) }
          .buttonStyle(.borderless)
          .id("\(prefix)-open")
      }
      .fillCrossAxis()
      KitSample(
        model: model, prefix: inForm ? "\(prefix)-form" : prefix, styled: styled,
        disabled: disabled
      )
      .fillCrossAxis()
      Divider()
      KitControlsPanel(model: model.controls, styled: styled, prefix: prefix)
        .disabled(disabled)
        .fillCrossAxis()
        .id("\(prefix)-panel")
    }
    .padding(viewport.x < 360 ? 12 : 20)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.lg)
    .sheet(isPresented: presented) {
      if let attempt {
        VStack(alignment: .leading, spacing: 16) {
          HStack(alignment: .center) {
            heading
            Spacer()
            Button("Done") { model.sheet.send(.close(attempt)) }
              .buttonStyle(.borderless)
              .id("\(prefix)-done")
          }
          .fillCrossAxis()
          KitSample(model: model, prefix: "\(prefix)-sheet", styled: styled, disabled: disabled)
            .fillCrossAxis()
        }
        .frame(width: min(360, viewport.x - 50 - theme.spacing.lg * 2))
        .id("\(prefix)-sheet")
      }
    }
  }

  @AppActor
  private var heading: some View {
    Text(styled ? "SerenaKit" : "Native")
      .font(.system(size: 17, weight: .semiBold))
      .foregroundStyle(theme.palette.foreground)
      .accessibilityRole(.heading)
  }
}

extension Theme {
  /// Local product colors for the comparison. Only the right column and its sheets inherit them.
  func comparisonTheme(contrast: Bool) -> Theme {
    let dark = colorScheme == .dark
    var p = palette
    p.surface =
      dark
      ? .srgb(red: 0.13, green: 0.15, blue: 0.15)
      : .srgb(red: 1, green: 0.99, blue: 0.96)
    p.surfaceElevated = p.surface
    p.foreground =
      dark
      ? .srgb(red: 0.97, green: 0.96, blue: 0.92)
      : .srgb(red: 0.12, green: 0.16, blue: 0.16)
    p.foregroundOnAccent = p.surface
    p.foregroundMuted =
      dark
      ? .srgb(red: 0.77, green: 0.79, blue: 0.78)
      : .srgb(red: 0.31, green: 0.35, blue: 0.34)
    p.border =
      dark
      ? .srgb(red: 0.27, green: 0.30, blue: 0.29)
      : .srgb(red: 0.85, green: 0.84, blue: 0.80)
    p.accent =
      dark
      ? .srgb(red: 0.42, green: 0.89, blue: 0.77)
      : .srgb(red: 0.01, green: 0.39, blue: 0.33)
    if contrast {
      p.accent =
        dark
        ? .srgb(red: 0.61, green: 1, blue: 0.85)
        : .srgb(red: 0, green: 0.28, blue: 0.24)
      p.foregroundMuted = p.foreground
      p.border = p.foreground
    }
    p.focusRing = p.accent
    p.controlTrackActive = p.accent
    p.controlTrack =
      dark
      ? .srgb(red: 0.37, green: 0.41, blue: 0.40)
      : .srgb(red: 0.90, green: 0.89, blue: 0.86)
    p.selection = p.accent.scaledOpacity(by: dark ? 0.30 : 0.18)
    p.accentSubtle = p.accent.scaledOpacity(by: 0.12)
    var result = self
    result.palette = p
    result.typography = .standard(for: p)
    return result
  }
}
