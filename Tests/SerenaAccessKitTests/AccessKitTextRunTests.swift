import SerenaA11y
import SerenaLayout
import Testing

@testable import SerenaAccessKit

@Suite("AccessKit text providers")
struct AccessKitTextRunTests {
  @Test("Selection endpoints use graphemes, including CRLF, ZWJ emoji and combining marks")
  func graphemeOffsets() throws {
    let family = "👩‍👩‍👦"
    let source = "e\u{301}" + family + "\r\n\n"
    let editor = SemanticNode(
      id: 1, role: .multilineTextField, value: source, textSelection: 3..<source.utf8.count)
    let doc = try #require(AccessKitTextDocument.project([1: editor])[1])
    let runs = doc.layout.runs
    #expect(runs.map(\.value) == ["e\u{301}" + family + "\r\n", "\n", ""])
    #expect(runs.map(\.lengths) == [[3, UInt8(family.utf8.count), 2], [1], []])
    try #require(doc.ids.count == 3)
    let selection = try #require(doc.selection(start: 3, end: .max))
    #expect(selection.anchor == .init(id: doc.ids[0], character: 1))
    #expect(selection.focus == .init(id: doc.ids[2], character: 0))
    let split = try #require(doc.selection(start: 1, end: 4))
    #expect(split.anchor.character == 0)
    #expect(split.focus.character == 1)
    #expect(doc.selection(start: -1, end: 0) == nil)
    #expect(doc.selection(start: 8, end: 7) == nil)
  }

  @Test("A byte-sized word-start table splits on character boundaries and keeps continuations")
  func longWordAndLine() throws {
    let source = String(repeating: "é", count: 257) + " hi"
    let editor = SemanticNode(id: 1, role: .textField, value: source, textSelection: 512..<512)
    let doc = try #require(AccessKitTextDocument.project([1: editor])[1])
    try #require(doc.ids.count == 2)
    #expect(doc.layout.runs.map(\.wordStarts) == [[0], [2]])
    #expect(doc.layout.runs.map(\.continuesLine) == [false, true])
    #expect(doc.layout.runs[0].lengths == Array(repeating: 2, count: 256))
    let caret = try #require(doc.selection(start: 512, end: 512))
    #expect(caret.anchor == .init(id: doc.ids[1], character: 0))
    #expect(caret.focus == caret.anchor)
    let next = SemanticTextLayout(source: "  abc...   _x", fallbackBounds: .zero)
    #expect(next?.runs.first?.wordStarts == [0, 2, 5, 11])
  }

  @Test("Directional coordinates are local to each run and reflow reaches a delta")
  func visualRuns() throws {
    let source = "abאב"
    func shape(_ y: Float) -> SemanticTextLayout? {
      SemanticTextLayout(source: source, fallbackBounds: .zero, upstream: true) { bytes, _ in
        let offset = bytes.lowerBound
        let rtl = offset >= 2
        let x: Float = rtl ? (offset == 2 ? 32 : 22) : Float(offset * 8)
        return (LayoutRect(x: x, y: rtl ? y : 10, width: rtl ? 10 : 8, height: 12), rtl)
      }
    }
    var editor = SemanticNode(
      id: 1, role: .textField, value: source, textSelection: 2..<2, textLayout: shape(10))
    var adapter = AccessKitAdapter()
    let submission = adapter.submit(SemanticTree(rootID: 1, nodeList: [editor]))
    let initial = try #require(submission?.textDocuments[1])
    try #require(initial.ids.count == 2)
    #expect(initial.layout.runs[1].continuesLine)
    #expect(initial.layout.runs[1].rightToLeft)
    #expect(initial.layout.runs[1].positions == [0, 10])
    #expect(initial.layout.runs[1].bounds == LayoutRect(x: 22, y: 10, width: 20, height: 12))
    let selection = try #require(initial.selection(start: 2, end: 2))
    #expect(selection.focus == .init(id: initial.ids[0], character: 2))
    editor.textLayout = shape(22)
    let delta = adapter.submit(SemanticTree(rootID: 1, nodeList: [editor]))
    let next = try #require(delta?.textDocuments[1])
    #expect(next.ids == initial.ids)
    #expect(!next.layout.runs[1].continuesLine)
    #expect(next.layout.runs[1].bounds.y == 22)
    #expect(adapter.submit(SemanticTree(rootID: 1, nodeList: [editor])) == nil)
  }

  @Test("A reordered combining mark invalidates measured text with unchanged run IDs")
  func changedLayoutSpelling() throws {
    let value = "e\u{301}\u{327}"
    let reordered = "e\u{327}\u{301}"
    #expect(value == reordered)
    #expect(value.utf8.count == reordered.utf8.count)
    let measured = LayoutRect(x: 4, y: 6, width: 10, height: 12)
    let fallback = LayoutRect(x: 0, y: 0, width: 120, height: 32)
    func layout(_ source: String) -> SemanticTextLayout? {
      SemanticTextLayout(source: source, fallbackBounds: fallback) { _, _ in (measured, false) }
    }
    let editor = SemanticNode(
      id: 1, role: .textField, value: value, bounds: fallback, textSelection: 0..<0,
      textLayout: layout(value))
    var tree = SemanticTree(rootID: 1, nodeList: [editor])
    var adapter = AccessKitAdapter()
    let initial = adapter.submit(tree)
    let first = try #require(initial?.textDocuments[1])
    #expect(first.layout.runs.first?.bounds == measured)

    tree.nodes[1]?.textLayout = layout(reordered)
    let changed = adapter.submit(tree)
    let next = try #require(changed?.textDocuments[1])
    #expect(next.ids == first.ids)
    #expect(next.layout.runs.first?.bounds == fallback)
    #expect(adapter.submit(tree) == nil)

    tree.nodes[1]?.textLayout = layout(value)
    let restored = adapter.submit(tree)
    #expect(restored?.textDocuments[1] == first)
  }

