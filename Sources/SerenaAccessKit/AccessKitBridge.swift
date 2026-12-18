package import SerenaA11y
package import SerenaLayout

/// Stable C-ABI role codes matching AccessKit (`accesskit-c`) for AT-SPI, UIA, and NSAccessibility.
package enum AccessKitRoleCode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case unknown = 0
  case window = 1
  case group = 2
  case button = 3
  case switchControl = 4
  case checkBox = 5
  case radioButton = 6
  case label = 7
  case textInput = 8
  case multilineTextInput = 9
  case link = 10
  case list = 11
  case listItem = 12
  case scrollView = 13
  case slider = 14
  case dialog = 15
  case menu = 16
  case menuItem = 17
  case tabList = 18
  case tab = 19
  case image = 20
  case heading = 21
  case toolbar = 22
  case separator = 23
  case table = 24
  case row = 25
  case cell = 26
  case genericContainer = 27
  case webView = 28
  case textRun = 29

  /// Maps a Serena `SemanticRole` onto its corresponding `AccessKitRoleCode`.
  package init(semanticRole: SemanticRole) {
    switch semanticRole {
    case .window: self = .window
    case .group: self = .group
    case .button: self = .button
    case .switchControl: self = .switchControl
    case .checkbox: self = .checkBox
    case .radio: self = .radioButton
    case .text: self = .label
    case .textField: self = .textInput
    case .multilineTextField: self = .multilineTextInput
    case .link: self = .link
    case .list: self = .list
    case .listItem: self = .listItem
    case .scrollView: self = .scrollView
    case .slider: self = .slider
    case .dialog: self = .dialog
    case .menu: self = .menu
    case .menuItem: self = .menuItem
    case .tabList: self = .tabList
    case .tab: self = .tab
    case .image: self = .image
    case .heading: self = .heading
    case .toolbar: self = .toolbar
    case .separator: self = .separator
    case .table: self = .table
    case .row: self = .row
    case .cell: self = .cell
    case .generic: self = .genericContainer
    case .webArea: self = .webView
    }
  }

  /// Upstream `accesskit::Role` `#[repr(u8)]` C-ABI discriminant passed to `accesskit_node_new`.
  package var nativeAccessKitRole: UInt8 {
    switch self {
    case .unknown: return 0
    case .textRun: return 1
    case .window: return 133
    case .group: return 78
    case .button: return 18
    case .switchControl: return 29
    case .checkBox: return 15
    case .radioButton: return 16
    case .label: return 3
    case .textInput: return 17
    case .multilineTextInput: return 31
    case .link: return 5
    case .list: return 24
    case .listItem: return 7
    case .scrollView: return 108
    case .slider: return 113
    case .dialog: return 66
    case .menu: return 30
    case .menuItem: return 11
    case .tabList: return 121
    case .tab: return 120
    case .image: return 4
    case .heading: return 80
    case .toolbar: return 127
    case .separator: return 115
    case .table: return 25
    case .row: return 6
    case .cell: return 2
    case .genericContainer: return 14
    case .webView: return 132
    }
  }
}

/// Bitmask of built-in `SemanticAction` capabilities encoded in flat `AccessKitNodeRecord`s.
package struct AccessKitActionMask: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  package let rawValue: UInt32

  package init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  package static let press = Self(rawValue: 1 << 0)
  package static let focus = Self(rawValue: 1 << 1)
  package static let blur = Self(rawValue: 1 << 2)
  package static let setValue = Self(rawValue: 1 << 3)
  package static let increment = Self(rawValue: 1 << 4)
  package static let decrement = Self(rawValue: 1 << 5)
  package static let scrollIntoView = Self(rawValue: 1 << 6)
  package static let expand = Self(rawValue: 1 << 7)
  package static let collapse = Self(rawValue: 1 << 8)
  package static let select = Self(rawValue: 1 << 9)
  package static let showContextMenu = Self(rawValue: 1 << 10)
  package static let hasCustomActions = Self(rawValue: 1 << 11)
}

/// Compact UTF-8 string table reference (`offset == -1` represents `nil`).
package struct AccessKitStringSlice: BitwiseCopyable, Sendable, Equatable {
  package let offset: Int32
  package let length: UInt32

  package static let absent = Self(offset: -1, length: 0)

  package init(offset: Int32, length: UInt32) {
    self.offset = offset
    self.length = length
  }
}

/// Compact contiguous array range reference into flat child or custom-action tables.
package struct AccessKitIndexRange: BitwiseCopyable, Sendable, Equatable {
  package let start: UInt32
  package let count: UInt32

  package init(start: UInt32, count: UInt32) {
    self.start = start
    self.count = count
  }
}

