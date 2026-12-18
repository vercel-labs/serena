/// Input parameters for shaping a single uniform-face, uniform-direction text run.
package struct ShapingRunRequest: Sendable, Equatable {
  package var text: String
  package var baseClusterOffset: Int
  package var direction: TextDirection
  package var fontSize: Float
  package var letterSpacing: Float
  package var spanIndex: Int
  package var fontFeatures: FontFeatureSet

  package init(
    text: String,
    baseClusterOffset: Int = 0,
    direction: TextDirection = .ltr,
    fontSize: Float,
    letterSpacing: Float = 0,
    spanIndex: Int = -1,
    fontFeatures: FontFeatureSet = .init()
  ) {
    self.text = text
    self.baseClusterOffset = baseClusterOffset
    self.direction = direction
    self.fontSize = fontSize
    self.letterSpacing = letterSpacing
    self.spanIndex = spanIndex
    self.fontFeatures = fontFeatures
  }
}

/// Pluggable text shaping backend (`PureSwiftShaperBackend` or `HarfBuzzShaperBackend`).
package protocol TextShaperBackend: Sendable {
  var backendName: String { get }
  func shapeRun(_ request: ShapingRunRequest, face: SFNTFontFace) -> [ShapedGlyph]
}

/// Default zero-dependency pure-Swift shaper supporting full OpenType `GSUB`/`GPOS`/`GDEF`
/// complex-script shaping (with an O(n) fast path for faces without OpenType layout tables).
package struct PureSwiftShaperBackend: TextShaperBackend, Sendable {
  package var backendName: String { "PureSwift" }

  package init() {}

  package func shapeRun(_ request: ShapingRunRequest, face: SFNTFontFace) -> [ShapedGlyph] {
    guard !request.text.isEmpty else { return [] }
    // L4: HarfBuzz performs its own mirroring. The generated mapping guarantees equal UTF-8
    // widths, so substituting here preserves source offsets, GSUB, GPOS, and kerning.
    var request = request
    if request.direction == .rtl {
      var mirrored = String()
      for scalar in request.text.unicodeScalars {
        let mate = BidiData.mirrors[scalar.value].flatMap(Unicode.Scalar.init)
        mirrored.unicodeScalars.append(mate ?? scalar)
      }
      request.text = mirrored
    }
    if let tables = face.openTypeLayout {
      var glyphs = OpenTypeShaper.shapeRun(request, face: face, tables: tables)
      request.applySpacing(to: &glyphs)
      return glyphs
    }
    let scale = face.metrics.scale(forFontSize: request.fontSize)
    var glyphs: [ShapedGlyph] = []
    glyphs.reserveCapacity(request.text.unicodeScalars.count)
    let kernEnabled = request.fontFeatures.value(for: OpenTypeTag.kern) != 0
    var prevGID: UInt32?
    var localByte = 0

    for scalar in request.text.unicodeScalars {
      let width = UTF8.width(scalar)
      let whitespace = Self.isWhitespaceScalar(scalar)
      let gid = face.glyphID(for: scalar)
      if kernEnabled, let prev = prevGID, !glyphs.isEmpty {
        let kern = face.kerning(left: prev, right: gid) * scale
        if kern.isFinite {
          glyphs[glyphs.count - 1].xAdvance += kern
        }
      }
      let baseAdv = face.shapingAdvance(for: gid)
      let rawAdv = baseAdv * scale
      let adv = rawAdv.isFinite ? rawAdv : 0.0
      glyphs.append(
        ShapedGlyph(
          glyphID: gid,
          cluster: request.baseClusterOffset + localByte,
          byteLength: width,
          xAdvance: adv,
          isWhitespace: whitespace,
          isLineBreak: false,
          spanIndex: request.spanIndex,
          faceID: face.faceID
        )
      )
      prevGID = gid
      localByte += width
    }
    request.applySpacing(to: &glyphs)
    return glyphs
  }

  static func isWhitespaceScalar(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value == 0x0020 || scalar.value == 0x0009 || scalar.value == 0x00A0
  }
}

