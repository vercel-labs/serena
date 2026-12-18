import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import Testing

@testable import SerenaRuntime

@Suite("Glass identity, container composition and render-side transitions")
struct GlassTransitionsTests {
  init() { ensureTestGPUBackendRegistered() }

  private let viewport = SIMD2<Float>(180, 40)

  private func surface(
    _ id: NodeID, x: Float, width: Float = 24, name: String? = nil, namespace: UInt64 = 1,
    union: String? = nil, shape: GlassShapeKind = .capsule, spacing: Float = 12,
    transition: GlassTransitionMode = .matchedGeometry, interactive: Bool = false,
    animation: MotionAnimationSpec = .linear(duration: 1), radius: Float = 0
  ) -> NodeDescriptor {
    let spec = NodeEffectSpec(
      kind: .liquidGlass, phase: .backdrop, radius: 8, color0: .white.opacity(0.2),
      glassContainerID: 1, glassContainerSpacing: spacing,
      glassEffectID: name.map { GlassEffectKey(namespace: namespace, id: $0) },
      glassUnionID: union.map { GlassEffectKey(namespace: namespace, id: $0) },
      glassTransition: transition, glassShape: shape, isInteractiveGlass: interactive
    )
    let style = CompactStyle(
      position: .absolute, insets: PositionInsets(top: 8, left: x),
      width: .points(width), height: .points(24)
    )
    return NodeDescriptor(
      id: id, style: style,
      visual: NodeVisual(cornerRadii: SIMD4(repeating: radius), effectSpec: spec),
      motionSpec: animation,
      children: [NodeDescriptor(id: NodeID(id.rawValue + 100))]
    )
  }

  @RenderActor
  private func render(
    _ pipeline: RenderPipeline, at timestamp: Double
  ) throws -> [GPUEffectPayload] {
    _ = try pipeline.renderFrame(at: timestamp)
    return pipeline.lastEffectPayloads
  }

  @RenderActor
  private func memberOrigins(_ pipeline: RenderPipeline) -> [Float] {
    let effects = pipeline.encoder.effects
    guard effects.count == 1 else { return [] }
    let offset = Int(effects[0].arenaOffset)
    return (0..<(Int(effects[0].arenaCount) / 3)).map { effects.arena[offset + 3 * $0].x }
  }

  @Test("Keys distinguish equal hashes, namespaces and concrete types")
  func keys() {
    struct Collision: Hashable, Sendable {
      let number: Int
      func hash(into hasher: inout Hasher) { hasher.combine(1) }
    }
    let keys: Set<GlassEffectKey> = [
      .init(namespace: 1, id: Collision(number: 1)),
      .init(namespace: 1, id: Collision(number: 1)),
      .init(namespace: 1, id: Collision(number: 2)),
      .init(namespace: 2, id: Collision(number: 1)),
      .init(namespace: 1, id: 1),
      .init(namespace: 1, id: UInt(1)),
    ]
    #expect(keys.count == 5)
  }

