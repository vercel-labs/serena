import Serena
import SerenaKit
import SerenaTesting
import Testing

@testable import SerenaShowcase

@Suite @AppActor
struct KitCommandsTests {
  private let prefix = "test-commands"
  private let chord: KeyModifiers = [.control, .shift]

  private func panel(_ model: KitControlsModel, styled: Bool) async throws
    -> HeadlessSession<KitCommandsPanel>
  {
    try await HeadlessSession(
      width: 280, height: 425, theme: styled ? .dark : .light,
      reducedMotion: true, preferNativeWebGPU: true
    ) {
      KitCommandsPanel(model: model, styled: styled, prefix: "test")
    }
  }

  @Test(
    "Only the armed recorder accepts a chord and Escape preserves it", arguments: [false, true])
  func recorder(styled: Bool) async throws {
    let model = KitControlsModel()
    let session = try await panel(model, styled: styled)
    let host = session.host
    let recordID = "\(prefix)-record"
    let record = try #require(host.semanticTree.node(forKey: recordID))
    try await session.click(at: record.bounds.origin + record.bounds.size / 2)
    try #require(host.semanticTree.node(forKey: "\(prefix)-recorder") != nil)
    try await session.key(.p)
    try await session.key(.p, modifiers: .shift)
    try await host.dispatch(.key(.init(code: .p, modifiers: chord, isRepeat: true)))
    try await session.advance(by: .zero)
    #expect(model.shortcut == .standard)
    try #require(host.semanticTree.node(forKey: "\(prefix)-recorder") != nil)
    try await session.key(.p, modifiers: chord.union(.capsLock))
    let recorded = try #require(KitCommandShortcut(.init(code: .p, modifiers: chord)))
    #expect(model.shortcut == recorded)
    #expect(host.semanticTree.node(forKey: "\(prefix)-shortcut")?.label == recorded.label)
    #expect(host.focusedNodeID == record.id)
    try await session.key(.enter)
    try #require(host.semanticTree.node(forKey: "\(prefix)-recorder") != nil)
    try await session.key(.escape)
    #expect(host.focusedNodeID == record.id)
    try await session.key(.q, modifiers: chord)
    #expect(model.shortcut == recorded)
    #expect(host.semanticTree.node(forKey: "\(prefix)-palette") == nil)
    try await session.key(.p, modifiers: chord)
    try #require(host.semanticTree.node(forKey: "\(prefix)-palette") != nil)
    try await session.key(.escape)
    #expect(host.focusedNodeID == record.id)
    #expect(model.commandCount == 0)
  }

  @Test("Search, wrap, activate and dismiss in a compact sheet", arguments: [false, true])
  func commands(styled: Bool) async throws {
    let model = KitControlsModel()
    let session = try await panel(model, styled: styled)
    let host = session.host
    let opener = try #require(host.semanticTree.node(forKey: "\(prefix)-open"))
    try await session.click(at: opener.bounds.origin + opener.bounds.size / 2)
    let field = try #require(host.semanticTree.node(forKey: "\(prefix)-search"))
    #expect(field.role == .textField)
    #expect(host.focusedNodeID == field.id)
    try await session.key(.arrowUp)
    #expect(host.semanticTree.node(forKey: "\(prefix)-mute")?.states.contains(.selected) == true)
    try await session.type("VoL")
    #expect(host.semanticTree.node(forKey: "\(prefix)-mute") == nil)
    #expect(host.semanticTree.node(forKey: "\(prefix)-raise")?.states.contains(.selected) == true)
    try await session.key(.arrowDown)
    #expect(host.semanticTree.node(forKey: "\(prefix)-lower")?.states.contains(.selected) == true)
    #expect(model.commandCount == 0 && model.volume == 50)
    try await session.key(.enter)
    #expect(model.commandCount == 1 && model.volume == 40)
    #expect(host.focusedNodeID == opener.id)
    try #require(host.semanticTree.node(forKey: "\(prefix)-palette") == nil)
    let toast = try #require(host.semanticTree.node(forKey: "\(prefix)-toast"))
    let dismiss = try #require(host.semanticTree.node(forKey: "\(prefix)-dismiss"))
    #expect(dismiss.role == .button && dismiss.label == "Dismiss volume update")
    #expect(dismiss.bounds.x + dismiss.bounds.width <= toast.bounds.x + toast.bounds.width)
    #expect(toast.bounds.x + toast.bounds.width <= session.viewport.x)
    try await session.click(at: dismiss.bounds.origin + dismiss.bounds.size / 2)
    #expect(host.semanticTree.node(forKey: "\(prefix)-toast") == nil)
    #expect(model.commandCount == 1)
  }

