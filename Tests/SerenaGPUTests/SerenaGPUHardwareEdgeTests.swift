import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaGPU Real WebGPU Lifecycle, Advanced Layers & Contracts")
struct SerenaGPUHardwareEdgeTests {
  @Test(
    "Multi-frame lifecycle: resize, partial damage parity, steady skip & CPU fallback",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func multiFrameLifecycleAndPartialDamage() throws {
    let clear = SIMD4<Float>(0.08, 0.10, 0.14, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: 160, height: 120, clearColor: clear)
    var ref = SerenaRefBackend(width: 160, height: 120, clearColor: clear)

    var scene: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(12, 12, 48, 36), radius: 8,
        fill: Color(red: 0.9, green: 0.3, blue: 0.3, alpha: 1.0)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(96, 60, 44, 40), radius: 10,
        fill: Color(red: 0.2, green: 0.8, blue: 0.4, alpha: 1.0)
      ),
    ]
    let g1 = GlobalsUniform(viewport: SIMD2(160, 120))
    let d1 = try gpu.submitAndVerifyParity(
      against: &ref, globals: g1, instances: scene.span, channelTolerance: 2)
    #expect(d1.maxChannelDelta <= 2)
    #expect(gpu.lastFramePlan.keptDraw == .whole(reason: .firstFrame))

    // Steady-state skip preserves framebuffer.
    try gpu.submit(globals: g1, instances: scene.span)
    #expect(gpu.lastFramePlan.skippedRedraw)
    #expect(gpu.verifyParity(against: &ref, channelTolerance: 2).maxChannelDelta <= 2)

    // Partial-damage GPU frame matches full SerenaRef redraw.
    scene[0].rect.x = 24
    scene[0].fill = Color(red: 0.3, green: 0.6, blue: 1.0, alpha: 1.0).simd
    let d3 = try gpu.submitAndVerifyParity(
      against: &ref, globals: g1, instances: scene.span, channelTolerance: 2)
    #expect(!gpu.lastFramePlan.keptDraw.isWhole)
    #expect(d3.maxChannelDelta <= 2)

