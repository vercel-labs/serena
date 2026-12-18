import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@testable import SerenaInspector

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

private struct StaticRegressionView: View {
  var body: some View {
    VStack {
      Text("Static").id("reg-static-text")
      Button("OK") {}.frame(minWidth: 80, minHeight: 32).id("reg-ok-btn")
    }
    .padding(8)
    .id("reg-root")
  }
}

private final class PingEchoTarget: InspectorTarget {
  func handle(method: String, params: JSONValue?) async throws -> JSONValue {
    .object(["ok": .bool(true), "method": .string(method)])
  }
}

@safe
private enum InspectorRegressionPOSIX {
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    static func makeFIFO(at path: String) -> Bool {
      path.withCString { ptr in
        unsafe mkfifo(ptr, 0o600) == 0
      }
    }
  #endif
}

@Suite("Inspector input validation and capture bounds")
struct InspectorRegressionTests {
  init() { ensureTestGPUBackendRegistered() }
  @Test("Blocker 1: pixel.diff rejects POSIX FIFO without hanging, directories, caps, and bad PNG")
  @AppActor
  func pixelDiffRejectsFIFODirectoryOversizeAndCorruptInput() async throws {
    let tmpDir = FileManager.default.temporaryDirectory.path
    let base = "\(tmpDir)/serena-p43-b1-\(UInt32.random(in: 100_000...999_999))"
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: base) }

    let host = await SerenaAppHost.start(
      root: StaticRegressionView(), width: 80, height: 60, scale: 1.0, preferNativeWebGPU: false
    )
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try await adapter.commitAndRender(recordTrace: false)

    // 1. Directory rejected immediately with -32602.
    await expectInvalidParams {
      _ = try await adapter.handle(
        method: "pixel.diff", params: .object(["baselinePath": .string(base)])
      )
    }

    // 2. POSIX FIFO rejected immediately via O_NONBLOCK + fstat without blocking.
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fifoPath = "\(base)/pipe.png"
      #expect(InspectorRegressionPOSIX.makeFIFO(at: fifoPath))
      await expectInvalidParams {
        _ = try await adapter.handle(
          method: "pixel.diff", params: .object(["baselinePath": .string(fifoPath)])
        )
      }
    #endif

    // 3. Byte cap enforced strictly when reading a regular baseline file.
    let smallFile = "\(base)/small.bin"
    try Data(repeating: 0x41, count: 64).write(to: URL(fileURLWithPath: smallFile))
    #expect(throws: JSONRPCError.self) {
      _ = try InspectorVisualAuditCodec.readBoundedRegularFile(at: smallFile, maxBytes: 16)
    }
    let exactBytes = try InspectorVisualAuditCodec.readBoundedRegularFile(
      at: smallFile, maxBytes: 64
    )
    #expect(exactBytes.count == 64)

    // 4. Corrupt base64 and corrupt PNG bytes fail with JSONRPCError(-32602).
    await expectInvalidParams {
      _ = try await adapter.handle(
        method: "pixel.diff", params: .object(["baselineBase64": .string("!!!not-base64!!!")])
      )
    }
    let badPNG = Base64Codec.encode([0x00, 0x01, 0x02, 0x03])
    await expectInvalidParams {
      _ = try await adapter.handle(
        method: "pixel.diff", params: .object(["baselineBase64": .string(badPNG)])
      )
    }
  }

  @Test("Blocker 2: drawOutline handles extreme coordinates, bad scales, and off-screen clipping")
  func drawOutlineSafeAgainstOverflowAndOffscreenRects() {
    let clear = RGBA8Pixel(r: 10, g: 20, b: 30, a: 255)
    let stroke = RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
    let baseline = RGBA8Framebuffer(width: 40, height: 30, clear: clear)
    var fb = baseline

    // Non-finite, zero, and negative scales must be complete no-ops.
    let normal = LayoutRect(x: 5, y: 5, width: 10, height: 10)
    for badScale in [0.0, -1.0, .nan, .infinity, -.infinity] {
      InspectorVisualAuditCodec.drawOutline(
        in: &fb, rect: normal, scale: badScale, color: stroke, thickness: 1
      )
    }
    #expect(fb == baseline)

    // Completely off-screen negative, past-edge, and 1e30 / greatestFiniteMagnitude rects.
    let offscreenRects: [LayoutRect] = [
      LayoutRect(x: -50, y: 5, width: 20, height: 10),
      LayoutRect(x: 50, y: 5, width: 20, height: 10),
      LayoutRect(x: 5, y: -40, width: 10, height: 10),
      LayoutRect(x: 5, y: 40, width: 10, height: 10),
      LayoutRect(x: 1e30, y: 0, width: 10, height: 10),
      LayoutRect(x: -1e30, y: 0, width: 10, height: 10),
      LayoutRect(x: Float.greatestFiniteMagnitude, y: 0, width: 10, height: 10),
    ]
    for rect in offscreenRects {
      InspectorVisualAuditCodec.drawOutline(
        in: &fb, rect: rect, scale: 1.0, color: stroke, thickness: 1
      )
    }
    #expect(fb == baseline)

    // Huge spanning rect (-1e30...greatestFiniteMagnitude) clamps safely in Double before Int.
    var spanFB = baseline
    InspectorVisualAuditCodec.drawOutline(
      in: &spanFB,
      rect: LayoutRect(
        x: -1e30,
        y: -1e30,
        width: Float.greatestFiniteMagnitude,
        height: Float.greatestFiniteMagnitude
      ),
      scale: 1.0,
      color: stroke,
      thickness: 1
    )
    #expect(spanFB.pixel(x: 0, y: 0) == stroke)

    // Partially off-screen rect clips cleanly to framebuffer bounds.
    var partialFB = baseline
    InspectorVisualAuditCodec.drawOutline(
      in: &partialFB,
      rect: LayoutRect(x: -5, y: -5, width: 15, height: 15),
      scale: 1.0,
      color: stroke,
      thickness: 1
    )
    #expect(partialFB.pixel(x: 0, y: 0) == stroke)
    #expect(partialFB.pixel(x: 9, y: 9) == stroke)
    #expect(partialFB.pixel(x: 20, y: 20) == clear)
  }

  @Test("Blocker 3: capture.strip enforces 64 MiB byte cap and validates early before stepping")
  @AppActor
  func captureStripByteCapAndEarlyValidation() async throws {
    // Dimension overflow & > maxStripDimension rejected cleanly.
    #expect(throws: JSONRPCError.self) {
      _ = try InspectorVisualAuditCodec.validateStripDimensions(
        frameWidth: Int.max / 2, frameHeight: 10, frameCount: 4
      )
    }
    #expect(throws: JSONRPCError.self) {
      _ = try InspectorVisualAuditCodec.validateStripDimensions(
        frameWidth: 5_000, frameHeight: 100, frameCount: 4
      )
    }
    // 4096 * 2048 * 4 frames * 4 bytes = 128 MiB > 64 MiB cap (even though 16384 <= maxDim).
    #expect(throws: JSONRPCError.self) {
      _ = try InspectorVisualAuditCodec.validateStripDimensions(
        frameWidth: 4_094, frameHeight: 2_048, frameCount: 4
      )
    }

    // handleCaptureStrip rejects negative/non-finite stepSeconds and oversized strips early.
    let host = await SerenaAppHost.start(
      root: StaticRegressionView(), width: 2_048, height: 2_048, scale: 1.0,
      preferNativeWebGPU: false
    )
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try await adapter.commitAndRender(recordTrace: false)
    let clockBefore = host.clock.now.seconds

    await expectInvalidParams {
      _ = try await adapter.handle(
        method: "capture.strip", params: .object(["stepSeconds": .double(-0.1)])
      )
    }
    // 2048 x 2048 x 5 frames = 80+ MiB > 64 MiB; rejected BEFORE advancing host.clock!
    await expectInvalidParams {
      _ = try await adapter.handle(
        method: "capture.strip",
        params: .object(["frameCount": .int(5), "stepSeconds": .double(0.25)])
      )
    }
    #expect(host.clock.now.seconds == clockBefore)
  }

  @Test("Blocker 4: a11y.audit flags NaN bounds, terminates on cycles, and skips hidden subtrees")
  func a11yAuditNaNBoundsCyclesAndHiddenSubtrees() throws {
    let nanButton = SemanticNode(
      id: SemanticNodeID(2),
      key: "nan-btn",
      role: .button,
      label: "NaN Button",
      bounds: LayoutRect(x: 0, y: 0, width: .nan, height: 40),
      children: [SemanticNodeID(1)]  // Deliberate cycle back to root.
    )
    let hiddenChild = SemanticNode(
      id: SemanticNodeID(4),
      key: "nan-btn",  // Duplicate key inside hidden subtree must be ignored.
      role: .button,
      label: nil,  // Unlabeled button inside hidden subtree must be ignored.
      bounds: LayoutRect(x: 0, y: 0, width: 4, height: 4)
    )
    let hiddenGroup = SemanticNode(
      id: SemanticNodeID(3),
      role: .group,
      bounds: LayoutRect(x: 0, y: 0, width: 100, height: 100),
      states: [.hidden],
      children: [SemanticNodeID(4)]
    )
    let root = SemanticNode(
      id: SemanticNodeID(1),
      role: .window,
      bounds: LayoutRect(x: 0, y: 0, width: 200, height: 200),
      children: [SemanticNodeID(2), SemanticNodeID(3)]
    )
    let tree = SemanticTree(
      rootID: SemanticNodeID(1),
      nodeList: [root, nanButton, hiddenGroup, hiddenChild]
    )

    let audit = InspectorVisualAuditCodec.auditSemanticTree(tree, layoutRect: { _ in nil })
    #expect(audit["passed"]?.boolValue == true)
    #expect(audit["errorCount"]?.intValue == 0)
    #expect(audit["warningCount"]?.intValue == 1)
    #expect(audit["nodeCount"]?.intValue == 2)
    let issues = try #require(audit["issues"]?.arrayValue)
    #expect(issues.count == 1)
    #expect(issues[0]["code"]?.stringValue == "small-hit-target")
    #expect(issues[0]["key"]?.stringValue == "nan-btn")
  }

  @Test("Blocker 6 & Suggestions 1-2: [::1] server bind, strict loopback parser, and hex guard")
  func ipv6BracketedBindLoopbackParserAndHexGuard() async throws {
    // 1. Strict loopback TCP parsing (rejects +port, non-loopback, invalid IPv6).
    let bare = try InspectorTransport.parseLoopbackTCP("9222", allowZeroPort: false)
    #expect(bare.host == "127.0.0.1" && bare.port == 9222)
    let zero = try InspectorTransport.parseLoopbackTCP("0", allowZeroPort: true)
    #expect(zero.host == "127.0.0.1" && zero.port == 0)
    let v6 = try InspectorTransport.parseLoopbackTCP("[::1]:9333", allowZeroPort: false)
    #expect(v6.host == "::1" && v6.port == 9333)
    let local = try InspectorTransport.parseLoopbackTCP("localhost:9444", allowZeroPort: false)
    #expect(local.host == "localhost" && local.port == 9444)

    for invalid in ["+9222", "127.0.0.1:+9222", "0.0.0.0:9222", "192.168.1.50:9222", "::1:9222"] {
      #expect(throws: LoopbackTCPParseError.self) {
        _ = try InspectorTransport.parseLoopbackTCP(invalid, allowZeroPort: true)
      }
    }
    #expect(throws: LoopbackTCPParseError.self) {
      _ = try InspectorTransport.parseLoopbackTCP("0", allowZeroPort: false)
    }

    // 2. Suggestion 2: oversized hex color string fails length guard cleanly before allocating.
    let hugeHex = "#" + String(repeating: "f", count: 100_000)
    #expect(throws: JSONRPCError.self) {
      _ = try InspectorThemePatcher.parse(["accent": .string(hugeHex)])
    }

    #if canImport(NIOPosix)
      // 3. Blocker 6: InspectorServer normalizes [::1] before binding and serves loopback IPv6
      // (when the host kernel/container enables IPv6 loopback).
      let server = InspectorServer(
        transport: .loopbackTCP(host: "[::1]", port: 0),
        target: PingEchoTarget()
      )
      let task = Task { try await server.run() }
      defer { task.cancel() }
      do {
        _ = try await server.waitUntilListening()
      } catch {
        let detail = String(describing: error)
        if detail.contains("Address family") || detail.contains("not supported")
          || detail.contains("EAFNOSUPPORT") || detail.contains("EADDRNOTAVAIL")
        {
          return
        }
        throw error
      }
      let port = try #require(server.boundPort)
      let client = try await InspectorClient.connect(
        to: .loopbackTCP(host: "[::1]", port: port)
      )
      let pong = try await client.call(method: "inspector.ping", params: .object([:]))
      #expect(pong["ok"]?.boolValue == true)
      await client.close()
      task.cancel()
      _ = try? await task.value
    #endif
  }

  private func expectInvalidParams(_ op: () async throws -> Void) async {
    do {
      try await op()
      Issue.record("Expected JSONRPCError.invalidParams (-32602)")
    } catch let rpc as JSONRPCError {
      #expect(rpc.code == JSONRPCError.invalidParams)
    } catch {
      Issue.record("Expected JSONRPCError.invalidParams, got \(error)")
    }
  }
}
