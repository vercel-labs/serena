/// Pure-Swift TrueType `loca` and `glyf` contour decoder (simple + compound glyphs).
enum SFNTGlyphDecoder {
  private static let maxCompoundDepth = 16
  private static let maxCompoundComponents = 256

  static func parseLoca(
    reader: SFNTReader,
    table: SFNTTableRecord,
    numGlyphs: Int,
    longFormat: Bool,
    glyfLength: Int
  ) throws(SFNTError) -> [Int] {
    let entryCount = numGlyphs + 1
    let stride = longFormat ? 4 : 2
    guard table.length >= entryCount * stride else { throw SFNTError.invalidLocaTable }
    var offsets: [Int] = []
    offsets.reserveCapacity(entryCount)
    var previous = 0
    for i in 0..<entryCount {
      let rawOffset: Int
      if longFormat {
        let value = try reader.readUInt32(at: table.offset + i * 4)
        guard value <= 0x7FFF_FFFF else { throw SFNTError.invalidLocaTable }
        rawOffset = Int(value)
      } else {
        rawOffset = Int(try reader.readUInt16(at: table.offset + i * 2)) * 2
      }
      guard rawOffset >= previous && rawOffset <= glyfLength else {
        throw SFNTError.invalidLocaTable
      }
      offsets.append(rawOffset)
      previous = rawOffset
    }
    return offsets
  }

  static func decodeGlyph(
    glyphID: UInt32,
    glyfBytes: Span<UInt8>,
    locaOffsets: [Int],
    depth: Int,
    gvar: SFNTGVarTable? = nil,
    normalizedCoords: [Float] = []
  ) throws(SFNTError) -> [[QuadraticSegment]] {
    var budget = maxCompoundComponents
    return try decodeGlyphBounded(
      glyphID: glyphID,
      glyfBytes: glyfBytes,
      locaOffsets: locaOffsets,
      depth: depth,
      gvar: gvar,
      normalizedCoords: normalizedCoords,
      remainingComponents: &budget
    )
  }

  static func glyphPointCount(
    glyphID: UInt32,
    glyfBytes: Span<UInt8>,
    locaOffsets: [Int]
  ) -> Int {
    guard let idx = Int(exactly: glyphID), idx < locaOffsets.count - 1 else { return -1 }
    let start = locaOffsets[idx]
    let end = locaOffsets[idx + 1]
    if start == end { return 0 }
    guard end - start >= 10 && end <= glyfBytes.count,
      let contourCount = try? glyfBytes.readInt16(at: start)
    else {
      return -1
    }
    if contourCount == 0 { return 0 }
    if contourCount > 0 {
      let lastEndOff = start + 10 + (Int(contourCount) - 1) * 2
      guard lastEndOff + 2 <= end, let lastPt = try? glyfBytes.readUInt16(at: lastEndOff) else {
        return -1
      }
      return Int(lastPt) + 1
    }
    var pos = start + 10
    var count = 0
    while pos + 4 <= end && count < maxCompoundComponents {
      guard let flags = try? glyfBytes.readUInt16(at: pos) else { return -1 }
      pos += 4
      pos += (flags & 0x0001) != 0 ? 4 : 2
      if (flags & 0x0008) != 0 {
        pos += 2
      } else if (flags & 0x0040) != 0 {
        pos += 4
      } else if (flags & 0x0080) != 0 {
        pos += 8
      }
      count += 1
      if (flags & 0x0020) == 0 { break }
    }
    return count
  }

