import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRender
import Testing

@testable import SerenaRuntime

@Suite("Actor Isolation, SceneCommit Handoff & RenderPipeline Execution")
struct ActorExecutionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("@AppActor and @RenderActor preserve actor isolation and consistent renderThreadID")
  func appAndRenderActorIsolation() async {
    let expectedRenderTID = RenderActor.shared.renderThreadID
    #expect(expectedRenderTID != 0)
    #if os(WASI)
      #expect(expectedRenderTID == 1)
    #endif

    let appVerified = await verifyOnAppActor()
    #expect(appVerified)

    let observedRenderTID = await verifyOnRenderActor()
    #expect(observedRenderTID == expectedRenderTID)
    #expect(expectedRenderTID == RenderActor.shared.renderThreadID)
  }

  @Test("Linear SceneCommit handoff and RenderPipeline frame execution work across actors")
  func sceneCommitHandoffAndRenderPipelineFrame() async throws {
    let expectedRenderTID = RenderActor.shared.renderThreadID
    let pipeline = await makePipeline(width: 96, height: 64)
    let commit = await makeDirectCommitOnAppActor(
      commitID: 1,
      boxRect: LayoutRect(x: 16, y: 12, width: 48, height: 32),
      color: Color(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0)
    )

    let applyTID = await pipeline.apply(commit)
    #expect(applyTID == expectedRenderTID)

    let stats = try await pipeline.renderFrame(at: 0.0)
    #expect(stats.renderThreadID == expectedRenderTID)
    #expect(stats.commitID == 1)
    #expect(stats.frameIndex == 1)
    #expect(stats.instanceCount >= 1)

    let fb = await pipeline.framebuffer()
    let center = fb.pixel(x: 40, y: 28)
    #expect(center.g > 240)
    #expect(center.r < 10)
    #expect(center.b < 10)
    #expect(await pipeline.pick(at: SIMD2(40, 28)).nodeID == 2)
    #expect(await pipeline.pick(at: SIMD2(4, 4)).nodeID == 1)

    // Verify full AppSession (@AppActor) -> RenderPipeline (@RenderActor) multi-commit round trip.
    let session = await AppSession.start(
      width: 120, height: 64, clearColor: .black, preferNativeWebGPU: false
    )
    let sessionPipeline = await session.pipeline
    for step in 1...3 {
      let x = Float(step * 12)
      let root = NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(120), height: .points(64)),
        visual: NodeVisual(background: .black),
        children: [
          NodeDescriptor(
            id: 10,
            style: CompactStyle(
              position: .absolute,
              insets: PositionInsets(top: 12, left: x),
              width: .points(36),
              height: .points(36)
            ),
            visual: NodeVisual(background: Color(red: 0.9, green: 0.2, blue: 0.2, alpha: 1.0))
          )
        ]
      )
      let commitID = await session.commit(
        root: root, viewport: SIMD2(120, 64), at: Double(step) / 60.0
      )
      #expect(commitID == UInt64(step))

      let frame = try await sessionPipeline.renderFrame(at: Double(step) / 60.0)
      #expect(frame.renderThreadID == expectedRenderTID)
      #expect(frame.commitID == UInt64(step))
      #expect(await sessionPipeline.pick(at: SIMD2(x + 18, 30)).nodeID == 10)
    }
  }

  @Test("MainThreadAwaiter refuses blocking launches from async tasks and single-threaded WASI")
  func mainThreadAwaiterCannotBlockInAsyncOrWASI() async {
    #expect(MainThreadAwaiter.canBlockForLaunch(nativeWindow: false) == false)
    #expect(MainThreadAwaiter.canBlockForLaunch(nativeWindow: true) == false)
    #if os(WASI)
      #expect(MainThreadAwaiter.isPhysicalInitialThread)
    #endif
  }

  @AppActor
  private func verifyOnAppActor() -> Bool {
    AppActor.shared.assertIsolated()
    AppActor.shared.preconditionIsolated()
    return AppActor.shared.assumeIsolated { _ in true }
  }

  @RenderActor
  private func verifyOnRenderActor() -> UInt64 {
    RenderActor.shared.assertIsolated()
    RenderActor.shared.preconditionIsolated()
    return RenderActor.shared.assumeIsolated { _ in
      DedicatedThreadExecutor.currentThreadNumericID()
    }
  }

  @RenderActor
  private func makePipeline(width: Int, height: Int) -> RenderPipeline {
    RenderPipeline(width: width, height: height, clearColor: .black, preferNativeWebGPU: false)
  }

  @AppActor
  private func makeDirectCommitOnAppActor(
    commitID: UInt64,
    boxRect: LayoutRect,
    color: Color
  ) -> sending SceneCommit {
    AppActor.shared.preconditionIsolated()
    let rootRect = LayoutRect(x: 0, y: 0, width: 96, height: 64)
    let rootNode = PresentedNodePayload(
      nodeID: 1, parentID: nil, childIDs: [2], key: "root", role: "group", label: nil,
      layoutRect: rootRect, contentInsetOrigin: .zero, visual: NodeVisual(background: .black),
      textInstances: [], scrollSpec: nil, provenance: SourceProvenance()
    )
    let boxNode = PresentedNodePayload(
      nodeID: 2, parentID: 1, childIDs: [], key: "box", role: "group", label: nil,
      layoutRect: boxRect, contentInsetOrigin: .zero, visual: NodeVisual(background: color),
      textInstances: [], scrollSpec: nil, provenance: SourceProvenance()
    )
    return SceneCommit(
      commitID: commitID,
      timestamp: 0.0,
      viewport: SIMD2(96, 64),
      scale: 1.0,
      clearColor: .black,
      animateInsertions: false,
      targets: [
        SceneTargetNode(
          id: 1, rect: rootRect, fill: .black, transition: .identity, layoutCurve: .instant
        ),
        SceneTargetNode(
          id: 2, rect: boxRect, fill: color, transition: .identity, layoutCurve: .instant
        ),
      ],
      nodes: [rootNode, boxNode],
      atlasGlyphPages: []
    )
  }
}
