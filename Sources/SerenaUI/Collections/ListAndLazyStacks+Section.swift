private import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime

// MARK: - PinnedScrollableViews & ListSectionDescriptor

/// Set of scrollable view kinds that pin to viewport edges while scrolling.
@frozen
public struct PinnedScrollableViews: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let sectionHeaders = Self(rawValue: 1 << 0)
  public static let sectionFooters = Self(rawValue: 1 << 1)
}

/// A sticky header overlays the rows without changing their indexed scroll offsets.
/// Reserve `headerHeight` in the first row's top padding and include it in measured heights.
@frozen
public struct ListSectionDescriptor: Sendable, Equatable, Hashable {
  public let id: String
  public let headerHeight: Double
  public let startIndex: Int
  public let rowCount: Int

  public init(id: String, headerHeight: Double, startIndex: Int, rowCount: Int) {
    self.id = id
    self.headerHeight = headerHeight.isFinite ? max(0.0, headerHeight) : 0.0
    self.startIndex = max(0, startIndex)
    self.rowCount = max(0, rowCount)
  }

  public var endIndex: Int {
    let (sum, overflow) = startIndex.addingReportingOverflow(rowCount)
    return overflow ? Int.max : sum
  }

  public var rowRange: Range<Int> { startIndex..<endIndex }
}

// MARK: - Section

/// Scrollable section pairing a 120 Hz GPU-pinned sticky header (`StickyPinSpec` + `.zIndex(10)`),
/// body content, and an optional footer.
public struct Section<Header: View, Content: View, Footer: View>: PrimitiveView, ViewLowerable {
  public let pinTop: Float
  public let minContentY: Float?
  public let maxContentY: Float?
  public let stickyHeader: Bool
  public let header: Header
  public let content: Content
  public let footer: Footer

  public init(
    pinTop: Float = 0,
    minContentY: Float? = nil,
    maxContentY: Float? = nil,
    stickyHeader: Bool = true,
    @ViewBuilder content: () -> Content,
    @ViewBuilder header: () -> Header,
    @ViewBuilder footer: () -> Footer
  ) {
    self.pinTop = pinTop.isFinite ? pinTop : 0
    self.minContentY = minContentY.flatMap { $0.isFinite ? $0 : nil }
    self.maxContentY = maxContentY.flatMap { $0.isFinite ? $0 : nil }
    self.stickyHeader = stickyHeader
    self.header = header()
    self.content = content()
    self.footer = footer()
  }

  public init(
    pinTop: Float = 0,
    minContentY: Float? = nil,
    maxContentY: Float? = nil,
    stickyHeader: Bool = true,
    @ViewBuilder content: () -> Content,
    @ViewBuilder header: () -> Header
  ) where Footer == EmptyView {
    self.init(
      pinTop: pinTop,
      minContentY: minContentY,
      maxContentY: maxContentY,
      stickyHeader: stickyHeader,
      content: content,
      header: header,
      footer: { EmptyView() }
    )
  }

  public init(
    _ title: String,
    pinTop: Float = 0,
    stickyHeader: Bool = true,
    @ViewBuilder content: () -> Content
  ) where Header == Text, Footer == EmptyView {
    self.init(pinTop: pinTop, stickyHeader: stickyHeader, content: content) { Text(title) }
  }

  public init(
    _ title: String,
    pinTop: Float = 0,
    stickyHeader: Bool = true,
    @ViewBuilder content: () -> Content,
    @ViewBuilder footer: () -> Footer
  ) where Header == Text {
    self.init(
      pinTop: pinTop,
      stickyHeader: stickyHeader,
      content: content,
      header: { Text(title) },
      footer: footer
    )
  }

