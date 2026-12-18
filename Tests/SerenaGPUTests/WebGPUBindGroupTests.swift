import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaGPU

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

  @Test("Frame storage releases its device and sheds excess capacity", arguments: [false, true])
  func storageLifetime(oversized: Bool) throws {
    var groups = FrameBindGroups()
    weak var owner: WebGPUContext?
    let count = oversized ? FrameBindGroups.retentionLimit + 1 : 4
    do {
      let gpu = try SerenaGPUBackend(
        width: 16, height: 16, executionMode: .hardwareOnly, backendPreference: .wgpu)
      guard case .webGPU(let renderer) = gpu.hardwareRenderer else {
        Issue.record("Expected WebGPU")
        return
      }
      owner = renderer.context
      let slice = try renderer.uniformArena.write(SIMD4<Float>.zero)
      for _ in 0..<count {
        let group = try renderer.pipelines.makeClearColorBindGroup(clearSlice: slice)
        let handle = group.bindGroup
        let stored = groups.store(group)
        #expect(handle == stored)
      }
    }
    #expect(owner != nil)
    #expect(groups.count == count)
    let capacity = groups.capacity
    #expect(capacity >= count)
    groups.endFrame()
    #expect(owner == nil)
    #expect(groups.count == 0)
    #expect(groups.capacity == (oversized ? 0 : capacity))
  }

  @Test("A failed present pipeline releases all groups before the next frame")
  func pipelineFailure() throws {
    let gpu = try SerenaGPUBackend(
      width: 16, height: 16, executionMode: .hardwareOnly, backendPreference: .wgpu)
    guard case .webGPU(let renderer) = gpu.hardwareRenderer else {
      Issue.record("Expected WebGPU")
      return
    }
    renderer.validateSwapchainFrames = true
    let target = try renderer.resources.ensureReadbackResources(width: 16, height: 16).0
    let globals = GlobalsUniform(viewport: SIMD2(16, 16))
    let scene = [GPUInstance.roundedRect(rect: SIMD4(0, 0, 8, 8), fill: .white)]
    var planner = LayerPlanner()
    let plan = planner.plan(instances: scene.span, viewport: globals.viewport)
    func present(invalid: Bool) throws {
      // The floating-point blit shader cannot target the integer outline format. Validation
      // fails after both the primitive and the final blit bind groups have been recorded.
      let format = invalid ? renderer.resources.dummyOutlineTexture.format : target.format
      try renderer.renderToTextureView(
        destinationView: target.view, destinationFormat: format, width: 16, height: 16,
        clearColor: .zero, globals: globals, instances: scene.span, layerPlan: plan,
        retainedLayerIDs: [], keptDraw: .whole(reason: .firstFrame), variant: .classic,
        pinnedEnabled: true)
    }
    do {
      try present(invalid: true)
      Issue.record("Expected presentation pipeline validation failure")
    } catch SerenaGPUError.deviceError(let message) {
      #expect(message.contains("serena.pipe.present.blit"))
    }
    #expect(renderer.frameBindGroups.count == 0)
    let capacity = renderer.frameBindGroups.capacity
    #expect(capacity >= 2)
    try present(invalid: false)
    #expect(renderer.frameBindGroups.count == 0)
    #expect(renderer.frameBindGroups.capacity == capacity)
    try gpu.submit(globals: globals, instances: scene.span)
    #expect(renderer.frameBindGroups.count == 0)
    #expect(renderer.frameBindGroups.capacity == capacity)
  }
}
