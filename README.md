# Serena

Serena is a pre-1.0 UI framework for building macOS, Linux, and Windows desktop apps in Swift.
Describe windows and controls with Swift views, update state on `@AppActor`, and run motion
and GPU submission on a dedicated render thread. APIs and tooling can change between commits.

[Create a counter app from this checkout](#quickstart) or explore the
[DocC guides](Sources/Serena/Serena.docc/Serena.md) for products, APIs, and workflows.

![Press poster studio with a two-ink wave print and live composition controls](docs/assets/press-overprint.png)

## Requirements and platform support

Use Swift 6.4.4 or later with Swift Package Manager. The checkout pins Swift 6.4.4.
With Swiftly, run `swiftly install 6.4.4`, then check `swift --version` from the repository
root. Xcode 27.3 includes Swift 6.4.4.

Make sure SwiftPM can fetch package dependencies and the [prebuilt native libraries](https://github.com/vercel-labs/serena/releases/tag/deps-2026.12.3)
on the first build. The default build fetches SDL3 and AccessKit on macOS and adds
`wgpu-native` on Linux and Windows. See the [packaging guide](Sources/Serena/Serena.docc/PackagingAndDistribution.md)
for macOS WebGPU tests, cross-compilation and headless builds without native downloads.

For experimental headless WebAssembly builds, see the
[WASI SDK and stack settings](research/wasm-support.md#executable-verification).
Swift's default Wasm stack is too small for deep view trees.

| Desktop target | Default renderer and window requirements | CI coverage and limits |
| --- | --- | --- |
| macOS 27.0+ | Metal, macOS 27 SDK | Automatic builds and tests with Swift 6.4.4 on Xcode 27, including Metal and WebGPU tests |
| Linux x86_64 (glibc) | WebGPU via Vulkan, X11 or XWayland with bundled SDL3 | Automatic builds and tests using Mesa Lavapipe for Vulkan |
| Linux arm64 (`aarch64`) | WebGPU and SDL3 binaries available | No bundled AccessKit for Linux arm64, so the default desktop dependency set is incomplete |
| Windows x86_64 | Swift 6.4.4 x64 runtime, WebGPU via D3D12 or Vulkan, Visual Studio C++ tools, and Windows SDK | Manual CI covers smoke checks, named-pipe handoff tests, and compilation of selected test targets |
| Windows arm64 | No bundled SDL3 or WebGPU for this target | Packaging recognizes arm64, but CI doesn't build or run desktop apps for it |

[Windows CI](.github/workflows/windows.yml) runs the CLI, captures a headless Studio scene,
checks the `portable-win` bundle, and runs benchmarks. It runs the Windows handoff tests,
not the full Swift test suite.
See [automatic CI](.github/workflows/ci.yml) for the macOS and Linux checks. For native
Wayland, point `SERENA_SDL3_LIB` at a Wayland-enabled SDL3. See [Linux runtime dependencies][linux]
for display drivers, accessibility, and optional desktop services.

[linux]: Sources/Serena/Serena.docc/TroubleshootingAndPerformance.md#linux-runtime-dependencies

Serena uses Unicode 17.0 bidirectional text rules to resolve paragraphs and reorder each
wrapped line. Swift shapes text by default. Test complex scripts with your target fonts
and input methods. See [Typography and symbols](Sources/Serena/Serena.docc/TypographyAndSymbols.md)
for optional HarfBuzz shaping and the [local static build](research/22-harfbuzz.md) for
artifact requirements.

## Quickstart

Clone the repository with `gh repo clone vercel-labs/serena` or use an existing checkout.
Start at the repository root in a POSIX shell or PowerShell. Choose a location where
`../HelloSerena` doesn't exist. `--serena-path "$PWD"` writes the checkout's absolute path
into the app's `Package.swift`. You don't need a separate CLI installation or a Serena tag.

```sh
swift run serena-cli init HelloSerena --template counter --serena-path "$PWD" --output ../HelloSerena
cd ../HelloSerena
swift test
swift run HelloSerena --headless --settle --snap counter.png --tree counter.json
```

The test presses **Increment** and checks for `Count: 1`. The last command starts a fresh
counter and writes a screenshot and semantic tree in the app directory without opening a
window. To try it interactively, run `swift run HelloSerena --window`. See
[Getting started](Sources/Serena/Serena.docc/GettingStarted.md) for templates and CLI options.

## Example apps

Design a poster in [Press](Examples/SerenaPress), select a waypoint on the map in
[Trail](Examples/SerenaTrail), or edit a 16-step rhythm in
[Beat](Examples/SerenaBeat), a visual sequencer without audio. See [how to run each example](#run-from-this-repository).

<p align="center">
  <img src="docs/assets/trail-ridge.png" alt="Trail with a contour map, route stops, and elevation profile" width="49%">
  <img src="docs/assets/beat-groove.png" alt="Beat with six rows of drum pads and a playhead" width="49%">
</p>

<p align="center">
  <img src="docs/assets/mail-mimestream.png" alt="Mail with an architecture studio inbox and attachment previews" width="47%">
  <img src="docs/assets/voice-hud-hex.png" alt="Hex Voice showing a sample transcript and waveform over an illustrated lake" width="51%">
</p>

<details>
<summary>Launcher, Settings, Studio, Showcase, and Agent Workspace</summary>

<p align="center">
  <img src="docs/assets/launcher-raycast.png" alt="Launcher command palette with a calculator result and actions menu" width="52%">
  <img src="docs/assets/settings-macos.png" alt="Settings window with an appearance selector and accent colors" width="46%">
</p>

<p align="center">
  <img src="docs/assets/studio-diff-review.png" alt="Studio with a file tree, tabs, and a split diff in dark mode" width="100%">
</p>

<p align="center">
  <img src="docs/assets/studio-light.png" alt="Studio in light mode" width="49%">
  <img src="docs/assets/showcase-primitives.png" alt="Showcase controls, vector shapes, and virtualized list" width="49%">
</p>

<p align="center">
  <img src="docs/assets/showcase-typography-symbols.png" alt="Typography and symbols with variable fonts, emoji, and Lucide icons" width="100%">
</p>

<p align="center">
  <img src="docs/assets/workspace-agent.png" alt="Agent Workspace with diff review and a streaming tool log" width="100%">
</p>

</details>

---

## Write a desktop app

For a smaller executable without the CLI capture and inspection tools, use `App` instead of
the generated `ToolingApp`. This standalone example uses the `Serena` product only.
Put the app code in `Sources/MyApp/MyApp.swift`:

```swift
import Serena

struct CounterView: View {
  @State private var count = 0

  var body: some View {
    VStack(spacing: 16) {
      Text("Count: \(count)")
        .fontWeight(.bold)
        .fontSize(28)
        .foregroundStyle(.primary)

      HStack(spacing: 12) {
        Button("Decrement") { count -= 1 }
          .buttonStyle(.bordered)
        Button("Increment") { count += 1 }
          .buttonStyle(.borderedProminent)
      }
    }
    .padding(24)
    .background(.regularMaterial)
    .cornerRadius(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

@main
struct MyApp: App {
  var body: some Scene {
    Window("Hello Serena", width: 640, height: 420) {
      CounterView()
    }
  }
}
```

---

### Configure SwiftPM

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "MyApp",
  platforms: [.macOS("27.0")],
  dependencies: [
    .package(url: "https://github.com/vercel-labs/serena.git", branch: "main"),
  ],
  targets: [
    .executableTarget(
      name: "MyApp",
      dependencies: [
        .product(name: "Serena", package: "serena"),
        // Optional: add SerenaAppTooling for CLI capture flags, NamedScene, and live inspection
        // .product(name: "SerenaAppTooling", package: "serena"),
      ]
    ),
  ]
)
```

`import Serena` re-exports only `SerenaCore`, `SerenaUI`, and `SerenaDesktop`.
Use `App` for a desktop window or add `SerenaAppTooling` and conform to `ToolingApp` for
capture flags, named scene selection, and live inspection. To test either kind of app,
add `SerenaTesting` to your test target for `HeadlessSession` and `SerenaRender` for `PixelDiff`.

## Explore the framework

| Task | DocC guide |
| --- | --- |
| Map SwiftUI concepts to Serena, including `@State`, `@Observable`, and `@Environment` | [Coming from SwiftUI](Sources/Serena/Serena.docc/ComingFromSwiftUI.md) |
| Build forms, navigation, and virtualized lists | [Primitives and lists](Sources/Serena/Serena.docc/PrimitivesAndLists.md) |
| Compose stacks, grids, and custom layouts | [Layout and styling](Sources/Serena/Serena.docc/LayoutAndStyling.md) |
| Draw paths, gradients, and effects | [Graphics and materials](Sources/Serena/Serena.docc/GraphicsMaterialsAndEffects.md) |
| Animate state and stream live values | [Animations and gestures](Sources/Serena/Serena.docc/AnimationsAndGestures.md) |
| Load fonts and icons | [Typography and symbols](Sources/Serena/Serena.docc/TypographyAndSymbols.md) |
| Capture screenshots and inspect accessibility trees | [Testing and verification](Sources/Serena/Serena.docc/TestingAndVerification.md) |
| Drive live apps from a coding agent | [Agent inspection and MCP](Sources/Serena/Serena.docc/AgentInspectionAndMCP.md) |
| Build platform artifacts and choose traits | [Packaging and distribution](Sources/Serena/Serena.docc/PackagingAndDistribution.md) |

## Run from this repository

Run these commands from the Serena repository root. The desktop apps are in the separate
[Examples package](Examples/Package.swift).

```sh
# Launch live desktop sample apps
swift run --package-path Examples serena-trail --window
swift run --package-path Examples serena-press --window
swift run --package-path Examples serena-beat --window
swift run --package-path Examples serena-launcher --window
swift run --package-path Examples serena-voice-hud --window
swift run --package-path Examples serena-mail --window
swift run --package-path Examples serena-settings --window
swift run --package-path Examples serena-studio --window --live-git
swift run --package-path Examples serena-agent-workspace --window
swift run --package-path Examples serena-hub-reference --window
swift run --package-path Examples serena-showcase --window --inspector-sock /tmp/serena.sock
swift run --package-path Examples serena-showcase --window --scene liquid-glass
swift run --package-path Examples serena-showcase --window --scene kit

# Capture settled screenshots without opening a window
swift run --package-path Examples serena-trail --scene ridge --size 1280x800 --snap /tmp/trail.png --settle
swift run --package-path Examples serena-press --scene overprint --size 1280x800 --snap /tmp/press.png --settle
swift run --package-path Examples serena-beat --scene groove --size 1280x800 --snap /tmp/beat.png --settle
swift run --package-path Examples serena-launcher --scene palette-dark --theme dark --size 1080x700 --snap /tmp/launcher.png --settle
swift run --package-path Examples serena-voice-hud --scene recording-dark --theme dark --size 960x540 --snap /tmp/voice-hud.png --settle
swift run --package-path Examples serena-mail --scene inbox-light --theme light --size 1280x800 --snap /tmp/mail.png --settle
swift run --package-path Examples serena-settings --scene appearance-light --theme light --size 980x720 --snap /tmp/settings.png --settle
swift run --package-path Examples serena-studio --scene diff-review --snap /tmp/studio.png --tree /tmp/studio.json --settle
swift run --package-path Examples serena-showcase --scene primitives --snap /tmp/showcase.png --settle
```

The [SerenaKit comparison](Sources/Serena/Serena.docc/ControlStyles.md) opens with standard
controls. Choose **Both** to compare the two finishes, then try **Form** or **Open sheet**.

The [reference workspace](Examples/SerenaHubReference) opens a simulated 20,000-message conversation.
Use **Replay answer** to stream a reply, switch threads to recover a draft, or select **Activity**
to explore the shared chart cursor.

The developer CLI, benchmark, and macOS shader compiler belong to the root package:

```sh
swift build
swift test
swift build --package-path Examples
swift test --package-path Examples
swift test --package-path Macros
swift run serena-cli version
swift run -c release serena-bench --samples 7 --check-alloc

# macOS with the Metal toolchain
swift run serena-metallib
```

The `serena-bench` executable measures Serena's own workloads and allocations. For a
comparison with SwiftUI on macOS, use the separate
[serena-bench repository](https://github.com/vercel-labs/serena-bench).

Set `SERENA_REQUIRE_GPU=1` to require an adapter in GPU tests. On macOS, set
`SERENA_BUNDLED_WGPU=1` and enable the `BundledWGPU` trait alongside Metal for the parity
suites. See the [backend selection guide](Sources/Serena/Serena.docc/MetalAndGPUBackends.md).

## Repository resources

- [Contributing](CONTRIBUTING.md) and [reporting security issues](SECURITY.md)
- [Architecture](ARCHITECTURE.md) and [development plan](PLAN.md)
- [Packaging recipes, CLI flags, and license notices](docs/building-and-packaging.md)
- [Agent index](llms.txt), [agent reference](llms-full.txt), and [Serena skill](.agents/skills/serena/SKILL.md)
- [Engineering guidelines](AGENTS.md) and [changelog](CHANGELOG.md)

## License

Serena is licensed under the **[Apache License, Version 2.0](LICENSE)**.
See [third-party notices](THIRD_PARTY_NOTICES.md) for dependencies and bundled assets.

Bundled fallback fonts in `Sources/CSerenaFonts/fonts/` (**Inter** and **JetBrains Mono**) are distributed under the SIL Open Font License 1.1 ([`Inter-LICENSE.txt`](Sources/CSerenaFonts/fonts/Inter-LICENSE.txt), [`JetBrainsMono-OFL.txt`](Sources/CSerenaFonts/fonts/JetBrainsMono-OFL.txt)).

Curated starter vector symbols in `SerenaStarterSymbolPack` are derived from **Lucide** (`1.89.0`) under the ISC License ([`docs/licenses/LUCIDE-LICENSE.txt`](docs/licenses/LUCIDE-LICENSE.txt)).
