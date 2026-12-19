private import SerenaA11y
internal import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

/// Both picker styles and standalone radio groups move the focus ring with keyboard selection.
internal struct ChoiceGroup<Value: Hashable & Sendable>: View {
  let title: String?
  let selection: Binding<Value>
  let options: [ResolvedPickerOption<Value>]
  let segmented: Bool
  let axis: ControlAxis
  let spacing: Float?
  @FocusState var focus: Int?

  @AppActor
  var body: some View {
    ChoiceContainer(group: self, focus: $focus)
  }
}

private struct ChoiceContainer<Value: Hashable & Sendable>: PrimitiveView, ViewLowerable {
  let group: ChoiceGroup<Value>
  let focus: FocusState<Int?>.Binding

  @AppActor
  func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let size = session.environment.controlSize
    let disabled = !session.environment.isEnabled || overlayPatch?.disabled == true
    let horizontal = group.segmented || group.axis == .horizontal
    let gap = group.spacing ?? (horizontal ? 9 : 4)
    var base = StylePatch()
    base.layout.display = group.segmented ? .custom : .flex
    base.layout.direction = horizontal ? .row : .column
    base.layout.alignItems = horizontal ? .center : .start
    base.layout.columnGap = gap
    base.layout.rowGap = gap
    base.role = group.segmented ? .tabList : .group
    base.label = group.title
    base.disabled = disabled
    if group.segmented {
      base.layout.height = .points(size.segmentHeight)
      base.visual.background = theme.controlSurface(pressed: false)
      base.visual.cornerRadius = size.segmentHeight * 0.25
    }
    if let overlayPatch { base.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: base.id)
    let nav = group.options.map {
      RadioOption(value: $0.value, label: $0.textLabel, isDisabled: $0.isDisabled)
    }
    let selected = group.selection.wrappedValue
    let tabStop =
      nav.firstIndex { $0.value == selected && !$0.isDisabled }
      ?? nav.firstIndex { !$0.isDisabled }
    let rtl = session.environment.layoutDirection.isRTL
    var nodes = session.withTextSelectionDisabled { s in
      s.withContainerDepth { s in
        var nodes: [LoweredNode] = []
        if !group.segmented, let title = group.title {
          let label = Text(title).font(theme.typography.callout)
            .foregroundStyle(disabled ? theme.palette.foregroundSubtle : theme.palette.foreground)
          nodes += s.lowerView(label, path: nodePath.child(0), overlayPatch: nil)
        }
        for (index, option) in group.options.enumerated() {
          let off = disabled || option.isDisabled
          let on = selected == option.value
          let itemPath = nodePath.child(index + 1)
          let row = choice(
            index: index, on: on, off: off, tabStop: tabStop == index, nav: nav,
            rtl: rtl, theme: theme, size: size
          )
          let lowered = s.lowerView(row, path: itemPath, overlayPatch: nil)
          guard var node = lowered.first else { continue }
          // A binding can move the tab stop independently of pointer and key events.
          // Hand off focus before reconciliation can advance to an unrelated control.
          if s.isCommit, !disabled, let tabStop, index != tabStop,
            s.focusedNodeID == node.semantic.id
          {
            focus.store.value = tabStop
          }
          if group.segmented {
            node.action?.segmentGroupID = nodePath.nodeID
          }
          nodes.append(node)
        }
        return nodes
      }
    }
    decorate(&nodes, theme: theme, size: size, rtl: rtl, session: session)
    return [
      session.makeContainerNode(
        path: nodePath, patch: base,
        customLayout: group.segmented ? segmentLayout(size: size, rtl: rtl) : nil,
        provenance: SourceProvenance(), children: nodes
      )
    ]
  }

  @AppActor
  private func choice(
    index: Int, on: Bool, off: Bool, tabStop: Bool, nav: [RadioOption<Value>], rtl: Bool,
    theme: Theme, size: ControlSize
  ) -> some View {
    let option = group.options[index]
    let fg = off ? theme.palette.foregroundSubtle : theme.palette.foreground
    let label = option.labelView ?? AnyView(Text(option.textLabel))
    let selection = group.selection
    let diameter = size.choiceDiameter
    return HStack(spacing: 5, contentAlignment: group.segmented ? .center : .leading) {
      if group.segmented {
        label.font(theme.typography.callout).fontWeight(on ? .medium : .regular)
          .foregroundStyle(on && !off ? theme.controlMark : fg).lineLimit(1)
      } else {
        Box().frame(width: diameter, height: diameter).flexShrink(0)
        label.foregroundStyle(fg)
      }
    }
    .optionSemantics(
      role: group.segmented ? .tab : .radio, label: option.textLabel, selected: on,
      disabled: off, index: index, count: nav.count,
      onPress: {
        focus.store.value = index
        if selection.wrappedValue != option.value { selection.wrappedValue = option.value }
      },
      onKeyDown: { key in
        RadioGroup<Value>.handleNavigationKey(
          key, fallbackIndex: index, options: nav, selection: selection,
          focus: focus, rightToLeft: rtl
        )
      }
    )
    .focusable(tabStop && !off)
    .focused(focus, equals: index)
  }

  @AppActor
  private func decorate(
    _ nodes: inout [LoweredNode], theme: Theme, size: ControlSize, rtl: Bool,
    session: LoweringSession
  ) {
    let tint = session.environment.tintColor
    let radius = size.choiceDiameter / 2
    let center = SIMD2<Float>(repeating: radius)
    var previousWasNeutral = false
    for i in nodes.indices {
      let index = rtl && group.segmented ? nodes.count - 1 - i : i
      guard nodes[index].semantic.role == .radio || nodes[index].semantic.role == .tab else {
        continue
      }
      let off = nodes[index].semantic.states.contains(.disabled)
      let on = nodes[index].semantic.states.contains(.checked)
      let down = !off && session.pressedNodeID == nodes[index].descriptor.id
      let fill = theme.choiceFill(selected: on, pressed: down, tint: tint)
      if group.segmented {
        let height = size.segmentHeight
        nodes[index].descriptor.visual.clipToBounds = true
        if nodes[index].descriptor.visual.focusRingWidth > 0 {
          nodes[index].descriptor.visual.applyControlFocus(in: session.environment)
          nodes[index].descriptor.visual.cornerRadius = height * 0.25
        }
        if on || down {
          let color = on ? fill : theme.controlSurface(pressed: true)
          nodes[index].descriptor.visual.background = off ? color.scaledOpacity(by: 0.4) : color
          nodes[index].descriptor.visual.cornerRadius = height * 0.25
        } else if previousWasNeutral {
          let gray: Float = theme.colorScheme == .dark ? 0.28 : 0.71
          nodes[index].descriptor.visual.canvasPrimitives = [
            .rect(
              origin: SIMD2(0, 5), size: SIMD2(1, height - 10),
              fill: .srgb(red: gray, green: gray, blue: gray))
          ]
        }
        previousWasNeutral = !on && !down
      } else if !nodes[index].children.isEmpty {
        var circles: [CanvasPrimitive] = [
          .circle(center: center, radius: radius, fill: fill)
        ]
        if on {
          circles.append(.circle(center: center, radius: radius * 0.32, fill: theme.controlMark))
        }
        nodes[index].children[0].descriptor.visual.canvasPrimitives = circles
        nodes[index].children[0].descriptor.visual.opacity = off ? 0.45 : 1
        nodes[index].children[0].descriptor.visual.cornerRadius = radius
        nodes[index].moveControlFocus(toChild: 0, in: session.environment)
      }
    }
  }

  /// Reserve equal widths even for unequal labels. Derive both edges from the same
  /// division, so painting and hit testing meet exactly at fractional boundaries.
  @AppActor
  private func segmentLayout(size: ControlSize, rtl: Bool) -> CustomLayoutBox {
    let height = size.segmentHeight
    return CustomLayoutBox { _, availableWidth, availableHeight, driver in
      let count = driver.childCount
      guard count > 0 else { return .zero }
      var widest: Float = 0
      for index in 0..<count {
        guard let id = driver.childID(at: index) else { continue }
        let item = driver.measureChild(
          id, availableWidth: .maxContent, availableHeight: .definite(height))
        widest = max(widest, item.size.x)
      }
      let naturalWidth = (widest + height) * Float(count)
      let width = availableWidth.definiteValue ?? naturalWidth
      let rowHeight = availableHeight.definiteValue ?? height
      if driver.isPerformingLayout {
        for index in 0..<count {
          guard let id = driver.childID(at: index) else { continue }
          let column = rtl ? count - 1 - index : index
          let x = width * Float(column) / Float(count)
          let end = width * Float(column + 1) / Float(count)
          driver.placeChild(id, x: x, y: 0, width: end - x, height: rowHeight)
        }
      }
      return LeafMeasurement(size: SIMD2(min(width, naturalWidth), height))
    }
  }
}
