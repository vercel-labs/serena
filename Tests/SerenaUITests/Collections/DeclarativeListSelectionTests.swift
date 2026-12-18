import Observation
import SerenaA11y
import SerenaAccessKit
import SerenaHostSPI
import SerenaRuntime
import Testing

@testable import SerenaUI

private enum DeclarativeBoxTag: String, Hashable, Sendable, CaseIterable, Identifiable {
  case inbox, sent, archive, notes, custom
  var id: Self { self }
}

@Observable
@AppActor
private final class DeclarativeListSelectionModel {
  var box: DeclarativeBoxTag? = .inbox
  var boxSets = 0
  var embeddedClicks = 0
  var btnRowClicks = 0
  var doubleTapClicks = 0
  var multi: Set<String> = ["a"]
  var multiSets = 0
  var cachedMultiTap = 0
  var cachedNestedBtn = 0
  var tick = 0
  var disabledSel: String? = "x"
  func setBox(_ v: DeclarativeBoxTag?) {
    box = v
    boxSets += 1
  }
  func setMulti(_ v: Set<String>) {
    multi = v
    multiSets += 1
  }
}

@Suite("Declarative list semantic selection")
@AppActor
struct DeclarativeListSelectionTests {
  private func click(
    _ key: String, in host: SerenaAppHost<some View>,
    modifiers: KeyModifiers = [], commitMidClick: Bool = false, t: Double
  ) async throws {
    let r = try #require(host.layoutRect(forKey: key))
    let pt = SIMD2(r.x + 8, r.y + r.height * 0.5)
    let down = PointerEvent(
      position: pt, button: .primary, phase: .down, modifiers: modifiers, timestamp: t
    )
    let up = PointerEvent(
      position: pt, button: .primary, phase: .up, modifiers: modifiers, timestamp: t + 0.02
    )
    try await host.dispatch(.pointer(down), at: t)
    if commitMidClick { _ = try await host.commitAndRender(at: t + 0.01) }
    try await host.dispatch(.pointer(up), at: t + 0.02)
  }

  private func makeSidebarList(_ m: DeclarativeListSelectionModel) -> some View {
    List(selection: Binding(get: { m.box }, set: { m.setBox($0) })) {
      Text("Mailboxes").accessibilityRole(.heading)
      HStack { Text("Static") }.id("row-static")
      HStack {
        Text("inbox")
        Button("Star") { m.embeddedClicks += 1 }.id("btn-embedded")
      }
      .frame(height: 28).keyboardShortcut("1").tag(DeclarativeBoxTag.inbox).id("row-inbox")
      HStack { Text("sent") }
        .frame(height: 28).focusable(true).tag(DeclarativeBoxTag.sent).id("row-sent")
      HStack { Text("archive") }.frame(height: 28).tag(DeclarativeBoxTag.archive).id("row-archive")
      HStack {
        Text("custom")
        Button("Nest") { m.embeddedClicks += 1 }.id("btn-nest")
      }
      .frame(height: 28).focusable(true).onTapGesture(count: 2) { m.doubleTapClicks += 1 }
      .keyboardShortcut("2").tag(DeclarativeBoxTag.custom).id("row-custom")
      Button("Notes") { m.btnRowClicks += 1 }.tag(DeclarativeBoxTag.notes).id("row-notes")
    }
    .listStyle(.sidebar).frame(width: 260, height: 280).id("sb-list")
  }

