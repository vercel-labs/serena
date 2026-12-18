/// Indexed byte slice table inside a PostScript `CFF ` (v1) or `CFF2` table.
struct SFNTCFFIndex: Sendable {
  private static let maxItemCount = 262_144

  let offsets: [Int]

  static let empty = Self(offsets: [])

  var count: Int {
    offsets.count > 1 ? (offsets.count - 1) : 0
  }

  func range(at index: Int) -> Range<Int>? {
    guard index >= 0 && index < offsets.count - 1 else { return nil }
    return offsets[index]..<offsets[index + 1]
  }

  static func parse(
    _ bytes: Span<UInt8>,
    at pos: Int,
    isCFF2: Bool
  ) throws(SFNTError) -> (index: SFNTCFFIndex, nextPos: Int) {
    let count: Int
    var cursor = pos
    if isCFF2 {
      let rawCount = try bytes.readUInt32(at: cursor)
      guard rawCount <= UInt32(maxItemCount) else { throw SFNTError.invalidCFFData }
      count = Int(rawCount)
      cursor += 4
    } else {
      count = Int(try bytes.readUInt16(at: cursor))
      cursor += 2
    }
    if count == 0 {
      return (.empty, cursor)
    }
    let offSize = Int(try bytes.readUInt8(at: cursor))
    cursor += 1
    guard offSize >= 1 && offSize <= 4 else { throw SFNTError.invalidCFFData }
    let offsetTableBytes = (count + 1) * offSize
    try bytes.checkRange(offset: cursor, length: offsetTableBytes)

    let dataBase = cursor + offsetTableBytes - 1
    var offsets: [Int] = []
    offsets.reserveCapacity(count + 1)
    var prev = 0
    for i in 0...count {
      let rawOffU32 = readOffset(bytes, at: cursor + i * offSize, size: offSize)
      guard let rawOff = Int(exactly: rawOffU32), rawOff >= 1 else {
        throw SFNTError.invalidCFFData
      }
      if i == 0 {
        guard rawOff == 1 else { throw SFNTError.invalidCFFData }
      } else {
        guard rawOff >= prev else { throw SFNTError.invalidCFFData }
      }
      let (absOff, ov) = dataBase.addingReportingOverflow(rawOff)
      guard !ov && absOff <= bytes.count else { throw SFNTError.invalidCFFData }
      offsets.append(absOff)
      prev = rawOff
    }
    let nextPos = offsets[count]
    return (SFNTCFFIndex(offsets: offsets), nextPos)
  }

  private static func readOffset(_ bytes: Span<UInt8>, at pos: Int, size: Int) -> UInt32 {
    var value: UInt32 = 0
    for i in 0..<size {
      value = (value << 8) | UInt32(bytes[pos + i])
    }
    return value
  }
}

/// CID-keyed `FDSelect` mapping glyph IDs to `FDArray` Font DICT indices (formats 0, 3, and 4).
enum SFNTCFFFDSelect: Sendable {
  case format0([UInt8])
  case format3(ranges: [(first: UInt16, fd: UInt8)], sentinel: UInt16)
  case format4(ranges: [(first: UInt32, fd: UInt16)], sentinel: UInt32)

  func fdIndex(for glyphID: UInt32) -> Int? {
    switch self {
    case .format0(let fds):
      guard let idx = Int(exactly: glyphID), idx < fds.count else { return nil }
      return Int(fds[idx])
    case .format3(let ranges, let sentinel):
      guard glyphID < UInt32(sentinel) && !ranges.isEmpty else { return nil }
      var lo = 0
      var hi = ranges.count
      while lo < hi {
        let mid = lo + (hi - lo) / 2
        if UInt32(ranges[mid].first) <= glyphID {
          lo = mid + 1
        } else {
          hi = mid
        }
      }
      let idx = lo - 1
      return idx >= 0 ? Int(ranges[idx].fd) : nil
    case .format4(let ranges, let sentinel):
      guard glyphID < sentinel && !ranges.isEmpty else { return nil }
      var lo = 0
      var hi = ranges.count
      while lo < hi {
        let mid = lo + (hi - lo) / 2
        if ranges[mid].first <= glyphID {
          lo = mid + 1
        } else {
          hi = mid
        }
      }
      let idx = lo - 1
      return idx >= 0 ? Int(ranges[idx].fd) : nil
    }
  }

