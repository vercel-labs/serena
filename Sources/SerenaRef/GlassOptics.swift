internal import SerenaCore
internal import SerenaRender

internal enum GlassOptics {
  /// CPU mirror of MetalGlass and WebGPUGlass.
  internal static func evaluate(
    _ p: GPUEffectPayload, point: SIMD2<Float>, opacity: Float,
    backdrop: PreparedEffectBackdrop?, values: Span<SIMD4<Float>>
  ) -> SIMD4<Float> {
    let intensity = min(max(abs(p.timing.y) < 1e20 ? p.timing.y : 1, 0), 2)
    guard intensity > 0 else { return .zero }
    let strength = min(intensity, 1)
    let (d, tint) = surface(point: point, payload: p, values: values)
    let cov = UberSDF.clamp01(0.5 - d)
    let nominal = min(max(p.params.x > 0 ? p.params.x : 14, 2), 48)
    let side = min(p.rect.z, p.rect.w)
    let thickness = EffectEvaluator.smoothstep(2, 8, side / nominal)
    let width = max(1, min(0.42 * side, nominal * (0.82 + 0.88 * thickness)))
    var shadow = SIMD4<Float>.zero
    if p.shadowColor.w > 0 && cov < 1 {
      let pos = point - SIMD2(p.shadowParams.x, p.shadowParams.y)
      let sd = surface(point: pos, payload: p, values: values).0
      let extent = max(2 * p.shadowParams.z, 0.5)
      var density = EffectEvaluator.smoothstep(-extent, extent, -sd) * (1 - cov) * strength
      if density > 0, p.style != GlassVisualStyle.clear.rawValue, let backdrop {
        let contrast = abs(
          luma(backdrop.sampleBackdrop(at: point) - backdrop.sampleBlurred(at: point)))
        density *= 0.82 + 0.18 * thickness + 0.8 * contrast
      }
      shadow = p.shadowColor * min(density, 1 - cov)
    }
    if cov <= 0 { return shadow * opacity }

    let edge = UberSDF.clamp01(1 + d / width)
    var n = SIMD2<Float>.zero
    if edge > 0 {
      let dx = SIMD2<Float>(0.75, 0)
      let dy = SIMD2<Float>(0, 0.75)
      let gx =
        surface(point: point + dx, payload: p, values: values).0
        - surface(point: point - dx, payload: p, values: values).0
      let gy =
        surface(point: point + dy, payload: p, values: values).0
        - surface(point: point - dy, payload: p, values: values).0
      n = SIMD2(gx, gy) / max((gx * gx + gy * gy).squareRoot(), 0.5)
    }
    let offset = -n * (width * bend(edge: edge, thickness: thickness, intensity: intensity))
    let q = point + offset
    var sharp = backdrop?.sampleBackdrop(at: q) ?? .zero
    if edge > 0, let backdrop {
      let spread = offset * 0.065
      sharp.x = min(backdrop.sampleBackdrop(at: q - spread).x, sharp.w)
      sharp.z = min(backdrop.sampleBackdrop(at: q + spread).z, sharp.w)
    }
    let blur = backdrop?.sampleBlurred(at: q) ?? .zero
    let body = glassMaterial(
      sharp: sharp, blur: blur, tint: tint, style: p.style,
      edge: edge, thickness: thickness, strength: strength)
    let lit = glassLighting(
      p, body: body, point: point, normal: n, edge: edge, distance: d,
      width: width, intensity: intensity)
    return (lit * (cov * EffectEvaluator.smoothstep(0, 0.15, strength)) + shadow) * opacity
  }

  private static func luma(_ rgb: SIMD4<Float>) -> Float {
    rgb.x * 0.2126 + rgb.y * 0.7152 + rgb.z * 0.0722
  }

  /// Snell refraction at a circular bevel, expressed as horizontal travel per bevel width.
  private static func bend(edge: Float, thickness: Float, intensity: Float) -> Float {
    let eta: Float = 1 / 1.48
    let cosine = max(1 - edge * edge, 0).squareRoot()
    let k = (1 - eta * eta * edge * edge).squareRoot() - eta * cosine
    let tangent = edge * k / (eta + k * cosine)
    let depth = 0.58 + 0.20 * cosine + 0.33 * thickness
    return min(tangent * depth * intensity, 0.88)
  }

