public import SerenaRender

/// Downsampling policy for a single upright image. Images smaller than the cap keep their size.
@frozen
public enum ImageSizing: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Limit the shorter edge, rounding the longer edge up to cover a cropped tile.
  case maxShortEdge(Int)
  /// Limit the longer edge, rounding the shorter edge to the nearest pixel.
  case maxLongEdge(Int)

  var limit: Int {
    switch self {
    case .maxShortEdge(let value), .maxLongEdge(let value): value
    }
  }

  /// Both source dimensions have passed validation. Compare before multiplying so a
  /// caller can pass Int.max without overflowing or upscaling.
  func size(width: Int, height: Int) -> (width: Int, height: Int) {
    let short = min(width, height)
    let long = max(width, height)
    let newShort: Int
    let newLong: Int
    switch self {
    case .maxShortEdge(let cap):
      guard cap < short else { return (width, height) }
      newShort = cap
      newLong = (long * cap + short - 1) / short
    case .maxLongEdge(let cap):
      guard cap < long else { return (width, height) }
      newLong = cap
      newShort = max(1, (short * cap + long / 2) / long)
    }
    return width < height ? (newShort, newLong) : (newLong, newShort)
  }
}

/// A thumbnail paired with the dimensions of the full-resolution upright image.
public struct DecodedBoundedImage: Sendable, Equatable {
  public let framebuffer: RGBA8Framebuffer
  public let originalUprightWidth: Int
  public let originalUprightHeight: Int

  init(
    scaled: RGBA8Framebuffer, width: Int, height: Int, orientation: EXIFOrientation = .upright
  ) {
    framebuffer = orientation.apply(to: scaled)
    originalUprightWidth = orientation.swapsAxes ? height : width
    originalUprightHeight = orientation.swapsAxes ? width : height
  }

  init(source: RGBA8Framebuffer, sizing: ImageSizing?, orientation: EXIFOrientation = .upright) {
    let scaled: RGBA8Framebuffer
    if let sizing,
      var reducer = ImageRowReducer(
        width: source.width, height: source.height, sizing: sizing
      )
    {
      reducer.consume(source.bytes, rows: source.height)
      scaled = reducer.output
    } else {
      scaled = source
    }
    self.init(scaled: scaled, width: source.width, height: source.height, orientation: orientation)
  }
}

extension ImageDecoder {
  /// Decodes the first frame and returns its upright size before downsampling. The cap must be
  /// positive. Source dimension and pixel safety limits still apply. JPEG reconstruction streams
  /// one MCU row at a time while other raster formats use their bounded source decoders.
  public static func decodeBounded(
    data: [UInt8], sizing: ImageSizing
  ) throws(ImageError) -> DecodedBoundedImage {
    guard sizing.limit > 0 else { throw .invalidHeader("Image edge limit must be positive") }
    return try decodeFrame(data, targetSize: nil, sizing: sizing)
  }

  static func decodeFrame(
    _ bytes: [UInt8], targetSize: (width: Int, height: Int)?, sizing: ImageSizing?
  ) throws(ImageError) -> DecodedBoundedImage {
    guard !bytes.isEmpty else { throw .emptyInput }
    switch detectFormat(bytes) {
    case .png:
      let image = try decodePNG(bytes)
      return DecodedBoundedImage(source: image, sizing: sizing, orientation: .png(bytes))
    case .jpeg:
      return try JPEGDecoder.decode(bytes, sizing: sizing)
    case .webp:
      return try WebPDecoder.decode(bytes, sizing: sizing)
    case .gif:
      return try DecodedBoundedImage(source: GIFDecoder.decode(bytes), sizing: sizing)
    case .svg:
      if let sizing { return try SVGRasterizer.thumbnail(bytes, sizing: sizing) }
      let image = try SVGRasterizer.rasterize(bytes, targetSize: targetSize)
      return DecodedBoundedImage(source: image, sizing: nil)
    case .unknown:
      throw .unsupportedFormat
    }
  }
}

/// An exact area filter. In each axis a source pixel covers `target` units and a target pixel
/// covers `source` units. Accumulate premultiplied channels so hidden colors cannot bleed through
/// transparent edges. Only one output row needs partial sums, independent of the scale ratio.
struct ImageRowReducer {
  private struct Sum {
    // Largest possible accumulation is 255 * 255 * ImageDecoder.maxPixels (exceeds 32-bit Int).
    var red: UInt64 = 0
    var green: UInt64 = 0
    var blue: UInt64 = 0
    var alpha: UInt64 = 0

    mutating func add(_ bytes: [UInt8], at index: Int, weight: UInt64) {
      let opacity = UInt64(bytes[index + 3]) * weight
      red += UInt64(bytes[index]) * opacity
      green += UInt64(bytes[index + 1]) * opacity
      blue += UInt64(bytes[index + 2]) * opacity
      alpha += opacity
    }

    func pixel(area: UInt64) -> RGBA8Pixel {
      let opacity = (alpha + area / 2) / area
      guard opacity > 0 else { return .clear }
      let rounding = alpha / 2
      return RGBA8Pixel(
        r: UInt8((red + rounding) / alpha),
        g: UInt8((green + rounding) / alpha),
        b: UInt8((blue + rounding) / alpha),
        a: UInt8(opacity)
      )
    }
  }

  private let width: Int
  private let height: Int
  private var partial: [Sum]
  private var remaining: Int
  private var outputRow = 0
  private(set) var output: RGBA8Framebuffer

  init?(width: Int, height: Int, sizing: ImageSizing) {
    let target = sizing.size(width: width, height: height)
    guard target.width != width || target.height != height else { return nil }
    self.width = width
    self.height = height
    partial = [Sum](repeating: Sum(), count: target.width)
    remaining = height
    output = RGBA8Framebuffer(width: target.width, height: target.height)
  }

  mutating func consume(_ bytes: [UInt8], rows: Int) {
    for row in 0..<rows {
      var units = output.height
      while units > 0 {
        let weight = min(units, remaining)
        accumulate(bytes, row: row, weight: weight)
        units -= weight
        remaining -= weight
        if remaining == 0 {
          let area = UInt64(width) * UInt64(height)
          for x in 0..<output.width {
            output.setPixel(x: x, y: outputRow, partial[x].pixel(area: area))
            partial[x] = Sum()
          }
          remaining = height
          outputRow += 1
        }
      }
    }
  }

  private mutating func accumulate(_ bytes: [UInt8], row: Int, weight: Int) {
    var index = row * width * 4
    var available = output.width
    for x in 0..<output.width {
      var units = width
      while units > 0 {
        let overlap = min(units, available)
        partial[x].add(bytes, at: index, weight: UInt64(weight) * UInt64(overlap))
        units -= overlap
        available -= overlap
        if available == 0 {
          available = output.width
          index += 4
        }
      }
    }
  }
}
