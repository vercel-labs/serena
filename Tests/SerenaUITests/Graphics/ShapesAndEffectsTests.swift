import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

private func hasTriangle(_ primitives: [CanvasPrimitive]) -> Bool {
  primitives.contains {
    if case .triangle = $0 { return true }
    return false
  }
}

private func hasWhiteStroke(_ primitives: [CanvasPrimitive]) -> Bool {
  primitives.contains {
    if case .triangle(_, _, _, .white, _, _) = $0 { return true }
    return false
  }
}

private func hasText(_ expected: String, in primitives: [CanvasPrimitive]) -> Bool {
  primitives.contains {
    if case .text(let s, _, _, _) = $0 { return s == expected }
    return false
  }
}

private func imagePrimitiveCount(_ primitives: [CanvasPrimitive]) -> Int {
  primitives.filter {
    if case .image = $0 { return true }
    return false
  }.count
}

private func findNode(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
  if node.key == key { return node }
  for child in node.children {
    if let match = findNode(child, key: key) { return match }
  }
  return nil
}

@AppActor
private final class ClickCounter {
  var hits = 0
}

private func makeSampleImage() -> Image {
  var fb = RGBA8Framebuffer(width: 4, height: 4)
  for y in 0..<4 {
    for x in 0..<4 {
      fb.setPixel(x: x, y: y, RGBA8Pixel(r: 20, g: 240, b: 80, a: 255))
    }
  }
  return Image(framebuffer: fb)
}

private struct Phase25ShapesEffectsScene: View {
  let clicks: ClickCounter
  let sampleImage: Image

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 8) {
        LinearGradient(
          stops: [
            Gradient.Stop(color: .red, location: 0),
            Gradient.Stop(color: .green, location: 0.5),
            Gradient.Stop(color: .blue, location: 1),
          ],
          startPoint: .leading,
          endPoint: .trailing
        )
        .frame(width: 60, height: 30)
        .id("p25-linear")

        RadialGradient(
          colors: [.yellow, .orange, .purple],
          center: .center,
          startRadius: 2,
          endRadius: 25
        )
        .frame(width: 50, height: 50)
        .id("p25-radial")

        AngularGradient(
          colors: [.red, .green, .blue, .red],
          center: .center,
          startAngle: .zero,
          endAngle: .degrees(360)
        )
        .frame(width: 50, height: 50)
        .id("p25-angular")
      }

      HStack(alignment: .center, spacing: 8) {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(.blue)
          .frame(width: 44, height: 44)
          .id("p25-squircle")

        Ellipse()
          .fill(.green)
          .stroke(.white, lineWidth: 2)
          .frame(width: 64, height: 32)
          .id("p25-ellipse")

        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(.red, lineWidth: 4)
          .frame(width: 44, height: 44)
          .id("p25-strokeborder")

        Box {
          ConcentricRectangle(minimumCornerRadius: 2)
            .fill(.orange)
            .frame(width: 36, height: 36)
            .id("p25-concentric")
        }
        .padding(8)
        .squircleRadius(20)
        .id("p25-concentric-host")
      }

      HStack(alignment: .center, spacing: 8) {
        Color.red
          .frame(width: 50, height: 50)
          .clipShape(Circle())
          .id("p25-clip-circle")

        Color.cyan
          .frame(width: 50, height: 50)
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          .id("p25-clip-rrect")

        Color.yellow
          .frame(width: 50, height: 50)
          .mask(alignment: .center) {
            Circle()
          }
          .id("p25-mask-circle")

        Box()
          .frame(width: 40, height: 24)
          .background(.red)
          .onPress { clicks.hits += 1 }
          .scaleEffect(2.0, anchor: .center)
          .rotationEffect(.degrees(90), anchor: .center)
          .id("p25-transformed-btn")
      }

      Canvas { ctx, size in
        var path = Path()
        path.move(to: SIMD2(6, 6))
        path.addLine(to: SIMD2(46, 6))
        path.addLine(to: SIMD2(30, 22))
        path.addLine(to: SIMD2(46, 40))
        path.addLine(to: SIMD2(6, 40))
        path.closeSubpath()
        ctx.fill(path, with: .color(.red))
        ctx.stroke(path, with: .color(.white), lineWidth: 2)
        ctx.draw(Text("Hi").foregroundStyle(.white), at: SIMD2(size.x * 0.5, 24), anchor: .center)
        ctx.draw(sampleImage, in: LayoutRect(x: 110, y: 8, width: 24, height: 24))
        ctx.draw(sampleImage, at: SIMD2(150, 20), anchor: .center)
      }
      .frame(width: 180, height: 48)
      .id("p25-canvas")
    }
    .padding(12)
    .background(.black)
  }
}

