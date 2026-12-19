import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRef
import SerenaRender
import SerenaTesting
import SerenaText
import SerenaUI
import Testing

@testable import SerenaGPU
@testable import SerenaRuntime

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

@Suite("Inline typography and interaction across renderers")
struct InlineRenderingTests {
  @AppActor
  private final class Hover {
    var truncated: Bool?
    var bounds: LayoutRect?
  }

  @AppActor
  private func paragraph(_ hover: Hover) -> some View {
    let paint = TextSpanDecoration(
      fill: .white, hoverFill: .black, borderColor: .black, hoverBorderColor: .white,
      borderWidth: 1, cornerRadius: 4, continuousCorners: true, verticalPadding: 1)
    let padding = HorizontalInsets(leading: 6, trailing: 6)
    return Text(
      styledRuns: [
        StyledTextRun("Review ", fontFamily: "Geist"),
        StyledTextRun(
          "a -> b", fontFamily: "Geist Mono", fontFeatures: ["liga": 0, "calt": 0],
          layoutInsets: padding, keepTogether: true, background: paint),
        StyledTextRun(" in "),
        StyledTextRun(
          "\u{FFFC}Documentation for the workspace and collaboration tools",
          link: "hub://org/123", fontFamily: "Geist", layoutInsets: padding,
          keepTogether: true, maxInlineWidth: 260, truncationMode: .tail,
          attachment: .init(id: 1, width: 16, ascent: 16, baselineAlignment: .xHeightCentered),
          background: paint, selectionGranularity: .atomic, copyReplacement: "hub://org/123",
          attachmentImage: Image(systemName: "link"), linkID: "docs",
          onHover: { entered, bounds, truncated in
            if entered {
              hover.truncated = truncated
              hover.bounds = bounds
            }
          }),
        StyledTextRun(" with "),
        StyledTextRun(
          "project-b1f23a4c56789.tag", layoutInsets: padding, keepTogether: true,
          maxInlineWidth: 96, truncationMode: .middle, background: paint),
      ], allowedSchemes: ["hub"]
    )
    .font(Font.custom("Geist", size: 14).variation(.weight, 450))
    .id("paragraph")
    .textSelection(.enabled)
    .opacity(0.7)
  }

  @AppActor
  private func point(
    _ text: String, in host: SerenaAppHost<some View>
  ) throws -> SIMD2<Float> {
    let id = try #require(host.nodeID(forKey: "paragraph"))
    let origin = try #require(host.session.textContentOrigin(for: id))
    let content = try #require(host.session.committedText(for: id))
    let range = try #require(content.firstRange(of: text))
    let lower = content.utf8.distance(from: content.startIndex, to: range.lowerBound)
    let upper = lower + text.utf8.count
    let rect = try #require(host.session.textSelectionRects(nodeID: id, range: lower..<upper).first)
    return SIMD2(origin.x + rect.x + rect.width * 0.5, origin.y + rect.y + rect.height * 0.5)
  }

  @Test("Variable text, inline code, icon, truncated chips, hover and selection")
  @AppActor
  func renderParagraph() async throws {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<3 { root.deleteLastPathComponent() }
    let hover = Hover()
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let host = await SerenaAppHost.start(root: paragraph(hover), width: 700, height: 76)
    // Process-wide registration invalidates other tests' hosts mid-frame.
    for family in ["Geist", "GeistMono"] {
      let url = root.appendingPathComponent("Examples/SerenaHubReference/Geist/\(family)[wght].ttf")
      host.session.registerFont(try FontDiscovery.loadFace(atPath: url.path(percentEncoded: false)))
    }
    let session = HeadlessSession(host: host)
    try await host.commitAndRender(at: 0)
    let start = try point("Review", in: host)
    let middle = try point("Doc", in: host)
    let end = try point("with", in: host)
    let resting = try await session.framebuffer()
    try await replay(host.pipeline)
    let stats = host.session.textEmitter.textSystem.stats
    let commit = await host.pipeline.lastCommitID
    try await host.dispatch(.pointer(.init(position: middle, phase: .moved)))
    try await session.advance(by: .milliseconds(60))
    let fading = try await session.framebuffer()
    #expect(hover.truncated == true)
    let bounds = try #require(hover.bounds)
    #expect(bounds.width <= 260.01)
    #expect(bounds.width > 200)
    #expect(PixelDiff.compare(resting, fading).mismatchedPixels > 50)
    try await replay(host.pipeline)
    try await session.advance(by: .milliseconds(100))
    let hovered = try await session.framebuffer()
    #expect(PixelDiff.compare(fading, hovered).mismatchedPixels > 50)
    #expect(host.session.textEmitter.textSystem.stats.shapeMisses == stats.shapeMisses)
    #expect(host.session.textEmitter.textSystem.stats.layoutMisses == stats.layoutMisses)
    #expect(await host.pipeline.lastCommitID == commit)
    for (phase, point) in [(PointerPhase.down, start), (.moved, end), (.up, end)] {
      try await host.dispatch(.pointer(.init(position: point, button: .primary, phase: phase)))
    }
    try await session.advance(by: .milliseconds(160))
    let selected = try await session.framebuffer()
    #expect(host.selectedReadOnlyText?.contains("hub://org/123") == true)
    #expect(PixelDiff.compare(selected, resting).mismatchedPixels > 50)
    try await replay(host.pipeline)
  }

  /// Replay identical instances, outlines and atlas contents to isolate backend differences.
  @RenderActor
  private func replay(_ pipeline: RenderPipeline) throws {
    let source = try #require(pipeline.backend as? SerenaGPUBackend)
    #expect(source.executionMode == .referenceOnly)
    let reference = source.framebuffer
    var preferences = [GPUBackendPreference.wgpu]
    #if SerenaMetal && os(macOS)
      preferences.append(.metal)
    #endif
    for preference in preferences {
      let device: SerenaGPUBackend
      do {
        device = try SerenaGPUBackend(
          width: reference.width, height: reference.height, clearColor: source.clearColor,
          executionMode: .hardwareOnly, backendPreference: preference)
      } catch {
        if GPUTestEnvironment.requiresGPU { throw error }
        continue
      }
      let expected: WebGPUBackendKind = preference == .metal ? .metalNative : .wgpuNative
      #expect(device.adapterInfo.backendKind == expected)
      device.outlineStore = source.outlineStore
      for page in source.referenceBackend.glyphPages { _ = device.registerGlyphPage(page) }
      for image in source.referenceBackend.atlasImages { _ = device.registerImage(image) }
      try submit(pipeline.encoder.instanceBuffer, to: device, viewport: pipeline.viewport)
      let diff = PixelDiff.compare(reference, device.framebuffer, channelTolerance: 3)
      #expect(diff.meanAbsError < 0.2)
      #expect(diff.mismatchedPixels < diff.totalPixels / 200)
    }
  }

  private func submit(
    _ instances: borrowing UniqueArray<GPUInstance>, to device: SerenaGPUBackend,
    viewport: SIMD2<Float>
  ) throws {
    try device.submit(globals: GlobalsUniform(viewport: viewport), instances: instances.span)
  }
}
