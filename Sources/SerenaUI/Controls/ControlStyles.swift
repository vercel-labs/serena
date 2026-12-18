// MARK: - SubmitLabel, ButtonRole, & ButtonSizing

/// Semantic Return-key label for text input controls propagated via `@Environment(\.submitLabel)`.
@frozen
public enum SubmitLabel: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case done = 0
  case go = 1
  case send = 2
  case join = 3
  case route = 4
  case search = 5
  case `return` = 6
  case next = 7
  case `continue` = 8
}

/// Environment action triggered when submitting a single-line text input via Return/Enter.
public struct SubmitAction: Sendable, Equatable {
  private final class Storage: Sendable {
    let action: @UIActor () -> Void
    init(_ action: @escaping @UIActor () -> Void) { self.action = action }
  }

  private let storage: Storage

  public init(_ action: @escaping @UIActor () -> Void) {
    self.storage = Storage(action)
  }

  @UIActor
  public func callAsFunction() { storage.action() }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.storage === rhs.storage }
}

/// Semantic role describing a button's intent (such as destructive deletion or cancellation).
@frozen
public enum ButtonRole: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case destructive = 0
  case cancel = 1
}

/// Sizing behavior for `Button` propagated via `@Environment(\.buttonSizing)`.
@frozen
public enum ButtonSizing: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case automatic = 0
  case flexible = 1
  case fitted = 2
}

// MARK: - Generic ErasedControlStyle Box

internal enum StyleBoxEquality {
  static func valuesEqual<T>(_ lhs: T, _ rhs: Any) -> Bool {
    guard let lhsEq = lhs as? any Equatable else { return false }
    return openEqual(lhsEq, rhs)
  }

  private static func openEqual<T: Equatable>(_ lhs: T, _ rhs: Any) -> Bool {
    guard let rhsTyped = rhs as? T else { return false }
    return lhs == rhsTyped
  }
}

/// Single-word type-erased control style storage shared across all six control style wrappers.
internal struct ErasedControlStyle<Configuration, Kind: Sendable & Equatable>: Sendable, Equatable {
  private final class Storage: Sendable {
    let typeID: ObjectIdentifier
    let boxed: any Sendable
    let builtInKind: Kind?
    let makeBodyClosure: @UIActor (Configuration) -> AnyView

    init<S: Sendable>(
      _ style: S,
      builtInKind: Kind?,
      makeBody: @escaping @UIActor (Configuration) -> AnyView
    ) {
      self.typeID = ObjectIdentifier(S.self)
      self.boxed = style
      self.builtInKind = builtInKind
      self.makeBodyClosure = makeBody
    }
  }

  private let storage: Storage

  internal init<S: Sendable>(
    _ style: S,
    builtInKind: Kind? = nil,
    makeBody: @escaping @UIActor (Configuration) -> AnyView
  ) {
    self.storage = Storage(style, builtInKind: builtInKind, makeBody: makeBody)
  }

  internal var builtInKind: Kind? { storage.builtInKind }

  @UIActor
  internal func makeBody(configuration: Configuration) -> AnyView {
    storage.makeBodyClosure(configuration)
  }

  internal static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    guard lhs.storage.typeID == rhs.storage.typeID else { return false }
    return StyleBoxEquality.valuesEqual(lhs.storage.boxed, rhs.storage.boxed)
  }
}

// MARK: - ButtonStyle

/// Configuration passed to `ButtonStyle.makeBody(configuration:)`.
public struct ButtonStyleConfiguration {
  public let label: AnyView
  public let role: ButtonRole?
  public let isPressed: Bool

  public init(label: AnyView, role: ButtonRole? = nil, isPressed: Bool = false) {
    self.label = label
    self.role = role
    self.isPressed = isPressed
  }
}

/// Protocol customizing the appearance and layout of `Button` views via `.buttonStyle(_:)`.
public protocol ButtonStyle: Sendable {
  associatedtype Body: View
  @ViewBuilder @UIActor func makeBody(configuration: ButtonStyleConfiguration) -> Body
}

