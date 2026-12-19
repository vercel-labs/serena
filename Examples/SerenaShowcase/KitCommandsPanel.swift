import Serena
import SerenaKit

/// A chord delivered by Serena to the focused command section in this window.
struct KitCommandShortcut: Equatable, Sendable {
  #if os(macOS)
    static let standard = Self(letter: "K", modifiers: .meta)
    static let instruction = "Press Command or Control with a letter."
  #else
    static let standard = Self(letter: "K", modifiers: .control)
    static let instruction = "Press Control with a letter."
  #endif

  private let letter: String
  private let modifiers: KeyModifiers

  private init(letter: String, modifiers: KeyModifiers) {
    self.letter = letter
    self.modifiers = modifiers
  }

  init?(_ event: KeyEvent) {
    let flags = event.modifiers.subtracting(.capsLock)
    #if os(macOS)
      guard !flags.isDisjoint(with: [.meta, .control]) else { return nil }
    #else
      guard flags.contains(.control), !flags.contains(.meta) else { return nil }
    #endif
    guard event.isDown, !event.isRepeat,
      let text = event.unshiftedCharacter, text.count == 1, text.first?.isLetter == true
    else { return nil }
    self.init(letter: text.uppercased(), modifiers: flags)
  }

  var label: String {
    var result = ""
    #if os(macOS)
      if modifiers.contains(.control) { result += "⌃" }
      if modifiers.contains(.alt) { result += "⌥" }
      if modifiers.contains(.shift) { result += "⇧" }
      if modifiers.contains(.meta) { result += "⌘" }
    #else
      result = "Ctrl+"
      if modifiers.contains(.alt) { result += "Alt+" }
      if modifiers.contains(.shift) { result += "Shift+" }
    #endif
    return result + letter
  }
}

enum KitCommand: String, Sendable, CaseIterable {
  case raise, lower, mute

  var title: String {
    switch self {
    case .raise: "Raise volume"
    case .lower: "Lower volume"
    case .mute: "Mute notifications"
    }
  }

  @AppActor
  func apply(to model: KitControlsModel) {
    switch self {
    case .raise: model.volume = min(100, model.volume + 10)
    case .lower: model.volume = max(0, model.volume - 10)
    case .mute: model.volume = 0
    }
    model.commandCount += 1
  }
}

enum KitCommandPresentation: StateMachine {
  enum Mode: Sendable {
    case record, palette
  }

  struct Sheet: Identifiable, Sendable {
    let id: Attempt
    let mode: Mode
  }

  enum Event: Sendable {
    case open(Mode)
    case cancel(Attempt)
    case save(Attempt, KitCommandShortcut)
    case run(Attempt, KitCommand)
  }

  enum Effect: Sendable {
    case save(KitCommandShortcut)
    case run(KitCommand)
  }

  static func step(
    state: inout Sheet?, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch event {
    case .open(let mode) where state == nil:
      state = Sheet(id: sequence.next(), mode: mode)
    case .cancel(let token) where token == state?.id:
      state = nil
    case .save(let token, let shortcut) where token == state?.id && state?.mode == .record:
      state = nil
      return .one(.save(shortcut))
    case .run(let token, let command) where token == state?.id && state?.mode == .palette:
      state = nil
      return .one(.run(command))
    default:
      break
    }
    return .none
  }
}

struct KitCommandsPanel: View {
  let model: KitControlsModel
  let styled: Bool
  let prefix: String
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var enabled
  @Environment(\.viewportSize) private var viewport
  @State private var presentation = StateMachineRunner<KitCommandPresentation>(initialState: nil)
  @State private var receipt: String?

  private var id: String { "\(prefix)-commands" }

