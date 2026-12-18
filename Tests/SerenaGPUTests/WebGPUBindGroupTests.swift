import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@Suite("WebGPU bind groups", .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired))
struct WebGPUBindGroupTests {
  @Test("Recorded draws retain their own image and glyph pages with both bind group layouts")
  func atlasChanges() throws {
    let gpu = try SerenaGPUBackend(
      width: 128, height: 48, executionMode: .hardwareOnly, backendPreference: .wgpu)
    var reference = SerenaRefBackend(width: 128, height: 48, clearColor: .zero)
    for page in 0..<2 {
      let image = HardwareTestEnv.makeTestImage(width: 8, height: 8, seed: UInt8(page * 128))
      let glyph = HardwareTestEnv.makeTestGlyphPage(
        width: 32, height: 32, radius: page == 0 ? 4 : 7)
      #expect(gpu.registerImage(image) == reference.registerImage(image))
      #expect(gpu.registerGlyphPage(glyph) == reference.registerGlyphPage(glyph))
    }

    // Reuse the same inline storage across draws before the command buffer is submitted.
    var scene: [GPUInstance] = []
    for (column, page) in [0, 1, 0].enumerated() {
      let x = Float(column * 32)
      scene.append(
        .image(
          rect: SIMD4(x, 0, 16, 16), uv: SIMD4(0, 0, 8, 8), pageIndex: page, nearest: true))
      scene.append(
        GPUInstance(
          rect: SIMD4(x, 20, 20, 20), fill: Color.white.simd,
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(page), 1),
          uv: SIMD4(4, 4, 0, 0)))
    }

    let globals = GlobalsUniform(viewport: SIMD2(128, 48))
    let classic = try gpu.submitAndVerifyParity(
      against: &reference, globals: globals, instances: scene.span, channelTolerance: 2)
    #expect(gpu.shaderVariantState.activeVariant == .classic)
    #expect(gpu.lastSubmitTimings.drawCallCount >= 3)
    #expect(classic.mismatchedPixels == 0)

    let (outlines, square, _) = HardwareTestEnv.makeOutlineStore()
    gpu.outlineStore = outlines
    reference.outlineStore = outlines
    scene.append(
      GPUInstance(
        rect: SIMD4(96, 0, 32, 32), radii: SIMD4(100, 28, 2, 1), fill: Color.white.simd,
        border: SIMD4(Float(square), 0, 0, 0),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1)))
    let windfoil = try gpu.submitAndVerifyParity(
      against: &reference, globals: globals, instances: scene.span, channelTolerance: 2)
    #expect(gpu.shaderVariantState.activeVariant == .windfoil)
    #expect(gpu.lastSubmitTimings.drawCallCount >= 3)
    #expect(windfoil.mismatchedPixels == 0)
  }
}