  static func parse(
    _ bytes: Span<UInt8>,
    at offset: Int,
    glyphCount: Int
  ) throws(SFNTError) -> SFNTCFFFDSelect {
    let format = try bytes.readUInt8(at: offset)
    switch format {
    case 0:
      try bytes.checkRange(offset: offset + 1, length: glyphCount)
      let fds = try bytes.copyBytes(at: offset + 1, length: glyphCount)
      return .format0(fds)
    case 3:
      let nRanges = Int(try bytes.readUInt16(at: offset + 1))
      try bytes.checkRange(offset: offset + 3, length: nRanges * 3 + 2)
      var ranges: [(first: UInt16, fd: UInt8)] = []
      ranges.reserveCapacity(nRanges)
      var pos = offset + 3
      for _ in 0..<nRanges {
        let first = try bytes.readUInt16(at: pos)
        let fd = try bytes.readUInt8(at: pos + 2)
        ranges.append((first, fd))
        pos += 3
      }
      let sentinel = try bytes.readUInt16(at: pos)
      return .format3(ranges: ranges, sentinel: sentinel)
    case 4:
      let nRangesRaw = try bytes.readUInt32(at: offset + 1)
      guard nRangesRaw <= 131_072 else { throw SFNTError.invalidCFFData }
      let nRanges = Int(nRangesRaw)
      try bytes.checkRange(offset: offset + 5, length: nRanges * 6 + 4)
      var ranges: [(first: UInt32, fd: UInt16)] = []
      ranges.reserveCapacity(nRanges)
      var pos = offset + 5
      for _ in 0..<nRanges {
        let first = try bytes.readUInt32(at: pos)
        let fd = try bytes.readUInt16(at: pos + 4)
        ranges.append((first, fd))
        pos += 6
      }
      let sentinel = try bytes.readUInt32(at: pos)
      return .format4(ranges: ranges, sentinel: sentinel)
    default:
      throw SFNTError.invalidCFFData
    }
  }
}

/// Parsed Private DICT attributes needed to interpret Type 2 / CFF2 CharStrings.
struct SFNTCFFPrivateDict: Sendable {
  let localSubrs: SFNTCFFIndex
  let defaultVsIndex: Int

  static let empty = Self(localSubrs: .empty, defaultVsIndex: 0)
}

/// Decoded PostScript `CFF ` (v1) or `CFF2` outline table.
struct SFNTCFFTable: Sendable {
  let isCFF2: Bool
  let tableBytes: [UInt8]
  let charStrings: SFNTCFFIndex
  let globalSubrs: SFNTCFFIndex
  let defaultPrivate: SFNTCFFPrivateDict
  let fdPrivates: [SFNTCFFPrivateDict]
  let fdSelect: SFNTCFFFDSelect?
  let varStore: SFNTItemVariationStore?

  func decodeGlyph(glyphID: UInt32, normalizedCoords: [Float]) -> [[QuadraticSegment]]? {
    guard let idx = Int(exactly: glyphID), let csRange = charStrings.range(at: idx) else {
      return nil
    }
    let priv = privateDict(for: glyphID)
    return SFNTCFFCharString.decode(
      tableBytes: tableBytes.span,
      charStringRange: csRange,
      isCFF2: isCFF2,
      globalSubrs: globalSubrs,
      localSubrs: priv.localSubrs,
      defaultVsIndex: priv.defaultVsIndex,
      varStore: varStore,
      normalizedCoords: normalizedCoords
    )
  }

  private func privateDict(for glyphID: UInt32) -> SFNTCFFPrivateDict {
    guard !fdPrivates.isEmpty else { return defaultPrivate }
    if let fdSelect, let fdIdx = fdSelect.fdIndex(for: glyphID),
      fdIdx >= 0 && fdIdx < fdPrivates.count
    {
      return fdPrivates[fdIdx]
    }
    if fdPrivates.count == 1 {
      return fdPrivates[0]
    }
    return defaultPrivate
  }

