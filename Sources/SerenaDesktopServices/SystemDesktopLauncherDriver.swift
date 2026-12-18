internal import SerenaHostSPI

#if os(Linux)
  private import SerenaCore
  private import Subprocess
#endif

#if os(macOS)
  internal import SerenaMacShell
#endif

#if os(Windows)
  internal import WinSDK
#endif

/// Cross-platform OS workspace launcher backed by `NSWorkspace` on macOS, `Subprocess` `xdg-open`
/// on Linux, and `ShellExecuteW` on Windows.
@safe
final class SystemDesktopLauncherDriver: DesktopLauncherDriver, Sendable {
  private let policy: DesktopLauncherPolicy

  init(policy: DesktopLauncherPolicy = .init()) {
    self.policy = policy
  }

  /// Computes the parent directory of `path` used by Linux file-manager reveal fallback.
  static func parentDirectory(for path: String) -> String {
    var trimmed = path
    while trimmed.count > 1 && (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) {
      trimmed.removeLast()
    }
    guard let slash = trimmed.lastIndex(where: { $0 == "/" || $0 == "\\" }) else {
      return "."
    }
    if slash == trimmed.startIndex {
      return String(trimmed[...slash])
    }
    return String(trimmed[..<slash])
  }

  /// Builds safe argv array for Linux `xdg-open`, guarding leading-dash filenames.
  static func buildLinuxXDGOpenArguments(target: String) -> [String] {
    let safeTarget = target.hasPrefix("-") ? "./\(target)" : target
    return [safeTarget]
  }

  func openURLSynchronously(_ sanitizedURL: String) -> DesktopLaunchResult? {
    #if os(macOS)
      return MacDesktopLauncher.openURL(sanitizedURL, policy: policy)
        ? .launched : .failed("NSWorkspace failed to open URL")
    #elseif os(Windows)
      return Self.win32ShellExecute(verb: "open", file: sanitizedURL, parameters: nil)
    #else
      _ = sanitizedURL
      return nil
    #endif
  }

  func openURL(_ sanitizedURL: String) async -> DesktopLaunchResult {
    if let syncResult = openURLSynchronously(sanitizedURL) {
      return syncResult
    }
    #if os(Linux)
      return await Self.runLinuxXDGOpen(target: sanitizedURL)
    #else
      return .unavailable("OS URL launching is unavailable on this platform")
    #endif
  }

  func openPath(_ path: String) async -> DesktopLaunchResult {
    #if os(macOS)
      return MacDesktopLauncher.openPath(path)
        ? .launched : .failed("NSWorkspace failed to open path")
    #elseif os(Linux)
      return await Self.runLinuxXDGOpen(target: path)
    #elseif os(Windows)
      return Self.win32ShellExecute(verb: "open", file: path, parameters: nil)
    #else
      _ = path
      return .unavailable("OS path launching is unavailable on this platform")
    #endif
  }

  func revealInFileManager(_ path: String) async -> DesktopLaunchResult {
    #if os(macOS)
      return MacDesktopLauncher.revealPath(path)
        ? .launched : .failed("NSWorkspace failed to reveal path")
    #elseif os(Linux)
      let dir = Self.parentDirectory(for: path)
      return await Self.runLinuxXDGOpen(target: dir)
    #elseif os(Windows)
      let escaped = path.replacingOccurrencesOfQuote()
      return Self.win32ShellExecute(
        verb: "open", file: "explorer.exe", parameters: "/select,\"\(escaped)\""
      )
    #else
      _ = path
      return .unavailable("File manager reveal is unavailable on this platform")
    #endif
  }

  #if os(Linux)
    private static func runLinuxXDGOpen(target: String) async -> DesktopLaunchResult {
      do {
        let result = try await Subprocess.run(
          Executable.name("xdg-open"),
          arguments: Arguments(buildLinuxXDGOpenArguments(target: target)),
          output: .discarded,
          error: .string(limit: 16_384)
        )
        return result.terminationStatus.isSuccess
          ? .launched : .failed(result.standardError.trimmingASCIIWhitespace())
      } catch {
        return .unavailable("xdg-open unavailable: \(error)")
      }
    }
  #endif

  #if os(Windows)
    private static func win32ShellExecute(
      verb: String,
      file: String,
      parameters: String?
    ) -> DesktopLaunchResult {
      let verbU16 = Array(verb.utf16) + [0]
      let fileU16 = Array(file.utf16) + [0]
      let paramsU16 = parameters.map { Array($0.utf16) + [0] }
      let rc: Int = verbU16.withUnsafeBufferPointer { vBuf in
        fileU16.withUnsafeBufferPointer { fBuf in
          if let paramsU16 {
            return paramsU16.withUnsafeBufferPointer { pBuf in
              let h = unsafe ShellExecuteW(
                nil, vBuf.baseAddress, fBuf.baseAddress, pBuf.baseAddress, nil, SW_SHOWNORMAL
              )
              return Int(bitPattern: h)
            }
          }
          let h = unsafe ShellExecuteW(
            nil, vBuf.baseAddress, fBuf.baseAddress, nil, nil, SW_SHOWNORMAL
          )
          return Int(bitPattern: h)
        }
      }
      return rc > 32 ? .launched : .failed("ShellExecuteW returned code \(rc)")
    }
  #endif
}

extension String {
  fileprivate func replacingOccurrencesOfQuote() -> String {
    var out = ""
    out.reserveCapacity(utf8.count)
    for ch in self where ch != "\"" {
      out.append(ch)
    }
    return out
  }
}
