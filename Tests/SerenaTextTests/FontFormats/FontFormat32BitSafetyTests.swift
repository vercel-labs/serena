import SerenaCore
import SerenaRender
import Testing

@testable import SerenaText

@Suite("32-bit WebAssembly Font Format Safety")
struct FontFormat32BitSafetyTests {
  private static let extremeOffsets: [UInt32] = [
    0x7FFF_FFFF,
    0x8000_0000,
    0xFFFF_FFFF,
  ]

  private static let extremeGlyphIDs: [UInt32] = [
    0x7FFF_FFFF,
    0x8000_0000,
    0xFFFF_FFFE,
    0xFFFF_FFFF,
  ]

  @Test("High-bit cmap subtable offsets and format 12 numGroups reject cleanly")
  func cmapHighBitValuesRejectCleanly() throws {
    for raw in Self.extremeOffsets {
      // Subtable offset with high bit or Int32.max -> skipped, no valid subtable -> throws.
      var badSubOffset: [UInt8] = [0, 0, 0, 1, 0, 3, 0, 10]
      SFNTFormatTestFixtures.appendU32(raw, to: &badSubOffset)
      let fontBadSub = buildMinimalTTF(cmap: badSubOffset)
      #expect(throws: SFNTError.unsupportedCmapFormat) {
        _ = try SFNTParser.parse(fontBadSub)
      }

      // Format 12 subtable with extreme numGroups -> throws unsupportedCmapFormat.
      var badGroups: [UInt8] = [0, 0, 0, 1, 0, 3, 0, 10, 0, 0, 0, 12]
      SFNTFormatTestFixtures.appendU16(12, to: &badGroups)  // format
      SFNTFormatTestFixtures.appendU16(0, to: &badGroups)  // reserved
      SFNTFormatTestFixtures.appendU32(16, to: &badGroups)  // length
      SFNTFormatTestFixtures.appendU32(0, to: &badGroups)  // language
      SFNTFormatTestFixtures.appendU32(raw, to: &badGroups)  // numGroups
      let fontBadGroups = buildMinimalTTF(cmap: badGroups)
      #expect(throws: SFNTError.unsupportedCmapFormat) {
        _ = try SFNTParser.parse(fontBadGroups)
      }
    }
  }

  @Test("High-bit cmap format 12 startGlyphID and direct UInt32.max glyphID queries never trap")
  func highBitGlyphIDQueriesNeverTrap() throws {
    for startGID in Self.extremeGlyphIDs {
      var cmap: [UInt8] = [0, 0, 0, 1, 0, 3, 0, 10, 0, 0, 0, 12]
      SFNTFormatTestFixtures.appendU16(12, to: &cmap)
      SFNTFormatTestFixtures.appendU16(0, to: &cmap)
      SFNTFormatTestFixtures.appendU32(28, to: &cmap)
      SFNTFormatTestFixtures.appendU32(0, to: &cmap)
      SFNTFormatTestFixtures.appendU32(1, to: &cmap)
      SFNTFormatTestFixtures.appendU32(0x41, to: &cmap)
      SFNTFormatTestFixtures.appendU32(0x41, to: &cmap)
      SFNTFormatTestFixtures.appendU32(startGID, to: &cmap)
      let face = try SFNTParser.parse(buildMinimalTTF(cmap: cmap))
      #expect(face.glyphID(for: Unicode.Scalar(0x41)!) == 0)
      #expect(face.advanceWidth(for: startGID) == 0)
      #expect(face.leftSideBearing(for: startGID) == 0)
      #expect(face.outline(for: startGID) == nil)
      #expect(face.colorGlyph(for: startGID, pixelSize: 16, foregroundColor: .white) == nil)
    }

    let cffFace = try SFNTParser.parse(
      SFNTFormatTestFixtures.buildCFFv1OTF(
        mappings: [(0x41, 1)],
        charStrings: [[14], [14]]
      )
    )
    for gid in Self.extremeGlyphIDs {
      #expect(cffFace.advanceWidth(for: gid) == 0)
      #expect(cffFace.leftSideBearing(for: gid) == 0)
      #expect(cffFace.outline(for: gid) == nil)
    }
  }

  @Test("Int32.max glyphID (0x7FFF_FFFF) never overflows idx + 1 in sbix, glyf, gvar, or CFF")
  func int32MaxGlyphIDGuardsAcrossDecoders() throws {
    let sbixFace = try SFNTParser.parse(buildValidSbixFont())
    #expect(sbixFace.colorGlyph(for: 1, pixelSize: 24, foregroundColor: .white) != nil)
    for gid in Self.extremeGlyphIDs {
      #expect(sbixFace.colorGlyph(for: gid, pixelSize: 24, foregroundColor: .white) == nil)
    }

    let glyfBytes: [UInt8] = [0, 0, 0, 0]
    for loca in [[0, 0, 4], []] {
      for gid in Self.extremeGlyphIDs {
        #expect(
          SFNTGlyphDecoder.glyphPointCount(
            glyphID: gid, glyfBytes: glyfBytes.span, locaOffsets: loca
          ) == -1
        )
        #expect(throws: SFNTError.invalidGlyphData(glyphID: gid)) {
          _ = try SFNTGlyphDecoder.decodeGlyph(
            glyphID: gid, glyfBytes: glyfBytes.span, locaOffsets: loca, depth: 0
          )
        }
      }
    }

    let varFace = try SFNTParser.parse(BlockerFixtures.buildPhantomOriginShiftVarTTF())
    let gvar = try #require(varFace.variations?.gvar)
    for gid in Self.extremeGlyphIDs {
      #expect(
        gvar.phantomAdvanceDelta(glyphID: gid, pointCount: 4, normalizedCoords: [1.0]) == 0
      )
      var xs: [Float] = [100]
      var ys: [Float] = [200]
      gvar.applySimpleGlyphDeltas(
        glyphID: gid, xs: &xs, ys: &ys, endPts: [0], normalizedCoords: [1.0]
      )
      #expect(xs == [100] && ys == [200])
    }

    let cffFace = try SFNTParser.parse(
      SFNTFormatTestFixtures.buildCFFv1OTF(mappings: [(0x41, 1)], charStrings: [[14], [14]])
    )
    let cffTable = try #require(cffFace.cffTable)
    for gid in Self.extremeGlyphIDs {
      #expect(cffTable.decodeGlyph(glyphID: gid, normalizedCoords: []) == nil)
    }
    #expect(cffTable.charStrings.range(at: Int.max) == nil)
    #expect(SFNTCFFIndex.empty.range(at: Int.max) == nil)
    #expect(SFNTCFFIndex.empty.range(at: 0) == nil)
  }

  @Test("Apple kern v1 high-bit nTables and subLen never trap")
  func appleKernHighBitFieldsSafe() throws {
    for raw in Self.extremeOffsets {
      var kern: [UInt8] = [0, 1, 0, 0]  // version = 1 (Apple format)
      SFNTFormatTestFixtures.appendU32(raw, to: &kern)  // nTables
      SFNTFormatTestFixtures.appendU32(raw, to: &kern)  // subLen
      SFNTFormatTestFixtures.appendU16(0, to: &kern)  // coverage
      SFNTFormatTestFixtures.appendU16(0, to: &kern)  // tupleIndex
      let face = try SFNTParser.parse(buildMinimalTTF(extraTables: [("kern", kern)]))
      #expect(face.kerning(left: 0, right: 1) == 0)
    }
  }

  @Test("TTC collection and CFF INDEX offSize=4 high-bit offsets reject cleanly")
  func collectionAndCFFHighBitOffsetsRejectCleanly() {
    for raw in Self.extremeOffsets {
      var ttc: [UInt8] = Array("ttcf".utf8)
      SFNTFormatTestFixtures.appendU32(0x0001_0000, to: &ttc)
      SFNTFormatTestFixtures.appendU32(1, to: &ttc)
      SFNTFormatTestFixtures.appendU32(raw, to: &ttc)
      ttc.append(contentsOf: repeatElement(0, count: 16))
      #expect(throws: SFNTError.invalidCollectionHeader) {
        _ = try SFNTParser.parseCollection(ttc)
      }

      // CFF v1 Name INDEX with count=1, offSize=4, offsets=[1, raw].
      var cff: [UInt8] = [1, 0, 4, 4, 0, 1, 4, 0, 0, 0, 1]
      SFNTFormatTestFixtures.appendU32(raw, to: &cff)
      let otf = SFNTFormatTestFixtures.buildSFNT(
        signature: 0x4F54_544F,
        tables: [
          ("CFF ", cff),
          ("cmap", SFNTFormatTestFixtures.buildCmapFormat12(mappings: [(0x41, 1)])),
          ("head", SFNTFormatTestFixtures.buildHeadTable()),
          ("hhea", SFNTFormatTestFixtures.buildHheaTable(numGlyphs: 2)),
          ("hmtx", SFNTFormatTestFixtures.buildHmtxTable(advances: [600, 600])),
          ("maxp", SFNTFormatTestFixtures.buildMaxpTable(numGlyphs: 2, cffVersion: true)),
        ]
      )
      #expect(throws: SFNTError.invalidCFFData) {
        _ = try SFNTParser.parse(otf)
      }
    }
  }

  @Test("Optional gvar, HVAR, CPAL, COLR, sbix, and CBLC tables reject 0x7FFF_FFFF offsets safely")
  func optionalTablesHighBitOffsetsSafe() throws {
    let raw: UInt32 = 0x7FFF_FFFF

    // Minimal valid 1-axis fvar so SFNTParser actually invokes HVAR and gvar parsers.
    var fvar: [UInt8] = [0, 1, 0, 0, 0, 16, 0, 2, 0, 1, 0, 20, 0, 0, 0, 8]
    fvar.append(contentsOf: "wght".utf8)
    SFNTFormatTestFixtures.appendFixed(100, to: &fvar)
    SFNTFormatTestFixtures.appendFixed(400, to: &fvar)
    SFNTFormatTestFixtures.appendFixed(900, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(256, to: &fvar)

    var gvar: [UInt8] = [0, 1, 0, 0, 0, 1, 0, 1]
    SFNTFormatTestFixtures.appendU32(raw, to: &gvar)  // sharedTuplesOffset
    SFNTFormatTestFixtures.appendU16(2, to: &gvar)  // glyphCount
    SFNTFormatTestFixtures.appendU16(0, to: &gvar)  // flags
    SFNTFormatTestFixtures.appendU32(28, to: &gvar)  // glyphVariationDataArrayOffset
    gvar.append(contentsOf: repeatElement(0, count: 16))

    var hvar: [UInt8] = [0, 1, 0, 0]
    SFNTFormatTestFixtures.appendU32(raw, to: &hvar)  // itemVariationStoreOffset
    SFNTFormatTestFixtures.appendU32(raw, to: &hvar)  // advanceWidthMappingOffset
    hvar.append(contentsOf: repeatElement(0, count: 8))

    var badCPAL: [UInt8] = [0, 0, 0, 1, 0, 1, 0, 1]
    SFNTFormatTestFixtures.appendU32(raw, to: &badCPAL)  // colorRecordsArrayOffset
    SFNTFormatTestFixtures.appendU16(0, to: &badCPAL)

    let validCPAL = SFNTColorTestHelper.buildCPAL(colorsBGRA: [(0, 0, 255, 255)])
    var badCOLR: [UInt8] = [0, 1, 0, 1]
    SFNTFormatTestFixtures.appendU32(raw, to: &badCOLR)  // baseGlyphRecordsOffset
    SFNTFormatTestFixtures.appendU32(raw, to: &badCOLR)  // layerRecordsOffset
    SFNTFormatTestFixtures.appendU16(1, to: &badCOLR)  // numLayerRecords
    SFNTFormatTestFixtures.appendU32(raw, to: &badCOLR)  // baseGlyphListOffset
    SFNTFormatTestFixtures.appendU32(raw, to: &badCOLR)  // layerListOffset
    badCOLR.append(contentsOf: repeatElement(0, count: 8))

    var sbix: [UInt8] = [0, 1, 0, 1]
    SFNTFormatTestFixtures.appendU32(1, to: &sbix)
    SFNTFormatTestFixtures.appendU32(raw, to: &sbix)

    var cblc: [UInt8] = [0, 3, 0, 0]
    SFNTFormatTestFixtures.appendU32(1, to: &cblc)
    var strike = [UInt8](repeating: 0, count: 48)
    strike[0] = 0x7F
    strike[1] = 0xFF
    strike[2] = 0xFF
    strike[3] = 0xFF
    strike[11] = 1
    strike[45] = 32
    cblc.append(contentsOf: strike)
    let cbdt: [UInt8] = [0, 3, 0, 0]

    for cpal in [badCPAL, validCPAL] {
      let face = try SFNTParser.parse(
        buildMinimalTTF(
          extraTables: [
            ("CBDT", cbdt), ("CBLC", cblc), ("COLR", badCOLR), ("CPAL", cpal),
            ("HVAR", hvar), ("fvar", fvar), ("gvar", gvar), ("sbix", sbix),
          ]
        )
      )
      #expect(face.colorGlyph(for: 1, pixelSize: 16, foregroundColor: .white) == nil)
      #expect(face.outline(for: 1) != nil)
    }
  }

  private func buildValidSbixFont() -> [UInt8] {
    let png = SFNTFormatTestFixtures.solidPNG(
      width: 8, height: 8, pixel: RGBA8Pixel(r: 255, g: 120, b: 0, a: 255)
    )
    var rec: [UInt8] = [0, 0, 0, 0]
    SFNTFormatTestFixtures.appendTag("png ", to: &rec)
    rec.append(contentsOf: png)
    var strike: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(32, to: &strike)
    SFNTFormatTestFixtures.appendU16(72, to: &strike)
    let dataStart: UInt32 = 4 + 3 * 4
    SFNTFormatTestFixtures.appendU32(dataStart, to: &strike)  // gid 0 empty
    SFNTFormatTestFixtures.appendU32(dataStart, to: &strike)  // gid 1 start
    SFNTFormatTestFixtures.appendU32(dataStart + UInt32(rec.count), to: &strike)  // gid 1 end
    strike.append(contentsOf: rec)

    var sbix: [UInt8] = [0, 1, 0, 1]
    SFNTFormatTestFixtures.appendU32(1, to: &sbix)
    SFNTFormatTestFixtures.appendU32(12, to: &sbix)
    sbix.append(contentsOf: strike)
    return buildMinimalTTF(extraTables: [("sbix", sbix)])
  }

  private func buildMinimalTTF(
    cmap: [UInt8]? = nil,
    extraTables: [(String, [UInt8])] = []
  ) -> [UInt8] {
    var tables: [(String, [UInt8])] = [
      ("cmap", cmap ?? SFNTFormatTestFixtures.buildCmapFormat12(mappings: [(0x41, 1)])),
      ("glyf", [UInt8](repeating: 0, count: 4)),
      ("head", SFNTFormatTestFixtures.buildHeadTable()),
      ("hhea", SFNTFormatTestFixtures.buildHheaTable(numGlyphs: 2)),
      ("hmtx", SFNTFormatTestFixtures.buildHmtxTable(advances: [600, 600])),
      ("loca", [0, 0, 0, 0, 0, 0]),
      ("maxp", SFNTFormatTestFixtures.buildMaxpTable(numGlyphs: 2, cffVersion: false)),
    ]
    tables.append(contentsOf: extraTables)
    return SFNTFormatTestFixtures.buildSFNT(signature: 0x0001_0000, tables: tables)
  }
}
