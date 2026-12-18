/// Four-byte OpenType tag constants used by `GDEF`, `GSUB`, and `GPOS`.
package enum OpenTypeTag {
  package static let dflt: UInt32 = 0x4446_4C54  // 'DFLT'
  package static let latn: UInt32 = 0x6C61_746E  // 'latn'
  package static let arab: UInt32 = 0x6172_6162  // 'arab'

  package static let ccmp: UInt32 = 0x6363_6D70  // 'ccmp'
  package static let locl: UInt32 = 0x6C6F_636C  // 'locl'
  package static let isol: UInt32 = 0x6973_6F6C  // 'isol'
  package static let initForm: UInt32 = 0x696E_6974  // 'init'
  package static let medi: UInt32 = 0x6D65_6469  // 'medi'
  package static let fina: UInt32 = 0x6669_6E61  // 'fina'
  package static let rlig: UInt32 = 0x726C_6967  // 'rlig'
  package static let liga: UInt32 = 0x6C69_6761  // 'liga'
  package static let calt: UInt32 = 0x6361_6C74  // 'calt'
  package static let clig: UInt32 = 0x636C_6967  // 'clig'
  package static let dlig: UInt32 = 0x646C_6967  // 'dlig'

  package static let kern: UInt32 = 0x6B65_726E  // 'kern'
  package static let mark: UInt32 = 0x6D61_726B  // 'mark'
  package static let mkmk: UInt32 = 0x6D6B_6D6B  // 'mkmk'
  package static let dist: UInt32 = 0x6469_7374  // 'dist'
  package static let curs: UInt32 = 0x6375_7273  // 'curs'
}

/// Hard safety caps preventing adversarial/corrupt OpenType tables from OOM or hanging.
enum OpenTypeLimits {
  static let maxScripts = 256
  static let maxLangSys = 256
  static let maxFeatures = 2_048
  static let maxLookups = 2_048
  static let maxSubtablesPerLookup = 256
  static let maxCoverageEntries = 65_536
  static let maxClassRanges = 65_536
  static let maxRulesPerSet = 4_096
  static let maxSequenceLength = 64
  static let maxClassPairEntries = 262_144
  static let maxMarkGlyphSets = 256
  static let maxMarkClasses = 256
  static let maxRecursionDepth = 8
  static let maxLookupOperations = 100_000
}

/// Bounds-checked big-endian OpenType binary reader constrained to `[start, end)`.
enum OpenTypeBinary {
  static func add(_ base: Int, _ rel: Int, end: Int) -> Int? {
    guard base >= 0 && rel >= 0 else { return nil }
    let (sum, ov) = base.addingReportingOverflow(rel)
    guard !ov && sum <= end else { return nil }
    return sum
  }

  static func u16(_ r: SFNTReader, at offset: Int, end: Int) -> UInt16? {
    guard offset >= 0 && end - offset >= 2 else { return nil }
    return try? r.readUInt16(at: offset)
  }

  static func i16(_ r: SFNTReader, at offset: Int, end: Int) -> Int16? {
    guard offset >= 0 && end - offset >= 2 else { return nil }
    return try? r.readInt16(at: offset)
  }

  static func u32(_ r: SFNTReader, at offset: Int, end: Int) -> UInt32? {
    guard offset >= 0 && end - offset >= 4 else { return nil }
    return try? r.readUInt32(at: offset)
  }

  /// Validates that `rawCount` entries (capped at `maxCount`) of `stride` bytes fit in
  /// `[offset, end)`.
  static func validatedCount(
    _ rawCount: UInt16,
    max maxCount: Int,
    at offset: Int,
    stride: Int,
    end: Int
  ) -> Int? {
    let count = min(Int(rawCount), maxCount)
    guard offset >= 0 && offset <= end && stride > 0 else { return nil }
    let (bytes, ov) = count.multipliedReportingOverflow(by: stride)
    guard !ov, add(offset, bytes, end: end) != nil else { return nil }
    return count
  }

  /// Clamps `rawCount` to `maxCount` and the `stride`-byte entries fitting in `[offset, end)`.
  static func clampedCount(
    _ rawCount: UInt16,
    max maxCount: Int,
    at offset: Int,
    stride: Int,
    end: Int
  ) -> Int {
    guard offset >= 0 && offset < end && stride > 0 else { return 0 }
    return min(min(Int(rawCount), maxCount), (end - offset) / stride)
  }
}

