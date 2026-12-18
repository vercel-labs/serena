import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

/// Explicit unions group like shapes even when interleaved. Independently composited layers
/// and surfaces with different optical variants or chrome need separate backdrop captures.
private struct GlassGroupKey: Hashable {
  let container: NodeID
  let union: GlassEffectKey?
  let shape: GlassShapeKind?
  let style: UInt32
  let border: Bool
  let shadow: Bool

  init?(_ spec: NodeEffectSpec, payload: GPUEffectPayload) {
    guard let id = spec.glassContainerID, spec.kind == .liquidGlass,
      spec.glassShape != .other,
      spec.glassUnionID != nil || spec.glassContainerSpacing > 0
    else { return nil }
    container = id
    union = spec.glassUnionID
    shape = union == nil ? nil : spec.glassShape
    style = spec.style
    border = payload.color1.w > 0
    shadow = payload.shadowColor.w > 0
  }
}

private struct PendingGlassGroup {
  let payloadIndex: Int
  let instanceIndex: Int
  let clipFade: SIMD4<UInt32>
  let layerScopeID: UInt64
  let spacingPx: Float
}

/// `@RenderActor` leaf encoder owning `GPUEffectPayload` emission, interactive `LiquidGlass`
/// pointer reflection, and smooth unions of glass siblings.
@RenderActor
internal final class EffectEmitter {
  internal let effects = EffectFrame()
  private var pendingGlassByContainerScratch: [GlassGroupKey: PendingGlassGroup] = [:]
  private var interactiveGlassBounds = UniqueArray<SIMD4<Float>>()
  internal var isPointerPressed = false
  internal var activePointerPositionPt: SIMD2<Float>? = nil
  internal var hasAnimatedEffects: Bool = false

  internal func setPointerPosition(_ position: SIMD2<Float>?) {
    if let p = position, p.x.isFinite && p.y.isFinite {
      activePointerPositionPt = p
    } else {
      activePointerPositionPt = nil
    }
  }

  internal func beginFrame() {
    effects.reset()
    interactiveGlassBounds.removeAll()
    pendingGlassByContainerScratch.removeAll(keepingCapacity: true)
    hasAnimatedEffects = false
  }

  internal func emitIfNeeded(
    visual: NodeVisual,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float,
    timestamp: Double,
    context: EmitContext,
    beforeBackground: Bool,
    samplesParentBackdrop: Bool = false,
    interactiveTransform: HitTransform? = nil,
    reducedMotion: Bool = false,
    resolvedGlass: Bool = false,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard let spec = visual.effectSpec,
      spec.drawsBeforeBackground == beforeBackground,
      rectPx.z > 0.0 && rectPx.w > 0.0 && opacity > 0.0
    else {
      return
    }
    if spec.animated { hasAnimatedEffects = true }

    var payload = buildPayload(
      spec: spec, presented: presented, rectPx: rectPx,
      radiiPx: radiiPx, clipPx: clipPx, opacity: opacity, scale: scale, timestamp: timestamp
    )
    var group: GlassGroupKey?
    if spec.kind == .liquidGlass {
      if !reducedMotion && !resolvedGlass && spec.usesGlassPresence && presented.phase != .present {
        let progress = Float(presented.revealProgress)
        payload.timing.y *= progress
        payload.timing.z *= progress
      }
      prepareGlass(
        &payload, spec: spec, rect: rect, scale: scale, context: context,
        worldTransform: interactiveTransform ?? context.transform, resolved: resolvedGlass
      )
      if let key = GlassGroupKey(spec, payload: payload) {
        if samplesParentBackdrop {
          pendingGlassByContainerScratch.removeValue(forKey: key)
        } else if mergeGlass(
          key: key, payload: payload, clipFade: clipFade,
          scale: scale, context: context, instances: &instances
        ) {
          return
        } else {
          group = key
        }
      }
    }
    let payloadIndex = effects.append(
      payload, uniforms: spec.uniforms, auxiliary0: spec.auxiliary0, auxiliary1: spec.auxiliary1)
    if spec.kind == .metaball {
      writeMetaballs(spec, rect: rectPx, scale: scale, at: payloadIndex)
    }
    let instanceIndex = instances.count
    instances.append(
      GPUInstance.effect(
        payloadIndex: payloadIndex, payload: payload,
        samplesParentBackdrop: samplesParentBackdrop, fade: clipFade)
    )

    if let group {
      pendingGlassByContainerScratch[group] = PendingGlassGroup(
        payloadIndex: payloadIndex, instanceIndex: instanceIndex,
        clipFade: clipFade, layerScopeID: context.layerScopeID,
        spacingPx: spec.glassContainerSpacing * scale
      )
    }
  }

