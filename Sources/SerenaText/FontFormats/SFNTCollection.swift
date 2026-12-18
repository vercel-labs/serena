/// Lightweight font face metadata extracted from SFNT/TTC headers without copying outline tables.
package struct SFNTFontMetadata: Sendable, Equatable, Hashable {
  package var faceIndex: Int
  package var familyName: String
  package var styleName: String
  package var typographicFamilyName: String?
  package var typographicStyleName: String?
  package var postScriptName: String?
  package var weight: FontWeight
  package var fontStyle: FontStyle
  package var isMonospace: Bool
  package var isVariable: Bool
  package var weightAxisRange: ClosedRange<Float>?
  package var widthAxisRange: ClosedRange<Float>?
  package var hasColorTables: Bool
  package var hasOutlines: Bool

  package init(
    faceIndex: Int,
    familyName: String,
    styleName: String,
    typographicFamilyName: String? = nil,
    typographicStyleName: String? = nil,
    postScriptName: String? = nil,
    weight: FontWeight,
    fontStyle: FontStyle,
    isMonospace: Bool,
    isVariable: Bool,
    weightAxisRange: ClosedRange<Float>? = nil,
    widthAxisRange: ClosedRange<Float>? = nil,
    hasColorTables: Bool,
    hasOutlines: Bool
  ) {
    self.faceIndex = faceIndex
    self.familyName = familyName
    self.styleName = styleName
    self.typographicFamilyName = typographicFamilyName
    self.typographicStyleName = typographicStyleName
    self.postScriptName = postScriptName
    self.weight = weight
    self.fontStyle = fontStyle
    self.isMonospace = isMonospace
    self.isVariable = isVariable
    self.weightAxisRange = weightAxisRange
    self.widthAxisRange = widthAxisRange
    self.hasColorTables = hasColorTables
    self.hasOutlines = hasOutlines
  }
}

extension SFNTParser {
  static let tagTTCF: UInt32 = 0x7474_6366
  static let maxCollectionFaceCount = 256

  /// Returns `1` for a single SFNT font or `numFonts` for a `.ttc`/`.otc` (`ttcf`) collection.
  package static func faceCount(in bytes: Span<UInt8>) throws(SFNTError) -> Int {
    try collectionDirectoryOffsets(in: bytes).count
  }

  /// Convenience overload returning face count for an in-memory `[UInt8]` font or collection.
  package static func faceCount(in bytes: [UInt8]) throws(SFNTError) -> Int {
    try faceCount(in: bytes.span)
  }

  /// Parses face `index` from a single SFNT or `.ttc`/`.otc` collection buffer.
  package static func parseFace(
    _ bytes: [UInt8],
    index: Int
  ) throws(SFNTError) -> SFNTFontFace {
    try parseFace(
      bytes.span,
      index: index,
      rawFontBacking: bytes.isEmpty ? .none : .owned(bytes)
    )
  }

  /// Parses face `index` directly from a `Span<UInt8>` without copying the full font buffer.
  package static func parseFace(
    _ bytes: Span<UInt8>,
    index: Int
  ) throws(SFNTError) -> SFNTFontFace {
    try parseFace(bytes, index: index, rawFontBacking: .none)
  }

  /// Parses face `index` directly from a `RawSpan` without copying the full font buffer.
  @safe
  package static func parseFace(
    _ rawBytes: RawSpan,
    index: Int
  ) throws(SFNTError) -> SFNTFontFace {
    try rawBytes.withUnsafeBytes { rawBuffer throws(SFNTError) in
      let span = unsafe Span<UInt8>(_unsafeBytes: rawBuffer)
      return try parseFace(span, index: index, rawFontBacking: .none)
    }
  }

  /// Parses every face inside a single SFNT or `.ttc`/`.otc` collection buffer.
  package static func parseCollection(_ bytes: [UInt8]) throws(SFNTError) -> [SFNTFontFace] {
    let offsets = try collectionDirectoryOffsets(in: bytes.span)
    let backing: RawFontBacking = bytes.isEmpty ? .none : .owned(bytes)
    var faces: [SFNTFontFace] = []
    faces.reserveCapacity(offsets.count)
    for (idx, dirOffset) in offsets.enumerated() {
      faces.append(
        try parseSingleFace(
          bytes.span,
          directoryOffset: dirOffset,
          faceIndex: idx,
          rawFontBacking: backing
        )
      )
    }
    return faces
  }

  /// Fast metadata-only inspection for face `faceIndex` reading only header/directory tables.
  package static func inspectMetadata(
    _ bytes: Span<UInt8>,
    faceIndex: Int = 0
  ) throws(SFNTError) -> SFNTFontMetadata {
    let offsets = try collectionDirectoryOffsets(in: bytes)
    guard faceIndex >= 0 && faceIndex < offsets.count else {
      throw SFNTError.invalidFaceIndex(faceIndex)
    }
    return try inspectSingleFaceMetadata(
      bytes, directoryOffset: offsets[faceIndex], faceIndex: faceIndex
    )
  }

  /// Convenience `[UInt8]` overload for fast metadata-only face inspection.
  package static func inspectMetadata(
    _ bytes: [UInt8],
    faceIndex: Int = 0
  ) throws(SFNTError) -> SFNTFontMetadata {
    try inspectMetadata(bytes.span, faceIndex: faceIndex)
  }

