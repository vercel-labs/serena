internal import CWebGPU
internal import SerenaCore
import SerenaRender

/// Manages persistent GPU resources (atlases, outline store, main/layer/readback targets, buffers).
@safe
internal final class WebGPUResourcePool {
  static let outlineRowWidth = 1_024

  let owner = GPUResourceOwner()
  let context: WebGPUContext
  let dummyGlyphTexture: OwnedGPUTexture
  let dummyImageTexture: OwnedGPUTexture
  let dummyOutlineTexture: OwnedGPUTexture

  var external: [ExternalTextureID: ExternalImage] = [:]
  var externalGeneration: UInt64 = 0
  var glyphTextures: [OwnedGPUTexture] = []
  var imageTextures: [OwnedGPUTexture] = []
  var outlineTexture: OwnedGPUTexture?
  var mainLinearTarget: OwnedGPUTexture?
  var readbackTarget: OwnedGPUTexture?
  var readbackBuffer: OwnedGPUBuffer?
  var effectBuffer: OwnedGPUBuffer?
  var instanceBuffer: OwnedGPUBuffer? {
    didSet {
      instanceUpload.invalidate(releasingStorage: instanceBuffer == nil)
      if instanceBuffer == nil { composites.removeAll() }
    }
  }
  var composites: [GPUInstance] = []
  let instanceUpload = GPUInstanceUpload()
  private(set) var instanceBytesUploaded = 0
  var layerTargetCache: [UInt64: OwnedGPUTexture] = [:]

  init(context: WebGPUContext) throws(SerenaGPUError) {
    self.context = context
    self.dummyGlyphTexture = try Self.makeDummyTexture(
      context: context, owner: owner, label: "serena.tex.dummyGlyph",
      format: WGPUTextureFormat_R8Unorm, bpp: 1)
    self.dummyImageTexture = try Self.makeDummyTexture(
      context: context, owner: owner,
      label: "serena.tex.dummyImage",
      format: WGPUTextureFormat_RGBA8UnormSrgb,
      bpp: 4
    )
    self.dummyOutlineTexture = try Self.makeDummyTexture(
      context: context, owner: owner,
      label: "serena.tex.dummyOutline",
      format: WGPUTextureFormat_RGBA32Uint,
      bpp: 16
    )
  }

  func ensureMainLinearTarget(width: Int, height: Int) throws(SerenaGPUError) -> OwnedGPUTexture {
    if let existing = mainLinearTarget, existing.width == width && existing.height == height {
      return existing
    }
    let tex = try OwnedGPUTexture(
      context: context, owner: owner,
      label: "serena.tex.mainLinear",
      width: width,
      height: height,
      format: WGPUTextureFormat_RGBA16Float,
      usage: WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding
        | WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst
    )
    mainLinearTarget = tex
    return tex
  }

  func ensureReadbackResources(
    width: Int,
    height: Int
  ) throws(SerenaGPUError) -> (OwnedGPUTexture, OwnedGPUBuffer, Int) {
    let target: OwnedGPUTexture
    if let existing = readbackTarget, existing.width == width && existing.height == height {
      target = existing
    } else {
      let created = try OwnedGPUTexture(
        context: context, owner: owner,
        label: "serena.tex.readbackRGBA8",
        width: width,
        height: height,
        format: WGPUTextureFormat_RGBA8Unorm,
        usage: WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc
      )
      readbackTarget = created
      target = created
    }
    let paddedRow = TextureRowPadding.paddedRowBytes(width: width, bytesPerPixel: 4)
    let requiredBytes = paddedRow * height
    let buffer: OwnedGPUBuffer
    if let existingBuf = readbackBuffer, existingBuf.size >= requiredBytes {
      buffer = existingBuf
    } else {
      let created = try OwnedGPUBuffer(
        context: context, owner: owner,
        label: "serena.buf.readback",
        size: max(requiredBytes, 256),
        usage: WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead
      )
      readbackBuffer = created
      buffer = created
    }
    return (target, buffer, paddedRow)
  }

