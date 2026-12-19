// MARK: - Symbol & Multi-Style Foreground Environment Keys

private struct SecondaryForegroundStyleKey: EnvironmentKey {
  static let defaultValue: AnyShapeStyle? = nil
}

private struct TertiaryForegroundStyleKey: EnvironmentKey {
  static let defaultValue: AnyShapeStyle? = nil
}

private struct ImageScaleKey: EnvironmentKey {
  static let defaultValue: ImageScale = .medium
}

private struct SymbolRenderingModeKey: EnvironmentKey {
  static let defaultValue: SymbolRenderingMode? = nil
}

private struct SymbolVariantKey: EnvironmentKey {
  static let defaultValue: SymbolVariant = .none
}

private struct SymbolCatalogKey: EnvironmentKey {
  static let defaultValue: SymbolCatalog = .default
}

// MARK: - Symbol & Multi-Style Foreground Environment Properties

extension EnvironmentValues {
  internal static var symbolVariantKeyID: EnvironmentKeyID {
    .custom(ObjectIdentifier(SymbolVariantKey.self))
  }

  /// Secondary foreground `ShapeStyle` used by `.palette` vector symbols.
  public var secondaryForegroundStyle: AnyShapeStyle? {
    get { self[SecondaryForegroundStyleKey.self] }
    set { self[SecondaryForegroundStyleKey.self] = newValue }
  }

  /// Tertiary foreground `ShapeStyle` used by `.palette` vector symbols.
  public var tertiaryForegroundStyle: AnyShapeStyle? {
    get { self[TertiaryForegroundStyleKey.self] }
    set { self[TertiaryForegroundStyleKey.self] = newValue }
  }

  /// Semantic scale tier (`.small`, `.medium`, `.large`) applied to descendant vector symbols.
  public var imageScale: ImageScale {
    get { self[ImageScaleKey.self] }
    set { self[ImageScaleKey.self] = newValue }
  }

  /// Active rendering mode (`.monochrome`, `.hierarchical`, `.palette`, `.multicolor`, or `nil`
  /// for automatic selection) applied to descendant vector symbols.
  public var symbolRenderingMode: SymbolRenderingMode? {
    get { self[SymbolRenderingModeKey.self] }
    set { self[SymbolRenderingModeKey.self] = newValue }
  }

  /// Active SF-Symbols-compatible variant set applied to descendant vector symbols.
  public var symbolVariant: SymbolVariant {
    get { self[SymbolVariantKey.self] }
    set { self[SymbolVariantKey.self] = newValue }
  }

  /// Active ordered stack of `SymbolPack`s used to resolve `Image(systemName:)`.
  public var symbolCatalog: SymbolCatalog {
    get { self[SymbolCatalogKey.self] }
    set { self[SymbolCatalogKey.self] = newValue }
  }
}

// MARK: - View Modifiers

extension View {
  /// Sets primary and secondary foreground `ShapeStyle` values for descendant `.palette` symbols
  /// and text (inner-wins precedence, clearing any inherited tertiary override).
  public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle>(
    _ primary: S1,
    _ secondary: S2
  ) -> some View {
    updatingInheritedForegroundStyle(AnyShapeStyle(primary), AnyShapeStyle(secondary))
  }

  /// Sets primary, secondary, and tertiary foreground `ShapeStyle` values for descendant
  /// `.palette` symbols and text (inner-wins precedence).
  public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle, S3: ShapeStyle>(
    _ primary: S1,
    _ secondary: S2,
    _ tertiary: S3
  ) -> some View {
    updatingInheritedForegroundStyle(
      AnyShapeStyle(primary), AnyShapeStyle(secondary), AnyShapeStyle(tertiary)
    )
  }

  /// Sets the semantic `ImageScale` (`.small`, `.medium`, `.large`) for descendant vector symbols.
  public func imageScale(
    _ scale: ImageScale,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.imageScale, scale, fileID: fileID, line: line, column: column)
  }

  /// Sets the `SymbolRenderingMode` for descendant vector symbols.
  public func symbolRenderingMode(
    _ mode: SymbolRenderingMode?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.symbolRenderingMode, mode, fileID: fileID, line: line, column: column)
  }

  /// Combines `variant` into the active `SymbolVariant` for descendant vector symbols (passing
  /// `.none` clears inherited variants; setting an enclosure replaces any prior enclosure).
  public func symbolVariant(
    _ variant: SymbolVariant,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    EnvironmentTransformView(
      shadowedKeys: variant == .none ? [EnvironmentValues.symbolVariantKeyID] : [],
      content: self,
      fileID: fileID,
      line: line,
      column: column
    ) { env in
      if variant == .none {
        env.symbolVariant = .none
      } else {
        var next = env.symbolVariant
        if !variant.intersection(.enclosureMask).isEmpty {
          next.subtract(.enclosureMask)
        }
        next.formUnion(variant)
        env.symbolVariant = next
      }
    }
  }

  /// Replaces the active `SymbolCatalog` for descendant `Image(systemName:)` views.
  public func symbolCatalog(
    _ catalog: SymbolCatalog,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.symbolCatalog, catalog, fileID: fileID, line: line, column: column)
  }

  /// Prepends a custom `SymbolPack` ahead of the active `SymbolCatalog` so custom symbols extend
  /// and override built-in icons cleanly within this subtree.
  public func symbolPack(
    _ pack: any SymbolPack,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    EnvironmentTransformView(
      shadowedKeys: [],
      content: self,
      fileID: fileID,
      line: line,
      column: column
    ) { env in
      env.symbolCatalog = env.symbolCatalog.prepending(pack)
    }
  }
}
