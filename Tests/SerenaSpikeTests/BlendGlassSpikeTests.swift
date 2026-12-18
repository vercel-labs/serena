import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import SerenaUI
import Testing

@testable import SerenaRuntime

@Suite("Premultiplied layer composites, alpha shadows and glass unions")
struct BlendGlassSpikeTests {
  @RenderActor
  private func compare(
    width: Int, height: Int, instances: Span<GPUInstance>, effects: EffectFrame
  ) throws -> RGBA8Framebuffer {
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    var reference = SerenaRefBackend(width: width, height: height)
    reference.submit(globals: globals, instances: instances, effects: effects)
    let frame = reference.framebuffer
    var preferences: [GPUBackendPreference] = [.wgpu]
    #if os(macOS) && SerenaMetal
      preferences.append(.metal)
    #endif
    for preference in preferences {
      let backend: SerenaGPUBackend
      do {
        backend = try SerenaGPUBackend(
          width: width, height: height, clearColor: .zero,
          executionMode: .hardwareOnly, backendPreference: preference)
      } catch {
        if GPUTestEnvironment.requiresGPU { throw error }
        continue
      }
      defer { backend.closeGPUResources() }
      #expect(backend.isUsingHardwareGPU)
      try backend.submit(globals: globals, instances: instances, effects: effects)
      let rendered = try backend.captureFramebuffer()
      let diff = PixelDiff.compare(frame, rendered, channelTolerance: 2)
      #expect(diff.maxChannelDelta <= 2, "\(preference) max channel delta \(diff.maxChannelDelta)")
    }
    return frame
  }

  @Test("Half-transparent destination, avatar knockout and nested group isolation")
  @RenderActor
  func modes() throws {
    let backdrop = Color(red: 1, green: 0, blue: 0, alpha: 0.5)
    let blue = Color(red: 0, green: 0, blue: 1, alpha: 0.25)
    let instances: [GPUInstance] = [
      .layerBegin(isolated: true),
      .roundedRect(rect: SIMD4(0, 0, 96, 32), fill: backdrop),
      .layerBegin(blendMode: .destinationOut),
      .roundedRect(rect: SIMD4(4, 4, 24, 24), radius: 12, fill: .white),
      .layerEnd(),
      .roundedRect(rect: SIMD4(8, 8, 16, 16), radius: 8, fill: blue),
      .layerBegin(opacity: 0.5, blendMode: .destinationOut),
      .roundedRect(rect: SIMD4(32, 0, 16, 32), fill: .white),
      .layerEnd(),
      .layerBegin(blendMode: .plusLighter),
      .roundedRect(rect: SIMD4(48, 0, 16, 32), fill: blue),
      .layerEnd(),
      .layerBegin(brightness: 0.25),
      .roundedRect(rect: SIMD4(64, 0, 16, 32), fill: .black),
      .layerEnd(),
      .layerBegin(blendMode: .destinationIn),
      .roundedRect(rect: SIMD4(0, 0, 80, 32), fill: .white),
      .layerEnd(),
      .layerEnd(),
    ]
    let frame = try compare(width: 96, height: 32, instances: instances.span, effects: [])
    #expect(frame.pixel(x: 16, y: 5) == .clear)
    #expect(frame.pixel(x: 16, y: 16).a == 64)
    #expect(frame.pixel(x: 38, y: 16).a == 64)
    #expect(abs(Int(frame.pixel(x: 52, y: 16).a) - 191) <= 1)
    #expect(frame.pixel(x: 70, y: 16).r == 137)
    #expect(frame.pixel(x: 90, y: 16) == .clear)
  }

  @RenderActor
  private func compareScene(
    _ pipeline: RenderPipeline, width: Int, height: Int
  ) throws -> RGBA8Framebuffer {
    func replay(_ instances: borrowing UniqueArray<GPUInstance>) throws -> RGBA8Framebuffer {
      try compare(
        width: width, height: height, instances: instances.span, effects: pipeline.encoder.effects)
    }
    return try replay(pipeline.encoder.instanceBuffer)
  }

  @Test("Eight glass siblings and a metaball backdrop each use one arena slice")
  @AppActor
  func glass() async throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let scene = VStack(spacing: 0) {
      GlassEffectContainer(spacing: 8) {
        HStack(spacing: 4) {
          ForEach(0..<8, id: \.self) { index in
            Box().frame(width: 20, height: 20)
              .glassEffect(
                .regular.tint(index < 4 ? .red : .blue),
                in: RoundedRectangle(cornerRadius: 10), border: false, shadow: false
              )
          }
        }
      }
      MetaballBackdrop(
        bubbles: [
          .init(center: SIMD2(12, 12), radius: 10),
          .init(center: SIMD2(36, 12), radius: 10),
        ], color: .white, smoothing: 16
      ).frame(width: 188, height: 24)
    }
    let host = await SerenaAppHost.start(root: scene, width: 188, height: 44, transparent: true)
    try await host.commitAndRender(at: 0)
    let payloads = await host.pipeline.lastEffectPayloads
    try #require(payloads.count == 2)
    #expect(payloads[0].kind == .liquidGlass)
    #expect(payloads[0].shadowColor == .zero && payloads[0].color1 == .zero)
    #expect(payloads[0].arenaCount == 24)
    #expect(payloads[1].kind == .metaball)
    #expect(payloads[1].arenaCount == 6 && payloads[1].arenaOffset == 24)
    #expect(MemoryLayout<GPUEffectPayload>.stride == 256)
    let result = try await compareScene(host.pipeline, width: 188, height: 44)
    for i in 0..<7 { #expect(result.pixel(x: 22 + i * 24, y: 10).a > 0) }
    #expect(result.pixel(x: 10, y: 10).r > result.pixel(x: 10, y: 10).b)
    #expect(result.pixel(x: 178, y: 10).b > result.pixel(x: 178, y: 10).r)
    #expect(result.pixel(x: 24, y: 32) == .white)
    #expect(result.pixel(x: 24, y: 22) == .clear)
  }

