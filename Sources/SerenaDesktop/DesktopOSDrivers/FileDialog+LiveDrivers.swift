private import SerenaCore
package import SerenaHostSPI

#if canImport(Subprocess)
  private import Subprocess
#endif

#if os(macOS)
  internal import SerenaMacShell
#endif

#if os(Windows)
  internal import WinSDK
#endif

/// Factory creating the default platform-appropriate `FileDialogDriver`.
package enum FileDialogDriverFactory {
  package static func makeDefault() -> any FileDialogDriver {
    #if os(macOS)
      return MacFileDialogDriver()
    #elseif os(Linux)
      return LinuxFileDialogDriver()
    #elseif os(Windows)
      return Win32FileDialogDriver()
    #else
      return UnsupportedFileDialogDriver()
    #endif
  }
}

/// Linux desktop file dialog driver using `Subprocess` to invoke `zenity` or `kdialog` directly
/// with argv arrays (zero shell invocation / zero shell injection).
package final class LinuxFileDialogDriver: FileDialogDriver, Sendable {
  package static let maxOutputBytes: Int = 1_048_576
  package static let zenityPathSeparator: String = "\u{1F}"

  package init() {}

  package func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult {
    if await Self.isToolAvailable("zenity") {
      let args = Self.buildZenityOpenArguments(spec)
      let sep = spec.allowsMultipleSelection ? Self.zenityPathSeparator : nil
      return await Self.runTool("zenity", arguments: args, separator: sep)
    }
    if await Self.isToolAvailable("kdialog") {
      let args = Self.buildKDialogOpenArguments(spec)
      let sep = (spec.allowsMultipleSelection && spec.canChooseFiles) ? "\n" : nil
      return await Self.runTool("kdialog", arguments: args, separator: sep)
    }
    return .unavailable("Neither zenity nor kdialog is installed on PATH")
  }

  package func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult {
    if await Self.isToolAvailable("zenity") {
      let args = Self.buildZenitySaveArguments(spec)
      return await Self.runTool("zenity", arguments: args, separator: nil)
    }
    if await Self.isToolAvailable("kdialog") {
      let args = Self.buildKDialogSaveArguments(spec)
      return await Self.runTool("kdialog", arguments: args, separator: nil)
    }
    return .unavailable("Neither zenity nor kdialog is installed on PATH")
  }

  /// Builds argv arguments for `zenity --file-selection` open dialogs without shell expansion.
  package static func buildZenityOpenArguments(_ spec: OpenDialogSpec) -> [String] {
    var args = ["--file-selection"]
    if let title = sanitizeCLIArg(spec.title) {
      args.append("--title=\(title)")
    }
    if spec.canChooseDirectories && !spec.canChooseFiles {
      args.append("--directory")
    }
    if spec.allowsMultipleSelection {
      args.append("--multiple")
      args.append("--separator=\(zenityPathSeparator)")
    }
    if let dir = sanitizePath(spec.defaultDirectory) {
      let withSlash = dir.hasSuffix("/") ? dir : dir + "/"
      args.append("--filename=\(withSlash)")
    }
    appendZenityFilters(spec.filters, to: &args)
    return args
  }

  /// Builds argv arguments for `zenity --file-selection --save` dialogs.
  package static func buildZenitySaveArguments(_ spec: SaveDialogSpec) -> [String] {
    var args = ["--file-selection", "--save", "--confirm-overwrite"]
    if let title = sanitizeCLIArg(spec.title) {
      args.append("--title=\(title)")
    }
    if let initial = composeDefaultPath(
      directory: spec.defaultDirectory, filename: spec.defaultFilename
    ) {
      args.append("--filename=\(initial)")
    }
    appendZenityFilters(spec.filters, to: &args)
    return args
  }

  /// Builds argv arguments for `kdialog` open dialogs with `--` option termination.
  package static func buildKDialogOpenArguments(_ spec: OpenDialogSpec) -> [String] {
    var args: [String] = []
    if let title = sanitizeCLIArg(spec.title) {
      args.append("--title")
      args.append(title)
    }
    if spec.canChooseDirectories && !spec.canChooseFiles {
      args.append("--getexistingdirectory")
    } else {
      args.append("--getopenfilename")
      if spec.allowsMultipleSelection {
        args.append("--multiple")
        args.append("--separate-output")
      }
    }
    args.append("--")
    args.append(sanitizePath(spec.defaultDirectory) ?? ".")
    if spec.canChooseFiles {
      let filterSpec = buildKDialogFilter(spec.filters)
      if !filterSpec.isEmpty { args.append(filterSpec) }
    }
    return args
  }

  /// Builds argv arguments for `kdialog --getsavefilename` dialogs with `--` option termination.
  package static func buildKDialogSaveArguments(_ spec: SaveDialogSpec) -> [String] {
    var args: [String] = []
    if let title = sanitizeCLIArg(spec.title) {
      args.append("--title")
      args.append(title)
    }
    args.append("--getsavefilename")
    args.append("--")
    args.append(
      composeDefaultPath(directory: spec.defaultDirectory, filename: spec.defaultFilename) ?? "."
    )
    let filterSpec = buildKDialogFilter(spec.filters)
    if !filterSpec.isEmpty { args.append(filterSpec) }
    return args
  }

  /// Parses stdout emitted by `zenity` or `kdialog` into selected path strings.
  /// Pass `nil` for `separator` on single-selection dialogs so embedded newlines stay intact.
  package static func parseSelectedPaths(_ stdout: String, separator: String?) -> [String] {
    guard !stdout.utf8.contains(0) else { return [] }
    var trimmed = stdout
    if trimmed.last == "\n" { trimmed.removeLast() }
    guard !trimmed.isEmpty else { return [] }
    guard let sepChar = separator?.first else {
      return trimmed.trimmingASCIIWhitespace().isEmpty ? [] : [trimmed]
    }
    let parts = trimmed.split(separator: sepChar, omittingEmptySubsequences: false).map(String.init)
    return parts.allSatisfy({ !$0.trimmingASCIIWhitespace().isEmpty }) ? parts : []
  }

  /// Classifies a Linux dialog tool outcome, distinguishing explicit cancel from crash or failure.
  package static func classifyToolResult(
    tool: String, exitCode: Int32?, signal: Int32?, stdout: String, stderr: String,
    separator: String?
  ) -> FileDialogResult {
    let detail = sanitizeErrorDetail(stderr)
    let suffix = detail.isEmpty ? "" : ": \(detail)"
    if let signal { return .unavailable("\(tool) terminated by signal \(signal)\(suffix)") }
    switch exitCode {
    case 0:
      let paths = parseSelectedPaths(stdout, separator: separator)
      return paths.isEmpty
        ? .unavailable("\(tool) returned empty or malformed output\(suffix)") : .selected(paths)
    case 1:
      let benign = stdout.trimmingASCIIWhitespace().isEmpty && isBenignExitOneStderr(stderr)
      return benign ? .cancelled : .unavailable("\(tool) failed (exit code 1)\(suffix)")
    default:
      return .unavailable("\(tool) failed (exit code \(exitCode ?? -1))\(suffix)")
    }
  }

  /// Strips ANSI CSI escapes and control characters, collapses whitespace, and bounds error detail.
  package static func sanitizeErrorDetail(_ raw: String, maxLength: Int = 200) -> String {
    var scalars = String.UnicodeScalarView()
    var esc: UInt8 = 0
    for s in raw.unicodeScalars {
      if esc == 1 {
        esc = s.value == 0x5B ? 2 : 0
      } else if esc == 2 {
        if (0x40...0x7E).contains(s.value) { esc = 0 }
      } else if s.value == 0x1B || s.value == 0x9B {
        esc = s.value == 0x1B ? 1 : 2
      } else if s == "\n" || s == "\r" || s == "\t" {
        scalars.append(" ")
      } else if s.value >= 0x20 && (s.value < 0x7F || s.value > 0x9F) {
        scalars.append(s)
      }
    }
    let text = String(scalars).split(separator: " ").joined(separator: " ")
    guard text.count > maxLength else { return text }
    return String(text.prefix(max(0, maxLength - 3))).trimmingASCIIWhitespace() + "..."
  }

  private static func isBenignExitOneStderr(_ stderr: String) -> Bool {
    let allowed = ["gtk-message:", "qstandardpaths:"]
    return stderr.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).allSatisfy { line in
      let clean = sanitizeErrorDetail(String(line)).lowercasedASCII()
      return clean.isEmpty || allowed.contains { clean.hasPrefix($0) }
    }
  }

  private static func appendZenityFilters(_ filters: [FileDialogFilter], to args: inout [String]) {
    for filter in filters where !filter.extensions.isEmpty {
      let globs = filter.extensions.map { "*.\($0)" }.joined(separator: " ")
      let safeName = String(filter.name.filter { $0 != "|" }).trimmingASCIIWhitespace()
      let label = safeName.isEmpty ? globs : safeName
      args.append("--file-filter=\(label) | \(globs)")
    }
  }

  private static func buildKDialogFilter(_ filters: [FileDialogFilter]) -> String {
    let clauses: [String] = filters.compactMap { filter in
      guard !filter.extensions.isEmpty else { return nil }
      let globs = filter.extensions.map { "*.\($0)" }.joined(separator: " ")
      let label = filter.name.isEmpty ? "Files" : filter.name
      return "\(label) (\(globs))"
    }
    return clauses.joined(separator: "\n")
  }

  private static func sanitizeCLIArg(_ value: String?) -> String? {
    guard let value else { return nil }
    let cleaned = value.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
    let str = String(String.UnicodeScalarView(cleaned)).trimmingASCIIWhitespace()
    return str.isEmpty ? nil : str
  }

  private static func sanitizePath(_ value: String?) -> String? {
    guard let value, !value.isEmpty, !value.utf8.contains(0) else { return nil }
    return value
  }

  private static func composeDefaultPath(directory: String?, filename: String?) -> String? {
    let cleanDir = sanitizePath(directory)
    let cleanName = sanitizeCLIArg(filename).flatMap { name in
      (!name.contains("/") && !name.contains("\\")) ? name : nil
    }
    switch (cleanDir, cleanName) {
    case (let dir?, let name?):
      return dir.hasSuffix("/") ? (dir + name) : "\(dir)/\(name)"
    case (let dir?, nil):
      return dir.hasSuffix("/") ? dir : (dir + "/")
    case (nil, let name?):
      return name
    case (nil, nil):
      return nil
    }
  }

  private static func isToolAvailable(_ name: String) async -> Bool {
    #if canImport(Subprocess)
      (try? await Executable.name(name).resolveExecutablePath(in: .inherit)) != nil
    #else
      _ = name
      return false
    #endif
  }

  private static func runTool(
    _ tool: String,
    arguments: [String],
    separator: String?
  ) async -> FileDialogResult {
    #if canImport(Subprocess)
      do {
        let result = try await Subprocess.run(
          Executable.name(tool),
          arguments: Arguments(arguments),
          output: .bytes(limit: maxOutputBytes),
          error: .string(limit: 65_536)
        )
        var exitCode: Int32?
        var signal: Int32?
        switch result.terminationStatus {
        case .exited(let code): exitCode = Int32(truncatingIfNeeded: code)
        #if !os(Windows)
          case .signaled(let sig): signal = Int32(sig)
        #endif
        }
        let stdout: String
        if signal != nil {
          stdout = ""
        } else if let valid = String(validating: result.standardOutput, as: UTF8.self) {
          stdout = valid
        } else {
          return .unavailable("\(tool) returned invalid UTF-8 output")
        }
        return classifyToolResult(
          tool: tool, exitCode: exitCode, signal: signal, stdout: stdout,
          stderr: result.standardError, separator: separator
        )
      } catch {
        let detail = sanitizeErrorDetail("\(error)")
        return .unavailable("Failed to launch \(tool)\(detail.isEmpty ? "" : ": \(detail)")")
      }
    #else
      _ = (arguments, separator)
      return .unavailable("\(tool) is unavailable on this platform")
    #endif
  }
}

