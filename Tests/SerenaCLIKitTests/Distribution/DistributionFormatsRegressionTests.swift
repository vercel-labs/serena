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

private enum Phase44RegSupport {
  static func makeTempDir(prefix: String) throws -> String {
    let token = UInt32.random(in: 100_000...999_999)
    let name = "serena-p44r-\(prefix)-\(CoreAtomicFileIO.currentProcessID())-\(token)"
    let dir = PackageFileSystem.joinPath(POSIXFileIO.temporaryDirectory, name)
    try PackageFileSystem.createDirectory(at: dir)
    return dir
  }

  static func removeTree(_ path: String) {
    try? PackageFileSystem.removeItemIfExists(at: path)
  }

  static func appendUInt16LE(_ v: UInt16, to out: inout [UInt8]) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
  }

  static func appendUInt32LE(_ v: UInt32, to out: inout [UInt8]) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 24) & 0xFF))
  }
}

@Suite("Archives, property lists and macOS packaging")
struct ArchiveAndMacRegressionTests {
  @Test("B1: ustar/ar overflow limits, '/' in ar names, padding, MD5, ustar split & multi-block gz")
  func pureArchiveLimitsPaddingLongPathsAndGzip() async throws {
    try PureArchiveEncoder.validateUstarLimits(size: (1 << 33) - 1, mtime: (1 << 33) - 1)
    #expect(throws: PackageError.self) {
      try PureArchiveEncoder.validateUstarLimits(size: 1 << 33, mtime: 0)
    }
    #expect(throws: PackageError.self) {
      try PureArchiveEncoder.validateUstarLimits(size: 0, mtime: 1 << 33)
    }

    for badName in ["a/b", "/", "//"] {
      #expect(throws: PackageError.self) {
        _ = try PureArchiveEncoder.encodeAR([PureARMember(name: badName, data: [1])])
      }
    }
    #expect(throws: PackageError.self) {
      _ = try PureArchiveEncoder.encodeAR([
        PureARMember(name: "ok", data: [1], mtime: 1_000_000_000_000)
      ])
    }
    #expect(throws: PackageError.self) {
      _ = try PureArchiveEncoder.encodeAR([
        PureARMember(name: "ok", data: [1], mode: 0o100_000_000)
      ])
    }

    let oddAR = try PureArchiveEncoder.encodeAR([
      PureARMember(name: "odd", data: [0x41, 0x42, 0x43])
    ])
    #expect(oddAR.count == 8 + 60 + 3 + 1 && oddAR.last == 0x0A)
    let evenAR = try PureArchiveEncoder.encodeAR([PureARMember(name: "even", data: [0x41, 0x42])])
    #expect(evenAR.count == 8 + 60 + 2)

    let msgDigest = PureArchiveEncoder.md5Hex(Array("message digest".utf8))
    #expect(msgDigest == "f96b697d7cb7938d525a2f31aaf161d0")

    let prefixDir = String(repeating: "a/", count: 60)
    let longPath = "\(prefixDir)file.txt"
    #expect(longPath.utf8.count > 100 && longPath.utf8.count <= 255)
    let longTar = try PureArchiveEncoder.encodeTar([PureTarEntry(path: longPath, data: [7])])
    #expect(longTar.count == 512 + 512 + 1_024)

    #expect(throws: PackageError.self) {
      let over255 = String(repeating: "d/", count: 130) + "f"
      _ = try PureArchiveEncoder.encodeTar([PureTarEntry(path: over255, data: [1])])
    }
    #expect(throws: PackageError.self) {
      let unsplittable = String(repeating: "x", count: 101)
      _ = try PureArchiveEncoder.encodeTar([PureTarEntry(path: unsplittable, data: [1])])
    }

    let emptyGz = PureArchiveEncoder.encodeGzip([])
    #expect(emptyGz.count == 10 + 2 + 8 && Array(emptyGz[10..<12]) == [0x03, 0x00])

    #if !os(Windows) && canImport(Subprocess)
      let root = try Phase44RegSupport.makeTempDir(prefix: "gz")
      defer { Phase44RegSupport.removeTree(root) }
      var big = [UInt8](repeating: 0, count: 140_000)
      for i in 0..<big.count { big[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
      let rawPath = PackageFileSystem.joinPath(root, "big.bin")
      let gzPath = "\(rawPath).gz"
      let compressedBig = PureArchiveEncoder.encodeGzip(big)
      #expect(compressedBig.count < big.count / 2)
      try POSIXFileIO.writeBytes(compressedBig, to: gzPath)
      let res = try await Subprocess.run(
        .name("gzip"), arguments: ["-d", "-f", gzPath],
        output: .discarded, error: .string(limit: 4_096)
      )
      #expect(res.terminationStatus.isSuccess)
      #expect(try POSIXFileIO.readBytes(at: rawPath) == big)
    #endif
  }

  @Test("B2: PureArchiveEncoder rejects duplicate tar/ar paths, absolute paths, and file/")
  func pureArchiveDuplicateAndInvalidPaths() {
    let badTarSets: [[PureTarEntry]] = [
      [PureTarEntry(path: "./a", data: [1]), PureTarEntry(path: "./a", data: [2])],
      [PureTarEntry(path: "./a", data: [1]), PureTarEntry(path: "a", data: [2])],
      [PureTarEntry(path: "/etc/passwd", data: [1])],
      [PureTarEntry(path: "file/", data: [1], isDirectory: false)],
    ]
    for entries in badTarSets {
      #expect(throws: PackageError.self) { _ = try PureArchiveEncoder.encodeTar(entries) }
    }
    #expect(throws: PackageError.self) {
      _ = try PureArchiveEncoder.encodeAR([
        PureARMember(name: "dup", data: [1]), PureARMember(name: "dup", data: [2]),
      ])
    }
  }

  @Test("B3: XMLPlistParser CDATA, inline comments, BOM, DTD subsets, bad tags & sandbox checks")
  func xmlPlistParserHardeningAndSandbox() throws {
    let base = PackageArtifacts.renderInfoPlist(
      executable: "app", bundleIdentifier: "dev.serena.app",
      displayName: "App", version: "1.0.0", buildNumber: "1"
    )
    let bomOverride =
      "\u{FEFF}<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
      + "<!-- top comment --><plist version=\"1.0\"><dict>"
      + "<key>CdataKey</key><string>pre<![CDATA[a < b & c]]>post<!-- inline --></string>"
      + "<key>Nested</key><dict><key>Items</key><array><integer>7</integer></array></dict>"
      + "</dict></plist>"
    let merged = try PackageArtifacts.mergeInfoPlist(base, withOverrideXML: bomOverride)
    #expect(merged.contains("<string>prea &lt; b &amp; cpost</string>"))
    #expect(merged.contains("<key>Nested</key>") && merged.contains("<integer>7</integer>"))

    for malformed in [
      "<plist version=\"1.0\"><dict <key>evil</key>></dict></plist>",
      "<!DOCTYPE plist [ <!ELEMENT plist ANY> ]><plist version=\"1.0\"><dict/></plist>",
      "<!-- unclosed comment <plist version=\"1.0\"><dict/></plist>",
      "<plist version=\"1.0\"><dict><key>K</key><string>&#1;</string></dict></plist>",
      "<plist version=\"1.0\"><dict><key>K</key><string>&#x08;</string></dict></plist>",
      "<plist version=\"1.0\"><dict><key>K</key><string>&#xFFFF;</string></dict></plist>",
    ] {
      #expect(throws: PackageError.self) {
        _ = try PackageArtifacts.mergeInfoPlist(base, withOverrideXML: malformed)
      }
    }

    let sbKey = "com.apple.security.app-sandbox"
    let nonSandboxCases = [
      "<plist version=\"1.0\"><dict><!--<key>\(sbKey)</key><true/>--></dict></plist>",
      "<plist version=\"1.0\"><dict><key>\(sbKey)</key><false/></dict></plist>",
      "<plist version=\"1.0\"><dict><key>\(sbKey)</key><string>true</string></dict></plist>",
      "<plist version=\"1.0\"><dict><key>N</key><dict><key>\(sbKey)</key>"
        + "<true/></dict></dict></plist>",
    ]
    for xml in nonSandboxCases {
      #expect(!(try PackageArtifacts.entitlementsContainAppSandbox(xml)))
    }
  }

  @Test("B4 & B5: lipo prefix spoofing, .pkg notarization validation, actool partial merge & .pkg")
  func lipoSpoofingPkgNotarizationAndActoolMerge() async throws {
    let spoofedThin = "Non-fat file: /tmp/files are: x86_64 arm64 /thin is architecture: arm64\n"
    #expect(MacOSPackager.parseLipoInfoArchitectures(spoofedThin) == ["arm64"])
    #expect(throws: PackageError.self) {
      try MacOSPackager.verifyUniversalArchitectures(lipoOutput: spoofedThin, binaryPath: "thin")
    }
    let fatWeirdPath =
      "Architectures in the fat file: /tmp/a is architecture: arm64/lib.dylib are: x86_64 arm64\n"
    #expect(MacOSPackager.parseLipoInfoArchitectures(fatWeirdPath) == ["x86_64", "arm64"])
    try MacOSPackager.verifyUniversalArchitectures(
      lipoOutput: fatWeirdPath, binaryPath: "lib.dylib")

    #if os(macOS)
      let missingInstSign = PackageOptions(
        product: "demo", format: .pkg, prebuiltBinaryPath: "/nonexistent",
        sign: .identity("Developer ID Application: Acme"), notarizeProfile: "prof"
      )
      await #expect(throws: PackageError.self) {
        _ = try await AppPackager.package(missingInstSign)
      }
      let missingAppSign = PackageOptions(
        product: "demo", format: .pkg, prebuiltBinaryPath: "/nonexistent",
        installerSignIdentity: "Developer ID Installer: Acme", sign: .adHoc,
        notarizeProfile: "prof"
      )
      await #expect(throws: PackageError.self) { _ = try await AppPackager.package(missingAppSign) }
    #endif

    let root = try Phase44RegSupport.makeTempDir(prefix: "actool-pkg")
    defer { Phase44RegSupport.removeTree(root) }
    let infoPath = PackageFileSystem.joinPath(root, "Info.plist")
    let partialPath = PackageFileSystem.joinPath(root, "partial.plist")
    try POSIXFileIO.writeUTF8(
      PackageArtifacts.renderInfoPlist(
        executable: "real-bin", bundleIdentifier: "com.acme.real",
        displayName: "Real", version: "1.0.0", buildNumber: "1"
      ),
      to: infoPath
    )
    let partialXML = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0"><dict>
        <key>CFBundleIconName</key><string>AppIcon</string>
        <key>CFBundleExecutable</key><string>hijack</string>
      </dict></plist>
      """
    try POSIXFileIO.writeUTF8(partialXML, to: partialPath)
    try MacOSPackager.mergeActoolPartialPlist(at: partialPath, intoInfoPlistAt: infoPath)
    let mergedInfo = try POSIXFileIO.readUTF8(at: infoPath)
    #expect(mergedInfo.contains("<key>CFBundleIconName</key>"))
    #expect(mergedInfo.contains("<string>real-bin</string>") && !mergedInfo.contains("hijack"))

    #if os(macOS)
      if await PackageCommandRunner.isAvailable("pkgbuild"),
        await PackageCommandRunner.isAvailable("productbuild")
      {
        let src = PackageFileSystem.joinPath(root, "pkgmain.c")
        let bin = PackageFileSystem.joinPath(root, "pkg-demo")
        let out = PackageFileSystem.joinPath(root, "out")
        try POSIXFileIO.writeUTF8("int main(void) { return 0; }\n", to: src)
        let cc = try await Subprocess.run(
          .name("cc"), arguments: ["-O2", "-o", bin, src],
          output: .discarded, error: .string(limit: 4_096)
        )
        #expect(cc.terminationStatus.isSuccess)
        let pkgRes = try await AppPackager.package(
          PackageOptions(
            product: "pkg-demo", format: .pkg, outputDirectory: out, prebuiltBinaryPath: bin,
            displayName: "PkgDemo", sign: .adHoc, verify: true
          )
        )
        #expect(pkgRes.format == .pkg && pkgRes.artifactPath.hasSuffix("PkgDemo.pkg"))
        #expect(!pkgRes.signed && PackageFileSystem.fileSize(at: pkgRes.artifactPath) > 0)
      }
    #endif
  }
}

@Suite("Linux and Windows distribution and plugin routing")
struct DistributionPluginRegressionTests {
  @Test("B6, B7 & B8: RPM/Flatpak quoting, RPATH, bundled libs/resources & Debian version/desc")
  func linuxQuotingRPathLibsAndDebianControl() throws {
    #expect(LinuxPackager.linuxRuntimeRPath(for: .tarball, productName: "app") == "$ORIGIN/../lib")
    #expect(LinuxPackager.linuxRuntimeRPath(for: .appImage, productName: "app") == "$ORIGIN/../lib")
    #expect(
      LinuxPackager.linuxRuntimeRPath(for: .deb, productName: "app") == "$ORIGIN/../lib/app"
    )
    #expect(
      LinuxPackager.linuxRuntimeRPath(for: .flatpak, productName: "app") == "$ORIGIN/../lib/app"
    )
    #expect(
      LinuxPackager.linuxRuntimeRPath(for: .rpm, productName: "app")
        == "$ORIGIN/../lib/app:$ORIGIN/../lib64/app"
    )

    let evilName = "Nova App;id$(whoami)'x"
    let evilBundle = "My \"Assets\" '1'.resources"
    let spec = PackageArtifacts.renderRPMSpec(
      productName: evilName, displayName: "Nova", bundleIdentifier: "com.acme.nova",
      version: "1.0.0", release: "7", hasScalableSVG: false,
      resourceBundleNames: [evilBundle], bundledLibraryNames: ["libswiftCore.so"]
    )
    #expect(spec.contains("Name:           Nova-App-id-whoami-x"))
    #expect(spec.contains("'Nova App;id$(whoami)'\\''x'"))
    #expect(spec.contains("'My \"Assets\" '\\''1'\\''.resources'"))
    #expect(spec.contains("'libswiftCore.so'"))
    #expect(spec.contains("\"%{_bindir}/Nova App;id$(whoami)'x\""))
    #expect(spec.contains("\"%{_libdir}/Nova App;id$(whoami)'x\""))

    let fpText = PackageArtifacts.renderFlatpakManifest(
      bundleIdentifier: "com.acme.nova", productName: evilName,
      resourceBundleNames: [evilBundle], bundledLibraryNames: ["libswiftCore.so"]
    )
    #expect(!fpText.contains("\\/app\\/bin"))
    let fpJSON = try JSONValue.parse(fpText)
    let cmds =
      fpJSON["modules"]?.arrayValue?.first?["build-commands"]?.arrayValue?.compactMap(\.stringValue)
      ?? []
    #expect(cmds.contains { $0.contains("'Nova App;id$(whoami)'\\''x'") })
    #expect(cmds.contains { $0.contains("'My \"Assets\" '\\''1'\\''.resources'") })
    #expect(cmds.contains { $0.contains("'libswiftCore.so'") })

    #expect(PackageArtifacts.sanitizeDebianVersion("beta1") == "0~beta1")
    #expect(PackageArtifacts.sanitizeDebianVersion("1.0 bad version") == "1.0.bad.version")
    let ctrl = PackageArtifacts.renderDebianControl(
      packageName: "nova", version: "beta1", architecture: "amd64", installedSizeKiB: 4,
      summary: "Summary", description: "Line 1\n   \nLine 2"
    )
    #expect(ctrl.contains("Version: 0~beta1"))
    #expect(ctrl.contains("Description: Summary\n Line 1\n .\n Line 2\n"))

    let debPath = AppPackager.resolveArtifactPath(
      format: .deb, outputDirectory: "out", productName: "nova",
      displayName: "Nova", version: "beta1", buildNumber: "7"
    )
    #expect(debPath.hasSuffix("nova_0~beta1_\(LinuxPackager.debianArchLabel).deb"))
    let rpmPath = AppPackager.resolveArtifactPath(
      format: .rpm, outputDirectory: "out", productName: "nova",
      displayName: "Nova", version: "1.2.0", buildNumber: "7"
    )
    #expect(rpmPath.hasSuffix("nova-1.2.0-7.\(LinuxPackager.rpmArchLabel).rpm"))
  }

  @Test("B9: ICO directory rejects overlapping/duplicate entry offsets DoS without allocating")
  func icoOverlapAmplificationDoSGuard() {
    var crafted: [UInt8] = []
    Phase44RegSupport.appendUInt16LE(0, to: &crafted)
    Phase44RegSupport.appendUInt16LE(1, to: &crafted)
    Phase44RegSupport.appendUInt16LE(2, to: &crafted)
    let dataOffset = UInt32(6 + 2 * 16)
    for _ in 0..<2 {
      crafted.append(contentsOf: [16, 16, 0, 0])
      Phase44RegSupport.appendUInt16LE(1, to: &crafted)
      Phase44RegSupport.appendUInt16LE(32, to: &crafted)
      Phase44RegSupport.appendUInt32LE(16, to: &crafted)
      Phase44RegSupport.appendUInt32LE(dataOffset, to: &crafted)
    }
    crafted.append(contentsOf: [UInt8](repeating: 0xAA, count: 16))
    #expect(!PackageIconSynthesizer.isValidICO(crafted))
    #expect(PackageIconSynthesizer.extractICOEntries(crafted) == nil)

    // Partial overlap where sum <= payloadRegion (2 entries of 12B inside 24B, overlapping 4B).
    var partial: [UInt8] = []
    Phase44RegSupport.appendUInt16LE(0, to: &partial)
    Phase44RegSupport.appendUInt16LE(1, to: &partial)
    Phase44RegSupport.appendUInt16LE(2, to: &partial)
    for off in [dataOffset, dataOffset + 8] {
      partial.append(contentsOf: [16, 16, 0, 0])
      Phase44RegSupport.appendUInt16LE(1, to: &partial)
      Phase44RegSupport.appendUInt16LE(32, to: &partial)
      Phase44RegSupport.appendUInt32LE(12, to: &partial)
      Phase44RegSupport.appendUInt32LE(off, to: &partial)
    }
    partial.append(contentsOf: [UInt8](repeating: 0xBB, count: 24))
    #expect(!PackageIconSynthesizer.isValidICO(partial))
    #expect(PackageIconSynthesizer.extractICOEntries(partial) == nil)
  }

  @Test("B10 & B11: Inno Setup vs quoted escaping, NSIS DLL/bundles, MSIX & sign validation")
  func windowsInnoNSISMSIXAndSignValidation() throws {
    let iss = PackageArtifacts.renderInnoSetupScript(
      productName: "nova", displayName: "Nova \"Pro\" {1}", executableFileName: "nova.exe",
      bundleIdentifier: "com.acme.nova", version: "1.0.0", iconFileName: "nova.ico",
      resourceBundleNames: ["NovaAssets.resources"]
    )
    #expect(iss.contains("AppName=Nova \"Pro\" {{1}\n"))
    #expect(iss.contains("Description: \"Launch Nova \"\"Pro\"\" {{1}\""))
    #expect(iss.contains("Source: \"NovaAssets.resources\\*\""))

    let nsi = PackageArtifacts.renderNSISScript(
      productName: "nova", displayName: "Nova \"Pro\" $1", executableFileName: "nova.exe",
      version: "1.0.0", iconFileName: "nova.ico", resourceBundleNames: ["NovaAssets.resources"]
    )
    #expect(nsi.contains("File /nonfatal \"*.dll\""))
    #expect(nsi.contains("Delete \"$INSTDIR\\*.dll\""))
    #expect(nsi.contains("File /r \"NovaAssets.resources\\*.*\""))
    #expect(nsi.contains("RMDir /r \"$INSTDIR\\NovaAssets.resources\""))

    let appx = PackageArtifacts.renderMSIXManifest(
      bundleIdentifier: "com.acme.nova_studio", displayName: "Nova",
      executableFileName: "nova.exe", version: "1.0.0", publisher: "  \tAcme Corp  "
    )
    #expect(appx.contains("Name=\"com.acme.nova-studio\""))
    #expect(appx.contains("Publisher=\"CN=Acme Corp\""))

    for badURL in ["javascript:alert(1)", "file:///etc/passwd", "ftp://ts.example.com"] {
      #expect(throws: PackageError.self) {
        _ = try WindowsPackager.windowsSignArguments(
          certificate: "Acme", timestampURL: badURL, targetPath: "app.exe"
        )
      }
    }
    for badCert in ["", "/fd", "-bad", "bad\u{0}cert"] {
      #expect(throws: PackageError.self) {
        _ = try WindowsPackager.windowsSignArguments(certificate: badCert, targetPath: "app.exe")
      }
    }
    #expect(throws: PackageError.self) {
      _ = try WindowsPackager.windowsSignArguments(certificate: "Acme", targetPath: "bad\u{07}.exe")
    }
  }
}
