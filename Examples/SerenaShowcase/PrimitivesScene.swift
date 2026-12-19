import Observation
import Serena

@AppActor
@Observable
final class PrimitivesSceneModel {
  static let totalRows = 1_000_000
  static let stickyHeaderHeight = 28.0
  static let compactRowHeight: Float = 30
  static let expandedRowHeight: Float = 48
  static let initialFocusRow = 250_042

  enum ChartStyle: String, CaseIterable, Sendable {
    case bars = "Bars"
    case line = "Line"
    case both = "Both"
  }

  enum Trend: String, CaseIterable, Sendable {
    case rising = "Rising"
    case mixed = "Mixed"
    case falling = "Falling"
  }

  var chartStyle = ChartStyle.both
  var exposure = 72.0
  var highlightPeak = true
  var stickyHeaders = true
  var trend = Trend.mixed
  var sampleCount = 10

  private static let readings: [Float] = [
    0.34, 0.52, 0.44, 0.68, 0.58, 0.86, 0.96, 0.74,
    0.62, 0.81, 0.65, 0.41, 0.48, 0.72, 0.84, 0.56,
  ]
  static let sampleRange = 3...readings.count

  var samples: [Float] {
    let scale = Float(exposure / 100)
    let values = Self.readings.prefix(sampleCount).map { $0 * scale }
    switch trend {
    case .rising: return values.sorted()
    case .mixed: return values
    case .falling: return values.sorted(by: >)
    }
  }

  let editorController: TextFieldController
  let secretController: TextFieldController
  let listController: ListController
  let sections: [ListSectionDescriptor]

  init() {
    self.editorController = TextFieldController(
      text: "Compare the peaks in the line and bar charts.\n"
        + "Check the first sample at low exposure."
    )
    self.secretController = TextFieldController(text: "sample-token")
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

struct PrimitivesShowcaseView: View {
  @Bindable var model: PrimitivesSceneModel
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewport

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      header.flexShrink(0)
      if viewport.x < 700 || viewport.y < 530 {
        ScrollView(.vertical) {
          if viewport.x < 700 {
            VStack(alignment: .leading, spacing: 10) {
              controls
              PrimitivesCanvasCard(model: model, theme: theme)
                .fillCrossAxis()
              textInputs
              PrimitivesShapesCard(theme: theme)
                .fillCrossAxis()
              PrimitivesMillionListCard(model: model, theme: theme)
                .fillCrossAxis()
                .frame(height: 264)
            }
            .fillCrossAxis()
          } else {
            dashboard.frame(height: 468)
          }
        }
        .frame(minHeight: 0)
        .flexGrow(1)
        .flexShrink(1)
        .fillCrossAxis()
        .id("primitives-scroll")
      } else {
        dashboard.flexGrow(1)
      }
    }
    .padding(10)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .id("primitives-root")
    .accessibilityLabel("Component Showcase")
  }

  @AppActor
  private var header: some View {
    HStack(alignment: .center, spacing: 8) {
      Text(viewport.x < 320 ? "Showcase" : "Component Showcase")
        .lineLimit(1)
        .font(.system(size: 17, weight: .semiBold))
        .foregroundStyle(theme.palette.foreground)
        .accessibilityRole(.heading)
        .id("primitives-title")
      Spacer()
      Link(
        "View source",
        destination: "https://github.com/vercel-labs/serena/tree/main/Examples/SerenaShowcase"
      )
      .font(theme.typography.callout)
      .lineLimit(1)
      .flexShrink(0)
      .id("primitives-spec-docs")
    }
    .padding(horizontal: 4)
    .frame(height: 32)
    .fillCrossAxis()
    .id("primitives-header")
  }

  @AppActor
  private var dashboard: some View {
    GridView(
      columns: [.points(min(464, (viewport.x - 30) * 0.5)), .fr(1)],
      rows: [.auto, .fr(1)],
      rowGap: 10,
      columnGap: 10
    ) {
      controls
      VStack(alignment: .leading, spacing: 10) {
        PrimitivesShapesCard(theme: theme)
          .fillCrossAxis()
        PrimitivesCanvasCard(model: model, theme: theme)
          .fillCrossAxis()
      }
      textInputs
      PrimitivesMillionListCard(model: model, theme: theme)
    }
    .fillCrossAxis()
  }

  @AppActor
  private var controls: some View {
    let styles = PrimitivesSceneModel.ChartStyle.allCases.map {
      PickerOption(value: $0, label: $0.rawValue)
    }
    let trends = PrimitivesSceneModel.Trend.allCases.map {
      RadioOption(value: $0, label: $0.rawValue)
    }
    return VStack(alignment: .leading, minimumSpacing: 14) {
      Text("Display")
        .fontWeight(.semiBold)
        .accessibilityRole(.heading)
      HStack(alignment: .center) {
        Text("Chart")
        Spacer()
        Picker("Chart", selection: $model.chartStyle, options: styles)
          .pickerStyle(.segmented)
          .frame(width: min(225, viewport.x - 110))
          .id("primitives-chart-style")
      }
      .fillCrossAxis()
      HStack(alignment: .center, spacing: 0) {
        Text("Trend")
        Spacer()
        RadioGroup(
          options: trends, selection: $model.trend, axis: .horizontal,
          spacing: viewport.x < 300 ? 6 : 12
        )
        .id("primitives-trend")
        .accessibilityLabel("Trend")
      }
      .fillCrossAxis()
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .center) {
          Text("Exposure")
          Spacer()
          Text("\(Int(model.exposure))%")
            .foregroundStyle(theme.palette.foregroundMuted)
        }
        .fillCrossAxis()
        Slider(value: $model.exposure, in: 0...100, step: 1)
          .fillCrossAxis()
          .id("primitives-exposure")
          .accessibilityLabel("Exposure")
      }
      .fillCrossAxis()
      Stepper("Samples", value: $model.sampleCount, in: PrimitivesSceneModel.sampleRange)
        .fillCrossAxis()
        .id("primitives-samples")
      HStack(alignment: .center, spacing: 16) {
        Checkbox("Highlight peak", isOn: $model.highlightPeak)
          .id("primitives-highlight-peak")
        Checkbox("Pin headers", isOn: $model.stickyHeaders)
          .id("primitives-sticky-headers")
      }
    }
    .font(.system(size: 13))
    .padding(horizontal: 14, vertical: 10)
    .fillCrossAxis()
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("primitives-controls-card")
  }

  @AppActor
  private var textInputs: some View {
    let count = model.editorController.text.count
    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center) {
        Text("Notes")
          .fontWeight(.semiBold)
          .accessibilityRole(.heading)
        Spacer()
        Text(count == 1 ? "1 character" : "\(count) characters")
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
      }
      .fillCrossAxis()
      TextEditor(
        controller: model.editorController,
        placeholder: "Write your notes…",
        minHeight: 78,
        lineHeight: 18,
        label: "Notes"
      )
      .frame(height: viewport.x < 700 ? 116 : 78)
      .fillCrossAxis()
      .flexGrow(1)
      .flexShrink(1)
      .id("primitives-text-editor")
      Text("API token")
        .foregroundStyle(theme.palette.foregroundMuted)
      SecureField("Enter a token", controller: model.secretController, label: "API token")
        .fillCrossAxis()
        .id("primitives-secure-field")
    }
    .font(.system(size: 13))
    .padding(horizontal: 14, vertical: 10)
    .fillCrossAxis()
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("primitives-inputs-card")
  }
}
