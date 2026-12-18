private import ArgumentParser
package import SerenaPerf

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

#if canImport(Subprocess)
  private import Subprocess
  #if canImport(System)
    private import System
  #else
    private import SystemPackage
  #endif
#endif

extension BenchRunOptions {
  package func runComparison() async throws {
    let report = try await comparison()
    if json {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      print(String(decoding: try encoder.encode(report), as: UTF8.self))
    } else {
      print("Head minus base across \(report.pairs.count) pairs (lower is better)")
      for metric in report.metrics {
        let label = BenchmarkRunner.sanitizeTableCell(metric.name)
        let status = metric.regression ? "REGRESSION" : "PASS"
        print(
          "\(status) \(label)  shift \(metric.hodgesLehmann)  "
            + "90% CI [\(metric.lower90), \(metric.upper90)]  "
            + "p=\(metric.pValue)  Holm p=\(metric.adjustedPValue)"
        )
      }
    }
    if report.hasRegression { throw ExitCode.failure }
  }

  internal func comparison() async throws -> BenchmarkComparison {
    let commands = try validateComparison()
    #if canImport(Subprocess)
      var arguments = ["--json"]
      if let samples { arguments += ["--samples", String(samples)] }
      if let warmup { arguments += ["--warmup", String(warmup)] }
      if let filter { arguments += ["--filter", filter] }
      return try await BenchmarkComparison.run(pairs: pairs ?? 12) { variant in
        let name = variant == .base ? commands.base : commands.head
        let isPath = name.contains("/") || name.contains("\\")
        let executable: Executable = isPath ? .path(FilePath(name)) : .name(name)
        let result = try await Subprocess.run(
          executable, arguments: Arguments(arguments),
          output: .bytes(limit: 8 * 1_024 * 1_024), error: .string(limit: 64 * 1_024)
        )
        guard result.terminationStatus.isSuccess else {
          let detail = "\(result.terminationStatus) \(result.standardError)"
          throw MeasurementError(description: "\(variant.rawValue) '\(name)' failed with \(detail)")
        }
        return try Self.metrics(from: Data(result.standardOutput), command: name)
      }
    #else
      _ = commands
      throw MeasurementError(description: "Subprocess is unavailable on this platform")
    #endif
  }

  /// Accept either the benchmark suite's p50Ms values or flat JSON costs from a custom probe.
  internal static func metrics(from bytes: Data, command: String) throws -> [String: Double] {
    let decoder = JSONDecoder()
    if let report = try? decoder.decode(SuiteReport.self, from: bytes) {
      var values: [String: Double] = [:]
      for item in report.benchmarks {
        guard item.p50Ms >= 0, !item.name.allSatisfy(\.isWhitespace),
          values.updateValue(item.p50Ms, forKey: "\(item.name).p50Ms") == nil
        else {
          throw MeasurementError(description: "Invalid or duplicate benchmark in '\(command)'")
        }
      }
      guard !values.isEmpty else {
        throw MeasurementError(description: "No benchmarks matched in '\(command)'")
      }
      return values
    }
    guard let values = try? decoder.decode([String: Double].self, from: bytes), !values.isEmpty
    else {
      throw MeasurementError(
        description: "Expected benchmark JSON or numeric costs from '\(command)'")
    }
    return values
  }
}

private struct MeasurementError: Error, CustomStringConvertible {
  let description: String
}

private struct SuiteReport: Decodable {
  struct Item: Decodable {
    let name: String
    let p50Ms: Double
  }

  let benchmarks: [Item]
}
