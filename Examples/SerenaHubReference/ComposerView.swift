import Serena
import SerenaKit

struct ComposerView: View {
  @Bindable var model: ReferenceEditor
  var initiallyFocused = false
  let onSend: @AppActor (String, [ComposerAttachment]) -> Void
  @Environment(\.theme) private var theme
  @Environment(\.reduceTransparency) private var opaque
  @Environment(\.openWindow) private var openWindow
  @FocusState private var focused: Bool
  @State private var showHints = false

  private var primary: EventModifiers {
    KeyModifiers.primaryEditing == .meta ? .command : .control
  }

  private var command: String { primary == .command ? "⌘" : "⌃" }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      EditableTextSurface(
        delegate: model, minHeight: 42, maxHeight: 222, lineHeight: 20, verticalBleed: 3,
        label: "Message"
      )
      .placeholder {
        Text("Write a message or type @")
          .foregroundStyle(theme.palette.foregroundMuted)
      }
      .background(theme.palette.surface.opacity(opaque ? 1 : 0.48))
      .fillCrossAxis()
      .id("composer.editor")
      .focused($focused)
      .onChange(of: focused, initial: true) { model.isFocused = $0 }
      .onDisappear { model.isFocused = false }
      .onAppear { if initiallyFocused { focused = true } }
      if !model.suggestions.isEmpty { completions }
      if !model.attachments.isEmpty { attachments }
      toolbar
    }
    .padding(10)
    .fillCrossAxis()
    .background(theme.palette.surface.opacity(opaque ? 1 : 0.56))
    .border(model.isTargeted ? theme.palette.accent : theme.palette.border, width: 1)
    .cornerRadius(18)
    .glassEffect(opaque ? .identity : .regular, in: RoundedRectangle(cornerRadius: 18))
    .onFileDrop(
      of: [.file, .url, .text, .image, .video], isTargeted: $model.isTargeted,
      destinationID: { model.draftGeneration }
    ) {
      model.drop($0)
    }
    .onModifiersChange { showHints = $0.contains(.primaryEditing) }
    .id("composer")
  }

  @AppActor private var completions: some View {
    let options = model.suggestions
    let current = (model.suggestionIndex ?? 0) % max(1, options.count)
    return HStack(spacing: 6) {
      ForEach(options, id: \.self) { handle in
        Button(handle) { model.complete(handle) }
          .buttonStyle(.plain)
          .font(ReferenceFonts.shared.font(12, weight: 550))
          .padding(horizontal: 8, vertical: 5)
          .background(options[current] == handle ? theme.palette.accentSubtle : .clear)
          .cornerRadius(8)
          .id("composer.mention.\(handle)")
          .nonFocusStealingInteractive()
      }
    }
  }

  @AppActor private var attachments: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 6) {
        ForEach(model.attachments) { item in
          HStack(spacing: 6) {
            Text(item.title)
              .font(ReferenceFonts.shared.font(12))
              .lineLimit(1)
              .frame(maxWidth: 160)
              .osDraggable(item.data)
            Button("×") { model.attachments.removeAll { $0.id == item.id } }
              .buttonStyle(.plain)
              .accessibilityLabel("Remove \(item.title)")
              .id("composer.remove.\(item.id)")
              .nonFocusStealingInteractive()
          }
          .padding(horizontal: 8, vertical: 4)
          .background(theme.palette.surfaceSubtle)
          .cornerRadius(8)
        }
      }
    }
    .frame(height: 32)
    .fillCrossAxis()
  }

  @AppActor private var toolbar: some View {
    let radius: Float = 10
    return HStack(alignment: .center, spacing: 2) {
      tool("Outdent", symbol: "chevron-left", hint: command + "[") {
        model.changeIndent(by: -1)
      }
      .keyboardShortcut(.leftBracket, modifiers: primary)
      tool("Indent", symbol: "chevron-right", hint: command + "]") {
        model.changeIndent(by: 1)
      }
      .keyboardShortcut(.rightBracket, modifiers: primary)
      tool("Task", symbol: "check", hint: "Task", action: model.toggleTask)
      tool("Code block", symbol: "chevron.left.forwardslash.chevron.right", hint: "⌃`") {
        model.toggleCode()
      }
      .keyboardShortcut(.grave, modifiers: .control)
      tool("Settings", symbol: "settings", hint: command + ",") { openWindow(id: "settings") }
        .keyboardShortcut(.comma, modifiers: primary)
      Spacer()
      Button(action: { model.send(onSend) }) {
        Text(showHints ? command + "↵" : "Send")
          .font(ReferenceFonts.shared.font(13, weight: 620))
          .frame(width: 60, height: 30, alignment: .center)
      }
      .buttonStyle(ActionButtonStyle(cornerRadius: radius))
      .cornerRadius(radius)
      .accessibilityLabel("Send message")
      .disabled(!model.canSend)
      .keyboardShortcut(.return, modifiers: primary)
      .id("composer.send")
      .nonFocusStealingInteractive()
    }
    .fillCrossAxis()
    .id(showHints ? "composer.hints" : "composer.toolbar")
  }

  @AppActor private func tool(
    _ label: String, symbol: String, hint: String, action: @escaping @AppActor () -> Void
  ) -> some View {
    Button(action: action) {
      if showHints {
        Text(hint).font(ReferenceFonts.shared.font(11, weight: 580))
      } else {
        Image(systemName: symbol, size: 15)
      }
    }
    .buttonStyle(.plain)
    .foregroundStyle(theme.palette.foregroundMuted)
    .frame(width: 32, height: 30)
    .accessibilityLabel(label)
    .nonFocusStealingInteractive()
    .help(label)
  }
}
