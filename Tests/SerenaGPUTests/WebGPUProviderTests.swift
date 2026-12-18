import SerenaCore
import SerenaRender
import Synchronization
import Testing

@testable import SerenaGPU

@Suite("WebGPU provider selection and lifetime")
struct WebGPUProviderTests {
  /// Forward to actual bundled entry points, selectively hiding an export. No GPU is
  /// needed to exercise discovery and the ownership rules of a dynamic source.
  private final class Source: WebGPUSymbolSource {
    let path: String
    let hidden: Set<String>
    private let requests = Mutex<[String]>([])

    init(_ path: String, hiding hidden: Set<String> = []) {
      self.path = path
      self.hidden = hidden
    }

    var lookups: [String] { requests.withLock { $0 } }

    @unsafe
    func symbolPointer(named name: String) -> UnsafeMutableRawPointer? {
      requests.withLock { $0.append(name) }
      guard !hidden.contains(name) else { return nil }
      #if BundledWGPU && (os(macOS) || os(Linux) || os(Windows))
        return unsafe BundledWebGPUSymbols().symbolPointer(named: name)
      #else
        return nil
      #endif
    }
  }

  @Test("Rejected providers are released, skipped on duplicates and identified by symbol")
  func rejected() {
    weak var rejected: Source?
    let paths = ["first.so", "first.so", "second.so"]
    let result = WebGPUDynamicLoader.resolve(
      searchPaths: paths, includeDefaultCandidates: false
    ) { path in
      if path == "second.so" {
        #expect(rejected == nil)
        return nil
      }
      let source = Source(path, hiding: ["wgpuCreateInstance"])
      rejected = source
      return source
    }
    #expect(result.provider == nil)
    #expect(result.probedCandidates == ["first.so", "second.so"])
    #expect(result.firstMissingSymbol == .init(library: "first.so", symbol: "wgpuCreateInstance"))
    #expect(rejected == nil)
  }

  @Test(
    "A partial provider cannot mask the bundled WebGPU implementation",
    .enabled(
      if: SerenaGPUBundledTests.isBundledStaticAvailable
        && SerenaGPUBundledTests.hasNoWebGPUEnvOverride),
    arguments: [
      "wgpuInstanceProcessEvents", "wgpuDevicePoll", "wgpuTextureRelease", "wgpuSurfaceRelease",
    ])
  func fallback(symbol: String) throws {
    let partial = Source("partial.so", hiding: [symbol])
    let result = WebGPUDynamicLoader.resolve(searchPaths: [partial.path]) { _ in partial }
    let provider = try #require(result.provider)
    #expect(result.probedCandidates == [partial.path, WebGPUDynamicLoader.bundledLibrarySentinel])
    #expect(result.firstMissingSymbol == .init(library: partial.path, symbol: symbol))
    #expect(provider.path == WebGPUDynamicLoader.bundledLibrarySentinel)
    #expect(provider.textureImport != nil)
  }

  @Test(
    "The first complete provider wins even without optional exports",
    .enabled(if: SerenaGPUBundledTests.isBundledStaticAvailable),
    arguments: [
      "wgpuTextureAddRef", "wgpuTextureGetWidth", "wgpuTextureGetHeight", "wgpuTextureGetFormat",
      "wgpuTextureGetDimension", "wgpuTextureGetDepthOrArrayLayers", "wgpuTextureGetSampleCount",
      "wgpuTextureGetUsage",
    ])
  func optionalTextureImport(symbol: String) throws {
    let partial = Source("partial.so", hiding: ["wgpuDevicePoll"])
    let compatible = Source(
      "compatible.so", hiding: [symbol, "wgpuSetLogLevel"])
    let result = WebGPUDynamicLoader.resolve(
      searchPaths: [partial.path, compatible.path, "unused.so"], includeDefaultCandidates: false
    ) { path in
      path == partial.path ? partial : compatible
    }
    let provider = try #require(result.provider)
    #expect(result.probedCandidates == [partial.path, compatible.path])
    #expect(provider.path == compatible.path)
    #expect(provider.textureImport == nil)
    #expect(Set(compatible.lookups).count == compatible.lookups.count)
  }

  @Test(
    "Imported textures retain the selected source and reuse its complete procedure table",
    .enabled(
      if: SerenaGPUBundledTests.isBundledStaticAvailable
        && HardwareTestEnv.isWebGPUAvailableOrRequired))
  func importedTextureLifetime() throws {
    weak var owner: Source?
    func makeImportedTexture() throws -> ExternalWebGPUTextureHandle {
      let source = Source("owner.so")
      owner = source
      let provider = try WebGPUProvider(source: source, kind: .wgpuNative)
      let initial = source.lookups
      #expect(initial.count == Set(initial).count)
      let context = try WebGPUContext(provider: provider)
      let device = ExternalWebGPUDeviceHandle(
        context: context, owner: GPUResourceOwner(),
        descriptor: .init(width: 1, height: 1, pixelFormat: .rgba8Unorm))
      let original = try device.makeTexture()
      let imported = try withExtendedLifetime(original) {
        try unsafe device.importTexture(retaining: original.textureAddress)
      }
      #expect(source.lookups == initial)
      return imported
    }

    do {
      let imported = try makeImportedTexture()
      #expect(owner != nil)
      try imported.writeTexture(bytes: [0, 0, 0, 255])
    }
    #expect(owner == nil)
  }
}