  private static func glassMaterial(
    sharp: SIMD4<Float>, blur: SIMD4<Float>, tint: SIMD4<Float>, style: UInt32,
    edge: Float, thickness: Float, strength: Float
  ) -> SIMD4<Float> {
    var tint = tint
    let clear = style == GlassVisualStyle.clear.rawValue
    let interior = 0.92 + thickness * 0.03
    let frost =
      clear ? 0.09 : interior + (0.16 - interior) * EffectEvaluator.smoothstep(0.22, 1, edge)
    var body = EffectEvaluator.mix4(sharp, blur, frost * strength)
    if !clear {
      let light = luma(blur)
      let pigment = luma(tint) / max(tint.w, 0.0001)
      var density = 0.74 + abs(pigment - light) * (1.32 - 0.8 * pigment)
      if style == GlassVisualStyle.tinted.rawValue {
        density = 1.56 + 0.46 * light
        let power = 0.76 + 0.36 * light
        tint *= SIMD4(power, power, power, 1)
      }
      tint *= min(density, 1 / max(tint.w, 0.0001))
      let y = luma(body)
      body += (body - SIMD4(y, y, y, body.w)) * (0.19 * strength)
      body.clamp(lowerBound: .zero, upperBound: SIMD4(repeating: body.w))
    }
    tint *= strength * (1 - 0.47 * edge * edge)
    return tint + body * (1 - tint.w)
  }

  private static func glassLighting(
    _ p: GPUEffectPayload, body: SIMD4<Float>, point: SIMD2<Float>, normal n: SIMD2<Float>,
    edge: Float, distance d: Float, width: Float, intensity: Float
  ) -> SIMD4<Float> {
    let key = n.x * -0.5 + n.y * -0.8660254
    let lobe = key * key * (key > 0 ? 0.78 : 0.52)
    let line = max(width * 0.055, 0.6)
    let rim = SerenaMath.exp(-abs(d + 0.75 * line) / line)
    let grazing = 1 - max(1 - edge * edge, 0).squareRoot()
    let fresnel = 0.04 + 0.96 * SerenaMath.pow(grazing, 5)
    var spec = edge * edge * (0.045 + 0.14 * lobe) + 0.5 * fresnel * edge
    spec += p.color1.w * rim * (0.22 + lobe)
    if p.params.z >= 0, p.params.w >= 0, p.params.z <= 1, p.params.w <= 1 {
      let pointer = SIMD2(p.rect.x + p.params.z * p.rect.z, p.rect.y + p.params.w * p.rect.w)
      let delta = pointer - point
      let radius = max(width * 1.8, min(p.rect.z, p.rect.w) * 0.42)
      let r2 = (delta.x * delta.x + delta.y * delta.y) / (radius * radius)
      spec += SerenaMath.exp(-r2) * (0.17 + 0.40 * edge)
    }
    spec = UberSDF.clamp01(spec * intensity)
    let shade = min(intensity, 1) * edge * (0.28 - 0.20 * lobe)
    let darkened = body * SIMD4(1 - shade, 1 - shade, 1 - shade, 1)
    let reflection = p.color1.w > 0.001 ? p.color1 / p.color1.w : SIMD4(repeating: 1)
    let lit = EffectEvaluator.mix4(darkened, reflection, spec)
    return lit.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: lit.w))
  }

  internal static func surface(
    point: SIMD2<Float>, payload p: GPUEffectPayload, values: Span<SIMD4<Float>>
  ) -> (Float, SIMD4<Float>) {
    let count = min(values.count / 3, 8)
    let base = p.params.y > 0 && p.params.y < 1e20 ? min(p.params.y, 4096) : 0
    var distance: Float = 0
    var tint = p.color0
    for i in 0..<max(1, count) {
      let rect = count > 0 ? values[i * 3] : p.rect
      let radii = count > 0 ? values[i * 3 + 1] : p.radii
      let color = count > 0 ? values[i * 3 + 2] : p.color0
      let half = SIMD2(rect.z, rect.w) * 0.5
      let d = UberSDF.sdRounded(
        point: point - (SIMD2(rect.x, rect.y) + half), half: half, radii: radii)
      // Coincident members of a morph share a boundary without widening it.
      let raw = i < 4 ? p.bars0[i] : p.bars1[i - 4]
      let loss = p.kind == .liquidGlass && raw > 0 && raw < 1e20 ? min(raw, 1) : 0
      let k = base * (1 - loss)
      if i == 0 || k == 0 {
        if i == 0 || d < distance {
          distance = d
          tint = color
        }
      } else {
        let h = UberSDF.clamp01(0.5 + 0.5 * (d - distance) / k)
        distance = d + (distance - d) * h - k * h * (1 - h)
        tint = EffectEvaluator.mix4(color, tint, h)
      }
    }
    return (distance, tint)
  }
}
