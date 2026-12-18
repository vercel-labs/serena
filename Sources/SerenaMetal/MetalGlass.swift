internal enum MetalGlass {
  /// Keep in sync with WebGPUGlass and GlassOptics.
  static let source = #"""
    inline float glass_luma(float3 rgb) {
      return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
    }

    // Trace a vertical viewing ray into a circular bevel. The surface normal's
    // horizontal component is the normalized distance from the flat interior.
    inline float glass_bend(float edge, float thickness, float intensity) {
      float eta = 1.0f / 1.48f;
      float cosine = sqrt(max(1.0f - edge * edge, 0.0f));
      float k = sqrt(1.0f - eta * eta * edge * edge) - eta * cosine;
      float tangent = edge * k / (eta + k * cosine);
      float depth = 0.58f + 0.20f * cosine + 0.33f * thickness;
      return min(tangent * depth * intensity, 0.88f);
    }

    inline float4 glass_material(
      float4 sharp, float4 blur, float4 tint, uint style,
      float edge, float thickness, float strength
    ) {
      bool clear = style == 1u;
      float frost = clear ? 0.09f
        : mix(0.92f + thickness * 0.03f, 0.16f, smoothstep(0.22f, 1.0f, edge));
      float4 body = mix(sharp, blur, frost * strength);
      if (!clear) {
        // The low-pass sample follows the background without imprinting text edges.
        float light = glass_luma(blur.rgb);
        float pigment = glass_luma(tint.rgb) / max(tint.a, 0.0001f);
        float density = 0.74f + abs(pigment - light) * (1.32f - 0.8f * pigment);
        if (style == 2u) {
          density = 1.56f + 0.46f * light;
          tint.rgb *= 0.76f + 0.36f * light;
        }
        tint *= min(density, 1.0f / max(tint.a, 0.0001f));
        float3 y = float3(glass_luma(body.rgb));
        body.rgb = clamp(body.rgb + (body.rgb - y) * (0.19f * strength),
          float3(0.0f), float3(body.a));
      }
      tint *= strength * (1.0f - 0.47f * edge * edge);
      return tint + body * (1.0f - tint.a);
    }

    inline float4 glass_lighting(
      constant GPUEffectPayload &payload, float4 body, float2 p, float2 n,
      float edge, float d, float width, float intensity
    ) {
      float key = dot(n, float2(-0.5f, -0.8660254f));
      float lobe = key * key * (key > 0.0f ? 0.78f : 0.52f);
      float line = max(width * 0.055f, 0.6f);
      float rim = exp(-abs(d + 0.75f * line) / line);
      float grazing = 1.0f - sqrt(max(1.0f - edge * edge, 0.0f));
      float fresnel = 0.04f + 0.96f * safe_pow(grazing, 5.0f);
      float spec = edge * edge * (0.045f + 0.14f * lobe) + 0.5f * fresnel * edge;
      spec += payload.color1.a * rim * (0.22f + lobe);
      // Local illumination under a pointer, with a stronger glint at the rim.
      if (all(payload.params.zw >= 0.0f) && all(payload.params.zw <= 1.0f)) {
        float2 delta = payload.rect.xy + payload.params.zw * payload.rect.zw - p;
        float radius = max(width * 1.8f, min(payload.rect.z, payload.rect.w) * 0.42f);
        spec += exp(-dot(delta, delta) / (radius * radius)) * (0.17f + 0.40f * edge);
      }
      spec = clamp(spec * intensity, 0.0f, 1.0f);
      // Inner attenuation keeps the bevel visible on white and preserves tinted highlights.
      float shade = min(intensity, 1.0f) * edge * (0.28f - 0.20f * lobe);
      body.rgb *= 1.0f - shade;
      float3 reflection = payload.color1.a > 0.001f
        ? payload.color1.rgb / payload.color1.a : float3(1.0f);
      float4 lit = mix(body, float4(reflection, 1.0f), spec);
      return clamp(lit, float4(0.0f), float4(lit.a));
    }

    inline float4 eff_liquid_glass(
      constant GPUEffectPayload &payload, float2 p, float opacity, float4 place,
      texture2d<float> backdrop_tex, texture2d<float> blurred_tex,
      sampler linear_smp, device const float4 *cells
    ) {
      float intensity = abs(payload.timing.y) < 1e20f ? clamp(payload.timing.y, 0.0f, 2.0f) : 1.0f;
      if (intensity <= 0.0f) { return float4(0.0f); }
      float strength = min(intensity, 1.0f);
      GlassSurface surface = eff_glass_sdf(p, payload, cells);
      float d = surface.d;
      float cov = clamp(0.5f - d, 0.0f, 1.0f);
      float nominal = clamp(payload.params.x > 0.0f ? payload.params.x : 14.0f, 2.0f, 48.0f);
      float side = min(payload.rect.z, payload.rect.w);
      float thickness = smoothstep(2.0f, 8.0f, side / nominal);
      float width = max(1.0f, min(0.42f * side, nominal * (0.82f + 0.88f * thickness)));
      float4 shadow = float4(0.0f);
      if (payload.shadow_color.a > 0.0f && cov < 1.0f) {
        float4 u = payload.shadow_params;
        float sd = eff_glass_sdf(p - u.xy, payload, cells).d;
        float extent = max(2.0f * u.z, 0.5f);
        float density = smoothstep(-extent, extent, -sd) * (1.0f - cov) * strength;
        if (density > 0.0f && payload.header.z != 1u) {
          float4 sharp = eff_sample_place(backdrop_tex, linear_smp, place, p);
          float4 soft = eff_sample_place(blurred_tex, linear_smp, place, p);
          float contrast = abs(glass_luma(sharp.rgb - soft.rgb));
          density *= 0.82f + 0.18f * thickness + 0.8f * contrast;
        }
        shadow = payload.shadow_color * min(density, 1.0f - cov);
      }
      if (cov <= 0.0f) { return shadow * opacity; }

      float edge = clamp(1.0f + d / width, 0.0f, 1.0f);
      float2 n = float2(0.0f);
      if (edge > 0.0f) {
        float2 dx = float2(0.75f, 0.0f);
        float gx = eff_glass_sdf(p + dx, payload, cells).d
          - eff_glass_sdf(p - dx, payload, cells).d;
        float gy = eff_glass_sdf(p + dx.yx, payload, cells).d
          - eff_glass_sdf(p - dx.yx, payload, cells).d;
        // Allow the gradient to vanish at a saddle between smooth-union members.
        n = float2(gx, gy) / max(length(float2(gx, gy)), 0.5f);
      }
      float2 offset = -n * (width * glass_bend(edge, thickness, intensity));
      float2 q = p + offset;
      float4 sharp = eff_sample_place(backdrop_tex, linear_smp, place, q);
      if (edge > 0.0f) {
        float2 spread = offset * 0.065f;
        sharp.r = min(eff_sample_place(backdrop_tex, linear_smp, place, q - spread).r, sharp.a);
        sharp.b = min(eff_sample_place(backdrop_tex, linear_smp, place, q + spread).b, sharp.a);
      }
      float4 blur = eff_sample_place(blurred_tex, linear_smp, place, q);
      float4 body = glass_material(sharp, blur, surface.tint, payload.header.z,
        edge, thickness, strength);
      float4 lit = glass_lighting(payload, body, p, n, edge, d, width, intensity);
      return (lit * (cov * smoothstep(0.0f, 0.15f, strength)) + shadow) * opacity;
    }
    """#
}
