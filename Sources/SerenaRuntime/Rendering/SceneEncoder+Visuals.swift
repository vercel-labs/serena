import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

extension SceneEncoder {
  internal func emitNodeVisuals(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    shadow: NodeShadow,
    clipState: NodeClipState,
    openedLayer: Bool,
    opacity: Float,
    context: EmitContext,
    deferFocusRing: Bool,
    state: EncodeState
  ) {
    let visual = payload.visual
    let scale = state.scale
    let clipPx = clipState.clipPx
    let selfFade: SIMD4<UInt32> = openedLayer ? .zero : clipState.clipFade
    if case .analytic(let shadowRadii) = shadow {
      emitNodeShadowIfNeeded(
        presented: presented, rectPx: rectPx, radiiPx: shadowRadii,
        clipPx: clipPx, clipFade: selfFade, opacity: opacity, scale: scale
      )
    }
    if visual.effectSpec?.phase != .backdrop && visual.effectSpec?.kind != .liquidGlass {
      effectEmitter.emitIfNeeded(
        visual: visual, presented: presented, rect: rect, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: selfFade, opacity: opacity, scale: scale,
        timestamp: state.timestamp, context: context, beforeBackground: true, into: &instanceBuffer
      )
    }
    let hasImage = payload.resolvedImage != nil
    let hasCanvas = !visual.canvasPrimitives.isEmpty
    let deferBorder = hasImage || hasCanvas
    emitNodeBackground(
      visual: visual, presented: presented, rectPx: rectPx, radiiPx: radiiPx,
      clipPx: clipPx, clipFade: selfFade, opacity: opacity, scale: scale, deferBorder: deferBorder
    )
    if let resolvedImage = payload.resolvedImage {
      resolvedImage.emit(
        rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: selfFade, opacity: opacity, into: &instanceBuffer
      )
    }
    CanvasEmitter.emitPrimitives(
      visual.canvasPrimitives, textInstances: payload.canvasTextInstances,
      resolvedImages: payload.canvasResolvedImages,
      rect: rect, scale: scale, clipPx: clipState.contentClipPx,
      clipFade: clipState.contentFade, opacity: opacity, dashPhase: presented.lineDashPhase,
      into: &instanceBuffer
    )
    if visual.effectSpec?.phase != .backdrop && visual.effectSpec?.kind != .liquidGlass {
      effectEmitter.emitIfNeeded(
        visual: visual, presented: presented, rect: rect, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: selfFade, opacity: opacity, scale: scale,
        timestamp: state.timestamp, context: context, beforeBackground: false,
        into: &instanceBuffer
      )
    }
    if deferBorder {
      let borderWidthPx = max(Float(presented.borderWidth), 0) * scale
      let borderColor = presented.borderColor.scaledOpacity(by: opacity)
      if rectPx.z > 0 && rectPx.w > 0 && borderWidthPx > 0 && borderColor.alpha > 0 {
        Self.emitBorderRect(
          rectPx: rectPx, radiiPx: radiiPx, borderColor: borderColor,
          borderWidthPx: borderWidthPx, clipPx: clipPx, clipFade: selfFade,
          opacity: opacity, into: &instanceBuffer
        )
      }
    }
    if rectPx.z > 0 && rectPx.w > 0 && !payload.sharedTextInstances.backgrounds.isEmpty {
      emitInlineBackgrounds(
        payload: payload, rect: rect, clipState: clipState, opacity: opacity, state: state
      )
    }
    emitTextAndSelection(
      payload: payload, presented: presented, rect: rect, rectPx: rectPx,
      clipState: clipState, opacity: opacity, scale: scale, reducedMotion: state.reducedMotion
    )
    if !deferFocusRing {
      emitNodeFocusRingIfNeeded(
        visual: visual, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: selfFade, opacity: opacity, scale: scale
      )
    }
  }

