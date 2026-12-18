#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import ucrt
#elseif canImport(WASILibc)
  private import WASILibc
#endif

/// One CPU mirror per physical vertex buffer. The frame borrows the updated array for draw
/// scheduling, so neither a separate staging copy nor a per-frame snapshot is needed.
@safe
package final class GPUInstanceUpload {
  package private(set) var instances: [GPUInstance] = []
  private var sourceCount: Int?

  package init() {}

  package func invalidate(releasingStorage: Bool = false) {
    sourceCount = nil
    if releasingStorage { instances.removeAll() }
  }

  /// Call only once the destination buffer is writable. The writer consumes each byte slice
  /// synchronously. Failed submissions must invalidate the mirror before reuse.
  package func upload(
    _ source: Span<GPUInstance>, composites: borrowing [GPUInstance],
    write: (Int, RawSpan) -> Void
  ) -> Int {
    // Empty Array storage is not guaranteed to meet GPUInstance's SIMD alignment.
    let tail: Span<GPUInstance> = composites.isEmpty ? .init() : composites.span
    let count = source.count + tail.count
    guard count > 0 else {
      instances.removeAll(keepingCapacity: true)
      sourceCount = nil
      return 0
    }
    let stride = MemoryLayout<GPUInstance>.stride
    var changes = InstanceChanges()
    guard sourceCount == source.count, instances.count == count,
      changes.collect(source, against: instances.span, offset: 0),
      changes.collect(tail, against: instances.span, offset: source.count)
    else {
      instances.removeAll(keepingCapacity: true)
      instances.reserveCapacity(count)
      source.withUnsafeBufferPointer { unsafe instances.append(contentsOf: $0) }
      tail.withUnsafeBufferPointer { unsafe instances.append(contentsOf: $0) }
      sourceCount = source.count
      Self.emit(instances, 0..<count, write)
      return count * stride
    }

    var uploaded = 0
    for index in 0..<changes.count {
      let range = changes.ranges[index]
      for i in range {
        instances[i] = i < source.count ? source[i] : tail[i - source.count]
      }
      Self.emit(instances, range, write)
      uploaded += range.count * stride
    }
    return uploaded
  }

  private static func emit(
    _ records: borrowing [GPUInstance], _ range: Range<Int>, _ write: (Int, RawSpan) -> Void
  ) {
    write(
      range.lowerBound * MemoryLayout<GPUInstance>.stride,
      unsafe records.span.extracting(range).bytes)
  }
}

/// Damage and upload planning compare the same padding-free, 128-byte shader records.
/// Layer cache keys occupy float lanes, including signed zeros and NaN bit patterns.
/// Skip equal blocks, refine dirty blocks to individual records, then visit either tail.
@safe
struct GPUInstanceDifferences {
  private var cursor = 0
  private var blockEnd = 0

  /// Pass the same spans on each call. Records before the cursor can be retired.
  mutating func next(in current: Span<GPUInstance>, against previous: Span<GPUInstance>) -> Int? {
    let shared = min(current.count, previous.count)
    while cursor < shared {
      if cursor == blockEnd {
        blockEnd = min(cursor + 32, shared)
        if Self.equal(current, previous, in: cursor..<blockEnd) {
          cursor = blockEnd
          continue
        }
      }
      let index = cursor
      cursor += 1
      if !Self.equal(current, previous, in: index..<cursor) { return index }
    }
    guard cursor < max(current.count, previous.count) else { return nil }
    cursor += 1
    return cursor - 1
  }

  private static func equal(
    _ current: Span<GPUInstance>, _ previous: Span<GPUInstance>, in range: Range<Int>
  ) -> Bool {
    current.extracting(range).withUnsafeBufferPointer { lhs in
      previous.extracting(range).withUnsafeBufferPointer { rhs in
        guard let a = lhs.baseAddress, let b = rhs.baseAddress else { return false }
        return unsafe memcmp(a, b, range.count * MemoryLayout<GPUInstance>.stride) == 0
      }
    }
  }
}

/// Limit queue writes even for highly fragmented edits.
private struct InstanceChanges {
  var ranges: InlineArray<16, Range<Int>> = .init(repeating: 0..<0)
  var count = 0
  private var moved = false
  private var changed = 0

  mutating func collect(
    _ source: Span<GPUInstance>, against previous: Span<GPUInstance>, offset: Int
  ) -> Bool {
    guard !source.isEmpty else { return true }
    let baseline = previous.extracting(offset..<(offset + source.count))
    var differences = GPUInstanceDifferences()
    while let i = differences.next(in: source, against: baseline) {
      let index = i + offset
      // Prefer one bulk copy to rewriting dense animations record by record.
      changed += 1
      if changed > max(8, previous.count / 4) { return false }
      // A kind change or multiple displaced primitives may indicate a reorder or list jump.
      if source[i].params.y != baseline[i].params.y { return false }
      if source[i].rect != baseline[i].rect {
        if moved { return false }
        moved = true
      }
      if count > 0, ranges[count - 1].upperBound == index {
        ranges[count - 1] = ranges[count - 1].lowerBound..<(index + 1)
      } else {
        guard count < ranges.count else { return false }
        ranges[count] = index..<(index + 1)
        count += 1
      }
    }
    return true
  }
}
