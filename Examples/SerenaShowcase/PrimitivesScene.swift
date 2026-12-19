import Observation
import Serena

/// `@AppActor @Observable` state powering the Phase 11 SwiftUI primitives showcase scene.
@AppActor
@Observable
final class PrimitivesSceneModel {
  static let totalRows = 1_000_000
  static let stickyHeaderHeight = 28.0
  static let compactRowHeight: Float = 30
  static let expandedRowHeight: Float = 48
  static let initialFocusRow = 250_042

  var renderMode = "GPU"
  var exposure = 72.0
  var antialiasing = true
  var stickyHeaders = true
  var quality = "Balanced"
  var layerCount = 6
  var lastOpenedURL: String?

  let editorController: TextFieldController
  let secretController: TextFieldController
  let listController: ListController
  let sections: [ListSectionDescriptor]

  init() {
    self.editorController = TextFieldController(
      text: "Line 1: Multi-line SerenaEdit buffer\n"
        + "Line 2: Caret, selection & undo ready\n"
        + "Line 3: Select this line to edit"
    )
    self.secretController = TextFieldController(text: "serena-p11-key")
    self.sections = [
      ListSectionDescriptor(
        id: "sec-telemetry",
        headerHeight: Self.stickyHeaderHeight,
        startIndex: 0,
        rowCount: 250_000
      ),
      ListSectionDescriptor(
        id: "sec-gpu",
        headerHeight: Self.stickyHeaderHeight,
        startIndex: 250_000,
        rowCount: 250_000
      ),
      ListSectionDescriptor(
        id: "sec-layout",
        headerHeight: Self.stickyHeaderHeight,
        startIndex: 500_000,
        rowCount: 250_000
      ),
      ListSectionDescriptor(
        id: "sec-motion",
        headerHeight: Self.stickyHeaderHeight,
        startIndex: 750_000,
        rowCount: 250_000
      ),
    ]

    // Each group of three has two compact rows and one expanded row.
    let meanHeight = (2 * Self.compactRowHeight + Self.expandedRowHeight) / 3
    let controller = ListController(count: Self.totalRows, estimatedRowHeight: Double(meanHeight))
    controller.scrollTo(rowIndex: Self.initialFocusRow, offset: -Self.stickyHeaderHeight)
    self.listController = controller
  }

  nonisolated static func isExpandedRow(_ index: Int) -> Bool {
    index % 3 == 1
  }

  nonisolated static func sectionTitle(for sectionID: String) -> (title: String, range: String) {
    switch sectionID {
    case "sec-telemetry": ("Telemetry", "0–249,999")
    case "sec-gpu": ("GPU Pipeline", "250,000–499,999")
    case "sec-layout": ("Layout Solver", "500,000–749,999")
    default: ("Motion Springs", "750,000–999,999")
    }
  }

  nonisolated static func rowMetadata(at index: Int) -> (tag: String, title: String, detail: String)
  {
    let tags = ["SDF", "BIT", "TEX", "LAY", "SPR"]
    let titles = [
      "Rounded quad batch committed",
      "Fenwick O(log N) prefix seek",
      "Atlas R8 glyph tile uploaded",
      "Flex + Grid layout converged",
      "Spring C1 retarget settled",
    ]
    let details = [
      "Staging buffer upload • Frame preview",
      "Anchor-locked height measurement",
      "Subpixel outline SDF cache hit",
      "Dirty-subtree cache reused",
      "Dedicated @RenderActor frame",
    ]
    let slot = abs(index) % tags.count
    return (tags[slot], titles[slot], details[slot])
  }
}

/// Phase 11 SwiftUI-grade primitives showcase laid out in a cohesive 800x600 dashboard grid.
struct PrimitivesShowcaseView: View {
  @Bindable var model: PrimitivesSceneModel
  @Environment(\.theme) private var theme

  var body: some View {
    GridView(
      columns: [.fr(1.0), .fr(1.0)],
      rows: [.auto, .fr(1.0)],
      rowGap: 8,
      columnGap: 10
    ) {
      headerBar(theme: theme)
      leftControlsAndInputsCard(theme: theme)
      VStack(alignment: .leading, spacing: 8) {
        PrimitivesShapesCard(theme: theme)
          .fillCrossAxis()
        PrimitivesCanvasCard(model: model, theme: theme)
          .fillCrossAxis()
        PrimitivesMillionListCard(model: model, theme: theme)
          .fillCrossAxis()
      }
    }
    .padding(10)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .id("primitives-root")
    .accessibilityLabel("Phase 11 Primitives Showcase")
  }