  static func parse(
    _ r: SFNTReader,
    table: SFNTTableRecord,
    isCFF2: Bool
  ) throws(SFNTError) -> SFNTCFFTable {
    let bytes = try r.copyBytes(at: table.offset, length: table.length)
    return try parseTableBytes(bytes, isCFF2: isCFF2)
  }

  private static func parseTableBytes(
    _ bytes: [UInt8],
    isCFF2: Bool
  ) throws(SFNTError) -> SFNTCFFTable {
    let span = bytes.span
    let topDictRange: Range<Int>
    let globalSubrs: SFNTCFFIndex

    if isCFF2 {
      try span.checkRange(offset: 0, length: 5)
      let major = try span.readUInt8(at: 0)
      let headerSize = Int(try span.readUInt8(at: 2))
      let topDictLen = Int(try span.readUInt16(at: 3))
      guard major == 2 && headerSize >= 5 else { throw SFNTError.invalidCFFData }
      try span.checkRange(offset: headerSize, length: topDictLen)
      topDictRange = headerSize..<(headerSize + topDictLen)
      (globalSubrs, _) = try SFNTCFFIndex.parse(span, at: topDictRange.upperBound, isCFF2: true)
    } else {
      try span.checkRange(offset: 0, length: 4)
      let major = try span.readUInt8(at: 0)
      let headerSize = Int(try span.readUInt8(at: 2))
      guard major == 1 && headerSize >= 4 && headerSize <= span.count else {
        throw SFNTError.invalidCFFData
      }
      let (_, afterName) = try SFNTCFFIndex.parse(span, at: headerSize, isCFF2: false)
      let (topIndex, afterTop) = try SFNTCFFIndex.parse(span, at: afterName, isCFF2: false)
      guard let firstTop = topIndex.range(at: 0) else { throw SFNTError.invalidCFFData }
      topDictRange = firstTop
      let (_, afterString) = try SFNTCFFIndex.parse(span, at: afterTop, isCFF2: false)
      (globalSubrs, _) = try SFNTCFFIndex.parse(span, at: afterString, isCFF2: false)
    }

    let top = try parseTopDict(span, range: topDictRange)
    guard let csOff = top.charStringsOffset, csOff >= 0 && csOff < span.count else {
      throw SFNTError.invalidCFFData
    }
    let (charStrings, _) = try SFNTCFFIndex.parse(span, at: csOff, isCFF2: isCFF2)

    var varStore: SFNTItemVariationStore?
    if isCFF2, let vsOff = top.vstoreOffset, vsOff >= 0 {
      let vsStart = try safeAdd(vsOff, 2)
      if vsStart <= span.count {
        let vsLen = Int(try span.readUInt16(at: vsOff))
        let vsEnd = min(try safeAdd(vsStart, vsLen), span.count)
        varStore = SFNTItemVariationStore.parse(span, offset: vsStart, end: vsEnd)
      }
    }

    let defaultPrivate: SFNTCFFPrivateDict
    if let pOff = top.privateOffset, let pSize = top.privateSize, pOff >= 0 && pSize > 0 {
      let pEnd = try safeAdd(pOff, pSize)
      if pEnd <= span.count {
        defaultPrivate = try parsePrivateDict(span, offset: pOff, length: pSize, isCFF2: isCFF2)
      } else {
        defaultPrivate = .empty
      }
    } else {
      defaultPrivate = .empty
    }

    let (fdPrivates, fdSelect) = try parseFDArrayAndSelect(
      span, top: top, glyphCount: charStrings.count, isCFF2: isCFF2
    )

    return SFNTCFFTable(
      isCFF2: isCFF2,
      tableBytes: bytes,
      charStrings: charStrings,
      globalSubrs: globalSubrs,
      defaultPrivate: defaultPrivate,
      fdPrivates: fdPrivates,
      fdSelect: fdSelect,
      varStore: varStore
    )
  }

