# Primitives, lists, and domain views

Build declarative interfaces with Serena's SwiftUI-aligned ``ViewBuilder`` DSL, order-preserving `StylePatch` barriers, reactive bindings, navigation and auto-anchored presentations, GPU materials, gestures, advanced layout primitives, 1,000,000-row variable-height lists, and opt-in `SerenaCode`, `SerenaMarkdown`, and `SerenaMermaid` views.

## Declarative DSL, value types, and order-preserving StylePatch barriers

Views conform to ``View`` (or ``PrimitiveView`` for built-in leaves) and compose children with ``ViewBuilder`` (`TupleView`, `OptionalView`, `ConditionalView`, `ArrayView`, `ForEach`, `EmptyView`, `AnyView`) and reusable ``ViewModifier`` types via `.modifier(_:)`.

View modifiers write into a flat 8-byte Copy-on-Write `StylePatch` rather than wrapping deeply nested generic modifier types, keeping compile times predictable while automatically emitting order-preserving layer barriers whenever modifier order matters (for example, `.padding().background(.regularMaterial).padding().border(...)`).

Core value types and modifier families include:

- **Alignment, geometry, and style values**: `HorizontalAlignment`, `VerticalAlignment`, `Alignment`, `UnitPoint`, `Axis.Set`, `Edge.Set`, RTL-aware `EdgeInsets`, `CoordinateSpace`, ``Color`` (16-byte `BitwiseCopyable` `View & ShapeStyle`), semantic `ShapeStyle` tokens (`.primary`, `.secondary`, `.tertiary`, `.tint`, `.background`), and ``LinearGradient`` / ``RadialGradient`` / ``AngularGradient``.
- **Layout**: `.frame(width:height:alignment:)`, `.frame(minWidth:idealWidth:maxWidth:minHeight:idealHeight:maxHeight:alignment:)`, `.padding(...)`, `.margin(...)`, `.flexGrow(_:)`, `.flexShrink(_:)`, `.fillCrossAxis()`, `.stackAlignment(horizontal:)`, `.stackAlignment(vertical:)`, `.position(...)`, `.aspectRatio(_:contentMode:)`, `.gridSpan(columns:rows:)`, `.fixedSize(...)`, `.layoutPriority(_:)`, `.safeAreaPadding(...)`.
- **Visuals, transforms, clips, glass, and effects**: `.background(_:)`, `.foregroundStyle(_:)`, `.tint(_:)`, `.cornerRadius(_:)`, `.cornerRadii(_:)`, `.squircleRadius(_:)`, `.border(_:width:)`, `.shadow(color:radius:x:y:)`, `.elevation(_:)`, `.scaleEffect(_:anchor:)`, `.rotationEffect(_:anchor:)`, `.clipShape(_:style:)`, `.mask(alignment:_:)`, `.clipToBounds(_:)`, `.clipFade(...)`, `.backdropBlur(_:)`, `.blur(radius:)`, `.opacity(_:)`, `.offset(x:y:)`, ``Material`` (`.ultraThinMaterial`, `.regularMaterial`, `.thickMaterial`), ``Glass`` via `.glassEffect(_:in:)`, ``GlassEffectContainer``, ``MeshGradient``, `.glowEffect(...)`, `.pulseEffect(...)`, `.shimmerEffect(...)`, `.grainEffect(...)`, `.shaderEffect(_:)`, `.layerEffect(_:)`, `.layerIsolation(_:)`, `.zIndex(_:)`.
- **Motion, animations, and live bindings**: ``withAnimation(_:_:)``, ``withAnimation(_:completionCriteria:_:completion:)``, `.animation(_:value:)`, `.transition(_:)` with composable ``AnyTransition``, `.contentTransition(.numericText())`, ``Namespace`` + `.matchedGeometryEffect(id:in:)`, ``PhaseAnimator``, ``KeyframeAnimator``, `.loopEffect(...)`, `.liveOffset(_:)`, `.liveColor(_:)`, `.liveOpacity(_:)`, and ``LiveWaveformView`` backed by ``LiveBars``.
- **Gestures, interactions, and semantics**: Composable ``Gesture`` protocol (``TapGesture``, ``LongPressGesture``, ``DragGesture``, ``MagnifyGesture``, ``RotateGesture``) via `.gesture(_:)`, `.simultaneousGesture(_:)`, `.highPriorityGesture(_:)`, `.onTapGesture(count:perform:)`, `.keyboardShortcut(_:modifiers:)`, `.draggable` / `.dropDestination`, `.reorderContainer` / `.reorderable`, `.swipeActionsContainer` / `.swipeActions`, `.id(_:)`, `.accessibilityLabel(_:)`, `.accessibilityValue(_:)`, `.accessibilityHint(_:)`, `.accessibilityAddTraits(_:)`, `.accessibilityHidden(_:)`, `.allowsHitTesting(_:)`, `.contentShape(_:)`, `.disabled(_:)`, `.focusable(_:)`, `.hidden()`, `.liveRegion(_:)`, `.onPress(_:)`, `.onHover(_:)`, `.onPointerEvent(_:)`, `.onKeyDown(_:)`.

