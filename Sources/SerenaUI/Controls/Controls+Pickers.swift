public import Observation
private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
private import SerenaLayout
public import SerenaRuntime
private import SerenaText

// MARK: - ControlAxis & Option Types

/// Layout orientation axis for multi-option controls such as `RadioGroup`.
@frozen
public enum ControlAxis: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case vertical = 0
  case horizontal = 1
}

/// Option descriptor used by `RadioGroup` and typed-array `Picker` convenience overloads.
public struct RadioOption<Value: Hashable & Sendable>: Sendable, Equatable, Hashable {
  public let value: Value
  public let label: String
  public let isDisabled: Bool

  public init(value: Value, label: String, isDisabled: Bool = false) {
    self.value = value
    self.label = label
    self.isDisabled = isDisabled
  }
}

/// Semantic alias for options passed to `Picker(_:selection:options:)`.
public typealias PickerOption<Value: Hashable & Sendable> = RadioOption<Value>

// MARK: - Declarative .tag(_:) Support

private protocol OptionalTagBridge {
  static func wrapIfMatching(_ box: any Hashable & Sendable) -> Self?
}

extension Optional: OptionalTagBridge {
  fileprivate static func wrapIfMatching(_ box: any Hashable & Sendable) -> Self? {
    if let exact = box as? Self { return exact }
    if let wrapped = box as? Wrapped { return .some(wrapped) }
    return nil
  }
}

internal struct AnyTagValue: Sendable {
  private let box: any Hashable & Sendable

  internal init<V: Hashable & Sendable>(_ value: V) {
    self.box = value
  }

  internal func match<V: Hashable & Sendable>(as _: V.Type = V.self) -> V? {
    if let exact = box as? V { return exact }
    if let optType = V.self as? any OptionalTagBridge.Type,
      let bridged = optType.wrapIfMatching(box) as? V
    {
      return bridged
    }
    return nil
  }
}

internal struct CollectedTaggedOption {
  let tag: AnyTagValue
  let labelView: AnyView
  let textLabel: String
  let isDisabled: Bool
}

@AppActor
internal final class PickerTagCollector {
  internal var items: [CollectedTaggedOption] = []
}

/// Primitive wrapper tagging a view with a `Hashable & Sendable` selection value for declarative
/// `Picker` (and future selection containers).
internal struct TaggedView<Content: View, Tag: Hashable & Sendable>: PrimitiveView, ViewLowerable {
  let content: Content
  let tagValue: Tag

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if let collector = session.activeTagCollector {
      let explicitDisabled =
        overlayPatch?.assigned.contains(.disabled) == true
        ? (overlayPatch?.disabled ?? false) : false
      let envDisabled = !session.environment.isEnabled
      var probeSession = LoweringSession(
        environment: session.environment,
        focusedNodeID: nil,
        pressedNodeID: nil,
        cache: session.cache,
        isCommit: false,
        accessRecorder: nil
      )
      let probed = probeSession.lowerView(content, path: path, overlayPatch: overlayPatch)
      let extractedText = Self.extractText(from: probed)
      let innerDisabled = probed.first?.semantic.states.contains(.disabled) == true
      let isDisabled = explicitDisabled || envDisabled || innerDisabled
      collector.items.append(
        CollectedTaggedOption(
          tag: AnyTagValue(tagValue),
          labelView: AnyView(content),
          textLabel: extractedText,
          isDisabled: isDisabled
        )
      )
      return []
    }
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let boxed = AnyHashable(tagValue)
    for idx in nodes.indices {
      nodes[idx].selectionTag = boxed
    }
    return nodes
  }

  private static func extractText(from nodes: [LoweredNode]) -> String {
    var parts: [String] = []
    var stack = Array(nodes.reversed())
    while let node = stack.popLast() {
      if let text = node.descriptor.text?.0, !text.isEmpty {
        parts.append(text)
      } else if node.children.isEmpty, let label = node.semantic.label, !label.isEmpty {
        parts.append(label)
      } else {
        for child in node.children.reversed() {
          stack.append(child)
        }
      }
    }
    return parts.joined(separator: " ")
  }
}

