public import SerenaLayout

/// Shape of the border and background of bordered and glass buttons.
public struct ButtonBorderShape: Shape, BitwiseCopyable, Sendable, Hashable {
  private enum Kind: BitwiseCopyable, Sendable, Hashable {
    case automatic, capsule, circle
    case roundedRectangle(Float?)
  }

  private let kind: Kind

  /// Use the shape chosen by the button style.
  public static let automatic = Self(kind: .automatic)

  /// Round the two ends of the button.
  public static let capsule = Self(kind: .capsule)

  /// Inscribe a circle in the button's bounds.
  public static let circle = Self(kind: .circle)

  /// Use the theme's standard corner radius.
  public static let roundedRectangle = Self(kind: .roundedRectangle(nil))

  /// Use the specified corner radius, in points.
  public static func roundedRectangle(radius: Float) -> Self {
    Self(kind: .roundedRectangle(ShapeLayoutHelper.positive(radius)))
  }

  public func path(in rect: LayoutRect) -> Path {
    switch kind {
    case .automatic, .capsule:
      Capsule().path(in: rect)
    case .circle:
      Circle().path(in: rect)
    case .roundedRectangle(let radius):
      RoundedRectangle(
        cornerRadius: radius ?? EnvironmentValues.current.theme.radii.md, style: .continuous
      ).path(in: rect)
    }
  }

  internal var outline: GlassOutline {
    switch kind {
    case .automatic, .capsule: .capsule(.circular)
    case .circle: .circle
    case .roundedRectangle(let radius):
      .roundedRect(SIMD4(repeating: -(radius ?? EnvironmentValues.current.theme.radii.md)))
    }
  }
}

private struct ButtonBorderShapeKey: EnvironmentKey {
  static let defaultValue = ButtonBorderShape.automatic
}

extension EnvironmentValues {
  internal var buttonBorderShape: ButtonBorderShape {
    get { self[ButtonBorderShapeKey.self] }
    set { self[ButtonBorderShapeKey.self] = newValue }
  }
}

extension View {
  /// Selects the shape of bordered and glass buttons in this view.
  public func buttonBorderShape(_ shape: ButtonBorderShape) -> some View {
    environment(\.buttonBorderShape, shape)
  }
}
