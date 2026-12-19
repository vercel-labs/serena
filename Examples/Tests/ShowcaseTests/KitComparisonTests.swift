import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaShowcase

@Suite @AppActor
struct KitComparisonTests {
  @Test("The same probe catches a one-point ring shift, lost focus and duplicate action")
  func faultDetection() async throws {
    let baseline = try await probe(nil)
    for fault in [Fault.geometry, .focus, .activation] {
      let observed = try await probe(fault)
      observed.check(against: baseline, expecting: [fault])
    }
  }

  private func probe(_ fault: Fault?) async throws -> FocusProbe {
    var writes = 0
    let session = try await HeadlessSession(width: 140, height: 80, reducedMotion: true) {
      VStack {
        Button("Send test") {
          writes += 1
          if fault == .activation { writes += 1 }
        }
        .focusable(fault != .focus)
        .offset(x: fault == .geometry ? 1 : 0)
        .id("action")
      }
      .padding(14)
    }
    return try await FocusProbe(session, key: "action", count: { writes })
  }

  @Test("Tab produces matching focus bounds with public styles", arguments: [1, 2])
  func geometry(scale: Int) async throws {
    var captures: [[FocusProbe]] = []
    for styled in [false, true] {
      let model = KitSampleModel()
      let session = try await HeadlessSession(
        width: 300, height: 270, scale: Float(scale), reducedMotion: true
      ) {
        KitSample(model: model, prefix: "sample", styled: styled, disabled: false)
          .padding(12)
          .frame(width: 300)
      }
      let action = try await FocusProbe(session, key: "sample-action", count: { model.sendCount })
      let toggle = try await FocusProbe(session, key: "sample-switch", count: { model.syncWrites })
      let row = try await FocusProbe(session, key: "sample-row", count: { model.badgeWrites })
      captures.append([action, toggle, row])
    }
    for (native, styled) in zip(captures[0], captures[1]) {
      styled.check(against: native)
    }
  }

  @Test("Pointer and keyboard input preserve the original action owners and write counts")
  func input() async throws {
    let model = KitSceneModel()
    let session = try await HeadlessSession(
      width: 300, height: 260, reducedMotion: true, preferNativeWebGPU: true
    ) {
      SampleFixture(model: model)
    }
    let host = session.host
    let labels = ["Send test", "Auto-sync", "Badges", "Badge help"]
    let keys = ["sample-action", "sample-switch", "sample-row", "sample-help"]
    let baseline = host.semanticTree
    for (index, key) in keys.enumerated() {
      let original = try #require(baseline.node(forKey: key))
      try await session.key(.tab)
      let node = try #require(host.semanticTree.node(forKey: key))
      #expect(node.id == original.id && node.id == host.focusedNodeID)
      #expect(node.label == labels[index])
      #expect(node.role == (index == 1 || index == 2 ? .switchControl : .button))
      #expect(node.supportedActions == [.press, .focus, .blur])
      try await session.key(.space)
      try #require(try await session.press(id: key))
    }
    let state = model.native
    #expect(state.sendCount == 2 && state.syncWrites == 2 && state.badgeWrites == 2)
    #expect(!state.badges && !state.sync && !state.showHelp)
    model.finish = .styled
    try await session.advance(by: .zero)
    for key in keys {
      let original = try #require(baseline.node(forKey: key))
      let styled = try #require(host.semanticTree.node(forKey: key))
      #expect(styled.label == original.label && styled.role == original.role)
      #expect(styled.bounds == original.bounds)
      #expect(styled.supportedActions == original.supportedActions)
    }
    try #require(try await session.focus(id: "sample-switch"))
    let target = host.focusedNodeID
    try await session.setTheme(.dark)
    #expect(host.focusedNodeID == target)
    try await session.key(.space)
    #expect(state.sync && state.syncWrites == 3)
    let selected = try #require(host.semanticTree.node(forKey: "sample-switch"))
    #expect(selected.states.contains(.checked) && selected.value == "on")
    try await session.setTheme(.light)
    model.disabled = true
    try await session.advance(by: .zero)
    for key in keys {
      let node = try #require(host.semanticTree.node(forKey: key))
      #expect(node.states.contains(.disabled) && !node.isFocusable)
      #expect(!node.supportedActions.contains(.press))
      #expect(try await !session.press(id: key))
      try await session.click(at: node.bounds.origin + node.bounds.size / 2)
    }
    #expect(host.semanticTree.node(forKey: "sample-switch")?.states.contains(.checked) == true)
    #expect(state.syncWrites == 3 && state.sendCount == 2 && state.badgeWrites == 2)
    #expect(!state.showHelp)
  }

