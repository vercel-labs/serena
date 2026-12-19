import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

private let outlined = SwitchAppearance(
  offOutline: .init(light: .black, dark: .white, width: 1.5),
  offTrack: .orange, onTrack: .green, thumb: .indigo, thumbShadow: ElevationToken.none
)

@AppActor @Observable
private final class Power {
  var isOn = false
  var writes = 0
  var disabled = false
  var present = true
  var appearance = SwitchAppearance.standard

  var binding: Binding<Bool> {
    Binding(
      get: { self.isOn },
      set: {
        self.writes += 1
        self.isOn = $0
      })
  }
}

private struct SwitchFixture: View {
  let power: Power
  let inForm: Bool

  var body: some View {
    if inForm {
      Form { controls }
    } else {
      controls.padding(12)
    }
  }

  @AppActor private var controls: some View {
    VStack(alignment: .leading, spacing: 8) {
      if power.present {
        Toggle("Power", isOn: power.binding).disabled(power.disabled).id("power")
      }
      Button("Help") {}.id("help")
    }
    .fillCrossAxis()
    .switchAppearance(power.appearance)
  }
}

@AppActor
@Suite("Built-in switch appearance")
struct SwitchAppearanceTests {
  private func session(_ model: Power, inForm: Bool = false) async throws
    -> HeadlessSession<SwitchFixture>
  {
    try await HeadlessSession(width: 280, height: 150, reducedMotion: true) {
      SwitchFixture(power: model, inForm: inForm)
    }
  }

  private func pointer(
    _ phase: PointerPhase, at point: SIMD2<Float>, in session: HeadlessSession<SwitchFixture>
  ) async throws {
    let event = PointerEvent(position: point, button: .primary, phase: phase)
    try await session.host.dispatch(.pointer(event), at: session.clock.now.seconds)
    _ = try await session.settle()
  }