/// HarfBuzz-backed shaping backend wrapping `HarfBuzzDynamicLoader`.
///
/// Automatically activates `hb_shape` whenever `libharfbuzz` is available on the host and the
/// target `SFNTFontFace` exposes raw SFNT bytes via `rawFontBytes: [UInt8]?`. Seamlessly falls back
/// to `PureSwiftShaperBackend` when either condition is unmet.
package struct HarfBuzzShaperBackend: TextShaperBackend, Sendable {
  internal let loader: any HarfBuzzLoader
  private let fallback: PureSwiftShaperBackend

  /// `true` when the underlying `HarfBuzzDynamicLoader` resolved `libharfbuzz` symbols.
  package var isHarfBuzzActive: Bool { loader.isAvailable }

  /// `true` when `libharfbuzz` resolved `hb_font_set_variations` for variable-font shaping.
  package var supportsVariations: Bool { loader.supportsVariations }

  package var backendName: String {
    loader.isAvailable ? "HarfBuzz" : "PureSwift"
  }

  package init(
    loader: any HarfBuzzLoader = HarfBuzzDynamicLoader.shared,
    fallback: PureSwiftShaperBackend = PureSwiftShaperBackend()
  ) {
    self.loader = loader
    self.fallback = fallback
  }

  /// Returns `true` when `hb_shape` will be invoked for `face` instead of the pure-Swift fallback.
  package func canShape(face: SFNTFontFace) -> Bool {
    if face.hasActiveVariations {
      return loader.supportsVariations && face.hasRawFontData
    }
    return loader.isAvailable && face.hasRawFontData
  }

  package func shapeRun(_ request: ShapingRunRequest, face: SFNTFontFace) -> [ShapedGlyph] {
    guard !request.text.isEmpty else { return [] }
    // hb_buffer_guess_segment_properties chooses a single script. A direction and face can
    // span multiple scripts; guessing across a script boundary loses Indic reordering.
    let runs = UnicodeScript.splitScriptRuns(in: request.text)
    guard runs.count > 1 else { return shapeScript(request, face: face) }
    let utf8 = request.text.utf8
    var glyphs: [ShapedGlyph] = []
    for run in runs {
      var part = request
      let start = utf8.index(utf8.startIndex, offsetBy: run.byteRange.lowerBound)
      let end = utf8.index(start, offsetBy: run.byteRange.count)
      part.text = String(decoding: utf8[start..<end], as: UTF8.self)
      part.baseClusterOffset += run.byteRange.lowerBound
      glyphs.append(contentsOf: shapeScript(part, face: face))
    }
    return glyphs
  }

  private func shapeScript(_ request: ShapingRunRequest, face: SFNTFontFace) -> [ShapedGlyph] {
    let variations = face.harfBuzzVariations
    if !variations.isEmpty && !loader.supportsVariations {
      return fallback.shapeRun(request, face: face)
    }
    let faceIndex = UInt32(max(face.faceIndex, 0))
    guard loader.isAvailable,
      face.hasRawFontData,
      let hbGlyphs = face.withRawFontSpan({ span in
        loader.shape(
          text: request.text,
          fontSpan: span,
          faceIndex: faceIndex,
          direction: request.direction,
          cacheKey: face.faceID,
          variations: variations,
          features: request.fontFeatures
        )
      }) ?? nil
    else {
      return fallback.shapeRun(request, face: face)
    }
    return Self.convertHarfBuzzGlyphs(hbGlyphs, request: request, face: face)
  }

  private static func convertHarfBuzzGlyphs(
    _ hbGlyphs: [HarfBuzzShapedGlyph],
    request: ShapingRunRequest,
    face: SFNTFontFace
  ) -> [ShapedGlyph] {
    guard !hbGlyphs.isEmpty else { return [] }
    // HarfBuzz supplies visual glyphs. Restore logical cluster order, retaining the placement
    // order inside each cluster (e.g. Arabic marks preceding an advancing base).
    let ordered = request.direction == .rtl ? logicalClusters(hbGlyphs) : hbGlyphs
    let utf8Count = request.text.utf8.count
    let maxCluster = max(utf8Count - 1, 0)
    let scalarMap = buildScalarByteMap(request.text)
    let scale = face.metrics.scale(forFontSize: request.fontSize)

    var result: [ShapedGlyph] = []
    result.reserveCapacity(ordered.count)
    for idx in 0..<ordered.count {
      let g = ordered[idx]
      let relCluster = min(max(Int(clamping: g.cluster), 0), maxCluster)
      let (byteLen, whitespace) = clusterMetadata(
        at: idx,
        relCluster: relCluster,
        ordered: ordered,
        utf8Count: utf8Count,
        scalarMap: scalarMap
      )
      let xAdv = sanitize(Float(g.xAdvance) * scale)
      let yAdv = sanitize(Float(g.yAdvance) * scale)
      let xOff = sanitize(Float(g.xOffset) * scale)
      let yOff = sanitize(Float(g.yOffset) * scale)
      result.append(
        ShapedGlyph(
          glyphID: g.glyphID,
          cluster: request.baseClusterOffset + relCluster,
          byteLength: byteLen,
          xAdvance: xAdv,
          yAdvance: yAdv,
          xOffset: xOff,
          yOffset: yOff,
          isWhitespace: whitespace,
          isLineBreak: false,
          spanIndex: request.spanIndex,
          faceID: face.faceID
        )
      )
      result[idx].bidi.visualCluster = request.direction == .rtl
    }
    request.applySpacing(to: &result)
    return result
  }

  private static func logicalClusters(_ glyphs: [HarfBuzzShapedGlyph]) -> [HarfBuzzShapedGlyph] {
    var result: [HarfBuzzShapedGlyph] = []
    result.reserveCapacity(glyphs.count)
    var end = glyphs.count
    while end > 0 {
      var start = end - 1
      while start > 0 && glyphs[start - 1].cluster == glyphs[start].cluster { start -= 1 }
      result.append(contentsOf: glyphs[start..<end])
      end = start
    }
    return result
  }

  private static func buildScalarByteMap(_ text: String) -> [Int: Unicode.Scalar] {
    var map: [Int: Unicode.Scalar] = [:]
    map.reserveCapacity(text.unicodeScalars.count)
    var offset = 0
    for scalar in text.unicodeScalars {
      map[offset] = scalar
      offset += UTF8.width(scalar)
    }
    return map
  }

  private static func clusterMetadata(
    at index: Int,
    relCluster: Int,
    ordered: [HarfBuzzShapedGlyph],
    utf8Count: Int,
    scalarMap: [Int: Unicode.Scalar]
  ) -> (byteLength: Int, isWhitespace: Bool) {
    let maxCluster = max(utf8Count - 1, 0)
    if index > 0 {
      let prevCluster = min(max(Int(clamping: ordered[index - 1].cluster), 0), maxCluster)
      if prevCluster == relCluster {
        return (0, false)
      }
    }
    var clusterEnd = utf8Count
    var cursor = index + 1
    while cursor < ordered.count {
      let nextCluster = min(max(Int(clamping: ordered[cursor].cluster), 0), utf8Count)
      if nextCluster > relCluster {
        clusterEnd = nextCluster
        break
      }
      cursor += 1
    }
    guard clusterEnd > relCluster else { return (0, false) }
    let spanBytes = clusterEnd - relCluster
    let isWS: Bool
    if let sc = scalarMap[relCluster], UTF8.width(sc) == spanBytes {
      isWS = PureSwiftShaperBackend.isWhitespaceScalar(sc)
    } else {
      isWS = false
    }
    return (spanBytes, isWS)
  }

  private static func sanitize(_ value: Float) -> Float {
    value.isFinite ? value : 0.0
  }
}

