internal import SerenaCore
package import SerenaRender

/// Captured backdrop pair (unblurred + coarse dual-filter blurred) for `PrimitiveKind.effect`.
package struct PreparedEffectBackdrop: Sendable {
  package let origin: SIMD2<Float>
  package let size: SIMD2<Float>
  package let backdrop: LinearFramebuffer
  package let blurred: LinearFramebuffer

  package init(
    origin: SIMD2<Float>,
    size: SIMD2<Float>,
    backdrop: LinearFramebuffer,
    blurred: LinearFramebuffer
  ) {
    self.origin = origin
    self.size = size
    self.backdrop = backdrop
    self.blurred = blurred
  }

  package func sampleBackdrop(at worldPoint: SIMD2<Float>) -> SIMD4<Float> {
    guard size.x > 0.0 && size.y > 0.0 else { return .zero }
    let u = min(max((worldPoint.x - origin.x) / size.x, 0.0), 1.0)
    let v = min(max((worldPoint.y - origin.y) / size.y, 0.0), 1.0)
    return backdrop.sampleBilinearUV(u: u, v: v, clampToEdge: true)
  }

  package func sampleBlurred(at worldPoint: SIMD2<Float>) -> SIMD4<Float> {
    guard size.x > 0.0 && size.y > 0.0 else { return .zero }
    let u = min(max((worldPoint.x - origin.x) / size.x, 0.0), 1.0)
    let v = min(max((worldPoint.y - origin.y) / size.y, 0.0), 1.0)
    return blurred.sampleBilinearUV(u: u, v: v, clampToEdge: true)
  }
}