  private func writeMetaballs(
    _ spec: NodeEffectSpec, rect: SIMD4<Float>, scale: Float, at slot: Int
  ) {
    var cells = InlineArray<24, SIMD4<Float>>(repeating: .zero)
    let count = min(8, spec.metaballs.count / 2)
    for index in 0..<count {
      cells[index * 3] = spec.metaballs[index * 2] * scale + SIMD4(rect.x, rect.y, 0, 0)
      cells[index * 3 + 1] = spec.metaballs[index * 2 + 1] * scale
      cells[index * 3 + 2] = spec.color0.simd
    }
    effects.writeUniforms(cells.span.extracting(0..<(count * 3)), at: slot)
  }

  private func computeLocalPointerUV(
    in rect: LayoutRect,
    worldTransform: HitTransform
  ) -> SIMD2<Float> {
    guard let ptr = activePointerPositionPt, rect.width > 0.0 && rect.height > 0.0 else {
      return SIMD2(-1.0, -1.0)
    }
    let localPtr: SIMD2<Float>
    if worldTransform.isIdentity {
      localPtr = ptr
    } else if let inv = worldTransform.inverse {
      localPtr = inv.apply(to: ptr)
    } else {
      return SIMD2(-1.0, -1.0)
    }
    let uv = (localPtr - rect.origin) / rect.size
    guard uv.x >= 0, uv.y >= 0, uv.x <= 1, uv.y <= 1 else { return SIMD2(-1, -1) }
    return uv
  }

  private func buildPayload(
    spec: NodeEffectSpec,
    presented: PresentedNode,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    opacity: Float,
    scale: Float,
    timestamp: Double
  ) -> GPUEffectPayload {
    let resolved = resolveParams(
      spec: spec, presented: presented, scale: scale
    )
    var bars0 = SIMD4<Float>.zero
    var bars1 = SIMD4<Float>.zero
    var bars2 = SIMD4<Float>.zero
    var bars3 = SIMD4<Float>.zero
    if let liveBars = spec.liveBars {
      (bars0, bars1, bars2, bars3) = liveBars.snapshotSIMD()
    }
    return GPUEffectPayload(
      rect: rectPx, radii: radiiPx, clip: clipPx,
      kind: spec.kind,
      phase: spec.kind == .liquidGlass ? .backdrop : spec.phase,
      style: spec.style,
      customShaderID: spec.customShaderID,
      time: min(max(Float(timestamp), -.greatestFiniteMagnitude), .greatestFiniteMagnitude),
      intensity: resolved.intensity,
      radius: resolved.radiusPx,
      opacity: opacity,
      params: resolved.params,
      color0: spec.color0.simd, color1: spec.color1.simd,
      color2: spec.color2.simd, color3: spec.color3.simd,
      shadowColor: spec.kind == .liquidGlass ? presented.shadowColor.simd : .zero,
      shadowParams: spec.kind == .liquidGlass
        ? SIMD4(
          Float(presented.shadowOffset.x) * scale, Float(presented.shadowOffset.y) * scale,
          min(max(Float(presented.shadowSigma) * scale, 0), 256), 0
        ) : .zero,
      bars0: bars0, bars1: bars1, bars2: bars2, bars3: bars3
    )
  }

