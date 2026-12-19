import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaRender
import SerenaTesting
import SerenaUI
import Testing

private enum Choice: String, Hashable, Sendable {
  case apple = "Apple"
  case apricot = "Apricot"
  case pear = "Pear"
  case banana = "Banana"
  case cherry = "Cherry"
}

@AppActor @Observable
private final class PopupsInputsModel {
  var seg: Choice = .apple
  var radio: Choice = .apple
  var lockedSeg: Choice = .apple
  var menuChoice: Choice = .apple
  var pickerEnabled = true
  var menuActions: [String] = []
  var disHits = 0
  var bgHits = 0
  var popOpen = false
  var popText = ""
  var ctxActions: [String] = []
  var user = ""
  var lockedText = "locked"
  var secret = ""
  var submits = 0
  var saveHits = 0
  var date = CalendarDate(clampingYear: 2024, month: 2, day: 28)
  var lockedDate = CalendarDate(clampingYear: 2024, month: 2, day: 15)
  var time = ClockTime(hour: 14, minute: 59, second: 59)
  var lockedTime = ClockTime(hour: 9, minute: 15, second: 0)
  var color = OKLCHColor(lightness: 0.5, chroma: 0.16, hue: 200, alpha: 1.0).toColor()
  var lockedColor = OKLCHColor(lightness: 0.6, chroma: 0.14, hue: 120, alpha: 1.0).toColor()
}

@AppActor @ViewBuilder
private func threeOptions() -> some View {
  Text("Apple").tag(Choice.apple)
  Text("Banana").disabled(true).tag(Choice.banana)
  Text("Cherry").tag(Choice.cherry)
}

private struct PopupsScene: View {
  @Bindable var m: PopupsInputsModel
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Picker("Seg", selection: $m.seg) { threeOptions() }.pickerStyle(.segmented).id("pk-seg")
          .accessibilityLabel("Seg")
        Picker("Dis", selection: $m.lockedSeg) { threeOptions() }.pickerStyle(.segmented)
          .disabled(true).id("pk-dis").accessibilityLabel("Dis")
        Picker("Radio", selection: $m.radio) { threeOptions() }.pickerStyle(.radioGroup)
          .id("pk-rad").accessibilityLabel("Radio")
      }
      HStack(spacing: 8) {
        Picker("Fruit", selection: $m.menuChoice) {
          Text("Apple").tag(Choice.apple)
          Text("Apricot").tag(Choice.apricot)
          Text("Pear").tag(Choice.pear)
          Text("Banana").disabled(true).tag(Choice.banana)
          Text("Cherry").tag(Choice.cherry)
        }.pickerStyle(.menu).disabled(!m.pickerEnabled).id("pm-ok").accessibilityLabel("Fruit")
        Picker("Lock", selection: $m.lockedSeg) { Text("Apple").tag(Choice.apple) }
          .pickerStyle(.menu).disabled(true).id("pm-dis").accessibilityLabel("Lock")
        Menu("Actions") {
          Button("Copy") { m.menuActions.append("copy") }.id("m-copy").accessibilityLabel("Copy")
          Button("Lock") { m.disHits += 1 }.disabled(true).id("m-dis").accessibilityLabel("Lock")
          Divider()
          Button("Delete") { m.menuActions.append("del") }.id("m-del").accessibilityLabel("Delete")
        }.id("menu-ok").accessibilityLabel("Actions")
        Menu("LockM") { Button("No") { m.disHits += 1 }.id("m-no") }.disabled(true).id("menu-dis")
          .accessibilityLabel("LockM")
      }
      HStack(spacing: 8) {
        Button("Filter") { m.popOpen.toggle() }.id("pop-btn").accessibilityLabel("Filter")
          .popover(isPresented: $m.popOpen) {
            TextField("Q", text: $m.popText).frame(width: 140).id("pop-tf").accessibilityLabel("Q")
          }
        Button("Target") {}.id("ctx-btn").accessibilityLabel("Target").contextMenu {
          Button("Rename") { m.ctxActions.append("ren") }.id("c-ren").accessibilityLabel("Rename")
          Button("Lock") { m.disHits += 1 }.disabled(true).id("c-dis").accessibilityLabel("Lock")
          Button("Archive") { m.ctxActions.append("arc") }.id("c-arc").accessibilityLabel("Archive")
        }
        Spacer()
        Button("Behind") { m.bgHits += 1 }.frame(width: 140, height: 32).id("bg-btn")
          .accessibilityLabel("Behind")
      }
    }.padding(10).id("popups-root").accessibilityLabel("Popups scene")
  }
}