  /// Queue writes follow all uses of the previous frame. Even an empty arena needs a valid
  /// storage binding for the shared effect pipeline layout.
  func uploadEffectArena(_ effects: EffectFrame) throws(SerenaGPUError) -> UniformSlice? {
    guard effects.count > 0 else { return nil }
    return try uploadEffectStorage(effects.arena)
  }

  private func uploadEffectStorage(
    _ values: borrowing UniqueArray<SIMD4<Float>>
  ) throws(SerenaGPUError) -> UniformSlice {
    let size = max(16, values.count * MemoryLayout<SIMD4<Float>>.stride)
    let buffer: OwnedGPUBuffer
    if let existing = effectBuffer, existing.size >= size {
      buffer = existing
    } else {
      var limits = unsafe WGPULimits()
      guard
        unsafe context.procs.deviceGetLimits(context.device.opaque, &limits)
          == WGPUStatus_Success, unsafe UInt64(size) <= limits.maxStorageBufferBindingSize
      else { throw .deviceError("Effect arena exceeds WebGPU storage binding limits") }
      buffer = try OwnedGPUBuffer(
        context: context, owner: owner, label: "serena.buf.effectArena",
        size: max(size, 1_024), usage: WGPUBufferUsage_Storage | WGPUBufferUsage_CopyDst)
      effectBuffer = buffer
    }
    if values.isEmpty {
      let zero: InlineArray<1, SIMD4<Float>> = [.zero]
      buffer.write(bytes: zero.span.bytes)
    } else {
      buffer.write(bytes: values.span.bytes)
    }
    return UniformSlice(buffer: buffer.buffer, offset: 0, size: UInt64(size))
  }

  func uploadInstances(
    _ instances: Span<GPUInstance>, composites: borrowing [GPUInstance]
  ) throws(SerenaGPUError) -> OwnedGPUBuffer {
    let byteCount = max(
      (instances.count + composites.count) * MemoryLayout<GPUInstance>.stride, 128)
    let buf: OwnedGPUBuffer
    if let existing = instanceBuffer, existing.size >= byteCount {
      buf = existing
    } else {
      let nextCap = max(byteCount, (instanceBuffer?.size ?? 16_384) * 2)
      let created = try OwnedGPUBuffer(
        context: context, owner: owner,
        label: "serena.buf.instances",
        size: nextCap,
        usage: WGPUBufferUsage_Vertex | WGPUBufferUsage_CopyDst
      )
      instanceBuffer = created
      buf = created
    }
    // Queue writes are ordered after earlier submissions and before this frame on the same queue.
    instanceBytesUploaded = instanceUpload.upload(instances, composites: composites) {
      offset, bytes in
      buf.write(offset: offset, bytes: bytes)
    }
    return buf
  }
}

extension WebGPUResourcePool {
  var glyphPageCount: Int { glyphTextures.count }

  func uploadGlyphPage(_ page: GlyphPage) throws(SerenaGPUError) {
    let maxDim = context.maxTextureDimension2D
    guard page.width > 0 && page.height > 0 && page.width <= maxDim && page.height <= maxDim else {
      glyphTextures.append(dummyGlyphTexture)
      return
    }
    try Self.validateGlyphPageBuffer(page)
    let tex = try makeGlyphPageTexture(
      label: "serena.tex.glyphPage.\(glyphTextures.count)",
      width: page.width,
      height: page.height
    )
    Self.writeGlyphPageBytes(context: context, texture: tex, page: page)
    glyphTextures.append(tex)
  }

  func replaceGlyphPage(at index: Int, _ page: GlyphPage) throws(SerenaGPUError) {
    guard index >= 0 && index < glyphTextures.count else {
      return
    }
    let maxDim = context.maxTextureDimension2D
    guard page.width > 0 && page.height > 0 && page.width <= maxDim && page.height <= maxDim else {
      glyphTextures[index] = dummyGlyphTexture
      return
    }
    try Self.validateGlyphPageBuffer(page)
    let existing = glyphTextures[index]
    let target: OwnedGPUTexture
    if existing !== dummyGlyphTexture,
      existing.width == page.width && existing.height == page.height
    {
      target = existing
    } else {
      let created = try makeGlyphPageTexture(
        label: "serena.tex.glyphPage.\(index)",
        width: page.width,
        height: page.height
      )
      glyphTextures[index] = created
      target = created
    }
    Self.writeGlyphPageBytes(context: context, texture: target, page: page)
  }

