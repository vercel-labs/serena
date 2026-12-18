import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaGPU Row Padding, Layers, Damage & End-to-End Parity")
struct SerenaGPUPipelineTests {
  // MARK: - TextureRowPadding

  @Test("TextureRowPadding aligns texture rows to 256 bytes and unpads readback buffers")
  func textureRowPaddingAlignmentAndUnpad() {
    #expect(TextureRowPadding.paddedRowBytes(width: 0, bytesPerPixel: 4) == 0)
    #expect(TextureRowPadding.paddedRowBytes(width: 1, bytesPerPixel: 4) == 256)
    #expect(TextureRowPadding.paddedRowBytes(width: 64, bytesPerPixel: 4) == 256)
    #expect(TextureRowPadding.paddedRowBytes(width: 65, bytesPerPixel: 4) == 512)

    let width = 3
    let height = 2
    let rowBytes = width * 4
    let paddedRow = TextureRowPadding.paddedRowBytes(width: width, bytesPerPixel: 4)
    #expect(paddedRow == TextureRowPadding.rowAlignment)

    let texels: [UInt8] = [
      10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255,
      11, 21, 31, 255, 41, 51, 61, 255, 71, 81, 91, 255,
    ]
    var padded = [UInt8](repeating: 0xEE, count: paddedRow * height)
    for row in 0..<height {
      let src = row * rowBytes
      let dst = row * paddedRow
      padded.replaceSubrange(dst..<(dst + rowBytes), with: texels[src..<(src + rowBytes)])
    }
    let unpadded = TextureRowPadding.unpadRows(
      padded, rowBytes: rowBytes, height: height, paddedRow: paddedRow)
    #expect(unpadded == texels)
  }

  // MARK: - LayerPlanner