/// Inclusive glyph ID range mapping to contiguous coverage indices (`Coverage` Format 2).
@frozen
package struct OpenTypeCoverageRange: BitwiseCopyable, Sendable, Equatable {
  package let startGlyph: UInt16
  package let endGlyph: UInt16
  package let startCoverageIndex: UInt16
}

/// OpenType `Coverage` table (Format 1 glyph list and Format 2 glyph ranges).
package enum OpenTypeCoverage: Sendable, Equatable {
  case format1([UInt16])
  case format2([OpenTypeCoverageRange])

  /// Returns the zero-based coverage index of `glyphID`, or `nil` if uncovered.
  package func index(of glyphID: UInt32) -> Int? {
    guard glyphID <= 0xFFFF else { return nil }
    let target = UInt16(glyphID)
    switch self {
    case .format1(let glyphs):
      var lo = 0
      var hi = glyphs.count - 1
      while lo <= hi {
        let mid = lo + ((hi - lo) >> 1)
        let g = glyphs[mid]
        if g == target { return mid }
        if g < target { lo = mid + 1 } else { hi = mid - 1 }
      }
      return nil
    case .format2(let ranges):
      var lo = 0
      var hi = ranges.count - 1
      while lo <= hi {
        let mid = lo + ((hi - lo) >> 1)
        let range = ranges[mid]
        if target < range.startGlyph {
          hi = mid - 1
        } else if target > range.endGlyph {
          lo = mid + 1
        } else {
          return Int(range.startCoverageIndex) + Int(target - range.startGlyph)
        }
      }
      return nil
    }
  }

  static func parse(_ r: SFNTReader, offset: Int, end: Int) -> OpenTypeCoverage? {
    guard let format = OpenTypeBinary.u16(r, at: offset, end: end),
      let countRaw = OpenTypeBinary.u16(r, at: offset + 2, end: end)
    else {
      return nil
    }
    let count = Int(countRaw)
    guard count <= OpenTypeLimits.maxCoverageEntries else { return nil }
    if format == 1 {
      let (byteLen, ov) = count.multipliedReportingOverflow(by: 2)
      guard !ov, OpenTypeBinary.add(offset + 4, byteLen, end: end) != nil else { return nil }
      var glyphs: [UInt16] = []
      glyphs.reserveCapacity(count)
      for i in 0..<count {
        guard let g = OpenTypeBinary.u16(r, at: offset + 4 + i * 2, end: end) else { return nil }
        glyphs.append(g)
      }
      return .format1(glyphs)
    }
    if format == 2 {
      let (byteLen, ov) = count.multipliedReportingOverflow(by: 6)
      guard !ov, OpenTypeBinary.add(offset + 4, byteLen, end: end) != nil else { return nil }
      var ranges: [OpenTypeCoverageRange] = []
      ranges.reserveCapacity(count)
      for i in 0..<count {
        let pos = offset + 4 + i * 6
        guard let start = OpenTypeBinary.u16(r, at: pos, end: end),
          let stop = OpenTypeBinary.u16(r, at: pos + 2, end: end),
          let startIdx = OpenTypeBinary.u16(r, at: pos + 4, end: end),
          start <= stop
        else {
          return nil
        }
        ranges.append(
          OpenTypeCoverageRange(startGlyph: start, endGlyph: stop, startCoverageIndex: startIdx)
        )
      }
      return .format2(ranges)
    }
    return nil
  }
}

/// Inclusive glyph ID range assigning a single class value (`ClassDef` Format 2).
@frozen
package struct OpenTypeClassRange: BitwiseCopyable, Sendable, Equatable {
  package let startGlyph: UInt16
  package let endGlyph: UInt16
  package let classValue: UInt16
}

