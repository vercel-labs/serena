import CAccessKit
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@testable import SerenaAccessKit
@testable import SerenaDesktop

@Suite("AccessKit editor text")
struct AccessKitTextRunSpikeTests {
  @Test("The native projection follows the committed caret geometry across decorated blocks")
  @AppActor
  func editorLayout() async throws {
    let controller = TextFieldController(
      edit: TextEdit(
        text: "A😀\nnext", blocks: [.init(quoteDepth: 2), .init(codeBlockLanguage: "swift")]))
    controller.edit.setSelection(TextSelection(anchor: 8, head: 1))
    let session = try await HeadlessSession(width: 480, height: 180) {
      TextEditor(controller: controller).id("editor")
    }
    let tree = session.host.semanticTree
    let editor = try #require(tree.node(forKey: "editor"))
    var adapter = AccessKitAdapter()
    let submitted = adapter.submit(tree)
    let doc = try #require(submitted?.textDocuments[editor.id])
    try #require(doc.layout.runs.count == 2)
    let first = doc.layout.runs[0]
    let second = doc.layout.runs[1]
    #expect(first.lengths == [1, 4, 1])
    #expect(second.lengths == [1, 1, 1, 1])
    #expect(first.bounds.y < second.bounds.y)
    #expect(first.widths.count == 3)
    #expect(second.widths.allSatisfy { $0 > 0 })
    let origin = try #require(controller.caretRect(at: 0))
    let end = try #require(controller.caretRect(at: 5))
    #expect(abs(first.bounds.x - editor.bounds.x - origin.x) < 0.01)
    #expect(abs(first.bounds.y - editor.bounds.y - origin.y) < 0.01)
    let terminal = try #require(first.positions.last)
    #expect(abs(terminal - (end.x - origin.x)) < 0.01)
    let selection = try #require(doc.selection(start: 1, end: 8))
    #expect(selection.anchor == .init(id: doc.ids[1], character: 2))
    #expect(selection.focus == .init(id: doc.ids[0], character: 1))
  }

  @Test("A fifty-line editor publishes the revealed run and follows render-only scrolls")
  @AppActor
  func presentedEditor() async throws {
    let controller = TextFieldController(text: String(repeating: "row\n", count: 49) + "last")
    let session = try await HeadlessSession(width: 300, height: 100) {
      TextEditor(controller: controller, minHeight: 70).frame(width: 260, height: 78).id("input")
    }
    try #require(try await session.focus(id: "input"))
    let host = session.host
    let store = DesktopShellControlStore(
      initialWindowState: WindowState(), wakeHandle: DesktopChannelWakeHandle(onWake: {}))
    let id = try #require(host.nodeID(forKey: "input"))
    let commitID = host.session.commitCount
    let offset = try #require(await host.pipeline.scrollOffset(for: id))
    #expect(offset.y > 500)
    let tree = host.semanticTree
    store.publishAppControls(
      textInput: host.activeTextInputSession, cursorStyle: .default,
      closeRequested: false, semanticTree: tree, semanticCommitID: commitID)
    #expect(store.takeShellUpdate().tree == nil)
    var adapter = AccessKitAdapter()
    await store.publishPresentedTextInput(in: host.pipeline, status: .presented)
    let shown = try presentedCaret(store, adapter: &adapter)
    #expect(shown.y >= 0 && shown.y + shown.height < 100)
    await host.pipeline.setScrollOffset(for: id, offset: SIMD2(0, Float(offset.y) - 3))
    try await host.renderFrame(at: 1)
    for status in [SurfaceFrameStatus.skippedOccluded, .needsReconfigure] {
      await store.publishPresentedTextInput(in: host.pipeline, status: status)
      #expect(store.takeShellUpdate().tree == nil)
    }
    await store.publishPresentedTextInput(in: host.pipeline, status: .suboptimalPresented)
    let scrolled = try presentedCaret(store, adapter: &adapter, clippedAtBottom: true)
    #expect(abs(scrolled.y - shown.y - 3) < 0.01)
    #expect(host.session.commitCount == commitID)
    await store.publishPresentedTextInput(in: host.pipeline, status: .presented)
    #expect(store.takeShellUpdate().tree == nil)

    // A frame arriving before the new app snapshot cannot update a previous document.
    controller.setText("new")
    _ = try await host.commitAndRender(at: 2)
    await store.publishPresentedTextInput(in: host.pipeline, status: .presented)
    #expect(store.takeShellUpdate().tree == nil)
    store.publishAppControls(
      textInput: host.activeTextInputSession, cursorStyle: .default,
      closeRequested: false, semanticTree: host.semanticTree,
      semanticCommitID: host.session.commitCount)
    await store.publishPresentedTextInput(in: host.pipeline, status: .presented)
    let replaced = try presentedCaret(store, adapter: &adapter)
    #expect(replaced.y < shown.y)
  }

