import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

internal struct ClipFadeContext {
  /// Fade widths `[left, top, right, bottom]` in device pixels.
  var widthsPx: SIMD4<Float>
  /// Origin edges `[left, top, right, bottom]` in device pixels where each edge's fade starts.
  var originsPx: SIMD4<Float>
  /// Clip corner radii `[tl, tr, br, bl]` in device pixels (negative selects squircle).
  var radiiPx: SIMD4<Float>

  static let none = Self(widthsPx: .zero, originsPx: .zero, radiiPx: .zero)

  var isEmpty: Bool {
    widthsPx == .zero && radiiPx == .zero
  }

  func packed(for clipPx: SIMD4<Float>) -> SIMD4<UInt32> {
    guard !isEmpty else { return .zero }
    return GPUInstance.packFade(
      widths: widthsPx, origins: originsPx, clip: clipPx, clipRadii: radiiPx
    )
  }
}

/// Clipped descendants occupy the inside of the stroke. Keep the inset in points for hit
/// testing and subtract it from each signed radius in pixels to keep both arcs concentric.
internal struct NodeContentClip {
  let clipsChildren: Bool
  let rect: LayoutRect
  private let inset: Float

  init(payload: PresentedNodePayload, rect: LayoutRect, borderWidth: Float) {
    clipsChildren =
      payload.visual.clipToBounds || payload.scrollSpec != nil
      || !payload.visual.clipShapePrimitives.isEmpty || !payload.maskChildIDs.isEmpty
    guard clipsChildren, borderWidth.isFinite, borderWidth > 0 else {
      inset = 0
      self.rect = rect
      return
    }
    inset = borderWidth
    self.rect = LayoutRect(
      x: rect.x + inset, y: rect.y + inset,
      width: max(rect.width - 2 * inset, 0), height: max(rect.height - 2 * inset, 0)
    )
  }

  func intersecting(_ parent: LayoutRect) -> LayoutRect {
    clipsChildren ? AppSession.intersectRect(parent, rect) : parent
  }

  func radiiPx(_ outer: SIMD4<Float>, scale: Float) -> SIMD4<Float> {
    guard inset > 0, outer != .zero else { return outer }
    let cut = inset * scale
    func inner(_ r: Float) -> Float {
      r < 0 ? min(r + cut, 0) : max(r - cut, 0)
    }
    return SIMD4(inner(outer.x), inner(outer.y), inner(outer.z), inner(outer.w))
  }
}

internal struct NodeClipState {
  let clipPx: SIMD4<Float>
  let clipFade: SIMD4<UInt32>
  let childClipPt: LayoutRect
  let contentClipPx: SIMD4<Float>
  let childClipFade: ClipFadeContext
  let contentFade: SIMD4<UInt32>

  static func hitOnly(childClipPt: LayoutRect) -> Self {
    Self(
      clipPx: .zero, clipFade: .zero, childClipPt: childClipPt,
      contentClipPx: .zero, childClipFade: .none, contentFade: .zero
    )
  }
}

internal struct EmitContext {
  var inheritedOffset: SIMD2<Float>
  var ancestorExitDelta: SIMD2<Float>
  var clipPt: LayoutRect
  var clipFade: ClipFadeContext
  var inheritedOpacity: Float
  var inEnteringSubtree: Bool = false
  var inExitingSubtree: Bool
  var allowsHitTesting: Bool
  var isVisuallyHidden: Bool
  var transform: HitTransform = .identity
  var ancestorClips: [HitClip] = []
  var isDeferredScreenTravel: Bool = false
  var layerScopeID: UInt64 = 0
}