/// Pure-Swift CPU reference evaluator for all `EffectKind` built-ins and custom `EffectRegistry`
/// hooks, matching `MetalShaders+Effects.swift` (MSL) and `ShadersWGSL+Effects.swift` (WGSL).
package enum EffectEvaluator {
  private static let pi: Float = 3.14159265
  private static let tau: Float = 6.28318530

  /// Evaluates `payload` at device-pixel center `point`, returning premultiplied linear RGBA.
  package static func evaluate(
    payload: GPUEffectPayload,
    at point: SIMD2<Float>,
    backdrop: PreparedEffectBackdrop? = nil,
    resources: AtlasResources = AtlasResources()
  ) -> SIMD4<Float> {
    guard
      payload.rect.x.isFinite && payload.rect.y.isFinite
        && payload.rect.z.isFinite && payload.rect.w.isFinite,
      payload.rect.z > 0.0 && payload.rect.w > 0.0,
      point.x.isFinite && point.y.isFinite
    else {
      return .zero
    }
    let opacity = UberSDF.clamp01(payload.timing.w)
    guard opacity > 0.0 else { return .zero }

    let half = SIMD2(payload.rect.z * 0.5, payload.rect.w * 0.5)
    let center = SIMD2(payload.rect.x + half.x, payload.rect.y + half.y)
    let local = point - center
    let uv = SIMD2(
      UberSDF.clamp01((point.x - payload.rect.x) / max(payload.rect.z, 1e-4)),
      UberSDF.clamp01((point.y - payload.rect.y) / max(payload.rect.w, 1e-4))
    )
    let d = UberSDF.sdRounded(point: local, half: half, radii: payload.radii)
    let shapeCov = UberSDF.clamp01(0.5 - d)

    switch payload.kind {
    case .meshGradient:
      return evalMeshGradient(payload, uv: uv, shapeCov: shapeCov, opacity: opacity)
    case .glow:
      return evalGlow(payload, local: local, distance: d, opacity: opacity)
    case .pulse:
      return evalPulse(payload, distance: d, opacity: opacity)
    case .grain:
      return evalGrain(payload, point: point, shapeCov: shapeCov, opacity: opacity)
    case .shimmer:
      return evalShimmer(payload, uv: uv, shapeCov: shapeCov, opacity: opacity)
    case .metaball, .liquidGlass:
      func render(_ values: Span<SIMD4<Float>>) -> SIMD4<Float> {
        if payload.kind == .metaball {
          guard values.count >= 3 else { return .zero }
          let surface = GlassOptics.surface(point: point, payload: payload, values: values)
          return surface.1 * (shapeCov * opacity * UberSDF.clamp01(0.5 - surface.0))
        }
        return GlassOptics.evaluate(
          payload, point: point, opacity: opacity, backdrop: backdrop, values: values)
      }
      return resources.effectArena?.withUniforms(for: payload, render) ?? render(.init())
    case .audioBars:
      return evalAudioBars(payload, point: point, shapeCov: shapeCov, opacity: opacity)
    case .custom:
      return evalCustom(
        payload, point: point, uv: uv, shapeCov: shapeCov, opacity: opacity,
        backdrop: backdrop, resources: resources
      )
    }
  }

  private static func evalMeshGradient(
    _ p: GPUEffectPayload,
    uv: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    if shapeCov <= 0.0 { return .zero }
    let speed = (p.params.x.isFinite && p.params.x != 0.0) ? p.params.x : 1.0
    let t = (p.timing.x.isFinite ? p.timing.x : 0.0) * speed
    let amp = min(max(p.timing.y.isFinite ? p.timing.y : 0.0, 0.0), 0.5)
    let wx = SerenaMath.sin(uv.y * pi + t) * SerenaMath.cos(uv.x * 2.0 - t * 0.7) * amp
    let wy = SerenaMath.cos(uv.x * pi - t * 0.8) * SerenaMath.sin(uv.y * 2.0 + t * 0.6) * amp
    let u = UberSDF.clamp01(uv.x + wx)
    let v = UberSDF.clamp01(uv.y + wy)
    let su = u * u * (3.0 - 2.0 * u)
    let sv = v * v * (3.0 - 2.0 * v)
    let top = mix4(p.color0, p.color1, su)
    let bot = mix4(p.color2, p.color3, su)
    return mix4(top, bot, sv) * (shapeCov * opacity)
  }

  private static func evalGlow(
    _ p: GPUEffectPayload,
    local: SIMD2<Float>,
    distance d: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    let radius = max(p.timing.z.isFinite ? p.timing.z : 1.0, 1.0)
    let intensity = max(p.timing.y.isFinite ? p.timing.y : 1.0, 0.0)
    let outside = max(d, 0.0)
    let cut = 1.0 - smoothstep(radius * 2.2, radius * 3.0, outside)
    if cut <= 0.0 { return .zero }

    let style = GlowStyle(rawValue: p.style) ?? .soft
    switch style {
    case .soft:
      let w = UberSDF.clamp01(SerenaMath.exp(-outside / radius) * cut * intensity)
      return p.color0 * (w * opacity)
    case .neon:
      let core = SerenaMath.exp(-abs(d) / max(radius * 0.18, 1.0))
      let halo = SerenaMath.exp(-outside / radius) * 0.55
      let w = UberSDF.clamp01((core + halo) * cut * intensity)
      let coreBoost = UberSDF.clamp01(core * 0.6 * intensity)
      let a = UberSDF.clamp01(p.color0.w * w)
      let boost = p.color0.w * coreBoost * 0.5
      let rgb = SIMD3<Float>(
        min(p.color0.x * w + boost, a),
        min(p.color0.y * w + boost, a),
        min(p.color0.z * w + boost, a)
      )
      return SIMD4(rgb.x, rgb.y, rgb.z, a) * opacity
    case .aura:
      let time = p.timing.x.isFinite ? p.timing.x : 0.0
      let angle = SerenaMath.atan2(local.y, local.x) + time * 1.2
      let mixT = 0.5 + 0.5 * SerenaMath.sin(angle * 2.0)
      let c2 =
        p.color1.w > 0.001
        ? p.color1
        : SIMD4(p.color0.z, p.color0.x, p.color0.y, p.color0.w)
      let tint = mix4(p.color0, c2, mixT)
      let halo = SerenaMath.exp(-outside / radius) * cut
      let rim = SerenaMath.exp(-abs(d) / max(radius * 0.35, 1.0)) * 0.4 * cut
      let w = UberSDF.clamp01((halo + rim) * intensity)
      return tint * (w * opacity)
    }
  }

  private static func evalPulse(
    _ p: GPUEffectPayload,
    distance d: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    let radius = max(p.timing.z.isFinite ? p.timing.z : 1.0, 1.0)
    let intensity = max(p.timing.y.isFinite ? p.timing.y : 1.0, 0.0)
    let time = max(p.timing.x.isFinite ? p.timing.x : 0.0, 0.0)
    let speed = (p.params.x.isFinite && p.params.x > 0.0) ? p.params.x : 1.0
    let phase = fract(time * speed)

    let style = PulseStyle(rawValue: p.style) ?? .radar
    switch style {
    case .radar:
      let ringDist = phase * radius
      let ringW = max(radius * 0.14, 2.0)
      let q = (d - ringDist) / ringW
      let band = SerenaMath.exp(-(q * q))
      let mask =
        (1.0 - phase) * smoothstep(-2.0, 0.5, d)
        * (1.0 - smoothstep(radius - 2.0, radius + 1.0, d))
      let w = UberSDF.clamp01(band * mask * intensity)
      return p.color0 * (w * opacity)
    case .breathe:
      let breath = 0.5 - 0.5 * SerenaMath.cos(time * speed * tau)
      let reach = max(radius * (0.35 + 0.65 * breath), 1.0)
      let outside = max(d, 0.0)
      let falloff =
        SerenaMath.exp(-outside / reach) * (1.0 - smoothstep(radius * 0.75, radius + 1.0, outside))
      let w = UberSDF.clamp01(falloff * (0.35 + 0.65 * breath) * intensity)
      return p.color0 * (w * opacity)
    case .ripple:
      let p1 = fract(phase + 0.5)
      let rw = max(radius * 0.12, 1.75)
      let q0 = (d - phase * radius) / rw
      let q1 = (d - p1 * radius) / rw
      let r0 = SerenaMath.exp(-(q0 * q0)) * (1.0 - phase)
      let r1 = SerenaMath.exp(-(q1 * q1)) * (1.0 - p1)
      let mask =
        smoothstep(-2.0, 0.5, d) * (1.0 - smoothstep(radius - 2.0, radius + 1.0, d))
      let w = UberSDF.clamp01((r0 + r1) * mask * intensity)
      return p.color0 * (w * opacity)
    }
  }

  private static func evalGrain(
    _ p: GPUEffectPayload,
    point: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    if shapeCov <= 0.0 { return .zero }
    let intensity = UberSDF.clamp01(p.timing.y)
    let rawTime = (p.timing.x.isFinite && p.timing.x > 0.0) ? min(p.timing.x, 100_000.0) : 0.0
    let safeX = min(max(point.x.rounded(.down), 0.0), 1_048_575.0)
    let safeY = min(max(point.y.rounded(.down), 0.0), 1_048_575.0)
    let safeT = min(max((rawTime * 24.0).rounded(.down), 0.0), 2_400_000.0)
    let hx = UInt32(safeX)
    let hy = UInt32(safeY)
    let ht = UInt32(safeT)
    var h = (hx &* 73_856_093) ^ (hy &* 19_349_663) ^ (ht &* 83_492_791)
    h = (h ^ (h >> 16)) &* 0x45d9_f3b
    h = (h ^ (h >> 16)) &* 0x45d9_f3b
    h = h ^ (h >> 16)
    let n = Float(h & 0xFFFF) / 65_535.0
    let tint = p.color0.w > 0.001 ? p.color0 : SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
    return tint * (n * intensity * shapeCov * opacity)
  }

  private static func evalShimmer(
    _ p: GPUEffectPayload,
    uv: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    if shapeCov <= 0.0 { return .zero }
    let time = max(p.timing.x.isFinite ? p.timing.x : 0.0, 0.0)
    let intensity = UberSDF.clamp01(p.timing.y)
    let speed = (p.params.x.isFinite && p.params.x > 0.0) ? p.params.x : 1.0
    let angle = p.params.y.isFinite ? p.params.y : 0.45
    let bandW =
      (p.timing.z.isFinite && p.timing.z > 0.0) ? min(max(p.timing.z, 0.05), 1.0) : 0.28
    let dir = SIMD2(SerenaMath.cos(angle), SerenaMath.sin(angle))
    let proj = (uv.x - 0.5) * dir.x + (uv.y - 0.5) * dir.y + 0.5
    let sweep = fract(time * speed) * 2.2 - 0.6
    let highlight = UberSDF.clamp01(1.0 - abs(proj - sweep) / bandW)
    let soft = highlight * highlight * (3.0 - 2.0 * highlight)
    let tint = p.color0.w > 0.001 ? p.color0 : SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
    return tint * (soft * intensity * shapeCov * opacity)
  }
}

