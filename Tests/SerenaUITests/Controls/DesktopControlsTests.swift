import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - Test Fixtures

@AppActor
@Observable
private final class Phase34FocusModel {
  var sliderValue: Double = 0.4
  var checked = true
  var stepperValue = 3
  var pickerChoice = "alpha"
  var disclosureOpen = false
  var openedURL: String?
}

private struct Phase34FocusRingScene: View {
  @Bindable var model: Phase34FocusModel

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Slider(value: $model.sliderValue, in: 0...1) {
        Text("Volume")
      }
      .id("fr-slider")

      Checkbox("Enable Sync", isOn: $model.checked)
        .id("fr-checkbox")

      Stepper("Copies", value: $model.stepperValue, in: 0...10)
        .id("fr-stepper")

      Picker(
        "Tier",
        selection: $model.pickerChoice,
        options: [
          PickerOption(value: "alpha", label: "Alpha"),
          PickerOption(value: "beta", label: "Beta"),
        ]
      )
      .pickerStyle(.menu)
      .id("fr-picker")

      DisclosureGroup("Details", isExpanded: $model.disclosureOpen) {
        Text("Inside")
      }

      Link("Docs", destination: "https://serena.dev") { url in
        model.openedURL = url
      }
      .id("fr-link")

      List {
        Text("Row 0")
          .focusable(true)
          .id("fr-row")
      }
      .frame(width: 240, height: 48)

      Checkbox("No Focus Ring", isOn: $model.checked)
        .focusEffectDisabled(true)
        .id("fr-disabled-ring")
    }
    .padding(16)
  }
}

@AppActor
@Observable
private final class Phase34SplitModel {
  var visibility: NavigationSplitViewVisibility = .all
}

private struct Phase34ThreeColumnSplitView: View {
  @Bindable var model: Phase34SplitModel
  let showsHeaderBar: Bool
  let fixedSidebar: Float?

  var body: some View {
    NavigationSplitView(
      columnVisibility: $model.visibility,
      showsHeaderBar: showsHeaderBar
    ) {
      Group {
        if let fixedSidebar {
          Text("Sidebar")
            .id("p34-sb-text")
            .navigationSplitViewColumnWidth(fixedSidebar)
        } else {
          Text("Sidebar")
            .id("p34-sb-text")
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 300)
        }
      }
    } content: {
      Text("Content")
        .id("p34-ct-text")
        .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 360)
    } detail: {
      Text("Detail")
        .id("p34-dt-text")
    }
    .navigationSplitViewStyle(.balanced)
  }
}

@AppActor
@Observable
private final class Phase34PortalPickerModel {
  var choice = "apple"
  var bottomChoice = "alpha"
}

private struct Phase34ClippedFormPickerView: View {
  @Bindable var model: Phase34PortalPickerModel

  var body: some View {
    Form {
      Section("Fruit") {
        Picker("Selection", selection: $model.choice) {
          Text("Apple").tag("apple")
          Text("Apricot").tag("apricot")
          Text("Banana").tag("banana")
          Text("Cherry").tag("cherry")
          Text("Strawberry").tag("strawberry")
        }
        .pickerStyle(.menu)
        .id("form-picker")
      }
    }
    .frame(width: 360, height: 140)
  }
}

private struct Phase34BottomEdgePickerView: View {
  @Bindable var model: Phase34PortalPickerModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Spacer()
      Picker("Bottom", selection: $model.bottomChoice) {
        Text("Alpha").tag("alpha")
        Text("Beta").tag("beta")
        Text("Gamma").tag("gamma")
        Text("Delta").tag("delta")
      }
      .pickerStyle(.menu)
      .id("bottom-picker")
    }
    .padding(12)
    .frame(width: 320, height: 220)
  }
}

private func findDesc(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
  if node.key == key { return node }
  for child in node.children {
    if let found = findDesc(child, key: key) { return found }
  }
  return nil
}

private func findDescByID(_ node: NodeDescriptor, id: NodeID) -> NodeDescriptor? {
  if node.id == id { return node }
  for child in node.children {
    if let found = findDescByID(child, id: id) { return found }
  }
  return nil
}

private func sendClick(
  _ host: SerenaAppHost<some View>,
  at pt: SIMD2<Float>,
  t: Double
) async throws {
  try await host.dispatch(
    .pointer(PointerEvent(position: pt, button: .primary, phase: .down, timestamp: t)), at: t
  )
  try await host.dispatch(
    .pointer(PointerEvent(position: pt, button: .primary, phase: .up, timestamp: t + 0.01)),
    at: t + 0.01
  )
}

