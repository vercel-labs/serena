import SerenaCore
import SerenaInspector
import SerenaRender
import Testing

@testable import SerenaCLIKit

#if canImport(Subprocess)
  import Subprocess
  #if canImport(System)
    import System
  #else
    import SystemPackage
  #endif
#endif

private enum Phase44Support {
  static func makeTempDir(prefix: String) throws -> String {
    let token = UInt32.random(in: 100_000...999_999)
    let name = "serena-p44-\(prefix)-\(CoreAtomicFileIO.currentProcessID())-\(token)"
    let dir = PackageFileSystem.joinPath(POSIXFileIO.temporaryDirectory, name)
    try PackageFileSystem.createDirectory(at: dir)
    return dir
  }

  #if canImport(Subprocess)
    static func runTool(
      _ name: String, args: [String], cwd: String? = nil
    ) async throws -> String {
      let res = try await Subprocess.run(
        .name(name), arguments: Arguments(args), workingDirectory: cwd.map { FilePath($0) },
        output: .string(limit: 16_384), error: .string(limit: 8_192)
      )
      #expect(res.terminationStatus.isSuccess, "\(name) failed: \(res.standardError)")
      return res.standardOutput
    }
  #endif

  static func removeTree(_ path: String) { try? PackageFileSystem.removeItemIfExists(at: path) }

  static let sampleSVG =
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 64 64\">"
    + "<rect x=\"4\" y=\"4\" width=\"56\" height=\"56\" rx=\"12\" fill=\"#1D4ED8\"/>"
    + "<circle cx=\"32\" cy=\"32\" r=\"16\" fill=\"#F8FAFC\"/></svg>"

  static func sampleManifest() -> SerenaAppManifest {
    SerenaAppManifest(
      name: "NovaApp", product: "nova-app", displayName: "Nova Studio",
      bundleId: "com.acme.nova", version: "2.5.0", build: "44",
      minimumOSVersion: "15.0", category: "public.app-category.developer-tools",
      lsUIElement: true,
      urlSchemes: [
        URLSchemeEntry(name: "Nova Links", schemes: ["nova", "nova-dev"], role: "Editor")
      ],
      documentTypes: [
        DocumentTypeEntry(
          name: "Nova Project", role: "Editor", extensions: ["novaproj"],
          contentTypes: ["com.acme.nova.project"],
          mimeTypes: ["application/x-nova-project", "text/x-nova"], iconFile: "NovaDoc"
        )
      ],
      privacyDescriptions: [
        "NSCameraUsageDescription": "Scan QR codes",
        "NSMicrophoneUsageDescription": "Record audio notes",
      ],
      sparkle: SparkleConfig(
        feedURL: "https://updates.acme.example/appcast.xml",
        publicEDKey: "ED25519_PUBLIC_KEY_BASE64"
      ),
      summary: "Fast cross-platform Serena studio", license: "MIT",
      homepage: "https://acme.example/nova", desktopCategories: ["Development", "IDE"],
      startupWMClass: "com.acme.nova", windowsPublisher: "CN=Acme Software Inc",
      copyright: "Copyright 2026 Acme Software Inc"
    )
  }
}

