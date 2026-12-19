import Serena
import SerenaTesting
import Testing

@testable import SerenaShowcase

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

@Suite @AppActor
struct PrimitivesShowcaseTests {
  @Test("Chart settings control the plotted samples and peak")
  func chartControls() async throws {
    let model = PrimitivesSceneModel()
    let session = try await HeadlessSession(preferNativeWebGPU: true) {
      PrimitivesShowcaseView(model: model)
    }
    let layout = try await Tree(session)
    for style in PrimitivesSceneModel.ChartStyle.allCases {
      try await session.click(at: layout.center(style.rawValue))
      #expect(model.chartStyle == style)
    }
    for trend in PrimitivesSceneModel.Trend.allCases {
      try await session.click(at: layout.center(trend.rawValue))
      #expect(model.trend == trend)
    }
    #expect(model.samples == model.samples.sorted(by: >))
    let exposure = try #require(layout.tree.bounds(for: "primitives-exposure"))
    try await session.click(at: [exposure.x + exposure.width * 0.2, exposure.center.y])
    #expect(model.exposure > 0 && model.exposure < 35)
    let before = try #require(model.samples.max())
    try await session.key(.arrowRight)
    #expect(try #require(model.samples.max()) > before)
    let count = model.sampleCount
    try await session.key(.tab)
    try await session.key(.arrowUp)
    #expect(model.samples.count == count + 1)
    try #require(try await session.press(id: "primitives-highlight-peak"))
    #expect(try await session.explainLayout(key: "primitives-peak") == nil)
    try #require(try await session.press(id: "primitives-sticky-headers"))
    #expect(try await session.explainLayout(key: "sticky-header-sec-gpu") == nil)
  }

  @Test("Editing long notes preserves controls and Tab reaches the masked token")
  func editing() async throws {
    let model = PrimitivesSceneModel()
    var opened = ""
    let handler = OpenURLAction { (url: String) in opened = url }
    let session = try await HeadlessSession(
      preferNativeWebGPU: true,
      applyEnvironment: { $0.openURL = handler },
      root: { PrimitivesShowcaseView(model: model) }
    )
    try #require(try await session.press(id: "primitives-spec-docs"))
    #expect(opened.hasSuffix("/Examples/SerenaShowcase"))
    let initial = try await session.explainLayout(key: "primitives-exposure")?.finalRect
    try #require(try await session.focus(id: "primitives-text-editor"))
    model.editorController.setText(String(repeating: "Line\n", count: 36))
    #expect(try await session.treeJSON().contains("180 characters"))
    #expect(try await session.explainLayout(key: "primitives-exposure")?.finalRect == initial)
    try await session.key(.tab)
    try await session.type("test")
    #expect(model.secretController.text.hasSuffix("test"))
    #expect(try await !session.treeJSON().contains(model.secretController.text))
  }

  @Test("Compact controls and titles stay on one line", arguments: [280, 300, 320])
  func compact(width: Int) async throws {
    let session = try await HeadlessSession(width: width, height: 425, preferNativeWebGPU: true) {
      PrimitivesShowcaseView(model: PrimitivesSceneModel())
    }
    let layout = try await Tree(session)
    let header = try #require(layout.tree.bounds(for: "primitives-header"))
    let page = try #require(layout.tree.bounds(for: "primitives-scroll"))
    let labels = ["primitives-title", "View source", "Trend", "Rising", "Mixed", "Falling"]
    for name in labels + ["Highlight peak", "Pin headers"] {
      let bounds = try #require(layout.tree.bounds(for: name))
      #expect(bounds.height <= header.height, "Wrapped \(name)")
      #expect(bounds.x + bounds.width <= session.viewport.x - 10)
    }
    let round = try #require(layout.tree.bounds(for: width < 320 ? "Round" : "Rounded"))
    let squircle = try #require(layout.tree.bounds(for: "Squircle"))
    #expect(squircle.x >= round.x + round.width + 6)
    #expect(page.y >= header.y + header.height && page.y + page.height <= session.viewport.y)
    let controls = try #require(layout.tree.bounds(for: "primitives-controls-card"))
    let chart = try #require(layout.tree.bounds(for: "primitives-canvas-card"))
    #expect(chart.y > controls.y + controls.height)
    #expect(chart.x == controls.x && chart.width == controls.width)
  }