  public init(
    @ViewBuilder content: () -> Content
  ) where Header == EmptyView, Footer == EmptyView {
    self.init(
      pinTop: 0,
      minContentY: nil,
      maxContentY: nil,
      stickyHeader: false,
      content: content,
      header: { EmptyView() },
      footer: { EmptyView() }
    )
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if session.environment[FormContextKey.self] {
      return FormSectionLayout.lower(self, in: &session, path: path, overlayPatch: overlayPatch)
    }
    let scrollerID = session.currentScrollContainerID
    let bucket = session.scrollHost
    let isNested =
      scrollerID.map { StickySectionCursor.enterSection(in: $0, bucket: bucket) } ?? false
    defer { if let scrollerID { StickySectionCursor.exitSection(in: scrollerID, bucket: bucket) } }
    let p = session.resolvePath(path, key: overlayPatch?.id)
    var hNodes = session.lowerView(header, path: p.child(tag: 0x30, value: 0), overlayPatch: nil)
    var bNodes = session.lowerView(content, path: p.child(tag: 0x30, value: 1), overlayPatch: nil)
    var fNodes = session.lowerView(footer, path: p.child(tag: 0x30, value: 2), overlayPatch: nil)
    Self.disableShrink(&hNodes)
    Self.disableShrink(&bNodes)
    Self.disableShrink(&fNodes)

    let pinContext = (scrollerID: scrollerID, isNested: isNested, path: p)
    let result = assembleSectionNodes(
      headerNodes: hNodes, bodyNodes: bNodes, footerNodes: fNodes,
      context: pinContext, bucket: bucket, session: session
    )
    guard let overlayPatch else { return result }
    return session.applyOverlayPatch(
      overlayPatch, to: result, path: p, fallbackProvenance: SourceProvenance()
    )
  }

  private static func disableShrink(_ nodes: inout [LoweredNode]) {
    for i in nodes.indices where nodes[i].descriptor.style.position != .absolute {
      nodes[i].descriptor.style.flexShrink = 0
    }
  }

  @AppActor
  private func assembleSectionNodes(
    headerNodes: [LoweredNode],
    bodyNodes: [LoweredNode],
    footerNodes: [LoweredNode],
    context: (scrollerID: NodeID?, isNested: Bool, path: StructuralPath),
    bucket: ScrollHostBucket,
    session: LoweringSession
  ) -> [LoweredNode] {
    let shouldPinHeader =
      session.activePinnedViews.map { $0.contains(.sectionHeaders) && stickyHeader } ?? stickyHeader
    let shouldPinFooter = session.activePinnedViews?.contains(.sectionFooters) == true
    let canPinVertical =
      !context.isNested
      && context.scrollerID.map { bucket.activeScrollAxes[$0] != .horizontal } ?? false

    var result: [LoweredNode] = []
    result.reserveCapacity((headerNodes.isEmpty ? 0 : 1) + bodyNodes.count + footerNodes.count)
    var resolvedSpan: (Float, Float)?
    if !headerNodes.isEmpty {
      var node =
        headerNodes.count == 1
        ? headerNodes[0]
        : LazyStackHelpers.wrapNodes(
          headerNodes, path: context.path.child(tag: 0x30, value: 3),
          role: .heading, session: session
        )
      if node.semantic.role == .generic || node.semantic.role == .group
        || node.semantic.role == .text
      {
        node.semantic.role = .heading
        node.descriptor.role = SemanticRole.heading.jsonName
      }
      if shouldPinHeader, canPinVertical, let scrollerID = context.scrollerID {
        let span = resolveBounds(
          context.path.nodeID, scrollerID, node, bodyNodes + footerNodes, bucket, session
        )
        resolvedSpan = span
        applyPin(to: &node, scrollerID: scrollerID, span: span)
      }
      result.append(node)
    }
    result.append(contentsOf: bodyNodes)
    if !footerNodes.isEmpty {
      if shouldPinFooter, canPinVertical, let scrollerID = context.scrollerID {
        var fNode =
          footerNodes.count == 1
          ? footerNodes[0]
          : LazyStackHelpers.wrapNodes(
            footerNodes, path: context.path.child(tag: 0x30, value: 4),
            role: .group, session: session
          )
        let span =
          resolvedSpan
          ?? resolveBounds(context.path.nodeID, scrollerID, fNode, bodyNodes, bucket, session)
        applyPin(to: &fNode, scrollerID: scrollerID, span: span)
        result.append(fNode)
      } else {
        result.append(contentsOf: footerNodes)
      }
    }
    return result
  }

