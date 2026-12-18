import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaGPU Review Regression Tests")
struct SerenaGPURegressionTests {
  // MARK: - Blocker 1: KIND_LAYER_END WGSL Guard

  @Test("Blocker 1: uberBaseWGSL collapses KIND_LAYER_END in base_vs and discards it in fs")
  func layerEndSentinelWGSLGuard() {
    let uber = ShadersWGSL.uberBaseWGSL
    #expect(uber.contains("let is_sentinel = kind == KIND_LAYER_END || kind > 11.5;"))
    #expect(uber.contains("if (kind == KIND_LAYER_END || kind > 11.5) { discard; }"))
    #expect(ShaderABIValidator.validateAll().isValid)
  }

  // MARK: - Blocker 2: DamagePlanner Ghosting, Image Grow & Rotated Glyphs

  @Test(
    "Blocker 2: DamagePlanner avoids ghosting after hazard removal and fixes image/glyph bounds")
  func damagePlannerHazardRemovalAndBounds() {
    var planner = DamagePlanner()
    let viewport = SIMD2<Float>(400, 300)
    let clear = SIMD4<Float>(0, 0, 0, 1)
    let plain = [GPUInstance.roundedRect(rect: SIMD4(20, 20, 40, 40), fill: .white)]

    // Blurred layer on frame 1 -> removing it on frame 2 must force `.whole(.blurredLayerPresent)`.
    let blurred: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(10, 10, 80, 80), opacity: 1.0, blurSigma: 8.0),
      GPUInstance.roundedRect(rect: SIMD4(15, 15, 70, 70), fill: .white),
      GPUInstance.layerEnd(),
    ]
    #expect(
      planner.plan(viewport: viewport, clearColor: clear, instances: blurred.span)
        == .whole(reason: .firstFrame)
    )
    #expect(
      planner.plan(viewport: viewport, clearColor: clear, instances: plain.span)
        == .whole(reason: .blurredLayerPresent)
    )
    // Frame 3: subsequent clean change resumes partial damage.
    var movedPlain = plain
    movedPlain[0].rect.x = 30
    if case .partial(let rects) = planner.plan(
      viewport: viewport, clearColor: clear, instances: movedPlain.span)
    {
      #expect(rects.count == 1)
    } else {
      Issue.record("Expected partial damage after clean baseline")
    }

    // Image flags in `params.z` (e.g. 15.0) must NOT bloat dirty rect by 2 * 15 = 30 px.
    let img1 = [
      GPUInstance(
        rect: SIMD4(100, 100, 20, 20),
        fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(0, PrimitiveKind.image.shaderValue, 15.0, 0)
      )
    ]
    var img2 = img1
    img2[0].fill.w = 0.5
    var imgPlanner = DamagePlanner()
    _ = imgPlanner.plan(viewport: viewport, clearColor: clear, instances: img1.span)
    if case .partial(let rects) = imgPlanner.plan(
      viewport: viewport, clearColor: clear, instances: img2.span)
    {
      #expect(rects.count == 1)
      #expect(rects[0].x0 == 97 && rects[0].x1 == 123)
      #expect(rects[0].y0 == 97 && rects[0].y1 == 123)
    } else {
      Issue.record("Expected tight partial rect for image with params.z flags")
    }

    // Rotated glyph (wide 40x10 rotated 90 deg) must expand vertical dirty bounds past
    // y in [100, 110].
    let rotGlyph1 = [
      GPUInstance(
        rect: SIMD4(100, 100, 40, 10),
        fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(Float.pi * 0.5, PrimitiveKind.glyph.shaderValue, 0, 1)
      )
    ]
    var rotGlyph2 = rotGlyph1
    rotGlyph2[0].fill.w = 0.5
    var glyphPlanner = DamagePlanner()
    _ = glyphPlanner.plan(viewport: viewport, clearColor: clear, instances: rotGlyph1.span)
    if case .partial(let rects) = glyphPlanner.plan(
      viewport: viewport, clearColor: clear, instances: rotGlyph2.span)
    {
      #expect(rects.count == 1)
      #expect(rects[0].y0 <= 85 && rects[0].y1 >= 125)
    } else {
      Issue.record("Expected expanded partial rect for rotated glyph")
    }
  }

  // MARK: - Blocker 3: splitTime & Outline Invalidation

  @Test("Blocker 3: SerenaGPUBackend forces redraw for splitTime and outline changes")
  func backendSplitTimeAndOutlineInvalidation() throws {
    let globals1 = GlobalsUniform(viewport: SIMD2(64, 64), splitTime: SIMD2(1.0, 0.0))
    let globals2 = GlobalsUniform(viewport: SIMD2(64, 64), splitTime: SIMD2(1.0, 0.016))
    let scene = [GPUInstance.roundedRect(rect: SIMD4(8, 8, 24, 24), fill: .white)]

    let gpu = SerenaGPUBackend(width: 64, height: 64, clearColor: .zero, preferNativeWebGPU: false)
    try gpu.submit(globals: globals1, instances: scene.span)

    // Changing splitTime triggers redraw.
    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(!gpu.lastFramePlan.skippedRedraw)

    // Identical frame now skips cleanly.
    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(gpu.lastFramePlan.skippedRedraw)

    // Mutating outlineStore or outlineEvaluator invalidates damage immediately.
    gpu.outlineStore = WindfoilOutlineStore()
    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(!gpu.lastFramePlan.skippedRedraw)
    #expect(gpu.lastFramePlan.keptDraw == .whole(reason: .invalidated))

    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(gpu.lastFramePlan.skippedRedraw)

    gpu.outlineEvaluator = { _, _ in 1.0 }
    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(!gpu.lastFramePlan.skippedRedraw)
    #expect(gpu.lastFramePlan.keptDraw == .whole(reason: .invalidated))
  }

  // MARK: - Blockers 4 & 5: TextureRowPadding Overflow & Bounds Guards

  @Test("Blockers 4 & 5: TextureRowPadding guards overflow and invalid bounds without trapping")
  func textureRowPaddingOverflowAndBoundsGuards() {
    let five: [UInt8] = [1, 2, 3, 4, 5]
    #expect(TextureRowPadding.paddedRowBytes(width: Int.max, bytesPerPixel: 4) == 0)
    #expect(TextureRowPadding.paddedRowBytes(width: -4, bytesPerPixel: 4) == 0)
    #expect(TextureRowPadding.paddedRowBytes(width: 4, bytesPerPixel: 0) == 0)
    #expect(
      TextureRowPadding.unpadRows(five, rowBytes: Int.max, height: 2, paddedRow: Int.max).isEmpty)
    #expect(TextureRowPadding.unpadRows(five, rowBytes: 8, height: 1, paddedRow: 4).isEmpty)
    #expect(TextureRowPadding.unpadRows(five, rowBytes: 0, height: 1, paddedRow: 256).isEmpty)
  }

}

