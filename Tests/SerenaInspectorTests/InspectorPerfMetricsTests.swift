import SerenaCore
import SerenaRuntime
import SerenaUI
import Testing

@testable import SerenaInspector

#if canImport(NIOPosix)
  import Logging
  import ServiceLifecycle
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#elseif os(Windows)
  import WinSDK
#endif

private struct PerfMetricsDemoView: View {
  var body: some View {
    VStack(spacing: 10) {
      Text("Perf Metrics Demo")
        .id("perf-title")
      Box()
        .frame(width: 160, height: 64)
        .background(Color.srgb(red: 0.22, green: 0.48, blue: 0.86))
        .cornerRadius(8)
        .id("perf-card")
    }
    .padding(16)
  }
}

@safe
internal enum PerfTestSocketPath {
  static func unique() -> String {
    let suffix = UInt32.random(in: 100_000...999_999)
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let pid = Int32(getpid())
      return "/tmp/serena-perf-insp-\(pid)-\(suffix).sock"
    #elseif os(Windows)
      let pid = Int32(truncatingIfNeeded: GetCurrentProcessId())
      return "\(Self.windowsTempDir())\\serena-perf-\(pid)-\(suffix).sock"
    #else
      return "/tmp/serena-perf-insp-0-\(suffix).sock"
    #endif
  }

  #if os(Windows)
    internal static func windowsTempDir() -> String {
      var buffer = [WCHAR](repeating: 0, count: 512)
      let written = buffer.withUnsafeMutableBufferPointer { buf in
        guard let base = buf.baseAddress else { return DWORD(0) }
        return unsafe GetTempPathW(DWORD(buf.count), base)
      }
      if written > 0 && written < DWORD(buffer.count) {
        var dir = String(decoding: buffer[0..<Int(written)], as: UTF16.self)
        while dir.count > 3 && (dir.hasSuffix("\\") || dir.hasSuffix("/")) {
          dir.removeLast()
        }
        return dir
      }
      return "."
    }
  #endif
}

@Suite("SerenaInspector perf.metrics RPC")
struct InspectorPerfMetricsTests {
  init() { ensureTestGPUBackendRegistered() }
  #if canImport(NIOPosix)
    @Test(
      "perf.metrics over live UDS returns valid telemetry, clamps recentLimit, and resets ring"
    )
    func perfMetricsLiveUDSAndReset() async throws {
      let socketPath = PerfTestSocketPath.unique()
      let adapter = await makePerfAdapter()
      for step in 0..<3 {
        _ = try await adapter.commitAndRender(at: Double(step) * (1.0 / 60.0), recordTrace: false)
      }

      let server = InspectorServer(
        transport: .unixDomainSocket(path: socketPath),
        target: adapter,
        logger: Logger(label: "serena.inspector.test.perf-uds")
      )
      let group = ServiceGroup(
        services: [server],
        logger: Logger(label: "serena.service-group.test.perf-uds")
      )
      let groupTask = Task { try await group.run() }
      _ = try await server.waitUntilListening()

      let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
      do {
        try await verifyLivePerfMetricsFlow(client: client, adapter: adapter)
      } catch {
        await client.close()
        await group.triggerGracefulShutdown()
        _ = try? await groupTask.value
        throw error
      }

      await client.close()
      await group.triggerGracefulShutdown()
      try await groupTask.value
    }

