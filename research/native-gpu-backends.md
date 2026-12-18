# Direct Vulkan and D3D12 from Swift

**Decision to test.** Keep Metal on Apple platforms and the WebGPU provider on Linux
and Windows. Fund a direct backend experiment on one platform only when a trace shows
a specific bottleneck, missing feature or distribution cost that it can address.
A demonstration that draws a triangle would answer the wrong question.

## What Rune owns

At [e8662cdb5][rune], Rune's [Vulkan][vk] and [D3D12][dx] implementations make the
allocation, synchronization and presentation decisions in Rust. The system Vulkan
loader and driver, Windows DLLs and COM interfaces still supply the native APIs.
Rust source ownership and the absence of native dependencies are different claims.
[Shader features][features] also distinguish built-in archives from a runtime compiler.

A count of tracked `.rs` lines under `crates/rune-gpu/src/{vulkan,dx12}` gives about
55,000 lines including tests. `crates/rune-wgsl/src` adds about 44,000. These counts
illustrate the scope of the work. They are a poor estimator of Swift implementation
size. The obligations that matter are resource lifetime, shader compatibility, driver
coverage and a way to diagnose bad frames on machines we cannot reproduce locally.

Serena can own GPU policy in Swift while using imported C declarations. A direct path
still has to call the platform API. The [WebGPU provider][provider] groups required
entry points, optional texture imports and handle lifetime. Measure this path first.
The [descriptor experiment](rendering.md#measuring-descriptor-construction) isolates
Swift allocations only. It provides no evidence of GPU or driver overhead.

## Establish the control

On Linux and Windows qualify the same physical adapter, driver and build configuration
for every candidate pair. Start on Linux x86_64 with Vulkan. Qualify D3D12 on Windows x64
as a separate decision. Keep the [Windows dispatch qualification](windows-dispatch.md)
and message pump fixed. Changing the scheduler would confound presentation timing.

```sh
SERENA_GPU_BACKEND=wgpu SERENA_REQUIRE_GPU=1 swift test --filter SerenaGPUTests
SERENA_GPU_BACKEND=wgpu swift run -c release serena-bench --gpu-profile --samples 30
```

The commands use POSIX shell syntax. On Windows set the corresponding environment
variables in the launching shell. The [profile][profile] uses automatic execution
and can fall back to the CPU. Reject a report unless the backend, adapter name and
underlying API match the intended device. Record driver version and identify software
adapters explicitly. Use Lavapipe or WARP for correctness only. The short profile is
a smoke check. Do not infer p99 or visible latency from 30 offscreen samples.

Capture a driver trace for cold initialization, pipeline compilation, CPU encoding,
upload, submit, GPU execution and acquire/present waits. Separate readback from normal
submission. If the time is spent in scene construction, shader execution or waiting
for refresh, address that cause first. Only proceed with a written hypothesis and
a measurement that could disprove it.

## Smallest useful implementation

Use the [hardware contract][contract], [concrete selection][selection] and
[surface descriptors][surface] as boundaries. Keep the experiment outside automatic
selection. Reuse the same Swift instance records, draw planner, damage rectangles,
layer plan, uniforms and test inputs. Begin with a private executable that replays
one captured workload. Defer production conformance until all required operations
can be implemented. Never return success from an unsupported operation.

| Concern | Vulkan experiment | D3D12 experiment |
| --- | --- | --- |
| Binding | Import pinned declarations. Keep loader, instance and device functions with their owners. | Use WinSDK where possible. Isolate COM calls and pair each owned reference with one release. |
| Upload and reuse | Track mapped ranges, flush non-coherent writes, retire descriptor pools and staging slices by completion. | Bound upload slices and shader-visible descriptor heaps. Recycle command allocators only after their fence completes. |
| Encoding | Explicitly test image layouts, barriers, queue ownership and render-target formats. | Test resource transitions, root signatures, descriptor ranges and format support under the debug layer. |
| Presentation | Exercise X11 and native Wayland, resize, out-of-date images and device loss. | Exercise DXGI resize, occlusion, device removal and the transparent window path. |

Let `@RenderActor` own submission and recycling. Use a uniquely owned recording buffer
and borrow spans only until the native call returns. Retain submitted resources by
completion value. A frame counter cannot prove the device has finished. Fence late
callbacks by device generation and resume suspended work exactly once. Use the
[surface state machine][lifecycle] to drive resize, loss and teardown tests.

Compile a small set of built-in shaders offline with a pinned toolchain. Check source
and artifact digests, bindings, offsets, alignment, color space, blending and the
128-byte instance stride against the Swift layout. Run archive integrity checks on all
hosts. Keep custom effects on a backend that supports them until equivalent compilation,
diagnostics and failure behavior are proven. A runtime shader compiler is its own
maintenance decision.

## Acceptance matrix

1. **Pixels.** Replay quads, scrolling text and image atlases against `SerenaRef`.
   Run [binding tests][bind], [damage coverage][damage], [layer damage][layers] and
   [transparent surfaces][transparent] with their workload-specific tolerances.
   Include resize, a newly acquired image, clipping, backdrop blur, outlines and LCD
   text. Record planned scissors, actual raster bounds, full redraw promotion and final
   copy area separately.
2. **Lifetime.** Exercise [residency][residency] and [external textures][external]
   across multiple in-flight frames. Force allocation failure, slow GPU completion,
   rapid surface recreation, hidden-window trimming and device loss mid-upload.
   Require clean validation output and balanced live resources after teardown.
3. **Cost.** Replay the studio layer workload, 1,000 animated quads, million-row
   scroll and sparse edits. Alternate process order on the same device. Keep power
   mode, resolution, refresh rate and cache state fixed. Collect cold starts and
   warmed frames separately. Record CPU allocations, peak RSS, resident GPU bytes,
   GPU timestamps when supported, dropped frames and input-to-present p50/p95/p99
   from sufficiently long visible runs. Record the packaged size and shader toolchain
   cost. Preserve raw samples and repeated control runs to quantify noise.

Choose the minimum worthwhile improvement for the traced bottleneck before implementing
the candidate. Promote a backend only if the gain exceeds both that threshold and
control variation, the correctness matrix passes on representative drivers, and the
other workloads show no material regression. Otherwise retain WebGPU and keep any
independently measured improvements in the shared planner or Swift resource owners.
A Vulkan result cannot establish the value of D3D12.

[rune]: https://github.com/anomalyco/rune/tree/e8662cdb58efd2596547d165b05d22959afdc26b
[vk]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-gpu/src/vulkan/mod.rs
[dx]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-gpu/src/dx12/mod.rs
[features]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-gpu/Cargo.toml
[provider]: ../Sources/SerenaGPU/WebGPUProvider.swift
[contract]: ../Sources/SerenaRender/GPUHardwareRenderer.swift
[selection]: ../Sources/SerenaGPU/GPUHardwareRenderer.swift
[surface]: ../Sources/SerenaRender/GPUSurfaceTarget.swift
[lifecycle]: ../Sources/SerenaRender/SurfaceLifecycleMachine.swift
[profile]: ../Examples/SerenaBench/SerenaBenchmarks+GPUProfile.swift
[bind]: ../Tests/SerenaGPUTests/WebGPUBindGroupTests.swift
[damage]: ../Tests/SerenaGPUTests/DamageCoverageTests.swift
[layers]: ../Tests/SerenaGPUTests/LayerDamageTests.swift
[residency]: ../Tests/SerenaGPUTests/GPUResidencyTests.swift
[external]: ../Tests/SerenaGPUTests/ExternalTextureTests.swift
[transparent]: ../Tests/SerenaGPUTests/WebGPUTransparentSurfaceTests.swift