/// Flat POD C-ABI-ready record describing one added or updated accessibility node.
package struct AccessKitNodeRecord: BitwiseCopyable, Sendable, Equatable {
  package let id: SemanticNodeID
  package let roleCode: AccessKitRoleCode
  package let statesBits: UInt32
  package let liveRegionCode: UInt8
  package let actionMask: AccessKitActionMask
  package let bounds: LayoutRect
  package let setIndex: Int32
  package let setSize: Int32
  package let selectionStart: Int32
  package let selectionEnd: Int32
  package let key: AccessKitStringSlice
  package let label: AccessKitStringSlice
  package let value: AccessKitStringSlice
  package let description: AccessKitStringSlice
  package let children: AccessKitIndexRange
  package let customActions: AccessKitIndexRange
}

/// Resolved `accesskit-c` C-ABI symbol presence snapshot from a dynamically loaded library.
package struct AccessKitSymbolTable: BitwiseCopyable, Sendable, Equatable {
  package let hasNodeNew: Bool
  package let hasNodeFree: Bool
  package let hasTreeNew: Bool
  package let hasTreeUpdateFree: Bool
  package let hasPlatformAdapterUpdate: Bool

  package var isComplete: Bool {
    hasNodeNew && hasNodeFree && hasTreeNew && hasTreeUpdateFree && hasPlatformAdapterUpdate
  }

  package init(
    hasNodeNew: Bool,
    hasNodeFree: Bool,
    hasTreeNew: Bool,
    hasTreeUpdateFree: Bool,
    hasPlatformAdapterUpdate: Bool
  ) {
    self.hasNodeNew = hasNodeNew
    self.hasNodeFree = hasNodeFree
    self.hasTreeNew = hasTreeNew
    self.hasTreeUpdateFree = hasTreeUpdateFree
    self.hasPlatformAdapterUpdate = hasPlatformAdapterUpdate
  }
}

/// Result of probing the host system for a dynamically loadable `accesskit-c` shared library.
package struct AccessKitProbeResult: Sendable, Equatable {
  package let isAvailable: Bool
  package let loadedPath: String?
  package let symbols: AccessKitSymbolTable?
  package let probedCandidates: [String]

  package init(
    isAvailable: Bool,
    loadedPath: String?,
    symbols: AccessKitSymbolTable?,
    probedCandidates: [String]
  ) {
    self.isAvailable = isAvailable
    self.loadedPath = loadedPath
    self.symbols = symbols
    self.probedCandidates = probedCandidates
  }
}

