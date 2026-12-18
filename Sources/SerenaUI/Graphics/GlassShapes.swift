public import SerenaCore
public import SerenaLayout
public import SerenaRuntime

/// The default capsule outline for Liquid Glass.
@frozen
public struct DefaultGlassEffectShape: Shape, BitwiseCopyable, Sendable, Hashable {
  public init() {}

  public func path(in rect: LayoutRect) -> Path {
    Capsule().path(in: rect)
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>, fill: Color, stroke: Color, lineWidth: Float
  ) -> [CanvasPrimitive] {
    Capsule().canvasPrimitives(
      in: size, fill: fill, stroke: stroke, lineWidth: lineWidth)
  }
}

extension Shape where Self == Rectangle {
  public static var rect: Self { Rectangle() }
}

extension Shape where Self == RoundedRectangle {
  public static func rect(
    cornerRadius: Float, style: RoundedCornerStyle = .continuous
  ) -> Self {
    Self(cornerRadius: cornerRadius, style: style)
  }

  public static func rect(
    cornerSize: SIMD2<Float>, style: RoundedCornerStyle = .continuous
  ) -> Self {
    Self(cornerSize: cornerSize, style: style)
  }

  public static func rect(
    cornerRadii: SIMD4<Float>, style: RoundedCornerStyle = .continuous
  ) -> Self {
    Self(cornerRadii: cornerRadii, style: style)
  }

  public static func rect(
    topLeadingRadius: Float = 0, bottomLeadingRadius: Float = 0,
    bottomTrailingRadius: Float = 0, topTrailingRadius: Float = 0,
    style: RoundedCornerStyle = .continuous
  ) -> Self {
    Self(
      topLeading: topLeadingRadius, topTrailing: topTrailingRadius,
      bottomTrailing: bottomTrailingRadius, bottomLeading: bottomLeadingRadius, style: style)
  }
}

extension Shape where Self == Circle {
  public static var circle: Self { Circle() }
}

extension Shape where Self == Capsule {
  public static var capsule: Self { Capsule() }

  public static func capsule(style: RoundedCornerStyle) -> Self {
    Capsule(style: style)
  }
}

extension Shape where Self == Ellipse {
  public static var ellipse: Self { Ellipse() }
}

/// Built-in outlines use the effect's distance field. Only arbitrary shapes need a clip mask.
internal enum GlassOutline {
  case rectangle
  case roundedRect(SIMD4<Float>)
  case capsule(RoundedCornerStyle)
  case circle
  case other

  internal init(_ shape: some Shape) {
    switch shape {
    case is DefaultGlassEffectShape: self = .capsule(.circular)
    case let r as Rectangle where r.insetAmount == 0: self = .rectangle
    case let r as RoundedRectangle where r.insetAmount == 0: self = .roundedRect(r.signedRadii)
    case let r as ConcentricRectangle where r.insetAmount == 0: self = .roundedRect(r.signedRadii)
    case let c as Circle where c.insetAmount == 0: self = .circle
    case let c as Capsule where c.insetAmount == 0: self = .capsule(c.style)
    case let border as ButtonBorderShape: self = border.outline
    default: self = .other
    }
  }

  internal var kind: GlassShapeKind {
    switch self {
    case .rectangle: .rectangle
    case .roundedRect: .roundedRect
    case .capsule: .capsule
    case .circle: .circle
    case .other: .other
    }
  }

  @AppActor
  internal func apply(
    _ shape: some Shape, to patch: inout StylePatch, nodeID: NodeID, session: LoweringSession
  ) -> GeometryReaderReport? {
    switch self {
    case .rectangle:
      patch.visual.cornerRadii = .zero
      return nil
    case .roundedRect(let radii):
      patch.visual.cornerRadii = radii
      return nil
    case .capsule, .circle, .other:
      break
    }
    let resolved = ShapeLayoutHelper.resolveSize(merged: patch, nodeID: nodeID, session: session)
    let size = resolved.size
    let halfMin = min(size.x, size.y) * 0.5
    let radius = halfMin > 0 ? halfMin : 16
    if case .capsule(let style) = self {
      patch.visual.cornerRadii = SIMD4(repeating: style == .continuous ? -radius : radius)
    } else if case .circle = self, patch.visual.effectSpec != nil || size.x == size.y {
      patch.visual.cornerRadii = SIMD4(repeating: radius)
    } else {
      patch.visual.clipShapePrimitives = shape.canvasPrimitives(
        in: size, fill: .white, stroke: .clear, lineWidth: 0)
    }
    return resolved.report
  }
}
