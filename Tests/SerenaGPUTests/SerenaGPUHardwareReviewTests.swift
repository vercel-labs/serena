import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaGPU

@Suite("GPU hardware regressions")
struct SerenaGPUHardwareReviewTests {
  // MARK: - 1. WGPUStringBridge WGPU_STRLEN, All 6 Surface Variants & Oversized Bounds

  @Test("WGPUStringBridge decodes WGPU_STRLEN (-1), explicit lengths, empty, and nil pointers")
  func stringBridgeStrlenAndBounds() {
    #expect(
      WGPUStringBridge.decodeForTesting("Apple M4 Max", useStrlenSentinel: true) == "Apple M4 Max")
    #expect(WGPUStringBridge.decodeForTesting("Metal", useStrlenSentinel: false) == "Metal")
    #expect(WGPUStringBridge.decodeForTesting("", useStrlenSentinel: true) == "")
    #expect(WGPUStringBridge.decodeForTesting("", useStrlenSentinel: false) == "")
    #expect(WGPUStringBridge.decodeForTesting(nil, useStrlenSentinel: true) == "")
    #expect(WGPUStringBridge.decodeForTesting(nil, useStrlenSentinel: false) == "")
  }

  @Test(
    "All 6 NativeSurfaceDescriptor null handles & invalid texture/surface bounds reject safely",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func surfaceDescriptorsNullAndBoundsGuards() throws {
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 32, height: 32)
    let nullHandle = NativeSurfaceHandle(bitPattern: 0)
    let descriptors: [NativeSurfaceDescriptor] = [
      .metalLayer(nullHandle),
      .wayland(display: nullHandle, surface: nullHandle),
      .xlib(display: nullHandle, window: 0),
      .xcb(connection: nullHandle, window: 0),
      .win32(hinstance: nullHandle, hwnd: nullHandle),
      .androidNativeWindow(nullHandle),
    ]
    for desc in descriptors {
      #expect(throws: SerenaGPUError.self) {
        _ = try gpu.createSurfaceTarget(descriptor: desc, width: 64, height: 64)
      }
    }

    // Verify 0-size, negative, and oversized surface configure dimensions reject cleanly.
    let maxDim = gpu.adapterInfo.maxTextureDimension2D
    for (badW, badH) in [(0, 32), (32, 0), (-1, 16), (maxDim + 1, 16), (16, maxDim + 1)] {
      #expect(throws: SerenaGPUError.self) {
        try OwnedWebGPUSurface.validateDimensions(width: badW, height: badH, maxDim: maxDim)
      }
    }
    try OwnedWebGPUSurface.validateDimensions(width: 1, height: 1, maxDim: maxDim)
    try OwnedWebGPUSurface.validateDimensions(width: maxDim, height: maxDim, maxDim: maxDim)

    // Verify validateSwapchainFrames defaults to false (non-blocking 120 Hz) and toggles cleanly.
    #expect(gpu.validateSwapchainFrames == false)
    gpu.validateSwapchainFrames = true
    #expect(gpu.validateSwapchainFrames == true)
    gpu.validateSwapchainFrames = false

    // Verify registerImage / registerGlyphPage keep GPU and CPU indices aligned even on 0x0 input.
    let emptyImg = RGBA8Framebuffer(width: 0, height: 0)
    let validImg = HardwareTestEnv.makeTestImage(width: 8, height: 8)
    #expect(gpu.registerImage(emptyImg) == 0)
    #expect(gpu.registerImage(validImg) == 1)
    let emptyGlyph = GlyphPage(width: 0, height: 0, bytes: [])
    let validGlyph = HardwareTestEnv.makeTestGlyphPage(width: 32, height: 32)
    #expect(gpu.registerGlyphPage(emptyGlyph) == 0)
    #expect(gpu.registerGlyphPage(validGlyph) == 1)

    var ref = SerenaRefBackend(width: 32, height: 32, clearColor: gpu.clearColor)
    _ = ref.registerImage(emptyImg)
    _ = ref.registerImage(validImg)
    let inst = [
      GPUInstance(
        rect: SIMD4(4, 4, 24, 24), fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(1, PrimitiveKind.image.shaderValue, 0, 0), uv: SIMD4(0, 0, 8, 8)
      )
    ]
    let diff = try gpu.submitAndVerifyParity(
      against: &ref, globals: GlobalsUniform(viewport: SIMD2(32, 32)), instances: inst.span,
      channelTolerance: 2
    )
    #expect(diff.maxChannelDelta <= 2)
  }

  // MARK: - 2. Non-64-Multiple Viewports & Empty Instance Stream

  @Test(
    "Non-64-multiple viewports (1x1, 3x5, 63x1, 65x3) and empty instance list match SerenaRef",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func non64MultipleViewportsAndEmptyScene() throws {
    let clear = SIMD4<Float>(0.18, 0.32, 0.55, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 1, height: 1, clearColor: clear)
    var ref = SerenaRefBackend(width: 1, height: 1, clearColor: clear)

    let sizes = [(1, 1), (3, 5), (63, 1), (65, 3)]
    for (w, h) in sizes {
      let globals = GlobalsUniform(viewport: SIMD2(Float(w), Float(h)))
      ref.framebuffer = RGBA8Framebuffer(width: w, height: h)

      // Empty instance list: exact clear color parity!
      let emptyDiff = try gpu.submitAndVerifyParity(
        against: &ref, globals: globals, instances: Span<GPUInstance>(), channelTolerance: 1
      )
      #expect(gpu.framebuffer.width == w && gpu.framebuffer.height == h)
      #expect(
        emptyDiff.maxChannelDelta <= 1,
        "Empty \(w)x\(h) drift: maxDelta=\(emptyDiff.maxChannelDelta)"
      )

      // Single rect covering partial/full tiny viewport.
      let rect = [
        GPUInstance.roundedRect(
          rect: SIMD4(0, 0, Float(max(w - 1, 1)), Float(h)),
          radius: 0,
          fill: Color(red: 0.85, green: 0.45, blue: 0.15, alpha: 1.0)
        )
      ]
      let rectDiff = try gpu.submitAndVerifyParity(
        against: &ref, globals: globals, instances: rect.span, channelTolerance: 2
      )
      #expect(
        rectDiff.maxChannelDelta <= 2,
        "Rect \(w)x\(h) drift: maxDelta=\(rectDiff.maxChannelDelta)"
      )
    }
  }

  // MARK: - 3. Non-Finite clearColor & Primitive Sanitization

  @Test(
    "NaN/Inf clearColor and non-finite primitive inputs produce zero WGPU validation errors",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func nonFiniteClearColorAndPrimitiveSanitization() throws {
    let badClear = SIMD4<Float>(.nan, .infinity, -.infinity, .nan)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: 48, height: 48, clearColor: badClear)
    var ref = SerenaRefBackend(width: 48, height: 48, clearColor: badClear)

    let scene: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(8, 8, 32, 32), radius: 6,
        fill: Color(red: 0.4, green: 0.7, blue: 0.9, alpha: 1.0)
      ),
      // Non-finite glyph page index must not trap `clampedInt` or emit validation errors.
      GPUInstance(
        rect: SIMD4(4, 4, 16, 16), fill: Color.white.simd,
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, .nan, 1.0)
      ),
      GPUInstance(
        rect: SIMD4(4, 4, 16, 16), fill: Color.white.simd,
        params: SIMD4(.infinity, PrimitiveKind.image.shaderValue, 0, 0),
        uv: SIMD4(0, 0, 8, 8)
      ),
    ]
    let globals = GlobalsUniform(viewport: SIMD2(48, 48))
    let diff = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: scene.span, channelTolerance: 2
    )
    #expect(diff.maxChannelDelta <= 2)
  }

  // MARK: - 4. BackdropBlur Extremes (1x1, Small Sigma, Large Sigma, Multiple Splits)

  @Test(
    "BackdropBlur handles 1x1 viewport, small/large sigma, and multiple blurs per frame",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func backdropBlurExtremesAndMultipleSplits() throws {
    let clear = SIMD4<Float>(0.1, 0.2, 0.35, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 1, height: 1, clearColor: clear)
    var ref = SerenaRefBackend(width: 1, height: 1, clearColor: clear)

    // 1x1 viewport with BackdropBlur.
    let tinyBlur = [GPUInstance.backdropBlur(rect: SIMD4(0, 0, 1, 1), sigma: 8.0, opacity: 1.0)]
    let d1 = try gpu.submitAndVerifyParity(
      against: &ref, globals: GlobalsUniform(viewport: SIMD2(1, 1)), instances: tinyBlur.span,
      channelTolerance: 3
    )
    #expect(d1.maxChannelDelta <= 3)

    // Multi-blur scene: small sigma (0.5), medium sigma (6.0), and huge sigma (200.0).
    let w = 160
    let h = 120
    ref.framebuffer = RGBA8Framebuffer(width: w, height: h)
    let scene: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 80, 120), fill: Color(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)),
      GPUInstance.roundedRect(
        rect: SIMD4(80, 0, 80, 120), fill: Color(red: 0.2, green: 0.6, blue: 0.95, alpha: 1)),
      GPUInstance.backdropBlur(
        rect: SIMD4(10, 10, 40, 40), radii: SIMD4(repeating: 6), sigma: 0.5, opacity: 0.9),
      GPUInstance.roundedRect(
        rect: SIMD4(30, 30, 50, 50), radius: 8,
        fill: Color(red: 0.2, green: 0.9, blue: 0.3, alpha: 0.85)
      ),
      GPUInstance.backdropBlur(
        rect: SIMD4(56, 20, 48, 80), radii: SIMD4(repeating: 10), sigma: 200.0, opacity: 0.85),
    ]
    let dMulti = try gpu.submitAndVerifyParity(
      against: &ref, globals: GlobalsUniform(viewport: SIMD2(Float(w), Float(h))),
      instances: scene.span, channelTolerance: 3
    )
    #expect(dMulti.maxChannelDelta <= 3, "BackdropBlur extremes maxDelta=\(dMulti.maxChannelDelta)")
  }

  // MARK: - 5. Large-Sigma LayerBlur (sigma = 120) Energy Conservation

  @Test(
    "Large-sigma LayerBlur (sigma = 120) preserves unit energy with no dropped tail darkening",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func largeSigmaLayerBlurEnergyConservation() throws {
    let clear = SIMD4<Float>(0.0, 0.0, 0.0, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 32, height: 32, clearColor: clear)
    var ref = SerenaRefBackend(width: 32, height: 32, clearColor: clear)

    // Uniform white rect inside a sigma=120 blurred layer: radius clamps to 254 with unit sum so
    // center brightness conserves energy instead of darkening from dropped unnormalized tail taps.
    let scene: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 32, 32), opacity: 1.0, blurSigma: 120.0),
      GPUInstance.roundedRect(rect: SIMD4(0, 0, 32, 32), fill: .white),
      GPUInstance.layerEnd(),
    ]
    let globals = GlobalsUniform(viewport: SIMD2(32, 32))
    try gpu.submit(globals: globals, instances: scene.span)
    ref.submit(globals: globals, instances: scene.span)

    let gpuCenter = gpu.framebuffer.pixel(x: 16, y: 16)
    let refCenter = ref.framebuffer.pixel(x: 16, y: 16)
    let deltaR = abs(Int(gpuCenter.r) - Int(refCenter.r))
    #expect(
      deltaR <= 4, "Large-sigma LayerBlur center drift: gpu=\(gpuCenter.r) ref=\(refCenter.r)")
    #expect(gpuCenter.r >= refCenter.r - 4)
  }

  // MARK: - 6. LCD Dual-Source + Isolated/Additive Layers, Cache Eviction & Multi-Rect Damage

  @Test(
    "LCD dual-source variant cleanly composites isolated & additive layers without mismatch",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func lcdDualSourceWithIsolatedAndAdditiveLayers() throws {
    let clear = SIMD4<Float>(0.05, 0.07, 0.10, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 140, height: 100, clearColor: clear)
    let (outlines, squareRec, _) = HardwareTestEnv.makeOutlineStore()
    gpu.outlineStore = outlines

    // Trigger LCD dual-source promotion (outline glyph with border.w == 2.0) alongside both a
    // regular translucent layer AND an additive layer in the same frame!
    let scene: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(8, 8, 50, 40), opacity: 0.6),
      GPUInstance.roundedRect(
        rect: SIMD4(8, 8, 36, 36), radius: 6, fill: Color(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)
      ),
      GPUInstance.layerEnd(),
      GPUInstance.layerBegin(rect: SIMD4(68, 8, 50, 40), opacity: 0.8, blendMode: .plusLighter),
      GPUInstance.roundedRect(
        rect: SIMD4(68, 8, 36, 36), radius: 6,
        fill: Color(red: 0.2, green: 0.8, blue: 0.3, alpha: 1)
      ),
      GPUInstance.layerEnd(),
      GPUInstance(
        rect: SIMD4(20, 56, 28, 28), radii: SIMD4(24, 80, 1.8, 1.0), fill: Color.white.simd,
        border: SIMD4(Float(squareRec), 0, 0, 2.0),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
      ),
    ]
    let globals = GlobalsUniform(viewport: SIMD2(140, 100))
    try gpu.submit(globals: globals, instances: scene.span)
    if gpu.adapterInfo.supportsDualSourceBlending {
      #expect(gpu.shaderVariantState.activeVariant == .lcdDualSource)
    }
    // Confirm the layer pixels and glyph pixels rendered with zero validation errors.
    #expect(gpu.framebuffer.pixel(x: 20, y: 20).r > 100)
    #expect(gpu.framebuffer.pixel(x: 80, y: 20).g > 100)
    #expect(gpu.framebuffer.pixel(x: 34, y: 70).r > 200)
  }

  @Test(
    "Cached layer eviction (> 32 targets) re-renders cleanly & multi-rect partial damage matches",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func cachedLayerEvictionAndMultiRectPartialDamage() throws {
    let clear = SIMD4<Float>(0.05, 0.06, 0.08, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 240, height: 180, clearColor: clear)
    var ref = SerenaRefBackend(width: 240, height: 180, clearColor: clear)
    let globals = GlobalsUniform(viewport: SIMD2(240, 180))

    // Churn 36 distinct cached layer keys to exercise `pruneUnusedLayerTargets` eviction (> 32).
    for i in 0..<36 {
      let key = LayerCacheKey(nodeID: UInt64(i + 1), signature: UInt64(i + 100))
      let color = Color(
        red: Float((i * 37) % 100) / 100.0, green: 0.4, blue: 0.7, alpha: 1.0)
      let scene: [GPUInstance] = [
        GPUInstance.layerBegin(rect: SIMD4(10, 10, 48, 48), opacity: 0.9, cacheKey: key),
        GPUInstance.roundedRect(rect: SIMD4(10, 10, 48, 48), radius: 6, fill: color),
        GPUInstance.layerEnd(),
      ]
      let diff = try gpu.submitAndVerifyParity(
        against: &ref, globals: globals, instances: scene.span, channelTolerance: 2)
      #expect(diff.maxChannelDelta <= 2)
    }

    // Multi-rect (4 disjoint dirty rects) partial damage parity!
    var grid: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(10, 10, 30, 30), radius: 4, fill: Color(red: 1, green: 0, blue: 0, alpha: 1)),
      GPUInstance.roundedRect(
        rect: SIMD4(180, 10, 30, 30), radius: 4, fill: Color(red: 0, green: 1, blue: 0, alpha: 1)),
      GPUInstance.roundedRect(
        rect: SIMD4(10, 130, 30, 30), radius: 4, fill: Color(red: 0, green: 0, blue: 1, alpha: 1)),
      GPUInstance.roundedRect(
        rect: SIMD4(180, 130, 30, 30), radius: 4,
        fill: Color(red: 1, green: 1, blue: 0, alpha: 1)
      ),
    ]
    #expect(
      try gpu.submitAndVerifyParity(
        against: &ref, globals: globals, instances: grid.span, channelTolerance: 2
      ).maxChannelDelta <= 2
    )
    // Mutate all 4 corners to produce 4 disjoint partial-damage scissor rects!
    for i in grid.indices {
      grid[i].rect.x += 12
      grid[i].fill = Color(red: 0.2, green: 0.8, blue: 0.9, alpha: 1).simd
    }
    let multiDiff = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: grid.span, channelTolerance: 2)
    if case .partial(let rects) = gpu.lastFramePlan.keptDraw {
      #expect(rects.count == 4)
    } else {
      Issue.record("Expected 4-rect partial damage draw")
    }
    #expect(multiDiff.maxChannelDelta <= 2)
  }
}

