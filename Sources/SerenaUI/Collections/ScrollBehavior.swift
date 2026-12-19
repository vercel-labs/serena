internal import SerenaCore
internal import SerenaLayout
public import SerenaRuntime

/// Selects the layout decision affected by a default scroll anchor.
@frozen
public enum ScrollAnchorRole: UInt8, Sendable, BitwiseCopyable, Hashable {
  case initialOffset
  case sizeChanges
  case alignment
}

internal struct DefaultScrollAnchorsKey: EnvironmentKey {
  static let defaultValue = ScrollBehavior()
}

internal struct ScrollBehavior: Sendable {
  var initialOffset: UnitPoint?
  var sizeChanges: UnitPoint?
  var alignment: UnitPoint?
  var indicators: ScrollIndicatorStyle?
  var disabled = false
  var phaseChange: (@AppActor (ScrollPhase, ScrollPhase) -> Void)?

  var hasLocalOptions: Bool {
    initialOffset != nil || sizeChanges != nil || alignment != nil || indicators != nil
      || phaseChange != nil
  }
}

private struct ScrollBehaviorView<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content
  let update: @AppActor (inout ScrollBehavior) -> Void

  @AppActor
  func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var env = session.environment
    var behavior = env[DefaultScrollAnchorsKey.self]
    update(&behavior)
    env[DefaultScrollAnchorsKey.self] = behavior
    return session.withScopedEnvironment(
      env, shadowedKeys: [.custom(ObjectIdentifier(DefaultScrollAnchorsKey.self))],
      apply: { $0[DefaultScrollAnchorsKey.self] = behavior },
      body: { $0.lowerView(content, path: path, overlayPatch: overlayPatch) }
    )
  }
}

extension View {
  /// Choose where to open, how to follow resizes, or how to place undersized content.
  public func defaultScrollAnchor(
    _ anchor: UnitPoint?, for role: ScrollAnchorRole
  ) -> some View {
    ScrollBehaviorView(content: self) { options in
      switch role {
      case .initialOffset: options.initialOffset = anchor
      case .sizeChanges: options.sizeChanges = anchor
      case .alignment: options.alignment = anchor
      }
    }
  }

  /// Use one anchor for the initial position, size changes and content alignment.
  public func defaultScrollAnchor(_ anchor: UnitPoint?) -> some View {
    ScrollBehaviorView(content: self) {
      $0.initialOffset = anchor
      $0.sizeChanges = anchor
      $0.alignment = anchor
    }
  }

  /// Disable user scrolling in this subtree while allowing explicit position changes.
  public func scrollDisabled(_ disabled: Bool) -> some View {
    ScrollBehaviorView(content: self) { $0.disabled = $0.disabled || disabled }
  }

  /// Configure the thumb, track and indicator margins on the nearest scroll containers.
  public func scrollIndicatorStyle(_ style: ScrollIndicatorStyle) -> some View {
    ScrollBehaviorView(content: self) { $0.indicators = style }
  }

  /// Observe the ordered transitions of a container, including the end of inertial motion.
  public func onScrollPhaseChange(
    _ action: @escaping @AppActor (ScrollPhase, ScrollPhase) -> Void
  ) -> some View {
    ScrollBehaviorView(content: self) { options in
      let outer = options.phaseChange
      options.phaseChange = { before, after in
        action(before, after)
        outer?(before, after)
      }
    }
  }
}

extension ScrollLayoutHelpers {
  internal static func applyBehavior(to node: inout LoweredNode, session: LoweringSession) {
    guard node.descriptor.scrollEnabled else { return }
    let options = session.environment[DefaultScrollAnchorsKey.self]
    let id = node.descriptor.id
    node.descriptor.scrollDisabled = options.disabled
    let margins = session.environment.contentMarginsState
    let isVirtual = node.descriptor.scrollContentSizeOverride != nil
    node.descriptor.scrollIndicatorStyle = (options.indicators ?? .init()).resolving(
      isDark: session.environment.colorScheme == .dark, margins: margins.indicators,
      virtualContentMargins: isVirtual ? margins.content : .zero
    )
    node.descriptor.scrollInitialAnchor = options.initialOffset.map { SIMD2($0.x, $0.y) }
    node.descriptor.scrollSizeAnchor = options.sizeChanges.map { SIMD2($0.x, $0.y) }
    node.descriptor.scrollAlignmentAnchor = options.alignment.map { SIMD2($0.x, $0.y) }
    node.descriptor.observesScrollPhase =
      options.phaseChange != nil || session.environment[ScrollPositionBindingKey.self] != nil
    node.descriptor.observesScrollGeometry =
      !session.scrollHost.observerChainStack.isEmpty
      || node.children.contains(where: { $0.hasLiveGeometry })
    if isVirtual {
      let style = node.descriptor.style
      let p = style.padding
      let b = style.border
      node.descriptor.scrollContentInsets = EdgeInsets(
        top: p.top + b.top, leading: p.leading + b.leading,
        bottom: p.bottom + b.bottom, trailing: p.trailing + b.trailing
      )
    }
    guard session.isCommit else { return }
    let layer = session.environmentLayer
    let bucket = session.scrollHost
    bucket.scrollRegistrations[id]?.scrollDisabled = options.disabled
    if let callback = options.phaseChange {
      bucket.scrollRegistrations[id]?.phaseChange = { before, after in
        layer.withCurrent { callback(before, after) }
      }
    } else {
      bucket.scrollRegistrations[id]?.phaseChange = nil
    }
  }
}

extension LoweredNode {
  fileprivate var hasLiveGeometry: Bool {
    geometryReaderReport != nil || !geometryChangeObservers.isEmpty
      || action?.interactionExtras?.inputHandlers.hasHover == true || action?.hasHover == true
      || action?.interactionExtras?.inputHandlers.repeatsPress == true
      || children.contains(where: { $0.hasLiveGeometry })
  }
}
