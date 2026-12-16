package import SerenaCore
package import SerenaLayout
package import SerenaMotion
package import SerenaRender

/// Classification of a `SceneCommit` produced by `AppSession` and applied by `RenderPipeline`.
@frozen
package enum CommitKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case full = 0
  case delta = 1
  case remount = 2
}

/// Immutable shared reference backing emitted text `GPUInstance` arrays so `AppSession` caches
/// and `@RenderActor` `RenderPipeline` share a single backing buffer with zero deep array copies.
package final class SharedGlyphInstances: Sendable {
  package static let empty = SharedGlyphInstances([])

  package let instances: [GPUInstance]

  internal let backgrounds: [InlineBackground]

  package convenience init(_ instances: [GPUInstance]) {
    self.init(instances, backgrounds: [])
  }

  internal init(_ instances: [GPUInstance], backgrounds: [InlineBackground]) {
    self.backgrounds = backgrounds
    if instances.capacity > instances.count * 2 && instances.count > 0 {
      var compact: [GPUInstance] = []
      compact.reserveCapacity(instances.count)
      compact.append(contentsOf: instances)
      self.instances = compact
    } else {
      self.instances = instances
    }
  }

  package var count: Int { instances.count }
  package var isEmpty: Bool { instances.isEmpty && backgrounds.isEmpty }
}

/// Scrollable viewport and content extents committed from `@AppActor` to `@RenderActor`.
@frozen
package struct ScrollSpec: BitwiseCopyable, Sendable, Equatable {
  package var contentSize: SIMD2<Double>
  package var viewportSize: SIMD2<Double>
  package var axisLock: ScrollAxisLock
  package var virtualScrollBaseOffset: Double
  package var isVirtualScroll: Bool
  package var scrollShowsIndicators: Bool
  /// Cumulative displacement, so one reconciliation can cover several edits or skipped frames.
  package var virtualScrollOffsetDelta: Double = 0
  package var scrollAdjustmentGeneration: UInt64 = 0
  package var scrollJumpGeneration: UInt64 = 0
  package var contentInsets: EdgeInsets = .zero
  package var indicatorStyle = ScrollIndicatorStyle()
  internal var initialAnchor: SIMD2<Float>? = nil
  internal var sizeAnchor: SIMD2<Float>? = nil
  internal var contentOrigin: SIMD2<Float> = .zero
  internal var disabled = false
  internal var observesPhase = false
  internal var observesGeometry = false
  internal var editingHead: LayoutRect? = nil

  internal init(node: NodeDescriptor, contentSize: SIMD2<Double>, viewportSize: SIMD2<Double>) {
    self.viewportSize = viewportSize
    axisLock = node.scrollAxisLock
    virtualScrollBaseOffset = node.virtualScrollBaseOffset
    isVirtualScroll = node.scrollContentSizeOverride != nil
    scrollShowsIndicators = node.scrollShowsIndicators
    virtualScrollOffsetDelta = node.virtualScrollOffsetDelta
    scrollAdjustmentGeneration = node.scrollAdjustmentGeneration
    scrollJumpGeneration = node.scrollJumpGeneration
    observesPhase = node.observesScrollPhase
    observesGeometry = node.observesScrollGeometry
    disabled = node.scrollDisabled
    indicatorStyle = node.scrollIndicatorStyle
    contentInsets = node.scrollContentInsets
    let width = contentSize.x + Double(contentInsets.horizontal)
    let height = contentSize.y + Double(contentInsets.vertical)
    self.contentSize = SIMD2(
      width.isFinite ? max(width, viewportSize.x) : viewportSize.x,
      height.isFinite ? max(height, viewportSize.y) : viewportSize.y
    )
    // A virtual list positions its slice and applies anchors in the same layout pass.
    if !isVirtualScroll {
      initialAnchor = node.scrollInitialAnchor
      sizeAnchor = node.scrollSizeAnchor
      let alignment = node.scrollAlignmentAnchor ?? .zero
      let extraWidth = Float(max(viewportSize.x - width, 0))
      let extraHeight = Float(max(viewportSize.y - height, 0))
      contentOrigin = SIMD2(
        contentInsets.leading + extraWidth * alignment.x,
        contentInsets.top + extraHeight * alignment.y
      )
    }
  }
}