@Suite("Formats, CLI Options & macOS Distribution")
struct MacDistributionOptionsTests {
  @Test("All 12 PackageFormat cases produce dry-run plans and accept distribution flags")
  func allFormatsDryRunAndFlagValidation() async throws {
    #expect(PackageFormat.allCases.count == 12)
    let dryName = "serena-p44-dry-\(UInt32.random(in: 100_000...999_999))"
    let dryOut = PackageFileSystem.joinPath(POSIXFileIO.temporaryDirectory, dryName)
    for format in PackageFormat.allCases {
      let opts = PackageOptions(
        product: "nova-app", format: format, outputDirectory: dryOut,
        displayName: "NovaApp", version: "1.4.2", dryRun: true
      )
      let res = try await AppPackager.package(opts)
      #expect(res.format == format && res.artifactPath.hasPrefix(dryOut))
      #expect(!res.dryRunPlan.isEmpty && !POSIXFileIO.fileExists(at: dryOut))
    }

    let tmp = POSIXFileIO.temporaryDirectory
    let parsed = try PackageOptions.parse([
      "--product", "nova-app", "--format", "pkg",
      "--info-plist", PackageFileSystem.joinPath(tmp, "extra.plist"),
      "--asset-catalog", PackageFileSystem.joinPath(tmp, "Assets.xcassets"),
      "--mas-profile", PackageFileSystem.joinPath(tmp, "app.provisionprofile"),
      "--installer-sign", "Developer ID Installer: Acme Inc (TEAM)",
      "--timestamp-url", "https://timestamp.example.com/rfc3161",
      "--sparkle-feed-url", "https://updates.example.com/feed.xml", "--dry-run",
    ])
    #expect(parsed.format == .pkg && parsed.infoPlistPath?.hasSuffix("extra.plist") == true)
    #expect(parsed.assetCatalogPath?.hasSuffix("Assets.xcassets") == true)
    #expect(parsed.masProfilePath?.hasSuffix("app.provisionprofile") == true)
    #expect(parsed.installerSignIdentity == "Developer ID Installer: Acme Inc (TEAM)")
    #expect(parsed.timestampURL == "https://timestamp.example.com/rfc3161")
    #expect(parsed.sparkleFeedURL == "https://updates.example.com/feed.xml")
    let dryPkg = try await AppPackager.package(parsed)
    #expect(dryPkg.artifactPath.hasSuffix("nova-app.pkg"))
    for needle in ["pkgbuild", "productbuild", "actool", "app-sandbox"] {
      #expect(dryPkg.dryRunPlan.contains { $0.contains(needle) })
    }
  }

  @Test("Strict URL, path, and token validation rejects unsafe distribution flags")
  func phase44FlagValidationRejections() {
    let invalidArgs: [[String]] = [
      ["--timestamp-url", "javascript:alert(1)"], ["--timestamp-url", "file:///etc/passwd"],
      ["--timestamp-url", "ftp://ts.example.com"], ["--timestamp-url", "https://"],
      ["--timestamp-url", "http://bad host/ts"], ["--timestamp-url", "https://ts.example\"x"],
      ["--sparkle-feed-url", "file:///tmp/feed.xml"],
      ["--sparkle-feed-url", "https://bad<host>/feed.xml"],
      ["--info-plist", "-evil.plist"], ["--asset-catalog", "bad\u{0}dir.xcassets"],
      ["--mas-profile", "--profile"], ["--installer-sign", "-bad-id"],
    ]
    for args in invalidArgs {
      #expect(throws: PackageError.self) { _ = try PackageOptions.parse(args) }
    }
  }

