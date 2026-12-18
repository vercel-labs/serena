import ArgumentParser
import SerenaBench
import SerenaCore
import SerenaPerf
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension SerenaPerfTests {
  @Test("AllocationDelta.isZeroNetAllocation enforces active counter matrix")
  func allocationDeltaCounterMatrix() {
    let noCountersZero = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: false
    )
    #expect(!noCountersZero.hasAnyAllocatorCounter)
    #expect(!noCountersZero.isZeroNetAllocation)

    let noCountersNegative = AllocationDelta(
      blocksDelta: -4,
      bytesDelta: -128,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: false
    )
    #expect(!noCountersNegative.isZeroNetAllocation)

    let linuxByteZero = AllocationDelta(
      blocksDelta: 99,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: true
    )
    #expect(linuxByteZero.hasAnyAllocatorCounter)
    #expect(linuxByteZero.isZeroNetAllocation)

    let linuxByteNeg = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: -64,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: true
    )
    #expect(linuxByteNeg.isZeroNetAllocation)

    let linuxBytePos = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 64,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: true
    )
    #expect(!linuxBytePos.isZeroNetAllocation)

    let blockOnlyZero = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 256,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: false
    )
    #expect(blockOnlyZero.hasAnyAllocatorCounter)
    #expect(blockOnlyZero.isZeroNetAllocation)

    let blockOnlyPos = AllocationDelta(
      blocksDelta: 1,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: false
    )
    #expect(!blockOnlyPos.isZeroNetAllocation)

    let bothBlockPos = AllocationDelta(
      blocksDelta: 1,
      bytesDelta: -64,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: true
    )
    #expect(!bothBlockPos.isZeroNetAllocation)
  }

  @Test("Allocation audit text distinguishes unavailable counters from measured results")
  func allocationAuditStatus() {
    func audit(bytes: Int64? = nil, allocations: UInt64? = nil) -> AllocationDelta {
      AllocationDelta(
        blocksDelta: 0, bytesDelta: bytes ?? 0, residentDelta: 0,
        hasBlockCounter: false, hasByteCounter: bytes != nil,
        cumulativeAllocations: allocations ?? 0, hasCumulativeCounter: allocations != nil
      )
    }

    #expect(audit().auditStatus == "UNAVAILABLE")
    #expect(!audit().isZeroAllocation)
    #expect(audit(bytes: 0).auditStatus == "PASS")
    #expect(audit(bytes: 1).auditStatus == "FAIL")
    #expect(audit(allocations: 1).auditStatus == "FAIL")
    #expect(audit(bytes: 0, allocations: 1).auditStatus == "FAIL")
  }

  @Test("AllocationGate.measure clamps iterations >= 1 and detects >= 256 KiB allocations")
  func largeAllocationDetectionAndIterationClamp() {
    // Net heap counters span the process. Retain distinct buffers so an unrelated release
    // on another thread cannot mask the only allocation in the clamped iteration.
    let bufferCount = 16
    var retained: [[UInt64]] = []
    retained.reserveCapacity(bufferCount)
    var calls = 0

    let delta = AllocationGate.measure(warmup: 0, iterations: 0) {
      calls += 1
      for index in 0..<bufferCount {
        retained.append([UInt64](repeating: UInt64(index), count: 32_768))
      }
    }

    withExtendedLifetime(retained) {}
    #expect(calls == 1)
    #expect(retained.count == bufferCount)
    if delta.hasCumulativeCounter {
      #expect(delta.cumulativeAllocations >= bufferCount)
    }
    #expect(!delta.isZeroNetAllocation)
    #if !os(Windows)
      #expect(delta.hasAnyAllocatorCounter)
      if delta.hasByteCounter {
        #expect(delta.bytesDelta >= 512 * 1_024)
      }
      if delta.hasBlockCounter {
        #expect(delta.blocksDelta > 0)
      }
    #endif
  }

  @Test("BenchmarkRunner.percentile handles empty, out-of-range, and non-finite inputs")
  func percentileEdgeCases() {
    #expect(BenchmarkRunner.percentile([], fraction: 0.5) == 0.0)
    let samples = [2.0, 4.0, 8.0, 16.0]
    #expect(BenchmarkRunner.percentile(samples, fraction: -0.5) == 2.0)
    #expect(BenchmarkRunner.percentile(samples, fraction: 1.5) == 16.0)
    #expect(BenchmarkRunner.percentile(samples, fraction: .nan) == 2.0)
    #expect(BenchmarkRunner.percentile(samples, fraction: .infinity) == 16.0)
    #expect(BenchmarkRunner.percentile(samples, fraction: -.infinity) == 2.0)

    let withInf = [1.0, Double.infinity]
    let p0 = BenchmarkRunner.percentile(withInf, fraction: 0.0)
    #expect(p0 == 1.0)
    #expect(!p0.isNaN)
    #expect(BenchmarkRunner.percentile(withInf, fraction: 1.0) == Double.infinity)
  }

  @Test("BenchmarkResult strictly validates positive finite budgets")
  func benchmarkResultBudgetValidation() {
    let noBudget = BenchmarkResult(
      name: "info",
      samples: 7,
      minMs: 0.1,
      p50Ms: 0.2,
      p95Ms: 0.3,
      maxMs: 0.4,
      residentBytes: 1_024,
      budgetMs: nil
    )
    #expect(noBudget.passedBudget)

    let zeroBudget = BenchmarkResult(
      name: "zero_budget",
      samples: 7,
      minMs: 0.0,
      p50Ms: 0.0,
      p95Ms: 0.0,
      maxMs: 0.0,
      residentBytes: 1_024,
      budgetMs: 0.0
    )
    #expect(!zeroBudget.passedBudget)

    let negBudget = BenchmarkResult(
      name: "neg_budget",
      samples: 7,
      minMs: 0.0,
      p50Ms: 0.0,
      p95Ms: 0.0,
      maxMs: 0.0,
      residentBytes: 1_024,
      budgetMs: -1.0
    )
    #expect(!negBudget.passedBudget)

    let nanBudget = BenchmarkResult(
      name: "nan_budget",
      samples: 7,
      minMs: 0.1,
      p50Ms: 0.2,
      p95Ms: 0.3,
      maxMs: 0.4,
      residentBytes: 1_024,
      budgetMs: .nan
    )
    #expect(!nanBudget.passedBudget)

    let infBudget = BenchmarkResult(
      name: "inf_budget",
      samples: 7,
      minMs: 0.1,
      p50Ms: 0.2,
      p95Ms: 0.3,
      maxMs: 0.4,
      residentBytes: 1_024,
      budgetMs: .infinity
    )
    #expect(!infBudget.passedBudget)

    let nanP50 = BenchmarkResult(
      name: "nan_p50",
      samples: 7,
      minMs: 0.1,
      p50Ms: .nan,
      p95Ms: 0.3,
      maxMs: 0.4,
      residentBytes: 1_024,
      budgetMs: 4.0
    )
    #expect(!nanP50.passedBudget)
  }

  @Test("formatTable and formatJSON handle control chars 0x00...0x1F and non-finite metrics")
  func formattersControlCharsAndNonFinite() throws {
    struct DecodedBench: Decodable {
      let name: String
      let minMs: Double
      let p50Ms: Double
      let p95Ms: Double
      let maxMs: Double
      let budgetMs: Double?
      let passedBudget: Bool
    }
    struct DecodedReport: Decodable {
      let allPassed: Bool
      let benchmarks: [DecodedBench]
    }

    var allControls = "ctrl|"
    for code in UInt32(0x00)...UInt32(0x1F) {
      if let scalar = UnicodeScalar(code) {
        allControls.unicodeScalars.append(scalar)
      }
    }
    allControls += "end\u{2028}\u{2029}"

    let results = [
      BenchmarkResult(
        name: allControls,
        samples: 7,
        minMs: .nan,
        p50Ms: .infinity,
        p95Ms: -.infinity,
        maxMs: 1.5,
        residentBytes: 8 * 1_048_576,
        budgetMs: 0.0
      ),
      BenchmarkResult(
        name: "neg_budget",
        samples: 3,
        minMs: 0.1,
        p50Ms: 0.2,
        p95Ms: 0.3,
        maxMs: 0.4,
        residentBytes: 4 * 1_048_576,
        budgetMs: -2.0
      ),
    ]

    let table = BenchmarkRunner.formatTable(results)
    let lines = table.split(separator: "\n", omittingEmptySubsequences: false)
    #expect(lines.count == 4)
    #expect(table.contains("NaN"))
    #expect(table.contains("Inf"))
    #expect(table.contains("-Inf"))
    #expect(table.contains("invalid"))
    #expect(table.contains("FAIL"))

    let json = BenchmarkRunner.formatJSON(results)
    #expect(validateRFC8259JSON(json))
    #expect(json.contains("\\u0000"))
    #expect(json.contains("\\u001f"))
    #expect(json.contains("\"budgetMs\""))
    #expect(json.contains("null"))

    let decoded = try JSONDecoder().decode(DecodedReport.self, from: Data(json.utf8))
    #expect(!decoded.allPassed)
    #expect(decoded.benchmarks.count == 2)
    #expect(decoded.benchmarks[0].name == allControls)
    #expect(decoded.benchmarks[0].minMs == 0.0)
    #expect(decoded.benchmarks[0].p50Ms == 0.0)
    #expect(decoded.benchmarks[0].p95Ms == 0.0)
    #expect(decoded.benchmarks[0].maxMs == 1.5)
    #expect(decoded.benchmarks[0].budgetMs == nil)
    #expect(decoded.benchmarks[1].budgetMs == nil)
  }
}

