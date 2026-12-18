import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaRuntime
import SerenaText
import Synchronization
import Testing

#if os(WASI)
  private let isWASI = true
#else
  private let isWASI = false
#endif

private actor TestExecutorActor {
  nonisolated let executor: DedicatedThreadExecutor
  var count: Int = 0

  init(executor: DedicatedThreadExecutor) {
    self.executor = executor
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  func increment() -> UInt64 {
    count += 1
    return DedicatedThreadExecutor.currentThreadNumericID()
  }

  func stopFromWorkerThread() {
    executor.stop()
  }

  func currentCount() -> Int {
    count
  }
}

@Suite("SerenaRuntime Visual, Layout & Executor Regressions")
struct DedicatedThreadExecutorTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("opacity < 1 prevents border fill bleed and isolates container group opacity")
  func opacityBorderNoBleedAndGroupIsolation() async throws {
    let session = await AppSession.start(width: 140, height: 80, clearColor: .black)
    let pipeline = await session.pipeline

    // Leaf box: opaque green fill + opaque red 8pt border at opacity 0.5.
    // Container: opacity 0.5 with two overlapping opaque red children (no explicit layerIsolation).
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(140), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 10, left: 10),
            width: .points(40), height: .points(40)
          ),
          visual: NodeVisual(
            background: Color(red: 0, green: 1, blue: 0, alpha: 1),
            borderColor: Color(red: 1, green: 0, blue: 0, alpha: 1),
            borderWidth: 8,
            opacity: 0.5
          )
        ),
        NodeDescriptor(
          id: 3,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 10, left: 60),
            width: .points(60), height: .points(40)
          ),
          visual: NodeVisual(opacity: 0.5),
          children: [
            NodeDescriptor(
              id: 4,
              style: CompactStyle(
                position: .absolute, insets: PositionInsets(top: 0, left: 0),
                width: .points(40), height: .points(40)
              ),
              visual: NodeVisual(background: Color(red: 1, green: 0, blue: 0, alpha: 1))
            ),
            NodeDescriptor(
              id: 5,
              style: CompactStyle(
                position: .absolute, insets: PositionInsets(top: 0, left: 20),
                width: .points(40), height: .points(40)
              ),
              visual: NodeVisual(background: Color(red: 1, green: 0, blue: 0, alpha: 1))
            ),
          ]
        ),
      ]
    )

    await session.commit(root: root, viewport: SIMD2(140, 80), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)
    let fb = await pipeline.framebuffer()

    // Pixel inside the 8pt red border ring of box 2 must NOT bleed green fill!
    let borderPx = fb.pixel(x: 13, y: 30)
    #expect(borderPx.r > 150)
    #expect(borderPx.g == 0)

    // Container 3 must open an isolated group layer so overlapped & single child pixels match!
    #expect(await pipeline.lastFramePlan.layerPlan.scopes.filter(\.disposition.isRender).count == 1)
    let singleChildPx = fb.pixel(x: 70, y: 30)
    let overlappedPx = fb.pixel(x: 90, y: 30)
    #expect(singleChildPx == overlappedPx)
    #expect(singleChildPx.r > 150 && singleChildPx.r < 220)
  }

  @Test("Uniform continuous squircle cornerRadii < 0 preserves sign and sanitizes non-finite radii")
  func uniformSquirclePreservedAndSanitized() async throws {
    let sanitized = NodeVisual(cornerRadii: SIMD4(.nan, .infinity, -12, 6))
    #expect(sanitized.cornerRadii == SIMD4(0, 0, -12, 6))

    let session = await AppSession.start(width: 80, height: 80, clearColor: .black)
    let pipeline = await session.pipeline

    let squircle = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(80), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 10, left: 10),
            width: .points(60), height: .points(60)
          ),
          visual: NodeVisual(background: .white, cornerRadii: SIMD4(repeating: -18))
        )
      ]
    )
    let circular = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(80), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 10, left: 10),
            width: .points(60), height: .points(60)
          ),
          visual: NodeVisual(background: .white, cornerRadii: SIMD4(repeating: 18))
        )
      ]
    )

    await session.commit(root: squircle, viewport: SIMD2(80, 80), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)
    let fbSquircle = await pipeline.framebuffer()

    await session.commit(root: circular, viewport: SIMD2(80, 80), at: 0.1)
    _ = try await pipeline.renderFrame(at: 0.1)
    let fbCircular = await pipeline.framebuffer()

    // Squircle corners stay rounded (black at (10, 10)) and differ from circular corners.
    #expect(fbSquircle.pixel(x: 10, y: 10).r == 0)
    #expect(fbSquircle.pixel(x: 40, y: 40).r == 255)
    #expect(fbSquircle != fbCircular)
  }

  @Test("display: .none suppresses visuals, text, shadows, children, and hits")
  func displayNoneSuppressedAndEdgeSanitization() async throws {
    let session = await AppSession.start(width: 120, height: 80, clearColor: .black)
    let pipeline = await session.pipeline

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(display: .none, width: .points(80), height: .points(40)),
          visual: NodeVisual(
            background: .white,
            shadow: .init(color: .white, sigma: 8, offset: SIMD2(4, 4))
          ),
          text: ("Hidden", TextStyle(fontSize: 18, color: .white)),
          children: [
            NodeDescriptor(
              id: 3,
              style: CompactStyle(width: .points(40), height: .points(40)),
              visual: NodeVisual(background: Color(red: 1, green: 0, blue: 0, alpha: 1))
            )
          ]
        ),
        // Constrained box with 0 content width and negative/NaN padding edge:
        NodeDescriptor(
          id: 4,
          style: CompactStyle(
            padding: EdgeInsets(top: .nan, leading: 10, bottom: -5, trailing: 10),
            width: .points(20),
            height: .points(20)
          ),
          text: ("Tight", TextStyle(fontSize: 12, color: .white))
        ),
      ]
    )

    await session.commit(root: root, viewport: SIMD2(120, 80), at: 0.0)
    let stats = try await pipeline.renderFrame(at: 0.0)
    #expect(await session.explainLayout(for: 2)?.reason.contains("display: none") == true)
    #expect(await session.lastLayoutRect(for: 2) == .zero)
    #expect(await session.lastLayoutRect(for: 3) == .zero)
    #expect(await pipeline.pick(at: SIMD2(20, 20)).hits.map(\.nodeID).contains(2) == false)
    #expect(await pipeline.pick(at: SIMD2(20, 20)).hits.map(\.nodeID).contains(3) == false)
    #expect(stats.instanceCount >= 1)
  }

  @Test("Stale grid templates clear cleanly and registerFont dirties retained text nodes")
  func staleGridTemplateClearingAndRegisterFont() async {
    let session = await AppSession.start(width: 200, height: 100, clearColor: .black)

    let gridded = NodeDescriptor(
      id: 1,
      style: CompactStyle(display: .grid, width: .points(200), height: .points(100)),
      gridColumns: [.points(60), .points(60)],
      children: [
        NodeDescriptor(id: 2, style: CompactStyle(height: .points(30))),
        NodeDescriptor(id: 3, style: CompactStyle(height: .points(30))),
      ]
    )
    await session.commit(root: gridded, viewport: SIMD2(200, 100), at: 0.0)
    #expect(await session.lastLayoutRect(for: 3)?.x == 60)

    // Clearing gridColumns on the same node must remove the stale 2-column track template.
    let ungridded = NodeDescriptor(
      id: 1,
      style: CompactStyle(display: .grid, width: .points(200), height: .points(100)),
      gridColumns: [],
      children: [
        NodeDescriptor(id: 2, style: CompactStyle(height: .points(30))),
        NodeDescriptor(id: 3, style: CompactStyle(height: .points(30))),
      ]
    )
    await session.commit(root: ungridded, viewport: SIMD2(200, 100), at: 0.1)
    #expect(await session.lastLayoutRect(for: 3)?.x == 0)

    // Registering a font dirties retained text nodes without crashing.
    let textRoot = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(200), height: .points(100)),
      children: [
        NodeDescriptor(id: 10, text: ("FontCheck", TextStyle(fontSize: 16, color: .white)))
      ]
    )
    await session.commit(root: textRoot, viewport: SIMD2(200, 100), at: 0.2)
    await session.registerFont(BundledFonts.jetBrainsMonoBold)
    await session.commit(root: textRoot, viewport: SIMD2(200, 100), at: 0.3)
    #expect((await session.lastLayoutRect(for: 10)?.width ?? 0) > 20)
  }

  @Test(
    "DedicatedThreadExecutor handles concurrent enqueue, concurrent stop, post-stop & self-stop",
    .enabled(if: !isWASI)
  )
  func dedicatedThreadExecutorConcurrencyAndTeardown() async {
    let executor = DedicatedThreadExecutor(name: "serena.test.concurrent")
    let expectedTID = executor.workerThreadID
    #expect(expectedTID != 0)
    let worker = TestExecutorActor(executor: executor)

    let completed = Atomic<Int>(0)
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<24 {
        group.addTask {
          _ = await worker.increment()
          completed.wrappingAdd(1, ordering: .relaxed)
        }
      }
      // Race concurrent stop() calls alongside in-flight actor hops.
      for _ in 0..<4 {
        group.addTask {
          executor.stop()
        }
      }
    }
    #expect(completed.load(ordering: .acquiring) == 24)
    #expect(await worker.currentCount() == 24)

    // Post-shutdown enqueue must still run serially without hanging or leaking jobs.
    _ = await worker.increment()
    #expect(await worker.currentCount() == 25)

    // Calling stop() from inside the worker thread itself must detach cleanly and never deadlock.
    let selfStopExecutor = DedicatedThreadExecutor(name: "serena.test.selfstop")
    let selfStopActor = TestExecutorActor(executor: selfStopExecutor)
    let tid = await selfStopActor.increment()
    #expect(tid == selfStopExecutor.workerThreadID)
    await selfStopActor.stopFromWorkerThread()
    selfStopExecutor.stop()
  }
}
