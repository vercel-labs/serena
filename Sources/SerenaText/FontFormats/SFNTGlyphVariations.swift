/// Pure-Swift OpenType `gvar` glyph outline variation decoder with TrueType IUP interpolation.
struct SFNTGVarTable: Sendable {
  private static let maxTupleCount = 4_096

  let axisCount: Int
  let sharedTuples: [[Float]]
  let glyphOffsets: [Int]
  let glyphDataStart: Int
  let rawBytes: [UInt8]

  private struct TupleHeader {
    let dataSize: Int
    let hasPrivatePoints: Bool
    let scalar: Float
  }

  static func parse(
    _ r: SFNTReader,
    table: SFNTTableRecord,
    expectedGlyphCount: Int
  ) -> SFNTGVarTable? {
    guard table.length >= 20 else { return nil }
    guard let major = try? r.readUInt16(at: table.offset), major == 1,
      let axisCountRaw = try? r.readUInt16(at: table.offset + 4),
      let sharedCountRaw = try? r.readUInt16(at: table.offset + 6),
      let sharedOffRaw = try? r.readUInt32(at: table.offset + 8),
      let glyphCountRaw = try? r.readUInt16(at: table.offset + 12),
      let flags = try? r.readUInt16(at: table.offset + 14),
      let dataArrayOffRaw = try? r.readUInt32(at: table.offset + 16)
    else {
      return nil
    }
    let axisCount = Int(axisCountRaw)
    let sharedCount = Int(sharedCountRaw)
    let glyphCount = Int(glyphCountRaw)
    guard axisCount > 0 && axisCount <= 64,
      glyphCount > 0 && glyphCount == expectedGlyphCount,
      let sharedOff = Int(exactly: sharedOffRaw),
      let dataStart = Int(exactly: dataArrayOffRaw),
      sharedOff <= table.length && dataStart <= table.length
    else {
      return nil
    }
    let longOffsets = (flags & 0x0001) != 0
    let entryStride = longOffsets ? 4 : 2
    let offsetBytes = (glyphCount + 1) * entryStride
    guard 20 + offsetBytes <= table.length else { return nil }

    let sharedTuples = parseSharedTuples(
      r,
      start: table.offset + sharedOff,
      end: table.end,
      axisCount: axisCount,
      count: sharedCount
    )
    guard let sharedTuples else { return nil }

    var offsets: [Int] = []
    offsets.reserveCapacity(glyphCount + 1)
    let availData = table.length - dataStart
    for i in 0...glyphCount {
      let off: Int
      if longOffsets {
        guard let v = try? r.readUInt32(at: table.offset + 20 + i * 4), v <= 0x7FFF_FFFF else {
          return nil
        }
        off = Int(v)
      } else {
        guard let v = try? r.readUInt16(at: table.offset + 20 + i * 2) else { return nil }
        off = Int(v) * 2
      }
      guard off >= 0 && off <= availData else { return nil }
      offsets.append(off)
    }

    guard let rawBytes = try? r.copyBytes(at: table.offset, length: table.length) else {
      return nil
    }
    return SFNTGVarTable(
      axisCount: axisCount,
      sharedTuples: sharedTuples,
      glyphOffsets: offsets,
      glyphDataStart: dataStart,
      rawBytes: rawBytes
    )
  }

  private static func parseSharedTuples(
    _ r: SFNTReader, start: Int, end: Int, axisCount: Int, count: Int
  ) -> [[Float]]? {
    let (needed, ov) = (count * axisCount).multipliedReportingOverflow(by: 2)
    guard !ov && start >= 0 && start <= end && needed <= end - start else { return nil }
    var tuples: [[Float]] = []
    tuples.reserveCapacity(count)
    var pos = start
    for _ in 0..<count {
      var tuple: [Float] = []
      tuple.reserveCapacity(axisCount)
      for _ in 0..<axisCount {
        guard let v = try? r.readF2Dot14(at: pos) else { return nil }
        tuple.append(v)
        pos += 2
      }
      tuples.append(tuple)
    }
    return tuples
  }

  func applySimpleGlyphDeltas(
    glyphID: UInt32,
    xs: inout [Float],
    ys: inout [Float],
    endPts: [Int],
    normalizedCoords: [Float]
  ) {
    guard !normalizedCoords.isEmpty else { return }
    let outlineCount = xs.count
    guard
      let (dx, dy) = accumulateSimpleDeltas(
        glyphID: glyphID, origX: xs, origY: ys, endPts: endPts,
        totalPoints: outlineCount + 4, normalizedCoords: normalizedCoords
      )
    else {
      return
    }
    let lsbShift = dx[outlineCount]
    for i in 0..<outlineCount {
      xs[i] += dx[i] - lsbShift
      ys[i] += dy[i]
    }
  }

