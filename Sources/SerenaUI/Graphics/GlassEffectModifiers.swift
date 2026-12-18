internal import SerenaRuntime

/// Controls how a glass surface joins and leaves a container during an animated update.
public struct GlassEffectTransition: Sendable, Hashable {
  internal let mode: GlassTransitionMode

  /// Morph the surface to or from neighboring glass in its container.
  public static let matchedGeometry = Self(mode: .matchedGeometry)

  /// Reveal or dissolve the surface in place.
  public static let materialize = Self(mode: .materialize)

  /// Insert or remove the surface immediately.
  public static let identity = Self(mode: .identity)
}

private struct GlassEffectIDKey: EnvironmentKey {
  static let defaultValue: GlassEffectKey? = nil
}

private struct GlassUnionIDKey: EnvironmentKey {
  static let defaultValue: GlassEffectKey? = nil
}

private struct GlassTransitionKey: EnvironmentKey {
  static let defaultValue = GlassEffectTransition.matchedGeometry
}

extension EnvironmentValues {
  internal var glassEffectID: GlassEffectKey? {
    get { self[GlassEffectIDKey.self] }
    set { self[GlassEffectIDKey.self] = newValue }
  }

  internal var glassUnionID: GlassEffectKey? {
    get { self[GlassUnionIDKey.self] }
    set { self[GlassUnionIDKey.self] = newValue }
  }

  internal var glassTransition: GlassEffectTransition {
    get { self[GlassTransitionKey.self] }
    set { self[GlassTransitionKey.self] = newValue }
  }
}

extension View {
  /// Identifies a glass surface across changes to the view hierarchy.
  public func glassEffectID(
    _ id: (some Hashable & Sendable)?, in namespace: Namespace.ID
  ) -> some View {
    environment(\.glassEffectID, id.map { GlassEffectKey(namespace: namespace.rawValue, id: $0) })
  }

  /// Clears the inherited identifier when passing a literal `nil`.
  public func glassEffectID(_ id: Never?, in namespace: Namespace.ID) -> some View {
    environment(\.glassEffectID, nil)
  }

  /// Combines glass surfaces sharing this identifier and namespace into one shape.
  public func glassEffectUnion(
    id: (some Hashable & Sendable)?, namespace: Namespace.ID
  ) -> some View {
    environment(\.glassUnionID, id.map { GlassEffectKey(namespace: namespace.rawValue, id: $0) })
  }

  /// Clears the inherited union when passing a literal `nil`.
  public func glassEffectUnion(id: Never?, namespace: Namespace.ID) -> some View {
    environment(\.glassUnionID, nil)
  }

  /// Selects a transition for glass effects in the modified view.
  public func glassEffectTransition(_ transition: GlassEffectTransition) -> some View {
    environment(\.glassTransition, transition)
  }
}
