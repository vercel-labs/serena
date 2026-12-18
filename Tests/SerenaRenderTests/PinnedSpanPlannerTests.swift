import SerenaRender
import Testing

@Suite("Pinned primitive draws")
struct PinnedSpanPlannerTests {
  private struct Draw: Equatable {
    let range: Range<Int>
    let kind: PrimitiveKind?

    init(_ range: Range<Int>, _ kind: PrimitiveKind? = nil) {
      self.range = range
      self.kind = kind
    }
  }

  private func instances(_ kinds: [PrimitiveKind?]) -> [GPUInstance] {
    kinds.map { GPUInstance(rect: .zero, params: SIMD4(0, $0?.shaderValue ?? .nan, 0, 1)) }
  }

  private func draws(
    _ instances: [GPUInstance], in range: Range<Int>? = nil,
    available: Bool = true, main: Bool = true, lcd: Bool = false
  ) -> [Draw] {
    let span: Span<GPUInstance> = instances.isEmpty ? .init() : instances.span
    var draws: [Draw] = []
    PinnedSpanPlanner.forEachDraw(
      instances: span, range: range ?? instances.indices,
      pinnedAvailable: available, isMainFrameTarget: main, isLCDDualSource: lcd
    ) { draws.append(Draw($0, $1)) }
    return draws
  }

  @Test("Only main, non-LCD draws with specialized pipelines can split")
  func eligibility() {
    let scene = instances([.shadow, .rect, .glyph].flatMap { Array(repeating: $0, count: 10) })
    #expect(draws(scene) == [Draw(0..<10, .shadow), Draw(10..<20, .rect), Draw(20..<30, .glyph)])
    #expect(draws(scene, available: false) == [Draw(0..<30)])
    #expect(draws(scene, main: false) == [Draw(0..<30)])
    #expect(draws(scene, lcd: true) == [Draw(0..<30)])
  }

  @Test("Ranges clamp to the instance buffer and retain absolute draw indices")
  func ranges() {
    let scene = instances([.image, .shadow, .rect, .glyph])
    #expect(draws([], in: Int.min..<Int.max).isEmpty)
    #expect(draws(scene, in: Int.min..<0).isEmpty)
    #expect(draws(scene, in: 2..<2).isEmpty)
    #expect(draws(scene, in: 4..<Int.max).isEmpty)
    #expect(draws(scene, in: 10..<20).isEmpty)
    #expect(draws(scene, in: Int.min..<1) == [Draw(0..<1)])
    #expect(draws(scene, in: 2..<3) == [Draw(2..<3, .rect)])
    #expect(draws(scene, in: 3..<Int.max) == [Draw(3..<4, .glyph)])
    #expect(draws(scene, in: 1..<Int.max) == [Draw(1..<4)])
    #expect(draws(scene, in: Int.min..<Int.max) == [Draw(0..<4)])
  }

  @Test("General draws merge only after counting every distinct primitive kind")
  func generalDraws() {
    let scene = instances([.rect, .triangle, .segment].flatMap { Array(repeating: $0, count: 8) })
    #expect(draws(scene) == [Draw(0..<8, .rect), Draw(8..<24)])
    #expect(draws(scene, in: 1..<24) == [Draw(1..<24)])
    #expect(draws(scene, in: 8..<24) == [Draw(8..<24)])
  }

  @Test("Malformed discriminants stay on the general pipeline")
  func malformedKinds() {
    let malformed: [Float] = [.nan, .infinity, -.infinity, -1, 0.25, 14, 255, 256]
    var scene = instances(Array(repeating: .rect, count: 16))
    for (i, raw) in malformed.enumerated() { scene[i].params.y = raw }
    #expect(draws(scene) == [Draw(0..<8), Draw(8..<16, .rect)])
  }

  @Test("A late 65th run cancels the entire split before encoding")
  func runLimit() {
    let kinds: [PrimitiveKind?] = (0..<64).map { $0.isMultiple(of: 2) ? .rect : .shadow }
    var scene = instances(kinds.flatMap { Array(repeating: $0, count: 9) })
    #expect(draws(scene) == reference(kinds.flatMap { Array(repeating: $0, count: 9) }))
    scene.append(contentsOf: instances([.glyph]))
    #expect(draws(scene) == [Draw(scene.indices)])
  }

  @Test("A failed encoder stops at the throwing draw")
  func failedDraw() {
    enum Failure: Error { case stopped }
    let scene = instances([.rect, .shadow, .glyph].flatMap { Array(repeating: $0, count: 8) })
    var visited: [Draw] = []
    #expect(throws: Failure.stopped) {
      try PinnedSpanPlanner.forEachDraw(instances: scene.span, range: scene.indices) {
        range, kind throws(Failure) in
        visited.append(Draw(range, kind))
        if kind == .shadow { throw .stopped }
      }
    }
    #expect(visited == [Draw(0..<8, .rect), Draw(8..<16, .shadow)])
  }

  @Test("Nonzero slices agree with exhaustive grouping around the average and run limits")
  func grouping() {
    let pattern: [PrimitiveKind?] = [.rect, .glyph, nil, .segment, .image, .shadow, .triangle]
    for width in [1, 2, 7, 8, 9, 16] {
      for count in [1, 7, 8, 15, 16, 17, 23, 24, 25, 511, 512, 513, 520] {
        let kinds = (0..<count).map { pattern[($0 / width) % pattern.count] }
        let scene = instances([.glyph] + kinds + [.shadow])
        #expect(draws(scene, in: 1..<(count + 1)) == reference(kinds, offset: 1))
      }
    }
  }

  /// Count all raw runs first. Independently group the final shader sequence by pipeline.
  private func reference(_ kinds: [PrimitiveKind?], offset: Int = 0) -> [Draw] {
    let changes = zip(kinds, kinds.dropFirst()).filter { $0 != $1 }.count
    let runs = 1 + changes
    if runs > 64 || (runs > 1 && runs * 8 > kinds.count) {
      return [Draw(offset..<(offset + kinds.count))]
    }
    let specialized: Set<PrimitiveKind> = [.rect, .shadow, .glyph]
    let shaders = kinds.map { $0.flatMap { specialized.contains($0) ? $0 : nil } }
    var result: [Draw] = []
    var i = 0
    while i < shaders.count {
      let first = i
      while i < shaders.count && shaders[first] == shaders[i] { i += 1 }
      result.append(Draw((offset + first)..<(offset + i), shaders[first]))
    }
    return result
  }
}