/// Stateless clip-fade, reveal-clip, and image-geometry resolver used by `SceneEncoder`.
internal enum SceneClipResolver {
  internal static func applyRevealClipIfNeeded(
    presented: PresentedNode,
    rect: LayoutRect,
    context: EmitContext,
    scale: Float
  ) -> EmitContext {
    guard presented.revealEdge != .none && presented.revealProgress < 0.999 else {
      return context
    }
    let p = Float(min(max(presented.revealProgress, 0.0), 1.0))
    let feather = Float(max(presented.revealFeather, 0.0))
    let revealRect: LayoutRect
    var widthsPx = SIMD4<Float>.zero
    var originsPx = SIMD4<Float>.zero
    switch presented.revealEdge {
    case .none:
      return context
    case .leading:
      let adv = rect.x + (rect.width + feather) * p
      let w = min(max(adv - rect.x, 0.0), rect.width)
      revealRect = LayoutRect(x: rect.x, y: rect.y, width: w, height: rect.height)
      widthsPx = SIMD4(0, 0, feather * scale, 0)
      originsPx = SIMD4(0, 0, adv * scale, 0)
    case .trailing:
      let adv = rect.x + rect.width - (rect.width + feather) * p
      let left = max(rect.x, min(adv, rect.x + rect.width))
      revealRect = LayoutRect(
        x: left, y: rect.y, width: max(rect.x + rect.width - left, 0.0), height: rect.height
      )
      widthsPx = SIMD4(feather * scale, 0, 0, 0)
      originsPx = SIMD4(adv * scale, 0, 0, 0)
    case .top:
      let adv = rect.y + (rect.height + feather) * p
      let h = min(max(adv - rect.y, 0.0), rect.height)
      revealRect = LayoutRect(x: rect.x, y: rect.y, width: rect.width, height: h)
      widthsPx = SIMD4(0, 0, 0, feather * scale)
      originsPx = SIMD4(0, 0, 0, adv * scale)
    case .bottom:
      let adv = rect.y + rect.height - (rect.height + feather) * p
      let top = max(rect.y, min(adv, rect.y + rect.height))
      revealRect = LayoutRect(
        x: rect.x, y: top, width: rect.width, height: max(rect.y + rect.height - top, 0.0)
      )
      widthsPx = SIMD4(0, feather * scale, 0, 0)
      originsPx = SIMD4(0, adv * scale, 0, 0)
    }
    var updated = context
    updated.clipPt = AppSession.intersectRect(context.clipPt, revealRect)
    if feather > 0.0 {
      var mergedWidths = context.clipFade.widthsPx
      var mergedOrigins = context.clipFade.originsPx
      for edge in 0..<4 where widthsPx[edge] > 0.0 {
        mergedWidths[edge] = widthsPx[edge]
        mergedOrigins[edge] = originsPx[edge]
      }
      updated.clipFade = ClipFadeContext(
        widthsPx: mergedWidths, originsPx: mergedOrigins, radiiPx: context.clipFade.radiiPx
      )
    }
    return updated
  }

  internal static func resolveNodeClipState(
    visual: NodeVisual,
    content: NodeContentClip,
    radiiPx: SIMD4<Float>,
    openedLayer: Bool,
    hasTransform: Bool,
    context: EmitContext,
    scale: Float
  ) -> NodeClipState {
    let baseClipPt = hasTransform ? RetainedSceneTree.unclippedLayoutRect : context.clipPt
    let baseFade = hasTransform ? ClipFadeContext.none : context.clipFade
    let clipPx = scaledClip(baseClipPt, scale: scale)
    let clipFade = baseFade.packed(for: clipPx)
    let childClipPt = content.intersecting(baseClipPt)
    let contentClipPx = scaledClip(childClipPt, scale: scale)
    let childClipFade = resolveChildClipFade(
      visual: visual, clipsChildren: content.clipsChildren, openedLayer: openedLayer,
      parentClipPx: clipPx, parentClipFade: baseFade,
      nodeRectPx: scaledRect(content.rect, scale: scale),
      nodeRadiiPx: radiiPx, childClipPx: contentClipPx, scale: scale
    )
    return NodeClipState(
      clipPx: clipPx, clipFade: clipFade, childClipPt: childClipPt,
      contentClipPx: contentClipPx, childClipFade: childClipFade,
      contentFade: childClipFade.packed(for: contentClipPx)
    )
  }

