import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaTesting
import Testing

@testable import SerenaUI

@AppActor
private final class ScrollLog {
  var origins: [Float] = []
  var namedOrigins: [Float] = []
  var offsets: [Float] = []
  var phases: [ScrollPhase] = []
  var dismissals = 0
}

@AppActor
@Observable
private final class SheetFeed {
  var shown = true
  var height: Float = 32
  var keys = ["a", "b", "c", "d"]
  var selection = Set<String>()
}

@AppActor
@Suite("Virtual feed and scroll observers")
struct ScrollIntegrationTests {
  @Test("The first frame opens above a translucent overlay and rows paint under it")
  func inset() async throws {
    for count in [200, 20_000] {
      let ctrl = ListController(count: count, estimatedRowHeight: 20)
      let log = ScrollLog()
      let session = try await HeadlessSession(width: 160, height: 120) {
        List(count: count, controller: ctrl, estimatedRowHeight: 20) { index in
          Box().background(Color(red: 1, green: 0, blue: 0)).id("row-\(index)")
        }
        .id("feed")
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .safeAreaInset(edge: .bottom, spacing: 0) {
          Box().frame(width: 160, height: 32)
            .background(Color(red: 0, green: 0, blue: 1, alpha: 0.5))
        }
        .onScrollGeometryChange(for: Float.self, of: { $0.contentOffset.y }) { _, y in
          log.offsets.append(y)
        }
        .frame(width: 160, height: 120)
      }
      let maximum = Double(count * 20 - 88)
      #expect(session.host.session.commitCount == 1)
      #expect(ctrl.scrollOffset == maximum)
      #expect(ctrl.maxScrollOffset == maximum)
      #expect(log.offsets == [Float(maximum)])
      let last = try #require(session.host.layoutRect(forKey: "row-\(count - 1)"))
      #expect(last.y + last.height == 88)
      #expect(session.host.layoutRect(forKey: "feed")?.height == 120)
      let before = try await session.framebuffer().pixel(x: 40, y: 100)
      await session.host.setScrollOffset(forKey: "feed", offset: SIMD2(0, Float(maximum - 30)))
      _ = try await session.host.renderFrame(at: 0.01)
      let under = try await session.framebuffer().pixel(x: 40, y: 100)
      #expect(under.r > 100 && under.b > 100 && under.g < 10)
      #expect(under.g < before.g)
    }
  }

  @Test("Global and named coordinates include visual and live scroll translations")
  func geometry() async throws {
    let log = ScrollLog()
    let session = try await HeadlessSession(width: 128, height: 80) {
      ScrollView {
        Box().frame(width: 128, height: 420).offset(y: 9)
          .onGeometryChange(for: Float.self, of: { $0.frame(in: .global).y }) { _, y in
            log.origins.append(y)
          }
          .onGeometryChange(for: Float.self, of: { $0.frame(in: .named("pane")).y }) { _, y in
            log.namedOrigins.append(y)
          }
      }
      .id("pane-scroll")
      .frame(width: 128, height: 80)
      .coordinateSpace(name: "pane")
      .offset(y: 3)
    }
    #expect(log.origins == [12])
    #expect(log.namedOrigins == [9])
    let commits = session.host.session.commitCount
    await session.host.setScrollOffset(forKey: "pane-scroll", offset: SIMD2(0, 30))
    #expect(log.origins == [12, -18])
    #expect(log.namedOrigins == [9, -21])
    #expect(session.host.session.commitCount == commits)
    #expect(!session.host.needsCommit)
  }

  @Test("Unbound geometry and phase observation drain through spring settlement")
  func spring() async throws {
    let log = ScrollLog()
    let session = try await HeadlessSession(width: 96, height: 60) {
      ScrollView { Box().frame(height: 360) }
        .frame(width: 96, height: 60).id("pane")
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollPhaseChange { _, phase in log.phases.append(phase) }
        .onScrollGeometryChange(for: Float.self, of: { $0.contentOffset.y }) { _, offset in
          log.offsets.append(offset)
        }
    }
    #expect(log.offsets == [300])
    await session.host.setScrollOffset(forKey: "pane", offset: SIMD2(0, 80), animated: true)
    for tick in 1...180 {
      _ = try await session.host.renderFrame(at: Double(tick) / 60, readback: false)
      if log.phases.last == .idle { break }
    }
    #expect(log.phases == [.animating, .idle])
    #expect(log.offsets.count > 2)
    #expect(log.offsets.last == 80)
    #expect(session.host.session.commitCount == 1)
  }

  @Test("Disabled scroll blocks wheel input while programmatic jumps remain available")
  func disabled() async throws {
    let session = try await HeadlessSession(width: 128, height: 80) {
      ScrollView { Box().frame(height: 400) }
        .id("disabled").frame(width: 128, height: 80).scrollDisabled(true)
    }
    try await session.scroll(at: SIMD2(12, 14), delta: SIMD2(0, 40), phase: .discrete)
    #expect(await session.host.scrollGeometry(forKey: "disabled")?.contentOffset.y == 0)
    await session.host.setScrollOffset(forKey: "disabled", offset: SIMD2(0, 45))
    #expect(await session.host.scrollGeometry(forKey: "disabled")?.contentOffset.y == 45)
  }