/// Windows native `GetOpenFileNameW` / `GetSaveFileNameW` driver.
@safe
package final class Win32FileDialogDriver: FileDialogDriver, Sendable {
  package init() {}

  /// Builds a double-NUL-terminated UTF-16 filter sequence for `OPENFILENAMEW.lpstrFilter`.
  package static func buildWin32FilterUTF16(_ filters: [FileDialogFilter]) -> [UInt16] {
    var units: [UInt16] = []
    for filter in filters where !filter.extensions.isEmpty {
      let pattern = filter.extensions.map { "*.\($0)" }.joined(separator: ";")
      let label = filter.name.isEmpty ? pattern : "\(filter.name) (\(pattern))"
      units.append(contentsOf: label.utf16)
      units.append(0)
      units.append(contentsOf: pattern.utf16)
      units.append(0)
    }
    if units.isEmpty {
      units.append(contentsOf: "All Files (*.*)".utf16)
      units.append(0)
      units.append(contentsOf: "*.*".utf16)
      units.append(0)
    }
    units.append(0)
    return units
  }

  package func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult {
    #if os(Windows)
      return Self.runWin32Dialog(
        isSave: false,
        title: spec.title,
        defaultDirectory: spec.defaultDirectory,
        defaultFilename: nil,
        filters: spec.filters,
        allowMulti: spec.allowsMultipleSelection
      )
    #else
      _ = spec
      return .unavailable("Win32 file dialogs are unavailable on this platform")
    #endif
  }

  package func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult {
    #if os(Windows)
      return Self.runWin32Dialog(
        isSave: true,
        title: spec.title,
        defaultDirectory: spec.defaultDirectory,
        defaultFilename: spec.defaultFilename,
        filters: spec.filters,
        allowMulti: false
      )
    #else
      _ = spec
      return .unavailable("Win32 file dialogs are unavailable on this platform")
    #endif
  }

  /// Decodes a NUL-separated `OPENFILENAMEW.lpstrFile` UTF-16 buffer into path strings.
  package static func decodeWin32Paths(_ buffer: [UInt16], allowMulti: Bool) -> [String] {
    guard let firstNul = buffer.firstIndex(of: 0), firstNul > 0,
      let first = String(validating: buffer[0..<firstNul], as: UTF16.self),
      !first.trimmingASCIIWhitespace().isEmpty
    else { return [] }
    guard allowMulti else { return [first] }
    var idx = firstNul + 1
    var items: [String] = []
    let prefix = first.hasSuffix("\\") ? first : "\(first)\\"
    while idx < buffer.count && buffer[idx] != 0 {
      guard let nextNul = buffer[idx...].firstIndex(of: 0),
        let entry = String(validating: buffer[idx..<nextNul], as: UTF16.self),
        !entry.trimmingASCIIWhitespace().isEmpty
      else { return [] }
      items.append("\(prefix)\(entry)")
      idx = nextNul + 1
    }
    guard idx < buffer.count && buffer[idx] == 0 else { return [] }
    return items.isEmpty ? [first] : items
  }

  /// Classifies a Win32 `GetOpenFileNameW`/`GetSaveFileNameW` outcome using `CommDlgExtendedError`.
  package static func classifyWin32Result(
    accepted: Bool, extendedError: UInt32, fileBuffer: [UInt16], allowMulti: Bool
  ) -> FileDialogResult {
    guard accepted else {
      guard extendedError != 0 else { return .cancelled }
      let hex = String(extendedError, radix: 16, uppercase: true)
      return .unavailable("Win32 file dialog failed (CommDlgExtendedError 0x\(hex))")
    }
    let paths = decodeWin32Paths(fileBuffer, allowMulti: allowMulti)
    return paths.isEmpty
      ? .unavailable("Win32 file dialog returned empty or malformed path buffer")
      : .selected(paths)
  }

  #if os(Windows)
    private static func runWin32Dialog(
      isSave: Bool,
      title: String?,
      defaultDirectory: String?,
      defaultFilename: String?,
      filters: [FileDialogFilter],
      allowMulti: Bool
    ) -> FileDialogResult {
      var fileBuffer = [WCHAR](repeating: 0, count: 32_768)
      if let name = defaultFilename, !name.isEmpty {
        let units = Array(name.utf16.prefix(fileBuffer.count - 1))
        for i in 0..<units.count { fileBuffer[i] = units[i] }
      }
      let filterUnits = buildWin32FilterUTF16(filters)
      let titleUnits: [WCHAR]? = title.map { Array($0.utf16) + [0] }
      let dirUnits: [WCHAR]? = defaultDirectory.map { Array($0.utf16) + [0] }
      let (accepted, extendedError) = invokeOpenFileName(
        isSave: isSave,
        allowMulti: allowMulti,
        fileBuffer: &fileBuffer,
        filterUnits: filterUnits,
        titleUnits: titleUnits,
        dirUnits: dirUnits
      )
      return classifyWin32Result(
        accepted: accepted,
        extendedError: extendedError,
        fileBuffer: fileBuffer,
        allowMulti: allowMulti && !isSave
      )
    }

    private static func invokeOpenFileName(
      isSave: Bool,
      allowMulti: Bool,
      fileBuffer: inout [WCHAR],
      filterUnits: [UInt16],
      titleUnits: [WCHAR]?,
      dirUnits: [WCHAR]?
    ) -> (Bool, UInt32) {
      fileBuffer.withUnsafeMutableBufferPointer { fileBuf in
        filterUnits.withUnsafeBufferPointer { filterBuf in
          var ofn = unsafe OPENFILENAMEW()
          unsafe ofn.lStructSize = DWORD(unsafe MemoryLayout<OPENFILENAMEW>.size)
          unsafe ofn.lpstrFilter = filterBuf.baseAddress
          unsafe ofn.lpstrFile = fileBuf.baseAddress
          unsafe ofn.nMaxFile = DWORD(fileBuf.count)
          unsafe ofn.Flags = DWORD(OFN_EXPLORER | OFN_NOCHANGEDIR)
          if isSave {
            unsafe ofn.Flags |= DWORD(OFN_OVERWRITEPROMPT)
          } else {
            unsafe ofn.Flags |= DWORD(OFN_FILEMUSTEXIST)
            if allowMulti { unsafe ofn.Flags |= DWORD(OFN_ALLOWMULTISELECT) }
          }
          let run: () -> (Bool, UInt32) = {
            let ok = isSave ? unsafe GetSaveFileNameW(&ofn) : unsafe GetOpenFileNameW(&ofn)
            let err: UInt32 = ok ? 0 : CommDlgExtendedError()
            return (ok, err)
          }
          return unsafe withOptionalUTF16(titleUnits) { tPtr in
            unsafe ofn.lpstrTitle = tPtr
            return unsafe withOptionalUTF16(dirUnits) { dPtr in
              unsafe ofn.lpstrInitialDir = dPtr
              return run()
            }
          }
        }
      }
    }

    @unsafe
    private static func withOptionalUTF16<R>(
      _ units: [WCHAR]?,
      _ body: (UnsafePointer<WCHAR>?) -> R
    ) -> R {
      guard let units else { return body(nil) }
      return units.withUnsafeBufferPointer { buf in unsafe body(buf.baseAddress) }
    }
  #endif
}