  func appendDummyGlyphPage() {
    glyphTextures.append(dummyGlyphTexture)
  }

  func setDummyGlyphPage(at index: Int) {
    guard index >= 0 && index < glyphTextures.count else {
      return
    }
    glyphTextures[index] = dummyGlyphTexture
  }

  func truncateGlyphPages(to count: Int) {
    let clamped = max(count, 0)
    if clamped < glyphTextures.count {
      glyphTextures.removeSubrange(clamped..<glyphTextures.count)
    }
  }

  private func makeGlyphPageTexture(
    label: String,
    width: Int,
    height: Int
  ) throws(SerenaGPUError) -> OwnedGPUTexture {
    try OwnedGPUTexture(
      context: context, owner: owner,
      label: label,
      width: width,
      height: height,
      format: WGPUTextureFormat_R8Unorm,
      usage: WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst
    )
  }

  private static func validateGlyphPageBuffer(_ page: GlyphPage) throws(SerenaGPUError) {
    let (expected, overflow) = page.width.multipliedReportingOverflow(by: page.height)
    guard !overflow && page.bytes.count >= expected else {
      throw .deviceError(
        "GlyphPage buffer too small: got \(page.bytes.count), need \(page.width)x\(page.height)"
      )
    }
  }

  private static func writeGlyphPageBytes(
    context: WebGPUContext,
    texture: OwnedGPUTexture,
    page: GlyphPage
  ) {
    let paddedRow = TextureRowPadding.paddedRowBytes(width: page.width, bytesPerPixel: 1)
    let uploadBytes: [UInt8]
    if paddedRow == page.width {
      uploadBytes = page.bytes
    } else {
      var padded = [UInt8](repeating: 0, count: paddedRow * page.height)
      for row in 0..<page.height {
        let srcStart = row * page.width
        let dstStart = row * paddedRow
        padded.replaceSubrange(
          dstStart..<(dstStart + page.width),
          with: page.bytes[srcStart..<(srcStart + page.width)]
        )
      }
      uploadBytes = padded
    }
    writeTexture2D(
      context: context,
      texture: texture.texture,
      width: page.width,
      height: page.height,
      bytesPerRow: paddedRow,
      bytes: uploadBytes
    )
  }
}

extension WebGPUResourcePool {
  /// Packs a `WindfoilOutlineStore` into a 1024-wide `RGBA32Uint` texture with record headers at
  /// texel indices `0..<records.count` so `inst.border.x = Float(recID)` indexes directly.
  func uploadOutlineStore(_ store: WindfoilOutlineStore?) throws(SerenaGPUError) {
    guard let store, !store.records.isEmpty else {
      outlineTexture = nil
      return
    }
    let recordCount = store.records.count
    var texels = [SIMD4<UInt32>](repeating: .zero, count: recordCount)
    for recIdx in 0..<recordCount {
      let pieces = store.records[recIdx]
      let bandEntryIndex = UInt32(texels.count)
      let curveStartIndex = bandEntryIndex + 1
      texels[recIdx] = SIMD4(bandEntryIndex, 1, 0, 0)
      texels.append(SIMD4(curveStartIndex, UInt32(pieces.count), 0, 0))
      var sortedPieces = pieces
      if sortedPieces.count > 4 {
        sortedPieces.sort { lhs, rhs in
          max(lhs.p0.x, max(lhs.p1.x, lhs.p2.x)) > max(rhs.p0.x, max(rhs.p1.x, rhs.p2.x))
        }
      }
      for p in sortedPieces {
        let rightEdge = max(p.p0.x, max(p.p1.x, p.p2.x))
        texels.append(
          SIMD4(p.p0.x.bitPattern, p.p0.y.bitPattern, p.p1.x.bitPattern, p.p1.y.bitPattern)
        )
        texels.append(SIMD4(p.p2.x.bitPattern, p.p2.y.bitPattern, 0, rightEdge.bitPattern))
      }
    }
    try uploadPackedOutlineSIMD4(texels)
  }

