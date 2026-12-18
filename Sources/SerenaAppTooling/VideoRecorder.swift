private import SerenaCore
public import SerenaRender

#if canImport(Subprocess)
  private import Subprocess
  #if canImport(System)
    private import System
  #else
    private import SystemPackage
  #endif
#endif

/// Errors thrown by `VideoRecorder` when validating inputs, locating `ffmpeg`, or encoding video.
public enum VideoRecorderError: Error, Sendable, Equatable, CustomStringConvertible {
  case emptyFrames
  case invalidDimensions(width: Int, height: Int)
  case mismatchedFrameDimensions(
    expectedWidth: Int,
    expectedHeight: Int,
    actualWidth: Int,
    actualHeight: Int,
    frameIndex: Int
  )
  case invalidFrameRate(Double)
  case emptyOutputPath
  case invalidOutputPath(String)
  case ffmpegNotFound(executable: String)
  case encodingFailed(status: String, stderr: String)
  case launchFailed(String)

  public var description: String {
    switch self {
    case .emptyFrames:
      return "Video encoding requires at least one framebuffer"
    case .invalidDimensions(let width, let height):
      return "Video dimensions must be positive (got \(width)x\(height))"
    case .mismatchedFrameDimensions(let expW, let expH, let actW, let actH, let index):
      return "Frame \(index) has dimensions \(actW)x\(actH), expected \(expW)x\(expH)"
    case .invalidFrameRate(let fps):
      return "Frame rate must be finite and greater than zero (got \(fps))"
    case .emptyOutputPath:
      return "Output video path must not be empty"
    case .invalidOutputPath(let path):
      return "Output video path '\(path)' contains an embedded NUL byte"
    case .ffmpegNotFound(let executable):
      return "Executable '\(executable)' was not found on PATH"
    case .encodingFailed(let status, let stderr):
      let detail = stderr.isEmpty ? "no stderr output" : stderr
      return "ffmpeg encoding failed (\(status)): \(detail)"
    case .launchFailed(let message):
      return "Failed to launch ffmpeg subprocess: \(message)"
    }
  }
}

/// Streams raw RGBA8 framebuffers to `ffmpeg` for `.mp4`, `.mov`, or `.webm` recordings.
public struct VideoRecorder: Sendable {
  /// Maximum stderr bytes collected from `ffmpeg` for diagnostic messages.
  package static let maxStderrBytes = 65_536

  private let executable: String
  private let searchPath: Bool

  /// Creates a recorder resolving `executableName` on the inherited `PATH`.
  public init(executableName: String = "ffmpeg") {
    executable = executableName
    searchPath = !executableName.contains("/") && !executableName.contains("\\")
  }

  /// Creates a recorder targeting an explicit executable file path.
  public init(executablePath: String) {
    executable = executablePath
    searchPath = false
  }

  /// Returns `true` when `executableName` resolves to an existing executable file on `PATH`.
  public static func isFFmpegAvailable(executableName: String = "ffmpeg") async -> Bool {
    await Self(executableName: executableName).isFFmpegAvailable()
  }

  /// Resolves the configured `ffmpeg` binary on `PATH` or direct path and checks executability.
  public func isFFmpegAvailable() async -> Bool {
    await resolveExecutable() != nil
  }

  #if canImport(Subprocess)
    private func resolveExecutable() async -> Executable? {
      guard POSIXFileIO.isValidPath(executable) else { return nil }
      let path: FilePath
      if searchPath {
        guard
          let found = try? await Executable.name(executable).resolveExecutablePath(in: .inherit)
        else { return nil }
        path = found
      } else {
        path = FilePath(executable)
      }
      return POSIXFileIO.isExecutableFile(at: path.string) ? .path(path) : nil
    }
  #else
    private func resolveExecutable() async -> String? {
      nil
    }
  #endif

  /// Normalizes `outputPath` with an explicit `file:` protocol prefix so leading `-` flags or
  /// protocol schemes like `http://` cannot trigger `ffmpeg` option or network protocol injection.
  package static func safeFFmpegOutputTarget(_ outputPath: String) -> String {
    "file:\(outputPath)"
  }

  /// Builds the exact `ffmpeg` CLI arguments for streaming raw RGBA8 frames into `outputPath`.
  package static func buildFFmpegArguments(
    width: Int,
    height: Int,
    fps: Double,
    outputPath: String
  ) -> [String] {
    var args: [String] = [
      "-y", "-hide_banner", "-loglevel", "error",
      "-protocol_whitelist", "file,pipe",
      "-f", "rawvideo", "-pix_fmt", "rgba",
      "-s", "\(width)x\(height)", "-r", Self.formatFrameRate(fps),
      "-i", "pipe:0",
    ]
    if width % 2 != 0 || height % 2 != 0 {
      args.append(contentsOf: ["-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2"])
    }
    if Self.isWebMPath(outputPath) {
      args.append(contentsOf: [
        "-c:v", "libvpx-vp9", "-pix_fmt", "yuv420p", "-b:v", "0", "-crf", "30",
      ])
    } else {
      args.append(contentsOf: [
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
      ])
    }
    args.append(Self.safeFFmpegOutputTarget(outputPath))
    return args
  }

