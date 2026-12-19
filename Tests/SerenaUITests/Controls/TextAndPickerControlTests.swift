import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class ControlsModel {
  var sliderValue = 25.0
  var floatSlider: Float = 0.5
  var checked = false
  var intStep = 1
  var doubleStep = 0.5
  var radioChoice = "a"
  var segChoice = "day"
  var inlineChoice = "low"
  var menuChoice = "alpha"
  var enabled = true
  let menuState = PickerMenuState()
  var openedURLs: [String] = []
}

@AppActor
@Observable
private final class TextControlsModel {
  let editorController = TextFieldController(text: "Hello")
  var boundNotes = "Line1"
  var secret = ""
  let secretController = TextFieldController(text: "")
}

private struct SliderAndBasicView: View {
  @Bindable var model: ControlsModel
  let live: Live<Float>

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Slider(value: $model.sliderValue, in: 0...100, step: 5, liveProgress: live) {
        Text("Vol")
      }
      .frame(width: 200)
      .id("vol-slider")
      Slider(value: $model.floatSlider, in: 0...1)
        .frame(width: 100)
        .disabled(true)
        .id("disabled-slider")
      Checkbox("Accept", isOn: $model.checked).id("accept-chk")
      Stepper("Qty", value: $model.intStep, in: 0...2, step: 1).id("int-stepper")
      Stepper("Gain", value: $model.doubleStep, in: 0.0...1.0, step: 0.5).id("dbl-stepper")
      Link("Docs", destination: "https://serena.dev/docs") { model.openedURLs.append($0) }
        .id("safe-link")
      Link("Bad", destination: "javascript:alert(1)") { model.openedURLs.append($0) }
        .id("xss-link")
      Label("Status", badge: "PRO").id("badge-label")
      Label("Iconed") { Circle().fill(.white).frame(width: 10, height: 10) }.id("icon-label")
      ProgressView("Upload", value: 0.75, total: 1.0).id("det-prog")
      ProgressView(value: Double.nan, total: -5.0).id("nan-prog")
      ProgressView("Loading", phase: 0.25).id("ind-prog")
    }
    .padding(8)
    .environment(\.isEnabled, model.enabled)
  }
}

private struct PickersTestView: View {
  @Bindable var model: ControlsModel
  let radioOpts = [
    RadioOption(value: "a", label: "Alpha"),
    RadioOption(value: "b", label: "Beta", isDisabled: true),
    RadioOption(value: "c", label: "Gamma"),
  ]
  let segOpts = [
    PickerOption(value: "day", label: "Day"),
    PickerOption(value: "week", label: "Week"),
    PickerOption(value: "month", label: "Month"),
  ]
  let inlineOpts = [
    PickerOption(value: "low", label: "Low"),
    PickerOption(value: "high", label: "High"),
  ]
  let menuOpts = [
    PickerOption(value: "alpha", label: "Alpha"),
    PickerOption(value: "beta", label: "Beta"),
    PickerOption(value: "gamma", label: "Gamma"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      RadioGroup("Plan", options: radioOpts, selection: $model.radioChoice, axis: .vertical)
        .id("radio-v")
      RadioGroup(options: radioOpts, selection: $model.radioChoice, axis: .horizontal)
        .id("radio-h")
      Picker("Range", selection: $model.segChoice, options: segOpts).pickerStyle(.segmented)
        .id("seg-picker")
      Picker("Priority", selection: $model.inlineChoice, options: inlineOpts).pickerStyle(.inline)
        .id("inline-picker")
      Picker("Item", selection: $model.menuChoice, options: menuOpts, menuState: model.menuState)
        .pickerStyle(.menu).id("menu-picker")
    }
    .padding(10)
  }
}

private struct TextEditorAndSecureView: View {
  @Bindable var model: TextControlsModel

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextEditor(controller: model.editorController, placeholder: "Write", minHeight: 100)
        .frame(width: 280, height: 110)
        .id("ctrl-editor")
      TextEditor(text: $model.boundNotes, placeholder: "Notes", minHeight: 80)
        .frame(width: 280, height: 90)
        .id("bind-editor")
      SecureField("Password", text: $model.secret)
        .frame(width: 280, height: 36)
        .id("secure-bind")
      SecureField("PIN", controller: model.secretController)
        .frame(width: 280, height: 36)
        .id("secure-ctrl")
    }
    .padding(10)
  }
}