extension View {
  /// Associates a hashable selection tag with this view inside a declarative `Picker`.
  public func tag<V: Hashable & Sendable>(_ tag: V) -> some View {
    TaggedView(content: self, tagValue: tag)
  }
}

// MARK: - RadioGroup

/// Single-selection radio button group supporting vertical/horizontal layouts, concentric GPU
/// circle indicators, and Up/Down/Left/Right keyboard navigation skipping disabled options.
public struct RadioGroup<Value: Hashable & Sendable>: View {
  internal let title: String?
  internal let options: [RadioOption<Value>]
  internal let selection: Binding<Value>
  internal let axis: ControlAxis
  internal let spacing: Float?
  public init(
    _ title: String? = nil,
    options: [RadioOption<Value>],
    selection: Binding<Value>,
    axis: ControlAxis = .vertical,
    spacing: Float? = nil
  ) {
    self.title = title
    self.options = options
    self.selection = selection
    self.axis = axis
    self.spacing = spacing.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
  }

  @AppActor
  public var body: some View {
    ChoiceGroup(
      title: title, selection: selection,
      options: options.map {
        ResolvedPickerOption(
          value: $0.value, labelView: nil, textLabel: $0.label, isDisabled: $0.isDisabled
        )
      },
      segmented: false, axis: axis, spacing: spacing
    )
  }

  @AppActor
  internal static func handleNavigationKey(
    _ key: KeyEvent,
    fallbackIndex: Int,
    options: [RadioOption<Value>],
    selection: Binding<Value>,
    focus: FocusState<Int?>.Binding? = nil,
    rightToLeft: Bool = false
  ) -> Bool {
    let count = options.count
    guard count > 0 else { return false }
    let current = selection.wrappedValue
    var start = options.firstIndex { $0.value == current && !$0.isDisabled } ?? fallbackIndex
    let delta: Int
    switch key.code {
    case .space, .enter, .numpadEnter:
      // Arrow input can select a different option before the next commit updates
      // the focused action. That option is already selected.
      return focus != nil && start != fallbackIndex
    case .arrowDown: delta = 1
    case .arrowUp: delta = -1
    case .arrowRight: delta = rightToLeft ? -1 : 1
    case .arrowLeft: delta = rightToLeft ? 1 : -1
    case .home where focus != nil:
      start = -1
      delta = 1
    case .end where focus != nil:
      start = count
      delta = -1
    default: return false
    }
    for step in 1...count {
      let idx = ((start + delta * step) % count + count) % count
      if !options[idx].isDisabled {
        focus?.store.value = idx
        if current != options[idx].value { selection.wrappedValue = options[idx].value }
        return true
      }
    }
    return false
  }
}

// MARK: - PickerMenuState & Picker

/// Observable open/closed state holder for `.menu` `Picker` controls.
@AppActor
@Observable
public final class PickerMenuState {
  public var isExpanded: Bool
  public init(isExpanded: Bool = false) { self.isExpanded = isExpanded }
}

internal struct ResolvedPickerOption<SelectionValue: Hashable & Sendable> {
  let value: SelectionValue
  let labelView: AnyView?
  let textLabel: String
  let isDisabled: Bool
}

/// Multi-style declarative selection control supporting `@ViewBuilder` + `.tag(_:)`, typed
/// `PickerOption` arrays, and `@Environment(\.pickerStyle)` (`.automatic`, `.segmented`, `.menu`,
/// `.inline`, `.radioGroup`, `.tabs`, and custom `PickerStyle`).
public struct Picker<
  Label: View,
  SelectionValue: Hashable & Sendable,
  Content: View
