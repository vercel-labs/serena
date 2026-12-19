# ``Serena``

Build GPU-rendered desktop apps for macOS, Linux, and Windows with Swift 6.4.4 or later.

## Overview

Serena is pre-1.0. APIs and tooling can change between commits. Check the desktop requirements
in <doc:GettingStarted>, then use the CLI from your checkout to create and test a counter app
and capture a screenshot. See <doc:TypographyAndSymbols> for limitations on bidirectional text
and complex scripts.

If you know SwiftUI, see <doc:ComingFromSwiftUI> for differences in actor isolation,
modifier ordering, and state lifetime.

## Choose your dependencies

`import Serena` re-exports only `SerenaCore`, `SerenaUI`, and `SerenaDesktop`.
Add the `Serena` product to your executable for a desktop app. These three modules also have
individual library products for targets that need just one layer.

| Module | Role |
| --- | --- |
| `SerenaCore` | Shared values such as ``Color``, ``Live``, and ``LiveBars``, plus ``StateMachine`` and ``VirtualClock`` |
| `SerenaUI` | Declare views, scenes, controls, layout, gestures, and state with ``App``, ``View``, ``Window``, and ``State`` |
| `SerenaDesktop` | Run an app on the desktop, integrate with the OS shell, and manage native windows |

For APIs outside the umbrella, add the corresponding SwiftPM product to the target that uses it
and import the module there. A dependency used internally by Serena isn't automatically part of
`import Serena`.

### Specialized libraries

| Product | Use it for |
| --- | --- |
| `SerenaLayout` | Geometry types, grid tracks, and `LayoutExplanation` |
| `SerenaMotion` | Springs, animation curves, and keyframes |
| `SerenaRender` | Render data, `PNGCodec`, and `PixelDiff` |
| `SerenaImage` | Oriented thumbnails, bounded decoding and JPEG encoding |
| `SerenaKit` | Shared control styles and settings rows. See <doc:ControlStyles>. |
| `SerenaCharts` | Charts with accessible marks, plot overlays and shared selection |
| `SerenaMetalInterop` | Zero-copy external textures for Metal apps |
| `SerenaCode` | Syntax highlighting, `CodeView`, and `SplitDiffView` |
| `SerenaMarkdown` | Streaming Markdown and `MarkdownView` with configurable code block rendering |
| `SerenaMermaid` | Parsing and displaying diagrams with `MermaidDiagramView` |
| `SerenaI18n` | Message catalogs, plural rules, and number, list, and relative-time formatting |
| `SerenaWebView` | Native web content using WebKit on macOS, WebKitGTK on Linux, or WebView2 on Windows |

The `SerenaMacros` product belongs to the separate `Macros/` package. Use its `@Entry` macro
to define custom environment and focus values. The main package doesn't require SwiftSyntax.

### Testing and development

| Product | Use it for |
| --- | --- |
| `SerenaTesting` | In-process ``/SerenaTesting/HeadlessSession`` tests, screenshots, animation contact sheets, and ``/SerenaTesting/ScriptReplay`` without an inspector server |
| `SerenaAppTooling` | Opt-in ``/SerenaAppTooling/ToolingApp`` entry point, CLI capture flags, named scene selection, and live development |
| `SerenaInspector` | Direct access to the JSON-RPC inspector over a Unix domain socket or loopback TCP |
| `SerenaPerf` | Benchmark measurements and allocation checks |

Use `serena-cli` or the `SerenaPlugin` SwiftPM command plugin to scaffold projects, run the
development loop, connect a Model Context Protocol (MCP) client, or package an app.
See <doc:AgentInspectionAndMCP> and <doc:PackagingAndDistribution>.

## Run the examples

From the repository root, use the `Examples/` package to open the trail map (`serena-trail`),
poster studio (`serena-press`), or visual drum sequencer (`serena-beat`). The package also
includes `serena-showcase`, `serena-agent-workspace`, `serena-studio`, `serena-mail`,
`serena-settings`, `serena-launcher`, and `serena-voice-hud`. Run the benchmark from the root
package.

```bash
swift run --package-path Examples serena-trail --window
swift run --package-path Examples serena-studio --scene diff-review --snap /tmp/studio.png --settle
swift run -c release serena-bench --samples 7 --check-alloc
```

For offline Metal shader compilation on macOS, see <doc:MetalAndGPUBackends>.

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:ComingFromSwiftUI>
- <doc:Architecture>

### UI, layout, and state

- <doc:PrimitivesAndLists>
- <doc:LayoutAndStyling>
- <doc:ControlStyles>
- <doc:StateAndConcurrency>
- <doc:DesktopWorkspaces>

### Motion, graphics, and assets

- <doc:AnimationsAndGestures>
- <doc:GraphicsMaterialsAndEffects>
- <doc:TypographyAndSymbols>
- <doc:AssetsFontsAndSymbols>

### Rendering and backends

- <doc:MetalAndGPUBackends>

### Testing, agent workflows, and profiling

- <doc:TestingAndVerification>
- <doc:AgentInspectionAndMCP>
- <doc:TroubleshootingAndPerformance>

### Distribution

- <doc:PackagingAndDistribution>