/// Render-thread text transition glyph partitions for `.numericText()` and `.interpolate`.
package struct NumericTextTransitionPayload: Sendable {
  package let generation: UInt64
  package let mode: TextContentTransitionMode
  package let lineHeightPx: Float
  package var staticInstances: [GPUInstance]
  package var outgoingInstances: [GPUInstance]
  package var incomingInstances: [GPUInstance]

  package init(
    generation: UInt64,
    mode: TextContentTransitionMode,
    lineHeightPx: Float,
    staticInstances: [GPUInstance],
    outgoingInstances: [GPUInstance],
    incomingInstances: [GPUInstance]
  ) {
    self.generation = generation
    self.mode = mode
    self.lineHeightPx = lineHeightPx.isFinite ? max(lineHeightPx, 1.0) : 16.0
    self.staticInstances = staticInstances
    self.outgoingInstances = outgoingInstances
    self.incomingInstances = incomingInstances
  }
}

/// Cold payload fields boxed via `Cold<PresentedNodePayloadCold>` so static nodes avoid paying
/// inline storage for mask children, images, canvas dictionaries, transitions, or scroll specs.
internal struct PresentedNodePayloadCold: Sendable {
  internal var canvasTransition: CanvasTransition?
  internal var maskChildIDs: [NodeID] = []
  internal var resolvedImage: ResolvedNodeImage? = nil
  internal var textTransition: NumericTextTransitionPayload? = nil
  internal var textContentTransition: TextContentTransitionMode = .none
  internal var canvasTextInstances: [Int: [GPUInstance]] = [:]
  internal var canvasResolvedImages: [Int: ResolvedNodeImage] = [:]
  internal var clipShapeTextInstances: [Int: [GPUInstance]] = [:]
  internal var clipShapeResolvedImages: [Int: ResolvedNodeImage] = [:]
  internal var scrollSpec: ScrollSpec? = nil

  internal static let empty = PresentedNodePayloadCold()
}

