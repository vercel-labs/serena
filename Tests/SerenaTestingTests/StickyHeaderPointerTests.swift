import SerenaCore
import SerenaHostSPI
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@AppActor
@Suite("Sticky header pointer routing")
struct StickyHeaderPointerTests {
  @Test("A pinned header shields covered buttons and leaves visible content interactive")
  func coveredButton() async throws {
    var taps: [Int] = []
    let controller = ListController(count: 12, estimatedRowHeight: 40, viewportExtent: 100)
    let section = ListSectionDescriptor(id: "header", headerHeight: 24, startIndex: 0, rowCount: 12)
    let session = try await HeadlessSession(width: 160, height: 100) {
      List(
        count: 12, controller: controller, sections: [section], estimatedRowHeight: 40,
        sectionHeader: { Box().background(Color.white).id($0.id) }
      ) { index in
        Button("Row \(index)") { taps.append(index) }
          .frame(width: 160, height: 40).id("row-\(index)")
      }.frame(width: 160, height: 100).id("feed")
    }
    let covered = SIMD2<Float>(70, 12)
    let stack = try await session.pick(at: covered)
    #expect(stack.key == "header")
    #expect(stack.hits.contains { $0.key == "row-0" })
    try await session.click(at: covered)
    #expect(taps.isEmpty)
    #expect(session.focusedKey != "row-0")
    try await session.click(at: SIMD2(70, 32))
    #expect(taps == [0])
    #expect(session.focusedKey == "row-0")
    try await session.scroll(at: covered, delta: SIMD2(0, 40), phase: .discrete)
    try await session.advance(by: .milliseconds(120), fps: 30)
    #expect(await session.host.scrollGeometry(forKey: "feed")?.contentOffset.y == 40)
    try await session.click(at: covered)
    #expect(taps == [0])
    #expect(session.focusedKey != "row-1")
  }

  @Test("A header can receive child clicks or opt its subtree out", arguments: [false, true])
  func headerControl(hitTestable: Bool) async throws {
    var headerTaps = 0
    var rowTaps = 0
    var rowHover = false
    let controller = ListController(count: 12, estimatedRowHeight: 40, viewportExtent: 100)
    let section = ListSectionDescriptor(id: "header", headerHeight: 24, startIndex: 0, rowCount: 12)
    let session = try await HeadlessSession(width: 160, height: 100) {
      List(
        count: 12, controller: controller, sections: [section], estimatedRowHeight: 40,
        sectionHeader: { section in
          HStack(spacing: 0) {
            Button("Pin") { headerTaps += 1 }.frame(width: 80, height: 24).id("pin")
            Spacer()
          }
          .background(Color.white).allowsHitTesting(hitTestable).id(section.id)
        }
      ) { index in
        Button("Row \(index)") { rowTaps += 1 }
          .frame(width: 160, height: 40).id("row-\(index)")
          .onHover { if index == 0 { rowHover = $0 } }
      }.frame(width: 160, height: 100)
    }
    let point = SIMD2<Float>(40, 12)
    try await session.host.dispatch(
      .pointer(PointerEvent(position: point, phase: .moved)), at: session.clock.now.seconds
    )
    #expect(rowHover == !hitTestable)
    try await session.click(at: point)
    #expect(session.focusedKey == (hitTestable ? "pin" : "row-0"))
    #expect(headerTaps == (hitTestable ? 1 : 0))
    #expect(rowTaps == (hitTestable ? 0 : 1))
  }
}
