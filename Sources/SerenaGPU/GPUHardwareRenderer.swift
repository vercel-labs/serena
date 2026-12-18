internal import SerenaCore
internal import SerenaRender

#if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
  internal import SerenaMetal
#endif

extension SerenaGPUBackend {
  package var metalPipelineCacheID: ObjectIdentifier? {
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      if case .metal(let renderer) = hardwareRenderer { return renderer.context.pipelineCacheID }
    #endif
    return nil
  }
}

extension WebGPURenderer: GPUHardwareRenderer {
  package var adapterInfo: WebGPUAdapterInfo { context.adapterInfo }

  package func uploadOutlineStore(_ store: WindfoilOutlineStore?) throws(SerenaGPUError) {
    try resources.uploadOutlineStore(store)
  }

  package func uploadPackedOutlineWords(_ words: [UInt32]) throws(SerenaGPUError) {
    try resources.uploadPackedOutlineWords(words)
  }

  package func uploadPackedOutlineSIMD4(_ texels: [SIMD4<UInt32>]) throws(SerenaGPUError) {
    try resources.uploadPackedOutlineSIMD4(texels)
  }

  package func uploadImage(_ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    try resources.uploadImage(image)
  }

  package func replaceImage(at index: Int, _ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    try resources.replaceImage(at: index, image)
  }

  package func appendDummyImage() {
    resources.appendDummyImage()
  }

  package func setDummyImage(at index: Int) {
    resources.setDummyImage(at: index)
  }

  package func truncateImages(to count: Int) {
    resources.truncateImages(to: count)
  }

  package func uploadGlyphPage(_ page: GlyphPage) throws(SerenaGPUError) {
    try resources.uploadGlyphPage(page)
  }

  package func replaceGlyphPage(at index: Int, _ page: GlyphPage) throws(SerenaGPUError) {
    try resources.replaceGlyphPage(at: index, page)
  }

  package func appendDummyGlyphPage() {
    resources.appendDummyGlyphPage()
  }

  package func setDummyGlyphPage(at index: Int) {
    resources.setDummyGlyphPage(at: index)
  }

  package func truncateGlyphPages(to count: Int) {
    resources.truncateGlyphPages(to: count)
  }

  package func createSurfaceTarget(
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode,
    transparent: Bool
  ) throws(SerenaGPUError) -> GPUSurfaceTarget {
    let surface = try OwnedWebGPUSurface(context: context, descriptor: descriptor)
    if width != 0 || height != 0 {
      try surface.configure(
        width: width,
        height: height,
        presentMode: presentMode,
        transparent: transparent
      )
    } else {
      surface.transparent = transparent
    }
    return GPUSurfaceTarget(handle: surface, presentMode: presentMode, transparent: transparent)
  }

  package func acceptsSurface(_ handle: any GPUSurfaceHandle) -> Bool {
    guard let owned = handle as? OwnedWebGPUSurface else { return false }
    return owned.context === context
  }

  package func presentSurface(
    _ handle: any GPUSurfaceHandle,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effects: EffectFrame
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    guard let owned = handle as? OwnedWebGPUSurface, owned.context === context else {
      throw .surfaceError("GPUSurfaceTarget does not match the active WebGPU backend")
    }
    return try owned.presentFrame(
      renderer: self,
      clearColor: clearColor,
      globals: globals,
      instances: instances,
      layerPlan: layerPlan,
      retainedLayerIDs: retainedLayerIDs,
      keptDraw: keptDraw,
      variant: variant,
      pinnedEnabled: pinnedEnabled,
      effects: effects
    )
  }
}

/// A backend fixes its hardware choice at initialization; `nil` selects the reference renderer.
internal enum GPURenderer {
  case webGPU(WebGPURenderer)
  #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
    case metal(MetalRenderer)
  #endif

  /// Resource and configuration access only. Frame submission switches to the concrete leaf.
  var controls: any GPUHardwareRenderer {
    switch self {
    case .webGPU(let renderer): renderer
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      case .metal(let renderer): renderer
    #endif
    }
  }

  func readbackLastOffscreenTarget() throws(SerenaGPUError) -> RGBA8Framebuffer? {
    switch self {
    case .webGPU(let renderer): try renderer.readbackLastOffscreenTarget()
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      case .metal(let renderer): try renderer.readbackLastOffscreenTarget()
    #endif
    }
  }

  static func initialize(
    searchPaths: [String],
    preference: GPUBackendPreference
  ) throws(SerenaGPUError) -> Self {
    switch preference {
    case .reference:
      throw .hardwareUnavailable("SERENA_GPU_BACKEND=ref disabled hardware GPU")
    case .wgpu:
      return try Self.initializeWebGPU(searchPaths: searchPaths)
    case .metal:
      return try Self.initializeMetal()
    case .automatic:
      if searchPaths.contains(where: { !$0.isEmpty }) {
        return try Self.initializeWebGPU(searchPaths: searchPaths)
      }
      #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
        if MetalContext.isSupported {
          do {
            return try Self.initializeMetal()
          } catch let metalError {
            if let wgpu = try? Self.initializeWebGPU(searchPaths: []) {
              return wgpu
            }
            throw metalError
          }
        }
      #endif
      return try Self.initializeWebGPU(searchPaths: [])
    }
  }

  private static func initializeWebGPU(
    searchPaths: [String]
  ) throws(SerenaGPUError) -> Self {
    let resolution = WebGPUDynamicLoader.resolve(searchPaths: searchPaths)
    guard let provider = resolution.provider else {
      if let missing = resolution.firstMissingSymbol {
        throw .hardwareUnavailable("Missing \(missing.symbol) in \(missing.library)")
      }
      throw .hardwareUnavailable("No compatible WebGPU provider found")
    }
    let ctx = try WebGPUContext(provider: provider)
    return .webGPU(try WebGPURenderer(context: ctx))
  }

  private static func initializeMetal() throws(SerenaGPUError) -> Self {
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      guard MetalContext.isSupported else {
        throw .hardwareUnavailable("Native Apple Metal device is unavailable on this host")
      }
      return .metal(try MetalRenderer())
    #else
      throw .hardwareUnavailable(
        "SerenaMetal backend is not enabled in this build (requires SerenaMetal trait)"
      )
    #endif
  }
}
