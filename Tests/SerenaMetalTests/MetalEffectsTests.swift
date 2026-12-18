import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

@Suite(
  "SerenaMetal Effects Parity (Built-ins, LiquidGlass smin, Custom MSL)",
  .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
)
struct MetalEffectsTests {
  private func renderMetalAndRef(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = SIMD4(0.04, 0.05, 0.08, 1.0),
    instances: [GPUInstance],
    payloads: [GPUEffectPayload], members: [SIMD4<Float>] = [],
    registry: EffectRegistry? = nil
  ) throws -> (metal: RGBA8Framebuffer, ref: RGBA8Framebuffer, diff: PixelDiff) {
    let frame = EffectFrame(payloads)
    if !members.isEmpty {
      let written = frame.writeUniforms(members.span, at: 0)
      try #require(written)
    }
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let renderer = try MetalRenderer()
    renderer.effectRegistry = registry
    let maxDim = renderer.context.adapterInfo.maxTextureDimension2D
    var planner = LayerPlanner(maxTargetDimension: maxDim)
    let plan = planner.plan(instances: instances.span, viewport: globals.viewport)
    let metalFB = try renderer.renderOffscreen(
      width: width,
      height: height,
      clearColor: clearColor,
      globals: globals,
      instances: instances.span,
      layerPlan: plan,
      retainedLayerIDs: MetalParityHelpers.retainedIDs(from: planner),
      keptDraw: .whole(reason: .firstFrame),
      variant: .windfoil,
      pinnedEnabled: true,
      effects: frame
    )
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clearColor)
    ref.effectRegistry = registry
    ref.submit(globals: globals, instances: instances.span, effects: frame)
    let diff = PixelDiff.compare(metalFB, ref.framebuffer, channelTolerance: 2)
    return (metalFB, ref.framebuffer, diff)
  }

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

  @Test("Metal validates effect MSL shader and achieves <= 2 delta parity on all built-in effects")
  func metalBuiltInEffectsParity() throws {
    let renderer = try MetalRenderer()
    let validated = try renderer.validateAllShaders()
    #expect(validated.contains("effect"))

    let payloads: [GPUEffectPayload] = [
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
    let instances = payloads.enumerated().map { idx, p in
      GPUInstance.effect(payloadIndex: idx, payload: p)
    }
    let (_, _, diff) = try renderMetalAndRef(
      width: 260, height: 184, instances: instances, payloads: payloads
    )
    #expect(diff.maxChannelDelta <= 2, "Metal vs Ref maxChannelDelta=\(diff.maxChannelDelta)")
    #expect(diff.mismatchedPixels == 0)
  }

  @Test("Metal physical LiquidGlass: bevel refraction, Fresnel specular, smin union & parity")
  func metalLiquidGlassParityAndPhysics() throws {
    let stripes = makeBackdropStripes()
    let glassTint = Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16).simd
    let pillA = SIMD4<Float>(30, 32, 86, 64)
    let pillB = SIMD4<Float>(130, 32, 86, 64)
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
    let (metalFB, _, diff) = try renderMetalAndRef(
      width: 256, height: 128, instances: instances, payloads: [glassPayload], members: members
    )
    #expect(
      diff.maxChannelDelta <= 2,
      "Metal LiquidGlass vs Ref maxChannelDelta=\(diff.maxChannelDelta)"
    )

    let (rawBg, _, _) = try renderMetalAndRef(
      width: 256, height: 128, instances: stripes, payloads: []
    )
    #expect(metalFB.pixel(x: 123, y: 64) != rawBg.pixel(x: 123, y: 64))
    #expect(metalFB.pixel(x: 33, y: 64) != rawBg.pixel(x: 33, y: 64))

    var moved = glassPayload
    moved.params.z = 0.85
    moved.params.w = 0.75
    let (movedFB, _, movedDiff) = try renderMetalAndRef(
      width: 256, height: 128,
      instances: stripes + [GPUInstance.effect(payloadIndex: 0, payload: moved)],
      payloads: [moved], members: members
    )
    #expect(movedDiff.maxChannelDelta <= 2)
    #expect(movedFB.bytes != metalFB.bytes)
  }

  @Test("Custom MSL ShaderEffect (.draw) and LayerEffect (.backdrop) hooks execute on Metal")
  func metalCustomEffectHooks() throws {
    let registry = EffectRegistry()
    let drawID = registry.register(
      name: "metal-custom-draw",
      phase: .draw,
      mslFunction: """
        inline float4 eval_custom_effect(
          float2 p, float2 uv, constant GPUEffectPayload &payload,
          float4 backdrop, float4 blurred, thread const EffectInputs &inputs
        ) {
          return mix(payload.color0, payload.color1, uv.y);
        }
        """,
      cpuEvaluator: { pt, site, _, _, _, _ in
        let v = min(max((pt.y - site.rect.y) / max(site.rect.w, 1e-4), 0.0), 1.0)
        return site.color0 + (site.color1 - site.color0) * v
      }
    )
    let layerID = registry.register(
      name: "metal-custom-backdrop",
      phase: .backdrop,
      mslFunction: """
        inline float4 eval_custom_effect(
          float2 p, float2 uv, constant GPUEffectPayload &payload,
          float4 backdrop, float4 blurred, thread const EffectInputs &inputs
        ) {
          float3 inv = max(float3(backdrop.a) - backdrop.rgb, float3(0.0f));
          return float4(inv, backdrop.a);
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
    let (metalFB, _, diff) = try renderMetalAndRef(
      width: 128, height: 64, instances: instances,
      payloads: [drawPayload, layerPayload], registry: registry
    )
    #expect(diff.maxChannelDelta <= 2, "Metal custom hook vs Ref delta=\(diff.maxChannelDelta)")
    let invPx = metalFB.pixel(x: 92, y: 32)
    #expect(invPx.r > 200 && invPx.b > 200 && invPx.g < 40)
  }

  @Test("Blocker 3: Metal adversarial effects never trap/NaN and match SerenaRef parity")
  func metalAdversarialEffectsParity() throws {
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
    let (_, _, diff) = try renderMetalAndRef(
      width: 128, height: 84, instances: instances,
      payloads: [glassInfK, badRect, hugeGrain, barsMax]
    )
    #expect(diff.maxChannelDelta <= 2, "Metal adversarial delta=\(diff.maxChannelDelta)")
  }

  @Test("Blocker 4: Broken custom MSL falls back cleanly to built-in pipeline and memoizes")
  func metalBrokenCustomShaderFallbackAndMemoization() throws {
    let ctx = try MetalContext()
    let renderer = try MetalRenderer(context: ctx)
    let registry = EffectRegistry()
    let brokenID = registry.register(
      name: "broken-msl-shader",
      phase: .draw,
      mslFunction: "this is not valid metal syntax @@@ {{{;"
    )
    renderer.effectRegistry = registry

    let payload = GPUEffectPayload(
      rect: SIMD4(8, 8, 48, 48), radii: SIMD4(repeating: 6),
      kind: .custom, phase: .draw, customShaderID: brokenID,
      intensity: 1.0, opacity: 1.0, color0: Color.red.simd, color1: Color.blue.simd
    )
    let instances = [GPUInstance.effect(payloadIndex: 0, payload: payload)]
    let globals = GlobalsUniform(viewport: SIMD2(64, 64))

    let fb1 = try renderer.renderOffscreen(
      width: 64, height: 64, clearColor: SIMD4(0, 0, 0, 1),
      globals: globals, instances: instances.span, effects: [payload]
    )
    #expect(renderer.failedCustomEffectKeys.count == 1)
    #expect(fb1.pixel(x: 32, y: 32).r > 50 || fb1.pixel(x: 32, y: 32).b > 50)

    // Repeated frames reuse the memoized failure without throwing or growing the failure set.
    let fb2 = try renderer.renderOffscreen(
      width: 64, height: 64, clearColor: SIMD4(0, 0, 0, 1),
      globals: globals, instances: instances.span, effects: [payload]
    )
    #expect(renderer.failedCustomEffectKeys.count == 1)
    #expect(fb2.bytes == fb1.bytes)
  }
}

extension MetalEffectsTests {
  @Test("Metal refracts opposite rims inward and preserves fine detail only in clear glass")
  func glassLensAndFrost() throws {
    let stripes = makeBackdropStripes()
    func render(_ style: GlassVisualStyle, strength: Float = 1) throws -> RGBA8Framebuffer {
      let glass = GPUEffectPayload(
        rect: SIMD4(59, 20, 138, 88), radii: SIMD4(repeating: 34), kind: .liquidGlass,
        phase: .backdrop, style: style.rawValue, intensity: strength, radius: 10,
        params: SIMD4(14, 0, -1, -1), color1: Color.white.simd)
      let (frame, _, diff) = try renderMetalAndRef(
        width: 256, height: 128,
        instances: stripes + [.effect(payloadIndex: 0, payload: glass)], payloads: [glass])
      #expect(diff.maxChannelDelta <= 2)
      return frame
    }
    let raw = try render(.clear, strength: 0)
    let clear = try render(.clear)
    let regular = try render(.regular)
    // Both probes sit outside the central green and blue bands at x=64 and x=192.
    // The lens pulls those colors outwards, across both stripe boundaries.
    #expect(raw.pixel(x: 60, y: 64).r > raw.pixel(x: 60, y: 64).g)
    #expect(raw.pixel(x: 195, y: 64).r > raw.pixel(x: 195, y: 64).b)
    #expect(clear.pixel(x: 60, y: 64).g > clear.pixel(x: 60, y: 64).r)
    #expect(clear.pixel(x: 195, y: 64).b > clear.pixel(x: 195, y: 64).r)
    #expect(regular.pixel(x: 60, y: 64).g > regular.pixel(x: 60, y: 64).r)
    func contrast(_ frame: RGBA8Framebuffer) -> Int {
      Int(frame.pixel(x: 128, y: 64).b) - Int(frame.pixel(x: 127, y: 64).b)
    }
    #expect(contrast(clear) > 90)
    #expect(abs(contrast(regular)) < 25)
    #expect(raw.pixel(x: 59, y: 20) == regular.pixel(x: 59, y: 20))
  }

  @Test("Eight coincident glass members end a morph with the exact single-lens silhouette")
  func coincidentGlass() throws {
    let glass = GPUEffectPayload(
      rect: SIMD4(32, 24, 64, 48), radii: SIMD4(repeating: 24), kind: .liquidGlass,
      phase: .backdrop, radius: 7, params: SIMD4(14, 32, -1, -1),
      color0: Color.white.opacity(0.36).simd, color1: Color.white.simd,
      bars0: SIMD4(0, 1, 1, 1), bars1: SIMD4(repeating: 1))
    let members = [glass.rect, glass.radii, glass.color0]
    func render(_ count: Int) throws -> RGBA8Framebuffer {
      let (frame, _, diff) = try renderMetalAndRef(
        width: 128, height: 96, instances: [.effect(payloadIndex: 0, payload: glass)],
        payloads: [glass], members: (0..<count).flatMap { _ in members })
      #expect(diff.maxChannelDelta <= 2)
      return frame
    }
    let single = try render(0)
    let merged = try render(8)
    #expect(single.bytes == merged.bytes)
  }
}