  static func decodeGlyphBounded(
    glyphID: UInt32,
    glyfBytes: Span<UInt8>,
    locaOffsets: [Int],
    depth: Int,
    gvar: SFNTGVarTable?,
    normalizedCoords: [Float],
    remainingComponents: inout Int
  ) throws(SFNTError) -> [[QuadraticSegment]] {
    guard depth <= maxCompoundDepth else { throw SFNTError.compoundRecursionLimitExceeded }
    guard let idx = Int(exactly: glyphID), idx < locaOffsets.count - 1 else {
      throw SFNTError.invalidGlyphData(glyphID: glyphID)
    }
    let start = locaOffsets[idx]
    let end = locaOffsets[idx + 1]
    if start == end { return [] }
    guard end - start >= 10 && end <= glyfBytes.count else {
      throw SFNTError.invalidGlyphData(glyphID: glyphID)
    }
    let reader = glyfBytes
    let contourCount = try reader.readInt16(at: start)
    if contourCount >= 0 {
      return try decodeSimpleGlyph(
        reader: reader, start: start, end: end, contourCount: Int(contourCount),
        glyphID: glyphID, gvar: gvar, normalizedCoords: normalizedCoords
      )
    }
    return try decodeCompoundGlyph(
      reader: reader, glyfBytes: glyfBytes, locaOffsets: locaOffsets,
      start: start, end: end, glyphID: glyphID, depth: depth,
      gvar: gvar, normalizedCoords: normalizedCoords,
      remainingComponents: &remainingComponents
    )
  }

  private static func decodeSimpleGlyph(
    reader: SFNTReader,
    start: Int,
    end: Int,
    contourCount: Int,
    glyphID: UInt32,
    gvar: SFNTGVarTable?,
    normalizedCoords: [Float]
  ) throws(SFNTError) -> [[QuadraticSegment]] {
    if contourCount == 0 { return [] }
    var pos = start + 10
    guard pos + contourCount * 2 + 2 <= end else {
      throw SFNTError.invalidGlyphData(glyphID: glyphID)
    }
    var endPts: [Int] = []
    endPts.reserveCapacity(contourCount)
    var prevEnd = -1
    for _ in 0..<contourCount {
      let pt = Int(try reader.readUInt16(at: pos))
      guard pt > prevEnd else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
      endPts.append(pt)
      prevEnd = pt
      pos += 2
    }
    let pointCount = prevEnd + 1
    let instructionLen = Int(try reader.readUInt16(at: pos))
    pos += 2 + instructionLen
    guard pos <= end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }

    let flags = try decodeSimpleFlags(
      reader: reader, pos: &pos, end: end, pointCount: pointCount, glyphID: glyphID
    )
    var xs = try decodeCoordinates(
      reader: reader, pos: &pos, end: end, flags: flags,
      shortMask: 0x02, sameOrPositiveMask: 0x10, glyphID: glyphID
    )
    var ys = try decodeCoordinates(
      reader: reader, pos: &pos, end: end, flags: flags,
      shortMask: 0x04, sameOrPositiveMask: 0x20, glyphID: glyphID
    )
    if let gvar, !normalizedCoords.isEmpty {
      gvar.applySimpleGlyphDeltas(
        glyphID: glyphID, xs: &xs, ys: &ys, endPts: endPts, normalizedCoords: normalizedCoords
      )
    }

