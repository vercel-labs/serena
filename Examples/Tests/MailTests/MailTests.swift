import Serena
import SerenaKit
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaMail

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("Fieldwork Mail")
@AppActor
struct MailTests {
  @Test func symbolsResolve() {
    let names =
      MailboxKind.allCases.map(\.symbolName) + [
        "panel-left", "square.and.pencil", "search", "x", "slider.horizontal.3", "paperclip",
        "star.fill", "envelope.open", "envelope", "arrow.turn.up.left", "chevron-down",
        "chevron-right",
      ]
    for name in names {
      #expect(SerenaStarterSymbolPack.shared.symbol(named: name) != nil, "Missing \(name)")
    }
  }

  @Test func inboxSelectionAndAppearance() async throws {
    let model = MailModel.preset(for: "inbox-light")
    let session = try await HeadlessSession(width: 1280, height: 800, theme: .light) {
      MailView(model: model)
    }
    try await session.settle(maxFrames: 3, fps: 5)
    let png = try await session.snapPNG()
    #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let tree = try await session.treeJSON()
    for key in ["serena-mail-root", "Serena Mail", "Orchard House, west garden", "Compose message"]
    {
      #expect(tree.contains(key))
    }
    for id in [
      "mail-sidebar-inbox", "mail-quick-reply-send", "mail-quoted-disclosure",
      "mail-toolbar-archive", "mail-toolbar-compose", "mail-search", "mail-search-filter",
    ] {
      let layout = try await session.explainLayout(key: id)
      let rect = try #require(layout?.finalRect, "Missing \(id)")
      #expect(rect.width >= 24 && rect.height >= 24, "Small target \(id)")
    }
    let before = try await session.framebuffer()
    try await click("mail-row-msg-2", in: session)
    #expect(model.activeMessage?.id == "msg-2")
    let after = try await session.framebuffer()
    #expect(PixelDiff.compare(before, after).mismatchedPixels > 1000)
    try await session.setTheme(.dark)
    let dark = try await session.framebuffer()
    #expect(PixelDiff.compare(after, dark).mismatchedPixels > 500_000)
    #expect(try await session.press(id: "mail-toolbar-archive"))
    #expect(try await session.press(id: "mail-sidebar-archive"))
    #expect(model.activeMailbox == .archive)
    #expect(model.activeMessage?.id == "msg-2")
    #expect(try await session.press(id: "mail-toolbar-trash"))
    #expect(!model.filteredMessages.contains { $0.id == "msg-2" })
  }

  @Test func searchAndReply() async throws {
    let model = MailModel.preset(for: "inbox-dark")
    let session = try await HeadlessSession(width: 960, height: 600, scale: 0.5, theme: .dark) {
      MailView(model: model)
    }
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(try await session.press(id: "mail-search-filter"))
    #expect(try await session.press(id: "mail-filter-team"))
    #expect(try await session.press(id: "mail-filter-files"))
    #expect(model.filteredMessages.map(\.id) == ["msg-1", "msg-7"])
    #expect(try await session.focus(id: "mail-search"))
    try await session.type("stair")
    #expect(model.activeMessage?.id == "msg-7")
    #expect(try await session.press(id: "mail-search-clear"))
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.type("Let's try oak.")
    #expect(model.replyText(for: "msg-7").wrappedValue == "Let's try oak.")
    try await click("mail-row-msg-1", in: session)
    #expect(model.replyText(for: "msg-1").wrappedValue.isEmpty)
    #expect(try await session.press(id: "mail-attachment-garden"))
    #expect(try await session.treeJSON().contains("mail-preview-art"))
    #expect(try await session.press(id: "mail-preview-close"))
    #expect(try await session.press(id: "mail-quoted-disclosure"))
    #expect(try await session.treeJSON().contains("mail-quoted-body"))
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.type("Thursday works.")
    #expect(try await session.press(id: "mail-quick-reply-send"))
    #expect(model.statusBanner == "Reply sent to Mira Bell")
    #expect(model.replyText(for: "msg-1").wrappedValue.isEmpty)
  }

