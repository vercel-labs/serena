import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@AppActor
@Observable
private final class ChoiceState {
  var selected = 0
  var radio = 2
  var checked = false
  var disabled = false
}

private struct Choices: View {
  @Bindable var model: ChoiceState

  var body: some View {
    let options = [
      PickerOption(value: 0, label: "GPU"),
      PickerOption(value: 1, label: "Metal"),
      PickerOption(value: 2, label: "CPU Ref"),
    ]
    let radios = [
      RadioOption(value: 0, label: "Fast"),
      RadioOption(value: 1, label: "Balanced", isDisabled: true),
      RadioOption(value: 2, label: "Ultra"),
    ]
    return VStack(alignment: .leading, spacing: 10) {
      Picker("Pipeline", selection: $model.selected, options: options)
        .pickerStyle(.segmented).frame(width: 225).id("segment")
      RadioGroup(options: radios, selection: $model.radio, axis: .horizontal).id("radios")
      Checkbox("Sticky Headers", isOn: $model.checked).disabled(model.disabled).id("checkbox")
      Toggle("Second box", isOn: $model.checked).toggleStyle(.checkbox).id("toggle")
    }
    .padding(10)
  }
}

@AppActor
@Suite("Desktop choice controls")
struct ChoiceControlTests {
  private func session(_ model: ChoiceState) async throws -> HeadlessSession<Choices> {
    try await HeadlessSession(width: 280, height: 180, reducedMotion: true) {
      Choices(model: model)
    }
  }

  private func send(
    _ s: HeadlessSession<Choices>, _ phase: PointerPhase, _ point: SIMD2<Float>
  ) async throws {
    let event = PointerEvent(position: point, button: .primary, phase: phase)
    try await s.host.dispatch(.pointer(event), at: s.clock.now.seconds)
    _ = try await s.settle()
  }

  private func options(_ s: HeadlessSession<Choices>, _ key: String) throws -> [SemanticNode] {
    let tree = s.host.semanticTree
    return try #require(tree.node(forKey: key)).children.compactMap { tree.node(for: $0) }
  }

  @Test("Three equal touching segments track a drag and select only on release")
  func segments() async throws {
    let model = ChoiceState()
    let s = try await session(model)
    let tabs = try options(s, "segment")
    let frame = try s.bounds(forKey: "segment")
    #expect(frame.width == 225 && frame.height == 24)
    #expect(tabs.count == 3)
    for (i, option) in tabs.enumerated() {
      #expect(option.bounds.x == frame.x + 75 * Float(i))
      #expect(option.bounds.width == 75 && option.bounds.height == 24)
    }
    let middle = SIMD2(frame.x + 76, frame.y + 11)
    let last = SIMD2(frame.x + 220, frame.y + 11)
    let probe = Int(frame.x + 158)
    let y = Int(frame.y + 12)
    let rest = try await s.framebuffer()
    try await send(s, .down, middle)
    try await send(s, .moved, last)
    #expect(model.selected == 0)
    let moving = try await s.framebuffer()
    #expect(moving.pixel(x: probe, y: y).r < rest.pixel(x: probe, y: y).r)
    try await send(s, .up, last)
    #expect(model.selected == 2)
    #expect(s.host.focusedNodeID == tabs[2].id)
    try await s.drag(from: last, to: middle, releasePhase: .cancelled)
    try await s.drag(from: middle, to: SIMD2(265, 10))
    #expect(model.selected == 2)
    try await s.click(at: SIMD2(frame.x + 75, frame.y + 12))
    #expect(model.selected == 1)
  }

  @Test("Tab visits one option in each group and arrows transfer the ring past disabled rows")
  func roving() async throws {
    let m = ChoiceState()
    let s = try await session(m)
    let tabs = try options(s, "segment")
    let radio = try options(s, "radios")
    try await s.key(.tab)
    #expect(s.host.focusedNodeID == tabs[0].id)
    try await s.key(.arrowRight)
    #expect(m.selected == 1 && s.host.focusedNodeID == tabs[1].id)
    try await s.key(.space)
    #expect(m.selected == 1)
    try await s.key(.tab)
    #expect(s.host.focusedNodeID == radio[2].id)
    try await s.key(.arrowLeft)
    #expect(m.radio == 0 && s.host.focusedNodeID == radio[0].id)
    try await s.key(.tab)
    #expect(s.focusedKey == "checkbox")
    try await s.key(.tab, modifiers: .shift)
    #expect(s.host.focusedNodeID == radio[0].id)
    try await s.key(.tab, modifiers: .shift)
    #expect(s.host.focusedNodeID == tabs[1].id)
    try await s.clickChild(in: "radios", role: .radio, label: "Balanced")
    #expect(m.radio == 0)
  }

