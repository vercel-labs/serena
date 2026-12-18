# A Swift AppKit window host

**Proposed experiment.** Can a Mac application built without SDL own its event queue,
present Metal frames, and keep the same desktop lifecycle guarantees? Start with one
process and two windows. The first decision is whether the event loop can be correct
with a single owner. Window chrome and packaging can wait for that answer.

## Where the experiment fits

[LiveWindowHost](../Sources/SerenaHostSPI/Windowing/LiveWindowHost.swift) exposes a
blocking event wait, a thread-safe wake handle, a native surface, text input, geometry
and presentation controls. [Window creation][open] accepts a factory. Inject an AppKit
host there in a dedicated executable. Keep the host inside [SerenaMacWindow][mac].
Use Swift to call AppKit and QuartzCore through their system interfaces. A positive
result removes an SDL dependency from the Mac application. AppKit still uses the
Objective-C runtime and Metal still needs a system driver.

The factory alone cannot establish ownership of the process queue. Inspect three paths
in [DesktopWindowLoop][loop] before coding. Also check [application installation][app].
The Cocoa delegate currently requires an SDL Cocoa host or the daemon's Cocoa loop.
A [custom window factory][session] disables default live drivers. Explicitly admit the
AppKit host to the application lifecycle and test its delegate and service routing.

| Path | Constraint to prove |
| --- | --- |
| `pumpTarget` | Ordinary custom hosts are eligible only during live operation. Initial, opening and draining windows can need service during suspended hooks. |
| `waitEvents` | One selected host waits for the process. Events for every other window must keep their identity and ordering if the selected window closes. |
| `isQuitRequested` | The loop queries an SDL host directly. A process quit request must reach the controller even when no user window is open. |

[Rune's macOS loop][rune] groups run-loop observers, event proxy and timer wakeups.
Use that ownership model as a testable hypothesis. Serena already has a desktop loop,
a dedicated render executor and [a Thread 0 trampoline][thread]. Keep exactly one
consumer of AppKit events. Running both SDL polling and an AppKit loop in the same
process would make dropped inputs and idle CPU impossible to attribute.

## Native callback ownership

Use the existing [AccessKit coordinator][coordinator] as an integration test. The
semantic tree contains application IDs. The [adapter][text] reserves native text run
IDs after projecting the reachable tree. A layout matches text by its UTF-8 bytes
because native offsets refer to those bytes. Equal grapheme strings can have different
byte order and need different bounds.

The coordinator moves a noncopyable adapter out of the idle state for a native call.
Callbacks can inspect a generation token while the operation owns the pointer. The
[condition lock][condition] ends its state access before waiting, then rechecks the
predicate under the same mutex. Native delivery and destruction occur outside that
mutex. A callback can close its own window, so the operation owner must be able to
finish a deferred free. A close on another thread waits for teardown. Run
`swift test --filter 'AccessKitLiveDriverConcurrencyTests|AccessKitLifecycleTests|AccessKitTextRunTests'`
to check reentrancy, retirement and text updates independently of the GUI.

## First executable proof

1. Choose one host family at process startup. Give the main thread one owner for
   application activation, quit, wakeup and routing by window identity and generation.
   Start it before the first suspended launch hook. Keep it until the last shutdown
   hook and worker retirement complete, including the zero-window interval. Express
   any timed or modal transitions with `StateMachine` and fence callbacks with `Attempt`.
2. Use a bounded event drain followed by a wakeable wait. Queue work before signalling.
   Test a wake immediately before the wait, one during it, and concurrent wake bursts.
   Prove that `MainActor.run` and asynchronous SDK completions make progress during
   launch, event tracking, a sheet and shutdown. Reject busy polling, nested run loops
   and synchronous waits for the app or render actor on the main thread.
3. Own each `NSWindow`, responder, delegate and layer on OS Thread 0. Send input and
   layout snapshots to `@AppActor`. Let `@RenderActor` submit through the existing
   [surface contract][surface]. Keep the window and its layer alive until outstanding
   presentation work retires. Reconfigure on backing scale changes. Invalidate stale
   callbacks before releasing the native objects. No AppKit types cross the boundary.
4. Open two windows, suspend the first launch, deliver distinct input to both, close
   the pump target during a resize, and continue presenting to the other window.
   Close both, exercise a daemon wake, quit, then launch a second session in the same
   process. Compare an ordered trace of wakes, input, actor work, presentation and
   destruction with the expected per-window sequences. Fail on duplicate quit, lost
   wake, stale generation, leaked observer or a callback into a closed surface.

## Evidence and decision

Capture the SDL control on a Mac with a logged-in display session. The lifecycle probe
uses hidden windows. It proves neither visual correctness nor live Metal presentation.

```sh
export SERENA_LIFECYCLE_PROBE=1
swift run serena-lifecycle --drivers
swift run serena-lifecycle --storage
swift run serena-lifecycle
SERENA_TEST_ACCESSKIT_COCOA=1 \
  swift test --filter 'DesktopMainLoopLifecycleTests|DesktopRevealTests|AccessKitCocoaTests'
```

Extend [the probe][probe] with a separate AppKit run. Record peak live windows, idle
wakeups per minute, first visible frame, input-to-present p50/p95/p99 and missed
refreshes. Compare alternating release builds on the same display and refresh policy.
Add interactive checks for IME marked text and candidate geometry, keyboard equivalents,
momentum scrolling, fractional pointer positions, VoiceOver focus, drag regions, menus,
child panels, sheets, fullscreen, external monitors and sleep/wake. Verify pixels and
surface teardown on both Metal and the reference path.

Advance to an opt-in application only if all lifecycle tests pass, latency and idle
cost stay within measured run-to-run variation or improve, and the executable links
without SDL. Inspect the link map as well as loaded images because SDL can be static.
Measure the size difference in the packaged app. Stop if a second event consumer,
platform-specific view APIs or a second renderer is necessary. Keep reusable findings
about process quit, lifetime and wakeups independent of host selection.

[coordinator]: ../Sources/SerenaAccessKit/AccessKitNativeOpCoordinator.swift
[text]: ../Sources/SerenaAccessKit/AccessKitTextDocument.swift
[condition]: ../Sources/SerenaCore/OSConditionLock.swift
[open]: ../Sources/SerenaDesktop/DesktopWindowLoop+OpenWindow.swift
[loop]: ../Sources/SerenaDesktop/DesktopWindowLoop.swift
[app]: ../Sources/SerenaDesktop/DesktopApplication.swift
[session]: ../Sources/SerenaDesktop/DesktopLifecycle.swift
[mac]: ../Sources/SerenaMacWindow/
[thread]: ../Sources/SerenaMacWindow/MacThread0Trampoline.swift
[surface]: ../Sources/SerenaRender/GPUSurfaceTarget.swift
[probe]: ../Tools/MainThreadLifecycleSpike/LifecycleProbe.swift
[rune]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-window/src/macos/event_loop.rs
