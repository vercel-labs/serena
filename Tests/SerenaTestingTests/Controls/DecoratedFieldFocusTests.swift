import SerenaA11y
import SerenaHostSPI
import SerenaKit
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@Suite @AppActor
struct DecoratedFieldFocusTests {
  private struct Editors: View {
    @State private var query = ""
    @State private var secret = ""
    @FocusState private var focus: String? = "query"

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        TextField("Query", text: $query)
          .textFieldStyle(InsetTextFieldStyle())
          .focused($focus, equals: "query")
          .id("query")
        SecureField("Password", text: $secret)
          .id("secret")
          .focused($focus, equals: "secret")
          .textFieldStyle(InsetTextFieldStyle())
        TextField("Disabled", text: $query)
          .textFieldStyle(InsetTextFieldStyle())
          .focused($focus, equals: "disabled")
          .disabled(true)
          .id("disabled")
        Button("Blur") { focus = nil }.id("blur")
        Button("Focus password") { focus = "secret" }.id("move")
        Text(focus ?? "none").id("binding")
      }
      .padding(12)
    }
  }

  @Test("A decorated field binds programmatic and keyboard focus to the same editor")
  func fieldBindings() async throws {
    let session = try await HeadlessSession(width: 280, height: 360, reducedMotion: true) {
      Editors()
    }
    let host = session.host
    let tree = host.semanticTree
    let query = try #require(tree.node(forKey: "query"))
    let secret = try #require(tree.node(forKey: "secret"))
    #expect(host.focusedNodeID == query.id)
    #expect(tree.nodes.values.filter(\.isFocusable).count == 4)
    #expect(tree.node(forKey: "disabled")?.isFocusable == false)
    try await session.type("inbox")
    #expect(host.semanticTree.node(forKey: "query")?.value == "inbox")
    try await session.key(.tab)
    #expect(host.focusedNodeID == secret.id)
    try await session.type("classified")
    #expect(host.semanticTree.node(forKey: "binding")?.label == "secret")
    #expect(host.semanticTree.node(forKey: "secret")?.value == "••••••••••")
    #expect(try await !session.treeJSON().contains("classified"))
    try #require(try await session.press(id: "blur"))
    #expect(host.focusedNodeID == nil)
    try #require(try await session.press(id: "move"))
    #expect(host.focusedNodeID == secret.id)
    try await session.key(.tab)
    #expect(host.focusedNodeID == tree.node(forKey: "blur")?.id)
    try await session.key(.tab, modifiers: .shift)
    #expect(host.focusedNodeID == secret.id)
    try await session.key(.tab, modifiers: .shift)
    #expect(host.focusedNodeID == query.id)
  }

  @Test("A separate container keeps its own focus beside a decorated search")
  func independentTargets() async throws {
    struct Container: View {
      @State private var query = "mail"
      @FocusState private var group = true
      @FocusState private var editor: Bool

      var body: some View {
        VStack {
          SearchField("Search", text: $query, id: "search")
            .focused($editor)
        }
        .focused($group)
        .id("outer")
      }
    }

    let session = try await HeadlessSession(width: 300, height: 100, reducedMotion: true) {
      Container()
    }
    let host = session.host
    let tree = host.semanticTree
    #expect(host.focusedNodeID == tree.node(forKey: "outer")?.id)
    try await session.key(.tab)
    #expect(host.focusedNodeID == tree.node(forKey: "search")?.id)
    try #require(try await session.press(id: "search-clear"))
    #expect(host.focusedNodeID == tree.node(forKey: "search")?.id)
    #expect(host.semanticTree.node(forKey: "search")?.value == "")
  }
}

extension DecoratedFieldFocusTests {
  private struct FlatGroup: View {
    let secondEditor: Bool
    @State private var query = ""
    @State private var secret = ""
    @FocusState private var group = true

    var body: some View {
      Group {
        TextField("Query", text: $query)
          .textFieldStyle(InsetTextFieldStyle())
          .id("query")
        if secondEditor {
          SecureField("Password", text: $secret)
            .textFieldStyle(InsetTextFieldStyle())
            .id("second")
        } else {
          Button("Go") {}.id("second")
        }
      }
      .focused($group)
    }
  }

  @Test("A flattened group owns focus independently of its field styles", arguments: [false, true])
  func multipleRoots(secondEditor: Bool) async throws {
    let session = try await HeadlessSession(width: 300, height: 160, reducedMotion: true) {
      FlatGroup(secondEditor: secondEditor)
    }
    let host = session.host
    let tree = host.semanticTree
    let query = try #require(tree.node(forKey: "query"))
    let next = try #require(tree.node(forKey: "second"))
    let outer = try #require(host.focusedNodeID)
    #expect(outer != query.id && outer != next.id)
    #expect(tree.nodes.values.filter(\.isFocusable).count == 3)
    try await session.key(.tab)
    #expect(host.focusedNodeID == query.id)
    try await session.key(.tab)
    #expect(host.focusedNodeID == next.id)
  }
}

extension DecoratedFieldFocusTests {
  private struct FlatStyle: TextFieldStyle {
    func makeBody(configuration: TextFieldStyleConfiguration) -> some View {
      Group {
        Text("Search")
        configuration.field
      }
    }
  }

  @Test("A single field style can put its caption beside the editor in a flat group")
  func multipleDecorationRoots() async throws {
    struct Search: View {
      @State private var query = ""
      @FocusState private var focused = true

      var body: some View {
        TextField("Query", text: $query)
          .textFieldStyle(FlatStyle())
          .focused($focused)
          .id("query")
      }
    }

    let session = try await HeadlessSession(width: 300, height: 120, reducedMotion: true) {
      Search()
    }
    let tree = session.host.semanticTree
    let field = try #require(tree.node(forKey: "query"))
    #expect(session.host.focusedNodeID == field.id)
    #expect(tree.nodes.values.filter(\.isFocusable).count == 1)
    try await session.type("inbox")
    #expect(session.host.semanticTree.node(forKey: "query")?.value == "inbox")
  }
}
