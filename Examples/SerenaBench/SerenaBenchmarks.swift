internal import SerenaCore
internal import SerenaGPU
internal import SerenaLayout
internal import SerenaMotion
package import SerenaPerf
internal import SerenaRender

/// Canonical `PLAN.md` performance workloads and steady-frame allocation audits.
package enum SerenaBenchmarks {
  /// Stable benchmark identifiers executed by `runAll(samples:filter:)`.
  package static let thousandSpringQuadsName = "thousand_spring_quads"
  package static let millionRowListName = "million_row_list"
  package static let millionRowVariableListName = "million_row_variable_list"
  package static let coldFirstFrameName = "cold_first_frame"
  package static let layoutSolve1000NodesName = "layout_solve_1000_nodes"

  /// Release latency budgets from `PLAN.md` (milliseconds).
  package static let thousandSpringQuadsBudgetMs = 4.0
  package static let millionRowListBudgetMs = 1.5
  package static let millionRowVariableListBudgetMs = 1.0
  package static let coldFirstFrameBudgetMs = 150.0
  package static let listMaxRealizedRows = 40

  /// Warms up a 250-node `AnimationStore`, `MotionScene`, `ScrollPhysics`, and pre-reserved
  /// `UniqueArray<GPUInstance>` encoder, then executes 120 steady-state animating ticks (1 second
  /// at 120 Hz) and returns the exact net heap delta.
  package static func steadyFrameAllocationAudit() -> AllocationDelta {
    let nodeCount = 250
    let dt = 1.0 / 120.0
    var animStore = makeSteadyAnimationStore(nodeCount: nodeCount)
    var motionScene = makeSteadyMotionScene(nodeCount: nodeCount)
    var scroll = makeSteadyScrollPhysics()
    let external = ExternalTextureWorkload()
    let pinned = PinnedSpanWorkload()
    var effects = EffectArenaWorkload(auxiliaryID: external.id)
    var instances = UniqueArray<GPUInstance>(capacity: nodeCount * 4)
    var time = 0.0
    var checksum: UInt64 = 0
    let shadowColor = Color.srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.22)
    let borderColor = Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14)

    let delta = AllocationGate.measure(warmup: 4, iterations: 120) {
      time += dt
      _ = animStore.tick(at: time)
      animStore.clearSettledEvents()
      _ = motionScene.tick(at: time)
      _ = scroll.step(dt: dt)

      instances.removeAll()
      encodeSteadyNodes(
        motionScene: motionScene,
        animStore: animStore,
        scrollY: Float(scroll.offset.y),
        shadowColor: shadowColor,
        borderColor: borderColor,
        into: &instances
      )
      external.encode(scrollY: Float(scroll.offset.y), into: &instances)
      checksum ^= pinned.encode()
      checksum ^= effects.encode(time: Float(time))
      checksum ^= foldInstances(instances.span)
    }

    AllocationGate.blackBox(checksum)
    precondition(
      animStore.activeTrackCount > 0 && motionScene.store.activeTrackCount > 0
        && scroll.isAnimating && instances.count == nodeCount * 2 + 1,
      "Steady-frame allocation audit must keep animations, scroll, and encoding active"
    )
    return delta
  }

  /// Benchmarks 1,000 spring-animated rounded rectangles plus analytic shadows ticked in
  /// `AnimationStore` and encoded into a pre-reserved `UniqueArray<GPUInstance>`.
  package static func benchmarkThousandSpringQuads(
    samples: Int = 7,
    warmup: Int = 2
  ) -> BenchmarkResult {
    let quadCount = 1_000
    let dt = 1.0 / 120.0
    var store = makeThousandSpringStore(quadCount: quadCount)
    let palette = makeQuadPalette(count: quadCount)
    var instances = UniqueArray<GPUInstance>(capacity: quadCount * 2 + 16)
    let shadowColor = Color.srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.24)
    let borderColor = Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16)
    var time = 0.0
    var checksum: UInt64 = 0

    let result = BenchmarkRunner.run(
      name: thousandSpringQuadsName,
      warmup: warmup,
      samples: samples,
      budgetMs: thousandSpringQuadsBudgetMs
    ) {
      time += dt
      _ = store.tick(at: time)
      store.clearSettledEvents()
      instances.removeAll()

      for idx in 0..<quadCount {
        let id = MotionNodeID(UInt64(idx + 1))
        let x = Float(store.value(node: id, property: .x) ?? 0.0)
        let y = Float(store.value(node: id, property: .y) ?? 0.0)
        let radius = Float(store.value(node: id, property: .cornerRadius) ?? 8.0)
        let opacity = Float(store.value(node: id, property: .opacity) ?? 1.0)
        let rect = SIMD4<Float>(x, y, 48.0, 32.0)
        let shadowRect = SIMD4<Float>(x, y + 3.0, 48.0, 32.0)
        let fill = palette[idx].scaledOpacity(by: opacity)

        instances.append(
          GPUInstance.shadow(rect: shadowRect, radius: radius, color: shadowColor, sigma: 6.0)
        )
        instances.append(
          GPUInstance.roundedRect(
            rect: rect,
            radius: radius,
            fill: fill,
            border: borderColor,
            borderWidth: 1.0
          )
        )
      }
      checksum ^= foldInstances(instances.span)
    }

    AllocationGate.blackBox(checksum)
    return result
  }

  /// Benchmarks 1,000,000-row `List` scroll jumps and commits via `SerenaAppHost`
  /// while ensuring `<= 40` rows are realized on every commit.
  package static func benchmarkMillionRowList(
    samples: Int = 7,
    warmup: Int = 2
  ) async -> BenchmarkResult {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let outcome = await runMillionRowListAudit(samples: samples, warmup: warmup)
    return outcome.result
  }

  /// Benchmarks 1,000,000-row variable-height `List` (`ListController` + Fenwick
  /// `VariableHeightIndex`) O(log N) seeks and `commitAndRender` frames via `SerenaAppHost`,
  /// verifying `<= 40` realized rows and 0 `@AppActor` commits during intra-window 120 Hz scroll.
  package static func benchmarkMillionRowVariableList(
    samples: Int = 15,
    warmup: Int = 2
  ) async -> BenchmarkResult {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let outcome = await Self.runMillionRowVariableListAudit(samples: samples, warmup: warmup)
    return outcome.result
  }

  /// Benchmarks constructing a fresh `SerenaGPUBackend` (`.automatic` hardware GPU when
  /// available, `SerenaRef` fallback otherwise) and submitting a 64-primitive UI frame.
  package static func benchmarkColdFirstFrame(
    samples: Int = 7,
    warmup: Int = 1
  ) -> BenchmarkResult {
    let width = 640
    let height = 480
    let clearColor = Color.srgb(red: 0.07, green: 0.08, blue: 0.11).simd
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let frameInstances = makeColdFrameInstances(count: 64)
    precondition(frameInstances.count == 64, "Cold first-frame workload must emit 64 primitives")
    var checksum: UInt64 = 0

    let result = BenchmarkRunner.run(
      name: coldFirstFrameName,
      warmup: warmup,
      samples: samples,
      budgetMs: coldFirstFrameBudgetMs
    ) {
      let backend = SerenaGPUBackend(
        width: width,
        height: height,
        clearColor: clearColor,
        preferNativeWebGPU: true
      )
      do {
        try backend.submit(globals: globals, instances: frameInstances.span)
      } catch {
        preconditionFailure("Cold first-frame submission failed: \(error)")
      }
      let bytes = backend.framebuffer.bytes
      if !bytes.isEmpty {
        let mid = bytes.count / 2
        checksum =
          (checksum &* 0x9E37_79B9_7F4A_7C15)
          ^ UInt64(bytes[0])
          ^ (UInt64(bytes[mid]) << 8)
          ^ (UInt64(bytes[bytes.count - 1]) << 16)
      }
    }

    AllocationGate.blackBox(checksum)
    return result
  }

  /// Benchmarks pure-Swift `LayoutStore` solving a full 1,000-node nested Flexbox + Grid tree.
  package static func benchmarkLayoutSolve1000Nodes(
    samples: Int = 7,
    warmup: Int = 2
  ) -> BenchmarkResult {
    var tree = makeThousandNodeLayoutTree()
    var iteration = 0
    var checksum: UInt64 = 0

    let result = BenchmarkRunner.run(
      name: layoutSolve1000NodesName,
      warmup: warmup,
      samples: samples,
      budgetMs: nil
    ) {
      for leaf in tree.leaves {
        tree.store.markDirty(leaf)
      }
      let width = 1_280.0 + Float(iteration % 16) * 4.0
      iteration += 1
      tree.store.computeLayout(
        root: tree.root,
        availableWidth: width,
        availableHeight: 720.0
      )
      let rootRect = tree.store.layout(of: tree.root)
      checksum =
        (checksum &* 0x9E37_79B9_7F4A_7C15)
        ^ UInt64(rootRect.width.bitPattern)
        ^ (UInt64(rootRect.height.bitPattern) << 16)
        ^ UInt64(tree.store.lastComputedNodeCount)
    }

    AllocationGate.blackBox(checksum)
    precondition(
      tree.store.liveNodeCount == 1_000 && tree.store.lastComputedNodeCount == 1_000,
      "Layout benchmark must solve all 1,000 nodes (computed \(tree.store.lastComputedNodeCount))"
    )
    return result
  }

  /// Runs all canonical `PLAN.md` benchmarks (optionally filtered by case-insensitive substring)
  /// and returns their latency summaries with live process RSS.
  package static func runAll(
    samples: Int = 7,
    warmup: Int? = nil,
    filter: String? = nil
  ) async -> [BenchmarkResult] {
    var results: [BenchmarkResult] = []
    results.reserveCapacity(5 + RenderWorkload.allCases.count)
    let defaultWarmup = warmup.map { max($0, 0) }

    if matchesFilter(thousandSpringQuadsName, filter: filter) {
      results.append(
        benchmarkThousandSpringQuads(samples: samples, warmup: defaultWarmup ?? 2)
      )
    }
    if matchesFilter(millionRowListName, filter: filter) {
      results.append(
        await benchmarkMillionRowList(samples: samples, warmup: defaultWarmup ?? 2)
      )
    }
    if matchesFilter(millionRowVariableListName, filter: filter) {
      results.append(
        await Self.benchmarkMillionRowVariableList(samples: samples, warmup: defaultWarmup ?? 2)
      )
    }
    if matchesFilter(coldFirstFrameName, filter: filter) {
      results.append(
        benchmarkColdFirstFrame(samples: samples, warmup: defaultWarmup ?? 1)
      )
    }
    if matchesFilter(layoutSolve1000NodesName, filter: filter) {
      results.append(
        benchmarkLayoutSolve1000Nodes(samples: samples, warmup: defaultWarmup ?? 2)
      )
    }
    for workload in RenderWorkload.allCases where matchesFilter(workload.rawValue, filter: filter) {
      results.append(await workload.run(samples: samples, warmup: defaultWarmup ?? 2))
    }
    return results
  }
}