  @Test("A measured list resize preserves the one-shot withdrawal callback")
  func dismissDuringLayout() async throws {
    let log = ScrollLog()
    let feed = SheetFeed()
    let controller = ListController(count: 3)
    let session = try await HeadlessSession(width: 160, height: 200) {
      List(count: 3, controller: controller, autoMeasureRowHeights: true) { _ in
        Box().frame(height: feed.height)
      }
      .frame(width: 160, height: 200)
      .sheet(
        isPresented: Binding(get: { feed.shown }, set: { feed.shown = $0 }),
        onDismiss: { log.dismissals += 1 }
      ) { Text("Details") }
    }
    feed.height = 53
    feed.shown = false
    _ = await session.host.commit()
    #expect(controller.totalContentExtent == 159)
    #expect(log.dismissals == 1)
    _ = await session.host.commit()
    #expect(log.dismissals == 1)
  }

  @Test("Grid focus follows the keyed cell when a row scrolls off screen")
  func gridFocus() async throws {
    let controller = ListController(count: 50, estimatedRowHeight: 40, viewportExtent: 100)
    let items = (0..<100).map { "cell-\($0)" }
    let session = try await HeadlessSession(width: 240, height: 100) {
      LazyVGrid(
        columns: [.flexible(), .flexible()], items, id: \.self, controller: controller,
        estimatedRowHeight: 40, spacing: 0
      ) { item in
        TextField(item, text: .constant("")).id(item)
      }.frame(width: 240, height: 100)
    }
    try #require(try await session.focus(id: "cell-1"))
    let focused = try #require(session.host.focusedNodeID)
    controller.scrollTo(rowIndex: 40)
    _ = await session.host.commit()
    #expect(session.host.nodeID(forKey: "cell-1") == nil)
    #expect(session.host.focusedNodeID == focused)
    controller.scrollTo(rowIndex: 0)
    _ = await session.host.commit()
    #expect(session.host.focusedNodeID == focused)
  }

  @Test("Fractional prefix compensation stays exact on the next input")
  func subpixelCompensation() async throws {
    let ctrl = ListController(count: 200, estimatedRowHeight: 20, viewportExtent: 100)
    let session = try await HeadlessSession(width: 160, height: 100) {
      List(count: 200, controller: ctrl) { _ in Box() }
        .frame(width: 160, height: 100).id("list")
    }
    try await session.scroll(at: SIMD2(50, 50), delta: SIMD2(0, 200), phase: .discrete)
    #expect(ctrl.scrollOffset == 200)
    ctrl.reportMeasuredHeight(at: 0, height: 20.5)
    _ = try await session.host.commitAndRender()
    #expect(ctrl.scrollOffset == 200.5)
    try await session.scroll(at: SIMD2(50, 50), delta: SIMD2(0, 40), phase: .discrete)
    #expect(ctrl.scrollOffset == 240.5)
    #expect(await session.host.scrollGeometry(forKey: "list")?.contentOffset.y == 240.5)
  }

  @Test("Provisional windows do not retain discarded nested scroll registrations")
  func pruneRegistrations() async throws {
    let session = try await HeadlessSession(width: 160, height: 100) {
      List(count: 20_000, estimatedRowHeight: 10, autoMeasureRowHeights: true) { index in
        ScrollView { Box().frame(height: 140) }
          .frame(width: 160, height: 100).id("nested-\(index)")
          .scrollIndicatorStyle(.init(thumbWidth: 3))
      }
      .frame(width: 160, height: 100).id("list")
    }
    let live = session.host.tables.cachedLiveNodeIDs
    let bucket = session.host.subtreeCache.scrollHost
    #expect(Set(bucket.scrollRegistrations.keys).isSubset(of: live))
    #expect(bucket.scrollRegistrations.count < 10)
    #expect(session.host.session.commitCount == 1)
  }

  @Test("A changing list identity cannot extend layout indefinitely")
  func unstableIdentity() {
    var progress = ScrollLayoutProgress()
    for n in 1...40 where progress.canMeasure {
      progress.begin()
      progress.record(NodeID(UInt64(n)), count: n)
    }
    #expect(!progress.canMeasure)
  }

  @Test("Range selection retains its cursor and anchor keys across a prepend")
  func selection() async throws {
    let model = SheetFeed()
    let session = try await HeadlessSession(width: 160, height: 180) {
      SelectableFeed(model: model)
    }
    try #require(try await session.focus(id: "select"))
    try await session.key(.arrowDown)
    try await session.key(.arrowDown)
    #expect(model.selection == ["b"])
    model.keys.insert("history", at: 0)
    _ = await session.host.commit()
    try await session.key(.arrowDown, modifiers: .shift)
    #expect(model.selection == ["b", "c"])
  }
}

private struct SelectableFeed: View {
  let model: SheetFeed
  var body: some View {
    List(
      model.keys, id: \.self,
      selection: Binding(get: { model.selection }, set: { model.selection = $0 }),
      estimatedRowHeight: 30
    ) { Text($0) }
    .frame(width: 160, height: 180).id("select")
  }
}
