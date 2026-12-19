# Desktop control references

## Capture setup

I ran a 400 × 560 pt SwiftUI form in an NSHostingView on macOS 27.2.1 (26B131)
at 2× scale. It used the system accent, regular control size and 20 pt form
insets. The form used the standard segmented and horizontal radio picker
styles, checkbox toggle style, stepped slider, stepper, text editor and
secure field. The images include the 32 pt title bar. Coordinates below
start at the top left of the content, in points.

I posted mouse events to the window, sampled the bound values during each
gesture and captured the window with screencapture. For the stepper I
recorded event and value timestamps on the same monotonic clock. Screenshots
during a press include the active appearance.

| Light | Dark |
| --- | --- |
| ![Native form in light mode](showcase-controls/light.png) | ![Native form in dark mode](showcase-controls/dark.png) |

## Hit testing and state changes

- The three segments occupy 225 × 24 pt. A divider separates adjacent
  unselected segments. Pressing Metal previews that choice while GPU stays
  selected. Dragging into CPU Ref moves the preview. The selection changes
  from 0 to 2 only on release.
- Checkboxes and radios use 16 pt indicators with about 5 pt before the
  label. Pressing the checkbox label darkens the indicator. Dragging out
  and releasing leaves the value unchanged. Pressing the third radio
  option keeps the second selected until release.
- The 360 pt slider spans x = 20 through 380, with range 0...100 and
  step 1. Its 6 pt track carries a white 20 × 16 pt thumb at rest.
  At 72%, pressing at x = 280 keeps the value at 72. Dragging to x = 147
  sets 33 and releasing keeps 33. Pressing the track at x = 85 sets 16
  immediately. The thumb expands and becomes translucent during tracking.
- The 20 × 24 pt stepper changes on mouse-down. In a hold starting at 6,
  the first three changes landed at 4, 505 and 605 ms, then every 100 ms.
  Moving outside paused changes for the full 501 ms outside. Moving back
  resumed the cadence and crossing into the other half reversed direction.
  With keyboard focus, Up and Down changed the value. Left and Right did
  nothing.

| Drag between segments | Press the slider thumb |
| --- | --- |
| ![Native picker preview](showcase-controls/segment-drag.png) | ![Native slider press](showcase-controls/slider-down.png) |

## Keyboard focus

In a separate AppKit window I made each standard NSControl the first responder
in turn. The ring follows the selected segment, the slider thumb, the two
arrows together, or the individual checkbox or radio indicator. The neighboring
label stays outside the ring. This check uses explicit keyboard focus so it
doesn't depend on the user's Tab navigation setting.

| Slider | Checkbox | Stepper |
| --- | --- | --- |
| ![Slider](showcase-controls/focus-slider.png) | ![Checkbox](showcase-controls/focus-checkbox.png) | ![Stepper](showcase-controls/focus-stepper.png) |

## Text input

The secure field is 26 pt high with a 1 pt edge and a focus ring extending
about 3 pt outside. Focusing the field keeps its text and adjacent labels
in place. The multiline editor shows a caret without a surrounding focus
ring. The token in the captures is synthetic.

| Editor focus | Secure field focus |
| --- | --- |
| ![Native editor caret](showcase-controls/editor.png) | ![Native field focus ring](showcase-controls/focused.png) |

## Recheck Serena

Run `swift run --package-path Examples serena-showcase --scene primitives --window`.
Repeat the gestures above using the chart controls. Check that exposure and sample
count affect the plotted values, that highlighting follows the peak, and that
pinning changes the list header. Resize to a single column, then use Tab and
Shift-Tab to reach both text inputs and return to the chart. Check that the
focused field remains visible and the text stays put when focus changes.

The [dark showcase capture](../docs/assets/showcase-primitives.png) uses the
same controls in Serena's own layout. The reference form isolates platform
behavior. It has different labels, content widths and sample data.