extension SerenaBenchmarks {
  internal static func matchesFilter(_ name: String, filter: String?) -> Bool {
    guard let filter, !filter.isEmpty else {
      return true
    }
    return containsSubstring(name.lowercased(), needle: filter.lowercased())
  }

  private static func encodeSteadyNodes(
    motionScene: borrowing MotionScene,
    animStore: borrowing AnimationStore,
    scrollY: Float,
    shadowColor: Color,
    borderColor: Color,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    motionScene.forEachPresentedNode { presented in
      let dx = Float(animStore.value(node: presented.id, property: .x) ?? 0.0) * 0.01
      let dy = Float(animStore.value(node: presented.id, property: .y) ?? 0.0) * 0.01
      let rect = SIMD4<Float>(
        presented.rect.x + dx,
        presented.rect.y + dy - scrollY * 0.001,
        presented.rect.width,
        presented.rect.height
      )
      let shadowRect = SIMD4<Float>(rect.x, rect.y + 4.0, rect.z, rect.w)
      let radius = Float(presented.cornerRadius)
      let fill = presented.fill.scaledOpacity(by: Float(presented.opacity))
      instances.append(
        GPUInstance.shadow(rect: shadowRect, radius: radius, color: shadowColor, sigma: 8.0)
      )
      instances.append(
        GPUInstance.roundedRect(
          rect: rect,
          radius: radius,
          fill: fill,
          border: borderColor,
          borderWidth: 1.0
        )
      )
    }
  }

  private static func foldInstances(_ span: Span<GPUInstance>) -> UInt64 {
    var hash = UInt64(span.count)
    var i = 0
    while i < span.count {
      let inst = span[i]
      let rx = UInt64(inst.rect.x.bitPattern)
      let ry = UInt64(inst.rect.y.bitPattern)
      let fa = UInt64(inst.fill.w.bitPattern)
      hash = (hash &* 0x9E37_79B9_7F4A_7C15) ^ rx ^ (ry << 17) ^ (fa << 33)
      i &+= 1
    }
    return hash
  }

  private static func containsSubstring(_ haystack: String, needle: String) -> Bool {
    let hayBytes = Array(haystack.utf8)
    let needleBytes = Array(needle.utf8)
    guard !needleBytes.isEmpty else {
      return true
    }
    guard needleBytes.count <= hayBytes.count else {
      return false
    }
    let lastStart = hayBytes.count - needleBytes.count
    for start in 0...lastStart {
      var matched = true
      for offset in 0..<needleBytes.count where hayBytes[start + offset] != needleBytes[offset] {
        matched = false
        break
      }
      if matched {
        return true
      }
    }
    return false
  }
}
