package import SerenaCore
import Synchronization

/// Thread-safe lazy parser and cache for OpenType `GDEF`/`GSUB`/`GPOS` layout tables shared
/// across variable-font instances of the same underlying `SFNTFontFace`.
internal final class LazyOpenTypeLayoutBox: Sendable {
  private enum Source: Sendable {
    case records(gdef: SFNTTableRecord?, gsub: SFNTTableRecord?, gpos: SFNTTableRecord?)
    case copied(gdef: [UInt8]?, gsub: [UInt8]?, gpos: [UInt8]?)
  }

  private struct State: Sendable {
    var parsed: Bool = false
    var tables: OpenTypeLayoutTables? = nil
  }

  private let source: Source
  private let state = Mutex(State())

  init(gdef: SFNTTableRecord?, gsub: SFNTTableRecord?, gpos: SFNTTableRecord?) {
    self.source = .records(gdef: gdef, gsub: gsub, gpos: gpos)
  }

  init(gdefBytes: [UInt8]?, gsubBytes: [UInt8]?, gposBytes: [UInt8]?) {
    self.source = .copied(gdef: gdefBytes, gsub: gsubBytes, gpos: gposBytes)
  }

  func resolve(rawFontBacking: RawFontBacking) -> OpenTypeLayoutTables? {
    if let hit = state.withLock({ $0.parsed ? Optional($0.tables) : nil }) {
      return hit
    }
    let parsed: OpenTypeLayoutTables?
    switch source {
    case .records(let gdef, let gsub, let gpos):
      parsed =
        rawFontBacking.withSpan { span in
          OpenTypeLayoutTables.parse(
            from: span, gdefRecord: gdef, gsubRecord: gsub, gposRecord: gpos
          )
        } ?? nil
    case .copied(let gdefBytes, let gsubBytes, let gposBytes):
      parsed = OpenTypeLayoutTables.parse(
        gdef: gdefBytes?.span,
        gsub: gsubBytes?.span,
        gpos: gposBytes?.span
      )
    }
    return state.withLock { st in
      if st.parsed { return st.tables }
      st.parsed = true
      st.tables = parsed
      return parsed
    }
  }
}

/// Process-lifetime read-only font blob backed by embedded static `rodata` bytes.
@safe
internal struct StaticFontBlob: @unchecked Sendable {
  private let baseAddress: UnsafePointer<UInt8>
  let count: Int

  @unsafe
  init(baseAddress: UnsafePointer<UInt8>, count: Int) {
    unsafe self.baseAddress = unsafe baseAddress
    self.count = count
  }

  func withSpan<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
    let buffer = unsafe UnsafeBufferPointer<UInt8>(start: baseAddress, count: count)
    let span = unsafe Span<UInt8>(_unsafeElements: buffer)
    return try body(span)
  }

  func copyBytes() -> [UInt8] {
    guard count > 0 else { return [] }
    let buffer = unsafe UnsafeBufferPointer<UInt8>(start: baseAddress, count: count)
    return unsafe Array(buffer)
  }
}

/// Backing storage for raw SFNT bytes, avoiding startup heap copies for static embedded fonts.
internal enum RawFontBacking: Sendable {
  case none
  case owned([UInt8])
  case staticRodata(StaticFontBlob)

  internal var byteCount: Int {
    switch self {
    case .none: return 0
    case .owned(let bytes): return bytes.count
    case .staticRodata(let blob): return blob.count
    }
  }

  var isEmpty: Bool {
    switch self {
    case .none: return true
    case .owned(let bytes): return bytes.isEmpty
    case .staticRodata(let blob): return blob.count == 0
    }
  }

  var materializedBytes: [UInt8]? {
    switch self {
    case .none: return nil
    case .owned(let bytes): return bytes.isEmpty ? nil : bytes
    case .staticRodata(let blob): return blob.count > 0 ? blob.copyBytes() : nil
    }
  }

  func withSpan<R>(_ body: (Span<UInt8>) -> R) -> R? {
    switch self {
    case .none:
      return nil
    case .owned(let bytes):
      guard !bytes.isEmpty else { return nil }
      return body(bytes.span)
    case .staticRodata(let blob):
      guard blob.count > 0 else { return nil }
      return blob.withSpan(body)
    }
  }
}

