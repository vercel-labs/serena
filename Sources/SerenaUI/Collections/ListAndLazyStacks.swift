private import SerenaA11y
private import SerenaCore
private import SerenaLayout
private import SerenaMotion
public import SerenaRuntime

// MARK: - List

/// Scrollable list supporting both declarative `@ViewBuilder` composition (`Section`, `ForEach`,
/// static rows) and `O(log N)` virtualization for million-row feeds with 120 Hz
/// scroll sync, sticky section headers, `ScrollPosition`, `ScrollViewReader`, and selection.
public struct List<RowContent: View>: PrimitiveView, ViewLowerable {
  internal struct IndexedSpec {
    let count: Int
    let controller: ListController?
    let sections: [ListSectionDescriptor]
    let estimatedRowHeight: Double
    let spacing: Float
    let overscan: Int
    let explicitScrollOffset: Double?
    let onScroll: (@AppActor (Float) -> Void)?
    let rowBuilder: @AppActor (Int) -> RowContent
    let sectionHeaderBuilder: (@AppActor (ListSectionDescriptor) -> any View)?
    let data: ListRowSource?
    let selectionBridge: ListSelectionBridge?
    let autoMeasureRowHeights: Bool
    var rowCopyText: (@AppActor (Int) -> String?)?
  }

  internal enum Storage {
    case declarative(content: RowContent, selection: DeclarativeListSelectionBridge?)
    case indexed(IndexedSpec)
  }

  internal let storage: Storage

  public init(
    @ViewBuilder content: () -> RowContent
  ) {
    self.storage = .declarative(content: content(), selection: nil)
  }

  @AppActor
  public init<Selection: Hashable & Sendable>(
    selection: Binding<Selection?>?,
    @ViewBuilder content: () -> RowContent
  ) {
    let bridge = selection.map { DeclarativeListSelectionBridge.single($0) }
    self.storage = .declarative(content: content(), selection: bridge)
  }

  @AppActor
  public init<Selection: Hashable & Sendable>(
    selection: Binding<Set<Selection>>?,
    @ViewBuilder content: () -> RowContent
  ) {
    let bridge = selection.map { DeclarativeListSelectionBridge.multi($0) }
    self.storage = .declarative(content: content(), selection: bridge)
  }

