import Serena
import SerenaTesting
import Testing

@testable import SerenaHubReference

@AppActor
@Suite("Composer as a public Serena consumer")
struct ComposerTests {
  @Test("Nested task press preserves focus, active clause and selection across a native reset")
  func taskAndComposition() async throws {
    let model = ReferenceEditor()
    let session = try await HeadlessSession(width: 380, height: 320, scale: 0.5) {
      VStack {
        ComposerView(model: model, initiallyFocused: true) { _, _ in }
      }
    }
    _ = try await session.host.commitAndRender()
    try #require(session.host.focusedNodeID != nil)
    #expect(model.isFocused)
    #expect((model.caret?.height ?? 0) > 0)
    let controller = model.controller
    let focus = session.host.focusedNodeID
    try await session.type("> - [ ] Verify 😀\n```swift let x = 3")
    #expect(controller.text == "Verify 😀\nlet x = 3")
    #expect(controller.edit.blocks.first?.quoteDepth == 1)
    #expect(controller.edit.blocks.first?.listStyle?.kind == .task(checked: false))
    #expect(controller.edit.blocks.last?.codeBlockLanguage == "swift")
    let committed = controller.text
    let anchor = controller.selection.head
    try await session.host.dispatch(.ime(.preedit("かな", 0..<3)))
    try await session.key(.tab)
    #expect(controller.edit.imeState.markedRange == anchor..<(anchor + 6))
    let selection = controller.selection
    #expect(selection == .range(anchor..<(anchor + 3)))
    let tree = try WorkspaceTests.Tree.decode(try await session.treeJSON()).tree
    let button = try #require(tree.frame("composer.task.0"))
    try await session.click(at: [button.x + button.width / 2, button.y + button.height / 2])
    #expect(controller.edit.blocks.first?.listStyle?.kind == .task(checked: true))
    #expect(controller.edit.isComposing)
    #expect(controller.selection == selection)
    #expect(session.host.focusedNodeID == focus)
    model.switchThread(to: "Readings")
    _ = try await session.host.commitAndRender()
    #expect(controller.text.isEmpty && !controller.edit.isComposing)
    #expect(session.host.focusedNodeID == focus)
    #expect(model.isFocused)
    try await session.type("Other")
    model.switchThread(to: "Document review")
    #expect(controller.text == committed)
    #expect(controller.selection == .caret(anchor))
    #expect(controller.edit.blocks.first?.listStyle?.kind == .task(checked: true))
    model.switchThread(to: "Readings")
    #expect(controller.text == "Other")
    try await session.key(.escape)
    #expect(!model.isFocused)
  }

  @Test("IME input rules can be reversed, and completion navigates and deletes atomic mentions")
  func rulesAndMentions() async throws {
    let model = ReferenceEditor()
    var messages: [String] = []
    let session = try await HeadlessSession(width: 320, height: 350, scale: 0.5) {
      ComposerView(model: model) { text, _ in messages.append(text) }
    }
    let controller = model.controller
    try #require(try await session.focus(id: "composer.editor"))
    try await session.type("😀 **é** @")
    #expect(controller.text == "😀 é @")
    #expect(controller.edit.marks.first == InlineMark(range: 5..<7, kind: .bold))
    #expect(model.suggestions == ReferenceEditor.people)
    try await session.key(.arrowDown)
    try await session.key(.tab)
    #expect(controller.text == "😀 é @Grace ")
    try await session.key(.backspace)
    #expect(controller.text == "😀 é @")
    try await session.type("ad")
    #expect(model.suggestions == ["@Ada"])
    try #require(try await session.press(id: "composer.mention.@Ada"))
    #expect(controller.text == "😀 é @Ada ")
    #expect(controller.edit.marks.last?.kind.isPill == true)
    try await session.key(.arrowLeft)
    #expect(model.suggestions.isEmpty)
    try await session.key(.arrowRight)
    try await session.type("!")
    try await session.key(.backspace)
    try await session.key(.backspace)
    try await session.key(.backspace)
    #expect(controller.text == "😀 é ")
    try await session.type("@Ada \n```swift")
    try await session.host.dispatch(.ime(.preedit(" ", 0..<1)))
    try await session.host.dispatch(.ime(.commit(" ")))
    #expect(controller.edit.blocks.last?.codeBlockLanguage == "swift")
    try await session.key(.backspace)
    #expect(controller.text == "😀 é @Ada \n```swift")
    #expect(!controller.edit.isComposing)
    #expect(controller.edit.blocks.last == .paragraph)
    try await session.type(" return")
    try await session.key(.enter, modifiers: .primaryEditing)
    #expect(messages == ["😀 **é** @Ada \n```swift\nreturn\n```"])
    #expect(!controller.canUndo && !model.canSend)
  }

