import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaShowcase

@Suite @AppActor
struct GlassShowcaseTests {
  @Test("The public glass controls alter the live backdrop, merge the tools and animate removal")
  func glassControls() async throws {
    let session = try await HeadlessSession(
      width: 500, height: 400, theme: .dark, preferNativeWebGPU: true
    ) {
      LiquidGlassScene()
    }
    try await session.settle()
    let initial = try await session.framebuffer()
    try #require(try await session.press(id: "shift-light"))
    let shifted = try await session.framebuffer()
    #expect(PixelDiff.compare(initial, shifted).mismatchedPixels > 10_000)
    try #require(try await session.press(id: "toggle-union"))
    let joined = try await session.framebuffer()
    #expect(PixelDiff.compare(shifted, joined).mismatchedPixels > 500)
    try #require(try await session.press(id: "toggle-union"))
    try #require(try await session.press(id: "toggle-tools"))
    let motion = try await session.advance(by: .milliseconds(80), fps: 25)
    #expect(motion.activeAnimations > 0)
    let moving = try await session.framebuffer()
    try await session.settle(maxFrames: 40, fps: 20)
    let collapsed = try await session.framebuffer()
    #expect(PixelDiff.compare(moving, collapsed).mismatchedPixels > 200)
    #expect(try await session.treeJSON().contains("Expand"))
    try #require(try await session.press(id: "toggle-tools"))
    try await session.settle(maxFrames: 40, fps: 20)
    #expect(try await session.treeJSON().contains("Collapse"))
  }
}