internal enum BuiltInButtonStyleKind: BitwiseCopyable, Sendable, Hashable {
  case automatic, plain, bordered, borderedProminent, borderless
  case glass(Glass)
  case glassProminent
}

/// Type-erased `ButtonStyle` stored in `EnvironmentValues.buttonStyle` (1 pointer word).
public struct AnyButtonStyle: ButtonStyle, Sendable, Equatable {
  internal static let automaticSingleton = Self(AutomaticButtonStyle(), kind: .automatic)
  internal static let plainSingleton = Self(PlainButtonStyle(), kind: .plain)
  internal static let borderedSingleton = Self(BorderedButtonStyle(), kind: .bordered)
  internal static let borderedProminentSingleton = Self(
    BorderedProminentButtonStyle(), kind: .borderedProminent
  )
  internal static let borderlessSingleton = Self(BorderlessButtonStyle(), kind: .borderless)
  private static let glassSingleton = Self(GlassButtonStyle(), kind: .glass(.regular))
  private static let prominentGlassSingleton = Self(
    GlassProminentButtonStyle(), kind: .glassProminent)

  private let erased: ErasedControlStyle<ButtonStyleConfiguration, BuiltInButtonStyleKind>

  private init<S: ButtonStyle>(_ style: S, kind: BuiltInButtonStyleKind?) {
    self.erased = ErasedControlStyle(style, builtInKind: kind) {
      AnyView(style.makeBody(configuration: $0))
    }
  }

  public init<S: ButtonStyle>(_ style: S) {
    if let existing = style as? Self {
      self = existing
    } else if style is AutomaticButtonStyle {
      self = Self.automaticSingleton
    } else if style is PlainButtonStyle {
      self = Self.plainSingleton
    } else if style is BorderedButtonStyle {
      self = Self.borderedSingleton
    } else if style is BorderedProminentButtonStyle {
      self = Self.borderedProminentSingleton
    } else if style is BorderlessButtonStyle {
      self = Self.borderlessSingleton
    } else if let style = style as? GlassButtonStyle {
      self = style.glass == .regular ? Self.glassSingleton : Self(style, kind: .glass(style.glass))
    } else if style is GlassProminentButtonStyle {
      self = Self.prominentGlassSingleton
    } else {
      self.init(style, kind: nil)
    }
  }

  internal var builtInKind: BuiltInButtonStyleKind? { erased.builtInKind }

  @UIActor
  public func makeBody(configuration: ButtonStyleConfiguration) -> AnyView {
    erased.makeBody(configuration: configuration)
  }
}

// MARK: - ToggleStyle

/// Configuration passed to `ToggleStyle.makeBody(configuration:)`.
public struct ToggleStyleConfiguration {
  public let label: AnyView
  public let isOn: Binding<Bool>

  public init(label: AnyView, isOn: Binding<Bool>) {
    self.label = label
    self.isOn = isOn
  }
}

/// Protocol customizing the appearance and behavior of `Toggle` views via `.toggleStyle(_:)`.
public protocol ToggleStyle: Sendable {
  associatedtype Body: View
  @ViewBuilder @UIActor func makeBody(configuration: ToggleStyleConfiguration) -> Body
}

internal enum BuiltInToggleStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case `switch` = 1
  case checkbox = 2
  case button = 3
}

/// Type-erased `ToggleStyle` stored in `EnvironmentValues.toggleStyle` (1 pointer word).
public struct AnyToggleStyle: ToggleStyle, Sendable, Equatable {
  internal static let automaticSingleton = Self(AutomaticToggleStyle(), kind: .automatic)
  internal static let switchSingleton = Self(SwitchToggleStyle(), kind: .switch)
  internal static let checkboxSingleton = Self(CheckboxToggleStyle(), kind: .checkbox)
  internal static let buttonSingleton = Self(ButtonToggleStyle(), kind: .button)

