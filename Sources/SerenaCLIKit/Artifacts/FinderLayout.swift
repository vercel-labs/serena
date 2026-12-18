private import SerenaCore

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Write the six Finder records needed by a drag-install disk image. Their keys are sorted by
/// case-insensitive UTF-16 filename, then by the four-byte property code.
internal enum FinderLayout {
  private struct Window: Encodable {
    let windowBounds: String
    let hidden = false

    private enum CodingKeys: String, CodingKey {
      case windowBounds = "WindowBounds"
      case toolbar = "ShowToolbar"
      case sidebar = "ShowSidebar"
      case containerSidebar = "ContainerShowSidebar"
      case statusBar = "ShowStatusBar"
      case pathBar = "ShowPathbar"
      case tabView = "ShowTabView"
      case preview = "PreviewPaneVisibility"
    }

    func encode(to encoder: any Encoder) throws {
      var output = encoder.container(keyedBy: CodingKeys.self)
      try output.encode(windowBounds, forKey: .windowBounds)
      for key in [
        CodingKeys.toolbar, .sidebar, .containerSidebar, .statusBar, .pathBar, .tabView,
        .preview,
      ] {
        try output.encode(hidden, forKey: key)
      }
    }
  }

  private struct Icons: Encodable {
    let iconSize: Double
    let backgroundType: Int
    let backgroundImageAlias: Data?
    let viewOptionsVersion = 1
    let arrangeBy = "none"
    let showIconPreview = true
    let labelOnBottom = true
    let showItemInfo = false
    let textSize = 12.0
    let gridOffsetX = 0.0
    let gridOffsetY = 0.0
    let gridSpacing = 100.0
    let scrollPositionX = 0.0
    let scrollPositionY = 0.0
  }

  internal static func encode(
    layout: DMGLayout, application: String, backgroundAlias: [UInt8]? = nil
  ) throws(PackageError) -> [UInt8] {
    try layout.validate()
    guard application.utf16.count <= 255 else {
      throw .invalidConfiguration("Disk image application name exceeds 255 UTF-16 units")
    }
    let bounds = layout.windowBounds
    let window = Window(
      windowBounds: "{{\(bounds[0]), \(bounds[1])}, {\(bounds[2]), \(bounds[3])}}")
    let icons = Icons(
      iconSize: Double(layout.iconSize), backgroundType: backgroundAlias == nil ? 0 : 2,
      backgroundImageAlias: backgroundAlias.map { Data($0) })
    var records: [UInt8] = []
    func record(_ name: String, _ code: String, _ value: [UInt8]) {
      records += word(name.utf16.count) + utf16(name) + Array(code.utf8) + value
    }
    func blob(_ content: [UInt8]) -> [UInt8] {
      Array("blob".utf8) + word(content.count) + content
    }
    do {
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .binary
      record(".", "bwsp", blob(Array(try encoder.encode(window))))
      record(".", "icvl", Array("typeicnv".utf8))
      record(".", "icvp", blob(Array(try encoder.encode(icons))))
      record(".", "vSrn", Array("long".utf8) + word(1))
    } catch {
      throw .invalidConfiguration("Unable to encode Finder options: \(error)")
    }
    let positions = [
      (application, layout.applicationPosition), ("Applications", layout.applicationsPosition),
    ]
    for (name, point) in positions.sorted(by: { $0.0.lowercased() < $1.0.lowercased() }) {
      let location = word(point[0]) + word(point[1]) + word32(0xFFFF_FFFF) + word32(0xFFFF_0000)
      record(name, "Iloc", blob(location))
    }
    guard records.count <= 4096 - 8 else {
      throw .invalidConfiguration("Finder layout exceeds one 4096-byte page")
    }
    return store(records)
  }

