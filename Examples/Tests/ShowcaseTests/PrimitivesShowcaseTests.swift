import Serena
import SerenaTesting
import Testing

@testable import SerenaShowcase

@Suite @AppActor
struct PrimitivesShowcaseTests {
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
