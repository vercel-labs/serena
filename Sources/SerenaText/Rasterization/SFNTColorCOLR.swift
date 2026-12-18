import SerenaCore
import SerenaRender

/// Parsed OpenType `CPAL` palette table (BGRA color records + `0xFFFF` foreground sentinel).
struct SFNTCPALTable: Sendable {
  let paletteEntries: [RGBA8Pixel]

  static func parse(_ r: SFNTReader, table: SFNTTableRecord) -> SFNTCPALTable? {
    guard table.length >= 14 else { return nil }
    guard let numEntriesRaw = try? r.readUInt16(at: table.offset + 2),
      let numPalettesRaw = try? r.readUInt16(at: table.offset + 4),
      let numRecordsRaw = try? r.readUInt16(at: table.offset + 6),
      let recordsOffRaw = try? r.readUInt32(at: table.offset + 8),
      let firstIdxRaw = try? r.readUInt16(at: table.offset + 12)
    else {
      return nil
    }
    let numEntries = Int(numEntriesRaw)
    let numRecords = Int(numRecordsRaw)
    let firstIdx = Int(firstIdxRaw)
    guard numPalettesRaw > 0 && numEntries > 0 && firstIdx + numEntries <= numRecords,
      let recordsOff = Int(exactly: recordsOffRaw),
      recordsOff <= table.length
    else {
      return nil
    }
    let firstBytes = firstIdx * 4
    let entriesBytes = numEntries * 4
    guard firstBytes <= table.length - recordsOff,
      entriesBytes <= table.length - recordsOff - firstBytes
    else {
      return nil
    }
    let recStart = table.offset + recordsOff + firstBytes
    var entries: [RGBA8Pixel] = []
    entries.reserveCapacity(numEntries)
    for i in 0..<numEntries {
      let p = recStart + i * 4
      guard let b = try? r.readUInt8(at: p),
        let g = try? r.readUInt8(at: p + 1),
        let red = try? r.readUInt8(at: p + 2),
        let a = try? r.readUInt8(at: p + 3)
      else {
        return nil
      }
      entries.append(RGBA8Pixel(r: red, g: g, b: b, a: a))
    }
    return SFNTCPALTable(paletteEntries: entries)
  }

  /// Resolves palette index to straight linear RGBA (`0xFFFF` resolves to `foreground`).
  func linearColor(
    paletteIndex: UInt16,
    alphaScale: Float,
    foreground: Color,
    usedForeground: inout Bool
  ) -> SIMD4<Float> {
    let clampedAlpha = alphaScale.isFinite ? min(max(alphaScale, 0.0), 1.0) : 1.0
    if paletteIndex == 0xFFFF {
      usedForeground = true
      let a = min(max(foreground.alpha, 0.0), 1.0) * clampedAlpha
      if foreground.alpha > 1e-6 {
        return SIMD4(
          foreground.red / foreground.alpha,
          foreground.green / foreground.alpha,
          foreground.blue / foreground.alpha,
          a
        )
      }
      return SIMD4(foreground.red, foreground.green, foreground.blue, a)
    }
    let idx = Int(paletteIndex)
    guard idx >= 0 && idx < paletteEntries.count else { return .zero }
    let decoded = RGBA8Framebuffer.decodeSRGB(paletteEntries[idx])
    return SIMD4(decoded.x, decoded.y, decoded.z, decoded.w * clampedAlpha)
  }
}

/// Parsed OpenType `COLR` v0/v1 + `CPAL` layered color glyph metadata and paint byte payload.
struct SFNTCOLRTable: Sendable {
  struct BaseGlyphV0: Sendable {
    let glyphID: UInt16
    let firstLayer: Int
    let numLayers: Int
  }

  struct LayerV0: Sendable {
    let glyphID: UInt16
    let paletteIndex: UInt16
  }

  struct BaseGlyphV1: Sendable {
    let glyphID: UInt16
    let paintOffset: Int
  }

  let version: UInt16
  let v0BaseGlyphs: [BaseGlyphV0]
  let v0Layers: [LayerV0]
  let v1BaseGlyphs: [BaseGlyphV1]
  let v1LayerOffsets: [Int]
  let rawBytes: [UInt8]
  let cpal: SFNTCPALTable