  private func resolveParams(
    spec: NodeEffectSpec,
    presented: PresentedNode,
    scale: Float
  ) -> (intensity: Float, radiusPx: Float, params: SIMD4<Float>) {
    var intensity = spec.intensity
    var radiusPx: Float
    if spec.kind == .liquidGlass {
      let animBlur = Float(max(presented.backdropBlur, 0.0))
      radiusPx = (animBlur > 0.05 ? animBlur : spec.radius) * scale
    } else if spec.kind == .shimmer {
      radiusPx = spec.radius
    } else {
      radiusPx = spec.radius * scale
    }
    var p0: Float =
      switch spec.kind {
      case .liquidGlass: (spec.param0 > 0.0 ? spec.param0 : 14.0) * scale
      case .meshGradient, .pulse, .shimmer: spec.speed
      default: spec.param0
      }
    var p1 = spec.kind == .metaball ? min(spec.param1 * scale, 4096) : spec.param1
    var ptrU: Float = -1.0
    var ptrV: Float = -1.0
    if let liveU = spec.liveUniforms?.value {
      p0 = liveU.x
      p1 = liveU.y
      if spec.kind == .custom {
        ptrU = liveU.z
        ptrV = liveU.w
      } else {
        if liveU.z > 0.0 { intensity = liveU.z }
        if liveU.w > 0.0 {
          radiusPx = (spec.kind == .shimmer) ? liveU.w : (liveU.w * scale)
        }
      }
    }
    return (intensity, radiusPx, SIMD4(p0, p1, ptrU, ptrV))
  }
}

extension EffectEmitter {
  private func prepareGlass(
    _ payload: inout GPUEffectPayload, spec: NodeEffectSpec,
    rect: LayoutRect, scale: Float, context: EmitContext,
    worldTransform: HitTransform, resolved: Bool
  ) {
    let shapeRect = resolved ? rect : spec.glassShape.bounds(in: rect)
    if !resolved && (spec.glassShape == .circle || spec.glassShape == .capsule) {
      payload.rect = shapeRect.simd * scale
      payload.radii = spec.glassShape.radii(in: payload.rect, signedLike: payload.radii.x)
    }
    guard spec.isInteractiveGlass else { return }
    includeInteractiveBounds(shapeRect, transform: worldTransform)
    let uv = computeLocalPointerUV(in: shapeRect, worldTransform: worldTransform)
    guard uv.x >= 0, Self.contains(uv, size: shapeRect.size * scale, radii: payload.radii),
      pointerInsideClips(context, scale: scale)
    else { return }
    payload.params.z = uv.x
    payload.params.w = uv.y
    if isPointerPressed { payload.timing.y = min(payload.timing.y * 1.35, 8) }
  }

  private func pointerInsideClips(_ context: EmitContext, scale: Float) -> Bool {
    // Each transform starts another local clip space. A pointer under an occluded
    // portion of the lens must not light the visible portion.
    let uv = computeLocalPointerUV(in: context.clipPt, worldTransform: context.transform)
    guard uv.x >= 0, uv.x < 1, uv.y < 1 else { return false }
    let radii = context.clipFade.radiiPx
    if radii != .zero && !Self.contains(uv, size: context.clipPt.size * scale, radii: radii) {
      return false
    }
    for clip in context.ancestorClips {
      let point = computeLocalPointerUV(in: clip.rect, worldTransform: clip.transform)
      guard point.x >= 0, point.x < 1, point.y < 1 else { return false }
    }
    return true
  }

  private static func contains(
    _ uv: SIMD2<Float>, size: SIMD2<Float>, radii: SIMD4<Float>
  ) -> Bool {
    let half = size * 0.5
    let i = uv.y < 0.5 ? (uv.x < 0.5 ? 0 : 1) : (uv.x < 0.5 ? 3 : 2)
    let radius = min(abs(radii[i]), min(half.x, half.y))
    if radius == 0 { return true }
    let delta = (uv * 2 - 1) * half
    let x = max(abs(delta.x) - half.x + radius, 0) / radius
    let y = max(abs(delta.y) - half.y + radius, 0) / radius
    if radii[i] < 0 { return x * x * x * x + y * y * y * y <= 1 }
    return x * x + y * y <= 1
  }

  private func includeInteractiveBounds(_ rect: LayoutRect, transform t: HitTransform) {
    let half = rect.size * 0.5
    let center = t.apply(to: rect.origin + half)
    let extent = SIMD2(
      abs(t.a) * half.x + abs(t.c) * half.y,
      abs(t.b) * half.x + abs(t.d) * half.y
    )
    let lo = center - extent
    let hi = center + extent
    guard lo.x.isFinite, lo.y.isFinite, hi.x.isFinite, hi.y.isFinite else { return }
    interactiveGlassBounds.append(SIMD4(lo.x, lo.y, hi.x, hi.y))
  }

