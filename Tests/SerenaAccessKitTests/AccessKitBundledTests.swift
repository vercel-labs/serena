import SerenaA11y
import SerenaCore
import SerenaLayout
import Synchronization
import Testing

@testable import SerenaAccessKit

@Suite("AccessKitBundled")
struct AccessKitBundledTests {
  @Test("Bundled static AccessKit capability probe matches BundledAccessKit trait")
  func bundledStaticCapabilityMatchesTrait() {
    #if BundledAccessKit && (os(macOS) || (os(Linux) && arch(x86_64)) || os(Windows))
      #expect(AccessKitLibraryLoader.isBundledStaticCompiledIn == true)
    #else
      #expect(AccessKitLibraryLoader.isBundledStaticCompiledIn == false)
    #endif
  }

  @Test(
    "Default AccessKitLiveDriver resolves statically bundled accesskit-c 0.23.2",
    .enabled(
      if: AccessKitLibraryLoader.isBundledStaticCompiledIn
        && AccessKitLibraryLoader.envOverridePath() == nil
    )
  )
  func defaultDriverResolvesBundledStaticLibrary() {
    let driver = AccessKitLiveDriver()
    #expect(driver.loadedPath == AccessKitLibraryBox.bundledLibrarySentinel)
    #expect(driver.loadedPath == "<bundled:accesskit-c>")
    #expect(driver.isNativeDeliveryCapable == true)
    #expect(driver.symbols.hasAllBuilderSymbols == true)
    #expect(driver.symbols.hasNodeSetSelected == true)
    #expect(driver.symbols.hasActionRequestFree == true)
    #expect(driver.symbols.hasAllPlatformAdapterSymbols == true)
    #expect(driver.symbols.isComplete == true)
    #expect(driver.probedCandidates.contains("<bundled:accesskit-c>"))

    let nilCandidatesDriver = AccessKitLiveDriver(candidatePaths: nil)
    #expect(nilCandidatesDriver.loadedPath == "<bundled:accesskit-c>")
    #expect(nilCandidatesDriver.isNativeDeliveryCapable == true)

    let adapter = AccessKitAdapter(liveDriver: driver)
    #expect(adapter.isNativeLibraryAvailable == true)
    #expect(adapter.stats.nativeAvailable == true)

    #if os(macOS)
      #expect(driver.attachNativeAdapter(windowHandle: 0) == false)
      #expect(driver.isAttachedToNativeAdapter == false)
    #endif

    // Closing a bundled-static driver must never dlclose or crash.
    driver.close()
    driver.close()
    #expect(driver.isClosed == true)
    #expect(driver.isNativeDeliveryCapable == false)
    nilCandidatesDriver.close()
  }

  @Test(
    "AccessKitDynamicLoader.probe() reports bundled static accesskit-c when available",
    .enabled(
      if: AccessKitLibraryLoader.isBundledStaticCompiledIn
        && AccessKitLibraryLoader.envOverridePath() == nil
    )
  )
  func dynamicLoaderProbesBundledStaticLibrary() {
    let probe = AccessKitDynamicLoader.probe()
    #expect(probe.isAvailable == true)
    #expect(probe.loadedPath == "<bundled:accesskit-c>")
    #expect(probe.symbols?.isComplete == true)
    #expect(probe.symbols?.hasNodeFree == true)
    #expect(probe.probedCandidates.contains("<bundled:accesskit-c>"))

    let nilProbe = AccessKitDynamicLoader.probe(candidatePaths: nil)
    #expect(nilProbe.isAvailable == true)
    #expect(nilProbe.loadedPath == "<bundled:accesskit-c>")

    let loader = AccessKitDynamicLoader()
    #expect(loader.isAvailable == true)
    #expect(loader.canDeliverNativeUpdates() == true)
    #expect(loader.probeResult.symbols?.hasNodeFree == true)
    #expect(loader.hasSymbol("accesskit_node_new") == true)
    #expect(loader.hasSymbol("accesskit_node_free") == true)
    #expect(loader.hasSymbol("accesskit_node_set_selected") == true)
    #expect(loader.hasSymbol("accesskit_tree_info_new") == true)
    #expect(loader.hasSymbol("accesskit_tree_update_get_tree_id") == true)
    #expect(loader.hasSymbol("accesskit_tree_update_set_tree_info") == true)
    #expect(loader.hasSymbol("accesskit_tree_update_free") == true)
    #expect(loader.hasSymbol("accesskit_action_request_free") == true)
    #expect(loader.hasSymbol("accesskit_nonexistent_symbol") == false)
    #expect(loader.hasSymbol("accesskit_node_new\0evil") == false)
  }