  @Test("An external selection moves focus within its group and never activates the next control")
  func externalSelection() async throws {
    let m = ChoiceState()
    let s = try await session(m)
    let tabs = try options(s, "segment")
    let radio = try options(s, "radios")
    try await s.key(.tab)
    #expect(s.host.focusedNodeID == tabs[0].id)
    m.selected = 2
    _ = try await s.settle()
    #expect(s.host.focusedNodeID == tabs[2].id)
    try await s.key(.tab)
    #expect(s.host.focusedNodeID == radio[2].id)
    m.radio = 0
    _ = try await s.settle()
    #expect(s.host.focusedNodeID == radio[0].id)
    try await s.key(.space)
    #expect(!m.checked && m.radio == 0)
    try await s.key(.tab)
    #expect(s.focusedKey == "checkbox")
    m.radio = 2
    _ = try await s.settle()
    #expect(s.focusedKey == "checkbox")
  }

  @Test("A disabled selection navigates from the first enabled tab stop")
  func fallbackNavigation() async throws {
    let m = ChoiceState()
    m.radio = 1
    let s = try await session(m)
    let radio = try options(s, "radios")
    try await s.key(.tab)
    try await s.key(.tab)
    #expect(s.host.focusedNodeID == radio[0].id)
    try await s.key(.arrowUp)
    #expect(m.radio == 2 && s.host.focusedNodeID == radio[2].id)
  }

  @Test("Activation in the same batch as an arrow keeps its pending selection")
  func pendingActivation() async throws {
    let m = ChoiceState()
    m.selected = 1
    let s = try await session(m)
    let tabs = try options(s, "segment")
    try await s.key(.tab)
    #expect(s.host.focusedNodeID == tabs[1].id)
    try await s.host.dispatch(.key(KeyEvent(code: .arrowDown)))
    #expect(m.selected == 2)
    try await s.host.dispatch(.key(KeyEvent(code: .space)))
    #expect(m.selected == 2)
    try await s.host.dispatch(.key(KeyEvent(code: .enter)))
    #expect(m.selected == 2)
    _ = try await s.settle()
    #expect(s.host.focusedNodeID == tabs[2].id)
  }

  @Test("Disabled segments cannot start or finish a drag and cannot trap Tab")
  func disabled() async throws {
    var value = 1
    let options = [
      PickerOption(value: 0, label: "Low"),
      PickerOption(value: 1, label: "Medium", isDisabled: true),
      PickerOption(value: 2, label: "High"),
    ]
    let s = try await HeadlessSession(width: 240, height: 100) {
      VStack(spacing: 10) {
        Picker(selection: Binding(get: { value }, set: { value = $0 }), options: options)
          .pickerStyle(.segmented).frame(width: 210).id("modes")
        Picker(selection: Binding(get: { value }, set: { value = $0 }), options: options)
          .pickerStyle(.segmented).frame(width: 210).disabled(true).id("locked")
        Button("Continue") {}.id("continue")
      }
    }
    let modes = try #require(s.host.semanticTree.node(forKey: "modes"))
    try await s.key(.tab)
    #expect(s.host.focusedNodeID == modes.children.first)
    try await s.key(.tab)
    #expect(s.focusedKey == "continue")
    let p = SIMD2(modes.bounds.x + 35, modes.bounds.y + 12)
    let disabled = p + SIMD2(70, 0)
    let last = p + SIMD2(140, 0)
    try await s.drag(from: p, to: disabled)
    try await s.drag(from: disabled, to: last)
    let blocked = try s.bounds(forKey: "locked")
    try await s.click(at: SIMD2(blocked.x + 5, blocked.y + 10))
    #expect(value == 1)
    try await s.click(at: last)
    #expect(value == 2)
  }

  @Test("A label and its indicator share tracking, including outside release and reentry")
  func labels() async throws {
    let m = ChoiceState()
    let s = try await session(m)
    let outside = SIMD2<Float>(271, 165)
    for key in ["checkbox", "toggle"] {
      let rect = try s.bounds(forKey: key)
      let y = rect.y + rect.height * 0.5
      let label = SIMD2(rect.x + rect.width - 3, y)
      let mark = SIMD2(rect.x + 8, y)
      try await s.drag(from: label, to: outside)
      #expect(!m.checked)
      try await send(s, .down, label)
      try await send(s, .moved, outside)
      try await send(s, .moved, mark)
      #expect(!m.checked)
      try await send(s, .up, mark)
      #expect(m.checked)
      try await s.key(.space)
      #expect(!m.checked)
    }
    m.disabled = true
    _ = try await s.settle()
    try await s.clickKey("checkbox")
    #expect(!m.checked)
    let radio = try options(s, "radios")[0].bounds
    try await s.drag(
      from: SIMD2(radio.x + radio.width - 2, radio.y + radio.height / 2),
      to: SIMD2(radio.x + 8, radio.y + radio.height / 2)
    )
    #expect(m.radio == 0)
  }
}
