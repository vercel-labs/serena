private import SerenaA11y
internal import SerenaCore
private import SerenaEdit
internal import SerenaHostSPI
private import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime
private import SerenaText

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// Multi-line scrollable text editor wired to `SerenaEdit.TextEdit` supporting `Binding<String>`,
/// `Binding<AttributedString>` (syncing portable `SerenaTextAttributes` runs to `TextSpan`s), and
/// additive `TextFieldController` multi-cursor editing with undo/redo.
public struct TextEditor: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  private enum Backing {
    case controller(TextFieldController, onChange: (@AppActor (String) -> Void)?)
    case binding(Binding<String>)
    case attributed(Binding<AttributedString>)
  }

  internal let label: String?
  internal let placeholder: String
  internal let minHeight: Float
  internal let lineHeight: Float
  internal let provenance: SourceProvenance
  private let backing: Backing
  internal var hooks = EditorHooks()

  public init(
    controller: TextFieldController,
    placeholder: String = "",
    minHeight: Float = 100,
    lineHeight: Float = 18,
    label: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onChange: (@AppActor (String) -> Void)? = nil
  ) {
    self.label = label
    self.placeholder = placeholder
    self.minHeight = (minHeight.isFinite && minHeight > 0) ? minHeight : 100
    self.lineHeight = (lineHeight.isFinite && lineHeight > 0) ? lineHeight : 18
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .controller(controller, onChange: onChange)
  }

  public init(
    text: Binding<String>,
    placeholder: String = "",
    minHeight: Float = 100,
    lineHeight: Float = 18,
    label: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.placeholder = placeholder
    self.minHeight = (minHeight.isFinite && minHeight > 0) ? minHeight : 100
    self.lineHeight = (lineHeight.isFinite && lineHeight > 0) ? lineHeight : 18
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .binding(text)
  }

  public init(
    text: Binding<AttributedString>,
    placeholder: String = "",
    minHeight: Float = 100,
    lineHeight: Float = 18,
    label: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.placeholder = placeholder
    self.minHeight = (minHeight.isFinite && minHeight > 0) ? minHeight : 100
    self.lineHeight = (lineHeight.isFinite && lineHeight > 0) ? lineHeight : 18
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .attributed(text)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true ? (overlayPatch?.disabled ?? false) : false
    let effectiveDisabled = explicitDisabled || !session.environment.isEnabled

    let base = makeBasePatch(theme: theme, disabled: effectiveDisabled)
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let nodeID = nodePath.nodeID

    let (currentText, textSpans, selectionRange, editBinding) = resolveEditState(
      nodePath: nodePath,
      extraOnChange: merged.onTextChange,
      session: &session
    )

    var finalPatch = merged
    finalPatch.value = currentText
    finalPatch.textSelection = selectionRange

    let children: [LoweredNode]
    let mappings: [EditableLeafMapping]
    let edit = editBinding.controller.edit
    if hooks.delegate != nil || edit.blocks.contains(where: { $0 != .paragraph }) {
      let proposed = session.environmentLayer.withCurrent { hooks.delegate?.editableBlocks ?? [] }
      let blocks = EditableBlockPresentation.validated(proposed, for: edit)
      (children, mappings) = lowerBlocks(
        blocks, controller: editBinding.controller, path: nodePath, patch: finalPatch,
        session: &session)
    } else {
      let child = makeTextChild(
        currentText: currentText, textSpans: textSpans, patch: finalPatch,
        path: nodePath.child(0), session: session)
      children = [child]
      mappings = [.init(nodeID: child.descriptor.id, range: 0..<edit.utf8Count)]
    }
    var node = session.makeContainerNode(
      path: nodePath,
      patch: finalPatch,
      provenance: provenance,
      children: children
    )
    if !effectiveDisabled {
      session.attachTextEditBinding(
        editBinding,
        leaves: mappings,
        isMultiline: true,
        isSecure: false,
        to: nodeID,
        into: &node
      )
      let layer = session.environmentLayer
      node.action?.textFieldBinding?.callbacks = EditorCallbacks(hooks, layer: layer)
      if case .attributed(let binding) = backing {
        node.action?.textFieldBinding?.pendingSpans = { text in
          layer.withCurrent {
            let displayed = SerenaAttributedTextCodec.applyPlainTextEdit(
              oldAttributed: binding.wrappedValue, newText: text
            )
            return SerenaAttributedTextCodec.extractPlainTextAndSpans(from: displayed).spans
          }
        }
      }
    }
    return [node]
  }

  private func makeBasePatch(theme: Theme, disabled: Bool) -> StylePatch {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.overflowY = .scroll
    base.layout.alignItems = .stretch
    base.layout.minWidth = .points(hooks.delegate == nil ? 200 : 1)
    if let height = hooks.maxHeight, height.isFinite {
      base.layout.maxHeight = .points(max(height, minHeight))
    }
    // Keep the first and last insertion points inside the scroll clip.
    let inset = hooks.bleed.isFinite ? max(1, hooks.bleed) : 1
    base.layout.minHeight = .points(minHeight)
    base.layout.padding = EdgeInsets(top: inset, leading: 5, bottom: inset, trailing: 5)
    base.visual.background = disabled ? theme.palette.surfaceSubtle : theme.palette.surface
    base.focusEffectDisabled = true
    base.assigned.insert(.focusEffectDisabled)
    base.visual.clipToBounds = true
    base.scrollEnabled = true
    base.scrollAxisLock = ScrollAxisLock.vertical
    base.role = .multilineTextField
    base.label = label ?? (placeholder.isEmpty ? nil : placeholder)
    base.disabled = disabled
    base.focusable = !disabled
    return base
  }

  @AppActor
  private func makeTextChild(
    currentText: String,
    textSpans: [TextSpan],
    patch: StylePatch,
    path: StructuralPath,
    session: LoweringSession
  ) -> LoweredNode {
    let showingPlaceholder = currentText.isEmpty && !placeholder.isEmpty
    let displayText = showingPlaceholder ? placeholder : currentText
    var textStyle = session.editableTextStyle(
      patch: patch, showingPlaceholder: showingPlaceholder,
      lineHeight: lineHeight)
    textStyle.maxLines = nil
    var childPatch = StylePatch(role: .text, label: displayText)
    childPatch.layout.alignSelf = .stretch
    // The scroll container measures its extent from the full text leaf, not the viewport.
    childPatch.layout.flexShrink = 0
    return session.makeLeafNode(
      path: path,
      patch: childPatch,
      text: (displayText, textStyle),
      textSpans: showingPlaceholder ? [] : textSpans,
      provenance: provenance
    )
  }

  @AppActor
  private func resolveEditState(
    nodePath: StructuralPath,
    extraOnChange: (@AppActor (String) -> Void)?,
    session: inout LoweringSession
  ) -> (String, [TextSpan], Range<Int>, TextEditBinding) {
    switch backing {
    case .controller(let controller, let onChange):
      let current = controller.edit
      let combined: (@AppActor (String) -> Void)? =
        if onChange != nil || extraOnChange != nil {
          { updated in
            onChange?(updated)
            extraOnChange?(updated)
          }
        } else {
          nil
        }
      return (
        current.text,
        current.textSpans(),
        current.selection.range,
        .init(controller: controller, onChange: combined)
      )
    case .binding(let textBinding):
      let statePath = nodePath.child(tag: 0x2A, value: 0)
      let controller = session.retainTextFieldController(
        at: statePath,
        externalText: textBinding.wrappedValue,
        nodeID: nodePath.nodeID
      )
      let current = controller.edit
      let combined: @AppActor (String) -> Void = { updated in
        textBinding.wrappedValue = updated
        extraOnChange?(updated)
      }
      return (
        current.text,
        [],
        current.selection.range,
        .init(controller: controller, onChange: combined)
      )
    case .attributed(let attrBinding):
      let attributed = attrBinding.wrappedValue
      let statePath = nodePath.child(tag: 0x2A, value: 0)
      let controller = session.retainTextFieldController(
        at: statePath, externalText: String(attributed.characters), nodeID: nodePath.nodeID
      )
      let current = controller.edit
      // Shape attributed runs at their displayed byte offsets without writing preedit to the model.
      let displayed =
        current.isComposing
        ? SerenaAttributedTextCodec.applyPlainTextEdit(
          oldAttributed: attributed, newText: current.text
        ) : attributed
      let (_, spans) = SerenaAttributedTextCodec.extractPlainTextAndSpans(from: displayed)
      let combined: @AppActor (String) -> Void = { updated in
        attrBinding.wrappedValue = SerenaAttributedTextCodec.applyPlainTextEdit(
          oldAttributed: attrBinding.wrappedValue,
          newText: updated
        )
        extraOnChange?(updated)
      }
      return (
        current.text,
        spans,
        current.selection.range,
        .init(controller: controller, onChange: combined)
      )
    }
  }
}