  /// Encodes an array of uniform-dimension `RGBA8Framebuffer` values into `outputPath`.
  public func encode(
    frames: [RGBA8Framebuffer],
    fps: Double = 60.0,
    outputPath: String
  ) async throws(VideoRecorderError) {
    let (width, height) = try Self.validateInputs(frames: frames, fps: fps, outputPath: outputPath)
    guard !Task.isCancelled else { throw Self.cancelled }
    #if canImport(Subprocess)
      guard let resolved = await resolveExecutable() else {
        throw .ffmpegNotFound(executable: executable)
      }
      let args = Self.buildFFmpegArguments(
        width: width, height: height, fps: fps, outputPath: outputPath
      )
      do {
        try Task.checkCancellation()
        try await Self.stream(frames: frames, to: resolved, arguments: Arguments(args))
      } catch {
        if Task.isCancelled { throw Self.cancelled }
        throw error as? VideoRecorderError ?? .launchFailed(String(describing: error))
      }
    #else
      _ = (width, height)
      throw .launchFailed("Subprocess unavailable on this platform")
    #endif
  }

  private static let cancelled = VideoRecorderError.encodingFailed(
    status: "cancelled", stderr: "Task was cancelled"
  )

  private static func validateInputs(
    frames: [RGBA8Framebuffer],
    fps: Double,
    outputPath: String
  ) throws(VideoRecorderError) -> (width: Int, height: Int) {
    guard let first = frames.first else { throw .emptyFrames }
    let width = first.width
    let height = first.height
    guard width > 0 && height > 0 else {
      throw .invalidDimensions(width: width, height: height)
    }
    guard fps.isFinite && fps > 0.0 else { throw .invalidFrameRate(fps) }
    guard !outputPath.isEmpty else { throw .emptyOutputPath }
    guard !outputPath.utf8.contains(0) else { throw .invalidOutputPath(outputPath) }
    for (index, frame) in frames.enumerated() where frame.width != width || frame.height != height {
      throw .mismatchedFrameDimensions(
        expectedWidth: width, expectedHeight: height,
        actualWidth: frame.width, actualHeight: frame.height, frameIndex: index
      )
    }
    return (width, height)
  }

  #if canImport(Subprocess)
    @concurrent
    private static func stream(
      frames: [RGBA8Framebuffer], to executable: Executable, arguments: Arguments
    ) async throws {
      #if os(Windows)
        let input = CustomWriteInput.inputWriter
      #else
        let (reader, writer) = try VideoFrameWriter.makePair()
        var pendingReader: FileDescriptor? = reader
        defer { try? pendingReader?.close() }
        let input = FileDescriptorInput.fileDescriptor(reader, closeAfterSpawningProcess: false)
        async let writing = writer.write(frames)
      #endif
      let result = try await Subprocess.run(
        executable, arguments: arguments, input: input, output: .discarded, error: .sequence
      ) { child in
        #if os(Windows)
          async let writing = write(frames, to: child.standardInputWriter)
          let stderr = try await drain(child.standardError)
          return await (stderr, writing)
        #else
          try pendingReader.take()?.close()
          return try await drain(child.standardError)
        #endif
      }
      #if os(Windows)
        let (stderr, writeError) = result.closureResult
      #else
        // Only run's return proves the child exited. A live encoder may close stderr before
        // reading stdin; a dead one's descendants may still hold stdin open without reading.
        writer.finish()
        let stderr = result.closureResult
        let writeError = await writing
      #endif
      try Task.checkCancellation()
      let status = result.terminationStatus
      guard status.isSuccess else {
        throw VideoRecorderError.encodingFailed(status: status.description, stderr: stderr)
      }
      if let writeError {
        let detail = stderr.isEmpty ? writeError : "\(writeError); \(stderr)"
        throw VideoRecorderError.encodingFailed(
          status: status.description, stderr: bounded(detail)
        )
      }
    }

    private static func drain(_ stream: SubprocessOutputSequence) async throws -> String {
      var bytes: [UInt8] = []
      for try await chunk in stream {
        try Task.checkCancellation()
        // Keep draining to EOF after the diagnostic prefix fills, or ffmpeg can stall on stderr.
        let count = min(chunk.count, maxStderrBytes - bytes.count)
        for index in 0..<count { bytes.append(chunk.bytes[index]) }
      }
      return bounded(String(decoding: bytes, as: UTF8.self).trimmingASCIIWhitespace())
    }

    private static func bounded(_ message: String) -> String {
      // Decoding malformed UTF-8 can expand a single byte to a three-byte replacement character.
      guard message.utf8.count > maxStderrBytes else { return message }
      return String(decoding: message.utf8.prefix(maxStderrBytes - 3), as: UTF8.self)
    }

    #if os(Windows)
      private static func write(
        _ frames: [RGBA8Framebuffer], to writer: StandardInputWriter
      ) async -> String? {
        do {
          for frame in frames {
            try Task.checkCancellation()
            guard try await writer.write(frame.bytes) == frame.bytes.count else {
              try await writer.finish()
              return "stdin write incomplete"
            }
          }
          try await writer.finish()
          return nil
        } catch {
          try? await writer.finish()
          return "stdin write failed: \(error)"
        }
      }
    #endif
  #endif

  private static func isWebMPath(_ path: String) -> Bool {
    path.lowercased().hasSuffix(".webm")
  }

  private static func formatFrameRate(_ fps: Double) -> String {
    let rounded = fps.rounded()
    if abs(fps - rounded) < 1e-6 && rounded >= 1.0 && rounded <= 10_000.0 {
      return String(Int(rounded))
    }
    return String(fps)
  }
}