>: PrimitiveView, ViewLowerable {
  internal enum OptionSource {
    case declarative(Content)
    case array([PickerOption<SelectionValue>])
  }

  internal enum ExpansionSource {
    case automatic
    case binding(Binding<Bool>)
    case state(PickerMenuState)
  }

  internal let title: String?
  internal let selection: Binding<SelectionValue>
  internal let labelView: Label
  internal let provenance: SourceProvenance
  internal let optionSource: OptionSource
  internal let expansionSource: ExpansionSource

  /// Declarative `@ViewBuilder` initializer with a string title (`Label == Text`).
  public init(
    _ title: String,
    selection: Binding<SelectionValue>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Label == Text {
    self.title = title
    self.selection = selection
    self.labelView = Text(title, fileID: fileID, line: line, column: column)
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.optionSource = .declarative(content())
    self.expansionSource = .automatic
  }

  /// Declarative `@ViewBuilder` initializer with a custom `label` view.
  public init(
    selection: Binding<SelectionValue>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content,
    @ViewBuilder label: () -> Label
  ) {
    let builtLabel = label()
    self.title = (builtLabel as? Text)?.content
    self.selection = selection
    self.labelView = builtLabel
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.optionSource = .declarative(content())
    self.expansionSource = .automatic
  }

  /// Additive typed-array convenience initializer with optional external menu expansion binding.
  public init(
    _ title: String? = nil,
    selection: Binding<SelectionValue>,
    options: [PickerOption<SelectionValue>],
    isExpanded: Binding<Bool>? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) where Label == EmptyView, Content == EmptyView {
    self.title = title
    self.selection = selection
    self.labelView = EmptyView()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.optionSource = .array(options)
    self.expansionSource = isExpanded.map(ExpansionSource.binding) ?? .automatic
  }

  /// Additive typed-array convenience initializer wired to an explicit `PickerMenuState`.
  public init(
    _ title: String? = nil,
    selection: Binding<SelectionValue>,
    options: [PickerOption<SelectionValue>],
    menuState: PickerMenuState,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) where Label == EmptyView, Content == EmptyView {
    self.title = title
    self.selection = selection
    self.labelView = EmptyView()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.optionSource = .array(options)
    self.expansionSource = .state(menuState)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let explicit =
      overlayPatch?.assigned.contains(.disabled) == true ? (overlayPatch?.disabled ?? false) : false
    let disabled = explicit || !session.environment.isEnabled
    let theme = session.environment.theme
    let style = session.environment.pickerStyle
    let resolved = resolveOptions(in: &session, path: path)

    switch style.builtInKind {
    case .automatic, .menu:
      return lowerMenu(
        options: resolved,
        disabled: disabled,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .segmented, .radioGroup:
      return session.lowerView(
        ChoiceGroup(
          title: title, selection: selection, options: resolved,
          segmented: style.builtInKind == .segmented, axis: .vertical, spacing: nil
        ),
        path: path, overlayPatch: overlayPatch
      )
    case .inline:
      return session.lowerView(
        inlineView(options: resolved, disabled: disabled, theme: theme),
        path: path,
        overlayPatch: overlayPatch
      )
    case .tabs:
      return session.lowerView(
        tabsView(options: resolved, disabled: disabled, theme: theme),
        path: path,
        overlayPatch: overlayPatch
      )
    case nil:
      let config = makeStyleConfiguration(options: resolved, disabled: disabled)
      return session.lowerView(
        style.makeBody(configuration: config),
        path: path,
        overlayPatch: overlayPatch
      )
    }
  }

  @AppActor
  private func resolveOptions(
    in session: inout LoweringSession,
    path: StructuralPath
  ) -> [ResolvedPickerOption<SelectionValue>] {
    switch optionSource {
    case .array(let array):
      return array.map { opt in
        ResolvedPickerOption(
          value: opt.value,
          labelView: nil,
          textLabel: opt.label,
          isDisabled: opt.isDisabled
        )
      }
    case .declarative(let content):
      let collector = PickerTagCollector()
      var collectSession = LoweringSession(
        environment: session.environment,
        focusedNodeID: nil,
        pressedNodeID: nil,
        cache: session.cache,
        isCommit: false,
        accessRecorder: session.accessRecorder
      )
      collectSession.activeTagCollector = collector
      _ = collectSession.lowerView(
        content, path: path.child(tag: 0x29, value: 0), overlayPatch: nil)
      return collector.items.compactMap { item in
        guard let matched = item.tag.match(as: SelectionValue.self) else { return nil }
        return ResolvedPickerOption(
          value: matched,
          labelView: item.labelView,
          textLabel: item.textLabel,
          isDisabled: item.isDisabled
        )
      }
    }
  }
}