  @Test func semanticSelectionPointerAndAccessKit() async throws {
    ensureTestGPUBackendRegistered()
    let m = DeclarativeListSelectionModel()
    let host = await SerenaAppHost.start(root: makeSidebarList(m), width: 260, height: 280)
    _ = try await host.commitAndRender(at: 0.0)

    let inbox = try #require(host.semanticTree.node(forKey: "row-inbox"))
    let sent = try #require(host.semanticTree.node(forKey: "row-sent"))
    let stat = try #require(host.semanticTree.node(forKey: "row-static"))
    #expect(inbox.role == .listItem && inbox.states.contains(.selected))
    #expect(inbox.supportedActions.contains(.press) && inbox.supportedActions.contains(.select))
    #expect(sent.supportedActions.contains(.press) && sent.supportedActions.contains(.select))
    #expect(!stat.supportedActions.contains(.select) && !stat.supportedActions.contains(.press))

    var adapter = AccessKitAdapter(active: true)
    let submitted = adapter.submit(host.semanticTree)
    let enc = try #require(submitted)
    let akInbox = try #require(enc.nodes.first { $0.id == inbox.id })
    let akSent = try #require(enc.nodes.first { $0.id == sent.id })
    let akStat = try #require(enc.nodes.first { $0.id == stat.id })
    #expect((akInbox.statesBits & SemanticStates.selected.rawValue) != 0)
    #expect(akInbox.actionMask.contains([.press, .select]))
    #expect((akSent.statesBits & SemanticStates.selected.rawValue) == 0)
    #expect(akSent.actionMask.contains([.press, .select]) && !akStat.actionMask.contains(.select))

    let incoming = try #require(
      AccessKitLiveDriver(candidatePaths: []).translateActionCode(
        AccessKitCActionCode.click.rawValue, targetID: sent.id.rawValue, textValue: nil
      )
    )
    #expect(incoming.action == .press)
    #expect(await host.invokeSemanticAction(incoming.action, on: incoming.targetID))
    _ = try await host.commitAndRender(at: 0.04)
    #expect(m.box == .sent && m.boxSets == 1)
    #expect(host.semanticTree.node(forKey: "row-sent")?.states.contains(.selected) == true)