private struct ShapesAndCanvasGPUView: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 10) {
        Rectangle()
          .fill(Color(red: 1, green: 0, blue: 0, alpha: 1))
          .frame(width: 44, height: 44)
          .id("shape-rect")
        RoundedRectangle(cornerRadius: 10)
          .fill(Color(red: 0, green: 1, blue: 0, alpha: 1))
          .stroke(.white, lineWidth: 2)
          .frame(width: 44, height: 44)
          .id("shape-rrect")
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(Color(red: 0, green: 0, blue: 1, alpha: 1))
          .frame(width: 44, height: 44)
          .id("shape-squircle")
        Circle()
          .fill(Color(red: 1, green: 1, blue: 0, alpha: 1))
          .frame(width: 44, height: 44)
          .id("shape-circle")
        Capsule()
          .fill(Color(red: 0, green: 1, blue: 1, alpha: 1))
          .frame(width: 64, height: 32)
          .id("shape-capsule")
      }
      Canvas { ctx, size in
        let bars: [Float] = [0.35, 0.75, 0.55, 0.9]
        for (i, h) in bars.enumerated() {
          let barH = h * (size.y - 20)
          ctx.fillRect(
            SIMD2(Float(i) * 32 + 12, size.y - barH - 8),
            size: SIMD2(22, barH),
            color: Color(red: 0.2, green: 0.7, blue: 1.0, alpha: 1.0),
            cornerRadius: 4
          )
        }
        ctx.strokeLine(
          from: SIMD2(14, 24),
          to: SIMD2(138, 24),
          width: 4,
          color: Color(red: 1, green: 0.5, blue: 0, alpha: 1)
        )
        ctx.fillTriangle(
          SIMD2(170, 96),
          SIMD2(210, 22),
          SIMD2(248, 96),
          color: Color(red: 0.9, green: 0.02, blue: 0.8, alpha: 1)
        )
      }
      .frame(width: 260, height: 110)
      .id("gpu-canvas")
    }
    .padding(12)
    .background(.black)
  }
}

private enum ControlsTestHelpers {
  static func find(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let hit = Self.find(child, key: key) { return hit }
    }
    return nil
  }

  @AppActor
  static func click<R: View>(_ host: SerenaAppHost<R>, at pt: SIMD2<Float>, t: Double) async throws
  {
    try await host.dispatch(
      .pointer(PointerEvent(position: pt, button: .primary, phase: .down, timestamp: t)),
      at: t
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: pt, button: .primary, phase: .up, timestamp: t + 0.01)),
      at: t + 0.01
    )
  }

  static func center(_ rect: LayoutRect) -> SIMD2<Float> {
    SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
  }

  @AppActor
  static func typeText<R: View>(
    _ text: String,
    into host: SerenaAppHost<R>,
    startTime: Double
  ) async throws {
    for (idx, ch) in text.enumerated() {
      let t = startTime + Double(idx) * 0.01
      try await host.dispatch(.key(KeyEvent(code: .unknown, text: String(ch), timestamp: t)), at: t)
    }
  }
}