/// Immutable TrueType/OpenType (`sfnt`) face. Registries and shaping runs share one owner
/// for the parsed tables and raw backing, including across per-scalar fallback resolution.
package final class SFNTFontFace: Sendable {
  package let familyName: String
  package let styleName: String
  package let faceID: UInt64
  package let faceIndex: Int
  package let weight: FontWeight
  package let fontStyle: FontStyle
  package let metrics: FontMetrics
  package let glyphCount: Int
  package let normalizedVariationCoords: [Float]
  internal let activeVariationCoords: [FontVariationCoord]

  let baseFaceID: UInt64
  let cmap: SFNTCmap
  let advances: [UInt16]
  let leftSideBearings: [Int16]
  let kerningPairs: [UInt32: Int16]
  let locaOffsets: [Int]
  let glyfData: [UInt8]
  let cffTable: SFNTCFFTable?
  let variations: SFNTVariationTables?
  let colorTables: SFNTColorTables?
  let openTypeLayoutBox: LazyOpenTypeLayoutBox?
  let rawFontBacking: RawFontBacking

  init(
    familyName: String,
    styleName: String,
    faceID: UInt64,
    faceIndex: Int,
    weight: FontWeight,
    fontStyle: FontStyle,
    metrics: FontMetrics,
    glyphCount: Int,
    normalizedVariationCoords: [Float],
    activeVariationCoords: [FontVariationCoord],
    baseFaceID: UInt64,
    cmap: SFNTCmap,
    advances: [UInt16],
    leftSideBearings: [Int16],
    kerningPairs: [UInt32: Int16],
    locaOffsets: [Int],
    glyfData: [UInt8],
    cffTable: SFNTCFFTable?,
    variations: SFNTVariationTables?,
    colorTables: SFNTColorTables?,
    openTypeLayoutBox: LazyOpenTypeLayoutBox?,
    rawFontBacking: RawFontBacking
  ) {
    self.familyName = familyName
    self.styleName = styleName
    self.faceID = faceID
    self.faceIndex = faceIndex
    self.weight = weight
    self.fontStyle = fontStyle
    self.metrics = metrics
    self.glyphCount = glyphCount
    self.normalizedVariationCoords = normalizedVariationCoords
    self.activeVariationCoords = activeVariationCoords
    self.baseFaceID = baseFaceID
    self.cmap = cmap
    self.advances = advances
    self.leftSideBearings = leftSideBearings
    self.kerningPairs = kerningPairs
    self.locaOffsets = locaOffsets
    self.glyfData = glyfData
    self.cffTable = cffTable
    self.variations = variations
    self.colorTables = colorTables
    self.openTypeLayoutBox = openTypeLayoutBox
    self.rawFontBacking = rawFontBacking
  }

  package var variationAxes: [FontVariationAxis] {
    variations?.axes ?? []
  }

  internal var hasActiveVariations: Bool {
    normalizedVariationCoords.contains { $0 != 0.0 }
  }

  internal var harfBuzzVariations: [(tag: UInt32, value: Float)] {
    activeVariationCoords.map { (tag: $0.tag.rawValue, value: $0.value) }
  }

  /// Lazily parsed and cached OpenType `GDEF`/`GSUB`/`GPOS` layout tables, or `nil` if absent.
  package var openTypeLayout: OpenTypeLayoutTables? {
    openTypeLayoutBox?.resolve(rawFontBacking: rawFontBacking)
  }

  package var hasColorGlyphs: Bool {
    colorTables?.hasAny ?? false
  }

  package var rawFontBytes: [UInt8]? {
    rawFontBacking.materializedBytes
  }

  package var hasRawFontData: Bool {
    !rawFontBacking.isEmpty
  }

  /// Estimated in-memory byte footprint used for bounded LRU caching in `SystemFontCatalog`.
  package var estimatedByteSize: Int {
    let base =
      rawFontBacking.byteCount
      + glyfData.count
      + locaOffsets.count * MemoryLayout<Int>.stride
      + advances.count * MemoryLayout<UInt16>.stride
      + leftSideBearings.count * MemoryLayout<Int16>.stride
      + kerningPairs.count * 12
    let colorBytes =
      (colorTables?.sbix?.rawBytes.count ?? 0)
      + (colorTables?.cbdt?.cbdtBytes.count ?? 0)
    return max(base + colorBytes, 256)
  }

  package func withRawFontSpan<R>(_ body: (Span<UInt8>) -> R) -> R? {
    rawFontBacking.withSpan(body)
  }

  /// Instantiates a variable font face at user-space variation coordinates, reusing parsed tables.
  package func instantiated(coords: [FontVariationCoord]) -> SFNTFontFace {
    guard let variations, !variations.axes.isEmpty else { return self }
    let (norm, resolvedWeight) = variations.normalize(coords: coords)
    let (instID, isDefault) = SFNTVariationTables.instanceFaceID(
      baseFaceID: baseFaceID, normalizedCoords: norm
    )
    let effectiveNorm = isDefault ? [] : norm
    let clampedUser: [FontVariationCoord] =
      isDefault ? [] : Self.clampedUserCoords(axes: variations.axes, requested: coords)
    return SFNTFontFace(
      familyName: familyName,
      styleName: styleName,
      faceID: instID,
      faceIndex: faceIndex,
      weight: resolvedWeight ?? weight,
      fontStyle: fontStyle,
      metrics: metrics,
      glyphCount: glyphCount,
      normalizedVariationCoords: effectiveNorm,
      activeVariationCoords: clampedUser,
      baseFaceID: baseFaceID,
      cmap: cmap,
      advances: advances,
      leftSideBearings: leftSideBearings,
      kerningPairs: kerningPairs,
      locaOffsets: locaOffsets,
      glyfData: glyfData,
      cffTable: cffTable,
      variations: variations,
      colorTables: colorTables,
      openTypeLayoutBox: openTypeLayoutBox,
      rawFontBacking: rawFontBacking
    )
  }

  package func glyphID(for scalar: Unicode.Scalar) -> UInt32 {
    let gid = cmap.glyphID(for: scalar)
    guard let idx = Int(exactly: gid), idx < glyphCount else { return 0 }
    return gid
  }

  package func advanceWidth(for glyphID: UInt32) -> Float {
    guard let idx = Int(exactly: glyphID), idx < advances.count else { return 0 }
    var adv = Float(advances[idx])
    if hasActiveVariations, let variations {
      if let hvar = variations.hvar {
        adv += hvar.advanceDelta(for: glyphID, normalizedCoords: normalizedVariationCoords)
      } else if let gvar = variations.gvar, idx + 1 < locaOffsets.count {
        let bytes = glyfData
        let ptCount = SFNTGlyphDecoder.glyphPointCount(
          glyphID: glyphID, glyfBytes: bytes.span, locaOffsets: locaOffsets
        )
        if ptCount >= 0 {
          adv += gvar.phantomAdvanceDelta(
            glyphID: glyphID, pointCount: ptCount, normalizedCoords: normalizedVariationCoords
          )
        }
      }
    }
    return adv.isFinite ? max(adv, 0.0) : 0.0
  }

  /// Match HarfBuzz's integer design grid before GPOS and the final point-size scaling.
  func shapingAdvance(for glyphID: UInt32) -> Float {
    advanceWidth(for: glyphID).rounded()
  }

  package func leftSideBearing(for glyphID: UInt32) -> Float {
    guard let idx = Int(exactly: glyphID), idx < leftSideBearings.count else { return 0 }
    return Float(leftSideBearings[idx])
  }

  package func kerning(left: UInt32, right: UInt32) -> Float {
    guard left <= 0xFFFF && right <= 0xFFFF else { return 0 }
    let key = (left << 16) | right
    return Float(kerningPairs[key] ?? 0)
  }

  package func outline(for glyphID: UInt32) -> GlyphOutline? {
    guard let idx = Int(exactly: glyphID), idx < glyphCount else { return nil }
    if let cff = cffTable {
      guard
        let contours = cff.decodeGlyph(
          glyphID: glyphID, normalizedCoords: normalizedVariationCoords
        )
      else {
        return nil
      }
      return GlyphOutline(
        glyphID: glyphID,
        contours: contours,
        advanceWidth: advanceWidth(for: glyphID),
        leftSideBearing: leftSideBearing(for: glyphID)
      )
    }
    guard idx + 1 < locaOffsets.count else {
      return GlyphOutline(
        glyphID: glyphID, contours: [],
        advanceWidth: advanceWidth(for: glyphID),
        leftSideBearing: leftSideBearing(for: glyphID)
      )
    }
    let activeGVar = hasActiveVariations ? variations?.gvar : nil
    let bytes = glyfData
    let decoded = try? SFNTGlyphDecoder.decodeGlyph(
      glyphID: glyphID,
      glyfBytes: bytes.span,
      locaOffsets: locaOffsets,
      depth: 0,
      gvar: activeGVar,
      normalizedCoords: normalizedVariationCoords
    )
    guard let contours = decoded else { return nil }
    return GlyphOutline(
      glyphID: glyphID,
      contours: contours,
      advanceWidth: advanceWidth(for: glyphID),
      leftSideBearing: leftSideBearing(for: glyphID)
    )
  }

  package func colorGlyph(
    for glyphID: UInt32,
    pixelSize: Float,
    foregroundColor: Color
  ) -> ColorGlyphBitmap? {
    guard let colorTables else { return nil }
    return colorTables.colorGlyph(
      for: glyphID,
      pixelSize: pixelSize,
      foregroundColor: foregroundColor,
      faceID: faceID,
      unitsPerEm: metrics.unitsPerEm,
      outlineProvider: { gid in self.outline(for: gid) }
    )
  }

  private static func clampedUserCoords(
    axes: [FontVariationAxis],
    requested: [FontVariationCoord]
  ) -> [FontVariationCoord] {
    var byTag: [FontVariationAxisTag: Float] = [:]
    for c in requested where c.value.isFinite { byTag[c.tag] = c.value }
    return axes.map { ax in
      let raw = byTag[ax.tag] ?? ax.defaultValue
      return FontVariationCoord(tag: ax.tag, value: min(max(raw, ax.minValue), ax.maxValue))
    }
  }
}