@Suite("SerenaGPU Boundary & Pass-Encoding Regression Tests")
struct SerenaGPUBoundaryRegressionTests {
  // MARK: - Blocker 6: LayerPlanner Cache-Hit Invariants & Oversized Spare Preservation

  @Test(
    "Blocker 6: LayerPlanner guards cache-hit opacity/ancestor/size and oversized spare parking")
  func layerPlannerCacheAndOversizedSpareGuards() {
    var planner = LayerPlanner()
    let viewport = SIMD2<Float>(1024, 1024)
    let key = LayerCacheKey(nodeID: 42, signature: 1)

    // Frame 1: populate 128x128 cached layer.
    let small: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 128, 128), opacity: 1.0, cacheKey: key),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 126, 126), fill: .white),
      GPUInstance.layerEnd(),
    ]
    _ = planner.plan(instances: small.span, viewport: viewport)

    // Frame 2: same key at opacity 0.0 -> must be `.skip`, NOT `.cached`!
    let transparent: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 128, 128), opacity: 0.0, cacheKey: key),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 126, 126), fill: .white),
      GPUInstance.layerEnd(),
    ]
    let pTransparent = planner.plan(instances: transparent.span, viewport: viewport)
    #expect(pTransparent.scopes[0].disposition == .skip)

    // Frame 3: same key inside a transparent parent -> must be `.skip`, NOT `.cached`!
    let underZeroParent: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 200, 200), opacity: 0.0),
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 128, 128), opacity: 1.0, cacheKey: key),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 126, 126), fill: .white),
      GPUInstance.layerEnd(),
      GPUInstance.layerEnd(),
    ]
    let pUnderZero = planner.plan(instances: underZeroParent.span, viewport: viewport)
    #expect(pUnderZero.scopes[0].disposition == .skip)
    #expect(pUnderZero.scopes[1].disposition == .skip)

    // Frame 4: same key grown to 256x256 -> retained 128x128 target is too small, must `.render`!
    let grown: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 256, 256), opacity: 1.0, cacheKey: key),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 254, 254), fill: .white),
      GPUInstance.layerEnd(),
    ]
    let pGrown = planner.plan(instances: grown.span, viewport: viewport)
    if case .render = pGrown.scopes[0].disposition {
      // Expected fresh render.
    } else {
      Issue.record("Expected grown cache key to miss undersized retained target")
    }

    // Oversized spare guard: 1 MiB spare budget preserves existing 512 KiB spare when a 2 MiB
    // target parks.
    var tightSpare = LayerPlanner(spareBudgetBytes: 1024 * 1024)
    let smallLayer: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 256, 256), opacity: 0.5),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 254, 254), fill: .white),
      GPUInstance.layerEnd(),
    ]
    let bigLayer: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 512, 512), opacity: 0.5),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 510, 510), fill: .white),
      GPUInstance.layerEnd(),
    ]
    _ = tightSpare.plan(instances: smallLayer.span, viewport: viewport)
    let parkedSmall = tightSpare.plan(instances: Span<GPUInstance>(), viewport: viewport)
    #expect(parkedSmall.spareBytes == 512 * 1024)
    _ = tightSpare.plan(instances: bigLayer.span, viewport: viewport)
    let afterBigClosed = tightSpare.plan(instances: Span<GPUInstance>(), viewport: viewport)
    #expect(afterBigClosed.spareBytes == 512 * 1024)
  }

  @Test("Damage and layer planners clamp extreme coordinates safely")
  func boundaryInputGuards() {
    // Huge finite coordinates must not trap DamagePlanner or LayerPlanner float->Int conversions.
    var dmg = DamagePlanner()
    let huge = [GPUInstance.roundedRect(rect: SIMD4(1e20, 1e20, 1e20, 1e20), fill: .white)]
    _ = dmg.plan(viewport: SIMD2(1e20, 1e20), clearColor: SIMD4(0, 0, 0, 1), instances: huge.span)
    var lp = LayerPlanner()
    _ = lp.plan(instances: huge.span, viewport: SIMD2(1e20, 1e20))
  }

  // MARK: - Blocker 8: SerenaGPUBackend Pass Encoding, Pinned Gate, Zero-Area & Resize

  @Test(
    "Blocker 8: PinnedSpanPlanner and LayerPlanner gate pinned runs, splits, and resize/0-area"
  )
  func backendPassEncodingPinnedGateAndResize() throws {
    let rect = GPUInstance.roundedRect(rect: SIMD4(10, 10, 40, 40), fill: .white)
    let gpu = SerenaGPUBackend(
      width: 100, height: 100, clearColor: .zero, preferNativeWebGPU: false)

    // Classic variant must NOT use pinned Windfoil pipelines (4 vs 5 bindings).
    let tenRects = Array(repeating: rect, count: 10)
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(100, 100)), instances: tenRects.span)
    #expect(gpu.shaderVariantState.activeVariant == .classic)
    func selectedPipelines() -> [PrimitiveKind?] {
      var selected: [PrimitiveKind?] = []
      PinnedSpanPlanner.forEachDraw(
        instances: tenRects.span, range: tenRects.indices,
        pinnedAvailable: gpu.shaderVariantState.activeVariant == .windfoil
      ) { _, kind in selected.append(kind) }
      return selected
    }
    #expect(selectedPipelines() == [nil])

    // Windfoil can specialize a homogeneous draw.
    let windfoilTrigger = [
      GPUInstance(
        rect: SIMD4(0, 0, 10, 10), radii: SIMD4(0, 10, 1, 1), fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1))
    ]
    try gpu.submit(
      globals: GlobalsUniform(viewport: SIMD2(100, 100)), instances: windfoilTrigger.span)
    #expect(gpu.shaderVariantState.activeVariant == .windfoil)
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(100, 100)), instances: tenRects.span)
    #expect(selectedPipelines() == [.rect])

    // Isolated `.render`, `.skip`, and root `BackdropBlur` split are recorded in layerPlan.
    let layered: [GPUInstance] = [
      rect,  // 0: root before render layer
      GPUInstance.layerBegin(rect: SIMD4(10, 10, 40, 40), opacity: 0.5),  // 1: render composite
      rect,  // 2: child (layer pass only!)
      rect,  // 3: child (layer pass only!)
      GPUInstance.layerEnd(),  // 4
      GPUInstance.layerBegin(rect: SIMD4(10, 10, 40, 40), opacity: 0.0),  // 5: skip!
      rect,  // 6: skipped child
      GPUInstance.layerEnd(),  // 7
      GPUInstance.backdropBlur(rect: SIMD4(0, 0, 50, 50), sigma: 4),  // 8: split marker
      rect,  // 9: root after split
    ]
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(100, 100)), instances: layered.span)
    let scopes = gpu.lastFramePlan.layerPlan.scopes
    #expect(scopes.count == 2)
    #expect(scopes[0].disposition.isRender)
    #expect(scopes[0].beginIndex == 1 && scopes[0].endIndex == 4)
    #expect(scopes[1].disposition == .skip)
    #expect(gpu.lastFramePlan.layerPlan.splits.map(\.instanceIndex) == [8])

    // Viewport resize updates framebuffer dimensions; zero-area viewport skips instance staging.
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(180, 90)), instances: tenRects.span)
    #expect(gpu.framebuffer.width == 180 && gpu.framebuffer.height == 90)
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(0, 90)), instances: tenRects.span)
    #expect(gpu.framebuffer.width == 0 && gpu.framebuffer.height == 90)
    #expect(gpu.lastFramePlan.stagedBytes == 32)
    #expect(gpu.lastSubmitTimings.drawCallCount == 0)
  }
}
