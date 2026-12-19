import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaTesting
import Testing

@testable import SerenaUI

@AppActor @Observable
private final class PressModel {
  var mounted = true
  var disabled = false
  var sheet = false
  var popover = false
  var activations = 0
  var hoverEvents: [Bool] = []
}

private struct PressFixture: View {
  @Bindable var model: PressModel
  @State private var hovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ObservedSubtree(id: "controls") {
        if model.mounted {
          VStack(alignment: .leading, spacing: 8) {
            Button(hovered ? "Inside" : "Outside") { model.activations += 1 }
              .frame(width: 112, height: 32)
              .onHover { inside in
                model.hoverEvents.append(inside)
                hovered = inside
              }
              .id("button")
            Toggle(
              "Power",
              isOn: Binding(
                get: { !model.activations.isMultiple(of: 2) },
                set: { _ in model.activations += 1 })
            )
            .id("switch")
          }
          .disabled(model.disabled)
        }
      }
      Button("More") {}.id("anchor")
        .popover(isPresented: $model.popover) { Button("Detail") {}.id("detail") }
    }
    .sheet(isPresented: $model.sheet) { Button("Done") {}.id("done") }
    .padding(10)
  }
}

@AppActor
@Suite("Press and hover ownership across commits")
struct PressOwnershipTests {
  private func pointer(
    _ phase: PointerPhase, at point: SIMD2<Float>, in session: HeadlessSession<some View>
  ) async throws {
    let event = PointerEvent(position: point, button: .primary, phase: phase)
    try await session.host.dispatch(.pointer(event))
    try await session.settle()
  }

  enum Interruption: CaseIterable {
    case disable, remove, sheet, popover, blur
  }

  @Test(
    "An interrupted press cannot resume when the same control returns",
    arguments: ["button", "switch"], Interruption.allCases)
  func interruption(key: String, reason: Interruption) async throws {
    let model = PressModel()
    let session = try await HeadlessSession(width: 300, height: 200, reducedMotion: true) {
      PressFixture(model: model)
    }
    let host = session.host
    let initial = try #require(host.semanticTree.node(forKey: key))
    let point = initial.bounds.origin + initial.bounds.size / 2
    try await pointer(.down, at: point, in: session)
    try #require(host.pointerArena.activePressedNodeID?.rawValue == initial.id.rawValue)
    switch reason {
    case .disable: model.disabled = true
    case .remove: model.mounted = false
    case .sheet: model.sheet = true
    case .popover: model.popover = true
    case .blur: try await host.dispatch(.focusChange(false))
    }
    try await session.settle()
    switch reason {
    case .disable:
      #expect(host.semanticTree.node(forKey: key)?.states.contains(.disabled) == true)
      model.disabled = false
    case .remove:
      #expect(host.semanticTree.node(forKey: key) == nil)
      model.mounted = true
    case .sheet:
      #expect(host.semanticTree.node(forKey: "done") != nil)
      model.sheet = false
    case .popover:
      #expect(host.semanticTree.node(forKey: "detail") != nil)
      model.popover = false
    case .blur: try await host.dispatch(.focusChange(true))
    }
    #expect(host.pointerArena.activePressedNodeID == nil)
    try await session.settle()
    let restored = try #require(host.semanticTree.node(forKey: key))
    #expect(restored.id == initial.id && restored.bounds == initial.bounds)
    try await pointer(.up, at: point, in: session)
    #expect(model.activations == 0)
    try await session.click(at: point)
    #expect(model.activations == 1)
  }

  @Test("A sheet or popover cancels a captured slider before release", arguments: [false, true])
  func sliderCapture(popover: Bool) async throws {
    @Bindable var model = PressModel()
    var value = 0.5
    var edits: [Bool] = []
    let binding = Binding(get: { value }, set: { value = $0 })
    let session = try await HeadlessSession(width: 300, height: 200, reducedMotion: true) {
      VStack {
        Slider(value: binding, in: 0...1, onEditingChanged: { edits.append($0) })
          .frame(width: 240).id("slider")
        Button("More") {}.popover(isPresented: $model.popover) { Button("Detail") {}.id("detail") }
      }
      .sheet(isPresented: $model.sheet) { Button("Done") {}.id("done") }
    }
    let rect = try session.bounds(forKey: "slider")
    let thumb = rect.origin + rect.size / 2
    try await pointer(.down, at: thumb, in: session)
    try #require(edits == [true] && value == 0.5)
    if popover { model.popover = true } else { model.sheet = true }
    try await session.settle()
    let panel = popover ? "detail" : "done"
    try #require(session.host.semanticTree.node(forKey: panel) != nil)
    #expect(edits == [true, false])
    try await pointer(.moved, at: thumb + [80, 0], in: session)
    try await pointer(.up, at: thumb + [80, 0], in: session)
    #expect(value == 0.5)
    #expect(edits == [true, false])
  }

  @Test("Disable delivers one exit and reentry follows the pointer", arguments: [true, false])
  func hover(moveAway: Bool) async throws {
    let model = PressModel()
    let session = try await HeadlessSession(width: 300, height: 200, reducedMotion: true) {
      PressFixture(model: model)
    }
    let rect = try session.bounds(forKey: "button")
    let inside = rect.origin + rect.size / 2
    let outside = SIMD2<Float>(285, 185)
    try await pointer(.moved, at: inside, in: session)
    #expect(model.hoverEvents == [true])
    model.disabled = true
    try await session.settle()
    #expect(model.hoverEvents == [true, false])
    try await pointer(.moved, at: moveAway ? outside : inside, in: session)
    #expect(model.hoverEvents == [true, false])
    model.disabled = false
    try await session.settle()
    let label = session.host.semanticTree.node(forKey: "button")?.label
    #expect(label == (moveAway ? "Outside" : "Inside"))
    try await pointer(.moved, at: inside, in: session)
    #expect(model.hoverEvents == [true, false, true])
    try await pointer(.moved, at: outside, in: session)
    #expect(model.hoverEvents == [true, false, true, false])
    #expect(model.activations == 0)
  }

  @Test("A theme commit during travel keeps the press armed", arguments: ["button", "switch"])
  func appearance(key: String) async throws {
    let model = PressModel()
    let session = try await HeadlessSession(width: 300, height: 200, reducedMotion: true) {
      PressFixture(model: model)
    }
    let rect = try session.bounds(forKey: key)
    let point = rect.origin + rect.size / 2
    try await pointer(.down, at: point, in: session)
    try await pointer(.moved, at: [285, 185], in: session)
    try await session.setTheme(.dark)
    try await pointer(.moved, at: point, in: session)
    #expect(model.activations == 0)
    try await pointer(.up, at: point, in: session)
    #expect(model.activations == 1)
  }
}