  func compoundComponentDeltas(
    glyphID: UInt32, componentCount: Int, normalizedCoords: [Float]
  ) -> [SIMD2<Float>]? {
    guard !normalizedCoords.isEmpty && componentCount > 0 else { return nil }
    guard
      let (dx, dy) = accumulateDirectDeltas(
        glyphID: glyphID, totalPoints: componentCount + 4, normalizedCoords: normalizedCoords
      )
    else {
      return nil
    }
    return (0..<componentCount).map { SIMD2(dx[$0], dy[$0]) }
  }

  func phantomAdvanceDelta(
    glyphID: UInt32, pointCount: Int, normalizedCoords: [Float]
  ) -> Float {
    guard !normalizedCoords.isEmpty && pointCount >= 0 else { return 0.0 }
    guard
      let (dx, _) = accumulateDirectDeltas(
        glyphID: glyphID, totalPoints: pointCount + 4, normalizedCoords: normalizedCoords
      )
    else {
      return 0.0
    }
    let delta = dx[pointCount + 1] - dx[pointCount]
    return delta.isFinite ? delta : 0.0
  }

  private func accumulateSimpleDeltas(
    glyphID: UInt32,
    origX: [Float],
    origY: [Float],
    endPts: [Int],
    totalPoints: Int,
    normalizedCoords: [Float]
  ) -> ([Float], [Float])? {
    var totalDX = [Float](repeating: 0.0, count: totalPoints)
    var totalDY = [Float](repeating: 0.0, count: totalPoints)
    let ok = decodeGlyphTuples(
      glyphID: glyphID,
      totalPoints: totalPoints,
      normalizedCoords: normalizedCoords
    ) { scalar, pointNumbers, rawDX, rawDY in
      if let pts = pointNumbers {
        var tupleDX = [Float](repeating: 0.0, count: totalPoints)
        var tupleDY = [Float](repeating: 0.0, count: totalPoints)
        var touched = [Bool](repeating: false, count: totalPoints)
        let n = min(pts.count, min(rawDX.count, rawDY.count))
        for i in 0..<n {
          let pt = pts[i]
          guard pt >= 0 && pt < totalPoints else { continue }
          tupleDX[pt] = Float(rawDX[i]) * scalar
          tupleDY[pt] = Float(rawDY[i]) * scalar
          touched[pt] = true
        }
        Self.interpolateUntouchedPoints(
          origX: origX, origY: origY, endPts: endPts,
          touched: touched, dx: &tupleDX, dy: &tupleDY
        )
        for i in 0..<totalPoints {
          totalDX[i] += tupleDX[i]
          totalDY[i] += tupleDY[i]
        }
      } else {
        let n = min(totalPoints, min(rawDX.count, rawDY.count))
        for i in 0..<n {
          totalDX[i] += Float(rawDX[i]) * scalar
          totalDY[i] += Float(rawDY[i]) * scalar
        }
      }
    }
    return ok ? (totalDX, totalDY) : nil
  }

  private func accumulateDirectDeltas(
    glyphID: UInt32,
    totalPoints: Int,
    normalizedCoords: [Float]
  ) -> ([Float], [Float])? {
    var totalDX = [Float](repeating: 0.0, count: totalPoints)
    var totalDY = [Float](repeating: 0.0, count: totalPoints)
    let ok = decodeGlyphTuples(
      glyphID: glyphID,
      totalPoints: totalPoints,
      normalizedCoords: normalizedCoords
    ) { scalar, pointNumbers, rawDX, rawDY in
      if let pts = pointNumbers {
        let n = min(pts.count, min(rawDX.count, rawDY.count))
        for i in 0..<n {
          let pt = pts[i]
          guard pt >= 0 && pt < totalPoints else { continue }
          totalDX[pt] += Float(rawDX[i]) * scalar
          totalDY[pt] += Float(rawDY[i]) * scalar
        }
      } else {
        let n = min(totalPoints, min(rawDX.count, rawDY.count))
        for i in 0..<n {
          totalDX[i] += Float(rawDX[i]) * scalar
          totalDY[i] += Float(rawDY[i]) * scalar
        }
      }
    }
    return ok ? (totalDX, totalDY) : nil
  }
}