  @Test("Full Info.plist schema and validated --info-plist XML merge")
  func macOSInfoPlistSchemaAndMerge() throws {
    let basePlist = PackageArtifacts.renderInfoPlist(
      executable: "nova-app", bundleIdentifier: "com.acme.nova",
      displayName: "Nova Studio", version: "2.5.0", buildNumber: "44",
      minimumSystemVersion: "15.0", manifest: Phase44Support.sampleManifest(),
      sparkleFeedURL: "https://cdn.acme.example/appcast.xml"
    )
    for needle in [
      "<key>CFBundleURLTypes</key>", "<string>nova-dev</string>",
      "<key>CFBundleDocumentTypes</key>", "<string>application/x-nova-project</string>",
      "<key>LSUIElement</key>", "<key>LSApplicationCategoryType</key>",
      "<key>NSCameraUsageDescription</key>", "<key>NSMicrophoneUsageDescription</key>",
      "<string>https://cdn.acme.example/appcast.xml</string>",
      "<key>SUPublicEDKey</key>", "<key>NSHumanReadableCopyright</key>", "<string>15.0</string>",
    ] {
      #expect(basePlist.contains(needle))
    }

    let overridePlist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>hijacked-exec</string>
        <key>CFBundleIdentifier</key><string>com.evil.hijack</string>
        <key>LSMinimumSystemVersion</key><string>14.5</string>
        <key>ITSAppUsesNonExemptEncryption</key><false/>
        <key>CustomNumericFlag</key><integer>42</integer>
      </dict></plist>
      """
    let merged = try PackageArtifacts.mergeInfoPlist(basePlist, withOverrideXML: overridePlist)
    #expect(merged.contains("<string>nova-app</string>") && !merged.contains("hijacked-exec"))
    #expect(merged.contains("<string>com.acme.nova</string>"))
    #expect(merged.contains("<string>14.5</string>") && merged.contains("<integer>42</integer>"))
    #expect(merged.contains("<key>ITSAppUsesNonExemptEncryption</key>"))

    for bad in [
      "", "<plist version=\"1.0\"><array><string>not-dict</string></array></plist>",
      "<!DOCTYPE plist [<!ENTITY xxe SYSTEM \"file:///etc/passwd\">]><plist><dict/></plist>",
      "<plist version=\"1.0\"><dict><key>Unclosed</dict></plist>",
      "<plist version=\"1.0\"><dict><key>A</key><string>bad\u{0}nul</string></dict></plist>",
    ] {
      #expect(throws: PackageError.self) {
        _ = try PackageArtifacts.mergeInfoPlist(basePlist, withOverrideXML: bad)
      }
    }
  }

  @Test("Sparkle appcast XML, lipo universal parser, sandbox check, and pkg component plist")
  func macOSSparkleLipoSandboxAndComponentPlist() throws {
    let appcast = PackageArtifacts.renderSparkleAppcast(
      channelTitle: "Nova <Beta> & Co", channelLink: "https://acme.example/nova",
      items: [
        SparkleAppcastItem(
          title: "Version 2.5.0", version: "44", shortVersionString: "2.5.0",
          downloadURL: "https://cdn.acme.example/Nova-2.5.0.dmg?v=1&arch=arm64",
          edSignature: "SIG_BASE64==", lengthBytes: 12_345_678, minimumSystemVersion: "15.0"
        )
      ]
    )
    let sparkleNS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    for needle in [
      "xmlns:sparkle=\"\(sparkleNS)\"", "<title>Nova &lt;Beta&gt; &amp; Co</title>",
      "<sparkle:version>44</sparkle:version>",
      "<sparkle:shortVersionString>2.5.0</sparkle:shortVersionString>",
      "sparkle:edSignature=\"SIG_BASE64==\"", "length=\"12345678\"", "&amp;arch=arm64",
    ] {
      #expect(appcast.contains(needle))
    }

    let fatOut = "Architectures in the fat file: /tmp/App:1/libfoo.dylib are: x86_64 arm64 \n"
    let thinOut = "Non-fat file: /tmp/App/libthin.dylib is architecture: arm64\n"
    #expect(MacOSPackager.parseLipoInfoArchitectures(fatOut) == ["x86_64", "arm64"])
    #expect(MacOSPackager.parseLipoInfoArchitectures(thinOut) == ["arm64"])
    try MacOSPackager.verifyUniversalArchitectures(lipoOutput: fatOut, binaryPath: "libfoo.dylib")
    #expect(throws: PackageError.self) {
      try MacOSPackager.verifyUniversalArchitectures(
        lipoOutput: thinOut, binaryPath: "libthin.dylib")
    }

    let sandboxEnt =
      "<plist version=\"1.0\"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>"
    #expect(try PackageArtifacts.entitlementsContainAppSandbox(sandboxEnt))
    #expect(!(try PackageArtifacts.entitlementsContainAppSandbox("<plist><dict/></plist>")))

    let compPlist = PackageArtifacts.renderPKGComponentPlist(bundleRelativePath: "NovaApp.app")
    #expect(compPlist.contains("<key>BundleIsRelocatable</key>") && compPlist.contains("<false/>"))
    #expect(compPlist.contains("<string>NovaApp.app</string>"))
  }

  #if os(macOS)
    @Test("macOS MAS sandbox enforcement and .app --info-plist merge end-to-end")
    func macOSInfoPlistMergeAndMASProfileEndToEnd() async throws {
      let root = try Phase44Support.makeTempDir(prefix: "mac-mas")
      defer { Phase44Support.removeTree(root) }
      let binPath = PackageFileSystem.joinPath(root, "mas-bin")
      let outDir = PackageFileSystem.joinPath(root, "dist")
      let mergePath = PackageFileSystem.joinPath(root, "Extra.plist")
      let profilePath = PackageFileSystem.joinPath(root, "app.provisionprofile")
      let badEnt = PackageFileSystem.joinPath(root, "nosandbox.entitlements")
      let goodEnt = PackageFileSystem.joinPath(root, "sandbox.entitlements")

      let src = PackageFileSystem.joinPath(root, "main.c")
      try POSIXFileIO.writeUTF8("int main(void) { return 0; }\n", to: src)
      _ = try await Phase44Support.runTool("cc", args: ["-O2", "-o", binPath, src])

      let mergeXML =
        "<plist version=\"1.0\"><dict><key>CustomMergedKey</key><string>yes</string></dict></plist>"
      let goodEntXML =
        "<plist version=\"1.0\"><dict>"
        + "<key>com.apple.security.app-sandbox</key><true/></dict></plist>"
      try POSIXFileIO.writeUTF8(mergeXML, to: mergePath)
      try POSIXFileIO.writeBytes([0x30, 0x82, 0x01, 0x02], to: profilePath)
      try POSIXFileIO.writeUTF8("<plist version=\"1.0\"><dict/></plist>", to: badEnt)
      try POSIXFileIO.writeUTF8(goodEntXML, to: goodEnt)

      let badOpts = PackageOptions(
        product: "mas-bin", format: .app, outputDirectory: outDir, prebuiltBinaryPath: binPath,
        masProfilePath: profilePath, sign: .none, entitlementsPath: badEnt, verify: false
      )
      await #expect(throws: PackageError.self) { _ = try await AppPackager.package(badOpts) }
      let goodOpts = PackageOptions(
        product: "mas-bin", format: .app, outputDirectory: outDir, prebuiltBinaryPath: binPath,
        displayName: "MasDemo", infoPlistPath: mergePath, masProfilePath: profilePath,
        sign: .none, entitlementsPath: goodEnt, verify: false
      )
      let res = try await AppPackager.package(goodOpts)
      let infoPlist = try POSIXFileIO.readUTF8(at: "\(res.artifactPath)/Contents/Info.plist")
      #expect(infoPlist.contains("<key>CustomMergedKey</key>"))
      let profOut = "\(res.artifactPath)/Contents/embedded.provisionprofile"
      #expect(try POSIXFileIO.readBytes(at: profOut) == [0x30, 0x82, 0x01, 0x02])
    }
  #endif
}

@Suite("Linux Distribution Formats (.deb, .rpm, .flatpak)")
struct LinuxFormatTests {
  @Test("Pure-Swift .deb archive unpacks via real ar and tar with hicolor pyramid & AppStream")
  func pureSwiftDebianPackageEndToEnd() async throws {
    #expect(PureArchiveEncoder.md5Hex([]) == "d41d8cd98f00b204e9800998ecf8427e")
    #expect(PureArchiveEncoder.md5Hex(Array("abc".utf8)) == "900150983cd24fb0d6963f7d28e17f72")
    #expect(throws: PackageError.self) {
      _ = try PureArchiveEncoder.encodeTar([PureTarEntry(path: "../evil", data: [1])])
    }
    let safeCtrl = PackageArtifacts.renderDebianControl(
      packageName: "Nova_App", version: "1.0\nEvil: 1", architecture: "amd64",
      installedSizeKiB: 10, summary: "Clean\r\nInjected: bad"
    )
    #expect(safeCtrl.contains("Package: nova-app") && !safeCtrl.contains("\nEvil:"))
    #expect(!safeCtrl.contains("\nInjected:"))

    let root = try Phase44Support.makeTempDir(prefix: "deb-e2e")
    defer { Phase44Support.removeTree(root) }
    let binDir = PackageFileSystem.joinPath(root, "bin")
    let outDir = PackageFileSystem.joinPath(root, "dist")
    let unpackDir = PackageFileSystem.joinPath(root, "unpack")
    try PackageFileSystem.createDirectory(at: binDir)
    try PackageFileSystem.createDirectory(at: unpackDir)

    let fakeELF = PackageFileSystem.joinPath(binDir, "nova-app")
    try POSIXFileIO.writeBytes([0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00], to: fakeELF)
    let resBundle = PackageFileSystem.joinPath(binDir, "NovaAssets.resources")
    try PackageFileSystem.createDirectory(at: resBundle)
    try POSIXFileIO.writeUTF8("hello-deb-resource", to: "\(resBundle)/note.txt")
    let svgPath = PackageFileSystem.joinPath(root, "icon.svg")
    try POSIXFileIO.writeUTF8(Phase44Support.sampleSVG, to: svgPath)

    let result = try await AppPackager.package(
      PackageOptions(
        product: "nova-app", format: .deb, outputDirectory: outDir,
        prebuiltBinaryPath: fakeELF, manifest: Phase44Support.sampleManifest(),
        bundleIdentifier: "com.acme.nova", displayName: "Nova Studio", version: "2.5.0",
        iconPath: svgPath, strip: false, verify: false
      )
    )
    #expect(result.format == .deb && result.artifactPath.hasSuffix(".deb"))
    #expect(result.copiedResourceBundles == ["NovaAssets.resources"])
    let debBytes = try POSIXFileIO.readBytes(at: result.artifactPath)
    #expect(Array(debBytes.prefix(8)) == PureArchiveEncoder.arMagic)

    #if !os(Windows) && canImport(Subprocess)
      try await Self.verifyDebWithSystemTools(debPath: result.artifactPath, unpackDir: unpackDir)
    #endif
  }

  #if !os(Windows) && canImport(Subprocess)
    private static func verifyDebWithSystemTools(debPath: String, unpackDir: String) async throws {
      let arList = try await Phase44Support.runTool("ar", args: ["t", debPath])
      let members = arList.split(separator: "\n").map { String($0).trimmingASCIIWhitespace() }
      #expect(members == ["debian-binary", "control.tar.gz", "data.tar.gz"])

      _ = try await Phase44Support.runTool("ar", args: ["x", debPath], cwd: unpackDir)
      #expect(try POSIXFileIO.readUTF8(at: "\(unpackDir)/debian-binary") == "2.0\n")

      let ctrlDir = PackageFileSystem.joinPath(unpackDir, "ctrl")
      let dataDir = PackageFileSystem.joinPath(unpackDir, "data")
      try PackageFileSystem.createDirectory(at: ctrlDir)
      try PackageFileSystem.createDirectory(at: dataDir)

      let ctrlList = try await Phase44Support.runTool(
        "tar", args: ["-tzf", "\(unpackDir)/control.tar.gz"]
      )
      #expect(ctrlList.contains("control") && ctrlList.contains("md5sums"))
      _ = try await Phase44Support.runTool(
        "tar", args: ["-xzf", "\(unpackDir)/control.tar.gz", "-C", ctrlDir]
      )
      let ctrlText = try POSIXFileIO.readUTF8(at: "\(ctrlDir)/control")
      #expect(ctrlText.contains("Package: nova-app") && ctrlText.contains("Version: 2.5.0"))

      _ = try await Phase44Support.runTool(
        "tar", args: ["-xzf", "\(unpackDir)/data.tar.gz", "-C", dataDir]
      )
      #expect(PackageFileSystem.isRegularFile(at: "\(dataDir)/usr/bin/nova-app"))
      let desktop = try POSIXFileIO.readUTF8(
        at: "\(dataDir)/usr/share/applications/com.acme.nova.desktop"
      )
      #expect(desktop.contains("MimeType=application/x-nova-project;text/x-nova;"))
      #expect(desktop.contains("StartupWMClass=com.acme.nova"))
      let meta = try POSIXFileIO.readUTF8(
        at: "\(dataDir)/usr/share/metainfo/com.acme.nova.metainfo.xml"
      )
      #expect(meta.contains("<component type=\"desktop-application\">"))
      #expect(meta.contains("<launchable type=\"desktop-id\">com.acme.nova.desktop</launchable>"))
      for size in PackageIconSynthesizer.freeDesktopIconSizes {
        let iconPath = "\(dataDir)/usr/share/icons/hicolor/\(size)x\(size)/apps/com.acme.nova.png"
        let decoded = try PNGCodec.decode(try POSIXFileIO.readBytes(at: iconPath))
        #expect(decoded.width == size && decoded.height == size)
      }
      let svgOut = "\(dataDir)/usr/share/icons/hicolor/scalable/apps/com.acme.nova.svg"
      #expect(PackageFileSystem.isRegularFile(at: svgOut))
      let resOut = "\(dataDir)/usr/lib/nova-app/NovaAssets.resources/note.txt"
      #expect(try POSIXFileIO.readUTF8(at: resOut) == "hello-deb-resource")
    }
  #endif

  @Test("Flatpak staging emits JSON manifest, AppStream, .desktop, icons + RPM spec escaping")
  func flatpakStagingAndRPMSpec() async throws {
    let root = try Phase44Support.makeTempDir(prefix: "flatpak-rpm")
    defer { Phase44Support.removeTree(root) }
    let binDir = PackageFileSystem.joinPath(root, "bin")
    let outDir = PackageFileSystem.joinPath(root, "dist")
    try PackageFileSystem.createDirectory(at: binDir)
    let fakeELF = PackageFileSystem.joinPath(binDir, "nova-app")
    try POSIXFileIO.writeBytes([0x7F, 0x45, 0x4C, 0x46], to: fakeELF)
    let svgPath = PackageFileSystem.joinPath(root, "icon.svg")
    try POSIXFileIO.writeUTF8(Phase44Support.sampleSVG, to: svgPath)

    let fpRes = try await AppPackager.package(
      PackageOptions(
        product: "nova-app", format: .flatpak, outputDirectory: outDir,
        prebuiltBinaryPath: fakeELF, manifest: Phase44Support.sampleManifest(),
        bundleIdentifier: "com.acme.nova", displayName: "Nova Studio", version: "2.5.0",
        iconPath: svgPath, strip: false, verify: false
      )
    )
    #expect(fpRes.artifactPath == PackageFileSystem.joinPath(outDir, "nova-app-flatpak"))
    let fpText = try POSIXFileIO.readUTF8(at: "\(fpRes.artifactPath)/com.acme.nova.json")
    let fpJSON = try JSONValue.parse(fpText)
    #expect(fpJSON["id"]?.stringValue == "com.acme.nova")
    #expect(fpJSON["command"]?.stringValue == "nova-app")
    let finishArgs = fpJSON["finish-args"]?.arrayValue?.compactMap(\.stringValue) ?? []
    #expect(finishArgs.contains("--socket=wayland") && finishArgs.contains("--device=dri"))
    #expect(finishArgs.contains("--talk-name=org.freedesktop.portal.Desktop"))
    for rel in [
      "share/metainfo/com.acme.nova.metainfo.xml",
      "share/icons/hicolor/512x512/apps/com.acme.nova.png",
      "share/icons/hicolor/scalable/apps/com.acme.nova.svg",
    ] { #expect(PackageFileSystem.isRegularFile(at: "\(fpRes.artifactPath)/\(rel)")) }

    let rpmSpec = PackageArtifacts.renderRPMSpec(
      productName: "nova-app", displayName: "Nova 100% Pro", bundleIdentifier: "com.acme.nova",
      version: "2.5.0-beta.1", release: "2", summary: "100% native\nInjected: bad",
      license: "MIT", homepage: "https://acme.example/nova", hasScalableSVG: true,
      resourceBundleNames: ["NovaAssets.resources"]
    )
    #expect(rpmSpec.contains("Name:           nova-app"))
    #expect(rpmSpec.contains("Version:        2.5.0~beta.1"))
    #expect(rpmSpec.contains("Summary:        100%% nativeInjected: bad"))
    #expect(rpmSpec.contains("%install") && rpmSpec.contains("%files"))
    #expect(rpmSpec.contains("hicolor/512x512/apps/'com.acme.nova.png'"))
    #expect(rpmSpec.contains("hicolor/scalable/apps/'com.acme.nova.svg'"))
    if !(await PackageCommandRunner.isAvailable("rpmbuild")) {
      let rpmOpts = PackageOptions(
        product: "nova-app", format: .rpm, outputDirectory: outDir,
        prebuiltBinaryPath: fakeELF, strip: false, verify: false
      )
      await #expect(throws: PackageError.toolNotFound("rpmbuild")) {
        _ = try await AppPackager.package(rpmOpts)
      }
      #expect(PackageFileSystem.isRegularFile(at: "\(outDir)/nova-app.spec"))
    }
  }
}

@Suite("Windows Distribution Formats (.ico, .rc, .msix, .installerWin)")
struct WindowsFormatTests {
  @Test("Pure-Swift .ico encoder produces valid ICONDIR with 6 decodable PNGs (16..256)")
  func pureSwiftICOEncoderAllSixSizes() throws {
    let icoBytes = try PackageIconSynthesizer.encodeICO(
      fromEncodedImage: Array(Phase44Support.sampleSVG.utf8)
    )
    #expect(PackageIconSynthesizer.isValidICO(icoBytes))
    #expect(icoBytes[0] == 0 && icoBytes[1] == 0 && icoBytes[2] == 1 && icoBytes[3] == 0)
    #expect(icoBytes[4] == 6 && icoBytes[5] == 0)
    #expect(icoBytes[86] == 0 && icoBytes[87] == 0)

    let entries = try #require(PackageIconSynthesizer.extractICOEntries(icoBytes))
    #expect(entries.map(\.width) == [16, 32, 48, 64, 128, 256])
    #expect(entries.map(\.height) == [16, 32, 48, 64, 128, 256])
    for entry in entries {
      let decoded = try PNGCodec.decode(entry.payload)
      #expect(decoded.width == entry.width && decoded.height == entry.height)
      #expect(decoded.pixel(x: entry.width / 2, y: entry.height / 2).a == 255)
    }
    #expect(try PackageIconSynthesizer.encodeICO(fromEncodedImage: icoBytes) == icoBytes)
    #expect(!PackageIconSynthesizer.isValidICO([0, 0, 1, 0, 1, 0]))
  }

  @Test("Windows .rc script, RFC 3161 sign arguments, and portable-win .ico/.rc synthesis")
  func windowsResourceScriptSignArgsAndPortable() async throws {
    let rc = PackageArtifacts.renderWindowsResourceScript(
      productName: "nova-app", displayName: "Nova \"Pro\" \\ Studio",
      executableFileName: "nova-app.exe", iconFileName: "nova-app.ico",
      version: "2.5.0-rc.1", companyName: "CN=Acme Inc",
      copyright: "Copyright 2026 Acme", description: "Fast desktop app"
    )
    #expect(rc.contains("IDI_APP_ICON ICON \"nova-app.ico\""))
    #expect(rc.contains("1 RT_MANIFEST \"nova-app.exe.manifest\""))
    #expect(rc.contains("VS_VERSION_INFO VERSIONINFO"))
    #expect(rc.contains("FILEVERSION 2,5,0,0") && rc.contains("PRODUCTVERSION 2,5,0,0"))
    #expect(rc.contains("VALUE \"CompanyName\", \"Acme Inc\""))
    #expect(rc.contains("VALUE \"ProductName\", \"Nova \"\"Pro\"\" \\\\ Studio\""))

    let signArgs = try WindowsPackager.windowsSignArguments(
      certificate: "Acme Code Signing", timestampURL: "https://timestamp.digicert.com",
      targetPath: "C:\\dist\\nova-app.exe"
    )
    let expectedSign = [
      "sign", "/fd", "SHA256", "/tr", "https://timestamp.digicert.com",
      "/td", "SHA256", "/n", "Acme Code Signing", "C:\\dist\\nova-app.exe",
    ]
    #expect(signArgs == expectedSign)

    let root = try Phase44Support.makeTempDir(prefix: "win-port")
    defer { Phase44Support.removeTree(root) }
    let fakeExe = PackageFileSystem.joinPath(root, "nova-app.exe")
    try await PackagingTestSupport.writeWindowsExecutable(at: fakeExe)
    let relativeOutput = PackageFileSystem.makeTemporaryPath(in: ".", prefix: "serena-dist")
    defer { Phase44Support.removeTree(relativeOutput) }
    let res = try await AppPackager.package(
      PackageOptions(
        product: "nova-app", format: .portableWin, outputDirectory: relativeOutput,
        prebuiltBinaryPath: fakeExe, manifest: Phase44Support.sampleManifest(),
        displayName: "NovaWin", version: "2.5.0", strip: false, sign: .none, verify: false
      )
    )
    let portICO = try POSIXFileIO.readBytes(at: "\(res.artifactPath)/nova-app.ico")
    #expect(PackageIconSynthesizer.isValidICO(portICO))
    let script = try POSIXFileIO.readUTF8(at: "\(res.artifactPath)/nova-app.rc")
    #expect(script.contains("IDI_APP_ICON ICON \"nova-app.ico\""))
    #if os(Windows)
      if res.warnings.isEmpty {
        #expect(PackageFileSystem.fileSize(at: "\(res.artifactPath)/nova-app.res") > 0)
      }
    #endif
  }

  @Test("Windows MSIX staging (AppxManifest + Assets) and installer-win (.iss + .nsi + .ico)")
  func windowsMSIXAndInstallerWinStaging() async throws {
    let root = try Phase44Support.makeTempDir(prefix: "win-inst")
    defer { Phase44Support.removeTree(root) }
    let outDir = PackageFileSystem.joinPath(root, "dist")
    let fakeExe = PackageFileSystem.joinPath(root, "nova-app.exe")
    try await PackagingTestSupport.writeWindowsExecutable(at: fakeExe)

    let msixRes = try await AppPackager.package(
      PackageOptions(
        product: "nova-app", format: .msix, outputDirectory: outDir,
        prebuiltBinaryPath: fakeExe, manifest: Phase44Support.sampleManifest(),
        bundleIdentifier: "com.acme.nova", displayName: "Nova Studio", version: "2.5.0",
        strip: false, sign: .none, verify: false
      )
    )
    let appx = try POSIXFileIO.readUTF8(at: "\(msixRes.artifactPath)/AppxManifest.xml")
    #expect(appx.contains("<Identity") && appx.contains("Publisher=\"CN=Acme Software Inc\""))
    #expect(appx.contains("<uap:VisualElements"))
    #expect(appx.contains("<rescap:Capability Name=\"runFullTrust\"/>"))
    for (logo, dim) in [
      ("StoreLogo.png", 50), ("Square44x44Logo.png", 44), ("Square150x150Logo.png", 150),
    ] {
      let raw = try POSIXFileIO.readBytes(at: "\(msixRes.artifactPath)/Assets/\(logo)")
      let decoded = try PNGCodec.decode(raw)
      #expect(decoded.width == dim && decoded.height == dim)
    }

    let instRes = try await AppPackager.package(
      PackageOptions(
        product: "nova-app", format: .installerWin, outputDirectory: outDir,
        prebuiltBinaryPath: fakeExe, manifest: Phase44Support.sampleManifest(),
        bundleIdentifier: "com.acme.nova", displayName: "Nova {Pro} $1", version: "2.5.0",
        strip: false, sign: .none, verify: false
      )
    )
    let expectedDir = PackageFileSystem.joinPath(outDir, "nova-app-windows-installer")
    #expect(instRes.artifactPath == expectedDir)
    let iss = try POSIXFileIO.readUTF8(at: "\(instRes.artifactPath)/nova-app.iss")
    #expect(iss.contains("[Setup]") && iss.contains("AppName=Nova {{Pro} $1"))
    #expect(iss.contains("SetupIconFile=nova-app.ico"))
    let nsi = try POSIXFileIO.readUTF8(at: "\(instRes.artifactPath)/nova-app.nsi")
    #expect(nsi.contains("!define APP_NAME \"Nova {Pro} $$1\""))
    #expect(nsi.contains("Section \"Install\"") && nsi.contains("Section \"Uninstall\""))
    let instICO = try POSIXFileIO.readBytes(at: "\(instRes.artifactPath)/nova-app.ico")
    #expect(PackageIconSynthesizer.isValidICO(instICO))
    #expect(PackageFileSystem.isRegularFile(at: "\(instRes.artifactPath)/nova-app.rc"))
  }
}