  /// Uploads raw `UInt32` packed Windfoil words (4 `UInt32` = 1 `RGBA32Uint` texel, 1024 wide).
  func uploadPackedOutlineWords(_ words: [UInt32]) throws(SerenaGPUError) {
    guard !words.isEmpty else {
      outlineTexture = nil
      return
    }
    let texelCount = (words.count + 3) / 4
    var texels: [SIMD4<UInt32>] = []
    texels.reserveCapacity(texelCount)
    for t in 0..<texelCount {
      let base = t * 4
      let x = words[base]
      let y = (base + 1) < words.count ? words[base + 1] : 0
      let z = (base + 2) < words.count ? words[base + 2] : 0
      let w = (base + 3) < words.count ? words[base + 3] : 0
      texels.append(SIMD4(x, y, z, w))
    }
    try uploadPackedOutlineSIMD4(texels)
  }

  func uploadPackedOutlineSIMD4(_ texels: [SIMD4<UInt32>]) throws(SerenaGPUError) {
    guard !texels.isEmpty else {
      outlineTexture = nil
      return
    }
    let width = Self.outlineRowWidth
    let rows = max((texels.count + width - 1) / width, 1)
    let totalTexels = rows * width
    var padded = texels
    if padded.count < totalTexels {
      padded.append(
        contentsOf: repeatElement(SIMD4<UInt32>.zero, count: totalTexels - padded.count))
    }
    let tex = try OwnedGPUTexture(
      context: context, owner: owner,
      label: "serena.tex.outlines",
      width: width,
      height: rows,
      format: WGPUTextureFormat_RGBA32Uint,
      usage: WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst
    )
    withExtendedLifetime(context) {
      padded.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var dst = unsafe WGPUTexelCopyTextureInfo(
          texture: tex.texture.opaque,
          mipLevel: 0,
          origin: WGPUOrigin3D(x: 0, y: 0, z: 0),
          aspect: WGPUTextureAspect_All
        )
        var layout = WGPUTexelCopyBufferLayout(
          offset: 0,
          bytesPerRow: UInt32(width * 16),
          rowsPerImage: UInt32(rows)
        )
        var extent = WGPUExtent3D(
          width: UInt32(width), height: UInt32(rows), depthOrArrayLayers: 1)
        unsafe context.procs.queueWriteTexture(
          context.queue.opaque, &dst, base, raw.count, &layout, &extent)
      }
    }
    outlineTexture = tex
  }

  func ensureLayerTarget(
    targetID: UInt64,
    width: Int,
    height: Int
  ) throws(SerenaGPUError) -> (texture: OwnedGPUTexture, isFresh: Bool) {
    if let cached = layerTargetCache[targetID],
      cached.width >= width && cached.height >= height
    {
      return (cached, false)
    }
    let bucket = LayerPlanner.bucketDimensions(width: max(width, 1), height: max(height, 1))
    let maxDim = context.maxTextureDimension2D
    let tex = try OwnedGPUTexture(
      context: context, owner: owner,
      label: "serena.tex.layer.\(targetID)",
      width: min(max(bucket.width, 1), maxDim),
      height: min(max(bucket.height, 1), maxDim),
      format: WGPUTextureFormat_RGBA16Float,
      usage: WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding
        | WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst
    )
    layerTargetCache[targetID] = tex
    return (tex, true)
  }

  func makeScratchLinearTarget(
    label: String,
    width: Int,
    height: Int
  ) throws(SerenaGPUError) -> OwnedGPUTexture {
    try OwnedGPUTexture(
      context: context, owner: owner,
      label: label,
      width: max(width, 1),
      height: max(height, 1),
      format: WGPUTextureFormat_RGBA16Float,
      usage: WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding
        | WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst
    )
  }

  func pruneUnusedLayerTargets(keeping activeIDs: Set<UInt64>) -> Set<UInt64> {
    var evicted: Set<UInt64> = []
    for key in layerTargetCache.keys where !activeIDs.contains(key) {
      evicted.insert(key)
    }
    for key in evicted {
      layerTargetCache.removeValue(forKey: key)
    }
    return evicted
  }

  func glyphView(at pageIndex: Int) -> TextureViewHandle {
    guard pageIndex >= 0 && pageIndex < glyphTextures.count else {
      return dummyGlyphTexture.view
    }
    return glyphTextures[pageIndex].view
  }

  func imageView(at pageIndex: Int) -> TextureViewHandle {
    guard pageIndex >= 0 && pageIndex < imageTextures.count else {
      return dummyImageTexture.view
    }
    return imageTextures[pageIndex].view
  }

  var activeOutlineView: TextureViewHandle {
    outlineTexture?.view ?? dummyOutlineTexture.view
  }

  private static func makeDummyTexture(
    context: WebGPUContext,
    owner: GPUResourceOwner,
    label: String,
    format: WGPUTextureFormat,
    bpp: Int
  ) throws(SerenaGPUError) -> OwnedGPUTexture {
    let tex = try OwnedGPUTexture(
      context: context, owner: owner,
      label: label,
      width: 1,
      height: 1,
      format: format,
      usage: WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst
    )
    let zeros = [UInt8](repeating: 0, count: bpp)
    writeTexture2D(
      context: context, texture: tex.texture, width: 1, height: 1, bytesPerRow: bpp, bytes: zeros)
    return tex
  }

  internal static func writeTexture2D(
    context: WebGPUContext,
    texture: TextureHandle,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    bytes: [UInt8]
  ) {
    withExtendedLifetime(context) {
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var dst = unsafe WGPUTexelCopyTextureInfo(
          texture: texture.opaque,
          mipLevel: 0,
          origin: WGPUOrigin3D(x: 0, y: 0, z: 0),
          aspect: WGPUTextureAspect_All
        )
        var layout = WGPUTexelCopyBufferLayout(
          offset: 0,
          bytesPerRow: UInt32(bytesPerRow),
          rowsPerImage: UInt32(height)
        )
        var extent = WGPUExtent3D(
          width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
        unsafe context.procs.queueWriteTexture(
          context.queue.opaque, &dst, base, raw.count, &layout, &extent)
      }
    }
  }
}