extension EffectEvaluator {
  internal static func evalAudioBars(
    _ p: GPUEffectPayload,
    point: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    if shapeCov <= 0.0 { return .zero }
    let count = p.style > 0 ? Int(min(p.style, 16)) : 16
    let slotW = p.rect.z / Float(count)
    let rel = SIMD2(point.x - p.rect.x, point.y - p.rect.y)
    let rawIdx = (rel.x / max(slotW, 1e-4)).rounded(.down)
    let idx: Int
    if !rawIdx.isFinite || rawIdx <= 0.0 {
      idx = 0
    } else if rawIdx >= Float(count - 1) {
      idx = count - 1
    } else {
      idx = Int(rawIdx)
    }
    let level = UberSDF.clamp01(fetchBar(p, index: idx))
    let gapRatio =
      (p.params.x.isFinite && p.params.x > 0.0) ? min(max(p.params.x, 0.05), 0.8) : 0.32
    let barW = max(slotW * (1.0 - gapRatio), 1.0)
    let minH = min(barW, p.rect.w)
    let barH = minH + (p.rect.w - minH) * level
    let barCX = (Float(idx) + 0.5) * slotW
    let barCY = p.params.y > 0.5 ? (p.rect.w - barH * 0.5) : (p.rect.w * 0.5)
    let barHalf = SIMD2(barW * 0.5, barH * 0.5)
    let maxPill = min(barHalf.x, barHalf.y)
    let pillR = (p.timing.z > 0.0) ? min(p.timing.z, maxPill) : maxPill
    let bd = UberSDF.sdRounded(
      point: SIMD2(rel.x - barCX, rel.y - barCY),
      half: barHalf,
      radii: SIMD4(repeating: pillR)
    )
    let barCov = UberSDF.clamp01(0.5 - bd) * shapeCov
    if barCov <= 0.0 { return .zero }
    let gradT = UberSDF.clamp01(1.0 - (rel.y - (barCY - barHalf.y)) / max(barH, 1.0))
    let topCol = p.color1.w > 0.001 ? p.color1 : p.color0
    return mix4(p.color0, topCol, gradT) * (barCov * opacity)
  }

