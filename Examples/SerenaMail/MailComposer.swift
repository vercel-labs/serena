import Observation
import Serena

struct MailComposerSheetView: View {
  @Bindable var model: MailModel
  let attempt: Attempt

  var body: some View {
    ComposerForm(
      draft: $model.draft, id: "mail-composer", cancel: { model.composer.send(.dismiss(attempt)) },
      send: { model.sendComposerDraft(attempt) }
    )
    .frame(width: 540)
    .id("mail-composer-sheet")
    .accessibilityLabel("Compose message")
  }
}

struct MailComposerWindowView: View {
  let draft: ComposeDraft
  @State private var edit: ComposeDraft?
  @State private var sent = false
  @Environment(\.theme) private var theme
  @Environment(\.safeAreaInsets) private var safeArea

  var body: some View {
    let binding = Binding(
      get: { edit ?? draft },
      set: {
        edit = $0
        sent = false
      })
    ComposerForm(
      draft: binding, id: "mail-window", sent: sent,
      titlebarInset: safeArea.leading > 0 ? 28 : 0, send: { sent = true }
    )
    .frame(width: .percent(1), height: .percent(1))
    .environment(\.theme, theme.mailTheme)
    .id("mail-composer-window")
    .accessibilityLabel("Compose message")
  }
}

private struct ComposerForm: View {
  let draft: Binding<ComposeDraft>
  let id: String
  var sent = false
  var titlebarInset: Float = 0
  var cancel: (@AppActor () -> Void)?
  let send: @AppActor () -> Void
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 12) {
        Text("New message").font(.system(size: 21, weight: .semiBold))
          .foregroundStyle(theme.palette.foreground)
        Spacer()
        if let cancel {
          Button("Cancel", action: cancel)
            .buttonStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(theme.palette.foregroundMuted)
            .frame(minHeight: 32)
            .id("mail-composer-cancel")
            .accessibilityLabel("Cancel message")
        }
        MailSendButton(id: "\(id)-send", title: sent ? "Sent" : "Send", action: send)
          .disabled(sent || draft.wrappedValue.to.trimmingASCIIWhitespace().isEmpty)
      }
      .fillCrossAxis()
      .windowDragRegion()
      .padding(top: 0, leading: 0, bottom: 18, trailing: 0)
      Divider()
      field("To", key: \.to)
      field("Cc", key: \.cc)
      field("Subject", key: \.subject)
      TextEditor(text: binding(\.body), placeholder: "Write your message…", minHeight: 190)
        .textFieldStyle(.plain)
        .fillCrossAxis()
        .flexGrow(1)
        .id("\(id)-body")
        .accessibilityLabel("Message body")
    }
    .padding(top: 24 + titlebarInset, leading: 24, bottom: 24, trailing: 24)
    .background(theme.palette.canvas)
  }

  @AppActor
  private func binding(_ key: WritableKeyPath<ComposeDraft, String>) -> Binding<String> {
    Binding(
      get: { draft.wrappedValue[keyPath: key] }, set: { draft.wrappedValue[keyPath: key] = $0 })
  }

  @AppActor
  private func field(_ title: String, key: WritableKeyPath<ComposeDraft, String>) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 10) {
        Text(title).font(.system(size: 13, weight: .medium))
          .foregroundStyle(theme.palette.foregroundSubtle)
          .frame(width: 56, alignment: .leading)
        TextField("", text: binding(key))
          .textFieldStyle(.plain)
          .frame(minHeight: 40)
          .flexGrow(1)
          .id("\(id)-\(title.lowercased())")
          .accessibilityLabel(title)
      }
      .fillCrossAxis()
      Divider()
    }
    .fillCrossAxis()
  }
}
