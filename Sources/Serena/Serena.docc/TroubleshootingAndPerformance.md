# Troubleshooting and performance profiling

Measure CPU/GPU stage timings, enforce zero steady-frame allocations at 120 Hz, inspect live performance metrics, cache Metal pipelines, and diagnose GPU, display-server, and signing issues.

## Benchmarking with serena-bench and AllocationGate

For cross-framework comparisons with SwiftUI on macOS, see the separate
[serena-bench repository](https://github.com/vercel-labs/serena-bench).

Use the `serena-bench` executable in the Serena package to measure Serena's own workloads
and check for steady-frame allocations with `SerenaPerf.AllocationGate`.

```bash
# Build and run release CPU + zero-allocation steady-frame gate
swift build -c release --product serena-bench
.build/release/serena-bench --samples 3 --check-alloc

# Measure CPU work for retained scene updates and damage planning
.build/release/serena-bench --filter render_ --samples 31

# Profile the selected rendering backend
swift run -c release serena-bench --gpu-profile --samples 30
```

The `render_damage_` cases compare 4,096 quads with zero, one, or all fills changed.
They include draw-range culling when pixels need updating. The `render_live_delta` case
measures an incremental commit across the app and render actors beside a cached branch
with 1,024 leaves. These cases exclude GPU submission and display latency.

`serena-bench` can fall back to the CPU reference renderer. Check the `Adapter:` line for
the backend and `hardware` flag before comparing timings.

`AllocationGate` measures allocation deltas during a steady-state workload. Compare results
using the same platform, adapter, build mode, and sample count. A passing benchmark applies to
that workload, not every application frame.

### Comparing two builds

Build both executables with the same settings. Each invocation receives `--json`
and the same workload options. A custom probe can return a flat object such as
`{"openMs": 12.3, "rssBytes": 21200000}`. Every run must have the same metrics.
The built-in report contributes the median time of each matching benchmark.

```sh
serena-bench --compare --base ./base --head ./head --pairs 12 --samples 7
serena-cli compare --base ./base --head ./head --pairs 12 --json
```

The driver runs each pair consecutively, shuffling which binary goes first.
Use 6 to 127 pairs. A positive shift means the head cost more. The report gives
the Hodges–Lehmann estimate, a per-metric 90% interval and exact two-sided
Wilcoxon signed-rank probabilities. A positive shift with a Holm-adjusted
probability at or below 0.05 fails the command. Plan enough pairs for the number
of metrics. With six nonzero pairs and five metrics the smallest first adjusted
probability is 0.15625. Such a run cannot rule out a regression.

### Measuring one operation

Use `PerfSpan.measure("open thread", jsonl: sink) { ... }` from `SerenaPerf`.
The synchronous sink receives a complete JSON line. On Apple platforms a
signpost listener can also record the interval. Use public labels without user
content. With `enabled: false` the label expression stays unevaluated.
`ProcessMetrics.threadCPUTime()` returns user and system seconds. Sample on
the same OS thread on both sides of synchronous work.

For a headless interaction, take `session.subtreeEvaluationCount(for: "feed")`
before and after changing a sibling. A delta of zero means the observed subtree
did no work. Use a stable unique debug ID across mounts.

## Live profiling and memory telemetry

Connect to a running ``/SerenaAppTooling/ToolingApp`` as described in <doc:AgentInspectionAndMCP>.
Call the `serena_perf_metrics` MCP tool or the inspector's `perf.metrics` JSON-RPC method.

The response summarizes up to 120 recent frames, including median (`p50TotalMs`) and
95th-percentile (`p95TotalMs`) frame times. Pass `{"recentLimit": 30}` to inspect individual
stage timings and draw counts for up to 30 frames in `recentFrames`.

Check `backendKind` and `isUsingHardwareGPU` to confirm which renderer you're measuring.
`residentBytes` reports the process's current resident set size (RSS) in bytes, or `0` if
unavailable.

## Metal shader caching: MTLBinaryArchive and .metallib

On macOS, `swift run serena-metallib` precompiles the shader library. This is independent of
Metal's persistent pipeline cache. See <doc:MetalAndGPUBackends> for toolchain requirements,
output paths, and runtime selection.

A persistent cache directory holds up to 64 specialized pipelines per device, operating
system and library identity. Each specialization has its own binary archive. To reproduce
a startup problem with a fresh cache, point `SERENA_METAL_CACHE_DIR` at an empty temporary
directory. Run twice to compare the first compilation with a warm launch.
`SERENA_DISABLE_METAL_ARCHIVE=1` skips both archive lookup and publication.

## Common platform troubleshooting

### Linux: runtime dependencies

On Linux x86_64 (glibc), the default build links SDL3, `wgpu-native`, and AccessKit
statically. The machine running the app supplies display and GPU drivers, desktop services,
and any helper commands your features use. A passing `serena doctor` check doesn't exercise
these services. Test the packaged app in the target desktop session.

Serena tries `SERENA_SDL3_LIB`, `SERENA_WEBGPU_LIB`, and `SERENA_ACCESSKIT_LIB` overrides
before the linked libraries. Unset them and relaunch to test the defaults. Without a usable
linked library, Serena searches for compatible shared libraries such as `libSDL3.so.0`,
`libwgpu_native.so`, and `libaccesskit.so`. Without SDL3, a live window can't open.

Serena skips an incomplete WebGPU override. If a library opened but no candidate
qualified, hardware-only WebGPU initialization reports the first missing symbol and
library path. Automatic execution can fall back to the CPU. Use a library built against
matching headers. A failed adapter response can trigger a fallback adapter request on
the same provider. A timeout ends the attempt. Device setup never switches libraries.
See <doc:MetalAndGPUBackends> for backend selection and fallback.

On the build machine, stripping uses `strip` and tarball creation uses `tar -czf`. On the
target machine, `AppRun` in tarballs and AppImages needs `/bin/sh` and `dirname`. See
<doc:PackagingAndDistribution> for architecture limits, Swift runtime staging, and tools
for other formats.

### Linux: missing Vulkan ICD or software rendering fallback

If Serena falls back to `SerenaRef` or `SERENA_REQUIRE_GPU=1 swift test` finds no adapter,
check for both the Vulkan loader (`libvulkan.so.1`) and a driver manifest (ICD):

```bash
ldconfig -p | grep libvulkan
ls /usr/share/vulkan/icd.d/
```

These checks show the loader cache and a common manifest directory, not whether the adapter
works. Install your GPU vendor's driver or use Mesa Lavapipe for software Vulkan. See
<doc:MetalAndGPUBackends> for Debian and Ubuntu packages. On Fedora, install `vulkan-loader`
and `mesa-vulkan-drivers` for Lavapipe. Rerun the GPU tests to verify adapter creation.

### Linux: Wayland vs. X11 windowing driver selection

If the window fails to open, check the display connection separately from the GPU. Switching
renderers can't supply a display. The bundled SDL3 supports X11, including XWayland, but not
native Wayland.

- **X11 or XWayland:** Check `DISPLAY` and the X11 client libraries, then try
  `SDL_VIDEO_DRIVER=x11`. The Linux accessibility lab uses `libx11-6`, `libxext6`,
  `libxcursor1`, `libxi6`, `libxrandr2`, `libxfixes3`, `libxss1`, `libxkbcommon0`, and
  `libxrender1` on Debian-based systems.
- **Native Wayland:** Check `WAYLAND_DISPLAY` in a Wayland session. Set `SERENA_SDL3_LIB`
  to the absolute path of a compatible Wayland-enabled SDL3 shared library and launch with
  `SDL_VIDEO_DRIVER=wayland`. The setting alone can't add a missing driver.

On Linux and Windows, `SDL_VIDEO_DRIVER=dummy` exercises the window loop without a compositor.
Live macOS launches require `cocoa` so that waiting for window events can also service
the main actor. Unset `SDL_VIDEO_DRIVER` on macOS to use the native driver.
To capture without opening a window, set `SERENA_HEADLESS=1` or pass `--headless` to a
`ToolingApp`. In-process callers should use the async `run` methods on
``/SerenaAppTooling/SerenaAppRunner``. The synchronous `launch` methods require a live window.

### Linux: a desktop feature fails in a running app

Check the app's `PATH`, not just your terminal's. The live desktop drivers run these commands
on demand. In a sandbox, verify that the app can launch the helper and reach its service.
Portal access alone doesn't provide the commands.

| Feature | Command | Can't launch | Nonzero exit |
| --- | --- | --- | --- |
| Open or save dialog | `zenity`, otherwise `kdialog` | `.unavailable` | `.cancelled` |
| Open a URL or path, or reveal a file | `xdg-open` | `.unavailable` | `.failed` |
| Notifications | `notify-send` | `.unsupported` | `.failed` |
| Credential lookup | `secret-tool` | Throws `.unavailable` | Returns `nil` |
| Store or delete a credential | `secret-tool` | Throws `.unavailable` | Throws `.platformFailure` |

- Dialogs use `kdialog` only if `zenity` isn't on `PATH`. Empty output also means `.cancelled`.
- Configure a default handler for the URL or file type. Reveal opens the parent directory.
  The environment's `openURL` action returns `.systemAction` before `xdg-open` finishes.
  Await `desktopServices.openURL(_:)` to check the result.
- Notifications need a notification server on the D-Bus session bus. For action buttons,
  check that `notify-send` supports `--action`.
- Credentials need a Secret Service provider on D-Bus. A `nil` lookup doesn't distinguish
  a missing item from a service failure.
- Screen readers need the AccessKit adapter and an active AT-SPI accessibility bus. Check that
  `org.a11y.Bus` is available on the session bus and accessibility is enabled. Capturing a
  semantic tree doesn't verify native delivery.

Linux drivers have no native menus, system tray items or global shortcuts.

### Embedded browser windows

Add the optional `SerenaWebView` product and import its module. On Linux, call
`WebView.installPlatformIntegration()` in your app initializer before opening a window.
This lets SDL and WebKitGTK share the Wayland connection. SDL owns the event loop.

- Wayland needs WebKitGTK 4.1 and a compositor with subsurfaces. X11 can use WebKitGTK 4.1
  or 6.0. The driver loads the system libraries at runtime.
- Windows needs the Microsoft Edge WebView2 runtime and a matching `WebView2Loader.dll`
  next to the executable.
- Check driver capabilities before choosing scripts, data stores and file permissions.
  WebKitGTK and WebView2 reject unsupported isolation requests. A privileged handler
  cannot fall back to the page world.
- On macOS, supply a read directory for local documents. Content rules compile before
  the first navigation. Keep the `WebKitPrivateSPI` trait disabled for App Store builds.

### Linux: fonts, recordings, and example data

- Without `libfontconfig.so.1` or `libfontconfig.so`, system font lookup can still scan font
  directories. In a default build, optional HarfBuzz shaping looks for `libharfbuzz.so.0` or
  `libharfbuzz.so` and falls back to Swift. See <doc:TypographyAndSymbols>.
- If `--video` fails, check `ffmpeg -encoders` for `libvpx-vp9` (WebM) or `libx264` (MP4
  and MOV). A missing `ffmpeg` executable or encoder fails the export. For PNG captures
  without FFmpeg, see <doc:TestingAndVerification>.
- Studio runs `git` from `PATH` to probe the current directory automatically in a live window.
  Use `--live-git` to enable the same probe in headless mode. If Git can't read the branch,
  Studio uses fixture data. With `--repo <path>`, the `default` and `diff-review` scenes
  instead review unstaged changes and report an error if Git can't read the patch. Other
  scenes use that path for the Git probe.

### macOS: switching between SerenaMetal and wgpu-native

**Symptom**: You want to verify WebGPU parity on macOS or force deterministic CPU reference rendering.

Select `SERENA_GPU_BACKEND=metal`, `SERENA_GPU_BACKEND=wgpu` or
`SERENA_GPU_BACKEND=ref` at runtime. For the bundled WebGPU backend on macOS, build with
`SERENA_BUNDLED_WGPU=1` and the `BundledWGPU` trait. See <doc:MetalAndGPUBackends> for the
command that tests both hardware backends.

### macOS: Gatekeeper blocks a downloaded .app or .dmg

**Symptom**: Transferring an unsigned or ad-hoc-signed `.app` across Macs triggers a Gatekeeper warning.

**Diagnosis**: Run `codesign --verify --deep --strict MyApp.app` to check the bundle signature
and `spctl -a -vvv -t exec MyApp.app` to inspect Gatekeeper's assessment.

**Fix**: For external distribution, sign with a Developer ID certificate and notarize the app.
See <doc:PackagingAndDistribution> for the signing and notarization flags.

## See also

- <doc:MetalAndGPUBackends>
- <doc:TestingAndVerification>
- <doc:PackagingAndDistribution>