Wrap expensive subtrees in ``ObservedSubtree`` to scope SE-0506 `Observation` tracking per branch so mutations outside a subtree skip lowering and reuse cached outputs.

## State, bindings, environment, preferences, focus, and lifecycle

Serena pairs cross-platform `Observation` (`@Observable`) with macro-free reactive wrappers isolated to `AppActor`:

- **Lazy ``State``**: Stores view-local state keyed by `StructuralPath` using `@autoclosure` lazy initialization so reference models and initializers execute once per mounted view identity and persist across parent rebuilds.
- **``Binding`` and ``Bindable``**: ``Binding`` supports `@dynamicMemberLookup` key-path projection (`$binding.childField`) and `Binding.constant(_:)`. ``Bindable`` projects any `ReferenceWritableKeyPath` on an `@AppActor @Observable` class into two-way ``Binding`` values via `$model.property`.
- **``EnvironmentValues`` and ``Environment``**: Read key-path environment values (`theme`, `colorScheme`, `isEnabled`, `reducedMotion`, `controlSize`, `viewportSize`, `safeAreaInsets`, `dismiss`, `openURL`, `asyncImageLoader`, `imageCache`, `fontResolutionPolicy`, `i18n` (with `SerenaI18n`), `globalShortcuts`, `togglePanel`, or custom `EnvironmentKey`s) via `@Environment(\.keyPath)`, and inject or read `@Observable` objects by type via `.environment(model)` and `@Environment(Model.self)`.
- **``PreferenceKey``**: Propagate structured data upward from descendant views via `.preference(key:value:)` and react to changes via `.onPreferenceChange(_:perform:)`.
- **``FocusState``**: Bind a `Bool` or optional `Hashable & Sendable` focus field directly to `FocusStateMachine` using `.focused(_:)` or `.focused(_:equals:)`.
- **Lifecycle modifiers**: Attach `.onAppear(_:)`, `.onDisappear(_:)`, `.onChange(of:initial:_:)`, `.task(priority:_:)`, and `.task(id:priority:_:)` to any view. Structured tasks start on mount, cancel and restart automatically when `id` changes, and cancel cleanly on unmount or host teardown.

```swift
import Observation
import Serena

@AppActor
@Observable
final class SearchModel {
  var query = ""
  var results: [String] = []
}

struct SearchBar: View {
  enum Field: Hashable, Sendable { case query }

  @Environment(\.theme) var theme
  @State private var model = SearchModel()
  @FocusState var focusedField: Field?

  var body: some View {
    HStack(spacing: theme.spacing.sm) {
      TextField("Search symbols...", text: $model.query)
        .focused($focusedField, equals: .query)
        .id("search-input")
      Button("Clear") {
        model.query = ""
        focusedField = .query
      }
      .buttonStyle(.bordered)
      .id("clear-search-button")
    }
    .onAppear { focusedField = .query }
    .task(id: model.query) {
      model.results = model.query.isEmpty ? [] : ["Match: \(model.query)"]
    }
  }
}
```

## Layout containers, custom Layout, Grid, ViewThatFits, and media

Arrange views with ``VStack``, ``HStack``, ``ZStack``, `Box`, CSS ``GridView``, `Spacer`, `Divider`, `Group`, `GeometryReader`, `.onGeometryChange`, `.background(alignment:content:)`, and `.overlay(alignment:content:)`, plus declarative layout and media primitives:

