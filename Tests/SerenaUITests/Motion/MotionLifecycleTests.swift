import Observation
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

@Observable
@AppActor
private final class Phase35ReviewModel {
  var showSource: Bool = false
  var sourceLarge: Bool = false
  var enableLoop: Bool = true
  var unrelatedCounter: Int = 0
  var navPath: NavigationPath = NavigationPath()
  var detailCounter: Int = 0
  var showSheet: Bool = false
  var showPopover: Bool = false
  var sheetTapped: Int = 0
  var popoverTapped: Int = 0
  var detailTapped: Int = 0
}

private struct Blocker4ObservedFollowerScene: View {
  let model: Phase35ReviewModel
  @Namespace private var ns

  var body: some View {
    ZStack(alignment: .topLeading) {
      if model.showSource {
        Box()
          .frame(
            width: model.sourceLarge ? 120 : 80,
            height: model.sourceLarge ? 50 : 32
          )
          .offset(x: model.sourceLarge ? 90 : 40, y: 20)
          .matchedGeometryEffect(id: "card", in: ns, isSource: true)
          .id("source-card")
      }
      ObservedSubtree(id: "follower-subtree") {
        Box()
          .frame(width: 30, height: 20)
          .background(.white)
          .matchedGeometryEffect(id: "card", in: ns, isSource: false)
          .id("follower-card")
      }
    }
    .frame(width: 280, height: 140)
  }
}

private struct Blocker5LoopToggleScene: View {
  let model: Phase35ReviewModel

  var body: some View {
    HStack(spacing: 8) {
      ObservedSubtree(id: "static-cache") {
        Box().frame(width: 40, height: 40).background(.white).id("static-box")
      }
      if model.enableLoop {
        Box()
          .frame(width: 40, height: 40)
          .background(.white)
          .loopEffect(LoopSpec(property: .opacity, from: 0.2, to: 1.0, duration: 0.4))
          .id("loop-box")
      } else {
        Box()
          .frame(width: 40, height: 40)
          .background(.white)
          .id("loop-box")
      }
    }
    .frame(width: 160, height: 80)
  }
}

private struct Blocker8KeyframeSubtreeScene: View {
  let model: Phase35ReviewModel
  let repeating: Bool

  var body: some View {
    VStack {
      Text("c=\(model.unrelatedCounter)")
      ObservedSubtree(id: "kf-subtree") {
        KeyframeAnimator(initialValue: 0.0, repeating: repeating) { x in
          Box()
            .frame(width: 24, height: 24)
            .background(.white)
            .offset(x: Float(x), y: 0)
            .id("kf-box")
        } keyframes: { _ in
          KeyframeTrack(\.self) {
            LinearKeyframe(100.0, duration: 0.4)
          }
        }
      }
    }
    .frame(width: 200, height: 100)
  }
}

private struct Blocker9NavAndPresentationsScene: View {
  @Bindable var model: Phase35ReviewModel

  var body: some View {
    NavigationStack(path: $model.navPath) {
      VStack {
        Text("Root").id("nav-root")
        Button("Open Sheet") { model.showSheet = true }.id("open-sheet-btn")
      }
      .navigationDestination(for: String.self) { _ in
        VStack {
          Text("Detail \(model.detailCounter)").id("nav-detail-label")
          Button("Detail Tap") { model.detailTapped += 1 }.id("nav-detail-btn")
        }
        .id("nav-detail-root")
      }
    }
    .frame(width: 320, height: 220)
    .sheet(isPresented: $model.showSheet) {
      Button("Sheet Action") { model.sheetTapped += 1 }
        .frame(width: 120, height: 36)
        .id("sheet-action-btn")
    }
    .popover(isPresented: $model.showPopover) {
      Button("Popover Action") { model.popoverTapped += 1 }
        .frame(width: 120, height: 36)
        .id("popover-action-btn")
    }
  }
}