  private let erased: ErasedControlStyle<ToggleStyleConfiguration, BuiltInToggleStyleKind>

  private init<S: ToggleStyle>(_ style: S, kind: BuiltInToggleStyleKind?) {
    self.erased = ErasedControlStyle(style, builtInKind: kind) {
      AnyView(style.makeBody(configuration: $0))
    }
  }

  public init<S: ToggleStyle>(_ style: S) {
    if let existing = style as? Self {
      self = existing
    } else if style is AutomaticToggleStyle {
      self = Self.automaticSingleton
    } else if style is SwitchToggleStyle {
      self = Self.switchSingleton
    } else if style is CheckboxToggleStyle {
      self = Self.checkboxSingleton
    } else if style is ButtonToggleStyle {
      self = Self.buttonSingleton
    } else {
      self.init(style, kind: nil)
    }
  }

  internal var builtInKind: BuiltInToggleStyleKind? { erased.builtInKind }

  @UIActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> AnyView {
    erased.makeBody(configuration: configuration)
  }
}

// MARK: - TextFieldStyle

/// Configuration passed to custom `TextFieldStyle.makeBody(configuration:)`.
public struct TextFieldStyleConfiguration {
  public let field: AnyView
  public let isFocused: Bool
  public let isDisabled: Bool
  public let submitLabel: SubmitLabel

  public init(
    field: AnyView,
    isFocused: Bool = false,
    isDisabled: Bool = false,
    submitLabel: SubmitLabel = .return
  ) {
    self.field = field
    self.isFocused = isFocused
    self.isDisabled = isDisabled
    self.submitLabel = submitLabel
  }
}

/// Protocol customizing the chrome of `TextField` and `SecureField` via `.textFieldStyle(_:)`.
public protocol TextFieldStyle: Sendable {
  associatedtype Body: View
  @ViewBuilder @UIActor func makeBody(configuration: TextFieldStyleConfiguration) -> Body
}

internal enum BuiltInTextFieldStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case plain = 1
  case roundedBorder = 2
}

/// Type-erased `TextFieldStyle` stored in `EnvironmentValues.textFieldStyle` (1 pointer word).
public struct AnyTextFieldStyle: TextFieldStyle, Sendable, Equatable {
  internal static let automaticSingleton = Self(AutomaticTextFieldStyle(), kind: .automatic)
  internal static let plainSingleton = Self(PlainTextFieldStyle(), kind: .plain)
  internal static let roundedBorderSingleton = Self(
    RoundedBorderTextFieldStyle(), kind: .roundedBorder
  )

  private let erased: ErasedControlStyle<TextFieldStyleConfiguration, BuiltInTextFieldStyleKind>

  private init<S: TextFieldStyle>(_ style: S, kind: BuiltInTextFieldStyleKind?) {
    self.erased = ErasedControlStyle(style, builtInKind: kind) {
      AnyView(style.makeBody(configuration: $0))
    }
  }

  public init<S: TextFieldStyle>(_ style: S) {
    if let existing = style as? Self {
      self = existing
    } else if style is AutomaticTextFieldStyle {
      self = Self.automaticSingleton
    } else if style is PlainTextFieldStyle {
      self = Self.plainSingleton
    } else if style is RoundedBorderTextFieldStyle {
      self = Self.roundedBorderSingleton
    } else {
      self.init(style, kind: nil)
    }
  }

  internal var builtInKind: BuiltInTextFieldStyleKind? { erased.builtInKind }

  @UIActor
  public func makeBody(configuration: TextFieldStyleConfiguration) -> AnyView {
    erased.makeBody(configuration: configuration)
  }
}

// MARK: - PickerStyle

