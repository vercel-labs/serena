# Rendering work and ownership

## What to take from Rune

At [Rune's dev revision e8662cdb5][rune], the most useful distinction is when to pay
for work. A scene commit determines which live sources can wake a window. A frame
determines how much content changed. A draw selects a pipeline and a range of records.

| Rune evidence | Decision for Serena |
| --- | --- |
| The [presenter][worker] reuses publication buffers with a retention limit (`16812ef5b`). [Selectors][selector] retain tracked reads (`d373806c8`). | Let the [retained scene](../Sources/SerenaRuntime/Scene/RetainedSceneTree.swift) own its subscriptions. On a delta, visit incoming and displaced payloads. |
| [Damage culling][rects] clips padded bounds, widens area arithmetic and bounds the pair search. | Stream bounds into a [32-slot accumulator](../Sources/SerenaRender/DamageAccumulator.swift). Keep the four-scissor limit and use a conservative union for highly fragmented damage. |
| [Draw runs][runs] emit painter-ordered draws through a callback. `81e44310f` defers scheduling work that cannot change short runs. | Resolve each split once in [SerenaRender](../Sources/SerenaRender/PinnedSpanPlanner.swift). Both backends bind their own pipelines and encode the selected ranges directly. |
| [Offset patches][offset] are restricted by clip, hit and snap state (`125091434`). | Keep one pass responsible for painted geometry and hit entries. Require frame-by-frame equivalence before introducing a second way to move subtrees. |
| [Display pacing][pacing] uses a hardware phase anchor on fixed-refresh screens (`840c8286f`). | Measure input-to-presentation latency on fixed and variable refresh displays before adjusting Serena's scanout prediction. |

Rune also separates partial raster work from the final presentation in `0a177b4b2`.
Keep those measurements separate in Serena. `RenderPipeline.buildFrameStats` reports the
planned damage. Both `WebGPUSurface` and `MetalRenderer+Surface` can promote a partial
plan to a full draw after acquiring a fresh or suboptimal surface. A future presentation
profile should record that decision at the backend alongside the final blit. The number
of planned scissors alone cannot establish how many pixels reached the display.

## Where inline storage pays off

A follow-up review of Rune through [`777189430`][bindings] found two different storage
lifetimes. [Grid rows][grids] reuse their buffers across invalidations and shed excess
capacity. Radial clipping and Vulkan bind groups keep small collections inline. Rune also
[limits forced inlining on wasm32][inlining]. Serena's render modules already leave
inlining to the Swift optimizer.

[`makeUberBindGroup`](../Sources/SerenaGPU/WebGPUDriverPipelines+BindGroups.swift) builds
four entries for classic draws and five for outlines. Swift specializes the helper on
the entry count. The descriptor borrows the `InlineArray` storage through a span for
one synchronous call. The frame owns the returned bind group through submission or
error unwinding. Only the descriptor entries fit the shorter lifetime.

### Measuring descriptor construction

On an Apple M5 Pro with Swift 6.4.4 and whole-module release optimization, the following
costs cover entry construction and a synchronous C checksum. The C function has the
signature of `wgpuDeviceCreateBindGroup`. It reads the binding order, handles, offsets,
sizes and layout while the descriptor is valid. Every variant must agree on those values.

| Entry storage | Allocations per call | Bytes per call | Median ns per call |
| --- | ---: | ---: | ---: |
| Classic, Swift Array | 1 | 256 | 31.69 |
| Classic, InlineArray | 0 | 0 | 10.17 |
| Outline, Swift Array with append | 2 | 736 | 66.97 |
| Outline, InlineArray | 0 | 0 | 6.37 |

Alternate order across 12 paired runs. Warm up each case for 2,048 calls. Count allocations
on the calling thread with `CSerenaAlloc` for 100,000 calls. Time seven separate batches
of 100,000 calls and report the median of the run medians. Clear, effect and backdrop
blur controls also have zero temporary allocations. The measurement excludes the group
owner, native driver, upload, encoding and presentation. It cannot predict frame time.
[WebGPUBindGroupTests](../Tests/SerenaGPUTests/WebGPUBindGroupTests.swift) checks the
real layouts against the CPU renderer across alternating atlas pages.

### Who owns a recorded group

[Rune's Vulkan binding code][vulkan-bind] stores descriptor scratch inline and puts
the group itself behind an `Arc`. In Serena, every group has one owner for the duration
of a single frame. The [renderer](../Sources/SerenaGPU/WebGPURenderer.swift) moves
each noncopyable `OwnedBindGroup` into [frame storage][owners] and uses its typed
handle when encoding. The owner retains the context and releases the native handle
in `deinit`. Both presentation and offscreen rendering drain the storage after
submission and any requested validation. They also drain it if encoding throws.
The submission tracker separately retains textures and buffers needed by outstanding
GPU work.

The renderer reuses empty `UniqueArray` storage up to 1,024 slots, or 16 KiB of owner
payload on 64-bit hosts. A larger capacity is discarded at frame end. This bounds idle
memory per renderer without limiting draw count. A frame can allocate when growing
the buffer. Each native group is created anew with the current bindings.

An isolated C fixture checks creation order, binding and exactly one release per group
on success and on a thrown error. With 256 groups on Swift 6.4.4, a fresh Swift array
of class owners allocated 264 times per frame. Reusing the array still allocated 256
times. A fresh `UniqueArray` of noncopyable owners allocated 14 times. Reusing that
storage allocated zero times after warmup. Counts cover 65,536 groups per variant
in each of 16 rounds, with 4,096 warmup groups per workload.

### Measuring real offscreen frames

On an Apple M5 Pro, force the WebGPU backend in hardware-only mode and verify
`wgpuNative` over Metal. Use two 8 × 8 images and alternate their page indices in
a 256 × 256 viewport. The outline case adds a Windfoil glyph. Each frame has the
indicated number of image runs plus a final blit. Invalidate damage before each
`submitWithoutReadback` so unchanged content cannot skip encoding.

| Image runs | Classic, class owners | Classic, frame storage | Outline, class owners | Outline, frame storage |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 187 | 184 | 188 | 185 |
| 4 | 248 | 240 | 252 | 244 |
| 32 | 788 | 750 | 820 | 782 |
| 256 | 5,053 | 4,788 | 5,309 | 5,044 |

Both columns for each layout use inline descriptors. The table reports median
calling-thread allocations per frame, including driver work on that thread. A third
control uses heap-backed descriptor arrays and class owners. Run all six orders twice
in release mode. Warm each case for 12 frames, count allocations for 30 frames and
time 30 separate frames. Report the median of the per-run medians. Read back the
final frame outside the measurement window. Draw counts and pixel checksums matched
across all three variants.

At 256 image runs the heap control allocated 5,310 times for classic and 5,822 for
outline. Inline descriptors saved 257 and 513 allocations respectively. Frame storage
saved an additional 265 allocations and 13,256 requested bytes in each layout.

The renderer records `encodeMs` and `totalGpuMs` before deferred cleanup. A second set
of 12 runs timed the entire offscreen call, from damage invalidation through group
release, using `ContinuousClock`. Allocation savings repeated in all 24 runs. At 256
image runs, frame storage took less time in seven of the 12 paired wall-clock runs
for each layout. Differences were within run-to-run variation. These measurements
establish an allocation reduction. They cannot establish a frame-time speedup or
predict swapchain presentation latency.

## WebGPU provider lifetime

[Resolution](../Sources/SerenaGPU/WebGPUDynamicLoader.swift) constructs a typed
[provider](../Sources/SerenaGPU/WebGPUProvider.swift) for each candidate in priority
order. A candidate missing any required entry point is ineligible. External texture
import needs all eight retain and metadata operations together. Logging is independent.
The selected provider owns its symbol source. Every context keeps that provider alive
while native objects release their handles. Device capabilities come from the adapter
and device queries. Matching symbol names alone cannot verify ABI compatibility.

Adapter and device requests use `AllowProcessEvents` and an explicit instance pump.
Each callback publishes one response under a mutex. The caller takes a successful
handle once. A timeout ends bootstrap without starting a competing adapter request.
Instance teardown can deliver a final response, so the request keeps the library and
device error sink alive until native teardown returns. Unclaimed handles are released
outside the callback and lock. [Bootstrap tests](../Tests/SerenaGPUTests/WebGPUBootstrapTests.swift)
cover cancellation, late success and concurrent consumption.

Run `WebGPUProviderTests` to exercise incomplete sources, optional capabilities and
ownership. For the native path on macOS, run the GPU suite with explicit provider and
hardware requirements so CPU fallback cannot satisfy the pixel checks.

```sh
SERENA_BUNDLED_WGPU=1 SERENA_REQUIRE_GPU=1 SERENA_GPU_BACKEND=wgpu \
  swift test --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit \
  --filter SerenaGPUTests
```

## Thread and lifetime boundaries

Rune's ordinary view, layout and paint path runs on its caller. Its threaded presenter can
sample retained layers, with an optional exclusive Metal presentation lease. Serena already
has separate app and render workers on desktop. Each window's structured tasks consume
coalesced work. The app actor hands a noncopyable commit to the render actor. A dedicated
executor gives the GPU a stable thread while the app actor evaluates the next view.

A live producer can run on any thread. It publishes through the source's synchronization
and invokes a snapshot of its observers outside that lock. The desktop callback signals the
window's render channel without inspecting the scene or starting a task per update.
A callback already in that snapshot can finish after observer removal.

`RetainedSceneTree` owns one `LiveWakeRegistry` while a wake handler is installed. Attaching
the handler visits all retained payloads. Each commit counts incoming references before
retiring displaced ones. A shared source can move between nodes without losing its token.
An exiting parent keeps its children and masks subscribed through their last visible frame.
Pruning releases references at payload removal. External textures use their immutable IDs
as keys so producer retirement cannot strand a count or retain a GPU resource.

## Waiting for a scroll deadline

Rune's [presenter][worker] waits for a command or an attempt's deadline. In Serena,
[`ScrollCoordinator`](../Sources/SerenaRuntime/Scrolling/ScrollCoordinator.swift) picks
the earliest deadline among indicator holds and native momentum timeouts. Active motion
takes precedence. [The worker](../Sources/SerenaDesktop/DesktopWindowWorkers.swift)
paces submitted frames normally. When only a future deadline remains, it releases
interactive display demand and suspends. The display link can coast for 150 ms under
the default policy. A session limit can shorten the wait.

The [render channel](../Sources/SerenaDesktop/DesktopWorkChannels.swift) has one consumer.
One child task sleeps until the deadline with zero requested tolerance. Its pulse carries
no draw request. Input, resize, live values and visibility changes use the same buffered
signal. The worker checks the pending payload on every pulse because a burst can drain
work directly and leave its signal buffered. Exiting the wait cancels and joins the
sleeper. Cancelling a task reading the stream would also terminate the stream.

The worker checks visibility and demand again on waking. For example, sideways momentum
on a vertical scroller can extend its timeout without moving content. The worker can
then sleep until the later deadline. Run
`swift test --filter 'DesktopScrollTests|DesktopRenderChannelTests'` for virtual-clock
coverage of these transitions, coalescing, shutdown and clock failure.

Run `SERENA_RENDER_WAIT_SPIKE=1 swift test --filter DesktopRenderWaitSpikeTests` to
measure a full 500 ms [scrollbar hold](scroll-indicators.md) and requests arriving
12–75 ms into it. The [probe](../Tests/SerenaDesktopTests/DesktopRenderWaitSpikeTests.swift) uses a mock
window, a 120 Hz fallback clock and the desktop worker. It counts deadline sleeps and
timestamps entry to presentation. The measurements exclude native display callbacks,
GPU execution and scanout.

On an Apple M5 Pro running macOS and Swift 6.4.4 in debug mode, the probe recorded
one sleep per trial. The pacer began each trial with interactive demand. These
timings depend on task scheduling and system load.

| Interval | Trials | Median | 95th percentile | Maximum |
| --- | ---: | ---: | ---: | ---: |
| Deadline to presentation entry | 16 | 3.991 ms | 5.115 ms | 5.115 ms |
| Render request to presentation entry | 64 | 0.060 ms | 0.102 ms | 2.250 ms |

## Record identity and paint order

A GPU instance has 128 bytes without padding. Layer cache metadata contains integer bits in
float lanes. Equal NaN payloads must match, and different sign bits on zero can distinguish
keys. Damage and upload share the same block comparison and refine differences in ascending
index order. Their baselines have different lifetimes. Damage tracks a retained framebuffer.
Uploads track each writable vertex buffer, including its layer composites.

Only a clean baseline with matching viewport, clear and flags can skip an identical frame.
A hazardous frame and the first clean frame after it require whole draws. For changed
records, include both old and new coverage before overwriting a baseline slot. A layer's
bounds read forward through its matching end marker. Once a changed layer covers a
subtree, the planner still checks each changed marker and advances the baseline without
scanning the subtree again. Culling processes the entire layer as one unit and
bridges nearby runs in painter order. The output ranges can grow with visible fragmentation.
There is no per-instance array of culling candidates.

A changed scope boundary can alter opacity without moving a single visible quad. A
destination-in mask can also erase its parent outside the mask's own bounds. Moving a
boundary or switching a nested layer into or out of mask mode therefore forces a whole
draw and establishes the next baseline. When both lists are balanced and the common
prefix has matching markers, an appended or removed suffix starts at depth zero. It can
damage just its own visible bounds. In particular, removing an offscreen layer can skip
drawing and still release its backing texture. `LayerDamageTests` checks pixels against a
fresh software render. `GPUResidencyTests` checks the offscreen skip and resource release.

A draw can use a specialized shader only after the span satisfies the run budget. Count
primitive changes before coalescing adjacent uses of the general shader. Defer the first
callback until the decision is final so a late fallback cannot double-draw earlier records.
Backend errors propagate immediately through the synchronous throwing callback.

## Verification

Run `swift test --filter 'LiveWakeRegistryTests|SerenaRenderTests|SerenaGPUTests|SerenaMetalTests'`.
[`DamageCoverageTests`](../Tests/SerenaGPUTests/DamageCoverageTests.swift) uses two seeds
and 280 frames. It draws the full scene into a fresh reference frame and replays each
scissor's selected ranges over the retained frame. Comparing the entire result detects
both missing damage and incorrect culling.

Use `serena-bench --filter render_ --samples 31` in release mode. The damage cases alternate
two prebuilt 4,096-quad buffers with zero, one or all fills changed and include culling when
needed. The live case commits a changing sibling beside a cached 1,024-leaf branch, verifies
delta delivery and checks that the changing sibling and the shared background in the
cached branch each wake the consumer exactly once. These CPU workloads exclude GPU
execution, scanout and window-system latency. Run `--check-alloc` separately to
measure steady ticks including homogeneous, mixed and fallback draw selection.

### Local release measurements

Apple M5 Pro, arm64 macOS, Swift 6.4.4. Each value is the median of 12 run medians,
with 31 samples per run. Treat these as local CPU timings. They are sensitive to machine
load and the live commit also includes scheduling between the two actors.

| Workload | Median |
| --- | ---: |
| Incremental commit beside 1,024 cached leaves sharing a live background | 16 µs |
| 4,096 unchanged records | 10 µs |
| One changed fill and culling | 63.5 µs |
| 4,096 changed fills and culling | 206 µs |

For paired runs, build both executables with the same
[workload](../Examples/SerenaBench/RenderWorkload.swift) and registrations, then run
`serena-bench --compare --base "$BASE" --head "$HEAD" --filter render_ --samples 31 --pairs 12`.
The comparison randomizes execution order within pairs and tests per-run medians.
The separate allocation audit measured zero cumulative allocations across 120 ticks.
Its scope is the steady animation and encoding workload, including draw selection.

[rune]: https://github.com/anomalyco/rune/tree/e8662cdb58efd2596547d165b05d22959afdc26b
[vulkan-bind]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-gpu/src/vulkan/descriptors/bind_group.rs
[owners]: ../Sources/SerenaGPU/WebGPURendererResources.swift
[worker]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-present/src/worker.rs
[selector]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-core/src/selector/inner.rs
[rects]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-render-core/src/damaged/cull/rects.rs
[runs]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-render-core/src/draw/runs.rs
[offset]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-runtime-paint/src/runtime/paint/cycle/offset.rs
[pacing]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-present/src/pacing/display_link.rs
[bindings]: https://github.com/anomalyco/rune/commit/777189430452e7fdad722e64a553286ca0526411
[grids]: https://github.com/anomalyco/rune/commit/9ae368460eebe58a040161322609752d6c025359
[inlining]: https://github.com/anomalyco/rune/commit/efba191fc94c9ff1efe857689592d23ee261727e