  @Test("The ninth sibling starts another group and the parent backdrop remains visible")
  @AppActor
  func limitAndBackdrop() async throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let scene = ZStack {
      Box().frame(width: 180, height: 20).background(.blue)
      GlassEffectContainer(spacing: 8) {
        HStack(spacing: 0) {
          ForEach(0..<9, id: \.self) { _ in
            Box().frame(width: 20, height: 20)
              .glassEffect(
                .clear, in: RoundedRectangle(cornerRadius: 6),
                border: false, shadow: false)
          }
        }
      }
    }
    let host = await SerenaAppHost.start(root: scene, width: 180, height: 20, transparent: true)
    try await host.commitAndRender(at: 0)
    let payloads = await host.pipeline.lastEffectPayloads
    #expect(payloads.map(\.arenaCount) == [24, 0])
    let frame = try await compareScene(host.pipeline, width: 180, height: 20)
    for x in [10, 170] { #expect(frame.pixel(x: x, y: 10).b > 245) }
  }

  @Test("View modifiers erase only inside a fully opaque isolation group")
  @AppActor
  func isolation() async throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let scene = ZStack {
      Box().frame(width: 48, height: 48).background(.blue)
      ZStack {
        Box().frame(width: 48, height: 48).background(.red)
        Circle().fill(.white).frame(width: 24, height: 24).blendMode(.destinationOut)
      }.layerIsolation()
    }
    let host = await SerenaAppHost.start(root: scene, width: 48, height: 48, transparent: true)
    try await host.commitAndRender(at: 0)
    let result = try await compareScene(host.pipeline, width: 48, height: 48)
    #expect(result.pixel(x: 24, y: 24).b > result.pixel(x: 24, y: 24).r)
    #expect(result.pixel(x: 24, y: 24).a == 255)
    #expect(result.pixel(x: 2, y: 2).r > result.pixel(x: 2, y: 2).b)
  }

  @Test(
    "Path shadow follows alpha, offsets the blur and leaves its source sharp",
    arguments: [true, false])
  @AppActor
  func shadow(isolated: Bool) async throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let scene = Canvas { context, _ in
      let path = Path {
        $0.addLines([SIMD2(10, 10), SIMD2(54, 10), SIMD2(10, 54)])
        $0.closeSubpath()
      }
      context.fill(path, with: .color(.white))
    }
    .frame(width: 65, height: 65)
    .layerIsolation(isolated).shadow(color: .red, radius: 4, x: 8, y: 8)
    .brightness(-0.1).blendMode(.normal)
    let host = await SerenaAppHost.start(root: scene, width: 65, height: 65, transparent: true)
    try await host.commitAndRender(at: 0)
    let result = try await compareScene(host.pipeline, width: 65, height: 65)
    #expect(result.pixel(x: 15, y: 15).a == 255)
    #expect(result.pixel(x: 15, y: 15).r == 243)
    #expect(result.pixel(x: 34, y: 34).a > 128)
    #expect(result.pixel(x: 34, y: 34).g == 0)
    #expect(result.pixel(x: 57, y: 57) == .clear)
  }
}

extension BlendGlassSpikeTests {
  @Test("Plus-lighter saturates before destination-out and enclosing group opacity")
  @RenderActor
  func saturation() throws {
    let white = GPUInstance.roundedRect(rect: SIMD4(0, 0, 20, 20), fill: .white)
    let plus: [GPUInstance] = [white, .layerBegin(blendMode: .plusLighter), white, .layerEnd()]
    let erase: [GPUInstance] = [
      .layerBegin(opacity: 0.5, blendMode: .destinationOut), white, .layerEnd(),
    ]
    let grouped = [GPUInstance.layerBegin(opacity: 0.5)] + plus + [.layerEnd()]
    for scene in [plus + erase, grouped] {
      let frame = try compare(width: 20, height: 20, instances: scene.span, effects: [])
      let pixel = frame.pixel(x: 10, y: 10)
      #expect(pixel.a == 128)
      #expect(pixel.r == 188 && pixel.g == 188 && pixel.b == 188)
    }
  }

