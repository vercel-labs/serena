import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension ColdStartArchiveTests {
  private func archiveFiles(_ context: MetalContext) throws -> [URL] {
    let path = try #require(context.startupMetrics.binaryArchivePath)
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    return try FileManager.default.contentsOfDirectory(atPath: path).map {
      directory.appendingPathComponent($0)
    }
  }

  @Test(
    "Adding shadow then rectangle specializations preserves pinned and general render parity",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func interleavedArchiveSpecializations() throws {
    let dir = try makeTempDirectory(tag: "specializations")
    defer { cleanupDirectory(dir) }

    let initial = try MetalContext(archiveDirectory: dir.path)
    let validated = try initial.validateAllShaders()
    initial.flushBinaryArchive()
    let files = try archiveFiles(initial)
    #expect(files.count == validated.count)
    let originals = try files.map { ($0, try Data(contentsOf: $0)) }

    let expanding = try MetalContext(archiveDirectory: dir.path)
    for kind in [PrimitiveKind.shadow, .rect] {
      _ = try expanding.pipelines.uberPipeline(
        variant: .classic, blendMode: .sourceOver, pinnedKind: kind
      )
    }
    #expect(expanding.binaryArchive?.stats.missCount == 2)
    expanding.flushBinaryArchive()
    #expect(try archiveFiles(expanding).count == validated.count + 2)
    for (url, bytes) in originals {
      #expect(try Data(contentsOf: url) == bytes)
    }

    let warm = try MetalContext(archiveDirectory: dir.path)
    for variant in [ActiveUberVariant.classic, .windfoil] {
      for pinned in [true, false] {
        let frame = try renderSimpleScene(using: warm, variant: variant, pinned: pinned)
        let diff = PixelDiff.compare(frame.metal, frame.ref, channelTolerance: 1)
        #expect(diff.mismatchedPixels == 0)
      }
    }
    _ = try warm.pipelines.uberPipeline(
      variant: .classic, blendMode: .sourceOver, pinnedKind: .shadow
    )
    _ = try warm.validateAllShaders()
    let stats = try #require(warm.binaryArchive?.stats)
    #expect(stats.hitCount == validated.count + 2)
    #expect(stats.missCount == 0)
  }

  @Test(
    "Corrupt binary archives rebuild from clean descriptors and reload with reference parity",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func corruptBinaryArchiveGracefulRecovery() throws {
    let dir = try makeTempDirectory(tag: "corrupt-archive")
    defer { cleanupDirectory(dir) }

    let initial = try MetalContext(archiveDirectory: dir.path)
    _ = try renderSimpleScene(using: initial)
    initial.flushBinaryArchive()
    let files = try archiveFiles(initial)
    #expect(!files.isEmpty)
    for url in files {
      #if os(WASI)
        try Data([0xDE, 0xAD, 0xBE, 0xEF]).write(to: url)
      #else
        try Data([0xDE, 0xAD, 0xBE, 0xEF]).write(to: url, options: .atomic)
      #endif
    }

    let recovered = try MetalContext(archiveDirectory: dir.path)
    #expect(!recovered.startupMetrics.binaryArchiveLoaded)
    let rendered = try renderSimpleScene(using: recovered)
    #expect(
      PixelDiff.compare(rendered.metal, rendered.ref, channelTolerance: 1).maxChannelDelta <= 1)
    #expect(recovered.binaryArchive?.stats.missCount == files.count)
    recovered.flushBinaryArchive()

    let reloaded = try MetalContext(archiveDirectory: dir.path)
    #expect(reloaded.startupMetrics.binaryArchiveLoaded)
    let warm = try renderSimpleScene(using: reloaded)
    #expect(PixelDiff.compare(warm.metal, warm.ref, channelTolerance: 1).maxChannelDelta <= 1)
    #expect(reloaded.binaryArchive?.stats.hitCount == files.count)
    #expect(reloaded.binaryArchive?.stats.missCount == 0)
  }

  @Test(
    "A failed archive publication is retried after its directory becomes writable",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func archivePublicationRetry() throws {
    let dir = try makeTempDirectory(tag: "retry-publication")
    defer { cleanupDirectory(dir) }
    let context = try MetalContext(archiveDirectory: dir.path)
    let path = try #require(context.startupMetrics.binaryArchivePath)
    let blocker = URL(fileURLWithPath: path)
    try Data([0]).write(to: blocker)
    _ = try renderSimpleScene(using: context)
    #expect(!context.flushBinaryArchive())
    try FileManager.default.removeItem(at: blocker)
    #expect(context.flushBinaryArchive())

    let reloaded = try MetalContext(archiveDirectory: dir.path)
    _ = try renderSimpleScene(using: reloaded)
    #expect(reloaded.binaryArchive?.stats.missCount == 0)
  }

  @Test(
    "Disjoint writers preserve each other’s specialized pipelines",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func disjointArchiveWriters() async throws {
    let dir = try makeTempDirectory(tag: "disjoint-writers")
    defer { cleanupDirectory(dir) }
    let kinds = [PrimitiveKind.rect, .shadow, .glyph]
    let writers = try kinds.map { _ in try MetalContext(archiveDirectory: dir.path) }
    try await withThrowingTaskGroup(of: Void.self) { group in
      for (writer, kind) in zip(writers, kinds) {
        group.addTask {
          _ = try writer.pipelines.uberPipeline(
            variant: .windfoil, blendMode: .sourceOver, pinnedKind: kind
          )
          writer.flushBinaryArchive()
        }
      }
      try await group.waitForAll()
    }

    let warm = try MetalContext(archiveDirectory: dir.path)
    for kind in kinds {
      _ = try warm.pipelines.uberPipeline(
        variant: .windfoil, blendMode: .sourceOver, pinnedKind: kind
      )
    }
    #expect(warm.binaryArchive?.stats.hitCount == kinds.count)
    #expect(warm.binaryArchive?.stats.missCount == 0)
  }

  @Test(
    "Publication evicts the oldest pipeline files and preserves unrelated files",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func archiveRetention() throws {
    let dir = try makeTempDirectory(tag: "retention")
    defer { cleanupDirectory(dir) }
    let context = try MetalContext(archiveDirectory: dir.path)
    let path = try #require(context.startupMetrics.binaryArchivePath)
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let capacity = MetalBinaryArchiveCache.capacity
    for index in 0..<capacity {
      let key = MetalBinaryArchiveCache.formatHex64(UInt64(index))
      let url = folder.appendingPathComponent(key + ".binarchive")
      try Data([0]).write(to: url)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: Double(index + 1))], ofItemAtPath: url.path
      )
    }
    let marker = folder.appendingPathComponent("other.binarchive")
    try Data([1]).write(to: marker)

    _ = try context.pipelines.clearColor()
    context.flushBinaryArchive()
    let files = try archiveFiles(context)
    #expect(files.count == capacity + 1)
    #expect(try Data(contentsOf: marker) == Data([1]))
    #expect(!files.contains { $0.lastPathComponent == "0000000000000000.binarchive" })
    let warm = try MetalContext(archiveDirectory: dir.path)
    _ = try warm.pipelines.clearColor()
    #expect(warm.binaryArchive?.stats.hitCount == 1)
  }
}
