public import Observation
public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime
public import SerenaText

// MARK: - Cold Typography & Text Selection Environment Keys

private struct FontDesignKey: EnvironmentKey {
  static let defaultValue: Font.Design? = nil
}

private struct FontWidthKey: EnvironmentKey {
  static let defaultValue: Font.Width? = nil
}

private struct FontFamilyKey: EnvironmentKey {
  static let defaultValue: String? = nil
}

private struct IsBoldKey: EnvironmentKey {
  static let defaultValue: Bool? = nil
}

private struct IsItalicKey: EnvironmentKey {
  static let defaultValue: Bool? = nil
}

private struct IsUnderlinedKey: EnvironmentKey {
  static let defaultValue: Bool? = nil
}

private struct IsStrikethroughKey: EnvironmentKey {
  static let defaultValue: Bool? = nil
}

private struct MultilineTextAlignmentKey: EnvironmentKey {
  static let defaultValue: TextAlignment? = nil
}

private struct LineLimitKey: EnvironmentKey {
  static let defaultValue: Int? = nil
}

private struct TextSelectionEnabledKey: EnvironmentKey {
  static let defaultValue = false
}

private struct TruncationModeKey: EnvironmentKey {
  static let defaultValue: TruncationMode? = nil
}

private struct MinimumScaleFactorKey: EnvironmentKey {
  static let defaultValue: Float? = nil
}

private struct BaselineOffsetKey: EnvironmentKey {
  static let defaultValue: Float? = nil
}

// MARK: - Tint & Typography Environment Values

extension EnvironmentValues {
  /// Optional accent tint color overriding `theme.palette.accent` for `.tint` / `.accentColor`.
  public var tintColor: Color? {
    get {
      Self.activeRecorder?.record(.tintColor) { .tintColor(storage.tintColor) }
      return storage.tintColor
    }
    set {
      Self.activeWriteTracker?.record(.tintColor)
      guard storage.tintColor != newValue else { return }
      ensureUnique().tintColor = newValue
    }
  }

  /// Inherited foreground `ShapeStyle` applied to descendant `Text` and template `Image` views.
  public var foregroundStyle: AnyShapeStyle? {
    get {
      Self.activeRecorder?.record(.foregroundStyle) {
        .foregroundStyle(SendableBox(storage.foregroundStyle))
      }
      return storage.foregroundStyle
    }
    set {
      Self.activeWriteTracker?.record(.foregroundStyle)
      guard storage.foregroundStyle != newValue else { return }
      ensureUnique().foregroundStyle = newValue
    }
  }

  /// Inherited base font style applied to descendant `Text` views.
  public var font: TextStyle? {
    get {
      Self.activeRecorder?.record(.font) { .font(SendableBox(storage.font)) }
      return storage.font
    }
    set {
      Self.activeWriteTracker?.record(.font)
      guard storage.font != newValue else { return }
      ensureUnique().font = newValue
    }
  }

  /// Inherited declarative `Font` applied to descendant `Text` views.
  public var semanticFont: Font? {
    get {
      Self.activeRecorder?.record(.semanticFont) {
        .semanticFont(SendableBox(storage.semanticFont))
      }
      return storage.semanticFont
    }
    set {
      Self.activeWriteTracker?.record(.semanticFont)
      guard storage.semanticFont != newValue else { return }
      ensureUnique().semanticFont = newValue
    }
  }

  /// Inherited typeface design (`.serif`, `.rounded`, `.monospaced`, `.default`) applied to
  /// descendant `Text` views.
  public var fontDesign: Font.Design? {
    get { self[FontDesignKey.self] }
    set { self[FontDesignKey.self] = newValue }
  }

  /// Inherited OpenType glyph width (`.compressed`, `.condensed`, `.standard`, `.expanded`) applied
  /// to descendant `Text` views.
  public var fontWidth: Font.Width? {
    get { self[FontWidthKey.self] }
    set { self[FontWidthKey.self] = newValue }
  }

  /// Inherited explicit font family name applied to descendant `Text` views.
  public var fontFamily: String? {
    get { self[FontFamilyKey.self] }
    set { self[FontFamilyKey.self] = newValue }
  }

  /// Inherited font weight applied to descendant `Text` views.
  public var fontWeight: FontWeight? {
    get {
      Self.activeRecorder?.record(.fontWeight) { .fontWeight(storage.fontWeight) }
      return storage.fontWeight
    }
    set {
      Self.activeWriteTracker?.record(.fontWeight)
      guard storage.fontWeight != newValue else { return }
      ensureUnique().fontWeight = newValue
    }
  }