/// `@safe` loader and prober for bundled static or dynamically loaded `accesskit-c` libraries
/// (`libaccesskit.so` / `libaccesskit.dylib` / `accesskit.dll`) with headless fallback.
@safe
package final class AccessKitDynamicLoader: Sendable {
  package let probeResult: AccessKitProbeResult
  private let libraryBox: AccessKitLibraryBox?

  package var isAvailable: Bool { probeResult.isAvailable }

  /// Default platform shared library candidates in priority order.
  package static var defaultCandidatePaths: [String] {
    AccessKitLibraryLoader.defaultCandidatePaths
  }

  /// Creates a loader using default 4-tier discovery (`SERENA_ACCESSKIT_LIB` -> bundled static
  /// `accesskit-c` -> system candidate paths -> headless fallback).
  package convenience init() {
    self.init(candidatePaths: nil)
  }

  /// Creates a loader probing ONLY explicit `candidatePaths` via dynamic loading when non-nil, or
  /// using default 4-tier discovery when `candidatePaths` is `nil`.
  package init(candidatePaths: [String]?) {
    if let candidatePaths {
      let resolved = AccessKitLibraryLoader.discoverDynamic(
        candidatePaths: candidatePaths,
        accept: Self.acceptDynamicSymbols
      )
      self.libraryBox = resolved?.box
      self.probeResult = AccessKitProbeResult(
        isAvailable: resolved != nil,
        loadedPath: resolved?.path,
        symbols: resolved?.value,
        probedCandidates: candidatePaths
      )
    } else {
      let resolved = Self.loadDefaultCandidates()
      self.libraryBox = resolved.box
      self.probeResult = resolved.probeResult
    }
  }

  /// Probes the host using default 4-tier discovery without retaining a library handle.
  package static func probe() -> AccessKitProbeResult {
    Self.probe(candidatePaths: nil)
  }

  /// Probes the host with explicit `candidatePaths` (or default 4-tier discovery when `nil`)
  /// without retaining a library handle.
  package static func probe(candidatePaths: [String]?) -> AccessKitProbeResult {
    let loader = Self(candidatePaths: candidatePaths)
    return withExtendedLifetime(loader) { loader.probeResult }
  }

  /// Checks whether the loaded library exposes `symbolName`, keeping the handle alive throughout.
  package func hasSymbol(_ symbolName: String) -> Bool {
    withExtendedLifetime(self) {
      libraryBox?.hasSymbol(symbolName) ?? false
    }
  }

  /// Returns whether a complete native `accesskit-c` handle or bundled static archive is resident.
  package func canDeliverNativeUpdates() -> Bool {
    withExtendedLifetime(self) { libraryBox != nil && probeResult.isAvailable }
  }

  internal static func loadDefaultCandidates(
    envOverride: String? = AccessKitLibraryLoader.envOverridePath()
  ) -> (box: AccessKitLibraryBox?, probeResult: AccessKitProbeResult) {
    let discovery = AccessKitLibraryLoader.discoverDefault(
      envOverride: envOverride,
      acceptDynamic: Self.acceptDynamicSymbols,
      acceptBundled: Self.acceptBundledSymbols
    )
    if let match = discovery.match {
      let result = AccessKitProbeResult(
        isAvailable: true,
        loadedPath: match.path,
        symbols: match.value,
        probedCandidates: discovery.probedCandidates
      )
      return (match.box, result)
    }
    let result = AccessKitProbeResult(
      isAvailable: false,
      loadedPath: nil,
      symbols: nil,
      probedCandidates: discovery.probedCandidates
    )
    return (nil, result)
  }

  private static func acceptDynamicSymbols(_ box: AccessKitLibraryBox) -> AccessKitSymbolTable? {
    let table = Self.inspectDynamicSymbols(box: box)
    return table.isComplete ? table : nil
  }

  private static func acceptBundledSymbols(
    _ bundled: AccessKitLibraryLoader.LoadedLibrary
  ) -> AccessKitSymbolTable? {
    guard let box = bundled.libraryBox else { return nil }
    let table = AccessKitSymbolTable(
      hasNodeNew: bundled.symbols.hasNodeNew,
      hasNodeFree: box.hasSymbol("accesskit_node_free"),
      hasTreeNew: bundled.symbols.hasTreeNew,
      hasTreeUpdateFree: bundled.symbols.hasTreeUpdateFree,
      hasPlatformAdapterUpdate: bundled.symbols.hasAllPlatformAdapterSymbols
    )
    return table.isComplete ? table : nil
  }

  private static func inspectDynamicSymbols(box: AccessKitLibraryBox) -> AccessKitSymbolTable {
    let (symbols, _) = AccessKitLibraryLoader.resolveProcs(from: box)
    return AccessKitSymbolTable(
      hasNodeNew: symbols.hasNodeNew,
      hasNodeFree: box.hasSymbol("accesskit_node_free"),
      hasTreeNew: symbols.hasTreeNew,
      hasTreeUpdateFree: symbols.hasTreeUpdateFree,
      hasPlatformAdapterUpdate: symbols.isComplete
    )
  }
}

/// Cumulative delivery and incremental-encoding metrics tracked by `AccessKitAdapter`.
@frozen
package struct AccessKitDeliveryStats: BitwiseCopyable, Sendable, Equatable {
  package var treesSubmitted: UInt64 = 0
  package var updatesEmitted: UInt64 = 0
  package var noopSubmissions: UInt64 = 0
  package var totalNodesEncoded: UInt64 = 0
  package var totalNodesRemoved: UInt64 = 0
  package var totalWireBytesEncoded: UInt64 = 0
  package var nativeAvailable: Bool = false
  package var nativeDeliveries: UInt64 = 0
  package var headlessDeliveries: UInt64 = 0

  package init() {}
}

