import SerenaCore
import SerenaHostSPI
import SerenaRender
import SerenaRuntime
import SerenaTesting
import Testing

@testable import SerenaUI

@AppActor
@Suite("Overlay scroller pointer routing")
struct ScrollIndicatorTests {
  private func pointer(
    _ session: HeadlessSession<some View>, _ phase: PointerPhase, _ point: SIMD2<Float>,
    button: PointerButton? = nil
  ) async throws {
    let event = PointerEvent(position: point, button: button, phase: phase)
    try await session.host.dispatch(.pointer(event), at: session.clock.now.seconds)
  }

  private func reveal(_ session: HeadlessSession<some View>) async throws {
    try await session.scroll(at: SIMD2(45, 55), delta: SIMD2(0, 40), phase: .discrete)
    try await session.advance(by: .milliseconds(120), fps: 30)
  }

  @Test("A hidden indicator passes clicks through and visible chrome owns hover and presses")
  func hover() async throws {
    var taps = 0
    var events: [PointerPhase] = []
    var hovered = false
    let session = try await HeadlessSession(width: 160, height: 120) {
      ScrollView {
        Box().frame(width: 160, height: 600).background(Color.white)
          .id("content").accessibilityLabel("Document")
          .onHover { hovered = $0 }
          .onPointerEvent { event, _ in events.append(event.phase) }
          .onTapGesture { taps += 1 }
      }.id("scroll").frame(width: 160, height: 120)
    }
    let edge = SIMD2<Float>(154, 22)
    let id = try #require(session.host.nodeID(forKey: "scroll"))
    try await pointer(session, .moved, edge)
    #expect(await session.host.pipeline.scrollBarOverlayState(for: id) == nil)
    #expect(hovered)
    try await session.click(at: edge)
    #expect(events == [.down, .up])
    #expect(taps == 1)
    try await pointer(session, .moved, SIMD2(60, 25))
    try await reveal(session)
    let normal = try await session.framebuffer()
    try await pointer(session, .moved, edge)
    try await session.advance(by: .seconds(2), fps: 10)
    let expanded = try await session.framebuffer()
    #expect(await session.host.pipeline.scrollBarOverlayState(for: id)?.opacity == 1)
    #expect(!hovered)
    #expect(session.host.activeCursorStyle == .default)
    #expect(expanded.pixel(x: 149, y: 22).r < normal.pixel(x: 149, y: 22).r)
    try await session.click(at: edge)
    #expect(events == [.down, .up])
    #expect(taps == 1)
    try await pointer(session, .moved, SIMD2(60, 25))
    #expect(hovered)
    try await session.advance(by: .seconds(2), fps: 10)
    #expect(await session.host.pipeline.scrollBarOverlayState(for: id) == nil)
    try await session.click(at: edge)
    #expect(taps == 2)
  }

  @Test("A wheel event can reveal and expand the bar under a parked cursor")
  func parked() async throws {
    let session = try await HeadlessSession(width: 160, height: 120) {
      ScrollView { Box().frame(width: 160, height: 600).background(Color.white) }
        .frame(width: 160, height: 120).id("s")
    }
    let edge = SIMD2<Float>(155, 22)
    try await pointer(session, .moved, edge)
    let id = try #require(session.host.nodeID(forKey: "s"))
    #expect(await session.host.pipeline.scrollBarOverlayState(for: id) == nil)
    try await session.scroll(at: edge, delta: SIMD2(0, 40), phase: .discrete)
    try await session.advance(by: .seconds(2), fps: 10)
    #expect(await session.host.pipeline.scrollBarOverlayState(for: id)?.opacity == 1)
    try await pointer(session, .exited, SIMD2(161, 22))
    try await session.advance(by: .seconds(2), fps: 10)
    #expect(await session.host.pipeline.scrollBarOverlayState(for: id) == nil)
  }