  @Test("LayerPlanner balances nested scopes, records pass splits, and handles inline/skip/render")
  func layerPlannerNestedScopesAndSplits() {
    var planner = LayerPlanner()
    let instances: [GPUInstance] = [
      // Scope 0: opaque axis-aligned scissor clip -> `.inline`.
      GPUInstance.layerBegin(
        rect: SIMD4(0, 0, 200, 200),
        opacity: 1.0,
        clip: SIMD4(0, 0, 200, 200)
      ),
      GPUInstance.roundedRect(rect: SIMD4(10, 10, 80, 60), fill: .white),
      // Scope 1 (nested): translucent -> `.render`.
      GPUInstance.layerBegin(rect: SIMD4(20, 20, 100, 80), opacity: 0.5),
      GPUInstance.backdropBlur(rect: SIMD4(25, 25, 40, 40), sigma: 6.0),
      GPUInstance.roundedRect(
        rect: SIMD4(20, 20, 100, 80), fill: Color(red: 1, green: 0, blue: 0, alpha: 1)),
      GPUInstance.layerEnd(),
      // Scope 2 (nested): 0 opacity -> `.skip`.
      GPUInstance.layerBegin(rect: SIMD4(10, 10, 40, 40), opacity: 0.0),
      GPUInstance.roundedRect(
        rect: SIMD4(10, 10, 40, 40), fill: Color(red: 0, green: 0, blue: 1, alpha: 1)),
      GPUInstance.layerEnd(),
      GPUInstance.layerEnd(),
      // Root effect split.
      GPUInstance.effectSlot(rect: SIMD4(0, 0, 64, 64), needsBackdrop: true),
    ]

    let plan = planner.plan(instances: instances.span, viewport: SIMD2(400, 300))
    #expect(!plan.hasUnbalancedScopes)
    #expect(plan.scopes.count == 3)
    #expect(plan.scopes[0].disposition == .inline)
    #expect(plan.scopes[0].parentIndex == nil)
    #expect(plan.scopes[1].parentIndex == 0)
    #expect(plan.scopes[1].depth == 1)
    if case .render(_, let targetID, _) = plan.scopes[1].disposition {
      #expect(targetID == 1)
    } else {
      Issue.record("Expected nested translucent scope to render offscreen")
    }
    #expect(plan.scopes[2].disposition == .skip)
    #expect(plan.splits.count == 2)
    #expect(
      plan.splits[0]
        == PassSplitMarker(instanceIndex: 3, kind: .backdropBlur, enclosingLayerIndex: 1))
    #expect(
      plan.splits[1] == PassSplitMarker(instanceIndex: 10, kind: .effect, enclosingLayerIndex: nil))
  }

  @Test("LayerPlanner enforces 64 MiB LRU cache budget and 32 MiB spare pool reuse")
  func layerPlannerCacheLRUAndSparePooling() {
    var planner = LayerPlanner()
    let viewport = SIMD2<Float>(4096, 4096)

    func cachedLayer(nodeID: UInt64, sig: UInt64, size: Float) -> [GPUInstance] {
      [
        GPUInstance.layerBegin(
          rect: SIMD4(0, 0, size, size),
          opacity: 1.0,
          cacheKey: LayerCacheKey(nodeID: nodeID, signature: sig)
        ),
        GPUInstance.roundedRect(rect: SIMD4(1, 1, size - 2, size - 2), fill: .white),
        GPUInstance.layerEnd(),
      ]
    }

    // 2048 x 2048 Rgba16Float = 32 MiB each!
    let k1 = cachedLayer(nodeID: 1, sig: 100, size: 2048)
    let k2 = cachedLayer(nodeID: 2, sig: 200, size: 2048)
    let k3 = cachedLayer(nodeID: 3, sig: 300, size: 2048)

    // Frame 1: render k1 (32 MiB).
    let p1 = planner.plan(instances: k1.span, viewport: viewport)
    #expect(p1.targetAllocationsThisFrame == 1)
    guard case .render(_, let id1, _) = p1.scopes[0].disposition else {
      Issue.record("Expected k1 to render on frame 1")
      return
    }

    // Frame 2: same k1 -> cache hit (.cached), 0 allocations!
    let p2 = planner.plan(instances: k1.span, viewport: viewport)
    #expect(p2.targetAllocationsThisFrame == 0)
    #expect(
      p2.scopes[0].disposition
        == .cached(
          rect: SIMD4(0, 0, 2048, 2048), targetID: id1,
          cache: LayerCacheKey(nodeID: 1, signature: 100)
        ))

    // Frame 3: switch to k2 (32 MiB); k1 stays retained (32 MiB) -> total 64 MiB fits budget.
    let p3 = planner.plan(instances: k2.span, viewport: viewport)
    #expect(p3.retainedBytes == 32 * 1024 * 1024)

    // Frame 4: switch to k3 (32 MiB); total would be 96 MiB > 64 MiB -> LRU evicts k1, keeps k2!
    let p4 = planner.plan(instances: k3.span, viewport: viewport)
    #expect(p4.retainedBytes <= LayerPlanner.defaultCacheBudgetBytes)
    #expect(planner.retained.count == 1)
    #expect(planner.retained[0].cacheKey?.nodeID == 2)

    // Spare pool test: uncached 16 MiB layers park into spare (32 MiB cap) and reuse without alloc.
    var sparePlanner = LayerPlanner()
    let menu: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 2048, 1024), opacity: 0.8),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 2046, 1022), fill: .white),
      GPUInstance.layerEnd(),
    ]
    let open1 = sparePlanner.plan(instances: menu.span, viewport: viewport)
    #expect(open1.targetAllocationsThisFrame == 1)
    let closed = sparePlanner.plan(instances: Span<GPUInstance>(), viewport: viewport)
    #expect(closed.spareBytes == 16 * 1024 * 1024)
    let reopen = sparePlanner.plan(instances: menu.span, viewport: viewport)
    #expect(reopen.targetAllocationsThisFrame == 0)
    #expect(reopen.spareBytes == 0)

    // Opening three 16 MiB isolated layers (48 MiB) then closing caps `spare` at <= 32 MiB.
    let threeMenus = menu + menu + menu
    _ = sparePlanner.plan(instances: threeMenus.span, viewport: viewport)
    let closedThree = sparePlanner.plan(instances: Span<GPUInstance>(), viewport: viewport)
    #expect(closedThree.spareBytes <= LayerPlanner.defaultSpareBudgetBytes)
    #expect(closedThree.spareBytes == 32 * 1024 * 1024)
  }

  // MARK: - DamagePlanner

  @Test("DamagePlanner skips unchanged frames, coalesces <= 4 dirty rects, and falls back to whole")
  func damagePlannerCoalescingAndFallbacks() {
    var planner = DamagePlanner()
    let viewport = SIMD2<Float>(800, 600)
    let clear = SIMD4<Float>(0, 0, 0, 1)

    let base: [GPUInstance] = (0..<8).map { i in
      GPUInstance.roundedRect(
        rect: SIMD4(Float(i) * 90 + 10, Float((i % 4) * 140 + 10), 30, 30),
        fill: .white
      )
    }

    // Frame 1: first frame -> `.whole(.firstFrame)`.
    #expect(
      planner.plan(viewport: viewport, clearColor: clear, instances: base.span)
        == .whole(reason: .firstFrame)
    )

    // Frame 2: identical -> `.partial([])` (0-rect skip!).
    let skipped = planner.plan(viewport: viewport, clearColor: clear, instances: base.span)
    #expect(skipped == .partial([]))
    #expect(skipped.isNoOpSkip)

    // Frame 3: mutate all 8 widely-spaced instances -> coalesced to <= 4 dirty rects!
    var mutated = base
    for i in mutated.indices {
      mutated[i].fill = Color(red: 1, green: 0, blue: 0, alpha: 1).simd
    }
    let partial = planner.plan(viewport: viewport, clearColor: clear, instances: mutated.span)
    if case .partial(let rects) = partial {
      #expect(!rects.isEmpty && rects.count <= DamagePlanner.maxRects)
      let culled = DamagePlanner.cullInstances(
        instances: mutated.span, to: rects, viewport: viewport)
      #expect(culled.count == rects.count)
      #expect(culled.allSatisfy { !$0.isEmpty })
    } else {
      Issue.record("Expected partial draw with <= 4 coalesced rects")
    }

    // Viewport resize invalidates to `.whole(.viewportChanged)`.
    #expect(
      planner.plan(viewport: SIMD2(1024, 768), clearColor: clear, instances: mutated.span)
        == .whole(reason: .viewportChanged)
    )

    // BackdropBlur, Effect, Turned layers, and invalidation force `.whole`.
    let withBlur = mutated + [GPUInstance.backdropBlur(rect: SIMD4(0, 0, 80, 80), sigma: 4)]
    #expect(
      planner.plan(viewport: SIMD2(1024, 768), clearColor: clear, instances: withBlur.span)
        == .whole(reason: .backdropBlurPresent)
    )

    let withEffect = mutated + [GPUInstance.effectSlot(rect: SIMD4(0, 0, 60, 60))]
    #expect(
      planner.plan(viewport: SIMD2(1024, 768), clearColor: clear, instances: withEffect.span)
        == .whole(reason: .effectSlotPresent)
    )

    let withTurned =
      mutated + [
        GPUInstance.layerBegin(rect: SIMD4(10, 10, 50, 50), rotation: 0.4, pivot: SIMD2(35, 35)),
        GPUInstance.roundedRect(
          rect: SIMD4(10, 10, 50, 50), fill: Color(red: 0, green: 0, blue: 1, alpha: 1)),
        GPUInstance.layerEnd(),
      ]
    #expect(
      planner.plan(viewport: SIMD2(1024, 768), clearColor: clear, instances: withTurned.span)
        == .whole(reason: .turnedLayerPresent)
    )

    planner.invalidate()
    #expect(
      planner.plan(viewport: SIMD2(1024, 768), clearColor: clear, instances: mutated.span)
        == .whole(reason: .invalidated)
    )
  }
}

