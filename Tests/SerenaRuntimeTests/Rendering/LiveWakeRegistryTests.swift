import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import Synchronization
import Testing

@testable import SerenaRuntime

@Suite("Retained live wake subscriptions")
@RenderActor
struct LiveWakeRegistryTests {
  private func makePipeline() -> RenderPipeline {
    RenderPipeline(width: 16, height: 16, backend: NullRenderPipelineBackend(width: 16, height: 16))
  }

  private func node(
    _ id: NodeID, parent: NodeID? = nil, children: [NodeID] = [], mask: [NodeID] = [],
    live: Live<Float>? = nil, effect: NodeEffectSpec? = nil
  ) -> PresentedNodePayload {
    PresentedNodePayload(
      nodeID: id, parentID: parent, childIDs: children, maskChildIDs: mask,
      key: nil, role: "box", label: nil, layoutRect: LayoutRect(x: 0, y: 0, width: 16, height: 16),
      contentInsetOrigin: .zero, visual: NodeVisual(live: .init(opacity: live), effectSpec: effect),
      textInstances: [], scrollSpec: nil, provenance: SourceProvenance())
  }

  private func apply(
    _ nodes: [PresentedNodePayload], to pipeline: RenderPipeline, delta: Bool = false,
    removing: [NodeID] = [], fading: NodeID? = nil, reducedMotion: Bool? = nil
  ) {
    let base = pipeline.lastCommitID
    let targets = nodes.map { payload in
      SceneTargetNode(
        id: payload.nodeID.motionID, rect: payload.layoutRect,
        transition: payload.nodeID == fading
          ? Transition(exitCurve: .linear(duration: 0.4))
          : .identity)
    }
    var commit = SceneCommit(
      commitID: base + 1, kind: delta ? .delta : .full, timestamp: Double(base) / 120,
      viewport: SIMD2(16, 16), scale: 1, clearColor: .black, animateInsertions: false,
      targets: targets, nodes: nodes, atlasGlyphPages: [], atlasRevision: 0, atlasImagePages: nil,
      outlineStore: nil, outlineStoreGeneration: 0, hitEntries: [], lowerMs: 0, layoutMs: 0,
      commitExitAnimation: nil, commitCompletionTokens: [], loopAttachments: [],
      incrementalBaseCommitID: delta ? base : nil, incrementalRootNodeID: 1,
      removedNodeIDs: removing)
    commit.reducedMotion = reducedMotion
    pipeline.apply(commit)
  }

  @Test("Moving a shared source keeps one uninterrupted subscription across full and delta commits")
  func sharingAndReordering() {
    let source = Live<Float>(0)
    let pipeline = makePipeline()
    defer { pipeline.closeWindowResources() }
    let wakes = Atomic<Int>(0)
    pipeline.setLiveWakeHandler { _ = wakes.wrappingAdd(1, ordering: .relaxed) }
    let root = node(1, children: [2, 3])
    var shared = node(2, parent: 1, live: source)
    shared.visual.liveRotation = source
    let sibling = node(3, parent: 1, live: source)
    apply([root, shared, sibling], to: pipeline)
    source.set(1)
    #expect(wakes.load(ordering: .relaxed) == 1)
    let first = source.addWakeObserver {}
    source.removeWakeObserver(first)

    apply([node(1, children: [2]), shared], to: pipeline, delta: true, removing: [3])
    source.set(2)
    #expect(wakes.load(ordering: .relaxed) == 2)
    // Replace the last owner *before* installing the new owner, then move it back.
    apply([root, node(2, parent: 1), sibling], to: pipeline, delta: true)
    apply([node(1, children: [3, 2]), node(3, parent: 1), shared], to: pipeline)
    apply([root], to: pipeline, delta: true)
    source.set(3)
    #expect(wakes.load(ordering: .relaxed) == 3)
    let last = source.addWakeObserver {}
    source.removeWakeObserver(last)
    #expect(last.rawValue == first.rawValue + 1)

    apply([node(2, parent: 1)], to: pipeline, delta: true)
    source.set(4)
    #expect(wakes.load(ordering: .relaxed) == 3)
  }