  static func parse(
    _ r: SFNTReader,
    colrTable: SFNTTableRecord,
    cpalTable: SFNTTableRecord
  ) -> SFNTCOLRTable? {
    guard colrTable.length >= 14, let cpal = SFNTCPALTable.parse(r, table: cpalTable) else {
      return nil
    }
    guard let rawBytes = try? r.copyBytes(at: colrTable.offset, length: colrTable.length) else {
      return nil
    }
    let span = rawBytes.span
    guard let version = try? span.readUInt16(at: 0), version == 0 || version == 1 else {
      return nil
    }
    let (v0Base, v0Layers) = parseV0(span)
    let (v1Base, v1Layers) = version >= 1 ? parseV1(span) : ([], [])
    guard !v0Base.isEmpty || !v1Base.isEmpty else { return nil }
    return SFNTCOLRTable(
      version: version,
      v0BaseGlyphs: v0Base,
      v0Layers: v0Layers,
      v1BaseGlyphs: v1Base,
      v1LayerOffsets: v1Layers,
      rawBytes: rawBytes,
      cpal: cpal
    )
  }

  private static func parseV0(_ span: Span<UInt8>) -> ([BaseGlyphV0], [LayerV0]) {
    guard let numBaseRaw = try? span.readUInt16(at: 2),
      let baseOffRaw = try? span.readUInt32(at: 4),
      let layerOffRaw = try? span.readUInt32(at: 8),
      let numLayerRaw = try? span.readUInt16(at: 12),
      let baseOff = Int(exactly: baseOffRaw),
      let layerOff = Int(exactly: layerOffRaw)
    else {
      return ([], [])
    }
    let numBase = Int(numBaseRaw)
    let numLayer = Int(numLayerRaw)
    let baseBytes = numBase * 6
    let layerBytes = numLayer * 4
    guard numBase > 0 && numLayer > 0,
      baseBytes <= span.count && baseOff <= span.count - baseBytes,
      layerBytes <= span.count && layerOff <= span.count - layerBytes
    else {
      return ([], [])
    }
    var bases: [BaseGlyphV0] = []
    bases.reserveCapacity(numBase)
    for i in 0..<numBase {
      let p = baseOff + i * 6
      guard let gid = try? span.readUInt16(at: p),
        let first = try? span.readUInt16(at: p + 2),
        let count = try? span.readUInt16(at: p + 4)
      else {
        break
      }
      bases.append(BaseGlyphV0(glyphID: gid, firstLayer: Int(first), numLayers: Int(count)))
    }
    var layers: [LayerV0] = []
    layers.reserveCapacity(numLayer)
    for i in 0..<numLayer {
      let p = layerOff + i * 4
      guard let gid = try? span.readUInt16(at: p),
        let palIdx = try? span.readUInt16(at: p + 2)
      else {
        break
      }
      layers.append(LayerV0(glyphID: gid, paletteIndex: palIdx))
    }
    return (bases, layers)
  }

  private static func parseV1(_ span: Span<UInt8>) -> ([BaseGlyphV1], [Int]) {
    guard span.count >= 26,
      let baseListOffRaw = try? span.readUInt32(at: 14),
      let layerListOffRaw = try? span.readUInt32(at: 18),
      let baseListOff = Int(exactly: baseListOffRaw),
      let layerListOff = Int(exactly: layerListOffRaw)
    else {
      return ([], [])
    }
    var v1Bases: [BaseGlyphV1] = []
    if baseListOff > 0 && baseListOff <= span.count - 4,
      let countRaw = try? span.readUInt32(at: baseListOff), countRaw <= 65_536
    {
      let n = Int(countRaw)
      if n * 6 <= span.count - baseListOff - 4 {
        v1Bases.reserveCapacity(n)
        for i in 0..<n {
          let p = baseListOff + 4 + i * 6
          guard let gid = try? span.readUInt16(at: p),
            let relRaw = try? span.readUInt32(at: p + 2),
            let rel = Int(exactly: relRaw)
          else {
            break
          }
          if rel < span.count - baseListOff {
            v1Bases.append(BaseGlyphV1(glyphID: gid, paintOffset: baseListOff + rel))
          }
        }
      }
    }
    var v1Layers: [Int] = []
    if layerListOff > 0 && layerListOff <= span.count - 4,
      let countRaw = try? span.readUInt32(at: layerListOff), countRaw <= 131_072
    {
      let n = Int(countRaw)
      if n * 4 <= span.count - layerListOff - 4 {
        v1Layers.reserveCapacity(n)
        for i in 0..<n {
          guard let relRaw = try? span.readUInt32(at: layerListOff + 4 + i * 4),
            let rel = Int(exactly: relRaw)
          else {
            break
          }
          let (absOff, ov) = layerListOff.addingReportingOverflow(rel)
          v1Layers.append(ov ? span.count : absOff)
        }
      }
    }
    return (v1Bases, v1Layers)
  }

