private import SerenaA11y
public import SerenaCore
private import SerenaMotion
private import SerenaRender
internal import SerenaRuntime

// MARK: - Material

/// Translucent GPU backdrop-blurred material style adapting automatically to `colorScheme`.
@frozen
public enum Material:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable, ShapeStyle, PrimitiveView,
  ViewLowerable, PaintedLeafView
{
  case ultraThin = 0
  case thin = 1
  case regular = 2
  case thick = 3
  case ultraThick = 4

  @AppActor
  public func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle {
    let style = materialStyle(isDark: environment.colorScheme == .dark)
    if environment.reduceTransparency {
      return .color(style.primaryColor.opaque(over: environment.theme.palette.surface))
    }
    return style
  }

  private func materialStyle(isDark: Bool) -> ResolvedShapeStyle {
    switch self {
    case .ultraThin:
      let tint: Color =
        isDark
        ? .srgb(red: 0.14, green: 0.15, blue: 0.18, alpha: 0.42)
        : .srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.42)
      return .material(tint: tint, blurSigma: 8)
    case .thin:
      let tint: Color =
        isDark
        ? .srgb(red: 0.13, green: 0.14, blue: 0.17, alpha: 0.56)
        : .srgb(red: 0.99, green: 0.99, blue: 1.0, alpha: 0.56)
      return .material(tint: tint, blurSigma: 12)
    case .regular:
      let tint: Color =
        isDark
        ? .srgb(red: 0.12, green: 0.13, blue: 0.16, alpha: 0.70)
        : .srgb(red: 0.98, green: 0.98, blue: 0.99, alpha: 0.70)
      return .material(tint: tint, blurSigma: 18)
    case .thick:
      let tint: Color =
        isDark
        ? .srgb(red: 0.11, green: 0.12, blue: 0.15, alpha: 0.82)
        : .srgb(red: 0.97, green: 0.97, blue: 0.99, alpha: 0.82)
      return .material(tint: tint, blurSigma: 24)
    case .ultraThick:
      let tint: Color =
        isDark
        ? .srgb(red: 0.10, green: 0.11, blue: 0.14, alpha: 0.90)
        : .srgb(red: 0.96, green: 0.96, blue: 0.98, alpha: 0.90)
      return .material(tint: tint, blurSigma: 32)
    }
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeStyleViewHelper.flexibleBoxPatch(overlay: overlayPatch, session: session)
    let style = resolve(in: session.environment)
    base.visual.background = style.primaryColor
    base.assigned.insert(.background)
    if case .material(_, let blurSigma) = style {
      base.visual.backdropBlurSigma = blurSigma
      base.assigned.insert(.backdropBlur)
    }
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: SourceProvenance()
      )
    ]
  }
}

extension ShapeStyle where Self == Material {
  public static var ultraThinMaterial: Material { .ultraThin }
  public static var thinMaterial: Material { .thin }
  public static var regularMaterial: Material { .regular }
  public static var thickMaterial: Material { .thick }
  public static var ultraThickMaterial: Material { .ultraThick }
}

// MARK: - Glass & GlassEffectContainer

/// Liquid glass surface appearance specification applied via `.glassEffect(_:in:)`.
@frozen
public struct Glass: BitwiseCopyable, Sendable, Equatable, Hashable {
  @frozen
  public enum Variant: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
    case regular = 0
    case clear = 1
    case identity = 2
  }

  public var variant: Variant
  public var tintColor: Color?
  public var isInteractive: Bool

  @inlinable
  public init(variant: Variant = .regular, tintColor: Color? = nil, isInteractive: Bool = false) {
    self.variant = variant
    self.tintColor = tintColor
    self.isInteractive = isInteractive
  }

  public static let regular = Self(variant: .regular)
  public static let clear = Self(variant: .clear)
  public static let identity = Self(variant: .identity)

  /// Returns a glass configuration tinted with `color`.
  public func tint(_ color: Color?) -> Self {
    var copy = self
    copy.tintColor = color
    return copy
  }

  /// Marks this glass surface interactive for hover/press highlight feedback.
  public func interactive(_ isEnabled: Bool = true) -> Self {
    var copy = self
    copy.isInteractive = isEnabled
    return copy
  }
}

private struct GlassContainerSpacingKey: EnvironmentKey {
  static let defaultValue: Float? = nil
}

private struct GlassContainerIDKey: EnvironmentKey {
  static let defaultValue: NodeID? = nil
}

extension EnvironmentValues {
  internal var glassContainerSpacing: Float? {
    get { self[GlassContainerSpacingKey.self] }
    set { self[GlassContainerSpacingKey.self] = newValue }
  }

  internal var glassContainerID: NodeID? {
    get { self[GlassContainerIDKey.self] }
    set { self[GlassContainerIDKey.self] = newValue }
  }
}

/// Groups glass surfaces so they can share a backdrop and morph together.
/// The spacing controls their blending distance without affecting layout.
public struct GlassEffectContainer<Content: View>: PrimitiveView, ViewLowerable {
  internal let spacing: Float?
  internal let provenance: SourceProvenance
  internal let content: Content

  public init(
    spacing: Float? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.spacing = spacing.flatMap { $0.isFinite ? max($0, 0) : nil }
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    var scopedEnv = session.environment
    let gapValue = spacing ?? 12
    let containerID = nodePath.nodeID
    var shadowed = scopedEnv.setTrackingKeys(\.glassContainerSpacing, to: gapValue)
    shadowed.append(contentsOf: scopedEnv.setTrackingKeys(\.glassContainerID, to: containerID))
    let children = session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: shadowed,
      apply: {
        $0.glassContainerSpacing = gapValue
        $0.glassContainerID = containerID
      },
      body: { session in
        session.withContainerDepth { session in
          session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
        }
      }
    )
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }
}

