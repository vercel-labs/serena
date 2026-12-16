# Application actor stack budget

## Synchronous view composition

A commit can lower a composite view, enter a scoped environment, track an observation,
walk a container and shape a leaf before the first caller returns. Those operations use the
stack of the job evaluating the root. The depth depends on the whole path, including
protocol witnesses, generic specializations and scoped-value closures. A normal desktop
view with several nested containers reached a stack guard on a macOS Swift cooperative
worker during a synchronous commit. The frames showed finite composition, with the leaf
being evaluated once at the end of the path.

## Scheduling and lifetime

`AppActor.shared` owns one `DedicatedThreadExecutor` for the process. The worker
`serena.app` reserves 8 MiB to leave headroom for Swift frames during view evaluation.
This is a finite bound. Use bounded iteration for user-controlled nesting and collections.
A suspension releases the worker to process another job. Windows share that job queue.
Hosts unregister their callbacks and release their own resources when they close.
The worker stays available to evaluate another window or a headless session.

`NativeWorker` validates a stack reservation before transferring the retained closure.
POSIX workers configure a joinable pthread with attributes scoped to creation. Darwin
requests user-initiated QoS for the app worker. Windows uses the stack reservation flag
to let the system commit pages as needed. Startup failure follows the executor's normal
failure path. A reservation of zero preserves the platform default for other workers.

The shell drives native events and main-actor work. The render executor owns frame
sampling and GPU submission. Both can make progress while the app actor evaluates a
view. Blocking any one of these executors waiting for another risks a deadlock.

The app queue drains jobs in submission order within each batch. A priority change cannot
interrupt a synchronous job. Each desktop window has one app worker task that drains a
coalescing channel. Dirty notifications share a flag, input packets are batched, and render
signals have their own channel. Keep synchronous actor work short, and move expensive
computations to concurrent functions before publishing results to the actor.

## Executable checks

Run the runtime probes with the package's pinned toolchain.

```sh
swift test --filter 'AppActorWorkerSpikeTests|NativeWorkerSpikeTests|DedicatedThreadExecutor'
swift test --filter 'DeclarativeAppSpikeTests|ArchitectureSpikeTests|MainLoopThreadValidationTests'
swift test --filter 'SerenaUITests|SerenaDesktopTests'
```

`AppActorWorkerSpikeTests` checks actor isolation, a stable managed worker after an actor
hop, a yield and an independently scheduled job, and separation from the main and render
workers. The composition case commits eighteen nested containers with individual
environment scopes and checks the resulting semantic leaf. On Darwin the probe reads
the running pthread's stack size directly. A failed reservation must leave the job
unexecuted. The other suites cover worker ownership, queue shutdown races, application
startup, observation and rendering.

Mock desktop launches and their host signals live in `SerenaDesktopTests`. Their event-loop
watchdogs cover real elapsed time. The separate `SerenaUITests` process runs hundreds of
independent headless hosts, many requesting software frames from a single render actor.
Keeping those frame queues independent lets desktop tests measure lifecycle events without
competing with that synthetic rendering load.
