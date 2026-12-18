import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@Suite("Expressive Effects ABI & WebGPU vs SerenaRef Parity")
struct EffectsParityTests {
  private func renderWebGPUAndRef(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = SIMD4(0.04, 0.05, 0.08, 1.0),
    instances: [GPUInstance],
    payloads: [GPUEffectPayload], members: [SIMD4<Float>] = [],
    registry: EffectRegistry? = nil
  ) throws -> (gpu: RGBA8Framebuffer, ref: RGBA8Framebuffer, diff: PixelDiff) {
    let frame = EffectFrame(payloads)
    if !members.isEmpty {
      let written = frame.writeUniforms(members.span, at: 0)
      try #require(written)
    }
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let gpu = try SerenaGPUBackend(
      width: width,
      height: height,
      clearColor: clearColor,
      executionMode: .hardwareOnly,
      backendPreference: .wgpu
    )
    gpu.effectRegistry = registry
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clearColor)
    ref.effectRegistry = registry
    try gpu.submit(globals: globals, instances: instances.span, effects: frame)
    ref.submit(globals: globals, instances: instances.span, effects: frame)
    let diff = PixelDiff.compare(gpu.framebuffer, ref.framebuffer, channelTolerance: 2)
    return (gpu.framebuffer, ref.framebuffer, diff)
  }

  @Test("ShaderABIValidator verifies 256-byte GPUEffectPayload + 80-byte EffectPassUniform ABI")
  func shaderABIEffectPayloadLayout() {
    let report = ShaderABIValidator.validateAll()
    #expect(report.isValid, "ShaderABIValidator failures: \(report.failures)")
    #expect(MemoryLayout<GPUEffectPayload>.size == 256)
    #expect(MemoryLayout<GPUEffectPayload>.stride == 256)
    #expect(MemoryLayout<GPUEffectPayload>.alignment == 16)
    #expect(MemoryLayout<EffectPassUniform>.size == 80)
    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(MemoryLayout<GlobalsUniform>.size == 32)
  }

  private func makeBuiltInEffectPayloads() -> [GPUEffectPayload] {
    [
      GPUEffectPayload(
        rect: SIMD4(8, 8, 56, 48), radii: SIMD4(repeating: -12), kind: .meshGradient,
        time: 1.25, intensity: 0.18, opacity: 1.0, params: SIMD4(1.0, 0.0, -1.0, -1.0),
        color0: Color.red.simd, color1: Color.blue.simd,
        color2: Color.green.simd, color3: Color.yellow.simd
      ),
      GPUEffectPayload(
        rect: SIMD4(80, 14, 44, 36), radii: SIMD4(repeating: 10), kind: .glow,
        style: GlowStyle.soft.rawValue, intensity: 1.0, radius: 10.0, opacity: 1.0,
        color0: Color.cyan.simd
      ),
      GPUEffectPayload(
        rect: SIMD4(144, 14, 44, 36), radii: SIMD4(repeating: 10), kind: .glow,
        style: GlowStyle.neon.rawValue, intensity: 1.0, radius: 10.0, opacity: 1.0,
        color0: Color.pink.simd
      ),
      GPUEffectPayload(
        rect: SIMD4(204, 14, 44, 36), radii: SIMD4(repeating: 10), kind: .glow,
        style: GlowStyle.aura.rawValue, time: 0.8, intensity: 1.0, radius: 10.0, opacity: 1.0,
        color0: Color.purple.simd, color1: Color.teal.simd
      ),
      GPUEffectPayload(
        rect: SIMD4(16, 78, 36, 36), radii: SIMD4(repeating: 18), kind: .pulse,
        style: PulseStyle.radar.rawValue, time: 0.35, intensity: 1.0, radius: 16.0, opacity: 1.0,
        params: SIMD4(1.0, 0.0, -1.0, -1.0), color0: Color.mint.simd
      ),
      GPUEffectPayload(
        rect: SIMD4(76, 78, 36, 36), radii: SIMD4(repeating: 18), kind: .pulse,
        style: PulseStyle.breathe.rawValue, time: 0.4, intensity: 1.0, radius: 14.0, opacity: 1.0,
        params: SIMD4(1.0, 0.0, -1.0, -1.0), color0: Color.orange.simd
      ),
      GPUEffectPayload(
        rect: SIMD4(136, 78, 36, 36), radii: SIMD4(repeating: 18), kind: .pulse,
        style: PulseStyle.ripple.rawValue, time: 0.22, intensity: 1.0, radius: 16.0, opacity: 1.0,
        params: SIMD4(1.0, 0.0, -1.0, -1.0), color0: Color.blue.simd
      ),
      GPUEffectPayload(
        rect: SIMD4(192, 74, 56, 22), radii: SIMD4(repeating: 6), kind: .grain,
        time: 0.5, intensity: 0.45, opacity: 1.0, color0: Color.white.simd
      ),
      GPUEffectPayload(
        rect: SIMD4(192, 102, 56, 20), radii: SIMD4(repeating: 6), kind: .shimmer,
        time: 0.45, intensity: 0.85, radius: 0.3, opacity: 1.0,
        params: SIMD4(1.0, 0.45, -1.0, -1.0), color0: Color.white.simd
      ),
      GPUEffectPayload(
        rect: SIMD4(8, 134, 240, 40), radii: SIMD4(repeating: 6), kind: .audioBars,
        style: 16, intensity: 1.0, opacity: 1.0, params: SIMD4(0.3, 0.0, -1.0, -1.0),
        color0: Color.cyan.simd, color1: Color.purple.simd,
        bars0: SIMD4(0.2, 0.5, 0.8, 1.0), bars1: SIMD4(0.7, 0.4, 0.9, 0.6),
        bars2: SIMD4(0.3, 0.85, 0.55, 0.95), bars3: SIMD4(0.65, 0.35, 0.75, 0.25)
      ),
    ]
  }

  @Test(
    "WebGPU validates effect WGSL and matches SerenaRef on all built-in effects",
    .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired)
  )
  func builtInEffectsWebGPUParity() throws {
    let gpuCheck = try SerenaGPUBackend(
      width: 64, height: 64, executionMode: .hardwareOnly, backendPreference: .wgpu
    )
    let validated = try gpuCheck.validateAllWGSLShaders()
    #expect(validated.contains("effect"))

    let payloads = makeBuiltInEffectPayloads()
    let instances = payloads.enumerated().map { idx, p in
      GPUInstance.effect(payloadIndex: idx, payload: p)
    }

    let (gpuFB, _, diff) = try renderWebGPUAndRef(
      width: 260, height: 184, instances: instances, payloads: payloads
    )
    #expect(diff.maxChannelDelta <= 2, "WebGPU vs Ref maxChannelDelta=\(diff.maxChannelDelta)")
    #expect(diff.mismatchedPixels == 0)
    #expect(gpuFB.pixel(x: 36, y: 32) != gpuFB.pixel(x: 0, y: 0))
    #expect(gpuFB.pixel(x: 60, y: 154) != gpuFB.pixel(x: 0, y: 0))
  }

  @Test(
    "Physical LiquidGlass: Snell refraction, pointer specular, smin smooth-union & WebGPU parity",
    .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired)
  )
  func liquidGlassPhysicalAndSmoothUnionWebGPUParity() throws {
    let stripes = makeBackdropStripes()
    let glassTint = Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16).simd
    let pillA = SIMD4<Float>(30, 32, 86, 64)
    let pillB = SIMD4<Float>(130, 32, 86, 64)
    // Gap between pillA (ends x=116) and pillB (starts x=130) is 14px -> midpoint x=123.
    // Smooth union k=44 -> smin(7, 7, 44) = 7 - 11 = -4 < 0 -> smooth liquid glass bridge!
    let glassPayload = GPUEffectPayload(
      rect: SIMD4(30, 32, 186, 64),
      radii: SIMD4(repeating: -28),
      kind: .liquidGlass,
      phase: .backdrop,
      style: GlassVisualStyle.regular.rawValue,
      intensity: 1.0,
      radius: 8.0,
      opacity: 1.0,
      params: SIMD4(16.0, 44.0, 0.25, 0.35),
      color0: glassTint,
      color1: Color.white.simd
    )
    let members = [pillA, glassPayload.radii, glassTint, pillB, glassPayload.radii, glassTint]
    let instances = stripes + [GPUInstance.effect(payloadIndex: 0, payload: glassPayload)]
    let (gpuFB, _, diff) = try renderWebGPUAndRef(
      width: 256, height: 128, instances: instances, payloads: [glassPayload], members: members
    )
    #expect(
      diff.maxChannelDelta <= 2,
      "LiquidGlass WebGPU vs Ref maxChannelDelta=\(diff.maxChannelDelta)"
    )

    // Render raw backdrop without glass to prove refraction, Fresnel rim, and smin bridge.
    let (rawBg, _, _) = try renderWebGPUAndRef(
      width: 256, height: 128, instances: stripes, payloads: []
    )
    // 1. Midpoint inside the 14px gap (x=123, y=64) MUST be modified by the smin liquid bridge!
    #expect(gpuFB.pixel(x: 123, y: 64) != rawBg.pixel(x: 123, y: 64))
    // 2. Curved bevel rim pixel (x=33, y=64) shows refraction + Fresnel highlight vs raw stripe.
    let rimPx = gpuFB.pixel(x: 33, y: 64)
    let rawRimPx = rawBg.pixel(x: 33, y: 64)
    #expect(rimPx != rawRimPx)

    // 3. Moving pointer UV shifts the interactive specular reflection!
    var movedPayload = glassPayload
    movedPayload.params.z = 0.85
    movedPayload.params.w = 0.75
    let movedInstances = stripes + [GPUInstance.effect(payloadIndex: 0, payload: movedPayload)]
    let (movedFB, _, movedDiff) = try renderWebGPUAndRef(
      width: 256, height: 128, instances: movedInstances, payloads: [movedPayload], members: members
    )
    #expect(movedDiff.maxChannelDelta <= 2)
    #expect(movedFB.bytes != gpuFB.bytes)
  }

  @Test(
    "Custom ShaderEffect (.draw) and LayerEffect (.backdrop) hooks execute on WebGPU + SerenaRef",
    .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired)
  )
  func customShaderAndLayerEffectHooksWebGPU() throws {
    let registry = EffectRegistry()
    let drawID = registry.register(
      name: "test-checker-draw",
      phase: .draw,
      wgslFunction: """
        fn eval_custom_effect(
          p: vec2<f32>, uv: vec2<f32>, payload: EffectPayload,
          backdrop: vec4<f32>, blurred: vec4<f32>
        ) -> vec4<f32> {
          return mix(payload.color0, payload.color1, uv.y);
        }
        """,
      cpuEvaluator: { pt, site, _, _, _, _ in
        let v = min(max((pt.y - site.rect.y) / max(site.rect.w, 1e-4), 0.0), 1.0)
        return site.color0 + (site.color1 - site.color0) * v
      }
    )
    let layerID = registry.register(
      name: "test-invert-backdrop",
      phase: .backdrop,
      wgslFunction: """
        fn eval_custom_effect(
          p: vec2<f32>, uv: vec2<f32>, payload: EffectPayload,
          backdrop: vec4<f32>, blurred: vec4<f32>
        ) -> vec4<f32> {
          let inv = max(vec3<f32>(backdrop.a) - backdrop.rgb, vec3<f32>(0.0));
          return vec4<f32>(inv, backdrop.a);
        }
        """,
      cpuEvaluator: { pt, _, sampleBg, _, _, _ in
        let bg = sampleBg(pt)
        return SIMD4(max(bg.w - bg.x, 0.0), max(bg.w - bg.y, 0.0), max(bg.w - bg.z, 0.0), bg.w)
      }
    )

    let drawPayload = GPUEffectPayload(
      rect: SIMD4(8, 8, 48, 48), radii: SIMD4(repeating: 6),
      kind: .custom, phase: .draw, customShaderID: drawID,
      opacity: 1.0, color0: Color.red.simd, color1: Color.blue.simd
    )
    let layerPayload = GPUEffectPayload(
      rect: SIMD4(68, 8, 48, 48), radii: SIMD4(repeating: 6),
      kind: .custom, phase: .backdrop, customShaderID: layerID, opacity: 1.0
    )
    let instances = [
      GPUInstance.roundedRect(
        rect: SIMD4(64, 4, 56, 56), fill: Color(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0)
      ),
      GPUInstance.effect(payloadIndex: 0, payload: drawPayload),
      GPUInstance.effect(payloadIndex: 1, payload: layerPayload),
    ]
    let (gpuFB, _, diff) = try renderWebGPUAndRef(
      width: 128, height: 64, instances: instances,
      payloads: [drawPayload, layerPayload], registry: registry
    )
    #expect(diff.maxChannelDelta <= 2, "Custom hook WebGPU vs Ref delta=\(diff.maxChannelDelta)")
    // Inverted green backdrop should have high red & blue, low green.
    let invPx = gpuFB.pixel(x: 92, y: 32)
    #expect(invPx.r > 200 && invPx.b > 200 && invPx.g < 40)
  }

  @Test(
    "WebGPU adversarial effects never trap/NaN and match SerenaRef parity",
    .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired)
  )
  func webGPUAdversarialEffectsParity() throws {
    let glassInfK = GPUEffectPayload(
      rect: SIMD4(8, 8, 48, 36), radii: SIMD4(repeating: -14),
      kind: .liquidGlass, phase: .backdrop, intensity: 1.0, radius: 6.0,
      opacity: 1.0, params: SIMD4(10.0, .infinity, 0.5, 0.5),
      color0: Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.2).simd,
      color1: Color.white.simd
    )
    let badRect = GPUEffectPayload(
      rect: SIMD4(Float.nan, 0, Float.infinity, 10), kind: .meshGradient, opacity: 1.0,
      color0: Color.red.simd, color1: Color.blue.simd
    )
    let hugeGrain = GPUEffectPayload(
      rect: SIMD4(8, 52, 40, 24), radii: SIMD4(repeating: 4),
      kind: .grain, time: 1e38, intensity: 0.8, opacity: 1.0, color0: Color.white.simd
    )
    let barsMax = GPUEffectPayload(
      rect: SIMD4(56, 52, 64, 24), kind: .audioBars, style: UInt32.max,
      opacity: 1.0, color0: Color.cyan.simd, color1: Color.purple.simd,
      bars0: SIMD4(0.3, 0.6, 0.9, 0.5), bars1: SIMD4(0.8, 0.4, 0.7, 0.2),
      bars2: SIMD4(0.5, 0.9, 0.6, 0.4), bars3: SIMD4(0.7, 0.3, 0.8, 0.5)
    )
    var slotHuge = GPUInstance.effect(payloadIndex: 0, payload: glassInfK)
    slotHuge.params.x = 1e30
    var slotNeg = GPUInstance.effect(payloadIndex: 0, payload: glassInfK)
    slotNeg.params.x = -1.0
    var slotNaN = GPUInstance.effect(payloadIndex: 0, payload: glassInfK)
    slotNaN.params.x = Float.nan

    let instances = [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 128, 84), fill: Color(red: 0.2, green: 0.4, blue: 0.7, alpha: 1.0)
      ),
      slotHuge, slotNeg, slotNaN,
      GPUInstance.effect(payloadIndex: 0, payload: glassInfK),
      GPUInstance.effect(payloadIndex: 1, payload: badRect),
      GPUInstance.effect(payloadIndex: 2, payload: hugeGrain),
      GPUInstance.effect(payloadIndex: 3, payload: barsMax),
    ]
    let (_, _, diff) = try renderWebGPUAndRef(
      width: 128, height: 84, instances: instances,
      payloads: [glassInfK, badRect, hugeGrain, barsMax]
    )
    #expect(diff.maxChannelDelta <= 2, "WebGPU adversarial delta=\(diff.maxChannelDelta)")
  }

  @Test(
    "Broken custom WGSL falls back cleanly to built-in pipeline and memoizes",
    .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired)
  )
  func webGPUBrokenCustomShaderFallbackAndMemoization() throws {
    let registry = EffectRegistry()
    let brokenID = registry.register(
      name: "broken-wgsl-shader",
      phase: .draw,
      wgslFunction: "fn broken_invalid_wgsl( ??? -> @@@"
    )
    let gpu = try SerenaGPUBackend(
      width: 64, height: 64,
      executionMode: .hardwareOnly,
      backendPreference: .wgpu
    )
    gpu.clearColor = SIMD4(0, 0, 0, 1)
    gpu.effectRegistry = registry

    let payload = GPUEffectPayload(
      rect: SIMD4(8, 8, 48, 48), radii: SIMD4(repeating: 6),
      kind: .custom, phase: .draw, customShaderID: brokenID,
      intensity: 1.0, opacity: 1.0, color0: Color.red.simd, color1: Color.blue.simd
    )
    let instances = [GPUInstance.effect(payloadIndex: 0, payload: payload)]
    let globals = GlobalsUniform(viewport: SIMD2(64, 64))

    try gpu.submit(globals: globals, instances: instances.span, effects: [payload])
    let fb1 = gpu.framebuffer
    #expect(gpu.failedCustomEffectCount == 1)
    #expect(fb1.pixel(x: 32, y: 32).r > 50 || fb1.pixel(x: 32, y: 32).b > 50)

    // Subsequent frames reuse the memoized failure without throwing or growing the set.
    try gpu.submit(globals: globals, instances: instances.span, effects: [payload])
    let fb2 = gpu.framebuffer
    #expect(gpu.failedCustomEffectCount == 1)
    #expect(fb2.bytes == fb1.bytes)
  }
}

