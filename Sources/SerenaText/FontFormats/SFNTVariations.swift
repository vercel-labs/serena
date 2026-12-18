/// Named variation instance declared in an OpenType `fvar` table.
struct SFNTNamedInstance: Sendable, Equatable {
  let subfamilyNameID: UInt16
  let coordinates: [Float]
  let postScriptNameID: UInt16?
}

/// Axis coordinate range `(start, peak, end)` inside an `ItemVariationStore` region.
struct SFNTRegionAxis: Sendable, Equatable {
  let start: Float
  let peak: Float
  let end: Float
}

/// Region spanning one or more design axes in an `ItemVariationStore`.
struct SFNTVariationRegion: Sendable, Equatable {
  let axes: [SFNTRegionAxis]

  func scalar(for coords: [Float]) -> Float {
    var result: Float = 1.0
    for axisIdx in 0..<axes.count {
      let ax = axes[axisIdx]
      let c: Float = axisIdx < coords.count ? coords[axisIdx] : 0.0
      if ax.peak == 0.0 || c == ax.peak { continue }
      if ax.start > ax.peak || ax.peak > ax.end { continue }
      if ax.start < 0.0 && ax.end > 0.0 && ax.peak != 0.0 { continue }
      if c <= ax.start || c >= ax.end { return 0.0 }
      if c < ax.peak {
        result *= (c - ax.start) / (ax.peak - ax.start)
      } else {
        result *= (ax.end - c) / (ax.end - ax.peak)
      }
    }
    return result
  }
}

/// Single `ItemVariationData` subtable storing delta rows indexed by `(outer, inner)`.
struct SFNTItemVariationData: Sendable, Equatable {
  let regionIndexes: [Int]
  let rows: [[Int32]]
}

/// OpenType `ItemVariationStore` shared by `HVAR` and `CFF2` (`vstore`).
struct SFNTItemVariationStore: Sendable, Equatable {
  private static let maxRegions = 4_096
  private static let maxDataSubtables = 4_096
  private static let maxItemsPerSubtable = 65_536

  let regions: [SFNTVariationRegion]
  let dataSets: [SFNTItemVariationData?]

  func regionScalars(forOuterIndex outerIndex: Int, normalizedCoords: [Float]) -> [Float] {
    guard outerIndex >= 0 && outerIndex < dataSets.count, let data = dataSets[outerIndex] else {
      return []
    }
    var out: [Float] = []
    out.reserveCapacity(data.regionIndexes.count)
    for regIdx in data.regionIndexes {
      if regIdx >= 0 && regIdx < regions.count {
        out.append(regions[regIdx].scalar(for: normalizedCoords))
      } else {
        out.append(0.0)
      }
    }
    return out
  }

  func delta(outerIndex: Int, innerIndex: Int, normalizedCoords: [Float]) -> Float {
    guard outerIndex >= 0 && outerIndex < dataSets.count,
      let data = dataSets[outerIndex],
      innerIndex >= 0 && innerIndex < data.rows.count
    else {
      return 0.0
    }
    let row = data.rows[innerIndex]
    let count = min(row.count, data.regionIndexes.count)
    var sum: Float = 0.0
    for i in 0..<count {
      let regIdx = data.regionIndexes[i]
      guard regIdx >= 0 && regIdx < regions.count else { continue }
      let s = regions[regIdx].scalar(for: normalizedCoords)
      if s != 0.0 {
        sum += Float(row[i]) * s
      }
    }
    return sum.isFinite ? sum : 0.0
  }

  static func parse(_ r: SFNTReader, offset: Int, end: Int) -> SFNTItemVariationStore? {
    guard offset >= 0 && offset + 8 <= end else { return nil }
    guard let format = try? r.readUInt16(at: offset), format == 1 else { return nil }
    guard let regRel = try? r.readUInt32(at: offset + 2),
      let dataCountRaw = try? r.readUInt16(at: offset + 6)
    else {
      return nil
    }
    let dataCount = Int(dataCountRaw)
    guard dataCount <= maxDataSubtables,
      8 + dataCount * 4 <= end - offset,
      let regRelInt = Int(exactly: regRel),
      regRelInt <= end - offset
    else {
      return nil
    }
    let regOffset = offset + regRelInt
    guard let regions = parseRegionList(r, offset: regOffset, end: end) else { return nil }

    var dataSets: [SFNTItemVariationData?] = []
    dataSets.reserveCapacity(dataCount)
    for i in 0..<dataCount {
      guard let rel = try? r.readUInt32(at: offset + 8 + i * 4),
        let relInt = Int(exactly: rel), relInt <= end - offset
      else {
        return nil
      }
      if relInt == 0 {
        dataSets.append(nil)
      } else {
        let subOff = offset + relInt
        dataSets.append(parseDataSubtable(r, offset: subOff, end: end))
      }
    }
    return SFNTItemVariationStore(regions: regions, dataSets: dataSets)
  }

