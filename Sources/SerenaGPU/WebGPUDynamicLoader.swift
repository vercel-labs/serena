internal import SerenaCore
internal import SerenaRender

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

#if BundledWGPU && !SERENA_HAS_BUNDLED_WGPU && (os(macOS) || os(Linux) || os(Windows))
  #error(
    "BundledWGPU requires native downloads and SERENA_BUNDLED_WGPU=1 on macOS."
  )
#endif

#if canImport(CSerenaWGPUBridge)
  internal import CSerenaWGPUBridge
#endif

extension DynamicLibrary: WebGPUSymbolSource {}

#if canImport(CSerenaWGPUBridge)
  @safe
  internal struct BundledWebGPUSymbols: WebGPUSymbolSource {
    let path = WebGPUDynamicLoader.bundledLibrarySentinel

    @unsafe
    func symbolPointer(named name: String) -> UnsafeMutableRawPointer? {
      guard !name.isEmpty && !name.utf8.contains(0) else { return nil }
      return name.withCString { cName in
        guard let ptr = unsafe serena_wgpu_bundled_symbol(cName) else { return nil }
        return unsafe UnsafeMutableRawPointer(mutating: ptr)
      }
    }
  }
#endif

/// Selection validates the provider's entry points. Adapter availability and feature limits
/// come from device initialization and never from a filename.
internal struct WebGPUResolution {
  let provider: WebGPUProvider?
  let probedCandidates: [String]
  let firstMissingSymbol: WebGPUMissingSymbol?
}