@Suite("Gradients, Shapes, Path, Canvas, Transforms, Masks, & Materials")
struct ShapesAndEffectsTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Angle arithmetic, conversions, Comparable, and non-finite sanitization")
  func angleArithmeticAndSanitization() {
    let right = Angle.degrees(90)
    #expect(abs(right.radians - (Double.pi * 0.5)) < 1e-12)
    #expect(abs(right.degrees - 90.0) < 1e-12)
    #expect(Angle.zero < right)
    #expect((right + right).degrees > 179.999 && (right + right).degrees < 180.001)
    #expect((-right).degrees < -89.999)
    #expect((right * 2.0).degrees > 179.999)
    #expect((2.0 * right).degrees > 179.999)
    #expect(Angle.radians(.nan) == .zero)
    #expect(Angle.degrees(.infinity) == .zero)
  }

  @Test("Multi-stop gradients, shapes, InsettableShape, ConcentricRectangle, and Canvas lowering")
  @AppActor
  func shapesGradientsAndCanvasLowering() async throws {
    let host = await SerenaAppHost.start(
      root: Phase25ShapesEffectsScene(clicks: ClickCounter(), sampleImage: makeSampleImage()),
      width: 360,
      height: 320,
      theme: .dark
    )
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()

    if case .linear(let stops, let start, let end) = findNode(desc, key: "p25-linear")?.visual
      .gradient
    {
      #expect(stops.count == 3 && start == SIMD2(0, 0.5) && end == SIMD2(1, 0.5))
    } else {
      Issue.record("Expected multi-stop .linear gradient")
    }
    if case .radialStops(let stops, _, let r0, let r1) = findNode(desc, key: "p25-radial")?.visual
      .gradient
    {
      #expect(stops.count == 3 && r0 == 2 && r1 == 25)
    } else {
      Issue.record("Expected .radialStops gradient")
    }
    if case .angular(let stops, _, let a0, let a1) = findNode(desc, key: "p25-angular")?.visual
      .gradient
    {
      #expect(stops.count == 4 && abs(a0) < 1e-4 && abs(a1 - Float.pi * 2) < 1e-3)
    } else {
      Issue.record("Expected .angular gradient")
    }

    if case .rect(_, _, _, _, _, let radii) = findNode(desc, key: "p25-squircle")?.visual
      .canvasPrimitives.first
    {
      #expect(radii == SIMD4(repeating: -12))
    } else {
      Issue.record("Expected continuous RoundedRectangle rect primitive")
    }

    let ellipsePrims = findNode(desc, key: "p25-ellipse")?.visual.canvasPrimitives ?? []
    #expect(hasTriangle(ellipsePrims))
    #expect(hasWhiteStroke(ellipsePrims))

    if case .rect(let origin, let size, _, _, let bw, let radii) = findNode(
      desc, key: "p25-strokeborder"
    )?.visual.canvasPrimitives.first {
      #expect(origin == SIMD2(2, 2) && size == SIMD2(40, 40) && bw == 4)
      #expect(radii == SIMD4(repeating: 8))
    } else {
      Issue.record("Expected inset .rect primitive for strokeBorder")
    }

    if case .rect(_, _, _, _, _, let radii) = findNode(desc, key: "p25-concentric")?.visual
      .canvasPrimitives.first
    {
      #expect(radii == SIMD4(repeating: -12))
    } else {
      Issue.record("Expected concentric adapted squircle radii (-12)")
    }

    let canvasPrims = findNode(desc, key: "p25-canvas")?.visual.canvasPrimitives ?? []
    #expect(hasTriangle(canvasPrims))
    #expect(hasWhiteStroke(canvasPrims))
    #expect(hasText("Hi", in: canvasPrims))
    #expect(imagePrimitiveCount(canvasPrims) == 2)
  }

  @Test("ClipShape, mask GPU rendering, and inverse-transform click hit-testing")
  @AppActor
  func masksClipShapeAndInverseHitTestingGPU() async throws {
    let clicks = ClickCounter()
    let host = await SerenaAppHost.start(
      root: Phase25ShapesEffectsScene(clicks: clicks, sampleImage: makeSampleImage()),
      width: 360,
      height: 320,
      theme: .dark,
      preferNativeWebGPU: true
    )
    _ = try await host.commitAndRender(at: 0.0)
    let desc = host.lowerDescriptor()

    let clipRRect = try #require(findNode(desc, key: "p25-clip-rrect"))
    #expect(clipRRect.visual.clipToBounds && clipRRect.visual.clipShapePrimitives.isEmpty)
    #expect(clipRRect.visual.cornerRadii == SIMD4(repeating: -12))

    let clipCircle = try #require(findNode(desc, key: "p25-clip-circle"))
    #expect(!clipCircle.visual.clipShapePrimitives.isEmpty)

    let maskCircle = try #require(findNode(desc, key: "p25-mask-circle"))
    #expect(!maskCircle.maskDescriptor.isEmpty)

    let rendered = await host.pipeline.framebuffer()
    let clipBox = try #require(host.layoutRect(forKey: "p25-clip-circle"))
    let clipCenter = rendered.pixel(x: Int(clipBox.x + 25), y: Int(clipBox.y + 25))
    let clipCorner = rendered.pixel(x: Int(clipBox.x + 2), y: Int(clipBox.y + 2))
    #expect(clipCenter.r > 200 && clipCorner.r < 30)

    let maskBox = try #require(host.layoutRect(forKey: "p25-mask-circle"))
    let maskChildID = try #require(maskCircle.maskDescriptor.first?.children.first?.id)
    let maskChildRect = host.layoutRect(for: maskChildID)
    #expect((maskChildRect?.width ?? 0) > 40 && (maskChildRect?.height ?? 0) > 40)
    let maskCenter = rendered.pixel(x: Int(maskBox.x + 25), y: Int(maskBox.y + 25))
    let maskCorner = rendered.pixel(x: Int(maskBox.x + 2), y: Int(maskBox.y + 2))
    #expect(maskCenter.r > 200 && maskCenter.g > 180 && maskCenter.b < 30 && maskCorner.r < 30)

    // 40x24 box scaled 2x (80x48) and rotated 90 deg becomes 48x80.
    // A point 30 pt below center hits the rotated button cleanly via inverse HitTransform.
    let btnBox = try #require(host.layoutRect(forKey: "p25-transformed-btn"))
    let hitPt = SIMD2(btnBox.x + btnBox.width * 0.5, btnBox.y + btnBox.height * 0.5 + 30)
    try await host.dispatch(
      .pointer(PointerEvent(position: hitPt, button: .primary, phase: .down, timestamp: 0.1)))
    try await host.dispatch(
      .pointer(PointerEvent(position: hitPt, button: .primary, phase: .up, timestamp: 0.15)))
    #expect(clicks.hits == 1)
  }

  @Test("Path Bézier flattening, arcs, concave ear-clipping, boundingRect, and NaN guards")
  func pathBezierAndTessellationGuards() {
    var empty = Path()
    #expect(empty.isEmpty && empty.boundingRect == .zero)
    empty.move(to: SIMD2(.nan, 10))
    #expect(empty.isEmpty)

    var curved = Path()
    curved.move(to: SIMD2(0, 0))
    curved.addQuadCurve(to: SIMD2(40, 0), control: SIMD2(20, 20))
    curved.addCurve(to: SIMD2(40, 40), control1: SIMD2(60, 10), control2: SIMD2(60, 30))
    curved.addLine(to: SIMD2(0, 40))
    curved.closeSubpath()
    #expect(!curved.isEmpty)
    #expect(curved.boundingRect.width > 40 && curved.boundingRect.height >= 39)
    let fillPrims = curved.canvasPrimitives(
      in: SIMD2(100, 100), fill: .blue, stroke: .white, lineWidth: 2
    )
    #expect(hasTriangle(fillPrims))
    #expect(hasWhiteStroke(fillPrims))

    var arcPath = Path()
    arcPath.addArc(
      center: SIMD2(30, 30), radius: 20, startAngle: .zero, endAngle: .degrees(180),
      clockwise: false
    )
    #expect(arcPath.boundingRect.width > 35 && arcPath.boundingRect.height > 18)

    let rounded = Path(roundedRect: LayoutRect(x: 0, y: 0, width: 50, height: 30), cornerRadius: 8)
    let ellipse = Path(ellipseIn: LayoutRect(x: 0, y: 0, width: 60, height: 30))
    let rCount = rounded.canvasPrimitives(in: .zero, fill: .red, stroke: .clear, lineWidth: 0).count
    let eCount = ellipse.canvasPrimitives(in: .zero, fill: .red, stroke: .clear, lineWidth: 0).count
    #expect(rCount >= 8 && eCount >= 8)
  }

  @Test("Material adapts to light/dark colorScheme and .glassEffect / GlassEffectContainer lower")
  @AppActor
  func materialAndGlassEffectLowering() async throws {
    let view = GlassEffectContainer(spacing: 12) {
      HStack(spacing: 8) {
        Box().frame(width: 60, height: 30).background(.ultraThinMaterial).id("mat-bg")
        Material.thickMaterial.frame(width: 60, height: 30).id("mat-view")
        Text("Glass")
          .padding(8)
          .glassEffect(.regular.tint(.blue).interactive())
          .id("glass-pill")
        Text("Clear")
          .padding(8)
          .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
          .id("glass-rrect")
        Text("Identity")
          .glassEffect(.identity)
          .id("glass-identity")
      }
    }
    .id("glass-container")

    let lightHost = await SerenaAppHost.start(root: view, width: 400, height: 120, theme: .light)
    _ = await lightHost.commit(at: 0.0)
    let lightDesc = lightHost.lowerDescriptor()

    let darkHost = await SerenaAppHost.start(root: view, width: 400, height: 120, theme: .dark)
    _ = await darkHost.commit(at: 0.0)
    let darkDesc = darkHost.lowerDescriptor()

    let lightMat = try #require(findNode(lightDesc, key: "mat-bg"))
    let darkMat = try #require(findNode(darkDesc, key: "mat-bg"))
    #expect(lightMat.visual.backdropBlurSigma == 8 && darkMat.visual.backdropBlurSigma == 8)
    #expect(lightMat.visual.background.red > darkMat.visual.background.red)

    let matView = try #require(findNode(lightDesc, key: "mat-view"))
    #expect(matView.visual.backdropBlurSigma == 24)

    let container = try #require(findNode(lightDesc, key: "glass-container"))
    // Glass samples the parent backdrop. An empty offscreen target would hide it.
    #expect(!container.visual.layerIsolation && container.style.rowGap == 0)

    let pill = try #require(findNode(lightDesc, key: "glass-pill"))
    #expect(pill.visual.backdropBlurSigma == 18 && pill.visual.borderWidth == 1.0)
    #expect(pill.visual.cornerRadii.x > 0)
    #expect(pill.visual.effectSpec?.glassContainerSpacing == 12)

    let rrect = try #require(findNode(lightDesc, key: "glass-rrect"))
    #expect(rrect.visual.backdropBlurSigma == 10)
    #expect(rrect.visual.cornerRadii == SIMD4(repeating: -14))

    let ident = try #require(findNode(lightDesc, key: "glass-identity"))
    #expect(ident.visual.backdropBlurSigma == 0)

    try await lightHost.dispatch(.accessibilityDisplayChange(.init(reduceTransparency: true)))
    _ = await lightHost.commit()
    let flat = lightHost.lowerDescriptor()
    for key in ["mat-bg", "mat-view", "glass-pill", "glass-rrect"] {
      let node = try #require(findNode(flat, key: key))
      #expect(node.visual.backdropBlurSigma == 0 && node.visual.effectSpec == nil)
      #expect(node.visual.background.alpha == 1)
    }
    #expect(findNode(flat, key: "glass-pill")?.visual.background == .blue)
    try await lightHost.dispatch(.accessibilityDisplayChange(.init()))
    #expect(findNode(lightHost.lowerDescriptor(), key: "glass-pill")?.visual.effectSpec != nil)
  }
}