  @Test func composeAndDismiss() async throws {
    let model = MailModel.preset(for: "composer-sheet")
    let session = try await HeadlessSession(width: 1280, height: 800, scale: 0.5, theme: .dark) {
      MailView(model: model)
    }
    try await session.settle(maxFrames: 3, fps: 5)
    let stale = try #require(model.composer.state)
    #expect(try await session.treeJSON().contains("mail-composer-sheet"))
    #expect(try await session.press(id: "mail-composer-cancel"))
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(model.composer.state == nil)
    #expect(try await session.press(id: "mail-toolbar-reply"))
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(model.draft.to == "mira.bell@example.com")
    model.sendComposerDraft(stale)
    #expect(model.composer.state != nil)
    #expect(try await session.focus(id: "mail-composer-body"))
    try await session.type("Yes")
    #expect(model.draft.body == "Yes")
    #expect(try await session.press(id: "mail-composer-send"))
    #expect(model.composer.state == nil)
    #expect(model.statusBanner == "Message sent to mira.bell@example.com")
  }

  @Test func outgoingRecipientsAndSavedDraft() async throws {
    let model = MailModel()
    let session = try await HeadlessSession(width: 960, height: 600, scale: 0.5, theme: .light) {
      MailView(model: model)
    }
    try await click("mail-sidebar-sent", in: session)
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.type("OK")
    #expect(try await session.press(id: "mail-quick-reply-send"))
    #expect(model.statusBanner == "Reply sent to Kit Park")
    #expect(try await session.press(id: "mail-toolbar-reply"))
    #expect(model.draft.to == "kit.park@example.com")
    #expect(try await session.press(id: "mail-composer-cancel"))
    try await session.settle(maxFrames: 3, fps: 5)
    try await click("mail-sidebar-drafts", in: session)
    #expect(try await session.press(id: "mail-edit-draft"))
    #expect(model.draft.to == "mira.bell@example.com")
    #expect(model.draft.subject == MailFixtures.draft.subject)
    #expect(model.draft.cc == MailFixtures.draft.cc)
    #expect(model.draft.body == MailFixtures.draft.body)
  }

  @Test func replyUndoStaysInItsThread() async throws {
    let model = MailModel()
    let session = try await HeadlessSession(width: 960, height: 600, scale: 0.5) {
      MailView(model: model)
    }
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.type("Private")
    try await session.key(.a, modifiers: .primaryEditing)
    try await session.key(.backspace)
    #expect(model.replyText(for: "msg-1").wrappedValue.isEmpty)
    let firstReply = model.replyText(for: "msg-1")
    try await click("mail-row-msg-2", in: session)
    #expect(model.activeMessage?.id == "msg-2")
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.key(.z, modifiers: .primaryEditing)
    firstReply.wrappedValue = "Pending"
    #expect(model.replyText(for: "msg-2").wrappedValue.isEmpty)
    #expect(!((try await session.treeJSON()).contains("Private")))
    model.selectedMessageID = nil
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(model.activeMessage == nil)
    #expect(try await !session.press(id: "mail-toolbar-trash"))
    #expect(model.messages.allSatisfy { $0.mailbox != .trash })
  }