  @AppActor
  private func headerBar(theme: Theme) -> some View {
    let scheme = theme.colorScheme == .dark ? "Dark" : "Light"
    let statusText =
      if let opened = model.lastOpenedURL {
        "\(scheme) • \(model.renderMode) • \(opened)"
      } else {
        "\(scheme) • \(model.renderMode) • \(model.layerCount)L"
      }
    return HStack(alignment: .center, spacing: 8) {
      Text("SERENA UI")
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.accent)
        .padding(horizontal: 6, vertical: 2)
        .background(theme.palette.accentSubtle)
        .cornerRadius(theme.radii.xs)
        .flexShrink(0)
      Text("Serena controls & 1M-row variable list")
        .font(theme.typography.callout)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
        .accessibilityRole(.heading)
      Spacer()
      Text(statusText)
        .lineLimit(1)
        .font(theme.typography.mono)
        .fontSize(11)
        .foregroundStyle(theme.palette.foregroundMuted)
        .fixedSize(horizontal: true, vertical: false)
        .flexShrink(0)
    }
    .gridSpan(columns: 2)
    .padding(horizontal: 10, vertical: 6)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("primitives-header")
  }

  @AppActor
  private func leftControlsAndInputsCard(theme: Theme) -> some View {
    let modeOptions = [
      PickerOption(value: "GPU", label: "GPU"),
      PickerOption(value: "Metal", label: "Metal"),
      PickerOption(value: "Ref", label: "CPU Ref"),
    ]
    let qualityOptions = [
      RadioOption(value: "Fast", label: "Fast"),
      RadioOption(value: "Balanced", label: "Balanced"),
      RadioOption(value: "Ultra", label: "Ultra"),
    ]
    // Each radio option sizes its hit target from the label, not the group's outer frame.
    var controlLabel = theme.typography.body
    controlLabel.lineHeightMultiple = 1.5
    return VStack(alignment: .leading, spacing: 7) {
      Label("Controls & Inputs", badge: "UI")
      Picker("Pipeline", selection: $model.renderMode, options: modeOptions)
        .pickerStyle(.segmented)
      Slider(value: $model.exposure, in: 0...100, step: 1) {
        Text("Exposure (\(Int(model.exposure))%)")
      }
      .fillCrossAxis()
      HStack(alignment: .center, spacing: 14) {
        Checkbox("SDF AA", isOn: $model.antialiasing)
          .id("primitives-antialiasing")
        Checkbox("Sticky Headers", isOn: $model.stickyHeaders)
          .id("primitives-sticky-headers")
      }
      .font(controlLabel)
      RadioGroup(
        options: qualityOptions, selection: $model.quality, axis: .horizontal, spacing: 12
      )
      .font(controlLabel)
      .id("primitives-quality")
      .accessibilityLabel("Quality")
      HStack(alignment: .center, spacing: 8) {
        Stepper("Layers", value: $model.layerCount, in: 1...16)
        Spacer()
        Link("Spec Docs", destination: "https://serena.dev/docs") { url in
          model.lastOpenedURL = url
        }
        .font(controlLabel)
        .id("primitives-spec-docs")
      }
      .fillCrossAxis()
      HStack(alignment: .center, spacing: 12) {
        ProgressView("Sync \(Int(model.exposure))%", value: model.exposure, total: 100.0)
          .flexGrow(1)
        ProgressView("Live", phase: 0.25)
      }
      .fillCrossAxis()
      Divider()
      Text("Multi-line TextEditor")
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundMuted)
      TextEditor(
        controller: model.editorController,
        placeholder: "Type multi-line notes...",
        minHeight: 74,
        lineHeight: 17,
        label: "Multi-line Notes"
      )
      .fillCrossAxis()
      .frame(height: 82)
      .background(theme.palette.surfaceSubtle)
      .id("primitives-text-editor")
      Text("Masked SecureField")
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundMuted)
      SecureField("Enter API token", controller: model.secretController, label: "API Token")
        .fillCrossAxis()
        .background(theme.palette.surfaceSubtle)
        .id("primitives-secure-field")
    }
    .padding(10)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("primitives-controls-card")
  }
}