  @Test("Modifier hints and layout-aware punctuation chords reach the editor and Settings")
  func shortcuts() async throws {
    let model = ReferenceEditor()
    var opened: String?
    let action = OpenWindowAction { opened = $0.id }
    let session = try await HeadlessSession(width: 300, height: 220, scale: 0.5) {
      ComposerView(model: model) { _, _ in }.environment(\.openWindow, action)
    }
    try #require(try await session.focus(id: "composer.editor"))
    try await session.host.dispatch(.modifiersChanged(.primaryEditing))
    #expect(try await session.explainLayout(key: "composer.hints") != nil)
    try await session.key(.rightBracket, modifiers: .primaryEditing)
    #expect(model.controller.edit.blocks.first?.quoteDepth == 1)
    try await session.key(.leftBracket, modifiers: .primaryEditing)
    #expect(model.controller.edit.blocks.first == .paragraph)
    try await session.key(.comma, modifiers: .primaryEditing)
    #expect(opened == "settings")
    try await session.host.dispatch(.modifiersChanged([]))
    #expect(try await session.explainLayout(key: "composer.toolbar") != nil)
    try await session.key(.grave, modifiers: .control)
    #expect(model.controller.edit.blocks.first?.codeBlockLanguage == "swift")
    try await session.type("> - [ ] text")
    #expect(model.controller.text == "> - [ ] text")
    try await session.host.dispatch(.ime(.preedit("字", 0..<3)))
    try await session.key(.grave, modifiers: .control)
    #expect(model.controller.edit.isComposing)
    #expect(model.controller.edit.blocks.first?.codeBlockLanguage == "swift")
  }
}

extension ComposerTests {
  @Test("Send keeps its name and frame through hints and delivers each enabled action once")
  func sendMessage() async throws {
    let model = ReferenceEditor()
    var messages: [String] = []
    let session = try await HeadlessSession(width: 320, height: 220, scale: 2, theme: .dark) {
      ComposerView(model: model) { text, _ in messages.append(text) }
        .environment(\.reduceTransparency, true)
    }
    let host = session.host
    let key = "composer.send"
    try #require(try await session.focus(id: "composer.editor"))
    let editor = try #require(host.focusedNodeID)
    let empty = try #require(host.semanticTree.node(forKey: key))
    #expect(empty.label == "Send message" && empty.role == .button)
    #expect(empty.bounds.size == [60, 30])
    #expect(empty.states.contains(.disabled) && !empty.isFocusable)
    #expect(try await !session.press(id: key))
    try await session.type("First")
    for hints in [false, true, false, true] {
      try await host.dispatch(.modifiersChanged(hints ? .primaryEditing : []))
      _ = try await host.commitAndRender()
      let tree = host.semanticTree
      let send = try #require(tree.node(forKey: key))
      let buttons = tree.nodes(withRole: .button).filter { $0.label == "Send message" }
      #expect(buttons.map(\.id) == [send.id])
      #expect(send.supportedActions.contains(.press) && send.isFocusable)
      #expect(send.bounds == empty.bounds)
      let hint = KeyModifiers.primaryEditing == .meta ? "⌘↵" : "⌃↵"
      #expect(tree.nodes(withRole: .text).contains { $0.label == (hints ? hint : "Send") })
      #expect(host.focusedNodeID == editor)
      #expect(messages.isEmpty)
    }
    try await session.key(.enter, modifiers: .primaryEditing)
    #expect(messages == ["First"])
    #expect(!model.canSend && model.controller.text.isEmpty)
    #expect(host.semanticTree.node(forKey: key)?.states.contains(.disabled) == true)
    try await host.dispatch(.modifiersChanged([]))
    try await session.type("Second")
    let bounds = try #require(host.semanticTree.node(forKey: key)?.bounds)
    try await session.click(at: bounds.origin + [4, 15])
    #expect(host.focusedNodeID == editor && model.isFocused)
    #expect(messages == ["First", "Second"])
    #expect(try await !session.press(id: key))
  }