    private func verifyLivePerfMetricsFlow(
      client: InspectorClient,
      adapter: AppHostInspectorAdapter<PerfMetricsDemoView>
    ) async throws {
      let base = try await client.call(method: "perf.metrics")
      try verifyPerfMetricsPayload(base, expectedMinSamples: 3, expectRecentFrames: false)

      let withRecent = try await client.call(
        method: "perf.metrics",
        params: .object(["recentLimit": .int(2)])
      )
      try verifyPerfMetricsPayload(withRecent, expectedMinSamples: 3, expectRecentFrames: true)
      let recent2 = try #require(withRecent["recentFrames"]?.arrayValue)
      #expect(recent2.count == 2)
      try verifyRecentFrameSample(recent2[0])
      try verifyRecentFrameSample(recent2[1])
      let firstIdx = try #require(recent2[0]["frameIndex"]?.intValue)
      let secondIdx = try #require(recent2[1]["frameIndex"]?.intValue)
      #expect(secondIdx >= firstIdx)

      let zeroRecent = try await client.call(
        method: "perf.metrics",
        params: .object(["recentLimit": .int(0)])
      )
      #expect(zeroRecent["recentFrames"]?.arrayValue?.isEmpty == true)

      let negRecent = try await client.call(
        method: "perf.metrics",
        params: .object(["recentLimit": .int(-15)])
      )
      #expect(negRecent["recentFrames"]?.arrayValue?.isEmpty == true)

      let hugeRecent = try await client.call(
        method: "perf.metrics",
        params: .object(["recentLimit": .int(999)])
      )
      let recentAll = try #require(hugeRecent["recentFrames"]?.arrayValue)
      #expect(recentAll.count == 3)

      let resetSnapshot = try await client.call(
        method: "perf.metrics",
        params: .object(["reset": .bool(true), "recentLimit": .int(10)])
      )
      #expect(resetSnapshot["sampleCount"] == .int(3))
      #expect(resetSnapshot["recentFrames"]?.arrayValue?.count == 3)

      let afterReset = try await client.call(
        method: "perf.metrics",
        params: .object(["recentLimit": .int(10)])
      )
      #expect(afterReset["sampleCount"] == .int(0))
      #expect(afterReset["totalFramesRecorded"] == .int(0))
      #expect(afterReset["recentFrames"]?.arrayValue?.isEmpty == true)
      #expect((afterReset["residentBytes"]?.intValue ?? 0) > 0)
      #expect(afterReset["adapterName"]?.stringValue?.isEmpty == false)

      _ = try await adapter.commitAndRender(at: 0.1, recordTrace: false)
      let afterNewFrame = try await client.call(method: "perf.metrics")
      #expect(afterNewFrame["sampleCount"] == .int(1))
      #expect(afterNewFrame["totalFramesRecorded"] == .int(1))
    }
  #endif

  @Test("perf.metrics validates parameter types and rejects malformed inputs with -32602")
  func perfMetricsParameterValidation() async throws {
    let adapter = await makePerfAdapter()
    _ = try await adapter.commitAndRender(at: 0.0, recordTrace: false)

    await expectInvalidParams {
      _ = try await adapter.handle(method: "perf.metrics", params: .array([.int(1)]))
    }
    await expectInvalidParams {
      _ = try await adapter.handle(
        method: "perf.metrics",
        params: .object(["reset": .string("yes")])
      )
    }
    await expectInvalidParams {
      _ = try await adapter.handle(
        method: "perf.metrics",
        params: .object(["recentLimit": .string("10")])
      )
    }
    await expectInvalidParams {
      _ = try await adapter.handle(
        method: "perf.metrics",
        params: .object(["recentLimit": .double(5.5)])
      )
    }
    await expectInvalidParams {
      _ = try await adapter.handle(
        method: "perf.metrics",
        params: .object(["recentLimit": .bool(true)])
      )
    }

    let nullParams = try await adapter.handle(
      method: "perf.metrics",
      params: .object(["reset": .null, "recentLimit": .null])
    )
    #expect(nullParams["sampleCount"] == .int(1))
    #expect(nullParams["recentFrames"] == nil)

    let maxLimit = try await adapter.handle(
      method: "perf.metrics",
      params: .object(["recentLimit": .int(Int64.max)])
    )
    #expect(maxLimit["recentFrames"]?.arrayValue?.count == 1)

    let minLimit = try await adapter.handle(
      method: "perf.metrics",
      params: .object(["recentLimit": .int(Int64.min)])
    )
    #expect(minLimit["recentFrames"]?.arrayValue?.isEmpty == true)
  }

