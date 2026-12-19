# Serena architecture

The [DocC catalog](Sources/Serena/Serena.docc/Serena.md) is the authoritative guide to the
public products. Its [architecture article](Sources/Serena/Serena.docc/Architecture.md) explains
scene commits, the GPU instance layout, and text rendering. Use this map to locate the code behind
those APIs. Check [Package.swift](Package.swift) for direct dependencies and platform conditions.

## Trace a frame

1. `SerenaDesktop` runs `DesktopWindowLoop` on the OS main thread. Each slot owns its window,
   accessibility provider, and worker channels. `SerenaHost` handles SDL3 events and window
   operations. `SerenaUI` depends only on `SerenaHostSPI` for event values and service contracts.
   `SerenaDesktop` selects live drivers from `SerenaDesktopServices`. Headless sessions can
   supply deterministic drivers.
2. On `@AppActor`, `SerenaUI` lowers views and updates state. `SerenaLayout` solves geometry,
   `SerenaText` shapes glyphs, `SerenaImage` decodes assets, `SerenaEdit` handles editing, and
   `SerenaA11y` exposes semantics. `SerenaRuntime` carries the result in a noncopyable
   `SceneCommit`.
3. `@RenderActor` runs on a dedicated executor. `RenderPipeline` samples `SerenaMotion` and
   live values, encodes `SerenaRender` records, and submits work to a backend. Render-side motion
   can advance without scheduling a fresh view evaluation for each frame. When a scroll
   deadline is the only remaining work, the desktop worker suspends until the window's
   render channel signals work or the deadline arrives.
4. `SerenaGPU` selects a backend. `SerenaMetal` implements native Metal; the WebGPU path uses
   `wgpu-native`. `SerenaRef` provides CPU rendering for comparison and fallback.
   See [backend selection](Sources/Serena/Serena.docc/MetalAndGPUBackends.md).

The [rendering audit](research/rendering.md) covers live subscription ownership, render
scheduling, damage tracking, draw ordering and how to measure each path. The research
plans cover a [Swift AppKit host](research/appkit-window-host.md), [native Wayland and
Linux services](research/linux-desktop.md), and [direct Vulkan and D3D12
rendering](research/native-gpu-backends.md).

The [control style research](research/serena-kit.md) compares native control behavior, shared
themes and app-specific styling. See [the results](research/serena-kit-verification.md) for
interaction tests and [the guide](Sources/Serena/Serena.docc/ControlStyles.md) for API examples.

## Keep dependencies local

- [Serena.swift](Sources/Serena/Serena.swift) re-exports only `SerenaCore`, `SerenaUI`, and
  `SerenaDesktop`. Keep optional domains out of this entry point. The `Macros/` package owns
  the SwiftSyntax dependency.
- [SerenaKit](Sources/SerenaKit) depends on `SerenaCore` and `SerenaUI`. Its styles consume
  public theme values. The built-in controls own focus, activation, editing and accessibility.
  [External consumer tests](Examples/Tests/KitTests) exercise the optional product.
- Keep platform-specific Swift imports in `SerenaMetal` (Metal, QuartzCore, CoreGraphics, IOSurface),
  `SerenaMetalInterop` (Metal, IOSurface),
  `SerenaMacWindow` (AppKit, QuartzCore), `SerenaMacShell` (desktop services), and
  `SerenaMacWebView` (AppKit, WebKit, Network, opt-in). Keep platform types out of shared signatures.
- `SerenaA11y` projects the reachable semantic tree and computes changes. `SerenaAccessKit`
  owns native text run IDs, callbacks and adapter lifetimes. Only the desktop composition
  layer connects those adapters to a live window.
- `SerenaDesktopServices` selects shell drivers and owns platform integration for credentials,
  badges and displays. `CSerenaDesktopServices` handles Linux and Windows badges and display
  events plus Windows credentials. Windows dialogs and launching call WinSDK directly.
  Linux helper processes use `Subprocess`. `SerenaHost` owns SDL windowing independently. Run
  `bash scripts/check-native-manifest.sh` to check the dependency boundaries.
- The optional `SerenaWebView` product loads WebKitGTK and WebView2 through `CSerenaWebView`.
  The desktop loop supplies a typed parent descriptor even on the software renderer. Linux
  registers a bounded GTK pump and an optional shared Wayland display through `SerenaHostSPI`.
  SDL owns the event loop. The host has no dependency on a browser library.
  Isolate C interop behind narrow Swift wrappers and guard portable `FoundationEssentials` imports.
- Use structured tasks for background work. `SerenaCore` runs local `AsyncImage` reads and
  background font discovery on bounded Dispatch workers. Render submission requires a stable
  worker, so `DedicatedThreadExecutor` uses a joinable `NativeWorker` and `OSConditionLock`.
- `SerenaTesting` provides the headless harness. `SerenaAppTooling` handles capture and
  inspection and streams frames to FFmpeg through `Subprocess`. `SerenaInspector` owns the
  SwiftNIO transport. The internal `SerenaCLIKit` target implements scaffolding, the
  development runner, MCP, and packaging for `serena-cli`.
  The runner and the app’s hot-token service share native event handling and debounce logic in
  `SerenaFileWatching`.
- Run sample apps from [Examples](Examples/Package.swift). The root package owns `serena-bench`
  and the macOS `serena-metallib` tool. See [PLAN.md](PLAN.md) for integration checks.
