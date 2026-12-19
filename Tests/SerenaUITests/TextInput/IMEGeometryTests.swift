import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaHost
@testable import SerenaUI

@AppActor
@Observable
private final class IMEDocument {
  var text = "base"
  var changes: [String] = []
  var submits = 0
}

@AppActor
@Suite("IME layout, marked clauses and binding transactions")
struct IMEGeometryTests {
  init() { ensureTestGPUBackendRegistered() }

  private func area<Root: View>(_ host: SerenaAppHost<Root>) async throws -> TextInputArea {
    let anchor = try #require(host.activeTextInputAnchor)
    return try #require(await anchor.presented(in: host.pipeline))
  }

  @Test("A pending window resize cannot clip the IME against an uncommitted viewport")
  func resizeBeforeCommit() async throws {
    let field = TextField("Name", controller: TextFieldController(text: "Example"))
      .frame(width: 260, height: 48).id("name").accessibilityLabel("Name")
    let host = await SerenaAppHost.start(root: field, width: 320, height: 100)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "name"))
    try await host.commitAndRender(at: 0.1)
    let before = try await area(host)
    #expect(before.rect.x > 16)
    try await host.dispatch(.resize(width: 16, height: 100), at: 0.2)
    #expect(host.environment.viewportSize.x == 16)
    #expect(try await area(host) == before)
    try await host.commitAndRender(at: 0.3)
    let after = try await area(host)
    #expect(after.rect.x + after.rect.width <= 16)
  }

  @Test("Directional selection anchors the active end in logical window points")
  func directionalSelection() async throws {
    let controller = TextFieldController(text: "abcde")
    let field = TextField("Name", controller: controller)
      .frame(width: 250, height: 48).id("name").accessibilityLabel("Name")
    let host = await SerenaAppHost.start(
      root: field, width: 360, height: 120, scale: 2, preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "name"))
    controller.edit.setSelection(TextSelection(anchor: 1, head: 4))
    try await host.commitAndRender(at: 0.1)
    let bounds = try #require(host.layoutRect(forKey: "name"))
    let anchor = try #require(host.activeTextInputAnchor)
    let forward = try await area(host)
    controller.edit.setSelection(TextSelection(anchor: 4, head: 1))
    // A controller can change while a committed scene awaits presentation. Do not combine
    // its new selection with the field's committed layout.
    #expect(try await area(host) == forward)
    try await host.commitAndRender(at: 0.2)
    let backward = try await area(host)
    #expect(host.layoutRect(forKey: "name") == bounds)
    #expect(forward.rect.x > backward.rect.x && backward.rect.x > bounds.x)
    #expect(backward.rect.y > bounds.y && backward.rect.y < bounds.y + bounds.height)
    #expect(forward.rect.width == backward.rect.width && forward.rect.width <= 2)
    #expect(forward.cursorOffset == 0 && backward.cursorOffset == 0)
    #expect(await anchor.presented(in: host.pipeline) == nil)
    let local = try #require(host.session.textCaretRect(nodeID: anchor.textNodeID, byteOffset: 1))
    let origin = try #require(host.session.textContentOrigin(for: anchor.textNodeID))
    #expect(abs(backward.rect.x - (origin.x + local.x)) < 0.01)
  }

  @Test("SDL scalar offsets select a clause; Escape restores the original backward selection")
  func japaneseClause() async throws {
    var sdl = SDL3EventTranslator(activeWindowID: 4)
    let controller = TextFieldController(text: "abcde")
    let selection = TextSelection(anchor: 4, head: 1)
    controller.edit.setSelection(selection)
    let field = TextField("Name", controller: controller)
      .frame(width: 250, height: 48).id("name").accessibilityLabel("Name")
    let host = await SerenaAppHost.start(
      root: field, width: 360, height: 100, preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "name"))
    try await host.commitAndRender(at: 0.1)
    let before = try await area(host)
    let frame = await host.pipeline.framebuffer()
    let result = sdl.translateTextEditing(windowID: 4, text: "にほん", start: 1, length: 2)
    try await host.dispatch(try #require(result.events.first), at: 0.2)
    try await host.commitAndRender(at: 0.3)
    #expect(controller.edit.selectedText == "ほん")
    let clause = try await area(host)
    #expect(clause.rect.x > before.rect.x)
    #expect(clause.rect.width > before.rect.width)
    #expect(clause.cursorOffset == Int32(clause.rect.width.rounded()))
    let marked = await host.pipeline.framebuffer()
    #expect(PixelDiff.compare(frame, marked, channelTolerance: 1).maxChannelDelta > 1)
    _ = try PNGCodec.validate(await host.capturePNG())
    let changed = sdl.translateTextEditing(windowID: 4, text: "にほん", start: 0, length: 1)
    try await host.dispatch(try #require(changed.events.first), at: 0.4)
    try await host.commitAndRender(at: 0.5)
    let first = try await area(host)
    #expect(first.rect.x < clause.rect.x)
    try await host.dispatch(.key(KeyEvent(code: .escape, timestamp: 0.6)), at: 0.6)
    try await host.commitAndRender(at: 0.7)
    #expect(try await area(host) == before)
    #expect(controller.selection == selection && controller.text == "abcde")
    #expect(!controller.canUndo && !controller.edit.isComposing)
  }

  @Test("A binding survives layout during preedit and receives an identical commit exactly once")
  func bindingTransaction() async throws {
    let model = IMEDocument()
    let binding = Binding(get: { model.text }, set: { model.text = $0 })
    let field = TextField("Search", text: binding)
      .onTextChange { model.changes.append($0) }.onSubmit { model.submits += 1 }
      .id("search").accessibilityLabel("Search")
    let host = await SerenaAppHost.start(
      root: field, width: 300, height: 100, preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "search"))
    var sdl = SDL3EventTranslator(activeWindowID: 7)
    let event = sdl.translateTextEditing(windowID: 7, text: "中文", start: 2, length: 0)
    try await host.dispatch(try #require(event.events.first), at: 0.1)
    try await host.commitAndRender(at: 0.2)
    #expect(model.text == "base" && model.changes.isEmpty)
    #expect(host.semanticTree.node(forKey: "search")?.value == "base中文")
    let anchor = try await area(host)
    for code in [KeyCode.arrowDown, .enter, .backspace, .space] {
      try await host.dispatch(.key(KeyEvent(code: code, timestamp: 0.3)), at: 0.3)
    }
    #expect(model.submits == 0 && model.changes.isEmpty)
    let commit = sdl.translateTextInput(windowID: 7, text: "中文")
    try await host.dispatch(try #require(commit.events.first), at: 0.4)
    try await host.commitAndRender(at: 0.5)
    #expect(try await area(host) == anchor)
    #expect(model.text == "base中文" && model.changes == ["base中文"])
    try await host.dispatch(.ime(.preedit("draft", 0..<2)), at: 0.6)
    try await host.commitAndRender(at: 0.7)
    let cancel = sdl.translateTextEditing(windowID: 7, text: "", start: 0, length: 0)
    try await host.dispatch(try #require(cancel.events.first), at: 0.8)
    try await host.commitAndRender(at: 0.9)
    #expect(try await area(host) == anchor)
    #expect(model.changes == ["base中文"])
    try await host.dispatch(
      .key(KeyEvent(code: .z, modifiers: .primaryEditing, timestamp: 1)), at: 1)
    #expect(model.text == "base")
  }

  @Test("Multiline preedit follows its active line, then blur restores the document")
  func multilinePreedit() async throws {
    let model = IMEDocument()
    model.text = "line one\nline two\n"
    let field = TextEditor(text: Binding(get: { model.text }, set: { model.text = $0 }))
      .frame(width: 240, height: 140).id("notes").accessibilityLabel("Notes")
    let host = await SerenaAppHost.start(root: field, width: 300, height: 160)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "notes"))
    try await host.commitAndRender(at: 0.1)
    let initial = try await area(host)
    try await host.dispatch(.ime(.preedit("ni\nhao", 0..<6)), at: 0.2)
    try await host.commitAndRender(at: 0.3)
    let clause = try await area(host)
    #expect(clause.rect.y > initial.rect.y)
    #expect(clause.rect.width > initial.rect.width && clause.cursorOffset > 0)
    #expect(abs(clause.rect.height - initial.rect.height) < 0.01)
    #expect(model.text == "line one\nline two\n")
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.4)), at: 0.4)
    #expect(host.semanticTree.node(forKey: "notes")?.value == "line one\nline two\nni\nhao")
    #expect(await host.invokeSemanticAction(.blur, on: "notes"))
    try await host.commitAndRender(at: 0.5)
    #expect(host.activeTextInputAnchor == nil)
    #expect(host.semanticTree.node(forKey: "notes")?.value == "line one\nline two\n")
    #expect(await host.invokeSemanticAction(.focus, on: "notes"))
    try await host.dispatch(.ime(.preedit("nihao", 5..<5)), at: 0.6)
    try await host.commitAndRender(at: 0.7)
    try await host.dispatch(.ime(.commit("你好")), at: 0.8)
    try await host.commitAndRender(at: 0.9)
    #expect(model.text == "line one\nline two\n你好")
    #expect(try await area(host).rect.x > initial.rect.x)
  }

  @Test("Tab and Shift-Tab remain with the input method during composition")
  func compositionTraversal() async throws {
    let first = TextFieldController(text: "a")
    let second = TextFieldController(text: "b")
    let view = VStack {
      TextField("A", controller: first).id("a").accessibilityLabel("A")
      TextField("B", controller: second).id("b").accessibilityLabel("B")
    }.id("inputs").accessibilityLabel("Inputs")
    let host = await SerenaAppHost.start(root: view, width: 260, height: 120)
    try await host.commitAndRender(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "a"))
    let steps: [(TextFieldController, String, KeyModifiers)] = [
      (first, "b", []), (second, "a", .shift),
    ]
    for (source, target, mods) in steps {
      try await host.dispatch(.ime(.preedit("かな", 0..<6)), at: 0.1)
      try await host.commitAndRender(at: 0.2)
      #expect(source.edit.isComposing)
      try await host.dispatch(.key(KeyEvent(code: .tab, modifiers: mods, timestamp: 0.3)))
      #expect(source.edit.isComposing)
      #expect(host.focusedNodeID != host.semanticTree.node(forKey: target)?.id)
      try await host.dispatch(.ime(.cancel))
      try await host.dispatch(.key(KeyEvent(code: .tab, modifiers: mods)))
      #expect(host.focusedNodeID == host.semanticTree.node(forKey: target)?.id)
    }
    #expect(first.text == "a" && second.text == "b")
  }

  @Test(
    "Editor caret stays inside the closest border edge during render-only scrolling",
    arguments: [nil, 0, 3.5] as [Float?], [1, 2] as [Float])
  func clampedEditor(borderWidth: Float?, scale: Float) async throws {
    let controller = TextFieldController(text: String(repeating: "abc\n", count: 25))
    var field = TextEditor(controller: controller, minHeight: 80)
      .frame(width: 260, height: 98).id("body").accessibilityLabel("Body")
    if let borderWidth { field = field.border(.black, width: borderWidth) }
    let host = await SerenaAppHost.start(root: field, width: 320, height: 140, scale: scale)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "body"))
    try await host.commitAndRender(at: 0.1)
    let id = try #require(host.nodeID(forKey: "body"))
    let bounds = try #require(host.layoutRect(for: id))
    let inset = borderWidth ?? 0
    // A revealed caret has breathing room. Scrolling it out of view clamps the
    // input method anchor to the inner edge of the viewport instead.
    let last = try await area(host)
    #expect(last.rect.y + last.rect.height <= bounds.y + bounds.height - inset - 0.99)
    await host.pipeline.setScrollOffset(for: id, offset: .zero)
    try await host.renderFrame(at: 0.15)
    let bottom = try await area(host)
    #expect(abs(bottom.rect.y + bottom.rect.height - (bounds.y + bounds.height - inset)) < 0.01)
    controller.edit.setCaret(0)
    try await host.commitAndRender(at: 0.2)
    let first = try await area(host)
    #expect(first.rect.y >= bounds.y + inset + 0.99)
    await host.pipeline.setScrollOffset(for: id, offset: SIMD2(0, 130))
    try await host.renderFrame(at: 0.3)
    let top = try await area(host)
    #expect(abs(top.rect.y - (bounds.y + inset)) < 0.01)
    #expect(top.rect.height > 0 && top.rect.y + top.rect.height <= 140)
  }

  @Test("Secure input measures a masked grapheme without exposing its byte length")
  func secureGeometry() async throws {
    let controller = TextFieldController(text: "👩🏽‍💻abc")
    controller.edit.setCaret("👩🏽‍💻".utf8.count)
    let field = SecureField("Password", controller: controller)
      .id("secret").accessibilityLabel("Password")
    let host = await SerenaAppHost.start(root: field, width: 280, height: 80)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "secret"))
    try await host.commitAndRender(at: 0.1)
    let anchor = try #require(host.activeTextInputAnchor)
    let masked = try #require(
      host.session.textCaretRect(nodeID: anchor.textNodeID, byteOffset: "•".utf8.count)
    )
    #expect(host.session.committedText(for: anchor.textNodeID) == "••••")
    #expect(abs(anchor.localRect.x - masked.x) < 0.01)
    controller.edit = TextEdit()
    try await host.commitAndRender(at: 0.2)
    let empty = try await area(host)
    #expect(empty.rect.height > 0 && empty.cursorOffset == 0)
  }
}
