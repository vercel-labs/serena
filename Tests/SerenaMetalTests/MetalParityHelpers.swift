import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

internal enum MetalTestEnv {
  static var isMetalCompiledIn: Bool {
    #if SerenaMetal && (os(macOS) || os(iOS))
      true
    #else
      false
    #endif
  }

  static var isMetalAvailableOrRequired: Bool {
    guard isMetalCompiledIn else { return false }
    return GPUTestEnvironment.requiresGPU || MetalContext.isSupported
  }
}

internal enum MetalParityHelpers {
  static func retainedIDs(from planner: borrowing LayerPlanner) -> Set<UInt64> {
    var ids: Set<UInt64> = []
    for target in planner.active {
      if let t = target { ids.insert(t.id) }
    }
    for target in planner.retained {
      ids.insert(target.id)
    }
    return ids
  }

  static func makeTestImage(width: Int, height: Int, seed: UInt8 = 0) -> RGBA8Framebuffer {
    var fb = RGBA8Framebuffer(width: width, height: height)
    for y in 0..<height {
      for x in 0..<width {
        let r = UInt8((((x * 255) / max(width - 1, 1)) + Int(seed)) & 0xFF)
        let g = UInt8((y * 255) / max(height - 1, 1))
        let b: UInt8 = ((x / 4 + y / 4) % 2 == 0) ? 220 : 40
        let a: UInt8 = (x == 0 && y == 0) ? 180 : 255
        fb.setPixel(x: x, y: y, RGBA8Pixel(r: r, g: g, b: b, a: a))
      }
    }
    return fb
  }

  static func makeTestGlyphPage(width: Int, height: Int, radius: Float = 6.5) -> GlyphPage {
    var bytes = [UInt8](repeating: 0, count: width * height)
    for y in 4..<min(24, height) {
      for x in 4..<min(24, width) {
        let dx = Float(x) - 13.5
        let dy = Float(y) - 13.5
        let dist = (dx * dx + dy * dy).squareRoot()
        let ring = abs(dist - radius)
        let cov = min(max(1.0 - (ring - 1.5), 0.0), 1.0)
        bytes[y * width + x] = UInt8((cov * 255.0).rounded())
      }
    }
    return GlyphPage(width: width, height: height, bytes: bytes)
  }

  static func makeLCDGlyphPage(width: Int, height: Int) -> GlyphPage {
    var bytes = [UInt8](repeating: 0, count: width * height)
    for y in 2..<min(14, height) {
      for px in 2..<min(10, width / 3) {
        let base = y * width + px * 3
        bytes[base] = 240
        bytes[base + 1] = 140
        bytes[base + 2] = 40
      }
    }
    return GlyphPage(width: width, height: height, bytes: bytes)
  }

