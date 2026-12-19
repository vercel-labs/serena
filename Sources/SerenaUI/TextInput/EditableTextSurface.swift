public import SerenaEdit
public import SerenaHostSPI
public import SerenaLayout
public import SerenaRuntime
public import SerenaText

/// One editable paragraph or multiline block. Ranges are document UTF-8 bytes. Spans use
/// block-local bytes. Adjacent blocks must be separated by one LF, CR or CRLF.
/// Put inline object metrics on U+FFFC spans and supply their imagery by attachment ID.
public struct EditableBlockPresentation {
  public var range: Range<Int>
  public var style: BlockStyle
  public var textStyle: TextStyle?
  public var spans: [TextSpan]
  public var images: [UInt64: Image]
  public var leading: AnyView?
  public var trailing: AnyView?
  public var insets: EdgeInsets
  /// Receive the proposed checked state when this task is owned by a custom document.
  /// Without a handler only tasks in the controller document are interactive.
  public var onToggleTask: (@AppActor (Bool) -> Void)?

  public init(
    range: Range<Int>, style: BlockStyle = .paragraph, textStyle: TextStyle? = nil,
    spans: [TextSpan] = [], images: [UInt64: Image] = [:],
    leading: AnyView? = nil, trailing: AnyView? = nil, insets: EdgeInsets = .zero,
    onToggleTask: (@AppActor (Bool) -> Void)? = nil
  ) {
    self.range = range
    self.style = style
    self.textStyle = textStyle
    self.spans = spans
    self.images = images
    self.leading = leading
    self.trailing = trailing
    self.insets = insets
    self.onToggleTask = onToggleTask
  }
}

public enum KeyEventResult: Sendable, Equatable {
  case handled
  case ignored
}

/// A custom document engine projects its current display buffer (including preedit) into
/// the controller. Returning true from an interception hook takes ownership of that event.
@AppActor
public protocol RichTextDocumentDelegate: AnyObject {
  var controller: TextFieldController { get }
  var editableBlocks: [EditableBlockPresentation] { get }
  func willInsertText(_ text: String, in range: Range<Int>, isIMECommit: Bool) -> TextEditAction
  func handleEditCommand(_ command: EditCommand) -> Bool
  func handleIME(_ update: IMECompositionEvent) -> Bool
  func handlePaste(_ payload: ClipboardPayload) -> Bool
  func handleKeyDown(_ event: KeyEvent) -> KeyEventResult
  func didChangeText(_ text: String)
  func didChangeCaretRect(_ rect: LayoutRect)
  func didHoverAttachment(id: UInt64, rect: LayoutRect?, wasTruncated: Bool)
}

extension RichTextDocumentDelegate {
  public var editableBlocks: [EditableBlockPresentation] {
    EditableBlockPresentation.paragraphs(for: controller.edit)
  }
  public func willInsertText(
    _ text: String, in range: Range<Int>, isIMECommit: Bool
  ) -> TextEditAction { .insert }
  public func handleEditCommand(_ command: EditCommand) -> Bool { false }
  public func handleIME(_ update: IMECompositionEvent) -> Bool { false }
  public func handlePaste(_ payload: ClipboardPayload) -> Bool { false }
  public func handleKeyDown(_ event: KeyEvent) -> KeyEventResult { .ignored }
  public func didChangeText(_ text: String) {}
  public func didChangeCaretRect(_ rect: LayoutRect) {}
  public func didHoverAttachment(id: UInt64, rect: LayoutRect?, wasTruncated: Bool) {}
}

internal struct EditorHooks {
  var delegate: (any RichTextDocumentDelegate)?
  var insert: (@AppActor (String, Range<Int>, Bool) -> TextEditAction)?
  var paste: (@AppActor (ClipboardPayload) -> Bool)?
  var caret: (@AppActor (LayoutRect) -> Void)?
  var maxHeight: Float?
  var bleed: Float = 0
  var placeholder: AnyView?
}

/// The live environment layer follows cached view rebinding. Keep it attached to the
/// callbacks, including block projection when a key arrives before the next commit.
@AppActor
internal final class EditorCallbacks {
  private let layer: EnvironmentScopeLayer
  private let hooks: EditorHooks