    // Resize -> zero-area -> recover.
    let g2 = GlobalsUniform(viewport: SIMD2(200, 150))
    ref.framebuffer = RGBA8Framebuffer(width: 200, height: 150)
    #expect(
      try gpu.submitAndVerifyParity(
        against: &ref, globals: g2, instances: scene.span, channelTolerance: 2
      ).maxChannelDelta <= 2
    )
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(0, 150)), instances: scene.span)
    #expect(gpu.framebuffer.width == 0 && gpu.framebuffer.height == 150)
    #expect(
      try gpu.submitAndVerifyParity(
        against: &ref, globals: g2, instances: scene.span, channelTolerance: 2
      ).maxChannelDelta <= 2
    )

    // Custom Swift outlineEvaluator falls back gracefully to CPU oracle.
    gpu.outlineEvaluator = { _, _ in 0.75 }
    ref.outlineEvaluator = { _, _ in 0.75 }
    let evalScene = [
      GPUInstance(
        rect: SIMD4(10, 10, 24, 24), radii: SIMD4(10, 34, 1.0, 1.0), fill: Color.white.simd,
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
      )
    ]
    let d7 = try gpu.submitAndVerifyParity(
      against: &ref, globals: g2, instances: evalScene.span, channelTolerance: 0)
    #expect(d7.maxChannelDelta == 0)
  }

  @Test(
    "Additive layers, hole cutouts, nested layers, and cached VRAM layers match SerenaRef",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func advancedLayerModesAndCacheReuse() throws {
    let clear = SIMD4<Float>(0.05, 0.05, 0.07, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: 200, height: 140, clearColor: clear)
    var ref = SerenaRefBackend(width: 200, height: 140, clearColor: clear)

    let cacheKey = LayerCacheKey(nodeID: 77, signature: 1_001)
    let scene: [GPUInstance] = [
      // Additive layer summing red + green -> yellow, saturated at 1.0.
      GPUInstance.layerBegin(rect: SIMD4(10, 10, 64, 52), opacity: 0.9, blendMode: .plusLighter),
      GPUInstance.roundedRect(
        rect: SIMD4(10, 10, 44, 44), radius: 6,
        fill: Color(red: 0.8, green: 0.0, blue: 0.0, alpha: 1)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(26, 18, 44, 44), radius: 6,
        fill: Color(red: 0.5, green: 0.9, blue: 0.0, alpha: 1)
      ),
      GPUInstance.layerEnd(),
      // Layer with circular cutout hole.
      GPUInstance.layerBegin(
        rect: SIMD4(90, 10, 64, 52), opacity: 0.85, cutoutHole: SIMD4(122, 36, 10, 14)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(90, 10, 64, 52), radius: 8,
        fill: Color(red: 0.2, green: 0.7, blue: 1.0, alpha: 1.0)
      ),
      GPUInstance.layerEnd(),
      // Cached layer with nested isolated child.
      GPUInstance.layerBegin(rect: SIMD4(12, 74, 140, 56), opacity: 1.0, cacheKey: cacheKey),
      GPUInstance.roundedRect(
        rect: SIMD4(12, 74, 140, 56), radius: 8,
        fill: Color(red: 0.25, green: 0.25, blue: 0.35, alpha: 1.0)
      ),
      GPUInstance.layerBegin(rect: SIMD4(24, 82, 80, 36), opacity: 0.6),
      GPUInstance.roundedRect(
        rect: SIMD4(24, 82, 50, 36), radius: 4,
        fill: Color(red: 1.0, green: 0.4, blue: 0.1, alpha: 1)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(54, 82, 50, 36), radius: 4,
        fill: Color(red: 0.2, green: 0.4, blue: 1.0, alpha: 1)
      ),
      GPUInstance.layerEnd(),
      GPUInstance.layerEnd(),
    ]

    let globals = GlobalsUniform(viewport: SIMD2(200, 140))
    let d1 = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: scene.span, channelTolerance: 3)
    #expect(d1.maxChannelDelta <= 3)

    // Frame 2: change an unrelated root rect so cached layer hits `.cached` VRAM path!
    let scene2 =
      scene + [
        GPUInstance.roundedRect(
          rect: SIMD4(168, 74, 24, 48), radius: 4,
          fill: Color(red: 0.9, green: 0.8, blue: 0.2, alpha: 1.0)
        )
      ]
    let d2 = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: scene2.span, channelTolerance: 3)
    #expect(d2.maxChannelDelta <= 3)
    #expect(gpu.lastFramePlan.layerPlan.scopes[2].isCached)

    let resized = GlobalsUniform(viewport: SIMD2(201, 140))
    ref.framebuffer = RGBA8Framebuffer(width: 201, height: 140)
    for invalidate in [false, true] {
      if invalidate { gpu.invalidateDamage() }
      let diff = try gpu.submitAndVerifyParity(
        against: &ref, globals: resized, instances: scene2.span, channelTolerance: 3)
      #expect(diff.maxChannelDelta <= 3)
      #expect(gpu.lastFramePlan.layerPlan.scopes[2].disposition.isRender)
      #expect(gpu.lastFramePlan.layerPlan.scopes[3].disposition.isRender)
    }
  }

  @Test(
    "Translating a cached layer reveals its initially offscreen nested content",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func translatedCachedLayerPreservesNestedContent() throws {
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 128, height: 64, clearColor: .zero)
    var ref = SerenaRefBackend(width: 128, height: 64, clearColor: .zero)
    let globals = GlobalsUniform(viewport: SIMD2(128, 64))
    let key = LayerCacheKey(nodeID: 97, signature: 1)
    for x: Float in [96, 0] {
      let parent = SIMD4<Float>(x, 0, 128, 64)
      let child = SIMD4<Float>(x + 64, 8, 48, 48)
      let scene: [GPUInstance] = [
        .layerBegin(rect: parent, cacheKey: key),
        .roundedRect(rect: parent, fill: .black),
        .layerBegin(rect: child, opacity: 0.75),
        .roundedRect(rect: child, fill: .white),
        .layerEnd(), .layerEnd(),
      ]
      let diff = try gpu.submitAndVerifyParity(
        against: &ref, globals: globals, instances: scene.span, channelTolerance: 2)
      #expect(diff.maxChannelDelta <= 2)
      if x == 96 {
        #expect(gpu.lastFramePlan.layerPlan.scopes[1].disposition.isRender)
      } else {
        #expect(gpu.lastFramePlan.layerPlan.scopes[0].isCached)
        #expect(gpu.lastSubmitTimings.layerPassCount == 0)
        #expect(gpu.framebuffer.pixel(x: 84, y: 24).r > 180)
      }
    }
  }

  @Test(
    "Pinned Windfoil pipelines execute on real GPU and match SerenaRef",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func pinnedPipelinesHardwareParity() throws {
    let clear = SIMD4<Float>(0.04, 0.06, 0.09, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: 200, height: 140, clearColor: clear)
    var ref = SerenaRefBackend(width: 200, height: 140, clearColor: clear)

    let (outlines, squareRec, _) = HardwareTestEnv.makeOutlineStore()
    gpu.outlineStore = outlines
    ref.outlineStore = outlines

    var pinnedScene: [GPUInstance] = []
    for k in 0..<10 {
      pinnedScene.append(
        GPUInstance.shadow(
          rect: SIMD4(Float(k) * 18 + 6, 10, 14, 14), radius: 3,
          color: Color(red: 0, green: 0, blue: 0, alpha: 0.4), sigma: 2.0
        ))
    }
    for k in 0..<10 {
      pinnedScene.append(
        GPUInstance.roundedRect(
          rect: SIMD4(Float(k) * 18 + 6, 10, 14, 14), radius: 3,
          fill: Color(red: Float(k) * 0.08 + 0.15, green: 0.5, blue: 0.8, alpha: 1.0)
        ))
    }
    for k in 0..<10 {
      pinnedScene.append(
        GPUInstance(
          rect: SIMD4(Float(k) * 18 + 6, 36, 16, 16),
          radii: SIMD4(Float(k) * 18 + 8, 50, 1.0, 1.0),
          fill: Color.white.simd, border: SIMD4(Float(squareRec), 0, 0, 0),
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
        ))
    }
    let globals = GlobalsUniform(viewport: SIMD2(200, 140))
    let dPinned = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: pinnedScene.span, channelTolerance: 2)
    #expect(gpu.shaderVariantState.activeVariant == .windfoil)
    // The three specialized draws are followed by one presentation blit.
    #expect(gpu.lastSubmitTimings.drawCallCount == 4)
    #expect(dPinned.maxChannelDelta <= 2)
  }

  @Test(
    "Multi-page glyph/image atlases and srgbBlend mode match SerenaRef on real GPU",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func multiPageAtlasesAndSRGBBlendParity() throws {
    let clear = SIMD4<Float>(0.04, 0.06, 0.09, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: 200, height: 140, clearColor: clear)
    var ref = SerenaRefBackend(width: 200, height: 140, clearColor: clear)

    let g0 = HardwareTestEnv.makeTestGlyphPage(width: 32, height: 32, radius: 5.5)
    let g1 = HardwareTestEnv.makeTestGlyphPage(width: 32, height: 32, radius: 7.5)
    let gp0 = gpu.registerGlyphPage(g0)
    let gp1 = gpu.registerGlyphPage(g1)
    #expect(gp0 == ref.registerGlyphPage(g0) && gp1 == ref.registerGlyphPage(g1))

    let i0 = HardwareTestEnv.makeTestImage(width: 16, height: 16, seed: 0)
    let i1 = HardwareTestEnv.makeTestImage(width: 16, height: 16, seed: 90)
    let ip0 = gpu.registerImage(i0)
    let ip1 = gpu.registerImage(i1)
    #expect(ip0 == ref.registerImage(i0) && ip1 == ref.registerImage(i1))

    let multiPageScene: [GPUInstance] = [
      GPUInstance(
        rect: SIMD4(10, 70, 20, 20), fill: Color.white.simd,
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(gp0), 1.0), uv: SIMD4(4, 4, 0, 0)
      ),
      GPUInstance(
        rect: SIMD4(40, 70, 20, 20), fill: Color(red: 1, green: 0.8, blue: 0.2, alpha: 1).simd,
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(gp1), 1.0), uv: SIMD4(4, 4, 0, 0)
      ),
      GPUInstance(
        rect: SIMD4(80, 70, 40, 40), radii: SIMD4(repeating: 4), fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(Float(ip0), PrimitiveKind.image.shaderValue, 0, 0), uv: SIMD4(0, 0, 16, 16)
      ),
      GPUInstance(
        rect: SIMD4(130, 70, 40, 40), radii: SIMD4(repeating: 4), fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(Float(ip1), PrimitiveKind.image.shaderValue, 0, 0), uv: SIMD4(0, 0, 16, 16)
      ),
    ]
    let globals = GlobalsUniform(viewport: SIMD2(200, 140))
    let dMulti = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: multiPageScene.span, channelTolerance: 2)
    #expect(dMulti.maxChannelDelta <= 2)

    let srgbGlobals = GlobalsUniform(viewport: SIMD2(200, 140), flags: SIMD4(1.0, 0, 0, 0))
    let dSRGB = try gpu.submitAndVerifyParity(
      against: &ref, globals: srgbGlobals, instances: multiPageScene.span, channelTolerance: 2)
    #expect(dSRGB.maxChannelDelta <= 2)
  }

  @Test("Reference-only execution mode rejects hardware-only shader and surface calls")
  func referenceOnlyRejectsHardwareCalls() throws {
    let refOnly = try SerenaGPUBackend(width: 32, height: 32, executionMode: .referenceOnly)
    #expect(refOnly.isUsingHardwareGPU == false)
    #expect(refOnly.activeAdapterInfo == nil)
    #expect(throws: SerenaGPUError.self) {
      _ = try refOnly.validateAllWGSLShaders()
    }
    #expect(throws: SerenaGPUError.self) {
      _ = try refOnly.createSurfaceTarget(
        descriptor: .metalLayer(NativeSurfaceHandle(bitPattern: 0)), width: 32, height: 32
      )
    }
  }

  @Test(
    "Repeated GPU lifecycle teardown & CWebGPU-free surface error contracts",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func teardownCyclesAndSurfaceContracts() throws {
    // Repeated create -> render -> destroy cycles on real GPU verify deterministic teardown.
    let scene = [GPUInstance.roundedRect(rect: SIMD4(4, 4, 24, 24), radius: 6, fill: .white)]
    let globals = GlobalsUniform(viewport: SIMD2(32, 32))
    for _ in 0..<4 {
      let gpu = try HardwareTestEnv.makeHardwareBackend(width: 32, height: 32)
      try gpu.submit(globals: globals, instances: scene.span)
      #expect(gpu.framebuffer.pixel(x: 16, y: 16) == .white)
      // Null native surface handle fails safely with `.surfaceError` without crashing.
      #expect(throws: SerenaGPUError.self) {
        _ = try gpu.createSurfaceTarget(
          descriptor: .metalLayer(NativeSurfaceHandle(bitPattern: 0)), width: 32, height: 32
        )
      }
    }
  }
}