- **2D declarative ``Grid`` and ``GridRow``**: Align columns uniformly across rows with `.gridColumnAlignment(_:)`, span multiple columns with `.gridCellColumns(_:)`, opt decorative cells out of sizing with `.gridCellUnsizedAxes(_:)`, and span full-width non-``GridRow`` elements such as `Divider` automatically.
- **``ViewThatFits``**: Measure candidate views in declaration order along specified `Axis.Set` bounds and render the first candidate that fits (falling back to the last candidate when none fits).
- **Custom ``Layout`` protocol and ``AnyLayout``**: Implement `sizeThatFits(proposal:subviews:cache:)` and `placeSubviews(in:proposal:subviews:cache:)` over `LayoutSubviews`, or swap dynamically between layouts with ``AnyLayout`` (`VStackLayout`, `HStackLayout`, `ZStackLayout`).
- **`TimelineView`**: Re-evaluate content on structured `.task(id:)` schedules (`TimelineView(.animation)`, `.periodic(from:by:)`, `.everyMinute`, `.explicit(_:)`), automatically adapting cadence when `@Environment(\.reducedMotion)` is enabled.
- **``AsyncImage`` and ``AsyncImageLoader``**: Decode images off-actor through `@Environment(\.asyncImageLoader)` and `@Environment(\.imageCache)` (`ImageCache`), exposing ``AsyncImagePhase`` (`.empty`, `.success(Image)`, `.failure(Error)`) with in-flight request coalescing and structured cancellation. ``AsyncImageLoader/default`` reads local regular files up to 32 MiB and supports inline `data:` URIs. It throws ``AsyncImageError`` (`.unsupportedURLScheme`) for `http://` and `https://` unless you inject a custom HTTP loader via `.environment(\.asyncImageLoader, ...)`.

## Navigation, structural containers, and auto-anchored presentations

Compose multi-pane desktop applications and modal workflows declaratively in `SerenaUI`:

- **Navigation and tabular views**: ``NavigationStack`` (`NavigationPath`, `NavigationLink`, `.navigationDestination(for:)`, `.navigationTitle(_:)`, `.navigationSubtitle(_:)`), 2- and 3-column ``NavigationSplitView``, ``TabView``, and declarative ``Table`` with single/multi-row selection and 1M-row virtualization.
- **Structural containers**: ``Form``, ``Section``, `DisclosureGroup`, `OutlineGroup`, `ContentUnavailableView`, and declarative `Menu`.
- **Auto-anchored presentations and chrome**: Attach `.sheet(isPresented:onDismiss:content:)` / `.sheet(item:)`, `.popover(isPresented:attachmentAnchor:arrowEdge:content:)` / `.popover(item:)`, `.alert(_:isPresented:actions:message:)`, `.confirmationDialog(_:isPresented:actions:message:)`, `.inspector(isPresented:content:)`, `.contextMenu`, `.help(_:)`, `.searchable(text:prompt:)`, and `.toolbar { ToolbarItem / ToolbarSpacer }`. Popovers, tooltips, and context menus read committed layout bounds and resolve collision-aware viewport flips automatically, while sheets, popovers, and inspectors wire `@Environment(\.dismiss)` automatically.
- **Desktop overlays and menu bar daemons**: Combine ``OverlayPanel`` with ``MenuBarExtra`` and `GlobalShortcutCenter` for Spotlight-style launchers and floating HUD daemons.

## Interactive controls, images, and style protocols

`SerenaUI` provides keyboard-accessible, theme-aware controls using two-way ``Binding`` values and `@Environment` style protocols (`ButtonStyle`, `ToggleStyle`, `TextFieldStyle`, `PickerStyle`, `LabelStyle`, `ProgressViewStyle`):

