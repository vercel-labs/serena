import Observation
import SerenaA11y
import SerenaAccessKit
import SerenaCharts
import SerenaCore
import SerenaLayout
import SerenaTesting
import SerenaUI
import Testing

@AppActor
@Observable
private final class CategoryProbe {
  var selection = ChartSelection<String>()
}

@AppActor
@Suite("Visible chart domains")
struct DomainTests {
  @Test("AccessKit describes the clipped portions between offscreen line and area samples")
  func crossings() async throws {
    let axis = ChartAxis.linear(0...8, extent: 0, grid: false) { "\(Int($0.rounded()))" }
    let session = try await HeadlessSession(width: 160, height: 80) {
      Chart("Crossings", x: axis, y: axis) {
        for x in [-2, 10] {
          AreaMark(x: x, y: 4, series: "Fill", color: .red)
          AreaMark(x: x, y: 10, baseline: 6, series: "Top", color: .green)
          LineMark(x: x, y: 2, series: "Average", color: .blue)
          LineMark(x: x, y: -2, series: "Outside")
          AreaMark(x: x, y: -2, series: "Outside")
        }
        LineMark(x: 1, y: -2, series: "Diagonal")
        LineMark(x: 7, y: 10, series: "Diagonal")
      }
    }
    try await session.settle()
    let frame = try await session.framebuffer()
    #expect(frame.pixel(x: 20, y: 60).b > frame.pixel(x: 20, y: 60).r)
    #expect(frame.pixel(x: 20, y: 50).r > frame.pixel(x: 20, y: 50).g)
    #expect(frame.pixel(x: 20, y: 10).g > frame.pixel(x: 20, y: 10).r)
    var adapter = AccessKitAdapter()
    let submitted = adapter.submit(session.host.semanticTree)
    let update = try #require(submitted)
    let labels = update.nodes.filter { $0.roleCode == .label }
    func bounds(_ label: String) -> LayoutRect? {
      labels.first { update.string(for: $0.label) == label }?.bounds
    }
    #expect(labels.count == 4)
    #expect(
      bounds("Line, Average, 0 – 8, 2") == LayoutRect(x: 0, y: 59, width: 160, height: 2))
    #expect(bounds("Area, Fill, 0 – 8, 4") == LayoutRect(x: 0, y: 40, width: 160, height: 40))
    #expect(bounds("Area, Top, 0 – 8, 8") == LayoutRect(x: 0, y: 0, width: 160, height: 20))
    #expect(
      bounds("Line, Diagonal, 2 – 6, 0 – 8") == LayoutRect(x: 39, y: 0, width: 82, height: 80))
  }

  @Test("Dragging either way follows the declared category order including empty bands")
  func categories() async throws {
    let probe = CategoryProbe()
    let binding = Binding(get: { probe.selection }, set: { probe.selection = $0 })
    let x = ChartAxis.categories(["A", "C", "B"], extent: 0) { $0 }
    let y = ChartAxis.linear(0...8, extent: 0, grid: false) { String($0) }
    let session = try await HeadlessSession(width: 150, height: 60) {
      Chart("Bands", x: x, y: y) {
        BarMark(x: "A", y: 2)
        BarMark(x: "B", y: 4)
      }
      .chartXSelection(binding)
    }
    try await session.settle()
    let original = try await session.framebuffer()
    func send(_ x: Int, _ phase: PointerPhase) async throws {
      let event = PointerEvent(position: SIMD2(Float(x), 10), button: .primary, phase: phase)
      try await session.host.dispatch(.pointer(event))
      try await session.settle()
    }
    for (first, last, expected) in [
      (25, 125, ["A", "C", "B"]), (25, 75, ["A", "C"]), (75, 125, ["C", "B"]),
    ] {
      for (start, end) in [(first, last), (last, first)] {
        try await send(start, .down)
        try await send(end, .moved)
        try await send(end, .up)
        try await send(end, .exited)
        let range = try #require(probe.selection.range)
        #expect(Array(range.values) == expected)
        #expect(range.lowerBound == expected.first)
        #expect(range.upperBound == expected.last)
        let frame = try await session.framebuffer()
        for (x, key) in [(25, "A"), (75, "C"), (125, "B")] {
          let painted = frame.pixel(x: x, y: 10) != original.pixel(x: x, y: 10)
          #expect(range.contains(key) == expected.contains(key))
          #expect(painted == range.contains(key))
        }
        #expect(!range.contains("missing"))
        let value = session.host.semanticTree.nodes.values.first { $0.label == "Bands selection" }
        #expect(value?.value == range.lowerBound + " – " + range.upperBound)
        try await session.click(at: SIMD2(45, 25))
        #expect(probe.selection.range == nil)
      }
    }
  }
}