extension SFNTGVarTable {
  private func decodeGlyphTuples(
    glyphID: UInt32,
    totalPoints: Int,
    normalizedCoords: [Float],
    onTuple: (Float, [Int]?, [Int16], [Int16]) -> Void
  ) -> Bool {
    guard let idx = Int(exactly: glyphID), idx < glyphOffsets.count - 1 else { return false }
    let gStart = glyphDataStart + glyphOffsets[idx]
    let gEnd = glyphDataStart + glyphOffsets[idx + 1]
    if gStart == gEnd { return false }
    guard gEnd - gStart >= 4 && gEnd <= rawBytes.count else { return false }

    let span = rawBytes.span
    guard let countWord = try? span.readUInt16(at: gStart),
      let dataRel = try? span.readUInt16(at: gStart + 2)
    else {
      return false
    }
    let hasSharedPoints = (countWord & 0x8000) != 0
    let tupleCount = Int(countWord & 0x0FFF)
    guard tupleCount > 0 && tupleCount <= Self.maxTupleCount else { return false }

    var headerPos = gStart + 4
    var serializedPos = gStart + Int(dataRel)
    guard serializedPos <= gEnd else { return false }

    var headers: [TupleHeader] = []
    headers.reserveCapacity(tupleCount)
    for _ in 0..<tupleCount {
      guard
        let header = readTupleHeader(
          span, pos: &headerPos, end: gEnd, normalizedCoords: normalizedCoords
        )
      else {
        return false
      }
      headers.append(header)
    }

    var sharedPoints: [Int]?
    if hasSharedPoints {
      guard let parsed = Self.unpackPointNumbers(span, pos: &serializedPos, end: gEnd) else {
        return false
      }
      sharedPoints = parsed
    }

    for h in headers {
      let tupleEnd = serializedPos + h.dataSize
      guard tupleEnd <= gEnd else { return false }
      if h.scalar != 0.0 {
        var pos = serializedPos
        let pts: [Int]?
        if h.hasPrivatePoints {
          guard let parsed = Self.unpackPointNumbers(span, pos: &pos, end: tupleEnd) else {
            return false
          }
          pts = parsed
        } else {
          pts = sharedPoints
        }
        let deltaCount = pts?.count ?? totalPoints
        if let dx = Self.unpackDeltas(span, pos: &pos, end: tupleEnd, count: deltaCount),
          let dy = Self.unpackDeltas(span, pos: &pos, end: tupleEnd, count: deltaCount)
        {
          onTuple(h.scalar, pts, dx, dy)
        }
      }
      serializedPos = tupleEnd
    }
    return true
  }

  private func readTupleHeader(
    _ r: SFNTReader,
    pos: inout Int,
    end: Int,
    normalizedCoords: [Float]
  ) -> TupleHeader? {
    guard pos + 4 <= end,
      let dataSize = try? r.readUInt16(at: pos),
      let tupleIndex = try? r.readUInt16(at: pos + 2)
    else {
      return nil
    }
    pos += 4
    let embeddedPeak = (tupleIndex & 0x8000) != 0
    let intermediate = (tupleIndex & 0x4000) != 0
    let privatePoints = (tupleIndex & 0x2000) != 0
    let sharedIdx = Int(tupleIndex & 0x0FFF)

    let peak: [Float]
    if embeddedPeak {
      guard let p = Self.readTupleCoords(r, pos: &pos, end: end, count: axisCount) else {
        return nil
      }
      peak = p
    } else {
      guard sharedIdx < sharedTuples.count else { return nil }
      peak = sharedTuples[sharedIdx]
    }
    var start: [Float]?
    var finish: [Float]?
    if intermediate {
      guard let s = Self.readTupleCoords(r, pos: &pos, end: end, count: axisCount),
        let e = Self.readTupleCoords(r, pos: &pos, end: end, count: axisCount)
      else {
        return nil
      }
      start = s
      finish = e
    }
    let scalar = Self.tupleScalar(
      peak: peak, start: start, end: finish, coords: normalizedCoords
    )
    return TupleHeader(dataSize: Int(dataSize), hasPrivatePoints: privatePoints, scalar: scalar)
  }

  private static func readTupleCoords(
    _ r: SFNTReader,
    pos: inout Int,
    end: Int,
    count: Int
  ) -> [Float]? {
    guard pos + count * 2 <= end else { return nil }
    var out: [Float] = []
    out.reserveCapacity(count)
    for _ in 0..<count {
      guard let v = try? r.readF2Dot14(at: pos) else { return nil }
      out.append(v)
      pos += 2
    }
    return out
  }

  private static func tupleScalar(
    peak: [Float],
    start: [Float]?,
    end: [Float]?,
    coords: [Float]
  ) -> Float {
    var scalar: Float = 1.0
    for i in 0..<peak.count {
      let p = peak[i]
      if p == 0.0 { continue }
      let c: Float = i < coords.count ? coords[i] : 0.0
      if let sArr = start, let eArr = end {
        let s = sArr[i]
        let e = eArr[i]
        if s > p || p > e || (s < 0.0 && e > 0.0 && p != 0.0) { continue }
        if c == p { continue }
        if c <= s || c >= e { return 0.0 }
        scalar *= (c < p) ? ((c - s) / (p - s)) : ((e - c) / (e - p))
      } else {
        if c == p { continue }
        if (p > 0.0 && (c <= 0.0 || c > p)) || (p < 0.0 && (c >= 0.0 || c < p)) {
          return 0.0
        }
        scalar *= c / p
      }
    }
    return scalar
  }

