import Observation
import Serena
import SerenaKit
import SerenaRender
import SerenaTesting
import Testing

@AppActor @Observable
private final class Preferences {
  var alerts = false
  var help = 0
  var custom = true
}

private struct DeliverySettings: View {
  @Bindable var preferences: Preferences
  let rtl: Bool

  var body: some View {
    Form {
      HStack(alignment: .center, spacing: 8) {
        SwitchRow(
          rtl ? "التنبيهات" : "Notifications",
          description: rtl
            ? "عرض تنبيه عند ورود رسالة جديدة في أي صندوق بريد."
            : "Include messages that arrive in any of your other mailboxes.",
          isOn: $preferences.alerts
        )
        .id("alerts")
        .flexGrow(1)
        .flexShrink(1)
        Button("Help") { preferences.help += 1 }
          .buttonStyle(.borderless)
          .id("help")
          .flexShrink(0)
      }
      .fillCrossAxis()
      Toggle("Sound", isOn: $preferences.alerts)
        .switchAppearance(.standard)
        .id("sound")
    }
    .switchAppearance(preferences.custom ? .outlinedWhenOff : .standard)
    .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
  }
}

@AppActor
@Suite("Public SerenaKit consumer")
struct KitContractTests {
  @Test(
    "The description wraps, the switch keeps its size and Help acts separately",
    arguments: [280, 300, 320], [false, true])
  func layout(width: Int, rtl: Bool) async throws {
    let model = Preferences()
    let session = try await HeadlessSession(
      width: width, height: 360, scale: width == 300 ? 1.5 : 1, reducedMotion: true,
      applyEnvironment: { $0.textScale = 1.25 },
      root: { DeliverySettings(preferences: model, rtl: rtl) }
    )
    let tree = session.host.semanticTree
    let row = try #require(tree.node(forKey: "alerts"))
    let track = try #require(tree.node(forKey: "alerts.track")).bounds
    let help = try #require(tree.node(forKey: "help")).bounds
    #expect(row.role == .switchControl && row.isFocusable && row.supportedActions.contains(.press))
    #expect(row.label == (rtl ? "التنبيهات" : "Notifications"))
    #expect(track.width == 38 && track.height == 22)
    let hint = try #require(row.description)
    let description = try #require(tree.nodes.values.first { $0.label == hint })
    let title = try #require(tree.nodes.values.first { $0.label == row.label && $0.id != row.id })
    #expect(description.bounds.height > title.bounds.height)
    #expect(description.bounds.y >= title.bounds.y + title.bounds.height)
    #expect(description.bounds.x >= row.bounds.x)
    #expect(description.bounds.x + description.bounds.width <= row.bounds.x + row.bounds.width)
    #expect(track.x >= row.bounds.x && track.x + track.width <= row.bounds.x + row.bounds.width)
    #expect(help.x >= 0 && help.x + help.width <= Float(width))
    #expect(row.bounds.x >= 0 && row.bounds.x + row.bounds.width <= Float(width))
    #expect(help.x >= row.bounds.x + row.bounds.width || help.x + help.width <= row.bounds.x)

    try await session.click(at: help.origin + help.size / 2)
    #expect(model.help == 1 && !model.alerts)
    try await session.click(at: track.origin + track.size / 2)
    #expect(model.help == 1 && model.alerts)
    try await session.key(.tab)
    #expect(session.host.focusedNodeID == tree.node(forKey: "help")?.id)
  }

  @Test("Scoped finish, local reset and independent scenes", arguments: [1, 2])
  func scope(scale: Int) async throws {
    let model = Preferences()
    let first = try await HeadlessSession(
      width: 360, height: 240, scale: Float(scale), reducedMotion: true
    ) {
      DeliverySettings(preferences: model, rtl: false)
    }
    let second = try await HeadlessSession(width: 320, height: 240, theme: .dark) {
      DeliverySettings(preferences: Preferences(), rtl: false)
    }
    let independent = try await second.framebuffer()
    let track = try #require(first.host.semanticTree.node(forKey: "alerts.track")).bounds
    let before = try await first.framebuffer()
    model.custom = false
    try await first.settle()
    let after = try await first.framebuffer()
    let diff = PixelDiff.compare(before, after)
    #expect(diff.mismatchedPixels > 0)
    let left = Int(track.x) * scale - 4 * scale
    let right = Int(track.x + track.width) * scale + 5 * scale
    let top = Int(track.y) * scale - 4 * scale
    let bottom = Int(track.y + track.height) * scale + 5 * scale
    var outside = 0
    for y in 0..<before.height {
      for x in 0..<before.width where x < left || x >= right || y < top || y >= bottom {
        if before.pixel(x: x, y: y) != after.pixel(x: x, y: y) { outside += 1 }
      }
    }
    #expect(outside == 0)
    model.custom = true
    try await first.settle()
    #expect(try await first.focus(id: "alerts"))
    let focused = try #require(first.host.focusedNodeID)
    try await first.setTheme(.dark)
    let options = AccessibilityDisplayOptions(
      reducedMotion: true, reduceTransparency: true, increaseContrast: true)
    try await first.host.dispatch(.accessibilityDisplayChange(options))
    try await first.settle()
    #expect(first.host.focusedNodeID == focused)
    #expect(first.host.semanticTree.node(forKey: "alerts.track")?.bounds == track)
    try await second.settle()
    #expect(try await second.framebuffer() == independent)
  }
}

private struct SwitchAndNeighbor: View {
  let styled: Bool
  @State private var on = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ObservedSubtree(id: "sample") {
        Toggle("Sync", isOn: $on)
          .switchAppearance(styled ? .outlinedWhenOff : .standard)
          .id("sync")
      }
      ObservedSubtree(id: "neighbor") { Button("Neighbor") {}.id("sibling") }
    }
    .padding(12)
  }
}

extension KitContractTests {
  @Test("Tracking a switch leaves sibling rows cached", arguments: [false, true])
  func invalidation(styled: Bool) async throws {
    let session = try await HeadlessSession(width: 300, height: 140, reducedMotion: true) {
      SwitchAndNeighbor(styled: styled)
    }
    let host = session.host
    let track = try #require(host.semanticTree.node(forKey: "sync.track")).bounds
    let point = track.origin + track.size / 2
    let before = session.subtreeEvaluationCount(for: "neighbor")
    try #require(before == 1)
    var tick = 0
    func send(_ phase: PointerPhase, _ location: SIMD2<Float>) async throws {
      tick += 1
      let time = Double(tick) / 120
      let event = PointerEvent(position: location, button: .primary, phase: phase)
      try await host.dispatch(.pointer(event), at: time)
      if host.needsCommit {
        try await host.commitAndRender(at: time, readback: false)
      }
    }
    try await send(.moved, point)
    let hovered = session.subtreeEvaluationCount(for: "sample")
    for frame in 0..<24 {
      try await send(.moved, point + [Float(frame % 4), 0])
    }
    #expect(session.subtreeEvaluationCount(for: "sample") == hovered)
    for attempt in 0..<6 {
      try await send(.down, point)
      try await send(.moved, [270, 120])
      try await send(.moved, point)
      try await send(.up, point)
      let checked = host.semanticTree.node(forKey: "sync")?.states.contains(.checked)
      #expect(checked == attempt.isMultiple(of: 2))
    }
    #expect(session.subtreeEvaluationCount(for: "neighbor") == before)
    try await session.setTheme(.dark)
    #expect(session.subtreeEvaluationCount(for: "neighbor") > before)
  }
}
