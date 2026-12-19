private import SerenaA11y
internal import SerenaRuntime

/// Forward the focus ring from a labeled control to its thumb or arrows. Labels and
/// value labels are arbitrary views, so identify the part independently of layout.
internal struct AdjustableControl<Content: View>: PrimitiveView, ViewLowerable {
  enum Part { case slider, stepper, thumb }

  let content: Content
  let part: Part

  @AppActor
  func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var patch = overlayPatch
    if part == .slider {
      // Retain intrinsic thumb travel in an HStack, respecting explicit narrow frames.
      var sizing = overlayPatch ?? StylePatch()
      if sizing.assigned.isDisjoint(with: [.width, .minWidth, .maxWidth]) {
        sizing.layout.minWidth = .points(160)
        sizing.assigned.insert(.minWidth)
        patch = sizing
      }
    }
    var nodes = session.lowerView(content, path: path, overlayPatch: patch)
    guard nodes.count == 1 else { return nodes }
    if part == .thumb {
      nodes[0].markControlFocusTarget()
    } else if nodes[0].descriptor.visual.focusRingWidth > 0 {
      nodes[0].forwardControlFocus(in: session.environment)
    }
    return nodes
  }
}

extension LoweredNode {
  fileprivate mutating func forwardControlFocus(in environment: EnvironmentValues) {
    guard !isControlFocusTarget else { return }
    for index in children.indices.reversed() where children[index].hasControlFocusTarget {
      moveControlFocus(toChild: index, in: environment)
      children[index].forwardControlFocus(in: environment)
      return
    }
  }

  private var hasControlFocusTarget: Bool {
    isControlFocusTarget
      || (!semantic.states.contains(.focusable)
        && children.contains(where: \.hasControlFocusTarget))
  }
}
