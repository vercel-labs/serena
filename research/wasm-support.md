# WebAssembly Support on Swift 6.4.4

Serena targets `wasm32-unknown-wasip1` using the official Swift 6.4.4 WebAssembly SDK bundle from
swift.org. This document records the Swift 6.4.4 Wasm platform model, measured baseline behavior
across Serena's target graph, 32-bit and stack invariants, release binary size measurements, and
the phased implementation plan through browser WebGPU deployment.

## Swift 6.4.4 WebAssembly Platform Model

### Toolchain and SDK

Cross-compilation requires an open-source Swift 6.4.4 toolchain from swift.org (via `swiftly`) and
the matching WebAssembly Swift SDK artifact bundle:

```sh
swift sdk install \
  https://download.swift.org/swift-6.4.4-release/wasm-sdk/swift-6.4.4-RELEASE/swift-6.4.4-RELEASE_wasm.artifactbundle.tar.gz \
  --checksum 01e9c7af493f398d545050d5279901fff0fd9f3d0bd2fb345fd5ea862063a734
```

The bundle installs two SDK IDs:

| Swift SDK ID | Mode | Included Core Modules |
| --- | --- | --- |
| `swift-6.4.4-RELEASE_wasm` | Full Swift (`-static-stdlib`) | `Swift`, `_Concurrency`, `Observation`, `Synchronization`, `FoundationEssentials`, `FoundationInternationalization`, `Foundation`, `Testing`, `WASILibc` |
| `swift-6.4.4-RELEASE_wasm-embedded` | Embedded Swift (`-wmo`) | Minimal embedded runtime without reflection, existentials, `FoundationEssentials`, or Swift Testing |

Serena targets the **Full Swift Wasm SDK** (`swift-6.4.4-RELEASE_wasm`). Serena relies on
`Observation`, `FoundationEssentials`, existential protocols (`any View`, `any RenderBackend`,
`any PlatformHost`, `any Error`), `swift-log`, `swift-configuration`, and Swift Testing.

The Swift 6.4.4 toolchain bundles `wasmkit` for executing WASI command modules and Swift Testing
runners (`wasmkit run <runner>.wasm -- --testing-library swift-testing`).

### Architecture and Platform Constraints

- **32-bit address space (`wasm32`)**: `Int`, `UInt`, and pointers are 32 bits
  (`Int.max == 2_147_483_647`). Any unchecked `Int(u32)` conversion or signed `Int(byte) << 24`
  shift on untrusted 32-bit header lengths can trap or go negative.
- **C library**: `WASILibc` (`#if canImport(WASILibc)`), target check `#if os(WASI)`, SwiftPM
  condition `.when(platforms: [.wasi])`.
- **Unavailable APIs on WASI**: `Dispatch`, `FoundationNetworking`, `RunLoop`, `Timer`, `Process`,
  `Data.WritingOptions.atomic`, `<grp.h>`, `dlopen`, POSIX sockets (`NIOPosix` bootstraps), and
  subprocess spawning (`swift-subprocess`).
- **Single-threaded concurrency by default**: `wasm32-unknown-wasip1` runs Swift Concurrency on
  the single-threaded `CooperativeExecutor` (standalone WASI) or `JavaScriptEventLoop`
  (`JavaScriptKit` `ExecutorFactory` in browsers). Multi-threaded `wasm32-unknown-wasip1-threads`
  remains experimental in snapshots, requires `SharedArrayBuffer` + `COOP`/`COEP` headers in
  browsers, and still forbids blocking (`Atomics.wait`) on the browser main thread. Under
  Swift 6.4.4's standalone WASI `CooperativeExecutor`, any pending `Task.sleep` timer (including
  Swift Testing `.timeLimit(...)` traits) can stall runnable jobs until the timer expires
  (`swiftlang/swift#92461`), so WASI tests guard competing long timers and `.timeLimit` traits.
- **Wasm stack budgets**:
  - **Linear-memory shadow stack**: Default 64 KiB overflows during synchronous `SerenaUI` view
    lowering (see [app-actor-stack.md](app-actor-stack.md)), corrupting globals/heap unless linked
    with `--stack-first --global-base=<size> -z stack-size=<size>` (2–4 MiB).
  - **Wasm call stack**: Without default Wasm tail calls (`swift#93062`), synchronous
    `swift_task_switch` chains accumulate call frames until a task suspends to the host event
    loop. Standalone `wasmkit` runs of deep `SerenaUI` test loops require `--stack-size 8388608`;
    browser frames naturally unwind on each `requestAnimationFrame` turn.