private struct InputsAndRichPickersScene: View {
  @Bindable var m: PopupsInputsModel
  var body: some View {
    let minD = CalendarDate(clampingYear: 2024, month: 2, day: 10)
    let maxD = CalendarDate(clampingYear: 2024, month: 3, day: 15)
    HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 5) {
        TextField("User", text: $m.user).onSubmit { m.submits += 1 }.id("txt-user")
          .accessibilityLabel("User")
        TextField("Lock", text: $m.lockedText).disabled(true).id("txt-dis")
          .accessibilityLabel("Lock")
        SecureField("Pass", text: $m.secret).onSubmit { m.submits += 1 }.id("sec-pass")
          .accessibilityLabel("Pass")
        HStack(spacing: 6) {
          Button("Save") { m.saveHits += 1 }.id("txt-save").accessibilityLabel("Save")
          Box().frame(width: 80, height: 22).id("txt-bg")
        }
        TimeField("Time", time: $m.time, use24Hour: false, showSeconds: true, keyPrefix: "tm")
        TimeField("LockT", time: $m.lockedTime, use24Hour: false, keyPrefix: "tm-dis")
          .disabled(true)
      }
      VStack(alignment: .leading, spacing: 5) {
        DatePicker("Date", selection: $m.date, in: minD...maxD, keyPrefix: "dp")
        DatePicker("LockD", selection: $m.lockedDate, keyPrefix: "dp-dis").disabled(true)
      }
      VStack(alignment: .leading, spacing: 5) {
        ColorPicker("Accent", selection: $m.color, supportsOpacity: true, keyPrefix: "cp")
        ColorPicker("LockC", selection: $m.lockedColor, keyPrefix: "cpd").disabled(true)
      }
    }.padding(8).id("inputs-rich-root").accessibilityLabel("Inputs and rich pickers scene")
  }
}