  @Test("Single-line pan and ancestor scroll move the native run with the visible caret")
  @AppActor
  func presentedField() async throws {
    let controller = TextFieldController(text: String(repeating: "W", count: 96))
    let session = try await HeadlessSession(width: 280, height: 180) {
      ScrollView {
        VStack {
          Box().frame(height: 30)
          TextField("Search", controller: controller).frame(width: 170, height: 40).id("input")
          Box().frame(height: 360)
        }
      }.frame(width: 260, height: 140).id("scroll")
    }
    try #require(try await session.focus(id: "input"))
    let host = session.host
    let store = DesktopShellControlStore(
      initialWindowState: WindowState(), wakeHandle: DesktopChannelWakeHandle(onWake: {}))
    let commitID = host.session.commitCount
    store.publishAppControls(
      textInput: host.activeTextInputSession, cursorStyle: .default, closeRequested: false,
      semanticTree: host.semanticTree, semanticCommitID: commitID)
    await store.publishPresentedTextInput(in: host.pipeline, status: .presented)
    var adapter = AccessKitAdapter()
    let shown = try presentedCaret(store, adapter: &adapter)
    #expect(shown.x < 0)
    let scroll = try #require(host.nodeID(forKey: "scroll"))
    await host.pipeline.setScrollOffset(for: scroll, offset: SIMD2(0, 18))
    try await host.renderFrame(at: 1)
    await store.publishPresentedTextInput(in: host.pipeline, status: .presented)
    let scrolled = try presentedCaret(store, adapter: &adapter)
    #expect(abs(shown.y - scrolled.y - 18) < 0.01)
    #expect(host.session.commitCount == commitID)
  }

  private func presentedCaret(
    _ store: DesktopShellControlStore, adapter: inout AccessKitAdapter,
    clippedAtBottom: Bool = false
  ) throws -> LayoutRect {
    let (snapshot, pending) = store.takeShellUpdate()
    let area = try #require(snapshot.textInputArea)
    let tree = try #require(pending)
    let editor = try #require(tree.node(forKey: "input"))
    let submission = adapter.submit(tree)
    let update = try #require(submission)
    let document = try #require(update.textDocuments[editor.id])
    let run = try #require(document.layout.runs.last)
    let bounds = run.bounds
    if clippedAtBottom {
      // AccessKit follows the text run. The IME candidate stays inside the editor.
      let bottom = editor.bounds.y + editor.bounds.height
      #expect(bounds.y + bounds.height > bottom)
      #expect(abs(area.rect.y + area.rect.height - bottom) < 0.01)
    } else {
      #expect(abs(bounds.y - area.rect.y) < 0.01)
    }
    #expect(abs(bounds.x + bounds.width - area.rect.x) < 0.01)
    if let procs = AccessKitLibraryLoader.loadBundledStatic()?.nativeProcs {
      let delivered = NativeReadback.capture(update, procs: procs)
      let focus = try #require(delivered[editor.id.rawValue]?.focus)
      #expect(focus.id == document.ids.last?.rawValue)
      #expect(focus.index == run.lengths.count)
      #expect(delivered[focus.id]?.bounds == bounds)
    }
    return bounds
  }

  @Test(
    "Read properties back from real AccessKit nodes before ownership transfers to the tree",
    .enabled(if: AccessKitLibraryLoader.isBundledStaticCompiledIn))
  func nativeReadback() throws {
    let procs = try #require(AccessKitLibraryLoader.loadBundledStatic()?.nativeProcs)
    let value = "A😀 B"
    let bounds = LayoutRect(x: 12, y: 20, width: 36, height: 20)
    let widths: [Float] = [8, 16, 4, 8]
    let x: [Float] = [0, 8, 24, 28]
    var index = 0
    let layout = SemanticTextLayout(source: value, fallbackBounds: bounds) { _, _ in
      defer { index += 1 }
      return (LayoutRect(x: 12 + x[index], y: 20, width: widths[index], height: 20), false)
    }
    let editor = SemanticNode(
      id: 42, role: .textField, value: value, bounds: bounds, textSelection: 1..<5,
      textLayout: layout)
    var adapter = AccessKitAdapter()
    let submitted = adapter.submit(SemanticTree(rootID: 42, nodeList: [editor]))
    let update = try #require(submitted)
    let run = try #require(update.textDocuments[42]?.ids.first?.rawValue)
    let delivered = NativeReadback.capture(update, procs: procs)
    let field = try #require(delivered[42])
    let child = try #require(delivered[run])
    #expect(field.role == 17)
    #expect(field.children == [run])
    #expect(field.anchor == .init(id: run, index: 1))
    #expect(field.focus == .init(id: run, index: 2))
    #expect(child.role == 1)
    #expect(child.value == value)
    #expect(child.bounds == bounds)
    #expect(child.lengths == [1, 4, 1, 1])
    #expect(child.starts == [0, 1, 3])
    #expect(child.positions == x)
    #expect(child.widths == widths)
    let tree = unsafe AccessKitNativeDelivery.buildNativeTreeUpdate(from: update, procs: procs)
    if let tree = unsafe tree {
      unsafe procs.treeUpdateFree(tree)
    } else {
      Issue.record("Failed to transfer text runs into a native update")
    }
  }
}

