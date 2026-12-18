import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

private struct DelegatingStyle: ButtonStyle {
  let prominent: Bool

  @AppActor
  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    if prominent {
      GlassProminentButtonStyle().makeBody(configuration: configuration)
    } else {
      GlassButtonStyle(.clear).makeBody(configuration: configuration)
    }
  }
}

@Suite("Glass button styles")
struct GlassButtonStyleTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("The type eraser retains glass customization and distinguishes prominent buttons")
  func styleEquality() {
    #expect(AnyButtonStyle(.glass) == AnyButtonStyle(GlassButtonStyle()))
    #expect(AnyButtonStyle(.glass(.clear)) == AnyButtonStyle(GlassButtonStyle(.clear)))
    #expect(AnyButtonStyle(.glass(.clear)) != AnyButtonStyle(.glass))
    #expect(AnyButtonStyle(.glassProminent) == AnyButtonStyle(GlassProminentButtonStyle()))
    #expect(AnyButtonStyle(.glass) != AnyButtonStyle(.glassProminent))
  }

  @AppActor
  @Test("Styles use the shared glass material, scoped tint, role and accessible fallback")
  func lowering() async throws {
    let namespace = Namespace().wrappedValue
    let view = GlassEffectContainer(spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Button("Quiet") {}.buttonStyle(.glass).tint(.purple).id("quiet")
        Button("Clear") {}.buttonStyle(.glass(.clear.tint(.green)))
          .buttonBorderShape(.roundedRectangle(radius: 8)).id("clear")
        Button("Highlight") {}.buttonStyle(.glassProminent).tint(.yellow)
          .glassEffectID(42, in: namespace).id("highlight")
        Button("Remove", role: .destructive) {}.buttonStyle(.glassProminent)
          .tint(.blue).id("remove")
        Button("Plain") {}.buttonStyle(.glass(.identity)).id("plain")
        Button("Disabled") {}.buttonStyle(.glassProminent).disabled().id("disabled")
      }
    }
    let host = await SerenaAppHost.start(
      root: view, width: 240, height: 300, theme: .light, preferNativeWebGPU: false)
    _ = try await host.commitAndRender(at: 0)
    let root = host.lowerDescriptor()
    let quiet = try #require(find(root, "quiet"))
    #expect(quiet.visual.effectSpec?.kind == .liquidGlass)
    #expect(quiet.visual.effectSpec?.style == GlassVisualStyle.regular.rawValue)
    #expect(quiet.visual.effectSpec?.isInteractiveGlass == true)
    #expect(quiet.visual.effectSpec?.glassShape == .capsule)
    #expect(quiet.children.first?.text?.1.color == .purple)
    let clear = try #require(find(root, "clear"))
    #expect(clear.visual.effectSpec?.style == GlassVisualStyle.clear.rawValue)
    #expect(clear.visual.effectSpec?.color0 == Color.green.scaledOpacity(by: 0.28))
    #expect(clear.visual.cornerRadii == SIMD4(repeating: -8))
    #expect(clear.visual.effectSpec?.glassContainerSpacing == 16)
    let highlight = try #require(find(root, "highlight"))
    let key = GlassEffectKey(namespace: namespace.rawValue, id: 42)
    #expect(highlight.visual.effectSpec?.glassEffectID == key)
    #expect(highlight.visual.effectSpec?.style == GlassVisualStyle.tinted.rawValue)
    #expect(highlight.visual.effectSpec?.color0 == Color.yellow.scaledOpacity(by: 0.42))
    #expect(highlight.children.first?.text?.1.color == .black)
    let danger = Theme.light.palette.danger.scaledOpacity(by: 0.42)
    #expect(find(root, "remove")?.visual.effectSpec?.color0 == danger)
    #expect(find(root, "plain")?.visual.effectSpec == nil)
    #expect(find(root, "disabled")?.visual.effectSpec?.isInteractiveGlass == false)
    #expect(host.semanticTree.node(forKey: "disabled")?.states.contains(.disabled) == true)
    #expect(await !host.invokeSemanticAction(.press, on: "disabled"))
    try await host.dispatch(.accessibilityDisplayChange(.init(reduceTransparency: true)))
    _ = try await host.commitAndRender(at: 1)
    let flat = try #require(find(host.lowerDescriptor(), "highlight"))
    #expect(flat.visual.effectSpec == nil && flat.visual.background == .yellow)
    #expect(await host.pipeline.lastEffectPayloads.isEmpty)
  }

  @AppActor
  @Test("Delegating a custom style applies one surface without duplicating the button action")
  func delegatedStyles() async throws {
    var hits = 0
    let view = VStack(spacing: 8) {
      Button("More") { hits += 1 }.buttonStyle(DelegatingStyle(prominent: false)).id("more")
      Button("Buy") { hits += 1 }.buttonStyle(DelegatingStyle(prominent: true))
        .tint(.orange).id("buy")
    }
    let host = await SerenaAppHost.start(
      root: view, width: 160, height: 120, theme: .light, preferNativeWebGPU: false)
    _ = try await host.commitAndRender(at: 0)
    let payloads = await host.pipeline.lastEffectPayloads
    #expect(payloads.count == 2)
    #expect(payloads.first?.style == GlassVisualStyle.clear.rawValue)
    #expect(payloads.last?.style == GlassVisualStyle.tinted.rawValue)
    #expect(payloads.last?.color0 == Color.orange.scaledOpacity(by: 0.42).simd)
    #expect(await host.invokeSemanticAction(.press, on: "more"))
    #expect(await host.invokeSemanticAction(.press, on: "buy"))
    #expect(hits == 2)
  }

  @AppActor
  @Test("Foreground and tint reach glass buttons in either modifier order")
  func foreground() async throws {
    let view = VStack {
      Button("Outside") {}.buttonStyle(.glass(.clear)).foregroundStyle(.white).id("outside")
      Button("Inside") {}.foregroundStyle(.green).buttonStyle(.glass).id("inside")
      Button("Tint") {}.tint(.cyan).buttonStyle(.glassProminent).id("tint")
      Button("Plain") {}.buttonStyle(.glass).id("plain")
    }
    let host = await SerenaAppHost.start(root: view, width: 180, height: 210, theme: .light)
    let root = host.lowerDescriptor()
    #expect(find(root, "outside")?.children.first?.text?.1.color == .white)
    #expect(find(root, "inside")?.children.first?.text?.1.color == .green)
    let tint = try #require(find(root, "tint"))
    #expect(tint.visual.effectSpec?.color0 == Color.cyan.scaledOpacity(by: 0.42))
    #expect(find(root, "plain")?.children.first?.text?.1.color == Theme.light.palette.foreground)
  }

  @AppActor
  @Test("Press feedback leaves explicitly united buttons in one optical pass")
  func pressUnion() async throws {
    let namespace = Namespace().wrappedValue
    var hits = 0
    let view = GlassEffectContainer(spacing: 0) {
      HStack(spacing: 6) {
        Button("One") {}
        Button("Two") { hits += 1 }.id("two")
        Button("Three") {}
      }
      .buttonStyle(.glass)
      .glassEffectUnion(id: "toolbar", namespace: namespace)
    }
    let host = await SerenaAppHost.start(
      root: view, width: 250, height: 72, preferNativeWebGPU: false)
    _ = try await host.commitAndRender(at: 0)
    if host.needsCommit { _ = try await host.commitAndRender(at: 0.01) }
    let resting = await host.pipeline.lastEffectPayloads
    #expect(resting.count == 1)
    let middle = try #require(host.layoutRect(forKey: "two"))
    let point = middle.origin + middle.size * 0.5
    try await host.dispatch(
      .pointer(PointerEvent(position: point, button: .primary, phase: .down, timestamp: 0.1)),
      at: 0.1)
    _ = try await host.commitAndRender(at: 0.11)
    _ = try await host.renderFrame(at: 0.21)
    let pressed = await host.pipeline.lastEffectPayloads
    #expect(pressed.count == 1)
    #expect(pressed.first?.rect == resting.first?.rect)
    #expect((pressed.first?.timing.y ?? 0) > 1)
    try await host.dispatch(
      .pointer(PointerEvent(position: point, button: .primary, phase: .up, timestamp: 0.3)),
      at: 0.3)
    _ = try await host.commitAndRender(at: 0.31)
    #expect(await host.pipeline.lastEffectPayloads.count == 1)
    #expect(hits == 1)
  }

  @AppActor
  @Test("Pressing a glass button preserves the button role and respects Reduce Motion")
  func pressing() async throws {
    var hits = 0
    let view = VStack(alignment: .leading, spacing: 8) {
      Button("A") { hits += 1 }.buttonBorderShape(.circle).controlSize(.mini).id("a")
      Button("B") { hits += 1 }.controlSize(.large).buttonSizing(.flexible)
        .environment(\.reducedMotion, true).id("b")
    }
    .frame(width: 200)
    .buttonStyle(.glass)
    let host = await SerenaAppHost.start(
      root: view, width: 220, height: 160, theme: .light, preferNativeWebGPU: false)
    _ = try await host.commitAndRender(at: 0)
    if host.needsCommit { _ = try await host.commitAndRender(at: 0.01) }
    let a = try #require(host.layoutRect(forKey: "a"))
    let b = try #require(host.layoutRect(forKey: "b"))
    #expect(b.width > a.width && b.height > a.height)
    #expect(find(host.lowerDescriptor(), "a")?.visual.effectSpec?.glassShape == .circle)
    #expect(host.semanticTree.node(forKey: "a")?.role == .button)
    #expect(host.semanticTree.node(forKey: "a")?.label == "A")
    for (key, rect, time) in [("a", a, 0.1), ("b", b, 1.0)] {
      let pt = SIMD2(rect.x + rect.width / 2, rect.y + rect.height / 2)
      try await host.dispatch(
        .pointer(PointerEvent(position: pt, button: .primary, phase: .down, timestamp: time)),
        at: time)
      _ = try await host.commitAndRender(at: time + 0.01)
      let pressed = try #require(find(host.lowerDescriptor(), key))
      if key == "a" {
        #expect(pressed.visual.scale.x > 1)
      } else {
        #expect(pressed.visual.scale.x == 1 && pressed.visual.opacity < 1)
      }
      try await host.dispatch(
        .pointer(PointerEvent(position: pt, button: .primary, phase: .up, timestamp: time + 0.2)),
        at: time + 0.2)
      _ = try await host.commitAndRender(at: time + 0.21)
      let idle = try #require(find(host.lowerDescriptor(), key))
      #expect(idle.visual.scale.x == 1 && idle.visual.opacity == 1)
    }
    #expect(hits == 2)
    #expect(await host.invokeSemanticAction(.press, on: "b"))
    #expect(hits == 3)
  }

  private func find(_ node: NodeDescriptor, _ key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let hit = find(child, key) { return hit }
    }
    return nil
  }
}