  private static func parseFDArrayAndSelect(
    _ span: Span<UInt8>,
    top: TopDictFields,
    glyphCount: Int,
    isCFF2: Bool
  ) throws(SFNTError) -> ([SFNTCFFPrivateDict], SFNTCFFFDSelect?) {
    var fdPrivates: [SFNTCFFPrivateDict] = []
    if let fdArrOff = top.fdArrayOffset, fdArrOff >= 0 && fdArrOff < span.count {
      let (fdIndex, _) = try SFNTCFFIndex.parse(span, at: fdArrOff, isCFF2: isCFF2)
      fdPrivates.reserveCapacity(fdIndex.count)
      for i in 0..<fdIndex.count {
        guard let fdRange = fdIndex.range(at: i) else {
          fdPrivates.append(.empty)
          continue
        }
        let fdDict = try parseTopDict(span, range: fdRange)
        if let pOff = fdDict.privateOffset, let pSize = fdDict.privateSize,
          pOff >= 0 && pSize > 0, (try safeAdd(pOff, pSize)) <= span.count
        {
          fdPrivates.append(
            try parsePrivateDict(span, offset: pOff, length: pSize, isCFF2: isCFF2)
          )
        } else {
          fdPrivates.append(.empty)
        }
      }
    }
    var fdSelect: SFNTCFFFDSelect?
    if let fdSelOff = top.fdSelectOffset, fdSelOff >= 0 && fdSelOff < span.count {
      fdSelect = try SFNTCFFFDSelect.parse(span, at: fdSelOff, glyphCount: glyphCount)
    }
    return (fdPrivates, fdSelect)
  }

  private struct TopDictFields {
    var charStringsOffset: Int?
    var privateSize: Int?
    var privateOffset: Int?
    var fdArrayOffset: Int?
    var fdSelectOffset: Int?
    var vstoreOffset: Int?
  }

  private static func safeDictInt(_ v: Double) throws(SFNTError) -> Int {
    guard v.isFinite && v >= Double(Int32.min) && v <= Double(Int32.max) else {
      throw SFNTError.invalidCFFData
    }
    return Int(v.rounded(.towardZero))
  }

  private static func safeAdd(_ a: Int, _ b: Int) throws(SFNTError) -> Int {
    let (sum, ov) = a.addingReportingOverflow(b)
    guard !ov else { throw SFNTError.invalidCFFData }
    return sum
  }

  private static func parseTopDict(
    _ bytes: Span<UInt8>,
    range: Range<Int>
  ) throws(SFNTError) -> TopDictFields {
    var fields = TopDictFields()
    try scanDict(bytes, range: range) { op, escaped, operands throws(SFNTError) in
      if !escaped {
        switch op {
        case 17:
          if let v = operands.first { fields.charStringsOffset = try safeDictInt(v) }
        case 18:
          if operands.count >= 2 {
            fields.privateSize = try safeDictInt(operands[0])
            fields.privateOffset = try safeDictInt(operands[1])
          }
        case 24:
          if let v = operands.first { fields.vstoreOffset = try safeDictInt(v) }
        default:
          break
        }
      } else {
        switch op {
        case 36:
          if let v = operands.first { fields.fdArrayOffset = try safeDictInt(v) }
        case 37:
          if let v = operands.first { fields.fdSelectOffset = try safeDictInt(v) }
        default:
          break
        }
      }
    }
    return fields
  }

  private static func parsePrivateDict(
    _ bytes: Span<UInt8>,
    offset: Int,
    length: Int,
    isCFF2: Bool
  ) throws(SFNTError) -> SFNTCFFPrivateDict {
    var subrsRelOffset: Int?
    var defaultVsIndex = 0
    let end = try safeAdd(offset, length)
    try scanDict(bytes, range: offset..<end) { op, escaped, operands throws(SFNTError) in
      guard !escaped else { return }
      if op == 19, let v = operands.first {
        subrsRelOffset = try safeDictInt(v)
      } else if op == 22, let v = operands.first {
        defaultVsIndex = max(try safeDictInt(v), 0)
      }
    }
    var localSubrs = SFNTCFFIndex.empty
    if let rel = subrsRelOffset, rel > 0 {
      let abs = try safeAdd(offset, rel)
      if abs >= 0 && abs < bytes.count {
        (localSubrs, _) = try SFNTCFFIndex.parse(bytes, at: abs, isCFF2: isCFF2)
      }
    }
    return SFNTCFFPrivateDict(localSubrs: localSubrs, defaultVsIndex: defaultVsIndex)
  }

