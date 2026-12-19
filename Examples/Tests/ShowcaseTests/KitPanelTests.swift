import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaShowcase

private struct PanelFixture: View {
  let model: KitControlsModel
  let styled: Bool
  @Environment(\.theme) private var theme

  var body: some View {
    KitControlsPanel(model: model, styled: styled, prefix: "sample")
      .padding(14)
      .frame(width: 250)
      .preferredTheme(styled ? theme.comparisonTheme(contrast: false) : theme)
      .onKeyDown { event in
        if event.code == .escape { Issue.record("Escape reached the panel behind the overlay") }
        return false
      }
  }
}

@AppActor @Suite
struct KitPanelTests {
  private typealias Session = HeadlessSession<PanelFixture>

  private func open(_ model: KitControlsModel, styled: Bool) async throws -> Session {
    try await HeadlessSession(
      width: 280, height: 630, reducedMotion: true, preferNativeWebGPU: true
    ) {
      PanelFixture(model: model, styled: styled)
    }
  }

  private func pointer(
    _ session: Session, _ phase: PointerPhase, at point: SIMD2<Float>
  ) async throws {
    let time = session.clock.now.seconds
    let event = PointerEvent(
      position: point, button: phase == .moved ? nil : .primary, phase: phase, timestamp: time)
    try await session.host.dispatch(.pointer(event), at: time)
    try await session.advance(by: .zero)
  }

  @Test(
    "One live editor per field, masked values and a stable search target", arguments: [false, true])
  func fields(styled: Bool) async throws {
    let model = KitControlsModel()
    let session = try await open(model, styled: styled)
    let host = session.host
    let fields = host.semanticTree.nodes(withRole: .textField)
    #expect(fields.count == 3)
    for key in ["sample-name", "sample-secure", "sample-search"] {
      let field = try #require(fields.first { $0.key == key })
      #expect(field.isFocusable)
      try await session.key(.tab)
      #expect(host.focusedNodeID == field.id)
      #expect(host.semanticTree.node(forKey: key)?.bounds == field.bounds)
      if key == "sample-secure" {
        try await session.type("test-code")
        let secure = try #require(host.semanticTree.node(forKey: key))
        #expect(secure.textSelection == nil)
        #expect(secure.value == String(repeating: "•", count: 9))
        let output = try await session.treeJSON()
        #expect(!output.contains("test-code"))
      }
    }
    let search = try #require(host.semanticTree.node(forKey: "sample-search"))
    try await session.type("billing")
    let clear = try #require(host.semanticTree.node(forKey: "sample-search-clear"))
    #expect(clear.role == .button && clear.label == "Clear search")
    #expect(clear.bounds.x >= search.bounds.x + search.bounds.width)
    #expect(host.semanticTree.node(forKey: "sample-search")?.bounds == search.bounds)
    try await session.click(at: clear.bounds.origin + clear.bounds.size / 2)
    #expect(host.focusedNodeID == search.id && model.query.isEmpty)
    #expect(host.semanticTree.node(forKey: "sample-search-clear") == nil)
    try await session.type("drafts")
    #expect(model.query == "drafts")
    try #require(try await session.focus(id: "sample-name"))
    try await session.key(.a, modifiers: .primaryEditing)
    let name = try #require(host.semanticTree.node(forKey: "sample-name"))
    #expect(name.textSelection == 0..<5)
    try await host.dispatch(.ime(.preedit("かな", 0..<3)))
    try await session.advance(by: .zero)
    try await session.click(at: clear.bounds.origin + clear.bounds.size / 2)
    #expect(host.focusedNodeID == name.id && model.query.isEmpty)
    try await host.dispatch(.ime(.commit("仮名")))
    try await session.advance(by: .zero)
    #expect(model.name == "仮名")
  }

  @Test(
    "Segment preview defers writes and arrows skip the unavailable tone", arguments: [false, true])
  func choices(styled: Bool) async throws {
    let model = KitControlsModel()
    let session = try await open(model, styled: styled)
    let host = session.host
    let tree = host.semanticTree
    let group = try #require(tree.node(forKey: "sample-delivery"))
    let tabs = group.children.compactMap { tree.node(for: $0) }
    try #require(tabs.count == 3 && tabs.allSatisfy { $0.role == .tab })
    let middle = tabs[1].bounds.origin + tabs[1].bounds.size / 2
    let last = tabs[2].bounds.origin + tabs[2].bounds.size / 2
    try await pointer(session, .moved, at: middle)
    #expect(model.frequencyWrites == 0)
    try await pointer(session, .down, at: middle)
    try await pointer(session, .cancelled, at: middle)
    #expect(model.frequencyWrites == 0)
    try await pointer(session, .down, at: middle)
    try await pointer(session, .moved, at: last)
    #expect(model.frequency == "Now" && model.frequencyWrites == 0)
    try await pointer(session, .up, at: last)
    #expect(model.frequency == "Weekly" && model.frequencyWrites == 1)
    #expect(host.focusedNodeID == tabs[2].id)
    let tones = try #require(tree.node(forKey: "sample-tone"))
    let radios = tones.children.compactMap { tree.node(for: $0) }
    try #require(radios.count == 3 && radios[1].states.contains(.disabled))
    try await session.key(.tab)
    #expect(host.focusedNodeID == radios[0].id)
    try await session.key(.arrowRight)
    #expect(host.focusedNodeID == radios[2].id)
    #expect(model.tone == "Pop" && model.toneWrites == 1)
    try await session.key(.arrowLeft)
    #expect(host.focusedNodeID == radios[0].id)
    #expect(model.tone == "Bell" && model.toneWrites == 2)
  }

