import SerenaRender

/// Pure-Swift ICC v2/v4 matrix+TRC profile parser and embedded metadata extractor for PNG
/// (`iCCP`, `sRGB`, `cHRM`, `gAMA`), JPEG (`APP2` `ICC_PROFILE` multi-chunk reassembly),
/// and WebP (`ICCP`).
package enum ICCProfileParser {
  private static let maxICCBytes = 4 * 1_024 * 1_024
  private static let maxTagCount = 4_096
  private static let maxLUTEntries = 65_536

  private struct TagEntry {
    let offset: Int
    let size: Int
  }

  /// Auto-detects container format (PNG, JPEG, or WebP) and extracts an embedded color profile,
  /// returning `nil` if no color space metadata is present.
  package static func extract(from bytes: [UInt8]) throws(ImageError) -> ColorSpaceProfile? {
    switch ImageDecoder.detectFormat(bytes) {
    case .png:
      return try extractFromPNG(bytes)
    case .jpeg:
      return try extractFromJPEG(bytes)
    case .webp:
      return try extractFromWebP(bytes)
    case .gif, .svg, .unknown:
      return nil
    }
  }

  /// Parses raw ICC v2/v4 matrix+TRC profile bytes into a D65-adapted `ColorSpaceProfile`.
  package static func parseICC(_ bytes: [UInt8]) throws(ImageError) -> ColorSpaceProfile {
    guard bytes.count >= 132 && bytes.count <= maxICCBytes else {
      throw .invalidHeader("ICC profile size \(bytes.count) out of valid range")
    }
    guard readUInt32BE(bytes, at: 36) == 0x6163_7370 else {  // 'acsp'
      throw .invalidHeader("Missing ICC 'acsp' header signature")
    }
    let dataSpace = readUInt32BE(bytes, at: 16)
    guard dataSpace == 0x5247_4220 else {  // 'RGB '
      throw .unsupportedFeature("Only RGB ICC profiles are supported")
    }

    let pcsIlluminant = readS15Fixed16XYZ(bytes, at: 68)
    let sourceWhite =
      (pcsIlluminant.x > 0.1 && pcsIlluminant.y > 0.1 && pcsIlluminant.z > 0.1)
      ? pcsIlluminant
      : ColorSpaceProfile.d50WhiteXYZ
    let tags = try parseTagTable(bytes)

    guard
      let rTag = tags[0x7258_595A],  // rXYZ
      let gTag = tags[0x6758_595A],  // gXYZ
      let bTag = tags[0x6258_595A],  // bXYZ
      let rTRCTag = tags[0x7254_5243],  // rTRC
      let gTRCTag = tags[0x6754_5243],  // gTRC
      let bTRCTag = tags[0x6254_5243]  // bTRC
    else {
      throw .unsupportedFeature("ICC profile missing required RGB matrix/TRC tags")
    }

    let rXYZ = try parseXYZTag(bytes, entry: rTag)
    let gXYZ = try parseXYZTag(bytes, entry: gTag)
    let bXYZ = try parseXYZTag(bytes, entry: bTag)
    let toXYZD50 = Matrix3x3(
      m00: rXYZ.x, m01: gXYZ.x, m02: bXYZ.x,
      m10: rXYZ.y, m11: gXYZ.y, m12: bXYZ.y,
      m20: rXYZ.z, m21: gXYZ.z, m22: bXYZ.z
    )
    let adapt = Matrix3x3.bradfordAdaptation(
      from: sourceWhite,
      to: ColorSpaceProfile.d65WhiteXYZ
    )
    let toXYZD65 = adapt.multiplied(by: toXYZD50)
    guard let fromXYZD65 = toXYZD65.inverted() else {
      throw .corruptData("ICC profile primary matrix is singular")
    }

    return ColorSpaceProfile(
      name: "ICC",
      toXYZD65: toXYZD65,
      fromXYZD65: fromXYZD65,
      redTRC: try parseTRCTag(bytes, entry: rTRCTag),
      greenTRC: try parseTRCTag(bytes, entry: gTRCTag),
      blueTRC: try parseTRCTag(bytes, entry: bTRCTag),
      isExtendedRange: false
    )
  }

  private static func parseTagTable(_ bytes: [UInt8]) throws(ImageError) -> [UInt32: TagEntry] {
    let tagCountRaw = readUInt32BE(bytes, at: 128)
    guard tagCountRaw <= UInt32(maxTagCount) else {
      throw .corruptData("ICC tag count \(tagCountRaw) exceeds safety limit")
    }
    let tagCount = Int(tagCountRaw)
    guard 132 + tagCount * 12 <= bytes.count else {
      throw .corruptData("Truncated ICC tag table")
    }
    var tags: [UInt32: TagEntry] = [:]
    tags.reserveCapacity(tagCount)
    for i in 0..<tagCount {
      let base = 132 + i * 12
      let sig = readUInt32BE(bytes, at: base)
      let offU32 = readUInt32BE(bytes, at: base + 4)
      let sizeU32 = readUInt32BE(bytes, at: base + 8)
      guard offU32 <= UInt32(bytes.count) && sizeU32 <= UInt32(bytes.count) else {
        throw .corruptData("ICC tag offset/size out of bounds")
      }
      let off = Int(offU32)
      let size = Int(sizeU32)
      guard off >= 128 && off + size <= bytes.count else {
        throw .corruptData("ICC tag payload exceeds profile bounds")
      }
      tags[sig] = TagEntry(offset: off, size: size)
    }
    return tags
  }
}

