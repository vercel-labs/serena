extension MetalShaders {
  /// Metal Shading Language (MSL) shader suite for `PrimitiveKind.effect` covering built-in
  /// effects (`meshGradient`, `glow`, `pulse`, `grain`, `shimmer`, `liquidGlass` with polynomial
  /// smooth union, metaballs, and audio bars).
  static var effectsMSL: String {
    "\(effectsCoreMSL)\n\(MetalGlass.source)\n\(effectsEntryMSL)"
  }

  private static let effectsCoreMSL = #"""
    constant uint EFFECT_MESH_GRADIENT = 0u;
    constant uint EFFECT_GLOW = 1u;
    constant uint EFFECT_PULSE = 2u;
    constant uint EFFECT_GRAIN = 3u;
    constant uint EFFECT_SHIMMER = 4u;
    constant uint EFFECT_LIQUID_GLASS = 5u;
    constant uint EFFECT_AUDIO_BARS = 6u;
    constant uint EFFECT_CUSTOM = 7u;
    constant uint EFFECT_METABALL = 8u;

    struct EffectPassUniform {
      float4 viewport_time;
      float4 flags;
      float4 projection;
      float4 backdrop_place;
      uint4 fade;
    };
    static_assert(sizeof(EffectPassUniform) == 80, "EffectPassUniform must be 80 bytes");

    struct GPUEffectPayload {
      float4 rect;
      float4 radii;
      float4 clip;
      uint4 header;
      float4 timing;
      float4 params;
      float4 color0;
      float4 color1;
      float4 color2;
      float4 color3;
      float4 shadow_color;
      float4 shadow_params;
      float4 bars0;
      float4 bars1;
      float4 bars2;
      float4 bars3;
    };
    static_assert(sizeof(GPUEffectPayload) == 256, "GPUEffectPayload must be 256 bytes");

    struct EffectOut {
      float4 pos [[position]];
    };

    inline float eff_smoothstep(float e0, float e1, float x) {
      float denom = e1 - e0;
      if (abs(denom) <= 1e-6f) {
        return (x >= e1) ? 1.0f : 0.0f;
      }
      float t = clamp((x - e0) / denom, 0.0f, 1.0f);
      return t * t * (3.0f - 2.0f * t);
    }

    inline bool eff_valid_rect(float4 r) {
      return isfinite(r.x) && isfinite(r.y) && isfinite(r.z) && isfinite(r.w)
        && r.z > 0.0f && r.w > 0.0f;
    }

    inline float4 eff_draw_bounds(constant GPUEffectPayload &payload) {
      float4 r = payload.rect;
      if (!eff_valid_rect(r)) { return float4(0.0f); }
      float min_x = r.x;
      float min_y = r.y;
      float max_x = r.x + r.z;
      float max_y = r.y + r.w;
      float rad = clamp(payload.timing.z, 0.0f, 256.0f);
      float pad = 1.5f;
      if (payload.header.x == EFFECT_LIQUID_GLASS) {
        if (payload.params.y > 0 && payload.params.y < 1e20f) {
          pad += min(payload.params.y, 4096.0f);
        }
        if (payload.shadow_color.a > 0) {
          float4 u = payload.shadow_params;
          pad += 3.0f * u.z + max(abs(u.x), abs(u.y));
        }
      }
      if (payload.header.x == EFFECT_GLOW) {
        pad = rad * 3.0f + 2.0f;
      } else if (payload.header.x == EFFECT_PULSE) {
        pad = rad + 2.0f;
      }
      float ox = min_x - pad;
      float oy = min_y - pad;
      return float4(ox, oy, max((max_x + pad) - ox, 0.0f), max((max_y + pad) - oy, 0.0f));
    }

    vertex EffectOut effect_vs(
      uint vi [[vertex_id]],
      constant EffectPassUniform &pass_u [[buffer(0)]],
      constant GPUEffectPayload &payload [[buffer(1)]]
    ) {
      float4 bounds = eff_draw_bounds(payload);
      float2 corner = float2(float(vi & 1u), float(vi >> 1u));
      float2 p = bounds.xy + corner * bounds.zw;
      float2 size_px = (pass_u.projection.z > 0.0f)
        ? pass_u.projection.zw
        : pass_u.viewport_time.xy;
      float2 local = p - pass_u.projection.xy;
      float nx = local.x / max(size_px.x, 1.0f) * 2.0f - 1.0f;
      float ny = 1.0f - local.y / max(size_px.y, 1.0f) * 2.0f;
      EffectOut o;
      o.pos = float4(nx, ny, 0.0f, 1.0f);
      return o;
    }

    struct GlassSurface {
      float d;
      float4 tint;
    };

    inline GlassSurface eff_glass_sdf(
      float2 pt, constant GPUEffectPayload &payload, device const float4 *cells
    ) {
      uint count = min(as_type<uint>(payload.bars3.y) / 3u, 8u);
      if (count == 0u) {
        float2 h = payload.rect.zw * 0.5f;
        float d = sd_rounded(pt - (payload.rect.xy + h), h, payload.radii);
        return GlassSurface{d, payload.color0};
      }
      float base_k = (payload.params.y > 0 && payload.params.y < 1e20f)
        ? min(payload.params.y, 4096.0f) : 0;
      GlassSurface surface{0, payload.color0};
      for (uint i = 0; i < count; ++i) {
        float4 r = cells[3u * i];
        float2 half_ext = r.zw * 0.5f;
        float d = sd_rounded(pt - (r.xy + half_ext), half_ext, cells[3u * i + 1u]);
        float4 tint = cells[3u * i + 2u];
        // Coincident members of a morph share a boundary without widening it.
        float raw = (i < 4u ? payload.bars0 : payload.bars1)[i & 3u];
        float loss = (payload.header.x == EFFECT_LIQUID_GLASS && raw > 0.0f && raw < 1e20f)
          ? min(raw, 1.0f) : 0.0f;
        float k = base_k * (1.0f - loss);
        if (i == 0 || k == 0) {
          if (i == 0 || d < surface.d) { surface = GlassSurface{d, tint}; }
        } else {
          float h = clamp(0.5f + 0.5f * (d - surface.d) / k, 0.0f, 1.0f);
          surface.d = d + (surface.d - d) * h - k * h * (1.0f - h);
          surface.tint = mix(tint, surface.tint, h);
        }
      }
      return surface;
    }

    inline float4 eff_sample_place(
      texture2d<float> tex,
      sampler linear_smp,
      float4 place,
      float2 world_pt
    ) {
      if (place.z <= 0.0f || place.w <= 0.0f) { return float4(0.0f); }
      float2 uv = clamp((world_pt - place.xy) / place.zw, float2(0.0f), float2(1.0f));
      return tex.sample(linear_smp, uv, level(0.0f));
    }

    inline float4 eff_mesh_gradient(
      constant GPUEffectPayload &payload,
      float2 uv,
      float shape_cov,
      float opacity
    ) {
      if (shape_cov <= 0.0f) { return float4(0.0f); }
      float speed = (payload.params.x != 0.0f) ? payload.params.x : 1.0f;
      float t = payload.timing.x * speed;
      float amp = clamp(payload.timing.y, 0.0f, 0.5f);
      float wx = sin(uv.y * 3.14159265f + t) * cos(uv.x * 2.0f - t * 0.7f) * amp;
      float wy = cos(uv.x * 3.14159265f - t * 0.8f) * sin(uv.y * 2.0f + t * 0.6f) * amp;
      float u = clamp(uv.x + wx, 0.0f, 1.0f);
      float v = clamp(uv.y + wy, 0.0f, 1.0f);
      float su = u * u * (3.0f - 2.0f * u);
      float sv = v * v * (3.0f - 2.0f * v);
      float4 top = mix(payload.color0, payload.color1, su);
      float4 bot = mix(payload.color2, payload.color3, su);
      return mix(top, bot, sv) * (shape_cov * opacity);
    }

    inline float4 eff_glow(
      constant GPUEffectPayload &payload,
      float2 local,
      float d,
      float opacity
    ) {
      float radius = max(payload.timing.z, 1.0f);
      float intensity = max(payload.timing.y, 0.0f);
      float outside = max(d, 0.0f);
      float cut = 1.0f - eff_smoothstep(radius * 2.2f, radius * 3.0f, outside);
      if (cut <= 0.0f) { return float4(0.0f); }
      uint style = payload.header.z;
      if (style == 1u) {
        float core = exp(-abs(d) / max(radius * 0.18f, 1.0f));
        float halo = exp(-outside / radius) * 0.55f;
        float w = clamp((core + halo) * cut * intensity, 0.0f, 1.0f);
        float core_boost = clamp(core * 0.6f * intensity, 0.0f, 1.0f);
        float a = clamp(payload.color0.a * w, 0.0f, 1.0f);
        float boost = payload.color0.a * core_boost * 0.5f;
        float3 rgb = min(payload.color0.rgb * w + float3(boost), float3(a));
        return float4(rgb, a) * opacity;
      }
      if (style == 2u) {
        float angle = (abs(local.x) < 1e-6f && abs(local.y) < 1e-6f)
          ? (payload.timing.x * 1.2f)
          : (atan2(local.y, local.x) + payload.timing.x * 1.2f);
        float mix_t = 0.5f + 0.5f * sin(angle * 2.0f);
        float4 c2 = (payload.color1.a > 0.001f)
          ? payload.color1
          : float4(payload.color0.b, payload.color0.r, payload.color0.g, payload.color0.a);
        float4 tint = mix(payload.color0, c2, mix_t);
        float halo = exp(-outside / radius) * cut;
        float rim = exp(-abs(d) / max(radius * 0.35f, 1.0f)) * 0.4f * cut;
        float w = clamp((halo + rim) * intensity, 0.0f, 1.0f);
        return tint * (w * opacity);
      }
      float w = clamp(exp(-outside / radius) * cut * intensity, 0.0f, 1.0f);
      return payload.color0 * (w * opacity);
    }

    inline float4 eff_pulse(constant GPUEffectPayload &payload, float d, float opacity) {
      float radius = max(payload.timing.z, 1.0f);
      float intensity = max(payload.timing.y, 0.0f);
      float time = max(payload.timing.x, 0.0f);
      float speed = (payload.params.x > 0.0f) ? payload.params.x : 1.0f;
      float phase = fract(time * speed);
      uint style = payload.header.z;
      if (style == 1u) {
        float breath = 0.5f - 0.5f * cos(time * speed * 6.28318530f);
        float reach = max(radius * (0.35f + 0.65f * breath), 1.0f);
        float outside = max(d, 0.0f);
        float falloff = exp(-outside / reach)
          * (1.0f - eff_smoothstep(radius * 0.75f, radius + 1.0f, outside));
        float w = clamp(falloff * (0.35f + 0.65f * breath) * intensity, 0.0f, 1.0f);
        return payload.color0 * (w * opacity);
      }
      if (style == 2u) {
        float p1 = fract(phase + 0.5f);
        float rw = max(radius * 0.12f, 1.75f);
        float q0 = (d - phase * radius) / rw;
        float q1 = (d - p1 * radius) / rw;
        float r0 = exp(-(q0 * q0)) * (1.0f - phase);
        float r1 = exp(-(q1 * q1)) * (1.0f - p1);
        float mask = eff_smoothstep(-2.0f, 0.5f, d)
          * (1.0f - eff_smoothstep(radius - 2.0f, radius + 1.0f, d));
        float w = clamp((r0 + r1) * mask * intensity, 0.0f, 1.0f);
        return payload.color0 * (w * opacity);
      }
      float ring_dist = phase * radius;
      float ring_w = max(radius * 0.14f, 2.0f);
      float q = (d - ring_dist) / ring_w;
      float band = exp(-(q * q));
      float mask = (1.0f - phase) * eff_smoothstep(-2.0f, 0.5f, d)
        * (1.0f - eff_smoothstep(radius - 2.0f, radius + 1.0f, d));
      float w = clamp(band * mask * intensity, 0.0f, 1.0f);
      return payload.color0 * (w * opacity);
    }

    inline float4 eff_grain(
      constant GPUEffectPayload &payload,
      float2 p,
      float shape_cov,
      float opacity
    ) {
      if (shape_cov <= 0.0f) { return float4(0.0f); }
      float intensity = clamp(payload.timing.y, 0.0f, 1.0f);
      float raw_t = (isfinite(payload.timing.x) && payload.timing.x > 0.0f)
        ? min(payload.timing.x, 100000.0f)
        : 0.0f;
      uint hx = uint(clamp(floor(p.x), 0.0f, 1048575.0f));
      uint hy = uint(clamp(floor(p.y), 0.0f, 1048575.0f));
      uint ht = uint(clamp(floor(raw_t * 24.0f), 0.0f, 2400000.0f));
      uint h = (hx * 73856093u) ^ (hy * 19349663u) ^ (ht * 83492791u);
      h = (h ^ (h >> 16u)) * 0x45d9f3bu;
      h = (h ^ (h >> 16u)) * 0x45d9f3bu;
      h = h ^ (h >> 16u);
      float n = float(h & 0xFFFFu) / 65535.0f;
      float4 tint = (payload.color0.a > 0.001f) ? payload.color0 : float4(1.0f);
      return tint * (n * intensity * shape_cov * opacity);
    }

    inline float4 eff_shimmer(
      constant GPUEffectPayload &payload,
      float2 uv,
      float shape_cov,
      float opacity
    ) {
      if (shape_cov <= 0.0f) { return float4(0.0f); }
      float time = max(payload.timing.x, 0.0f);
      float intensity = clamp(payload.timing.y, 0.0f, 1.0f);
      float speed = (payload.params.x > 0.0f) ? payload.params.x : 1.0f;
      float angle = payload.params.y;
      float band_w = (payload.timing.z > 0.0f) ? clamp(payload.timing.z, 0.05f, 1.0f) : 0.28f;
      float2 dir = float2(cos(angle), sin(angle));
      float proj = dot(uv - float2(0.5f), dir) + 0.5f;
      float sweep = fract(time * speed) * 2.2f - 0.6f;
      float highlight = clamp(1.0f - abs(proj - sweep) / band_w, 0.0f, 1.0f);
      float soft = highlight * highlight * (3.0f - 2.0f * highlight);
      float4 tint = (payload.color0.a > 0.001f) ? payload.color0 : float4(1.0f);
      return tint * (soft * intensity * shape_cov * opacity);
    }
    """#
}

extension MetalShaders {
  private static let effectsEntryMSL = #"""
    inline float eff_fetch_bar(constant GPUEffectPayload &payload, int idx) {
      int q = idx >> 2;
      int m = idx & 3;
      float4 v = (q == 0) ? payload.bars0
        : ((q == 1) ? payload.bars1 : ((q == 2) ? payload.bars2 : payload.bars3));
      return v[m];
    }

    inline float4 eff_audio_bars(
      constant GPUEffectPayload &payload,
      float2 p,
      float shape_cov,
      float opacity
    ) {
      if (shape_cov <= 0.0f) { return float4(0.0f); }
      uint ucount = (payload.header.z > 0u) ? min(payload.header.z, 16u) : 16u;
      int count = int(max(ucount, 1u));
      float slot_w = payload.rect.z / float(count);
      float2 rel = p - payload.rect.xy;
      int idx = clamp(int(floor(rel.x / max(slot_w, 1e-4f))), 0, count - 1);
      float level = clamp(eff_fetch_bar(payload, idx), 0.0f, 1.0f);
      float gap_ratio = (payload.params.x > 0.0f) ? clamp(payload.params.x, 0.05f, 0.8f) : 0.32f;
      float bar_w = max(slot_w * (1.0f - gap_ratio), 1.0f);
      float min_h = min(bar_w, payload.rect.w);
      float bar_h = mix(min_h, payload.rect.w, level);
      float bar_cx = (float(idx) + 0.5f) * slot_w;
      float bar_cy = (payload.params.y > 0.5f)
        ? (payload.rect.w - bar_h * 0.5f)
        : (payload.rect.w * 0.5f);
      float2 bar_half = float2(bar_w * 0.5f, bar_h * 0.5f);
      float max_pill = min(bar_half.x, bar_half.y);
      float pill_r = (payload.timing.z > 0.0f) ? min(payload.timing.z, max_pill) : max_pill;
      float bd = sd_rounded(rel - float2(bar_cx, bar_cy), bar_half, float4(pill_r));
      float bar_cov = clamp(0.5f - bd, 0.0f, 1.0f) * shape_cov;
      if (bar_cov <= 0.0f) { return float4(0.0f); }
      float grad_t = clamp(1.0f - (rel.y - (bar_cy - bar_half.y)) / max(bar_h, 1.0f), 0.0f, 1.0f);
      float4 top_col = (payload.color1.a > 0.001f) ? payload.color1 : payload.color0;
      return mix(payload.color0, top_col, grad_t) * (bar_cov * opacity);
    }

    fragment float4 effect_fs(
      EffectOut v_in [[stage_in]],
      constant EffectPassUniform &pass_u [[buffer(0)]],
      constant GPUEffectPayload &payload [[buffer(1)]],
      device const float4 *arena [[buffer(2)]],
      texture2d<float> backdrop_tex [[texture(0)]],
      texture2d<float> blurred_tex [[texture(1)]],
      sampler linear_smp [[sampler(0)]]
    ) {
      if (!eff_valid_rect(payload.rect)) { return float4(0.0f); }
      float opacity = isfinite(payload.timing.w) ? clamp(payload.timing.w, 0.0f, 1.0f) : 0.0f;
      if (opacity <= 0.0f) { return float4(0.0f); }
      float2 p = v_in.pos.xy + pass_u.projection.xy;
      float clip_cov = clip_alpha_stops(p, payload.clip, pass_u.fade, pass_u.flags.zw);
      if (clip_cov <= 0.0f) { return float4(0.0f); }

      float2 half_ext = payload.rect.zw * 0.5f;
      float2 local = p - (payload.rect.xy + half_ext);
      float2 uv = clamp((p - payload.rect.xy) / max(payload.rect.zw, float2(1e-4f)), 0.0f, 1.0f);
      float d = sd_rounded(local, half_ext, payload.radii);
      float shape_cov = clamp(0.5f - d, 0.0f, 1.0f);

      uint kind = payload.header.x;
      float4 col = float4(0.0f);
      if (kind == EFFECT_MESH_GRADIENT) {
        col = eff_mesh_gradient(payload, uv, shape_cov, opacity);
      } else if (kind == EFFECT_GLOW) {
        col = eff_glow(payload, local, d, opacity);
      } else if (kind == EFFECT_PULSE) {
        col = eff_pulse(payload, d, opacity);
      } else if (kind == EFFECT_GRAIN) {
        col = eff_grain(payload, p, shape_cov, opacity);
      } else if (kind == EFFECT_SHIMMER) {
        col = eff_shimmer(payload, uv, shape_cov, opacity);
      } else if (kind == EFFECT_LIQUID_GLASS) {
        col = eff_liquid_glass(
          payload, p, opacity, pass_u.backdrop_place, backdrop_tex, blurred_tex, linear_smp,
          arena + as_type<uint>(payload.bars3.x));
      } else if (kind == EFFECT_METABALL && as_type<uint>(payload.bars3.y) >= 3u) {
        GlassSurface surface = eff_glass_sdf(p, payload, arena + as_type<uint>(payload.bars3.x));
        col = surface.tint * (shape_cov * opacity * clamp(0.5f - surface.d, 0.0f, 1.0f));
      } else if (kind == EFFECT_AUDIO_BARS) {
        col = eff_audio_bars(payload, p, shape_cov, opacity);
      } else if (shape_cov > 0.0f) {
        float4 c1 = (payload.color1.a > 0.001f) ? payload.color1 : payload.color0;
        float4 tint = mix(payload.color0, c1, uv.x);
        float w = clamp(payload.timing.y, 0.0f, 1.0f);
        if (payload.header.y == 0u) {
          float4 bg = eff_sample_place(backdrop_tex, linear_smp, pass_u.backdrop_place, p);
          col = mix(bg, tint, w) * (shape_cov * opacity);
        } else {
          col = tint * (w * shape_cov * opacity);
        }
      }
      return col * clip_cov;
    }
    """#

}
