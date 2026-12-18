package import SerenaCore
public import SerenaLayout

/// Stable 64-bit identifier for a node in Serena's unified semantic and accessibility tree.
@frozen
public struct SemanticNodeID:
  RawRepresentable, ExpressibleByIntegerLiteral, BitwiseCopyable, Sendable, Equatable, Hashable,
  Comparable, CustomStringConvertible
{
  public let rawValue: UInt64

  @inlinable
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  public init(_ rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  public init(integerLiteral value: UInt64) {
    self.rawValue = value
  }

  @inlinable
  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  public var description: String {
    "SemanticNodeID(\(rawValue))"
  }
}

/// Cross-platform semantic role for accessibility providers and the agent `--tree` command.
@frozen
public enum SemanticRole: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case window = 0
  case group = 1
  case button = 2
  case switchControl = 3
  case checkbox = 4
  case radio = 5
  case text = 6
  case textField = 7
  case multilineTextField = 8
  case link = 9
  case list = 10
  case listItem = 11
  case scrollView = 12
  case slider = 13
  case dialog = 14
  case menu = 15
  case menuItem = 16
  case tabList = 17
  case tab = 18
  case image = 19
  case heading = 20
  case toolbar = 21
  case separator = 22
  case table = 23
  case row = 24
  case cell = 25
  case generic = 26
  case webArea = 27

  /// Deterministic canonical role name used in JSON tree dumps and agent diagnostics.
  package var jsonName: String {
    switch self {
    case .window: return "window"
    case .group: return "group"
    case .button: return "button"
    case .switchControl: return "switch"
    case .checkbox: return "checkbox"
    case .radio: return "radio"
    case .text: return "text"
    case .textField: return "text-field"
    case .multilineTextField: return "multiline-text-field"
    case .link: return "link"
    case .list: return "list"
    case .listItem: return "list-item"
    case .scrollView: return "scroll-view"
    case .slider: return "slider"
    case .dialog: return "dialog"
    case .menu: return "menu"
    case .menuItem: return "menu-item"
    case .tabList: return "tab-list"
    case .tab: return "tab"
    case .image: return "image"
    case .heading: return "heading"
    case .toolbar: return "toolbar"
    case .separator: return "separator"
    case .table: return "table"
    case .row: return "row"
    case .cell: return "cell"
    case .generic: return "generic"
    case .webArea: return "web-area"
    }
  }
}

/// Interactive accessibility action supported by a `SemanticNode`.
public enum SemanticAction: Sendable, Equatable, Hashable {
  case press
  case focus
  case blur
  case setValue
  case increment
  case decrement
  case scrollIntoView
  case expand
  case collapse
  case select
  case showContextMenu
  case custom(String)

  /// Deterministic canonical name for JSON serialization and diagnostics.
  package var jsonName: String {
    switch self {
    case .press: return "press"
    case .focus: return "focus"
    case .blur: return "blur"
    case .setValue: return "set-value"
    case .increment: return "increment"
    case .decrement: return "decrement"
    case .scrollIntoView: return "scroll-into-view"
    case .expand: return "expand"
    case .collapse: return "collapse"
    case .select: return "select"
    case .showContextMenu: return "show-context-menu"
    case .custom(let name): return "custom:\(name)"
    }
  }
}

/// Bitflag state set describing interactive, selection, and visibility properties of a node.
@frozen
public struct SemanticStates: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt32

  @inlinable
  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  public static let focusable = Self(rawValue: 1 << 0)
  public static let focused = Self(rawValue: 1 << 1)
  public static let disabled = Self(rawValue: 1 << 2)
  public static let checked = Self(rawValue: 1 << 3)
  public static let mixed = Self(rawValue: 1 << 4)
  public static let expanded = Self(rawValue: 1 << 5)
  public static let selected = Self(rawValue: 1 << 6)
  public static let readOnly = Self(rawValue: 1 << 7)
  public static let hidden = Self(rawValue: 1 << 8)
  public static let modal = Self(rawValue: 1 << 9)
  public static let busy = Self(rawValue: 1 << 10)
  public static let invalid = Self(rawValue: 1 << 11)

  /// Ordered canonical state names in ascending bit order for deterministic JSON encoding.
  package var labels: [String] {
    var result: [String] = []
    if contains(.focusable) { result.append("focusable") }
    if contains(.focused) { result.append("focused") }
    if contains(.disabled) { result.append("disabled") }
    if contains(.checked) { result.append("checked") }
    if contains(.mixed) { result.append("mixed") }
    if contains(.expanded) { result.append("expanded") }
    if contains(.selected) { result.append("selected") }
    if contains(.readOnly) { result.append("read-only") }
    if contains(.hidden) { result.append("hidden") }
    if contains(.modal) { result.append("modal") }
    if contains(.busy) { result.append("busy") }
    if contains(.invalid) { result.append("invalid") }
    return result
  }
}