  private func applyPin(to node: inout LoweredNode, scrollerID: NodeID, span: (Float, Float)) {
    node.descriptor.visual.zIndex = max(node.descriptor.visual.zIndex, 10)
    node.descriptor.visual.stickyPin = StickyPinSpec(
      scrollContainerID: scrollerID, pinTop: pinTop,
      minContentY: Double(span.0), maxContentY: Double(span.1)
    )
  }

  @AppActor
  private func resolveBounds(
    _ sectionID: NodeID,
    _ scrollerID: NodeID,
    _ header: LoweredNode,
    _ body: [LoweredNode],
    _ bucket: ScrollHostBucket,
    _ session: LoweringSession
  ) -> (Float, Float) {
    if let lo = minContentY, let hi = maxContentY {
      let resolvedHi = max(lo, hi)
      StickySectionCursor.advanceCursor(
        for: sectionID, in: scrollerID, to: resolvedHi, bucket: bucket
      )
      return (lo, resolvedHi)
    }
    if let sRect = session.previousLayoutRect(for: scrollerID),
      let hRect = session.previousLayoutRect(for: header.descriptor.id)
    {
      let rects = body.compactMap { session.previousLayoutRect(for: $0.descriptor.id) }
      if rects.count == body.count {
        let maxB = rects.reduce(hRect.y + hRect.height) { max($0, $1.y + $1.height) }
        let minY = minContentY ?? (hRect.y - sRect.y)
        let maxY = maxContentY ?? max(minY, maxB - sRect.y)
        StickySectionCursor.advanceCursor(for: sectionID, in: scrollerID, to: maxY, bucket: bucket)
        return (minY, maxY)
      }
    }
    let est = ScrollLayoutHelpers.estimateVerticalExtent(of: [header] + body)
    let span = StickySectionCursor.allocateRange(
      for: sectionID,
      headerID: header.descriptor.id,
      in: scrollerID,
      estimatedHeight: est,
      explicitMin: minContentY != nil,
      explicitMax: maxContentY != nil,
      bucket: bucket
    )
    let minY = minContentY ?? span.minY
    return (minY, maxContentY ?? max(minY, span.maxY))
  }
}

// MARK: - StickySectionCursor & GridItem

internal struct StickySectionState {
  var cursorY: Float = 0
  var seen: Set<NodeID> = []
  var depth = 0
  var autoPinned: [NodeID: (explicitMin: Bool, explicitMax: Bool, estHeight: Float)] = [:]
}

@AppActor
internal enum StickySectionCursor {
  internal static func beginContainer(_ id: NodeID, in bucket: ScrollHostBucket) {
    bucket.stickyStates[id] = StickySectionState()
  }

  internal static func endContainer(_ id: NodeID, in bucket: ScrollHostBucket) {
    bucket.stickyStates.removeValue(forKey: id)
  }

  internal static func enterSection(in scrollerID: NodeID, bucket: ScrollHostBucket) -> Bool {
    var st = bucket.stickyStates[scrollerID] ?? StickySectionState()
    let isNested = st.depth > 0
    st.depth += 1
    bucket.stickyStates[scrollerID] = st
    return isNested
  }

  internal static func exitSection(in scrollerID: NodeID, bucket: ScrollHostBucket) {
    guard var st = bucket.stickyStates[scrollerID] else { return }
    st.depth = max(0, st.depth - 1)
    bucket.stickyStates[scrollerID] = st
  }

  internal static func advanceCursor(
    for sectionID: NodeID,
    in scrollerID: NodeID,
    to maxY: Float,
    bucket: ScrollHostBucket
  ) {
    var st = bucket.stickyStates[scrollerID] ?? StickySectionState()
    if st.seen.contains(sectionID) {
      st.cursorY = 0
      st.seen.removeAll()
    }
    st.seen.insert(sectionID)
    if maxY.isFinite { st.cursorY = max(st.cursorY, maxY) }
    bucket.stickyStates[scrollerID] = st
  }