  private static func scanDict(
    _ bytes: Span<UInt8>,
    range: Range<Int>,
    onOperator: (UInt8, Bool, [Double]) throws(SFNTError) -> Void
  ) throws(SFNTError) {
    var pos = range.lowerBound
    let end = range.upperBound
    var operands: [Double] = []
    operands.reserveCapacity(16)
    var steps = 0

    while pos < end {
      steps += 1
      guard steps <= 4_096 else { throw SFNTError.invalidCFFData }
      let b0 = bytes[pos]
      pos += 1
      if b0 <= 21 || b0 == 22 || b0 == 23 || b0 == 24 || b0 == 25 {
        let escaped = b0 == 12
        let op: UInt8
        if escaped {
          guard pos < end else { throw SFNTError.invalidCFFData }
          op = bytes[pos]
          pos += 1
        } else {
          op = b0
        }
        try onOperator(op, escaped, operands)
        operands.removeAll(keepingCapacity: true)
      } else if b0 == 28 {
        guard pos + 2 <= end else { throw SFNTError.invalidCFFData }
        let val = Int16(bitPattern: (UInt16(bytes[pos]) << 8) | UInt16(bytes[pos + 1]))
        pos += 2
        operands.append(Double(val))
      } else if b0 == 29 {
        guard pos + 4 <= end else { throw SFNTError.invalidCFFData }
        let raw =
          (UInt32(bytes[pos]) << 24) | (UInt32(bytes[pos + 1]) << 16)
          | (UInt32(bytes[pos + 2]) << 8) | UInt32(bytes[pos + 3])
        pos += 4
        operands.append(Double(Int32(bitPattern: raw)))
      } else if b0 == 30 {
        let val = try decodeBCDReal(bytes, pos: &pos, end: end)
        operands.append(val)
      } else if b0 >= 32 && b0 <= 246 {
        operands.append(Double(Int(b0) - 139))
      } else if b0 >= 247 && b0 <= 250 {
        guard pos < end else { throw SFNTError.invalidCFFData }
        let b1 = bytes[pos]
        pos += 1
        operands.append(Double((Int(b0) - 247) * 256 + Int(b1) + 108))
      } else if b0 >= 251 && b0 <= 254 {
        guard pos < end else { throw SFNTError.invalidCFFData }
        let b1 = bytes[pos]
        pos += 1
        operands.append(Double(-(Int(b0) - 251) * 256 - Int(b1) - 108))
      } else {
        throw SFNTError.invalidCFFData
      }
      if operands.count > 513 {
        throw SFNTError.invalidCFFData
      }
    }
  }

  private static func decodeBCDReal(
    _ bytes: Span<UInt8>,
    pos: inout Int,
    end: Int
  ) throws(SFNTError) -> Double {
    var ascii: [UInt8] = []
    ascii.reserveCapacity(16)
    var done = false
    while !done {
      guard pos < end else { throw SFNTError.invalidCFFData }
      let byte = bytes[pos]
      pos += 1
      let nibbles = [byte >> 4, byte & 0x0F]
      for nib in nibbles {
        switch nib {
        case 0...9:
          ascii.append(UInt8(0x30) + nib)
        case 0xA:
          ascii.append(UInt8(ascii: "."))
        case 0xB:
          ascii.append(UInt8(ascii: "E"))
        case 0xC:
          ascii.append(UInt8(ascii: "E"))
          ascii.append(UInt8(ascii: "-"))
        case 0xE:
          ascii.append(UInt8(ascii: "-"))
        case 0xF:
          done = true
        default:
          throw SFNTError.invalidCFFData
        }
        if done { break }
        guard ascii.count <= 64 else { throw SFNTError.invalidCFFData }
      }
    }
    let str = String(decoding: ascii, as: UTF8.self)
    guard let parsed = Double(str), parsed.isFinite else { return 0.0 }
    return parsed
  }
}
