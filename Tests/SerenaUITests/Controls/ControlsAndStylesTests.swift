import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// MARK: - Helpers

private enum P23Helpers {
  static func find(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let hit = Self.find(child, key: key) { return hit }
    }
    return nil
  }

  static func collectTexts(_ node: NodeDescriptor) -> [String] {
    var out: [String] = []
    if let text = node.text?.0 { out.append(text) }
    for child in node.children { out.append(contentsOf: collectTexts(child)) }
    return out
  }

  static func countImageNodes(_ node: NodeDescriptor) -> Int {
    let own = node.visual.image != nil ? 1 : 0
    return own + node.children.reduce(0) { $0 + countImageNodes($1) }
  }

  static func center(_ rect: LayoutRect) -> SIMD2<Float> {
    SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
  }
}

// MARK: - Tests

@Suite("Interactive Controls & @Environment Style Protocols")
struct ControlsAndStylesTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Button supports ButtonRole, all 5 built-in ButtonStyles, custom isPressed, & ButtonSizing")
  @AppActor
  func buttonStylesRolesSizingAndPressedState() async throws {
    let model = Controls23Model()
    let host = await SerenaAppHost.start(
      root: ButtonStylesProbeView(model: model),
      width: 340,
      height: 460,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)
    let rootDesc = host.lowerDescriptor()

    let prominent = try #require(P23Helpers.find(rootDesc, key: "btn-prominent"))
    #expect(prominent.visual.background == Theme.light.palette.danger)

    let bordered = try #require(P23Helpers.find(rootDesc, key: "btn-bordered"))
    #expect(bordered.visual.borderWidth == 1)
    #expect(bordered.visual.borderColor == Theme.light.palette.danger)

    let plain = try #require(P23Helpers.find(rootDesc, key: "btn-plain"))
    #expect(plain.visual.background == .clear)
    #expect(plain.children.first?.text?.1.color == Theme.light.palette.danger)

    let borderless = try #require(P23Helpers.find(rootDesc, key: "btn-borderless"))
    #expect(borderless.visual.background == .clear)

    let flexRect = try #require(host.layoutRect(forKey: "btn-flex"))
    let fitRect = try #require(host.layoutRect(forKey: "btn-fit"))
    #expect(flexRect.width > 250)
    #expect(fitRect.width < flexRect.width * 0.5)

    // Custom ButtonStyle receives role + live isPressed during pointer down -> up.
    let customBefore = try #require(P23Helpers.find(rootDesc, key: "btn-custom"))
    let textsBefore = P23Helpers.collectTexts(customBefore)
    #expect(textsBefore.contains("IDLE"))
    #expect(textsBefore.contains("DESTRUCTIVE"))

    let customRect = try #require(host.layoutRect(forKey: "btn-custom"))
    let pt = P23Helpers.center(customRect)
    try await host.dispatch(
      .pointer(PointerEvent(position: pt, button: .primary, phase: .down, timestamp: 0.1)),
      at: 0.1
    )
    _ = try await host.commitAndRender(at: 0.11)
    let customPressed = try #require(P23Helpers.find(host.lowerDescriptor(), key: "btn-custom"))
    #expect(P23Helpers.collectTexts(customPressed).contains("PRESSED"))

    try await host.dispatch(
      .pointer(PointerEvent(position: pt, button: .primary, phase: .up, timestamp: 0.12)),
      at: 0.12
    )
    _ = try await host.commitAndRender(at: 0.13)
    let customAfter = try #require(P23Helpers.find(host.lowerDescriptor(), key: "btn-custom"))
    #expect(P23Helpers.collectTexts(customAfter).contains("IDLE"))
    #expect(model.buttonHits == 1)
  }

  @Test("Toggle honors Binding<Bool> and .switch, .checkbox, .button, & custom ToggleStyle")
  @AppActor
  func toggleStylesAndBindingRoundTrip() async throws {
    let model = Controls23Model()
    let host = await SerenaAppHost.start(
      root: ToggleStylesProbeView(model: model),
      width: 300,
      height: 300,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    #expect(host.semanticTree.node(forKey: "tog-switch")?.role == .switchControl)
    #expect(host.semanticTree.node(forKey: "tog-checkbox")?.role == .checkbox)
    #expect(host.semanticTree.node(forKey: "tog-button")?.role == .button)
    #expect(await host.presentedNode(forKey: "tog-switch.knob") != nil)

    let chkDesc0 = try #require(P23Helpers.find(host.lowerDescriptor(), key: "tog-checkbox"))
    #expect(chkDesc0.children[0].visual.canvasPrimitives.count == 1)

    // Toggle via .checkbox style flips shared Binding<Bool> across all styles.
    #expect(await host.invokeSemanticAction(.press, on: "tog-checkbox"))
    #expect(model.isOn == true)
    _ = try await host.commitAndRender(at: 0.05)

    let chkDesc1 = try #require(P23Helpers.find(host.lowerDescriptor(), key: "tog-checkbox"))
    #expect(chkDesc1.children[0].visual.canvasPrimitives.count == 3)
    let pillDesc1 = try #require(P23Helpers.find(host.lowerDescriptor(), key: "tog-button"))
    #expect(pillDesc1.visual.background == Theme.light.palette.accent)
    #expect(host.semanticTree.node(forKey: "custom-toggle-btn")?.label == "CUSTOM_ON")

    // Toggle via .button pill style flips back to false.
    #expect(await host.invokeSemanticAction(.press, on: "tog-button"))
    #expect(model.isOn == false)
    _ = try await host.commitAndRender(at: 0.1)
    #expect(host.semanticTree.node(forKey: "custom-toggle-btn")?.label == "CUSTOM_OFF")

    // Toggle via custom ToggleStyle flips back to true.
    #expect(await host.invokeSemanticAction(.press, on: "custom-toggle-btn"))
    #expect(model.isOn == true)
  }

  @Test("Text controls preserve caret across rebuilds, honor style, onSubmit, & AttributedString")
  @AppActor
  func textControlsRetentionStylesSubmitAndAttributedString() async throws {
    let model = Controls23Model()
    let host = await SerenaAppHost.start(
      root: TextControls23View(model: model),
      width: 340,
      height: 520,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)
    let desc0 = host.lowerDescriptor()

    let roundedDesc = try #require(P23Helpers.find(desc0, key: "tf-rounded"))
    #expect(roundedDesc.visual.borderWidth >= 1.0)
    let plainDesc = try #require(P23Helpers.find(desc0, key: "tf-plain"))
    #expect(plainDesc.visual.background == .clear && plainDesc.visual.borderWidth == 0)
    #expect(host.semanticTree.node(forKey: "custom-tf-submit-label")?.label == "submit:send")

    // Caret preservation across unrelated parent rebuilds on Binding<String> TextField.
    #expect(await host.invokeSemanticAction(.focus, on: "tf-rounded"))
    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.02)), at: 0.02)
    try await host.dispatch(.key(KeyEvent(code: .arrowLeft, timestamp: 0.03)), at: 0.03)
    try await host.dispatch(.key(KeyEvent(code: .arrowLeft, timestamp: 0.04)), at: 0.04)
    model.parentTick += 1
    _ = try await host.commitAndRender(at: 0.05)
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "X", timestamp: 0.06)), at: 0.06)
    #expect(model.username == "HelXlo")

    // Return triggers .onSubmit on horizontal TextField (and ignores key repeats).
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.07)), at: 0.07)
    try await host.dispatch(
      .key(KeyEvent(code: .enter, isRepeat: true, timestamp: 0.08)),
      at: 0.08
    )
    #expect(model.submitCount == 1)

    // Vertical TextField inserts newline on Return and does not trigger horizontal onSubmit.
    #expect(host.semanticTree.node(forKey: "tf-vertical")?.role == .multilineTextField)
    #expect(await host.invokeSemanticAction(.focus, on: "tf-vertical"))
    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.1)), at: 0.1)
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.11)), at: 0.11)
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "B", timestamp: 0.12)), at: 0.12)
    #expect(model.bio == "LineA\nB")
    #expect(model.submitCount == 1)

    // SecureField triggers .onSubmit on Return.
    #expect(await host.invokeSemanticAction(.focus, on: "sf-submit"))
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.14)), at: 0.14)
    #expect(model.secureSubmitCount == 1)

    // TextEditor(text: Binding<AttributedString>) emits rich TextSpans and syncs edits.
    let attrDesc = try #require(P23Helpers.find(host.lowerDescriptor(), key: "te-attributed"))
    #expect(attrDesc.children[0].textSpans.count == 1)
    let span = attrDesc.children[0].textSpans[0]
    #expect(span.weight == .bold && span.style == .italic && span.underline == true)
    #expect(span.strikethrough == true)

    #expect(await host.invokeSemanticAction(.focus, on: "te-attributed"))
    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.16)), at: 0.16)
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "!", timestamp: 0.17)), at: 0.17)
    let (editedPlain, editedSpans) = SerenaAttributedTextCodec.extractPlainTextAndSpans(
      from: model.richText
    )
    #expect(editedPlain == "Alpha Beta!")
    #expect(editedSpans.count == 1 && editedSpans[0].weight == .bold)

    // Unmounting Binding<String> TextField prunes its ViewStateStore-retained controller.
    let countBefore = host.subtreeCache.viewStateStore.mountedPathCount
    model.showEphemeralField = false
    _ = try await host.commitAndRender(at: 0.2)
    #expect(host.subtreeCache.viewStateStore.mountedPathCount < countBefore)
  }

  @Test("Custom TextFieldStyle tracks live isFocused, .id actions, & .onTextChange")
  @AppActor
  func customTextFieldStyleFocusAndOverlayForwarding() async throws {
    let model = Controls23Model()
    let host = await SerenaAppHost.start(
      root: TextControls23View(model: model),
      width: 340,
      height: 580,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Verify outer frame keeps its own ID while inner field gets caller's .id (no duplicate).
    let tfFrame0 = try #require(P23Helpers.find(host.lowerDescriptor(), key: "custom-tf-frame"))
    let sfFrame0 = try #require(P23Helpers.find(host.lowerDescriptor(), key: "custom-sf-frame"))
    #expect(tfFrame0.visual.borderColor == Color.gray)
    #expect(sfFrame0.visual.borderColor == Color.gray)
    #expect(host.semanticTree.node(forKey: "tf-custom")?.role == .textField)
    #expect(host.semanticTree.node(forKey: "sf-custom")?.role == .textField)

    // Focus custom TextField -> isFocused turns true (green border); typing & onTextChange fire.
    #expect(await host.invokeSemanticAction(.focus, on: "tf-custom"))
    _ = try await host.commitAndRender(at: 0.05)
    let tfFrameFocused = try #require(
      P23Helpers.find(host.lowerDescriptor(), key: "custom-tf-frame")
    )
    #expect(tfFrameFocused.visual.borderColor == Color.green)

    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.06)), at: 0.06)
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "!", timestamp: 0.07)), at: 0.07)
    #expect(model.customText == "Seed!")
    #expect(model.customTextChanges == ["Seed!"])
    #expect(await host.invokeSemanticAction(.setValue, on: "tf-custom", value: "Updated"))
    #expect(model.customText == "Updated")
    #expect(model.customTextChanges.last == "Updated")

    // Blur custom TextField -> isFocused returns false (border reverts to gray).
    #expect(await host.invokeSemanticAction(.blur, on: "tf-custom"))
    _ = try await host.commitAndRender(at: 0.10)
    let tfFrameBlurred = try #require(
      P23Helpers.find(host.lowerDescriptor(), key: "custom-tf-frame")
    )
    #expect(tfFrameBlurred.visual.borderColor == Color.gray)

    // Focus custom SecureField -> isFocused toggles false -> true -> false, typing & setValue work.
    #expect(await host.invokeSemanticAction(.focus, on: "sf-custom"))
    _ = try await host.commitAndRender(at: 0.12)
    let sfFrameFocused = try #require(
      P23Helpers.find(host.lowerDescriptor(), key: "custom-sf-frame")
    )
    #expect(sfFrameFocused.visual.borderColor == Color.green)
    #expect(host.semanticTree.node(forKey: "custom-sf-submit-label")?.label == "submit:done")

    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.13)), at: 0.13)
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "9", timestamp: 0.14)), at: 0.14)
    #expect(model.customSecret == "Pin9")
    #expect(model.customSecretChanges == ["Pin9"])
    #expect(await host.invokeSemanticAction(.setValue, on: "sf-custom", value: "Top"))
    #expect(model.customSecret == "Top")
    #expect(model.customSecretChanges.last == "Top")

    #expect(await host.invokeSemanticAction(.blur, on: "sf-custom"))
    _ = try await host.commitAndRender(at: 0.16)
    let sfFrameBlurred = try #require(
      P23Helpers.find(host.lowerDescriptor(), key: "custom-sf-frame")
    )
    #expect(sfFrameBlurred.visual.borderColor == Color.gray)
  }

  @Test("Slider supports Float/Double, ticks, min/max labels, Live<Float>, & onEditingChanged")
  @AppActor
  func sliderTicksAndEditingLifecycle() async throws {
    let model = Controls23Model()
    let live = Live<Float>(0)
    let host = await SerenaAppHost.start(
      root: SliderStepperLinkLabelView(model: model, live: live),
      width: 360,
      height: 620,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    let sliderDesc = try #require(P23Helpers.find(host.lowerDescriptor(), key: "tick-slider"))
    let sliderTexts = P23Helpers.collectTexts(sliderDesc)
    #expect(sliderTexts.contains("Volume"))
    #expect(sliderTexts.contains("0") && sliderTexts.contains("100"))
    #expect(abs(live.value - 0.5) < 1e-4)

    let sRect = try #require(host.layoutRect(forKey: "tick-slider"))
    let pStart = SIMD2(sRect.x + sRect.width * 0.7, sRect.y + sRect.height * 0.5)
    let pMid = SIMD2(sRect.x + sRect.width * 0.8, sRect.y + sRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: pStart, button: .primary, phase: .down, timestamp: 0.1)),
      at: 0.1
    )
    #expect(model.editingEvents == [true])
    try await host.dispatch(
      .pointer(PointerEvent(position: pMid, button: .primary, phase: .moved, timestamp: 0.12)),
      at: 0.12
    )
    #expect(model.editingEvents == [true])
    try await host.dispatch(
      .pointer(PointerEvent(position: pMid, button: .primary, phase: .up, timestamp: 0.14)),
      at: 0.14
    )
    #expect(model.editingEvents == [true, false])
    #expect(await host.invokeSemanticAction(.increment, on: "float-slider"))
    #expect(abs(model.floatSlider - 0.5) < 1e-5)
  }

  @Test("Stepper Strideable/closure, LabelStyle variants, & Link @Environment(\\.openURL)")
  @AppActor
  func stepperLabelAndLinkParity() async throws {
    let model = Controls23Model()
    let host = await SerenaAppHost.start(
      root: SliderStepperLinkLabelView(model: model, live: Live<Float>(0)),
      width: 360,
      height: 620,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    #expect(await host.invokeSemanticAction(.increment, on: "step-i64") && model.int64Step == 12)
    #expect(await host.invokeSemanticAction(.decrement, on: "step-f32"))
    #expect(abs(model.floatStep - 1.0) < 1e-5)
    #expect(await host.invokeSemanticAction(.increment, on: "step-closure"))
    #expect(model.customIncCount == 1)
    let closureNode = try #require(host.semanticTree.node(forKey: "step-closure"))
    let decBtn = try #require(
      host.semanticTree.preOrderNodes(from: closureNode.id).first { $0.label == "Decrement" }
    )
    #expect(decBtn.states.contains(.disabled))

    let rootDesc = host.lowerDescriptor()
    let lblBoth = try #require(P23Helpers.find(rootDesc, key: "lbl-both"))
    #expect(P23Helpers.collectTexts(lblBoth) == ["Settings"])
    #expect(P23Helpers.countImageNodes(lblBoth) == 1)

    let lblIcon = try #require(P23Helpers.find(rootDesc, key: "lbl-icon"))
    #expect(P23Helpers.collectTexts(lblIcon).isEmpty && P23Helpers.countImageNodes(lblIcon) == 1)
    #expect(host.semanticTree.node(forKey: "lbl-icon")?.label == "Files")

    let lblTitle = try #require(P23Helpers.find(rootDesc, key: "lbl-title"))
    #expect(
      P23Helpers.collectTexts(lblTitle) == ["Docs"] && P23Helpers.countImageNodes(lblTitle) == 0
    )

    let lblCustom = try #require(P23Helpers.find(rootDesc, key: "lbl-custom"))
    #expect(P23Helpers.collectTexts(lblCustom) == ["RevTitle", "RevIcon"])

    #expect(await host.invokeSemanticAction(.press, on: "link-env"))
    #expect(await host.invokeSemanticAction(.press, on: "link-label"))
    #expect(await host.invokeSemanticAction(.press, on: "link-override"))
    #expect(await host.invokeSemanticAction(.press, on: "link-xss") == false)
    #expect(await host.invokeSemanticAction(.press, on: "link-file") == false)
    #expect(
      model.openedURLs.map(\.absoluteString)
        == ["https://serena.dev/p23", "https://serena.dev/custom"]
    )
    #expect(model.customLinkURLs.map(\.absoluteString) == ["https://serena.dev/override"])
  }
}
