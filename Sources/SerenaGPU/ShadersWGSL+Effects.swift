extension ShadersWGSL {
  /// WGSL shader implementing all `EffectKind` built-ins (`meshGradient`, `glow`, `pulse`, `grain`,
  /// `shimmer`, `liquidGlass` with polynomial `smin` smooth union, `audioBars`, and `custom`
  /// fallback) matching `MetalShaders+Effects.swift` and `SerenaRef/EffectEvaluator.swift`.
  package static var effectBodyWGSL: String {
    "\(effectCoreWGSL)\n\(WebGPUGlass.source)\n\(effectBarsAndEntryWGSL)"
  }

  private static let effectCoreWGSL = #"""
    const EFFECT_MESH_GRADIENT: u32 = 0u;
    const EFFECT_GLOW: u32 = 1u;
    const EFFECT_PULSE: u32 = 2u;
    const EFFECT_GRAIN: u32 = 3u;
    const EFFECT_SHIMMER: u32 = 4u;
    const EFFECT_LIQUID_GLASS: u32 = 5u;
    const EFFECT_AUDIO_BARS: u32 = 6u;
    const EFFECT_CUSTOM: u32 = 7u;
    const EFFECT_METABALL: u32 = 8u;

    struct EffectPassUniform {
      viewport_time: vec4<f32>,
      flags: vec4<f32>,
      projection: vec4<f32>,
      backdrop_place: vec4<f32>,
      fade: vec4<u32>,
    };

    struct EffectPayload {
      rect: vec4<f32>,
      radii: vec4<f32>,
      clip: vec4<f32>,
      header: vec4<u32>,
      timing: vec4<f32>,
      params: vec4<f32>,
      color0: vec4<f32>,
      color1: vec4<f32>,
      color2: vec4<f32>,
      color3: vec4<f32>,
      shadow_color: vec4<f32>,
      shadow_params: vec4<f32>,
      bars0: vec4<f32>,
      bars1: vec4<f32>,
      bars2: vec4<f32>,
      bars3: vec4<f32>,
    };

    @group(0) @binding(0) var<uniform> pass_u: EffectPassUniform;
    @group(0) @binding(1) var<uniform> payload: EffectPayload;
    @group(0) @binding(2) var backdrop_tex: texture_2d<f32>;
    @group(0) @binding(3) var blurred_tex: texture_2d<f32>;
    @group(0) @binding(4) var linear_smp: sampler;
    @group(0) @binding(5) var<storage, read> effect_arena: array<vec4<f32>>;
    @group(0) @binding(6) var auxiliary0: texture_2d<f32>;
    @group(0) @binding(7) var auxiliary1: texture_2d<f32>;

    fn effect_uniform(i: u32) -> vec4<f32> {
      let count = bitcast<u32>(payload.bars3.y);
      if (i >= count) { return vec4<f32>(0.0); }
      return effect_arena[bitcast<u32>(payload.bars3.x) + i];
    }

    fn effect_sample(slot: u32, uv: vec2<f32>) -> vec4<f32> {
      if (slot == 0u) { return textureSampleLevel(auxiliary0, linear_smp, uv, 0.0); }
      if (slot == 1u) { return textureSampleLevel(auxiliary1, linear_smp, uv, 0.0); }
      return vec4<f32>(0.0);
    }

    struct EffectOut {
      @builtin(position) pos: vec4<f32>,
    };

    fn eff_safe_pow(x: f32, y: f32) -> f32 {
      if (x > 0.0) { return pow(x, y); }
      return select(0.0, 1.0, y == 0.0);
    }

    fn eff_smoothstep(e0: f32, e1: f32, x: f32) -> f32 {
      let denom = e1 - e0;
      if (abs(denom) <= 1e-6) {
        return select(0.0, 1.0, x >= e1);
      }
      let t = clamp((x - e0) / denom, 0.0, 1.0);
      return t * t * (3.0 - 2.0 * t);
    }

    fn eff_valid_rect(r: vec4<f32>) -> bool {
      return abs(r.x) < 1e20 && abs(r.y) < 1e20
        && r.z > 0.0 && r.z < 1e20 && r.w > 0.0 && r.w < 1e20;
    }

    fn eff_draw_bounds() -> vec4<f32> {
      let r = payload.rect;
      if (!eff_valid_rect(r)) { return vec4<f32>(0.0); }
      var min_x = r.x;
      var min_y = r.y;
      var max_x = r.x + r.z;
      var max_y = r.y + r.w;
      let rad = clamp(payload.timing.z, 0.0, 256.0);
      var pad = 1.5;
      if (payload.header.x == EFFECT_LIQUID_GLASS) {
        if (payload.params.y > 0.0 && payload.params.y < 1e20) {
          pad += min(payload.params.y, 4096.0);
        }
        if (payload.shadow_color.a > 0.0) {
          let u = payload.shadow_params;
          pad += 3.0 * u.z + max(abs(u.x), abs(u.y));
        }
      }
      if (payload.header.x == EFFECT_GLOW) {
        pad = rad * 3.0 + 2.0;
      } else if (payload.header.x == EFFECT_PULSE) {
        pad = rad + 2.0;
      }
      let ox = min_x - pad;
      let oy = min_y - pad;
      return vec4<f32>(ox, oy, max((max_x + pad) - ox, 0.0), max((max_y + pad) - oy, 0.0));
    }

    @vertex
    fn vs(@builtin(vertex_index) vi: u32) -> EffectOut {
      var indices = array<u32, 6>(0u, 1u, 2u, 2u, 1u, 3u);
      let ci = indices[min(vi, 5u)];
      let bounds = eff_draw_bounds();
      let corner = vec2<f32>(f32(ci & 1u), f32(ci >> 1u));
      let p = bounds.xy + corner * bounds.zw;
      let size_px = select(
        pass_u.viewport_time.xy, pass_u.projection.zw, pass_u.projection.z > 0.0);
      let local = p - pass_u.projection.xy;
      let nx = local.x / max(size_px.x, 1.0) * 2.0 - 1.0;
      let ny = 1.0 - local.y / max(size_px.y, 1.0) * 2.0;
      var o: EffectOut;
      o.pos = vec4<f32>(nx, ny, 0.0, 1.0);
      return o;
    }

    struct GlassSurface {
      d: f32,
      tint: vec4<f32>,
    };

    fn eff_glass_sdf(pt: vec2<f32>) -> GlassSurface {
      let count = min(bitcast<u32>(payload.bars3.y) / 3u, 8u);
      if (count == 0u) {
        let h = payload.rect.zw * 0.5;
        let d = sd_rounded(pt - (payload.rect.xy + h), h, payload.radii);
        return GlassSurface(d, payload.color0);
      }
      let base_k = select(0.0, min(payload.params.y, 4096.0),
        payload.params.y > 0.0 && payload.params.y < 1e20);
      var surface = GlassSurface(0.0, payload.color0);
      for (var i = 0u; i < count; i++) {
        let r = effect_uniform(3u * i);
        let half_ext = r.zw * 0.5;
        let d = sd_rounded(pt - (r.xy + half_ext), half_ext, effect_uniform(3u * i + 1u));
        let tint = effect_uniform(3u * i + 2u);
        // Coincident members of a morph share a boundary without widening it.
        let raw = select(payload.bars0, payload.bars1, i >= 4u)[i & 3u];
        let loss = select(0.0, min(raw, 1.0),
          payload.header.x == EFFECT_LIQUID_GLASS && raw > 0.0 && raw < 1e20);
        let k = base_k * (1.0 - loss);
        if (i == 0u || k == 0.0) {
          if (i == 0u || d < surface.d) { surface = GlassSurface(d, tint); }
        } else {
          let h = clamp(0.5 + 0.5 * (d - surface.d) / k, 0.0, 1.0);
          surface.d = d + (surface.d - d) * h - k * h * (1.0 - h);
          surface.tint = mix(tint, surface.tint, h);
        }
      }
      return surface;
    }

    fn eff_sample_place(tex: texture_2d<f32>, place: vec4<f32>, world_pt: vec2<f32>) -> vec4<f32> {
      if (place.z <= 0.0 || place.w <= 0.0) { return vec4<f32>(0.0); }
      let uv = clamp((world_pt - place.xy) / place.zw, vec2<f32>(0.0), vec2<f32>(1.0));
      return textureSampleLevel(tex, linear_smp, uv, 0.0);
    }

    fn eff_mesh_gradient(uv: vec2<f32>, shape_cov: f32, opacity: f32) -> vec4<f32> {
      if (shape_cov <= 0.0) { return vec4<f32>(0.0); }
      let speed = select(1.0, payload.params.x, payload.params.x != 0.0);
      let t = payload.timing.x * speed;
      let amp = clamp(payload.timing.y, 0.0, 0.5);
      let wx = sin(uv.y * 3.14159265 + t) * cos(uv.x * 2.0 - t * 0.7) * amp;
      let wy = cos(uv.x * 3.14159265 - t * 0.8) * sin(uv.y * 2.0 + t * 0.6) * amp;
      let u = clamp(uv.x + wx, 0.0, 1.0);
      let v = clamp(uv.y + wy, 0.0, 1.0);
      let su = u * u * (3.0 - 2.0 * u);
      let sv = v * v * (3.0 - 2.0 * v);
      let top = mix(payload.color0, payload.color1, su);
      let bot = mix(payload.color2, payload.color3, su);
      return mix(top, bot, sv) * (shape_cov * opacity);
    }

    fn eff_glow(local: vec2<f32>, d: f32, opacity: f32) -> vec4<f32> {
      let radius = max(payload.timing.z, 1.0);
      let intensity = max(payload.timing.y, 0.0);
      let outside = max(d, 0.0);
      let cut = 1.0 - eff_smoothstep(radius * 2.2, radius * 3.0, outside);
      if (cut <= 0.0) { return vec4<f32>(0.0); }
      let style = payload.header.z;
      if (style == 1u) {
        let core = exp(-abs(d) / max(radius * 0.18, 1.0));
        let halo = exp(-outside / radius) * 0.55;
        let w = clamp((core + halo) * cut * intensity, 0.0, 1.0);
        let core_boost = clamp(core * 0.6 * intensity, 0.0, 1.0);
        let a = clamp(payload.color0.a * w, 0.0, 1.0);
        let boost = payload.color0.a * core_boost * 0.5;
        let rgb = min(payload.color0.rgb * w + vec3<f32>(boost), vec3<f32>(a));
        return vec4<f32>(rgb, a) * opacity;
      }
      if (style == 2u) {
        let is_zero = abs(local.x) < 1e-6 && abs(local.y) < 1e-6;
        let angle = select(
          atan2(local.y, local.x) + payload.timing.x * 1.2,
          payload.timing.x * 1.2,
          is_zero
        );
        let mix_t = 0.5 + 0.5 * sin(angle * 2.0);
        let fallback_c2 = vec4<f32>(
          payload.color0.b, payload.color0.r, payload.color0.g, payload.color0.a);
        let c2 = select(fallback_c2, payload.color1, payload.color1.a > 0.001);
        let tint = mix(payload.color0, c2, mix_t);
        let halo = exp(-outside / radius) * cut;
        let rim = exp(-abs(d) / max(radius * 0.35, 1.0)) * 0.4 * cut;
        let w = clamp((halo + rim) * intensity, 0.0, 1.0);
        return tint * (w * opacity);
      }
      let w = clamp(exp(-outside / radius) * cut * intensity, 0.0, 1.0);
      return payload.color0 * (w * opacity);
    }

    fn eff_pulse(d: f32, opacity: f32) -> vec4<f32> {
      let radius = max(payload.timing.z, 1.0);
      let intensity = max(payload.timing.y, 0.0);
      let time = max(payload.timing.x, 0.0);
      let speed = select(1.0, payload.params.x, payload.params.x > 0.0);
      let phase = fract(time * speed);
      let style = payload.header.z;
      if (style == 1u) {
        let breath = 0.5 - 0.5 * cos(time * speed * 6.28318530);
        let reach = max(radius * (0.35 + 0.65 * breath), 1.0);
        let outside = max(d, 0.0);
        let falloff = exp(-outside / reach)
          * (1.0 - eff_smoothstep(radius * 0.75, radius + 1.0, outside));
        let w = clamp(falloff * (0.35 + 0.65 * breath) * intensity, 0.0, 1.0);
        return payload.color0 * (w * opacity);
      }
      if (style == 2u) {
        let p1 = fract(phase + 0.5);
        let rw = max(radius * 0.12, 1.75);
        let q0 = (d - phase * radius) / rw;
        let q1 = (d - p1 * radius) / rw;
        let r0 = exp(-(q0 * q0)) * (1.0 - phase);
        let r1 = exp(-(q1 * q1)) * (1.0 - p1);
        let mask = eff_smoothstep(-2.0, 0.5, d)
          * (1.0 - eff_smoothstep(radius - 2.0, radius + 1.0, d));
        let w = clamp((r0 + r1) * mask * intensity, 0.0, 1.0);
        return payload.color0 * (w * opacity);
      }
      let ring_dist = phase * radius;
      let ring_w = max(radius * 0.14, 2.0);
      let q = (d - ring_dist) / ring_w;
      let band = exp(-(q * q));
      let mask = (1.0 - phase) * eff_smoothstep(-2.0, 0.5, d)
        * (1.0 - eff_smoothstep(radius - 2.0, radius + 1.0, d));
      let w = clamp(band * mask * intensity, 0.0, 1.0);
      return payload.color0 * (w * opacity);
    }

    fn eff_grain(p: vec2<f32>, shape_cov: f32, opacity: f32) -> vec4<f32> {
      if (shape_cov <= 0.0) { return vec4<f32>(0.0); }
      let intensity = clamp(payload.timing.y, 0.0, 1.0);
      let raw_t = select(
        0.0, min(payload.timing.x, 100000.0), payload.timing.x > 0.0);
      let hx = u32(clamp(floor(p.x), 0.0, 1048575.0));
      let hy = u32(clamp(floor(p.y), 0.0, 1048575.0));
      let ht = u32(clamp(floor(raw_t * 24.0), 0.0, 2400000.0));
      var h = (hx * 73856093u) ^ (hy * 19349663u) ^ (ht * 83492791u);
      h = (h ^ (h >> 16u)) * 0x45d9f3bu;
      h = (h ^ (h >> 16u)) * 0x45d9f3bu;
      h = h ^ (h >> 16u);
      let n = f32(h & 0xFFFFu) / 65535.0;
      let tint = select(vec4<f32>(1.0), payload.color0, payload.color0.a > 0.001);
      return tint * (n * intensity * shape_cov * opacity);
    }

    fn eff_shimmer(uv: vec2<f32>, shape_cov: f32, opacity: f32) -> vec4<f32> {
      if (shape_cov <= 0.0) { return vec4<f32>(0.0); }
      let time = max(payload.timing.x, 0.0);
      let intensity = clamp(payload.timing.y, 0.0, 1.0);
      let speed = select(1.0, payload.params.x, payload.params.x > 0.0);
      let angle = payload.params.y;
      let band_w = select(0.28, clamp(payload.timing.z, 0.05, 1.0), payload.timing.z > 0.0);
      let dir = vec2<f32>(cos(angle), sin(angle));
      let proj = dot(uv - vec2<f32>(0.5), dir) + 0.5;
      let sweep = fract(time * speed) * 2.2 - 0.6;
      let highlight = clamp(1.0 - abs(proj - sweep) / band_w, 0.0, 1.0);
      let soft = highlight * highlight * (3.0 - 2.0 * highlight);
      let tint = select(vec4<f32>(1.0), payload.color0, payload.color0.a > 0.001);
      return tint * (soft * intensity * shape_cov * opacity);
    }
    """#
}

extension ShadersWGSL {
  private static let effectBarsAndEntryWGSL = #"""
    fn eff_fetch_bar(idx: i32) -> f32 {
      let q = idx >> 2u;
      let m = idx & 3;
      var v = payload.bars3;
      if (q == 0) {
        v = payload.bars0;
      } else if (q == 1) {
        v = payload.bars1;
      } else if (q == 2) {
        v = payload.bars2;
      }
      return v[m];
    }

    fn eff_audio_bars(p: vec2<f32>, shape_cov: f32, opacity: f32) -> vec4<f32> {
      if (shape_cov <= 0.0) { return vec4<f32>(0.0); }
      let ucount = select(16u, min(payload.header.z, 16u), payload.header.z > 0u);
      let count = i32(max(ucount, 1u));
      let slot_w = payload.rect.z / f32(count);
      let rel = p - payload.rect.xy;
      let idx = clamp(i32(floor(rel.x / max(slot_w, 1e-4))), 0, count - 1);
      let level = clamp(eff_fetch_bar(idx), 0.0, 1.0);
      let gap_ratio = select(0.32, clamp(payload.params.x, 0.05, 0.8), payload.params.x > 0.0);
      let bar_w = max(slot_w * (1.0 - gap_ratio), 1.0);
      let min_h = min(bar_w, payload.rect.w);
      let bar_h = mix(min_h, payload.rect.w, level);
      let bar_cx = (f32(idx) + 0.5) * slot_w;
      let bar_cy = select(
        payload.rect.w * 0.5, payload.rect.w - bar_h * 0.5, payload.params.y > 0.5);
      let bar_half = vec2<f32>(bar_w * 0.5, bar_h * 0.5);
      let max_pill = min(bar_half.x, bar_half.y);
      let pill_r = select(max_pill, min(payload.timing.z, max_pill), payload.timing.z > 0.0);
      let bd = sd_rounded(rel - vec2<f32>(bar_cx, bar_cy), bar_half, vec4<f32>(pill_r));
      let bar_cov = clamp(0.5 - bd, 0.0, 1.0) * shape_cov;
      if (bar_cov <= 0.0) { return vec4<f32>(0.0); }
      let grad_t = clamp(1.0 - (rel.y - (bar_cy - bar_half.y)) / max(bar_h, 1.0), 0.0, 1.0);
      let top_col = select(payload.color0, payload.color1, payload.color1.a > 0.001);
      return mix(payload.color0, top_col, grad_t) * (bar_cov * opacity);
    }
    """#

  package static let effectEntryWGSL = #"""
    @fragment
    fn fs(v_in: EffectOut) -> @location(0) vec4<f32> {
      if (!eff_valid_rect(payload.rect)) { return vec4<f32>(0.0); }
      let opacity = select(
        0.0, clamp(payload.timing.w, 0.0, 1.0), payload.timing.w > 0.0);
      if (opacity <= 0.0) { return vec4<f32>(0.0); }
      let p = v_in.pos.xy + pass_u.projection.xy;
      let clip_cov = clip_alpha_stops(p, payload.clip, pass_u.fade, pass_u.flags.zw);
      if (clip_cov <= 0.0) { return vec4<f32>(0.0); }

      let half_ext = payload.rect.zw * 0.5;
      let local = p - (payload.rect.xy + half_ext);
      let inv_ext = max(payload.rect.zw, vec2<f32>(1e-4));
      let uv = clamp((p - payload.rect.xy) / inv_ext, vec2<f32>(0.0), vec2<f32>(1.0));
      let d = sd_rounded(local, half_ext, payload.radii);
      let shape_cov = clamp(0.5 - d, 0.0, 1.0);

      let kind = payload.header.x;
      var col = vec4<f32>(0.0);
      if (kind == EFFECT_MESH_GRADIENT) {
        col = eff_mesh_gradient(uv, shape_cov, opacity);
      } else if (kind == EFFECT_GLOW) {
        col = eff_glow(local, d, opacity);
      } else if (kind == EFFECT_PULSE) {
        col = eff_pulse(d, opacity);
      } else if (kind == EFFECT_GRAIN) {
        col = eff_grain(p, shape_cov, opacity);
      } else if (kind == EFFECT_SHIMMER) {
        col = eff_shimmer(uv, shape_cov, opacity);
      } else if (kind == EFFECT_LIQUID_GLASS) {
        col = eff_liquid_glass(p, opacity, pass_u.backdrop_place);
      } else if (kind == EFFECT_METABALL && bitcast<u32>(payload.bars3.y) >= 3u) {
        let surface = eff_glass_sdf(p);
        col = surface.tint * (shape_cov * opacity * clamp(0.5 - surface.d, 0.0, 1.0));
      } else if (kind == EFFECT_AUDIO_BARS) {
        col = eff_audio_bars(p, shape_cov, opacity);
      } else if (shape_cov > 0.0) {
        let c1 = select(payload.color0, payload.color1, payload.color1.a > 0.001);
        let tint = mix(payload.color0, c1, uv.x);
        let w = clamp(payload.timing.y, 0.0, 1.0);
        if (payload.header.y == 0u) {
          let bg = eff_sample_place(backdrop_tex, pass_u.backdrop_place, p);
          col = mix(bg, tint, w) * (shape_cov * opacity);
        } else {
          col = tint * (w * shape_cov * opacity);
        }
      }
      return col * clip_cov;
    }
    """#

  /// Composes a custom WGSL effect shader splicing a user `eval_custom_effect` function.
  package static func customEffectWGSL(body: String) -> String {
    let customEntry = #"""
      @fragment
      fn fs(v_in: EffectOut) -> @location(0) vec4<f32> {
        if (!eff_valid_rect(payload.rect)) { return vec4<f32>(0.0); }
        let opacity = select(
          0.0, clamp(payload.timing.w, 0.0, 1.0), payload.timing.w > 0.0);
        if (opacity <= 0.0) { return vec4<f32>(0.0); }
        let p = v_in.pos.xy + pass_u.projection.xy;
        let clip_cov = clip_alpha_stops(p, payload.clip, pass_u.fade, pass_u.flags.zw);
        if (clip_cov <= 0.0) { return vec4<f32>(0.0); }
        let half_ext = payload.rect.zw * 0.5;
        let local = p - (payload.rect.xy + half_ext);
        let inv_ext = max(payload.rect.zw, vec2<f32>(1e-4));
        let uv = clamp((p - payload.rect.xy) / inv_ext, vec2<f32>(0.0), vec2<f32>(1.0));
        let d = sd_rounded(local, half_ext, payload.radii);
        let shape_cov = clamp(0.5 - d, 0.0, 1.0);
        if (shape_cov <= 0.0) { return vec4<f32>(0.0); }
        let bg = eff_sample_place(backdrop_tex, pass_u.backdrop_place, p);
        let blur_bg = eff_sample_place(blurred_tex, pass_u.backdrop_place, p);
        return eval_custom_effect(p, uv, payload, bg, blur_bg) * (shape_cov * opacity * clip_cov);
      }
      """#
    return "\(clipWGSL)\n\(effectBodyWGSL)\n\(body)\n\(customEntry)"
  }
}
