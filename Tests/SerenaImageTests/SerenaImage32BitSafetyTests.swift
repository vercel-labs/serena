import SerenaRender
import Testing

@testable import SerenaImage

@Suite("32-bit WebAssembly Image Safety")
struct SerenaImage32BitSafetyTests {
  private static let extremeUInt32Values: [UInt32] = [
    0x7FFF_FFFE,
    0x7FFF_FFFF,
    0x8000_0000,
    0xFFFF_FFFE,
    0xFFFF_FFFF,
  ]

  @Test("WebPDecoder rejects high-bit and Int32.max RIFF and chunk sizes cleanly")
  func webPHighBitSizesRejectCleanly() {
    for size in Self.extremeUInt32Values {
      var badRiff: [UInt8] = Array("RIFF".utf8)
      TestWebPEncoder.appendUInt32LE(size, to: &badRiff)
      badRiff.append(contentsOf: "WEBP".utf8)
      badRiff.append(contentsOf: "VP8L".utf8)
      TestWebPEncoder.appendUInt32LE(5, to: &badRiff)
      badRiff.append(contentsOf: [0x2F, 0, 0, 0, 0, 0])
      #expect(throws: ImageError.corruptData("Truncated WebP RIFF container")) {
        _ = try WebPDecoder.decode(badRiff)
      }

      var badChunk: [UInt8] = Array("RIFF".utf8)
      TestWebPEncoder.appendUInt32LE(20, to: &badChunk)
      badChunk.append(contentsOf: "WEBP".utf8)
      badChunk.append(contentsOf: "VP8 ".utf8)
      TestWebPEncoder.appendUInt32LE(size, to: &badChunk)
      badChunk.append(contentsOf: repeatElement(0, count: 8))
      #expect(throws: ImageError.corruptData("Truncated WebP chunk payload")) {
        _ = try WebPDecoder.decode(badChunk)
      }
    }
  }

  @Test("ICCProfileParser.extractFromWebP rejects high-bit and Int32.max chunk sizes cleanly")
  func iccInWebPHighBitChunkSizesRejectCleanly() {
    for size in Self.extremeUInt32Values {
      for tag in ["ICCP", "JUNK"] {
        var bytes: [UInt8] = Array("RIFF".utf8)
        TestWebPEncoder.appendUInt32LE(20, to: &bytes)
        bytes.append(contentsOf: "WEBP".utf8)
        bytes.append(contentsOf: tag.utf8)
        TestWebPEncoder.appendUInt32LE(size, to: &bytes)
        bytes.append(contentsOf: repeatElement(0, count: 8))
        #expect(throws: ImageError.corruptData("Truncated WebP RIFF chunk")) {
          _ = try ICCProfileParser.extractFromWebP(bytes)
        }
      }
    }
  }

  @Test("ICCProfileParser.parseICC rejects high-bit curv TRC counts cleanly")
  func iccCurvTRCHighBitCountRejectsCleanly() {
    for count in Self.extremeUInt32Values {
      var icc = CodecTestBuilders.makeDisplayP3ICCProfile()
      let trcOffset = findTagOffset(in: icc, signature: "rTRC")
      #expect(trcOffset != nil)
      if let trcOffset {
        icc.replaceSubrange(trcOffset..<(trcOffset + 4), with: Array("curv".utf8))
        icc.replaceSubrange((trcOffset + 4)..<(trcOffset + 8), with: [0, 0, 0, 0])
        var rawCount: [UInt8] = []
        CodecTestBuilders.appendUInt32BE(count, to: &rawCount)
        icc.replaceSubrange((trcOffset + 8)..<(trcOffset + 12), with: rawCount)
      }
      #expect(throws: ImageError.corruptData("Invalid ICC curv LUT size")) {
        _ = try ICCProfileParser.parseICC(icc)
      }
    }
  }

  @Test("EXIFOrientation.png handles high-bit PNG chunk lengths without trapping or looping")
  func pngEXIFHighBitChunkLengthsReturnUpright() {
    for length in Self.extremeUInt32Values {
      for tag in ["eXIf", "tEXt"] {
        var bytes = PNGCodec.signature
        CodecTestBuilders.appendUInt32BE(length, to: &bytes)
        bytes.append(contentsOf: tag.utf8)
        bytes.append(contentsOf: repeatElement(0, count: 16))
        #expect(EXIFOrientation.png(bytes) == .upright)
      }
    }
  }

  @Test("EXIFOrientation TIFF parser rejects high-bit IFD offsets in both endiannesses")
  func tiffHighBitIFDOffsetsReturnNilAndDecodeUpright() throws {
    let basePNG = PNGCodec.encode(CodecTrialFixtures.losslessSource)
    for offset in Self.extremeUInt32Values {
      let beBytes: [UInt8] = [
        0x4D, 0x4D, 0x00, 0x2A,
        UInt8((offset >> 24) & 0xFF), UInt8((offset >> 16) & 0xFF),
        UInt8((offset >> 8) & 0xFF), UInt8(offset & 0xFF),
        0, 0, 0, 0,
      ]
      let leBytes: [UInt8] = [
        0x49, 0x49, 0x2A, 0x00,
        UInt8(offset & 0xFF), UInt8((offset >> 8) & 0xFF),
        UInt8((offset >> 16) & 0xFF), UInt8((offset >> 24) & 0xFF),
        0, 0, 0, 0,
      ]
      for tiff in [beBytes, leBytes] {
        #expect(EXIFOrientation.metadata(tiff[...], jpeg: false) == nil)
        let exif = Array("Exif\0\0".utf8) + tiff
        #expect(EXIFOrientation.metadata(exif[...], jpeg: true) == nil)
        let taggedPNG = CodecTestBuilders.insertPNGChunkBeforeIDAT(
          basePNG, type: "eXIf", data: tiff
        )
        #expect(try ImageDecoder.decode(taggedPNG) == CodecTrialFixtures.losslessSource)
      }
    }
  }

  @Test("ImageDecoder.decodeBounded handles area sums exceeding Int32.max without overflow")
  func boundedDownsampleExceedingInt32Sum() throws {
    // 200x200 opaque white image downsampled to 1x1 accumulates 255 * 255 * 40_000 = 2_601_000_000.
    let fb = RGBA8Framebuffer(
      width: 200, height: 200, clear: RGBA8Pixel(r: 255, g: 255, b: 255, a: 255)
    )
    let png = PNGCodec.encode(fb)
    let thumb = try ImageDecoder.decodeBounded(data: png, sizing: .maxLongEdge(1))
    #expect(thumb.framebuffer.width == 1 && thumb.framebuffer.height == 1)
    #expect(thumb.framebuffer.pixel(x: 0, y: 0) == RGBA8Pixel(r: 255, g: 255, b: 255, a: 255))
  }

  private func findTagOffset(in icc: [UInt8], signature: String) -> Int? {
    let target = Array(signature.utf8)
    let count = Int(readUInt32BE(icc, at: 128))
    for i in 0..<count {
      let base = 132 + i * 12
      if Array(icc[base..<(base + 4)]) == target {
        return Int(readUInt32BE(icc, at: base + 4))
      }
    }
    return nil
  }

  private func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
  }
}