/// Getters borrow vectors until the node is pushed or freed. String getters transfer ownership.
@safe
private struct NativeReadback {
  struct Position: Equatable {
    let id: UInt64
    let index: Int
  }

  var role: UInt8 = 0
  var children: [UInt64] = []
  var value: String?
  var lengths: [UInt8] = []
  var starts: [UInt8] = []
  var positions: [Float] = []
  var widths: [Float] = []
  var bounds: LayoutRect?
  var anchor: Position?
  var focus: Position?

  private typealias Node = UnsafeMutableRawPointer

  static func capture(
    _ update: AccessKitEncodedUpdate, procs: AccessKitNativeProcs
  ) -> [UInt64: Self] {
    var result: [UInt64: Self] = [:]
    let free: @convention(c) (Node) -> Void = unsafe symbol("node_free")
    unsafe AccessKitNativeDelivery.buildNodes(from: update, procs: procs) { id, node in
      result[id] = unsafe read(node)
      unsafe free(node)
    }
    return result
  }

  @unsafe
  private static func symbol<F: BitwiseCopyable>(_ name: String) -> F {
    guard let ptr = unsafe AccessKitLibraryBox.bundled.resolveRawSymbol("accesskit_" + name)
    else { preconditionFailure("Missing AccessKit getter " + name) }
    return unsafe unsafeBitCast(ptr, to: F.self)
  }

  @unsafe
  private static func read(_ node: Node) -> Self {
    typealias Lengths = @convention(c) (Node) -> serena_accesskit_lengths
    typealias Coords = @convention(c) (Node) -> serena_accesskit_opt_coords
    let role: @convention(c) (Node) -> UInt8 = unsafe symbol("node_role")
    typealias Children = @convention(c) (Node) -> serena_accesskit_node_ids
    let children: Children = unsafe symbol("node_children")
    let value: @convention(c) (Node) -> UnsafeMutablePointer<CChar>? = unsafe symbol("node_value")
    let release: @convention(c) (UnsafeMutablePointer<CChar>) -> Void = unsafe symbol("string_free")
    let bounds: @convention(c) (Node) -> serena_accesskit_opt_rect = unsafe symbol("node_bounds")
    let selection: @convention(c) (Node) -> serena_accesskit_opt_text_selection =
      unsafe symbol("node_text_selection")
    let lengths: Lengths = unsafe symbol("node_character_lengths")
    let starts: Lengths = unsafe symbol("node_word_starts")
    let positions: Coords = unsafe symbol("node_character_positions")
    let widths: Coords = unsafe symbol("node_character_widths")

    var result = Self()
    result.role = unsafe role(node)
    let ids = unsafe children(node)
    result.children = unsafe Array(UnsafeBufferPointer(start: ids.values, count: ids.length))
    if let raw = unsafe value(node) {
      result.value = unsafe String(cString: raw)
      unsafe release(raw)
    }
    let rect = unsafe bounds(node)
    if rect.has_value {
      let r = rect.value
      result.bounds = LayoutRect(
        x: Float(r.x0), y: Float(r.y0), width: Float(r.x1 - r.x0), height: Float(r.y1 - r.y0))
    }
    let selected = unsafe selection(node)
    if selected.has_value {
      let a = selected.value.anchor
      let b = selected.value.focus
      result.anchor = Position(id: a.node, index: a.character_index)
      result.focus = Position(id: b.node, index: b.character_index)
    }
    let bytes = unsafe lengths(node)
    let words = unsafe starts(node)
    result.lengths = unsafe Array(UnsafeBufferPointer(start: bytes.values, count: bytes.length))
    result.starts = unsafe Array(UnsafeBufferPointer(start: words.values, count: words.length))
    let x = unsafe positions(node)
    let w = unsafe widths(node)
    if unsafe x.has_value {
      result.positions = unsafe Array(UnsafeBufferPointer(start: x.values, count: x.length))
    }
    if unsafe w.has_value {
      result.widths = unsafe Array(UnsafeBufferPointer(start: w.values, count: w.length))
    }
    return result
  }
}