  @Test(
    "Switch paint leaves the action owner, writes, focus and geometry intact",
    arguments: [
      false, true,
    ])
  func parity(inForm: Bool) async throws {
    let model = Power()
    let paintedModel = Power()
    paintedModel.appearance = outlined
    let native = try await session(model, inForm: inForm)
    let painted = try await session(paintedModel, inForm: inForm)
    let initial = try #require(native.host.semanticTree.node(forKey: "power"))
    let track = try native.bounds(forKey: "power.track")
    let knob = try native.bounds(forKey: "power.knob")
    #expect(track.size == (inForm ? SIMD2(38, 22) : SIMD2(44, 26)))
    #expect(knob.size == SIMD2(repeating: inForm ? 18 : 20))
    let indicator = track.origin + track.size / 2
    let label = SIMD2(inForm ? initial.bounds.x + 10 : track.x + track.width + 15, indicator.y)
    let outside = SIMD2<Float>(275, 140)

    func check(_ writes: Int) async throws {
      let isOn = !writes.isMultiple(of: 2)
      let node = try #require(native.host.semanticTree.node(forKey: "power"))
      #expect(node == painted.host.semanticTree.node(forKey: "power"))
      #expect(node.id == initial.id && node.bounds == initial.bounds)
      #expect(node.role == .switchControl && node.label == "Power")
      #expect(node.supportedActions.contains(.press) && node.isFocusable)
      #expect(node.value == (isOn ? "on" : "off"))
      #expect(node.states.contains(.checked) == isOn)
      #expect(native.focusedKey == painted.focusedKey)
      #expect(model.writes == writes)
      #expect(paintedModel.writes == writes)
      #expect(model.isOn == isOn && paintedModel.isOn == isOn)
      for s in [native, painted] {
        #expect(try s.bounds(forKey: "power.track") == track)
        let thumb = try #require(await s.host.presentedNode(forKey: "power.knob"))
        #expect(thumb.offset.x == (isOn ? (inForm ? 16 : 18) : 0))
        #expect(thumb.rect == knob)
      }
    }

    try await check(0)
    for s in [native, painted] { try await s.key(.tab) }
    #expect(native.focusedKey == "power")
    try await check(0)
    for s in [native, painted] { try await s.key(.space) }
    try await check(1)
    for s in [native, painted] { #expect(try await s.press(id: "power")) }
    try await check(2)
    for s in [native, painted] { try await s.click(at: label) }
    try await check(3)
    for s in [native, painted] { try await s.click(at: indicator) }
    try await check(4)
    for s in [native, painted] { try await s.drag(from: indicator, to: outside) }
    try await check(4)
    for s in [native, painted] {
      try await s.drag(from: indicator, to: label, releasePhase: .cancelled)
    }
    try await check(4)
    for (phase, point) in [(PointerPhase.down, label), (.moved, outside), (.moved, indicator)] {
      for s in [native, painted] { try await pointer(phase, at: point, in: s) }
      try await check(4)
    }
    for s in [native, painted] { try await pointer(.up, at: indicator, in: s) }
    try await check(5)
    for s in [native, painted] { try await s.key(.tab) }
    #expect(native.focusedKey == "help")
    try await check(5)
  }

  @Test(
    "Disable, removal and disabled-selected switches cannot write",
    arguments: [
      SwitchAppearance.standard, outlined,
    ])
  func cancellation(_ appearance: SwitchAppearance) async throws {
    let model = Power()
    model.appearance = appearance
    let s = try await session(model)
    let track = try s.bounds(forKey: "power.track")
    let point = track.origin + track.size / 2
    try await pointer(.down, at: point, in: s)
    model.disabled = true
    _ = try await s.settle()
    try await pointer(.up, at: point, in: s)
    for value in [false, true] {
      model.isOn = value
      _ = try await s.settle()
      let node = try #require(s.host.semanticTree.node(forKey: "power"))
      #expect(!node.isFocusable && node.states.contains(.disabled))
      #expect(node.states.contains(.checked) == value)
      #expect(try await !s.press(id: "power"))
      try await s.click(at: point)
      try await s.key(.tab)
      #expect(s.focusedKey != "power")
      try await s.key(.space)
      #expect(model.writes == 0)
    }
    model.disabled = false
    _ = try await s.settle()
    try await pointer(.down, at: point, in: s)
    model.present = false
    _ = try await s.settle()
    try await pointer(.up, at: point, in: s)
    #expect(s.host.semanticTree.node(forKey: "power") == nil)
    #expect(model.writes == 0)
  }

  @Test("A focused switch adopts its own scene's live scheme without moving")
  func scheme() async throws {
    let model = Power()
    model.appearance = outlined
    let first = try await session(model)
    let second = try await session(Power())
    let untouched = try await second.framebuffer()
    try await first.key(.tab)
    let focus = try #require(first.host.focusedNodeID)
    let light = try #require(await first.host.presentedNode(forKey: "power.track"))
    #expect(light.borderColor == .black && light.borderWidth == 1.5)
    #expect(light.fill == .orange)
    let thumb = try #require(await first.host.presentedNode(forKey: "power.knob"))
    #expect(thumb.fill == .indigo && thumb.shadowSigma == 0)
    try await first.setTheme(.dark)
    _ = try await first.settle()
    let dark = try #require(await first.host.presentedNode(forKey: "power.track"))
    #expect(dark.borderColor == .white && dark.rect == light.rect)
    #expect(first.host.focusedNodeID == focus)
    try await first.key(.space)
    _ = try await first.settle()
    let on = try #require(await first.host.presentedNode(forKey: "power.track"))
    #expect(on.borderWidth == 0)
    #expect(on.fill == .green)
    #expect(model.isOn && model.writes == 1)
    #expect(try await second.framebuffer() == untouched)
  }
}

extension SwitchAppearanceTests {
  @Test("Explicit colors survive a scheme change, missing parts inherit and standard resets")
  func inheritance() async throws {
    let original = Theme.light.palette.controlTrack
    let s = try await HeadlessSession(width: 320, height: 260, reducedMotion: true) {
      VStack(spacing: 8) {
        Toggle("Implicit", isOn: .constant(false)).id("base")
        VStack(spacing: 8) {
          Toggle("Reset", isOn: .constant(false)).switchAppearance(.standard).id("reset")
          Toggle("Local", isOn: .constant(false))
            .toggleStyle(.switch)
            .switchAppearance(.init(offTrack: original))
            .id("local")
          Toggle("Scheme", isOn: .constant(false))
            .environment(\.colorScheme, .dark)
            .id("scheme")
          Toggle("Tint", isOn: .constant(true)).tint(.red).id("tint")
        }
        .switchAppearance(outlined)
      }
    }
    let scheme = try #require(await s.host.presentedNode(forKey: "scheme.track"))
    #expect(scheme.borderColor == .white)
    try await s.setTheme(.dark)
    _ = try await s.settle()
    for key in ["base", "reset"] {
      let track = try #require(await s.host.presentedNode(forKey: "\(key).track"))
      let thumb = try #require(await s.host.presentedNode(forKey: "\(key).knob"))
      #expect(track.borderWidth == 0 && track.fill == Theme.dark.palette.controlTrack)
      #expect(thumb.fill == Theme.dark.palette.controlThumb)
      #expect(thumb.shadowSigma == Double(Theme.dark.elevation.sm.sigma))
    }
    let local = try #require(await s.host.presentedNode(forKey: "local.track"))
    #expect(local.fill == original && local.borderColor == .white)
    let localThumb = try #require(await s.host.presentedNode(forKey: "local.knob"))
    #expect(localThumb.fill == .indigo && localThumb.shadowSigma == 0)
    let tinted = try #require(await s.host.presentedNode(forKey: "tint.track"))
    #expect(tinted.fill == .red && tinted.borderWidth == 0)
  }