  internal static func needsNestedClipLayer(
    visual: NodeVisual,
    content: NodeContentClip,
    radiiPx: SIMD4<Float>,
    parentClipPx: SIMD4<Float>,
    context: EmitContext,
    scale: Float
  ) -> Bool {
    guard content.clipsChildren && !context.clipFade.isEmpty else { return false }
    let childClipPx = scaledClip(content.intersecting(context.clipPt), scale: scale)
    let outer = context.clipFade
    let eps: Float = 1e-3
    if outer.radiiPx != .zero {
      let sameBounds =
        abs(childClipPx.x - parentClipPx.x) <= eps && abs(childClipPx.y - parentClipPx.y) <= eps
        && abs(childClipPx.z - parentClipPx.z) <= eps && abs(childClipPx.w - parentClipPx.w) <= eps
      if radiiPx != .zero || !sameBounds { return true }
    }
    let rectPx = scaledRect(content.rect, scale: scale)
    let nodeEdgesPx = SIMD4<Float>(rectPx.x, rectPx.y, rectPx.x + rectPx.z, rectPx.y + rectPx.w)
    let ownWidthsPx = sanitizedFadeWidthsPx(visual.clipFade, scale: scale)
    for edge in 0..<4 {
      let outerReach = remainingFadeReach(
        edge: edge, width: outer.widthsPx[edge], origin: outer.originsPx[edge], clip: childClipPx
      )
      let innerReach = remainingFadeReach(
        edge: edge, width: ownWidthsPx[edge], origin: nodeEdgesPx[edge], clip: childClipPx
      )
      if outerReach > 0.0 && innerReach > 0.0 { return true }
    }
    return false
  }

  internal static func resolveChildClipFade(
    visual: NodeVisual,
    clipsChildren: Bool,
    openedLayer: Bool,
    parentClipPx: SIMD4<Float>,
    parentClipFade: ClipFadeContext,
    nodeRectPx: SIMD4<Float>,
    nodeRadiiPx: SIMD4<Float>,
    childClipPx: SIMD4<Float>,
    scale: Float
  ) -> ClipFadeContext {
    let baseFade = openedLayer ? ClipFadeContext.none : parentClipFade
    guard clipsChildren else { return baseFade }
    let nodeEdgesPx = SIMD4<Float>(
      nodeRectPx.x, nodeRectPx.y, nodeRectPx.x + nodeRectPx.z, nodeRectPx.y + nodeRectPx.w
    )
    let ownWidthsPx = sanitizedFadeWidthsPx(visual.clipFade, scale: scale)
    var widths = SIMD4<Float>.zero
    var origins = SIMD4<Float>.zero
    for edge in 0..<4 {
      let outerReach = remainingFadeReach(
        edge: edge, width: baseFade.widthsPx[edge], origin: baseFade.originsPx[edge],
        clip: childClipPx
      )
      let innerReach = remainingFadeReach(
        edge: edge, width: ownWidthsPx[edge], origin: nodeEdgesPx[edge], clip: childClipPx
      )
      if innerReach > outerReach && innerReach > 0.0 {
        widths[edge] = ownWidthsPx[edge]
        origins[edge] = nodeEdgesPx[edge]
      } else if outerReach > 0.0 {
        widths[edge] = baseFade.widthsPx[edge]
        origins[edge] = baseFade.originsPx[edge]
      }
    }
    let maskedNodeRadii =
      nodeRadiiPx == .zero
      ? .zero : maskCornerRadii(nodeRadiiPx, clipped: childClipPx, source: nodeEdgesPx)
    let maskedBaseRadii =
      baseFade.radiiPx == .zero
      ? .zero : maskCornerRadii(baseFade.radiiPx, clipped: childClipPx, source: parentClipPx)
    var nextRadii = SIMD4<Float>.zero
    for corner in 0..<4 {
      nextRadii[corner] =
        abs(maskedNodeRadii[corner]) >= abs(maskedBaseRadii[corner])
        ? maskedNodeRadii[corner] : maskedBaseRadii[corner]
    }
    return ClipFadeContext(widthsPx: widths, originsPx: origins, radiiPx: nextRadii)
  }

  internal static func scaledRect(_ rect: LayoutRect, scale: Float) -> SIMD4<Float> {
    SIMD4(rect.x * scale, rect.y * scale, rect.width * scale, rect.height * scale)
  }

  internal static func scaledClip(_ clip: LayoutRect, scale: Float) -> SIMD4<Float> {
    if clip == RetainedSceneTree.unclippedLayoutRect { return GPUInstance.noClip }
    return SIMD4(
      clip.x * scale, clip.y * scale, (clip.x + clip.width) * scale, (clip.y + clip.height) * scale
    )
  }

