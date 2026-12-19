import Observation
import Serena
import SerenaKit

@AppActor
@Observable
final class KitControlsModel {
  var name = "Inbox"
  var code = ""
  var query = ""
  var frequency = "Now" { didSet { frequencyWrites += 1 } }
  var tone = "Bell" { didSet { toneWrites += 1 } }
  var volume = 50.0
  var repeats = 2
  var shortcut = KitCommandShortcut.standard
  var commandCount = 0
  private(set) var frequencyWrites = 0
  private(set) var toneWrites = 0
  private(set) var resets = 0

  func resetSound() {
    tone = "Bell"
    volume = 50
    repeats = 2
    resets += 1
  }
}

struct KitControlsPanel: View {
  @Bindable var model: KitControlsModel
  let styled: Bool
  let prefix: String
  @Environment(\.theme) private var theme
  @Environment(\.textFieldStyle) private var fieldStyle
  @State private var details = StateMachineRunner<KitSampleModel.SampleSheet>(initialState: nil)
  @State private var reset = StateMachineRunner<KitSampleModel.SampleSheet>(initialState: nil)

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      fields
      Divider()
      delivery
      sound
      actions
      Divider()
      KitCommandsPanel(model: model, styled: styled, prefix: prefix).fillCrossAxis()
    }
  }

  @AppActor
  private var fields: some View {
    VStack(alignment: .leading, spacing: 10) {
      heading("Mailbox")
      TextField("Mailbox name", text: $model.name)
        .frame(minHeight: 32)
        .fillCrossAxis()
        .id("\(prefix)-name")
      SecureField("Access code", text: $model.code)
        .frame(minHeight: 32)
        .fillCrossAxis()
        .id("\(prefix)-secure")
      SearchField("Search messages", text: $model.query, id: "\(prefix)-search")
        .fillCrossAxis()
    }
    .textFieldStyle(styled ? AnyTextFieldStyle(InsetTextFieldStyle()) : fieldStyle)
    .fillCrossAxis()
  }

  @AppActor
  private var delivery: some View {
    VStack(alignment: .leading, spacing: 12) {
      heading("Notifications")
      Picker(
        "Delivery", selection: $model.frequency,
        options: ["Now", "Daily", "Weekly"].map { PickerOption(value: $0, label: $0) }
      )
      .pickerStyle(.segmented)
      .fillCrossAxis()
      .id("\(prefix)-delivery")
      RadioGroup(
        options: [
          RadioOption(value: "Bell", label: "Bell"),
          RadioOption(value: "Ping", label: "Ping", isDisabled: true),
          RadioOption(value: "Pop", label: "Pop"),
        ],
        selection: $model.tone, axis: .horizontal, spacing: 14
      )
      .accessibilityLabel("Sound")
      .id("\(prefix)-tone")
    }
    .fillCrossAxis()
  }

  @AppActor
  private var sound: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center) {
        Text("Volume")
        Spacer()
        Text("\(Int(model.volume))%")
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("\(prefix)-level")
      }
      .fillCrossAxis()
      Slider(value: $model.volume, in: 0...100, step: 5)
        .accessibilityLabel("Volume")
        .fillCrossAxis()
        .id("\(prefix)-volume")
      Stepper("Repeats", value: $model.repeats, in: 1...10)
        .fillCrossAxis()
        .id("\(prefix)-repeats")
    }
    .fillCrossAxis()
  }

  @AppActor
  private var actions: some View {
    let showDetails = presentation($details)
    let confirmReset = presentation($reset)
    return HStack(alignment: .center, spacing: 8) {
      Menu("Level") {
        Button("Louder") { KitCommand.raise.apply(to: model) }
          .disabled(model.volume == 100)
          .id("\(prefix)-louder")
        Button("Softer") { KitCommand.lower.apply(to: model) }
          .disabled(model.volume == 0)
          .id("\(prefix)-softer")
      }
      .id("\(prefix)-menu")
      Button("Info") { details.send(.open) }
        .buttonStyle(.borderless)
        .id("\(prefix)-details")
        .popover(isPresented: showDetails, arrowEdge: .bottom) {
          VStack(alignment: .leading, spacing: 8) {
            heading(model.frequency)
            Text("\(model.tone) at \(Int(model.volume))% × \(model.repeats)")
            Button("Done") { showDetails.wrappedValue = false }
              .buttonStyle(.borderless)
              .id("\(prefix)-dismiss")
          }
          .frame(width: 156)
          .id("\(prefix)-summary")
        }
      Spacer()
      Button("Reset…") { reset.send(.open) }
        .buttonStyle(.borderless)
        .id("\(prefix)-reset")
        .confirmationDialog("Reset sound?", isPresented: confirmReset) {
          Button("Reset sound", role: .destructive) { model.resetSound() }
            .id("\(prefix)-confirm")
          Button("Cancel", role: .cancel) {}.id("\(prefix)-cancel")
        } message: {
          Text("Restore the default tone, volume and repeats.")
        }
    }
    .fillCrossAxis()
  }

  @AppActor
  private func heading(_ title: String) -> some View {
    Text(title)
      .fontWeight(.semiBold)
      .foregroundStyle(theme.palette.foreground)
      .accessibilityRole(.heading)
  }

  @AppActor
  private func presentation(
    _ runner: Binding<StateMachineRunner<KitSampleModel.SampleSheet>>
  ) -> Binding<Bool> {
    let attempt = runner.wrappedValue.state
    return Binding(
      get: { runner.wrappedValue.state != nil },
      set: { if !$0, let attempt { runner.wrappedValue.send(.close(attempt)) } }
    )
  }
}