@Suite("Pickers, Popups, Text & Rich Pickers HeadlessSession hardening")
struct ControlsPopupsAndInputsTests {
  @Test("Pickers (.segmented/.radioGroup/.menu): pointer, arrow skip, typeahead expiry & dismiss")
  @AppActor
  func pickerStylesAndPickerMenu() async throws {
    let m = PopupsInputsModel()
    let s = try await HeadlessSession(width: 640, height: 340, reducedMotion: true) {
      PopupsScene(m: m)
    }
    _ = try await s.settle()
    let before = try await s.framebuffer()

    try await s.clickChild(in: "pk-seg", role: .tab, label: "Cherry")
    #expect(m.seg == .cherry)
    try await s.key(.arrowRight)
    #expect(m.seg == .apple)
    try await s.clickChild(in: "pk-seg", role: .tab, label: "Banana")
    try await s.clickChild(in: "pk-dis", role: .tab, label: "Cherry")
    #expect(m.seg == .apple && m.lockedSeg == .apple)

    try await s.clickChild(in: "pk-rad", role: .radio, label: "Cherry")
    #expect(m.radio == .cherry)
    try await s.key(.arrowDown)
    #expect(m.radio == .apple)
    try await s.clickChild(in: "pk-rad", role: .radio, label: "Banana")
    #expect(m.radio == .apple)

    try await s.clickKey("pm-dis")
    #expect(s.host.semanticTree.node(forKey: "pm-dis.menu") == nil)
    _ = try await s.tabUntilFocused("pm-ok")
    try await s.key(.tab)
    #expect(s.focusedKey == "menu-ok")
    try await s.key(.tab, modifiers: [.shift])
    try await s.key(.space)
    #expect(s.host.semanticTree.node(forKey: "pm-ok.menu") != nil)
    for _ in 0..<3 { try await s.key(.arrowDown) }
    try await s.key(.enter)
    #expect(m.menuChoice == .cherry)

    // Typeahead cycle ("ap"+"a" -> Apricot) and true 0.6s expiry ("a" -> 700ms -> "p" -> Pear).
    try await s.key(.enter)
    try await s.type("ap")
    try await s.key(.a, text: "a")
    try await s.key(.enter)
    #expect(m.menuChoice == .apricot)
    try await s.key(.enter)
    try await s.type("a")
    _ = try await s.advance(by: .milliseconds(700))
    try await s.type("p")
    try await s.key(.space)
    #expect(m.menuChoice == .pear)

    try await s.clickKey("pm-ok")
    try await s.clickChild(in: "pm-ok.menu", role: .menuItem, label: "Banana")
    #expect(m.menuChoice == .pear && s.host.semanticTree.node(forKey: "pm-ok.menu") != nil)
    try await s.clickKey("bg-btn")
    #expect(s.host.semanticTree.node(forKey: "pm-ok.menu") == nil && m.bgHits == 0)
    try await s.clickKey("pm-ok")
    try await s.clickKey("bg-btn", button: .secondary)
    #expect(s.host.semanticTree.node(forKey: "pm-ok.menu") == nil)
    try await s.clickKey("pm-ok")
    try await s.key(.tab)
    try await s.key(.escape)
    #expect(s.host.semanticTree.node(forKey: "pm-ok.menu") == nil)
    try await s.clickKey("pm-ok")
    m.pickerEnabled = false
    _ = try await s.settle()
    #expect(s.host.semanticTree.node(forKey: "pm-ok.menu") == nil)
    #expect(PixelDiff.compare(before, try await s.framebuffer()).mismatchedPixels > 0)
  }

  @Test("Menu, Popover (focused TextField Escape) & ContextMenu: triggers, disabled & dismissal")
  @AppActor
  func menuPopoverAndContextMenu() async throws {
    let m = PopupsInputsModel()
    let s = try await HeadlessSession(width: 640, height: 340, reducedMotion: true) {
      PopupsScene(m: m)
    }
    _ = try await s.settle()

    try await s.clickKey("menu-dis")
    #expect(s.host.semanticTree.node(forKey: "menu-dis.menu") == nil)
    try await s.clickKey("menu-ok")
    try await s.clickKey("m-dis")
    #expect(m.disHits == 0 && s.host.semanticTree.node(forKey: "menu-ok.menu") != nil)
    try await s.clickKey("m-copy")
    #expect(m.menuActions == ["copy"] && s.host.semanticTree.node(forKey: "menu-ok.menu") == nil)

    _ = try await s.tabUntilFocused("menu-ok")
    try await s.key(.space)
    #expect(s.host.semanticTree.node(forKey: "menu-ok.menu") != nil)
    try await s.key(.space)
    #expect(s.host.semanticTree.node(forKey: "menu-ok.menu") == nil)
    try await s.key(.enter)
    try await s.key(.arrowUp)
    try await s.key(.enter)
    #expect(m.menuActions == ["copy", "del"])
    try await s.clickKey("menu-ok")
    try await s.clickKey("bg-btn")
    #expect(s.host.semanticTree.node(forKey: "menu-ok.menu") == nil && m.bgHits == 0)
    try await s.clickKey("menu-ok")
    try await s.clickKey("bg-btn", button: .secondary)
    #expect(s.host.semanticTree.node(forKey: "menu-ok.menu") == nil)

    try await s.clickKey("pop-btn")
    try await s.clickKey("pop-tf")
    try await s.type("swift")
    try await s.key(.escape)
    #expect(m.popText == "swift" && !m.popOpen)
    #expect(s.focusedKey == "pop-btn")
    for focusField in [false, true] {
      try await s.clickKey("pop-btn")
      if focusField { try await s.clickKey("pop-tf") }
      try await s.clickKey("bg-btn")
      #expect(!m.popOpen && m.bgHits == 0)
      #expect(s.focusedKey == "pop-btn")
    }

    try await s.clickKey("ctx-btn", button: .secondary)
    try await s.key(.arrowDown)
    try await s.key(.arrowDown)
    try await s.key(.enter)
    #expect(m.ctxActions == ["arc"] && m.disHits == 0)
    try await s.clickKey("ctx-btn")
    try await s.key(.f10, modifiers: [.shift])
    try await s.clickKey("c-dis")
    #expect(m.disHits == 0 && s.host.semanticTree.node(forKey: "ctx-btn.contextMenu") != nil)
    try await s.clickKey("bg-btn")
    #expect(s.host.semanticTree.node(forKey: "ctx-btn.contextMenu") == nil && m.bgHits == 0)
    try await s.clickKey("bg-btn")
    #expect(m.bgHits == 1)
  }