  internal static func evalCustom(
    _ p: GPUEffectPayload,
    point: SIMD2<Float>,
    uv: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float,
    backdrop: PreparedEffectBackdrop?,
    resources: AtlasResources
  ) -> SIMD4<Float> {
    if p.customShaderID != 0,
      let shader = resources.effectRegistry?.shader(for: p.customShaderID)
        ?? EffectRegistry.shared.shader(for: p.customShaderID),
      let evaluator = shader.cpuEvaluator
    {
      let sampleBg: (SIMD2<Float>) -> SIMD4<Float> = { pt in
        backdrop?.sampleBackdrop(at: pt) ?? .zero
      }
      let sampleBlur: (SIMD2<Float>) -> SIMD4<Float> = { pt in
        backdrop?.sampleBlurred(at: pt) ?? .zero
      }
      func sampleTexture(_ slot: Int, _ uv: SIMD2<Float>) -> SIMD4<Float> {
        guard let id = p.auxiliary(slot) else { return .zero }
        return resources.sampleAuxiliary(id, uv: uv)
      }
      func evaluate(_ uniforms: Span<SIMD4<Float>>) -> SIMD4<Float> {
        var site = EffectSite(payload: p)
        // Raw overrides and malformed ranges have no usable arena slice.
        site.arenaCount = UInt16(uniforms.count)
        if uniforms.isEmpty { site.arenaOffset = 0 }
        return evaluator(point, site, sampleBg, sampleBlur, uniforms, sampleTexture)
          * (shapeCov * opacity)
      }
      return resources.effectArena?.withUniforms(for: p, evaluate) ?? evaluate(.init())
    }
    if shapeCov <= 0.0 { return .zero }
    let tint = mix4(p.color0, p.color1.w > 0.001 ? p.color1 : p.color0, uv.x)
    if p.phase == .backdrop, let backdrop {
      let bg = backdrop.sampleBackdrop(at: point)
      let w = UberSDF.clamp01(p.timing.y)
      return mix4(bg, tint, w) * (shapeCov * opacity)
    }
    return tint * (UberSDF.clamp01(p.timing.y) * shapeCov * opacity)
  }

  private static func fetchBar(_ p: GPUEffectPayload, index: Int) -> Float {
    let vec: SIMD4<Float> =
      switch index >> 2 {
      case 0: p.bars0
      case 1: p.bars1
      case 2: p.bars2
      default: p.bars3
      }
    return vec[index & 3]
  }

  internal static func mix4(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ t: Float) -> SIMD4<Float> {
    a + (b - a) * t
  }

  internal static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    let denom = edge1 - edge0
    guard abs(denom) > 1e-6 else { return x >= edge1 ? 1.0 : 0.0 }
    let t = UberSDF.clamp01((x - edge0) / denom)
    return t * t * (3.0 - 2.0 * t)
  }

  internal static func fract(_ x: Float) -> Float {
    x - x.rounded(.down)
  }
}