private func sendDrag(
  _ host: SerenaAppHost<some View>,
  from start: SIMD2<Float>,
  to end: SIMD2<Float>,
  t: Double
) async throws {
  try await host.dispatch(
    .pointer(PointerEvent(position: start, button: .primary, phase: .down, timestamp: t)), at: t
  )
  try await host.dispatch(
    .pointer(PointerEvent(position: end, button: .primary, phase: .moved, timestamp: t + 0.02)),
    at: t + 0.02
  )
  try await host.dispatch(
    .pointer(PointerEvent(position: end, button: .primary, phase: .up, timestamp: t + 0.04)),
    at: t + 0.04
  )
}

// MARK: - Desktop controls

@Suite("Outset Focus Rings, Resizable SplitView, & Portal Picker")
struct DesktopControlsTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Global outset focus ring applies on Tab-focused controls & honors .focusEffectDisabled")
  @AppActor
  func globalFocusRingAcrossControlsAndSuppression() async throws {
    let model = Phase34FocusModel()
    let host = await SerenaAppHost.start(
      root: Phase34FocusRingScene(model: model),
      width: 360,
      height: 520,
      theme: .light,
      preferNativeWebGPU: true
    )
    _ = try await host.commitAndRender(at: 0.0)

    let keys = ["fr-picker", "fr-link", "fr-row"]
    for key in keys {
      #expect(await host.invokeSemanticAction(.focus, on: key) == true)
      _ = try await host.commitAndRender(at: 0.1)
      let desc = try #require(findDesc(host.lowerDescriptor(), key: key))
      #expect(desc.visual.focusRingColor.alpha > 0)
      #expect(desc.visual.focusRingWidth == 2.5)
      #expect(desc.visual.focusRingOutset == 2.0)
    }

    // Verify DisclosureGroup header also receives outset focus ring on focus.
    let discBtn = try #require(
      host.semanticTree.nodes.values.first { $0.role == .button && $0.label == "Details" }
    )
    #expect(await host.invokeSemanticAction(.focus, on: discBtn.id) == true)
    _ = try await host.commitAndRender(at: 0.15)
    let discDesc = try #require(
      findDescByID(host.lowerDescriptor(), id: NodeID(discBtn.id.rawValue))
    )
    #expect(discDesc.visual.focusRingColor.alpha > 0 && discDesc.visual.focusRingWidth == 2.5)

    // Verify .focusEffectDisabled(true) suppresses the outset focus ring.
    #expect(await host.invokeSemanticAction(.focus, on: "fr-disabled-ring") == true)
    _ = try await host.commitAndRender(at: 0.2)
    let suppressed = try #require(findDesc(host.lowerDescriptor(), key: "fr-disabled-ring"))
    #expect(suppressed.visual.focusRingColor.alpha == 0 && suppressed.visual.focusRingWidth == 0)
    #expect(suppressed.children.first?.visual.focusRingWidth == 0)

    // Verify Tab moves focus and paints visible focus halo pixels outside checkbox bounds on GPU.
    #expect(await host.invokeSemanticAction(.focus, on: "fr-slider") == true)
    try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: 0.25)), at: 0.25)
    _ = try await host.commitAndRender(at: 0.3)
    let cbNodeID = try #require(host.nodeID(forKey: "fr-checkbox"))
    #expect(host.focusedNodeID == SemanticNodeID(cbNodeID.rawValue))
    let checkbox = try #require(findDesc(host.lowerDescriptor(), key: "fr-checkbox"))
    let box = try #require(checkbox.children.first)
    #expect(checkbox.visual.focusRingWidth == 0)
    #expect(box.visual.focusRingWidth == 3.5 && box.visual.focusRingOutset == 3)
    #expect(box.visual.focusRingColor.alpha > 0 && box.visual.focusRingColor.alpha < 1)
    #expect(box.visual.cornerRadius == 5)
    #expect(box.style.width == .points(16) && box.style.height == .points(16))
    let cbRect = try #require(host.layoutRect(forKey: "fr-checkbox"))
    let fb = await host.pipeline.framebuffer()
    let outsidePx = fb.pixel(x: max(Int(cbRect.x) - 1, 0), y: Int(cbRect.y + cbRect.height * 0.5))
    let canvasPx = fb.pixel(x: 2, y: 2)
    #expect(outsidePx != canvasPx)
    try await sendClick(host, at: cbRect.origin + cbRect.size * 0.5, t: 0.35)
    try await host.commitAndRender(at: 0.4)
    let clicked = try #require(findDesc(host.lowerDescriptor(), key: "fr-checkbox"))
    #expect(clicked.children.first?.visual.focusRingWidth == 0)
  }

  @Test("Keyboard rings follow individual segments and radio indicators without spanning labels")
  @AppActor
  func groupFocusGeometry() async throws {
    let choices = [RadioOption(value: 0, label: "One"), RadioOption(value: 1, label: "Two")]
    let root = VStack(spacing: 16) {
      Picker("Mode", selection: .constant(1), options: choices)
        .pickerStyle(.segmented).frame(width: 160).id("modes")
      RadioGroup(options: choices, selection: .constant(0)).tint(.red).id("radios")
    }
    let host = await SerenaAppHost.start(root: root, width: 200, height: 125)
    try await host.commitAndRender()
    try await host.dispatch(.key(KeyEvent(code: .tab)))
    try await host.commitAndRender()
    let modes = try #require(findDesc(host.lowerDescriptor(), key: "modes"))
    #expect(modes.visual.focusRingWidth == 0)
    #expect(modes.children.first?.visual.focusRingWidth == 0)
    let selected = try #require(modes.children.last)
    #expect(selected.visual.focusRingWidth == 3.5 && selected.visual.focusRingOutset == 3)
    #expect(selected.visual.cornerRadius == 6)
    try await host.dispatch(.key(KeyEvent(code: .tab)))
    try await host.commitAndRender()
    let radio = try #require(findDesc(host.lowerDescriptor(), key: "radios")?.children.first)
    let dot = try #require(radio.children.first)
    #expect(radio.visual.focusRingWidth == 0)
    #expect(dot.visual.focusRingWidth == 3.5 && dot.visual.focusRingOutset == 3)
    #expect(dot.visual.focusRingColor == Color.red.scaledOpacity(by: 0.6))
    #expect(dot.visual.cornerRadius == 8)
    #expect(dot.style.width == .points(16) && dot.style.height == .points(16))
  }

  @Test("NavigationSplitView dividers clamp to columnWidth, show .colResize, & survive resize")
  @AppActor
  func navigationSplitViewResizableDividersAndHeaderToggle() async throws {
    let model = Phase34SplitModel()
    let host = await SerenaAppHost.start(
      root: Phase34ThreeColumnSplitView(model: model, showsHeaderBar: false, fixedSidebar: nil),
      width: 960,
      height: 500
    )
    _ = try await host.commitAndRender(at: 0.0)

    // showsHeaderBar: false omits the 36 pt header bar completely.
    #expect(host.semanticTree.node(forKey: "split.sidebar.toggle") == nil)
    let initSidebar = try #require(host.layoutRect(forKey: "split.sidebar"))
    let initContent = try #require(host.layoutRect(forKey: "split.content"))
    #expect(abs(initSidebar.width - 220) < 1.0)
    #expect(abs(initContent.width - 260) < 1.0)
    #expect(abs(initSidebar.y) < 1.0)

    // Hover over 8 pt invisible hit slop of sidebar divider -> .colResize cursor!
    let sbDiv = try #require(host.layoutRect(forKey: "split.divider.sidebar"))
    #expect(abs(sbDiv.width - 8.0) < 0.5)
    let divCenter = SIMD2(sbDiv.x + sbDiv.width * 0.5, sbDiv.y + 80)
    try await host.dispatch(
      .pointer(PointerEvent(position: divCenter, phase: .moved, timestamp: 0.05)), at: 0.05
    )
    #expect(host.activeCursorStyle == .colResize)

    // Click without drag must NEVER jump column width.
    try await sendClick(host, at: divCenter, t: 0.1)
    _ = try await host.commitAndRender(at: 0.12)
    #expect(abs((host.layoutRect(forKey: "split.sidebar")?.width ?? 0) - 220) < 0.5)

    // Drag sidebar divider right past max (300) -> clamped strictly to 300.
    try await sendDrag(host, from: divCenter, to: SIMD2(divCenter.x + 200, divCenter.y), t: 0.2)
    _ = try await host.commitAndRender(at: 0.26)
    #expect(abs((host.layoutRect(forKey: "split.sidebar")?.width ?? 0) - 300) < 1.0)

    // Resize viewport wider (960 -> 1260): sidebar retains exact 300 pt width, detail absorbs +300!
    try await host.dispatch(.resize(width: 1260, height: 500), at: 0.3)
    _ = try await host.commitAndRender(at: 0.32)
    #expect(abs((host.layoutRect(forKey: "split.sidebar")?.width ?? 0) - 300) < 1.0)
    #expect(abs((host.layoutRect(forKey: "split.content")?.width ?? 0) - 260) < 1.0)

    // Drag sidebar divider left past min (180) -> clamped strictly to 180.
    let sbDiv2 = try #require(host.layoutRect(forKey: "split.divider.sidebar"))
    let div2Pt = SIMD2(sbDiv2.x + sbDiv2.width * 0.5, sbDiv2.y + 80)
    try await sendDrag(host, from: div2Pt, to: SIMD2(div2Pt.x - 250, div2Pt.y), t: 0.4)
    _ = try await host.commitAndRender(at: 0.46)
    #expect(abs((host.layoutRect(forKey: "split.sidebar")?.width ?? 0) - 180) < 1.0)

    // Fixed single-arg .navigationSplitViewColumnWidth(250) locks sidebar strictly to 250.
    let fixedHost = await SerenaAppHost.start(
      root: Phase34ThreeColumnSplitView(model: model, showsHeaderBar: true, fixedSidebar: 250),
      width: 960,
      height: 500
    )
    _ = try await fixedHost.commitAndRender(at: 0.0)
    #expect(fixedHost.semanticTree.node(forKey: "split.sidebar.toggle") != nil)
    #expect(abs((fixedHost.layoutRect(forKey: "split.sidebar")?.width ?? 0) - 250) < 1.0)
  }

  @Test("Portal Picker(.menu) escapes clipped Form, flips near bottom, & supports typeahead")
  @AppActor
  func portalPickerMenuClippingFlipBackdropAndTypeahead() async throws {
    let model = Phase34PortalPickerModel()
    let host = await SerenaAppHost.start(
      root: Phase34ClippedFormPickerView(model: model),
      width: 360,
      height: 320,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Inside Form with title -> renders label on left + popup trigger on trailing side.
    let trigRect = try #require(host.layoutRect(forKey: "form-picker"))
    #expect(trigRect.x > 100)

    // Open menu via click -> portal overlay extends unclipped past the 140 pt Form height!
    try await sendClick(
      host, at: SIMD2(trigRect.x + trigRect.width * 0.5, trigRect.y + trigRect.height * 0.5), t: 0.1
    )
    _ = try await host.commitAndRender(at: 0.12)
    let menuRect = try #require(host.layoutRect(forKey: "form-picker.menu"))
    #expect(menuRect.y + menuRect.height > 140)

    // Typeahead "s" -> highlights Strawberry; Enter commits selection and closes menu!
    try await host.dispatch(.key(KeyEvent(code: .s, text: "s", timestamp: 0.2)), at: 0.2)
    try await host.dispatch(.key(KeyEvent(code: .t, text: "t", timestamp: 0.3)), at: 0.3)
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.35)), at: 0.35)
    #expect(model.choice == "strawberry")
    _ = try await host.commitAndRender(at: 0.38)
    #expect(host.semanticTree.node(forKey: "form-picker.menu") == nil)

    // Reopen, test ArrowDown + Space selection.
    try await sendClick(
      host, at: SIMD2(trigRect.x + trigRect.width * 0.5, trigRect.y + trigRect.height * 0.5), t: 0.5
    )
    _ = try await host.commitAndRender(at: 0.52)
    #expect(host.semanticTree.node(forKey: "form-picker.menu") != nil)
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.55)), at: 0.55)
    try await host.dispatch(.key(KeyEvent(code: .space, timestamp: 0.58)), at: 0.58)
    #expect(model.choice == "apple")

    // Reopen and dismiss via outside backdrop click.
    _ = try await host.commitAndRender(at: 0.6)
    try await sendClick(
      host, at: SIMD2(trigRect.x + trigRect.width * 0.5, trigRect.y + trigRect.height * 0.5),
      t: 0.65
    )
    _ = try await host.commitAndRender(at: 0.68)
    #expect(host.semanticTree.node(forKey: "form-picker.menu") != nil)
    try await sendClick(host, at: SIMD2(8, 300), t: 0.72)
    _ = try await host.commitAndRender(at: 0.75)
    #expect(host.semanticTree.node(forKey: "form-picker.menu") == nil)

    // Near bottom viewport edge -> portal menu automatically flips upward above trigger!
    let bottomHost = await SerenaAppHost.start(
      root: Phase34BottomEdgePickerView(model: model),
      width: 320,
      height: 220,
      theme: .light
    )
    _ = try await bottomHost.commitAndRender(at: 0.0)
    let botTrig = try #require(bottomHost.layoutRect(forKey: "bottom-picker"))
    #expect(botTrig.y > 150)
    try await sendClick(
      bottomHost,
      at: SIMD2(botTrig.x + botTrig.width * 0.5, botTrig.y + botTrig.height * 0.5),
      t: 0.1
    )
    _ = try await bottomHost.commitAndRender(at: 0.12)
    let flippedMenu = try #require(bottomHost.layoutRect(forKey: "bottom-picker.menu"))
    #expect(flippedMenu.y + flippedMenu.height <= botTrig.y + 1.0)

    // Escape dismisses flipped menu cleanly.
    try await bottomHost.dispatch(.key(KeyEvent(code: .escape, timestamp: 0.2)), at: 0.2)
    _ = try await bottomHost.commitAndRender(at: 0.22)
    #expect(bottomHost.semanticTree.node(forKey: "bottom-picker.menu") == nil)
  }
}
