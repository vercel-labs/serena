internal import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime
internal import SerenaText

extension LoweringSession {
  internal static func makeDescriptor(
    nodeID: NodeID,
    role: SemanticRole,
    patch: StylePatch,
    layoutDirection: LayoutDirection,
    text: (String, TextStyle)?,
    textSpans: [TextSpan],
    customLayout: CustomLayoutBox?,
    provenance: SourceProvenance,
    children: [LoweredNode]
  ) -> NodeDescriptor {
    var style = patch.layout
    style.layoutDirection = layoutDirection
    if patch.collapsed { style.display = .none }
    return NodeDescriptor(
      id: nodeID,
      key: patch.id ?? patch.accessibilityIdentifier,
      role: role.jsonName,
      label: patch.label,
      style: style,
      visual: patch.visual,
      text: text,
      textSpans: textSpans,
      motionSpec: patch.motionSpec,
      transition: patch.transition,
      loopSpecs: patch.loopSpecs,
      textContentTransition: patch.textContentTransition,
      scrollEnabled: patch.scrollEnabled,
      scrollAxisLock: patch.scrollAxisLock,
      gridColumns: patch.gridColumns,
      gridRows: patch.gridRows,
      customLayout: customLayout,
      provenance: provenance,
      children: []
    )
  }

  internal func applyEnvironmentDisabled(
    to patch: StylePatch,
    role: SemanticRole
  ) -> StylePatch {
    let isInteractiveNode =
      patch.onPress != nil || patch.multiTap != nil || patch.onHover != nil
      || patch.onTextChange != nil || patch.onPointer != nil || patch.onKeyDown != nil
      || patch.onIncrement != nil || patch.onDecrement != nil || patch.focusable == true
      || !patch.gestures.isEmpty || patch.keyboardShortcut != nil
      || patch.draggable != nil || patch.dropDestination != nil
      || role == .button || role == .switchControl || role == .textField
      || role == .multilineTextField || role == .slider || role == .checkbox
      || role == .radio || role == .link
    guard isInteractiveNode, !environment.isEnabled else {
      return patch
    }
    var updated = patch
    updated.disabled = true
    return updated
  }

  internal func makeActionRecord(
    nodeID: NodeID,
    patch: StylePatch,
    layer: EnvironmentScopeLayer
  ) -> ActionRecord? {
    guard
      patch.onPress != nil || patch.multiTap != nil || patch.onHover != nil
        || patch.onTextChange != nil || patch.onPointer != nil || patch.onKeyDown != nil
        || patch.onIncrement != nil || patch.onDecrement != nil || patch.scrollEnabled
        || !patch.gestures.isEmpty || patch.keyboardShortcut != nil
        || patch.draggable != nil || patch.dropDestination != nil
        || patch.isWindowDragRegion || patch.cursorStyle != nil
    else {
      return nil
    }
    let scoped = wrapStylePatchCallbacks(patch, with: layer)
    let extras: ActionInteractionExtras?
    if !scoped.gestures.isEmpty || scoped.keyboardShortcut != nil
      || scoped.draggable != nil || scoped.dropDestination != nil
      || scoped.isWindowDragRegion || scoped.cursorStyle != nil
    {
      extras = ActionInteractionExtras(
        gestures: scoped.gestures,
        keyboardShortcut: scoped.keyboardShortcut,
        draggable: scoped.draggable,
        dropDestination: scoped.dropDestination,
        isWindowDragRegion: scoped.isWindowDragRegion,
        cursorStyle: scoped.cursorStyle
      )
    } else {
      extras = nil
    }
    return ActionRecord(
      nodeID: nodeID,
      key: scoped.accessibilityIdentifier ?? scoped.id,
      disabled: scoped.disabled,
      scrollEnabled: scoped.scrollEnabled,
      onPress: scoped.onPress,
      onHover: scoped.onHover,
      onTextChange: scoped.onTextChange,
      onPointer: scoped.onPointer,
      onKeyDown: scoped.onKeyDown,
      onIncrement: scoped.onIncrement,
      onDecrement: scoped.onDecrement,
      multiTap: scoped.multiTap,
      interactionExtras: extras,
      textFieldBinding: nil,
      onVirtualScroll: nil
    )
  }

  internal func attachTextEditBinding(
    _ binding: TextEditBinding,
    textNodeID: NodeID? = nil,
    leaves: [EditableLeafMapping] = [],
    isMultiline: Bool = false,
    isSecure: Bool = false,
    onSubmit: (@AppActor () -> Void)? = nil,
    to nodeID: NodeID,
    into node: inout LoweredNode
  ) {
    let layer = environmentLayer
    var wrappedBinding = binding
    if let onChange = binding.onChange {
      wrappedBinding.onChange = { text in layer.withCurrent { onChange(text) } }
    }
    let wrappedOnSubmit: (@AppActor () -> Void)?
    if let onSubmit {
      wrappedOnSubmit = { layer.withCurrent { onSubmit() } }
    } else {
      wrappedOnSubmit = nil
    }
    var record =
      node.action
      ?? ActionRecord(
        nodeID: nodeID,
        key: node.descriptor.key,
        disabled: node.semantic.states.contains(.disabled),
        scrollEnabled: node.descriptor.scrollEnabled
      )
    var field = TextFieldBinding(
      wrappedBinding,
      isMultiline: isMultiline,
      isSecure: isSecure,
      onSubmit: wrappedOnSubmit
    )
    let focused = focusedNodeID == SemanticNodeID(nodeID.rawValue)
    var mappings = leaves
    if let textNodeID {
      let text = binding.controller.edit.text
      let count = isSecure ? text.count * "•".utf8.count : text.utf8.count
      mappings = [.init(nodeID: textNodeID, range: 0..<count)]
      if let index = node.children.firstIndex(where: { $0.descriptor.id == textNodeID }) {
        node.children[index].descriptor.style.flexShrink = 0
      }
    }
    node.descriptor.visual.clipToBounds = true
    if isMultiline && !node.descriptor.scrollEnabled {
      node.descriptor.scrollEnabled = true
      node.descriptor.scrollAxisLock = .vertical
      record.scrollEnabled = true
    }
    if isMultiline {
      node.descriptor.scrollIndicatorStyle = node.descriptor.scrollIndicatorStyle.resolving(
        isDark: environment.colorScheme == .dark
      )
    }
    configureEditingLeaves(mappings, binding: &field, focused: focused, node: &node)
    record.textFieldBinding = field
    record.editableTextLeaves = mappings
    node.action = record
    if !node.semantic.states.contains(.disabled)
      && !node.semantic.supportedActions.contains(.setValue)
    {
      node.semantic.supportedActions.append(.setValue)
    }
  }

