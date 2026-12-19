import Serena
import SerenaTesting
import Testing

@testable import SerenaShowcase

@Suite @AppActor
struct KitShowcaseTests {
  @Test("Native opens first and each full-width finish keeps its own state in Both")
  func presentationModes() async throws {
    let model = KitSceneModel()
    let session = try await HeadlessSession(width: 800, height: 470, reducedMotion: true) {
      KitScene(model: model)
    }
    let host = session.host
    let native = try #require(host.semanticTree.node(forKey: "kit-native-column"))
    #expect(host.semanticTree.node(forKey: "kit-styled-column") == nil)
    try #require(try await session.press(id: "kit-native-action"))
    try await session.key(.tab)
    try await session.key(.arrowRight)
    #expect(model.finish == .styled)
    #expect(host.semanticTree.node(forKey: "kit-native-column") == nil)
    let styled = try #require(host.semanticTree.node(forKey: "kit-styled-column"))
    #expect(styled.bounds.width == native.bounds.width)
    try #require(try await session.press(id: "kit-styled-switch"))
    try await session.key(.arrowRight)
    #expect(model.finish == .both)
    #expect(model.styled.sync && !model.native.sync)
    #expect(model.styled.sendCount == 0 && model.native.sendCount == 1)
    let tree = host.semanticTree
    let left = try #require(tree.node(forKey: "kit-native-column")?.bounds)
    let right = try #require(tree.node(forKey: "kit-styled-column")?.bounds)
    #expect(left.x + left.width < right.x)
    #expect(left.width == right.width)
    #expect(tree.node(forKey: "kit-native-sent")?.label == "1 sent")
    #expect(tree.node(forKey: "kit-styled-sent")?.label == "0 sent")
    try #require(try await session.press(id: "kit-dark"))
    #expect(host.semanticTree.node(forKey: "kit-environment")?.label == "Dark · regular")
    #expect(host.semanticTree.node(forKey: "kit-native-column")?.bounds == left)
    #expect(host.semanticTree.node(forKey: "kit-styled-column")?.bounds == right)
  }

  @Test("Compact comparisons stack without squeezing the form switch", arguments: [280, 300, 320])
  func compact(width: Int) async throws {
    let model = KitSceneModel()
    model.finish = .both
    let session = try await HeadlessSession(
      width: width, height: 425, scale: width == 300 ? 1.25 : 1, reducedMotion: true
    ) {
      KitScene(model: model)
    }
    try #require(try await session.press(id: "kit-use-form"))
    let tree = session.host.semanticTree
    let native = try #require(tree.node(forKey: "kit-native-column")?.bounds)
    let styled = try #require(tree.node(forKey: "kit-styled-column")?.bounds)
    #expect(native.y + native.height < styled.y)
    #expect(native.x == styled.x && native.width == styled.width)
    for prefix in ["kit-native-form", "kit-styled-form"] {
      let track = try #require(tree.node(forKey: "\(prefix)-row.track")?.bounds)
      let help = try #require(tree.node(forKey: "\(prefix)-help")?.bounds)
      #expect(track.size == [38, 22])
      #expect(track.x + track.width < help.x)
      #expect(help.x + help.width <= native.x + native.width)
    }
    try #require(try await session.focus(id: "kit-styled-form-switch"))
    try await session.key(.tab, modifiers: .shift)
    let focus = try #require(session.host.semanticTree.node(forKey: "kit-styled-form-action"))
    let page = try #require(tree.node(forKey: "kit-form")?.bounds)
    #expect(session.host.focusedNodeID == focus.id)
    let offset = try #require(
      await session.host.scrollGeometry(forKey: "kit-form")?.contentOffset.y)
    #expect(offset > 0 && focus.bounds.y - offset >= page.y)
    #expect(focus.bounds.y - offset + focus.bounds.height <= session.viewport.y)
  }

  @Test("Modal actions affect their own column and dismissal restores focus")
  func modal() async throws {
    let model = KitSceneModel()
    model.finish = .styled
    let session = try await HeadlessSession(
      width: 280, height: 425, reducedMotion: true, preferNativeWebGPU: true
    ) {
      KitScene(model: model)
    }
    let host = session.host
    let opener = try #require(host.semanticTree.node(forKey: "kit-styled-open"))
    try await session.click(at: opener.bounds.origin + opener.bounds.size / 2)
    let attempt = try #require(model.styled.sheet.state)
    try #require(try await session.press(id: "kit-styled-sheet-switch"))
    try #require(try await session.press(id: "kit-styled-sheet-action"))
    #expect(model.styled.syncWrites == 1 && model.styled.sendCount == 1)
    #expect(!model.native.sync && model.native.sendCount == 0)
    try await session.setTheme(.dark)
    #expect(host.semanticTree.node(forKey: "kit-environment")?.label == "Dark · regular")
    try await session.key(.escape)
    #expect(host.focusedNodeID == opener.id)
    #expect(model.styled.sheet.state == nil)
    try #require(try await session.press(id: "kit-styled-open"))
    model.styled.sheet.send(.close(attempt))
    #expect(model.styled.sheet.state != nil)
    try #require(try await session.press(id: "kit-styled-done"))
    #expect(model.styled.sheet.state == nil)
  }

  @Test(
    "The label and track activate once and Help is a separate action", arguments: [false, true])
  func targets(inForm: Bool) async throws {
    let model = KitSceneModel()
    model.finish = .both
    model.inForm = inForm
    let session = try await HeadlessSession(
      width: 800, height: 450, reducedMotion: true, preferNativeWebGPU: true
    ) {
      KitScene(model: model)
    }
    let host = session.host
    let suffix = inForm ? "-form" : ""
    for (base, state) in [("kit-native", model.native), ("kit-styled", model.styled)] {
      let prefix = base + suffix
      let track = try #require(host.semanticTree.node(forKey: "\(prefix)-switch.track")?.bounds)
      let label = try #require(host.semanticTree.node(forKey: "\(prefix)-switch")?.bounds)
      let labelX = inForm ? label.x + 12 : label.x + label.width - 12
      try await session.click(at: [labelX, label.y + label.height / 2])
      #expect(state.sync && state.syncWrites == 1)
      try await session.click(at: track.origin + track.size / 2)
      #expect(!state.sync && state.syncWrites == 2)
      let row = try #require(host.semanticTree.node(forKey: "\(prefix)-row")?.bounds)
      let help = try #require(host.semanticTree.node(forKey: "\(prefix)-help")?.bounds)
      try await session.click(at: row.origin + row.size / 2)
      #expect(state.badges && state.badgeWrites == 1)
      try await session.click(at: help.origin + help.size / 2)
      #expect(state.showHelp && state.badgeWrites == 1)
      #expect(host.semanticTree.node(forKey: "\(prefix)-hint") != nil)
    }
  }

  @Test("Removing a pressed switch discards its release")
  func removal() async throws {
    let model = KitSceneModel()
    let session = try await HeadlessSession(width: 320, height: 425, reducedMotion: true) {
      KitScene(model: model)
    }
    let host = session.host
    let track = try #require(host.semanticTree.node(forKey: "kit-native-switch.track")?.bounds)
    let point = track.origin + track.size / 2
    try await host.dispatch(.pointer(.init(position: point, button: .primary, phase: .down)))
    model.finish = .styled
    try await session.advance(by: .zero)
    try #require(host.semanticTree.node(forKey: "kit-styled-switch") != nil)
    try await host.dispatch(.pointer(.init(position: point, button: .primary, phase: .up)))
    try await session.advance(by: .zero)
    #expect(model.native.syncWrites == 0 && model.styled.syncWrites == 0)
  }
}
