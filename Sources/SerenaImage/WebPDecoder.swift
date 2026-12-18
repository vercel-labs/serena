package import SerenaRender

/// Pure-Swift RFC 9649 WebP lossless (`VP8L`) and RFC 6386 lossy (`VP8` + `VP8X`/`ALPH`) decoder.
package enum WebPDecoder {
  private static let maxRecursionDepth = 4
  private static let maxHuffmanGroups = 4_096

  struct Canvas {
    let width: Int
    let height: Int

    func check(width: Int, height: Int) throws(ImageError) {
      guard self.width == width, self.height == height else {
        throw .invalidHeader("WebP frame dimensions differ from VP8X canvas")
      }
    }
  }

  private enum WebPPayload {
    case vp8l(Range<Int>, Canvas?)
    case vp8(vp8: Range<Int>, alpha: Range<Int>?, canvas: Canvas?)
  }

  /// RFC 9649 Section 3.4.2.2 2D backward-reference distance lookup table (`yi = b >> 4`,
  /// `xi = 8 - (b & 0xF)`).
  private static let distanceMap: [UInt8] = [
    0x18, 0x07, 0x17, 0x19, 0x28, 0x06, 0x27, 0x29,
    0x16, 0x1A, 0x26, 0x2A, 0x38, 0x05, 0x37, 0x39,
    0x15, 0x1B, 0x36, 0x3A, 0x25, 0x2B, 0x48, 0x04,
    0x47, 0x49, 0x14, 0x1C, 0x35, 0x3B, 0x46, 0x4A,
    0x24, 0x2C, 0x58, 0x45, 0x4B, 0x34, 0x3C, 0x03,
    0x57, 0x59, 0x13, 0x1D, 0x56, 0x5A, 0x23, 0x2D,
    0x44, 0x4C, 0x55, 0x5B, 0x33, 0x3D, 0x68, 0x02,
    0x67, 0x69, 0x12, 0x1E, 0x66, 0x6A, 0x22, 0x2E,
    0x54, 0x5C, 0x43, 0x4D, 0x65, 0x6B, 0x32, 0x3E,
    0x78, 0x01, 0x77, 0x79, 0x53, 0x5D, 0x11, 0x1F,
    0x64, 0x6C, 0x42, 0x4E, 0x76, 0x7A, 0x21, 0x2F,
    0x75, 0x7B, 0x31, 0x3F, 0x63, 0x6D, 0x52, 0x5E,
    0x00, 0x74, 0x7C, 0x41, 0x4F, 0x10, 0x20, 0x62,
    0x6E, 0x30, 0x73, 0x7D, 0x51, 0x5F, 0x40, 0x72,
    0x7E, 0x61, 0x6F, 0x50, 0x71, 0x7F, 0x60, 0x70,
  ]

  /// Decodes a lossless (`VP8L`) or lossy (`VP8` + optional `VP8X`/`ALPH`) WebP into an
  /// `RGBA8Framebuffer`.
  package static func decode(_ bytes: [UInt8]) throws(ImageError) -> RGBA8Framebuffer {
    try decode(bytes, sizing: nil).framebuffer
  }

  static func decode(
    _ bytes: [UInt8], sizing: ImageSizing?
  ) throws(ImageError) -> DecodedBoundedImage {
    let (payload, orientation) = try locatePayloadChunk(bytes)
    let source: RGBA8Framebuffer
    switch payload {
    case .vp8(let vp8Range, let alphaRange, let canvas):
      source = try decodeVP8(bytes, vp8Range: vp8Range, alphaRange: alphaRange, canvas: canvas)
    case .vp8l(let payloadRange, let canvas):
      source = try decodeVP8L(bytes, payloadRange: payloadRange, canvas: canvas)
    }
    return DecodedBoundedImage(source: source, sizing: sizing, orientation: orientation)
  }

  private static func decodeVP8L(
    _ bytes: [UInt8],
    payloadRange: Range<Int>,
    canvas: Canvas?
  ) throws(ImageError) -> RGBA8Framebuffer {
    guard payloadRange.count >= 5 else {
      throw .invalidHeader("VP8L chunk too short")
    }
    let base = payloadRange.lowerBound
    guard bytes[base] == 0x2F else {
      throw .invalidHeader("Invalid VP8L signature byte")
    }
    let headerBits = readUInt32LE(bytes, at: base + 1)
    let width = Int(headerBits & 0x3FFF) + 1
    let height = Int((headerBits >> 14) & 0x3FFF) + 1
    let version = (headerBits >> 29) & 0x07
    guard version == 0 else {
      throw .invalidHeader("Unsupported VP8L version \(version)")
    }
    try ImageDecoder.validateDimensions(width: width, height: height)
    try canvas?.check(width: width, height: height)

    var reader = BitReader(bytes: bytes, range: (base + 5)..<payloadRange.upperBound)
    var transforms: [Transform] = []
    var workingWidth = width
    try readTransforms(
      reader: &reader,
      workingWidth: &workingWidth,
      height: height,
      transforms: &transforms
    )

    var pixels = try decodeImageStream(
      reader: &reader,
      width: workingWidth,
      height: height,
      isTopLevel: true,
      depth: 0
    )

    var currentWidth = workingWidth
    for transform in transforms.reversed() {
      try applyInverseTransform(
        transform,
        pixels: &pixels,
        width: &currentWidth,
        height: height
      )
    }
    guard currentWidth == width && pixels.count == width * height else {
      throw .corruptData("VP8L inverse transform produced mismatched image dimensions")
    }
    return argbPixelsToFramebuffer(pixels, width: width, height: height)
  }

  private static func locatePayloadChunk(
    _ bytes: [UInt8]
  ) throws(ImageError) -> (WebPPayload, EXIFOrientation) {
    guard bytes.count >= 12 else {
      throw .invalidHeader("WebP input shorter than RIFF header")
    }
    guard bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46,
      bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50
    else {
      throw .invalidHeader("Invalid RIFF/WEBP header")
    }
    let riffSize = readUInt32LE(bytes, at: 4)
    guard riffSize >= 4 else {
      throw .invalidHeader("Invalid WebP RIFF size")
    }
    guard let riffSizeInt = Int(exactly: riffSize) else {
      throw .corruptData("Truncated WebP RIFF container")
    }
    let (riffEnd, overflowRiff) = riffSizeInt.addingReportingOverflow(8)
    guard !overflowRiff && riffEnd <= bytes.count else {
      throw .corruptData("Truncated WebP RIFF container")
    }

    var offset = 12
    var canvas: Canvas?
    var payload: WebPPayload?
    var orientation: EXIFOrientation?
    var alphaRange: Range<Int>?
    while riffEnd - offset >= 8 {
      let chunkSize = readUInt32LE(bytes, at: offset + 4)
      guard let chunkSizeInt = Int(exactly: chunkSize) else {
        throw .corruptData("Truncated WebP chunk payload")
      }
      let payloadStart = offset + 8
      let (payloadEnd, ovEnd) = payloadStart.addingReportingOverflow(chunkSizeInt)
      guard !ovEnd && payloadEnd <= riffEnd else {
        throw .corruptData("Truncated WebP chunk payload")
      }
      let f0 = bytes[offset]
      let f1 = bytes[offset + 1]
      let f2 = bytes[offset + 2]
      let f3 = bytes[offset + 3]

      if f0 == 0x45 && f1 == 0x58 && f2 == 0x49 && f3 == 0x46 {
        orientation = orientation ?? .metadata(bytes[payloadStart..<payloadEnd], jpeg: false)
      } else if f0 == 0x41 && f1 == 0x4C && f2 == 0x50 && f3 == 0x48 {
        alphaRange = payloadStart..<payloadEnd
      } else if f0 == 0x56 && f1 == 0x50 && f2 == 0x38 && f3 == 0x4C {
        if payload == nil { payload = .vp8l(payloadStart..<payloadEnd, canvas) }
      } else if f0 == 0x56 && f1 == 0x50 && f2 == 0x38 && f3 == 0x20 {
        if payload == nil {
          payload = .vp8(vp8: payloadStart..<payloadEnd, alpha: alphaRange, canvas: canvas)
        }
      } else if f0 == 0x56 && f1 == 0x50 && f2 == 0x38 && f3 == 0x58 {
        guard chunkSize >= 10 else {
          throw .invalidHeader("Truncated VP8X chunk")
        }
        if (bytes[payloadStart] & 0x02) != 0 {
          throw .unsupportedFeature("Animated WebP not supported")
        }
        guard canvas == nil else { throw .invalidHeader("Duplicate VP8X chunk") }
        guard payload == nil else { throw .invalidHeader("VP8X chunk after image data") }
        let width = readDimension(bytes, at: payloadStart + 4)
        let height = readDimension(bytes, at: payloadStart + 7)
        try ImageDecoder.validateDimensions(width: width, height: height)
        canvas = Canvas(width: width, height: height)
      }
      let (paddedSize, ovPad) = chunkSizeInt.addingReportingOverflow(chunkSizeInt & 1)
      let (nextOffset, ovNext) = payloadStart.addingReportingOverflow(paddedSize)
      guard !ovPad && !ovNext && nextOffset <= riffEnd else {
        throw .corruptData("Truncated WebP chunk padding")
      }
      offset = nextOffset
    }
    guard let payload else {
      throw .invalidHeader("Missing VP8 or VP8L chunk in WebP container")
    }
    return (payload, orientation ?? .upright)
  }

  private static func readDimension(_ bytes: [UInt8], at offset: Int) -> Int {
    // VP8X stores each canvas dimension minus one as a little-endian 24-bit value.
    1 + (Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8) | (Int(bytes[offset + 2]) << 16))
  }
}