  @Test("Explicit unions bridge gaps at zero spacing and isolate shape and namespace")
  @AppActor
  func explicitUnion() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let surfaces = [
      surface(2, x: 0, union: "A", spacing: 0),
      surface(3, x: 30, namespace: 2, union: "A", spacing: 0),
      surface(4, x: 60, union: "A", spacing: 0),
      surface(5, x: 90, width: 34, union: "A", shape: .circle, spacing: 0),
      surface(6, x: 130, union: "B", spacing: 0),
    ]
    await session.commit(root: NodeDescriptor(id: 1, children: surfaces), viewport: viewport, at: 0)
    let payloads = try await render(pipeline, at: 0)
    #expect(payloads.map(\.rect.x) == [0, 30, 95, 130])
    #expect(payloads.map(\.rect.z) == [84, 24, 24, 24])
    #expect(payloads.first?.radii == SIMD4(repeating: 12))
    #expect(payloads.allSatisfy { $0.arenaCount == 0 })
  }

  @Test("A neighbor at exactly the spacing joins and separates on the render clock")
  @AppActor
  func matchedPresence() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 10, name: "left")
    let b = surface(3, x: 46, name: "right")
    let collapsed = NodeDescriptor(id: 1, children: [a])
    await session.commit(root: collapsed, viewport: viewport, at: 0)
    await session.commit(root: NodeDescriptor(id: 1, children: [a, b]), viewport: viewport, at: 1)
    let joined = try await render(pipeline, at: 1)
    #expect(joined.map(\.rect) == [SIMD4(10, 8, 24, 24)])
    #expect(joined.first?.bars0.y == 1)
    let middle = try await render(pipeline, at: 1.5)
    #expect(middle.count == 1)
    #expect(middle.first?.params.y == 24)
    #expect(await memberOrigins(pipeline) == [10, 28])
    _ = try await render(pipeline, at: 2.1)
    #expect(await memberOrigins(pipeline) == [10, 46])
    await session.commit(
      root: collapsed, viewport: viewport, at: 3, commitExitAnimation: .linear(duration: 1)
    )
    _ = try await render(pipeline, at: 3.5)
    #expect(await memberOrigins(pipeline) == [10, 28])
    let end = try await render(pipeline, at: 4.1)
    #expect(end.map(\.rect.x) == [10])
    #expect(await pipeline.exitingMotionNodeCount == 0)
    #expect(session.commitCount == 3)
  }

  @Test("The nearest surviving sibling provides the entrance geometry")
  @AppActor
  func nearestPeer() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 0, name: "left", spacing: 24)
    let b = surface(3, x: 88, name: "right", spacing: 24)
    let c = surface(4, x: 48, name: "middle", spacing: 24)
    await session.commit(root: NodeDescriptor(id: 1, children: [a, b]), viewport: viewport, at: 0)
    await session.commit(
      root: NodeDescriptor(id: 1, children: [a, b, c]), viewport: viewport, at: 1)
    _ = try await render(pipeline, at: 1.5)
    #expect(await memberOrigins(pipeline) == [0, 88, 68])
  }

  @Test("Same identity at another structural path hands off a single surface")
  @AppActor
  func pathChange() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 10, name: "toolbar")
    let b = surface(3, x: 114, width: 48, name: "toolbar")
    await session.commit(root: NodeDescriptor(id: 1, children: [a]), viewport: viewport, at: 0)
    await session.commit(
      root: NodeDescriptor(id: 1, children: [b]), viewport: viewport, at: 1,
      commitExitAnimation: .linear(duration: 1)
    )
    let middle = try await render(pipeline, at: 1.5)
    #expect(middle.map(\.rect) == [SIMD4(62, 8, 36, 24)])
    #expect(middle.first?.arenaCount == 0)
    let end = try await render(pipeline, at: 2.1)
    #expect(end.map(\.rect) == [SIMD4(114, 8, 48, 24)])
  }

  @Test("A capsule hands its full outline to a smaller circle")
  @AppActor
  func heterogeneousHandoff() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 10, width: 80, name: "toolbar", radius: -12)
    let b = surface(3, x: 114, name: "toolbar", shape: .circle)
    await session.commit(root: NodeDescriptor(id: 1, children: [a]), viewport: viewport, at: 0)
    await session.commit(
      root: NodeDescriptor(id: 1, children: [b]), viewport: viewport, at: 1,
      commitExitAnimation: .linear(duration: 1)
    )
    let start = try await render(pipeline, at: 1)
    #expect(start.map(\.rect) == [SIMD4(10, 8, 80, 24)])
    #expect(start.first?.radii == SIMD4(repeating: -12))
    let middle = try await render(pipeline, at: 1.5)
    #expect(middle.map(\.rect) == [SIMD4(62, 8, 52, 24)])
    #expect(abs(middle.first?.radii.x ?? 0) == 12)
    let end = try await render(pipeline, at: 2.1)
    #expect(end.map(\.rect) == [SIMD4(114, 8, 24, 24)])
    #expect(end.first?.radii == SIMD4(repeating: 12))

    let c = surface(4, x: 10, width: 80, name: "toolbar", shape: .rectangle)
    await session.commit(root: NodeDescriptor(id: 1, children: [c]), viewport: viewport, at: 3)
    _ = try await render(pipeline, at: 4.1)
    await session.commit(root: NodeDescriptor(id: 1, children: [a]), viewport: viewport, at: 5)
    let rectangle = try await render(pipeline, at: 5)
    #expect(rectangle.first?.radii == .zero)
    let rounded = try await render(pipeline, at: 5.5)
    #expect(rounded.first?.radii == SIMD4(repeating: -6))
  }

  @Test("A short exit hands off geometry for the entire longer entrance")
  @AppActor
  func handoffSurvivesRecommit() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 10, name: "toolbar")
    let b = surface(3, x: 114, width: 48, name: "toolbar")
    await session.commit(root: NodeDescriptor(id: 1, children: [a]), viewport: viewport, at: 0)
    await session.commit(
      root: NodeDescriptor(id: 1, children: [b]), viewport: viewport, at: 1,
      commitExitAnimation: .linear(duration: 0.1)
    )
    _ = try await render(pipeline, at: 1.25)
    #expect(await pipeline.exitingMotionNodeCount == 0)
    let tree = NodeDescriptor(id: 1, children: [b, NodeDescriptor(id: 9)])
    await session.commit(root: tree, viewport: viewport, at: 1.25)
    let middle = try await render(pipeline, at: 1.5)
    #expect(middle.map(\.rect) == [SIMD4(62, 8, 36, 24)])
    #expect(middle.first?.timing.y == 1)
  }

  @Test("Coincident siblings suppress only their own smoothing, even in a larger group")
  @AppActor
  func multipleMembers() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 10, name: "left")
    let b = surface(3, x: 100, name: "right")
    let c = surface(4, x: 134, name: "emerging")
    await session.commit(root: NodeDescriptor(id: 1, children: [a, b]), viewport: viewport, at: 0)
    _ = try await render(pipeline, at: 0)
    let initial = await pipeline.framebuffer()
    let tree = NodeDescriptor(id: 1, children: [a, b, c])
    await session.commit(root: tree, viewport: viewport, at: 1)
    let start = try await render(pipeline, at: 1)
    #expect(start.count == 1)
    #expect(start.first?.params.y == 24)
    #expect(start.first?.bars0 == SIMD4(0, 0, 1, 0))
    #expect(await pipeline.framebuffer().bytes == initial.bytes)
    let near = try await render(pipeline, at: 1.125)
    let suppression = try #require(near.first?.bars0.z)
    #expect(suppression > 0 && suppression < 1)
    #expect(near.first?.bars0.y == 0)
    let end = try await render(pipeline, at: 2.1)
    #expect(end.first?.bars0 == .zero)
  }

  @Test("Materialization keeps position and changes both lens strength and blur")
  @AppActor
  func materialize() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 0, name: "a")
    let b = surface(3, x: 30, name: "b", transition: .materialize)
    let c = surface(4, x: 130, name: "far")
    let d = surface(5, x: 30, name: "a", namespace: 2)
    await session.commit(root: NodeDescriptor(id: 1, children: [a]), viewport: viewport, at: 0)
    await session.commit(
      root: NodeDescriptor(id: 1, children: [a, b, c, d]), viewport: viewport, at: 1
    )
    let middle = try await render(pipeline, at: 1.5)
    #expect(middle.map(\.rect.x) == [0, 30, 130, 30])
    #expect(middle.map(\.timing.y) == [1, 0.5, 0.5, 0.5])
    #expect(middle.map(\.timing.z) == [8, 4, 4, 4])
  }

  @Test("Identity and nonanimated transactions insert immediately")
  @AppActor
  func identity() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 0, name: "a", transition: .identity)
    let b = surface(3, x: 30, name: "b", animation: .instant)
    await session.commit(root: NodeDescriptor(id: 1), viewport: viewport, at: 0)
    await session.commit(root: NodeDescriptor(id: 1, children: [a, b]), viewport: viewport, at: 1)
    _ = try await render(pipeline, at: 1)
    #expect(await memberOrigins(pipeline) == [0, 30])
    #expect(await pipeline.presentedNode(for: 2)?.phase == .present)
    #expect(await pipeline.presentedNode(for: 3)?.phase == .present)
  }

  @Test("Reduce Motion fades stationary content with stable lens strength")
  @AppActor
  func reducedMotion() async throws {
    let pipeline = await RenderPipeline(
      width: 180, height: 40, preferNativeWebGPU: false, reducedMotion: true)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 0, name: "left")
    let b = surface(3, x: 30, name: "right")
    await session.commit(root: NodeDescriptor(id: 1, children: [a]), viewport: viewport, at: 0)
    await session.commit(root: NodeDescriptor(id: 1, children: [a, b]), viewport: viewport, at: 1)
    let middle = try await render(pipeline, at: 1.09)
    #expect(middle.map(\.rect.x) == [0, 30])
    #expect(middle.map(\.timing.y) == [1, 1])
    let opacity = try #require(await pipeline.presentedNode(for: 3)?.opacity)
    #expect(opacity > 0 && opacity < 1)
  }

  @Test("Ancestor clips block pointer reflections before and after a coordinate transform")
  @AppActor
  func clippedPointer() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let lens = surface(4, x: 10, width: 40, interactive: true)
    for scale: Float in [1, 1.2] {
      let transformed = NodeDescriptor(
        id: 3, style: CompactStyle(width: .points(60), height: .points(40)),
        visual: NodeVisual(transform: .init(scale: SIMD2(repeating: scale))), children: [lens]
      )
      let clip = NodeDescriptor(
        id: 2, style: CompactStyle(width: .points(32), height: .points(40)),
        visual: NodeVisual(clipToBounds: true), children: [transformed]
      )
      let root = NodeDescriptor(id: 1, children: [clip])
      await session.commit(root: root, viewport: viewport, at: Double(scale))
      await pipeline.setPointerPosition(SIMD2(42, 20), pressed: true)
      let hidden = try await render(pipeline, at: Double(scale))
      #expect(hidden.first?.params.z == -1)
      #expect(hidden.first?.timing.y == 1)
      await pipeline.setPointerPosition(SIMD2(22, 20), pressed: true)
      let lit = try await render(pipeline, at: Double(scale) + 0.01)
      #expect(lit.first?.timing.y == 1.35)
    }
  }

  @Test("Merged glass respects per-member hit regions, press strength and pointer departure")
  @AppActor
  func pointer() async throws {
    let pipeline = await RenderPipeline(width: 180, height: 40, preferNativeWebGPU: false)
    let session = AppSession(pipeline: pipeline)
    let a = surface(2, x: 10)
    let b = surface(3, x: 46, interactive: true)
    await session.commit(root: NodeDescriptor(id: 1, children: [a, b]), viewport: viewport, at: 0)
    _ = try await render(pipeline, at: 0)
    #expect(await pipeline.setPointerPosition(SIMD2(58, 20), pressed: true))
    let pressed = try await render(pipeline, at: 0.01)
    #expect(pressed.first?.timing.y == 1.35)
    #expect(pressed.first?.params.z == 0.8)
    #expect(await pipeline.setPointerPosition(SIMD2(22, 20), pressed: true))
    let departed = try await render(pipeline, at: 0.02)
    #expect(departed.first?.params.z == -1)
    #expect(departed.first?.timing.y == 1)
    #expect(await !pipeline.setPointerPosition(SIMD2(150, 20)))
    #expect(session.commitCount == 1)
  }
}
