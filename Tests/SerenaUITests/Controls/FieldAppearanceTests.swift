import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@Suite("Field and link appearance")
struct FieldAppearanceTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private func descriptor(
    _ host: SerenaAppHost<some View>, _ key: String
  ) throws -> NodeDescriptor {
    func find(_ node: NodeDescriptor) -> NodeDescriptor? {
      if node.key == key { return node }
      for child in node.children {
        if let result = find(child) { return result }
      }
      return nil
    }
    return try #require(find(host.lowerDescriptor()))
  }

  @Test("Single-line fields focus without moving text or resizing their container")
  @AppActor
  func stableFieldBounds() async throws {
    let root = VStack(spacing: 10) {
      TextField("Name", controller: TextFieldController(text: "Draft")).id("name")
      SecureField("Token", controller: TextFieldController(text: "secret")).id("token")
      TextEditor(controller: TextFieldController(text: "Notes")).id("notes")
    }
    let host = await SerenaAppHost.start(root: root, width: 300, height: 220)
    try await host.commitAndRender()
    for key in ["name", "token", "notes"] {
      let field = try #require(host.semanticTree.node(forKey: key))
      let leaf = try #require(field.children.first)
      let textBounds = try #require(host.semanticTree.node(for: leaf)?.bounds)
      let unfocused = try descriptor(host, key)
      #expect(unfocused.visual.focusRingWidth == 0)
      try #require(await host.invokeSemanticAction(.focus, on: key))
      try await host.commitAndRender()
      let focused = try descriptor(host, key)
      #expect(host.semanticTree.node(forKey: key)?.bounds == field.bounds)
      #expect(host.semanticTree.node(for: leaf)?.bounds == textBounds)
      #expect(focused.visual.borderWidth == unfocused.visual.borderWidth)
      if key == "notes" {
        #expect(focused.visual.focusRingWidth == 0)
        #expect(focused.visual.borderWidth == 0)
      } else {
        #expect(field.bounds.height == 26)
        #expect(focused.visual.borderWidth == 1)
        #expect(focused.visual.focusRingWidth == 3.5)
        #expect(focused.visual.focusRingOutset == 3)
      }
    }
  }

  @Test("Custom field styles, disabled fields and suppressed focus effects retain their settings")
  @AppActor
  func fieldOverrides() async throws {
    let root = VStack {
      SecureField("Token", text: .constant("secret"))
        .border(.red, width: 2).focusEffectDisabled().id("custom")
      TextField("Name", text: .constant("")).disabled(true).id("disabled")
      TextField("Title", text: .constant("")).textFieldStyle(.plain).id("plain")
      TextEditor(text: .constant("Notes")).border(.green, width: 1).id("editor")
    }
    let host = await SerenaAppHost.start(root: root, width: 300, height: 260, theme: .dark)
    try await host.commitAndRender()
    try #require(await host.invokeSemanticAction(.focus, on: "custom"))
    try await host.commitAndRender()
    let custom = try descriptor(host, "custom")
    #expect(custom.visual.focusRingWidth == 0)
    #expect(custom.visual.borderColor == .red)
    #expect(custom.visual.borderWidth == 2)
    #expect(try descriptor(host, "disabled").visual.background == Theme.dark.palette.surfaceSubtle)
    #expect(try descriptor(host, "plain").visual.borderWidth == 0)
    #expect(try descriptor(host, "editor").visual.borderColor == .green)
  }

  @Test("Links underline only under the pointer and preserve explicit tint")
  @AppActor
  func linkHover() async throws {
    var transitions: [Bool] = []
    let root = VStack(spacing: 10) {
      Link("Source", destination: "/code").tint(.green).id("source")
        .onHover { transitions.append($0) }
      Link("Disabled", destination: "/disabled").disabled(true).id("disabled")
    }
    let host = await SerenaAppHost.start(root: root, width: 300, height: 120)
    try await host.commitAndRender()
    let initial = try descriptor(host, "source")
    #expect(initial.text?.1.underline == false)
    #expect(initial.text?.1.color == .green)
    for key in ["source", "disabled"] {
      let bounds = try #require(host.layoutRect(forKey: key))
      let point = bounds.origin + bounds.size * 0.5
      try await host.dispatch(.pointer(.init(position: point, phase: .moved)))
      try await host.commitAndRender()
      #expect(try descriptor(host, "source").text?.1.underline == (key == "source"))
      #expect(try descriptor(host, "disabled").text?.1.underline == false)
    }
    #expect(transitions == [true, false])
  }

  @Test("Disabling a hovered link clears its underline even if the pointer leaves while disabled")
  @AppActor
  func disableHoveredLink() async throws {
    func link(disabled: Bool) -> some View {
      Link("Source", destination: "/code").disabled(disabled).id("source")
    }
    let host = await SerenaAppHost.start(root: link(disabled: false), width: 300, height: 120)
    try await host.commitAndRender()
    let bounds = try #require(host.layoutRect(forKey: "source"))
    let point = bounds.origin + bounds.size * 0.5
    try await host.dispatch(.pointer(.init(position: point, phase: .moved)))
    try await host.commitAndRender()
    #expect(try descriptor(host, "source").text?.1.underline == true)
    host.root = link(disabled: true)
    try await host.commitAndRender()
    #expect(try descriptor(host, "source").text?.1.underline == false)
    try await host.dispatch(.pointer(.init(position: point, phase: .exited)))
    host.root = link(disabled: false)
    try await host.commitAndRender()
    #expect(try descriptor(host, "source").text?.1.underline == false)
  }
}