  @Test("Off-center grabs and repeat cancellation survive theme changes", arguments: [false, true])
  func adjustments(styled: Bool) async throws {
    let model = KitControlsModel()
    let session = try await open(model, styled: styled)
    let tree = session.host.semanticTree
    let slider = try #require(tree.node(forKey: "sample-volume")?.bounds)
    let grab = slider.origin + slider.size / 2 + [7, 0]
    try await pointer(session, .down, at: grab)
    #expect(model.volume == 50)
    try await session.setTheme(.dark)
    let moved = grab + [(slider.width - 20) * 0.25, -36]
    try await pointer(session, .moved, at: moved)
    #expect(model.volume == 75)
    try await pointer(session, .up, at: moved)
    let up = try #require(tree.nodes.values.first { $0.label == "Increment" }?.bounds)
    let down = try #require(tree.nodes.values.first { $0.label == "Decrement" }?.bounds)
    let point = down.origin + down.size / 2
    try await pointer(session, .down, at: up.origin + up.size / 2)
    #expect(model.repeats == 3)
    try await session.advance(by: .milliseconds(480), fps: 20)
    #expect(model.repeats == 3)
    try await session.advance(by: .milliseconds(30), fps: 20)
    #expect(model.repeats == 4)
    try await pointer(session, .moved, at: point)
    try await session.advance(by: .milliseconds(100), fps: 20)
    #expect(model.repeats == 3)
    try await pointer(session, .cancelled, at: point)
    try await session.advance(by: .milliseconds(650), fps: 20)
    #expect(model.repeats == 3)
  }

  @Test("Transient panels fit compact windows and return focus", arguments: [false, true])
  func presentations(styled: Bool) async throws {
    let model = KitControlsModel()
    let session = try await open(model, styled: styled)
    let host = session.host
    for (opener, panel) in [
      ("sample-menu", "sample-menu.menu"),
      ("sample-details", "sample-details.popover"),
      ("sample-reset", "sample-reset.confirmationDialog.surface"),
    ] {
      let button = try #require(host.semanticTree.node(forKey: opener))
      try await session.click(at: button.bounds.origin + button.bounds.size / 2)
      try await session.setTheme(.dark)
      let bounds = try #require(host.semanticTree.node(forKey: panel)?.bounds)
      try #require(bounds.x >= 0 && bounds.x + bounds.width <= session.viewport.x)
      try #require(bounds.y >= 0 && bounds.y + bounds.height <= session.viewport.y)
      // Sample the margin between the top border and the first item.
      let theme = styled ? Theme.dark.comparisonTheme(contrast: false) : .dark
      let expected = RGBA8Framebuffer.encodeSRGB(theme.palette.surfaceElevated.simd)
      let frame = try await session.framebuffer()
      let paint = frame.pixel(x: Int(bounds.x + bounds.width / 2), y: Int(bounds.y + 3))
      let delta = max(
        abs(Int(paint.r) - Int(expected.r)), abs(Int(paint.g) - Int(expected.g)),
        abs(Int(paint.b) - Int(expected.b)))
      if delta > 2 {
        let crop = frame.cropped(
          x: Int(bounds.x), y: Int(bounds.y), width: Int(bounds.width), height: Int(bounds.height))
        Attachment.record(PNGCodec.encode(crop), named: "\(panel).png")
        Attachment.record("Click \(opener), change to dark.", named: "events.txt")
      }
      #expect(delta <= 2, "\(panel) painted \(paint), expected \(expected)")
      try await session.key(.escape)
      #expect(host.semanticTree.node(forKey: panel) == nil)
      #expect(host.focusedNodeID == button.id)
      #expect(model.resets == 0 && model.volume == 50)
      try await session.setTheme(.light)
    }
    try #require(try await session.press(id: "sample-menu"))
    try #require(try await session.press(id: "sample-louder"))
    #expect(model.volume == 60 && model.commandCount == 1)
    let info = try #require(host.semanticTree.node(forKey: "sample-details"))
    try await session.click(at: info.bounds.origin + info.bounds.size / 2)
    let done = try #require(host.semanticTree.node(forKey: "sample-dismiss"))
    try await session.click(at: done.bounds.origin + done.bounds.size / 2)
    #expect(host.semanticTree.node(forKey: "sample-summary") == nil)
    #expect(host.focusedNodeID == info.id)
    try #require(try await session.press(id: "sample-reset"))
    try #require(try await session.press(id: "sample-confirm"))
    #expect(model.resets == 1 && model.volume == 50)
    #expect(try await !session.press(id: "sample-confirm"))
  }
}