| Control | Capabilities |
| --- | --- |
| `Button` | Push button honoring `.buttonStyle(_:)` (`.automatic`, `.plain`, `.bordered`, `.borderedProminent`, `.borderless`, `.link`, custom `ButtonStyle`) |
| `Toggle` | Binary switch honoring `.toggleStyle(_:)` (`.automatic`, `.switch`, `.checkbox`, `.button`, custom `ToggleStyle`) |
| `TextField` | Single-line `Binding<String>` or `TextFieldController` input honoring `.textFieldStyle(_:)` (`.plain`, `.roundedBorder`), `.submitLabel`, `.onSubmit`, IME, and undo/redo |
| `TextEditor` | Multi-line `Binding<String>` or `TextFieldController` editing surface backed by `TextEdit` |
| `SecureField` | Masked single-line password input |
| `Slider` | Continuous or stepped horizontal slider (`Double`/`Float` ``Binding``) with optional lock-free ``Live`` output |
| `Checkbox` | Toggleable checkbox with checked/unchecked semantic states |
| `RadioGroup` | Mutually exclusive selection group with vertical or horizontal axis |
| `Picker` | Single-value ``Binding`` selection control honoring `.pickerStyle(_:)` (`.automatic`, `.menu`, `.segmented`, `.inline`, `.radioGroup`) |
| `Stepper` | Bounded increment/decrement numeric stepper with keyboard and semantic adjust actions |
| `ColorPicker` | Perceptual OKLCH color picker (``OKLCHColor``) with swatches, lightness/chroma/hue/opacity sliders, and hex readout |
| `DatePicker` | Pure-Swift proleptic Gregorian calendar month-grid picker (``CalendarDate``) with range bounds and keyboard navigation |
| `TimeField` | Wall-clock time editor (``ClockTime``) supporting 12h/24h display, optional seconds, steppers, and AM/PM toggle |
| `Link` | Focusable hyperlink control invoking `@Environment(\.openURL)` or a custom URL handler |
| `Label` | Leading icon view paired with a styled text label honoring `.labelStyle(_:)` (`.titleAndIcon`, `.titleOnly`, `.iconOnly`) |
| `ProgressView` | Determinate or self-animating indeterminate indicator honoring `.progressViewStyle(_:)` (`.automatic`, `.linear`, `.circular`) |

Pair controls with `Text` (supporting rich `Text(spans:)`, `AttributedString`, and `Text + Text` composition) and ``Image``, which supports:

- Optical-weight vector symbols via `Image(systemName:)` resolved against ``SymbolPack`` and ``SerenaStarterSymbolPack`` (plus SMIL-animated ``AnimatedSymbolView``).
- Local filesystem assets via `Image(filePath:)` and SwiftPM bundle assets via `Image(named:in:)` paired with ``ResourceBundleRef``.
- Inline vector SVG via `Image(svg:name:viewBox:size:)`.
- Decoded PNG, baseline/progressive JPEG, lossy/lossless WebP, and GIF images with `.resizable()`, `.interpolation(_:)`, `.renderingMode(_:)`, and `.aspectRatio(contentMode:)`.

See <doc:AssetsFontsAndSymbols> for bundle packaging, custom fonts, and `SymbolPack` authoring.

### Clipboard and desktop file drops

Read the window clipboard through `@Environment(\.clipboard)`. Use `read()` for the cached
representations and `await clipboard.readFresh()` when pasting a large image. The payload can
carry plain text, HTML, RTF, RTFD, PNG, JPEG, GIF and URI lists together. Observe `changeCount`
when deciding whether to refresh. Use `.onCopySelection` to serialize UTF-8 ranges for copy
and cut. Returning `nil` uses the default plain text.

```swift
Text("Drop a screenshot")
  .onFileDrop(of: [.image], isTargeted: $hovering) { drop in
    importScreenshot(drop)
  }
```

Serena hit-tests the drop point against the displayed scene. The nearest matching target on
the topmost hit's ancestor chain receives the event. The target binding clears on leave,
cancellation or delivery. Only visible, enabled receivers in the active modal scope participate.
Validate `drop.paths` and pasteboard data before use. Mail's `--desktop-lab` demonstrates
receipt without opening files. Use `.osDraggable(.files(paths))` to offer local files to
the operating system or `.draggable` for typed drags within your app.

## Analytic shapes, Path, and immediate-mode Canvas

``InsettableShape`` primitives compile directly to GPU SDF geometry with `.fill(_:)`, `.stroke(_:lineWidth:)`, and `.strokeBorder(_:lineWidth:)`: `Rectangle`, `RoundedRectangle(cornerRadius:style:)` (supporting `.circular` and `.continuous` squircle curvature), `Circle`, `Capsule`, `Ellipse`, `ConcentricRectangle`, and Bezier ``Path``.

For dense charts, waveforms, or telemetry diagrams, ``Canvas`` is sized via `.frame(...)` and invokes a draw closure with ``GraphicsContext`` lowering every primitive onto a single retained node with zero child layout nodes:

```swift
Canvas { ctx, size in
  ctx.fillRect(.zero, size: size, color: theme.palette.surfaceSubtle, cornerRadius: 8)
  ctx.strokeLine(
    from: SIMD2(12, size.y - 16),
    to: SIMD2(size.x - 12, 16),
    width: 2,
    color: theme.palette.accent
  )
  ctx.fillCircle(center: SIMD2(size.x - 12, 16), radius: 4, color: theme.palette.accent)
}
.frame(width: 240, height: 80)
```