extension TextShaper {
  static func shapeSingleRun(
    scalars: ArraySlice<ScalarEntry>,
    direction: TextDirection,
    runStyle: ResolvedSpanStyle,
    features: FontFeatureSet,
    attachment: InlineAttachmentMetrics?,
    metrics: inout [UInt64: FontMetrics],
    face: SFNTFontFace,
    fallbackFaces: [SFNTFontFace],
    onMissingScalar: ((Unicode.Scalar, FontWeight) -> SFNTFontFace?)? = nil,
    backend: any TextShaperBackend
  ) -> ShapedRun {
    let safeLetterSpacing = runStyle.letterSpacing.isFinite ? runStyle.letterSpacing : 0.0
    let rangeStart = scalars.first?.byteStart ?? 0
    let rangeEnd = scalars.last?.byteEnd ?? rangeStart

    metrics[face.faceID] = face.metrics
    if let first = scalars.first, isLineBreakScalar(first.scalar) || isInlineControl(first.scalar) {
      return makeControlRun(
        scalar: first.scalar,
        attachment: attachment,
        range: rangeStart..<rangeEnd,
        direction: direction,
        runStyle: runStyle,
        safeLetterSpacing: safeLetterSpacing,
        faceID: face.faceID
      )
    }

    var dynamicFallbacks = fallbackFaces
    var glyphs: [ShapedGlyph] = []
    glyphs.reserveCapacity(scalars.count)
    var totalAdvance: Float = 0.0
    var idx = scalars.startIndex
    while idx < scalars.endIndex {
      let resolvedFace = resolveFaceForScalar(
        scalars[idx].scalar, primary: face, fallbacks: &dynamicFallbacks,
        weight: runStyle.weight, onMissingScalar: onMissingScalar
      )
      metrics[resolvedFace.faceID] = resolvedFace.metrics
      var subText = String()
      let baseOffset = scalars[idx].byteStart
      subText.unicodeScalars.append(scalars[idx].scalar)
      idx = scalars.index(after: idx)
      while idx < scalars.endIndex {
        let nextScalar = scalars[idx].scalar
        if !shouldStayOnEmojiFallback(nextScalar, active: resolvedFace, primaryID: face.faceID) {
          let candidate = resolveFaceForScalar(
            nextScalar, primary: face, fallbacks: &dynamicFallbacks,
            weight: runStyle.weight, onMissingScalar: onMissingScalar
          )
          if candidate.faceID != resolvedFace.faceID { break }
        }
        subText.unicodeScalars.append(nextScalar)
        idx = scalars.index(after: idx)
      }
      let request = ShapingRunRequest(
        text: subText, baseClusterOffset: baseOffset, direction: direction,
        fontSize: runStyle.fontSize, spanIndex: runStyle.spanIndex, fontFeatures: features
      )
      for g in backend.shapeRun(request, face: resolvedFace) {
        glyphs.append(g)
        totalAdvance += g.xAdvance
      }
    }

    return ShapedRun(
      textRange: rangeStart..<rangeEnd,
      direction: direction,
      fontSize: runStyle.fontSize,
      weight: runStyle.weight,
      fontStyle: runStyle.fontStyle,
      color: runStyle.color,
      underline: runStyle.underline,
      strikethrough: runStyle.strikethrough,
      letterSpacing: safeLetterSpacing,
      glyphs: glyphs,
      totalAdvance: totalAdvance
    )
  }