/// Announcement priority for live regions when node label or value text changes.
@frozen
public enum LiveRegionPoliteness:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case off = 0
  case polite = 1
  case assertive = 2

  package var jsonName: String {
    switch self {
    case .off: return "off"
    case .polite: return "polite"
    case .assertive: return "assertive"
    }
  }
}

/// A semantic node shared by native accessibility providers and headless or live inspection.
public struct SemanticNode: Sendable, Equatable {
  public var id: SemanticNodeID
  public var key: String?
  public var role: SemanticRole
  public var label: String?
  public var value: String?
  public var description: String?
  public var bounds: LayoutRect
  public var states: SemanticStates
  public var supportedActions: [SemanticAction]
  public var liveRegion: LiveRegionPoliteness
  public var setIndex: Int?
  public var setSize: Int?
  /// Ordered UTF-8 byte offsets. Secure fields have no exposed selection.
  public var textSelection: Range<Int>?
  package var textLayout: SemanticTextLayout?
  package var provenance: SourceProvenance
  public var children: [SemanticNodeID]

  package init(
    id: SemanticNodeID,
    key: String? = nil,
    role: SemanticRole,
    label: String? = nil,
    value: String? = nil,
    description: String? = nil,
    bounds: LayoutRect = .zero,
    states: SemanticStates = [],
    supportedActions: [SemanticAction] = [],
    liveRegion: LiveRegionPoliteness = .off,
    setIndex: Int? = nil,
    setSize: Int? = nil,
    textSelection: Range<Int>? = nil,
    textLayout: SemanticTextLayout? = nil,
    provenance: SourceProvenance? = nil,
    children: [SemanticNodeID] = [],
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.id = id
    self.key = key
    self.role = role
    self.label = label
    self.value = value
    self.description = description
    self.bounds = bounds
    self.states = states
    self.supportedActions = supportedActions
    self.liveRegion = liveRegion
    self.setIndex = setIndex
    self.setSize = setSize
    self.textSelection = textSelection
    self.textLayout = textLayout
    self.provenance =
      provenance ?? SourceProvenance(fileID: fileID, line: line, column: column)
    self.children = children
  }

  /// Whether this node can receive keyboard focus on its own (ignoring ancestor state).
  public var isFocusable: Bool {
    states.contains(.focusable) && !states.contains(.disabled) && !states.contains(.hidden)
  }

  /// Whether this node acts as a visible, enabled modal focus-trap boundary.
  package var isModalScope: Bool {
    states.contains(.modal) && !states.contains(.hidden) && !states.contains(.disabled)
  }
}

/// Complete snapshot of Serena's semantic and accessibility tree for one window or view hierarchy.
public struct SemanticTree: Sendable, Equatable {
  public var rootID: SemanticNodeID
  public var focusedID: SemanticNodeID?
  public var nodes: [SemanticNodeID: SemanticNode]

  package init(
    rootID: SemanticNodeID,
    focusedID: SemanticNodeID? = nil,
    nodes: [SemanticNodeID: SemanticNode] = [:]
  ) {
    self.rootID = rootID
    self.focusedID = focusedID
    self.nodes = nodes
  }

  package init(
    rootID: SemanticNodeID,
    focusedID: SemanticNodeID? = nil,
    nodeList: [SemanticNode]
  ) {
    var map: [SemanticNodeID: SemanticNode] = [:]
    map.reserveCapacity(nodeList.count)
    for node in nodeList {
      map[node.id] = node
    }
    self.rootID = rootID
    self.focusedID = focusedID
    self.nodes = map
  }

  /// Looks up a node by its stable `SemanticNodeID`.
  public func node(for id: SemanticNodeID) -> SemanticNode? {
    nodes[id]
  }

