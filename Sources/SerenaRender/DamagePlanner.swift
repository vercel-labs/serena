/// Reason why `DamagePlanner` fell back to redrawing the whole frame.
package enum WholeFrameReason: Sendable, Equatable {
  case firstFrame
  case viewportChanged
  case clearColorChanged
  case globalsFlagsChanged
  case unsupportedClearColor
  case backdropBlurPresent
  case effectSlotPresent
  case externalTexturePresent
  case turnedLayerPresent
  case blurredLayerPresent
  case unbalancedLayers
  case layerStructureChanged
  case invalidated
}

/// Outcome of partial-damage planning for one frame.
package enum KeptDraw: Sendable, Equatable {
  /// Kept framebuffer is current: only `rects` (`<= 4`) need redrawing; empty array skips redraw.
  case partial([PixelRect])
  /// Whole frame must be drawn into the retained framebuffer to keep it current.
  case whole(reason: WholeFrameReason)

  package var isWhole: Bool {
    if case .whole = self { return true }
    return false
  }

  package var isPartialDamage: Bool {
    if case .partial = self { return true }
    return false
  }

  package var isNoOpSkip: Bool {
    if case .partial(let rects) = self { return rects.isEmpty }
    return false
  }
}

/// Retains a clean instance baseline for incremental damage. A frame with a dynamic source
/// or an unsupported layer must draw in full, including the frame that removes the hazard.
package struct DamagePlanner: ~Copyable {
  package static let maxRects = 4
  package static let bleedPadding = 2
  package static let mergeProximity = 8
  package static let cullGapBridge = 16

  private var previousInstances = UniqueArray<GPUInstance>()
  private var previousViewport: SIMD2<Float> = .zero
  private var previousClearColor: SIMD4<Float> = .zero
  private var previousGlobalsFlags: SIMD4<Float> = .zero
  private var previousHazard: WholeFrameReason?
  private var missingBaseline: WholeFrameReason? = .firstFrame

  package init() {}

  /// Whether a scissored partial-damage clear supports `clearColor` (opaque or transparent black).
  package static func supportsPartialClear(_ clearColor: SIMD4<Float>) -> Bool {
    clearColor.w == 1.0 || clearColor == .zero
  }

  /// Marks the retained baseline stale so the next planned frame redraws whole.
  package mutating func invalidate() {
    missingBaseline = .invalidated
    previousHazard = nil
    previousInstances.removeAll()
  }

  /// Plans either `.partial([PixelRect])` (`<= 4` coalesced dirty rects) or `.whole(reason:)`.
  package mutating func plan(
    viewport: SIMD2<Float>,
    clearColor: SIMD4<Float> = .zero,
    globalsFlags: SIMD4<Float> = .zero,
    instances: Span<GPUInstance>
  ) -> KeptDraw {
    let forced = wholeFrameHazard(
      viewport: viewport, clearColor: clearColor, globalsFlags: globalsFlags)
    let canDiff = forced == nil && previousHazard == nil
    var differences = GPUInstanceDifferences()
    var next = canDiff ? differences.next(in: instances, against: previousInstances.span) : nil
    // Equal records inherit the clean baseline's hazard check.
    if canDiff && next == nil { return .partial([]) }

    let hazard = Self.scanInstanceHazards(instances)
    if let reason = forced ?? hazard ?? previousHazard {
      previousViewport = viewport
      previousClearColor = clearColor
      previousGlobalsFlags = globalsFlags
      previousHazard = hazard
      missingBaseline = nil
      previousInstances.removeAll()
      if hazard == nil { previousInstances.append(copying: instances) }
      return .whole(reason: reason)
    }

    let width = clampedInt(viewport.x.rounded(.down), min: 0, max: 1_073_741_824)
    let height = clampedInt(viewport.y.rounded(.down), min: 0, max: 1_073_741_824)
    var dirty = DamageAccumulator(width: width, height: height)
    let sharedCount = min(previousInstances.count, instances.count)
    var coveredUntil = 0
    while let index = next {
      next = differences.next(in: instances, against: previousInstances.span)
      let covered = index < coveredUntil
      let before = Self.patch(
        in: previousInstances.span, at: index, width, height, covered: covered, nextChange: next)
      let after = Self.patch(
        in: instances, at: index, width, height, covered: covered, nextChange: next)
      // Moving a boundary or toggling a mask can affect unchanged siblings. Once all shared
      // markers agree, both balanced streams meet at depth zero and the suffix is independent.
      if index < sharedCount, before.marker != after.marker || before.end != after.end {
        previousInstances.removeAll()
        previousInstances.append(copying: instances)
        return .whole(reason: .layerStructureChanged)
      }
      // A changed layer already measured its entire subtree. Still validate every changed
      // descendant's marker and advance the baseline without walking nested subtrees again.
      if !covered {
        coveredUntil = max(before.end, after.end)
        dirty.insert(before.bounds)
        dirty.insert(after.bounds)
      }
      // Layer bounds look forward only. Both the diff and bounds scans have retired this slot.
      if index < sharedCount { previousInstances[index] = instances[index] }
    }
    if instances.count > previousInstances.count {
      previousInstances.append(copying: instances.extracting(previousInstances.count...))
    } else if instances.count < previousInstances.count {
      previousInstances.removeLast(previousInstances.count - instances.count)
    }
    return .partial(dirty.finish())
  }

  /// Coalesces arbitrary dirty `PixelRect`s into at most `maxRects` (4) clamped rectangles.
  package static func coalesce(
    rects: [PixelRect],
    viewportWidth: Int,
    viewportHeight: Int
  ) -> [PixelRect] {
    guard viewportWidth > 0 && viewportHeight > 0 else { return [] }
    var dirty = DamageAccumulator(width: viewportWidth, height: viewportHeight)
    for rect in rects { dirty.insert(rect) }
    return dirty.finish()
  }

  /// Culls each complete layer or primitive against all damage rects in painter order.
  package static func cullInstances(
    instances: Span<GPUInstance>,
    to rects: [PixelRect],
    viewport: SIMD2<Float>
  ) -> [[Range<Int>]] {
    guard !rects.isEmpty else { return [] }
    let width = clampedInt(viewport.x.rounded(.down), min: 0, max: 1_073_741_824)
    let height = clampedInt(viewport.y.rounded(.down), min: 0, max: 1_073_741_824)
    var runs = [[Range<Int>]](repeating: [], count: rects.count)
    var cursor = 0
    while cursor < instances.count {
      let start = cursor
      let kind = PinnedSpanPlanner.decodeKind(instances[start])
      let unit = drawUnit(in: instances, at: start, kind: kind, width, height)
      cursor = unit.end
      let bounds = unit.bounds
      guard !bounds.isEmpty else { continue }
      for index in rects.indices {
        let dirty = rects[index]
        // Include one pixel of bleed at every edge.
        guard bounds.x0 <= dirty.x1, dirty.x0 <= bounds.x1,
          bounds.y0 <= dirty.y1, dirty.y0 <= bounds.y1
        else { continue }
        if let last = runs[index].last, start - last.upperBound <= cullGapBridge {
          runs[index][runs[index].count - 1] = last.lowerBound..<cursor
        } else {
          runs[index].append(start..<cursor)
        }
      }
    }
    return runs
  }

  private func wholeFrameHazard(
    viewport: SIMD2<Float>,
    clearColor: SIMD4<Float>,
    globalsFlags: SIMD4<Float>
  ) -> WholeFrameReason? {
    if let missingBaseline { return missingBaseline }
    if viewport != previousViewport { return .viewportChanged }
    if clearColor != previousClearColor { return .clearColorChanged }
    if globalsFlags != previousGlobalsFlags { return .globalsFlagsChanged }
    if !Self.supportsPartialClear(clearColor) { return .unsupportedClearColor }
    return nil
  }

  private static func scanInstanceHazards(_ instances: Span<GPUInstance>) -> WholeFrameReason? {
    var depth = 0
    for idx in 0..<instances.count {
      let inst = instances[idx]
      guard let kind = PinnedSpanPlanner.decodeKind(inst) else { continue }
      switch kind {
      case .backdropBlur:
        return .backdropBlurPresent
      case .effect:
        return .effectSlotPresent
      case .image where inst.externalTextureID != nil:
        return .externalTexturePresent
      case .layer:
        depth += 1
        if inst.border.y.isFinite && inst.border.y != 0.0 {
          return .turnedLayerPresent
        }
        if LayerPlanner.decodeLayerScale(inst) != nil {
          return .turnedLayerPresent
        }
        if inst.layerBlendMode == .destinationIn && depth == 1 {
          return .turnedLayerPresent
        }
        if inst.layerPadding > 0 {
          return .blurredLayerPresent
        }
      case .layerEnd:
        if depth == 0 { return .unbalancedLayers }
        depth -= 1
      default:
        break
      }
    }
    return depth == 0 ? nil : .unbalancedLayers
  }
}