  internal func attachScrollCallback(
    _ callback: @escaping @AppActor (Float) -> Void,
    rowHeight: Double = 0.0,
    baseOffset: Double = 0.0,
    to nodeID: NodeID,
    into node: inout LoweredNode
  ) {
    var record =
      node.action
      ?? ActionRecord(
        nodeID: nodeID,
        key: node.descriptor.key,
        disabled: node.semantic.states.contains(.disabled),
        scrollEnabled: true
      )
    record.scrollEnabled = true
    record.onVirtualScroll = callback
    record.virtualScrollRowHeight = rowHeight.isFinite ? max(rowHeight, 0.0) : 0.0
    record.virtualScrollBaseOffset = baseOffset.isFinite ? max(baseOffset, 0.0) : 0.0
    node.action = record
  }

  internal func attachFocusRegistration(
    _ registration: FocusBindingRegistration,
    explicitUnfocusable: Bool,
    into node: inout LoweredNode
  ) {
    node.focusRegistrations.append(registration)
    if !environment.isEnabled {
      node.semantic.states.insert(.disabled)
      node.semantic.states.remove(.focusable)
      node.action?.disabled = true
      Self.synchronizeSupportedActions(for: &node)
      return
    }
    guard
      !explicitUnfocusable && !node.explicitlyUnfocusable
        && !node.semantic.states.contains(.disabled)
    else {
      return
    }
    node.semantic.states.insert(.focusable)
    if !node.semantic.supportedActions.contains(.focus) {
      node.semantic.supportedActions.append(.focus)
    }
    if !node.semantic.supportedActions.contains(.blur) {
      node.semantic.supportedActions.append(.blur)
    }
    applyDefaultFocusRing(to: &node)
  }

  internal func applyDefaultFocusRing(to node: inout LoweredNode) {
    let isDisabled = node.semantic.states.contains(.disabled)
    let isFocusable = node.semantic.states.contains(.focusable)
    let isField = node.semantic.role == .textField || node.semantic.role == .multilineTextField
    let isFocused = focusedNodeID == node.semantic.id && (showsFocusRing || isField)
    let effectDisabled = node.focusEffectDisabledOverride ?? environment.isFocusEffectDisabled
    if isFocusable && !isDisabled && isFocused && !effectDisabled {
      if node.descriptor.visual.focusRingColor.alpha <= 0
        || node.descriptor.visual.focusRingWidth <= 0
      {
        node.descriptor.visual.focusRingColor = environment.theme.palette.focusRing
        node.descriptor.visual.focusRingWidth = 2.5
        node.descriptor.visual.focusRingOutset = 2.0
      }
    } else {
      node.descriptor.visual.focusRingColor = .clear
      node.descriptor.visual.focusRingWidth = 0
    }
  }

  internal static func resolveSemantics(
    patch: StylePatch,
    role: SemanticRole
  ) -> (SemanticStates, [SemanticAction]) {
    var states: SemanticStates = []
    if patch.disabled { states.insert(.disabled) }
    if patch.collapsed || patch.accessibilityHidden || patch.visual.isVisuallyHidden
      || patch.layout.display == .none
    {
      states.insert(.hidden)
    }
    if patch.modal || patch.accessibilityTraits.contains(.isModal) { states.insert(.modal) }
    if patch.checked == true { states.insert(.checked) }
    if patch.accessibilityTraits.contains(.isSelected) { states.insert(.selected) }

    let hasTapAction = patch.onPress != nil || patch.multiTap != nil
    let isFocusable: Bool
    if patch.assigned.contains(.focusable) {
      isFocusable = patch.focusable == true
    } else if let explicit = patch.focusable {
      isFocusable = explicit
    } else {
      isFocusable = hasTapAction
    }
    if isFocusable && !patch.disabled {
      states.insert(.focusable)
    }

    var actions: [SemanticAction] = []
    if !patch.disabled {
      if hasTapAction { actions.append(.press) }
      if isFocusable {
        actions.append(.focus)
        actions.append(.blur)
      }
      if role == .textField || role == .multilineTextField {
        actions.append(.setValue)
      }
      if patch.onIncrement != nil { actions.append(.increment) }
      if patch.onDecrement != nil { actions.append(.decrement) }
    }
    if patch.scrollEnabled {
      actions.append(.scrollIntoView)
    }
    return (states, actions)
  }

  internal static func collectNodeIDs(_ rootNode: LoweredNode, into set: inout Set<NodeID>) {
    var stack: [LoweredNode] = [rootNode]
    while let node = stack.popLast() {
      set.insert(node.descriptor.id)
      for maskNode in node.maskNodes {
        stack.append(maskNode)
      }
      for child in node.children {
        stack.append(child)
      }
    }
  }
}
