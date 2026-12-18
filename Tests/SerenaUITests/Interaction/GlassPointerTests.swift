import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

@Suite("Interactive glass presentation")
struct GlassPointerTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  @Test("Pointer lighting requests only a presentation, including on release and focus loss")
  func pointerFeedback() async throws {
    let root = Box {
      Box().frame(width: 100, height: 50)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
        .id("lens")
    }
    .frame(width: 220, height: 160)
    .background(.indigo)

    let host = await SerenaAppHost.start(
      root: root, width: 220, height: 160, scale: 2, preferNativeWebGPU: false)
    try await host.commitAndRender(at: 0)
    let rect = try #require(host.layoutRect(forKey: "lens"))
    let point = rect.origin + rect.size / 2
    let commit = await host.pipeline.lastCommitID
    let initial = await host.pipeline.framebuffer()
    try await host.dispatch(.pointer(.init(position: [215, 155], phase: .moved)))
    #expect(!host.needsPresent)
    try await host.dispatch(.pointer(.init(position: point, phase: .moved)))
    #expect(host.needsPresent && !host.needsCommit)
    try await host.renderFrame(at: 0.01)
    let hover = await host.pipeline.framebuffer()
    #expect(hover.bytes != initial.bytes)

    try await host.dispatch(.pointer(.init(position: point, button: .primary, phase: .down)))
    #expect(host.needsPresent)
    try await host.renderFrame(at: 0.02)
    let pressed = await host.pipeline.framebuffer()
    #expect(pressed.bytes != hover.bytes)
    try await host.dispatch(.pointer(.init(position: point, button: .primary, phase: .up)))
    #expect(host.needsPresent)
    try await host.renderFrame(at: 0.03)
    #expect(await host.pipeline.framebuffer().bytes == hover.bytes)

    try await host.dispatch(.focusChange(false))
    #expect(host.needsPresent)
    try await host.renderFrame(at: 0.04)
    #expect(await host.pipeline.framebuffer().bytes == initial.bytes)
    #expect(await host.pipeline.lastCommitID == commit)
  }

  @AppActor
  @Test("The gap between two interactive surfaces stays idle")
  func gap() async throws {
    let root = HStack(spacing: 100) {
      Box().frame(width: 50, height: 50).glassEffect(.regular.interactive()).id("a")
      Box().frame(width: 50, height: 50).glassEffect(.regular.interactive()).id("b")
    }
    let host = await SerenaAppHost.start(root: root, width: 200, height: 50)
    try await host.commitAndRender(at: 0)
    let a = try #require(host.layoutRect(forKey: "a"))
    let b = try #require(host.layoutRect(forKey: "b"))
    let left = a.origin + a.size / 2
    let right = b.origin + b.size / 2
    let middle = (left + right) / 2
    try await host.dispatch(.pointer(.init(position: middle, phase: .moved)))
    #expect(!host.needsPresent)
    try await host.dispatch(.pointer(.init(position: right, phase: .moved)))
    #expect(host.needsPresent)
    try await host.renderFrame(at: 0.01)
    try await host.dispatch(.pointer(.init(position: middle, phase: .moved)))
    #expect(host.needsPresent)
  }

  @AppActor
  @Test("Passive effects do not request frames for cursor motion")
  func passive() async throws {
    let root = Box().frame(width: 100, height: 50).glassEffect(.clear.interactive(false))
    let host = await SerenaAppHost.start(root: root, width: 100, height: 50)
    try await host.commitAndRender(at: 0)
    try await host.dispatch(.pointer(.init(position: [50, 25], phase: .moved)))
    #expect(!host.needsPresent)
  }
}