  internal static func allocateRange(
    for sectionID: NodeID,
    headerID: NodeID,
    in scrollerID: NodeID,
    estimatedHeight: Float,
    explicitMin: Bool,
    explicitMax: Bool,
    bucket: ScrollHostBucket
  ) -> (minY: Float, maxY: Float) {
    var st = bucket.stickyStates[scrollerID] ?? StickySectionState()
    if st.seen.contains(sectionID) {
      st.cursorY = 0
      st.seen.removeAll()
    }
    st.seen.insert(sectionID)
    let safeEst = estimatedHeight.isFinite ? max(0, estimatedHeight) : 0
    let start = st.cursorY
    let end = start + safeEst
    st.cursorY = end
    st.autoPinned[headerID] = (explicitMin, explicitMax, safeEst)
    bucket.stickyStates[scrollerID] = st
    return (start, end)
  }

  internal static func reconcileSiblingOffsets(
    in kids: inout [LoweredNode],
    scrollerID: NodeID,
    bucket: ScrollHostBucket,
    session: LoweringSession
  ) {
    guard let st = bucket.stickyStates[scrollerID], !st.autoPinned.isEmpty else { return }
    let sRect = session.previousLayoutRect(for: scrollerID)
    var runningY: Float = 0
    for i in kids.indices {
      if kids[i].descriptor.style.position == .absolute { continue }
      let cid = kids[i].descriptor.id
      let measuredY: Float? =
        if let sRect, let r = session.previousLayoutRect(for: cid) { r.y - sRect.y } else { nil }
      let topY = measuredY ?? runningY
      if let info = st.autoPinned[cid], var pin = kids[i].descriptor.visual.stickyPin,
        pin.scrollContainerID == scrollerID
      {
        if !info.explicitMin { pin.minContentY = Double(topY) }
        if !info.explicitMax {
          pin.maxContentY = max(pin.minContentY, Double(topY) + Double(info.estHeight))
        }
        kids[i].descriptor.visual.stickyPin = pin
      }
      let extent =
        session.previousLayoutRect(for: cid)?.height
        ?? ScrollLayoutHelpers.estimateNode(kids[i], false)
      runningY = topY + (extent.isFinite ? max(0, extent) : 0)
    }
  }
}

/// Track sizing, spacing, and alignment specification for `LazyVGrid` columns and `LazyHGrid` rows.
@frozen
public struct GridItem: Sendable, Equatable, Hashable {
  /// Sizing strategy for a single column or row track.
  @frozen
  public enum Size: Sendable, Equatable, Hashable {
    case fixed(Float)
    case flexible(minimum: Float = 10, maximum: Float = .infinity)
    case adaptive(minimum: Float, maximum: Float = .infinity)
  }

  public var size: Size
  public var spacing: Float?
  public var alignment: Alignment?

  public init(
    _ size: Size = .flexible(),
    spacing: Float? = nil,
    alignment: Alignment? = nil
  ) {
    self.size = size
    self.spacing = spacing.flatMap { $0.isFinite ? max($0, 0) : nil }
    self.alignment = alignment
  }

  public static func fixed(
    _ size: Float,
    spacing: Float? = nil,
    alignment: Alignment? = nil
  ) -> Self {
    Self(.fixed(size), spacing: spacing, alignment: alignment)
  }

  public static func flexible(
    minimum: Float = 10,
    maximum: Float = .infinity,
    spacing: Float? = nil,
    alignment: Alignment? = nil
  ) -> Self {
    Self(.flexible(minimum: minimum, maximum: maximum), spacing: spacing, alignment: alignment)
  }

  public static func adaptive(
    minimum: Float,
    maximum: Float = .infinity,
    spacing: Float? = nil,
    alignment: Alignment? = nil
  ) -> Self {
    Self(.adaptive(minimum: minimum, maximum: maximum), spacing: spacing, alignment: alignment)
  }

  internal struct ResolvedTrack {
    let origin: Float
    let extent: Float
    let alignment: Alignment?
  }