extension ICCProfileParser {
  /// Extracts color profile metadata from a PNG (`iCCP`, `sRGB`, or `cHRM`/`gAMA` chunks).
  package static func extractFromPNG(_ bytes: [UInt8]) throws(ImageError) -> ColorSpaceProfile? {
    guard bytes.count >= 8 && Array(bytes[0..<8]) == PNGCodec.signature else {
      throw .invalidHeader("Invalid PNG signature")
    }
    var pos = 8
    var iccpProfile: ColorSpaceProfile?
    var hasSRGB = false
    var chrm: (w: SIMD2<Float>, r: SIMD2<Float>, g: SIMD2<Float>, b: SIMD2<Float>)?
    var gama: Float?

    while pos + 12 <= bytes.count {
      let lenU32 = readUInt32BE(bytes, at: pos)
      guard lenU32 <= UInt32(Int32.max) else { throw .corruptData("PNG chunk length overflow") }
      let len = Int(lenU32)
      let dataStart = pos + 8
      let (dataEnd, ov1) = dataStart.addingReportingOverflow(len)
      let (chunkEnd, ov2) = dataEnd.addingReportingOverflow(4)
      guard !ov1 && !ov2 && chunkEnd <= bytes.count else {
        throw .corruptData("Truncated PNG chunk while extracting color profile")
      }
      let type = readUInt32BE(bytes, at: pos + 4)
      pos = chunkEnd
      if type == 0x6943_4350 {  // iCCP
        iccpProfile = try parsePNGiCCP(Array(bytes[dataStart..<dataEnd]))
      } else if type == 0x7352_4742 && len == 1 {  // sRGB
        hasSRGB = true
      } else if type == 0x6348_524D && len == 32 {  // cHRM
        chrm = parsePNGcHRM(bytes, at: dataStart)
      } else if type == 0x6741_4D41 && len == 4 {  // gAMA
        let raw = readUInt32BE(bytes, at: dataStart)
        if raw > 0 { gama = Float(raw) / 100_000.0 }
      } else if type == 0x4945_4E44 {  // IEND
        break
      }
    }

    if let iccpProfile { return iccpProfile }
    if hasSRGB { return .srgb }
    return try buildProfileFromPNGChunks(chrm: chrm, gama: gama)
  }