  @Test func composerScenePreview() async throws {
    let catalog = AppSceneCatalog.resolve(SerenaMailApp())
    let composerWindow = try #require(catalog.windows.first { $0.id == "composer" })
    #expect(!composerWindow.autoOpenOnLaunch)
    let scene = try #require(catalog.namedScenes.first { $0.name == "composer" })
    let width = try #require(scene.width)
    let height = try #require(scene.height)
    #expect(width == 560 && height == 480 && scene.colorScheme == .light)

    let session = try await HeadlessSession(
      width: width, height: height, theme: scene.resolvedTheme()
    ) {
      scene.makeRoot()
    }
    try await session.settle(maxFrames: 3, fps: 5)
    let png = try await session.snapPNG()
    #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let tree = try await session.treeJSON()
    for expected in [
      "mail-composer-window", "New message", MailFixtures.draft.to, MailFixtures.draft.subject,
      "mail-window-send", "mail-window-body",
    ] {
      #expect(tree.contains(expected), "Missing \(expected)")
    }
    let expectedBounds: [String: LayoutRect] = [
      "mail-window-send": .init(x: 452.5, y: 24, width: 83.5, height: 37.2),
      "mail-window-to": .init(x: 90, y: 80.2, width: 446, height: 40),
      "mail-window-subject": .init(x: 90, y: 162.2, width: 446, height: 40),
      "mail-window-body": .init(x: 24, y: 203.2, width: 512, height: 252.8),
    ]
    for (id, expected) in expectedBounds {
      let rect = try #require(session.host.semanticTree.node(forKey: id)?.bounds, "Missing \(id)")
      #expect(abs(rect.x - expected.x) <= 0.1 && abs(rect.y - expected.y) <= 0.1, "\(id)")
      #expect(abs(rect.width - expected.width) <= 0.1, "\(id)")
      #expect(abs(rect.height - expected.height) <= 0.1, "\(id)")
    }

    let before = try await session.framebuffer()
    #expect(try await session.press(id: "mail-window-send"))
    try await session.settle(maxFrames: 3, fps: 5)
    let afterSend = try await session.framebuffer()
    #expect(PixelDiff.compare(before, afterSend).mismatchedPixels > 0)
    #expect(try await session.treeJSON().contains("Sent"))

    #expect(try await session.focus(id: "mail-window-subject"))
    try await session.type("!")
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(try await session.treeJSON().contains("\(MailFixtures.draft.subject)!"))
  }

  @Test("Send validates the recipient, tracks the header button and rearms after a draft edit")
  func composerWindowSend() async throws {
    let session = try await HeadlessSession(width: 560, height: 480, reducedMotion: true) {
      MailComposerWindowView(draft: MailFixtures.draft)
    }
    let host = session.host
    let key = "mail-window-send"
    let send = try #require(host.semanticTree.node(forKey: key))
    #expect(send.role == .button && send.label == "Send")
    #expect(send.isFocusable && send.supportedActions.contains(.press))
    let point = SIMD2(send.bounds.x + 7, send.bounds.y + send.bounds.height / 2)
    let header = SIMD2<Float>(280, point.y)
    func sample() async throws -> RGBA8Pixel {
      try await session.framebuffer().pixel(x: Int(point.x), y: Int(point.y))
    }
    let idle = try await sample()
    try await session.key(.tab)
    #expect(host.focusedNodeID == send.id)
    try await session.key(.tab)
    #expect(host.focusedNodeID == host.semanticTree.node(forKey: "mail-window-to")?.id)
    try await session.key(.a, modifiers: .primaryEditing)
    try await session.key(.backspace)
    let disabled = try #require(host.semanticTree.node(forKey: key))
    #expect(disabled.states.contains(.disabled) && !disabled.isFocusable)
    #expect(!disabled.supportedActions.contains(.press))
    #expect(disabled.bounds == send.bounds)
    let muted = try await sample()
    #expect(muted != idle)
    #expect(try await !session.press(id: key))
    try await session.click(at: point)
    #expect(host.semanticTree.node(forKey: key)?.label == "Send")
    #expect(try await sample() == muted)

    try #require(try await session.focus(id: "mail-window-to"))
    try await session.type(MailFixtures.draft.to)
    #expect(host.semanticTree.node(forKey: key)?.isFocusable == true)
    func pointer(_ phase: PointerPhase, _ position: SIMD2<Float>) async throws {
      try await host.dispatch(.pointer(.init(position: position, button: .primary, phase: phase)))
      _ = try await host.commitAndRender()
    }
    try await pointer(.down, header)
    try await pointer(.moved, point)
    try await pointer(.up, point)
    #expect(host.semanticTree.node(forKey: key)?.label == "Send")
    let hover = try await sample()
    #expect(hover != idle && hover != muted)
    try await pointer(.down, point)
    let pressed = try await sample()
    #expect(pressed != hover && pressed != idle)
    try await pointer(.moved, header)
    #expect(try await sample() == idle)
    try await pointer(.moved, point)
    #expect(try await sample() == pressed)
    try await pointer(.up, point)
    let sent = try #require(host.semanticTree.node(forKey: key))
    #expect(sent.label == "Sent" && sent.states.contains(.disabled))
    #expect(try await !session.press(id: key))
    try #require(try await session.focus(id: "mail-window-subject"))
    try await session.type("!")
    let edited = try #require(host.semanticTree.node(forKey: key))
    #expect(edited.label == "Send" && edited.isFocusable)
    #expect(try await session.press(id: key))
    #expect(host.semanticTree.node(forKey: key)?.label == "Sent")
  }

