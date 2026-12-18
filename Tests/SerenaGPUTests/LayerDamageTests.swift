import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@Suite("Retained framebuffer layer membership")
struct LayerDamageTests {
  @Test("Software fallback")
  func software() throws {
    try verify(.reference)
  }

  @Test("WebGPU", .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired))
  func webGPU() throws {
    try verify(.wgpu)
  }

  @Test("Metal", .enabled(if: SerenaGPUMetalBridgeTests.isSerenaMetalAvailableOrRequired))
  func metal() throws {
    try verify(.metal)
  }

  private func verify(_ backend: GPUBackendPreference) throws {
    let renderer = try SerenaGPUBackend(
      width: 64, height: 32,
      executionMode: backend == .reference ? .referenceOnly : .hardwareOnly,
      backendPreference: backend)
    let layer = GPUInstance.layerBegin(rect: SIMD4(0, 0, 64, 32), opacity: 0.5)
    let left = GPUInstance.roundedRect(rect: SIMD4(4, 4, 16, 16), fill: .white)
    let right = GPUInstance.roundedRect(rect: SIMD4(36, 4, 16, 16), fill: .white)
    let hidden = GPUInstance.roundedRect(rect: SIMD4(128, 4, 16, 16), fill: .white)
    // Only offscreen geometry and the end marker move. The right quad changes opacity.
    let outside = [layer, left, .layerEnd(), right, hidden]
    let inside = [layer, left, hidden, right, .layerEnd()]
    try check(renderer, frames: [outside, inside, outside], x: 44, alpha: [255, 128, 255])

    // A destination-in mask can erase the left quad even when its own bounds miss it.
    for mask in [hidden, right] {
      let normal = GPUInstance.layerBegin(rect: mask.rect)
      let dstIn = GPUInstance.layerBegin(rect: mask.rect, blendMode: .destinationIn)
      let plain = [layer, left, right, normal, mask, .layerEnd(), .layerEnd()]
      let masked = [layer, left, right, dstIn, mask, .layerEnd(), .layerEnd()]
      try check(renderer, frames: [plain, masked, plain], x: 12, alpha: [128, 0, 128])
    }
  }

  private func check(
    _ renderer: SerenaGPUBackend, frames: [[GPUInstance]], x: Int, alpha: [Int]
  ) throws {
    let globals = GlobalsUniform(viewport: SIMD2(64, 32))
    for (index, frame) in frames.enumerated() {
      var reference = SerenaRefBackend(width: 64, height: 32, clearColor: .zero)
      let diff = try renderer.submitAndVerifyParity(
        against: &reference, globals: globals, instances: frame.span, channelTolerance: 1)
      #expect(!renderer.lastSubmitTimings.wasSkipped)
      #expect(diff.mismatchedPixels == 0)
      let actual = renderer.framebuffer.pixel(x: x, y: 12).a
      #expect(abs(Int(actual) - alpha[index]) <= 1)
      try renderer.submit(globals: globals, instances: frame.span)
      #expect(renderer.lastSubmitTimings.wasSkipped)
    }
  }
}
