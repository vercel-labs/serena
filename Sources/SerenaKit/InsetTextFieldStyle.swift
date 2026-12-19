private import SerenaCore
public import SerenaUI

/// A rounded field that highlights focus without moving the editor or its text.
///
/// Apply to either a `TextField` or a `SecureField`. The control keeps its original
/// editor, including its selection, composition, and secure masking policies.
public struct InsetTextFieldStyle: TextFieldStyle, Equatable {
  public init() {}

  public func makeBody(configuration: TextFieldStyleConfiguration) -> some View {
    InsetSurface(configuration: configuration, search: nil)
  }
}

/// A single-line editor with a search icon and a focus-preserving clear button.
public struct SearchField: View {
  private let title: String
  private let text: Binding<String>
  private let fieldID: String
  private let clearLabel: String

  /// The editor uses `id` and the clear action uses the same ID with `-clear` appended.
  /// Set `clearLabel` to distinguish multiple searches for assistive technology.
  public init(
    _ title: String, text: Binding<String>, id: String, clearLabel: String = "Clear search"
  ) {
    self.title = title
    self.text = text
    fieldID = id
    self.clearLabel = clearLabel
  }

  public var body: some View {
    TextField(title, text: text)
      .submitLabel(.search)
      .accessibilityAddTraits(.isSearchField)
      .id(fieldID)
      .textFieldStyle(
        SearchDecoration(text: text, clearID: "\(fieldID)-clear", clearLabel: clearLabel)
      )
  }
}

private struct SearchDecoration: TextFieldStyle {
  let text: Binding<String>
  let clearID: String
  let clearLabel: String

  func makeBody(configuration: TextFieldStyleConfiguration) -> some View {
    InsetSurface(configuration: configuration, search: self)
  }
}

private struct InsetSurface: View {
  let configuration: TextFieldStyleConfiguration
  let search: SearchDecoration?
  @Environment(\.theme) private var theme
  @Environment(\.increaseContrast) private var contrast

  var body: some View {
    let palette = theme.palette
    let disabled = configuration.isDisabled
    let focused = configuration.isFocused && !disabled
    let stroke: Float = focused ? 2 : 1
    let border = contrast ? palette.foregroundMuted : palette.border
    HStack(alignment: .center, spacing: 6) {
      if search != nil {
        Image(systemName: "magnifyingglass", size: 13)
          .foregroundStyle(palette.foregroundMuted)
          .accessibilityHidden(true)
          .flexShrink(0)
      }
      configuration.field
        .focusEffectDisabled()
        .frame(minWidth: 0, minHeight: 24)
        .flexGrow(1)
        .flexShrink(1)
      if let search {
        if search.text.wrappedValue.isEmpty {
          Box().frame(width: 24, height: 24).flexShrink(0)
        } else {
          Button {
            search.text.wrappedValue = ""
          } label: {
            Image(systemName: "xmark.circle.fill", size: 13)
              .foregroundStyle(disabled ? palette.foregroundSubtle : palette.foregroundMuted)
          }
          .buttonStyle(.plain)
          .frame(width: 24, height: 24)
          .flexShrink(0)
          .cursor(.pointer)
          .accessibilityLabel(search.clearLabel)
          .id(search.clearID)
          .nonFocusStealingInteractive()
        }
      }
    }
    // The border participates in layout. Keep its combined inset with padding constant.
    .padding(
      top: 4 - stroke, leading: 9 - stroke, bottom: 4 - stroke,
      trailing: (search == nil ? 9 : 4) - stroke
    )
    .background(disabled ? palette.surfaceSubtle : palette.surface)
    .border(focused ? palette.focusRing : border, width: stroke)
    .cornerRadius(theme.radii.md)
  }
}