  struct Tree: Decodable {
    static func decode(_ json: String) throws -> Tree {
      try JSONDecoder().decode(Tree.self, from: Data(json.utf8))
    }
    let tree: Node
    struct Node: Decodable {
      let key: String?
      let bounds: Bounds?
      let children: [Node]?
      func frame(_ id: String) -> Bounds? {
        if key == id { return bounds }
        return children?.lazy.compactMap { $0.frame(id) }.first
      }
    }
    struct Bounds: Decodable {
      let x, y, width, height: Float
    }
  }

  private func click(_ id: String, in session: HeadlessSession<MailView>) async throws {
    let json = try await session.treeJSON()
    let tree = try Tree.decode(json)
    let rect = try #require(tree.tree.frame(id), "Missing \(id)")
    #expect(rect.width >= 24 && rect.height >= 24)
    #expect(rect.x >= 0 && rect.x + rect.width <= session.viewport.x)
    #expect(rect.y >= 0 && rect.y + rect.height <= session.viewport.y)
    try await session.click(at: [rect.x + rect.width / 2, rect.y + rect.height / 2])
  }
}

extension MailTests {
  /// A solid label lets the test measure the inherited foreground without glyph antialiasing.
  private struct Ink: View {
    @Environment(\.foregroundStyle) private var foreground

    var body: some View {
      Rectangle()
        .fill(foreground ?? AnyShapeStyle(Color.clear))
        .frame(width: 10, height: 10)
        .frame(width: 30, height: 30, alignment: .center)
    }
  }

  @Test("Scoped tint and increased contrast preserve action size and leave danger independent")
  func actionContrast() async throws {
    let tint = Color(red: 0.2, green: 0.2, blue: 0.2)
    let session = try await HeadlessSession(width: 218, height: 60, scale: 2) {
      HStack(spacing: 8) {
        Button(action: {}) { Ink() }.id("default")
        Button(action: {}) { Ink() }.environment(\.increaseContrast, true).id("high")
        Button(role: .destructive, action: {}) { Ink() }.id("danger")
        Button(action: {}) { Ink() }.disabled().id("disabled")
      }
      .buttonStyle(ActionButtonStyle(cornerRadius: 0))
      .tint(tint)
    }
    let frame = try await session.framebuffer()
    for id in ["default", "high", "danger", "disabled"] {
      let bounds = try #require(session.host.semanticTree.node(forKey: id)?.bounds)
      try #require(bounds.size == [30, 30])
      func color(_ offset: Float) -> Color {
        let x = Int((bounds.x + offset) * session.scale)
        let y = Int((bounds.y + 15) * session.scale)
        let pixel = frame.linearPixel(x: x, y: y)
        return Color(red: pixel.x, green: pixel.y, blue: pixel.z, alpha: pixel.w)
      }
      let background = color(4)
      let ink = color(15)
      #expect(ink.contrastRatio(against: background) >= (id == "high" ? 6.9 : 4.4), "\(id)")
      switch id {
      case "default": #expect(abs(background.relativeLuminance - 0.2) < 0.01)
      case "danger": #expect(background.red > background.green)
      case "disabled": #expect(background.relativeLuminance > 0.75)
      default: break
      }
    }
  }
}
