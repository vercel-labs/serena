import SerenaCore
import SerenaFileWatching
import SerenaRender
import Testing

@testable import SerenaCLIKit

#if canImport(Subprocess)
  import Subprocess
#endif

@Suite("SerenaCLIKit State Machines & Real .deb DEFLATE Compression")
struct CLIStateMachinesAndDeflateTests {
  // MARK: - MCPConnectionMachine

  @Test("MCPConnectionMachine handles connect, deduplication, retry backoff, stale fencing & close")
  func mcpConnectionMachineTransitions() {
    var machine = StateMachineRunner<MCPConnectionMachine>(initialState: .disconnected)
    let policy = MCPConnectionMachine.RetryPolicy(
      attempts: 3, initial: .milliseconds(10), maximum: .milliseconds(15)
    )
    let first = Attempt(rawValue: 1)
    let timer = Attempt(rawValue: 2)
    let second = Attempt(rawValue: 3)
    #expect(machine.send(.connectRequested()) == .one(.startConnect(first)))
    #expect(machine.send(.connectRequested()) == .none)
    #expect(
      machine.send(.connectFailed(attempt: first, retry: policy))
        == .one(.scheduleBackoff(timer, .milliseconds(10)))
    )
    #expect(machine.state == .backoff(timer, retryCount: 1))
    #expect(machine.send(.connectRequested()) == .none)
    #expect(machine.send(.backoffElapsed(first)) == .none)
    #expect(machine.send(.connectSucceeded(attempt: first)) == .one(.closeStaleClient(first)))
    #expect(machine.send(.backoffElapsed(timer)) == .one(.startConnect(second)))
    #expect(machine.send(.backoffElapsed(timer)) == .none)
    #expect(machine.send(.connectSucceeded(attempt: second)) == .one(.acceptClient(second)))
    #expect(machine.send(.connectionLost(attempt: first)) == .none)
    #expect(machine.send(.connectionLost(attempt: second)) == .one(.closeActiveClient))
    #expect(machine.state == .disconnected)

