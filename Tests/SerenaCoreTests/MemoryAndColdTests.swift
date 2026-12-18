import SerenaCore
import Testing

@Suite("Cold<T>, ProcessMetrics, & MemoryRegistry")
struct MemoryAndColdTests {
  private struct LargePayload: Sendable, Equatable, Hashable {
    var a: UInt64 = 1
    var b: UInt64 = 2
    var c: UInt64 = 3
    var d: UInt64 = 4
    var label: String = "default"
  }

  @Test(
    "Cold<T> occupies one pointer inline, allocates nothing when nil, and isolates CoW mutations"
  )
  func coldSizeZeroAllocAndCowIsolation() {
    let pointerSize = unsafe MemoryLayout<UnsafeRawPointer>.size
    #expect(MemoryLayout<Cold<Int>>.size == pointerSize)
    #expect(MemoryLayout<Cold<LargePayload>>.size == pointerSize)

    var empty = Cold<LargePayload>()
    #expect(!empty.isAllocated)
    #expect(empty.value == nil)
    #expect(empty.valueOr(LargePayload()).a == 1)
    #expect(!empty.isAllocated)
    let skipped: UInt64? = empty.mutateIfAllocated {
      $0.a = 99
      return $0.a
    }
    #expect(skipped == nil)
    #expect(!empty.isAllocated)

    // First mutation allocates once; subsequent unique mutation mutates in place.
    empty.mutate(default: LargePayload()) { $0.a = 42 }
    #expect(empty.isAllocated)
    #expect(empty.value?.a == 42)

    let sharedCopy = empty
    #expect(empty.sharesStorage(with: sharedCopy))
    #expect(empty == sharedCopy)
    #expect(empty.hashValue == sharedCopy.hashValue)

    // Mutating one copy triggers CoW clone without affecting the other.
    empty.mutate(default: LargePayload()) { $0.label = "mutated" }
    #expect(!empty.sharesStorage(with: sharedCopy))
    #expect(empty.value?.label == "mutated")
    #expect(sharedCopy.value?.label == "default")
    #expect(empty != sharedCopy)

    // Mutating uniquely owned box reuses the same storage reference.
    let updatedRef = empty
    var uniqueBox = Cold(LargePayload(a: 7))
    uniqueBox.mutate(default: LargePayload()) { $0.b = 14 }
    #expect(uniqueBox.value?.a == 7 && uniqueBox.value?.b == 14)
    #expect(updatedRef.value?.label == "mutated")

    // clearIfDefault and clear release backing storage back to nil.
    var resettable = Cold(LargePayload())
    #expect(resettable.isAllocated)
    resettable.clearIfDefault { $0 == LargePayload() }
    #expect(!resettable.isAllocated)

    empty.clear()
    #expect(!empty.isAllocated)
    #expect(empty == Cold<LargePayload>())
  }

  @Test("Cold projection borrows a fallback or shared payload and preserves field lifetimes")
  func projectedFields() {
    let fallback = LargePayload(a: 7, label: "absent")
    var box = Cold<LargePayload>()
    #expect(box[or: fallback].a == 7)
    #expect(box[or: LargePayload()].label == "default")
    #expect(!box.isAllocated)

    box.value = LargePayload(a: 42, label: String(repeating: "payload", count: 16))
    var sibling = box
    let projected = sibling[or: fallback].label
    #expect(box[or: fallback].a == 42)
    #expect(box.sharesStorage(with: sibling))
    sibling.mutate(default: fallback) { $0.label = "changed" }
    #expect(!box.sharesStorage(with: sibling))
    #expect(sibling[or: fallback].label == "changed")
    #expect(box[or: fallback].label == projected)

    box.clear()
    sibling.clear()
    #expect(projected == String(repeating: "payload", count: 16))
    #expect(box[or: fallback].label == "absent")
    #expect(!box.isAllocated)
  }

  @Test("Cold<Float> Equatable respects IEEE-754 NaN semantics")
  func coldEquatableNaNSemantics() {
    let a = Cold<Float>(.nan)
    let b = a
    #expect(a.sharesStorage(with: b))
    #expect(a != b)
    #expect(Cold<Float>() == Cold<Float>())
    #expect(Cold<Float>() != Cold<Float>(0))
  }

