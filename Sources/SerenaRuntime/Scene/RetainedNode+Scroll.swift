public import SerenaCore
public import SerenaLayout

/// Specification for 120 Hz `@RenderActor` GPU sticky header pinning inside a scroll container.
///
/// Shifts the pinned node's visual Y (and its subtree & hit rect) on `@RenderActor` directly from
/// live `ScrollPhysics` state with zero `@AppActor` commits.
@frozen
public struct StickyPinSpec: BitwiseCopyable, Sendable, Equatable {
  public var scrollContainerID: NodeID
  /// Offset in logical points from the scroll container's visible top edge.
  public var pinTop: Float
  /// Section start Y in scroll-content space.
  public var minContentY: Double
  /// Section end Y in scroll-content space.
  public var maxContentY: Double

  @inlinable
  public init(
    scrollContainerID: NodeID,
    pinTop: Float = 0,
    minContentY: Double,
    maxContentY: Double
  ) {
    let safeMin = minContentY.isFinite ? minContentY : 0
    self.scrollContainerID = scrollContainerID
    self.pinTop = pinTop.isFinite ? pinTop : 0
    self.minContentY = safeMin
    self.maxContentY = maxContentY.isFinite ? maxContentY : safeMin
  }
}

/// Live scroll viewport geometry reported by `RenderPipeline` in logical points.
@frozen
public struct ScrollGeometry: BitwiseCopyable, Sendable, Equatable {
  public var contentOffset: SIMD2<Float>
  public var contentSize: SIMD2<Float>
  public var containerSize: SIMD2<Float>
  /// Visible rectangle in scroll-content space (`origin == contentOffset`,
  /// `size == containerSize`).
  public var visibleRect: LayoutRect

  @inlinable
  public init(
    contentOffset: SIMD2<Float>,
    contentSize: SIMD2<Float>,
    containerSize: SIMD2<Float>,
    visibleRect: LayoutRect
  ) {
    self.contentOffset = contentOffset
    self.contentSize = contentSize
    self.containerSize = containerSize
    self.visibleRect = visibleRect
  }
}

/// Render-actor scroll gesture lifecycle phase driving drag tracking and inertial release.
@frozen
package enum ScrollGesturePhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case began = 0
  case changed = 1
  case ended = 2
  case momentum = 3
  case cancelled = 4
  case discrete = 5
  case mayBegin = 6
}

/// Native OS-synthesized momentum phase following a trackpad flick release on `@RenderActor`.
@frozen
package enum ScrollGestureMomentumPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable,
  CaseIterable
{
  case none = 0
  case began = 1
  case changed = 2
  case ended = 3
  case cancelled = 4
}

/// Single-hop live scroll state snapshot for a virtualized scroll container on `@RenderActor`.
@frozen
package struct VirtualScrollSyncEntry: BitwiseCopyable, Sendable, Equatable {
  package let nodeID: NodeID
  package let offsetY: Double
  package let maxY: Double
  package let isActive: Bool

  @inlinable
  package init(nodeID: NodeID, offsetY: Double, maxY: Double, isActive: Bool) {
    self.nodeID = nodeID
    self.offsetY = offsetY
    self.maxY = maxY
    self.isActive = isActive
  }
}

/// The activity of a scroll container, including motion that continues after input ends.
@frozen
public enum ScrollPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case idle
  case tracking
  case interacting
  case decelerating
  case animating
}

/// Overlay scrollbar geometry and opacity in logical points and unit fractions.
/// The indicator track also respects any content insets reserved for overlay chrome.
@frozen
public struct ScrollIndicatorStyle: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Collapsed thumb thickness. Zero suppresses both painting and hit testing.
  public let thumbWidth: Float
  /// Linear alpha of the thumb, resolved against the scroll view's color scheme.
  public var opacity: Float { opacityOverride ?? (isDark ? 0.314 : 0.784) }
  public var hoverOpacity: Float {
    hoverOpacityOverride ?? opacityOverride ?? (isDark ? 0.331 : 0.784)
  }
  public var cornerRadius: Float { radiusOverride ?? thumbWidth / 2 }
  /// Hide the track until the pointer enters the scrollbar.
  public let trackless: Bool
  public private(set) var indicatorInsets: EdgeInsets
  private let opacityOverride: Float?
  private let hoverOpacityOverride: Float?
  internal let radiusOverride: Float?
  internal private(set) var isDark = false

  package func resolving(
    isDark: Bool, margins: EdgeInsets = .zero, virtualContentMargins: EdgeInsets = .zero
  ) -> Self {
    var style = self
    style.isDark = isDark
    guard margins != .zero || virtualContentMargins != .zero else { return style }
    // A virtual list's content insets already include its content margins. The track
    // adjustment can be negative when the indicator sits closer to the viewport edge.
    let extra = Self.sanitized(margins)
    let padding = Self.sanitized(virtualContentMargins)
    style.indicatorInsets = EdgeInsets(
      top: indicatorInsets.top + extra.top - padding.top,
      leading: indicatorInsets.leading + extra.leading - padding.leading,
      bottom: indicatorInsets.bottom + extra.bottom - padding.bottom,
      trailing: indicatorInsets.trailing + extra.trailing - padding.trailing
    )
    return style
  }

  public init(
    thumbWidth: Float = 6,
    opacity: Float? = nil,
    hoverOpacity: Float? = nil,
    cornerRadius: Float? = nil,
    trackless: Bool = true,
    indicatorInsets: EdgeInsets = .zero
  ) {
    self.thumbWidth = thumbWidth.isFinite ? max(thumbWidth, 0) : 6
    self.opacityOverride = opacity.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
    self.hoverOpacityOverride = hoverOpacity.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
    self.radiusOverride = cornerRadius.flatMap { $0.isFinite ? max($0, 0) : nil }
    self.trackless = trackless
    self.indicatorInsets = Self.sanitized(indicatorInsets)
  }

  internal static func sanitized(_ insets: EdgeInsets) -> EdgeInsets {
    func safe(_ length: Float) -> Float {
      length.isFinite ? min(max(length, 0), .greatestFiniteMagnitude / 8) : 0
    }
    return EdgeInsets(
      top: safe(insets.top), leading: safe(insets.leading),
      bottom: safe(insets.bottom), trailing: safe(insets.trailing)
    )
  }
}