  private static func parseRegionList(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> [SFNTVariationRegion]? {
    guard offset >= 0 && offset + 4 <= end else { return nil }
    guard let axisCountRaw = try? r.readUInt16(at: offset),
      let regionCountRaw = try? r.readUInt16(at: offset + 2)
    else {
      return nil
    }
    let axisCount = Int(axisCountRaw)
    let regionCount = Int(regionCountRaw)
    guard axisCount <= 64 && regionCount <= maxRegions else { return nil }
    let (bytesNeeded, ov) = (regionCount * axisCount).multipliedReportingOverflow(by: 6)
    guard !ov && bytesNeeded <= end - (offset + 4) else { return nil }

    var regions: [SFNTVariationRegion] = []
    regions.reserveCapacity(regionCount)
    var pos = offset + 4
    for _ in 0..<regionCount {
      var axes: [SFNTRegionAxis] = []
      axes.reserveCapacity(axisCount)
      for _ in 0..<axisCount {
        guard let s = try? r.readF2Dot14(at: pos),
          let p = try? r.readF2Dot14(at: pos + 2),
          let e = try? r.readF2Dot14(at: pos + 4)
        else {
          return nil
        }
        axes.append(SFNTRegionAxis(start: s, peak: p, end: e))
        pos += 6
      }
      regions.append(SFNTVariationRegion(axes: axes))
    }
    return regions
  }

  private static func parseDataSubtable(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> SFNTItemVariationData? {
    guard offset >= 0 && offset + 6 <= end else { return nil }
    guard let itemCountRaw = try? r.readUInt16(at: offset),
      let wordDeltaRaw = try? r.readUInt16(at: offset + 2),
      let regionIdxCountRaw = try? r.readUInt16(at: offset + 4)
    else {
      return nil
    }
    let itemCount = Int(itemCountRaw)
    let regionIdxCount = Int(regionIdxCountRaw)
    let longWords = (wordDeltaRaw & 0x8000) != 0
    let wordCount = Int(wordDeltaRaw & 0x7FFF)
    guard itemCount <= maxItemsPerSubtable && wordCount <= regionIdxCount else { return nil }

    var pos = offset + 6
    guard regionIdxCount * 2 <= end - pos else { return nil }
    var regionIndexes: [Int] = []
    regionIndexes.reserveCapacity(regionIdxCount)
    for _ in 0..<regionIdxCount {
      guard let idx = try? r.readUInt16(at: pos) else { return nil }
      regionIndexes.append(Int(idx))
      pos += 2
    }

    let rowBytes =
      longWords
      ? (wordCount * 4 + (regionIdxCount - wordCount) * 2)
      : (wordCount * 2 + (regionIdxCount - wordCount))
    let (totalBytes, ov) = itemCount.multipliedReportingOverflow(by: rowBytes)
    guard !ov && totalBytes <= end - pos else { return nil }

    var rows: [[Int32]] = []
    rows.reserveCapacity(itemCount)
    for _ in 0..<itemCount {
      var row: [Int32] = []
      row.reserveCapacity(regionIdxCount)
      for col in 0..<regionIdxCount {
        if longWords {
          if col < wordCount {
            guard let v = try? r.readInt32(at: pos) else { return nil }
            row.append(v)
            pos += 4
          } else {
            guard let v = try? r.readInt16(at: pos) else { return nil }
            row.append(Int32(v))
            pos += 2
          }
        } else {
          if col < wordCount {
            guard let v = try? r.readInt16(at: pos) else { return nil }
            row.append(Int32(v))
            pos += 2
          } else {
            guard let v = try? r.readInt8(at: pos) else { return nil }
            row.append(Int32(v))
            pos += 1
          }
        }
      }
      rows.append(row)
    }
    return SFNTItemVariationData(regionIndexes: regionIndexes, rows: rows)
  }
}

/// OpenType `DeltaSetIndexMap` (formats 0 and 1) mapping glyph IDs to `(outer, inner)` indices.
struct SFNTDeltaSetIndexMap: Sendable, Equatable {
  let outerIndexes: [UInt16]
  let innerIndexes: [UInt16]

  func lookup(glyphID: UInt32) -> (outer: Int, inner: Int)? {
    guard !outerIndexes.isEmpty else { return nil }
    let idx = min(Int(clamping: glyphID), outerIndexes.count - 1)
    return (Int(outerIndexes[idx]), Int(innerIndexes[idx]))
  }

  static func parse(_ r: SFNTReader, offset: Int, end: Int) -> SFNTDeltaSetIndexMap? {
    guard offset >= 0 && offset + 4 <= end else { return nil }
    guard let format = try? r.readUInt8(at: offset),
      let entryFormat = try? r.readUInt8(at: offset + 1)
    else {
      return nil
    }
    let mapCount: Int
    var pos: Int
    if format == 0 {
      guard let c = try? r.readUInt16(at: offset + 2) else { return nil }
      mapCount = Int(c)
      pos = offset + 4
    } else if format == 1 {
      guard offset + 6 <= end, let c = try? r.readUInt32(at: offset + 2), c <= 131_072 else {
        return nil
      }
      mapCount = Int(c)
      pos = offset + 6
    } else {
      return nil
    }
    let innerBits = Int(entryFormat & 0x0F) + 1
    let entrySize = Int((entryFormat >> 4) & 0x03) + 1
    let (needed, ov) = mapCount.multipliedReportingOverflow(by: entrySize)
    guard !ov && needed <= end - pos else { return nil }

    let innerMask: UInt32 = (innerBits >= 32) ? 0xFFFF_FFFF : ((UInt32(1) << innerBits) - 1)
    var outers: [UInt16] = []
    var inners: [UInt16] = []
    outers.reserveCapacity(mapCount)
    inners.reserveCapacity(mapCount)
    for _ in 0..<mapCount {
      var raw: UInt32 = 0
      for b in 0..<entrySize {
        guard let byte = try? r.readUInt8(at: pos + b) else { return nil }
        raw = (raw << 8) | UInt32(byte)
      }
      pos += entrySize
      let outer = innerBits >= 32 ? 0 : (raw >> innerBits)
      let inner = raw & innerMask
      outers.append(UInt16(truncatingIfNeeded: outer))
      inners.append(UInt16(truncatingIfNeeded: inner))
    }
    return SFNTDeltaSetIndexMap(outerIndexes: outers, innerIndexes: inners)
  }
}

/// Parsed OpenType `HVAR` table providing horizontal advance-width variation deltas.
struct SFNTHVarTable: Sendable, Equatable {
  let store: SFNTItemVariationStore
  let advanceWidthMap: SFNTDeltaSetIndexMap?

  func advanceDelta(for glyphID: UInt32, normalizedCoords: [Float]) -> Float {
    guard !normalizedCoords.isEmpty else { return 0.0 }
    if let map = advanceWidthMap {
      guard let (outer, inner) = map.lookup(glyphID: glyphID) else { return 0.0 }
      return store.delta(outerIndex: outer, innerIndex: inner, normalizedCoords: normalizedCoords)
    }
    guard let inner = Int(exactly: glyphID) else { return 0.0 }
    return store.delta(
      outerIndex: 0, innerIndex: inner, normalizedCoords: normalizedCoords
    )
  }

  static func parse(_ r: SFNTReader, table: SFNTTableRecord) -> SFNTHVarTable? {
    guard table.length >= 20 else { return nil }
    guard let major = try? r.readUInt16(at: table.offset), major == 1,
      let storeRel = try? r.readUInt32(at: table.offset + 4),
      let advMapRel = try? r.readUInt32(at: table.offset + 8),
      let storeRelInt = Int(exactly: storeRel),
      let advMapRelInt = Int(exactly: advMapRel),
      storeRelInt <= table.length, advMapRelInt <= table.length
    else {
      return nil
    }
    let storeOff = table.offset + storeRelInt
    guard let store = SFNTItemVariationStore.parse(r, offset: storeOff, end: table.end) else {
      return nil
    }
    let advMap: SFNTDeltaSetIndexMap? =
      advMapRelInt == 0
      ? nil
      : SFNTDeltaSetIndexMap.parse(r, offset: table.offset + advMapRelInt, end: table.end)
    return SFNTHVarTable(store: store, advanceWidthMap: advMap)
  }
}

/// Parsed variable-font tables (`fvar`, `avar`, `HVAR`, `gvar`) shared across face instances.
struct SFNTVariationTables: Sendable {
  let axes: [FontVariationAxis]
  let namedInstances: [SFNTNamedInstance]
  let avarMaps: [[(from: Float, to: Float)]]
  let hvar: SFNTHVarTable?
  let gvar: SFNTGVarTable?

  func normalize(coords: [FontVariationCoord]) -> (normalized: [Float], resolvedWeight: FontWeight?)
  {
    var requestedByTag: [FontVariationAxisTag: Float] = [:]
    for c in coords where c.value.isFinite {
      requestedByTag[c.tag] = c.value
    }
    var normalized: [Float] = []
    normalized.reserveCapacity(axes.count)
    var resolvedWeight: FontWeight?

    for (idx, axis) in axes.enumerated() {
      let rawUser = requestedByTag[axis.tag] ?? axis.defaultValue
      let clamped = min(max(rawUser, axis.minValue), axis.maxValue)
      if axis.tag == .weight, requestedByTag[.weight] != nil {
        let w = UInt16(min(max(clamped.rounded(), 100.0), 900.0))
        resolvedWeight = FontWeight(rawValue: w)
      }
      var norm: Float = 0.0
      if clamped < axis.defaultValue && axis.defaultValue > axis.minValue {
        norm = (clamped - axis.defaultValue) / (axis.defaultValue - axis.minValue)
      } else if clamped > axis.defaultValue && axis.maxValue > axis.defaultValue {
        norm = (clamped - axis.defaultValue) / (axis.maxValue - axis.defaultValue)
      }
      if idx < avarMaps.count && avarMaps[idx].count >= 2 {
        norm = Self.applyAvarSegmentMap(norm, map: avarMaps[idx])
      }
      normalized.append(min(max(norm, -1.0), 1.0))
    }
    return (normalized, resolvedWeight)
  }

  static func applyAvarSegmentMap(_ value: Float, map: [(from: Float, to: Float)]) -> Float {
    guard let first = map.first, let last = map.last else { return value }
    if value <= first.from { return first.to }
    if value >= last.from { return last.to }
    for i in 0..<(map.count - 1) {
      let a = map[i]
      let b = map[i + 1]
      if value >= a.from && value <= b.from {
        if b.from == a.from { return b.to }
        let t = (value - a.from) / (b.from - a.from)
        return a.to + t * (b.to - a.to)
      }
    }
    return value
  }

  static func instanceFaceID(
    baseFaceID: UInt64,
    normalizedCoords: [Float]
  ) -> (faceID: UInt64, isDefault: Bool) {
    var allZero = true
    var hash = baseFaceID ^ 0x5641_5249_4154_494F
    for c in normalizedCoords {
      let q = Int16(min(max((c * 16_384.0).rounded(), -16_384.0), 16_384.0))
      if q != 0 { allZero = false }
      hash ^= UInt64(UInt16(bitPattern: q)) &* 0x9E37_79B9_7F4A_7C15
      hash &*= 0x0000_0100_0000_01B3
    }
    if allZero {
      return (baseFaceID, true)
    }
    if hash == 0 || hash == baseFaceID {
      hash = baseFaceID ^ 0xA5A5_5A5A_1234_5678
    }
    return (hash == 0 ? 1 : hash, false)
  }

  static func parseFvarAxesOnly(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) -> [FontVariationAxis] {
    parseFvar(r, table: table)?.axes ?? []
  }

  static func parseFvar(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) -> (axes: [FontVariationAxis], instances: [SFNTNamedInstance])? {
    guard table.length >= 16 else { return nil }
    guard let major = try? r.readUInt16(at: table.offset), major == 1,
      let axesOffsetRaw = try? r.readUInt16(at: table.offset + 4),
      let axisCountRaw = try? r.readUInt16(at: table.offset + 8),
      let axisSizeRaw = try? r.readUInt16(at: table.offset + 10),
      let instCountRaw = try? r.readUInt16(at: table.offset + 12),
      let instSizeRaw = try? r.readUInt16(at: table.offset + 14)
    else {
      return nil
    }
    let axisCount = Int(axisCountRaw)
    let axisSize = Int(axisSizeRaw)
    let instCount = Int(instCountRaw)
    let instSize = Int(instSizeRaw)
    let axesStart = table.offset + Int(axesOffsetRaw)
    guard axisCount > 0 && axisCount <= 64 && axisSize >= 20,
      axesStart + axisCount * axisSize <= table.end
    else {
      return nil
    }
    var axes: [FontVariationAxis] = []
    axes.reserveCapacity(axisCount)
    for i in 0..<axisCount {
      let off = axesStart + i * axisSize
      guard let tag = try? r.readUInt32(at: off),
        let minVal = try? r.readFixed(at: off + 4),
        let defVal = try? r.readFixed(at: off + 8),
        let maxVal = try? r.readFixed(at: off + 12)
      else {
        return nil
      }
      axes.append(
        FontVariationAxis(
          tag: FontVariationAxisTag(rawValue: tag),
          minValue: minVal,
          defaultValue: defVal,
          maxValue: maxVal
        )
      )
    }
    let instances = parseNamedInstances(
      r,
      start: axesStart + axisCount * axisSize,
      end: table.end,
      axisCount: axisCount,
      instanceCount: instCount,
      instanceSize: instSize
    )
    return (axes, instances)
  }

  private static func parseNamedInstances(
    _ r: SFNTReader,
    start: Int,
    end: Int,
    axisCount: Int,
    instanceCount: Int,
    instanceSize: Int
  ) -> [SFNTNamedInstance] {
    let minSize = 4 + axisCount * 4
    guard instanceCount > 0 && instanceCount <= 512 && instanceSize >= minSize,
      start + instanceCount * instanceSize <= end
    else {
      return []
    }
    let hasPSName = instanceSize >= minSize + 2
    var out: [SFNTNamedInstance] = []
    out.reserveCapacity(instanceCount)
    for i in 0..<instanceCount {
      let off = start + i * instanceSize
      guard let subNameID = try? r.readUInt16(at: off) else { break }
      var coords: [Float] = []
      coords.reserveCapacity(axisCount)
      for a in 0..<axisCount {
        guard let v = try? r.readFixed(at: off + 4 + a * 4) else { break }
        coords.append(v)
      }
      guard coords.count == axisCount else { break }
      let psID: UInt16? = hasPSName ? (try? r.readUInt16(at: off + minSize)) : nil
      out.append(
        SFNTNamedInstance(
          subfamilyNameID: subNameID, coordinates: coords, postScriptNameID: psID
        )
      )
    }
    return out
  }

  static func parseAvar(
    _ r: SFNTReader,
    table: SFNTTableRecord,
    axisCount: Int
  ) -> [[(from: Float, to: Float)]] {
    guard table.length >= 8 else { return [] }
    guard let major = try? r.readUInt16(at: table.offset), major == 1,
      let count = try? r.readUInt16(at: table.offset + 6),
      Int(count) == axisCount
    else {
      return []
    }
    var pos = table.offset + 8
    var maps: [[(from: Float, to: Float)]] = []
    maps.reserveCapacity(axisCount)
    for _ in 0..<axisCount {
      guard pos + 2 <= table.end, let pairCount = try? r.readUInt16(at: pos) else { return [] }
      pos += 2
      let n = Int(pairCount)
      guard n <= 256 && pos + n * 4 <= table.end else { return [] }
      var segs: [(from: Float, to: Float)] = []
      segs.reserveCapacity(n)
      for _ in 0..<n {
        guard let f = try? r.readF2Dot14(at: pos), let t = try? r.readF2Dot14(at: pos + 2) else {
          return []
        }
        segs.append((f, t))
        pos += 4
      }
      maps.append(segs)
    }
    return maps
  }
}