  func findV1PaintOffset(for glyphID: UInt32) -> Int? {
    guard glyphID <= 0xFFFF && !v1BaseGlyphs.isEmpty else { return nil }
    let target = UInt16(glyphID)
    var lo = 0
    var hi = v1BaseGlyphs.count
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      if v1BaseGlyphs[mid].glyphID < target { lo = mid + 1 } else { hi = mid }
    }
    guard lo < v1BaseGlyphs.count && v1BaseGlyphs[lo].glyphID == target else { return nil }
    return v1BaseGlyphs[lo].paintOffset
  }

  func findV0BaseGlyph(for glyphID: UInt32) -> BaseGlyphV0? {
    guard glyphID <= 0xFFFF && !v0BaseGlyphs.isEmpty else { return nil }
    let target = UInt16(glyphID)
    var lo = 0
    var hi = v0BaseGlyphs.count
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      if v0BaseGlyphs[mid].glyphID < target { lo = mid + 1 } else { hi = mid }
    }
    guard lo < v0BaseGlyphs.count && v0BaseGlyphs[lo].glyphID == target else { return nil }
    return v0BaseGlyphs[lo]
  }
}

/// Pure-Swift 4x4 supersampled linear-light `COLR` v0/v1 + `CPAL` glyph rasterizer.
enum SFNTColorRasterizer {
  static let maxPaintDepth = 32
  static let maxPaintVisits = 4_096
  static let maxBitmapDimension = 512

  struct PaintTraversalState {
    var visiting: Set<Int> = []
    var remainingPaints: Int = SFNTColorRasterizer.maxPaintVisits
  }

  struct Affine2D: Sendable {
    var a: Float
    var b: Float
    var c: Float
    var d: Float
    var tx: Float
    var ty: Float

    static let identity = Self(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    func apply(_ p: SIMD2<Float>) -> SIMD2<Float> {
      SIMD2(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty)
    }

    func concatenating(_ rhs: Affine2D) -> Affine2D {
      Self(
        a: a * rhs.a + c * rhs.b,
        b: b * rhs.a + d * rhs.b,
        c: a * rhs.c + c * rhs.d,
        d: b * rhs.c + d * rhs.d,
        tx: a * rhs.tx + c * rhs.ty + tx,
        ty: b * rhs.tx + d * rhs.ty + ty
      )
    }

    func inverted() -> Affine2D? {
      let det = a * d - b * c
      guard det.isFinite && abs(det) > 1e-8 else { return nil }
      let inv = 1.0 / det
      return Self(
        a: d * inv, b: -b * inv, c: -c * inv, d: a * inv,
        tx: (c * ty - d * tx) * inv, ty: (b * tx - a * ty) * inv
      )
    }
  }

  struct Edge: Sendable {
    let x0: Float
    let y0: Float
    let x1: Float
    let y1: Float
    let dir: Int
  }

  struct ColorStop: Sendable {
    let offset: Float
    let color: SIMD4<Float>
  }

  enum FillShader {
    case solid(SIMD4<Float>)
    case linear(p0: SIMD2<Float>, d: SIMD2<Float>, extend: UInt8, stops: [ColorStop], inv: Affine2D)
    case radial(
      c0: SIMD2<Float>, r0: Float, c1: SIMD2<Float>, r1: Float,
      extend: UInt8, stops: [ColorStop], inv: Affine2D
    )

    func samplePremultiplied(px: Float, py: Float) -> SIMD4<Float> {
      switch self {
      case .solid(let premul):
        return premul
      case .linear(let p0, let d, let extend, let stops, let inv):
        let fp = inv.apply(SIMD2(px, py))
        let denom = d.x * d.x + d.y * d.y
        let t = denom > 1e-8 ? ((fp.x - p0.x) * d.x + (fp.y - p0.y) * d.y) / denom : 0.0
        return SFNTColorRasterizer.evaluateColorLine(t: t, extend: extend, stops: stops)
      case .radial(let c0, let r0, let c1, let r1, let extend, let stops, let inv):
        let fp = inv.apply(SIMD2(px, py))
        guard let t = SFNTColorRasterizer.solveRadialT(p: fp, c0: c0, r0: r0, c1: c1, r1: r1)
        else {
          return .zero
        }
        return SFNTColorRasterizer.evaluateColorLine(t: t, extend: extend, stops: stops)
      }
    }
  }

  struct RenderContext {
    let colr: SFNTCOLRTable
    let foreground: Color
    let scale: Float
    let originX: Float
    let originY: Float
    var usedForeground = false

    func fontToPixel(_ fontTransform: Affine2D) -> Affine2D {
      let toPixel = Affine2D(a: scale, b: 0, c: 0, d: -scale, tx: -originX, ty: originY)
      return toPixel.concatenating(fontTransform)
    }
  }
}
