import SerenaAppTooling
import SerenaCore
import SerenaInspector
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

private struct FixtureCounter: View {
  @State private var count = 0
  @Environment(\.theme) private var theme

  var body: some View {
    VStack {
      Button("Add") { count += 1 }
        .id("increment")
        .accessibilityLabel("Add")
      Text("private-label-\(count)").id("private-node")
    }
    .background(theme.palette.canvas)
    .id("fixture-root")
    .accessibilityLabel("Fixture")
  }
}

private struct FixtureSiblings: View {
  @State private var visible = true

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ObservedSubtree(id: "stable") {
        Color.blue.frame(width: 100, height: 10).id("stable-header")
      }
      Button("Remove") { visible = false }
        .id("remove")
        .accessibilityLabel("Remove")
      if visible {
        Color.red.frame(width: 40, height: 12).id("first").transition(.fade)
        Color.blue.frame(width: 50, height: 12).id("second").transition(.fade)
        Color.green.frame(width: 60, height: 12).id("third").transition(.fade)
      }
    }
    .frame(width: 180, height: 120, alignment: .topLeading)
    .id("siblings")
    .accessibilityLabel("Siblings")
  }
}

private struct FixtureApp: ToolingApp {
  private var scene = "missing"

  static func makeHeadlessApp(
    options: EmptyLaunchOptions, context: ToolingLaunchContext
  ) async throws -> Self {
    var app = Self()
    app.scene = context.args.scene ?? "missing"
    return app
  }

  var body: some Scene {
    Window("Main", id: "main") { Text("wrong-scene") }
    NamedScene(scene, description: "private-description") { FixtureCounter() }
      .defaultSize(width: 180, height: 120)
      .preferredColorScheme(.dark)
  }
}

private struct FixtureFiles {
  let directory: URL
  var script: String { path("private-script.json") }
  var capture: String { path("fixture.json") }
  var record: [String] {
    ["--capture-fixture", capture, "--scene", "counter", "--script", script]
  }
  var replay: [String] { ["--replay-fixture", capture] }

  init() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  }

  func path(_ name: String) -> String { directory.appendingPathComponent(name).path }
  func clean() { try? FileManager.default.removeItem(at: directory) }
}

@Suite("Opt-in test scene failure fixtures")
struct FailureFixtureTests {
  @Test("A manifest contains only the launch settings and canonical, stable synthetic input")
  @AppActor
  func sanitizedManifest() async throws {
    let files = try FixtureFiles()
    defer { files.clean() }
    let input = """
      {"notes":"private-notes","events":[
        {"action":"settle","at":0.01,"maxFrames":2},
        {"action":"move","at":0,"phase":"enter","x":12.5,"y":8,"id":"private-id"},
        {"action":"click","at":0,"button":"right","clickCount":2,"x":1,"y":2,
         "modifiers":["shift","cmd","option","control","capslock"],"text":"private-text"},
        {"action":"scroll","at":0,"phase":"may-begin","x":2,"y":1,"deltaY":0.5},
        {"action":"resize","at":0,"width":160,"height":110},
        {"action":"theme","at":0,"theme":"light"}
      ]}
      """
    try POSIXFileIO.writeUTF8(input, to: files.script)
    let result = try await SerenaAppRunner.run(FixtureApp.self, arguments: files.record)
    #expect(result.writtenFiles == [files.capture])
    let text = try POSIXFileIO.readUTF8(at: files.capture)
    #expect(!text.contains("private-"))
    #expect(!text.contains(".swift"))
    #expect(try ScriptReplay.parse(text) == ScriptReplay.parse(input))
    let json = try JSONValue.parse(text)
    #expect(json.objectValue?.count == 2)
    let manifest = try #require(json["manifest"])
    #expect(manifest["version"] == .int(1))
    #expect(manifest["scene"] == .string("counter"))
    #expect(manifest["width"] == .int(180))
    #expect(manifest["height"] == .int(120))
    #expect(manifest["theme"] == .string("dark"))
    try FileManager.default.removeItem(atPath: files.script)
    let replay = try await SerenaAppRunner.run(FixtureApp.self, arguments: files.replay)
    #expect(replay.sceneName == "counter")
    #expect(replay.writtenFiles.isEmpty)
    let contents = try FileManager.default.contentsOfDirectory(atPath: files.directory.path)
    #expect(contents == ["fixture.json"])
  }