  static func makeOutlineStore() -> (WindfoilOutlineStore, Int, Int) {
    var outlines = WindfoilOutlineStore()
    let squareRec = outlines.register([
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(6, 0), p2: SIMD2(12, 0)),
      QuadraticOutlinePiece(p0: SIMD2(12, 0), p1: SIMD2(12, 6), p2: SIMD2(12, 12)),
      QuadraticOutlinePiece(p0: SIMD2(12, 12), p1: SIMD2(6, 12), p2: SIMD2(0, 12)),
      QuadraticOutlinePiece(p0: SIMD2(0, 12), p1: SIMD2(0, 6), p2: SIMD2(0, 0)),
    ])
    let curvedRec = outlines.register([
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(8, -2), p2: SIMD2(16, 0)),
      QuadraticOutlinePiece(p0: SIMD2(16, 0), p1: SIMD2(18, 8), p2: SIMD2(16, 16)),
      QuadraticOutlinePiece(p0: SIMD2(16, 16), p1: SIMD2(8, 18), p2: SIMD2(0, 16)),
      QuadraticOutlinePiece(p0: SIMD2(0, 16), p1: SIMD2(-2, 8), p2: SIMD2(0, 0)),
    ])
    return (outlines, squareRec, curvedRec)
  }

  static func packSingleSquareOutlineWords() -> [UInt32] {
    let pieces = [
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(6, 0), p2: SIMD2(12, 0)),
      QuadraticOutlinePiece(p0: SIMD2(12, 0), p1: SIMD2(12, 6), p2: SIMD2(12, 12)),
      QuadraticOutlinePiece(p0: SIMD2(12, 12), p1: SIMD2(6, 12), p2: SIMD2(0, 12)),
      QuadraticOutlinePiece(p0: SIMD2(0, 12), p1: SIMD2(0, 6), p2: SIMD2(0, 0)),
    ]
    var texels: [SIMD4<UInt32>] = [
      .zero,
      SIMD4(2, 1, 0, 0),
      SIMD4(3, UInt32(pieces.count), 0, 0),
    ]
    for p in pieces {
      let rightEdge = max(p.p0.x, max(p.p1.x, p.p2.x))
      texels.append(
        SIMD4(p.p0.x.bitPattern, p.p0.y.bitPattern, p.p1.x.bitPattern, p.p1.y.bitPattern))
      texels.append(SIMD4(p.p2.x.bitPattern, p.p2.y.bitPattern, 0, rightEdge.bitPattern))
    }
    var words: [UInt32] = []
    words.reserveCapacity(texels.count * 4)
    for t in texels {
      words.append(contentsOf: [t.x, t.y, t.z, t.w])
    }
    return words
  }
}

@Suite("SerenaMetal Pure-Swift ABI & Planning Helpers")
struct MetalPureSwiftUnitTests {
  @Test("MSL uniform struct layouts match Metal static_assert sizes (64B and 2080B)")
  func uniformStructABISizes() {
    #expect(MemoryLayout<MetalBackdropLevelUniform>.size == 64)
    #expect(MemoryLayout<MetalBackdropLevelUniform>.stride == 64)
    #expect(MemoryLayout<MetalLayerBlurUniforms>.size == 2_080)
    #expect(MemoryLayout<MetalLayerBlurUniforms>.stride == 2_080)
  }

  @Test("DamagePlanner culls disjoint primitives and preserves layer subtrees atomically")
  func damageCullerBehavior() {
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(rect: SIMD4(10, 10, 20, 20), fill: .white),
      GPUInstance.layerBegin(rect: SIMD4(150, 150, 30, 30), opacity: 0.5),
      GPUInstance.roundedRect(rect: SIMD4(150, 150, 30, 30), fill: .white),
      GPUInstance.layerEnd(),
    ]
    let rects = [
      PixelRect(x0: 0, y0: 0, x1: 40, y1: 40),
      PixelRect(x0: 140, y0: 140, x1: 190, y1: 190),
    ]
    let culled = DamagePlanner.cullInstances(
      instances: instances.span, to: rects, viewport: SIMD2(200, 200)
    )
    #expect(culled[0] == [0..<1])
    #expect(culled[1] == [1..<4])
  }

  @Test("Gaussian tap builder conserves unit energy across small and large sigmas")
  func gaussianTapEnergyConservation() {
    for sigma: Float in [0.5, 4.0, 40.0, 120.0, .nan] {
      let (taps, count) = MetalRenderer.buildGaussianTaps(sigma: sigma)
      #expect(count >= 2 && count <= 128)
      var total = taps[0].y
      for k in 1..<count {
        total += 2.0 * taps[k].y
      }
      #expect(abs(total - 1.0) < 1e-4, "Gaussian energy drifted for sigma=\(sigma): \(total)")
    }
  }

  @Test(
    "MetalRenderer throws unavailable when SerenaMetal trait is disabled",
    .enabled(if: !MetalTestEnv.isMetalCompiledIn)
  )
  func disabledTraitRendererFallback() {
    #expect(throws: SerenaGPUError.self) {
      _ = try MetalRenderer()
    }
  }
}