extension EffectsParityTests {
  private func makeBackdropStripes() -> [GPUInstance] {
    [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 64, 128), fill: Color.srgb(red: 0.92, green: 0.18, blue: 0.22, alpha: 1.0)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(64, 0, 64, 128),
        fill: Color.srgb(red: 0.14, green: 0.78, blue: 0.36, alpha: 1.0)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(128, 0, 64, 128),
        fill: Color.srgb(red: 0.16, green: 0.42, blue: 0.96, alpha: 1.0)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(192, 0, 64, 128),
        fill: Color.srgb(red: 0.95, green: 0.78, blue: 0.14, alpha: 1.0)
      ),
    ]
  }
}

extension EffectsParityTests {
  @Test(
    "WebGPU preserves the clear lens and adaptive tinted shadow during materialization",
    .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired)
  )
  func clearAndTintedGlassWebGPUParity() throws {
    let clear = GPUEffectPayload(
      rect: SIMD4(32, 12, 192, 40), radii: SIMD4(repeating: 20), kind: .liquidGlass,
      phase: .backdrop, style: GlassVisualStyle.clear.rawValue, intensity: 1.35, radius: 10,
      params: SIMD4(14, 0, 0.125, 0.5), color0: Color.white.opacity(0.045).simd,
      color1: Color.white.simd)
    let tinted = GPUEffectPayload(
      rect: SIMD4(32, 68, 192, 40), radii: SIMD4(repeating: 20), kind: .liquidGlass,
      phase: .backdrop, style: GlassVisualStyle.tinted.rawValue, intensity: 0.6, radius: 18,
      params: SIMD4(14, 0, -1, -1), color0: Color.blue.opacity(0.42).simd,
      color1: Color.white.simd, shadowColor: SIMD4(0, 0, 0, 0.2), shadowParams: SIMD4(0, 2, 8, 0))
    let instances =
      makeBackdropStripes()
      + [.effect(payloadIndex: 0, payload: clear), .effect(payloadIndex: 1, payload: tinted)]
    let (frame, _, diff) = try renderWebGPUAndRef(
      width: 256, height: 128, instances: instances, payloads: [clear, tinted])
    #expect(diff.maxChannelDelta <= 2)
    #expect(frame.pixel(x: 90, y: 88).b > frame.pixel(x: 90, y: 32).b)
  }

  @Test(
    "WebGPU applies the eighth member’s partial smoothing independently",
    .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired)
  )
  func morphSmoothing() throws {
    let glass = GPUEffectPayload(
      rect: SIMD4(32, 24, 64, 48), radii: SIMD4(repeating: 24), kind: .liquidGlass,
      phase: .backdrop, params: SIMD4(14, 32, -1, -1), color0: Color.white.simd,
      bars0: SIMD4(0, 1, 1, 1), bars1: SIMD4(1, 1, 1, 0.5))
    let members = (0..<8).flatMap { _ in [glass.rect, glass.radii, glass.color0] }
    let (frame, _, diff) = try renderWebGPUAndRef(
      width: 128, height: 96, clearColor: .zero,
      instances: [.effect(payloadIndex: 0, payload: glass)], payloads: [glass], members: members)
    #expect(diff.maxChannelDelta <= 2)
    // At equal distances a smooth union expands by k/4, here (32 * 0.5) / 4 = 4.
    #expect(frame.pixel(x: 64, y: 20).a > 0)
    #expect(frame.pixel(x: 64, y: 19) == .clear)
  }
}
