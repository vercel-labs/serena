import SerenaCore
import SerenaRender
import Synchronization
import Testing

@testable import SerenaGPU

@Suite("External image binding, transfer functions and residency")
struct ExternalTextureTests {
  private let registry = ExternalTextureRegistry.shared
  private let globals = GlobalsUniform(viewport: SIMD2(16, 16))
  private let rect = SIMD4<Float>(0, 0, 16, 16)

  private func quad(_ id: ExternalTextureID, _ descriptor: ExternalTextureDescriptor)
    -> GPUInstance
  {
    var image = GPUInstance.image(
      rect: rect, uv: SIMD4(0, 0, Float(descriptor.width), Float(descriptor.height)),
      pageIndex: 0, clip: SIMD4(0, 0, 10, 16))
    image.bindExternalTexture(id, flags: descriptor.imageFlags)
    return image
  }

  @Test("Registration rejects invalid dimensions and closes idempotently")
  func registration() throws {
    for width in [Int.min, 0, Int.max] {
      #expect(throws: ExternalTextureError.invalidDimensions) {
        try registry.register(
          descriptor: .init(width: width, height: 8, pixelFormat: .rgba16Float),
          fallback: { nil })
      }
    }
    let d = ExternalTextureDescriptor(width: 1, height: 1, pixelFormat: .rgba8Unorm)
    let id = try registry.register(descriptor: d, fallback: { .init(width: 0, height: 1) })
    #expect(registry.descriptor(for: id) == d)
    #expect(registry.texture(id)?.fallbackFrame() == nil)
    registry.unregister(id: id)
    registry.unregister(id: id)
    #expect(registry.descriptor(for: id) == nil)
  }

  @Test("External quads break atlas batches and invalidate all cached parents")
  func batches() throws {
    let d = ExternalTextureDescriptor(width: 1, height: 1, pixelFormat: .bgra8Unorm)
    let id = try registry.register(descriptor: d, fallback: { nil })
    defer { registry.unregister(id: id) }
    let atlas = GPUInstance.image(rect: rect, uv: rect, pageIndex: 2)
    let scene = [atlas, quad(id, d), quad(id, d), atlas]
    var externalDraws: [Range<Int>] = []
    PinnedSpanPlanner.forEachDraw(instances: scene.span, range: 1..<2) { draw, kind in
      #expect(kind == nil)
      externalDraws.append(draw)
    }
    #expect(externalDraws == [1..<2])
    var composites: [GPUInstance] = []
    let layers = try GPUPreparedLayers<Int>(
      instances: scene.span, composites: &composites, layerPlan: .empty, maxDim: 64
    ) { _, _, _ in (0, true) }
    var order: [Int] = []
    try layers.encodeActivePass(range: scene.indices, instances: scene, effects: []) { step in
      switch step {
      case .primitives(let range, _, let image):
        #expect(range.count == 1)
        order.append(image)
      case .external(let index, let binding):
        #expect(binding == id)
        order.append(-index)
      default: Issue.record("Unexpected composite")
      }
    }
    #expect(order == [2, -1, -2, 2])
    var planner = LayerPlanner()
    let nested: [GPUInstance] = [
      .layerBegin(rect: rect, opacity: 0.5, cacheKey: .init(nodeID: 12, signature: 6)),
      .layerBegin(rect: rect, opacity: 0.5, cacheKey: .init(nodeID: 13, signature: 1)),
      quad(id, d), .layerEnd(), .layerEnd(),
    ]
    for _ in 0..<2 {
      let plan = planner.plan(instances: nested.span, viewport: globals.viewport) { _, _ in true }
      #expect(plan.scopes.allSatisfy { !$0.isCached })
    }
  }

  @Test("CPU fallback samples once per ID and honors clips, alpha and color space")
  func fallback() throws {
    let reference = SerenaGPUBackend(
      width: 16, height: 16, clearColor: SIMD4(0, 0, 0, 1), preferNativeWebGPU: false)
    let hardware = try? SerenaGPUBackend(
      width: 16, height: 16, clearColor: SIMD4(0, 0, 0, 1), executionMode: .hardwareOnly)
    for format: ExternalTextureDescriptor.PixelFormat in [
      .bgra8Unorm, .rgba8Unorm, .bgra8UnormSRGB, .rgba8UnormSRGB, .rgba16Float,
    ] {
      for alpha: ExternalTextureDescriptor.AlphaMode in [.straight, .premultiplied] {
        for space: ExternalTextureDescriptor.ColorSpace in [.srgb, .linear] {
          let d = ExternalTextureDescriptor(
            width: 1, height: 1, pixelFormat: format, alphaMode: alpha, colorSpace: space)
          let calls = Mutex<Int>(0)
          let id = try registry.register(descriptor: d) {
            calls.withLock { $0 += 1 }
            return RGBA8Framebuffer(
              width: 1, height: 1, bytes: [alpha == .straight ? 128 : 64, 0, 0, 128])
          }
          defer { registry.unregister(id: id) }
          var second = quad(id, d)
          second.rect.x = 12
          let scene = [quad(id, d), second]
          try reference.submit(globals: globals, instances: scene.span)
          #expect(calls.withLock { $0 } == 1)
          let expected: Int = space == .srgb ? 93 : 137
          let actual = reference.framebuffer.pixel(x: 4, y: 4)
          #expect(abs(Int(actual.r) - expected) <= 1)
          #expect(reference.framebuffer.pixel(x: 11, y: 4) == .black)
          if let hardware {
            try hardware.submit(globals: globals, instances: scene.span)
            let result = hardware.framebuffer.pixel(x: 4, y: 4)
            #expect(abs(Int(result.r) - expected) <= 2)
            #expect(hardware.framebuffer.pixel(x: 11, y: 4) == .black)
            #expect(calls.withLock { $0 } == 2)
          }
        }
      }
    }
  }

  @Test("An unavailable image is resolved once per frame and never displays stale contents")
  func missingFrames() throws {
    try verifyMissingFrames(SerenaGPUBackend(width: 16, height: 16, preferNativeWebGPU: false))
    if HardwareTestEnv.isHardwareAvailableOrRequired {
      try verifyMissingFrames(
        SerenaGPUBackend(width: 16, height: 16, executionMode: .hardwareOnly))
    }
  }

  private func verifyMissingFrames(_ backend: SerenaGPUBackend) throws {
    let d = ExternalTextureDescriptor(width: 2, height: 2, pixelFormat: .rgba8Unorm)
    let calls = Mutex<Int>(0)
    let id = try registry.register(descriptor: d) {
      let count = calls.withLock { counter in
        counter += 1
        return counter
      }
      if count == 1 { return nil }
      if count == 3 { return .init(width: 1, height: 2, clear: .white) }
      return .init(width: 2, height: 2, clear: .white)
    }
    defer { registry.unregister(id: id) }
    var left = quad(id, d)
    left.clip.z = 8
    var right = quad(id, d)
    right.clip = SIMD4(8, 0, 16, 16)
    let scene = [left, right]
    for frame in 1...4 {
      registry.publish(id: id)
      try backend.submit(globals: globals, instances: scene.span)
      let expected: RGBA8Pixel = frame.isMultiple(of: 2) ? .white : .clear
      #expect(backend.framebuffer.pixel(x: 4, y: 4) == expected)
      #expect(backend.framebuffer.pixel(x: 12, y: 4) == expected)
      #expect(calls.withLock { $0 } == frame)
    }
  }

  @Test(
    "An oversized fallback leaves sibling pixels intact",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired))
  func oversizedFallback() throws {
    let gpu = try SerenaGPUBackend(width: 16, height: 16, executionMode: .hardwareOnly)
    guard gpu.adapterInfo.maxTextureDimension2D < 32_768 else { return }
    let d = ExternalTextureDescriptor(width: 32_768, height: 1, pixelFormat: .rgba8Unorm)
    let calls = Atomic<Int>(0)
    let id = try registry.register(descriptor: d) {
      _ = calls.wrappingAdd(1, ordering: .relaxed)
      return .init(width: d.width, height: d.height, clear: .white)
    }
    defer { registry.unregister(id: id) }
    let scene: [GPUInstance] = [
      quad(id, d), .roundedRect(rect: SIMD4(10, 0, 6, 16), fill: .white),
    ]
    try gpu.submit(globals: globals, instances: scene.span)
    #expect(calls.load(ordering: .relaxed) == 0)
    #expect(gpu.framebuffer.pixel(x: 4, y: 4) == .clear)
    #expect(gpu.framebuffer.pixel(x: 12, y: 4) == .white)
  }

  @Test(.enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired))
  func webGPU() throws {
    let gpu = try SerenaGPUBackend(
      width: 16, height: 16, executionMode: .hardwareOnly, backendPreference: .wgpu)
    let owner = try #require(gpu.gpuResourceOwnerID)
    let d = ExternalTextureDescriptor(width: 1, height: 1, pixelFormat: .bgra8Unorm)
    let producer = Mutex<ExternalWebGPUTextureHandle?>(nil)
    let id = try registry.register(
      descriptor: d,
      webGPU: { device in
        #expect(device.deviceAddress != 0 && device.queueAddress != 0)
        guard let created = try? device.makeTexture() else { return nil }
        let texture = withExtendedLifetime(created) {
          try? unsafe device.importTexture(retaining: created.textureAddress)
        }
        try? texture?.writeTexture(bytes: [0, 0, 255, 255])
        producer.withLock { $0 = texture }
        return texture
      })
    defer { registry.unregister(id: id) }
    let scene = [quad(id, d)]
    try gpu.submit(globals: globals, instances: scene.span)
    #expect(gpu.framebuffer.pixel(x: 2, y: 2).r == 255)
    try producer.withLock { handle in
      let image = try #require(handle)
      #expect(image.textureAddress != 0 && image.viewAddress != 0)
      #expect(throws: ExternalTextureError.invalidUpload) { try image.writeTexture(bytes: []) }
      try image.writeTexture(bytes: [255, 0, 0, 255])
      handle = nil
    }
    registry.publish(id: id)
    try gpu.submit(globals: globals, instances: scene.span)
    #expect(gpu.framebuffer.pixel(x: 2, y: 2).b == 255)
    #expect(!gpu.lastFramePlan.skippedRedraw)
    registry.unregister(id: id)
    try gpu.submit(globals: globals, instances: scene.span)
    #expect(gpu.framebuffer.pixel(x: 2, y: 2) == .clear)
    gpu.closeGPUResources()
    #expect(MemoryRegistry.shared.snapshot().gpuOwners[owner] == nil)
  }
}