extension WebPDecoder {
  internal static func decodeImageStream(
    reader: inout BitReader,
    width: Int,
    height: Int,
    isTopLevel: Bool,
    depth: Int
  ) throws(ImageError) -> [UInt32] {
    guard depth <= maxRecursionDepth else {
      throw .corruptData("VP8L sub-image recursion limit exceeded")
    }
    try ImageDecoder.validateDimensions(width: width, height: height)

    let useColorCache = try reader.readBits(1) == 1
    var colorCacheBits = 0
    var colorCacheSize = 0
    if useColorCache {
      colorCacheBits = try reader.readBits(4)
      guard colorCacheBits >= 1 && colorCacheBits <= 11 else {
        throw .corruptData("Invalid VP8L color cache bits \(colorCacheBits)")
      }
      colorCacheSize = 1 << colorCacheBits
    }

    var huffmanBits = 0
    var metaWidth = 0
    var metaGroupIndices: [Int] = []
    var numGroups = 1

    if isTopLevel, try reader.readBits(1) == 1 {
      huffmanBits = try reader.readBits(3) + 2
      metaWidth = subSampleSize(width, bits: huffmanBits)
      let metaHeight = subSampleSize(height, bits: huffmanBits)
      let entropyImage = try decodeImageStream(
        reader: &reader,
        width: metaWidth,
        height: metaHeight,
        isTopLevel: false,
        depth: depth + 1
      )
      metaGroupIndices = [Int](repeating: 0, count: entropyImage.count)
      var maxGroup = 0
      for i in 0..<entropyImage.count {
        let groupIndex = Int((entropyImage[i] >> 8) & 0xFFFF)
        metaGroupIndices[i] = groupIndex
        if groupIndex > maxGroup { maxGroup = groupIndex }
      }
      numGroups = maxGroup + 1
      guard numGroups <= maxHuffmanGroups else {
        throw .corruptData("VP8L meta-Huffman group count \(numGroups) exceeds safety limit")
      }
    }

    var groups: [PrefixCodeGroup] = []
    groups.reserveCapacity(numGroups)
    for _ in 0..<numGroups {
      groups.append(try readPrefixCodeGroup(reader: &reader, colorCacheSize: colorCacheSize))
    }

    return try decodePixels(
      reader: &reader,
      width: width,
      height: height,
      groups: groups,
      huffmanBits: huffmanBits,
      metaWidth: metaWidth,
      metaGroupIndices: metaGroupIndices,
      colorCacheBits: colorCacheBits,
      colorCacheSize: colorCacheSize
    )
  }

