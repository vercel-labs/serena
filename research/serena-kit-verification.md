# SerenaKit implementation and verification

[Proposal and platform references](serena-kit.md) · [Public guide](../Sources/Serena/Serena.docc/ControlStyles.md)

**Decision.** Ship a separate SwiftPM product. Two apps use the same button style, and
four more use the other shared views. An app can still import just `Serena` for all the
standard controls. `SerenaKit` depends on `SerenaCore` and `SerenaUI`. It adds no host,
event loop, renderer, command registry or theme file format.

## 1. Compare the same interactions

Run `swift run --package-path Examples serena-showcase --window --scene kit` and choose
**Both**. Change one side, then switch between the full-width views. Each side retains
its own data. The button, switch and row report activations or binding writes. Try a press,
drag out, return and release. Then compare Tab and Space with the pointer still.

![Light comparison with both sets of controls](serena-kit/comparison-light.png)

[Dark comparison at the same size](serena-kit/comparison-dark.png)

**Native** uses Serena's standard button, switch paint, text fields and palette.
Both columns use `SwitchRow` and `SearchField` so their labels, hints and clear targets
stay comparable. **SerenaKit** changes the palette, action treatment, switch finish,
ordinary and secure field borders, shortcut legend and receipt. The rest of the controls
inherit theme values. The two columns stack below 620 pt.

The screenshots are settled Serena renders at 880 × 1030 pt and 1×. The regular control
size, system fonts and sample palettes are the scene defaults. Reproduce the light frame
from the repository root, then repeat with `--theme dark`.

```sh
swift build --package-path Examples --product serena-showcase
work=$(mktemp -d)
printf '%s\n' '[{"at":0,"action":"click","x":811,"y":46}]' > "$work/both.json"
Examples/.build/debug/serena-showcase --headless --scene kit --theme light --scale 1 \
  --size 880x1030 --script "$work/both.json" --settle \
  --snap "$work/comparison.png" --tree "$work/tree.json"
```

[Comparison tests](../Examples/Tests/ShowcaseTests/KitComparisonTests.swift) isolate
geometry, focus and activation. Disposable fixtures deliberately shift a button one point,
remove its focus target or invoke the action twice. Each must trip the corresponding check.
The probe records crops and input on unexpected differences.
[Scene tests](../Examples/Tests/ShowcaseTests/KitShowcaseTests.swift) exercise the same
controls in a panel, a scrolling form and a sheet, including dismissal and focus return.

## 2. Share Send across Mail and Hub

The shared [action style](../Sources/SerenaKit/ActionButtonStyle.swift) resolves role,
tint, contrast, hover, press and disabled paint. Mail supplies a paper plane and Hub
supplies a 60 × 30 label, shortcut and optional key hint. Each app decides when to send.

| Hover | Button down | Released |
| --- | --- | --- |
| ![Send under pointer](serena-kit/mail-hover.png) | ![Send held](serena-kit/mail-pressed.png) | ![Local Sent state](serena-kit/mail-sent.png) |

These are 220 × 104 pixel crops from the focused example composer on macOS 27.2.1
(26B131), light, 2×, at a 560 × 480 pt content size. Dragging the empty header moved
the window. A separate pointer sequence over Send left the window in place and reached
the local Sent state. The fixture performs no network delivery.