  @Test("Empty search, repeat and cancellation cannot fire commands", arguments: [false, true])
  func empty(styled: Bool) async throws {
    let model = KitControlsModel()
    let session = try await panel(model, styled: styled)
    let host = session.host
    try #require(try await session.press(id: "\(prefix)-record"))
    try await session.key(.p, modifiers: chord)
    #expect(model.shortcut == KitCommandShortcut(.init(code: .p, modifiers: chord)))
    try #require(try await session.press(id: "\(prefix)-open"))
    let search = try #require(host.semanticTree.node(forKey: "\(prefix)-search"))
    #expect(host.focusedNodeID == search.id)
    try await host.dispatch(.key(.init(code: .enter, isRepeat: true)))
    try await session.type("xyz")
    #expect(host.semanticTree.node(forKey: "\(prefix)-search")?.value == "xyz")
    #expect(host.semanticTree.node(forKey: "\(prefix)-empty") != nil)
    #expect(model.commandCount == 0)
    try await session.key(.arrowDown)
    try await session.key(.enter)
    try #require(host.semanticTree.node(forKey: "\(prefix)-empty") != nil)
    try #require(try await session.press(id: "\(prefix)-cancel"))
    #expect(model.commandCount == 0)
    try #require(try await session.press(id: "\(prefix)-open"))
    let mute = try #require(host.semanticTree.node(forKey: "\(prefix)-mute"))
    #expect(mute.bounds.x >= 0 && mute.bounds.x + mute.bounds.width <= session.viewport.x)
    try await session.click(at: mute.bounds.origin + mute.bounds.size / 2)
    #expect(model.commandCount == 1 && model.volume == 0)
    try #require(try await session.press(id: "\(prefix)-dismiss"))
  }

  @Test("Matching shortcuts in both columns act only inside the focused section")
  func focusIsolation() async throws {
    let model = KitSceneModel()
    model.finish = .both
    let session = try await HeadlessSession(width: 800, height: 420, reducedMotion: true) {
      KitScene(model: model)
    }
    #if os(macOS)
      let primary = KeyModifiers.meta
    #else
      let primary = KeyModifiers.control
    #endif
    try #require(try await session.focus(id: "kit-native-action"))
    try await session.key(.k, modifiers: primary)
    #expect(session.host.semanticTree.node(forKey: "kit-native-commands-palette") == nil)
    try #require(try await session.focus(id: "kit-styled-commands-open"))
    try await session.key(.k, modifiers: primary)
    try #require(try await session.press(id: "kit-styled-commands-raise"))
    #expect(model.native.controls.volume == 50 && model.styled.controls.volume == 60)
    #expect(model.native.controls.commandCount == 0 && model.styled.controls.commandCount == 1)
    try #require(try await session.press(id: "kit-disabled"))
    #expect(try await !session.press(id: "kit-native-commands-record"))
    #expect(try await !session.press(id: "kit-styled-commands-open"))
  }

  @Test("Stale callbacks and events from another modal cannot commit")
  func fences() throws {
    var machine = StateMachineRunner<KitCommandPresentation>(initialState: nil)
    machine.send(.open(.record))
    let first = try #require(machine.state?.id)
    #expect(machine.send(.run(first, .mute)).isEmpty)
    machine.send(.cancel(first))
    machine.send(.open(.palette))
    let second = try #require(machine.state?.id)
    #expect(machine.send(.save(first, .standard)).isEmpty)
    #expect(machine.send(.run(first, .raise)).isEmpty)
    machine.send(.cancel(first))
    #expect(machine.state?.id == second)
    #expect(machine.send(.run(second, .raise)).count == 1)
    #expect(machine.send(.run(second, .raise)).isEmpty)
    #expect(machine.state == nil)
  }
}

extension KitCommandsTests {
  @Test("A long toast exposes a polite message and one dismiss target beside a passive legend")
  func sharedViews() async throws {
    let model = KitControlsModel()
    let title = "Notifications"
    let message = "Sound updated successfully for every connected account."
    let session = try await HeadlessSession(
      width: 280, height: 200, scale: 1.25, reducedMotion: true,
      applyEnvironment: {
        $0.increaseContrast = true
        $0.layoutDirection = .rightToLeft
      },
      root: {
        VStack(alignment: .leading, spacing: 12) {
          Keycap("Space").id("legend")
          Keycap("Space", colorScheme: .dark).id("forced-legend")
          Toast(title, message: message, dismissID: "close", dismissLabel: "Dismiss update") {
            model.commandCount += 1
          }
          .fillCrossAxis()
          .id("status")
        }
        .frame(width: 220)
      })
    let host = session.host
    let tree = host.semanticTree
    let legend = try #require(tree.node(forKey: "legend"))
    #expect(legend.role == .text && legend.label == "Space")
    #expect(legend.bounds.size == tree.node(forKey: "forced-legend")?.bounds.size)
    #expect(try await !session.press(id: "legend"))
    let close = try #require(tree.node(forKey: "close"))
    let status = try #require(tree.node(forKey: "status"))
    #expect(close.label == "Dismiss update")
    #expect(close.bounds.width >= 24 && close.bounds.height >= 24)
    #expect(close.bounds.x >= status.bounds.x)
    #expect(close.bounds.x + close.bounds.width <= status.bounds.x + status.bounds.width)
    let announcements = tree.nodes.values.filter { $0.liveRegion == .polite }
    #expect(announcements.map(\.label) == ["\(title). \(message)"])
    try await session.key(.tab)
    #expect(host.focusedNodeID == close.id)
    try await session.key(.space)
    #expect(model.commandCount == 1)
  }
}
