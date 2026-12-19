# SerenaKit and native control styles

**Implementation update.** [Results and screenshots](serena-kit-verification.md) cover the
five stages below. The [control style guide](../Sources/Serena/Serena.docc/ControlStyles.md)
shows how to use the optional product. The original measurements below describe the baseline.

**Research proposal · Serena baseline `743cd4b`.** Keep platform controls in `SerenaUI`.
Try an opt-in set of visual styles and reusable compositions in the example apps. Use
**SerenaKit** as the working name. Publish a separate library only if two apps can use the
same public interface while keeping their own identity and interaction policies.

The first experiment is small. Style the Send buttons in Mail and Hub through the public
`ButtonStyle` API. Then give a standard switch a second appearance while keeping the same
focus target, checked state and activation paths. These exercises answer different questions.
The buttons tell us how much the public API already supports. The switch tells us where a
visual change needs support from the control itself.

A developer who writes `Toggle("Sync", isOn: …)` should get a polished platform control.
A developer designing a distinctive settings panel should be able to change its appearance
without taking responsibility for keyboard navigation or accessibility. Both should benefit
from the same fixes to interaction and layout.

Jump to the [Rune evidence](#what-the-three-rune-apps-actually-share), the
[interaction experiment](#a-small-interaction-experiment), the
[focus comparisons](#what-focus-should-look-like), the [design](#proposed-design),
the [implementation order](#what-to-build-in-order)
or the [verification plan](#how-to-judge-the-result).

## What the three Rune apps actually share

The strongest evidence for a common visual language is in the dependency locks and assets.
At the releases below, all three desktops use Rune Kit and the OpenCode theme. Each also
has application code that changes the result. None of the three desktop lockfiles contains
`anomaly-rune-ui`.

| Desktop source | Locked Rune | What the product chooses |
| --- | --- | --- |
| [OpenCode 2.6.4][oc] | [0762f0724][oc-lock] | Aliases `rune-kit-core` as `rune-kit`. Its [palette][oc-palette] adjusts focus and supports custom colors. |
| [Darkline 1.1.0][dark] | [d525746df][dark-lock] | Customizes [chrome and control colors][dark-chrome] and attaches a [kit scrollbar][dark-settings] to a scroll container. |
| [Hex 3.9.0][hex] | [21b8b993d][hex-lock] | Adjusts [segment spacing and the off-switch outline][hex-chrome]. Its [design guide][hex-guide] explicitly follows OpenCode Desktop. |

I compared those three Rune revisions, [Anomaly UI's pin][anomaly-pin] and the
[inspected Rune checkout][rune]. All five contain identical Git objects for these paths
inside `themes/opencode`.

| Input | Git object ID |
| --- | --- |
| `assets/theme.json` | `17b79330457621b3b8ee30d1d22b32947d3f41e1` |
| `assets/fonts` (directory tree) | `7704e8fcef5fdd67194cfe9bfde1817859ef71e5` |
| `src/icons.rs` | `be91cee47936b18656925420dc731f10e8d169d0` |

This establishes shared inputs across different framework revisions. The audit covers
public source and lockfiles. It cannot establish which pixels ship in a particular binary,
whether implementation code was copied, or what private dependencies exist.

### Where each responsibility lives

- [Rune and `rune-headless`][rune-layers] provide layout, rendering and reusable interaction
  behavior. [`rune-kit-core`][rune-kit] defines styled controls and the values they read.
  [`rune-kit`][rune-export] re-exports the implementation with additional features.
- The [fallback kit][neutral] is neutral. The [gallery][gallery] chooses OpenCode by default.
  That difference matters when using a demo as evidence for a framework default.
- The [OpenCode theme][theme] includes [Inter and IBM Plex Mono][fonts]. Its
  [generator][generator] reads computed browser styles for both appearances.
  [Rune's comparison tool][diff] renders equivalent stories at matched sizes and scale.
  The theme gives the apps consistent inputs. The comparison tool makes drift visible.
- [Anomaly UI][anomaly] is a public, Git-pinned internal alpha. It gathers components from
  Hex, Spaceman and Deadbolt, starts from [the OpenCode kit][anomaly-theme], and adds settings
  screens, keycaps, shortcut recording, command palettes, sheets and toasts. Its
  [Utility, Vault and Workspace profiles][profiles] use 48, 40 and 52 pt regular rows.
  This is good evidence for putting density and repeated compositions near the applications.

Recheck in a Rune checkout containing the pinned commits. Run each gallery command separately
and compare the same story, scheme and control state.

```sh
for revision in 0762f0724 d525746df 21b8b993d 92819f25c e8662cdb5
do
  git ls-tree "${revision}:themes/opencode" -- assets/theme.json assets/fonts src/icons.rs
done
cargo run -p kit-gallery -- --explorer
cargo run -p kit-gallery -- --explorer --kit neutral
```

### Which ideas transfer

| Evidence | Direction for Serena |
| --- | --- |
| [OpenCode][oc-switch] and [Hex][hex-switch] request a web switch. [Darkline][dark-switch] requests flat shading. The [switch][rune-switch] separates geometry and finish. | Allow different track, outline and thumb treatments on the same built-in switch. Start with its dimensions fixed. |
| The [Rune slider][rune-slider] has a 4 pt rail and 18 pt round thumb. Its [neutral][neutral-slider] and [OpenCode][oc-slider] thumb shadows have one and three layers respectively. | Style the moving part independently. For macOS, start from the measured 6 pt track and 20 × 16 pt resting thumb. Only add shadow layers if a measured example needs them. |
| [Hex][hex-hover] limits hover to actionable regions. [Darkline][dark-hover] gives immediate feedback on entry and a short exit. | A switch beside explanatory text should light up exactly where the switch can be activated. Reserve full-row feedback for full-row actions. |
| [Anomaly's segments][anomaly-segment] animate two edges for pointer selection and land immediately for the keyboard and reduced motion. | Model preview, committed value and visual travel separately. Verify keyboard focus synchronously. Evaluate this spring only as an optional treatment. |
| [Rune's scrollbar][rune-scroll] expands from 6 to 10 pt with a 2 pt edge gap and a 750 ms hold. | Preserve Serena's [AppKit measurements](scroll-indicators.md). Its 6 to 11 pt expansion, 3 pt edge gap, 500 ms hold and 250 ms fade have different hit-testing consequences. |

## What Serena can already do

[Theme][s-theme] holds palette, typography, radii, spacing, elevation and motion.
[Scene.themeResolver][s-display] receives scheme and increased contrast.
[View modifiers][s-modifiers] scope a preferred theme or tint.
[Control styles][s-styles] cover buttons, toggles, pickers, text fields, labels and progress
views. The [environment][s-env] scopes these styles. Their configurations confer different
responsibilities on the author.

| Control | Who owns the interaction today | Consequence for the kit |
| --- | --- | --- |
| [Button][s-button] | A custom style gets label, role and pressed state. The button keeps its action and disabled behavior. | Try a visual style directly. Check focus bounds and pointer feedback in the resulting layout. |
| [Toggle][s-toggle] | The standard switch owns a binding, role, checked state, focus and press. A custom body gets a label and binding, constant when disabled, inside a group. | A body that draws a track alone is insufficient. Put paint customization on the standard path. |
| [Picker][s-picker] | Custom bodies can choose values. The built-in [choice group][s-choice] manages navigation between options. | Keep keyboard navigation, preview and cancellation in the group. Allow segment surfaces to vary. |
| [Text field][s-field] | A custom decoration can place `configuration.field`, the live editor. | Place it once. Preserve selection, marked text, secure masking, hit testing and caret coordinates. |
| [Slider][s-slider] and [stepper][s-stepper] | Built-in code handles parts, tracking and [adjustments][s-adjust]. There is no matching public body-style protocol for these controls. | Expose a part only when a real design needs it. Keep drag math and repeat timing private. |

### A small interaction experiment

I ran a Swift 6.4.4 headless probe on arm64 macOS. Each case had a fresh 240 × 80 session,
reduced motion, a Boolean initially false and no focus. The control was named Power with
`.id("probe")`. I recorded the initial semantic node, sent Tab then Space, and issued
`session.press(id: "probe")`. The custom button used the same Boolean toggle action.

| Case | Role at `probe` | Tab focuses | After Space | Press on `probe` |
| --- | --- | --- | --- | --- |
| Default Toggle and explicit `.switch` | `switchControl` | probe | on, checked | returns to off |
| `.checkbox` | `checkbox` | probe | checked | unchecks |
| `.button` on Toggle | `button` | probe | on, checked | returns to off |
| ToggleStyle returning `configuration.label` | `group` | nothing | still off | rejected |
| ToggleStyle returning a Button that toggles the binding | `group` | child button | on | rejected |
| ButtonStyle returning `configuration.label` | `button` | probe | on | returns to off |

In the child-button case, pressing the child by its own ID switched the value back. The
wrapper had no checked state. This is useful freedom for a genuinely different control.
It is a poor default for a color change. A kit switch must pass the first row's checks
under its original ID. This experiment covers Serena's semantic tree and synthetic input.
A live accessibility provider and screen reader need an independent check.

To reproduce the label-only case in a SerenaTesting fixture, run this probe on the app
actor. Remove the `.toggleStyle` modifier for the standard switch. The two results should
be `(false, false)` and `(true, true)` respectively. The [style fixtures][t-styles] include
the child-button pattern.

```swift
import Observation
import SerenaCore
import SerenaTesting
import SerenaUI

struct LabelOnly: ToggleStyle, Equatable {
  func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    configuration.label
  }
}

@AppActor @Observable final class PowerModel {
  var on = false
}

@AppActor func probe() async throws -> (afterSpace: Bool, acceptedPress: Bool) {
  let model = PowerModel()
  let binding = Binding(get: { model.on }, set: { model.on = $0 })
  let session = try await HeadlessSession(width: 240, height: 80, reducedMotion: true) {
    Toggle("Power", isOn: binding).toggleStyle(LabelOnly()).id("probe")
  }
  try await session.key(.tab)
  try await session.key(.space)
  let afterSpace = model.on
  return (afterSpace, try await session.press(id: "probe"))
}
```

### What focus should look like

These paired crops show why one generic outline around a styled view will fail. The target
for Tab, the clickable area, the painted shape and the ring can all differ.

| AppKit | Serena | Inspect |
| --- | --- | --- |
| <img src="serena-kit/appkit-segment.png" width="245" alt="AppKit selection on Both"> | <img src="serena-kit/serena-segment.png" width="245" alt="Serena selection on Both"> | Ring around Both. No divider against the selected fill. |
| <img src="serena-kit/appkit-slider.png" width="161" alt="AppKit slider thumb"> | <img src="serena-kit/serena-slider.png" width="161" alt="Serena slider thumb"> | Ring follows the thumb across the ticks. |
| <img src="serena-kit/appkit-stepper.png" width="35" alt="AppKit stepper"> | <img src="serena-kit/serena-stepper.png" width="35" alt="Serena stepper"> | Two press regions share one focus outline. |
| <img src="serena-kit/appkit-check.png" width="125" alt="AppKit checked option"> | <img src="serena-kit/serena-check.png" width="125" alt="Serena checked option"> | The label activates the checkbox and stays outside the ring. |

Both columns are light at 2×. AppKit used a key 400 × 260 pt Aqua window on macOS 27.2.1,
ordinary controls made first responder individually and a window capture after about 420 ms.
Segments were 75 pt wide. The slider was 355 pt wide at 72 of 100 with 101 tick marks.
Serena used the [primitives scene][s-primitives] at 800 × 600 and keyboard traversal.
The crops retain original pixels and show only part of the slider. Origins were chosen
manually. The matching ring targets are encouraging. Compare the checkbox mark, label
weight, stepper strokes and ring color before declaring visual parity. These stills tell
us little about tracking or motion. See [desktop control measurements](showcase-controls.md)
for press, drag and repeat traces.

## Proposed design

### Draw the boundary at the behavior

| Owner | Belongs here | Examples |
| --- | --- | --- |
| `SerenaUI` | Standard appearance, layout, hit testing, gesture capture, focus, semantics, editing and interaction timing. Public visual inputs where justified. | A switch changes state once. A stepper repeats. A clipped control receives keyboard reveal. |
| Optional `SerenaKit` | Reusable styles, meaningful combinations of existing tokens, accessible compositions and consistent treatments of control parts. | Prominent and quiet actions, a labeled settings row, a shortcut hint, a scoped switch finish. |
| Application | Fonts, icons, brand palette, density choices, localized copy, window layout, commands and business state. | Mail's send validity, Hub's hint mode, which panels a workspace opens. |

Consider three alternatives. A single branded default would let a product decision change
every desktop. A family of parallel controls such as `KitToggle` would spread fixes for
capture, focus and semantics across two implementations. A separate headless framework
would require extracting private machinery before a consumer has shown the need. Start
with public view composition. Revisit extracting behavior only for a demonstrated second
implementation with the same interaction contract and substantially different structure.

Use a shared helper target in the [Examples package][s-examples] for the experiment.
It must build as a consumer, with public imports and no access to lowering internals.
If it earns a product, declare `SerenaKit` explicitly in [Package.swift][s-package], starting
with direct dependencies on `SerenaCore` and `SerenaUI`. Leave the `Serena` umbrella unchanged.
Keep the dependency one way. The standard controls must work when the kit is absent.

### Resolve appearance locally

1. **Resolve a full theme per scene.** Start from the requested light or dark preset, apply
   product palette and typography, and honor increased contrast. A scheme override can
   change [`colorScheme` independently of `theme`][s-values]. Exercise a live scheme change
   with two windows open so a stale light palette in a dark window is visible.
2. **Choose the control and its built-in variant.** Keep `.toggleStyle(.checkbox)`,
   `.buttonStyle(.plain)` and `.textFieldStyle(.plain)` meaningful inside a branded subtree.
   A switch-specific setting has no effect on a checkbox. A custom body owns its contents.
   Check [menu panels][s-menu] and [dialog actions][s-dialogs], which apply their own styles.
3. **Resolve each supported part.** Use a local explicit value, then the nearest scoped
   value, then the built-in fallback. Give an explicit tint precedence for accent-derived
   parts. Keep destructive and disabled semantics independent of accent. Define a way to
   restore the platform treatment inside a branded region. A missing value inherits.
4. **Keep provenance.** [Choice appearance][s-appearance] compares several palette entries
   with standard colors to infer customization. An explicit color can equal today's default.
   Test that case. Encode inheritance and explicit reset directly in any added appearance
   value so an equality comparison between colors never has to determine author intent.
5. **Apply accessibility and state rules.** Disabled controls reject activation and lose
   pressed feedback. Keyboard focus stays visible over selection. Check the composited
   colors in increased contrast and provide opaque surfaces for reduced transparency.
   Honor reduced motion even when a style specifies animation. Focus must never move text.

Use small, typed, equatable, `Sendable` values. Keep the [existing style protocols][s-styles]
for authored views. Avoid a dictionary keyed by component, state and string, a second global
theme, or a class per control. A style that uses only palette values can be a pure function
of the theme. Introduce a named component value when two parts sharing a color today need
to vary independently in an actual design.

### Worked example — a switch finish

Start by varying `controlTrack`, `controlTrackActive` and `controlThumb` on a scoped copy of
`Theme`. Check sibling controls and thumb elevation. If that expresses the intended design
without affecting neighbors, stop there. A useful harder case is an outline only on an
off switch in a light panel plus a flatter thumb, with the surrounding slider unchanged.

For that case test a **proposed** `SwitchAppearance` value in `SerenaUI`, read by the
built-in switch during lowering. A kit could supply the value through a scoped modifier.
The following API is illustrative.

```swift
// Proposed usage in a settings pane
Form {
  Toggle("Sync", isOn: $sync)
    .id("settings.sync")
  Toggle("Show badges", isOn: $badges)
    .toggleStyle(.checkbox)
}
.switchAppearance(.outlinedWhenOff)
```

The kit would define `.outlinedWhenOff` using public part values. Limit the experiment to
off-track outline color and width, track fills, thumb fill and shadow. Draw the outline
inside the track. A paint value has no action, focus ID, gesture, timer or binding.
Keep control-size selection, label layout, track position and knob travel in
[`switchMetrics` and `makeTrackNode`][s-toggle].

| Regular switch in Serena | Track | Knob | End inset | Travel |
| --- | --- | --- | --- | --- |
| Outside a form | 44 × 26 pt | 20 pt | 3 pt | 18 pt |
| In a form | 38 × 22 pt | 18 pt | 2 pt | 16 pt |

Travel is track width minus knob diameter minus both end insets. These are Serena's
current values. Measure `NSSwitch` separately before claiming native parity. A change of
finish should leave both end positions, row height, baseline, semantic bounds and Tab order
unchanged. If a design needs another size, first try `controlSize`. Treat any further
geometry API as a separate decision with layout, hit-test and drag tests.

### Layout and frame costs

- Measure the label and reserve the trailing control's space before deciding to wrap or stack.
  Use leading and trailing alignment. Test long translations, right-to-left layout, enlarged
  text, mixed icon sizes and fractional display scaling. Keep the hit area independent of
  shadow extent. Clip fills at their shape and effects at the correct ancestor viewport.
- Resolve styling while lowering on `@AppActor`. Track reads of the relevant environment
  values. Changing an equal style should be cheap. Changing one scope should update affected
  descendants, including presented content, and leave a sibling window alone.
- Preserve the control's identity when appearance changes. Recolor during an active drag
  without moving its anchor. On a geometry change, rebase from the current value or cancel
  cleanly according to the control's tracking rules. Test removal, disable, blur and modal
  presentation while pressed. A cancelled hold cannot keep firing.
- Follow the [frame pipeline][s-arch]. Pass resolved values through `SceneCommit`.
  Keep live animation sampling on `@RenderActor`. Do no theme traversal, closure creation
  or collection allocation per animated frame. Keep timed transitions in the existing
  owners using `SerenaCore.StateMachine`, fenced attempts and inline effects.
- Measure idle, continuous pointer movement, press/drag, a theme change and scrolling the
  million-row list separately. Record frame times, allocations, row evaluations and damage.
  In steady state a hovering switch should never invalidate a whole list. A focus ring
  needs damage coverage at both its departing and arriving positions.

## What to build, in order

### 1. Establish the comparison before designing an API

Add a compact control comparison scene to the showcase. Give each example a stable ID,
a native column and an opt-in column, plus a way to view either at full width. Show the
resolved theme, size and input state alongside the examples. Keep diagnostic readouts
outside the measured regions. Drive both columns from equivalent, independent models so
one side's accidental double activation is visible. Make native the initial selection.

Start with one action, one switch and one row. Capture idle, keyboard focus, hover,
press inside, drag outside, reentry, release, disabled, selected and disabled-selected
where applicable. Add a view of the same controls inside a scrolling form and a modal.
A manually forced state is useful for comparing paint. Require an input replay to reach
each interactive state before accepting its behavior.

**Exit test.** Deliberately move a ring by one point, remove a focus target and trigger
an action twice in a disposable fixture. The geometry, semantic and action checks should
each catch their own fault. Save the relevant region and event sequence on failure.

### 2. Prove reuse with the two Send buttons

[Mail's styles][s-mailstyle] build the paper-plane label, padding, foreground, fill and
corner radius around a plain button. [Hub's composer][s-hub] has a 60 × 30 button with
a custom font, a keyboard hint, a shortcut and a focus-preserving interaction modifier.
Factor only the shared decisions about foreground, surface, pressed treatment, disabled
treatment and corner shape. Let callers supply content and layout. Keep the action,
validation, shortcuts, accessibility label and ID on each real button.
Read `@Environment(\.isEnabled)` in the style's returned view for disabled paint.
`ButtonStyleConfiguration` supplies label, role and pressed state only.

The [Mail composer][s-mail] is useful because Send sits inside a window drag region.
Here are the initial semantic bounds in points from a light 560 × 480 headless run at 1×.
Use these to spot layout movement under the same settings. They are specific to this fixture.

| ID | x | y | Width | Height |
| --- | ---: | ---: | ---: | ---: |
| `mail-window-send` | 476.5 | 0 | 83.5 | 37.2 |
| `mail-window-to` | 66 | 56.2 | 494 | 40 |
| `mail-window-subject` | 66 | 138.2 | 494 | 40 |
| `mail-window-body` | 0 | 179.2 | 560 | 300.8 |

**Exit test.** In Mail, remove the recipient, try Send, restore the recipient, press once
and verify the local Sent state. Edit the subject and verify reactivation. On desktop,
drag the empty header and press the action separately. In Hub, toggle shortcut hints,
check the accessible name stays “Send message”, press the keyboard shortcut and verify one
send. Exercise the toolbar with a selection and marked text. Start with [Mail's fixture][t-mail]
and [Hub's editor tests][t-hub]. If all that survives extraction is a pair of palette reads,
leave the styling with the apps.

### 3. Prove part styling and a settings composition

Use [Settings][s-settings] and the comparison scene. Exercise the same labeled switch in and
out of `Form`, then in a row with a description and an optional secondary action. Wrap the
description before compressing the switch. Keep a label associated with its control. Make
an independent help action a sibling with its own focus and hover. Avoid nesting the switch
inside a row button. When the whole row toggles one value, expose one activation target.

**Exit test.** Record the original ID, role, label, checked value, actions, focus order,
bounds and number of writes for every test. The two finishes must agree after each event.
Test a disabled switch and a press followed by removal. Flip light to dark with focus held.
Show that the off outline changes while a sibling checkbox, slider and second window retain
their own treatment. If scoped theme values suffice, leave the control API alone.

### 4. Expand by observed need

| Priority | Next example | Failure that should block it |
| --- | --- | --- |
| First | Text field decoration, secure field, search with clear action | Two live editors, leaked secure text, focus changing text position, misplaced input method candidate window, clear action stealing selection. |
| First | Segmented and radio choices | Hover moves the value, dragging commits an intermediate segment, arrow keys get stuck on a disabled choice, ring covers the row. |
| Next | Slider and stepper | Pressing an off-center thumb jumps, an enlarged thumb changes tracking, or a captured repeat survives cancellation. |
| Next | Menu, popover, confirmation sheet | Wrong window theme, clipped panel, duplicate action, Escape leaks to the parent, or focus fails to return. |
| Later | Keycaps, shortcut recorder, command palette, toast | A second app has no need, host key handling is ambiguous, or presentation requires another focus or timing system. |

Keep scrollbar physics, virtualized lists and sticky header mechanics in their current
owners. Include them in regression coverage from the start. A branded surface can expose
clipping and invalidation defects even when none of those controls have a style API.

### 5. Decide whether to publish

Publish only when two independently built app targets use the same tested surface, a
consumer can reproduce both appearances with public imports, and the comparison suite
shows the standard path remains intact. Review the API inventory, DocC examples, dependency
graph, benchmark results and accessibility evidence together. Include a short example of
local reset inside a styled window. Document each supported part and each interaction the
control guarantees.

If the reusable part is a handful of app views, keep the helper in Examples. If an issue
also affects unstyled controls, fix it in `SerenaUI` first. Defer a theme file format,
token generator, icon distribution, density catalog and separate behavior package until a
consumer demonstrates a need. Shared design decisions are valuable even when no library
ships.

## How to judge the result

### Test behavior against input, geometry against the reference

| Area | Exercise | Evidence required |
| --- | --- | --- |
| Activation | Label and indicator click, drag out, reenter, cancel, Tab, Space, semantic press | Zero writes on cancellation or disable. One per successful discrete activation. Exact role, checked value, label and action owner. |
| Focus and editing | Shift-Tab across a scroll boundary, open and dismiss a menu, compose text, change scheme | Correct focus return, visible target, unchanged selection and marked range, accurate caret geometry. No secure value in output. |
| Pointer tracking | Preview across segments, drag thumb away from rail, hold stepper across the midpoint | Committed values and capture owner at each step. For the regular stepper compare immediate press, about 500 ms to repeat, then about 100 ms per tick. |
| Overlay scrollbar | Approach a visible bar from 17 to 16 pt, press at 14 pt, drag away, exit, fade, click through | Separate hover and press regions, preserved grab point, release without fling. Hidden and fading chrome pass input through. |
| Million-row list | Reverse across a section boundary, resize, jump far away, pin and unpin | Next header pushes the current one. No covered first row, duplicate shadow, stale hit region or paint outside the card. |
| Scoped appearance | Change one window's scheme or contrast while a sheet is open, apply explicit tint and local reset | Correct values at each depth. Unaffected siblings keep the same appearance and interaction state. |

Run representative cases in light and dark at 1× and 2×, at the compact showcase widths
of 280, 300 and 320 pt, and at a regular desktop width. Include increased contrast,
reduced motion, reduced transparency, long text and right-to-left layout. Add a fractional
scale pass for hairlines. Use the platform reference for the platform under test. The macOS
captures here establish no Linux or Windows default.

For each reference save the OS build, scale, font settings, accent, scheme, control size,
window activity, viewport, state, event times and crop in device pixels. Capture native
controls outside framework targets. Pair a native reference with a Serena frame at the same
size and state. Use app-approved examples as the reference for a product's custom finish.

- **Behavior** must agree exactly for the two finishes. Check pointer routing independently
  of semantic activation. An ID-based press can succeed through an overlapping view.
- **Geometry** should agree exactly between finishes when only paint changes. As a proposed
  review threshold, flag any platform-reference edge differing by more than one device pixel
  after alignment. Inspect text baseline, optical centering and clipping separately.
- **Pixels** need comparable framebuffers. Normalize size and color space, then use
  [`PixelDiff.compare`][s-pixel] per region on repeatable renders. Report mismatched pixels
  and maximum channel delta with the paired crops. Calibrate tolerance from repeated
  captures on the same backend. Avoid a whole-window score that hides a missing checkmark.
- **Timing** needs intermediate samples. Use a virtual clock for deterministic boundaries.
  For desktop, compare elapsed times over repeated traces and report sample interval and
  spread. Settled images alone cannot validate hover, repeat or cancellation.
- **Accessibility** needs the tree, a live provider and a screen reader pass. Check spoken
  name, value and action in both finishes. Verify contrast over the actual background and
  ensure focus and selection remain distinguishable without color alone.
- **Cost** needs an unstyled baseline at the same scale, renderer and workload.
  Compare [subtree evaluations][s-headless], frame timing and steady allocations. Investigate
  any extra steady allocations, persistent redraw after settling or work proportional to
  the total number of list rows.

### Reproduce the baseline

Run from the Serena root. These commands exercise existing code. The comparison scene,
appearance modifier and publication criteria above are proposals.

```sh
out=$(mktemp -d)
printf '%s\n' '[{"at":0,"action":"key","code":"tab"},
  {"at":0.1,"action":"key","code":"tab"},
  {"at":0.2,"action":"key","code":"tab"},
  {"at":0.3,"action":"key","code":"tab"}]' > "$out/focus.json"

swift run --package-path Examples serena-showcase --headless --scene primitives \
  --size 800x600 --scale 2 --theme light --script "$out/focus.json" --settle \
  --snap "$out/slider.png" --tree "$out/slider.json"

swift run --package-path Examples serena-mail --headless --scene composer \
  --size 560x480 --scale 1 --theme light --settle \
  --snap "$out/mail.png" --tree "$out/mail.json"
```

At this revision two Tab events focus Both, four focus Exposure, five focus Samples and
six focus Highlight peak. Start a fresh process for each count. Check the focused node in
the tree before comparing images. In Mail, inspect the bounds for the IDs above.

```sh
swift test --package-path Examples --filter 'MailTests|PrimitivesShowcaseTests'
swift test --package-path Examples --filter 'ComposerTests|DisplayPreferencesTests'
swift test --filter 'ControlsAndStylesTests|DesktopControlsTests|FieldAppearanceTests'
swift test --filter 'ChoiceControlTests|SliderStepperTests|StepperOwnershipTests'
swift test --filter 'KeyboardRevealTests|ScrollIndicatorTests'
swift test --filter 'IndexedStickyHeaderTests|StickyHeaderPointerTests'
swift test --filter 'IMEGeometryTests|AccessKitTextRunSpikeTests'
```

Use the [showcase tests][t-showcase] for compact layout and list containment, the
[display tests][t-display] for accessibility preferences and the [headless session][s-headless]
for recording input and frames. The [scene check][s-scenes] is a smoke test. A successful
render still needs the geometry, interaction and visual checks above.

[s-theme]: ../Sources/SerenaUI/Styling/Theme.swift
[s-display]: ../Sources/SerenaUI/State/DisplayPreferences.swift
[s-modifiers]: ../Sources/SerenaUI/State/EnvironmentValues+Modifiers.swift
[s-styles]: ../Sources/SerenaUI/Controls/ControlStyles.swift
[s-env]: ../Sources/SerenaUI/State/EnvironmentValues+Controls.swift
[s-button]: ../Sources/SerenaUI/Views/Components.swift
[s-toggle]: ../Sources/SerenaUI/Controls/Controls+Toggle.swift
[s-picker]: ../Sources/SerenaUI/Controls/Controls+Pickers.swift
[s-choice]: ../Sources/SerenaUI/Controls/ChoiceGroup.swift
[s-field]: ../Sources/SerenaUI/Controls/Controls+TextField.swift
[s-slider]: ../Sources/SerenaUI/Controls/SliderTrack.swift
[s-stepper]: ../Sources/SerenaUI/Controls/Controls+Stepper.swift
[s-adjust]: ../Sources/SerenaUI/Controls/AdjustableControl.swift
[s-values]: ../Sources/SerenaUI/State/EnvironmentValues.swift
[s-menu]: ../Sources/SerenaUI/Controls/Menu+Panel.swift
[s-dialogs]: ../Sources/SerenaUI/Presentation/Presentations+Dialogs.swift
[s-appearance]: ../Sources/SerenaUI/Controls/ChoiceAppearance.swift
[s-primitives]: ../Examples/SerenaShowcase/PrimitivesScene.swift
[s-examples]: ../Examples/Package.swift
[s-package]: ../Package.swift
[s-arch]: ../ARCHITECTURE.md
[s-mailstyle]: ../Examples/SerenaMail/MailStyle.swift
[s-mail]: ../Examples/SerenaMail/MailComposer.swift
[s-hub]: ../Examples/SerenaHubReference/ComposerView.swift
[s-settings]: ../Examples/SerenaSettings/SettingsPanes.swift
[s-pixel]: ../Sources/SerenaRender/PixelGeometry.swift
[s-headless]: ../Sources/SerenaTesting/HeadlessSession.swift
[s-scenes]: ../scripts/check-scenes.sh
[t-mail]: ../Examples/Tests/MailTests/MailTests.swift
[t-hub]: ../Examples/Tests/HubReferenceTests/ComposerTests.swift
[t-showcase]: ../Examples/Tests/ShowcaseTests/PrimitivesShowcaseTests.swift
[t-display]: ../Examples/Tests/SerenaConsumerTests/DisplayPreferencesTests.swift
[t-styles]: ../Tests/SerenaUITests/Controls/ControlsAndStylesTests+Fixtures.swift
[rune]: https://github.com/anomalyco/rune/tree/e8662cdb58efd2596547d165b05d22959afdc26b
[oc]: https://github.com/anomalyco/opencode/blob/a448ad5c1c124f63b3395a2099a9f19269282247/packages/desktop/Cargo.toml#L125-L126
[oc-lock]: https://github.com/anomalyco/opencode/blob/a448ad5c1c124f63b3395a2099a9f19269282247/packages/desktop/Cargo.lock#L3460-L3463
[oc-palette]: https://github.com/anomalyco/opencode/blob/a448ad5c1c124f63b3395a2099a9f19269282247/packages/desktop/crates/opencode-ui/src/palette.rs#L775-L792
[dark]: https://github.com/anomalyco/darkline/blob/3ff199c58f0ca74cedf83c9dd8ed514bde998804/apps/desktop/Cargo.toml#L80-L87
[dark-lock]: https://github.com/anomalyco/darkline/blob/3ff199c58f0ca74cedf83c9dd8ed514bde998804/Cargo.lock#L3988-L3991
[dark-chrome]: https://github.com/anomalyco/darkline/blob/3ff199c58f0ca74cedf83c9dd8ed514bde998804/apps/desktop/src/chrome.rs#L23-L80
[dark-settings]: https://github.com/anomalyco/darkline/blob/3ff199c58f0ca74cedf83c9dd8ed514bde998804/apps/desktop/src/settings.rs#L334-L405
[hex]: https://github.com/anomalyco/hex/blob/d52924bedfdfd8f672d0e4d473453ea7db571222/Cargo.toml#L181-L187
[hex-lock]: https://github.com/anomalyco/hex/blob/d52924bedfdfd8f672d0e4d473453ea7db571222/Cargo.lock#L6021-L6024
[hex-chrome]: https://github.com/anomalyco/hex/blob/d52924bedfdfd8f672d0e4d473453ea7db571222/src/rune_ui/controls.rs#L275-L298
[hex-guide]: https://github.com/anomalyco/hex/blob/d52924bedfdfd8f672d0e4d473453ea7db571222/docs/design-system.md#L3-L24
[anomaly-pin]: https://github.com/anomalyco/anomaly-rune-ui/blob/3e682293f5a6d15a90f30be658b7d221862db377/Cargo.toml#L12-L18
[rune-layers]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-kit/README.md#L11-L20
[rune-kit]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-kit-core/src/tokens/kit.rs#L519-L562
[rune-export]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-kit/src/lib.rs#L1-L12
[neutral]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-kit-core/src/tokens/theme.rs#L186-L193
[gallery]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/examples/kit-gallery/src/lib.rs#L292-L319
[theme]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/themes/opencode/src/lib.rs#L1-L12
[generator]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/themes/opencode/tools/theme.mjs#L1-L10
[fonts]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/themes/opencode/src/lib.rs#L52-L63
[anomaly]: https://github.com/anomalyco/anomaly-rune-ui/blob/3e682293f5a6d15a90f30be658b7d221862db377/README.md#L1-L30
[anomaly-theme]: https://github.com/anomalyco/anomaly-rune-ui/blob/3e682293f5a6d15a90f30be658b7d221862db377/crates/anomaly-rune-ui/src/theme.rs#L276-L309
[profiles]: https://github.com/anomalyco/anomaly-rune-ui/blob/3e682293f5a6d15a90f30be658b7d221862db377/crates/anomaly-rune-ui/src/theme/profiles.rs#L6-L69
[oc-switch]: https://github.com/anomalyco/opencode/blob/a448ad5c1c124f63b3395a2099a9f19269282247/packages/desktop/features/settings/src/rows.rs#L132-L139
[hex-switch]: https://github.com/anomalyco/hex/blob/d52924bedfdfd8f672d0e4d473453ea7db571222/src/rune_ui/controls.rs#L723-L732
[dark-switch]: https://github.com/anomalyco/darkline/blob/3ff199c58f0ca74cedf83c9dd8ed514bde998804/apps/desktop/src/settings/pages.rs#L114-L126
[rune-switch]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-kit-core/src/controls/switch.rs#L58-L74
[rune-slider]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-kit-core/src/controls/slider.rs#L14-L44
[neutral-slider]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-kit-core/src/tokens/neutral.rs#L98-L109
[oc-slider]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/themes/opencode/src/lib.rs#L267-L279
[rune-scroll]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-kit-core/src/scroll_bar/style.rs#L12-L30
[hex-hover]: https://github.com/anomalyco/hex/blob/d52924bedfdfd8f672d0e4d473453ea7db571222/docs/design-system.md#L78-L91
[dark-hover]: https://github.com/anomalyco/darkline/blob/3ff199c58f0ca74cedf83c9dd8ed514bde998804/DESIGN.md#L65-L68
[anomaly-segment]: https://github.com/anomalyco/anomaly-rune-ui/blob/3e682293f5a6d15a90f30be658b7d221862db377/crates/anomaly-rune-ui/src/segmented.rs#L1-L20
[diff]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/scripts/kit-diff.py#L6-L23