  private static func buildProfileFromPNGChunks(
    chrm: (w: SIMD2<Float>, r: SIMD2<Float>, g: SIMD2<Float>, b: SIMD2<Float>)?,
    gama: Float?
  ) throws(ImageError) -> ColorSpaceProfile? {
    if let chrm {
      let trc: TransferCurve = gama.map { .gamma(1.0 / $0) } ?? .srgb
      guard let toXYZ = Matrix3x3.rgbToXYZ(red: chrm.r, green: chrm.g, blue: chrm.b, white: chrm.w)
      else {
        throw .corruptData("PNG cHRM primaries form a singular matrix")
      }
      let srcWhiteXYZ = SIMD3<Float>(
        chrm.w.x / chrm.w.y,
        1.0,
        (1.0 - chrm.w.x - chrm.w.y) / chrm.w.y
      )
      let adapt = Matrix3x3.bradfordAdaptation(
        from: srcWhiteXYZ, to: ColorSpaceProfile.d65WhiteXYZ
      )
      let adapted = adapt.multiplied(by: toXYZ)
      guard let inv = adapted.inverted() else {
        throw .corruptData("Adapted PNG cHRM matrix is singular")
      }
      return ColorSpaceProfile(
        name: "PNG cHRM", toXYZD65: adapted, fromXYZD65: inv,
        redTRC: trc, greenTRC: trc, blueTRC: trc
      )
    }
    if let gama {
      let trc = TransferCurve.gamma(1.0 / gama)
      return ColorSpaceProfile(
        name: "PNG gAMA",
        toXYZD65: ColorSpaceProfile.srgb.toXYZD65,
        fromXYZD65: ColorSpaceProfile.srgb.fromXYZD65,
        redTRC: trc, greenTRC: trc, blueTRC: trc
      )
    }
    return nil
  }

  /// Reassembles and parses multi-chunk JPEG `APP2` `ICC_PROFILE` segments.
  package static func extractFromJPEG(_ bytes: [UInt8]) throws(ImageError) -> ColorSpaceProfile? {
    guard bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8 else {
      throw .invalidHeader("Invalid JPEG SOI marker")
    }
    let header: [UInt8] = Array("ICC_PROFILE\0".utf8)
    var expectedTotal = 0
    var chunks: [Int: [UInt8]] = [:]
    var totalPayloadBytes = 0
    var pos = 2

    while pos + 1 < bytes.count {
      while pos < bytes.count && bytes[pos] != 0xFF { pos += 1 }
      while pos < bytes.count && bytes[pos] == 0xFF { pos += 1 }
      guard pos < bytes.count else { break }
      let marker = bytes[pos]
      pos += 1
      if marker == 0xD9 || marker == 0xDA { break }  // EOI or SOS
      if marker == 0x00 || (marker >= 0xD0 && marker <= 0xD7) || marker == 0x01 {
        continue
      }
      guard pos + 2 <= bytes.count else { throw .corruptData("Truncated JPEG marker segment") }
      let segLen = Int(readUInt16BE(bytes, at: pos))
      guard segLen >= 2 && pos + segLen <= bytes.count else {
        throw .corruptData("Invalid JPEG marker segment length")
      }
      let bodyStart = pos + 2
      let bodyEnd = pos + segLen
      pos = bodyEnd

      if marker == 0xE2 && bodyEnd - bodyStart >= 14
        && Array(bytes[bodyStart..<(bodyStart + 12)]) == header
      {
        let seqNo = Int(bytes[bodyStart + 12])
        let total = Int(bytes[bodyStart + 13])
        guard seqNo >= 1 && total >= 1 && seqNo <= total else {
          throw .corruptData("Invalid JPEG APP2 ICC_PROFILE sequence header")
        }
        if expectedTotal == 0 {
          expectedTotal = total
        } else if expectedTotal != total {
          throw .corruptData("Conflicting JPEG APP2 ICC_PROFILE chunk counts")
        }
        let sliceLen = bodyEnd - (bodyStart + 14)
        totalPayloadBytes += sliceLen
        guard totalPayloadBytes <= maxICCBytes else {
          throw .corruptData("Reassembled JPEG ICC profile exceeds safety limit")
        }
        chunks[seqNo] = Array(bytes[(bodyStart + 14)..<bodyEnd])
      }
    }

    guard expectedTotal > 0 else { return nil }
    var assembled: [UInt8] = []
    assembled.reserveCapacity(totalPayloadBytes)
    for seq in 1...expectedTotal {
      guard let part = chunks[seq] else {
        throw .corruptData("Missing JPEG APP2 ICC_PROFILE chunk \(seq)/\(expectedTotal)")
      }
      assembled.append(contentsOf: part)
    }
    return try parseICC(assembled)
  }

