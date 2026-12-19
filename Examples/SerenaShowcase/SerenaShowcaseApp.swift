import Serena
import SerenaAppTooling
import SerenaInspector

@main
struct SerenaShowcaseApp: ToolingApp {
  static let executableName = "serena-showcase"
  let knobs = ShowcaseKnobs.makeStore()

  var body: some Scene {
    let knobs = self.knobs
    Window("Serena Showcase", width: 1280, height: 800) {
      ShowcaseView(model: ShowcaseModel.preset(for: "default", knobStore: knobs))
    }
    NamedScene(
      "lights-on",
      description:
        "Studio lights enabled with spring-animated switch, active hero banner, and live meter"
    ) {
      ShowcaseView(model: ShowcaseModel.preset(for: "lights-on", knobStore: knobs))
    }
    NamedScene(
      "dark-mode",
      description:
        "Dark semantic theme highlighting frosted backdropBlur glass and OKLab contrast"
    ) {
      ShowcaseView(model: ShowcaseModel.preset(for: "dark-mode", knobStore: knobs))
    }
    NamedScene(
      "virtual-scrolled",
      description:
        "100,000-row List scrolled to row 42,000 with O(1) visible row materialization"
    ) {
      ShowcaseView(model: ShowcaseModel.preset(for: "virtual-scrolled", knobStore: knobs))
    }
    NamedScene(
      "primitives",
      description:
        "SwiftUI primitives: controls, TextEditor, SecureField, shapes, Canvas, and 1M List"
    ) {
      PrimitivesShowcaseView(model: PrimitivesSceneModel())
    }
    NamedScene(
      "kit",
      description: "Compare native controls and SerenaKit in a panel, form or sheet"
    ) {
      KitScene(model: KitSceneModel())
    }
    .defaultSize(width: 880, height: 760)
    NamedScene(
      "liquid-glass",
      description: "Interactive regular, clear and tinted glass with unions and animated tools"
    ) {
      LiquidGlassScene()
    }
    .defaultSize(width: 1000, height: 700)
    NamedScene(
      "typography-symbols",
      description:
        "System fonts, variable weights, color emoji, and curated Lucide vector symbols"
    ) {
      TypographySymbolsScene()
    }
    .defaultSize(width: 1280, height: 800)
    .environment(\.fontResolutionPolicy, .synchronous)
  }

  func formatSummary(for result: AppRunResult) -> String? {
    let sceneLabel = result.sceneName ?? "default"
    let knobIDs = knobs.list().map(\.id).joined(separator: ", ")
    var lines = ["serena-showcase completed (scene: \(sceneLabel), knobs: [\(knobIDs)])"]
    if !result.writtenFiles.isEmpty {
      lines.append("artifacts: \(result.writtenFiles.joined(separator: ", "))")
    }
    if result.traceFrameCount > 0 {
      let hitchStatus = result.traceHasHitch == true ? "hitch" : "clean"
      lines.append("trace: \(result.traceFrameCount) frames (\(hitchStatus))")
    }
    if result.appliedHotTokens {
      lines.append("hot-tokens: applied")
    }
    return lines.joined(separator: "\n")
  }
}
