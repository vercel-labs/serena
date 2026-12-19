# Styling controls with SerenaKit

Use the optional `SerenaKit` product for shared action styles and settings rows.
The app chooses a theme, content, validation and shortcuts. The controls in `SerenaUI`
handle pointer input, focus, accessibility and editing. Import both `Serena` and
`SerenaKit` in the view that uses these styles.

## Try the comparison

Run the showcase from the repository root.

```sh
swift run --package-path Examples serena-showcase --scene kit --window
```

Select Both to put the same controls side by side. Each column owns its own values.
Press Send test, toggle Auto-sync, then use Tab and Space. Compare the counters with
the focus indicators. Select Form for a scrolling settings layout. Use Open sheet to
check presentation and focus return. Narrow the window to stack the columns.

## Style the action

```swift
import Serena
import SerenaKit

struct DeliveryPreferences: View {
  @State private var alerts = false
  @State private var sound = false
  let save: @AppActor () -> Void

  var body: some View {
    Form {
      SwitchRow(
        "Notifications", description: "Include new mail from other inboxes.", isOn: $alerts
      )
      .id("delivery.alerts")

      Toggle("Sound", isOn: $sound)
        .switchAppearance(.standard)

      Button(action: save) {
        Text("Save").padding(horizontal: 14, vertical: 7)
      }
      .buttonStyle(ActionButtonStyle(cornerRadius: 8))
      .accessibilityLabel("Save preferences")
      .id("delivery.save")
    }
    .switchAppearance(.outlinedWhenOff)
  }
}
```

Put padding or a frame on the label to size the painted surface. The style uses the
theme's accent or a local tint, chooses a legible foreground, and paints hover, press
and disabled feedback. A destructive action uses the danger color. Apply `.disabled`,
`.keyboardShortcut`, and the accessibility label to the button. The caller owns the
action, including how it validates and commits its changes.

## Vary the switch without moving it

`SwitchRow` uses a single toggle. Its title is the accessible name and its description
is a hint. Clicking the description also activates the switch. Place any Help button
beside the row so it has its own action and focus stop.

`.outlinedWhenOff` adds a light-mode inner stroke to the off track and flattens the
thumb shadow. The Sound toggle in the example resets the enclosing appearance with
`.standard`. It still respects the theme and any explicit tint. The appearance applies
only to automatic and switch variants. Checkboxes and button-style toggles keep their
own paint.

For an application-specific finish, `SwitchAppearance` is available directly in
`SerenaUI`. Omit a part to inherit it. Use `.standard` on a subtree to clear all its
inherited switch overrides.

```swift
Toggle("Sync", isOn: $sync)
  .switchAppearance(
    SwitchAppearance(
      offOutline: .init(light: .black, dark: .white, width: 1),
      onTrack: .teal, thumb: .white, thumbShadow: ElevationToken.none
    )
  )
```

An explicit tint takes precedence over `onTrack`. The stroke fits inside the track.
These values change neither target size nor thumb travel. Choose a control size for
different dimensions. Use a custom `ToggleStyle` body only when you intend to supply
the interaction yourself. Returning a label alone creates a group with no press action.

## Keep one editor

Use `InsetTextFieldStyle()` to give a text or secure field a rounded border. The style
places `configuration.field` once, and focus changes the stroke color without moving
the caret. `SearchField` adds a search symbol and reserves space for its clear action.

```swift
VStack {
  TextField("Mailbox", text: $name)
  SecureField("Access code", text: $code)
  SearchField("Search messages", text: $query, id: "inbox.search")
}
.textFieldStyle(InsetTextFieldStyle())
```

Use the ID `inbox.search` for editing and `inbox.search-clear` for the clear action when
there is text. Pass a localized `clearLabel` if the window contains multiple searches.
The search field supplies its own decoration. Clicking clear preserves editor focus.

## Show a shortcut or status

`Keycap("⌘K")` displays a shortcut hint. Register the command in the application and
choose an appropriate label for the current keyboard. The hint itself registers no keys.

```swift
Toast(
  "Saved", message: "Delivery preferences updated.",
  dismissID: "delivery.dismiss", dismissLabel: "Dismiss saved message"
) {
  dismissStatus()
}
.tint(.teal)
```

The app owns placement, lifetime and dismissal. Use stable, unique dismiss IDs for
simultaneous messages. The showcase keeps command selection, recording and shortcut
routing local to each example. It also exercises the standard picker, slider, stepper,
menu and presentation behavior under both palettes.
