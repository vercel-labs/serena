import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaTesting
import Testing

@testable import SerenaUI

@AppActor
@Suite("Indexed List sticky headers")
struct IndexedStickyHeaderTests {
  @Test("Overscan pins, pushes and restores headers without a remount", arguments: [false, true])
  func reversal(measured: Bool) async throws {
    let controller = ListController(
      count: 18, estimatedRowHeight: 24, viewportExtent: 80, overscan: 8
    )
    let sections = ["first", "second", "third"].enumerated().map { index, key in
      ListSectionDescriptor(id: key, headerHeight: 16, startIndex: index * 6, rowCount: 6)
    }
    let session = try await HeadlessSession(width: 120, height: 80) {
      List(
        count: 18, controller: controller, sections: sections, estimatedRowHeight: 24,
        autoMeasureRowHeights: measured,
        sectionHeader: { section in
          let red = Color(red: 1, green: 0, blue: 0)
          let blue = Color(red: 0, green: 0, blue: 1)
          return Box().background(section.startIndex == 0 ? red : blue).id(section.id)
        }
      ) { index in
        if measured && index.isMultiple(of: 6) {
          VStack(spacing: 0) {
            Box().frame(height: 8).background(Color.white).id("row-\(index)")
          }.padding(.top, 16)
        } else {
          Box().frame(height: 24).background(Color.white)
        }
      }.frame(width: 120, height: 80).id("feed")
    }
    let pipeline = session.host.pipeline
    let id = try #require(session.host.nodeID(forKey: "feed"))
    #expect(await pipeline.pick(at: SIMD2(32, 2)).key == "first")
    #expect(session.host.layoutRect(forKey: "second")?.y == 144)
    if measured {
      #expect(session.host.layoutRect(forKey: "row-0")?.y == 16)
      #expect(session.host.layoutRect(forKey: "row-6")?.y == 160)
    }
    let commits = session.host.session.commitCount
    var previous = 0.0
    for (tick, target) in [13.0, 111, 135, 143, 151, 138, 124, 0].enumerated() {
      #expect(!controller.needsWindowCommit(forScrollOffset: target))
      await pipeline.scroll(nodeID: id, delta: SIMD2(0, target - previous))
      previous = target
      _ = try await pipeline.renderFrame(at: Double(tick + 1) / 120)
      let frame = await pipeline.framebuffer()
      let boundary = max(0, 144 - Float(target))
      let firstY = min(0, boundary - 16)
      if boundary >= 1 {
        let hit = await pipeline.pick(at: SIMD2(32, 0.5))
        #expect(hit.key == "first" && hit.rect?.y == firstY)
        let pixel = frame.pixel(x: 32, y: 0)
        #expect(pixel.r == 255 && pixel.b == 0)
      }
      if boundary < 72 {
        let hit = await pipeline.pick(at: SIMD2(32, boundary + 4))
        #expect(hit.key == "second" && hit.rect?.y == boundary)
        let pixel = frame.pixel(x: 32, y: Int(boundary + 4))
        #expect(pixel.r == 0 && pixel.b == 255)
      }
    }
    #expect(session.host.session.commitCount == commits)
    #expect(controller.scrollOffset == 0)
  }

  @Test(
    "A border leaves no gap between the pinned header and its first row",
    arguments: [false, true], [Float(0), 3]
  )
  func bordered(measured: Bool, padding: Float) async throws {
    let controller = ListController(count: 12, estimatedRowHeight: 24, viewportExtent: 80)
    let section = ListSectionDescriptor(id: "header", headerHeight: 12, startIndex: 0, rowCount: 12)
    let session = try await HeadlessSession(width: 120, height: 80) {
      List(
        count: 12, controller: controller, sections: [section], estimatedRowHeight: 24,
        autoMeasureRowHeights: measured,
        sectionHeader: { Box().background(Color(red: 1, green: 0, blue: 0)).id($0.id) }
      ) { index in
        VStack(spacing: 0) {
          Box().frame(width: 100, height: index == 0 ? 12 : 24)
            .background(Color(red: 0, green: 0, blue: 1)).id("row-\(index)")
        }.padding(.top, index == 0 ? 12 : 0)
      }
      .frame(width: 120, height: 80).background(Color.white).border(Color.black, width: 2)
      .contentMargins(.vertical, padding, for: .scrollContent)
    }
    let pipeline = session.host.pipeline
    let start = 2 + padding
    let header = await pipeline.pick(at: SIMD2(32, start + 11.5))
    let row = await pipeline.pick(at: SIMD2(32, start + 12.5))
    #expect(header.key == "header" && header.rect?.y == start)
    #expect(session.host.layoutRect(forKey: "header")?.y == start)
    #expect(row.key == "row-0" && row.rect?.y == start + 12)
    let frame = await pipeline.framebuffer()
    #expect(frame.pixel(x: 32, y: Int(start) + 11).b == 0)
    #expect(frame.pixel(x: 32, y: Int(start) + 12).r == 0)
    controller.scrollTo(rowIndex: 11, anchor: .bottom)
    _ = try await session.host.commitAndRender(at: 0.02)
    let bottom = 80 - start
    let last = await pipeline.pick(at: SIMD2(32, bottom - 0.5))
    #expect(last.key == "row-11")
    let rect = try #require(last.rect)
    #expect(rect.y + rect.height == bottom)
  }

  @Test("A fractional pin near one million rows stays inside the border through the final row")
  func precision() async throws {
    let count = 1_000_000
    let split = count - 8
    let controller = ListController(count: count, estimatedRowHeight: 40, viewportExtent: 80)
    controller.reportMeasuredHeight(at: split - 2, height: 40.25)
    let boundary = controller.index.offset(of: split)
    controller.updateScrollOffset(boundary - 10.25)
    let sections = [
      ListSectionDescriptor(id: "before", headerHeight: 16, startIndex: 0, rowCount: split),
      ListSectionDescriptor(id: "after", headerHeight: 16, startIndex: split, rowCount: 8),
    ]
    let session = try await HeadlessSession(width: 120, height: 80) {
      List(
        count: count, controller: controller, sections: sections, estimatedRowHeight: 40,
        sectionHeader: { Box().background(Color.black).id($0.id) }
      ) { _ in
        Box().background(Color.white)
      }.frame(width: 120, height: 80).border(Color.white, width: 2).id("feed")
    }
    let id = try #require(session.host.nodeID(forKey: "feed"))
    let pipeline = session.host.pipeline
    #expect(controller.scrollOffset == boundary - 10.25)
    #expect(await pipeline.pick(at: SIMD2(32, 15)).rect?.y == 12.25)
    await pipeline.scroll(nodeID: id, delta: SIMD2(0, 0.75))
    _ = try await pipeline.renderFrame(at: 0.01)
    let outgoing = await pipeline.pick(at: SIMD2(32, 6))
    let incoming = await pipeline.pick(at: SIMD2(32, 15))
    #expect(outgoing.key == "before" && outgoing.rect?.y == -4.5)
    #expect(incoming.key == "after" && incoming.rect?.y == 11.5)
    controller.scrollTo(rowIndex: count - 1, anchor: .bottom)
    _ = try await session.host.commitAndRender(at: 0.02)
    #expect(controller.scrollOffset == controller.maxScrollOffset)
    let last = await pipeline.pick(at: SIMD2(32, 6))
    #expect(last.key == "after" && last.rect?.y == 2)
    #expect(await pipeline.pick(at: SIMD2(32, 1)).key != "after")
  }
}