  @Test("The toolbar preserves editor selection and protects marked text from Send")
  func sendDuringComposition() async throws {
    let model = ReferenceEditor()
    var messages: [String] = []
    let session = try await HeadlessSession(width: 380, height: 240) {
      ComposerView(model: model) { text, _ in messages.append(text) }
    }
    let host = session.host
    let controller = model.controller
    try #require(try await session.focus(id: "composer.editor"))
    let editor = try #require(host.focusedNodeID)
    try await session.type("Draft")
    try await session.key(.a, modifiers: .primaryEditing)
    let selection = controller.selection
    #expect(selection.range == 0..<5)
    func clickTool(_ label: String) async throws {
      let buttons = host.semanticTree.nodes(withRole: .button)
      let bounds = try #require(buttons.first { $0.label == label }?.bounds)
      try await session.click(at: bounds.origin + bounds.size / 2)
    }
    try await clickTool("Indent")
    #expect(controller.edit.blocks.first?.quoteDepth == 1)
    #expect(host.focusedNodeID == editor && controller.selection == selection)
    try await host.dispatch(.ime(.preedit("かな", 0..<3)))
    _ = try await host.commitAndRender()
    let marked = try #require(controller.edit.imeState.markedRange)
    let clause = controller.selection
    #expect(!model.canSend)
    #expect(try await !session.press(id: "composer.send"))
    for label in ["Outdent", "Send message"] {
      try await clickTool(label)
      #expect(controller.edit.imeState.markedRange == marked)
      #expect(controller.edit.blocks.first?.quoteDepth == 1)
      #expect(controller.selection == clause)
      #expect(host.focusedNodeID == editor)
      #expect(messages.isEmpty)
    }
    try await host.dispatch(.ime(.commit("仮名")))
    #expect(try await session.press(id: "composer.send"))
    #expect(messages == ["> 仮名"])
  }

  @Test("A disabled toolbar action preserves focus only on its own visible hit area")
  func disabledToolbarFocus() async throws {
    var count = 0
    let controller = TextFieldController(text: "Draft")
    let session = try await HeadlessSession(width: 240, height: 160) {
      VStack {
        TextField("Message", controller: controller).id("editor")
        Button("Send") { count += 1 }
          .disabled().id("visible").nonFocusStealingInteractive()
        ZStack {
          Button("Send") { count += 1 }
            .disabled().id("covered").nonFocusStealingInteractive()
          Button("Other") { count += 1 }
            .disabled().id("cover")
        }
      }
    }
    try #require(try await session.focus(id: "editor"))
    let editor = try #require(session.host.focusedNodeID)
    for key in ["visible", "cover"] {
      let bounds = try #require(session.host.semanticTree.node(forKey: key)?.bounds)
      try await session.click(at: bounds.origin + bounds.size / 2)
      #expect(session.host.focusedNodeID == (key == "visible" ? editor : nil))
      #expect(try await !session.press(id: key))
      #expect(count == 0)
    }
  }