    let third = Attempt(rawValue: 4)
    #expect(machine.send(.connectRequested()) == .one(.startConnect(third)))
    #expect(machine.send(.allWaitersCancelled(attempt: third)) == .one(.cancelConnect(third)))
    #expect(machine.state == .disconnected)
    let fourth = Attempt(rawValue: 5)
    #expect(machine.send(.connectRequested()) == .one(.startConnect(fourth)))
    #expect(machine.send(.close) == .two(.cancelConnect(fourth), .failWaitersClosed))
    #expect(machine.state == .closed)
    #expect(machine.send(.close) == .none)
    #expect(machine.send(.connectRequested()) == .one(.failWaitersClosed))
  }

  // MARK: - DevLoopMachine

  @Test("DevLoopMachine fences build, edit, child, and teardown completions")
  func devLoopMachineTransitions() {
    var machine = StateMachineRunner<DevLoopMachine>(initialState: .idle)
    let initial = Attempt(rawValue: 1)
    let child = Attempt(rawValue: 2)
    let stop = Attempt(rawValue: 3)
    let rebuild = Attempt(rawValue: 4)
    let edit = Attempt(rawValue: 5)
    let retry = Attempt(rawValue: 6)
    let restarted = Attempt(rawValue: 7)
    let teardown = Attempt(rawValue: 8)
    #expect(machine.send(.start) == .one(.build(initial, .initial)))
    #expect(
      machine.send(.buildSucceeded(initial, binary: "app"))
        == .one(.launchChild(child, binary: "app"))
    )
    #expect(machine.send(.sourceChanged(child)) == .one(.stopChild(stop)))
    #expect(machine.send(.childStopped(child)) == .none)
    #expect(machine.send(.childStopped(stop)) == .one(.build(rebuild, .rebuild)))
    #expect(machine.send(.childExited(child, 1)) == .none)
    #expect(
      machine.send(.buildFailed(rebuild, .binaryNotFound(path: "app")))
        == .one(.waitForNextEdit(edit))
    )
    #expect(machine.state == .waitingForEdit(edit))
    #expect(machine.send(.buildSucceeded(rebuild, binary: "app")) == .none)
    #expect(machine.send(.sourceChanged(edit)) == .one(.build(retry, .rebuild)))
    #expect(
      machine.send(.buildSucceeded(retry, binary: "app"))
        == .one(.launchChild(restarted, binary: "app"))
    )
    #expect(machine.send(.childExited(restarted, 42)) == .one(.teardown(teardown)))
    #expect(machine.send(.teardownCompleted(edit)) == .none)
    #expect(machine.send(.shutdownRequested) == .none)
    #expect(machine.send(.teardownCompleted(teardown)) == .one(.finish(.success(42))))
    #expect(machine.state == .stopped)
    #expect(machine.send(.sourceChanged(edit)) == .none)
  }

  // MARK: - FileWatcherMachine

  @Test("FileWatcherMachine enforces backend activation, polling fallback, and terminal stop")
  func fileWatcherMachineTransitions() {
    var state: FileWatcherMachine.State = .starting
    var seq = AttemptSequence()

    #expect(
      FileWatcherMachine.step(state: &state, sequence: &seq, event: .backendReady(.kqueue))
        == .one(.activateBackend(.kqueue))
    )
    #expect(state == .watching(.kqueue))
    #expect(state.backend == .kqueue)
    #expect(!state.isPollingFallbackActive && !state.isStopped)

    // A running backend may miss an edit even without a pending timer.
    #expect(
      FileWatcherMachine.step(state: &state, sequence: &seq, event: .fallbackToPolling)
        == .two(.enterPollingFallback, .invalidate)
    )
    #expect(state == .pollingFallback)
    #expect(state.backend == .polling && state.isPollingFallbackActive)
    #expect(
      FileWatcherMachine.step(state: &state, sequence: &seq, event: .fallbackToPolling) == .none
    )

    // Stop is terminal and idempotent; late backendReady cannot resurrect watcher.
    #expect(
      FileWatcherMachine.step(state: &state, sequence: &seq, event: .stopRequested)
        == .one(.wakeAndStop)
    )
    #expect(state == .stopped && state.isStopped && !state.isPollingFallbackActive)
    #expect(
      FileWatcherMachine.step(state: &state, sequence: &seq, event: .stopRequested) == .none
    )
    #expect(
      FileWatcherMachine.step(state: &state, sequence: &seq, event: .backendReady(.inotify))
        == .none
    )
    #expect(state == .stopped)
  }

  // MARK: - Real .deb DEFLATE Compression (D6)

  @Test("PureArchiveEncoder.encodeGzip compresses 16 KB tar archive by >50% and round-trips exact")
  func pureArchiveEncoderRealDeflateCompression() async throws {
    let repeatedBody = Array(
      String(repeating: "Serena Debian payload line 0123456789\n", count: 400).utf8
    )
    let tar = try PureArchiveEncoder.encodeTar([
      PureTarEntry(path: "./usr/", isDirectory: true),
      PureTarEntry(path: "./usr/share/", isDirectory: true),
      PureTarEntry(path: "./usr/share/demo.txt", data: repeatedBody),
    ])
    #expect(tar.count >= 16_384)

    let gz = PureArchiveEncoder.encodeGzip(tar)
    // RFC 1951 fixed-Huffman DEFLATE compresses this repetitive 16 KB tar archive by >50%.
    #expect(
      gz.count < tar.count / 2,
      "Expected >50% compression, got \(gz.count) bytes from \(tar.count) bytes"
    )
    // Verify RFC 1952 magic + deflate method byte.
    #expect(gz.count >= 20 && gz[0] == 0x1F && gz[1] == 0x8B && gz[2] == 0x08)

    // Wrap raw DEFLATE in a zlib header and trailer for the DeflateCodec.inflateZlib round-trip.
    let rawDeflate = Array(gz[10..<(gz.count - 8)])
    var zlibWrapped: [UInt8] = [0x78, 0x9C]
    zlibWrapped.append(contentsOf: rawDeflate)
    let adler = PNGCodec.adler32(tar)
    zlibWrapped.append(UInt8((adler >> 24) & 0xFF))
    zlibWrapped.append(UInt8((adler >> 16) & 0xFF))
    zlibWrapped.append(UInt8((adler >> 8) & 0xFF))
    zlibWrapped.append(UInt8(adler & 0xFF))
    let (inflated, inflatedAdler) = try DeflateCodec.inflateZlib(
      zlibWrapped, maxOutputSize: tar.count + 1_024
    )
    #expect(inflated == tar)
    #expect(inflatedAdler == adler)

    #if !os(Windows) && canImport(Subprocess)
      let dir = PackageFileSystem.joinPath(
        POSIXFileIO.temporaryDirectory,
        "serena-d6-gzip-\(UInt64.random(in: 100_000...999_999))"
      )
      try PackageFileSystem.createDirectory(at: dir)
      defer { try? PackageFileSystem.removeItemIfExists(at: dir) }

      let tarGzPath = PackageFileSystem.joinPath(dir, "data.tar.gz")
      let extractDir = PackageFileSystem.joinPath(dir, "out")
      try PackageFileSystem.createDirectory(at: extractDir)
      try POSIXFileIO.writeBytes(gz, to: tarGzPath)

      let res = try await Subprocess.run(
        .name("tar"),
        arguments: ["-xzf", tarGzPath, "-C", extractDir],
        output: .discarded,
        error: .string(limit: 4_096)
      )
      #expect(res.terminationStatus.isSuccess)
      let extracted = try POSIXFileIO.readBytes(
        at: PackageFileSystem.joinPath(extractDir, "usr/share/demo.txt")
      )
      #expect(extracted == repeatedBody)
    #endif
  }
}