  /// Inherited bold toggle applied to descendant `Text` views.
  public var isBold: Bool? {
    get { self[IsBoldKey.self] }
    set { self[IsBoldKey.self] = newValue }
  }

  /// Inherited italic toggle applied to descendant `Text` views.
  public var isItalic: Bool? {
    get { self[IsItalicKey.self] }
    set { self[IsItalicKey.self] = newValue }
  }

  /// Inherited underline toggle applied to descendant `Text` views.
  public var isUnderlined: Bool? {
    get { self[IsUnderlinedKey.self] }
    set { self[IsUnderlinedKey.self] = newValue }
  }

  /// Inherited strikethrough toggle applied to descendant `Text` views.
  public var isStrikethrough: Bool? {
    get { self[IsStrikethroughKey.self] }
    set { self[IsStrikethroughKey.self] = newValue }
  }

  /// Inherited paragraph alignment applied to descendant `Text` views.
  public var multilineTextAlignment: TextAlignment? {
    get { self[MultilineTextAlignmentKey.self] }
    set { self[MultilineTextAlignmentKey.self] = newValue }
  }

  /// Inherited maximum line count applied to descendant `Text` views.
  public var lineLimit: Int? {
    get { self[LineLimitKey.self] }
    set { self[LineLimitKey.self] = newValue }
  }

  /// Active layout direction (`.leftToRight` or `.rightToLeft`) propagated to all layout nodes.
  public var layoutDirection: LayoutDirection {
    get {
      Self.activeRecorder?.record(.layoutDirection) { .layoutDirection(storage.layoutDirection) }
      return storage.layoutDirection
    }
    set {
      Self.activeWriteTracker?.record(.layoutDirection)
      guard storage.layoutDirection != newValue else { return }
      ensureUnique().layoutDirection = newValue
    }
  }

  /// Whether read-only `Text` views in this subtree permit pointer selection and clipboard copy.
  public var textSelectionEnabled: Bool {
    get { self[TextSelectionEnabledKey.self] }
    set { self[TextSelectionEnabledKey.self] = newValue }
  }

  internal static var textSelectionEnabledKeyID: EnvironmentKeyID {
    .custom(ObjectIdentifier(TextSelectionEnabledKey.self))
  }

  /// Inherited ellipsis truncation mode applied to descendant `Text` views.
  public var truncationMode: TruncationMode? {
    get { self[TruncationModeKey.self] }
    set { self[TruncationModeKey.self] = newValue }
  }

  /// Inherited minimum font scale factor applied to descendant `Text` views.
  public var minimumScaleFactor: Float? {
    get { self[MinimumScaleFactorKey.self] }
    set { self[MinimumScaleFactorKey.self] = newValue.map(TextStyle.sanitizeMinimumScaleFactor) }
  }

  /// Inherited vertical baseline offset in logical points applied to descendant `Text` views.
  public var baselineOffset: Float? {
    get { self[BaselineOffsetKey.self] }
    set { self[BaselineOffsetKey.self] = newValue.flatMap { $0.isFinite ? $0 : nil } }
  }

  /// Copy only assigned values, including explicit nils. The source is a patch, not a
  /// dependency on the enclosing environment; destination writes still shadow inherited keys.
  internal mutating func mergeText(from source: Self, fields: StylePatchFields) {
    if Self.activeRecorder != nil {
      Self.$activeRecorder.withValue(nil) { copyText(from: source, fields: fields) }
    } else {
      copyText(from: source, fields: fields)
    }
  }

  private mutating func copyText(from source: Self, fields f: StylePatchFields) {
    if f.contains(.foregroundStyle) { foregroundStyle = source.foregroundStyle }
    if f.contains(.secondaryForegroundStyle) {
      secondaryForegroundStyle = source.secondaryForegroundStyle
    }
    if f.contains(.tertiaryForegroundStyle) {
      tertiaryForegroundStyle = source.tertiaryForegroundStyle
    }
    if f.contains(.textFont) { font = source.font }
    if f.contains(.semanticFont) { semanticFont = source.semanticFont }
    if f.contains(.fontDesign) { fontDesign = source.fontDesign }
    if f.contains(.fontWidth) { fontWidth = source.fontWidth }
    if f.contains(.fontFamily) { fontFamily = source.fontFamily }
    if f.contains(.fontWeight) { fontWeight = source.fontWeight }
    if f.contains(.isBold) { isBold = source.isBold }
    if f.contains(.isItalic) { isItalic = source.isItalic }
    if f.contains(.isUnderlined) { isUnderlined = source.isUnderlined }
    if f.contains(.isStrikethrough) { isStrikethrough = source.isStrikethrough }
    if f.contains(.multilineTextAlignment) {
      multilineTextAlignment = source.multilineTextAlignment
    }
    if f.contains(.lineLimit) { lineLimit = source.lineLimit }
    if f.contains(.truncationMode) { truncationMode = source.truncationMode }
    if f.contains(.minimumScaleFactor) { minimumScaleFactor = source.minimumScaleFactor }
    if f.contains(.baselineOffset) { baselineOffset = source.baselineOffset }
  }