    var contours: [[QuadraticSegment]] = []
    contours.reserveCapacity(contourCount)
    var contourStart = 0
    for contourEnd in endPts {
      let contour = buildContourSegments(
        xs: xs, ys: ys, flags: flags, start: contourStart, end: contourEnd
      )
      if !contour.isEmpty {
        contours.append(contour)
      }
      contourStart = contourEnd + 1
    }
    return contours
  }

  private static func decodeSimpleFlags(
    reader: SFNTReader,
    pos: inout Int,
    end: Int,
    pointCount: Int,
    glyphID: UInt32
  ) throws(SFNTError) -> [UInt8] {
    var flags: [UInt8] = []
    flags.reserveCapacity(pointCount)
    while flags.count < pointCount {
      guard pos < end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
      let flag = try reader.readUInt8(at: pos)
      pos += 1
      flags.append(flag)
      if (flag & 0x08) != 0 {
        guard pos < end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
        let repeatCount = Int(try reader.readUInt8(at: pos))
        pos += 1
        guard flags.count + repeatCount <= pointCount else {
          throw SFNTError.invalidGlyphData(glyphID: glyphID)
        }
        for _ in 0..<repeatCount {
          flags.append(flag)
        }
      }
    }
    return flags
  }

  private static func decodeCoordinates(
    reader: SFNTReader,
    pos: inout Int,
    end: Int,
    flags: [UInt8],
    shortMask: UInt8,
    sameOrPositiveMask: UInt8,
    glyphID: UInt32
  ) throws(SFNTError) -> [Float] {
    var coords: [Float] = []
    coords.reserveCapacity(flags.count)
    var current: Int32 = 0
    for flag in flags {
      let isShort = (flag & shortMask) != 0
      let isSameOrPos = (flag & sameOrPositiveMask) != 0
      if isShort {
        guard pos < end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
        let delta = Int32(try reader.readUInt8(at: pos))
        pos += 1
        current += isSameOrPos ? delta : -delta
      } else if !isSameOrPos {
        guard pos + 2 <= end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
        current += Int32(try reader.readInt16(at: pos))
        pos += 2
      }
      coords.append(Float(current))
    }
    return coords
  }

  /// Converts a TrueType contour with on-curve (`flag & 1 != 0`) and off-curve points into
  /// closed quadratic Bezier segments with implied on-curve midpoints.
  private static func buildContourSegments(
    xs: [Float],
    ys: [Float],
    flags: [UInt8],
    start: Int,
    end: Int
  ) -> [QuadraticSegment] {
    let count = end - start + 1
    guard count >= 2 else { return [] }

    func pt(_ i: Int) -> SIMD2<Float> {
      let idx = start + ((i % count) + count) % count
      return SIMD2(xs[idx], ys[idx])
    }
    func onCurve(_ i: Int) -> Bool {
      let idx = start + ((i % count) + count) % count
      return (flags[idx] & 0x01) != 0
    }

    let firstOn = (0..<count).first { onCurve($0) }
    var segments: [QuadraticSegment] = []
    segments.reserveCapacity(count)

    let origin: SIMD2<Float>
    let startIndex: Int
    if let first = firstOn {
      origin = pt(first)
      startIndex = first + 1
    } else {
      origin = (pt(count - 1) + pt(0)) * 0.5
      startIndex = 0
    }

    var current = origin
    var pendingControl: SIMD2<Float>?
    for step in 0..<count {
      let i = startIndex + step
      let p = pt(i)
      if onCurve(i) {
        if let ctrl = pendingControl {
          segments.append(QuadraticSegment(p0: current, p1: ctrl, p2: p))
          pendingControl = nil
        } else if current != p {
          segments.append(.line(from: current, to: p))
        }
        current = p
      } else if let ctrl = pendingControl {
        let mid = (ctrl + p) * 0.5
        segments.append(QuadraticSegment(p0: current, p1: ctrl, p2: mid))
        current = mid
        pendingControl = p
      } else {
        pendingControl = p
      }
    }

    if let ctrl = pendingControl {
      segments.append(QuadraticSegment(p0: current, p1: ctrl, p2: origin))
    } else if current != origin {
      segments.append(.line(from: current, to: origin))
    }
    return segments
  }
}

extension SFNTGlyphDecoder {
  static func decodeCompoundGlyph(
    reader: SFNTReader,
    glyfBytes: Span<UInt8>,
    locaOffsets: [Int],
    start: Int,
    end: Int,
    glyphID: UInt32,
    depth: Int,
    gvar: SFNTGVarTable?,
    normalizedCoords: [Float],
    remainingComponents: inout Int
  ) throws(SFNTError) -> [[QuadraticSegment]] {
    var pos = start + 10
    var components:
      [(gid: UInt32, m00: Float, m01: Float, m10: Float, m11: Float, dx: Float, dy: Float)] = []
    var hasMore = true

    while hasMore {
      guard remainingComponents > 0 else { throw SFNTError.compoundRecursionLimitExceeded }
      remainingComponents -= 1
      guard pos + 4 <= end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
      let flags = try reader.readUInt16(at: pos)
      let compGID = UInt32(try reader.readUInt16(at: pos + 2))
      pos += 4

      let (rawDX, rawDY) = try readComponentOffsets(
        reader: reader, pos: &pos, end: end, flags: flags, glyphID: glyphID
      )
      let (m00, m01, m10, m11) = try readComponentMatrix(
        reader: reader, pos: &pos, end: end, flags: flags, glyphID: glyphID
      )
      let scaleOffset = (flags & 0x0800) != 0 && (flags & 0x1000) == 0
      let dx = scaleOffset ? (m00 * rawDX + m10 * rawDY) : rawDX
      let dy = scaleOffset ? (m01 * rawDX + m11 * rawDY) : rawDY
      components.append((compGID, m00, m01, m10, m11, dx, dy))
      hasMore = (flags & 0x0020) != 0
    }

    let compDeltas = gvar?.compoundComponentDeltas(
      glyphID: glyphID, componentCount: components.count, normalizedCoords: normalizedCoords
    )
    var combined: [[QuadraticSegment]] = []
    for (idx, comp) in components.enumerated() {
      let delta: SIMD2<Float> =
        if let compDeltas, idx < compDeltas.count {
          compDeltas[idx]
        } else {
          .zero
        }
      let childContours = try decodeGlyphBounded(
        glyphID: comp.gid, glyfBytes: glyfBytes, locaOffsets: locaOffsets,
        depth: depth + 1, gvar: gvar, normalizedCoords: normalizedCoords,
        remainingComponents: &remainingComponents
      )
      let finalDX = comp.dx + delta.x
      let finalDY = comp.dy + delta.y
      for contour in childContours {
        let transformed = contour.map { seg in
          QuadraticSegment(
            p0: transformPoint(
              seg.p0, m00: comp.m00, m01: comp.m01, m10: comp.m10, m11: comp.m11,
              dx: finalDX, dy: finalDY
            ),
            p1: transformPoint(
              seg.p1, m00: comp.m00, m01: comp.m01, m10: comp.m10, m11: comp.m11,
              dx: finalDX, dy: finalDY
            ),
            p2: transformPoint(
              seg.p2, m00: comp.m00, m01: comp.m01, m10: comp.m10, m11: comp.m11,
              dx: finalDX, dy: finalDY
            )
          )
        }
        combined.append(transformed)
      }
    }
    return combined
  }