  @Test("Handler attachment, replacement, close and deinit affect only the owning scene")
  func sceneOwnership() {
    let source = Live<Float>(0)
    let first = makePipeline()
    var second: RenderPipeline? = makePipeline()
    let a = Atomic<Int>(0)
    let b = Atomic<Int>(0)
    let replacement = Atomic<Int>(0)
    let root = node(1, live: source)
    apply([root], to: first)
    if let second {
      apply([root], to: second)
      second.setLiveWakeHandler { _ = b.wrappingAdd(1, ordering: .relaxed) }
    }
    first.setLiveWakeHandler { _ = a.wrappingAdd(1, ordering: .relaxed) }
    source.set(1)
    first.setLiveWakeHandler { _ = replacement.wrappingAdd(1, ordering: .relaxed) }
    source.set(2)
    first.setLiveWakeHandler(nil)
    source.set(3)
    first.setLiveWakeHandler { _ = replacement.wrappingAdd(1, ordering: .relaxed) }
    first.closeWindowResources()
    source.set(4)
    withExtendedLifetime(second) {}
    second = nil
    source.set(5)
    withExtendedLifetime(first) {}
    #expect(a.load(ordering: .relaxed) == 1)
    #expect(b.load(ordering: .relaxed) == 4)
    #expect(replacement.load(ordering: .relaxed) == 1)
  }

  @Test("Releasing the last pipeline owner on AppActor removes its wake handler synchronously")
  @AppActor
  func releaseOnAppActor() async {
    let source = Live<Float>(0)
    let wakes = Atomic<Int>(0)
    var pipeline: RenderPipeline? = await makePipeline()
    if let pipeline {
      await apply([node(1, live: source)], to: pipeline)
      await pipeline.setLiveWakeHandler { _ = wakes.wrappingAdd(1, ordering: .relaxed) }
    }
    weak let witness = pipeline
    withExtendedLifetime(pipeline) { _ = source.set(1) }
    #expect(wakes.load(ordering: .relaxed) == 1)
    pipeline = nil
    #expect(witness == nil)
    source.set(2)
    #expect(wakes.load(ordering: .relaxed) == 1)
  }

  enum ExitCompletion: CaseIterable, Sendable {
    case tick, reverse, reduceMotion
  }

  @Test(
    "Exit descendants stay live until the last parent settles or remounts",
    arguments: ExitCompletion.allCases)
  func exitingSubtree(completion: ExitCompletion) throws {
    let pipeline = makePipeline()
    defer { pipeline.closeWindowResources() }
    let child = Live<Float>(0)
    let mask = Live<Float>(0)
    let wakes = Atomic<Int>(0)
    pipeline.setLiveWakeHandler { _ = wakes.wrappingAdd(1, ordering: .relaxed) }
    let root = node(1, children: [2])
    apply(
      [
        root, node(2, parent: 1, children: [3], mask: [4]), node(3, parent: 2, live: child),
        node(4, parent: 2, live: mask),
      ], to: pipeline, fading: 2)
    apply([node(1)], to: pipeline, delta: true, removing: [2, 3, 4])
    #expect(pipeline.exitingMotionNodeCount == 1)
    #expect(pipeline.sceneTree.payloadsByID.count == 4)
    child.set(1)
    mask.set(1)
    #expect(wakes.load(ordering: .relaxed) == 2)
    switch completion {
    case .tick:
      _ = try pipeline.renderFrame(at: 1)
    case .reverse:
      apply([root, node(2, parent: 1)], to: pipeline, delta: true)
    case .reduceMotion:
      apply([], to: pipeline, delta: true, reducedMotion: true)
    }
    #expect(pipeline.exitingMotionNodeCount == 0)
    #expect(pipeline.sceneTree.payloadsByID.count == (completion == .reverse ? 2 : 1))
    child.set(2)
    mask.set(2)
    #expect(wakes.load(ordering: .relaxed) == 2)
  }