extension SerenaPerfTests {
  @Test("BenchCLIOptions parses defaults, flags, help, and log levels")
  func cliOptionsParsing() throws {
    let defaults = try BenchCLIOptions.parse([])
    #expect(defaults.workload.samples == nil)
    #expect(defaults.effectiveSamples == BenchCLIOptions.defaultSamples)
    #expect(defaults.effectiveGPUProfileFrames == BenchCLIOptions.defaultGPUProfileFrames)
    #expect(defaults.workload.warmup == nil)
    #expect(defaults.workload.filter == nil)
    #expect(!defaults.workload.json)
    #expect(!defaults.checkAlloc)
    #expect(!defaults.gpuProfile)
    #expect(defaults.logLevel == nil)

    for helpFlag in ["--help", "-h"] {
      do {
        _ = try BenchCLIOptions.parse([helpFlag])
        Issue.record("Expected help request exit for \(helpFlag)")
      } catch {
        #expect(BenchCLIOptions.exitCode(for: error) == .success)
      }
    }

    let combined = try BenchCLIOptions.parse([
      "--samples=3", "--warmup=1", "--filter", "spring", "--json", "--check-alloc",
      "--log-level", "debug",
    ])
    #expect(combined.workload.samples == 3)
    #expect(combined.effectiveSamples == 3)
    #expect(combined.workload.warmup == 1)
    #expect(combined.workload.filter == "spring")
    #expect(combined.workload.json)
    #expect(combined.checkAlloc)
    #expect(combined.logLevel == SerenaLogging.parseLogLevel("debug"))

    let eqOptions = try BenchCLIOptions.parse([
      "--samples", "5", "--warmup", "0", "--filter=layout", "--log-level=WARN",
    ])
    #expect(eqOptions.workload.samples == 5)
    #expect(eqOptions.workload.warmup == 0)
    #expect(eqOptions.workload.filter == "layout")
    #expect(eqOptions.logLevel == SerenaLogging.parseLogLevel("warning"))

    let critical = try BenchCLIOptions.parse(["--log-level", "critical"])
    #expect(critical.logLevel == SerenaLogging.parseLogLevel("critical"))

    let help = BenchCLIOptions.helpMessage()
    for flag in [
      "--samples", "--warmup", "--filter", "--json", "--check-alloc", "--gpu-profile",
      "--log-level",
    ] {
      #expect(help.contains(flag))
    }
  }