/// OpenType `ClassDef` table (Format 1 array and Format 2 ranges).
package enum OpenTypeClassDef: Sendable, Equatable {
  case format1(startGlyph: UInt16, classes: [UInt16])
  case format2([OpenTypeClassRange])

  /// Returns the class ID assigned to `glyphID`, or `0` when unspecified.
  package func glyphClass(of glyphID: UInt32) -> UInt16 {
    guard glyphID <= 0xFFFF else { return 0 }
    let target = UInt16(glyphID)
    switch self {
    case .format1(let startGlyph, let classes):
      guard target >= startGlyph else { return 0 }
      let idx = Int(target - startGlyph)
      return idx < classes.count ? classes[idx] : 0
    case .format2(let ranges):
      var lo = 0
      var hi = ranges.count - 1
      while lo <= hi {
        let mid = lo + ((hi - lo) >> 1)
        let range = ranges[mid]
        if target < range.startGlyph {
          hi = mid - 1
        } else if target > range.endGlyph {
          lo = mid + 1
        } else {
          return range.classValue
        }
      }
      return 0
    }
  }

  static func parse(_ r: SFNTReader, offset: Int, end: Int) -> OpenTypeClassDef? {
    guard let format = OpenTypeBinary.u16(r, at: offset, end: end) else { return nil }
    if format == 1 {
      guard let startGlyph = OpenTypeBinary.u16(r, at: offset + 2, end: end),
        let countRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end)
      else {
        return nil
      }
      let count = Int(countRaw)
      guard count <= OpenTypeLimits.maxCoverageEntries else { return nil }
      let (byteLen, ov) = count.multipliedReportingOverflow(by: 2)
      guard !ov, OpenTypeBinary.add(offset + 6, byteLen, end: end) != nil else { return nil }
      var classes: [UInt16] = []
      classes.reserveCapacity(count)
      for i in 0..<count {
        guard let cls = OpenTypeBinary.u16(r, at: offset + 6 + i * 2, end: end) else { return nil }
        classes.append(cls)
      }
      return .format1(startGlyph: startGlyph, classes: classes)
    }
    if format == 2 {
      guard let countRaw = OpenTypeBinary.u16(r, at: offset + 2, end: end) else { return nil }
      let count = Int(countRaw)
      guard count <= OpenTypeLimits.maxClassRanges else { return nil }
      let (byteLen, ov) = count.multipliedReportingOverflow(by: 6)
      guard !ov, OpenTypeBinary.add(offset + 4, byteLen, end: end) != nil else { return nil }
      var ranges: [OpenTypeClassRange] = []
      ranges.reserveCapacity(count)
      for i in 0..<count {
        let pos = offset + 4 + i * 6
        guard let start = OpenTypeBinary.u16(r, at: pos, end: end),
          let stop = OpenTypeBinary.u16(r, at: pos + 2, end: end),
          let cls = OpenTypeBinary.u16(r, at: pos + 4, end: end),
          start <= stop
        else {
          return nil
        }
        ranges.append(OpenTypeClassRange(startGlyph: start, endGlyph: stop, classValue: cls))
      }
      return .format2(ranges)
    }
    return nil
  }
}

/// Parsed OpenType `GDEF` table classifying base (`1`), ligature (`2`), mark (`3`), and component
/// (`4`) glyphs plus mark attachment classes and mark glyph filtering sets.
package struct OpenTypeGDEF: Sendable, Equatable {
  package let glyphClassDef: OpenTypeClassDef?
  package let markAttachClassDef: OpenTypeClassDef?
  package let markGlyphSets: [OpenTypeCoverage]

  /// Returns `GDEF` glyph class (`1`=base, `2`=ligature, `3`=mark, `4`=component, `0`=unassigned).
  package func glyphClass(for glyphID: UInt32) -> UInt16 {
    glyphClassDef?.glyphClass(of: glyphID) ?? 0
  }

  /// Evaluates OpenType lookup flags (`IgnoreBaseGlyphs`, `IgnoreLigatures`, `IgnoreMarks`,
  /// `MarkAttachmentType`, and `UseMarkFilteringSet`) against `glyphID`.
  package func shouldIgnore(
    glyphID: UInt32,
    lookupFlag: UInt16,
    markFilteringSet: UInt16?
  ) -> Bool {
    guard lookupFlag != 0 else { return false }
    let cls = glyphClass(for: glyphID)
    if (lookupFlag & 0x0002) != 0 && cls == 1 { return true }
    if (lookupFlag & 0x0004) != 0 && cls == 2 { return true }
    if (lookupFlag & 0x0008) != 0 && cls == 3 { return true }
    if cls == 3 {
      let markAttachType = (lookupFlag >> 8) & 0xFF
      if markAttachType != 0 {
        let actual = markAttachClassDef?.glyphClass(of: glyphID) ?? 0
        if actual != markAttachType { return true }
      }
      if (lookupFlag & 0x0010) != 0,
        let setIdx = markFilteringSet,
        Int(setIdx) < markGlyphSets.count,
        markGlyphSets[Int(setIdx)].index(of: glyphID) == nil
      {
        return true
      }
    }
    return false
  }

  static func parse(_ r: SFNTReader, offset: Int, length: Int) -> OpenTypeGDEF? {
    guard length >= 12, let end = OpenTypeBinary.add(offset, length, end: r.count) else {
      return nil
    }
    guard let major = OpenTypeBinary.u16(r, at: offset, end: end), major == 1,
      let minor = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let glyphClassOff = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let markAttachOff = OpenTypeBinary.u16(r, at: offset + 10, end: end)
    else {
      return nil
    }
    let glyphClassDef: OpenTypeClassDef? =
      glyphClassOff == 0
      ? nil
      : OpenTypeBinary.add(offset, Int(glyphClassOff), end: end).flatMap {
        OpenTypeClassDef.parse(r, offset: $0, end: end)
      }
    let markAttachDef: OpenTypeClassDef? =
      markAttachOff == 0
      ? nil
      : OpenTypeBinary.add(offset, Int(markAttachOff), end: end).flatMap {
        OpenTypeClassDef.parse(r, offset: $0, end: end)
      }
    var markSets: [OpenTypeCoverage] = []
    if minor >= 2, let mgsOff = OpenTypeBinary.u16(r, at: offset + 12, end: end), mgsOff != 0,
      let base = OpenTypeBinary.add(offset, Int(mgsOff), end: end)
    {
      markSets = parseMarkGlyphSets(r, offset: base, end: end)
    }
    return OpenTypeGDEF(
      glyphClassDef: glyphClassDef,
      markAttachClassDef: markAttachDef,
      markGlyphSets: markSets
    )
  }

  private static func parseMarkGlyphSets(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> [OpenTypeCoverage] {
    guard let format = OpenTypeBinary.u16(r, at: offset, end: end), format == 1,
      let countRaw = OpenTypeBinary.u16(r, at: offset + 2, end: end)
    else {
      return []
    }
    let count = OpenTypeBinary.clampedCount(
      countRaw, max: OpenTypeLimits.maxMarkGlyphSets, at: offset + 4, stride: 4, end: end
    )
    var sets: [OpenTypeCoverage] = []
    sets.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u32(r, at: offset + 4 + i * 4, end: end),
        rel <= 0x7FFF_FFFF,
        let covOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
      else {
        return sets
      }
      sets.append(cov)
    }
    return sets
  }
}