  @Test("A popover owns Escape ahead of its trigger's ancestors, after IME composition")
  @AppActor
  func popoverEscape() async throws {
    let model = PopupsInputsModel()
    var parentEscapes = 0
    let session = try await HeadlessSession(width: 640, height: 340, reducedMotion: true) {
      PopupsScene(m: model)
        .onKeyDown { key in
          guard key.code == .escape else { return false }
          parentEscapes += 1
          return true
        }
    }
    try await session.clickKey("pop-btn")
    #expect(model.popOpen && session.focusedKey == "pop-btn")
    try await session.key(.escape)
    #expect(!model.popOpen && parentEscapes == 0)
    #expect(session.focusedKey == "pop-btn")
    try await session.key(.escape)
    #expect(parentEscapes == 1)

    try await session.clickKey("pop-btn")
    try await session.clickKey("pop-tf")
    try await session.host.dispatch(.ime(.preedit("かな", 0..<3)))
    try await session.advance(by: .zero)
    try await session.key(.escape)
    #expect(model.popOpen && model.popText.isEmpty && parentEscapes == 1)
    try await session.key(.escape)
    #expect(!model.popOpen && parentEscapes == 1)
    #expect(session.focusedKey == "pop-btn")

    try await session.clickKey("pop-btn")
    try await session.clickKey("pop-tf")
    try #require(try await session.focus(id: "bg-btn"))
    model.popOpen = false
    try await session.advance(by: .zero)
    #expect(session.focusedKey == "bg-btn")
  }

  @Test("A local popover handler gets Escape without activating a background Cancel shortcut")
  @AppActor
  func popoverCancelShortcut() async throws {
    @Bindable var model = PopupsInputsModel()
    var localEscapes = 0
    let session = try await HeadlessSession(width: 360, height: 240, reducedMotion: true) {
      VStack {
        Button("Cancel") { model.bgHits += 1 }.keyboardShortcut(.cancelAction)
        Button("Filter") { model.popOpen = true }
          .id("filter")
          .popover(isPresented: $model.popOpen) {
            Button("Local") {}.id("local")
              .onKeyDown { key in
                guard key.code == .escape else { return false }
                localEscapes += 1
                return localEscapes == 1
              }
          }
      }
    }
    try await session.clickKey("filter")
    try #require(try await session.focus(id: "local"))
    try await session.key(.escape)
    #expect(model.popOpen && localEscapes == 1)
    try await session.key(.escape)
    #expect(!model.popOpen && localEscapes == 2 && model.bgHits == 0)
    try await session.key(.escape)
    #expect(model.bgHits == 1)
  }