  @Test("BenchCLIOptions rejects invalid values and BenchCLIError formats gate failures")
  func cliOptionsValidationAndErrors() {
    let invalidInvocations: [[String]] = [
      ["--samples", "0"],
      ["--samples", "-1"],
      ["--samples=-2"],
      ["--samples", "abc"],
      ["--samples=0"],
      ["--samples"],
      ["--warmup", "-1"],
      ["--warmup=-3"],
      ["--warmup", "abc"],
      ["--warmup"],
      ["--filter", ""],
      ["--filter", "   "],
      ["--filter="],
      ["--filter"],
      ["--log-level", "verbose"],
      ["--log-level", ""],
      ["--log-level"],
      ["--bogus"],
    ]
    for args in invalidInvocations {
      expectCLIValidationFailure(args)
    }

    let gateDelta = AllocationDelta(
      blocksDelta: 2,
      bytesDelta: 128,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: false
    )
    let gateErr = BenchCLIError.allocationGateFailed(gateDelta)
    #expect(gateErr.exitCode == ExitCode.failure.rawValue)
    #expect(gateErr.description.contains("hasBlockCounter=false"))
    #expect(gateErr.description.contains("hasByteCounter=false"))
  }

  @Test("SerenaBenchmarks.runAll filters nil, empty, case-insensitive, and unmatched queries")
  func runAllFiltering() async {
    let none = await SerenaBenchmarks.runAll(samples: 1, filter: "no_such_bench")
    #expect(none.isEmpty)

    let springUpper = await SerenaBenchmarks.runAll(samples: 1, warmup: 0, filter: "SPRING")
    #expect(springUpper.count == 1)
    #expect(springUpper.first?.name == SerenaBenchmarks.thousandSpringQuadsName)

    let variableFilter = await SerenaBenchmarks.runAll(samples: 1, filter: "variable_list")
    #expect(variableFilter.count == 1)
    #expect(variableFilter.first?.name == SerenaBenchmarks.millionRowVariableListName)

    let allEmpty = await SerenaBenchmarks.runAll(samples: 1, filter: "")
    let renderNames = [
      "render_damage_unchanged", "render_damage_sparse", "render_damage_dense", "render_live_delta",
    ]
    #expect(allEmpty.count == 5 + renderNames.count)
    #expect(allEmpty.suffix(renderNames.count).map(\.name) == renderNames)

    let allNil = await SerenaBenchmarks.runAll(samples: 1, filter: nil)
    #expect(allNil.map(\.name) == allEmpty.map(\.name))
  }

  private func expectCLIValidationFailure(_ args: [String]) {
    do {
      _ = try BenchCLIOptions.parse(args)
      Issue.record("Expected validation failure for \(args)")
    } catch {
      #expect(BenchCLIOptions.exitCode(for: error) == .validationFailure)
    }
  }
}