  init?(_ hooks: EditorHooks, layer: EnvironmentScopeLayer) {
    guard hooks.delegate != nil || hooks.insert != nil || hooks.paste != nil || hooks.caret != nil
    else { return nil }
    self.layer = layer
    self.hooks = hooks
  }

  var needsFreshPaste: Bool { hooks.paste != nil || hooks.delegate != nil }
  var reportsCaret: Bool { hooks.caret != nil || hooks.delegate != nil }
  var hasDelegate: Bool { hooks.delegate != nil }

  func call<Result>(_ callback: (EditorHooks) -> Result) -> Result {
    layer.withCurrent { callback(hooks) }
  }

  func handlePaste(_ payload: ClipboardPayload) -> Bool {
    call { $0.paste?(payload) == true || $0.delegate?.handlePaste(payload) == true }
  }

  func handleIME(_ update: IMECompositionEvent) -> Bool {
    call { $0.delegate?.handleIME(update) == true }
  }

  func handleKeyDown(_ key: KeyEvent) -> Bool {
    call { $0.delegate?.handleKeyDown(key) == .handled }
  }

  func reportCaret(_ rect: LayoutRect) {
    call {
      $0.caret?(rect)
      $0.delegate?.didChangeCaretRect(rect)
    }
  }
}

/// A vertically growing editor with independently shaped, decorated blocks. Query offsets
/// are document UTF-8 bytes. Geometry uses the last committed layout in editor coordinates.
public struct EditableTextSurface: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  private let delegate: any RichTextDocumentDelegate
  private let minHeight: Float
  private let lineHeight: Float
  private let label: String?
  private var hooks: EditorHooks

  public init(
    delegate: any RichTextDocumentDelegate, minHeight: Float = 24, maxHeight: Float? = nil,
    lineHeight: Float = 18, verticalBleed: Float = 0, label: String? = nil
  ) {
    self.delegate = delegate
    self.minHeight = minHeight
    self.lineHeight = lineHeight
    self.label = label
    self.hooks = EditorHooks(delegate: delegate, maxHeight: maxHeight, bleed: verticalBleed)
  }

  /// Non-interactive overlay at the empty document's caret origin.
  public func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> Self {
    var result = self
    result.hooks.placeholder = AnyView(content())
    return result
  }

  @AppActor
  public func resetIMEComposition() { delegate.controller.resetIMEComposition() }

  @AppActor
  public func visualLineBoundary(at offset: Int) -> Range<Int>? {
    delegate.controller.visualLineBoundary(at: offset)
  }

  @AppActor
  public func caretRect(at offset: Int) -> LayoutRect? {
    delegate.controller.caretRect(at: offset)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var editor = TextEditor(
      controller: delegate.controller, minHeight: minHeight,
      lineHeight: lineHeight, label: label, onChange: delegate.didChangeText)
    editor.hooks = hooks
    return editor.lower(in: &session, path: path, overlayPatch: overlayPatch)
  }
}

extension TextEditor {
  public func onWillInsertText(
    _ action: @escaping @AppActor (String, Range<Int>, Bool) -> TextEditAction
  ) -> Self {
    var result = self
    result.hooks.insert = action
    return result
  }

  public func onPastePayload(_ action: @escaping @AppActor (ClipboardPayload) -> Bool) -> Self {
    var result = self
    result.hooks.paste = action
    return result
  }

  public func onCaretRectChange(_ action: @escaping @AppActor (LayoutRect) -> Void) -> Self {
    var result = self
    result.hooks.caret = action
    return result
  }
}

extension View {
  /// Let controls inside an editor claim a press without focusing or initiating selection.
  public func nonFocusStealingInteractive() -> some View {
    FocusPreservingControl(content: self)
  }
}

private struct FocusPreservingControl<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content

  @AppActor
  func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    func mark(_ node: inout LoweredNode) {
      // A disabled button has no activation callback but still owns its focus policy.
      if node.action == nil && node.semantic.states.contains(.disabled) {
        node.action = ActionRecord(
          nodeID: node.descriptor.id, key: node.semantic.key, disabled: true, scrollEnabled: false)
      }
      node.action?.preservesFocusOnPress = true
      for idx in node.children.indices { mark(&node.children[idx]) }
    }
    for idx in nodes.indices { mark(&nodes[idx]) }
    return nodes
  }
}
