internal enum WebGPUGlass {
  /// Keep in sync with MetalGlass and GlassOptics.
  static let source = #"""
    fn glass_luma(rgb: vec3<f32>) -> f32 {
      return dot(rgb, vec3<f32>(0.2126, 0.7152, 0.0722));
    }

    // Trace a vertical viewing ray into a circular bevel. The surface normal's
    // horizontal component is the normalized distance from the flat interior.
    fn glass_bend(edge: f32, thickness: f32, intensity: f32) -> f32 {
      let eta = 1.0 / 1.48;
      let cosine = sqrt(max(1.0 - edge * edge, 0.0));
      let k = sqrt(1.0 - eta * eta * edge * edge) - eta * cosine;
      let tangent = edge * k / (eta + k * cosine);
      let depth = 0.58 + 0.20 * cosine + 0.33 * thickness;
      return min(tangent * depth * intensity, 0.88);
    }

    fn glass_material(
      sharp: vec4<f32>, blur: vec4<f32>, suppliedTint: vec4<f32>, style: u32,
      edge: f32, thickness: f32, strength: f32
    ) -> vec4<f32> {
      var tint = suppliedTint;
      let clear = style == 1u;
      let frost = select(mix(0.92 + thickness * 0.03, 0.16, smoothstep(0.22, 1.0, edge)),
        0.09, clear);
      var body = mix(sharp, blur, frost * strength);
      if (!clear) {
        // The low-pass sample follows the background without imprinting text edges.
        let light = glass_luma(blur.rgb);
        let pigment = glass_luma(tint.rgb) / max(tint.a, 0.0001);
        var density = 0.74 + abs(pigment - light) * (1.32 - 0.8 * pigment);
        if (style == 2u) {
          density = 1.56 + 0.46 * light;
          tint = vec4<f32>(tint.rgb * (0.76 + 0.36 * light), tint.a);
        }
        tint *= min(density, 1.0 / max(tint.a, 0.0001));
        let y = vec3<f32>(glass_luma(body.rgb));
        let saturated = body.rgb + (body.rgb - y) * (0.19 * strength);
        body = vec4<f32>(clamp(saturated, vec3<f32>(0.0), vec3<f32>(body.a)), body.a);
      }
      tint *= strength * (1.0 - 0.47 * edge * edge);
      return tint + body * (1.0 - tint.a);
    }

    fn glass_lighting(
      material: vec4<f32>, p: vec2<f32>, n: vec2<f32>,
      edge: f32, d: f32, width: f32, intensity: f32
    ) -> vec4<f32> {
      var body = material;
      let key = dot(n, vec2<f32>(-0.5, -0.8660254));
      let lobe = key * key * select(0.52, 0.78, key > 0.0);
      let line = max(width * 0.055, 0.6);
      let rim = exp(-abs(d + 0.75 * line) / line);
      let grazing = 1.0 - sqrt(max(1.0 - edge * edge, 0.0));
      let fresnel = 0.04 + 0.96 * eff_safe_pow(grazing, 5.0);
      var spec = edge * edge * (0.045 + 0.14 * lobe) + 0.5 * fresnel * edge;
      spec += payload.color1.a * rim * (0.22 + lobe);
      // Local illumination under a pointer, with a stronger glint at the rim.
      if (all(payload.params.zw >= vec2<f32>(0.0)) && all(payload.params.zw <= vec2<f32>(1.0))) {
        let delta = payload.rect.xy + payload.params.zw * payload.rect.zw - p;
        let radius = max(width * 1.8, min(payload.rect.z, payload.rect.w) * 0.42);
        spec += exp(-dot(delta, delta) / (radius * radius)) * (0.17 + 0.40 * edge);
      }
      spec = clamp(spec * intensity, 0.0, 1.0);
      // Inner attenuation keeps the bevel visible on white and preserves tinted highlights.
      let shade = min(intensity, 1.0) * edge * (0.28 - 0.20 * lobe);
      body = vec4<f32>(body.rgb * (1.0 - shade), body.a);
      let reflection = select(vec3<f32>(1.0), payload.color1.rgb / max(payload.color1.a, 0.001),
        payload.color1.a > 0.001);
      let lit = mix(body, vec4<f32>(reflection, 1.0), spec);
      return clamp(lit, vec4<f32>(0.0), vec4<f32>(lit.a));
    }

    fn eff_liquid_glass(
      p: vec2<f32>, opacity: f32, place: vec4<f32>
    ) -> vec4<f32> {
      let intensity = select(1.0, clamp(payload.timing.y, 0.0, 2.0), abs(payload.timing.y) < 1e20);
      if (intensity <= 0.0) { return vec4<f32>(0.0); }
      let strength = min(intensity, 1.0);
      let surface = eff_glass_sdf(p);
      let d = surface.d;
      let cov = clamp(0.5 - d, 0.0, 1.0);
      let nominal = clamp(select(14.0, payload.params.x, payload.params.x > 0.0), 2.0, 48.0);
      let side = min(payload.rect.z, payload.rect.w);
      let thickness = smoothstep(2.0, 8.0, side / nominal);
      let width = max(1.0, min(0.42 * side, nominal * (0.82 + 0.88 * thickness)));
      var shadow = vec4<f32>(0.0);
      if (payload.shadow_color.a > 0.0 && cov < 1.0) {
        let u = payload.shadow_params;
        let sd = eff_glass_sdf(p - u.xy).d;
        let extent = max(2.0 * u.z, 0.5);
        var density = smoothstep(-extent, extent, -sd) * (1.0 - cov) * strength;
        if (density > 0.0 && payload.header.z != 1u) {
          let sharp = eff_sample_place(backdrop_tex, place, p);
          let soft = eff_sample_place(blurred_tex, place, p);
          let contrast = abs(glass_luma(sharp.rgb - soft.rgb));
          density *= 0.82 + 0.18 * thickness + 0.8 * contrast;
        }
        shadow = payload.shadow_color * min(density, 1.0 - cov);
      }
      if (cov <= 0.0) { return shadow * opacity; }

      let edge = clamp(1.0 + d / width, 0.0, 1.0);
      var n = vec2<f32>(0.0);
      if (edge > 0.0) {
        let dx = vec2<f32>(0.75, 0.0);
        let gx = eff_glass_sdf(p + dx).d - eff_glass_sdf(p - dx).d;
        let gy = eff_glass_sdf(p + dx.yx).d
          - eff_glass_sdf(p - dx.yx).d;
        // Allow the gradient to vanish at a saddle between smooth-union members.
        n = vec2<f32>(gx, gy) / max(length(vec2<f32>(gx, gy)), 0.5);
      }
      let offset = -n * (width * glass_bend(edge, thickness, intensity));
      let q = p + offset;
      var sharp = eff_sample_place(backdrop_tex, place, q);
      if (edge > 0.0) {
        let spread = offset * 0.065;
        sharp.r = min(eff_sample_place(backdrop_tex, place, q - spread).r, sharp.a);
        sharp.b = min(eff_sample_place(backdrop_tex, place, q + spread).b, sharp.a);
      }
      let blur = eff_sample_place(blurred_tex, place, q);
      let body = glass_material(sharp, blur, surface.tint, payload.header.z,
        edge, thickness, strength);
      let lit = glass_lighting(body, p, n, edge, d, width, intensity);
      return (lit * (cov * smoothstep(0.0, 0.15, strength)) + shadow) * opacity;
    }
    """#
}