  private struct ExpandedItem {
    let minExtent: Float
    let maxExtent: Float
    let isFixed: Bool
    let spacingAfter: Float
    let alignment: Alignment?
  }

  private static func resolveMax(_ hi: Float, minExtent sLo: Float) -> Float {
    if hi.isNaN || hi == .infinity { return .greatestFiniteMagnitude }
    if hi == -.infinity || hi < sLo { return sLo }
    return hi
  }

  internal static func defaultTrackSpacing(in items: [GridItem], fallback: Float) -> Float {
    let safeFallback = (fallback.isFinite && fallback >= 0) ? fallback : 0
    for item in items {
      if let s = item.spacing, s.isFinite && s >= 0 { return s }
    }
    return safeFallback
  }

  internal static func resolve(
    _ items: [GridItem],
    availableExtent: Float,
    defaultSpacing: Float
  ) -> [ResolvedTrack] {
    let safeAvail = (availableExtent.isFinite && availableExtent >= 0) ? availableExtent : 320
    let fallbackGap = (defaultSpacing.isFinite && defaultSpacing >= 0) ? defaultSpacing : 0
    let active = items.isEmpty ? [Self.flexible()] : items
    var expanded: [ExpandedItem] = []
    for item in active {
      let gap = item.spacing.flatMap { $0.isFinite ? max($0, 0) : nil } ?? fallbackGap
      switch item.size {
      case .fixed(let ext):
        let c = (ext.isFinite && ext > 0) ? ext : 44
        expanded.append(
          .init(
            minExtent: c, maxExtent: c, isFixed: true, spacingAfter: gap, alignment: item.alignment)
        )
      case .flexible(let lo, let hi):
        let sLo = (lo.isFinite && lo > 0) ? lo : 10
        let sHi = Self.resolveMax(hi, minExtent: sLo)
        expanded.append(
          .init(
            minExtent: sLo, maxExtent: sHi, isFixed: false, spacingAfter: gap,
            alignment: item.alignment)
        )
      case .adaptive(let lo, let hi):
        let sLo = (lo.isFinite && lo > 0) ? lo : 44
        let sHi = Self.resolveMax(hi, minExtent: sLo)
        let denom = Double(sLo) + Double(gap)
        let rawFit = denom > 0 ? ((Double(safeAvail) + Double(gap)) / denom).rounded(.down) : 1.0
        let clampedFit = rawFit.isFinite ? min(max(1.0, rawFit), 256.0) : 1.0
        for _ in 0..<Int(clampedFit) {
          expanded.append(
            .init(
              minExtent: sLo, maxExtent: sHi, isFixed: false, spacingAfter: gap,
              alignment: item.alignment)
          )
        }
      }
    }
    let fixedSum = expanded.reduce(0.0) { $0 + ($1.isFixed ? Double($1.minExtent) : 0.0) }
    let flexCount = expanded.reduce(0) { $0 + ($1.isFixed ? 0 : 1) }
    let totalGaps =
      expanded.count > 1
      ? expanded.dropLast().reduce(0.0) { $0 + Double($1.spacingAfter) }
      : 0.0
    let free = max(0.0, Double(safeAvail) - totalGaps - fixedSum)
    let share = flexCount > 0 ? free / Double(flexCount) : 0.0
    let maxFloat = Double(Float.greatestFiniteMagnitude)
    var cursor = 0.0
    return expanded.map { entry in
      let extentDouble =
        entry.isFixed
        ? Double(entry.minExtent)
        : min(Double(entry.maxExtent), max(Double(entry.minExtent), share))
      let track = ResolvedTrack(
        origin: Float(min(cursor, maxFloat)),
        extent: Float(min(extentDouble, maxFloat)),
        alignment: entry.alignment
      )
      cursor += extentDouble + Double(entry.spacingAfter)
      return track
    }
  }

  internal static func resolveGridTracks(
    _ items: [GridItem],
    availableExtent: Float,
    defaultSpacing: Float
  ) -> [GridTrack] {
    Self.resolve(items, availableExtent: availableExtent, defaultSpacing: defaultSpacing).map {
      .points(max(1, $0.extent))
    }
  }
}