  internal var rawTheme: Theme { storage.themeBox.value }
  internal var rawThemeBox: ThemeBox { storage.themeBox }
  internal var rawColorScheme: ColorScheme {
    storage.colorSchemeOverride ?? storage.themeBox.colorScheme
  }
  internal var rawIsEnabled: Bool { storage.isEnabled }
  internal var rawReducedMotion: Bool { storage.reducedMotion }
  internal var rawControlSize: ControlSize { storage.controlSize }
  internal var rawViewportSize: SIMD2<Float> { storage.viewportSize }
  internal var rawSafeAreaInsets: EdgeInsets { storage.safeAreaInsets }
  internal var rawLayoutDirection: LayoutDirection { storage.layoutDirection }
  internal var rawTintColor: Color? { storage.tintColor }
  internal var rawForegroundStyle: AnyShapeStyle? { storage.foregroundStyle }
  internal var rawFont: TextStyle? { storage.font }
  internal var rawSemanticFont: Font? { storage.semanticFont }
  internal var rawFontWeight: FontWeight? { storage.fontWeight }

  internal func rawCustomEntry(for id: ObjectIdentifier) -> AnyEnvironmentEntry? {
    storage.custom[id]
  }

  internal mutating func mutateTrackingKeys(
    _ body: (inout EnvironmentValues) -> Void
  ) -> [EnvironmentKeyID] {
    let tracker = EnvironmentWriteTracker()
    Self.$activeWriteTracker.withValue(tracker) {
      Self.$activeRecorder.withValue(nil) {
        body(&self)
      }
    }
    return tracker.takeKeys()
  }

  internal mutating func setTrackingKeys<V>(
    _ keyPath: WritableKeyPath<EnvironmentValues, V>,
    to value: V
  ) -> [EnvironmentKeyID] {
    mutateTrackingKeys { $0[keyPath: keyPath] = value }
  }

  internal func withCurrent<T>(_ body: () throws -> T) rethrows -> T {
    try Self.$current.withValue(self) {
      try Self.$activeRecorder.withValue(nil, operation: body)
    }
  }

  internal func withCurrentAsync<T>(_ body: () async throws -> T) async rethrows -> T {
    try await Self.$current.withValue(self) {
      try await Self.$activeRecorder.withValue(nil, operation: body)
    }
  }
}

// MARK: - @Environment Property Wrapper & Scoping Modifiers

private protocol EnvironmentOptionalNil {
  static var environmentNilValue: Self { get }
}

extension Optional: EnvironmentOptionalNil {
  fileprivate static var environmentNilValue: Self { nil }
}

/// Property wrapper reading a value or type-keyed `@Observable` object from the active `@TaskLocal`
/// `EnvironmentValues.current`.
@propertyWrapper
public struct Environment<Value>: Sendable {
  private enum Source: Sendable {
    case keyPath(any KeyPath<EnvironmentValues, Value> & Sendable)
    case requiredObject(typeID: ObjectIdentifier, typeName: String)
    case optionalObject(typeID: ObjectIdentifier)
  }

  private let source: Source

  public init(_ keyPath: any KeyPath<EnvironmentValues, Value> & Sendable) {
    self.source = .keyPath(keyPath)
  }

  /// Reads a required `@Observable` object injected via `.environment(_:)`.
  public init(_ objectType: Value.Type) where Value: AnyObject & Observable {
    self.source = .requiredObject(
      typeID: ObjectIdentifier(objectType),
      typeName: String(reflecting: objectType)
    )
  }

  /// Reads an optional `@Observable` object injected via `.environment(_:)`, returning `nil` when
  /// no instance is present in the enclosing environment.
  @_disfavoredOverload
  public init<T: AnyObject & Observable>(_ objectType: T.Type) where Value == T? {
    self.source = .optionalObject(typeID: ObjectIdentifier(objectType))
  }