  @Test(
    "Real libaccesskit.a 0.23.2 builds and frees initial and incremental tree updates cleanly",
    .enabled(
      if: AccessKitLibraryLoader.isBundledStaticCompiledIn
        && AccessKitLibraryLoader.envOverridePath() == nil
    )
  )
  func realBundledAccessKitTreeUpdateSmokeTest() throws {
    let driver = AccessKitLiveDriver()
    defer { driver.close() }
    #expect(driver.loadedPath == "<bundled:accesskit-c>")
    #expect(driver.isNativeDeliveryCapable == true)

    let (libraryBox, nativeProcs) = driver.nativeOpLock.withLock {
      ($0.libraryBox, $0.nativeProcs)
    }
    let box = try #require(libraryBox)
    let procs = try #require(nativeProcs)

    let (initialTree, updatedTree) = Self.makeBundledSmokeTrees()
    var encoder = AccessKitAdapter()
    let submittedInitial = encoder.submit(initialTree)
    let submittedDelta = encoder.submit(updatedTree)
    let initialUpdate = try #require(submittedInitial)
    let incrementalUpdate = try #require(submittedDelta)
    #expect(initialUpdate.isInitialTree == true)
    #expect(initialUpdate.nodes.count == 6)
    #expect(incrementalUpdate.isInitialTree == false)

    withExtendedLifetime(box) {
      for _ in 0..<10 {
        let rawInitial = unsafe AccessKitNativeDelivery.buildNativeTreeUpdate(
          from: initialUpdate,
          procs: procs
        )
        #expect(unsafe rawInitial != nil)
        if let ptr = unsafe rawInitial {
          unsafe procs.treeUpdateFree(ptr)
        }

        let rawDelta = unsafe AccessKitNativeDelivery.buildNativeTreeUpdate(
          from: incrementalUpdate,
          procs: procs
        )
        #expect(unsafe rawDelta != nil)
        if let ptr = unsafe rawDelta {
          unsafe procs.treeUpdateFree(ptr)
        }
      }
    }
  }

  @Test("Explicit candidatePaths never substitute bundled static accesskit-c")
  func explicitCandidatePathsStayHonest() {
    let missingPath = "/nonexistent/libaccesskit.dylib"

    let driver = AccessKitLiveDriver(candidatePaths: [missingPath])
    #expect(driver.isNativeDeliveryCapable == false)
    #expect(driver.loadedPath == nil)
    #expect(driver.symbols == .empty)
    #expect(driver.probedCandidates == [missingPath])

    let emptyDriver = AccessKitLiveDriver(candidatePaths: [])
    #expect(emptyDriver.isNativeDeliveryCapable == false)
    #expect(emptyDriver.loadedPath == nil)
    #expect(emptyDriver.symbols == .empty)

    let probe = AccessKitDynamicLoader.probe(candidatePaths: [missingPath])
    #expect(probe.isAvailable == false)
    #expect(probe.loadedPath == nil)
    #expect(probe.symbols == nil)
    #expect(probe.probedCandidates == [missingPath])

    let emptyLoader = AccessKitDynamicLoader(candidatePaths: [])
    #expect(emptyLoader.isAvailable == false)
    #expect(emptyLoader.canDeliverNativeUpdates() == false)
  }

  @Test("AccessKitLibraryLoader.envOverridePath honors SerenaConfiguration overrides")
  func envOverridePathHonorsConfiguration() {
    SerenaConfiguration.withValues(["SERENA_ACCESSKIT_LIB": "/custom/libaccesskit.dylib"]) {
      #expect(AccessKitLibraryLoader.envOverridePath() == "/custom/libaccesskit.dylib")
    }
    SerenaConfiguration.withValues(["SERENA_ACCESSKIT_LIB": ""]) {
      #expect(AccessKitLibraryLoader.envOverridePath() == nil)
    }
    SerenaConfiguration.withValues(["SERENA_ACCESSKIT_LIB": "/bad\0path"]) {
      #expect(AccessKitLibraryLoader.envOverridePath() == nil)
    }
    SerenaConfiguration.withValues([:]) {
      #expect(AccessKitLibraryLoader.envOverridePath() == nil)
    }
  }

