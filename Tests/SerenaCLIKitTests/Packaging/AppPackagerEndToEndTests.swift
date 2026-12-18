import SerenaCore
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

@safe
private enum PackagerTestSupport {
  static func makeTempWorkspace(prefix: String) throws -> String {
    let pid = CoreAtomicFileIO.currentProcessID()
    let suffix = UInt32.random(in: 100_000...999_999)
    let dir = PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "serena-pkg-test-\(prefix)-\(pid)-\(suffix)"
    )
    try Self.makeDirectory(dir)
    return dir
  }

  static func makeDirectory(_ path: String) throws {
    try PackageFileSystem.createDirectory(at: path)
  }

  static func removeTree(_ path: String) {
    try? PackageFileSystem.removeItemIfExists(at: path)
  }

  #if canImport(Subprocess)
    static func resolveCCompiler() async throws -> FilePath {
      if let clang = try? await Executable.name("clang").resolveExecutablePath(in: .inherit) {
        return clang
      }
      return try await Executable.name("cc").resolveExecutablePath(in: .inherit)
    }

    static func compileHelloBinary(in directory: String, name: String) async throws -> String {
      let compilerPath = try await Self.resolveCCompiler()
      let sourcePath = "\(directory)/\(name).c"
      let binaryPath = "\(directory)/\(name)"
      let source = """
        #include <stdio.h>
        int main(void) {
          puts("SERENA_PACKAGED_OK");
          return 0;
        }
        """
      try POSIXFileIO.writeUTF8(source, to: sourcePath)
      let build = try await Subprocess.run(
        .path(compilerPath),
        arguments: ["-O2", "-o", binaryPath, sourcePath],
        output: .discarded,
        error: .string(limit: 32_768)
      )
      #expect(build.terminationStatus.isSuccess, "cc failed: \(build.standardError)")
      return binaryPath
    }
  #endif

  static func createSampleResourceBundle(in directory: String) throws {
    let bundleDir = "\(directory)/SampleAssets.bundle"
    try Self.makeDirectory(bundleDir)
    try POSIXFileIO.writeUTF8("serena-resource-v1", to: "\(bundleDir)/data.txt")
  }

  static func writeSampleSVG(to path: String) throws {
    let svg = """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
        <rect x="4" y="4" width="56" height="56" rx="14" fill="#0F172A"/>
        <circle cx="32" cy="32" r="16" fill="#38BDF8"/>
      </svg>
      """
    try POSIXFileIO.writeUTF8(svg, to: path)
  }

  static func trimOutput(_ text: String) -> String {
    String(text.drop { $0 == " " || $0 == "\n" || $0 == "\r" })
      .split(separator: "\n")
      .first
      .map(String.init) ?? ""
  }
}

@Suite("AppPackager End-to-End Host Packaging")
struct AppPackagerEndToEndTests {
  #if os(macOS)
    @Test(
      "macOS .app packaging produces signed, otool-pure, executable bundle with ICNS and resources")
    func macOSAppBundleEndToEnd() async throws {
      let root = try PackagerTestSupport.makeTempWorkspace(prefix: "macos-app")
      defer { PackagerTestSupport.removeTree(root) }
      let binDir = "\(root)/build"
      let outDir = "\(root)/dist"
      try PackagerTestSupport.makeDirectory(binDir)
      let prebuilt = try await PackagerTestSupport.compileHelloBinary(in: binDir, name: "demo-cli")
      try PackagerTestSupport.createSampleResourceBundle(in: binDir)
      let svgPath = "\(root)/icon.svg"
      try PackagerTestSupport.writeSampleSVG(to: svgPath)

      let options = PackageOptions(
        product: "demo-cli",
        format: .app,
        outputDirectory: outDir,
        prebuiltBinaryPath: prebuilt,
        bundleIdentifier: "dev.serena.democli",
        displayName: "DemoApp",
        version: "1.0.0",
        buildNumber: "10",
        iconPath: svgPath,
        strip: true,
        sign: .adHoc,
        verify: true
      )
      let result = try await AppPackager.package(options)

      #expect(result.productName == "demo-cli")
      #expect(result.format == .app)
      #expect(result.artifactPath == "\(outDir)/DemoApp.app")
      #expect(result.binarySizeBytes > 0)
      #expect(result.copiedResourceBundles == ["SampleAssets.bundle"])
      #expect(result.embeddedLibraries.isEmpty)
      #expect(result.auditReport?.isPure == true)
      #expect(result.signed)
      #expect(result.verified)

      let appPath = result.artifactPath
      let plistText = try POSIXFileIO.readUTF8(at: "\(appPath)/Contents/Info.plist")
      #expect(plistText.contains("<string>demo-cli</string>"))
      #expect(plistText.contains("<string>dev.serena.democli</string>"))
      #expect(plistText.contains("<string>27.0</string>"))
      #expect(
        try POSIXFileIO.readBytes(at: "\(appPath)/Contents/PkgInfo")
          == PackageArtifacts.pkgInfoBytes)