  /// Fast metadata-only inspection for all faces in a single SFNT or `.ttc`/`.otc` collection.
  package static func inspectCollectionMetadata(
    _ bytes: Span<UInt8>
  ) throws(SFNTError) -> [SFNTFontMetadata] {
    let offsets = try collectionDirectoryOffsets(in: bytes)
    var results: [SFNTFontMetadata] = []
    results.reserveCapacity(offsets.count)
    for (idx, dirOffset) in offsets.enumerated() {
      results.append(
        try inspectSingleFaceMetadata(bytes, directoryOffset: dirOffset, faceIndex: idx)
      )
    }
    return results
  }

  /// Convenience `[UInt8]` overload for collection metadata inspection.
  package static func inspectCollectionMetadata(
    _ bytes: [UInt8]
  ) throws(SFNTError) -> [SFNTFontMetadata] {
    try inspectCollectionMetadata(bytes.span)
  }

  static func parseFace(
    _ bytes: Span<UInt8>,
    index: Int,
    rawFontBacking: RawFontBacking
  ) throws(SFNTError) -> SFNTFontFace {
    let offsets = try collectionDirectoryOffsets(in: bytes)
    guard index >= 0 && index < offsets.count else {
      throw SFNTError.invalidFaceIndex(index)
    }
    return try parseSingleFace(
      bytes,
      directoryOffset: offsets[index],
      faceIndex: index,
      rawFontBacking: rawFontBacking
    )
  }

  static func collectionDirectoryOffsets(in r: SFNTReader) throws(SFNTError) -> [Int] {
    try r.checkRange(offset: 0, length: 12)
    let magic = try r.readUInt32(at: 0)
    if magic != tagTTCF {
      guard isValidSFNTVersion(magic) else { throw SFNTError.invalidSignature(magic) }
      return [0]
    }
    let version = try r.readUInt32(at: 4)
    guard version == 0x0001_0000 || version == 0x0002_0000 else {
      throw SFNTError.invalidCollectionHeader
    }
    let rawCount = try r.readUInt32(at: 8)
    guard rawCount >= 1 && rawCount <= UInt32(maxCollectionFaceCount) else {
      throw SFNTError.invalidCollectionHeader
    }
    let count = Int(rawCount)
    let headerEnd = 12 + count * 4
    try r.checkRange(offset: 0, length: headerEnd)

    var offsets: [Int] = []
    offsets.reserveCapacity(count)
    var seen: Set<Int> = []
    seen.reserveCapacity(count)
    for i in 0..<count {
      let rawOff = try r.readUInt32(at: 12 + i * 4)
      guard rawOff <= 0x7FFF_FFFF else { throw SFNTError.invalidCollectionHeader }
      let off = Int(rawOff)
      guard off >= headerEnd && off <= r.count - 12 else {
        throw SFNTError.invalidCollectionHeader
      }
      guard seen.insert(off).inserted else {
        throw SFNTError.invalidCollectionHeader
      }
      offsets.append(off)
    }
    return offsets
  }

  static func isValidSFNTVersion(_ version: UInt32) -> Bool {
    version == 0x0001_0000 || version == 0x7472_7565 || version == 0x4F54_544F
      || version == 0x7479_7031
  }

  private static func inspectSingleFaceMetadata(
    _ r: SFNTReader,
    directoryOffset: Int,
    faceIndex: Int
  ) throws(SFNTError) -> SFNTFontMetadata {
    let tables = try parseDirectory(r, directoryOffset: directoryOffset)
    let head = try parseHead(r, table: requireTable(tables, tag: tagHead, name: "head"))
    let names =
      tables[tagName].flatMap { try? parseName(r, table: $0) } ?? .fallback
    let os2Info = tables[tagOS2].flatMap { try? parseOS2(r, table: $0) }
    let postInfo = tables[tagPost].flatMap { try? parsePost(r, table: $0) }
    let axes = tables[tagFvar].map { SFNTVariationTables.parseFvarAxesOnly(r, table: $0) } ?? []

    let weightAxis = axes.first { $0.tag == .weight }
    let widthAxis = axes.first { $0.tag == .width }
    let weightRange: ClosedRange<Float>? =
      weightAxis.map { min($0.minValue, $0.maxValue)...max($0.minValue, $0.maxValue) }
    let widthRange: ClosedRange<Float>? =
      widthAxis.map { min($0.minValue, $0.maxValue)...max($0.minValue, $0.maxValue) }

    let hasColor =
      tables[tagSbix] != nil
      || tables[tagCBDT] != nil
      || (tables[tagCOLR] != nil && tables[tagCPAL] != nil)
    let hasOutlines =
      tables[tagGlyf] != nil || tables[tagCFF] != nil || tables[tagCFF2] != nil

    let resolvedStyle = names.resolvedStyleName
    return SFNTFontMetadata(
      faceIndex: faceIndex,
      familyName: names.resolvedFamilyName,
      styleName: resolvedStyle,
      typographicFamilyName: names.typographicFamilyName,
      typographicStyleName: names.typographicStyleName,
      postScriptName: names.postScriptName,
      weight: os2Info?.weight ?? inferWeight(from: resolvedStyle),
      fontStyle: inferStyle(
        from: resolvedStyle,
        os2Selection: os2Info?.fsSelection ?? 0,
        macStyle: head.macStyle
      ),
      isMonospace: postInfo?.isFixedPitch ?? false,
      isVariable: !axes.isEmpty,
      weightAxisRange: weightRange,
      widthAxisRange: widthRange,
      hasColorTables: hasColor,
      hasOutlines: hasOutlines
    )
  }
}