  /// Reads an optional `@Observable` object using `@Environment(Model?.self)` shorthand.
  public init<T: AnyObject & Observable>(_ objectType: T?.Type) where Value == T? {
    self.source = .optionalObject(typeID: ObjectIdentifier(T.self))
  }

  @AppActor
  public var wrappedValue: Value {
    let env = EnvironmentValues.current
    switch source {
    case .keyPath(let keyPath):
      return env[keyPath: keyPath]
    case .requiredObject(let typeID, let typeName):
      guard let box = env.objectBox(for: typeID) else {
        preconditionFailure(
          "No Observable object of type \(typeName) found in EnvironmentValues. "
            + "Attach .environment(_:) to an ancestor view or use optional @Environment."
        )
      }
      guard let typed = box.object as? Value else {
        preconditionFailure("Expected @Environment(\(typeName).self) object type mismatch.")
      }
      return typed
    case .optionalObject(let typeID):
      if let box = env.objectBox(for: typeID), let typed = box.object as? Value {
        return typed
      }
      guard let nilProvider = Value.self as? any EnvironmentOptionalNil.Type,
        let empty = nilProvider.environmentNilValue as? Value
      else {
        preconditionFailure("Optional @Environment storage expects an Optional Value type.")
      }
      return empty
    }
  }
}

/// Derives a scoped value from its enclosing environment before shadowing any keys.
internal struct EnvironmentTransformView<Content: View>: PrimitiveView, ViewLowerable {
  internal let shadowedKeys: [EnvironmentKeyID]
  internal let transform: @Sendable (inout EnvironmentValues) -> Void
  internal let provenance: SourceProvenance
  internal let content: Content

  internal init(
    shadowedKeys: [EnvironmentKeyID],
    content: Content,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    transform: @escaping @Sendable (inout EnvironmentValues) -> Void
  ) {
    self.shadowedKeys = shadowedKeys
    self.transform = transform
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let previousLayer = session.environmentLayer
    let wrappedOverlay = overlayPatch.map {
      session.wrapStylePatchCallbacks($0, with: previousLayer)
    }
    var scopedEnv = session.environment
    transform(&scopedEnv)
    let capturedTransform = transform
    let childPath = path.child(tag: 0x0C, value: 3)
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: shadowedKeys,
      apply: { capturedTransform(&$0) },
      body: { $0.lowerView(content, path: childPath, overlayPatch: wrappedOverlay) }
    )
  }
}

/// Scoping primitive view that overrides a single `EnvironmentValues` key path for its subtree
/// and restores the enclosing environment cleanly after lowering.
package struct EnvironmentScopeView<
  Content: View, Value: Sendable
>: PrimitiveView, ViewLowerable {
  package let keyPath: any WritableKeyPath<EnvironmentValues, Value> & Sendable
  package let value: Value
  package let provenance: SourceProvenance
  package let content: Content

  package init(
    keyPath: any WritableKeyPath<EnvironmentValues, Value> & Sendable,
    value: Value,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.keyPath = keyPath
    self.value = value
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let previousLayer = session.environmentLayer
    let wrappedOverlay = overlayPatch.map {
      session.wrapStylePatchCallbacks($0, with: previousLayer)
    }
    var scopedEnv = session.environment
    let writtenKeys = scopedEnv.setTrackingKeys(keyPath, to: value)
    let (kp, val) = (keyPath, value)
    let childPath = path.child(tag: 0x0C, value: 1)
    var lowered = session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: writtenKeys,
      apply: { $0[keyPath: kp] = val },
      body: { $0.lowerView(content, path: childPath, overlayPatch: wrappedOverlay) }
    )
    if !scopedEnv.rawIsEnabled {
      for idx in lowered.indices {
        lowered[idx].environmentDisabled = true
      }
    }
    return lowered
  }
}

extension View {
  /// Overrides a single `EnvironmentValues` property for all descendant views during lowering.
  public func environment<V: Sendable>(
    _ keyPath: any WritableKeyPath<EnvironmentValues, V> & Sendable,
    _ value: V,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    EnvironmentScopeView(
      keyPath: keyPath, value: value, fileID: fileID, line: line, column: column
    ) { self }
  }

  /// Overrides the active `Theme` and `ColorScheme` for all descendant views while restoring the
  /// enclosing environment cleanly after lowering.
  public func preferredTheme(
    _ theme: Theme,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.theme, theme, fileID: fileID, line: line, column: column)
  }

  /// Sets the active tint color for descendant `.tint` / `.accentColor` shape styles.
  public func tint(
    _ color: Color?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.tintColor, color, fileID: fileID, line: line, column: column)
  }
}