  private static func unpackPointNumbers(
    _ r: SFNTReader,
    pos: inout Int,
    end: Int
  ) -> [Int]?? {
    guard pos < end, let first = try? r.readUInt8(at: pos) else { return nil }
    pos += 1
    if first == 0 {
      return .some(nil)  // All points touched.
    }
    let totalCount: Int
    if (first & 0x80) != 0 {
      guard pos < end, let second = try? r.readUInt8(at: pos) else { return nil }
      pos += 1
      totalCount = (Int(first & 0x7F) << 8) | Int(second)
    } else {
      totalCount = Int(first)
    }
    var pts: [Int] = []
    pts.reserveCapacity(min(totalCount, 4_096))
    var running = 0
    while pts.count < totalCount {
      guard pos < end, let ctrl = try? r.readUInt8(at: pos) else { return nil }
      pos += 1
      let is16 = (ctrl & 0x80) != 0
      let runCount = Int(ctrl & 0x7F) + 1
      for _ in 0..<runCount {
        guard pts.count < totalCount else { break }
        if is16 {
          guard pos + 2 <= end, let d = try? r.readUInt16(at: pos) else { return nil }
          pos += 2
          running += Int(d)
        } else {
          guard pos < end, let d = try? r.readUInt8(at: pos) else { return nil }
          pos += 1
          running += Int(d)
        }
        pts.append(running)
      }
    }
    return .some(pts)
  }

  private static func unpackDeltas(
    _ r: SFNTReader,
    pos: inout Int,
    end: Int,
    count: Int
  ) -> [Int16]? {
    var out: [Int16] = []
    out.reserveCapacity(count)
    while out.count < count {
      guard pos < end, let ctrl = try? r.readUInt8(at: pos) else { return nil }
      pos += 1
      let runCount = Int(ctrl & 0x3F) + 1
      let remaining = count - out.count
      let take = min(runCount, remaining)
      if (ctrl & 0x80) != 0 {
        for _ in 0..<take { out.append(0) }
      } else if (ctrl & 0x40) != 0 {
        guard pos + runCount * 2 <= end else { return nil }
        for i in 0..<take {
          guard let v = try? r.readInt16(at: pos + i * 2) else { return nil }
          out.append(v)
        }
        pos += runCount * 2
      } else {
        guard pos + runCount <= end else { return nil }
        for i in 0..<take {
          guard let v = try? r.readInt8(at: pos + i) else { return nil }
          out.append(Int16(v))
        }
        pos += runCount
      }
    }
    return out
  }

  /// TrueType IUP: interpolates untouched outline points per contour along X and Y independently.
  private static func interpolateUntouchedPoints(
    origX: [Float],
    origY: [Float],
    endPts: [Int],
    touched: [Bool],
    dx: inout [Float],
    dy: inout [Float]
  ) {
    var contourStart = 0
    for contourEnd in endPts {
      guard contourEnd >= contourStart && contourEnd < origX.count else { break }
      var touchedIndices: [Int] = []
      for i in contourStart...contourEnd where touched[i] {
        touchedIndices.append(i)
      }
      if touchedIndices.count == 1 {
        let p = touchedIndices[0]
        for i in contourStart...contourEnd where i != p {
          dx[i] = dx[p]
          dy[i] = dy[p]
        }
      } else if touchedIndices.count >= 2 {
        let m = touchedIndices.count
        for k in 0..<m {
          let a = touchedIndices[k]
          let b = touchedIndices[(k + 1) % m]
          var cur = (a == contourEnd) ? contourStart : (a + 1)
          while cur != b {
            dx[cur] = iupAxis(
              orig: origX[cur], origA: origX[a], origB: origX[b], deltaA: dx[a], deltaB: dx[b]
            )
            dy[cur] = iupAxis(
              orig: origY[cur], origA: origY[a], origB: origY[b], deltaA: dy[a], deltaB: dy[b]
            )
            cur = (cur == contourEnd) ? contourStart : (cur + 1)
          }
        }
      }
      contourStart = contourEnd + 1
    }
  }

  private static func iupAxis(
    orig: Float,
    origA: Float,
    origB: Float,
    deltaA: Float,
    deltaB: Float
  ) -> Float {
    if origA == origB {
      return deltaA == deltaB ? deltaA : 0.0
    }
    let loC = min(origA, origB)
    let hiC = max(origA, origB)
    let loD = origA < origB ? deltaA : deltaB
    let hiD = origA < origB ? deltaB : deltaA
    if orig <= loC { return loD }
    if orig >= hiC { return hiD }
    let t = (orig - origA) / (origB - origA)
    return deltaA + t * (deltaB - deltaA)
  }
}