  private static func readComponentOffsets(
    reader: SFNTReader,
    pos: inout Int,
    end: Int,
    flags: UInt16,
    glyphID: UInt32
  ) throws(SFNTError) -> (Float, Float) {
    let words = (flags & 0x0001) != 0
    let xyValues = (flags & 0x0002) != 0
    let raw1: Float
    let raw2: Float
    if words {
      guard pos + 4 <= end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
      raw1 = Float(try reader.readInt16(at: pos))
      raw2 = Float(try reader.readInt16(at: pos + 2))
      pos += 4
    } else {
      guard pos + 2 <= end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
      raw1 = Float(try reader.readInt8(at: pos))
      raw2 = Float(try reader.readInt8(at: pos + 1))
      pos += 2
    }
    return xyValues ? (raw1, raw2) : (0, 0)
  }

  private static func readComponentMatrix(
    reader: SFNTReader,
    pos: inout Int,
    end: Int,
    flags: UInt16,
    glyphID: UInt32
  ) throws(SFNTError) -> (Float, Float, Float, Float) {
    let invF2Dot14: Float = 1.0 / 16_384.0
    if (flags & 0x0008) != 0 {
      guard pos + 2 <= end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
      let s = Float(try reader.readInt16(at: pos)) * invF2Dot14
      pos += 2
      return (s, 0, 0, s)
    }
    if (flags & 0x0040) != 0 {
      guard pos + 4 <= end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
      let sx = Float(try reader.readInt16(at: pos)) * invF2Dot14
      let sy = Float(try reader.readInt16(at: pos + 2)) * invF2Dot14
      pos += 4
      return (sx, 0, 0, sy)
    }
    if (flags & 0x0080) != 0 {
      guard pos + 8 <= end else { throw SFNTError.invalidGlyphData(glyphID: glyphID) }
      let m00 = Float(try reader.readInt16(at: pos)) * invF2Dot14
      let m01 = Float(try reader.readInt16(at: pos + 2)) * invF2Dot14
      let m10 = Float(try reader.readInt16(at: pos + 4)) * invF2Dot14
      let m11 = Float(try reader.readInt16(at: pos + 6)) * invF2Dot14
      pos += 8
      return (m00, m01, m10, m11)
    }
    return (1, 0, 0, 1)
  }

  private static func transformPoint(
    _ p: SIMD2<Float>,
    m00: Float,
    m01: Float,
    m10: Float,
    m11: Float,
    dx: Float,
    dy: Float
  ) -> SIMD2<Float> {
    SIMD2(m00 * p.x + m10 * p.y + dx, m01 * p.x + m11 * p.y + dy)
  }
}
