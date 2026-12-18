# Architecture

Follow a frame from desktop input to the renderer, and see which parts of the runtime can
advance without evaluating views again.

## Two-actor concurrency model

```text
OS main thread (DesktopWindowLoop and SDL3WindowHost)
    │ input and window events
    ▼
@AppActor (view evaluation, layout, text, and accessibility)
    │ consuming SceneCommit
    ▼
@RenderActor (motion, scrolling, and frame encoding)
    │ render commands
    ▼
Metal, WebGPU, or the CPU reference renderer
```

- The OS main thread handles window, pointer, keyboard, input method and resize events.
  In a live desktop app, the event loop also services `@MainActor` work automatically. See
  <doc:StateAndConcurrency> for how to integrate a main-isolated SDK or store.
- `AppActor` (also called ``UIActor``) isolates view models, state changes, layout, and the
  semantic tree. ``ObservedSubtree`` scopes observation to a branch of the view hierarchy.
- `@RenderActor` runs on a dedicated OS thread. It samples spring tracks, scroll physics, and
  live values before encoding a frame. Animations can continue between app commits. A serial
  Dispatch queue orders work but can change threads between submissions, so the renderer owns
  its worker for the lifetime of the actor.

Work outside the frame loop includes background font discovery and image decoding. Optional
services have their own lifetimes: for example, `SerenaInspector` uses SwiftNIO and
`ServiceLifecycle` for its JSON-RPC server. In-process `SerenaTesting` sessions don't require it.

## Linear scene commits

After view evaluation and layout, the runtime builds a `SceneCommit` containing layout targets,
node payloads, glyph and image atlas data, outline tables, and hit-test entries. `SceneCommit` is
`~Copyable` and `Sendable`. Transferring it to the renderer with `consuming` means the app actor
can't reuse the same commit after handoff.

For values that don't affect layout, use ``Live`` to update a render binding without rebuilding
the view. For example, `.liveOffset(_:)`, `.liveColor(_:)`, and `.liveOpacity(_:)` read the
current atomic value. Use ``LiveBars`` with ``LiveWaveformView`` for 16-band levels.

## 128-byte GPUInstance SDF uber-shader

The renderer encodes draw data into flat 128-byte `@frozen BitwiseCopyable` `GPUInstance` records paired with a 32-byte `GlobalsUniform` block (`viewport`, `splitTime`, and `flags`). Each `GPUInstance` holds eight 16-byte SIMD vectors with zero padding bytes:

| Field | Type | Purpose |
| --- | --- | --- |
| `rect` | `SIMD4<Float>` | `[x, y, width, height]` in device pixels |
| `radii` | `SIMD4<Float>` | Corner radii `[tl, tr, br, bl]` (negative selects continuous squircle curvature) |
| `fill` | `SIMD4<Float>` | Premultiplied linear RGBA fill color |
| `border` | `SIMD4<Float>` | Premultiplied linear RGBA border color or primitive-specific metadata |
| `params` | `SIMD4<Float>` | `[borderWidth, kind, shadowSigma, opacityOrGamma]` |
| `uv` | `SIMD4<Float>` | Atlas UV bounds, gradient stops, or per-side border widths |
| `clip` | `SIMD4<Float>` | Scissor/SDF clip rectangle `[x0, y0, x1, y1]` in device pixels |
| `fade` | `SIMD4<UInt32>` | Packed `Float16` soft-edge `.clipFade` widths, offsets, and clip corner radii |

Use `MemoryLayout` checks to compare `GPUInstance` and `GlobalsUniform` size, stride, and alignment against both MSL and WGSL vertex attributes when changing the render ABI.

`GPUInstance.params.y` selects among 14 `PrimitiveKind` modes inside one instanced uber-quad pipeline: `rect`, `shadow` (analytic Gaussian rounded-box shadow), `glyph`, `insetShadow`, `verticalGradient`, `segment`, `triangle`, `image`, `layer`, `layerEnd`, `dashedBorder`, `radialGradient`, `effect` (``MeshGradient``, physical ``Glass`` smin refraction, glow, pulse, shimmer, grain, and custom shaders), and `backdropBlur`. Isolated layers and frosted blur regions render into linear `RGBA16Float` targets while damage tracking restricts unchanged regions with partial-damage scissors.

## Windfoil GPU outlines and typography

`SerenaText` renders resolution-independent text without platform text stacks:

- **Bundled and system fonts**: `BundledFonts` embeds SIL OFL `Inter` v4.1 and `JetBrains Mono` v2.304 (Regular and Bold) into `CSerenaFonts` via C23 `#embed`, parsed once by the pure-Swift `SFNTParser` and process-cached behind `Synchronization.Mutex`. `SystemFontCatalog` discovers installed OS fonts according to the font resolution policy. The default Swift shaper handles ligatures, kerning, mark positioning, and Arabic joining. See <doc:TypographyAndSymbols> for direction handling and the optional HarfBuzz backend.
- **Windfoil outline compilation**: `OutlineCompiler` splits quadratic Bezier glyph contours at horizontal and vertical extrema into xy-monotone segments and packs horizontal bands (up to `maxBands = 64`, `targetPiecesPerBand = 10`, sorted by descending `maxX`) into packed outline storage.
- **GPU evaluation**: The outline path samples packed `RGBA32Uint` bands per pixel. The default
  `R8GlyphAtlas` caches grayscale coverage with light stem darkening on macOS and no darkening
  on Linux or Windows. The cache key includes the smoothing mode.

## Allocation and state management

The layout, render, and motion engines use `UniqueArray`, `Span`, `InlineArray`, and
`BitwiseCopyable` records for frequently accessed data. The animation store groups spring tracks
in separate arrays. `StylePatch` combines compatible modifiers and preserves layer boundaries when
order matters. See <doc:TroubleshootingAndPerformance> to measure steady-frame allocations.

``StateMachine`` represents transitions as events and effects. An ``Attempt`` token lets a machine
reject completions from an earlier operation. For example, the host's `GlobalShortcutHoldMachine`
tracks the lifetime of a held shortcut. The CLI's `DevLoopMachine` coordinates development builds
and child processes.

## Platform boundaries

Keep platform types out of shared interfaces. Apple integration lives in guarded Swift targets:

| Target | Responsibility |
| --- | --- |
| `SerenaMetal` | Metal rendering and presentation via Metal, QuartzCore, and CoreGraphics |
| `SerenaMacWindow` | Window behavior via AppKit and QuartzCore |
| `SerenaMacShell` | Menus, shortcuts, notifications, and other macOS services |
| `SerenaMacWebView` | AppKit and WebKit integration for the optional `SerenaWebView` product |

The semantic tree and its changes live in `SerenaA11y`. The desktop loop connects them
to `SerenaAccessKit`, which owns native text runs and accessibility callbacks.
`SerenaDesktopServices` supplies shell drivers independently of SDL windowing. The
`SerenaHostSPI` contracts let headless tests supply drivers without native desktop libraries.
For portable Foundation imports, see <doc:StateAndConcurrency>.

## See also

- <doc:StateAndConcurrency>
- <doc:MetalAndGPUBackends>
- <doc:TroubleshootingAndPerformance>