- **Wasm ABI note (`swift-collections` 1.7.7)**: `DequeModule` declares `_swift_stdlib_immortalize`
  with signature `(i32) -> void`, mismatching Swift 6.4.4 Wasm `libswiftCore.a`'s
  `(i32, i32, i32) -> void` and trapping at runtime on `Deque` construction. `SerenaCore` uses an
  inline head-indexed FIFO array in `BlockingFileIO` instead of `DequeModule` (while transitive
  upstream dependencies still link `_dequebuffer.o` without constructing `Deque` in Serena paths).
- **Browser JS interop**: `JavaScriptKit` (0.65+) with `BridgeJS` (`@_extern(wasm)`,
  `@_expose(wasm)`, `@c` SE-0495) provides type-safe bridging and bulk `TypedArray` transfers, and
  `swift package --swift-sdk ... js --wasi-runtime uwasi` emits compact browser bundles.

## Measured Baseline (Swift 6.4.4)

### Target Compatibility

All external SwiftPM dependencies resolve cleanly for `wasm32-unknown-wasip1`.

- **Portable core and UI targets**: `CSerenaAlloc`, `CSerenaFonts` (C23 `#embed` TTFs),
  `CSerenaSymbols` (C23 `#embed` symbols), `CWebGPU`, `CAccessKit`, `SerenaSymbols`, `SerenaCore`,
  `SerenaLayout`, `SerenaMotion`, `SerenaRender`, `SerenaRef`, `SerenaText`, `SerenaImage`,
  `SerenaRuntime`, `SerenaEdit`, `SerenaA11y`, `SerenaHostSPI`, `SerenaUI`, `SerenaI18n`,
  `SerenaCharts`, `SerenaMermaid`, `SerenaCode`, `SerenaMarkdown`, `SerenaMetal`,
  `SerenaMetalInterop`, `SerenaGPU`, `SerenaMainLoop`, `SerenaWebView`, `SerenaTesting`,
  `SerenaFileWatching`, `SerenaPerf`, and `Macros` (`SerenaMacros` + host `SerenaMacrosPlugin`).
- `SerenaAccessKit` supports headless encoding tests on WASI. `SerenaDesktopServices` builds
  with unsupported drivers for unavailable services. Its helper process dependency is Linux-only.
- **Desktop / POSIX-only boundaries**:
  - `CSDL3`: 64-bit `SerenaSDLDropEvent` layout assertions require pointer-width awareness.
  - `swift-subprocess`: unavailable on WASI; gated to `[.macOS, .linux, .windows]`.
  - `NIOPosix` provides inspector sockets on Apple platforms, Linux, Windows and Android.
    WASI builds reject live transport requests before touching socket paths.
  - `SERENA_HAS_BUNDLED_WGPU`: gated to `[.macOS, .linux, .windows]` in `Package.swift` so
    Linux-hosted Wasm cross-compiles do not define native `wgpu-native` symbols.

### Release Binary Size Baseline

Measured on a minimal standalone `SerenaUI` + `SerenaText` + `SerenaGPU` + `SerenaRef` Wasm
command module rendering a 320×160 view frame (`51` GPU instances, `204,800` RGBA bytes) inside
`WasmKit`:

| Build Configuration | Raw `.wasm` | `gzip -9` | `brotli -q 11` |
| --- | --- | --- | --- |
| `-c release -O --strip-all` | 26 MiB (`CODE` 21.2 MiB, `DATA` 4.5 MiB) | 8.2 MiB | 5.3 MiB |
| `-c release -Osize --strip-all` | 25 MiB | 7.7 MiB | 5.1 MiB |

`DATA` includes 1.35 MiB of embedded TTF fonts (`CSerenaFonts`: Inter Regular/Bold and
JetBrainsMono Regular/Bold) and 68 KiB of Lucide starter symbols (`CSerenaSymbols`), alongside
Swift Unicode tables and `FoundationEssentials`.

## Phased Support Plan

### Phase 0 — Portable Core, 32-Bit Hardening, and Headless WASI CI

- Write to an exclusive temporary file in the destination directory and rename it on WASI.
  This preserves other names for a linked file and keeps failed writes off the destination.
  Bounded reads check the file type before opening and validate the descriptor with `fstat`.
  WasmKit can block opening a FIFO even with `O_NONBLOCK`. Use a trusted preopened directory
  where another process cannot swap a file for a FIFO between the check and the open.
- Run `BlockingFileIO` cooperatively without `Dispatch` and report Wasm linear memory size
  (`__builtin_wasm_memory_size`) in `CSerenaAlloc`.
- Keep `OSConditionLock` and `MainThreadAwaiter` fail-fast on single-threaded WASI instead of
  spinning indefinitely.
- Use Swift's cooperative serial actor executors for `@AppActor` and `@RenderActor` on
  single-threaded WASI (`SerenaRuntime/Execution/Actors.swift`) without spawning `NativeWorker`.
