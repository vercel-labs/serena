import SerenaCore
import SerenaRuntime
import SerenaUI
import Testing

#if canImport(Darwin)
  private import Darwin
#endif

private struct NestedPanel: View {
  let depth: Int

  var body: some View {
    VStack {
      if depth == 0 {
        Text("Ready").id("leaf")
      } else {
        AnyView(NestedPanel(depth: depth - 1))
      }
    }
    .padding(1)
    .environment(\.reducedMotion, true)
    .id("panel-\(depth)")
  }
}

@Suite("Application worker")
struct AppActorWorkerSpikeTests {
  @Test("One app worker survives suspension and is distinct from the shell and render workers")
  @AppActor
  func affinity() async throws {
    AppActor.shared.preconditionIsolated()
    let initial = NativeWorker.currentThreadID
    try #require(initial != 0)
    #expect(NativeWorker.isManagedWorkerThread)
    #expect(!MainThreadAwaiter.isPhysicalInitialThread)
    #expect(initial != RenderActor.shared.renderThreadID)
    let main = await MainActor.run { NativeWorker.currentThreadID }
    #expect(main != initial)
    await Task.yield()
    AppActor.shared.preconditionIsolated()
    #expect(initial == NativeWorker.currentThreadID)
    let independent = Task.detached { @AppActor in NativeWorker.currentThreadID }
    #expect(await independent.value == initial)
  }

  @Test("A deeply composed view can be evaluated inside a single synchronous actor job")
  @AppActor
  func composedView() async throws {
    #if canImport(Darwin)
      let bytes = unsafe pthread_get_stacksize_np(pthread_self())
      try #require(bytes >= 8 * 1024 * 1024)
    #endif
    let host = await SerenaAppHost.start(root: NestedPanel(depth: 18), width: 320, height: 200)
    _ = await host.commit(at: 0)
    #expect(host.semanticTree.node(forKey: "leaf")?.label == "Ready")
    await host.pipeline.closeWindowResources()
  }

  @Test("Invalid stack sizes fail without running the body")
  func failedCreation() {
    let worker = NativeWorker(name: "invalid", stackReservation: -1) {
      Issue.record("Unexpected worker")
    }
    #expect(worker == nil)
  }
}