  internal func emitDeferredFocusRingAndFinish(
    _ frame: EmitFrame,
    sceneTree: RetainedSceneTree,
    motionScene: borrowing MotionScene,
    scroll: ScrollCoordinator,
    state: inout EncodeState
  ) {
    let visual = frame.payload.visual
    let hasMasks = !visual.clipShapePrimitives.isEmpty || !frame.payload.maskChildIDs.isEmpty
    let hasChildren = !frame.childIDs.isEmpty
    guard frame.canPaint, hasChildren || hasMasks,
      visual.focusRingColor.alpha > 0, visual.focusRingWidth > 0
    else {
      finishEmitFrame(frame, state: &state)
      return
    }
    let scale = state.scale
    let rectPx = SceneClipResolver.scaledRect(frame.rect, scale: scale)
    let resolved = sceneTree.resolvePresented(
      for: frame.payload, inExitingSubtree: frame.isNodeExiting,
      motionScene: motionScene, hasScrollContainers: !scroll.isEmpty
    )?.0
    let radiiPx: SIMD4<Float> =
      if let presented = resolved {
        Self.resolvedRadiiPx(visual: visual, presented: presented, scale: scale)
      } else {
        visual.cornerRadii * scale
      }
    if hasMasks && !frame.transformInfo.hasTransform {
      finishEmitFrame(frame, state: &state)
      let parentClipPx = SceneClipResolver.scaledClip(frame.parentContext.clipPt, scale: scale)
      let parentFade = frame.parentContext.clipFade.packed(for: parentClipPx)
      let ringOpacity: Float =
        if let presented = resolved {
          Self.combinedOpacity(
            for: visual, presented: presented, inherited: frame.parentContext.inheritedOpacity
          )
        } else {
          frame.parentContext.inheritedOpacity * visual.opacity
        }
      emitNodeFocusRingIfNeeded(
        visual: visual, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: parentClipPx, clipFade: parentFade, opacity: ringOpacity, scale: scale
      )
    } else if frame.openedMaskLayer {
      instanceBuffer.append(GPUInstance.layerEnd())
      let selfFade: SIMD4<UInt32> = frame.openedLayer ? .zero : frame.clipState.clipFade
      emitNodeFocusRingIfNeeded(
        visual: visual, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: frame.clipState.clipPx, clipFade: selfFade,
        opacity: frame.drawOpacity, scale: scale
      )
      if frame.openedLayer { instanceBuffer.append(GPUInstance.layerEnd()) }
      state.activePath.remove(frame.payload.nodeID)
    } else {
      let selfFade: SIMD4<UInt32> = frame.openedLayer ? .zero : frame.clipState.clipFade
      emitNodeFocusRingIfNeeded(
        visual: visual, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: frame.clipState.clipPx, clipFade: selfFade,
        opacity: frame.drawOpacity, scale: scale
      )
      finishEmitFrame(frame, state: &state)
    }
  }