  #if !os(WASI)
    @Test(
      "A fresh process reproduces a real click, tree, pixels and trace with explicit exports"
    )
    @AppActor
    func deterministicReplay() async throws {
      let files = try FixtureFiles()
      defer { files.clean() }
      let probe = try await HeadlessSession(width: 200, height: 150, scale: 2) { FixtureCounter() }
      let layout = try #require(try await probe.explainLayout(key: "increment"))
      let x = layout.finalRect.x + layout.finalRect.width * 0.5
      let y = layout.finalRect.y + layout.finalRect.height * 0.5
      let input = """
        [{"at":0,"action":"click","x":\(x),"y":\(y)}]
        """
      try POSIXFileIO.writeUTF8(input, to: files.script)
      let initial = try await probe.snapPNG()
      let flags = ["--size", "200x150", "--scale", "2", "--theme", "light", "--fps", "30"]
      let captured = try await SerenaAppRunner.run(
        FixtureApp.self,
        arguments: files.record + flags + [
          "--settle", "--at", "0.1", "--tree", files.path("a.json"),
          "--snap", files.path("a.png"), "--trace", files.path("a.jsonl"),
        ]
      )
      try FileManager.default.removeItem(atPath: files.script)
      let arguments =
        files.replay + [
          "--tree", files.path("b.json"), "--snap", files.path("b.png"), "--trace",
          files.path("b.jsonl"),
        ]
      try await #require(processExitsWith: .success) { [arguments = arguments as [String]] in
        _ = try await SerenaAppRunner.run(FixtureApp.self, arguments: arguments)
      }
      #expect(captured.traceFrameCount >= 4)
      let trace = try POSIXFileIO.readUTF8(at: files.path("a.jsonl"))
      #expect(try POSIXFileIO.readUTF8(at: files.path("b.jsonl")) == trace)
      let tree = try POSIXFileIO.readUTF8(at: files.path("a.json"))
      #expect(tree.contains("private-label-1"))
      #expect(try POSIXFileIO.readUTF8(at: files.path("b.json")) == tree)
      let png = try POSIXFileIO.readBytes(at: files.path("a.png"))
      #expect(try PNGCodec.validate(png).width == 400)
      #expect(png != initial)
      #expect(try POSIXFileIO.readBytes(at: files.path("b.png")) == png)
      #expect(try !POSIXFileIO.readUTF8(at: files.capture).contains("private-"))
    }

    @Test(
      "Incremental sibling exits keep presentation order and fractional scale across processes"
    )
    @AppActor
    func siblingExits() async throws {
      let files = try FixtureFiles()
      defer { files.clean() }
      let probe = try await HeadlessSession(width: 180, height: 120, scale: 0.25) {
        FixtureSiblings()
      }
      let button = try #require(try await probe.explainLayout(key: "remove"))
      let x = button.finalRect.x + button.finalRect.width * 0.5
      let y = button.finalRect.y + button.finalRect.height * 0.5
      try await probe.click(at: SIMD2(x, y))
      #expect(probe.host.lastCommitKind == .delta)
      let input = """
        [{"action":"click","at":0,"x":\(x),"y":\(y)},{"action":"settle","at":0.05}]
        """
      try POSIXFileIO.writeUTF8(input, to: files.script)
      let flags = ["--size", "180x120", "--scale", "0.25", "--trace", files.path("a.jsonl")]
      try await Self.runSiblingScene(files.record + flags)
      let arguments = files.replay + ["--trace", files.path("b.jsonl")]
      try await #require(processExitsWith: .success) { [arguments = arguments as [String]] in
        try await FailureFixtureTests.runSiblingScene(arguments)
      }
      let trace = try POSIXFileIO.readUTF8(at: files.path("a.jsonl"))
      let replayed = try POSIXFileIO.readUTF8(at: files.path("b.jsonl"))
      #expect(trace == replayed)
      let frames = try trace.split(separator: "\n").map { try JSONValue.parse(String($0)) }
      #expect(frames.first?["scale"]?.doubleValue == 0.25)
      let exiting = frames.compactMap { frame in
        frame["e"]?.arrayValue?.filter { $0["p"] == .string("exiting") }
      }.first { !$0.isEmpty }
      let siblings = try #require(exiting)
      #expect(siblings.compactMap { $0["w"]?.intValue } == [40, 50, 60])
      let removed = frames.flatMap { $0["g"]?.arrayValue ?? [] }
      #expect(
        Set(removed.compactMap(\.intValue)) == Set(siblings.compactMap { $0["id"]?.intValue })
      )
    }

    private static func runSiblingScene(_ arguments: [String]) async throws {
      _ = try await SerenaAppRunner.run(
        sceneName: "counter", arguments: arguments, dropExecutableName: false
      ) { FixtureSiblings() }
    }
  #endif

  @Test("Unsafe actions, unknown actions and invalid settings fail without exporting anything")
  @AppActor
  func rejectUnsafeInput() async throws {
    let files = try FixtureFiles()
    defer { files.clean() }
    for action in [
      #""action":"type","text":"private-value""#,
      #""action":"key","code":"a","text":"private-value""#,
      #""action":"key","code":"a""#,
      #""action":"press","id":"private-value""#,
      #""action":"focus","id":"private-value""#,
      #""action":"private-value""#,
      #""action":"resize","width":8192,"height":8192"#,
      #""action":"scroll","x":0,"y":0,"dx":1e30"#,
      #""action":"settle","maxFrames":99999"#,
    ] {
      try POSIXFileIO.writeUTF8("[{\"at\":0,\(action)}]", to: files.script)
      do {
        _ = try await SerenaAppRunner.run(
          FixtureApp.self, arguments: files.record + ["--snap", files.path("private.png")]
        )
        Issue.record("Fixture accepted disallowed action")
      } catch let error as AppRunnerError {
        #expect(!error.description.contains("private-value"))
      }
      #expect(!POSIXFileIO.fileExists(at: files.capture))
      #expect(!POSIXFileIO.fileExists(at: files.path("private.png")))
    }
  }

  @Test("Replays revalidate the version, events, viewport, frame budget and trace mode")
  @AppActor
  func rejectMalformedReplay() async throws {
    let files = try FixtureFiles()
    defer { files.clean() }
    try POSIXFileIO.writeUTF8(#"[{"action":"settle","at":0}]"#, to: files.script)
    _ = try await SerenaAppRunner.run(FixtureApp.self, arguments: files.record)
    let text = try POSIXFileIO.readUTF8(at: files.capture)
    let json = try JSONValue.parse(text)
    let manifest = try #require(json["manifest"]?.objectValue)
    let events = try #require(json["events"])
    let sensitive: JSONValue = .object([
      "action": .string("type"), "text": .string("private-input"), "at": .int(0),
    ])
    let patches: [[String: JSONValue]] = [
      ["version": .int(9)], ["width": .int(240)], ["fps": .int(0)], ["traced": .bool(true)],
      ["scale": .int(999)], ["scene": .string("private/path")], [:],
    ]
    for patch in patches {
      let changed = manifest.merging(patch) { _, new in new }
      let malformed = JSONValue.object([
        "manifest": .object(changed), "events": patch.isEmpty ? .array([sensitive]) : events,
      ])
      try POSIXFileIO.writeUTF8(malformed.encode(), to: files.capture)
      await #expect(throws: AppRunnerError.self) {
        try await SerenaAppRunner.run(FixtureApp.self, arguments: files.replay)
      }
    }
  }

  @Test("Custom scene themes require an explicit preset instead of a lossy replay")
  @AppActor
  func requireThemePreset() async throws {
    let files = try FixtureFiles()
    defer { files.clean() }
    try POSIXFileIO.writeUTF8(#"[{"action":"settle","at":0}]"#, to: files.script)
    var custom = Theme.dark
    custom.palette.canvas = Theme.light.palette.canvas
    let scene = AppSceneEntry(name: "counter", defaultTheme: custom) { FixtureCounter() }
    await #expect(throws: AppRunnerError.self) {
      try await SerenaAppRunner.run(
        scenes: [scene], arguments: files.record, dropExecutableName: false
      )
    }
    #expect(!POSIXFileIO.fileExists(at: files.capture))
    let result = try await SerenaAppRunner.run(
      scenes: [scene], arguments: files.record + ["--theme", "dark"], dropExecutableName: false
    )
    #expect(result.writtenFiles == [files.capture])
  }

  @Test("Missing, non-regular and oversized input are CLI errors before any exports")
  @AppActor
  func readFailures() async throws {
    let files = try FixtureFiles()
    defer { files.clean() }
    let large = files.path("too-big.json")
    try POSIXFileIO.writeBytes(Array(repeating: 32, count: 1_048_577), to: large)
    let snapshot = files.path("private.png")
    for input in [files.script, files.directory.path, large] {
      for flag in ["--script", "--replay-fixture"] {
        var arguments = [flag, input, "--snap", snapshot]
        if flag == "--script" {
          arguments += ["--capture-fixture", files.capture, "--scene", "counter"]
        }
        do {
          _ = try await SerenaAppRunner.run(FixtureApp.self, arguments: arguments)
          Issue.record("Expected invalid input file to fail")
        } catch AppRunnerError.invalidCLIArgs(.invalidArgument(let message)) {
          #expect(message.contains("Cannot read \(flag) input"))
          #expect(message.contains("regular file of at most 1 MiB"))
          #expect(!message.contains(input))
        }
        #expect(!POSIXFileIO.fileExists(at: files.capture))
        #expect(!POSIXFileIO.fileExists(at: snapshot))
      }
    }
  }

  @Test("Fixture modes are headless and reject competing options, paths and defaults")
  func validateFlags() throws {
    let files = try FixtureFiles()
    defer { files.clean() }
    #expect(try !CLIArgs.parse(files.record).shouldRunLiveWindow(isHeadlessEnvSet: false))
    #expect(try !CLIArgs.parse(files.replay).shouldRunLiveWindow(isHeadlessEnvSet: false))
    for flags in [
      files.record + files.replay, files.record + ["--hot-tokens", "tokens.json"],
      files.record + ["--title", "private"], files.replay + ["--scene", "other"],
      files.replay + ["--window"], files.replay + ["--fps=60"], files.replay + files.replay,
      files.replay + ["--extra"], files.replay + ["--snap", files.capture],
      files.record + ["--tree", files.path("Fixture.json")],
      ["--capture-fixture", files.capture, "--script", files.script],
    ] {
      #expect(throws: CLIArgsError.self) { try CLIArgs.parse(flags) }
    }
  }
}
