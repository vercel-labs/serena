import SerenaA11y
import SerenaAccessKit
import SerenaCharts
import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@AppActor
@Suite("Activity charts in a headless window")
struct ChartTests {
  @Test("Every mark is a navigable text node at the corresponding plot coordinates")
  func accessibility() async throws {
    let session = try await HeadlessSession(width: 300, height: 384) {
      ActivityCharts(probe: ActivityProbe())
    }
    try await session.settle()
    let tree = session.host.semanticTree
    let marks = tree.nodes.values.filter { $0.role == .text && !$0.states.contains(.hidden) }
    let labels = Set(marks.compactMap(\.label))
    #expect(marks.count == 21)
    #expect(labels.contains("Bar, Test, 0h – 1h, 3 units"))
    #expect(labels.contains("Interval, Build, 2h – 4h"))
    #expect(labels.contains("Line, Build, 2h, 4 units"))
    #expect(labels.contains("Area, Test, 2h, 2 units"))
    #expect(labels.contains("Rule, Limit, 6 units"))
    #expect(labels.contains("Point, Build, 3s, 2 units"))
    #expect(labels.contains("Range, 0s – 1s, 0 units – 2 units"))
    let bar = try #require(marks.first { $0.label == "Bar, Test, 0h – 1h, 3 units" })
    #expect(bar.bounds == LayoutRect(x: 44, y: 30, width: 64, height: 30))
    let group = try #require(tree.nodes.values.first { $0.label == "Hourly spend" })
    #expect(group.role == .group)
    #expect(group.children.contains(bar.id))
    #expect(!bar.states.contains(.focusable))
    var adapter = AccessKitAdapter()
    let submitted = adapter.submit(tree)
    let update = try #require(submitted)
    let spoken = update.nodes.filter { $0.roleCode == .label }
    #expect(Set(spoken.compactMap { update.string(for: $0.label) }) == labels)
    #expect(spoken.first(where: { $0.id == bar.id })?.bounds == bar.bounds)
  }

  @Test("Stacking, sparse lanes, independent fills, dashed thresholds and scatter use real pixels")
  func marks() async throws {
    let session = try await HeadlessSession(width: 300, height: 384) {
      ActivityCharts(probe: ActivityProbe())
    }
    try await session.settle()
    let frame = try await session.framebuffer()
    let background = frame.pixel(x: 148, y: 10)
    let red = frame.pixel(x: 80, y: 70)
    let green = frame.pixel(x: 80, y: 40)
    #expect(red.r > red.g)
    #expect(green.g > green.r)
    #expect(frame.pixel(x: 80, y: 20) == background)
    #expect(frame.pixel(x: 113, y: 70) == background)
    #expect(frame.pixel(x: 80, y: 109) == green)
    #expect(frame.pixel(x: 200, y: 162) == red)
    #expect(frame.pixel(x: 80, y: 136) == background)
    #expect(frame.pixel(x: 47, y: 212).r < 12)
    #expect(frame.pixel(x: 53, y: 212) == background)
    #expect(frame.pixel(x: 78, y: 232) == green)
    #expect(frame.pixel(x: 78, y: 252) == red)
    #expect(frame.pixel(x: 78, y: 242) != background)
    #expect(frame.pixel(x: 78, y: 262) != frame.pixel(x: 78, y: 242))
    #expect(frame.pixel(x: 108, y: 318) == green)
    #expect(frame.pixel(x: 236, y: 348) == red)
    #expect(frame.pixel(x: 76, y: 358) != background)
  }

  @Test("A scrubber and a reverse drag across three charts stay in the shared time domain")
  func selection() async throws {
    let probe = ActivityProbe()
    let session = try await HeadlessSession(width: 300, height: 384) {
      ActivityCharts(probe: probe)
    }
    try await session.settle()
    _ = try await exerciseSelection(probe, session)
  }
}

@AppActor
func exerciseSelection(
  _ probe: ActivityProbe, _ session: HeadlessSession<ActivityCharts>
) async throws -> [RGBA8Framebuffer] {
  func send(_ point: SIMD2<Float>, _ phase: PointerPhase) async throws {
    let event = PointerEvent(position: point, button: .primary, phase: phase)
    try await session.host.dispatch(.pointer(event))
    try await session.settle()
  }

  let original = try await session.framebuffer()
  try await send(SIMD2(172, 120), .moved)
  #expect(probe.selection.hover == hour(2))
  let hovered = try await session.framebuffer()
  for y in [6, 102, 198] {
    #expect(original.pixel(x: 172, y: y) != hovered.pixel(x: 172, y: y))
    #expect(original.pixel(x: 150, y: y) == hovered.pixel(x: 150, y: y))
  }
  try await send(SIMD2(236, 205), .down)
  try await send(SIMD2(108, 205), .moved)
  #expect(probe.selection.range == hour(1)...hour(3))
  try await send(SIMD2(108, 205), .up)
  try await send(SIMD2(108, 205), .exited)
  #expect(probe.selection.hover == nil)
  #expect(probe.selection.range == hour(1)...hour(3))
  let selectionNode = session.host.semanticTree.nodes.values.first {
    $0.label == "Runs selection"
  }
  #expect(selectionNode?.value == "1h – 3h")
  #expect(selectionNode?.states.contains(.focusable) == true)
  let selected = try await session.framebuffer()
  for y in [6, 102, 198] {
    #expect(original.pixel(x: 150, y: y) != selected.pixel(x: 150, y: y))
    #expect(original.pixel(x: 72, y: y) == selected.pixel(x: 72, y: y))
  }
  try await session.click(at: SIMD2(160, 15))
  #expect(probe.selection.range == nil)
  return [original, hovered, selected]
}