/// Render-side retained payload for a committed node, carrying visuals, shared pre-emitted local
/// text quads, live 120 Hz bindings, scroll specification, hierarchy links, and source provenance.
package struct PresentedNodePayload: Sendable {
  private static let noParentSentinel: UInt64 = .max

  package let nodeID: NodeID
  internal let rawParentID: UInt64
  package var childIDs: [NodeID]
  package let key: String?
  package let role: String
  package let label: String?
  package let layoutRect: LayoutRect
  /// Padding + border offset (in logical points) from the node's border box to its text origin.
  package let contentInsetOrigin: SIMD2<Float>
  package internal(set) var visual: NodeVisual
  /// Shared immutable glyph/decoration buffer emitted relative to `(0, 0)` in device pixels.
  package var sharedTextInstances: SharedGlyphInstances
  package let provenance: SourceProvenance
  internal var cold: Cold<PresentedNodePayloadCold>

  package var parentID: NodeID? {
    rawParentID == Self.noParentSentinel ? nil : NodeID(rawParentID)
  }

  package var textInstances: [GPUInstance] {
    get { sharedTextInstances.instances }
    set {
      sharedTextInstances = SharedGlyphInstances(
        newValue, backgrounds: sharedTextInstances.backgrounds
      )
    }
  }

  package var maskChildIDs: [NodeID] {
    get { cold.value?.maskChildIDs ?? [] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.maskChildIDs = newValue }
    }
  }

  package var resolvedImage: ResolvedNodeImage? {
    get { cold.value?.resolvedImage }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.resolvedImage = newValue }
    }
  }

  package var textTransition: NumericTextTransitionPayload? {
    get { cold.value?.textTransition }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.textTransition = newValue }
    }
  }

  package var textContentTransition: TextContentTransitionMode {
    cold.value?.textContentTransition ?? .none
  }

  package var canvasTextInstances: [Int: [GPUInstance]] {
    get { cold.value?.canvasTextInstances ?? [:] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.canvasTextInstances = newValue }
    }
  }

  package var canvasResolvedImages: [Int: ResolvedNodeImage] {
    get { cold.value?.canvasResolvedImages ?? [:] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.canvasResolvedImages = newValue }
    }
  }

  package var clipShapeTextInstances: [Int: [GPUInstance]] {
    get { cold.value?.clipShapeTextInstances ?? [:] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.clipShapeTextInstances = newValue }
    }
  }

  package var clipShapeResolvedImages: [Int: ResolvedNodeImage] {
    get { cold.value?.clipShapeResolvedImages ?? [:] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.clipShapeResolvedImages = newValue }
    }
  }

  package var scrollSpec: ScrollSpec? {
    cold.value?.scrollSpec
  }

  package init(
    nodeID: NodeID,
    parentID: NodeID?,
    childIDs: [NodeID],
    maskChildIDs: [NodeID] = [],
    key: String?,
    role: String,
    label: String?,
    layoutRect: LayoutRect,
    contentInsetOrigin: SIMD2<Float>,
    visual: NodeVisual,
    resolvedImage: ResolvedNodeImage? = nil,
    textInstances: [GPUInstance],
    textTransition: NumericTextTransitionPayload? = nil,
    textContentTransition: TextContentTransitionMode = .none,
    canvasTextInstances: [Int: [GPUInstance]] = [:],
    canvasResolvedImages: [Int: ResolvedNodeImage] = [:],
    clipShapeTextInstances: [Int: [GPUInstance]] = [:],
    clipShapeResolvedImages: [Int: ResolvedNodeImage] = [:],
    scrollSpec: ScrollSpec?,
    provenance: SourceProvenance
  ) {
    self.init(
      nodeID: nodeID,
      parentID: parentID,
      childIDs: childIDs,
      maskChildIDs: maskChildIDs,
      key: key,
      role: role,
      label: label,
      layoutRect: layoutRect,
      contentInsetOrigin: contentInsetOrigin,
      visual: visual,
      resolvedImage: resolvedImage,
      sharedTextInstances: textInstances.isEmpty ? .empty : SharedGlyphInstances(textInstances),
      textTransition: textTransition,
      textContentTransition: textContentTransition,
      canvasTextInstances: canvasTextInstances,
      canvasResolvedImages: canvasResolvedImages,
      clipShapeTextInstances: clipShapeTextInstances,
      clipShapeResolvedImages: clipShapeResolvedImages,
      scrollSpec: scrollSpec,
      provenance: provenance
    )
  }

  package init(
    nodeID: NodeID,
    parentID: NodeID?,
    childIDs: [NodeID],
    maskChildIDs: [NodeID] = [],
    key: String?,
    role: String,
    label: String?,
    layoutRect: LayoutRect,
    contentInsetOrigin: SIMD2<Float>,
    visual: NodeVisual,
    resolvedImage: ResolvedNodeImage? = nil,
    sharedTextInstances: SharedGlyphInstances,
    textTransition: NumericTextTransitionPayload? = nil,
    textContentTransition: TextContentTransitionMode = .none,
    canvasTextInstances: [Int: [GPUInstance]] = [:],
    canvasResolvedImages: [Int: ResolvedNodeImage] = [:],
    clipShapeTextInstances: [Int: [GPUInstance]] = [:],
    clipShapeResolvedImages: [Int: ResolvedNodeImage] = [:],
    scrollSpec: ScrollSpec?,
    provenance: SourceProvenance
  ) {
    self.nodeID = nodeID
    self.rawParentID = parentID?.rawValue ?? Self.noParentSentinel
    self.childIDs = childIDs
    self.key = key
    self.role = role
    self.label = label
    self.layoutRect = layoutRect
    self.contentInsetOrigin = contentInsetOrigin
    self.visual = visual
    self.sharedTextInstances = sharedTextInstances
    self.provenance = provenance

    let needsCold =
      !maskChildIDs.isEmpty || resolvedImage != nil || textTransition != nil
      || textContentTransition != .none || !canvasTextInstances.isEmpty
      || !canvasResolvedImages.isEmpty || !clipShapeTextInstances.isEmpty
      || !clipShapeResolvedImages.isEmpty || scrollSpec != nil
    self.cold =
      needsCold
      ? Cold(
        PresentedNodePayloadCold(
          maskChildIDs: maskChildIDs,
          resolvedImage: resolvedImage,
          textTransition: textTransition,
          textContentTransition: textContentTransition,
          canvasTextInstances: canvasTextInstances,
          canvasResolvedImages: canvasResolvedImages,
          clipShapeTextInstances: clipShapeTextInstances,
          clipShapeResolvedImages: clipShapeResolvedImages,
          scrollSpec: scrollSpec
        )
      )
      : Cold()
  }
}