  /// Deterministically looks up a node by author `key`, preferring pre-order reachable nodes.
  public func node(forKey key: String) -> SemanticNode? {
    var found: SemanticNode?
    traversePreOrder { node, _ in
      if found == nil && node.key == key {
        found = node
      }
    }
    if let found {
      return found
    }
    var fallback: SemanticNode?
    for node in nodes.values where node.key == key {
      if let existing = fallback {
        if node.id < existing.id {
          fallback = node
        }
      } else {
        fallback = node
      }
    }
    return fallback
  }

  /// Returns all reachable nodes matching `role` in cycle-safe pre-order.
  public func nodes(withRole role: SemanticRole) -> [SemanticNode] {
    var matches: [SemanticNode] = []
    traversePreOrder { node, _ in
      if node.role == role {
        matches.append(node)
      }
    }
    return matches
  }

  /// Iterative, cycle-safe pre-order depth-first traversal from `startID` (default `rootID`).
  package func traversePreOrder(
    from startID: SemanticNodeID? = nil,
    skipHiddenSubtrees: Bool = false,
    skipDisabledSubtrees: Bool = false,
    _ visit: (SemanticNode, Int) -> Void
  ) {
    let entryID = startID ?? rootID
    var visited: Set<SemanticNodeID> = []
    var stack: [(id: SemanticNodeID, depth: Int)] = [(entryID, 0)]

    while let current = stack.popLast() {
      guard visited.insert(current.id).inserted,
        let node = nodes[current.id]
      else {
        continue
      }
      if skipHiddenSubtrees && node.states.contains(.hidden) {
        continue
      }
      if skipDisabledSubtrees && node.states.contains(.disabled) {
        continue
      }
      visit(node, current.depth)
      let childDepth = current.depth + 1
      for childID in node.children.reversed() where !visited.contains(childID) {
        stack.append((childID, childDepth))
      }
    }
  }

  /// Returns all nodes reachable from `startID` in cycle-safe pre-order.
  public func preOrderNodes(
    from startID: SemanticNodeID? = nil,
    skipHiddenSubtrees: Bool = false,
    skipDisabledSubtrees: Bool = false
  ) -> [SemanticNode] {
    var result: [SemanticNode] = []
    traversePreOrder(
      from: startID,
      skipHiddenSubtrees: skipHiddenSubtrees,
      skipDisabledSubtrees: skipDisabledSubtrees
    ) { node, _ in
      result.append(node)
    }
    return result
  }

  /// Returns the parent of `targetID` in the cycle-safe tree rooted at `rootID`, or `nil`.
  public func parent(of targetID: SemanticNodeID) -> SemanticNodeID? {
    guard targetID != rootID else { return nil }
    var parentID: SemanticNodeID?
    traversePreOrder { node, _ in
      if parentID == nil && node.children.contains(targetID) {
        parentID = node.id
      }
    }
    return parentID
  }

  /// Returns whether `candidateID` is reachable within the subtree of `ancestorID`.
  package func isInSubtree(
    _ candidateID: SemanticNodeID,
    of ancestorID: SemanticNodeID,
    skipHiddenSubtrees: Bool = false,
    skipDisabledSubtrees: Bool = false
  ) -> Bool {
    var found = false
    traversePreOrder(
      from: ancestorID,
      skipHiddenSubtrees: skipHiddenSubtrees,
      skipDisabledSubtrees: skipDisabledSubtrees
    ) { node, _ in
      if node.id == candidateID {
        found = true
      }
    }
    return found
  }

  /// Returns whether `id` is reachable from `rootID` without passing through any `.hidden` node.
  public func isVisible(_ id: SemanticNodeID) -> Bool {
    isInSubtree(id, of: rootID, skipHiddenSubtrees: true)
  }

  /// Returns whether `id` is reachable from `rootID` without passing through `.hidden` or
  /// `.disabled` ancestors (including `id` itself).
  public func isInteractive(_ id: SemanticNodeID) -> Bool {
    isInSubtree(id, of: rootID, skipHiddenSubtrees: true, skipDisabledSubtrees: true)
  }

  /// Returns the frontmost (last in pre-order) interactive `.modal` node ID, excluding `ignoring`.
  package func topmostModalScopeID(ignoring: Set<SemanticNodeID> = []) -> SemanticNodeID? {
    var topmost: SemanticNodeID?
    traversePreOrder(skipHiddenSubtrees: true, skipDisabledSubtrees: true) { node, _ in
      if node.isModalScope && !ignoring.contains(node.id) {
        topmost = node.id
      }
    }
    return topmost
  }
}
