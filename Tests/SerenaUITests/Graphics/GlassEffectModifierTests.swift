import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@Suite("Liquid Glass view modifiers")
struct GlassEffectModifierTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Glass identifiers and transitions reach the appropriate effect and respect nil overrides")
  @AppActor
  func scopedMetadata() async throws {
    let first = Namespace().wrappedValue
    let second = Namespace().wrappedValue
    let absent: String? = nil
    let view = GlassEffectContainer(spacing: 0) {
      HStack(spacing: 4) {
        Box().frame(width: 30, height: 30).glassEffect(in: .circle)
          .glassEffectID("a", in: first)
          .glassEffectTransition(.materialize)
          .id("first")
        Box().frame(width: 30, height: 30).glassEffect(in: .circle)
          .glassEffectID("a", in: second)
          .glassEffectTransition(.identity)
          .id("second")
        Box().frame(width: 30, height: 30).glassEffect()
          .glassEffectID(nil, in: first)
          .glassEffectUnion(id: absent, namespace: first)
          .id("no-union")
        Box().frame(width: 30, height: 30).glassEffect()
          .glassEffectID(absent, in: first)
          .glassEffectUnion(id: nil, namespace: first)
          .id("no-id")
      }
      .glassEffectID(42, in: second)
      .glassEffectUnion(id: 7, namespace: first)
      .glassEffectTransition(.matchedGeometry)
    }
    let host = await SerenaAppHost.start(root: view, width: 180, height: 42)
    _ = await host.commit(at: 0)
    let root = host.lowerDescriptor()
    let a = try #require(find(root, "first")?.visual.effectSpec)
    let b = try #require(find(root, "second")?.visual.effectSpec)
    #expect(a.glassEffectID == GlassEffectKey(namespace: first.rawValue, id: "a"))
    #expect(a.glassEffectID != b.glassEffectID)
    #expect(a.glassUnionID == GlassEffectKey(namespace: first.rawValue, id: 7))
    #expect(a.glassUnionID == b.glassUnionID)
    #expect(a.glassContainerID == b.glassContainerID && a.glassContainerID != nil)
    #expect(a.glassContainerSpacing == 0)
    #expect(a.glassTransition == .materialize && b.glassTransition == .identity)
    for key in ["no-union", "no-id"] {
      let spec = try #require(find(root, key)?.visual.effectSpec)
      #expect(spec.glassEffectID == nil && spec.glassUnionID == nil)
      #expect(spec.glassTransition == .matchedGeometry)
    }
  }

  @Test("Spacing and border are optical, and standard shapes use analytic outlines")
  @AppActor
  func geometry() async throws {
    let view = VStack(alignment: .leading, spacing: 0) {
      GlassEffectContainer(spacing: 72) {
        Box().frame(width: 50, height: 24).glassEffect().id("default")
        Box().frame(width: 50, height: 24).glassEffect(in: .rect(cornerRadius: 7)).id("round")
      }
      .id("glass")
      Box().frame(width: 50, height: 24).glassEffect(in: .capsule).id("capsule")
      Box().frame(width: 24, height: 24).glassEffect(in: .circle).id("circle")
      Box().frame(width: 50, height: 24).glassEffect(in: .rect).id("rectangle")
      Box().frame(width: 50, height: 24).glassEffect(in: .ellipse).id("custom")
      Box().frame(width: 50, height: 24)
        .glassEffect(in: .rect(topLeadingRadius: 2, bottomTrailingRadius: 4)).id("uneven")
    }
    let host = await SerenaAppHost.start(root: view, width: 200, height: 210)
    _ = await host.commit(at: 0)
    if host.needsCommit { _ = await host.commit(at: 0.01) }
    let root = host.lowerDescriptor()
    let first = try #require(host.layoutRect(forKey: "default"))
    let second = try #require(host.layoutRect(forKey: "round"))
    #expect(first.width == 50 && first.height == 24)
    #expect(first.y + first.height == second.y)
    let capsule = try #require(find(root, "capsule"))
    let circle = try #require(find(root, "circle"))
    #expect(capsule.visual.effectSpec?.glassShape == .capsule)
    #expect(capsule.visual.effectSpec?.glassContainerID == nil)
    #expect(capsule.visual.cornerRadii == SIMD4(repeating: 12))
    #expect(find(root, "default")?.visual.cornerRadii == capsule.visual.cornerRadii)
    #expect(circle.visual.effectSpec?.glassShape == .circle)
    #expect(circle.visual.clipShapePrimitives.isEmpty)
    #expect(find(root, "round")?.visual.cornerRadii == SIMD4(repeating: -7))
    #expect(find(root, "rectangle")?.visual.effectSpec?.glassShape == .rectangle)
    #expect(find(root, "custom")?.visual.clipShapePrimitives.isEmpty == false)
    #expect(find(root, "uneven")?.visual.cornerRadii == SIMD4(-2, 0, -4, 0))
    let bounds = LayoutRect(x: 0, y: 0, width: 50, height: 24)
    #expect(DefaultGlassEffectShape().path(in: bounds) == Capsule().path(in: bounds))
  }

  @Test("Disabled glass does not respond to pointer movement")
  @AppActor
  func disabled() async throws {
    let view = Box()
      .glassEffect(.regular.interactive())
      .frame(width: 80, height: 36)
      .disabled(true)
      .id("glass")
    let host = await SerenaAppHost.start(root: view, width: 80, height: 36)
    _ = try await host.commitAndRender(at: 0)
    let glass = try #require(find(host.lowerDescriptor(), "glass"))
    #expect(glass.visual.effectSpec?.isInteractiveGlass == false)
    try await host.dispatch(
      .pointer(PointerEvent(position: [40, 18], button: nil, phase: .moved, timestamp: 0.1)),
      at: 0.1)
    _ = try await host.pipeline.renderFrame(at: 0.1)
    let effects = await host.pipeline.lastEffectPayloads
    let payload = try #require(effects.first { $0.kind == .liquidGlass })
    #expect(payload.params.z == -1 && payload.params.w == -1)
  }

  @Test("An interactive surface responds to a pressed descendant while passive glass stays still")
  @AppActor
  func customControlFeedback() async throws {
    let view = HStack(spacing: 8) {
      Button("Play") {}.buttonStyle(.plain).id("control")
        .padding(8).glassEffect(.regular.interactive()).id("surface")
      Box().frame(width: 40, height: 24).glassEffect(.clear).id("passive")
    }
    let host = await SerenaAppHost.start(root: view, width: 180, height: 60)
    _ = try await host.commitAndRender(at: 0)
    let frame = try #require(host.layoutRect(forKey: "control"))
    let pt = SIMD2(frame.x + frame.width / 2, frame.y + frame.height / 2)
    try await host.dispatch(
      .pointer(PointerEvent(position: pt, button: .primary, phase: .down, timestamp: 0.1)),
      at: 0.1)
    _ = try await host.commitAndRender(at: 0.11)
    let root = host.lowerDescriptor()
    let surface = try #require(find(root, "surface"))
    #expect(surface.visual.scale.x > 1)
    #expect(find(root, "passive")?.visual.scale.x == 1)
  }

  private func find(_ node: NodeDescriptor, _ key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let hit = find(child, key) { return hit }
    }
    return nil
  }
}
