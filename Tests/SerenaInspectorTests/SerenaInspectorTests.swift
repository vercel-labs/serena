#if canImport(NIOPosix)
  import Logging
  import NIOCore
  import NIOPosix
  import Observation
  import SerenaA11y
  import SerenaCore
  import SerenaHostSPI
  import SerenaInspector
  import SerenaRender
  import SerenaRuntime
  import SerenaUI
  import ServiceLifecycle
  import Synchronization
  import Testing

  @AppActor
  @Observable
  private final class InspectorDemoModel {
    var isOn: Bool = false
    var pressCount: Int = 0
    var note: String = ""
  }

  private struct InspectorDemoView: View {
    let model: InspectorDemoModel
    let knobs: InspectorKnobStore
    @Environment(\.theme) private var theme

    var body: some View {
      let stiffness = knobs.floatValue(for: "spring.stiffness") ?? 300.0
      VStack(spacing: theme.spacing.md) {
        Text(
          model.isOn
            ? "Lights On (\(model.pressCount), k=\(Int(stiffness)))"
            : "Lights Off (\(model.pressCount), k=\(Int(stiffness)))"
        )
        .font(theme.typography.headline)
        .id("status-label")
        Toggle("Room Light", isOn: Binding(get: { model.isOn }, set: { model.isOn = $0 }))
          .id("light-switch")
        Button("Pulse") { model.pressCount += 1 }.id("pulse-button")
        TextField(
          "Notes", text: Binding(get: { model.note }, set: { model.note = $0 }),
          prompt: Text("Type...")
        )
        .id("note-field")
      }
      .padding(theme.spacing.lg)
      .background(theme.palette.surface)
      .cornerRadius(theme.radii.lg)
      .id("demo-card")
    }
  }

  private func findNode(in tree: JSONValue, key targetKey: String) -> JSONValue? {
    if tree["key"]?.stringValue == targetKey {
      return tree
    }
    if let children = tree["children"]?.arrayValue {
      for child in children {
        if let found = findNode(in: child, key: targetKey) {
          return found
        }
      }
    }
    return nil
  }

  private final class KnobChangeRecorder: Sendable {
    private let changes = Mutex<[String]>([])

    func record(_ id: String) {
      changes.withLock { $0.append(id) }
    }

    func snapshot() -> [String] {
      changes.withLock { $0 }
    }
  }

  @Suite("SerenaInspector Live SwiftNIO + ServiceLifecycle")
  struct SerenaInspectorTests {
    init() { ensureTestGPUBackendRegistered() }
    @Test("Real Unix Domain Socket live session exercises all 10 inspector methods and cleans up")
    func unixDomainSocketFullLiveSession() async throws {
      let socketPath = TestSocketPaths.uniqueUnixSocketPath()
      let knobChanges = KnobChangeRecorder()
      let knobs = InspectorKnobStore { entry in
        knobChanges.record(entry.id)
      }
      knobs.registerFloat(
        id: "spring.stiffness",
        value: 300.0,
        min: 50.0,
        max: 800.0,
        description: "Toggle spring stiffness",
        provenance: SourceProvenance()
      )
      knobs.registerBool(id: "debug.bounds", value: false, description: "Draw layout bounds")
      knobs.registerString(id: "banner.label", value: "Ready", description: "Banner caption")

      let (model, adapter) = await makeLiveDemoAdapter(knobs: knobs)
      _ = try await adapter.commitAndRender(at: 0.0, recordTrace: true)

      let server = InspectorServer(
        transport: .unixDomainSocket(path: socketPath),
        target: adapter,
        logger: Logger(label: "serena.inspector.test.uds")
      )
      let serviceGroup = ServiceGroup(
        services: [server],
        logger: Logger(label: "serena.service-group.test.uds")
      )
      let groupTask = Task { try await serviceGroup.run() }

      let boundAddress = try await server.waitUntilListening()
      #expect(server.boundAddress == boundAddress)
      #expect(TestSocketPaths.exists(socketPath))

      let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
      do {
        try await verifyReadAndLayoutMethods(client: client)
        try await verifyKnobAndActionMethods(client: client, model: model, knobChanges: knobChanges)
        try await verifyInputDispatchMethods(client: client, model: model)
        try await verifyMotionCaptureAndTraceMethods(client: client)
      } catch {
        await client.close()
        await serviceGroup.triggerGracefulShutdown()
        _ = try? await groupTask.value
        throw error
      }

      await client.close()
      await serviceGroup.triggerGracefulShutdown()
      try await groupTask.value

      #expect(!TestSocketPaths.exists(socketPath))
    }

    @Test("Loopback TCP round-trip and JSON-RPC error codes (-32700/-32600/-32601/-32602)")
    func loopbackTCPRoundTripAndErrorCodes() async throws {
      let (_, adapter) = await makeLiveDemoAdapter(knobs: InspectorKnobStore())
      _ = try await adapter.commitAndRender(at: 0.0, recordTrace: false)

      let server = InspectorServer(
        transport: .loopbackTCP(host: "127.0.0.1", port: 0),
        target: adapter,
        maxLineBytes: 2_048,
        logger: Logger(label: "serena.inspector.test.tcp")
      )
      let serviceGroup = ServiceGroup(
        services: [server],
        logger: Logger(label: "serena.service-group.test.tcp")
      )
      let groupTask = Task { try await serviceGroup.run() }

      _ = try await server.waitUntilListening()
      let boundPort = try #require(server.boundPort)
      #expect(boundPort > 0)

      let transport = InspectorTransport.loopbackTCP(host: "127.0.0.1", port: boundPort)
      let client = try await InspectorClient.connect(to: transport)

      let ping = try await client.call(method: "inspector.ping")
      #expect(ping["version"] == .string("1.0"))
      #expect(ping["frameCount"] == .int(1))

      let parseReply = try await client.sendRawLine("{not-valid-json")
      let parseResponse = try JSONRPCResponse.parse(parseReply)
      #expect(parseResponse.id == .null)
      #expect(parseResponse.error?.code == JSONRPCError.parseError)

      let invalidReqReply = try await client.sendRawLine(
        "{\"jsonrpc\":\"1.0\",\"id\":7,\"method\":\"inspector.ping\"}"
      )
      let invalidReqResponse = try JSONRPCResponse.parse(invalidReqReply)
      #expect(invalidReqResponse.id == .int(7))
      #expect(invalidReqResponse.error?.code == JSONRPCError.invalidRequest)

      do {
        _ = try await client.call(method: "unknown.method")
        Issue.record("Expected JSONRPCError.methodNotFound")
      } catch let error as JSONRPCError {
        #expect(error.code == JSONRPCError.methodNotFound)
      }

      do {
        _ = try await client.call(method: "pick.pixel", params: .object(["x": .string("bad")]))
        Issue.record("Expected JSONRPCError.invalidParams")
      } catch let error as JSONRPCError {
        #expect(error.code == JSONRPCError.invalidParams)
      }

      await client.close()

      let oversizedClient = try await InspectorClient.connect(to: transport)
      let hugeLine = String(repeating: "a", count: 4_096)
      await #expect(throws: (any Error).self) {
        _ = try await oversizedClient.sendRawLine(hugeLine)
      }
      await oversizedClient.close()

      await serviceGroup.triggerGracefulShutdown()
      try await groupTask.value
    }

    #if !os(Windows)
      @Test("Unix Domain Socket server unlinks stale socket file before binding and on shutdown")
      func staleUnixSocketCleanup() async throws {
        let socketPath = TestSocketPaths.uniqueUnixSocketPath()
        try TestSocketPaths.createStaleUnixSocket(at: socketPath)
        #expect(TestSocketPaths.exists(socketPath))

        let (_, adapter) = await makeLiveDemoAdapter(knobs: InspectorKnobStore())
        _ = try await adapter.commitAndRender(at: 0.0, recordTrace: false)

        let server = InspectorServer(
          transport: .unixDomainSocket(path: socketPath),
          target: adapter,
          logger: Logger(label: "serena.inspector.test.stale-uds")
        )
        let serviceGroup = ServiceGroup(
          services: [server],
          logger: Logger(label: "serena.service-group.test.stale-uds")
        )
        let groupTask = Task { try await serviceGroup.run() }

        _ = try await server.waitUntilListening()
        let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
        let ping = try await client.call(method: "inspector.ping")
        #expect(ping["version"] == .string("1.0"))

        await client.close()
        await serviceGroup.triggerGracefulShutdown()
        try await groupTask.value
        #expect(!TestSocketPaths.exists(socketPath))
      }
    #endif
  }

  extension SerenaInspectorTests {
    @AppActor
    private func makeLiveDemoAdapter(
      knobs: InspectorKnobStore
    ) async -> (InspectorDemoModel, AppHostInspectorAdapter<InspectorDemoView>) {
      let model = InspectorDemoModel()
      let view = InspectorDemoView(model: model, knobs: knobs)
      let host = await SerenaAppHost.start(root: view, width: 480, height: 320, scale: 1.0)
      return (model, AppHostInspectorAdapter(host: host, knobs: knobs))
    }

    private func verifyReadAndLayoutMethods(client: InspectorClient) async throws {
      let ping = try await client.call(method: "inspector.ping")
      #expect(ping["version"] == .string("1.0"))
      #expect(ping["viewport"]?["width"]?.doubleValue == 480)
      #expect(ping["viewport"]?["height"]?.doubleValue == 320)
      #expect(ping["scale"]?.doubleValue == 1)
      #expect(ping["frameCount"] == .int(1))
      #expect(ping["needsCommit"] == .bool(false))

      let dump = try await client.call(
        method: "tree.dump",
        params: .object(["includeProvenance": .bool(true), "includeBounds": .bool(true)])
      )
      let rootTree = try #require(dump["tree"])
      let buttonNode = try #require(findNode(in: rootTree, key: "pulse-button"))
      let buttonProvenance = try #require(buttonNode["provenance"]?.stringValue)
      #expect(buttonProvenance.contains("SerenaInspectorTests/SerenaInspectorTests.swift:"))
      let bounds = try #require(buttonNode["bounds"])
      let bx = try #require(bounds["x"]?.doubleValue)
      let by = try #require(bounds["y"]?.doubleValue)
      let bw = try #require(bounds["width"]?.doubleValue)
      let bh = try #require(bounds["height"]?.doubleValue)
      #expect(bw > 0 && bh > 0)

      let pick = try await client.call(
        method: "pick.pixel",
        params: .object(["x": .double(bx + bw * 0.5), "y": .double(by + bh * 0.5)])
      )
      let hits = try #require(pick["hits"]?.arrayValue)
      let buttonHit = try #require(hits.first { $0["key"]?.stringValue == "pulse-button" })
      #expect(buttonHit["role"] == .string("button"))
      #expect(buttonHit["label"] == .string("Pulse"))
      #expect(buttonHit["rect"]?["width"]?.doubleValue == bw)
      #expect(buttonHit["instanceRange"]?["start"]?.intValue != nil)
      #expect(
        buttonHit["provenance"]?.stringValue?.contains("SerenaInspectorTests.swift:") == true
      )

      let pickedNodeID = try #require(buttonHit["nodeID"])
      let explainByKey = try await client.call(
        method: "layout.explain",
        params: .object(["key": .string("pulse-button")])
      )
      let explainByID = try await client.call(
        method: "layout.explain",
        params: .object(["nodeID": pickedNodeID])
      )
      #expect(explainByKey["display"] == .string("flex"))
      #expect(explainByKey["intrinsicSize"]?["width"]?.doubleValue != nil)
      #expect(explainByKey["clampedByMinMax"]?.boolValue != nil)
      #expect(explainByKey["flexDelta"]?.doubleValue != nil)
      #expect(explainByKey["finalRect"]?["width"]?.doubleValue == bw)
      #expect(explainByKey["reason"]?.stringValue?.isEmpty == false)
      #expect(explainByID["finalRect"] == explainByKey["finalRect"])
    }

    private func verifyKnobAndActionMethods(
      client: InspectorClient,
      model: InspectorDemoModel,
      knobChanges: KnobChangeRecorder
    ) async throws {
      let knobList = try await client.call(method: "knob.list")
      let listed = try #require(knobList["knobs"]?.arrayValue)
      #expect(listed.count == 3)
      #expect(
        listed.first { $0["id"] == .string("spring.stiffness") }?["max"]?.doubleValue == 800
      )

      let setResp = try await client.call(
        method: "knob.set",
        params: .object(["id": .string("spring.stiffness"), "value": .double(420)])
      )
      #expect(setResp["knob"]?["value"]?.doubleValue == 420)
      #expect(setResp["needsCommit"] == .bool(true))
      #expect(knobChanges.snapshot() == ["spring.stiffness"])

      let dirtyPing = try await client.call(method: "inspector.ping")
      #expect(dirtyPing["needsCommit"] == .bool(true))

      do {
        _ = try await client.call(
          method: "knob.set",
          params: .object(["id": .string("spring.stiffness"), "value": .double(9_999)])
        )
        Issue.record("Expected out-of-range knob error")
      } catch let error as JSONRPCError {
        #expect(error.code == JSONRPCError.invalidParams)
      }

      let invokeResp = try await client.call(
        method: "action.invoke",
        params: .object([
          "key": .string("light-switch"),
          "action": .string("press"),
          "recordTrace": .bool(true),
        ])
      )
      #expect(invokeResp["invoked"] == .bool(true))
      #expect(invokeResp["action"] == .string("press"))
      let switchedOn = await readModelIsOn(model)
      #expect(switchedOn)

      let updatedDump = try await client.call(method: "tree.dump")
      let updatedRoot = try #require(updatedDump["tree"])
      let statusNode = try #require(findNode(in: updatedRoot, key: "status-label"))
      #expect(statusNode["label"]?.stringValue?.contains("Lights On") == true)
      #expect(statusNode["label"]?.stringValue?.contains("k=420") == true)

      let focusResp = try await client.call(
        method: "action.invoke",
        params: .object(["key": .string("note-field"), "action": .string("focus")])
      )
      #expect(focusResp["invoked"] == .bool(true))

      let setValueResp = try await client.call(
        method: "action.invoke",
        params: .object([
          "key": .string("note-field"),
          "action": .string("setValue"),
          "value": .string("hello inspector"),
        ])
      )
      #expect(setValueResp["invoked"] == .bool(true))
      #expect(await readModelNote(model) == "hello inspector")

      let blurResp = try await client.call(
        method: "action.invoke",
        params: .object(["key": .string("note-field"), "action": .string("blur")])
      )
      #expect(blurResp["invoked"] == .bool(true))
    }

    private func verifyInputDispatchMethods(
      client: InspectorClient,
      model: InspectorDemoModel
    ) async throws {
      let explainButton = try await client.call(
        method: "layout.explain",
        params: .object(["key": .string("pulse-button")])
      )
      let rect = try #require(explainButton["finalRect"])
      let rx = try #require(rect["x"]?.doubleValue)
      let ry = try #require(rect["y"]?.doubleValue)
      let rw = try #require(rect["width"]?.doubleValue)
      let rh = try #require(rect["height"]?.doubleValue)
      let cx = rx + rw * 0.5
      let cy = ry + rh * 0.5

      let clickResp = try await client.call(
        method: "input.dispatch",
        params: .object(["kind": .string("click"), "x": .double(cx), "y": .double(cy)])
      )
      #expect(clickResp["dispatched"] == .bool(true))
      #expect(await readModelPressCount(model) == 1)

      let moveResp = try await client.call(
        method: "input.dispatch",
        params: .object(["kind": .string("move"), "x": .double(cx), "y": .double(cy)])
      )
      #expect(moveResp["dispatched"] == .bool(true))

      let keyResp = try await client.call(
        method: "input.dispatch",
        params: .object(["kind": .string("key"), "code": .string("tab")])
      )
      #expect(keyResp["dispatched"] == .bool(true))

      let scrollResp = try await client.call(
        method: "input.dispatch",
        params: .object([
          "kind": .string("scroll"),
          "x": .double(cx),
          "y": .double(cy),
          "deltaY": .double(-24),
        ])
      )
      #expect(scrollResp["dispatched"] == .bool(true))
    }

    private func verifyMotionCaptureAndTraceMethods(client: InspectorClient) async throws {
      let motion = try await client.call(
        method: "motion.inspect",
        params: .object(["key": .string("light-switch.knob")])
      )
      #expect((motion["traceFrameCount"]?.intValue ?? 0) >= 2)
      #expect(motion["latestFrame"]?["instanceCount"]?.intValue ?? 0 > 0)
      #expect(motion["node"]?["phase"]?.stringValue != nil)

      let pngResp = try await client.call(method: "capture.png")
      #expect(pngResp["format"] == .string("png"))
      #expect(pngResp["encoding"] == .string("base64"))
      #expect(pngResp["width"] == .int(480))
      #expect(pngResp["height"] == .int(320))
      let expectedByteCount = try #require(pngResp["byteCount"]?.intValue)
      let encodedPNG = try #require(pngResp["data"]?.stringValue)
      let decodedPNG = try Base64Codec.decode(encodedPNG)
      #expect(Int64(decodedPNG.count) == expectedByteCount)
      let pngMeta = try PNGCodec.validate(decodedPNG)
      #expect(pngMeta.width == 480)
      #expect(pngMeta.height == 320)
      #expect(pngMeta.bitDepth == 8)
      #expect(pngMeta.colorType == 6)

      let traceResp = try await client.call(method: "trace.export")
      #expect(traceResp["format"] == .string("jsonl"))
      #expect((traceResp["frameCount"]?.intValue ?? 0) >= 2)
      let jsonl = try #require(traceResp["jsonl"]?.stringValue)
      let traceLines = jsonl.split(separator: "\n").map(String.init)
      #expect(traceLines.count >= 3)
      let header = try JSONValue.parse(traceLines[0])
      #expect(header["type"] == .string("header"))
      #expect(header["width"] == .int(480))
      #expect(header["height"] == .int(320))
      let firstFrame = try JSONValue.parse(traceLines[1])
      #expect(firstFrame["n"] == .int(1))
      #expect((firstFrame["e"]?.arrayValue?.isEmpty) == false)
    }

    @AppActor
    private func readModelIsOn(_ model: InspectorDemoModel) -> Bool {
      model.isOn
    }

    @AppActor
    private func readModelPressCount(_ model: InspectorDemoModel) -> Int {
      model.pressCount
    }

    @AppActor
    private func readModelNote(_ model: InspectorDemoModel) -> String {
      model.note
    }
  }
#endif