/// Incremental accessibility bridge maintaining the previous `SemanticTree`, emitting minimal
/// `AccessKitEncodedUpdate` deltas, and tracking delivery statistics cleanly.
package struct AccessKitAdapter: Sendable {
  package private(set) var previousTree: SemanticTree?
  package private(set) var isActive: Bool
  private var metrics: AccessKitDeliveryStats
  private let initialNativeCount: UInt64

  /// Activation may deliver a snapshot between submissions, including after the last commit.
  package var stats: AccessKitDeliveryStats {
    var result = metrics
    if let liveDriver {
      result.nativeDeliveries = liveDriver.nativeDeliveryCount &- initialNativeCount
    }
    return result
  }
  package private(set) var lastUpdate: AccessKitEncodedUpdate?
  package let isNativeLibraryAvailable: Bool
  package let liveDriver: AccessKitLiveDriver?

  package var onAction: AccessKitActionCallback? {
    didSet {
      liveDriver?.setActionCallback(onAction)
    }
  }

  private let loader: AccessKitDynamicLoader?

  package init(
    liveDriver: AccessKitLiveDriver? = nil,
    active: Bool = true,
    onAction: AccessKitActionCallback? = nil
  ) {
    self.init(
      loader: nil,
      liveDriver: liveDriver,
      active: active,
      onAction: onAction
    )
  }

  package init(
    loader: AccessKitDynamicLoader?,
    liveDriver: AccessKitLiveDriver? = nil,
    active: Bool = true,
    onAction: AccessKitActionCallback? = nil
  ) {
    let available =
      (liveDriver?.isNativeDeliveryCapable ?? false)
      || (loader?.canDeliverNativeUpdates() ?? false)
    self.previousTree = nil
    self.isActive = active
    var initialStats = AccessKitDeliveryStats()
    initialStats.nativeAvailable = available
    self.metrics = initialStats
    self.initialNativeCount = liveDriver?.nativeDeliveryCount ?? 0
    self.lastUpdate = nil
    self.loader = loader
    self.liveDriver = liveDriver
    self.onAction = onAction
    self.isNativeLibraryAvailable = available
    if let onAction {
      liveDriver?.setActionCallback(onAction)
    }
  }

  /// Routes an incoming accessibility action through `liveDriver` (when attached) or `onAction`.
  @discardableResult
  package func dispatchIncomingAction(_ action: AccessKitIncomingAction) -> Bool {
    if let liveDriver {
      return liveDriver.dispatchIncomingAction(action)
    }
    guard let onAction else { return false }
    onAction(action)
    return true
  }

  package mutating func activate() {
    isActive = true
  }

  package mutating func deactivate() {
    isActive = false
    previousTree = nil
    lastUpdate = nil
  }

  package mutating func resetBaseline() {
    previousTree = nil
    lastUpdate = nil
  }

  /// Reinstalls a provider from the current snapshot, even if no app commit occurred on show.
  package func attachCurrentTree(windowHandle: UInt) {
    guard let tree = previousTree, isActive, let liveDriver else { return }
    let snapshot = AccessKitEncodedUpdate.encode(
      .init(from: nil, to: tree), sequenceNumber: metrics.updatesEmitted
    )
    liveDriver.attachNativeAdapter(windowHandle: windowHandle, initialUpdate: snapshot)
  }

  /// Submits a new `SemanticTree`, returning a minimal `AccessKitEncodedUpdate` on change.
  @discardableResult
  package mutating func submit(
    _ tree: SemanticTree, attachingWindow: UInt? = nil
  ) -> AccessKitEncodedUpdate? {
    metrics.treesSubmitted += 1
    guard isActive else {
      metrics.noopSubmissions += 1
      return nil
    }

    let isInitial = previousTree == nil
    let changes = AccessKitTreeDiff(from: previousTree, to: tree)
    guard !changes.semantic.isEmpty else {
      metrics.noopSubmissions += 1
      return nil
    }

    let nextSeq = metrics.updatesEmitted + 1
    let update = AccessKitEncodedUpdate.encode(changes, sequenceNumber: nextSeq)

    previousTree = tree
    lastUpdate = update
    metrics.updatesEmitted = nextSeq
    metrics.totalNodesEncoded += UInt64(update.nodes.count)
    metrics.totalNodesRemoved += UInt64(update.removedNodeIDs.count)
    metrics.totalWireBytesEncoded += UInt64(update.wireBytes.count)
    metrics.nativeAvailable =
      (liveDriver?.isNativeDeliveryCapable ?? false)
      || (loader?.canDeliverNativeUpdates() ?? false)
    if let liveDriver, let attachingWindow, isInitial {
      if !liveDriver.attachNativeAdapter(windowHandle: attachingWindow, initialUpdate: update) {
        metrics.headlessDeliveries += 1
      }
    } else if let liveDriver, liveDriver.isAttachedToNativeAdapter {
      // Inactive adapters retain the snapshot for activation, not a headless delivery.
      liveDriver.deliverUpdate(update, tree: tree)
    } else {
      metrics.headlessDeliveries += 1
    }
    return update
  }
}
