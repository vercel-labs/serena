# macOS overlay scrollbars

The thumb grows toward the document. Its outer edge stays three points inside the
viewport, so the user can grab it without adjusting the pointer. The track appears
under the thumb and the two fade out together.

| Scrolling | Hovering | Dragging |
| --- | --- | --- |
| ![Thin AppKit thumb](scroll-indicators/light-thin.png) | ![Expanded AppKit thumb](scroll-indicators/light-hover.png) | ![Captured thumb after a drag](scroll-indicators/light-drag.png) |

## Measurement setup

These are window captures from macOS 27.2.1 at 2×. The test app used an unmodified
regular AppKit `NSScroller` in an overlay `NSScrollView` with a 360 × 320 pt viewport.
The document measured 360 × 1,280 pt for vertical scrolling and 1,440 × 320 pt
for horizontal scrolling. An extra 20 pt around the view kept the window corners
clear of the measurement. The viewport starts at pixel (40, 104) in each capture.

For an independent check, open a 160-line plain text file in TextEdit with the
system set to show scrollbars when scrolling. Scroll with two fingers and move the
pointer to the right edge as soon as the fingers lift. Hold over the thumb, then
drag it down and away from the edge. Compare [TextEdit](scroll-indicators/textedit-hover.png),
[dark AppKit](scroll-indicators/dark-hover.png) and
[horizontal AppKit](scroll-indicators/h-hover.png).

Use phased pixel scroll events for automated measurements. In these runs, a single
unphased synthetic wheel event allowed a drag but did not reliably trigger expansion
in AppKit. A begin event and nine change events of 32 pt each, about 17 ms apart,
followed by a pause and a zero-delta end event, reproduced the trackpad interaction.

## Pointer and timing measurements

Times are relative to pointer entry or exit. They are approximate because the test
sampled `NSScroller.rect(for: .knob)`, view hit tests and presentation layer opacity
at 10–20 ms intervals. Distances use logical points from the viewport edge.

| Input | Observed response |
| --- | --- |
| Hover at rest | A hidden bar stays hidden and passes input to the document. |
| Scroll | The thumb appears at full opacity, 6 pt wide. Scrolling with the pointer already 5 pt from the edge reveals the expanded bar immediately. |
| Approach a visible bar | At 17 pt the bar stays thin. At 16 pt it expands. The scroller accepts presses up to 14 pt from the edge. |
| Remain over the bar | The track appears at about 50 ms. Width measures 7 pt near 100 ms, 9 pt near 120 ms and 11 pt near 180 ms. |
| Drag | Press at (355, 112) and move to (295, 180). The thumb moves down 68 pt, keeping its original grab point. The document offset goes from 320 to 597 pt and stays there after release. |
| Leave | The expanded shape holds for 500 ms and fades for 250 ms. Hit testing ends when fading begins. The thumb returns to its thin shape once hidden. |
| Click the track | A 320 pt viewport advances 310 pt. Holding starts repeated paging after about 500 ms and stops when the thumb catches the pointer. |

One AppKit trace gave the following widths. The track was visible at 55 ms, while
the thumb was still thin. Both widths then changed in whole points.

| Time since entry (ms) | 45 | 55 | 88 | 99 | 110 | 121 | 133 | 143 | 154 | 165 | 176 | 188 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Width (pt) | 6 | 6 | 6 | 7 | 8 | 9 | 9 | 10 | 10 | 10 | 10 | 11 |

Serena waits 50 ms to show the track, then another 30 ms to start widening.
It rounds the extra width down to a whole point over a 100 ms ease-out.
Rounding to the nearest point reaches 11 pt about 30 ms early.

## Geometry and color checks

A 320 pt viewport leaves 314 pt of track after the two 3 pt end insets. With a
1,280 pt document the thumb is 78.5 pt long. Its top moves from 81.5 to 149.5 pt
during the measured drag. A 34 pt stretch beyond the top shortens the thumb to
70 pt while the top stays fixed. With a 100,000 pt document the thumb stays
at its 26 pt minimum during the same stretch.

Sample the middle of each flat region in the 2× PNGs. These are 8-bit grayscale
channel values before display profile conversion. Serena composites in linear light.

| Background | Thin thumb | Exposed track | Thumb over track |
| --- | ---: | ---: | ---: |
| White (255) | 128 | 243 | 122 |
| Dark (31) | 154 | 42 | 159 |

For a renderer comparison, use the same extents and offsets with a 720 × 640 px
Serena framebuffer. Compare its last 34 columns to columns 726–759 and rows
104–743 in the AppKit captures. During hover and drag, the mean absolute error
per gray sample was 0.054 on white and 0.076 on dark. For the horizontal bar,
compare rows 606–637 to AppKit rows 710–741, columns 40–759. Those rows exclude
the sample document's bottom divider. The mean error was 0.051 on white. The
remaining differences are concentrated around the antialiased caps.

## Recheck in Serena

Run `swift test --filter 'ScrollBarPaintTests|ScrollIndicatorInputTests|ScrollIndicatorTests'`.
For the desktop path, run
`swift run --package-path Examples serena-showcase --scene primitives --window`.
Scroll the million-row list and drag the thumb across section boundaries. Verify
the rows and sticky header update during the drag, the thumb stays on its axis
even when the pointer leaves the track, and release adds no momentum.