@Suite("SerenaGPU Backend Parity & Resource Limits")
struct SerenaGPUBackendParityTests {
  @Test("LayerPlanner hides unbalanced scopes and skips children covered by cached ancestors")
  func layerPlannerUnbalancedAndCoveredScopes() {
    var planner = LayerPlanner()
    let unbalanced: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 100, 100), opacity: 0.5),
      GPUInstance.roundedRect(rect: SIMD4(0, 0, 100, 100), fill: .white),
    ]
    let p1 = planner.plan(instances: unbalanced.span, viewport: SIMD2(200, 200))
    #expect(p1.hasUnbalancedScopes)
    #expect(p1.scopes.count == 1)
    #expect(p1.scopes[0].disposition == .skip)

    let nestedCached: [GPUInstance] = [
      GPUInstance.layerBegin(
        rect: SIMD4(0, 0, 128, 128), opacity: 1.0, cacheKey: LayerCacheKey(nodeID: 7, signature: 1)
      ),
      GPUInstance.layerBegin(rect: SIMD4(10, 10, 64, 64), opacity: 0.5),
      GPUInstance.roundedRect(rect: SIMD4(10, 10, 64, 64), fill: .white),
      GPUInstance.layerEnd(),
      GPUInstance.layerEnd(),
    ]
    _ = planner.plan(instances: nestedCached.span, viewport: SIMD2(256, 256))
    let hitPlan = planner.plan(instances: nestedCached.span, viewport: SIMD2(256, 256))
    if case .cached = hitPlan.scopes[0].disposition {
      #expect(hitPlan.scopes[1].disposition == .skip)
    } else {
      Issue.record("Expected parent scope cache hit")
    }
  }

  @Test(
    "SerenaGPUBackend achieves 0-drift SerenaRef parity"
  )
  func backendEndToEndSubmissionAndZeroDriftParity() throws {
    let clear = SIMD4<Float>(0.05, 0.07, 0.10, 1.0)
    let globals = GlobalsUniform(viewport: SIMD2(160, 120))
    let gpu = SerenaGPUBackend(
      width: 160, height: 120, clearColor: clear, preferNativeWebGPU: false)
    var ref = SerenaRefBackend(width: 160, height: 120, clearColor: clear)

    let (outlines, scene) = Self.makeParityScene()
    gpu.outlineStore = outlines
    ref.outlineStore = outlines

    let diff = try gpu.submitAndVerifyParity(against: &ref, globals: globals, instances: scene.span)
    #expect(diff.maxChannelDelta == 0)
    #expect(diff.mismatchedPixels == 0)
    #expect(diff.psnr == .infinity)
    #expect(gpu.verifyParity(against: &ref).maxChannelDelta == 0)

    #expect(gpu.adapterInfo.backendKind == .softwareReference)
    #expect(gpu.shaderVariantState.activeVariant == .windfoil)
    #expect(gpu.lastFramePlan.frameIndex == 1)
    #expect(gpu.lastFramePlan.layerPlan.scopes.filter(\.disposition.isRender).count == 1)
    #expect(gpu.lastFramePlan.stagedBytes == 32 + scene.count * 128)
    #expect(!gpu.lastFramePlan.skippedRedraw)

    try gpu.submit(globals: globals, instances: scene.span)
    #expect(gpu.lastFramePlan.skippedRedraw)
    #expect(gpu.lastFramePlan.keptDraw == .partial([]))
    #expect(gpu.lastFramePlan.stagedBytes == 32)
    #expect(gpu.verifyParity(against: &ref).maxChannelDelta == 0)
  }

  @Test("SerenaGPUBackend validates viewport errors and promotes LCD subpixel glyphs with 0 drift")
  func backendInvalidViewportAndLCDPromotion() throws {
    let clear = SIMD4<Float>(0.05, 0.07, 0.10, 1.0)
    let globals = GlobalsUniform(viewport: SIMD2(160, 120))
    let gpu = SerenaGPUBackend(
      width: 160, height: 120, clearColor: clear, preferNativeWebGPU: false)
    var ref = SerenaRefBackend(width: 160, height: 120, clearColor: clear)

    #expect(throws: SerenaGPUError.invalidViewport(width: -1, height: 100)) {
      try gpu.submit(
        globals: GlobalsUniform(viewport: SIMD2(-1, 100)), instances: Span<GPUInstance>())
    }

    var (outlines, lcdScene) = Self.makeParityScene()
    gpu.outlineStore = outlines
    ref.outlineStore = outlines
    lcdScene[lcdScene.count - 1].border.w = 2.0
    let diffLCD = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: lcdScene.span)
    #expect(diffLCD.maxChannelDelta == 0)
    #expect(gpu.shaderVariantState.activeVariant == .lcdDualSource)
  }

  @Test(
    "SerenaGPUBackend conforms to RenderPipelineBackend and registers with RenderBackendRegistry")
  func renderPipelineBackendRegistration() throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    defer { RenderBackendRegistry.reset() }
    #expect(RenderBackendRegistry.hasRegisteredFactory)
    let created = RenderBackendRegistry.makeBackend(
      width: 32, height: 32, clearColor: .zero, preferNativeGPU: false
    )
    #expect(created != nil)
    if let backend = created {
      let globals = GlobalsUniform(viewport: SIMD2(32, 32))
      let instances = [GPUInstance.roundedRect(rect: SIMD4(4, 4, 24, 24), fill: .white)]
      try backend.submit(globals: globals, instances: instances.span)
      #expect(backend.framebuffer.pixel(x: 16, y: 16) == .white)
    }
  }

  private static func makeParityScene() -> (WindfoilOutlineStore, [GPUInstance]) {
    var outlines = WindfoilOutlineStore()
    let recID = outlines.register([
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(5, 0), p2: SIMD2(10, 0)),
      QuadraticOutlinePiece(p0: SIMD2(10, 0), p1: SIMD2(10, 5), p2: SIMD2(10, 10)),
      QuadraticOutlinePiece(p0: SIMD2(10, 10), p1: SIMD2(5, 10), p2: SIMD2(0, 10)),
      QuadraticOutlinePiece(p0: SIMD2(0, 10), p1: SIMD2(0, 5), p2: SIMD2(0, 0)),
    ])
    let scene: [GPUInstance] = [
      GPUInstance.shadow(
        rect: SIMD4(16, 16, 128, 88), radius: 14,
        color: Color(red: 0, green: 0, blue: 0, alpha: 0.45),
        sigma: 6
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(16, 16, 128, 88),
        radius: -14,
        fill: Color(red: 0.14, green: 0.18, blue: 0.28, alpha: 1.0),
        border: Color(red: 0.35, green: 0.55, blue: 0.95, alpha: 1.0),
        borderWidth: 2
      ),
      GPUInstance.layerBegin(rect: SIMD4(28, 28, 60, 40), opacity: 0.65),
      GPUInstance.roundedRect(
        rect: SIMD4(28, 28, 44, 30), radius: 6, fill: Color(red: 1, green: 0, blue: 0, alpha: 1)),
      GPUInstance.roundedRect(
        rect: SIMD4(44, 38, 44, 30), radius: 6, fill: Color(red: 0, green: 0, blue: 1, alpha: 1)),
      GPUInstance.layerEnd(),
      GPUInstance(
        rect: SIMD4(100, 40, 24, 24),
        radii: SIMD4(104, 60, 1.5, 1.0),
        fill: Color.white.simd,
        border: SIMD4(Float(recID), 0, 0, 0),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
      ),
    ]
    return (outlines, scene)
  }
}