The composer combines titlebar clearance with a 24 pt content inset to keep Send
clear of the window edge.
Compare these light, 1× headless bounds in points with the [earlier measurements](serena-kit.md#2-prove-reuse-with-the-two-send-buttons).
The button keeps its measured size. The text area gives up 24 pt on each side.

| ID | x | y | Width | Height |
| --- | ---: | ---: | ---: | ---: |
| `mail-window-send` | 452.5 | 24 | 83.5 | 37.2 |
| `mail-window-to` | 90 | 80.2 | 446 | 40 |
| `mail-window-subject` | 90 | 162.2 | 446 | 40 |
| `mail-window-body` | 24 | 203.2 | 512 | 252.8 |

[Mail tests](../Examples/Tests/MailTests/MailTests.swift) remove and restore a
recipient, send and edit again. [Hub tests](../Examples/Tests/HubReferenceTests/ComposerTests.swift)
check the accessible name, hint, keyboard shortcut, selection and marked text.
[Pointer tests](../Tests/SerenaTestingTests/PressOwnershipTests.swift) cover disabling,
removal, overlays and losing window focus during a press. An interruption discards the
old press even if the same control returns before release.

## 3. Vary switch paint and reuse a settings row

[Settings](../Examples/SerenaSettings/SettingsPanes.swift) uses a described switch for
Reduce motion. The row has one toggle action. The comparison places Help alongside it as
a separate target. A custom finish can change track, thumb, shadow and an inset off
outline. A nested `.standard` clears inherited overrides. Explicit tint still wins.

[Switch tests](../Tests/SerenaTestingTests/SwitchAppearanceTests.swift) compare IDs,
roles, values, actions, bounds, writes and pixels. [Consumer tests](../Examples/Tests/KitTests/KitContractTests.swift)
check long descriptions at 280, 300 and 320 pt with enlarged text in both layout
directions, and check that a reset sibling and another window retain their pixels.
These tests also exercise fractional scale and accessibility display preferences.

The comparison preserves Serena's regular 44 × 26 pt switch and 38 × 22 pt form switch.
A separate AppKit probe reported 54 × 24 pt intrinsic size for a regular `NSSwitch`
on this Mac. Intrinsic and painted bounds can differ. This work establishes identical
geometry across Serena finishes. Matching every AppKit switch edge remains unverified.

## 4. Expand where there is a consumer

| Surface | Implementation and evidence |
| --- | --- |
| Text and secure fields | [Decorated editors](../Tests/SerenaTestingTests/Controls/DecoratedFieldFocusTests.swift) use one focus stop each. Typing goes to the editor, the secure value stays masked and Shift-Tab reverses the order. |
| Search | [Settings](../Examples/SerenaSettings/SettingsSidebarAndChrome.swift) and the showcase use the same search composition. [Editing tests](../Tests/SerenaTestingTests/InsetFieldTests.swift) check the input method candidate rectangle, marked selection and RTL clear target. |
| Choice controls | [Panel tests](../Examples/Tests/ShowcaseTests/KitPanelTests.swift) distinguish segment hover and drag preview from a committed choice, then use arrows across a disabled radio option. |
| Slider and stepper | The same tests grab the thumb off center, drag outside the rail and sample repeat before and after 500 ms. They reverse direction and check that cancellation stops subsequent ticks. |
| Menu, popover and confirmation | The tests sample the open surface after a scheme change, check viewport bounds, dismiss with Escape, check focus return and count actions. [Routing tests](../Tests/SerenaTestingTests/ControlsPopupsAndInputsTests.swift) cover Escape handlers behind a popover. |
| Shortcuts and messages | [Launcher](../Examples/SerenaLauncher/LauncherView.swift) uses the passive keycap. [Studio](../Examples/SerenaStudio/StudioChromeComponents.swift) supplies the toast lifetime and dismissal. [Command tests](../Examples/Tests/ShowcaseTests/KitCommandsTests.swift) exercise recording, empty search, selection, repeat and stale callbacks. |

The recorder and palette stay in the showcase. With a command button focused, press
Command-K on macOS or Control-K elsewhere. Record changes only the shortcut for that
column. Search the palette, use the arrow keys, then press Return to update the volume.
Escape cancels. Each app retains ownership of its commands and presentation policy.

## 5. Verify the boundary

The separate [Examples package](../Examples/Package.swift) imports the public product.
The API inventory contains six new view or style types and the `.outlinedWhenOff` preset.
`SwitchAppearance` and its view modifier live in SerenaUI so an app can define its own
finish without adding a dependency on the kit.

```sh
swift test --filter 'SwitchAppearanceTests|PressOwnershipTests|DecoratedFieldFocusTests|InsetFieldTests'
swift test --package-path Examples --filter 'Kit|MailTests|ComposerTests'
SERENA_TEST_ACCESSKIT_COCOA=1 swift test --filter AccessKitCocoaTests
swift run -c release serena-bench --samples 3 --check-alloc
bash scripts/build-docs.sh --strict
```

The Cocoa check used hidden macOS windows and the native accessibility provider.
Both button finishes exposed their name and delivered one action per press. A listening
pass with VoiceOver remains manual. The release benchmark checks the existing
rendering and million-row list workloads. The 250-node allocation audit recorded zero
new allocations over 120 ticks. This measures steady rendering, independently of the
cost of opening a sheet or typing into the comparison.

The [scene audit](../scripts/check-scenes.sh) captured 42 scenes across 11 apps with
no empty roots, missing labels, duplicate keys or errors. It flagged 23 targets below
24 pt on one or both axes. Eight are in the comparison's initial view. The three
checkboxes and three radio options measure 21.2 pt high. The two regular stepper halves
measure 20 × 12 pt each. These controls keep Serena's desktop dimensions in both finishes.
Larger touch targets need a separate layout and hit-testing decision.

### How much work does the switch cause?

The [consumer fixture](../Examples/Tests/KitTests/KitContractTests.swift) places a
toggle and a neighboring button in separate observed subtrees. The test fails if
tracking the toggle reevaluates its neighbor. A full scheme change provides a positive
control that exercises both rows.

For a local timing probe, I used that layout in a 300 × 140 pt headless session at 1×
with reduced motion, Swift 6.4.4 debug libraries and framebuffer readback disabled.
Each run warmed up with 24 moves. Each phase then sampled 24 frames at 120 Hz virtual
time. Idle frames only render. Other frames dispatch input or set the theme, commit
when dirty and render. The drag phase repeats down, leave, reenter, release six times.
The scheme phase alternates dark and light.

| Phase | Standard, ms | Outlined, ms | Commits | Damage rectangles | Whole redraws | Neighbor evaluations |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Idle | 0.076 | 0.075 | 0 | 0 | 0 | 0 |
| Move within track | 0.101 | 0.102 | 0 | 0 | 0 | 0 |
| Press and drag | 6.583 | 5.349 | 24 | 21 | 0 | 0 |
| Change window scheme | 6.940 | 5.354 | 24 | 24 | 24 | 24 |

Times summarize ten runs per finish, with each finish first in five pairs. Each entry
is the median of the runs' middle samples (13th of 24 sorted wall-clock durations).
The drag samples ranged from 6.23 to 8.07 ms for standard and 4.76 to 6.17 ms for
outlined. The latter also removes a shadow. These local debug timings include concurrent
build activity and serve as observations only. Counts are totals per 24-frame phase,
identical across finishes and runs. The release allocation check above measures a
different workload.
