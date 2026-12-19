import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaKit
import SerenaLayout
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@AppActor @Suite
struct InsetFieldTests {
  @Test(
    "A marked clause stays anchored to the live editor across theme changes", arguments: [1, 2])
  func inputArea(scale: Int) async throws {
    var query = "Inbox"
    let binding = Binding(get: { query }, set: { query = $0 })
    let session = try await HeadlessSession(
      width: 300, height: 125, scale: Float(scale), reducedMotion: true
    ) {
      VStack(alignment: .leading, spacing: 12) {
        TextField("Mailbox", text: binding)
          .textFieldStyle(InsetTextFieldStyle())
          .fillCrossAxis()
          .id("name")
        SearchField("Search", text: binding, id: "search").fillCrossAxis()
      }
      .padding(16)
      .frame(width: 300)
    }
    let host = session.host
    func candidate() async throws -> TextInputArea {
      let anchor = try #require(host.activeTextInputAnchor)
      return try #require(await anchor.presented(in: host.pipeline))
    }

    for key in ["name", "search"] {
      let field = try #require(host.semanticTree.node(forKey: key))
      let text = try #require(field.children.first)
      let baseline = try #require(host.semanticTree.node(for: text)?.bounds)
      try #require(try await session.focus(id: key))
      try await session.key(.a, modifiers: .primaryEditing)
      try await session.key(.arrowLeft)
      let start = try await candidate()
      #expect(abs(start.rect.x - baseline.x) < 1)
      #expect(start.rect.y >= field.bounds.y)
      #expect(start.rect.y + start.rect.height <= field.bounds.y + field.bounds.height)
      #expect(host.semanticTree.node(for: text)?.bounds == baseline)

      try await host.dispatch(.ime(.preedit("かな", 3..<6)))
      try await session.advance(by: .zero)
      let marked = try await candidate()
      let selection = try #require(host.semanticTree.node(forKey: key)?.textSelection)
      #expect(selection == 3..<6)
      #expect(marked.rect.x > start.rect.x && marked.rect.width > start.rect.width)
      #expect(marked.cursorOffset == Int32(marked.rect.width.rounded()))
      #expect(marked.rect.x + marked.rect.width <= field.bounds.x + field.bounds.width)
      #expect(query == "Inbox")

      try await session.setTheme(.dark)
      #expect(host.focusedNodeID == field.id)
      #expect(host.semanticTree.node(forKey: key)?.textSelection == selection)
      #expect(try await candidate() == marked)
      try await session.key(.escape)
      #expect(try await candidate() == start)
      #expect(query == "Inbox")
      try await session.setTheme(.light)
    }
  }

  @Test("Disabled Clear in a popover leaves the live field's marked clause intact")
  func popoverClear() async throws {
    var query = "Inbox"
    var writes = 0
    let binding = Binding(
      get: { query },
      set: {
        query = $0
        writes += 1
      }
    )
    let session = try await HeadlessSession(width: 360, height: 260, reducedMotion: true) {
      VStack {
        Button("Search") {}.popover(isPresented: .constant(true)) {
          VStack(alignment: .leading, spacing: 12) {
            SearchField("Search", text: binding, id: "live").fillCrossAxis()
            SearchField("Unavailable", text: binding, id: "off").disabled().fillCrossAxis()
          }
          .frame(width: 240)
        }
      }
    }
    try await session.settle()
    let host = session.host
    let field = try #require(host.semanticTree.node(forKey: "live"))
    try #require(try await session.focus(id: "live"))
    try await session.key(.a, modifiers: .primaryEditing)
    try await session.key(.arrowLeft)
    try await host.dispatch(.ime(.preedit("かな", 3..<6)))
    try await session.advance(by: .zero)
    try #require(host.semanticTree.node(forKey: "live")?.textSelection == 3..<6)
    let disabled = try #require(host.semanticTree.node(forKey: "off-clear"))
    try #require(disabled.states.contains(.disabled))
    let point = disabled.bounds.origin + disabled.bounds.size / 2
    let target = try await session.pick(at: point)
    try #require(target.hits.contains { $0.key == "off-clear" })
    try await session.click(at: point)
    #expect(host.focusedNodeID == field.id)
    #expect(host.semanticTree.node(forKey: "live")?.textSelection == 3..<6)
    #expect(query == "Inbox" && writes == 0)
    try await host.dispatch(.ime(.commit("仮名")))
    try await session.advance(by: .zero)
    #expect(query == "仮名Inbox" && writes == 1)
  }

  @Test("A compact search keeps one visible clear target in RTL", arguments: [280, 300, 320])
  func compactSearch(width: Int) async throws {
    var query = String(repeating: "رسالة ", count: 20)
    var writes = 0
    let binding = Binding(
      get: { query },
      set: {
        query = $0
        writes += 1
      }
    )
    let session = try await HeadlessSession(
      width: width, height: 125, scale: 1.25, theme: .dark, reducedMotion: true,
      applyEnvironment: {
        $0.layoutDirection = .rightToLeft
        $0.increaseContrast = true
        $0.reduceTransparency = true
      },
      root: {
        VStack(alignment: .leading, spacing: 12) {
          SearchField("Search", text: binding, id: "live", clearLabel: "Clear mailbox search")
            .fillCrossAxis()
          SearchField("Unavailable", text: binding, id: "off")
            .disabled(true)
            .fillCrossAxis()
        }
        .padding(16)
        .frame(width: Float(width))
      }
    )
    let tree = session.host.semanticTree
    let field = try #require(tree.node(forKey: "live"))
    let clear = try #require(tree.node(forKey: "live-clear"))
    let disabled = try #require(tree.node(forKey: "off-clear"))
    #expect(clear.label == "Clear mailbox search")
    #expect(clear.bounds.x >= 16 && clear.bounds.x + clear.bounds.width <= field.bounds.x)
    #expect(field.bounds.x + field.bounds.width <= Float(width) - 16)
    #expect(disabled.states.contains(.disabled) && !disabled.isFocusable)
    try #require(try await session.focus(id: "live"))
    try await session.click(at: disabled.bounds.origin + disabled.bounds.size / 2)
    #expect(session.host.focusedNodeID == field.id && writes == 0)
    try await session.click(at: clear.bounds.origin + clear.bounds.size / 2)
    #expect(session.host.focusedNodeID == field.id && writes == 1 && query.isEmpty)
  }
}