@Suite("SerenaGPU Concurrency, ErrorSink & Polling Tests")
struct SerenaGPUConcurrencyTests {
  private static func assertSendable<T: ~Copyable & Sendable>(_: T.Type) {}

  @Test("DeviceErrorSink.drain preserves order, empty semantics, and concurrent append safety")
  func deviceErrorSinkDrainAndSendable() async {
    Self.assertSendable(DeviceErrorSink.self)
    Self.assertSendable(CallbackMutexBox<Int>.self)
    Self.assertSendable(WebGPUContext.self)
    Self.assertSendable(OwnedGPUBuffer.self)
    Self.assertSendable(OwnedGPUTexture.self)
    Self.assertSendable(OwnedBindGroup.self)

    let sink = DeviceErrorSink()
    #expect(sink.drain().isEmpty)
    #expect(sink.drain().isEmpty)

    sink.append("first")
    sink.append("second")
    sink.append("third")
    #expect(sink.drain() == ["first", "second", "third"])
    #expect(sink.drain().isEmpty)

    sink.append("fourth")
    #expect(sink.drain() == ["fourth"])
    #expect(sink.drain().isEmpty)

    await withTaskGroup(of: Void.self) { group in
      for idx in 0..<16 {
        group.addTask {
          sink.append("err-\(idx)")
        }
      }
    }
    let concurrent = sink.drain()
    #expect(concurrent.count == 16)
    #expect(Set(concurrent).count == 16)
    #expect(sink.drain().isEmpty)
  }