  /// Extracts and parses a WebP RIFF `ICCP` chunk if present.
  package static func extractFromWebP(_ bytes: [UInt8]) throws(ImageError) -> ColorSpaceProfile? {
    guard
      bytes.count >= 12
        && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
        && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50
    else {
      throw .invalidHeader("Invalid WebP RIFF header")
    }
    var pos = 12
    while bytes.count - pos >= 8 {
      let fourCC = readUInt32BE(bytes, at: pos)
      let rawSize =
        UInt32(bytes[pos + 4]) | (UInt32(bytes[pos + 5]) << 8)
        | (UInt32(bytes[pos + 6]) << 16) | (UInt32(bytes[pos + 7]) << 24)
      guard let size = Int(exactly: rawSize) else {
        throw .corruptData("Truncated WebP RIFF chunk")
      }
      let payloadStart = pos + 8
      let (payloadEnd, ovEnd) = payloadStart.addingReportingOverflow(size)
      guard !ovEnd && payloadEnd <= bytes.count else {
        throw .corruptData("Truncated WebP RIFF chunk")
      }
      if fourCC == 0x4943_4350 {  // 'ICCP'
        return try parseICC(Array(bytes[payloadStart..<payloadEnd]))
      }
      let (paddedSize, ovPad) = size.addingReportingOverflow(size & 1)
      let (nextPos, ovNext) = payloadStart.addingReportingOverflow(paddedSize)
      guard !ovPad && !ovNext else {
        throw .corruptData("Truncated WebP RIFF chunk")
      }
      pos = nextPos
    }
    return nil
  }

  private static func parsePNGiCCP(_ payload: [UInt8]) throws(ImageError) -> ColorSpaceProfile {
    guard let nulIndex = payload.firstIndex(of: 0), nulIndex >= 1, nulIndex + 2 <= payload.count
    else {
      throw .corruptData("Invalid PNG iCCP chunk header")
    }
    guard payload[nulIndex + 1] == 0 else {
      throw .unsupportedFeature("Unsupported PNG iCCP compression method")
    }
    let compressed = Array(payload[(nulIndex + 2)...])
    let inflated: [UInt8]
    do {
      (inflated, _) = try DeflateCodec.inflateZlib(compressed, maxOutputSize: maxICCBytes)
    } catch let error {
      throw ImageDecoder.mapPNGError(error)
    }
    return try parseICC(inflated)
  }

  private static func parsePNGcHRM(
    _ bytes: [UInt8],
    at offset: Int
  ) -> (w: SIMD2<Float>, r: SIMD2<Float>, g: SIMD2<Float>, b: SIMD2<Float>) {
    let scale: Float = 1.0 / 100_000.0
    return (
      w: SIMD2(
        Float(readUInt32BE(bytes, at: offset)) * scale,
        Float(readUInt32BE(bytes, at: offset + 4)) * scale),
      r: SIMD2(
        Float(readUInt32BE(bytes, at: offset + 8)) * scale,
        Float(readUInt32BE(bytes, at: offset + 12)) * scale),
      g: SIMD2(
        Float(readUInt32BE(bytes, at: offset + 16)) * scale,
        Float(readUInt32BE(bytes, at: offset + 20)) * scale),
      b: SIMD2(
        Float(readUInt32BE(bytes, at: offset + 24)) * scale,
        Float(readUInt32BE(bytes, at: offset + 28)) * scale)
    )
  }

