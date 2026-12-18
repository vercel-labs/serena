import Synchronization
import Testing

@testable import SerenaText

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

@Suite("Geist variation and feature parity")
struct RichTextAndVariableFontSpikeTests {
  private func url(_ family: String) -> URL {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<4 { root.deleteLastPathComponent() }
    return root.appendingPathComponent("Examples/SerenaHubReference/Geist/\(family)[wght].ttf")
  }

  private func face(_ family: String) throws -> SFNTFontFace {
    try SFNTParser.parse(Array(Data(contentsOf: url(family))))
  }

  @Test("Upright and italic outlines and metrics at four design coordinates")
  func variableFonts() throws {
    for (name, style) in [("Geist", FontStyle.normal), ("Geist-Italic", .italic)] {
      let font = try face(name)
      #expect(font.fontStyle == style)
      #expect(font.variationAxes.contains { $0.tag == .weight })
      var widths: Set<[Float]> = []
      var outlines: [GlyphOutline] = []
      for weight: Float in [400, 450, 600, 700] {
        let instance = font.instantiated(coords: [.init(tag: .weight, value: weight)])
        let advances = "WMaeg".unicodeScalars.map {
          instance.advanceWidth(for: instance.glyphID(for: $0))
        }
        widths.insert(advances)
        let outline = try #require(instance.outline(for: instance.glyphID(for: "a")))
        #expect(!outline.isEmpty)
        #expect(!outlines.contains(outline))
        outlines.append(outline)
      }
      #expect(widths.count == 4)
    }
    #expect(BundledFonts.interRegular.glyphID(for: "a") != 0)
  }

  @Test("Swift and HarfBuzz select identical Geist substitutions and advances")
  func features() throws {
    let backend = try #require(
      TextSystem.defaultShaperBackend(environmentShaper: "harfbuzz") as? HarfBuzzShaperBackend
    )
    let request = ShapingRunRequest(
      text: "a -> b != 0123456789", fontSize: 16,
      fontFeatures: ["liga": 0, "calt": 0, "tnum": 1]
    )
    for name in ["Geist", "Geist-Italic", "GeistMono"] {
      let font = try face(name)
      let pure = PureSwiftShaperBackend().shapeRun(request, face: font)
      #expect(pure.count == request.text.count)
      let digits = pure.suffix(10).map(\.xAdvance)
      if name == "Geist" {
        #expect(Set(digits).count == 1)
        let unconstrained = ShapingRunRequest(text: request.text, fontSize: 16)
        let plain = PureSwiftShaperBackend().shapeRun(unconstrained, face: font)
        #expect(pure.suffix(10).map(\.glyphID) != plain.suffix(10).map(\.glyphID))
      }
      guard backend.isHarfBuzzActive else { continue }
      #expect(backend.canShape(face: font))
      let bytes = try #require(font.rawFontBytes)
      let output = backend.loader.shape(
        text: request.text, fontSpan: bytes.span, faceIndex: 0, direction: .ltr,
        cacheKey: font.faceID, variations: [], features: request.fontFeatures)
      #expect(output?.map(\.glyphID) == pure.map(\.glyphID))
      let native = backend.shapeRun(request, face: font)
      #expect(native.map(\.glyphID) == pure.map(\.glyphID), "\(name)")
      #expect(native.map(\.xAdvance) == pure.map(\.xAdvance), "\(name)")
      for weight: Float in [450, 600, 700] {
        let instance = font.instantiated(coords: [.init(tag: .weight, value: weight)])
        let swift = PureSwiftShaperBackend().shapeRun(request, face: instance)
        let hb = backend.shapeRun(request, face: instance)
        #expect(hb.map(\.glyphID) == swift.map(\.glyphID), "\(name) \(weight)")
        #expect(hb.map(\.xAdvance) == swift.map(\.xAdvance), "\(name) \(weight)")
      }
    }
  }

  #if !os(WASI)
    @Test(
      "Live registrations reach existing layouts, new text systems and off-thread measurements"
    )
    func registry() async throws {
      // Font registrations persist for the life of the process and invalidate every live host.
      try await #require(processExitsWith: .success) {
        try await Self().verifyRegistry()
      }
    }

    private func verifyRegistry() async throws {
      var existing = TextSystem(fontResolutionPolicy: .asyncNonBlocking)
      let phrase = "A sample"
      let alias = "Serena Geist Spike"
      let style = TextStyle(fontFamily: alias, weight: .medium)
      let measurer = TextMeasurer()
      let original = existing.layout(text: phrase, style: style)
      let unregistered = measurer.measure(phrase, style: style)
      let generation = FontRegistry.generation
      final class Signal: Sendable { let notified = Atomic<Bool>(false) }
      let signal = Signal()
      let observer = FontRegistry.observe {
        signal.notified.store(FontRegistry.generation > generation, ordering: .releasing)
      }
      defer { withExtendedLifetime(observer) {} }
      let data = try Data(contentsOf: url("Geist"))
      #expect(try FontRegistry.register(data: data, name: alias) == alias)
      let notified = signal.notified.load(ordering: .acquiring)
      #expect(notified)
      #expect(FontRegistry.generation > generation)
      let registered = existing.layout(text: phrase, style: style)
      #expect(registered.width != original.width)
      let late = await Task.detached { measurer.measure(phrase, style: style) }.value
      #expect(late.width != unregistered.width)
      #expect(late.width == registered.width)
      let family = try FontRegistry.register(url: url("Geist-Italic"))
      var fresh = TextSystem(fontResolutionPolicy: .asyncNonBlocking)
      let italic = TextStyle(fontFamily: family, style: .italic)
      #expect(fresh.resolveFont(for: italic).fontStyle == .italic)
      #expect(fresh.layout(text: phrase, style: style).width == registered.width)
      #expect(fresh.drainPendingSystemFontLoads().isEmpty)
      #expect(throws: (any Error).self) { try FontRegistry.register(data: Data([1, 2, 3])) }
    }
  #endif
}