/// Uniquely-owned (`~Copyable`) scene commit transferred linearly from `@AppActor` to
/// `@RenderActor`.
///
/// Carries layout targets, retained node payloads, glyph atlas and Windfoil outline snapshots,
/// image atlas snapshots, commit kind, and paint-order hit entries.
package struct SceneCommit: ~Copyable, Sendable {
  package var hasNativeChildren = false
  package var surfaceTransparent: Bool?
  package var reducedMotion: Bool?
  package let commitID: UInt64
  package let kind: CommitKind
  package let timestamp: Double
  package let viewport: SIMD2<Float>
  package let scale: Float
  package let clearColor: Color
  package let animateInsertions: Bool
  package internal(set) var targets: [SceneTargetNode]
  package internal(set) var nodes: [PresentedNodePayload]
  package let atlasGlyphPages: [GlyphPage]
  package let atlasRevision: UInt64
  package let atlasImagePages: [RGBA8Framebuffer]?
  package let outlineStore: WindfoilOutlineStore?
  package let outlineStoreGeneration: UInt64
  package let hitEntries: [HitEntry]
  package let lowerMs: Double
  package let layoutMs: Double
  package let commitExitAnimation: MotionAnimationSpec?
  package let commitCompletionTokens: [UInt64]
  package let loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])]
  internal let incrementalBaseCommitID: UInt64?
  internal let incrementalRootNodeID: NodeID?
  internal let removedNodeIDs: [NodeID]

  package init(
    commitID: UInt64,
    kind: CommitKind = .full,
    timestamp: Double,
    viewport: SIMD2<Float>,
    scale: Float = 1.0,
    clearColor: Color = .black,
    animateInsertions: Bool = true,
    targets: [SceneTargetNode],
    nodes: [PresentedNodePayload],
    atlasGlyphPages: [GlyphPage] = [],
    atlasRevision: UInt64 = 0,
    atlasImagePages: [RGBA8Framebuffer]? = nil,
    outlineStore: WindfoilOutlineStore? = nil,
    outlineStoreGeneration: UInt64 = 0,
    hitEntries: [HitEntry] = [],
    lowerMs: Double = 0.0,
    layoutMs: Double = 0.0,
    commitExitAnimation: MotionAnimationSpec? = nil,
    commitCompletionTokens: [UInt64] = [],
    loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])] = []
  ) {
    self.commitID = commitID
    self.kind = kind
    self.timestamp = Self.sanitizeTimestamp(timestamp)
    self.viewport = Self.sanitizeViewport(viewport)
    self.scale = Self.sanitizeScale(scale)
    self.clearColor = clearColor
    self.animateInsertions = animateInsertions
    self.targets = targets
    self.nodes = nodes
    self.atlasGlyphPages = atlasGlyphPages
    self.atlasRevision = atlasRevision
    self.atlasImagePages = atlasImagePages
    self.outlineStore = outlineStore
    self.outlineStoreGeneration = outlineStoreGeneration
    self.hitEntries = hitEntries
    self.lowerMs = FrameProfileSample.sanitizeDuration(lowerMs)
    self.layoutMs = FrameProfileSample.sanitizeDuration(layoutMs)
    self.commitExitAnimation = commitExitAnimation
    self.commitCompletionTokens = commitCompletionTokens
    self.loopAttachments = loopAttachments
    self.incrementalBaseCommitID = nil
    self.incrementalRootNodeID = nil
    self.removedNodeIDs = []
  }

  internal init(
    commitID: UInt64,
    kind: CommitKind,
    timestamp: Double,
    viewport: SIMD2<Float>,
    scale: Float,
    clearColor: Color,
    animateInsertions: Bool,
    targets: [SceneTargetNode],
    nodes: [PresentedNodePayload],
    atlasGlyphPages: [GlyphPage],
    atlasRevision: UInt64,
    atlasImagePages: [RGBA8Framebuffer]?,
    outlineStore: WindfoilOutlineStore?,
    outlineStoreGeneration: UInt64,
    hitEntries: [HitEntry],
    lowerMs: Double,
    layoutMs: Double,
    commitExitAnimation: MotionAnimationSpec?,
    commitCompletionTokens: [UInt64],
    loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])],
    incrementalBaseCommitID: UInt64?,
    incrementalRootNodeID: NodeID?,
    removedNodeIDs: [NodeID]
  ) {
    self.commitID = commitID
    self.kind = kind
    self.timestamp = Self.sanitizeTimestamp(timestamp)
    self.viewport = Self.sanitizeViewport(viewport)
    self.scale = Self.sanitizeScale(scale)
    self.clearColor = clearColor
    self.animateInsertions = animateInsertions
    self.targets = targets
    self.nodes = nodes
    self.atlasGlyphPages = atlasGlyphPages
    self.atlasRevision = atlasRevision
    self.atlasImagePages = atlasImagePages
    self.outlineStore = outlineStore
    self.outlineStoreGeneration = outlineStoreGeneration
    self.hitEntries = hitEntries
    self.lowerMs = FrameProfileSample.sanitizeDuration(lowerMs)
    self.layoutMs = FrameProfileSample.sanitizeDuration(layoutMs)
    self.commitExitAnimation = commitExitAnimation
    self.commitCompletionTokens = commitCompletionTokens
    self.loopAttachments = loopAttachments
    self.incrementalBaseCommitID = incrementalBaseCommitID
    self.incrementalRootNodeID = incrementalRootNodeID
    self.removedNodeIDs = removedNodeIDs
  }

  internal static func sanitizeViewport(_ viewport: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(
      viewport.x.isFinite ? max(viewport.x, 0) : 0,
      viewport.y.isFinite ? max(viewport.y, 0) : 0
    )
  }

  internal static func sanitizeScale(_ scale: Float) -> Float {
    (scale.isFinite && scale > 0) ? min(max(scale, 0.25), 16.0) : 1.0
  }

  internal static func sanitizeTimestamp(_ timestamp: Double, fallback: Double = 0.0) -> Double {
    timestamp.isFinite ? timestamp : fallback
  }

  internal static func clampedPixelDimension(_ value: Float, maxDimension: Int) -> Int {
    guard value.isFinite else {
      return 0
    }
    let floored = value.rounded(.down)
    if floored <= 0.0 {
      return 0
    }
    let cap = max(maxDimension, 0)
    if floored >= Float(cap) {
      return cap
    }
    return Int(floored)
  }
}

/// Per-frame presentation telemetry returned by `RenderPipeline.renderFrame(at:recordTrace:)`.
@frozen
public struct FrameStats: BitwiseCopyable, Sendable, Equatable {
  public let frameIndex: UInt64
  public let timestamp: Double
  public let commitID: UInt64
  public let instanceCount: Int
  public let activeAnimations: Int
  public let renderThreadID: UInt64
  public let damageRectCount: Int
  public let stagedBytes: Int
  public let wasWholeRedraw: Bool

  @inlinable
  public init(
    frameIndex: UInt64,
    timestamp: Double,
    commitID: UInt64,
    instanceCount: Int,
    activeAnimations: Int,
    renderThreadID: UInt64,
    damageRectCount: Int,
    stagedBytes: Int,
    wasWholeRedraw: Bool
  ) {
    self.frameIndex = frameIndex
    self.timestamp = timestamp
    self.commitID = commitID
    self.instanceCount = instanceCount
    self.activeAnimations = activeAnimations
    self.renderThreadID = renderThreadID
    self.damageRectCount = damageRectCount
    self.stagedBytes = stagedBytes
    self.wasWholeRedraw = wasWholeRedraw
  }
}