extension DamagePlanner {
  private enum LayerMarker {
    case begin, mask, end
  }

  private static let emptyBounds = PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)

  private static func patch(
    in instances: Span<GPUInstance>, at index: Int, _ width: Int, _ height: Int,
    covered: Bool, nextChange: Int?
  ) -> (marker: LayerMarker?, end: Int, bounds: PixelRect) {
    guard index < instances.count else { return (nil, index + 1, emptyBounds) }
    let first = instances[index]
    let kind = PinnedSpanPlanner.decodeKind(first)
    let marker: LayerMarker? =
      switch kind {
      case .layer: first.layerBlendMode == .destinationIn ? .mask : .begin
      case .layerEnd: .end
      default: nil
      }
    guard !covered else { return (marker, index + 1, emptyBounds) }
    let unit = drawUnit(in: instances, at: index, kind: kind, width, height)
    // Only a change confined to the composite can use its clip. For changes below it,
    // keep the entire union so the enclosing patch covers every changed descendant.
    guard kind == .layer, first.clip != GPUInstance.noClip, (nextChange ?? unit.end) >= unit.end
    else {
      return (marker, unit.end, unit.bounds)
    }
    let clip = clipPixelRect(first.clip, width: width, height: height)
    return (marker, unit.end, unit.bounds.intersected(with: clip))
  }

  private static func drawUnit(
    in instances: Span<GPUInstance>, at index: Int, kind: PrimitiveKind?, _ width: Int,
    _ height: Int
  ) -> (end: Int, bounds: PixelRect) {
    var bounds = instanceBounds(instances[index], kind: kind, width: width, height: height)
    var cursor = index + 1
    guard kind == .layer else { return (cursor, bounds) }
    var depth = 1
    while depth > 0 && cursor < instances.count {
      let child = instances[cursor]
      let kind = PinnedSpanPlanner.decodeKind(child)
      bounds = bounds.union(instanceBounds(child, kind: kind, width: width, height: height))
      if kind == .layer { depth += 1 } else if kind == .layerEnd { depth -= 1 }
      cursor += 1
    }
    return (cursor, bounds)
  }

  private static func instanceBounds(
    _ inst: GPUInstance, kind: PrimitiveKind?, width: Int, height: Int
  ) -> PixelRect {
    guard let kind else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    let world: SIMD4<Float>?
    switch kind {
    case .segment:
      let pad = min(max(inst.params.x, 0.5), 4096.0) + 1.5
      world = SIMD4(
        min(inst.radii.x, inst.radii.z) - pad, min(inst.radii.y, inst.radii.w) - pad,
        max(inst.radii.x, inst.radii.z) + pad, max(inst.radii.y, inst.radii.w) + pad
      )
    case .triangle:
      world = SIMD4(
        min(min(inst.radii.x, inst.radii.z), inst.uv.x) - 1.5,
        min(min(inst.radii.y, inst.radii.w), inst.uv.y) - 1.5,
        max(max(inst.radii.x, inst.radii.z), inst.uv.x) + 1.5,
        max(max(inst.radii.y, inst.radii.w), inst.uv.y) + 1.5
      )
    case .shadow:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else {
        return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
      }
      let g = min(max(inst.params.z, 0.0), 512.0) * 3.0 + 1.0
      world = SIMD4(
        inst.rect.x - g, inst.rect.y - g, inst.rect.x + inst.rect.z + g,
        inst.rect.y + inst.rect.w + g)
    case .glyph:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else {
        return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
      }
      let turn = inst.params.x.isFinite ? inst.params.x : 0.0
      if turn != 0.0 {
        world = rotatedRectBounds(rect: inst.rect, angle: turn, pad: 1.0)
      } else {
        let g: Float = inst.radii.w > 0.0 ? 1.0 : 0.0
        world = SIMD4(
          inst.rect.x - g, inst.rect.y - g, inst.rect.x + inst.rect.z + g,
          inst.rect.y + inst.rect.w + g)
      }
    case .image, .insetShadow, .backdropBlur, .layer, .effect:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else {
        return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
      }
      world = SIMD4(
        inst.rect.x - 1.0, inst.rect.y - 1.0,
        inst.rect.x + inst.rect.z + 1.0, inst.rect.y + inst.rect.w + 1.0)
    case .layerEnd:
      world = nil
    default:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else {
        return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
      }
      let soft = inst.params.z.isFinite ? min(max(inst.params.z, 0.0), 512.0) : 0.0
      let g = 1.0 + soft * 2.0
      world = SIMD4(
        inst.rect.x - g, inst.rect.y - g, inst.rect.x + inst.rect.z + g,
        inst.rect.y + inst.rect.w + g)
    }
    guard let w = world, w.x.isFinite && w.y.isFinite && w.z.isFinite && w.w.isFinite else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    let rect = PixelRect(
      x0: clampCoord(w.x.rounded(.down), maxVal: width),
      y0: clampCoord(w.y.rounded(.down), maxVal: height),
      x1: clampCoord(w.z.rounded(.up), maxVal: width),
      y1: clampCoord(w.w.rounded(.up), maxVal: height)
    )
    if inst.clip == GPUInstance.noClip { return rect }
    return rect.intersected(with: clipPixelRect(inst.clip, width: width, height: height))
  }

  private static func clipPixelRect(_ clip: SIMD4<Float>, width: Int, height: Int) -> PixelRect {
    PixelRect(
      x0: clampCoord((clip.x - 1.0).rounded(.down), maxVal: width),
      y0: clampCoord((clip.y - 1.0).rounded(.down), maxVal: height),
      x1: clampCoord((clip.z + 1.0).rounded(.up), maxVal: width),
      y1: clampCoord((clip.w + 1.0).rounded(.up), maxVal: height)
    )
  }

  private static func clampCoord(_ value: Float, maxVal: Int) -> Int {
    clampedInt(value, min: 0, max: maxVal)
  }
}