/// Immutable parsed OpenType layout tables (`GDEF`, `GSUB`, `GPOS`) cached lazily on `SFNTFontFace`
/// instances.
package final class OpenTypeLayoutTables: Sendable {
  package let gdef: OpenTypeGDEF?
  package let gsub: OpenTypeGSUB?
  package let gpos: OpenTypeGPOS?

  package var hasAny: Bool { gsub != nil || gpos != nil }

  package init(gdef: OpenTypeGDEF?, gsub: OpenTypeGSUB?, gpos: OpenTypeGPOS?) {
    self.gdef = gdef
    self.gsub = gsub
    self.gpos = gpos
  }

  /// Parses standalone `GDEF`, `GSUB`, and `GPOS` binary table payloads defensively.
  package static func parse(
    gdef: Span<UInt8>? = nil,
    gsub: Span<UInt8>? = nil,
    gpos: Span<UInt8>? = nil
  ) -> OpenTypeLayoutTables? {
    let parsedGDEF: OpenTypeGDEF? =
      if let s = gdef { OpenTypeGDEF.parse(s, offset: 0, length: s.count) } else { nil }
    let parsedGSUB: OpenTypeGSUB? =
      if let s = gsub { OpenTypeGSUB.parse(s, offset: 0, length: s.count) } else { nil }
    let parsedGPOS: OpenTypeGPOS? =
      if let s = gpos { OpenTypeGPOS.parse(s, offset: 0, length: s.count) } else { nil }
    guard parsedGSUB != nil || parsedGPOS != nil else { return nil }
    return OpenTypeLayoutTables(gdef: parsedGDEF, gsub: parsedGSUB, gpos: parsedGPOS)
  }

  internal static func parse(
    from fontBytes: SFNTReader,
    gdefRecord: SFNTTableRecord?,
    gsubRecord: SFNTTableRecord?,
    gposRecord: SFNTTableRecord?
  ) -> OpenTypeLayoutTables? {
    let parsedGDEF = gdefRecord.flatMap {
      OpenTypeGDEF.parse(fontBytes, offset: $0.offset, length: $0.length)
    }
    let parsedGSUB = gsubRecord.flatMap {
      OpenTypeGSUB.parse(fontBytes, offset: $0.offset, length: $0.length)
    }
    let parsedGPOS = gposRecord.flatMap {
      OpenTypeGPOS.parse(fontBytes, offset: $0.offset, length: $0.length)
    }
    guard parsedGSUB != nil || parsedGPOS != nil else { return nil }
    return OpenTypeLayoutTables(gdef: parsedGDEF, gsub: parsedGSUB, gpos: parsedGPOS)
  }
}