  internal func transitionEmitFrameToMaskStage(
    _ frame: inout EmitFrame,
    sceneTree: RetainedSceneTree,
    scroll: ScrollCoordinator,
    state: inout EncodeState
  ) {
    if frame.pushedScrollOrigin {
      state.scrollOrigins.removeLast()
      if frame.canPaint {
        scroll.emitOverlayScrollBarsIfNeeded(
          sceneTree: sceneTree, payload: frame.payload, rect: frame.rect,
          clipState: frame.clipState, opacity: frame.drawOpacity, scale: state.scale,
          into: &instanceBuffer
        )
      }
    }
    frame.maskStage = 1
    guard frame.canPaint else {
      frame.nextMaskIndex = frame.payload.maskChildIDs.count
      return
    }
    let rectPx = SceneClipResolver.scaledRect(frame.rect, scale: state.scale)
    if !frame.payload.visual.clipShapePrimitives.isEmpty {
      instanceBuffer.append(
        GPUInstance.layerBegin(
          rect: rectPx, opacity: 1.0, blendMode: .destinationIn, clip: GPUInstance.noClip
        )
      )
      CanvasEmitter.emitPrimitives(
        frame.payload.visual.clipShapePrimitives,
        textInstances: frame.payload.clipShapeTextInstances,
        resolvedImages: frame.payload.clipShapeResolvedImages,
        rect: frame.rect, scale: state.scale, clipPx: GPUInstance.noClip,
        clipFade: .zero, opacity: 1.0, into: &instanceBuffer
      )
      instanceBuffer.append(GPUInstance.layerEnd())
    }
    guard !frame.payload.maskChildIDs.isEmpty else { return }
    instanceBuffer.append(
      GPUInstance.layerBegin(
        rect: rectPx, opacity: 1.0, blendMode: .destinationIn, clip: GPUInstance.noClip)
    )
    frame.openedMaskLayer = true
    let rawOffset = frame.parentContext.inheritedOffset + frame.ownOffset
    let maskOffset = SIMD2<Float>(
      rawOffset.x.isFinite ? rawOffset.x : 0.0,
      rawOffset.y.isFinite ? rawOffset.y : 0.0
    )
    frame.maskContext = EmitContext(
      inheritedOffset: maskOffset,
      ancestorExitDelta: frame.parentContext.ancestorExitDelta,
      clipPt: RetainedSceneTree.unclippedLayoutRect,
      clipFade: .none,
      inheritedOpacity: 1.0,
      inExitingSubtree: frame.isNodeExiting,
      allowsHitTesting: false,
      isVisuallyHidden: false,
      transform: frame.transformInfo.worldTransform,
      ancestorClips: frame.transformInfo.ancestorClips
    )
  }

  internal func finishEmitFrame(_ frame: EmitFrame, state: inout EncodeState) {
    if frame.openedMaskLayer { instanceBuffer.append(GPUInstance.layerEnd()) }
    if frame.openedLayer { instanceBuffer.append(GPUInstance.layerEnd()) }
    state.activePath.remove(frame.payload.nodeID)
  }

  internal func emitBackdropBlurIfNeeded(
    presented: PresentedNode,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float
  ) {
    let sigma = Float(max(presented.backdropBlur, 0.0))
    guard sigma > 0.05 && rectPx.z > 0 && rectPx.w > 0 else { return }
    instanceBuffer.append(
      GPUInstance.backdropBlur(
        rect: rectPx, radii: radiiPx, sigma: sigma * scale,
        opacity: opacity, clip: clipPx, fade: clipFade
      )
    )
  }

  private func emitNodeBackground(
    visual: NodeVisual,
    presented: PresentedNode,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float,
    deferBorder: Bool
  ) {
    guard rectPx.z > 0 && rectPx.w > 0 else { return }
    let borderWidthPx = deferBorder ? 0.0 : (max(Float(presented.borderWidth), 0) * scale)
    let borderColor = deferBorder ? Color.clear : presented.borderColor.scaledOpacity(by: opacity)

    if let gradient = visual.gradient {
      gradientEmitter.emit(
        gradient, rectPx: rectPx, radiiPx: radiiPx, clipPx: clipPx, clipFade: clipFade,
        opacity: opacity, scale: scale, borderColor: borderColor, borderWidthPx: borderWidthPx,
        into: &instanceBuffer
      )
      return
    }
    if visual.effectSpec?.kind == .liquidGlass { return }
    let baseFill = visual.liveBackground?.value ?? presented.fill
    let fillColor = baseFill.scaledOpacity(by: opacity)
    if fillColor.alpha > 0 || (borderWidthPx > 0 && borderColor.alpha > 0) {
      instanceBuffer.append(
        GPUInstance(
          rect: rectPx, radii: radiiPx, fill: fillColor.simd, border: borderColor.simd,
          params: SIMD4(borderWidthPx, PrimitiveKind.rect.shaderValue, 0.5, opacity),
          uv: .zero, clip: clipPx, fade: clipFade
        )
      )
    }
  }