  @Test("WebGPUContext.pollUntilDone takes zero-sleep fast path and progressive backoff")
  func pollUntilDoneFastPathAndBackoff() {
    var polls = 0
    var sleeps: [Int] = []
    let immediate = WebGPUContext.pollUntilDone(
      maxIterations: 10,
      poll: { polls += 1 },
      sleep: { sleeps.append($0) },
      isDone: { true }
    )
    #expect(immediate)
    #expect(polls == 0)
    #expect(sleeps.isEmpty)

    polls = 0
    sleeps = []
    var ready = false
    let singlePoll = WebGPUContext.pollUntilDone(
      maxIterations: 10,
      poll: {
        polls += 1
        ready = true
      },
      sleep: { sleeps.append($0) },
      isDone: { ready }
    )
    #expect(singlePoll)
    #expect(polls == 1)
    #expect(sleeps.isEmpty)

    polls = 0
    sleeps = []
    let delayed = WebGPUContext.pollUntilDone(
      maxIterations: 40,
      poll: { polls += 1 },
      sleep: { sleeps.append($0) },
      isDone: { polls >= 30 }
    )
    #expect(delayed)
    #expect(polls == 30)
    #expect(sleeps.count == 29)
    #expect(sleeps[0..<8].allSatisfy { $0 == 50_000 })
    #expect(sleeps[8..<24].allSatisfy { $0 == 200_000 })
    #expect(sleeps[24..<29].allSatisfy { $0 == 1_000_000 })
  }