  @Test("Parent blur includes the offset alpha shadow of its child")
  @RenderActor
  func nestedShadow() throws {
    let instances: [GPUInstance] = [
      .layerBegin(blurSigma: 1),
      .layerBegin(shadow: LayerShadow(color: SIMD4(1, 0, 0, 1), sigma: 2, offset: SIMD2(18, 0))),
      .roundedRect(rect: SIMD4(20, 20, 10, 10), fill: .white),
      .layerEnd(), .layerEnd(),
    ]
    let frame = try compare(width: 72, height: 52, instances: instances.span, effects: [])
    let pixel = frame.pixel(x: 43, y: 25)
    #expect(pixel.r > 220 && pixel.g == 0 && pixel.a > 220)
  }

  @Test("Glass modifiers include the optical pass and keep the parent backdrop")
  @AppActor
  func glassModifiers() async throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let scene = ZStack {
      Box().frame(width: 180, height: 36).background(.blue)
      GlassEffectContainer(spacing: 8) {
        HStack(spacing: 0) {
          Box().frame(width: 36, height: 36)
            .glassEffect(.regular, border: false, shadow: false)
            .brightness(-1)
          Box().frame(width: 36, height: 36)
            .glassEffect(.clear, border: false, shadow: false)
            .brightness(-0.15)
          Box().frame(width: 36, height: 36)
            .glassEffect(.regular, border: false, shadow: false)
          Box().frame(width: 36, height: 36)
            .glassEffect(.clear, border: false, shadow: false)
          Box().frame(width: 36, height: 36)
            .glassEffect(.regular, border: false, shadow: false)
            .blendMode(.destinationOut)
        }
      }
    }
    let host = await SerenaAppHost.start(root: scene, width: 180, height: 36, transparent: true)
    try await host.commitAndRender(at: 0)
    let payloads = await host.pipeline.lastEffectPayloads
    #expect(payloads.map(\.arenaCount) == [0, 0, 0, 0, 0])
    let frame = try await compareScene(host.pipeline, width: 180, height: 36)
    #expect(frame.pixel(x: 162, y: 18) == .clear)
    #expect(frame.pixel(x: 18, y: 18).b == 0)
    let blue = frame.pixel(x: 54, y: 18)
    #expect(blue.b > 200 && blue.b < 245 && blue.b > blue.r)
  }

  @RenderActor
  private func checkShadowFastPath(_ pipeline: RenderPipeline) {
    func check(_ instances: borrowing UniqueArray<GPUInstance>) {
      var count = 0
      for i in 0..<instances.count {
        let instance = instances[i]
        #expect(instance.params.y != PrimitiveKind.layer.shaderValue)
        if instance.params.y == PrimitiveKind.shadow.shaderValue {
          #expect(instance.radii == SIMD4(repeating: -8))
          count += 1
        }
      }
      #expect(count == 1)
    }
    check(pipeline.encoder.instanceBuffer)
  }

  @Test("A single opaque rounded rectangle keeps its analytic shadow and corner style")
  @AppActor
  func analyticShadow() async throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let scene = RoundedRectangle(cornerRadius: 8, style: .continuous)
      .fill(.white).frame(width: 40, height: 40)
      .shadow(color: .red, radius: 4, x: 3, y: 3)
    let host = await SerenaAppHost.start(root: scene, width: 40, height: 40, transparent: true)
    try await host.commitAndRender(at: 0)
    await checkShadowFastPath(host.pipeline)
    _ = try await compareScene(host.pipeline, width: 40, height: 40)
  }

  @Test("Nested glass samples its offset parent and groups the foreground before brightness")
  @RenderActor
  func nestedGlass() async throws {
    let glass = GPUEffectPayload(
      rect: SIMD4(36, 12, 40, 40), kind: .liquidGlass, phase: .backdrop,
      style: GlassVisualStyle.clear.rawValue, radius: 2)
    let instances: [GPUInstance] = [
      .layerBegin(isolated: true),
      .roundedRect(rect: SIMD4(22, 4, 70, 56), fill: Color(red: 0, green: 0, blue: 1)),
      .layerBegin(brightness: -0.25),
      .effect(payloadIndex: 0, payload: glass, samplesParentBackdrop: true),
      .roundedRect(rect: SIMD4(52, 16, 8, 32), fill: .white),
      .layerEnd(), .layerEnd(),
    ]
    let frame = try compare(width: 108, height: 64, instances: instances.span, effects: [glass])
    // At x=45 the 12.16 px bevel transmits 0.948 linear blue. The flat region at
    // x=50 transmits 1.0. Group brightness subtracts 0.25 before sRGB encoding.
    #expect(frame.pixel(x: 45, y: 32) == RGBA8Pixel(r: 0, g: 0, b: 218, a: 255))
    #expect(frame.pixel(x: 50, y: 32) == RGBA8Pixel(r: 0, g: 0, b: 225, a: 255))
    #expect(frame.pixel(x: 55, y: 32) == RGBA8Pixel(r: 225, g: 225, b: 225, a: 255))
    let parallel = await TiledRasterizer.renderParallel(
      width: 108, height: 64, globals: GlobalsUniform(viewport: SIMD2(108, 64)),
      instances: instances, effectPayloads: [glass])
    #expect(parallel.bytes == frame.bytes)
  }
}