  private static func makeControlRun(
    scalar: Unicode.Scalar,
    attachment: InlineAttachmentMetrics?,
    range: Range<Int>,
    direction: TextDirection,
    runStyle: ResolvedSpanStyle,
    safeLetterSpacing: Float,
    faceID: UInt64
  ) -> ShapedRun {
    let byteLen = range.count
    let lineBreak = isLineBreakScalar(scalar)
    let width = scalar.value == 0xFFFC ? (attachment?.width ?? 0) : 0
    let advance = width.isFinite ? max(0, width) : 0
    let breakGlyph = ShapedGlyph(
      glyphID: lineBreak ? 0 : .max,
      cluster: range.lowerBound,
      byteLength: byteLen,
      xAdvance: advance,
      isWhitespace: lineBreak,
      isLineBreak: lineBreak,
      spanIndex: runStyle.spanIndex,
      faceID: faceID
    )
    return ShapedRun(
      textRange: range,
      direction: direction,
      fontSize: runStyle.fontSize,
      weight: runStyle.weight,
      fontStyle: runStyle.fontStyle,
      color: runStyle.color,
      underline: runStyle.underline,
      strikethrough: runStyle.strikethrough,
      letterSpacing: lineBreak ? safeLetterSpacing : 0,
      glyphs: [breakGlyph],
      totalAdvance: advance
    )
  }

  private static func shouldStayOnEmojiFallback(
    _ scalar: Unicode.Scalar,
    active: SFNTFontFace,
    primaryID: UInt64
  ) -> Bool {
    guard active.faceID != primaryID,
      UnicodeScriptClassifier.isEmojiModifierOrJoiner(scalar)
    else {
      return false
    }
    return active.hasColorGlyphs || active.glyphID(for: scalar) != 0
  }

  private static func resolveFaceForScalar(
    _ scalar: Unicode.Scalar,
    primary: SFNTFontFace,
    fallbacks: inout [SFNTFontFace],
    weight: FontWeight,
    onMissingScalar: ((Unicode.Scalar, FontWeight) -> SFNTFontFace?)?
  ) -> SFNTFontFace {
    if PureSwiftShaperBackend.isWhitespaceScalar(scalar) {
      return primary
    }
    if primary.glyphID(for: scalar) != 0 {
      return primary
    }
    for candidate in fallbacks where candidate.faceID != primary.faceID {
      if candidate.glyphID(for: scalar) != 0 {
        return candidate
      }
    }
    if !UnicodeScriptClassifier.isIgnorableFallbackScalar(scalar),
      let onMissingScalar,
      let resolved = onMissingScalar(scalar, weight),
      resolved.glyphID(for: scalar) != 0
    {
      if !fallbacks.contains(where: { $0.faceID == resolved.faceID }) {
        fallbacks.append(resolved)
      }
      return resolved
    }
    return primary
  }
}