      let icnsBytes = try POSIXFileIO.readBytes(at: "\(appPath)/Contents/Resources/AppIcon.icns")
      #expect(PackageIconSynthesizer.isValidICNS(icnsBytes))
      let copiedAsset = try POSIXFileIO.readUTF8(
        at: "\(appPath)/Contents/Resources/SampleAssets.bundle/data.txt"
      )
      #expect(copiedAsset == "serena-resource-v1")

      let verifySign = try await Subprocess.run(
        .name("codesign"),
        arguments: ["--verify", "--deep", "--strict", appPath],
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(verifySign.terminationStatus.isSuccess)

      let runRelocated = try await Subprocess.run(
        .path(FilePath("\(appPath)/Contents/MacOS/demo-cli")),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(runRelocated.terminationStatus.isSuccess)
      #expect(PackagerTestSupport.trimOutput(runRelocated.standardOutput) == "SERENA_PACKAGED_OK")
    }

    @Test("macOS .app embeds custom third-party dylib into Contents/Frameworks and rewrites @rpath")
    func macOSEmbedsExternalDylib() async throws {
      let root = try PackagerTestSupport.makeTempWorkspace(prefix: "macos-dylib")
      defer { PackagerTestSupport.removeTree(root) }
      let extDir = "\(root)/ext"
      let binDir = "\(root)/build"
      let outDir = "\(root)/dist"
      try PackagerTestSupport.makeDirectory(extDir)
      try PackagerTestSupport.makeDirectory(binDir)

      let compiler = try await PackagerTestSupport.resolveCCompiler()
      let libC = "\(extDir)/helper.c"
      let dylibPath = "\(extDir)/libserenahelper.dylib"
      try POSIXFileIO.writeUTF8("int serena_magic(void) { return 42; }\n", to: libC)
      let buildLib = try await Subprocess.run(
        .path(compiler),
        arguments: ["-dynamiclib", "-install_name", dylibPath, "-o", dylibPath, libC],
        output: .discarded,
        error: .string(limit: 16_384)
      )
      #expect(buildLib.terminationStatus.isSuccess)

      let mainC = "\(binDir)/main.c"
      let binPath = "\(binDir)/dylib-app"
      try POSIXFileIO.writeUTF8(
        """
        #include <stdio.h>
        extern int serena_magic(void);
        int main(void) { printf("MAGIC_%d\\n", serena_magic()); return 0; }
        """,
        to: mainC
      )
      let buildApp = try await Subprocess.run(
        .path(compiler),
        arguments: ["-O2", mainC, dylibPath, "-o", binPath],
        output: .discarded,
        error: .string(limit: 16_384)
      )
      #expect(buildApp.terminationStatus.isSuccess)

      let options = PackageOptions(
        product: "dylib-app",
        format: .app,
        outputDirectory: outDir,
        prebuiltBinaryPath: binPath,
        displayName: "DylibApp",
        strip: true,
        sign: .adHoc,
        verify: true
      )
      let result = try await AppPackager.package(options)
      #expect(result.embeddedLibraries == ["libserenahelper.dylib"])
      #expect(result.auditReport?.isPure == true)
      #expect(result.signed)
      #expect(result.verified)

      // Delete original external dylib to prove the .app is genuinely self-contained.
      POSIXFileIO.removeIfExists(at: dylibPath)
      let runPackaged = try await Subprocess.run(
        .path(FilePath("\(result.artifactPath)/Contents/MacOS/dylib-app")),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(runPackaged.terminationStatus.isSuccess)
      #expect(PackagerTestSupport.trimOutput(runPackaged.standardOutput) == "MAGIC_42")
    }
  #endif

  #if !os(Windows) && canImport(Subprocess)
    @Test(
      "Linux AppDir .tar.gz staging packages AppRun, .desktop, 256x256 PNG, and executes relocated"
    )
    func tarballAppDirEndToEnd() async throws {
      let root = try PackagerTestSupport.makeTempWorkspace(prefix: "tarball")
      defer { PackagerTestSupport.removeTree(root) }
      let binDir = "\(root)/build"
      let outDir = "\(root)/dist"
      let extractDir = "\(root)/relocated"
      try PackagerTestSupport.makeDirectory(binDir)
      try PackagerTestSupport.makeDirectory(extractDir)

      let prebuilt = try await PackagerTestSupport.compileHelloBinary(
        in: binDir, name: "demo-linux"
      )
      try PackagerTestSupport.createSampleResourceBundle(in: binDir)

      let options = PackageOptions(
        product: "demo-linux",
        format: .tarball,
        outputDirectory: outDir,
        prebuiltBinaryPath: prebuilt,
        bundleIdentifier: "dev.serena.demolinux",
        displayName: "DemoLinux",
        strip: true,
        verify: true
      )
      let result = try await AppPackager.package(options)
      #expect(result.format == .tarball)
      #expect(result.verified)
      #expect(result.copiedResourceBundles == ["SampleAssets.bundle"])
      #expect(POSIXFileIO.fileExists(at: result.artifactPath))
      #if os(Linux)
        #expect(result.auditReport?.isPure == true)
      #endif

      let extract = try await Subprocess.run(
        .name("tar"),
        arguments: ["-xzf", result.artifactPath, "-C", extractDir],
        output: .discarded,
        error: .string(limit: 16_384)
      )
      #expect(extract.terminationStatus.isSuccess)

      let appDir = "\(extractDir)/DemoLinux.AppDir"
      let appRunPath = "\(appDir)/AppRun"
      #expect(POSIXFileIO.isExecutableFile(at: appRunPath))
      let desktopText = try POSIXFileIO.readUTF8(at: "\(appDir)/dev.serena.demolinux.desktop")
      #expect(desktopText.contains("Name=DemoLinux"))
      #expect(desktopText.contains("Exec=demo-linux"))

      let pngBytes = try POSIXFileIO.readBytes(at: "\(appDir)/dev.serena.demolinux.png")
      let decodedPNG = try PNGCodec.decode(pngBytes)
      #expect(decodedPNG.width == 256)
      #expect(decodedPNG.height == 256)

      let copiedAsset = try POSIXFileIO.readUTF8(
        at: "\(appDir)/usr/bin/SampleAssets.bundle/data.txt"
      )
      #expect(copiedAsset == "serena-resource-v1")

      let runAppRun = try await Subprocess.run(
        .path(FilePath(appRunPath)),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(runAppRun.terminationStatus.isSuccess)
      #expect(PackagerTestSupport.trimOutput(runAppRun.standardOutput) == "SERENA_PACKAGED_OK")
    }
  #endif

  @Test("Windows portable-win staging works on any host with HiDPI manifest and resource bundles")
  func windowsPortableStagingCrossHost() async throws {
    let root = try PackagerTestSupport.makeTempWorkspace(prefix: "win-portable")
    defer { PackagerTestSupport.removeTree(root) }
    let binDir = "\(root)/build"
    let outDir = "\(root)/dist"
    try PackagerTestSupport.makeDirectory(binDir)
    let fakeExe = "\(binDir)/demo-win.exe"
    try await PackagingTestSupport.writeWindowsExecutable(at: fakeExe)
    try PackagerTestSupport.createSampleResourceBundle(in: binDir)

    let options = PackageOptions(
      product: "demo-win",
      format: .portableWin,
      outputDirectory: outDir,
      prebuiltBinaryPath: fakeExe,
      bundleIdentifier: "dev.serena.demowin",
      displayName: "DemoWin",
      version: "0.3.1",
      strip: false,
      sign: .none,
      verify: false
    )
    let result = try await AppPackager.package(options)
    #expect(result.format == .portableWin)
    #expect(result.artifactPath == "\(outDir)/DemoWin-windows-\(WindowsPackager.windowsArchLabel)")
    #expect(result.binarySizeBytes == PackageFileSystem.fileSize(at: fakeExe))
    #expect(result.copiedResourceBundles == ["SampleAssets.bundle"])
    #expect(!result.signed)
    #expect(!result.verified)

    let stagedExe = "\(result.artifactPath)/demo-win.exe"
    let manifestPath = "\(stagedExe).manifest"
    let original = try POSIXFileIO.readBytes(at: fakeExe)
    #expect(try POSIXFileIO.readBytes(at: stagedExe) == original)
    #if os(Windows)
      #expect(result.embeddedLibraries.contains("swiftDispatch.dll"))
      #expect(result.embeddedLibraries.contains("dispatch.dll"))
      #expect(!result.embeddedLibraries.contains("Foundation.dll"))
    #endif
    let manifest = try POSIXFileIO.readUTF8(at: manifestPath)
    #expect(manifest.contains("PerMonitorV2"))
    #expect(manifest.contains("UTF-8"))
    #expect(manifest.contains("longPathAware"))
    #expect(manifest.contains("version=\"0.3.1.0\""))

    let copiedAsset = try POSIXFileIO.readUTF8(
      at: "\(result.artifactPath)/SampleAssets.bundle/data.txt"
    )
    #expect(copiedAsset == "serena-resource-v1")
  }

  #if os(Windows) || canImport(Subprocess)
    @Test("Single-binary format stages, strips, verifies, and executes cleanly")
    func singleBinaryEndToEnd() async throws {
      let root = try PackagerTestSupport.makeTempWorkspace(prefix: "single-bin")
      defer { PackagerTestSupport.removeTree(root) }
      let binDir = "\(root)/build"
      let outDir = "\(root)/dist"
      try PackagerTestSupport.makeDirectory(binDir)

      #if os(Windows)
        let prebuilt = "\(binDir)/solo-app.exe"
        try POSIXFileIO.writeBytes([0x4D, 0x5A, 0x90, 0x00], to: prebuilt)
        let options = PackageOptions(
          product: "solo-app", format: .singleBinary, outputDirectory: outDir,
          prebuiltBinaryPath: prebuilt, strip: false, sign: .none, verify: true
        )
        let result = try await AppPackager.package(options)
        #expect(result.format == .singleBinary && result.verified)
        #expect(POSIXFileIO.isExecutableFile(at: result.artifactPath))
        #expect(try POSIXFileIO.readBytes(at: result.artifactPath) == [0x4D, 0x5A, 0x90, 0x00])
      #else
        let prebuilt = try await PackagerTestSupport.compileHelloBinary(
          in: binDir, name: "solo-app"
        )
        let options = PackageOptions(
          product: "solo-app", format: .singleBinary, outputDirectory: outDir,
          prebuiltBinaryPath: prebuilt, strip: true, verify: true
        )
        let result = try await AppPackager.package(options)
        #expect(result.format == .singleBinary && result.verified)
        #expect(result.auditReport?.isPure == true)
        #expect(POSIXFileIO.isExecutableFile(at: result.artifactPath))

        let run = try await Subprocess.run(
          .path(FilePath(result.artifactPath)),
          output: .string(limit: 8_192), error: .string(limit: 8_192)
        )
        #expect(run.terminationStatus.isSuccess)
        #expect(PackagerTestSupport.trimOutput(run.standardOutput) == "SERENA_PACKAGED_OK")
      #endif
    }
  #endif

  #if canImport(Subprocess)
    @Test("AppImage format reports clean toolNotFound when appimagetool is unavailable")
    func appImageMissingToolError() async throws {
      let hasTool =
        (try? await Executable.name("appimagetool").resolveExecutablePath(in: .inherit)) != nil
      guard !hasTool else { return }

      let root = try PackagerTestSupport.makeTempWorkspace(prefix: "appimage-missing")
      defer { PackagerTestSupport.removeTree(root) }
      let binDir = "\(root)/build"
      let outDir = "\(root)/dist"
      try PackagerTestSupport.makeDirectory(binDir)
      let fakeBin = "\(binDir)/demo-img"
      try POSIXFileIO.writeBytes([0x7F, 0x45, 0x4C, 0x46], to: fakeBin)

      let options = PackageOptions(
        product: "demo-img", format: .appImage, outputDirectory: outDir,
        prebuiltBinaryPath: fakeBin, strip: false, verify: false
      )
      await #expect(throws: PackageError.toolNotFound("appimagetool")) {
        _ = try await AppPackager.package(options)
      }
    }
  #endif
}