  private static func decodePixels(
    reader: inout BitReader,
    width: Int,
    height: Int,
    groups: [PrefixCodeGroup],
    huffmanBits: Int,
    metaWidth: Int,
    metaGroupIndices: [Int],
    colorCacheBits: Int,
    colorCacheSize: Int
  ) throws(ImageError) -> [UInt32] {
    let pixelCount = width * height
    var pixels = [UInt32](repeating: 0, count: pixelCount)
    var colorCache = [UInt32](repeating: 0, count: colorCacheSize)
    let cacheShift = 32 - colorCacheBits
    let useMeta = groups.count > 1

    var pos = 0
    var x = 0
    var y = 0
    while pos < pixelCount {
      let group =
        useMeta
        ? groups[metaGroupIndices[(y >> huffmanBits) * metaWidth + (x >> huffmanBits)]]
        : groups[0]

      let sym = try group.green.decode(&reader)
      if sym < 256 {
        let r = try group.red.decode(&reader)
        let b = try group.blue.decode(&reader)
        let a = try group.alpha.decode(&reader)
        let argb = (UInt32(a) << 24) | (UInt32(r) << 16) | (UInt32(sym) << 8) | UInt32(b)
        pixels[pos] = argb
        if colorCacheBits > 0 {
          colorCache[Int((0x1E35_A7BD &* argb) >> cacheShift)] = argb
        }
        pos += 1
        x += 1
        if x == width {
          x = 0
          y += 1
        }
      } else if sym < 256 + 24 {
        let length = try decodePrefixValue(prefixCode: sym - 256, reader: &reader)
        let distSymbol = try group.distance.decode(&reader)
        let planeCode = try decodePrefixValue(prefixCode: distSymbol, reader: &reader)
        let dist = planeCodeToDistance(width: width, planeCode: planeCode)
        guard dist >= 1 && dist <= pos && pos + length <= pixelCount else {
          throw .corruptData("VP8L LZ77 backward reference out of bounds")
        }
        for _ in 0..<length {
          let copied = pixels[pos - dist]
          pixels[pos] = copied
          if colorCacheBits > 0 {
            colorCache[Int((0x1E35_A7BD &* copied) >> cacheShift)] = copied
          }
          pos += 1
        }
        x = pos % width
        y = pos / width
      } else {
        let cacheIdx = sym - (256 + 24)
        guard cacheIdx < colorCacheSize else {
          throw .corruptData("VP8L color cache index out of bounds")
        }
        let cached = colorCache[cacheIdx]
        pixels[pos] = cached
        colorCache[Int((0x1E35_A7BD &* cached) >> cacheShift)] = cached
        pos += 1
        x += 1
        if x == width {
          x = 0
          y += 1
        }
      }
    }
    return pixels
  }

  private static func decodePrefixValue(
    prefixCode: Int,
    reader: inout BitReader
  ) throws(ImageError) -> Int {
    if prefixCode < 4 {
      return prefixCode + 1
    }
    let extraBits = (prefixCode - 2) >> 1
    let offset = (2 + (prefixCode & 1)) << extraBits
    return offset + (try reader.readBits(extraBits)) + 1
  }

  private static func planeCodeToDistance(width: Int, planeCode: Int) -> Int {
    if planeCode > 120 {
      return planeCode - 120
    }
    let entry = Int(distanceMap[planeCode - 1])
    let yi = entry >> 4
    let xi = 8 - (entry & 0x0F)
    let dist = xi + yi * width
    return dist < 1 ? 1 : dist
  }

  internal static func subSampleSize(_ size: Int, bits: Int) -> Int {
    (size + (1 << bits) - 1) >> bits
  }

  private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | (UInt32(bytes[offset + 1]) << 8)
      | (UInt32(bytes[offset + 2]) << 16)
      | (UInt32(bytes[offset + 3]) << 24)
  }
}