`ctx.fill(path, with: shading)` closes open contours and applies nonzero winding to the
whole path. Pass `style: FillStyle(eoFill: true)` to fill regions with odd crossing counts
instead. This matters for holes, overlaps, and self-intersections. If the path exceeds the
tessellator's work or output limits, the entire fill is omitted rather than truncated.

## ScrollView and sticky sections

``ScrollView`` runs inertial scroll physics on `RenderActor` and exposes declarative controls on `AppActor`:

- **Value-type ``ScrollPosition``**: Bound via `.scrollPosition($position)`, supporting `scrollTo(id:anchor:)`, `scrollTo(edge:)`, `scrollTo(x:)`, `scrollTo(y:)`, `scrollTo(point:)`, `viewID(type:)`, and bidirectional user-scroll writeback.
- **``ScrollViewReader``**: Passes a `ScrollViewProxy` into its closure for programmatic `proxy.scrollTo(id, anchor:animated:)` jumps.
- **Indicators, snapping, axis locking, edge fades, and geometry**: Configure `.scrollIndicators(_:)`, `.scrollTargetBehavior(_:)` (`.free`, `.viewAligned`, `.paging` resolved by `ScrollSnapPlanner`), `.scrollGestureAxisLock(_:)`, `.scrollEdgeEffectStyle(_:for:)` (lowered directly onto GPU `clipFade`), and `.onScrollGeometryChange(for:of:action:)`.
- **Sticky ``Section`` headers**: Wrap grouped content in ``Section`` inside a vertical ``ScrollView``, declarative ``List``, or ``LazyVStack`` (`pinnedViews: [.sectionHeaders]`) to attach GPU-pinned sticky headers resolved in `Double`-precision virtual coordinates by `StickySectionMath`.

Scrolling reveals an overlay indicator. Hover over the visible indicator to expand
the thumb and show the track. Drag the thumb to scrub through the document, even
when the pointer leaves the track. A track click moves one page. Option-click
centers the thumb at the pointer and starts a drag. Hidden indicators let clicks
reach the content beneath them.

## Declarative and million-row variable-height List, lazy stacks, and grids

``List``, ``LazyVStack``, ``LazyHStack``, ``LazyVGrid``, and ``LazyHGrid`` support both declarative ``ViewBuilder`` composition (``Section``, `ForEach`, static rows, `PinnedScrollableViews`, and ``GridItem`` tracks) and `O(1)` realized-node virtualization backed by `VariableHeightIndex` and ``ListController``:

- A fanout-64 B+ tree stores measured heights in double precision. Uniform lists have constant-time offset lookup. Once specialized, height updates, prefix queries and row lookups take O(log N) time. Choose a fixed estimate or a running mean with a positive fallback. Calling `invalidateMeasurements()` advances the generation in O(1) and keeps prior heights as estimates.
- Supply a stable ID for each row to preserve its state and focus through edits. For large feeds, conform to ``SpliceableCollection`` and supply a versioned edit journal plus inverse key lookup. A contiguous edit takes O(log N) time plus processing for supplied measurements. Ordinary keyed collections use O(N) prefix and suffix comparison. For an indexed data source, call `applySplice(removing:inserting:anchor:)` when the model changes.
- Set `autoMeasureRowHeights: true` to lay out the visible slice in flow order. Use `seedMeasuredHeights(_:)` and `exportMeasuredHeights()` for a per-thread measurement cache. Restore a reading position with `scrollTo(id:anchor:offset:fallbackBefore:)`. A positive offset scrolls into the row. Supply earlier keys nearest first.
- Use `.defaultScrollAnchor(.bottom, for: .initialOffset)` to open at the newest row. Apply the `.sizeChanges` role to keep following arrivals while pinned. A bottom `.safeAreaInset` overlays a vertical feed and reserves space at its end for the composer. Geometry observers report the visual position as the feed moves.
- Use `.onScrollPhaseChange` to observe tracking, interaction, deceleration, animation and settlement. `.scrollDisabled(true)` blocks wheel gestures and scrollbar input while permitting explicit jumps. `.scrollIndicatorStyle` controls thumb width, radius, opacity, hover and track insets.
- **Anchor-locked height measurement**: Calling `ListController.reportMeasuredHeight(at:height:anchorIndex:)` adjusts `scrollOffset` atomically whenever rows above the visible anchor change height, preventing scroll jumps.
- **Overscan**: `ListController.needsWindowCommit(forScrollOffset:)` skips view lowering while scrolling stays within the materialized overscan window.