@Suite("SerenaUI Base Controls, Pickers, TextEditor, SecureField & Shapes")
struct TextAndPickerControlTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Slider pointer drag, step snapping, keys, semantic adjust, Live<Float>, & edge guards")
  @AppActor
  func sliderInteractionsAndGuards() async throws {
    let model = ControlsModel()
    let live = Live<Float>(0)
    let host = await SerenaAppHost.start(
      root: SliderAndBasicView(model: model, live: live),
      width: 360,
      height: 520
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(abs(live.value - 0.25) < 1e-4)

    let sliderNode = try #require(host.semanticTree.node(forKey: "vol-slider"))
    #expect(sliderNode.role == .slider && sliderNode.value == "25")

    let rect = try #require(host.layoutRect(forKey: "vol-slider"))
    let pDown = SIMD2(rect.x + rect.width * 0.52, rect.y + rect.height * 0.5)
    let pDrag = SIMD2(rect.x + rect.width * 0.78, rect.y + rect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: pDown, button: .primary, phase: .down, timestamp: 0.1)),
      at: 0.1
    )
    #expect(model.sliderValue == 50.0 && abs(live.value - 0.5) < 1e-4)
    try await host.dispatch(
      .pointer(PointerEvent(position: pDrag, button: .primary, phase: .moved, timestamp: 0.12)),
      at: 0.12
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: pDrag, button: .primary, phase: .up, timestamp: 0.14)),
      at: 0.14
    )
    #expect(model.sliderValue == 80.0 && abs(live.value - 0.8) < 1e-4)

    #expect(await host.invokeSemanticAction(.focus, on: "vol-slider"))
    try await host.dispatch(.key(KeyEvent(code: .arrowRight, timestamp: 0.2)), at: 0.2)
    #expect(model.sliderValue == 85.0)
    try await host.dispatch(.key(KeyEvent(code: .arrowLeft, timestamp: 0.22)), at: 0.22)
    #expect(model.sliderValue == 80.0)
    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.24)), at: 0.24)
    #expect(model.sliderValue == 100.0 && abs(live.value - 1.0) < 1e-4)
    try await host.dispatch(.key(KeyEvent(code: .home, timestamp: 0.26)), at: 0.26)
    #expect(model.sliderValue == 0.0 && abs(live.value - 0.0) < 1e-4)
    #expect(await host.invokeSemanticAction(.increment, on: "vol-slider"))
    #expect(model.sliderValue == 5.0)
    #expect(await host.invokeSemanticAction(.decrement, on: "vol-slider"))
    #expect(model.sliderValue == 0.0)

    let disRect = try #require(host.layoutRect(forKey: "disabled-slider"))
    try await ControlsTestHelpers.click(
      host,
      at: SIMD2(disRect.x + disRect.width * 0.9, disRect.y + disRect.height * 0.5),
      t: 0.3
    )
    #expect(model.floatSlider == 0.5)
    #expect(await host.invokeSemanticAction(.increment, on: "disabled-slider") == false)

    model.sliderValue = .nan
    _ = try await host.commitAndRender(at: 0.35)
    #expect(host.semanticTree.node(forKey: "vol-slider")?.value == "0")
    let inf = Slider(
      value: .constant(Double.infinity),
      in: (-Double.infinity)...Double.infinity,
      step: -2
    )
    #expect(inf.bounds == 0.0...1.0 && inf.step == nil)
  }

  @Test("Checkbox, Stepper, Link XSS sanitization, Label, and ProgressView")
  @AppActor
  func checkboxStepperLinkLabelAndProgress() async throws {
    let model = ControlsModel()
    let host = await SerenaAppHost.start(
      root: SliderAndBasicView(model: model, live: Live(0)),
      width: 360,
      height: 520
    )
    _ = try await host.commitAndRender(at: 0.0)

    let chkRect = try #require(host.layoutRect(forKey: "accept-chk"))
    let chk0 = try #require(ControlsTestHelpers.find(host.lowerDescriptor(), key: "accept-chk"))
    #expect(chk0.children[0].visual.canvasPrimitives.count == 1)
    try await ControlsTestHelpers.click(host, at: ControlsTestHelpers.center(chkRect), t: 0.1)
    #expect(model.checked == true)
    _ = try await host.commitAndRender(at: 0.12)
    let chk1 = try #require(ControlsTestHelpers.find(host.lowerDescriptor(), key: "accept-chk"))
    #expect(chk1.children[0].visual.canvasPrimitives.count == 3)
    #expect(host.semanticTree.node(forKey: "accept-chk")?.states.contains(.checked) == true)
    try await host.dispatch(.key(KeyEvent(code: .space, timestamp: 0.14)), at: 0.14)
    #expect(model.checked == false)

    #expect(await host.invokeSemanticAction(.increment, on: "int-stepper"))
    #expect(model.intStep == 2)
    _ = try await host.commitAndRender(at: 0.2)
    let stepMax = try #require(host.semanticTree.node(forKey: "int-stepper"))
    let incBtn = try #require(
      host.semanticTree.preOrderNodes(from: stepMax.id).first { $0.label == "Increment" }
    )
    #expect(incBtn.states.contains(.disabled))
    #expect(await host.invokeSemanticAction(.focus, on: "int-stepper"))
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.22)), at: 0.22)
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.24)), at: 0.24)
    #expect(model.intStep == 0)
    _ = try await host.commitAndRender(at: 0.26)
    let stepMin = try #require(host.semanticTree.node(forKey: "int-stepper"))
    let decBtn = try #require(
      host.semanticTree.preOrderNodes(from: stepMin.id).first { $0.label == "Decrement" }
    )
    #expect(decBtn.states.contains(.disabled))
    #expect(await host.invokeSemanticAction(.increment, on: "dbl-stepper"))
    #expect(model.doubleStep == 1.0)

    #expect(await host.invokeSemanticAction(.press, on: "safe-link"))
    #expect(await host.invokeSemanticAction(.press, on: "xss-link") == false)
    #expect(model.openedURLs == ["https://serena.dev/docs"])
    for bad in [
      "javascript:alert(1)", "vbscript:x", "data:text/html,x", "file:///etc/passwd",
      "//evil.test/x", "/\\evil.test", "https://ok.dev/a\nb",
    ] {
      #expect(Link<Text>.sanitizeURL(bad) == nil)
    }
    #expect(Link<Text>.sanitizeURL("mailto:hi@serena.dev") == "mailto:hi@serena.dev")
    #expect(Link<Text>.sanitizeURL("/docs/start") == "/docs/start")
    #expect(Link<Text>.sanitizeURL("#top") == "#top")

    #expect(host.semanticTree.node(forKey: "badge-label")?.label == "Status")
    #expect(host.semanticTree.node(forKey: "icon-label")?.label == "Iconed")
    #expect(host.semanticTree.node(forKey: "det-prog")?.value == "75%")
    #expect(host.semanticTree.node(forKey: "nan-prog")?.value == "0%")
    #expect(host.semanticTree.node(forKey: "ind-prog")?.value == "indeterminate")
    let indDesc = try #require(ControlsTestHelpers.find(host.lowerDescriptor(), key: "ind-prog"))
    #expect(indDesc.children[0].visual.canvasPrimitives.count == 12)

    model.enabled = false
    _ = try await host.commitAndRender(at: 0.4)
    #expect(await host.invokeSemanticAction(.press, on: "accept-chk") == false)
  }

  @Test("RadioGroup & Picker (.segmented, .inline, .menu open/select/Escape dismiss)")
  @AppActor
  func radioGroupAndPickerStyles() async throws {
    let model = ControlsModel()
    let host = await SerenaAppHost.start(
      root: PickersTestView(model: model),
      width: 360,
      height: 460
    )
    _ = try await host.commitAndRender(at: 0.0)

    let rg = try #require(host.semanticTree.node(forKey: "radio-v"))
    let radios = rg.children.compactMap { host.semanticTree.node(for: $0) }.filter {
      $0.role == .radio
    }
    #expect(radios.count == 3 && radios[0].states.contains(.checked))
    #expect(radios[1].states.contains(.disabled))
    #expect(await host.invokeSemanticAction(.focus, on: radios[0].id))
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.1)), at: 0.1)
    #expect(model.radioChoice == "c")
    try await host.dispatch(.key(KeyEvent(code: .arrowUp, timestamp: 0.12)), at: 0.12)
    #expect(model.radioChoice == "a")

    let seg = try #require(host.semanticTree.node(forKey: "seg-picker"))
    let week = try #require(
      seg.children.compactMap { host.semanticTree.node(for: $0) }.first { $0.label == "Week" }
    )
    #expect(await host.invokeSemanticAction(.press, on: week.id) && model.segChoice == "week")

    let inline = try #require(host.semanticTree.node(forKey: "inline-picker"))
    let high = try #require(
      inline.children.compactMap { host.semanticTree.node(for: $0) }.first { $0.label == "High" }
    )
    #expect(await host.invokeSemanticAction(.press, on: high.id) && model.inlineChoice == "high")

    #expect(host.semanticTree.node(forKey: "menu-picker.menu") == nil)
    let trigRect = try #require(host.layoutRect(forKey: "menu-picker"))
    try await ControlsTestHelpers.click(host, at: ControlsTestHelpers.center(trigRect), t: 0.2)
    #expect(model.menuState.isExpanded)
    _ = try await host.commitAndRender(at: 0.22)
    let menu = try #require(host.semanticTree.node(forKey: "menu-picker.menu"))
    #expect(menu.bounds.height > 60)
    let gamma = try #require(
      menu.children.compactMap { host.semanticTree.node(for: $0) }.first { $0.label == "Gamma" }
    )
    let gammaRect = try #require(host.layoutRect(for: NodeID(gamma.id.rawValue)))
    try await ControlsTestHelpers.click(host, at: ControlsTestHelpers.center(gammaRect), t: 0.26)
    #expect(model.menuChoice == "gamma" && !model.menuState.isExpanded)
    _ = try await host.commitAndRender(at: 0.28)
    #expect(host.semanticTree.node(forKey: "menu-picker.menu") == nil)

    try await ControlsTestHelpers.click(host, at: ControlsTestHelpers.center(trigRect), t: 0.32)
    _ = try await host.commitAndRender(at: 0.34)
    #expect(host.semanticTree.node(forKey: "menu-picker.menu") != nil)
    try await host.dispatch(.key(KeyEvent(code: .escape, timestamp: 0.36)), at: 0.36)
    #expect(!model.menuState.isExpanded)
  }
}