    // Pointer click (mid-click commit) dispatches ONCE; embedded & explicit buttons preserved.
    try await click("row-inbox", in: host, commitMidClick: true, t: 0.1)
    #expect(m.box == .inbox && m.boxSets == 2)
    #expect(await host.invokeSemanticAction(.press, on: "btn-embedded"))
    #expect(m.embeddedClicks == 1 && m.boxSets == 2)
    try await click("btn-embedded", in: host, t: 0.14)
    #expect(m.embeddedClicks == 2 && m.boxSets == 3)
    #expect(await host.invokeSemanticAction(.select, on: "row-custom"))
    #expect(m.box == .custom && m.doubleTapClicks == 0)
    #expect(await host.invokeSemanticAction(.press, on: "row-notes"))
    #expect(m.btnRowClicks == 1 && m.box == .custom)
    #expect(await host.invokeSemanticAction(.select, on: "row-notes"))
    #expect(m.box == .notes && m.btnRowClicks == 1)
  }

  @Test func keyboardNavigationFocusableEnterSpaceAndShortcuts() async throws {
    ensureTestGPUBackendRegistered()
    let m = DeclarativeListSelectionModel()
    let host = await SerenaAppHost.start(root: makeSidebarList(m), width: 260, height: 280)
    _ = try await host.commitAndRender(at: 0.0)

    #expect(await host.invokeSemanticAction(.press, on: "row-sent"))
    #expect(await host.invokeSemanticAction(.focus, on: "sb-list"))
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.05)), at: 0.05)
    #expect(m.box == .archive && m.boxSets == 2)

    try await host.dispatch(
      .key(KeyEvent(code: .digit1, text: "1", modifiers: .meta, timestamp: 0.06)), at: 0.06
    )
    #expect(m.box == .inbox && m.boxSets == 3 && m.embeddedClicks == 0)
    try await host.dispatch(
      .key(KeyEvent(code: .digit2, text: "2", modifiers: .meta, timestamp: 0.07)), at: 0.07
    )
    #expect(m.doubleTapClicks == 1 && m.box == .inbox && m.embeddedClicks == 0)

    #expect(await host.invokeSemanticAction(.focus, on: "row-sent"))
    try await host.dispatch(.key(KeyEvent(code: .enter, isRepeat: true, timestamp: 0.08)), at: 0.08)
    #expect(m.box == .inbox && m.boxSets == 3)
    try await host.dispatch(.key(KeyEvent(code: .space, timestamp: 0.09)), at: 0.09)
    #expect(m.box == .sent && m.boxSets == 4)
    #expect(await host.invokeSemanticAction(.focus, on: "row-custom"))
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.1)), at: 0.1)
    #expect(m.doubleTapClicks == 2 && m.box == .sent)
  }

  @Test func multiSelectionCachedSubtreesAndDisabledRoutes() async throws {
    ensureTestGPUBackendRegistered()
    let m = DeclarativeListSelectionModel()
    let root = VStack {
      Text("Tick \(m.tick)").id("tick")
      ObservedSubtree(id: "cached-list") {
        List(selection: Binding(get: { m.multi }, set: { m.setMulti($0) })) {
          ObservedSubtree(id: "cached-a") { HStack { Text("A") }.frame(height: 22) }
            .tag("a").id("m-a")
          ObservedSubtree(id: "cached-b") {
            HStack {
              Text("B")
              Button("X") { m.cachedNestedBtn += 1 }.id("m-b-btn")
            }
            .frame(height: 22)
          }
          .keyboardShortcut("3").tag("b").id("m-b")
          HStack {
            Text("C")
            Button("Y") { m.cachedNestedBtn += 1 }.id("m-c-btn")
          }
          .frame(height: 22).onTapGesture(count: 2) { m.cachedMultiTap += 1 }
          .keyboardShortcut("4").tag("c").id("m-c")
          Text("Env1").tag("e1").environment(\.isEnabled, false).id("m-env1")
          HStack { Text("Env2") }.environment(\.isEnabled, false).tag("e2").id("m-env2")
          HStack { Text("Dis") }.tag("d").disabled(true).id("m-dis")
          HStack { Text("NoHit") }.tag("nh").allowsHitTesting(false).id("m-nohit")
          HStack { Text("Hid") }.tag("h").accessibilityHidden(true).id("m-hid")
        }
        .frame(width: 240, height: 240).id("m-list")
      }
      List(selection: Bindable(m).disabledSel) {
        HStack { Text("X") }.frame(height: 22).tag("x").id("dl-x")
        HStack { Text("Y") }.frame(height: 22).tag("y").id("dl-y")
      }
      .disabled(true).frame(width: 240, height: 64).id("d-list")
    }
    let host = await SerenaAppHost.start(root: root, width: 260, height: 340)
    _ = try await host.commitAndRender(at: 0.0)
    m.tick += 1
    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.evaluationCount(forSubtree: "cached-list") == 1)
    #expect(host.evaluationCount(forSubtree: "cached-b") == 1)

    try await host.dispatch(
      .key(KeyEvent(code: .digit3, text: "3", modifiers: .meta, timestamp: 0.03)), at: 0.03
    )
    #expect(m.multi == ["b"] && m.multiSets == 1 && m.cachedNestedBtn == 0)
    try await host.dispatch(
      .key(KeyEvent(code: .digit4, text: "4", modifiers: .meta, timestamp: 0.04)), at: 0.04
    )
    #expect(m.cachedMultiTap == 1 && m.multi == ["b"] && m.cachedNestedBtn == 0)
    #expect(await host.invokeSemanticAction(.select, on: "m-a"))
    #expect(m.multi == ["a"] && m.multiSets == 2)

    try await click("m-b", in: host, modifiers: .meta, t: 0.1)
    #expect(m.multi == ["a", "b"] && m.multiSets == 3)
    try await click("m-c", in: host, modifiers: .shift, t: 0.14)
    #expect(m.multi == ["b", "c"] && m.multiSets == 4)

    for key in ["m-env1", "m-env2", "m-dis", "m-nohit", "m-hid", "dl-x", "dl-y"] {
      let node = try #require(host.semanticTree.node(forKey: key))
      #expect(!node.supportedActions.contains(.select) && !node.supportedActions.contains(.press))
      #expect(await host.invokeSemanticAction(.press, on: key) == false)
      #expect(await host.invokeSemanticAction(.select, on: key) == false)
    }
    try await click("m-env1", in: host, t: 0.18)
    try await click("m-env2", in: host, t: 0.22)
    #expect(m.multi == ["b", "c"] && m.multiSets == 4)
    #expect(host.semanticTree.node(forKey: "m-env1")?.states.contains(.disabled) == true)
    #expect(host.semanticTree.node(forKey: "m-env2")?.states.contains(.disabled) == true)
    let dlX = try #require(host.semanticTree.node(forKey: "dl-x"))
    #expect(dlX.states.contains(.disabled) && dlX.states.contains(.selected))
  }
}