  /// Keep disjoint lenses separate so empty space between controls can stay idle.
  internal func hasInteractiveGlass(at point: SIMD2<Float>?) -> Bool {
    guard let point else { return false }
    for i in 0..<interactiveGlassBounds.count {
      let bounds = interactiveGlassBounds[i]
      if point.x >= bounds.x, point.x <= bounds.z, point.y >= bounds.y, point.y <= bounds.w {
        return true
      }
    }
    return false
  }

  private func mergeGlass(
    key: GlassGroupKey, payload: GPUEffectPayload, clipFade: SIMD4<UInt32>,
    scale: Float, context: EmitContext, instances: inout UniqueArray<GPUInstance>
  ) -> Bool {
    guard let prev = pendingGlassByContainerScratch[key],
      prev.layerScopeID == context.layerScopeID, prev.clipFade == clipFade,
      prev.payloadIndex < effects.count, prev.instanceIndex < instances.count
    else { return false }
    let slot = prev.payloadIndex
    var merged = effects[slot]
    guard merged.clip == payload.clip, abs(merged.timing.w - payload.timing.w) < 1e-3,
      abs(min(merged.timing.y, 1) - min(payload.timing.y, 1)) < 1e-3
    else { return false }
    let a = merged.rect
    let b = payload.rect
    let x = min(a.x, b.x)
    let y = min(a.y, b.y)
    let width = max(a.x + a.z, b.x + b.z) - x
    let height = max(a.y + a.w, b.y + b.w) - y
    guard width.isFinite, height.isFinite, width > 0, height > 0 else { return false }
    let bounds = SIMD4(x, y, width, height)
    if let shape = key.shape {
      if shape == .roundedRect && merged.radii != payload.radii { return false }
      if shape == .capsule || shape == .circle {
        merged.radii = shape.radii(in: bounds, signedLike: merged.radii.x)
      }
    } else {
      guard appendSmoothMember(&merged, payload, slot: slot) else { return false }
      // At the midpoint of a gap, polynomial smooth-min subtracts k/4 from gap/2.
      merged.params.y = min(prev.spacingPx * 2, 4096)
    }
    merged.rect = bounds
    if merged.params.z >= 0 || payload.params.z >= 0 {
      let unionPt = LayoutRect(
        x: x / scale, y: y / scale, width: width / scale, height: height / scale)
      let uv = computeLocalPointerUV(in: unionPt, worldTransform: context.transform)
      merged.params.z = uv.x
      merged.params.w = uv.y
      merged.timing.y = max(merged.timing.y, payload.timing.y)
    }
    effects.updateGlass(at: slot, with: merged)
    instances[prev.instanceIndex] = GPUInstance.effect(
      payloadIndex: slot, payload: merged, fade: clipFade)
    return true
  }

  private func appendSmoothMember(
    _ merged: inout GPUEffectPayload, _ payload: GPUEffectPayload, slot: Int
  ) -> Bool {
    var count = Int(merged.arenaCount)
    guard count <= 21, count % 3 == 0 else { return false }
    var cells = InlineArray<24, SIMD4<Float>>(repeating: .zero)
    if count == 0 {
      cells[0] = merged.rect
      cells[1] = merged.radii
      cells[2] = merged.color0
      count = 3
    } else {
      let start = Int(merged.arenaOffset)
      for i in 0..<count { cells[i] = effects.arena[start + i] }
    }
    // Suppress just the new member's smoothing when coincident with an earlier
    // surface. A global k adjustment would also collapse unrelated liquid bridges.
    let member = count / 3
    let b = payload.rect
    var suppression: Float = 0
    for i in 0..<member {
      let a = cells[i * 3]
      let dx = a.x - b.x + (a.z - b.z) * 0.5
      let dy = a.y - b.y + (a.w - b.w) * 0.5
      let span = max(0.5, min(min(a.z, a.w), min(b.z, b.w)) * 0.5)
      suppression = max(suppression, 1 - max(abs(dx), abs(dy)) / span)
    }
    if member < 4 {
      merged.bars0[member] = suppression
    } else {
      merged.bars1[member - 4] = suppression
    }
    cells[count] = payload.rect
    cells[count + 1] = payload.radii
    cells[count + 2] = payload.color0
    return effects.writeUniforms(cells.span.extracting(0..<(count + 3)), at: slot)
  }
}
