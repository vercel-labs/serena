private import SerenaCore
private import SerenaLayout
internal import SerenaPerf
private import SerenaRender
private import SerenaRuntime
private import Synchronization

/// CPU workloads. Damage includes draw-range culling. Live updates include both actor hops.
internal enum RenderWorkload: String, CaseIterable {
  case unchanged = "render_damage_unchanged"
  case sparse = "render_damage_sparse"
  case dense = "render_damage_dense"
  case liveDelta = "render_live_delta"

  func run(samples: Int, warmup: Int) async -> BenchmarkResult {
    switch self {
    case .liveDelta: await Self.commitLiveDelta(samples: samples, warmup: warmup)
    case .unchanged, .sparse, .dense: planDamage(samples: samples, warmup: warmup)
    }
  }

  private func planDamage(samples: Int, warmup: Int) -> BenchmarkResult {
    let viewport = SIMD2<Float>(1_024, 1_024)
    let base = (0..<4_096).map { i in
      GPUInstance.roundedRect(
        rect: SIMD4(Float(i % 64 * 16), Float(i / 64 * 16), 14, 14), fill: .blue
      )
    }
    var changed = base
    if self == .dense {
      for index in changed.indices { changed[index].fill = Color.red.simd }
    } else if self == .sparse {
      changed[changed.count - 1].fill = Color.red.simd
    }

    // Bleed around the bottom-right quad also touches its left, top and diagonal neighbors.
    let expected = self == .sparse ? [4_030..<4_032, 4_094..<4_096] : [base.indices]
    var planner = DamagePlanner()
    _ = planner.plan(viewport: viewport, instances: base.span)
    var alternate = false
    return BenchmarkRunner.run(name: rawValue, warmup: warmup, samples: samples) {
      alternate.toggle()
      let records = alternate ? changed : base
      let draw = planner.plan(viewport: viewport, instances: records.span)
      guard case .partial(let rects) = draw else { preconditionFailure("Missing baseline") }
      precondition(rects.isEmpty == (self == .unchanged))
      if rects.isEmpty { return }
      let runs = DamagePlanner.cullInstances(
        instances: records.span, to: rects, viewport: viewport
      )
      precondition(runs.count == 1 && runs[0] == expected)
      AllocationGate.blackBox(UInt64(runs[0].count))
    }
  }

  @AppActor
  private static func commitLiveDelta(samples: Int, warmup: Int) async -> BenchmarkResult {
    let viewport = SIMD2<Float>(256, 256)
    let session = await AppSession.start(width: 256, height: 256, preferNativeWebGPU: false)
    let wakes = Atomic<Int>(0)
    await session.setLiveWakeHandler { _ = wakes.wrappingAdd(1, ordering: .relaxed) }
    let style = CompactStyle(width: .points(4), height: .points(4))
    let opacity = Live<Float>(1)
    let background = Live<Color>(.blue)
    let paint = NodeVisual(live: .init(background: background))
    let leaves = (0..<1_024).map { i in
      NodeDescriptor(id: NodeID(UInt64(i + 4)), style: style, visual: paint)
    }
    let branch = NodeDescriptor(
      id: 2, style: CompactStyle(width: .points(128), height: .points(128)),
      children: leaves, cacheToken: 1
    )
    // A shared live background is cacheable. Only the sibling changes on each commit.
    let sibling = NodeDescriptor(
      id: 3, style: style, visual: NodeVisual(live: .init(opacity: opacity))
    )
    var root = NodeDescriptor(id: 1, children: [branch, sibling])
    await session.commit(root: root, viewport: viewport, at: 0)
    var tick = 0
    let result = await BenchmarkRunner.runAsync(
      name: liveDelta.rawValue, warmup: warmup, samples: samples
    ) {
      tick += 1
      root.children[1].visual.background = tick.isMultiple(of: 2) ? .red : .blue
      await session.commit(root: root, viewport: viewport, at: Double(tick) / 120)
      precondition(session.lastCommitKind == .delta, "Expected the cached branch to be reused")
    }
    opacity.set(0.5)
    precondition(wakes.load(ordering: .relaxed) == 1)
    background.set(.red)
    precondition(wakes.load(ordering: .relaxed) == 2)
    await session.setLiveWakeHandler(nil)
    return result
  }
}