/// Configuration passed to custom `PickerStyle.makeBody(configuration:)`.
public struct PickerStyleConfiguration {
  public struct Option {
    public let label: AnyView
    public let textLabel: String
    public let isSelected: Bool
    public let isDisabled: Bool
    public let select: @UIActor () -> Void

    public init(
      label: AnyView,
      textLabel: String,
      isSelected: Bool,
      isDisabled: Bool,
      select: @escaping @UIActor () -> Void
    ) {
      self.label = label
      self.textLabel = textLabel
      self.isSelected = isSelected
      self.isDisabled = isDisabled
      self.select = select
    }
  }

  public let title: String?
  public let label: AnyView
  public let options: [Option]

  public init(title: String?, label: AnyView, options: [Option]) {
    self.title = title
    self.label = label
    self.options = options
  }
}

/// Protocol customizing `Picker` presentation via `.pickerStyle(_:)`.
public protocol PickerStyle: Sendable {
  associatedtype Body: View
  @ViewBuilder @UIActor func makeBody(configuration: PickerStyleConfiguration) -> Body
}

internal enum BuiltInPickerStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case segmented = 1
  case menu = 2
  case inline = 3
  case radioGroup = 4
  case tabs = 5
}

/// Type-erased `PickerStyle` stored in `EnvironmentValues.pickerStyle` (1 pointer word).
public struct AnyPickerStyle: PickerStyle, Sendable, Equatable {
  internal static let automaticSingleton = Self(AutomaticPickerStyle(), kind: .automatic)
  internal static let segmentedSingleton = Self(SegmentedPickerStyle(), kind: .segmented)
  internal static let menuSingleton = Self(MenuPickerStyle(), kind: .menu)
  internal static let inlineSingleton = Self(InlinePickerStyle(), kind: .inline)
  internal static let radioGroupSingleton = Self(RadioGroupPickerStyle(), kind: .radioGroup)
  internal static let tabsSingleton = Self(TabsPickerStyle(), kind: .tabs)

  private let erased: ErasedControlStyle<PickerStyleConfiguration, BuiltInPickerStyleKind>

  private init<S: PickerStyle>(_ style: S, kind: BuiltInPickerStyleKind?) {
    self.erased = ErasedControlStyle(style, builtInKind: kind) {
      AnyView(style.makeBody(configuration: $0))
    }
  }

  public init<S: PickerStyle>(_ style: S) {
    if let existing = style as? Self {
      self = existing
    } else if style is AutomaticPickerStyle {
      self = Self.automaticSingleton
    } else if style is SegmentedPickerStyle {
      self = Self.segmentedSingleton
    } else if style is MenuPickerStyle {
      self = Self.menuSingleton
    } else if style is InlinePickerStyle {
      self = Self.inlineSingleton
    } else if style is RadioGroupPickerStyle {
      self = Self.radioGroupSingleton
    } else if style is TabsPickerStyle {
      self = Self.tabsSingleton
    } else {
      self.init(style, kind: nil)
    }
  }

  internal var builtInKind: BuiltInPickerStyleKind? { erased.builtInKind }

  @UIActor
  public func makeBody(configuration: PickerStyleConfiguration) -> AnyView {
    erased.makeBody(configuration: configuration)
  }
}

// MARK: - LabelStyle

/// Configuration passed to `LabelStyle.makeBody(configuration:)`.
public struct LabelStyleConfiguration {
  public let title: AnyView
  public let icon: AnyView

  public init(title: AnyView, icon: AnyView) {
    self.title = title
    self.icon = icon
  }
}

/// Protocol customizing the layout of `Label` views via `.labelStyle(_:)`.
public protocol LabelStyle: Sendable {
  associatedtype Body: View
  @ViewBuilder @UIActor func makeBody(configuration: LabelStyleConfiguration) -> Body
}

internal enum BuiltInLabelStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case iconOnly = 1
  case titleOnly = 2
  case titleAndIcon = 3
}