  #if os(macOS) || os(Linux)
    @Test("4-tier discovery prioritizes SERENA_ACCESSKIT_LIB over bundled static and falls through")
    func fourTierEnvOverridePriorityAndFallthrough() throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "tier1env",
        includeQueuedRaise: true
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      // Tier 1 hit: valid SERENA_ACCESSKIT_LIB override wins over bundled static.
      let envHit = AccessKitLibraryLoader.loadDefault(envOverride: artifacts.dylibPath)
      #expect(envHit.loaded.path == artifacts.dylibPath)
      #expect(envHit.loaded.symbols.isComplete == true)
      #expect(envHit.loaded.libraryBox != nil)
      #expect(envHit.probedCandidates == [artifacts.dylibPath])

      // Tier 1 miss: nonexistent SERENA_ACCESSKIT_LIB falls through to Tier 2 bundled static.
      let missingEnv = "/nonexistent/serena-p10-override.dylib"
      let envMiss = AccessKitLibraryLoader.loadDefault(envOverride: missingEnv)
      #expect(envMiss.probedCandidates.first == missingEnv)
      if AccessKitLibraryLoader.isBundledStaticCompiledIn {
        #expect(envMiss.loaded.path == "<bundled:accesskit-c>")
        #expect(envMiss.loaded.symbols.isComplete == true)
        #expect(envMiss.probedCandidates == [missingEnv, "<bundled:accesskit-c>"])

        let loaderFallthrough = AccessKitDynamicLoader.loadDefaultCandidates(
          envOverride: missingEnv
        )
        #expect(loaderFallthrough.probeResult.isAvailable == true)
        #expect(loaderFallthrough.probeResult.loadedPath == "<bundled:accesskit-c>")
        #expect(
          loaderFallthrough.probeResult.probedCandidates == [missingEnv, "<bundled:accesskit-c>"])
      }
    }
  #endif

  private static func makeBundledSmokeTrees() -> (SemanticTree, SemanticTree) {
    let prov = SourceProvenance(fileID: "App/BundledSmoke.swift", line: 10, column: 2)
    let root = SemanticNode(
      id: 1,
      role: .window,
      label: "Serena Bundled Window",
      bounds: LayoutRect(x: 0, y: 0, width: 800, height: 600),
      provenance: prov,
      children: [2, 3, 4, 5, 6]
    )
    let button = SemanticNode(
      id: 2,
      key: "submit",
      role: .button,
      label: "Submit",
      bounds: LayoutRect(x: 16, y: 20, width: 120, height: 40),
      states: [.focusable],
      supportedActions: [.press, .focus, .scrollIntoView],
      provenance: prov
    )
    let field = SemanticNode(
      id: 3,
      key: "search",
      role: .textField,
      label: "Search",
      value: "serena",
      bounds: LayoutRect(x: 16, y: 72, width: 260, height: 36),
      states: [.focusable],
      supportedActions: [.focus, .setValue],
      provenance: prov
    )
    let disabled = SemanticNode(
      id: 4,
      key: "disabled",
      role: .button,
      label: "Unavailable",
      bounds: LayoutRect(x: 16, y: 120, width: 140, height: 36),
      states: [.disabled],
      provenance: prov
    )
    let rowA = SemanticNode(
      id: 5, key: "row-a", role: .listItem, label: "Inbox",
      bounds: LayoutRect(x: 16, y: 164, width: 200, height: 32),
      states: [.focusable, .selected], supportedActions: [.select, .focus], provenance: prov)
    let rowB = SemanticNode(
      id: 6, key: "row-b", role: .listItem, label: "Drafts",
      bounds: LayoutRect(x: 16, y: 200, width: 200, height: 32),
      states: [.focusable], supportedActions: [.select, .focus], provenance: prov)
    var updatedField = field
    updatedField.value = "serena-accesskit-0.23.2"
    var (nextA, nextB) = (rowA, rowB)
    nextA.states.remove(.selected)
    nextB.states.insert(.selected)
    return (
      SemanticTree(rootID: 1, focusedID: 2, nodeList: [root, button, field, disabled, rowA, rowB]),
      SemanticTree(
        rootID: 1, focusedID: 3, nodeList: [root, button, updatedField, disabled, nextA, nextB])
    )
  }
}