package enum WebGPUDynamicLoader {
  package static let bundledLibrarySentinel = "<bundled:wgpu-native>"

  #if canImport(CSerenaWGPUBridge)
    private static let bundled = try? WebGPUProvider(
      source: BundledWebGPUSymbols(), kind: .wgpuNative)
  #else
    private static let bundled: WebGPUProvider? = nil
  #endif

  package static var isBundledStaticAvailable: Bool { bundled != nil }

  /// Default shared library candidates in priority order.
  internal static var defaultCandidates: [(kind: WebGPUBackendKind, libraryName: String)] {
    #if os(macOS)
      return [
        (.wgpuNative, "libwgpu_native.dylib"),
        (.dawn, "libwebgpu_dawn.dylib"),
      ]
    #elseif os(Linux) || os(Android)
      return [
        (.wgpuNative, "libwgpu_native.so"),
        (.dawn, "libwebgpu_dawn.so"),
      ]
    #elseif os(Windows)
      return [
        (.wgpuNative, "wgpu_native.dll"),
        (.dawn, "webgpu_dawn.dll"),
      ]
    #else
      return []
    #endif
  }

  /// Platform filename for `libwgpu_native`.
  internal static var wgpuNativeLibraryName: String {
    #if os(macOS)
      return "libwgpu_native.dylib"
    #elseif os(Linux) || os(Android)
      return "libwgpu_native.so"
    #elseif os(Windows)
      return "wgpu_native.dll"
    #else
      return "libwgpu_native.so"
    #endif
  }

  /// An override has priority, but an unopened or incomplete library cannot mask the next
  /// compatible candidate. Disabling defaults restricts the search to caller-supplied paths.
  internal static func resolve(
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true,
    open: (String) -> (any WebGPUSymbolSource)? = { DynamicLibrary(path: $0) }
  ) -> WebGPUResolution {
    var seen: Set<String> = []
    var paths: [String] = []
    var missing: WebGPUMissingSymbol?

    func firstDynamic(
      _ candidates: [(kind: WebGPUBackendKind, path: String)]
    ) -> WebGPUProvider? {
      for candidate in candidates where seen.insert(candidate.path).inserted {
        paths.append(candidate.path)
        guard let source = open(candidate.path) else { continue }
        do {
          return try WebGPUProvider(source: source, kind: candidate.kind)
        } catch {
          if missing == nil { missing = error }
        }
      }
      return nil
    }

    let explicit = buildExplicitCandidates(
      searchPaths: searchPaths,
      envOverride: includeDefaultCandidates
        ? SerenaConfiguration.environmentVariable("SERENA_WEBGPU_LIB")
        : nil
    )
    var provider = firstDynamic(explicit)
    if provider == nil, includeDefaultCandidates {
      if let bundled {
        paths.append(bundled.path)
        provider = bundled
      } else {
        provider = firstDynamic(buildDefaultDynamicCandidates())
      }
    }
    return WebGPUResolution(
      provider: provider, probedCandidates: paths, firstMissingSymbol: missing)
  }

  internal static var isUnifiedMemoryHost: Bool {
    #if os(macOS) && arch(arm64)
      return true
    #else
      return false
    #endif
  }

  private static func currentWorkingDirectory() -> String? {
    let cwd = FileManager.default.currentDirectoryPath
    return cwd.isEmpty ? nil : cwd
  }

  private static func isLibraryFilename(_ path: String) -> Bool {
    let filename = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? ""
    let lowered = String(filename).lowercasedASCII()
    return lowered.hasSuffix(".dylib") || lowered.hasSuffix(".so") || lowered.contains(".so.")
      || lowered.hasSuffix(".dll")
  }

  private static func joinPath(_ dir: String, _ suffix: String) -> String {
    if dir.hasSuffix("/") || dir.hasSuffix("\\") {
      return "\(dir)\(suffix)"
    }
    let sep = dir.contains("\\") ? "\\" : "/"
    return "\(dir)\(sep)\(suffix)"
  }

  internal static func buildExplicitCandidates(
    searchPaths: [String],
    envOverride: String?
  ) -> [(kind: WebGPUBackendKind, path: String)] {
    var list: [(kind: WebGPUBackendKind, path: String)] = []
    var seen: Set<String> = []

    func appendUnique(_ kind: WebGPUBackendKind, _ path: String) {
      if seen.insert(path).inserted {
        list.append((kind, path))
      }
    }

    if let envPath = envOverride, !envPath.isEmpty {
      let inferredKind: WebGPUBackendKind = envPath.contains("dawn") ? .dawn : .wgpuNative
      appendUnique(inferredKind, envPath)
      if !isLibraryFilename(envPath) {
        for entry in defaultCandidates {
          appendUnique(entry.kind, joinPath(envPath, entry.libraryName))
        }
      }
    }

    for dir in searchPaths where !dir.isEmpty {
      if isLibraryFilename(dir) {
        let inferredKind: WebGPUBackendKind = dir.contains("dawn") ? .dawn : .wgpuNative
        appendUnique(inferredKind, dir)
      } else {
        for entry in defaultCandidates {
          appendUnique(entry.kind, joinPath(dir, entry.libraryName))
        }
      }
    }
    return list
  }

  private static func buildDefaultDynamicCandidates() -> [(kind: WebGPUBackendKind, path: String)] {
    var list: [(kind: WebGPUBackendKind, path: String)] = []
    var seen: Set<String> = []

    func appendUnique(_ kind: WebGPUBackendKind, _ path: String) {
      if seen.insert(path).inserted {
        list.append((kind, path))
      }
    }

    if let cwd = currentWorkingDirectory(), !cwd.isEmpty {
      let libName = wgpuNativeLibraryName
      var dir = cwd
      for level in 0...4 {
        appendUnique(.wgpuNative, joinPath(dir, ".serena-deps/webgpu/lib/\(libName)"))
        if level < 4 {
          guard let parent = parentDirectory(of: dir) else { break }
          dir = parent
        }
      }
    }

    for entry in defaultCandidates {
      appendUnique(entry.kind, entry.libraryName)
    }
    return list
  }

  private static func parentDirectory(of path: String) -> String? {
    var trimmed = path
    while trimmed.count > 1 && (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) {
      if trimmed.count == 3 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" {
        return nil
      }
      trimmed.removeLast()
    }
    guard let sep = trimmed.lastIndex(where: { $0 == "/" || $0 == "\\" }) else { return nil }
    if sep == trimmed.startIndex {
      return trimmed == "/" ? nil : "/"
    }
    let parent = String(trimmed[..<sep])
    if parent.count == 2 && parent.hasSuffix(":") {
      return "\(parent)\\"
    }
    return parent
  }
}