/// Applies the selected glass material behind the content without changing its padding.
internal struct GlassEffectView<Content: View, ClipShape: Shape>: PrimitiveView, ViewLowerable {
  let content: Content
  let glass: Glass
  let shape: ClipShape
  let border: Bool
  let shadow: Bool
  let provenance: SourceProvenance

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if glass.variant == .identity {
      return session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    let outline = GlassOutline(shape)
    var merged = glass.makeGlassPatch(
      in: session.environment, shape: outline.kind, border: border, shadow: shadow)
    merged.layout.display = .flex
    merged.layout.direction = .column
    merged.layout.alignItems = .stretch
    merged.role = .group
    if let overlayPatch { merged.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: merged.id)
    let report = outline.apply(shape, to: &merged, nodeID: nodePath.nodeID, session: session)
    let children = session.withContainerDepth { session in
      session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    }
    if glass.isInteractive {
      Glass.applyPressFeedback(
        to: &merged, nodeID: nodePath.nodeID, children: children, session: session)
    }
    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: children
    )
    node.geometryReaderReport = report
    return [node]
  }
}

extension Glass {
  @AppActor
  internal func makeGlassPatch(
    in environment: EnvironmentValues, shape: GlassShapeKind,
    border: Bool = true, shadow: Bool = true
  ) -> StylePatch {
    var base = StylePatch()
    guard variant != .identity else { return base }
    let isDark = environment.colorScheme == .dark
    let interactive = isInteractive && environment.isEnabled
    let blurSigma: Float = variant == .clear ? 10 : 18
    let bg = resolvedBackground(isDark: isDark)
    if border {
      let alpha: Float = isDark ? (interactive ? 0.30 : 0.22) : (interactive ? 0.68 : 0.55)
      base.visual.borderColor = .white.scaledOpacity(by: alpha)
      base.visual.borderWidth = 1
    }
    if environment.reduceTransparency {
      base.visual.background = (tintColor ?? bg).opaque(over: environment.theme.palette.surface)
      return base
    }
    base.visual.backdropBlurSigma = blurSigma
    base.visual.background = bg
    if shadow {
      base.visual.shadowColor = .black.scaledOpacity(by: isDark ? 0.28 : 0.10)
      base.visual.shadowSigma = 8
      base.visual.shadowOffset = SIMD2(0, 2)
    }
    let glassStyle: GlassVisualStyle =
      variant == .clear ? .clear : (tintColor == nil ? .regular : .tinted)
    let rimAlpha: Float = isDark ? (interactive ? 0.95 : 0.72) : (interactive ? 1 : 0.85)
    base.visual.effectSpec = NodeEffectSpec(
      kind: .liquidGlass,
      phase: .backdrop,
      style: glassStyle.rawValue,
      intensity: 1,
      radius: blurSigma,
      param0: 14,
      color0: bg,
      color1: border ? .white.scaledOpacity(by: rimAlpha) : .clear,
      glassContainerID: environment.glassContainerID,
      glassContainerSpacing: environment.glassContainerSpacing ?? 0,
      glassEffectID: environment.glassEffectID,
      glassUnionID: environment.glassUnionID,
      glassTransition: environment.glassTransition.mode,
      glassShape: shape,
      isInteractiveGlass: interactive
    )
    return base
  }

  private func resolvedBackground(isDark: Bool) -> Color {
    let baseAlpha: Float = variant == .clear ? 0.045 : 0.36
    if let tint = tintColor {
      return tint.scaledOpacity(by: variant == .clear ? 0.28 : 0.42)
    }
    return isDark
      ? .srgb(red: 0.16, green: 0.18, blue: 0.22, alpha: baseAlpha)
      : .white.scaledOpacity(by: baseAlpha)
  }

  @AppActor
  internal static func applyPressFeedback(
    to patch: inout StylePatch, nodeID: NodeID, children: [LoweredNode], session: LoweringSession
  ) {
    guard session.environment.isEnabled, !patch.disabled else { return }
    // A transform or group opacity isolates a member in its own layer. The renderer
    // already responds to the press with a local highlight on the shared surface.
    guard patch.visual.effectSpec?.glassContainerID == nil else { return }
    func targetsGlass(_ target: NodeID?) -> Bool {
      guard let target else { return false }
      func containsTarget(_ node: LoweredNode) -> Bool {
        node.descriptor.id == target || node.children.contains(where: containsTarget)
      }
      return target == nodeID || children.contains(where: containsTarget)
    }
    let pressed = targetsGlass(session.pressedNodeID)
    guard pressed || targetsGlass(session.cache.previousPressedNodeID) else { return }
    if session.environment.reducedMotion {
      if pressed { patch.visual.opacity *= 0.85 }
      return
    }
    if pressed { patch.visual.scale *= 1.04 }
    if patch.motionSpec == nil {
      patch.motionSpec = MotionAnimationSpec(
        curve: .spring(Spring(duration: 0.24, bounce: 0.2)), animatesLayout: false)
    }
  }
}

extension View {
  /// Applies Liquid Glass behind this view, using a capsule by default.
  public func glassEffect(
    _ glass: Glass = .regular,
    in shape: some Shape = DefaultGlassEffectShape(),
    border: Bool = true,
    shadow: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    GlassEffectView(
      content: self,
      glass: glass,
      shape: shape, border: border, shadow: shadow,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }
}