  @Test("Paste prefers files over thumbnails and preserves rich data with a removable draft")
  func paste() async throws {
    let model = ReferenceEditor()
    let session = try await HeadlessSession(width: 390, height: 265, scale: 0.5) {
      ComposerView(model: model) { _, _ in }
    }
    try #require(try await session.focus(id: "composer.editor"))
    let png: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    var image = ClipboardPayload.plainText("Preview")
    image.set(png, for: .png)
    var files = image
    files.setString("file:///tmp/Proof%20A.png\r\nfile:///tmp/run.mov", for: .uriList)
    let rtf = Array("{\\rtf1 Test}".utf8)
    let text = (1...50).map(String.init).joined(separator: "\n")
    let payloads = [
      files, image, ClipboardPayload(representations: [.rtf: rtf]), .plainText(text),
      .plainText("> literal"),
    ]
    for payload in payloads {
      session.host.clipboard.write(payload)
      try await session.key(.v, modifiers: .primaryEditing)
    }
    try await session.type(" continued")
    #expect(model.controller.text == "> literal continued")
    #expect(model.controller.edit.blocks == [.paragraph])
    try #require(model.attachments.count == 5)
    #expect(model.attachments[0].title == "Proof A.png")
    #expect(model.attachments[1].title == "run.mov")
    #expect(model.attachments[2].data.payload.pngBytes == png)
    #expect(model.attachments[3].data.payload.data(for: .rtf) == rtf)
    #expect(model.attachments[4].data.payload.plainText == text)
    let id = model.attachments[0].id
    try #require(try await session.press(id: "composer.remove.\(id)"))
    #expect(model.attachments.count == 4)
    model.switchThread(to: "Prototypes")
    #expect(model.attachments.isEmpty)
    model.switchThread(to: "Document review")
    #expect(model.attachments.count == 4)
  }

  @Test("Only the hit editor accepts image data and resolved file promises")
  func drops() async throws {
    let model = ReferenceEditor()
    let feed = ReferenceFeed(count: 0)
    let session = try await HeadlessSession(width: 430, height: 370, scale: 0.5) {
      VStack {
        Text("Feed").frame(height: 120).id("elsewhere")
        ComposerView(model: model, onSend: feed.send)
      }
    }
    let tree = try WorkspaceTests.Tree.decode(try await session.treeJSON()).tree
    let panel = try #require(tree.frame("composer.editor"))
    let other = try #require(tree.frame("elsewhere"))
    let inside = SIMD2(panel.x + 16, panel.y + 12)
    let outside = SIMD2(other.x + 1, other.y + 1)
    let image = ClipboardPayload(representations: [.png: [137, 80, 78, 71]])
    let host = session.host
    try await host.dispatch(.fileDragHover(.init(position: outside, kinds: [.image])))
    #expect(!model.isTargeted)
    try await host.dispatch(.fileDrop(.init(payload: image, position: outside)))
    #expect(model.attachments.isEmpty)
    try await host.dispatch(.fileDragHover(.init(position: inside, kinds: [.image])))
    #expect(model.isTargeted)
    try await host.dispatch(.fileDragLeave)
    #expect(!model.isTargeted)
    try await host.dispatch(.fileDrop(.init(payload: image, position: inside)))
    try await host.dispatch(.fileDragHover(.init(position: inside, kinds: [.file, .video])))
    #expect(model.isTargeted)
    try await host.dispatch(.fileDrop(.init(paths: ["/tmp/clip.mov"], position: inside)))
    #expect(!model.isTargeted)
    #expect(model.attachments.map(\.title) == ["Image · PNG", "clip.mov"])
    try #require(try await session.press(id: "composer.send"))
    let message = try #require(feed.message(0))
    #expect(message.text.isEmpty)
    #expect(feed.plainText(0) == "[Image · PNG]\n[clip.mov]")
    #expect(message.attachments.first?.data.payload == image)
    #expect(message.attachments.last?.data.paths == ["/tmp/clip.mov"])
    #expect(model.attachments.isEmpty)
  }
}