  private static func parseXYZTag(
    _ bytes: [UInt8],
    entry: TagEntry
  ) throws(ImageError) -> SIMD3<Float> {
    guard entry.size >= 20 && readUInt32BE(bytes, at: entry.offset) == 0x5859_5A20 else {
      throw .corruptData("Invalid ICC XYZ tag")
    }
    return readS15Fixed16XYZ(bytes, at: entry.offset + 8)
  }

  private static func parseTRCTag(
    _ bytes: [UInt8],
    entry: TagEntry
  ) throws(ImageError) -> TransferCurve {
    guard entry.size >= 12 else { throw .corruptData("Truncated ICC TRC tag") }
    let sig = readUInt32BE(bytes, at: entry.offset)
    if sig == 0x6375_7276 {  // 'curv'
      guard let count = Int(exactly: readUInt32BE(bytes, at: entry.offset + 8)) else {
        throw .corruptData("Invalid ICC curv LUT size")
      }
      if count == 0 { return .linear }
      if count == 1 {
        guard entry.size >= 14 else { throw .corruptData("Truncated ICC curv gamma") }
        let u8f8 = readUInt16BE(bytes, at: entry.offset + 12)
        return .gamma(Float(u8f8) / 256.0)
      }
      guard count <= maxLUTEntries && entry.size >= 12 + count * 2 else {
        throw .corruptData("Invalid ICC curv LUT size")
      }
      var lut = [Float](repeating: 0, count: count)
      for i in 0..<count {
        lut[i] = Float(readUInt16BE(bytes, at: entry.offset + 12 + i * 2)) / 65_535.0
      }
      return .lut(lut)
    }
    if sig == 0x7061_7261 {  // 'para'
      return try parseParaTag(bytes, entry: entry)
    }
    throw .unsupportedFeature("Unsupported ICC TRC tag type")
  }

  private static func parseParaTag(
    _ bytes: [UInt8],
    entry: TagEntry
  ) throws(ImageError) -> TransferCurve {
    let funcType = readUInt16BE(bytes, at: entry.offset + 8)
    let paramCounts = [1, 3, 4, 5, 7]
    guard Int(funcType) < paramCounts.count else {
      throw .unsupportedFeature("Unsupported ICC para function type \(funcType)")
    }
    let count = paramCounts[Int(funcType)]
    guard entry.size >= 12 + count * 4 else {
      throw .corruptData("Truncated ICC para parameters")
    }
    var p = [Float](repeating: 0, count: 7)
    for i in 0..<count {
      p[i] = readS15Fixed16(bytes, at: entry.offset + 12 + i * 4)
    }
    switch funcType {
    case 0:
      return .gamma(p[0])
    case 1:
      let d = abs(p[1]) > 1e-6 ? (-p[2] / p[1]) : 0
      return .parametric(g: p[0], a: p[1], b: p[2], c: 0, d: d, e: 0, f: 0)
    case 2:
      let d = abs(p[1]) > 1e-6 ? (-p[2] / p[1]) : 0
      return .parametric(g: p[0], a: p[1], b: p[2], c: 0, d: d, e: p[3], f: p[3])
    case 3:
      return .parametric(g: p[0], a: p[1], b: p[2], c: p[3], d: p[4], e: 0, f: 0)
    default:
      return .parametric(g: p[0], a: p[1], b: p[2], c: p[3], d: p[4], e: p[5], f: p[6])
    }
  }

  private static func readS15Fixed16XYZ(_ bytes: [UInt8], at offset: Int) -> SIMD3<Float> {
    SIMD3(
      readS15Fixed16(bytes, at: offset),
      readS15Fixed16(bytes, at: offset + 4),
      readS15Fixed16(bytes, at: offset + 8)
    )
  }

  private static func readS15Fixed16(_ bytes: [UInt8], at offset: Int) -> Float {
    let raw = Int32(bitPattern: readUInt32BE(bytes, at: offset))
    return Float(raw) / 65_536.0
  }

  private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
  }

  private static func readUInt16BE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
    (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
  }
}