  @Test("InspectorPerfCodec sanitizes non-finite floats, -0.0, and UInt64.max across JSON parse")
  func codecNonFiniteAndOverflowRoundTrip() throws {
    let rawSummary = FrameProfileSummary(
      sampleCount: 2,
      totalFramesRecorded: UInt64.max,
      p50TotalMs: .nan,
      p95TotalMs: .infinity,
      p50LowerMs: -.infinity,
      p50LayoutMs: -0.0,
      p50EncodeMs: .nan,
      p50UploadMs: .infinity,
      p50GpuSubmitMs: -.infinity,
      p50ReadbackMs: -0.0,
      avgInstances: .nan,
      avgLayerPasses: .infinity,
      avgCommandBuffers: -.infinity,
      avgDrawCalls: -0.0,
      skippedFrames: 0,
      adapterName: "TestGPU",
      backendKind: "wgpu-native",
      supportsTimestampQueries: true,
      isUsingHardwareGPU: true
    )
    var rawSample = FrameProfileSample(frameIndex: UInt64.max)
    rawSample.lowerMs = .nan
    rawSample.layoutMs = .infinity
    rawSample.encodeMs = -.infinity
    rawSample.uploadMs = -0.0
    rawSample.gpuSubmitMs = .nan
    rawSample.readbackMs = .infinity
    rawSample.totalFrameMs = -0.0

    let encoded = InspectorPerfCodec.encodeMetrics(
      summary: rawSummary,
      residentBytes: UInt64.max,
      recentSamples: [rawSample]
    )
    let jsonText = encoded.encode()
    let parsed = try JSONValue.parse(jsonText)

    #expect(parsed["totalFramesRecorded"] == .int(Int64.max))
    #expect(parsed["residentBytes"] == .int(Int64.max))
    for key in [
      "p50TotalMs", "p95TotalMs", "p50LowerMs", "p50LayoutMs",
      "p50EncodeMs", "p50UploadMs", "p50GpuSubmitMs", "p50ReadbackMs",
      "avgInstances", "avgLayerPasses", "avgCommandBuffers", "avgDrawCalls",
    ] {
      let val = try #require(parsed[key]?.doubleValue)
      #expect(val == 0.0 && val.sign == .plus)
    }

    let parsedSample = try #require(parsed["recentFrames"]?[0])
    #expect(parsedSample["frameIndex"] == .int(Int64.max))
    for key in [
      "lowerMs", "layoutMs", "encodeMs", "uploadMs", "gpuSubmitMs", "readbackMs", "totalFrameMs",
    ] {
      let val = try #require(parsedSample[key]?.doubleValue)
      #expect(val == 0.0 && val.sign == .plus)
    }
  }

  @Test("Atomic perf.metrics reset clears pending lowerMs and never loses subsequent frames")
  func atomicResetPreservesSubsequentFrames() async throws {
    let adapter = await makePerfAdapter()
    _ = try await adapter.commitAndRender(at: 0.0, recordTrace: false)
    _ = try await adapter.commitAndRender(at: 0.016, recordTrace: false)
    await recordPendingLowerMs(on: adapter, ms: 9.5)

    let resetSnap = try await adapter.handle(
      method: "perf.metrics",
      params: .object(["reset": .bool(true), "recentLimit": .int(10)])
    )
    #expect(resetSnap["sampleCount"] == .int(2))
    #expect(resetSnap["totalFramesRecorded"] == .int(2))
    #expect(resetSnap["recentFrames"]?.arrayValue?.count == 2)

    // Subsequent frames must all be recorded cleanly with cleared lowerMs.
    let pipeline = await adapterPipeline(adapter)
    var expectedAfterReset: Int64 = 0
    for step in 1...4 {
      _ = try await renderPipelineFrame(pipeline, at: Double(step) * 0.016 + 0.1)
      expectedAfterReset += 1
    }

    let after = try await adapter.handle(
      method: "perf.metrics",
      params: .object(["recentLimit": .int(10)])
    )
    #expect(after["sampleCount"] == .int(expectedAfterReset))
    #expect(after["totalFramesRecorded"] == .int(expectedAfterReset))
    #expect(after["p50LowerMs"]?.doubleValue == 0.0)
    #expect(after["recentFrames"]?.arrayValue?.count == Int(expectedAfterReset))
  }
}