  private func emitNodeFocusRingIfNeeded(
    visual: NodeVisual,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float
  ) {
    guard rectPx.z > 0 && rectPx.w > 0,
      visual.focusRingColor.alpha > 0, visual.focusRingWidth > 0
    else {
      return
    }
    let ringWidthPx = max(visual.focusRingWidth, 0) * scale
    let outsetPx = max(visual.focusRingOutset, 0) * scale
    let ringColor = visual.focusRingColor.scaledOpacity(by: opacity)
    guard ringWidthPx > 0 && ringColor.alpha > 0 else { return }
    let inflatedRect = SIMD4<Float>(
      rectPx.x - outsetPx, rectPx.y - outsetPx,
      rectPx.z + outsetPx * 2.0, rectPx.w + outsetPx * 2.0
    )
    let inflatedRadii = Self.inflateFocusRingRadii(radiiPx, by: outsetPx)
    Self.emitBorderRect(
      rectPx: inflatedRect, radiiPx: inflatedRadii, borderColor: ringColor,
      borderWidthPx: ringWidthPx, clipPx: clipPx, clipFade: clipFade,
      opacity: opacity, into: &instanceBuffer
    )
  }

}

extension SceneEncoder {
  private func emitTextAndSelection(
    payload: PresentedNodePayload, presented: PresentedNode, rect: LayoutRect,
    rectPx: SIMD4<Float>, clipState: NodeClipState, opacity: Float, scale: Float,
    reducedMotion: Bool
  ) {
    let visual = payload.visual
    if !visual.selectionHighlightRects.isEmpty, rectPx.z > 0 && rectPx.w > 0 {
      emitTextRects(
        visual.selectionHighlightRects, role: .selection, color: visual.selectionHighlightColor,
        payload: payload, rect: rect, clipState: clipState, opacity: opacity, scale: scale
      )
    }
    emitNodeText(
      payload: payload, presented: presented, rect: rect, rectPx: rectPx,
      clipPx: clipState.contentClipPx, clipFade: clipState.contentFade,
      opacity: opacity, scale: scale, reducedMotion: reducedMotion
    )
    if !visual.imeUnderlineRects.isEmpty {
      emitTextRects(
        visual.imeUnderlineRects, role: .underline, color: visual.caretColor,
        payload: payload, rect: rect, clipState: clipState, opacity: opacity, scale: scale
      )
    }
    // The insertion point sits above glyphs, including the prompt of an empty field.
    if !visual.caretRects.isEmpty {
      hasCaret = true
      guard caretVisible else { return }
      emitTextRects(
        visual.caretRects, role: .caret, color: visual.caretColor,
        payload: payload, rect: rect, clipState: clipState, opacity: opacity, scale: scale
      )
    }
  }

  private enum TextRectRole { case selection, caret, underline }

  private func emitTextRects(
    _ rects: [LayoutRect], role: TextRectRole, color: Color, payload: PresentedNodePayload,
    rect: LayoutRect,
    clipState: NodeClipState, opacity: Float, scale: Float
  ) {
    guard color.alpha > 0 else { return }
    let fill = color.scaledOpacity(by: opacity).simd
    let clipPx = clipState.contentClipPx
    let clipFade = clipState.contentFade
    let originX = rect.x + payload.contentInsetOrigin.x
    let originY = rect.y + payload.contentInsetOrigin.y
    for sel in rects {
      guard sel.width.isFinite && sel.height.isFinite && sel.width > 0 && sel.height > 0,
        sel.x.isFinite && sel.y.isFinite
      else {
        continue
      }
      // Snap shared line edges together. Round stroke thickness independently so the
      // insertion point and marked text stay crisp as fractional glyph advances change.
      let left = ((originX + sel.x) * scale).rounded()
      let bottom = ((originY + (sel.y + sel.height)) * scale).rounded()
      let top = ((originY + sel.y) * scale).rounded()
      let right = ((originX + (sel.x + sel.width)) * scale).rounded()
      let w = role == .caret ? (sel.width * scale).rounded() : right - left
      let h = role == .underline ? (sel.height * scale).rounded() : bottom - top
      guard left.isFinite, bottom.isFinite, w.isFinite, h.isFinite else { continue }
      let height = max(1, h)
      let selPx = SIMD4<Float>(left, bottom - height, max(1, w), height)
      instanceBuffer.append(
        GPUInstance(
          rect: selPx, radii: .zero, fill: fill, border: .zero,
          params: SIMD4(0, PrimitiveKind.rect.shaderValue, 0.5, 1.0),
          uv: .zero, clip: clipPx, fade: clipFade
        )
      )
    }
  }