  @Test("Thumb capture survives lateral movement and writes the binding without a fling")
  func drag() async throws {
    var position = ScrollPosition()
    var phases: [ScrollPhase] = []
    let session = try await HeadlessSession(width: 160, height: 120) {
      ScrollView { Box().frame(width: 160, height: 600) }
        .id("scroll").frame(width: 160, height: 120)
        .scrollPosition(Binding(get: { position }, set: { position = $0 }))
        .onScrollPhaseChange { _, phase in phases.append(phase) }
    }
    try await reveal(session)
    phases.removeAll()
    let start = SIMD2<Float>(154, 22)
    try await pointer(session, .down, start, button: .primary)
    try await pointer(session, .moved, SIMD2(-30, 22))
    #expect(position.point?.y == 40)
    try await pointer(session, .exited, SIMD2(-30, 22))
    try await pointer(session, .up, SIMD2(-30, 22), button: .secondary)
    try await pointer(session, .moved, SIMD2(-30, 70))
    let midway = try #require(position.point?.y)
    #expect(midway > 240 && midway < 360)
    #expect(position.isPositionedByUser)
    try await session.scroll(at: SIMD2(40, 30), delta: SIMD2(0, 50), phase: .discrete)
    #expect(position.point?.y == midway)
    try await pointer(session, .up, SIMD2(-30, 200), button: .primary)
    #expect(position.point?.y == 480)
    #expect(phases == [.interacting, .idle])
    try await session.advance(by: .seconds(1), fps: 10)
    #expect(await session.host.scrollGeometry(forKey: "scroll")?.contentOffset.y == 480)
  }