  @Test("Accessibility preferences resolve paint inside the track and protect thumb travel")
  func accessibility() async throws {
    let translucent = Color.white.scaledOpacity(by: 0.2)
    let appearance = SwitchAppearance(
      offOutline: .init(light: translucent, width: 100),
      offTrack: translucent, thumb: translucent
    )
    let s = try await HeadlessSession(width: 240, height: 120, reducedMotion: true) {
      VStack {
        Toggle("Power", isOn: .constant(false)).controlSize(.mini).id("power")
        Toggle("Invalid", isOn: .constant(false))
          .switchAppearance(.init(offOutline: .init(light: .black, width: .nan)))
          .id("invalid")
      }
      .switchAppearance(appearance)
      .environment(\.increaseContrast, true)
      .environment(\.reduceTransparency, true)
    }
    let track = try #require(await s.host.presentedNode(forKey: "power.track"))
    let thumb = try #require(await s.host.presentedNode(forKey: "power.knob"))
    #expect(track.borderWidth == 2 && track.rect.size == SIMD2(32, 18))
    #expect(thumb.fill.alpha == 1 && track.fill.alpha == 1)
    #expect(track.borderColor.contrastRatio(against: track.fill) >= 3)
    let invalid = try #require(await s.host.presentedNode(forKey: "invalid.track"))
    #expect(invalid.borderWidth == 0)
  }

  @Test("High contrast measures a translucent off track against its local dark surface")
  func translucentContrast() async throws {
    let translucent = Color.black.scaledOpacity(by: 0.2)
    let appearance = SwitchAppearance(
      offOutline: .init(light: .black, dark: .black), offTrack: translucent)
    let session = try await HeadlessSession(width: 240, height: 100, reducedMotion: true) {
      VStack {
        Toggle("Standard", isOn: .constant(false)).id("normal")
        Toggle("Contrast", isOn: .constant(false))
          .environment(\.increaseContrast, true)
          .id("contrast")
      }
      .switchAppearance(appearance)
      .environment(\.reduceTransparency, false)
      .preferredTheme(.dark)
    }
    let standard = try #require(await session.host.presentedNode(forKey: "normal.track"))
    let contrast = try #require(await session.host.presentedNode(forKey: "contrast.track"))
    let background = translucent.opaque(over: Theme.dark.palette.surface)
    #expect(standard.fill == translucent && contrast.fill == translucent)
    #expect(standard.borderColor == .black && contrast.borderColor == .white)
    #expect(standard.borderColor.contrastRatio(against: background) < 3)
    #expect(contrast.borderColor.contrastRatio(against: background) >= 3)
  }

  @Test("Only the switch repaints when a scope changes", arguments: [Float(1), 1.25, 2])
  func isolation(scale: Float) async throws {
    let model = Power()
    let s = try await HeadlessSession(width: 300, height: 210, scale: scale, reducedMotion: true) {
      ObservedSubtree {
        VStack(alignment: .leading, spacing: 16) {
          ObservedSubtree(id: "switch") {
            Toggle("Power", isOn: .constant(false))
              .switchAppearance(.init(thumb: .pink))
              .id("power")
          }
          ObservedSubtree(id: "siblings") {
            Toggle("Check", isOn: .constant(false)).toggleStyle(.checkbox).id("check")
            Toggle("Button", isOn: .constant(true)).toggleStyle(.button).id("button")
            Slider(value: .constant(0.5), in: 0...1).frame(width: 180).id("slider")
          }
          ObservedSubtree(id: "standard") {
            Toggle("Reset", isOn: .constant(false)).switchAppearance(.standard).id("reset")
          }
        }
        .switchAppearance(model.appearance)
      }
    }
    let before = try await s.framebuffer()
    let switchCount = s.subtreeEvaluationCount(for: "switch")
    let siblingCount = s.subtreeEvaluationCount(for: "siblings")
    let resetCount = s.subtreeEvaluationCount(for: "standard")
    model.appearance = outlined
    _ = try await s.settle()
    let after = try await s.framebuffer()
    for key in ["power.track", "check", "button", "slider", "reset"] {
      let rect = try s.bounds(forKey: key)
      func crop(_ frame: RGBA8Framebuffer) -> RGBA8Framebuffer {
        frame.cropped(
          x: Int(rect.x * scale), y: Int(rect.y * scale),
          width: Int(rect.width * scale), height: Int(rect.height * scale))
      }
      let diff = PixelDiff.compare(crop(before), crop(after))
      #expect(diff.totalPixels > 0)
      #expect((diff.mismatchedPixels > 0) == (key == "power.track"))
    }
    #expect(s.subtreeEvaluationCount(for: "switch") == switchCount + 1)
    #expect(s.subtreeEvaluationCount(for: "siblings") == siblingCount)
    #expect(s.subtreeEvaluationCount(for: "standard") == resetCount)
    model.appearance = outlined
    _ = try await s.settle()
    #expect(s.subtreeEvaluationCount(for: "switch") == switchCount + 1)
  }
}
