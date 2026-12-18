import SerenaRender

/// Only the primary TIFF directory describes the orientation of the stored pixels. Ignore
/// thumbnail directories, sub-IFDs and malformed optional metadata.
enum EXIFOrientation: Int {
  case upright = 1
  case mirrorHorizontal
  case rotate180
  case mirrorVertical
  case transpose
  case rotate90
  case transverse
  case rotate270

  var swapsAxes: Bool { rawValue >= 5 }

  func apply(to image: RGBA8Framebuffer) -> RGBA8Framebuffer {
    guard self != .upright else { return image }
    let width = image.width
    let height = image.height
    var output = RGBA8Framebuffer(
      width: swapsAxes ? height : width, height: swapsAxes ? width : height
    )
    let flipX =
      self == .mirrorHorizontal || self == .rotate180 || self == .transverse
      || self == .rotate270
    let flipY =
      self == .mirrorVertical || self == .rotate180 || self == .transverse
      || self == .rotate90
    for y in 0..<height {
      let v = flipY ? height - 1 - y : y
      for x in 0..<width {
        let u = flipX ? width - 1 - x : x
        output.setPixel(x: swapsAxes ? v : u, y: swapsAxes ? u : v, image.pixel(x: x, y: y))
      }
    }
    return output
  }

  /// The PNG decoder validates chunk contents and CRCs. Never inspect data past IEND.
  static func png(_ bytes: [UInt8]) -> Self {
    var cursor = 8
    while bytes.count - cursor >= 12 {
      let rawLength =
        (UInt32(bytes[cursor]) << 24)
        | (UInt32(bytes[cursor + 1]) << 16)
        | (UInt32(bytes[cursor + 2]) << 8)
        | UInt32(bytes[cursor + 3])
      guard let length = Int(exactly: rawLength), length <= bytes.count - cursor - 12 else {
        break
      }
      let type = bytes[(cursor + 4)..<(cursor + 8)]
      if type.elementsEqual("IEND".utf8) { break }
      if type.elementsEqual("eXIf".utf8) {
        let start = cursor + 8
        return tiff(bytes[start..<(start + length)]) ?? .upright
      }
      cursor += length + 12
    }
    return .upright
  }

  /// JPEG requires the APP1 signature. WebP writers may include or omit it.
  static func metadata(_ bytes: ArraySlice<UInt8>, jpeg: Bool) -> Self? {
    if bytes.starts(with: "Exif\0\0".utf8) { return tiff(bytes.dropFirst(6)) }
    return jpeg ? nil : tiff(bytes)
  }

  private static func tiff(_ bytes: ArraySlice<UInt8>) -> Self? {
    guard bytes.count >= 8 else { return nil }
    let little = bytes.starts(with: [0x49, 0x49])
    guard little || bytes.starts(with: [0x4D, 0x4D]) else { return nil }

    func short(_ offset: Int) -> Int {
      let first = Int(bytes[bytes.startIndex + offset])
      let second = Int(bytes[bytes.startIndex + offset + 1])
      return little ? first | (second << 8) : (first << 8) | second
    }

    func long(_ offset: Int) -> UInt32 {
      let first = UInt32(short(offset))
      let second = UInt32(short(offset + 2))
      return little ? first | (second << 16) : (first << 16) | second
    }

    guard short(2) == 42 else { return nil }
    guard let directory = Int(exactly: long(4)),
      directory >= 8, directory % 2 == 0, directory <= bytes.count - 2
    else { return nil }
    let count = short(directory)
    let start = directory + 2
    guard count <= (bytes.count - start) / 12 else { return nil }
    for index in 0..<count {
      let entry = start + 12 * index
      if short(entry) == 0x0112 && short(entry + 2) == 3 && long(entry + 4) == 1 {
        return Self(rawValue: short(entry + 8))
      }
    }
    return nil
  }
}