  @Test("Distant rows measure to their content and stay inside the list card")
  func variableRows() async throws {
    let model = PrimitivesSceneModel()
    let controller = model.listController
    let session = try await HeadlessSession(width: 800, height: 600, preferNativeWebGPU: true) {
      PrimitivesShowcaseView(model: model)
    }
    let card = try #require(try await session.explainLayout(key: "primitives-list-card")?.finalRect)
    let list = try #require(
      try await session.explainLayout(key: "primitives-million-list")?.finalRect)
    let bottomInset = card.height - list.y - list.height
    #expect(abs(bottomInset - list.x) < 0.1)
    #expect(abs(Double(list.height) - controller.viewportExtent) < 0.1)

    controller.scrollTo(rowIndex: 803_008, offset: -PrimitivesSceneModel.stickyHeaderHeight)
    let header = try #require(
      try await session.explainLayout(key: "sticky-header-sec-motion")?.finalRect)
    let expanded = try #require(try await session.explainLayout(key: "p11-row-803008")?.finalRect)
    let compact = try #require(try await session.explainLayout(key: "p11-row-803009")?.finalRect)
    let expandedTop = controller.resolveTargetOffset(rowIndex: 803_008)
    let compactTop = controller.resolveTargetOffset(rowIndex: 803_009)
    #expect(header.y == 0)
    #expect(expandedTop - controller.scrollOffset == Double(header.height))
    #expect(compactTop - expandedTop == Double(expanded.height))
    #expect(abs(compact.y - expanded.y - expanded.height) < 0.1)
    #expect(expanded.height == PrimitivesSceneModel.expandedRowHeight)
    #expect(compact.height == PrimitivesSceneModel.compactRowHeight)
    #expect(controller.measuredRowCount > 0 && controller.measuredRowCount < 100)
  }

  @Test("Each section's first row sits below its header and uses the space when unpinned")
  func sectionStarts() async throws {
    let model = PrimitivesSceneModel()
    let session = try await HeadlessSession(
      width: 1024, height: 768, theme: .dark, preferNativeWebGPU: true
    ) {
      PrimitivesShowcaseView(model: model)
    }
    for section in model.sections {
      model.listController.scrollTo(rowIndex: section.startIndex)
      let header = try #require(
        try await session.explainLayout(key: "sticky-header-\(section.id)")?.finalRect)
      let row = try #require(
        try await session.explainLayout(key: "p11-row-\(section.startIndex)")?.finalRect)
      #expect(header.y == 0)
      #expect(row.y == header.height)
    }
    model.stickyHeaders = false
    model.listController.scrollTo(rowIndex: 0)
    let row = try #require(try await session.explainLayout(key: "p11-row-0")?.finalRect)
    #expect(row.y == 0)
    #expect(try await session.explainLayout(key: "sticky-header-sec-telemetry") == nil)
  }
}

private struct Tree: Decodable {
  struct Bounds: Decodable {
    let x: Float
    let y: Float
    let width: Float
    let height: Float
    var center: SIMD2<Float> { [x + width * 0.5, y + height * 0.5] }
  }

  struct Node: Decodable {
    let key: String?
    let label: String?
    let bounds: Bounds?
    let children: [Node]?

    func bounds(for id: String) -> Bounds? {
      if key == id || label == id { return bounds }
      for child in children ?? [] {
        if let match = child.bounds(for: id) { return match }
      }
      return nil
    }
  }

  let tree: Node

  @AppActor
  init(_ session: HeadlessSession<PrimitivesShowcaseView>) async throws {
    let json = try await session.treeJSON(includeProvenance: false)
    self = try JSONDecoder().decode(Self.self, from: Data(json.utf8))
  }

  func center(_ id: String) throws -> SIMD2<Float> {
    try #require(tree.bounds(for: id)?.center, "Missing \(id)")
  }
}
