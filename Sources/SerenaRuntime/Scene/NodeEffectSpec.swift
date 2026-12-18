package import SerenaCore
package import SerenaRender

/// Retained render-thread specification for `PrimitiveKind.effect` attached to `NodeVisual`.
package struct NodeEffectSpec: Sendable, Equatable {
  package var kind: EffectKind
  package var phase: EffectPhase
  package var style: UInt32
  package var customShaderID: UInt32
  package var intensity: Float
  package var radius: Float
  package var speed: Float
  package var param0: Float
  package var param1: Float
  package var color0: Color
  package var color1: Color
  package var color2: Color
  package var color3: Color
  package var liveUniforms: LiveUniforms?
  package var uniforms: EffectUniforms?
  package var auxiliary0: ExternalTextureID?
  package var auxiliary1: ExternalTextureID?
  package var liveBars: LiveBars?
  package var glassContainerID: NodeID?
  package var glassContainerSpacing: Float
  package var glassEffectID: GlassEffectKey?
  package var glassUnionID: GlassEffectKey?
  package var glassTransition: GlassTransitionMode
  package var glassShape: GlassShapeKind
  package var metaballs: [SIMD4<Float>]
  package var isInteractiveGlass: Bool
  package var animated: Bool

  package init(
    kind: EffectKind,
    phase: EffectPhase = .draw,
    style: UInt32 = 0,
    customShaderID: UInt32 = 0,
    intensity: Float = 1.0,
    radius: Float = 0.0,
    speed: Float = 1.0,
    param0: Float = 0.0,
    param1: Float = 0.0,
    color0: Color = .clear,
    color1: Color = .clear,
    color2: Color = .clear,
    color3: Color = .clear,
    liveUniforms: LiveUniforms? = nil,
    uniforms: EffectUniforms? = nil,
    auxiliary0: ExternalTextureID? = nil,
    auxiliary1: ExternalTextureID? = nil,
    liveBars: LiveBars? = nil,
    glassContainerID: NodeID? = nil,
    glassContainerSpacing: Float = 0.0,
    glassEffectID: GlassEffectKey? = nil,
    glassUnionID: GlassEffectKey? = nil,
    glassTransition: GlassTransitionMode = .matchedGeometry,
    glassShape: GlassShapeKind = .roundedRect,
    metaballs: [SIMD4<Float>] = [],
    isInteractiveGlass: Bool = false,
    animated: Bool = false
  ) {
    self.kind = kind
    self.phase = phase
    self.style = style
    self.customShaderID = customShaderID
    self.intensity = intensity.isFinite ? max(intensity, 0.0) : 1.0
    self.radius = radius.isFinite ? max(radius, 0.0) : 0.0
    self.speed = speed.isFinite ? max(speed, 0.0) : 1.0
    self.param0 = param0.isFinite ? param0 : 0.0
    self.param1 = param1.isFinite ? param1 : 0.0
    self.color0 = color0
    self.color1 = color1
    self.color2 = color2
    self.color3 = color3
    self.liveUniforms = liveUniforms
    self.uniforms = uniforms
    self.auxiliary0 = auxiliary0
    self.auxiliary1 = auxiliary1
    self.liveBars = liveBars
    self.glassContainerID = glassContainerID
    self.glassEffectID = glassEffectID
    self.glassUnionID = glassUnionID
    self.glassTransition = glassTransition
    self.glassShape = glassShape
    self.metaballs = metaballs
    self.glassContainerSpacing =
      glassContainerSpacing.isFinite ? max(glassContainerSpacing, 0.0) : 0.0
    self.isInteractiveGlass = isInteractiveGlass
    self.animated = animated
  }

  /// Whether this effect draws behind the node's own background fill and children.
  package var drawsBeforeBackground: Bool {
    switch kind {
    case .glow, .pulse, .liquidGlass, .meshGradient, .audioBars, .metaball:
      return true
    case .grain, .shimmer:
      return false
    case .custom:
      return phase == .backdrop
    }
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.kind == rhs.kind
      && lhs.phase == rhs.phase
      && lhs.style == rhs.style
      && lhs.customShaderID == rhs.customShaderID
      && lhs.intensity == rhs.intensity
      && lhs.radius == rhs.radius
      && lhs.speed == rhs.speed
      && lhs.param0 == rhs.param0
      && lhs.param1 == rhs.param1
      && lhs.color0 == rhs.color0
      && lhs.color1 == rhs.color1
      && lhs.color2 == rhs.color2
      && lhs.color3 == rhs.color3
      && lhs.liveUniforms === rhs.liveUniforms
      && lhs.uniforms === rhs.uniforms
      && lhs.auxiliary0 == rhs.auxiliary0
      && lhs.auxiliary1 == rhs.auxiliary1
      && lhs.liveBars === rhs.liveBars
      && lhs.glassContainerID == rhs.glassContainerID
      && lhs.glassContainerSpacing == rhs.glassContainerSpacing
      && lhs.glassEffectID == rhs.glassEffectID
      && lhs.glassUnionID == rhs.glassUnionID
      && lhs.glassTransition == rhs.glassTransition
      && lhs.glassShape == rhs.glassShape
      && lhs.metaballs == rhs.metaballs
      && lhs.isInteractiveGlass == rhs.isInteractiveGlass
      && lhs.animated == rhs.animated
  }
}