  public init(
    count: Int,
    controller: ListController? = nil,
    sections: [ListSectionDescriptor] = [],
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    overscan: Int = 4,
    autoMeasureRowHeights: Bool = false,
    scrollOffset: Double? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    sectionHeader: (@AppActor (ListSectionDescriptor) -> any View)? = nil,
    rowCopyText: (@AppActor (Int) -> String?)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Int) -> RowContent
  ) {
    let safeOffset = scrollOffset.map { $0.isFinite ? max($0, 0.0) : 0.0 }
    self.storage = .indexed(
      IndexedSpec(
        count: max(0, count),
        controller: controller,
        sections: sections,
        estimatedRowHeight: estimatedRowHeight,
        spacing: spacing.isFinite ? max(spacing, 0) : 0,
        overscan: max(0, overscan),
        explicitScrollOffset: safeOffset,
        onScroll: onScroll,
        rowBuilder: rowContent,
        sectionHeaderBuilder: sectionHeader,
        data: nil,
        selectionBridge: nil,
        autoMeasureRowHeights: autoMeasureRowHeights, rowCopyText: rowCopyText
      )
    )
  }

  internal init(indexed spec: IndexedSpec) {
    self.storage = .indexed(spec)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    switch storage {
    case .declarative(let content, let selection):
      return DeclarativeListHelpers.lowerDeclarativeList(
        content: content,
        selection: selection,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .indexed(let spec):
      return lowerIndexed(spec, in: &session, path: path, overlayPatch: overlayPatch)
    }
  }

  @AppActor
  private func lowerIndexed(
    _ spec: IndexedSpec,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = LazyStackHelpers.basePatch(isHorizontal: false, count: spec.count)
    base.role = .list
    if spec.selectionBridge != nil { base.focusable = true }
    var patch = base
    if let overlayPatch { patch.formMerge(with: overlayPatch) }
    session.environment[ContentMarginsEnvironmentKey.self].applyContentPadding(to: &patch)
    let nodePath = session.resolvePath(path, key: patch.id)
    let listID = nodePath.nodeID
    let effectiveOverscan = spec.onScroll != nil ? max(spec.overscan, 8) : spec.overscan
    let prep = LazyStackHelpers.PrepareSpec(
      count: spec.count,
      extent: spec.estimatedRowHeight,
      spacing: Double(spec.spacing),
      overscan: effectiveOverscan,
      isHorizontal: false,
      explicitScrollOffset: spec.explicitScrollOffset, data: spec.data, probesLayout: true
    )
    let active = LazyStackHelpers.prepare(
      spec.controller, listID, prep, patch.layout.height, session
    )
    LazyStackHelpers.connect(listID, active, false, spec.sections, active.rowIndex(for:), session)
    let bucket = session.scrollHost
    // Absolute insets start inside the layout border. Scroll coordinates, including the
    // sticky pin's bounds, start at the outer edge of the viewport.
    let border = patch.layout.border.top
    let topBorder = border.isFinite ? Double(max(0, border)) : 0
    let children = session.withIsolatedScrollChildEnvironment { s in
      var lowered = lowerRows(
        spec, active, nodePath: nodePath, topBorder: topBorder, bucket: bucket, session: &s
      )
      if !spec.sections.isEmpty {
        lowered.append(
          contentsOf: lowerSections(
            spec, active, nodePath: nodePath, topBorder: topBorder, session: &s
          ))
      }
      return lowered
    }
    if let bridge = spec.selectionBridge {
      let prev = patch.onKeyDown
      patch.onKeyDown = { [weak bucket] event in
        guard let bucket else { return prev?(event) ?? false }
        return bridge.handleKeyDown(event, listID, active, bucket) || (prev?(event) ?? false)
      }
    }
    let fin = LazyStackHelpers.FinishSpec(
      controller: active, isHorizontal: false, onScroll: spec.onScroll
    )
    return [LazyStackHelpers.finish(nodePath, patch, children, fin, session)]
  }

  @AppActor
  private func lowerRows(
    _ spec: IndexedSpec,
    _ controller: ListController,
    nodePath: StructuralPath,
    topBorder: Double,
    bucket: ScrollHostBucket,
    session: inout LoweringSession
  ) -> [LoweredNode] {
    let listID = nodePath.nodeID
    let origin = controller.contentOrigin - topBorder - controller.currentOffset
    let lo = min(max(0, controller.materializedRange.lowerBound), spec.count)
    let hi = min(max(lo, controller.materializedRange.upperBound), spec.count)
    let listStyle = session.environment.listStyle
    var runningOffset = lo < hi ? controller.index.offset(of: lo) : 0.0
    let rowSpacing = controller.index.spacing
    let pins = controller.pinnedTextRows(outside: lo..<hi)
    let before = pins.prefix(while: { $0 < lo }).count
    let count = hi - lo
    var nodes: [LoweredNode] = []
    nodes.reserveCapacity(count + pins.count)
    for position in 0..<(count + pins.count) {
      let pinned = position < before || position >= before + count
      let idx =
        pinned
        ? pins[position < before ? position : position - count] : lo + position - before
      let rowPath = LazyStackHelpers.itemPath(
        nodePath, tag: 0x22, idx: idx, key: spec.data?.key(idx)
      )
      let lowered = session.withContainerDepth {
        $0.lowerView(spec.rowBuilder(idx), path: rowPath, overlayPatch: nil)
      }
      let rowHeight = controller.index.height(at: idx)
      let offset = pinned ? controller.index.offset(of: idx) : runningOffset
      let top = Float(offset + origin)
      if !pinned { runningOffset += rowHeight + rowSpacing }
      let insets = PositionInsets(top: top, right: 0, left: 0)
      let sz: (Dimension?, Dimension?) =
        spec.autoMeasureRowHeights
        ? (nil, nil)
        : (nil, .points(Float(rowHeight)))
      let meta = (idx, controller.count, SemanticRole.listItem)
      var rowNode = LazyStackHelpers.position(
        lowered, insets, sz, meta, rowPath, session, flow: spec.autoMeasureRowHeights && !pinned
      )
      spec.selectionBridge?.decorateRowNode(
        &rowNode, idx, listID, bucket, listStyle, session.environment.theme
      )
      nodes.append(rowNode)
    }
    if session.isCommit {
      bucket.textSelectionLists[listID] = ListSelectionRows(
        nodes: nodes, data: spec.data, controller: controller, copy: spec.rowCopyText,
        session: session
      )
    }
    return LazyStackHelpers.finishRows(
      nodes, path: nodePath, controller: controller, range: lo..<hi, data: spec.data,
      origin: origin, flow: spec.autoMeasureRowHeights, session: session
    )
  }

  @AppActor
  private func lowerSections(
    _ spec: IndexedSpec,
    _ controller: ListController,
    nodePath: StructuralPath,
    topBorder: Double,
    session: inout LoweringSession
  ) -> [LoweredNode] {
    let rowTotal = controller.count
    guard rowTotal > 0 && controller.viewportExtent > 0 else { return [] }
    let validSections = spec.sections.filter {
      $0.headerHeight > 0 && $0.rowCount > 0 && $0.startIndex < rowTotal
    }
    let window = controller.materializedRange
    let offset = controller.currentOffset
    let origin = controller.contentOrigin
    return validSections.enumerated().compactMap { idx, sec -> LoweredNode? in
      // Mount approaching headers with their rows so reversing within the overscan window
      // never needs another lowering to push the preceding header back into view.
      guard sec.rowRange.overlaps(window) else { return nil }
      let span = StickySectionSpan(
        sectionIndex: idx, headerHeight: sec.headerHeight,
        sectionStart: origin + controller.index.offset(of: sec.startIndex),
        sectionEnd: origin + controller.index.offset(of: min(sec.endIndex, rowTotal))
      )
      // Keep the layout origin close to the viewport even millions of rows into a section.
      // The render actor applies the live residual motion using the same absolute bounds.
      let contentY = StickySectionMath.resolvePinnedOffset(
        span: span, scrollOffset: offset, pinInset: origin
      ).pinnedOffset
      let hPath = nodePath.child(tag: 0x26, value: UInt64(bitPattern: Int64(idx)))
      let view: any View =
        spec.sectionHeaderBuilder?(sec)
        ?? Text(sec.id).background(session.environment.theme.palette.surfaceSubtle)
      let lowered = session.withContainerDepth {
        $0.lowerView(view, path: hPath, overlayPatch: nil)
      }
      let insets = PositionInsets(top: Float(contentY - offset - topBorder), right: 0, left: 0)
      let sz: (Dimension?, Dimension?) = (nil, .points(Float(sec.headerHeight)))
      let meta = (idx, validSections.count, SemanticRole.heading)
      var node = LazyStackHelpers.position(lowered, insets, sz, meta, hPath, session)
      node.descriptor.visual.zIndex = max(node.descriptor.visual.zIndex, 10)
      node.descriptor.visual.stickyPin = StickyPinSpec(
        scrollContainerID: nodePath.nodeID, pinTop: Float(origin),
        minContentY: span.sectionStart, maxContentY: span.sectionEnd
      )
      return node
    }
  }
}