  private func emitNodeText(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float,
    reducedMotion: Bool
  ) {
    guard rectPx.z > 0 && rectPx.w > 0 else { return }
    let dx = (rect.x + payload.contentInsetOrigin.x) * scale
    let dy = (rect.y + payload.contentInsetOrigin.y) * scale
    let tintColor: Color? =
      (payload.textContentTransition == .interpolate && presented.foregroundColor.alpha > 0.001)
      ? presented.foregroundColor : nil

    if let tt = payload.textTransition, presented.contentTransitionProgress < 0.999 {
      let t = Float(min(max(presented.contentTransitionProgress, 0.0), 1.0))
      if tt.mode == .interpolate {
        emitShiftedTextInstances(
          tt.outgoingInstances, dx: dx, dy: dy, clipPx: clipPx, clipFade: clipFade,
          opacity: opacity * (1.0 - t), tintColor: tintColor
        )
        emitShiftedTextInstances(
          tt.incomingInstances, dx: dx, dy: dy, clipPx: clipPx, clipFade: clipFade,
          opacity: opacity * t, tintColor: tintColor
        )
        return
      }
      emitShiftedTextInstances(
        tt.staticInstances, dx: dx, dy: dy, clipPx: clipPx, clipFade: clipFade,
        opacity: opacity, tintColor: nil
      )
      let rollClip = Self.intersectPixelClip(clipPx, withRectPx: rectPx)
      let rollDist: Float = reducedMotion ? 0.0 : (tt.lineHeightPx * 0.85)
      let dir: Float = tt.mode == .numericTextDown ? 1.0 : -1.0
      emitShiftedTextInstances(
        tt.outgoingInstances, dx: dx, dy: dy + dir * rollDist * t,
        clipPx: rollClip, clipFade: clipFade, opacity: opacity * (1.0 - t), tintColor: nil
      )
      emitShiftedTextInstances(
        tt.incomingInstances, dx: dx, dy: dy - dir * rollDist * (1.0 - t),
        clipPx: rollClip, clipFade: clipFade, opacity: opacity * t, tintColor: nil
      )
      return
    }
    let shared = payload.sharedTextInstances
    guard !shared.isEmpty else { return }
    emitShiftedTextInstances(
      shared.instances, dx: dx, dy: dy, clipPx: clipPx, clipFade: clipFade,
      opacity: opacity, tintColor: tintColor
    )
  }

  private func emitShiftedTextInstances(
    _ templates: [GPUInstance],
    dx: Float,
    dy: Float,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    tintColor: Color?
  ) {
    guard !templates.isEmpty && opacity > 0.001 else { return }
    let glyphKind = PrimitiveKind.glyph.shaderValue
    let tintSIMD = tintColor?.scaledOpacity(by: opacity).simd
    for template in templates {
      var inst = template
      inst.rect.x += dx
      inst.rect.y += dy
      if inst.params.y == glyphKind && inst.radii.w > 0 {
        inst.radii.x += dx
        inst.radii.y += dy
      }
      if let tintSIMD, inst.params.y == glyphKind {
        inst.fill = tintSIMD
      } else if opacity < 1.0 {
        inst.fill *= opacity
      }
      // Windfoil encodes the outline record index in the glyph's border channel.
      if opacity < 1.0, inst.params.y == PrimitiveKind.rect.shaderValue { inst.border *= opacity }
      inst.clip = clipPx
      inst.fade = clipFade
      instanceBuffer.append(inst)
    }
  }
}