  /// All buddy allocator offsets start after the initial four-byte format version. Block 0
  /// holds the allocator, block 1 the DSDB superblock, block 2 a single B-tree leaf.
  private static func store(_ records: [UInt8]) -> [UInt8] {
    var bytes = word(1) + Array("Bud1".utf8)
    bytes += [2048, 2048, 2048, 0x100C, 0x87, 0x200B, 0].flatMap(word)
    bytes += [2, 0, 6, 1, 4096].flatMap(word)
    bytes += Array(repeating: 0, count: 2052 - bytes.count)
    // The low five bits of an allocated address encode the block's size exponent.
    bytes += [3, 0, 2048 | 11, 32 | 5, 4096 | 12].flatMap(word)
    bytes += Array(repeating: 0, count: 253 * 4)
    bytes += word(1) + [4] + Array("DSDB".utf8) + word(1)
    for exponent in 0..<32 {
      if (6...10).contains(exponent) || (13...30).contains(exponent) {
        bytes += word(1) + word(1 << exponent)
      } else {
        bytes += word(0)
      }
    }
    bytes += Array(repeating: 0, count: 4100 - bytes.count)
    bytes += word(0) + word(6) + records
    bytes += Array(repeating: 0, count: 8196 - bytes.count)
    return bytes
  }

  private static func word(_ value: Int) -> [UInt8] {
    word32(UInt32(truncatingIfNeeded: value))
  }

  private static func word32(_ value: UInt32) -> [UInt8] {
    [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
  }

  private static func short(_ value: Int) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
  }

  private static func utf16(_ text: String) -> [UInt8] {
    text.utf16.flatMap { short(Int($0)) }
  }

  /// A version 2 alias stores the mounted HFS+ catalog IDs and creation dates, along with a
  /// volume-relative POSIX path so a different mount point can still locate the background.
  internal static func alias(
    mount: String, volume: String, filename: String
  ) throws(PackageError) -> [UInt8] {
    guard volume.utf16.count <= 255, filename.utf16.count <= 255 else {
      throw .invalidConfiguration("Disk image volume or background name too long")
    }
    let folder = ".background"
    let relative = "/\(folder)/\(filename)"
    let disk = try metadata(mount)
    let parent = try metadata(mount + "/" + folder)
    let image = try metadata(mount + relative)
    func pascal(_ text: String, length: Int) -> [UInt8] {
      let prefix = Array(text.utf8.prefix(length - 1))
      return [UInt8(prefix.count)] + prefix + Array(repeating: 0, count: length - 1 - prefix.count)
    }
    var bytes = word(0) + short(0) + short(2) + short(0)
    bytes += pascal(volume, length: 28) + word32(disk.creationTime)
    bytes += Array("H+".utf8) + short(0) + word32(parent.id)
    bytes += pascal(filename, length: 64) + word32(image.id) + word32(image.creationTime)
    bytes += word(0) + word(0) + word32(0xFFFF_FFFF) + Array(repeating: 0, count: 16)
    func tag(_ number: Int, _ payload: [UInt8]) {
      bytes += short(number) + short(payload.count) + payload
      if !payload.count.isMultiple(of: 2) { bytes.append(0) }
    }
    tag(0, Array(folder.utf8))
    tag(16, short(0) + word32(disk.creationTime) + short(0))
    tag(17, short(0) + word32(image.creationTime) + short(0))
    tag(1, word32(parent.id))
    tag(2, Array("\(volume):\(folder):\0\(filename)".utf8))
    tag(14, short(filename.utf16.count) + utf16(filename))
    tag(15, short(volume.utf16.count) + utf16(volume))
    tag(18, Array(relative.utf8))
    tag(19, Array("/Volumes/\(volume)".utf8))
    tag(-1, [])
    bytes.replaceSubrange(4..<6, with: short(bytes.count))
    return bytes
  }

  private static func metadata(
    _ path: String
  ) throws(PackageError) -> (id: UInt32, creationTime: UInt32) {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
      let id = POSIXFileIO.extractInt64(attrs[.systemFileNumber]),
      let date = attrs[.creationDate] as? Date
    else { throw .verificationFailed(reason: "Missing disk image metadata for '\(path)'") }
    // Mac epoch, 1904-01-01.
    let macTime = Int64(date.timeIntervalSince1970) + 2_082_844_800
    return (UInt32(truncatingIfNeeded: id), UInt32(truncatingIfNeeded: macTime))
  }
}
