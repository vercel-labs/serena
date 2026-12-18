import SerenaAppTooling
import SerenaRender
import Testing

// Match the desktop Subprocess dependency of SerenaAppTooling.
#if !os(macOS) && !os(Linux) && !os(Windows)
  // The cooperative WASI executor sleeps through pending timer deadlines (swiftlang/swift#92461).
  @Suite("SerenaAppTooling video recording")
  struct VideoRecorderTests {
    @Test("VideoRecorder reports unsupported launches after validating inputs")
    func unsupportedLaunch() async {
      let recorder = VideoRecorder()
      #expect(!(await recorder.isFFmpegAvailable()))
      await #expect(throws: VideoRecorderError.emptyFrames) {
        try await recorder.encode(frames: [], outputPath: "unused.mp4")
      }
      let frame = RGBA8Framebuffer(width: 2, height: 2, clear: .white)
      await #expect(
        throws: VideoRecorderError.launchFailed("Subprocess unavailable on this platform")
      ) {
        try await recorder.encode(frames: [frame], outputPath: "unused.mp4")
      }
    }
  }
#else
  import SerenaCore

  #if canImport(FoundationEssentials)
    import FoundationEssentials
  #else
    import Foundation
  #endif

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif

  private func temporaryPath(_ name: String, ext: String) -> String {
    let base = POSIXFileIO.temporaryDirectory
    return "\(base)/serena-\(name)-\(UUID().uuidString).\(ext)"
  }

  private struct EncoderFixture {
    #if os(Windows)
      let path = temporaryPath("encoder", ext: "cmd")
    #else
      let path = temporaryPath("encoder", ext: "sh")
    #endif

    var marker: String { path + ".raw" }
    var recorder: VideoRecorder { VideoRecorder(executablePath: path) }

    func install(unix: String, windows: String) throws {
      #if os(Windows)
        try POSIXFileIO.writeUTF8("@echo off\r\n\(windows)\r\n", to: path)
      #else
        try POSIXFileIO.writeUTF8("#!/bin/sh\n\(unix)\n", to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
      #endif
    }

    func cleanUp() {
      POSIXFileIO.removeIfExists(at: path)
      POSIXFileIO.removeIfExists(at: marker)
    }
  }

  @Suite("SerenaAppTooling video recording", .timeLimit(.minutes(1)))
  struct VideoRecorderTests {
    private var frames: [RGBA8Framebuffer] {
      let frame = RGBA8Framebuffer(width: 256, height: 256, clear: .white)
      var frames = Array(repeating: frame, count: 8)
      for index in frames.indices { frames[index].bytes[0] = UInt8(index) }
      return frames
    }

    @Test("Drains oversized stderr while streaming every frame in order and closing stdin")
    func stderrBackpressure() async throws {
      let fixture = EncoderFixture()
      defer { fixture.cleanUp() }
      try fixture.install(
        unix: """
          printf 'synthetic-stderr-boom' >&2
          dd if=/dev/zero bs=65536 count=16 >&2 2>/dev/null
          cat > "$0.raw"
          exit 7
          """,
        windows: """
          echo synthetic-stderr-boom 1>&2
          for /l %%i in (1,1,16384) do echo abcdefghijklmnopqrstuvwxyz 1>&2
          set "RAW=%~f0.raw"
          powershell -NoProfile -NonInteractive -Command \
          "[Console]::OpenStandardInput().CopyTo([IO.File]::Create($env:RAW))"
          exit /b 7
          """
      )
      let input = frames
      do {
        try await fixture.recorder.encode(frames: input, outputPath: "unused.mp4")
        Issue.record("Unexpected success")
      } catch {
        guard case .encodingFailed(let status, let stderr) = error else {
          Issue.record("Unexpected error: \(error)")
          return
        }
        #expect(status == "exited(7)")
        #expect(stderr.hasPrefix("synthetic-stderr-boom"))
        #expect(stderr.utf8.count <= VideoRecorder.maxStderrBytes)
        #expect(stderr.utf8.count >= VideoRecorder.maxStderrBytes - 3)
      }
      let captured = try POSIXFileIO.readBytes(at: fixture.marker)
      #expect(captured.elementsEqual(input.map(\.bytes).joined()))
    }

    @Test("A successful child exit before consuming stdin still reports the write failure")
    func earlyExit() async throws {
      let fixture = EncoderFixture()
      defer { fixture.cleanUp() }
      try fixture.install(unix: "exec 0<&-\nexit 0", windows: "exit /b 0")
      do {
        try await fixture.recorder.encode(frames: frames, outputPath: "unused.mp4")
        Issue.record("Expected early stdin close")
      } catch {
        guard case .encodingFailed(let status, let stderr) = error else {
          Issue.record("Unexpected error: \(error)")
          return
        }
        #expect(status == "exited(0)")
        #expect(stderr.contains("stdin write"))
      }
    }

    #if !os(Windows)
      @Test("An exited encoder's descendant holding stdin cannot block the writer")
      func inheritedInput() async throws {
        let fixture = EncoderFixture()
        defer { fixture.cleanUp() }
        try fixture.install(
          unix: """
            exec 3<&0
            sleep 6 <&3 2>/dev/null &
            echo 'encoder failed' >&2
            exit 7
            """,
          windows: ""
        )
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(
          throws: VideoRecorderError.encodingFailed(status: "exited(7)", stderr: "encoder failed")
        ) {
          try await fixture.recorder.encode(frames: frames, outputPath: "unused.mp4")
        }
        #expect(start.duration(to: clock.now) < .seconds(3))
      }

      @Test("A live encoder may close stderr before reading frames")
      func earlyStderrEOF() async throws {
        let fixture = EncoderFixture()
        defer { fixture.cleanUp() }
        try fixture.install(unix: "exec 2>&-\nsleep 0.1\ncat > \"$0.raw\"", windows: "")
        let input = frames
        try await fixture.recorder.encode(frames: input, outputPath: "unused.mp4")
        let captured = try POSIXFileIO.readBytes(at: fixture.marker)
        #expect(captured.elementsEqual(input.map(\.bytes).joined()))
      }
    #endif

    @Test("Cancellation unblocks a full input stream and reaps the running encoder")
    func cancelBlockedWriter() async throws {
      let fixture = EncoderFixture()
      defer { fixture.cleanUp() }
      try fixture.install(
        unix: "echo $$ > \"$0.raw\"\nexec sleep 30",
        windows: "echo started > \"%~f0.raw\"\r\n:wait\r\ngoto wait"
      )
      let task = Task {
        try await fixture.recorder.encode(frames: frames, outputPath: "unused.mp4")
      }
      defer { task.cancel() }
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(5)
      while !POSIXFileIO.fileExists(at: fixture.marker), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(POSIXFileIO.fileExists(at: fixture.marker))
      let started = clock.now
      task.cancel()
      do {
        try await task.value
        Issue.record("Expected cancellation")
      } catch let error as VideoRecorderError {
        guard case .encodingFailed(let status, _) = error else {
          Issue.record("Unexpected error: \(error)")
          return
        }
        #expect(status == "cancelled")
      }
      #expect(started.duration(to: clock.now) < .seconds(3))
      #if !os(Windows)
        let value = try POSIXFileIO.readUTF8(at: fixture.marker).trimmingASCIIWhitespace()
        let pid = try #require(Int32(value))
        let result = kill(pid, 0)
        let code = errno
        #expect(result == -1 && code == ESRCH)
      #endif
    }

    @Test("A missing executable path is rejected before launch")
    func missingPath() async {
      let missing = EncoderFixture()
      await #expect(throws: VideoRecorderError.ffmpegNotFound(executable: missing.path)) {
        try await missing.recorder.encode(frames: frames, outputPath: "unused.mp4")
      }
      #expect(!(await VideoRecorder(executablePath: missing.path + "\0bad").isFFmpegAvailable()))
    }

    @Test("VideoRecorder encodes real MP4 via ffmpeg and reports missing ffmpeg cleanly")
    func videoRecorderFFmpegIntegrationAndErrorHandling() async throws {
      let frames: [RGBA8Framebuffer] = [
        RGBA8Framebuffer(width: 64, height: 48, clear: RGBA8Pixel(r: 220, g: 60, b: 60, a: 255)),
        RGBA8Framebuffer(width: 64, height: 48, clear: RGBA8Pixel(r: 60, g: 200, b: 80, a: 255)),
        RGBA8Framebuffer(width: 64, height: 48, clear: RGBA8Pixel(r: 60, g: 120, b: 230, a: 255)),
        RGBA8Framebuffer(width: 64, height: 48, clear: RGBA8Pixel(r: 240, g: 200, b: 40, a: 255)),
      ]

      let missingRecorder = VideoRecorder(executableName: "serena-definitely-missing-ffmpeg-bin")
      #expect(!(await missingRecorder.isFFmpegAvailable()))
      let unusedPath = temporaryPath("missing", ext: "mp4")
      do {
        try await missingRecorder.encode(frames: frames, fps: 24.0, outputPath: unusedPath)
        Issue.record("Expected VideoRecorderError.ffmpegNotFound")
      } catch {
        #expect(error == .ffmpegNotFound(executable: "serena-definitely-missing-ffmpeg-bin"))
      }

      let recorder = VideoRecorder()
      let available = await recorder.isFFmpegAvailable()
      if available {
        let mp4Path = temporaryPath("video", ext: "mp4")
        defer { POSIXFileIO.removeIfExists(at: mp4Path) }

        try await recorder.encode(frames: frames, fps: 24.0, outputPath: mp4Path)
        #expect(POSIXFileIO.fileExists(at: mp4Path))
        let mp4Bytes = try POSIXFileIO.readBytes(at: mp4Path)
        #expect(mp4Bytes.count > 64)
        #expect(mp4Bytes.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8))
      } else {
        let mp4Path = temporaryPath("noffmpeg", ext: "mp4")
        do {
          try await recorder.encode(frames: frames, fps: 24.0, outputPath: mp4Path)
          Issue.record("Expected ffmpegNotFound when ffmpeg is absent")
        } catch {
          #expect(error == .ffmpegNotFound(executable: "ffmpeg"))
        }
      }
    }
  }
#endif

extension VideoRecorderTests {
  @Test("VideoRecorder formats ffmpeg arguments for MP4, WebM, and odd viewport dimensions")
  func videoRecorderArgumentGeneration() {
    let mp4Args = VideoRecorder.buildFFmpegArguments(
      width: 320,
      height: 240,
      fps: 60.0,
      outputPath: "/tmp/demo.mp4"
    )
    #expect(mp4Args.contains("rawvideo"))
    #expect(mp4Args.contains("rgba"))
    #expect(mp4Args.contains("320x240"))
    #expect(mp4Args.contains("libx264"))
    #expect(mp4Args.contains("yuv420p"))
    #expect(!mp4Args.contains("-vf"))

    let oddWebmArgs = VideoRecorder.buildFFmpegArguments(
      width: 321,
      height: 241,
      fps: 30.0,
      outputPath: "/tmp/demo.webm"
    )
    #expect(oddWebmArgs.contains("-vf"))
    #expect(oddWebmArgs.contains("pad=ceil(iw/2)*2:ceil(ih/2)*2"))
    #expect(oddWebmArgs.contains("libvpx-vp9"))
  }
}
