/// Encoded Unicode character-to-glyph map extracted from an SFNT `cmap` table.
enum SFNTCmap: Sendable, Equatable {
  struct Format4Segment: Sendable, Equatable {
    let startCode: UInt16
    let endCode: UInt16
    let idDelta: Int16
    let idRangeOffset: UInt16
    let rangeOffsetWordIndex: Int
  }

  struct Format12Group: Sendable, Equatable {
    let startCharCode: UInt32
    let endCharCode: UInt32
    let startGlyphID: UInt32
  }

  case format4(segments: [Format4Segment], glyphIDArray: [UInt16], segCount: Int)
  case format12(groups: [Format12Group])

  func glyphID(for scalar: Unicode.Scalar) -> UInt32 {
    let cp = scalar.value
    switch self {
    case .format4(let segments, let glyphIDArray, let segCount):
      guard cp <= 0xFFFF else { return 0 }
      return lookupFormat4(
        code: UInt16(cp), segments: segments, glyphIDArray: glyphIDArray, segCount: segCount
      )
    case .format12(let groups):
      return lookupFormat12(code: cp, groups: groups)
    }
  }

  private func lookupFormat4(
    code: UInt16,
    segments: [Format4Segment],
    glyphIDArray: [UInt16],
    segCount: Int
  ) -> UInt32 {
    var lo = 0
    var hi = segments.count
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      if segments[mid].endCode < code {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    guard lo < segments.count else { return 0 }
    let seg = segments[lo]
    guard code >= seg.startCode else { return 0 }
    if seg.idRangeOffset == 0 {
      let mapped = Int(code) &+ Int(seg.idDelta)
      return UInt32(UInt16(truncatingIfNeeded: mapped))
    }
    let wordOffset =
      Int(seg.idRangeOffset / 2) + Int(code - seg.startCode) - (segCount - seg.rangeOffsetWordIndex)
    guard wordOffset >= 0 && wordOffset < glyphIDArray.count else { return 0 }
    let rawGID = glyphIDArray[wordOffset]
    if rawGID == 0 { return 0 }
    return UInt32(UInt16(truncatingIfNeeded: Int(rawGID) &+ Int(seg.idDelta)))
  }

  private func lookupFormat12(code: UInt32, groups: [Format12Group]) -> UInt32 {
    var lo = 0
    var hi = groups.count
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      if groups[mid].endCharCode < code {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    guard lo < groups.count else { return 0 }
    let group = groups[lo]
    guard code >= group.startCharCode else { return 0 }
    return group.startGlyphID &+ (code - group.startCharCode)
  }
}

/// SFNT `cmap` (format 4 & 12), `kern` (format 0), `name`, and metadata helpers.
extension SFNTParser {
  static func parseCmap(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> SFNTCmap {
    guard table.length >= 4 else { throw SFNTError.invalidTableBounds("cmap") }
    let numSubtables = Int(try r.readUInt16(at: table.offset + 2))
    guard table.length >= 4 + numSubtables * 8 else { throw SFNTError.invalidTableBounds("cmap") }

    var bestFormat12Offset: Int?
    var bestFormat4Offset: Int?
    for i in 0..<numSubtables {
      let recOffset = table.offset + 4 + i * 8
      let platformID = try r.readUInt16(at: recOffset)
      let encodingID = try r.readUInt16(at: recOffset + 2)
      let rawSubOffset = try r.readUInt32(at: recOffset + 4)
      guard let subOffset = Int(exactly: rawSubOffset), subOffset <= table.length - 2 else {
        continue
      }
      let absOffset = table.offset + subOffset
      let format = try r.readUInt16(at: absOffset)
      let isUnicode = platformID == 0 || (platformID == 3 && (encodingID == 1 || encodingID == 10))
      if format == 12 && (bestFormat12Offset == nil || isUnicode) {
        bestFormat12Offset = absOffset
      } else if format == 4 && (bestFormat4Offset == nil || isUnicode) {
        bestFormat4Offset = absOffset
      }
    }
    if let off = bestFormat12Offset {
      return try parseCmapFormat12(r, subtableOffset: off, tableEnd: table.end)
    }
    if let off = bestFormat4Offset {
      return try parseCmapFormat4(r, subtableOffset: off, tableEnd: table.end)
    }
    throw SFNTError.unsupportedCmapFormat
  }

  private static func parseCmapFormat4(
    _ r: SFNTReader,
    subtableOffset: Int,
    tableEnd: Int
  ) throws(SFNTError) -> SFNTCmap {
    guard subtableOffset + 14 <= tableEnd else { throw SFNTError.unsupportedCmapFormat }
    let length = Int(try r.readUInt16(at: subtableOffset + 2))
    let subEnd = min(subtableOffset + length, tableEnd)
    let segCountX2 = Int(try r.readUInt16(at: subtableOffset + 6))
    guard segCountX2 >= 2 && (segCountX2 & 1) == 0 else { throw SFNTError.unsupportedCmapFormat }
    let segCount = segCountX2 / 2
    let endCodeStart = subtableOffset + 14
    let startCodeStart = endCodeStart + segCountX2 + 2
    let idDeltaStart = startCodeStart + segCountX2
    let idRangeOffsetStart = idDeltaStart + segCountX2
    let glyphArrayStart = idRangeOffsetStart + segCountX2
    guard glyphArrayStart <= subEnd else { throw SFNTError.unsupportedCmapFormat }

    var segments: [SFNTCmap.Format4Segment] = []
    segments.reserveCapacity(segCount)
    for i in 0..<segCount {
      let step = i * 2
      segments.append(
        SFNTCmap.Format4Segment(
          startCode: try r.readUInt16(at: startCodeStart + step),
          endCode: try r.readUInt16(at: endCodeStart + step),
          idDelta: try r.readInt16(at: idDeltaStart + step),
          idRangeOffset: try r.readUInt16(at: idRangeOffsetStart + step),
          rangeOffsetWordIndex: i
        )
      )
    }
    let arrayWordCount = max((subEnd - glyphArrayStart) / 2, 0)
    var glyphIDs: [UInt16] = []
    glyphIDs.reserveCapacity(arrayWordCount)
    for i in 0..<arrayWordCount {
      glyphIDs.append(try r.readUInt16(at: glyphArrayStart + i * 2))
    }
    return .format4(segments: segments, glyphIDArray: glyphIDs, segCount: segCount)
  }

  private static func parseCmapFormat12(
    _ r: SFNTReader,
    subtableOffset: Int,
    tableEnd: Int
  ) throws(SFNTError) -> SFNTCmap {
    guard subtableOffset + 16 <= tableEnd else { throw SFNTError.unsupportedCmapFormat }
    let rawNumGroups = try r.readUInt32(at: subtableOffset + 12)
    guard let numGroups = Int(exactly: rawNumGroups) else {
      throw SFNTError.unsupportedCmapFormat
    }
    let (needed, ov) = numGroups.multipliedReportingOverflow(by: 12)
    guard !ov && needed <= tableEnd - (subtableOffset + 16) else {
      throw SFNTError.unsupportedCmapFormat
    }
    var groups: [SFNTCmap.Format12Group] = []
    groups.reserveCapacity(numGroups)
    var pos = subtableOffset + 16
    for _ in 0..<numGroups {
      groups.append(
        SFNTCmap.Format12Group(
          startCharCode: try r.readUInt32(at: pos),
          endCharCode: try r.readUInt32(at: pos + 4),
          startGlyphID: try r.readUInt32(at: pos + 8)
        )
      )
      pos += 12
    }
    return .format12(groups: groups)
  }

  static func parseKern(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> [UInt32: Int16] {
    guard table.length >= 4 else { return [:] }
    let version = try r.readUInt16(at: table.offset)
    var pos = table.offset
    let nTables: Int
    let isAppleFormat: Bool
    if version == 0 {
      nTables = Int(try r.readUInt16(at: pos + 2))
      pos += 4
      isAppleFormat = false
    } else if version == 1 && table.length >= 8 {
      nTables = Int(clamping: try r.readUInt32(at: pos + 4))
      pos += 8
      isAppleFormat = true
    } else {
      return [:]
    }

    var pairs: [UInt32: Int16] = [:]
    for _ in 0..<nTables {
      let headerLen = isAppleFormat ? 8 : 6
      guard pos + headerLen <= table.end else { break }
      let subLen: Int
      if isAppleFormat {
        guard let len = Int(exactly: try r.readUInt32(at: pos)) else { break }
        subLen = len
      } else {
        subLen = Int(try r.readUInt16(at: pos + 2))
      }
      guard subLen >= headerLen && subLen <= table.end - pos else { break }
      let coverage = try r.readUInt16(at: pos + 4)
      let format = isAppleFormat ? (coverage & 0x00FF) : (coverage >> 8)
      let horizontal = isAppleFormat ? ((coverage & 0x8000) == 0) : ((coverage & 0x0001) != 0)
      if format == 0 && horizontal && pos + headerLen + 8 <= table.end {
        let nPairs = Int(try r.readUInt16(at: pos + headerLen))
        var pairPos = pos + headerLen + 8
        for _ in 0..<nPairs {
          guard pairPos + 6 <= pos + subLen else { break }
          let left = UInt32(try r.readUInt16(at: pairPos))
          let right = UInt32(try r.readUInt16(at: pairPos + 2))
          let value = try r.readInt16(at: pairPos + 4)
          pairs[(left << 16) | right] = value
          pairPos += 6
        }
      }
      pos += subLen
    }
    return pairs
  }
}

extension SFNTParser {
  struct SFNTNameInfo: Sendable {
    let familyName: String
    let styleName: String
    let typographicFamilyName: String?
    let typographicStyleName: String?
    let postScriptName: String?

    static let fallback = Self(
      familyName: "SFNTFont",
      styleName: "Regular",
      typographicFamilyName: nil,
      typographicStyleName: nil,
      postScriptName: nil
    )

    var resolvedFamilyName: String { typographicFamilyName ?? familyName }
    var resolvedStyleName: String { typographicStyleName ?? styleName }
  }

  static func parseName(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> SFNTNameInfo {
    guard table.length >= 6 else { return .fallback }
    let count = Int(try r.readUInt16(at: table.offset + 2))
    let stringOffset = Int(try r.readUInt16(at: table.offset + 4))
    let storageStart = table.offset + stringOffset
    guard storageStart <= table.end else { return .fallback }

    var bestByID: [UInt16: (value: String, score: Int)] = [:]
    for i in 0..<count {
      let rec = table.offset + 6 + i * 12
      guard rec + 12 <= table.end else { break }
      let platformID = try r.readUInt16(at: rec)
      let languageID = try r.readUInt16(at: rec + 4)
      let nameID = try r.readUInt16(at: rec + 6)
      guard nameID == 1 || nameID == 2 || nameID == 6 || nameID == 16 || nameID == 17 else {
        continue
      }
      let len = Int(try r.readUInt16(at: rec + 8))
      let off = Int(try r.readUInt16(at: rec + 10))
      guard len > 0 && storageStart + off + len <= table.end else { continue }
      let decoded = try decodeNameString(
        r, offset: storageStart + off, length: len, platformID: platformID
      )
      guard !decoded.isEmpty else { continue }
      let score = nameRecordScore(platformID: platformID, languageID: languageID)
      if let existing = bestByID[nameID], existing.score > score {
        continue
      }
      bestByID[nameID] = (decoded, score)
    }
    let rawFamily = bestByID[1]?.value
    let rawStyle = bestByID[2]?.value
    let typoFamily = bestByID[16]?.value
    let typoStyle = bestByID[17]?.value
    let psName = bestByID[6]?.value
    return SFNTNameInfo(
      familyName: rawFamily ?? typoFamily ?? "SFNTFont",
      styleName: rawStyle ?? typoStyle ?? "Regular",
      typographicFamilyName: typoFamily,
      typographicStyleName: typoStyle,
      postScriptName: psName
    )
  }

  private static func nameRecordScore(platformID: UInt16, languageID: UInt16) -> Int {
    if platformID == 3 && languageID == 0x0409 { return 5 }
    if platformID == 0 { return 4 }
    if platformID == 1 && languageID == 0 { return 3 }
    if platformID == 3 { return 2 }
    return 1
  }

  struct SFNTOS2Info: Sendable {
    let weight: FontWeight?
    let xHeight: Float
    let capHeight: Float
    let fsSelection: UInt16
  }

  struct SFNTPostInfo: Sendable {
    let underlinePosition: Float
    let underlineThickness: Float
    let isFixedPitch: Bool
  }

  static func parseOS2(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> SFNTOS2Info {
    guard table.length >= 8 else { throw SFNTError.invalidTableBounds("OS/2") }
    let version = try r.readUInt16(at: table.offset)
    let rawWeight = try r.readUInt16(at: table.offset + 4)
    let weight: FontWeight? =
      (rawWeight >= 100 && rawWeight <= 900) ? FontWeight(rawValue: rawWeight) : nil
    let fsSelection: UInt16 =
      table.length >= 64 ? (try r.readUInt16(at: table.offset + 62)) : 0
    var xHeight: Float = 0
    var capHeight: Float = 0
    if version >= 2 && table.length >= 90 {
      let sx = try r.readInt16(at: table.offset + 86)
      let sc = try r.readInt16(at: table.offset + 88)
      if sx > 0 { xHeight = Float(sx) }
      if sc > 0 { capHeight = Float(sc) }
    }
    return SFNTOS2Info(
      weight: weight, xHeight: xHeight, capHeight: capHeight, fsSelection: fsSelection
    )
  }

  static func parsePost(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> SFNTPostInfo {
    guard table.length >= 16 else { throw SFNTError.invalidTableBounds("post") }
    let ulPos = try r.readInt16(at: table.offset + 8)
    let ulThick = try r.readInt16(at: table.offset + 10)
    let isFixed = try r.readUInt32(at: table.offset + 12)
    return SFNTPostInfo(
      underlinePosition: Float(ulPos),
      underlineThickness: ulThick > 0 ? Float(ulThick) : 50,
      isFixedPitch: isFixed != 0
    )
  }

  private static func decodeNameString(
    _ r: SFNTReader,
    offset: Int,
    length: Int,
    platformID: UInt16
  ) throws(SFNTError) -> String {
    if platformID == 0 || platformID == 3 {
      var units: [UInt16] = []
      units.reserveCapacity(length / 2)
      var pos = offset
      while pos + 2 <= offset + length {
        units.append(try r.readUInt16(at: pos))
        pos += 2
      }
      return String(decoding: units, as: UTF16.self)
    }
    let raw = try r.copyBytes(at: offset, length: length)
    return String(decoding: raw, as: UTF8.self)
  }

  static func isMonospaceAdvances(_ advances: [UInt16]) -> Bool {
    guard advances.count > 2 else { return false }
    let firstNonZero = advances.dropFirst().first { $0 > 0 }
    guard let expected = firstNonZero else { return false }
    return advances.dropFirst().allSatisfy { $0 == 0 || $0 == expected }
  }

  static func inferWeight(from styleName: String) -> FontWeight {
    let lower = styleName.lowercased()
    if lower.contains("black") || lower.contains("heavy") { return .black }
    if lower.contains("extrabold") || lower.contains("ultrabold") { return .extraBold }
    if lower.contains("semibold") || lower.contains("demibold") || lower.contains("demi") {
      return .semiBold
    }
    if lower.contains("bold") { return .bold }
    if lower.contains("medium") { return .medium }
    if lower.contains("extralight") || lower.contains("ultralight") { return .extraLight }
    if lower.contains("light") { return .light }
    if lower.contains("thin") || lower.contains("hairline") { return .thin }
    return .regular
  }

  static func inferStyle(
    from styleName: String,
    os2Selection: UInt16 = 0,
    macStyle: UInt16 = 0
  ) -> FontStyle {
    let lower = styleName.lowercased()
    if lower.contains("oblique") || lower.contains("slant") { return .oblique }
    if lower.contains("italic") { return .italic }
    if (os2Selection & 0x0200) != 0 { return .oblique }
    if (os2Selection & 0x0001) != 0 || (macStyle & 0x0002) != 0 { return .italic }
    return .normal
  }

  static func tagName(_ tag: UInt32) -> String {
    let bytes: [UInt8] = [
      UInt8((tag >> 24) & 0xFF),
      UInt8((tag >> 16) & 0xFF),
      UInt8((tag >> 8) & 0xFF),
      UInt8(tag & 0xFF),
    ]
    return String(decoding: bytes, as: UTF8.self)
  }

  static func hashBytes(_ bytes: Span<UInt8>, faceIndex: Int = 0) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    let stride = max(bytes.count / 256, 1)
    var idx = 0
    while idx < bytes.count {
      hash ^= UInt64(bytes[idx])
      hash &*= 0x0000_0100_0000_01B3
      idx += stride
    }
    hash ^= UInt64(bytes.count)
    if faceIndex > 0 {
      hash ^= UInt64(faceIndex) &* 0x9E37_79B9_7F4A_7C15
      hash &*= 0x0000_0100_0000_01B3
    }
    return hash == 0 ? 1 : hash
  }
}