extension TextAndPickerControlTests {
  @Test(
    "TextEditor multiline Enter, Up/Down caret, paste newlines, & SecureField masking/clipboard")
  @AppActor
  func textEditorAndSecureField() async throws {
    let model = TextControlsModel()
    let clipboard = MemoryClipboard()
    let host = await SerenaAppHost.start(
      root: TextEditorAndSecureView(model: model),
      width: 340,
      height: 360
    )
    host.clipboard = clipboard
    _ = try await host.commitAndRender(at: 0.0)

    let editorNode = try #require(host.semanticTree.node(forKey: "ctrl-editor"))
    #expect(editorNode.role == .multilineTextField)
    #expect(await host.invokeSemanticAction(.focus, on: "ctrl-editor"))
    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.1)), at: 0.1)
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.12)), at: 0.12)
    try await ControlsTestHelpers.typeText("World", into: host, startTime: 0.14)
    #expect(model.editorController.text == "Hello\nWorld")

    try await host.dispatch(.key(KeyEvent(code: .arrowUp, timestamp: 0.3)), at: 0.3)
    try await ControlsTestHelpers.typeText("!", into: host, startTime: 0.32)
    #expect(model.editorController.text == "Hello!\nWorld")

    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.35)), at: 0.35)
    clipboard.write(.plainText("\nLine3\nLine4"))
    try await host.dispatch(
      .key(KeyEvent(code: .v, modifiers: .primaryEditing, timestamp: 0.38)), at: 0.38)
    #expect(model.editorController.text.contains("Line3\nLine4"))

    #expect(await host.invokeSemanticAction(.focus, on: "bind-editor"))
    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.42)), at: 0.42)
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.44)), at: 0.44)
    try await ControlsTestHelpers.typeText("Line2", into: host, startTime: 0.46)
    #expect(model.boundNotes == "Line1\nLine2")
    clipboard.clear()
    #expect(await host.invokeSemanticAction(.focus, on: "secure-bind"))
    try await ControlsTestHelpers.typeText("TopSecret!", into: host, startTime: 0.6)
    #expect(model.secret == "TopSecret!")
    _ = try await host.commitAndRender(at: 0.8)
    let bullets = String(repeating: "•", count: 10)
    #expect(host.semanticTree.node(forKey: "secure-bind")?.value == bullets)
    let secDesc = try #require(ControlsTestHelpers.find(host.lowerDescriptor(), key: "secure-bind"))
    #expect(
      secDesc.children[0].text?.0 == bullets && !host.semanticTreeJSON().contains("TopSecret"))

    try await host.dispatch(.key(KeyEvent(code: .a, modifiers: .primaryEditing)), at: 0.85)
    for code in [KeyCode.c, .x] {
      try await host.dispatch(.key(KeyEvent(code: code, modifiers: .primaryEditing)), at: 0.86)
    }
    #expect(clipboard.readPlainText() == nil && model.secret == "TopSecret!")

    try await host.dispatch(.key(KeyEvent(code: .backspace, timestamp: 0.91)), at: 0.91)
    #expect(model.secret.isEmpty)
    clipboard.write(.plainText("Pasted42"))
    try await host.dispatch(
      .key(KeyEvent(code: .v, modifiers: .primaryEditing, timestamp: 0.93)), at: 0.93)
    #expect(model.secret == "Pasted42")
    _ = try await host.commitAndRender(at: 0.95)
    #expect(
      host.semanticTree.node(forKey: "secure-bind")?.value == String(repeating: "•", count: 8))
  }

  @Test("Shapes & Canvas lower with zero child nodes and render crisp pixels on Metal GPU")
  @AppActor
  func shapesAndCanvasMetalGPURendering() async throws {
    let host = await SerenaAppHost.start(
      root: ShapesAndCanvasGPUView(),
      width: 320,
      height: 210,
      theme: .dark,
      preferNativeWebGPU: true
    )
    _ = try await host.commitAndRender(at: 0.0)
    let desc = host.lowerDescriptor()

    for key in [
      "shape-rect", "shape-rrect", "shape-squircle", "shape-circle", "shape-capsule", "gpu-canvas",
    ] {
      let node = try #require(ControlsTestHelpers.find(desc, key: key))
      #expect(node.children.isEmpty && !node.visual.canvasPrimitives.isEmpty)
    }

    let squircleDesc = try #require(ControlsTestHelpers.find(desc, key: "shape-squircle"))
    if case .rect(_, _, _, _, _, let radii) = squircleDesc.visual.canvasPrimitives[0] {
      #expect(radii == SIMD4(repeating: -12))
    } else {
      Issue.record("Expected .rect primitive for continuous RoundedRectangle")
    }

    let fb = await host.pipeline.framebuffer()
    let rectBox = try #require(host.layoutRect(forKey: "shape-rect"))
    let rectPx = fb.pixel(x: Int(rectBox.x + 22), y: Int(rectBox.y + 22))
    #expect(rectPx.r > 220 && rectPx.g < 30 && rectPx.b < 30)

    let circleBox = try #require(host.layoutRect(forKey: "shape-circle"))
    let circleCenter = fb.pixel(x: Int(circleBox.x + 22), y: Int(circleBox.y + 22))
    let circleCorner = fb.pixel(x: Int(circleBox.x + 2), y: Int(circleBox.y + 2))
    #expect(circleCenter.r > 220 && circleCenter.g > 220 && circleCenter.b < 30)
    #expect(circleCorner.r < 30 && circleCorner.g < 30)

    let capBox = try #require(host.layoutRect(forKey: "shape-capsule"))
    let capCenter = fb.pixel(x: Int(capBox.x + 32), y: Int(capBox.y + 16))
    #expect(capCenter.g > 220 && capCenter.b > 220 && capCenter.r < 30)

    let canvasBox = try #require(host.layoutRect(forKey: "gpu-canvas"))
    let barPx = fb.pixel(x: Int(canvasBox.x + 54), y: Int(canvasBox.y + 70))
    let linePx = fb.pixel(x: Int(canvasBox.x + 76), y: Int(canvasBox.y + 24))
    let triPx = fb.pixel(x: Int(canvasBox.x + 210), y: Int(canvasBox.y + 70))
    #expect(barPx.b > 200 && barPx.g > 140)
    #expect(linePx.r > 200 && linePx.g > 100 && linePx.b < 40)
    #expect(triPx.r > 190 && triPx.b > 170 && triPx.g < 100)
  }
}