  @Test("Wrapped hover fragments and a visual can share one Live target")
  func inlineHover() {
    let pipeline = makePipeline()
    defer { pipeline.closeWindowResources() }
    let hover = InlineHover()
    let background = InlineBackground(
      instance: GPUInstance(rect: .zero), fillDelta: .zero, borderDelta: .zero, hover: hover)
    var text = node(1)
    text.sharedTextInstances = SharedGlyphInstances([], backgrounds: [background, background])
    let wakes = Atomic<Int>(0)
    pipeline.setLiveWakeHandler { _ = wakes.wrappingAdd(1, ordering: .relaxed) }
    apply([text], to: pipeline)
    hover.target.set(1)
    apply([node(1, live: hover.target)], to: pipeline, delta: true)
    hover.target.set(0)
    apply([node(1)], to: pipeline, delta: true)
    hover.target.set(1)
    #expect(wakes.load(ordering: .relaxed) == 2)
  }

  @Test("Texture references balance across unregister even when a producer is still in flight")
  func retiredTexture() throws {
    let registry = ExternalTextureRegistry.shared
    let id = try registry.register(
      descriptor: .init(width: 1, height: 1, pixelFormat: .rgba8Unorm), fallback: { nil })
    defer { registry.unregister(id: id) }
    let producer = try #require(registry.texture(id))
    let pipeline = makePipeline()
    defer { pipeline.closeWindowResources() }
    let wakes = Atomic<Int>(0)
    pipeline.setLiveWakeHandler { _ = wakes.wrappingAdd(1, ordering: .relaxed) }
    let single = node(1, effect: .init(kind: .custom, auxiliary0: id))
    let pair = node(1, effect: .init(kind: .custom, auxiliary0: id, auxiliary1: id))
    apply([single], to: pipeline)
    apply([pair], to: pipeline, delta: true)
    registry.publish(id: id)
    #expect(wakes.load(ordering: .relaxed) == 1)
    registry.unregister(id: id)
    #expect(wakes.load(ordering: .relaxed) == 2)
    apply([single], to: pipeline, delta: true)
    apply([pair], to: pipeline, delta: true)
    apply([node(1)], to: pipeline, delta: true)
    // A publication that captured the producer before unregister can finish after removal.
    producer.wake.notify()
    #expect(wakes.load(ordering: .relaxed) == 2)
  }

  @Test("Texture wakes follow canvas, clip, image and auxiliary uses through unregister")
  func textureLifetime() async throws {
    let registry = ExternalTextureRegistry.shared
    let id = try registry.register(
      descriptor: .init(width: 1, height: 1, pixelFormat: .rgba8Unorm), fallback: { nil })
    defer { registry.unregister(id: id) }
    weak let source = registry.texture(id)
    let image = try #require(ResolvedNodeImage(texture: id, contentMode: .fit, nearest: false))
    let pipeline = makePipeline()
    defer { pipeline.closeWindowResources() }
    let wakes = Atomic<Int>(0)
    pipeline.setLiveWakeHandler { _ = wakes.wrappingAdd(1, ordering: .relaxed) }
    var canvas = node(1)
    canvas.canvasResolvedImages = [0: image, 2: image]
    var clip = node(1)
    clip.clipShapeResolvedImages = [1: image]
    var background = node(1)
    background.resolvedImage = image
    let effect = node(1, effect: .init(kind: .custom, auxiliary0: id, auxiliary1: id))
    apply([canvas], to: pipeline)
    registry.publish(id: id)
    apply([clip], to: pipeline, delta: true)
    registry.publish(id: id)
    apply([background], to: pipeline, delta: true)
    registry.publish(id: id)
    apply([effect], to: pipeline, delta: true)
    registry.publish(id: id)
    #expect(wakes.load(ordering: .relaxed) == 4)

    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        for _ in 0..<128 { registry.publish(id: id) }
        registry.unregister(id: id)
      }
      for i in 0..<128 {
        apply([i.isMultiple(of: 2) ? canvas : effect], to: pipeline, delta: true)
      }
    }
    #expect(wakes.load(ordering: .relaxed) == 4 + 128 + 1)
    #expect(source == nil)
    apply([node(1)], to: pipeline, delta: true)
    // A cached payload can still refer to a permanently unregistered texture.
    apply([clip], to: pipeline, delta: true)
    apply([], to: pipeline)
    registry.publish(id: id)
    #expect(wakes.load(ordering: .relaxed) == 4 + 128 + 1)
  }
}