  private static func sanitizedFadeWidthsPx(_ clipFade: SIMD4<Float>, scale: Float) -> SIMD4<Float>
  {
    SIMD4<Float>(
      AppSession.finiteNonNegative(clipFade.w) * scale,
      AppSession.finiteNonNegative(clipFade.x) * scale,
      AppSession.finiteNonNegative(clipFade.y) * scale,
      AppSession.finiteNonNegative(clipFade.z) * scale
    )
  }

  private static func remainingFadeReach(
    edge: Int, width: Float, origin: Float, clip: SIMD4<Float>
  ) -> Float {
    guard width.isFinite && width > 0.0 && origin.isFinite && clip[edge].isFinite else {
      return 0.0
    }
    let consumed = edge < 2 ? (clip[edge] - origin) : (origin - clip[edge])
    return consumed.isFinite ? max(width - max(consumed, 0.0), 0.0) : 0.0
  }

  private static func maskCornerRadii(
    _ radiiPx: SIMD4<Float>, clipped: SIMD4<Float>, source: SIMD4<Float>
  ) -> SIMD4<Float> {
    let eps: Float = 1e-3
    let keepL = abs(clipped.x - source.x) <= eps
    let keepT = abs(clipped.y - source.y) <= eps
    let keepR = abs(clipped.z - source.z) <= eps
    let keepB = abs(clipped.w - source.w) <= eps
    return SIMD4<Float>(
      (keepL && keepT) ? radiiPx.x : 0.0,
      (keepR && keepT) ? radiiPx.y : 0.0,
      (keepR && keepB) ? radiiPx.z : 0.0,
      (keepL && keepB) ? radiiPx.w : 0.0
    )
  }

  internal static func resolveImageGeometry(
    image: ResolvedNodeImage,
    rectPx: SIMD4<Float>
  ) -> (rect: SIMD4<Float>, uv: SIMD4<Float>)? {
    let imgW = image.imageWidth
    let imgH = image.imageHeight
    guard imgW > 0 && imgH > 0,
      rectPx.x.isFinite && rectPx.y.isFinite && rectPx.z.isFinite && rectPx.w.isFinite,
      rectPx.z > 0.0 && rectPx.w > 0.0
    else {
      return nil
    }
    let originX = max(image.atlasOriginX, 0)
    let originY = max(image.atlasOriginY, 0)
    let fullUV = SIMD4<Float>(Float(originX), Float(originY), Float(imgW), Float(imgH))
    switch image.contentMode {
    case .stretch:
      return (rectPx, fullUV)
    case .fit:
      let imgAspect = Double(imgW) / Double(imgH)
      let boxAspect = Double(rectPx.z) / Double(rectPx.w)
      let fitW = imgAspect > boxAspect ? rectPx.z : Float(Double(rectPx.w) * imgAspect)
      let fitH = imgAspect > boxAspect ? Float(Double(rectPx.z) / imgAspect) : rectPx.w
      guard fitW.isFinite && fitH.isFinite && fitW > 0.0 && fitH > 0.0 else { return nil }
      let drawRect = SIMD4<Float>(
        rectPx.x + (rectPx.z - fitW) * 0.5, rectPx.y + (rectPx.w - fitH) * 0.5, fitW, fitH
      )
      return (drawRect, fullUV)
    case .fill:
      let imgAspect = Double(imgW) / Double(imgH)
      let boxAspect = Double(rectPx.z) / Double(rectPx.w)
      var cropX = originX
      var cropY = originY
      var cropW = imgW
      var cropH = imgH
      if imgAspect > boxAspect {
        cropW = Int(min(max((Double(imgH) * boxAspect).rounded(), 1.0), Double(imgW)))
        cropX = originX + (imgW - cropW) / 2
      } else if imgAspect < boxAspect {
        cropH = Int(min(max((Double(imgW) / boxAspect).rounded(), 1.0), Double(imgH)))
        cropY = originY + (imgH - cropH) / 2
      }
      return (rectPx, SIMD4<Float>(Float(cropX), Float(cropY), Float(cropW), Float(cropH)))
    }
  }
}