@Suite("Motion lifecycle and interruption")
struct MotionLifecycleTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Blocker 4 UI: Follower inside ObservedSubtree tracks source and restores on unmount")
  @AppActor
  func observedSubtreeMatchedGeometryFollowerLifecycle() async throws {
    let model = Phase35ReviewModel()
    let host = await SerenaAppHost.start(
      root: Blocker4ObservedFollowerScene(model: model), width: 280, height: 140
    )
    _ = try await host.commitAndRender(at: 0.0)
    let f0 = try #require(await host.presentedNode(forKey: "follower-card"))
    #expect(abs(f0.rect.width - 30) < 0.5 && abs(f0.rect.height - 20) < 0.5)

    // Source mounts on commit 2.
    model.showSource = true
    _ = try await host.commitAndRender(at: 0.1)
    let f1 = try #require(await host.presentedNode(forKey: "follower-card"))
    #expect(abs(f1.rect.width - 80) < 0.5 && abs(f1.rect.height - 32) < 0.5)

    // Source resizes & moves on commit 3.
    model.sourceLarge = true
    _ = try await host.commitAndRender(at: 0.2)
    let f2 = try #require(await host.presentedNode(forKey: "follower-card"))
    #expect(abs(f2.rect.width - 120) < 0.5 && abs(f2.rect.height - 50) < 0.5)

    // Source unmounts on commit 4 -> restores natural 30x20 size & zero offset.
    model.showSource = false
    _ = try await host.commitAndRender(at: 0.3)
    let f3 = try #require(await host.presentedNode(forKey: "follower-card"))
    #expect(abs(f3.rect.width - 30) < 0.5 && abs(f3.rect.height - 20) < 0.5)
    #expect(abs(f3.offset.x) < 0.5)
  }

  @Test("Blocker 5 UI: Toggling .loopEffect off with cached ObservedSubtree stops animation")
  @AppActor
  func togglingLoopEffectOffStopsIncrementalLoop() async throws {
    let model = Phase35ReviewModel()
    let host = await SerenaAppHost.start(
      root: Blocker5LoopToggleScene(model: model), width: 160, height: 80
    )
    _ = try await host.commitAndRender(at: 0.0)
    _ = try await host.commitAndRender(at: 0.01)
    #expect(await host.hasActiveAnimations == true)

    model.enableLoop = false
    _ = try await host.commitAndRender(at: 0.02)
    #expect(await host.hasActiveAnimations == false)
  }

  @Test("Blocker 8: KeyframeAnimator advances inside ObservedSubtree, read-only & 1e308 safe")
  @AppActor
  func keyframeAnimatorObservedSubtreeReadOnlyAndLargeTime() async throws {
    // 1. Inside ObservedSubtree + unrelated commits + read-only lowerDescriptor() safety.
    let model = Phase35ReviewModel()
    let host = await SerenaAppHost.start(
      root: Blocker8KeyframeSubtreeScene(model: model, repeating: false), width: 200, height: 100
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.hasActiveKeyframeAnimators == true)

    // Unrelated commit at same time reuses ObservedSubtree without dropping active keyframe driver.
    model.unrelatedCounter += 1
    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.hasActiveKeyframeAnimators == true)

    // Stepping to t = 0.2 invalidates owning ObservedSubtree slot and advances offset to ~50.
    _ = try await host.renderFrame(at: 0.2)
    let mid = try #require(await host.presentedNode(forKey: "kf-box"))
    #expect(abs(mid.offset.x - 50.0) < 1.0)

    // Read-only lowerDescriptor() must NOT prematurely mark state completed!
    _ = host.lowerDescriptor()
    #expect(host.hasActiveKeyframeAnimators == true)

    _ = try await host.renderFrame(at: 0.5)
    let settled = try #require(await host.presentedNode(forKey: "kf-box"))
    #expect(abs(settled.offset.x - 100.0) < 1.0)
    #expect(host.hasActiveKeyframeAnimators == false)

    // 2. Repeating KeyframeAnimator at huge timestamps stays finite.
    let repHost = await SerenaAppHost.start(
      root: Blocker8KeyframeSubtreeScene(model: model, repeating: true), width: 200, height: 100
    )
    _ = try await repHost.commitAndRender(at: 0.0)
    _ = try await repHost.renderFrame(at: 1e308)
    let huge = try #require(await repHost.presentedNode(forKey: "kf-box"))
    #expect(huge.offset.x.isFinite && huge.offset.x >= 0.0 && huge.offset.x <= 100.0)
  }

  @AppActor
  private static func tap<V: View>(
    _ host: SerenaAppHost<V>,
    at point: SIMD2<Float>,
    time: Double
  ) async throws {
    try await host.dispatch(
      .pointer(PointerEvent(position: point, button: .primary, phase: .down, timestamp: time)),
      at: time
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: point, button: .primary, phase: .up, timestamp: time)),
      at: time
    )
  }

  @Test(
    "Blocker 9: NavigationStack push/same-depth/pop, Sheet, & Popover transitions + reducedMotion"
  )
  @AppActor
  func navigationStackSheetAndPopoverTransitions() async throws {
    let model = Phase35ReviewModel()
    let host = await SerenaAppHost.start(
      root: Blocker9NavAndPresentationsScene(model: model), width: 320, height: 220
    )
    _ = try await host.commitAndRender(at: 0.0)

    // 1. Push 0 -> 1: detail enters from trailing (+12) and button is immediately hit-testable!
    model.navPath.append("item-1")
    _ = try await host.commitAndRender(at: 0.0)
    let detailBtn = try #require(host.layoutRect(forKey: "nav-detail-btn"))
    try await Self.tap(
      host,
      at: SIMD2(detailBtn.x + detailBtn.width * 0.5 + 12, detailBtn.y + detailBtn.height * 0.5),
      time: 0.0
    )
    #expect(model.detailTapped == 1)

    // 2. Same-depth state update on depth 1 preserves detail's rightward (+12) exit transition!
    model.detailCounter += 1
    _ = try await host.commitAndRender(at: 0.4)
    let detailNodeID = try #require(host.nodeID(forKey: "nav-detail-root"))

    // 3. Pop 1 -> 0: detail exits RIGHTWARD (+dx > 0) while fading out.
    model.navPath.removeLast()
    _ = try await host.commitAndRender(at: 0.4)
    _ = try await host.renderFrame(at: 0.48)
    let exitingDetail = try #require(await host.session.pipeline.presentedNode(for: detailNodeID))
    #expect(exitingDetail.phase == .exiting)
    #expect(exitingDetail.transitionOffset.x > 0.1)
    #expect(exitingDetail.opacity < 0.99)

    // 4. Sheet & Popover default transitions + frame-0 hit-testing.
    model.showSheet = true
    _ = try await host.commitAndRender(at: 0.8)
    let sheetBtn = try #require(host.layoutRect(forKey: "sheet-action-btn"))
    try await Self.tap(
      host,
      at: SIMD2(sheetBtn.x + sheetBtn.width * 0.5, sheetBtn.y + sheetBtn.height * 0.5 + 16),
      time: 0.8
    )
    #expect(model.sheetTapped == 1)
    model.showSheet = false

    model.showPopover = true
    _ = try await host.commitAndRender(at: 0.9)
    let popBtn = try #require(host.layoutRect(forKey: "popover-action-btn"))
    try await Self.tap(
      host,
      at: SIMD2(popBtn.x + popBtn.width * 0.5, popBtn.y + popBtn.height * 0.5),
      time: 0.9
    )
    #expect(model.popoverTapped == 1)

    // 5. Reduced motion: NavigationStack fade-only (dx == 0).
    let rmModel = Phase35ReviewModel()
    let rmHost = await SerenaAppHost.start(
      root: Blocker9NavAndPresentationsScene(model: rmModel).environment(\.reducedMotion, true),
      width: 320, height: 220
    )
    _ = try await rmHost.commitAndRender(at: 0.0)
    rmModel.navPath.append("rm-item")
    _ = try await rmHost.commitAndRender(at: 0.0)
    let rmDetailID = try #require(rmHost.nodeID(forKey: "nav-detail-root"))
    rmModel.navPath.removeLast()
    _ = try await rmHost.commitAndRender(at: 0.2)
    _ = try await rmHost.renderFrame(at: 0.25)
    let rmExiting = try #require(await rmHost.session.pipeline.presentedNode(for: rmDetailID))
    #expect(rmExiting.phase == .exiting)
    #expect(abs(rmExiting.transitionOffset.x) < 1e-6)
  }

  @Test("Blocker 10: drainMotionCompletions clears orphaned completions on RenderPipeline")
  @AppActor
  func drainMotionCompletionsClearsOrphanedPipelineEvents() async throws {
    let host = await SerenaAppHost.start(
      root: Box().frame(width: 40, height: 40).background(.white).id("orphan-box"),
      width: 100, height: 100
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Inject an orphaned completion directly on RenderPipeline with no host callback registered.
    let orphanCommit = host.session.buildCommit(
      root: NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(100), height: .points(100)),
        visual: NodeVisual(background: .white),
        motionSpec: MotionAnimationSpec(curve: .linear(duration: 0.1), completionToken: 999_999)
      ),
      viewport: SIMD2(100, 100),
      at: 0.0,
      commitCompletionTokens: [999_999]
    )
    _ = await host.session.pipeline.apply(orphanCommit)
    _ = try await host.session.pipeline.renderFrame(at: 0.2)
    #expect(await host.session.pipeline.hasPendingMotionCompletions == true)

    await host.drainMotionCompletions()
    #expect(await host.session.pipeline.hasPendingMotionCompletions == false)
  }
}