An indexed list draws its section header over the first row. Reserve the header height
in that row's top padding and use an opaque background for the header. As you scroll,
the next header pushes the pinned header off the top edge. Leave trailing space for
the expanded scrollbar so it doesn't cover the last column.

```swift
List(
  count: 1_000_000,
  controller: model.listController,
  sections: model.sections,
  estimatedRowHeight: 36.0,
  autoMeasureRowHeights: true,
  sectionHeader: { descriptor in
    Text(descriptor.id)
      .font(theme.typography.caption)
      .padding(top: 4, leading: 10, bottom: 4, trailing: 20)
      .background(theme.palette.surfaceElevated)
  }
) { index in
  let header = model.sections.first { $0.startIndex == index }
  HStack(spacing: 8) {
    Text("#\(index)")
      .font(theme.typography.code)
      .foregroundStyle(.secondary)
    Text("Row \(index)")
      .foregroundStyle(.primary)
  }
  .padding(top: 6 + Float(header?.headerHeight ?? 0), leading: 10, bottom: 6, trailing: 20)
}
```

## Display source code and diffs

Add the `SerenaCode` product to your target and import `SerenaCode` alongside `Serena`.
Use `CodeView` to display a source string or pass an array with `CodeView(lines:)`.
The viewer is read-only. `CodeLanguage` includes 55 languages and `.plain` for text without
syntax highlighting. This excerpt numbers the first line 40 and highlights the second:

```swift
CodeView(
  lines: ["let count = items.count", "return count"],
  language: .swift,
  startingLineNumber: 40,
  highlightedLines: [41],
  keyPrefix: "summary"
)
```

The second row's ID is `summary.line.41`. Pass `onSelectLine` to receive the displayed line
number when a user presses a row. Give each viewer a distinct `keyPrefix` so tests can address
its rows.

For long files, set `viewportHeight` to use a virtualized ``List``. This limits the rows
Serena builds, not the source it tokenizes. `CodeView` tokenizes the whole document initially
and reuses cached tokens while you scroll. After an edit, it retokenizes the changed range
and continues until the lexer state matches the cached state. For example, inserting `/*`
above the viewport can change visible highlighting without changing the visible text.
Changing `language` retokenizes the document.

For a diff, pass `[DiffLine]` to `SplitDiffView` and choose `.split` for side-by-side rows
or `.unified` for inline changes. The viewer tracks multiline syntax separately for each
side. Use `.hunkHeader` between unrelated sections to reset the lexer state.

For direct access to tokens, use `CodeTokenizer` or keep an `IncrementalSyntaxDocument`
with a `StepBudget`. Its `replaceLine(at:with:)` and `replaceLines(in:with:)` methods return
the range of retokenized lines, using zero-based indices.

## Render Markdown

Import `SerenaMarkdown` for `MarkdownParser` and `MarkdownView`. Nested formatting survives
inside links, quotes and list items. Task items show a read-only check state. Two trailing
spaces or a backslash preserve a hard line break. A pipe table wraps ordinary prose to
fit the proposed width. Wide code stays together inside a horizontal scroll view.

Use `.markdownInlineResolver` to supply styled runs for individual nodes. Return `nil` to
use the built-in rendering for the node. Links from the source and the resolver use the
same scheme restrictions. Set `allowedSchemes` when parsing and displaying custom links.

```swift
MarkdownView("Read [the **guide**](hub://guide) or run `swift test`.",
             allowedSchemes: ["hub"])
    .markdownInlineResolver { node in
        guard case .code(let text) = node else { return nil }
        return [StyledTextRun(text, fontFamily: "JetBrains Mono", keepTogether: true)]
    }
```

For fenced blocks, pass `codeBlockRenderer` or set `.markdownCodeBlockRenderer(_:)` on an
ancestor. The renderer can provide a `SerenaCode.CodeView`, `SerenaMermaid.MermaidDiagramView`
or another view. The Markdown module has no dependency on those products.

## Other opt-in domain views and macros

- **`SerenaMermaid`**: Streaming 10-diagram `MermaidParser` and theme-aware `MermaidDiagramView`.
- **`SerenaI18n`**: Message catalogs, plural rules, and number and relative-time formatting (`LocaleID`, `MessageCatalog`, `I18nContext`).
- **`Macros/` (`SerenaMacros`)**: Isolated SwiftPM sub-package providing `@Entry` for custom `EnvironmentValues` and `FocusValues` without adding `swift-syntax` to the root package dependency graph.