/// Type-erased `LabelStyle` stored in `EnvironmentValues.labelStyle` (1 pointer word).
public struct AnyLabelStyle: LabelStyle, Sendable, Equatable {
  internal static let automaticSingleton = Self(AutomaticLabelStyle(), kind: .automatic)
  internal static let iconOnlySingleton = Self(IconOnlyLabelStyle(), kind: .iconOnly)
  internal static let titleOnlySingleton = Self(TitleOnlyLabelStyle(), kind: .titleOnly)
  internal static let titleAndIconSingleton = Self(TitleAndIconLabelStyle(), kind: .titleAndIcon)

  private let erased: ErasedControlStyle<LabelStyleConfiguration, BuiltInLabelStyleKind>

  private init<S: LabelStyle>(_ style: S, kind: BuiltInLabelStyleKind?) {
    self.erased = ErasedControlStyle(style, builtInKind: kind) {
      AnyView(style.makeBody(configuration: $0))
    }
  }

  public init<S: LabelStyle>(_ style: S) {
    if let existing = style as? Self {
      self = existing
    } else if style is AutomaticLabelStyle {
      self = Self.automaticSingleton
    } else if style is IconOnlyLabelStyle {
      self = Self.iconOnlySingleton
    } else if style is TitleOnlyLabelStyle {
      self = Self.titleOnlySingleton
    } else if style is TitleAndIconLabelStyle {
      self = Self.titleAndIconSingleton
    } else {
      self.init(style, kind: nil)
    }
  }

  internal var builtInKind: BuiltInLabelStyleKind? { erased.builtInKind }

  @UIActor
  public func makeBody(configuration: LabelStyleConfiguration) -> AnyView {
    erased.makeBody(configuration: configuration)
  }
}

// MARK: - ProgressViewStyle

/// Configuration passed to `ProgressViewStyle.makeBody(configuration:)`.
public struct ProgressViewStyleConfiguration {
  public let fractionCompleted: Double?
  public let label: AnyView?

  public init(fractionCompleted: Double?, label: AnyView?) {
    self.fractionCompleted = fractionCompleted
    self.label = label
  }
}

/// Protocol customizing the visual presentation of `ProgressView` via `.progressViewStyle(_:)`.
public protocol ProgressViewStyle: Sendable {
  associatedtype Body: View
  @ViewBuilder @UIActor func makeBody(configuration: ProgressViewStyleConfiguration) -> Body
}

internal enum BuiltInProgressViewStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case linear = 1
  case circular = 2
}

/// Type-erased `ProgressViewStyle` stored in `EnvironmentValues.progressViewStyle` (1 word).
public struct AnyProgressViewStyle: ProgressViewStyle, Sendable, Equatable {
  internal static let automaticSingleton = Self(AutomaticProgressViewStyle(), kind: .automatic)
  internal static let linearSingleton = Self(LinearProgressViewStyle(), kind: .linear)
  internal static let circularSingleton = Self(CircularProgressViewStyle(), kind: .circular)

  private let erased:
    ErasedControlStyle<ProgressViewStyleConfiguration, BuiltInProgressViewStyleKind>

  private init<S: ProgressViewStyle>(_ style: S, kind: BuiltInProgressViewStyleKind?) {
    self.erased = ErasedControlStyle(style, builtInKind: kind) {
      AnyView(style.makeBody(configuration: $0))
    }
  }

  public init<S: ProgressViewStyle>(_ style: S) {
    if let existing = style as? Self {
      self = existing
    } else if style is AutomaticProgressViewStyle {
      self = Self.automaticSingleton
    } else if style is LinearProgressViewStyle {
      self = Self.linearSingleton
    } else if style is CircularProgressViewStyle {
      self = Self.circularSingleton
    } else {
      self.init(style, kind: nil)
    }
  }

  internal var builtInKind: BuiltInProgressViewStyleKind? { erased.builtInKind }

  @UIActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> AnyView {
    erased.makeBody(configuration: configuration)
  }
}