extension InspectorPerfMetricsTests {
  @AppActor
  private func recordPendingLowerMs(
    on adapter: AppHostInspectorAdapter<PerfMetricsDemoView>,
    ms: Double
  ) {
    adapter.host.session.recordLowerDurationMs(ms)
  }

  @AppActor
  private func adapterPipeline(
    _ adapter: AppHostInspectorAdapter<PerfMetricsDemoView>
  ) -> RenderPipeline {
    adapter.host.pipeline
  }

  @RenderActor
  private func renderPipelineFrame(
    _ pipeline: RenderPipeline,
    at timestamp: Double
  ) throws -> FrameStats {
    try pipeline.renderFrame(at: timestamp, recordTrace: false)
  }

  @AppActor
  private func makePerfAdapter() async -> AppHostInspectorAdapter<PerfMetricsDemoView> {
    let host = await SerenaAppHost.start(
      root: PerfMetricsDemoView(),
      width: 320,
      height: 200,
      scale: 1.0
    )
    return AppHostInspectorAdapter(host: host)
  }

  #if canImport(NIOPosix)
    private func verifyPerfMetricsPayload(
      _ payload: JSONValue,
      expectedMinSamples: Int64,
      expectRecentFrames: Bool
    ) throws {
      let sampleCount = try #require(payload["sampleCount"]?.intValue)
      #expect(sampleCount >= expectedMinSamples)
      let totalFrames = try #require(payload["totalFramesRecorded"]?.intValue)
      #expect(totalFrames >= expectedMinSamples)

      let numericKeys = [
        "p50TotalMs",
        "p95TotalMs",
        "p50LowerMs",
        "p50LayoutMs",
        "p50EncodeMs",
        "p50UploadMs",
        "p50GpuSubmitMs",
        "p50ReadbackMs",
        "avgInstances",
        "avgLayerPasses",
        "avgCommandBuffers",
        "avgDrawCalls",
      ]
      for key in numericKeys {
        let value = try #require(payload[key]?.doubleValue)
        #expect(value.isFinite && value >= 0.0)
      }
      let p50 = try #require(payload["p50TotalMs"]?.doubleValue)
      let p95 = try #require(payload["p95TotalMs"]?.doubleValue)
      #expect(p95 >= p50)
      #expect((payload["skippedFrames"]?.intValue ?? -1) >= 0)
      #expect(payload["adapterName"]?.stringValue?.isEmpty == false)
      #expect(payload["backendKind"]?.stringValue?.isEmpty == false)
      #expect(payload["supportsTimestampQueries"]?.boolValue != nil)
      #expect(payload["isUsingHardwareGPU"]?.boolValue != nil)
      #expect((payload["residentBytes"]?.intValue ?? 0) > 0)

      if expectRecentFrames {
        #expect(payload["recentFrames"]?.arrayValue != nil)
      } else {
        #expect(payload["recentFrames"] == nil)
      }
    }

    private func verifyRecentFrameSample(_ sample: JSONValue) throws {
      #expect((sample["frameIndex"]?.intValue ?? 0) >= 1)
      #expect((sample["totalFrameMs"]?.doubleValue ?? -1.0) >= 0.0)
      #expect((sample["encodeMs"]?.doubleValue ?? -1.0) >= 0.0)
      #expect((sample["uploadMs"]?.doubleValue ?? -1.0) >= 0.0)
      #expect((sample["gpuSubmitMs"]?.doubleValue ?? -1.0) >= 0.0)
      #expect((sample["readbackMs"]?.doubleValue ?? -1.0) >= 0.0)
      #expect((sample["instanceCount"]?.intValue ?? -1) >= 0)
      #expect((sample["layerPassCount"]?.intValue ?? -1) >= 0)
      #expect((sample["commandBufferCount"]?.intValue ?? -1) >= 0)
      #expect((sample["drawCallCount"]?.intValue ?? -1) >= 0)
      #expect(sample["wasSkipped"]?.boolValue != nil)
    }
  #endif

  private func expectInvalidParams(_ body: () async throws -> Void) async {
    do {
      try await body()
      Issue.record("Expected JSONRPCError.invalidParams")
    } catch let error as JSONRPCError {
      #expect(error.code == JSONRPCError.invalidParams)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }
}
