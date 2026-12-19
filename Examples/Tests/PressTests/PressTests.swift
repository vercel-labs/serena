import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaPress

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite struct PressTests {
  @Test(arguments: Motif.allCases)
  func oneRevolutionRestoresEachInkPlate(_ motif: Motif) {
    func impression(at phase: Double) -> GraphicsContext {
      let design = PrintDesign(motif: motif, phase: phase)
      var context = GraphicsContext()
      design.draw(in: &context, origin: .zero, size: SIMD2(540, 382))
      return context
    }
    let initial = impression(at: 0)
    #expect(initial != impression(at: 90))
    #expect(initial == impression(at: 360))
  }

  @Test @AppActor func editAndResetProof() async throws {
    let session = try await HeadlessSession(width: 1280, height: 800, theme: .light) {
      PressStudio()
    }
    try await session.settle()
    let png = try await session.snapPNG()
    #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let before = try await session.framebuffer()
    let initial = try await session.treeJSON()
    #expect(initial.contains("press-studio"))
    #expect(initial.contains("Poster workshop"))
    #expect(initial.contains("Welle • Vermilion and Ultramarine"))

    let changedInk = try await session.press(id: "inks-citrus")
    #expect(changedInk)
    let colorProof = try await session.framebuffer()
    #expect(PixelDiff.compare(before, colorProof).mismatchedPixels > 20_000)
    let changedShape = try await session.press(id: "preset-fold")
    #expect(changedShape)
    let after = try await session.framebuffer()
    #expect(PixelDiff.compare(colorProof, after).mismatchedPixels > 20_000)
    let edited = try await session.treeJSON()
    #expect(edited.contains("Falte • Marigold and Pine"))

    let reset = try await session.press(id: "reset-design")
    #expect(reset)
    try await session.settle()
    let restored = try await session.framebuffer()
    #expect(PixelDiff.compare(before, restored).mismatchedPixels == 0)
  }

  @Test @AppActor func minimumWindowSupportsEditing() async throws {
    let session = try await HeadlessSession(width: 880, height: 660, theme: .light) {
      PressStudio()
    }
    try await session.settle()
    let keys = [
      "preset-wave", "preset-pulse", "preset-fold", "adjust-lines", "adjust-amplitude",
      "adjust-phase", "inks-zurich", "inks-citrus", "inks-flora", "inks-dusk", "inks-carbon",
      "print-marks", "layout-grid", "reset-design", "new-variation",
    ]
    let json = try await session.treeJSON()
    let root = try JSONDecoder().decode(StudioTree.self, from: Data(json.utf8)).tree
    let controls = root.controls
    for key in keys {
      let matches = controls.filter { $0.key == key }
      #expect(matches.count == 1, "Missing or duplicate \(key)")
      let control = try #require(matches.first)
      #expect(control.label?.isEmpty == false, "Missing \(key) label")
      let rect = control.bounds
      #expect(rect.width >= 24 && rect.height >= 24, "Undersized \(key)")
      #expect(rect.x >= 0 && rect.x + rect.width <= 880, "Offscreen \(key)")
      #expect(rect.y >= 0 && rect.y + rect.height <= 660, "Offscreen \(key)")
    }
    let slider = try #require(controls.first { $0.key == "adjust-lines" }?.bounds)
    // The 20 pt thumb travels between centers inset 10 pt from either edge.
    let quarter = slider.x + 10 + (slider.width - 20) * 0.25
    try await session.click(at: SIMD2(quarter, slider.y + slider.height * 0.5))
    let tree = try await session.treeJSON()
    #expect(tree.contains("15 lines per plate"))
    let before = try await session.framebuffer()
    let turnedOn = try await session.press(id: "layout-grid")
    #expect(turnedOn)
    let after = try await session.framebuffer()
    #expect(PixelDiff.compare(before, after).mismatchedPixels > 3_000)
  }
}

/// The semantic tree reports bounds in the same window coordinates as pointer events.
private struct StudioTree: Decodable {
  let tree: Node

  struct Node: Decodable {
    let key: String?
    let label: String?
    let bounds: Bounds
    let children: [Node]?
    let actions: [String]?

    var controls: [Node] {
      let focusable = actions?.contains("focus") == true
      return (focusable ? [self] : []) + (children ?? []).flatMap(\.controls)
    }
  }

  struct Bounds: Decodable {
    let x, y, width, height: Float
  }
}