  @Test("An inserted semantic sibling displaces colliding runs even on unchanged editors")
  func runIdentity() throws {
    var adapter = AccessKitAdapter()
    var tree = SemanticTree(
      rootID: 0,
      nodeList: [
        SemanticNode(id: 0, role: .window, children: [1, 2]),
        SemanticNode(id: 1, role: .multilineTextField, value: "a\nb", textSelection: 0..<2),
        SemanticNode(id: 2, role: .textField, value: "", textSelection: 0..<0),
      ])
    let initial = adapter.submit(tree)
    let first = try #require(initial?.textDocuments[1])
    let second = try #require(initial?.textDocuments[2])
    #expect(Set(first.ids + second.ids).count == 3)
    #expect(second.layout.runs.first?.value == "")
    let logical = SemanticTreeProjection(tree)
    let colliding = try #require(first.ids.first)
    tree.nodes[0]?.children.append(colliding)
    tree.nodes[colliding] = SemanticNode(id: colliding, role: .button)
    let semantic = SemanticTreeDiff.diff(from: logical, to: .init(tree))
    #expect(semantic.updated.map(\.id) == [0])
    #expect(semantic.added.map(\.id) == [colliding])
    let delta = adapter.submit(tree)
    let displaced = try #require(delta?.textDocuments[1])
    #expect(!displaced.ids.contains(colliding))
    #expect(delta?.textDocuments[2] == nil)
    #expect(Set(displaced.ids + second.ids).isDisjoint(with: tree.nodes.keys))
    #expect(displaced == AccessKitTextDocument.project(tree.nodes)[1])

    tree.nodes[1]?.value = ""
    let shrunk = adapter.submit(tree)
    #expect(shrunk?.textDocuments[1]?.ids.count == 1)
    tree.nodes[1]?.textSelection = nil
    tree.nodes[1]?.value = "••••"
    let secured = adapter.submit(tree)
    #expect(secured?.nodes.map(\.id) == [1])
    #expect(secured?.textDocuments.isEmpty == true)
    #expect(secured?.nodes.first?.selectionStart == -1)
  }

  @Test("Malformed measurements and unencodable graphemes never corrupt native byte tables")
  func invalidLayout() throws {
    let shape = SemanticTextLayout(
      source: "ok", fallbackBounds: LayoutRect(x: .nan)
    ) { _, _ in (LayoutRect(x: .infinity), false) }
    #expect(shape?.runs.first?.bounds == .zero)
    #expect(shape?.runs.first?.widths.isEmpty == true)
    let oversized = "a" + String(repeating: "\u{301}", count: 128)
    let field = SemanticNode(id: 1, role: .textField, value: oversized, textSelection: 0..<0)
    var adapter = AccessKitAdapter()
    let submission = adapter.submit(SemanticTree(rootID: 1, nodeList: [field]))
    let update = try #require(submission)
    #expect(update.textDocuments.isEmpty)
    let record = try #require(update.nodes.first)
    #expect(update.string(for: record.value) == oversized)
  }

  #if os(macOS) || os(Linux)
    @Test("The dynamic bridge requires word starts and delivers bounded selection endpoints")
    func dynamicDelivery() throws {
      let partial = try MockDylibHarness.buildMockDylib(
        tag: "nostarts", config: MockDylibConfig(includeWordStarts: false))
      defer {
        MockDylibHarness.cleanup(paths: [partial.dylibPath, partial.logPath, partial.sourcePath])
      }
      let rejected = AccessKitLiveDriver(candidatePaths: [partial.dylibPath])
      #expect(!rejected.symbols.hasTextRunSymbols)
      #expect(!rejected.isNativeDeliveryCapable)
      let mock = try MockDylibHarness.buildMockDylib(
        tag: "runs", config: MockDylibConfig(emitSampleActionsOnUpdate: false))
      defer { MockDylibHarness.cleanup(paths: [mock.dylibPath, mock.logPath, mock.sourcePath]) }
      let driver = AccessKitLiveDriver(candidatePaths: [mock.dylibPath])
      defer { driver.close() }
      var adapter = AccessKitAdapter(liveDriver: driver)
      let field = SemanticNode(
        id: 2, role: .textField, value: "a😀\0b",
        bounds: LayoutRect(x: 12, y: 14, width: 30, height: 20), textSelection: 1..<5)
      let tree = SemanticTree(rootID: 2, nodeList: [field])
      let submission = adapter.submit(tree, attachingWindow: 0x1000)
      let run = try #require(submission?.textDocuments[2]?.ids.first?.rawValue)
      let log = MockDylibHarness.readTextFile(path: mock.logPath)
      #expect(log.contains("TEXT \(run)@1 \(run)@2"))
      #expect(log.contains("NODE id=\(run) role=1 x0=12.0 y0=14.0 x1=42.0 y1=34.0"))
      #expect(log.contains("value=a😀 b"))
    }
  #endif
}