  var body: some View {
    let token = presentation.state?.id
    let sheet = Binding<KitCommandPresentation.Sheet?>(
      get: { presentation.state },
      set: { if $0 == nil, let token { presentation.send(.cancel(token)) } }
    )
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 6) {
        Text("Commands")
          .fontWeight(.semiBold)
          .foregroundStyle(theme.palette.foreground)
          .accessibilityRole(.heading)
        Spacer()
        legend
      }
      .fillCrossAxis()
      HStack(alignment: .center, spacing: 8) {
        Button("Open palette") { presentation.send(.open(.palette)) }
          .accessibilityHint("Shortcut \(model.shortcut.label) while Commands has focus")
          .id("\(id)-open")
        Button("Record…") { presentation.send(.open(.record)) }
          .buttonStyle(.borderless)
          .accessibilityLabel("Record shortcut")
          .id("\(id)-record")
      }
      if let receipt {
        notice(receipt)
      } else {
        Text("The shortcut works while a command button has focus.")
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
          .lineLimit(nil)
      }
    }
    .onKeyDown { key in
      guard enabled, KitCommandShortcut(key) == model.shortcut else { return false }
      presentation.send(.open(.palette))
      return true
    }
    .id(id)
    .sheet(item: sheet) { item in
      let width = min(340, viewport.x - 50 - theme.spacing.lg * 2)
      switch item.mode {
      case .record:
        KitCommandRecorder(id: id) { shortcut in
          commit(.save(item.id, shortcut))
        }
        .frame(width: width)
      case .palette:
        KitCommandPalette(styled: styled, id: id) { command in
          commit(.run(item.id, command))
        }
        .frame(width: width)
      }
    }
  }

  @AppActor
  @ViewBuilder
  private var legend: some View {
    if styled {
      Keycap(model.shortcut.label).id("\(id)-shortcut")
    } else {
      Text(model.shortcut.label)
        .font(.system(size: 11, weight: .semiBold, design: .monospaced))
        .padding(horizontal: 10, vertical: 3)
        .id("\(id)-shortcut")
    }
  }

  @AppActor
  private func commit(_ event: KitCommandPresentation.Event) {
    guard enabled else { return }
    presentation.send(event).forEachEffect { effect in
      switch effect {
      case .save(let shortcut):
        model.shortcut = shortcut
      case .run(let command):
        command.apply(to: model)
        receipt = "Volume set to \(Int(model.volume))%"
      }
    }
  }

  @AppActor
  @ViewBuilder
  private func notice(_ message: String) -> some View {
    let dismissID = "\(id)-dismiss"
    let dismissLabel = "Dismiss volume update"
    if styled {
      Toast("Sound updated", message: message, dismissID: dismissID, dismissLabel: dismissLabel) {
        receipt = nil
      }
      .tint(theme.palette.success)
      .fillCrossAxis()
      .id("\(id)-toast")
    } else {
      HStack(alignment: .center, spacing: 8) {
        Text(message).font(theme.typography.caption).liveRegion(.polite)
        Spacer()
        Button("Dismiss") { receipt = nil }
          .buttonStyle(.borderless)
          .accessibilityLabel(dismissLabel)
          .id(dismissID)
      }
      .fillCrossAxis()
      .id("\(id)-toast")
    }
  }
}

private struct KitCommandRecorder: View {
  let id: String
  let save: @AppActor (KitCommandShortcut) -> Void
  @Environment(\.theme) private var theme
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused = true

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Record shortcut")
        .fontWeight(.semiBold)
        .accessibilityRole(.heading)
      Text(KitCommandShortcut.instruction)
        .lineLimit(nil)
        .foregroundStyle(theme.palette.foregroundMuted)
      Button("Cancel") { dismiss() }
        .focused($focused)
        .id("\(id)-cancel")
    }
    .id("\(id)-recorder")
    .onKeyDown { event in
      guard let shortcut = KitCommandShortcut(event) else { return false }
      save(shortcut)
      return true
    }
  }
}

private struct KitCommandPalette: View {
  let styled: Bool
  let id: String
  let run: @AppActor (KitCommand) -> Void
  @Environment(\.theme) private var theme
  @Environment(\.textFieldStyle) private var fieldStyle
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused = true
  @State private var query = ""
  @State private var selection = 0

  @AppActor
  private var matches: [KitCommand] {
    let needle = query.lowercased()
    return KitCommand.allCases.filter { needle.isEmpty || $0.title.lowercased().contains(needle) }
  }

  var body: some View {
    let results = matches
    let current = results.indices.contains(selection) ? results[selection] : nil
    VStack(alignment: .leading, spacing: 8) {
      TextField(
        "Find a command",
        text: Binding(
          get: { query },
          set: {
            query = $0
            selection = 0
          })
      )
      .textFieldStyle(styled ? AnyTextFieldStyle(InsetTextFieldStyle()) : fieldStyle)
      .focused($focused)
      .accessibilityAddTraits(.isSearchField)
      .onKeyDown { handle($0) }
      .fillCrossAxis()
      .id("\(id)-search")
      if results.isEmpty {
        Text("No matching commands")
          .foregroundStyle(theme.palette.foregroundMuted)
          .liveRegion(.polite)
          .id("\(id)-empty")
      } else {
        ForEach(results, id: \.self) { command in
          row(command, selected: current == command)
        }
      }
      Button("Cancel") { dismiss() }
        .buttonStyle(.borderless)
        .id("\(id)-cancel")
    }
    .accessibilityLabel("Command palette")
    .id("\(id)-palette")
  }

  @AppActor
  private func row(_ command: KitCommand, selected: Bool) -> some View {
    Button {
      run(command)
    } label: {
      HStack(alignment: .center, spacing: 6) {
        Text(command.title).foregroundStyle(theme.palette.foreground)
        Spacer()
        if selected {
          Text("↩").foregroundStyle(theme.palette.foregroundMuted).accessibilityHidden(true)
        }
      }
      .padding(8)
      .flexGrow(1)
      .background(selected ? theme.palette.selection : .clear)
      .cornerRadius(theme.radii.md)
    }
    .buttonStyle(.plain)
    .fillCrossAxis()
    .accessibilityLabel(command.title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .id("\(id)-\(command.rawValue)")
  }

  @AppActor
  private func handle(_ event: KeyEvent) -> Bool {
    guard event.modifiers.subtracting(.capsLock).isEmpty else { return false }
    let results = matches
    switch event.code {
    case .arrowDown, .arrowUp:
      if !results.isEmpty {
        let delta = event.code == .arrowDown ? 1 : -1
        selection = (selection + results.count + delta) % results.count
      }
      return true
    case .enter, .numpadEnter:
      if !event.isRepeat && results.indices.contains(selection) { run(results[selection]) }
      return true
    default:
      return false
    }
  }
}