  @Test("WebGPUContext.pollUntilDone enforces iteration bounds and wakes with real backoff sleep")
  func pollUntilDoneBoundsAndAsyncWakeup() {
    var polls = 0
    var sleeps: [Int] = []
    let timedOut = WebGPUContext.pollUntilDone(
      maxIterations: 5,
      poll: { polls += 1 },
      sleep: { sleeps.append($0) },
      isDone: { false }
    )
    #expect(!timedOut)
    #expect(polls == 5)
    #expect(sleeps.count == 4)

    polls = 0
    sleeps = []
    #expect(
      !WebGPUContext.pollUntilDone(
        maxIterations: 0,
        poll: { polls += 1 },
        sleep: { sleeps.append($0) },
        isDone: { false }
      )
    )
    #expect(polls == 0)
    #expect(sleeps.isEmpty)

    let box = CallbackMutexBox(false)
    let deadline = ContinuousClock.now + .milliseconds(3)
    var realPolls = 0
    let realCompleted = WebGPUContext.pollUntilDone(
      maxIterations: 2_000,
      poll: {
        realPolls += 1
        if ContinuousClock.now >= deadline {
          box.update { $0 = true }
        }
      },
      sleep: WebGPUContext.sleepNanoseconds,
      isDone: { box.snapshot() }
    )
    #expect(realCompleted)
    #expect(realPolls >= 2)
    #expect(ContinuousClock.now >= deadline)
  }
}