  @Test("ProcessMetrics reports live footprint, peak footprint, and secureZero wipes buffers")
  func processMetricsAndSecureZero() {
    let rss = ProcessMetrics.residentBytes()
    let footprint = ProcessMetrics.physFootprintBytes()
    let peak = ProcessMetrics.peakFootprintBytes()

    #expect(rss > 0)
    #expect(footprint > 0)
    #expect(peak > 0)
    #expect(peak >= footprint)

    var secret: [UInt8] = Array("s3cr3t-t0k3n-payload".utf8)
    #expect(secret.contains(where: { $0 != 0 }))
    ProcessMetrics.secureZero(&secret)
    #expect(secret.allSatisfy { $0 == 0 })

    var empty: [UInt8] = []
    ProcessMetrics.secureZero(&empty)
    #expect(empty.isEmpty)

    var rawBuf: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD]
    rawBuf.withUnsafeMutableBytes { raw in
      unsafe ProcessMetrics.secureZero(raw)
    }
    #expect(rawBuf == [0, 0, 0, 0])
  }

  @Test("MemoryRegistry tracks built-in and custom gauges with saturating unaccountedBytes()")
  func memoryRegistryGaugesAndUnaccountedMath() {
    let registry = MemoryRegistry()
    registry.set(.gpuBuffers, bytes: 1_000)
    registry.add(.gpuBuffers, bytes: 500)
    registry.subtract(.gpuBuffers, bytes: 200)
    #expect(registry.bytes(for: .gpuBuffers) == 1_300)

    // Saturating subtraction never underflows; update adjusts by delta cleanly.
    registry.subtract(.gpuTextures, bytes: 999)
    #expect(registry.bytes(for: .gpuTextures) == 0)
    registry.update(.glyphAtlas, from: 0, to: 4_096)
    registry.update(.glyphAtlas, from: 4_096, to: 2_048)
    #expect(registry.bytes(for: .glyphAtlas) == 2_048)

    registry.set(.imageAtlas, bytes: 8_192)
    registry.set(.retainedTrees, bytes: 16_384)
    registry.set(custom: "decodePool", bytes: 1_024)
    registry.add(custom: "decodePool", bytes: 512)
    registry.subtract(custom: "decodePool", bytes: 256)
    #expect(registry.bytes(forCustom: "decodePool") == 1_280)

    let snap = registry.snapshot()
    #expect(snap.gpuBuffersBytes == 1_300)
    #expect(snap.glyphAtlasBytes == 2_048)
    #expect(snap.imageAtlasBytes == 8_192)
    #expect(snap.retainedTreesBytes == 16_384)
    #expect(snap.customGauges["decodePool"] == 1_280)
    #expect(snap.totalAccountedBytes == 2_048 + 8_192 + 16_384 + 1_280)
    #expect(snap.physFootprintBytes > 0)
    #expect(snap.peakFootprintBytes >= snap.physFootprintBytes)

    // Synthetic snapshots validate saturating subtraction & overflow clamping.
    let leakSnap = MemorySnapshot(
      gpuBuffersBytes: 1_000,
      retainedTreesBytes: 2_000,
      physFootprintBytes: 10_000
    )
    #expect(leakSnap.totalAccountedBytes == 2_000)
    #expect(leakSnap.unaccountedBytes() == 8_000)

    let overAccountedSnap = MemorySnapshot(
      gpuBuffersBytes: 8_000,
      retainedTreesBytes: 5_000,
      physFootprintBytes: 10_000
    )
    #expect(overAccountedSnap.unaccountedBytes() == 5_000)

    let overflowSnap = MemorySnapshot(
      gpuBuffersBytes: UInt64.max - 10,
      gpuTexturesBytes: 100,
      physFootprintBytes: UInt64.max
    )
    #expect(overflowSnap.logicalGPUBytes == UInt64.max)
    #expect(overflowSnap.unaccountedBytes() == UInt64.max)

    registry.remove(custom: "decodePool")
    #expect(registry.bytes(forCustom: "decodePool") == 0)
    registry.reset()
    #expect(registry.snapshot().totalAccountedBytes == 0)
  }
}