- Eliminate 32-bit `Int` traps across `SerenaAccessKit` (`AccessKitEncodedUpdate.swift`),
  `SerenaImage` (`WebPDecoder.swift`, `ColorGamut+ICC.swift`, `EXIFOrientation.swift`,
  `ImageSizing.swift`), and `SerenaText` SFNT/CFF/OpenType/color-glyph table parsers.
- Exclude `Subprocess`, `NIOPosix`, and `SERENA_HAS_BUNDLED_WGPU` on WASI in `Package.swift`.
  Use pointer-width-aware `CSDL3` layouts and reject unsupported CLI operations before
  writing development state or shader files.
- Run portable Swift Testing suites under `wasmkit` in `scripts/check-wasm.sh` and CI
  (`.github/workflows/ci.yml`).

### Phase 1 — Browser Host and Software Canvas Presentation (`SerenaWebHost` + `SerenaWeb`)

- Introduce isolated `.wasi` leaf targets (`SerenaWebHost`, `SerenaWeb`) with `private`/`internal`
  `JavaScriptKit` / `JavaScriptEventLoop` imports allowlisted in `ImportPolicyAuditTests`.
- Implement a non-blocking, event- and `requestAnimationFrame`-driven `WebWindowHost` conforming
  to `SerenaHostSPI` (`ResizeObserver`, DPR, `PointerEvent`, `WheelEvent`, `KeyboardEvent`,
  hidden `<textarea>`/`EditContext` IME bridge, CSS cursors, `prefers-color-scheme`,
  `prefers-reduced-motion`).
- Provide `App.main()` on WASI installing `JavaScriptEventLoop` and presenting `SerenaRef`
  `RGBA8Framebuffer` frames directly to `Canvas2D` (`ImageData`) as both the initial browser
  renderer and permanent non-WebGPU software fallback.

### Phase 2 — Browser WebGPU Hardware Renderer (`SerenaWebGPU`)

- Add `.webCanvas(id: UInt64)` to `NativeSurfaceDescriptor` and an async startup bootstrap path
  that awaits `navigator.gpu.requestAdapter()` and `adapter.requestDevice()` before constructing
  `SerenaGPUBackend`.
- Implement `WebBrowserGPURenderer: GPUHardwareRenderer` reusing Serena's existing `ShadersWGSL`
  WGSL suite (`rgba16float` linear targets, standard WebGPU 1.0 core features, optional
  `dual-source-blending`), backed by a zero-copy linear-memory typed-array upload path and
  batched binary command stream across a thin `@_extern(wasm)` / BridgeJS handle table.
- Wire `device.lost` recovery into `SurfaceLifecycleMachine` and async `mapAsync` readback for
  automated visual verification.

### Phase 3 — Web Platform Services, Accessibility, and Media

- Add `SerenaWebA11y` mirroring `SemanticTree` / `SemanticTreeDiff` into a visually-hidden
  positioned ARIA DOM tree synced with focus and `SemanticAction` dispatch.
- Implement `SerenaHostSPI` web drivers (`navigator.clipboard`, File System Access / `<input>`,
  `window.open`, Web Notifications, HTML5 Drag & Drop), `LocalStorageAppStorageProvider`, default
  `fetch()` `AsyncImageLoader`, HTTP `WebFontLoader` registration into `FontRegistry`, and
  positioned `<iframe>` backing for `SerenaWebView`.

### Phase 4 — Packaging, Binary Size Optimization, and Browser CI

- Add `serena dev --web` and `serena package --format web` in `serena-cli` using `PackageToJS`
  (`--wasi-runtime uwasi`) and `wasm-opt -Os --strip-debug`.
- Reduce production wire size below 3 MiB brotli via an optional `BundledFonts` trait (serving
  fonts as cacheable HTTP assets alongside streaming Wasm compilation), `wasm-opt -Os`, LTO, and
  optional software-renderer omission for WebGPU-only bundles.
- Add headless Chromium Playwright E2E checks verifying live WebGPU rendering, input dispatch,
  and ARIA semantic tree parity.

## Executable Verification

Run the Phase 0 Wasm verification suite with Swift 6.4.4 and `swift-6.4.4-RELEASE_wasm`.
The script creates host FIFO and hard-link fixtures and runs the deep view lowering test.

```sh
bash scripts/check-wasm.sh
```

Apply the following linker flags to the **final executable** when building a headless app
that uses SerenaUI. The 4 MiB linear-memory stack and WasmKit's 8 MiB call stack are separate.
The default linear-memory stack can overflow during view lowering and corrupt heap data.

```sh
SERENA_DISABLE_BUNDLED_DEPS=1 swift build --disable-default-traits \
  --swift-sdk swift-6.4.4-RELEASE_wasm \
  -Xlinker --stack-first -Xlinker --global-base=4194304 \
  -Xlinker -z -Xlinker stack-size=4194304
wasmkit run --stack-size 8388608 path/to/app.wasm
```