/// WebGPU 256-byte texture row alignment and readback unpadding helpers.
package enum TextureRowPadding {
  package static let rowAlignment = 256

  /// Aligns a texture row byte width up to WebGPU's 256-byte `COPY_BYTES_PER_ROW_ALIGNMENT`.
  package static func paddedRowBytes(width: Int, bytesPerPixel: Int) -> Int {
    guard width > 0 && bytesPerPixel > 0 else { return 0 }
    let (raw, overflow) = width.multipliedReportingOverflow(by: bytesPerPixel)
    guard !overflow else { return 0 }
    let mask = rowAlignment - 1
    let (sum, addOverflow) = raw.addingReportingOverflow(mask)
    guard !addOverflow else { return 0 }
    return sum & ~mask
  }

  /// Strips trailing row padding from a 256-byte-aligned texture buffer.
  package static func unpadRows(
    _ data: [UInt8],
    rowBytes: Int,
    height: Int,
    paddedRow: Int
  ) -> [UInt8] {
    guard rowBytes > 0 && height > 0 && paddedRow >= rowBytes else { return [] }
    let (totalOut, totalOverflow) = rowBytes.multipliedReportingOverflow(by: height)
    var out: [UInt8] = []
    out.reserveCapacity(totalOverflow ? data.count : min(totalOut, data.count))
    for row in 0..<height {
      let (start, startOverflow) = row.multipliedReportingOverflow(by: paddedRow)
      guard !startOverflow else { break }
      let (end, endOverflow) = start.addingReportingOverflow(rowBytes)
      guard !endOverflow && end <= data.count else { break }
      out.append(contentsOf: data[start..<end])
    }
    return out
  }
}
