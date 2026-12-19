import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@AppActor
@Suite("Keyboard focus inside scroll views")
struct KeyboardRevealTests {
  @Test("Traversal reveals clipped controls in both directions", arguments: [false, true])
  func vertical(disabled: Bool) async throws {
    let s = try await HeadlessSession(width: 180, height: 120) {
      ScrollView {
        VStack(spacing: 0) {
          Box().frame(height: 8)
          Button("One") {}.frame(width: 110, height: 28).id("one")
          Button("Two") {}.frame(width: 110, height: 28).id("two")
          Box().frame(height: 180)
          Button("Three") {}.frame(width: 110, height: 28).id("three")
          Box().frame(height: 80)
        }
      }.frame(width: 180, height: 120).id("scroll").scrollDisabled(disabled)
    }
    let last = try s.bounds(forKey: "three")
    try await s.key(.tab)
    #expect(s.focusedKey == "one")
    try await s.key(.tab)
    #expect(s.focusedKey == "two")
    #expect(await s.host.scrollGeometry(forKey: "scroll")?.contentOffset.y == 0)
    try await s.key(.tab)
    #expect(s.focusedKey == "three")
    let lower = try #require(await s.host.scrollGeometry(forKey: "scroll")?.contentOffset.y)
    if disabled {
      #expect(lower == 0)
      return
    }
    #expect(last.y + last.height - lower == 115)
    try await s.key(.tab, modifiers: .shift)
    #expect(s.focusedKey == "two")
    let middle = try s.bounds(forKey: "two")
    let upper = try #require(await s.host.scrollGeometry(forKey: "scroll")?.contentOffset.y)
    #expect(middle.y - upper == 5)
    try await s.key(.tab, modifiers: .shift)
    let first = try s.bounds(forKey: "one")
    let top = try #require(await s.host.scrollGeometry(forKey: "scroll")?.contentOffset.y)
    #expect(first.y - top == 5)
  }

  @Test("Keyboard reveal respects a live programmatic offset and never runs on a pointer press")
  func horizontal() async throws {
    let s = try await HeadlessSession(width: 180, height: 80) {
      ScrollView(.horizontal) {
        HStack(spacing: 0) {
          Button("One") {}.frame(width: 90, height: 28).id("one")
          Box().frame(width: 170, height: 28)
          Button("Two") {}.frame(width: 90, height: 28).id("two")
          Box().frame(width: 100, height: 28)
        }
      }.frame(width: 180, height: 80).id("scroll")
    }
    await s.host.setScrollOffset(forKey: "scroll", offset: SIMD2(30, 0))
    _ = try await s.host.renderFrame(at: 0)
    let first = try s.bounds(forKey: "one")
    try await s.click(at: SIMD2(20, first.y + first.height / 2))
    #expect(s.focusedKey == "one")
    #expect(await s.host.scrollGeometry(forKey: "scroll")?.contentOffset.x == 30)
    try await s.key(.tab)
    #expect(s.focusedKey == "two")
    let second = try s.bounds(forKey: "two")
    let offset = try #require(await s.host.scrollGeometry(forKey: "scroll")?.contentOffset.x)
    #expect(second.x + second.width - offset == 175)
  }

  @Test("Roving focus reveals a selected radio inside nested scroll views")
  func nestedRadio() async throws {
    var selected = 0
    var position = ScrollPosition()
    let options = (0..<12).map { RadioOption(value: $0, label: "Item \($0)") }
    let s = try await HeadlessSession(width: 200, height: 130) {
      ScrollView {
        VStack(spacing: 0) {
          Box().frame(height: 180)
          ScrollView {
            RadioGroup(
              options: options, selection: Binding(get: { selected }, set: { selected = $0 })
            ).id("radio")
          }
          .frame(width: 140, height: 80).id("inner")
          .scrollPosition(Binding(get: { position }, set: { position = $0 }))
          Box().frame(height: 100)
        }
      }.frame(width: 200, height: 130).id("outer")
    }
    try await s.key(.tab)
    let first = try #require(await s.host.scrollGeometry(forKey: "outer")?.contentOffset.y)
    #expect(first > 0)
    #expect(await s.host.scrollGeometry(forKey: "inner")?.contentOffset.y == 0)
    try await s.key(.end)
    #expect(selected == 11)
    let inner = try #require(await s.host.scrollGeometry(forKey: "inner"))
    let outer = try #require(await s.host.scrollGeometry(forKey: "outer"))
    #expect(inner.contentOffset.y == inner.contentSize.y - 80)
    #expect(position.point?.y == Double(inner.contentOffset.y))
    let rect = try s.bounds(forKey: "inner")
    #expect(rect.y + rect.height - outer.contentOffset.y == 125)
    try await s.key(.home)
    #expect(selected == 0)
    #expect(await s.host.scrollGeometry(forKey: "inner")?.contentOffset.y == 0)
  }

  @Test("An enabled outer viewport reveals focus through a disabled inner viewport")
  func nestedDisabled() async throws {
    let s = try await HeadlessSession(width: 200, height: 130) {
      ScrollView {
        VStack(spacing: 0) {
          Box().frame(height: 180)
          ScrollView {
            VStack(spacing: 0) {
              Box().frame(height: 50)
              Button("Inside") {}.frame(width: 100, height: 28).id("child")
              Box().frame(height: 120)
            }
          }.frame(width: 140, height: 80).scrollDisabled(true).id("inner")
          Box().frame(height: 100)
        }
      }.frame(width: 200, height: 130).id("outer")
    }
    await s.host.setScrollOffset(forKey: "inner", offset: SIMD2(0, 35))
    try await s.host.renderFrame(at: 0)
    try await s.key(.tab)
    #expect(s.focusedKey == "child")
    let inner = try #require(await s.host.scrollGeometry(forKey: "inner"))
    let outer = try #require(await s.host.scrollGeometry(forKey: "outer"))
    let rect = try s.bounds(forKey: "child")
    #expect(inner.contentOffset.y == 35)
    #expect(rect.y + rect.height - inner.contentOffset.y - outer.contentOffset.y == 125)
  }

  @Test("Batched keyboard focus publishes geometry only after its frame is presented")
  func batchedObservation() async throws {
    var offsets: [Float] = []
    let s = try await HeadlessSession(width: 160, height: 120) {
      ScrollView {
        VStack(spacing: 0) {
          Box().frame(height: 180)
          Button("Bottom") {}.frame(width: 100, height: 28)
          Box().frame(height: 80)
        }
      }
      .frame(width: 160, height: 120).id("scroll")
      .onScrollGeometryChange(for: Float.self, of: { $0.contentOffset.y }) { _, y in
        offsets.append(y)
      }
    }
    offsets.removeAll()
    try await s.host.dispatch(.key(KeyEvent(code: .tab)), at: 0.1, inDesktopBatch: true)
    let y = try #require(await s.host.scrollGeometry(forKey: "scroll")?.contentOffset.y)
    #expect(y > 0)
    _ = await s.host.commit(at: 0.1)
    #expect(offsets.isEmpty)
    try await s.host.presentCurrentFrame(at: 0.1)
    #expect(offsets == [y])
  }
}