  @Test("Cancellation, drag-out, and reentry are independent of finish", arguments: [false, true])
  func pointer(styled: Bool) async throws {
    let model = KitSampleModel()
    let session = try await HeadlessSession(
      width: 300, height: 260, reducedMotion: true, preferNativeWebGPU: true
    ) {
      KitSample(model: model, prefix: "sample", styled: styled, disabled: false)
        .padding(12)
        .frame(width: 300)
    }
    let host = session.host
    for key in ["sample-action", "sample-switch", "sample-row"] {
      let original = try #require(host.semanticTree.node(forKey: key))
      let inside = original.bounds.origin + original.bounds.size / 2
      let outside: SIMD2<Float> = [1, 1]
      let before = model.sendCount + model.syncWrites + model.badgeWrites
      let idle = try await session.framebuffer().region(original.bounds, scale: 1)
      var pressed: RGBA8Framebuffer?
      let events: [(PointerPhase, SIMD2<Float>)] = [
        (.moved, inside), (.down, inside), (.moved, outside), (.up, outside),
        (.down, inside), (.cancelled, inside),
        (.down, inside), (.moved, outside), (.moved, inside), (.up, inside),
      ]
      for (step, event) in events.enumerated() {
        let (phase, point) = event
        let pointer = PointerEvent(
          position: point, button: phase == .moved ? nil : .primary, phase: phase,
          timestamp: session.clock.now.seconds
        )
        try await host.dispatch(.pointer(pointer))
        try await session.advance(by: .milliseconds(8))
        let current = try #require(host.semanticTree.node(forKey: key))
        let writes = model.sendCount + model.syncWrites + model.badgeWrites
        if phase == .moved {
          let status = try #require(host.semanticTree.node(forKey: "sample-input")?.label)
          #expect(status.hasPrefix("Hover") == (point == inside))
        }
        if step == 1 || step == 8 {
          let region = try await session.framebuffer().region(original.bounds, scale: 1)
          if let pressed {
            let diff = PixelDiff.compare(pressed, region)
            #expect(diff.mismatchedPixels == 0, "\(key) reentry delta \(diff.maxChannelDelta)")
          } else {
            pressed = region
            if current.role == .button {
              let diff = PixelDiff.compare(idle, region)
              #expect(diff.mismatchedPixels > 0, "\(key) needs pressed feedback")
            }
          }
        }
        let expected = step == events.count - 1 ? before + 1 : before
        if writes != expected || current.bounds != original.bounds {
          let crop = try await session.framebuffer().region(original.bounds, scale: 1)
          Attachment.record(PNGCodec.encode(crop), named: "\(key).png")
          Attachment.record(String(describing: events[...step]), named: "pointer.txt")
        }
        #expect(writes == expected, "\(key) at \(step)")
        #expect(current.bounds == original.bounds && current.id == original.id)
        #expect(current.role == original.role && current.label == original.label)
        #expect(current.supportedActions == original.supportedActions)
        if current.role == .switchControl {
          #expect(current.states.contains(.checked) == (step == events.count - 1))
        }
      }
    }
    #expect(model.sendCount == 1 && model.syncWrites == 1 && model.badgeWrites == 1)
  }
}

private struct SampleFixture: View {
  let model: KitSceneModel

  var body: some View {
    VStack {
      KitSample(
        model: model.native, prefix: "sample", styled: model.finish == .styled,
        disabled: model.disabled
      )
      .fillCrossAxis()
    }
    .padding(12)
    .frame(width: 300)
  }
}

private enum Fault: Equatable {
  case geometry
  case focus
  case activation
}

/// Compare only the pixels changed by Tab within the target plus its focus margins.
private struct FocusProbe {
  let idle: RGBA8Framebuffer
  let focused: RGBA8Framebuffer
  let acceptsFocus: Bool
  let writes: Int

  @AppActor
  init<Root: View>(_ session: HeadlessSession<Root>, key: String, count: () -> Int) async throws {
    let node = try #require(session.host.semanticTree.node(forKey: key))
    idle = try await session.framebuffer().region(node.bounds, scale: session.scale)
    try await session.key(.tab)
    focused = try await session.framebuffer().region(node.bounds, scale: session.scale)
    acceptsFocus =
      node.isFocusable && node.supportedActions.contains(.focus)
      && session.host.focusedNodeID == node.id
    let previous = count()
    try await session.press(id: key)
    writes = count() - previous
  }

  private var ring: SIMD4<Int>? {
    var edges = SIMD4(idle.width, idle.height, -1, -1)
    for y in 0..<idle.height {
      for x in 0..<idle.width where idle.pixel(x: x, y: y) != focused.pixel(x: x, y: y) {
        edges.x = min(edges.x, x)
        edges.y = min(edges.y, y)
        edges.z = max(edges.z, x)
        edges.w = max(edges.w, y)
      }
    }
    return edges.z < 0 ? nil : edges
  }

  func check(against reference: Self, expecting expected: [Fault] = []) {
    var faults: [Fault] = []
    if !acceptsFocus || !reference.acceptsFocus {
      faults.append(.focus)
    } else if ring != reference.ring || ring == nil {
      faults.append(.geometry)
    }
    if writes != 1 || reference.writes != 1 { faults.append(.activation) }
    if faults != expected {
      Attachment.record(PNGCodec.encode(idle), named: "idle.png")
      Attachment.record(PNGCodec.encode(focused), named: "focused.png")
      Attachment.record(PNGCodec.encode(reference.focused), named: "reference.png")
      Attachment.record("Idle, Tab, semantic press. Writes \(writes).", named: "events.txt")
    }
    #expect(
      faults == expected,
      "Reference \(String(describing: reference.ring)), observed \(String(describing: ring))")
  }
}

extension RGBA8Framebuffer {
  fileprivate func region(_ rect: LayoutRect, scale: Float) -> Self {
    let margin = Int(6 * scale)
    return cropped(
      x: Int(rect.x * scale) - margin, y: Int(rect.y * scale) - margin,
      width: Int((rect.width * scale).rounded(.up)) + 2 * margin,
      height: Int((rect.height * scale).rounded(.up)) + 2 * margin
    )
  }
}