  @Test("Text controls & Date/Time/Color pickers: focus, month-boundary arrows & disabled")
  @AppActor
  func textAndRichPickers() async throws {
    let m = PopupsInputsModel()
    let s = try await HeadlessSession(width: 820, height: 600, reducedMotion: true) {
      InputsAndRichPickersScene(m: m)
    }
    _ = try await s.settle()
    let before = try await s.framebuffer()

    try await s.clickKey("txt-user")
    try await s.type("ada")
    try await s.key(.enter)
    try await s.keyRepeat(.enter)
    try await s.clickKey("txt-bg")
    try await s.type("x")
    try await s.clickKey("txt-user")
    try await s.key(.escape)
    try await s.type("x")
    try await s.clickKey("txt-user")
    try await s.clickKey("txt-save")
    try await s.type("x")
    try await s.clickKey("txt-dis")
    try await s.type("Z")
    #expect(m.user == "ada" && m.submits == 1 && m.saveHits == 1 && m.lockedText == "locked")
    // Tab directly from txt-user skips txt-dis -> lands on sec-pass.
    try await s.clickKey("txt-user")
    try await s.key(.tab)
    #expect(s.focusedKey == "sec-pass")
    try await s.type("P@ss!")
    try await s.key(.enter)
    #expect(m.submits == 2 && s.host.semanticTree.node(forKey: "sec-pass")?.value == "•••••")
    #expect(!(try await s.treeJSON()).contains("P@ss!"))

    // DatePicker regression: day-cell click holds focus through multiple arrows & month cross.
    try await s.clickKey("dp.day.2024-02-29")
    #expect(m.date.isoString == "2024-02-29" && s.focusedKey == "dp")
    try await s.key(.arrowRight)
    #expect(m.date.isoString == "2024-03-01" && s.focusedKey == "dp")
    #expect(s.host.semanticTree.node(forKey: "dp.title")?.label == "March 2024")
    try await s.key(.arrowDown)
    #expect(m.date.isoString == "2024-03-08" && s.focusedKey == "dp")
    try await s.key(.arrowDown)
    try await s.key(.arrowRight)
    #expect(m.date.isoString == "2024-03-15")
    try await s.key(.arrowLeft)
    #expect(m.date.isoString == "2024-03-14")
    try await s.clickKey("dp.day.2024-03-20")
    try await s.clickKey("dp-dis.day.2024-02-20")
    try await s.clickKey("dp-dis.next")
    #expect(m.date.isoString == "2024-03-14" && m.lockedDate.isoString == "2024-02-15")
    #expect(s.focusedKey == nil)

    try await s.clickKey("tm.second.inc")
    try await s.clickKey("tm.ampm")
    #expect(m.time == ClockTime(hour: 3, minute: 0, second: 0))
    try await s.clickKey("tm.minute.val")
    try await s.key(.arrowUp)
    try await s.key(.arrowLeft)
    for _ in 0..<4 { try await s.key(.arrowDown) }
    try await s.clickKey("tm-dis.hour.inc")
    #expect(m.time == ClockTime(hour: 23, minute: 1, second: 0))
    #expect(m.lockedTime == ClockTime(hour: 9, minute: 15, second: 0))

    try await s.clickKey("cp.swatch.0")
    #expect(m.color == ColorPicker.defaultSwatches[0])
    let op = try s.bounds(forKey: "cp.opacity")
    try await s.drag(
      from: SIMD2(op.x + op.width * 0.8, op.y + op.height * 0.5),
      to: SIMD2(op.x + op.width * 0.25, op.y + op.height * 0.5)
    )
    let beforeL = OKLCHColor(m.color).lightness
    _ = try await s.tabUntilFocused("cp.lightness", maxSteps: 64)
    try await s.key(.arrowRight)
    let lockedBefore = m.lockedColor
    try await s.clickKey("cpd.swatch.0")
    #expect(m.color.alpha < 0.5 && OKLCHColor(m.color).lightness > beforeL)
    #expect(m.lockedColor == lockedBefore)
    #expect(PixelDiff.compare(before, try await s.framebuffer()).mismatchedPixels > 0)
  }
}