  @Test("Track paging settles a binding, and Option-click jumps to the pointer")
  func paging() async throws {
    var position = ScrollPosition()
    let session = try await HeadlessSession(width: 160, height: 120) {
      ScrollView { Box().frame(width: 160, height: 600) }
        .id("s").frame(width: 160, height: 120)
        .scrollPosition(Binding(get: { position }, set: { position = $0 }))
    }
    try await reveal(session)
    try await session.click(at: SIMD2(154, 102))
    try await session.advance(by: .seconds(1), fps: 30)
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y == 150)
    #expect(position.point?.y == 150)
    try await session.click(at: SIMD2(154, 102), modifiers: .alt)
    #expect((position.point?.y ?? 0) > 400)
  }

  @Test("The horizontal bar retains capture after leaving the bottom edge")
  func horizontal() async throws {
    let session = try await HeadlessSession(width: 160, height: 120) {
      ScrollView(.horizontal) { Box().frame(width: 800, height: 120) }
        .frame(width: 160, height: 120).id("s")
    }
    try await session.scroll(at: SIMD2(45, 55), delta: SIMD2(30, 0), phase: .discrete)
    try await session.advance(by: .milliseconds(120), fps: 30)
    try await pointer(session, .down, SIMD2(22, 115))
    try await pointer(session, .up, SIMD2(180, 10))
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset == SIMD2(640, 0))
  }

  @Test("Virtual rows follow large thumb movements across remounts")
  func virtualList() async throws {
    let ctrl = ListController(count: 20_000, estimatedRowHeight: 20, viewportExtent: 120)
    let session = try await HeadlessSession(width: 160, height: 120) {
      List(count: 20_000, controller: ctrl, estimatedRowHeight: 20) { index in
        Box().id("row-\(index)")
      }.frame(width: 160, height: 120).id("list")
    }
    try await reveal(session)
    try await pointer(session, .down, SIMD2(154, 15))
    try await pointer(session, .moved, SIMD2(154, 150))
    try await session.advance(by: .milliseconds(16))
    #expect(ctrl.scrollOffset == ctrl.maxScrollOffset)
    #expect(session.host.layoutRect(forKey: "row-19999") != nil)
    try await pointer(session, .moved, SIMD2(154, 0))
    try await pointer(session, .up, SIMD2(154, 0))
    try await session.advance(by: .milliseconds(16))
    #expect(ctrl.scrollOffset == 0)
    #expect(session.host.layoutRect(forKey: "row-0") != nil)
  }

  @Test("Cancel or blur ends capture without a final drag", arguments: [true, false])
  func cancellation(focusLost: Bool) async throws {
    let session = try await HeadlessSession(width: 160, height: 120) {
      ScrollView { Box().frame(width: 160, height: 600) }.frame(width: 160, height: 120).id("s")
    }
    try await reveal(session)
    try await pointer(session, .down, SIMD2(154, 22))
    try await pointer(session, .moved, SIMD2(154, 50))
    let held = try #require(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y)
    #expect(held > 40)
    if focusLost {
      try await session.host.dispatch(.focusChange(false))
    } else {
      try await pointer(session, .cancelled, SIMD2(154, 100))
    }
    try await pointer(session, .moved, SIMD2(10, 100))
    try await pointer(session, .up, SIMD2(10, 100))
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y == held)
    let id = try #require(session.host.nodeID(forKey: "s"))
    try await session.advance(by: .seconds(2), fps: 10)
    #expect(await session.host.pipeline.scrollBarOverlayState(for: id) == nil)
  }

  @Test("Indicator margins and explicit insets move both the painting and the hit strip")
  func indicatorMargins() async throws {
    let session = try await HeadlessSession(width: 160, height: 120) {
      ScrollView { Box().frame(width: 160, height: 600).background(Color.white) }
        .frame(width: 160, height: 120).id("s")
        .contentMargins(.trailing, 24, for: .scrollIndicators)
        .scrollIndicatorStyle(.init(indicatorInsets: .init(trailing: 6)))
    }
    try await reveal(session)
    let frame = try await session.framebuffer()
    #expect(frame.pixel(x: 124, y: 22).r < 200)
    #expect(frame.pixel(x: 130, y: 22).r == 255)
    try await session.click(at: SIMD2(154, 92), modifiers: .alt)
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y == 40)
    try await pointer(session, .down, SIMD2(124, 22))
    try await pointer(session, .up, SIMD2(124, 140))
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y == 480)
  }

  @Test("Virtual list indicator margins can be narrower than the row margins")
  func virtualMargins() async throws {
    let ctrl = ListController(count: 100, estimatedRowHeight: 20, viewportExtent: 120)
    let session = try await HeadlessSession(width: 160, height: 120) {
      List(count: 100, controller: ctrl, estimatedRowHeight: 20) { _ in Box() }
        .frame(width: 160, height: 120).background(Color.white)
        .contentMargins(.trailing, 16, for: .scrollContent)
        .contentMargins(.trailing, 6, for: .scrollIndicators)
    }
    try await reveal(session)
    let frame = try await session.framebuffer()
    #expect(frame.pixel(x: 148, y: 15).r < 200)
    #expect(frame.pixel(x: 138, y: 15).r == 255)
    try await pointer(session, .down, SIMD2(148, 15))
    try await pointer(session, .up, SIMD2(148, 150))
    #expect(ctrl.scrollOffset == ctrl.maxScrollOffset)
  }

  @Test("Opening a modal stops held track repeat without waiting for mouse movement")
  func modal() async throws {
    var showing = false
    let session = try await HeadlessSession(width: 160, height: 120, reducedMotion: true) {
      ScrollView { Box().frame(width: 160, height: 600) }
        .frame(width: 160, height: 120).id("s")
        .sheet(isPresented: Binding(get: { showing }, set: { showing = $0 })) {
          Button("Done") { showing = false }.id("done").accessibilityLabel("Done")
        }
    }
    try await reveal(session)
    try await pointer(session, .down, SIMD2(154, 107))
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y == 150)
    showing = true
    session.host.invalidateAllSubtrees()
    _ = try await session.host.commitAndRender()
    #expect(session.host.tables.focusState.activeScopeID != nil)
    try await session.advance(by: .seconds(2), fps: 20)
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y == 150)
    try await pointer(session, .up, SIMD2(80, 60))
    #expect(showing)
    #expect(session.host.pointerArena.state.phase == .idle)
  }

  @Test("Interrupted momentum cannot transfer to a sibling", arguments: [true, false])
  func interruptedMomentum(samplesWhileHeld: Bool) async throws {
    let session = try await HeadlessSession(width: 320, height: 120) {
      HStack(spacing: 0) {
        ScrollView { Box().frame(width: 160, height: 600) }
          .frame(width: 160, height: 120).id("left")
        ScrollView { Box().frame(width: 160, height: 600) }
          .frame(width: 160, height: 120).id("right")
      }
    }
    let left = SIMD2<Float>(40, 25)
    let right = SIMD2<Float>(220, 25)
    func send(
      _ phase: ScrollInputPhase, _ point: SIMD2<Float>, _ delta: Float,
      momentum: ScrollMomentumPhase = .none
    ) async throws {
      let wheel = ScrollEvent(
        position: point, delta: SIMD2(0, delta), phase: phase,
        momentumPhase: momentum, hasNativePhases: true
      )
      try await session.host.dispatch(.scroll(wheel))
    }
    try await send(.began, left, 40)
    try await send(.ended, left, 0)
    try await send(.momentum, left, 5, momentum: .began)
    try await pointer(session, .down, SIMD2(154, 25))
    if samplesWhileHeld { try await send(.momentum, right, 12, momentum: .changed) }
    try await session.advance(by: .seconds(1), fps: 10)
    try await pointer(session, .up, right)
    try await send(.momentum, right, 15, momentum: .changed)
    #expect(await session.host.scrollGeometry(forKey: "left")?.contentOffset.y == 45)
    #expect(await session.host.scrollGeometry(forKey: "right")?.contentOffset.y == 0)
    if samplesWhileHeld { try await send(.momentum, right, 0, momentum: .ended) }
    try await send(.began, right, 20)
    #expect(await session.host.scrollGeometry(forKey: "right")?.contentOffset.y == 20)
  }

  @Test("Disabled content below an enabled scroll view cannot block its thumb")
  func disabledChild() async throws {
    let session = try await HeadlessSession(width: 160, height: 120) {
      ScrollView {
        Box().frame(width: 160, height: 600).background(Color.white)
          .id("child").accessibilityLabel("Read only")
          .onTapGesture { Issue.record("Disabled control received a click") }.disabled(true)
      }
      .frame(width: 160, height: 120).id("s")
    }
    await session.host.setScrollOffset(forKey: "s", offset: SIMD2(0, 40))
    try await session.advance(by: .milliseconds(120), fps: 30)
    let edge = SIMD2<Float>(154, 22)
    #expect(try await session.pick(at: edge).key == "child")
    try await pointer(session, .moved, edge)
    try await session.advance(by: .seconds(1), fps: 10)
    try await pointer(session, .down, edge)
    try await pointer(session, .up, SIMD2(154, 140))
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y == 480)
  }

  @Test("An overlapping control blocks the scrollbar beneath it", arguments: [true, false])
  func covered(disabled: Bool) async throws {
    var taps = 0
    let session = try await HeadlessSession(width: 160, height: 120) {
      ZStack(alignment: .topTrailing) {
        ScrollView { Box().frame(width: 160, height: 600) }
          .id("s").frame(width: 160, height: 120)
        Box().frame(width: 22, height: 110).background(Color.white)
          .id("overlay").accessibilityLabel("Close").onTapGesture { taps += 1 }
          .disabled(disabled)
      }.frame(width: 160, height: 120)
    }
    try await reveal(session)
    try await session.click(at: SIMD2(154, 98), modifiers: .alt)
    #expect(taps == (disabled ? 0 : 1))
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y == 40)
  }

  @Test("Hidden and disabled scrollbars leave controls accessible", arguments: [true, false])
  func passThrough(hidden: Bool) async throws {
    var taps = 0
    let session = try await HeadlessSession(width: 160, height: 120) {
      ScrollView {
        Box().frame(width: 160, height: 600).background(Color.white)
          .id("target").accessibilityLabel("Document").onTapGesture { taps += 1 }
      }
      .frame(width: 160, height: 120).id("s")
      .scrollDisabled(!hidden).scrollIndicators(hidden ? .hidden : .automatic)
    }
    await session.host.setScrollOffset(forKey: "s", offset: SIMD2(0, 40))
    try await session.advance(by: .milliseconds(120), fps: 30)
    try await session.click(at: SIMD2(154, 102))
    #expect(taps == 1)
    #expect(await session.host.scrollGeometry(forKey: "s")?.contentOffset.y == 40)
  }
}
