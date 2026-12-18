# Metal and GPU backends

Execute 128-byte SDF draw batches across native Apple Metal (`SerenaMetal`), WebGPU (`wgpu-native`), and the deterministic pure-Swift CPU oracle (`SerenaRef`).

## Backend selection

`SerenaGPU` routes every `RenderBackend` submission through `SerenaGPUBackend`, selecting a backend from `GPUBackendPreference` (configured via `SERENA_GPU_BACKEND`) and `GPUExecutionMode`:

| `SERENA_GPU_BACKEND` value | Selected backend | Behavior |
| --- | --- | --- |
| Unset or `auto` | Native Metal on macOS/iOS, `wgpu-native` on Linux/Windows, fallback to `SerenaRef` | Uses the default hardware backend enabled by SwiftPM traits |
| `metal` | `SerenaMetal` (Apple Metal) | Restricts hardware initialization to native Apple Metal |
| `wgpu` or `webgpu` | `wgpu-native` (Vulkan, D3D12, or Metal HAL) | Restricts hardware initialization to WebGPU (`BundledWGPU` or `SERENA_WEBGPU_LIB`) |
| `ref`, `reference`, or `software` | `SerenaRef` (`SerenaRefBackend`) | Disables GPU drivers and renders on the pure-Swift 64x32 tiled CPU oracle |

Set `SERENA_REQUIRE_GPU=1` when running Serena's GPU test suites to fail if no supported
adapter is available. Mesa Lavapipe can provide a Vulkan adapter on Linux. This setting
has no effect on `serena-bench`.

```bash
# Default native Apple Metal on macOS
SERENA_REQUIRE_GPU=1 swift test

# Exercise wgpu-native alongside SerenaMetal on macOS
SERENA_BUNDLED_WGPU=1 SERENA_GPU_BACKEND=wgpu SERENA_REQUIRE_GPU=1 \
  swift test --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit

# Deterministic software rendering anywhere
SERENA_GPU_BACKEND=ref swift run --package-path Examples serena-showcase --snap /tmp/ref.png --settle
```

## Native Apple Metal backend (`SerenaMetal`)

On macOS, the default `SerenaMetal` trait selects the native Metal backend. `SerenaGPU` uses
`SerenaMetal` internally. You don't need a separate product dependency for the renderer.

### Precompile shaders on macOS

From the repository root with Xcode and the Metal Toolchain installed, run:

```bash
swift run serena-metallib
```

The tool compiles `MetalShaders.unifiedMSLSource` with `xcrun metal` and `xcrun metallib`.
By default it writes `serena_unified.metallib` and `serena_unified.metallib.sha` to
`.build/metallib/`. Set `SERENA_METALLIB_OUT_DIR` or pass `--out-dir` to change the directory.
The flag takes precedence over the environment variable. To export the Metal Shading
Language source without compiling a library, use `swift run serena-metallib --emit-msl-only`.

Keep the library and hash sidecar together in your app's `Contents/Resources` directory before
signing. For a local run, set `SERENA_METALLIB_PATH` to the library path. If the renderer can't
load a compatible library, it can compile the embedded source at runtime.

### Pipeline and resource management

- `MetalBinaryArchiveCache` persists pipeline data across launches. This cache is separate from
  the precompiled shader library.
- `MetalPipelineCache` specializes render pipelines on demand for shapes, text, blending,
  blur, and presentation.
- `MetalResourcePool` uses shared buffers for instance data and readback. The renderer uses
  linear `RGBA16Float` targets, `R8Unorm` glyph atlases, `RGBA8Unorm_sRGB` image pages, and
  `RGBA32Uint` Windfoil outlines.

## WebGPU backend (`wgpu-native`)

On Linux (`x86_64`, `aarch64`) and Windows (`x86_64`), the default `BundledWGPU` trait
statically links `wgpu-native` from Serena's `CWGPUNativeBin` target behind `CWebGPU`
and `CSerenaWGPUBridge`. On macOS, set `SERENA_BUNDLED_WGPU=1` when building so SwiftPM
fetches the WebGPU archive, then link it by enabling `BundledWGPU` in that build.
See <doc:PackagingAndDistribution> for the build commands.

Serena checks `SERENA_WEBGPU_LIB`, explicit search paths and the bundled provider in order.
It then looks in `.serena-deps/webgpu/lib` in the working directory and up to four
parent directories before trying platform library names.
It selects the first library exporting the complete required procedure table, including
`wgpuDevicePoll` and `wgpuInstanceProcessEvents`. The table owns its library through
native resource teardown. Importing an external texture also requires all metadata
queries and the texture retain operation. Ordinary rendering can run without this group.

`SerenaGPU` validates WGSL shaders, manages shader specialization, plans isolated
`RGBA16Float` layer passes and scissor damage, uploads through staging rings and presents
swapchain frames via `WebGPUSurface`. The adapter reports `TimestampQuery` support.
WebGPU render passes currently omit timestamp writes.

For headless Vulkan tests on Debian or Ubuntu, install `libvulkan1` and `mesa-vulkan-drivers`
to provide the loader and Mesa Lavapipe software driver.

## CPU reference renderer (`SerenaRef`)

`SerenaRef` implements the same render data format in a tiled CPU rasterizer. It provides
software rendering and a reference for differential pixel tests. Compare results using
`PixelDiff` from `SerenaRender`; tolerances vary by workload and adapter.

## Profile a backend

Run `swift run -c release serena-bench --gpu-profile --samples 30` in the root package.
Compare timings on the same machine with the same workload, build mode, and cache state.
See <doc:TroubleshootingAndPerformance> for allocation checks and driver diagnostics.
