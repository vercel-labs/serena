import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaTesting
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class Adjustments {
  var color = Color.red
  var slider = 72.0
  var count = 6
  var disabled = false
  var edits: [Bool] = []
}

private struct CancellableSlider: View {
  @Bindable var values: Adjustments

  var body: some View {
    Slider(
      value: $values.slider, in: 0...100, step: 1,
      onEditingChanged: { values.edits.append($0) }
    ).frame(width: 240).disabled(values.disabled)
  }
}

@AppActor
@Suite("Slider and Stepper interaction")
struct SliderStepperTests {
  private func dispatch(
    _ session: HeadlessSession<some View>, _ phase: PointerPhase, at point: SIMD2<Float>
  ) async throws {
    let time = session.clock.now.seconds
    let event = PointerEvent(position: point, button: .primary, phase: phase, timestamp: time)
    try await session.host.dispatch(.pointer(event), at: time)
  }

  @Test("Thumb grabs survive a render and off-axis motion, while track presses jump immediately")
  func trackGeometry() async throws {
    @Bindable var values = Adjustments()
    let live = Live<Float>(0)
    let session = try await HeadlessSession(width: 360, height: 24) {
      Slider(
        value: $values.slider, in: 0...100, step: 1, liveProgress: live,
        onEditingChanged: { values.edits.append($0) }
      ).frame(width: 360).id("slider")
    }
    let resting = try await session.framebuffer()
    #expect(resting.pixel(x: 15, y: 12).b > 230)
    #expect(resting.pixel(x: 255, y: 12).r > 245)
    #expect(resting.pixel(x: 300, y: 12).r < 240)
    // At 72%, the thumb center is x=10 + 340 * .72. Grab 5.2 points right of center.
    try await dispatch(session, .down, at: SIMD2(260, 12))
    #expect(values.slider == 72 && values.edits == [true])
    try await session.advance(by: .milliseconds(20))
    let pressed = try await session.framebuffer()
    #expect(PixelDiff.compare(resting, pressed).mismatchedPixels > 0)
    try await dispatch(session, .moved, at: SIMD2(127, 70))
    #expect(values.slider == 33)
    try await session.advance(by: .milliseconds(20))
    try await dispatch(session, .up, at: SIMD2(-5, 80))
    #expect(values.slider == 0 && live.value == 0)
    #expect(values.edits == [true, false])
    try await dispatch(session, .down, at: SIMD2(65, 12))
    #expect(values.slider == 16)
    try await dispatch(session, .moved, at: SIMD2(410, 12))
    try await dispatch(session, .cancelled, at: SIMD2(150, 12))
    #expect(values.slider == 100 && live.value == 1)
    #expect(values.edits == [true, false, true, false])
  }

  @Test("Disabling, blur and cancellation end editing once without an extra sample")
  func cancel() async throws {
    let values = Adjustments()
    let session = try await HeadlessSession(width: 240, height: 24) {
      CancellableSlider(values: values)
    }
    let center = SIMD2<Float>(120, 12)
    try await dispatch(session, .down, at: center)
    values.disabled = true
    try await session.advance(by: .milliseconds(20))
    try await dispatch(session, .up, at: SIMD2(225, 12))
    #expect(values.edits == [true, false] && values.slider == 50)
    values.disabled = false
    try await session.advance(by: .milliseconds(20))
    try await dispatch(session, .down, at: center)
    try await session.host.dispatch(.focusChange(false), at: session.clock.now.seconds)
    try await dispatch(session, .up, at: SIMD2(225, 12))
    #expect(values.edits == [true, false, true, false] && values.slider == 50)
  }

  @Test("Stepper repeats after half a second, pauses outside and reverses on the next tick")
  func repeatArrows() async throws {
    @Bindable var values = Adjustments()
    let session = try await HeadlessSession(width: 180, height: 24) {
      Stepper("Layers", value: $values.count, in: 0...9).frame(width: 180).id("stepper")
    }
    let tree = session.host.semanticTree
    let inc = try #require(tree.nodes.values.first { $0.label == "Increment" })
    let dec = try #require(tree.nodes.values.first { $0.label == "Decrement" })
    #expect(!inc.isFocusable && !dec.isFocusable)
    #expect(inc.bounds.size == SIMD2(20, 12))
    let up = inc.bounds.origin + inc.bounds.size / 2
    let down = dec.bounds.origin + dec.bounds.size / 2
    try await dispatch(session, .down, at: up)
    #expect(values.count == 7 && session.focusedKey == nil)
    try await session.advance(by: .milliseconds(480), fps: 20)
    #expect(values.count == 7)
    try await session.advance(by: .milliseconds(30), fps: 20)
    #expect(values.count == 8)
    try await dispatch(session, .moved, at: SIMD2(40, 12))
    try await session.advance(by: .milliseconds(420), fps: 20)
    #expect(values.count == 8)
    try await dispatch(session, .moved, at: up)
    try await session.advance(by: .milliseconds(80), fps: 20)
    #expect(values.count == 9)
    try await session.advance(by: .milliseconds(200), fps: 20)
    #expect(values.count == 9)
    try await dispatch(session, .moved, at: down)
    try await session.advance(by: .milliseconds(100), fps: 20)
    #expect(values.count == 8)
    try await dispatch(session, .up, at: down)
    try await session.advance(by: .milliseconds(200), fps: 20)
    #expect(values.count == 8)
  }

