# State and concurrency

Structure reactive models, scoped view updates, structured async tasks, and two-actor commits cleanly across `AppActor`, `RenderActor`, and background `@concurrent` work.

## The @AppActor and @RenderActor split

Use `@AppActor` (also called ``UIActor``) for view models and view evaluation. This actor
also isolates ``/SerenaTesting/HeadlessSession``. All windows in a process share one dedicated
app worker. It reserves an 8 MiB stack for synchronous view evaluation and layout. A long
synchronous operation on this actor delays input and commits for every window. Keep work
between suspension points short and move CPU-intensive tasks to `@concurrent` functions.

The runtime transfers ownership of each noncopyable `SceneCommit` to `@RenderActor`, which
samples motion and live values on its own dedicated thread before encoding and submitting
frames. The desktop event loop services `@MainActor` separately. Use actor isolation and
`await` when calling across these boundaries. See <doc:Architecture> for the full handoff.

## Modeling state with @Observable and ObservedSubtree

Annotate observable view models with `@AppActor @Observable` and own them with lazy ``State``, pass them with ``Bindable`` when child views need `$model.property` bindings, or inject them via `.environment(model)` and `@Environment(Model.self)`:

```swift
import Observation
import Serena

@AppActor
@Observable
final class DocumentModel {
  var title: String = "Untitled"
  var bodyText: String = ""
  var wordCount: Int = 0
}

struct EditorHeader: View {
  @Bindable var document: DocumentModel

  var body: some View {
    ObservedSubtree {
      HStack(spacing: 12) {
        TextField("Title", text: $document.title)
          .id("document-title")
        Text("\(document.wordCount) words")
          .foregroundStyle(.secondary)
          .id("word-count")
      }
    }
  }
}
```

Wrapping independent regions in ``ObservedSubtree`` scopes SE-0506 `Observation` tracking so edits inside `bodyText` do not re-lower unrelated sidebars or toolbars.

## Structured lifecycle: .task(id:) and .onChange(of:)

Use `.task(id:)` to tie async work to view mount state and input keys. Serena starts the task when the view mounts, cancels and restarts it whenever `id` changes, and cancels it automatically when the view unmounts or the host shuts down:

```swift
struct RepositorySearchView: View {
  let fileNames: [String]
  @State private var query = ""
  @State private var matches: [String] = []
  @State private var isLoading = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Filter files...", text: $query)
        .id("repo-search-field")
      if isLoading {
        ProgressView()
      }
      ForEach(matches, id: \.self) { path in
        Text(path)
      }
    }
    .onChange(of: query) { _, newValue in
      if newValue.isEmpty {
        isLoading = false
        matches = []
      }
    }
    .task(id: query) {
      guard !query.isEmpty else { return }
      isLoading = true
      let results = await searchFilesOffActor(matching: query, names: fileNames)
      guard !Task.isCancelled else { return }
      isLoading = false
      matches = results
    }
  }
}
```

## Interoperating with @MainActor SDKs and stores

Own Serena presentation state, view models, bindings, and `View.body` evaluation on `@AppActor`
so reads during a view build stay synchronous. Keep existing `@MainActor` stores, native
delegates, and main-only SDKs on `@MainActor`, and cross the boundary asynchronously with
`Sendable` values. Every supported live desktop launch (macOS, Linux `x86_64` glibc, and
Windows `x64`) services `@MainActor` automatically from app resolution through shutdown.

For an `@AppActor @Observable` model calling a `@MainActor` SDK, use `await` and fence replies
with a request token so out-of-order completions cannot overwrite newer state:

```swift
import Observation
import Serena

@MainActor
final class AccountSDK {
  func displayName() async throws -> String { "Ada" }
}

@AppActor
@Observable
final class Profile {
  private(set) var name = ""
  private var request = 0

  func reload(from sdk: AccountSDK) async throws {
    request += 1
    let token = request
    let value = try await sdk.displayName()
    try Task.checkCancellation()
    guard request == token else { return }
    name = value
  }
}
```

When bridging an authoritative `@MainActor` `@Observable` store into Serena views, subscribe to
narrow `Sendable` display snapshots inside `.task(id:)` using `Observations { @MainActor ... }`
and send commands back to the store asynchronously:

```swift
.task(id: threadKey) {
  let updates = Observations { @MainActor [store, threadKey] in
    store.liveSnapshot(for: threadKey)
  }
  for await next in updates {
    guard !Task.isCancelled else { return }
    liveSnapshot = next
  }
}
```

Use `MainThreadBridge.run` to enqueue short synchronous `@MainActor` SDK callbacks between
desktop event batches and check its returned `Bool`. Use `try await MainThreadBridge.runAsync`
when you need a `Sendable` result, error propagation, cooperative cancellation, and guaranteed
completion before session shutdown. Outside an accepting desktop session, `MainThreadBridge.run`
returns `false` and `MainThreadBridge.runAsync` throws `MainThreadBridge.Error.inactive`.

Bridge calls use the session inherited by the calling task. Serena also supplies the session
when it delivers menu, tray, shortcut, and notification actions. For SDK delegates, detached
tasks, and dispatch callbacks, capture the destination at registration, even when the callback
runs on the main queue. The captured session rejects work after shutdown, even when another
launch is active.

```swift
guard let session = MainThreadBridge.currentSession else { return }
sdk.onUpdate = { update in
  session.run { AccountStore.shared.apply(update) }
}
```

Use a `Sendable` update. For a callback that can await a result, use
`try await session.runAsync { ... }`.

Never block `@AppActor` waiting synchronously for `@MainActor` or block `@MainActor` waiting
synchronously for `@AppActor`. Avoid spinning a nested event loop from a handler or SDK call.
It can reenter your code with the handler's session still in scope. Load main-actor data
from a lifecycle `.task` so `View.body` can finish synchronously.

## Separate CPU work from blocking I/O

Serena enables `NonisolatedNonsendingByDefault`. For CPU work such as searching an in-memory
index, mark the async function `@concurrent` to run it off `AppActor` on Swift's cooperative
thread pool. Return `Sendable` results to the caller.

```swift
@concurrent
func searchFilesOffActor(matching query: String, names: [String]) async -> [String] {
  names.filter { $0.contains(query) }
}
```

`@concurrent` doesn't make a synchronous read nonblocking. Prefer asynchronous file APIs.
For a blocking system call, isolate the call on a bounded set of workers and suspend the caller.
Don't park a Swift task on a semaphore while it waits for another task to finish.

When you need continuous updates from an audio callback or background worker (such as FFT bars or drag scrubbers), write directly to ``Live`` or ``LiveBars`` rather than hopping back to `AppActor` every frame.

## Strict memory safety and portable FoundationEssentials

Serena configures Swift targets with `.strictMemorySafety()` and `.treatAllWarnings(as: .error)`. Keep platform frameworks out of portable app code and guard Foundation imports:

```swift
#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif
```

## See also

- <doc:Architecture>
- <doc:AnimationsAndGestures>
- <doc:TestingAndVerification>