  @Test("A held stepper pauses when scrolling moves it away from a stationary pointer")
  func scrollWhileHeld() async throws {
    @Bindable var values = Adjustments()
    let session = try await HeadlessSession(width: 220, height: 120) {
      ScrollView {
        VStack(spacing: 0) {
          Stepper("Count", value: $values.count, in: 0...20).frame(width: 180)
          Box().frame(width: 180, height: 600)
        }
      }.id("scroll").frame(width: 220, height: 120)
    }
    let tree = session.host.semanticTree
    let arrow = try #require(tree.nodes.values.first { $0.label == "Increment" })
    let up = arrow.bounds.origin + arrow.bounds.size / 2
    try await dispatch(session, .down, at: up)
    #expect(values.count == 7)
    try await session.scroll(at: up, delta: SIMD2(0, 90), phase: .discrete)
    try await session.advance(by: .milliseconds(750), fps: 20)
    let geometry = try #require(await session.host.scrollGeometry(forKey: "scroll"))
    #expect(geometry.contentOffset.y > 24)
    #expect(values.count == 7)
    try await dispatch(session, .up, at: up)
    #expect(values.count == 7)
  }

  @Test("Stepper takes one Tab stop and does not take mouse focus or double-apply release")
  func focusAndCancel() async throws {
    @Bindable var values = Adjustments()
    let session = try await HeadlessSession(width: 240, height: 120) {
      VStack(alignment: .leading) {
        Button("Before") {}.id("before")
        Stepper("Count", value: $values.count, in: 0...20).frame(width: 180).id("stepper")
        Button("After") {}.id("after")
      }
    }
    try await session.key(.tab)
    #expect(session.focusedKey == "before")
    try await session.clickChild(in: "stepper", label: "Increment")
    #expect(values.count == 7 && session.focusedKey == "before")
    try await session.key(.tab)
    #expect(session.focusedKey == "stepper")
    try await session.key(.arrowDown)
    try await session.key(.space)
    #expect(values.count == 5)
    try await session.key(.tab)
    #expect(session.focusedKey == "after")
    let arrow = try #require(
      session.host.semanticTree.nodes.values.first { $0.label == "Increment" })
    try await dispatch(session, .down, at: arrow.bounds.origin + arrow.bounds.size / 2)
    try await session.host.dispatch(.focusChange(false), at: session.clock.now.seconds)
    try await session.advance(by: .seconds(1), fps: 10)
    #expect(values.count == 6)
  }

  @Test("Keyboard rings follow only the thumb and arrows, and honor focusEffectDisabled")
  func adjustableFocusRings() async throws {
    @Bindable var values = Adjustments()
    let session = try await HeadlessSession(width: 360, height: 220) {
      VStack(spacing: 8) {
        Slider(value: $values.slider, in: 0...100) {
          Text("Volume")
        } minimumValueLabel: {
          Text("Min")
        } maximumValueLabel: {
          Text("Max")
        }
        .tint(.red).id("volume")
        Stepper("Copies", value: $values.count, in: 0...20).id("copies")
        Slider(value: $values.slider, in: 0...100).focusEffectDisabled().id("quiet")
        Stepper("Silent", value: $values.count, in: 0...20).focusEffectDisabled().id("silent")
      }.padding(8)
    }
    func rings(in node: NodeDescriptor) -> [NodeDescriptor] {
      let here = node.visual.focusRingWidth > 0 ? [node] : []
      return here + node.children.flatMap { rings(in: $0) }
    }
    #expect(rings(in: session.host.lowerDescriptor()).isEmpty)
    try await session.key(.tab)
    #expect(session.focusedKey == "volume")
    let slider = rings(in: session.host.lowerDescriptor())
    #expect(slider.count == 1)
    let thumb = try #require(slider.first)
    #expect(thumb.style.width == .points(20) && thumb.style.height == .points(16))
    #expect(thumb.visual.focusRingWidth == 3.5 && thumb.visual.focusRingOutset == 3)
    #expect(thumb.visual.focusRingColor == Color.red.scaledOpacity(by: 0.6))
    try await session.key(.tab)
    #expect(session.focusedKey == "copies")
    let stepper = rings(in: session.host.lowerDescriptor())
    #expect(stepper.count == 1)
    let arrows = try #require(stepper.first)
    #expect(arrows.style.width == .points(20) && arrows.style.height == .points(24))
    #expect(arrows.visual.focusRingWidth == 3.5 && arrows.visual.focusRingOutset == 3)
    #expect(arrows.visual.cornerRadius == 5)
    for id in ["quiet", "silent"] {
      try await session.key(.tab)
      #expect(session.focusedKey == id)
      #expect(rings(in: session.host.lowerDescriptor()).isEmpty)
    }
  }

  @Test("Intrinsic and explicitly narrow sliders both reserve usable thumb travel")
  func intrinsicSliderWidth() async throws {
    @Bindable var values = Adjustments()
    let session = try await HeadlessSession(width: 360, height: 40) {
      HStack(spacing: 8) {
        Slider(value: $values.slider, in: 0...100).id("intrinsic")
        Slider(value: $values.slider, in: 0...100).frame(width: 80).id("narrow")
      }
    }
    let intrinsic = try session.bounds(forKey: "intrinsic")
    let narrow = try session.bounds(forKey: "narrow")
    #expect(intrinsic.width >= 160)
    #expect(narrow.width == 80)
    try await session.click(at: SIMD2(intrinsic.x + intrinsic.width / 2, intrinsic.y + 12))
    #expect(values.slider == 50)
    try await session.click(at: SIMD2(narrow.x + 10, narrow.y + 12))
    #expect(values.slider == 0)
  }

  @Test("A constrained stack retains the slider's full track height and hit region")
  func colorSlider() async throws {
    @Bindable var values = Adjustments()
    let session = try await HeadlessSession(width: 320, height: 600) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 5) {
          ColorPicker("Accent", selection: $values.color, keyPrefix: "cp")
          ColorPicker("Locked", selection: .constant(.red), keyPrefix: "lock").disabled(true)
        }
      }.padding(8)
    }
    let op = try session.bounds(forKey: "cp.opacity")
    let tree = session.host.semanticTree
    let root = try #require(tree.node(forKey: "cp.opacity"))
    let track = try #require(root.children.last.flatMap { tree.node(for: $0) })
    let locked = try session.bounds(forKey: "lock")
    #expect(track.bounds.height == 24)
    #expect(track.bounds.y + track.bounds.height <= locked.y)
    #expect(op.y + op.height * 0.5 >= track.bounds.y)
    try await session.drag(
      from: SIMD2(op.x + op.width * 0.8, op.y + op.height * 0.5),
      to: SIMD2(op.x + op.width * 0.25, op.y + op.height * 0.5)
    )
    #expect(values.color.alpha < 0.5)
  }

  @Test("The full integer range and very small floating-point ranges remain adjustable")
  func extremeBounds() async throws {
    var integer = Int.min
    var tiny = 0.0
    let session = try await HeadlessSession(width: 200, height: 90) {
      VStack {
        Stepper(
          "Wide", value: Binding(get: { integer }, set: { integer = $0 }),
          in: Int.min...Int.max
        ).id("wide")
        Stepper(
          "Tiny", value: Binding(get: { tiny }, set: { tiny = $0 }),
          in: 0...1e-12, step: 1e-13
        ).id("tiny")
      }
    }
    #expect(await session.host.invokeSemanticAction(.increment, on: "wide"))
    #expect(integer == Int.min + 1)
    integer = Int.max
    #expect(await session.host.invokeSemanticAction(.decrement, on: "wide"))
    #expect(integer == Int.max - 1)
    #expect(await session.host.invokeSemanticAction(.increment, on: "tiny"))
    #expect(tiny == 1e-13)
  }

  @Test("Decimal step rounding cannot trap either binding at its upper endpoint")
  func decimalEndpoints() async throws {
    var large: Float = 1
    var small = 0.07
    let session = try await HeadlessSession(width: 200, height: 80) {
      VStack {
        Slider(
          value: Binding(get: { small }, set: { small = $0 }), in: 0...0.07, step: 0.01
        ).id("double")
        Slider(
          value: Binding(get: { large }, set: { large = $0 }), in: 0...1, step: 0.01
        ).id("float")
      }
    }
    try await session.key(.tab)
    try await session.key(.arrowLeft)
    #expect(abs(small - 0.06) < 1e-12)
    try await session.key(.end)
    #expect(await session.host.invokeSemanticAction(.decrement, on: "double"))
    #expect(abs(small - 0.06) < 1e-12)
    try await session.key(.tab)
    try await session.key(.arrowDown)
    #expect(abs(large - 0.99) < 1e-6)
    try await session.key(.end)
    #expect(await session.host.invokeSemanticAction(.decrement, on: "float"))
    #expect(abs(large - 0.99) < 1e-6)
  }

  @Test("Keyboard and semantic steps clamp and expose the actual range endpoints")
  func keyboard() async throws {
    @Bindable var values = Adjustments()
    values.slider = 4
    let session = try await HeadlessSession(width: 180, height: 24) {
      Slider(value: $values.slider, in: 0...10, step: 4).frame(width: 180).id("slider")
    }
    try await session.key(.tab)
    try await session.key(.arrowUp)
    #expect(values.slider == 8)
    try await session.key(.end)
    #expect(values.slider == 10)
    try await session.key(.arrowDown)
    #expect(values.slider == 8)
    try await session.key(.home)
    #expect(values.slider == 0)
    try await session.key(.arrowLeft)
    #expect(values.slider == 0)
    #expect(await session.host.invokeSemanticAction(.increment, on: "slider"))
    #expect(values.slider == 4)
  }
}
