import SerenaCore
import SerenaRender
import Testing

@testable import SerenaCLIKit

#if canImport(Subprocess)
  import Subprocess
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

#if canImport(System)
  import System
#else
  import SystemPackage
#endif

@Suite("AppPackager Security & Correctness Regressions")
struct AppPackagerRegressionTests {
  // MARK: - Blockers 1, 2, 7, 10: CLI Validation, Routing & Cross-Host Guards

  @Test("Leading-dash paths, whitespace-padded names, and control chars are rejected")
  func rejectsLeadingDashPathsAndWhitespaceNames() {
    let invalidPaths: [[String]] = [
      ["--output", "-rf"],
      ["--output", " -leading"],
      ["--package-path", "--evil"],
      ["--binary", "-flag"],
      ["--icon", "bad\u{07}icon.png"],
      ["--entitlements", "bad\u{1B}file.plist"],
    ]
    for args in invalidPaths {
      #expect(throws: PackageError.self) {
        _ = try PackageOptions.parse(args)
      }
    }

    // Literal './-' paths remain valid.
    #expect(throws: Never.self) {
      let opts = try PackageOptions.parse(["--output", "./-dist", "--icon", "./-icon.png"])
      #expect(opts.outputDirectory == "./-dist")
      #expect(opts.iconPath == "./-icon.png")
    }

    let whitespaceBypass: [[String]] = [
      ["--product", " -evil"],
      ["--product", "app "],
      ["--display-name", " .hidden"],
      ["--display-name", "App\t"],
      ["--notarize-profile", " -prof"],
      ["--sign", " Developer ID"],
    ]
    for args in whitespaceBypass {
      #expect(throws: PackageError.self) {
        _ = try PackageOptions.parse(args)
      }
    }
  }

  @Test(
    "Notarize-profile rejects non-app/dmg formats and non-Linux rejects tarball without --binary")
  func hostAndNotarizeCompatibilityGuards() async {
    let badNotarize = PackageOptions(
      product: "demo",
      format: .singleBinary,
      prebuiltBinaryPath: "/tmp/nonexistent-bin",
      sign: .identity("Developer ID Application: Test"),
      notarizeProfile: "test-profile"
    )
    await #expect(throws: PackageError.self) {
      _ = try await AppPackager.package(badNotarize)
    }

    #if !os(Linux)
      let crossTarball = PackageOptions(
        product: "demo",
        format: .tarball,
        packagePath: "."
      )
      await #expect(
        throws: PackageError.unsupportedFormatForHost(format: .tarball, host: AppPackager.hostName)
      ) {
        _ = try await AppPackager.package(crossTarball)
      }
    #endif
  }

  // MARK: - Blocker 3: FreeDesktop Two-Pass Escaping, XML Illegal Chars & Windows Version Clamp

  @Test("FreeDesktop .desktop two-pass escaping, XML 0xFFFE/0xFFFF stripping, and version clamping")
  func artifactEscapingAndVersionClamping() {
    let desktop = PackageArtifacts.renderDesktopEntry(
      displayName: "Serena\\Lab",
      executableName: "my%app$1\"2`3\\4=5",
      iconName: "dev.serena.lab",
      bundleIdentifier: "dev.serena.lab"
    )
    #expect(desktop.contains("Name=Serena\\\\Lab"))
    #expect(desktop.contains("Exec=\"my%%app\\\\$1\\\\\"2\\\\`3\\\\\\\\4=5\""))

    let eqOnly = PackageArtifacts.renderDesktopEntry(
      displayName: "Eq",
      executableName: "a=b",
      iconName: "id",
      bundleIdentifier: "dev.serena.eq"
    )
    #expect(eqOnly.contains("Exec=\"a=b\""))

    let rawWithIllegalXML = "Good\u{FFFE}Text\u{FFFF}!"
    let escaped = PackageArtifacts.escapeXML(rawWithIllegalXML)
    #expect(escaped == "GoodText!")

    let manifest = PackageArtifacts.renderWindowsManifest(
      displayName: "App\u{FFFE}",
      version: "20261207.99999.3.1",
      bundleIdentifier: "dev.serena.clamp"
    )
    #expect(manifest.contains("version=\"65535.65535.3.1\""))
    #expect(manifest.contains("<description>App</description>"))
  }

  // MARK: - Blocker 11: Huge Aspect-Ratio Resample & Degenerate .icns

  @Test("16384x1 icon resamples cleanly without OOM and degenerate .icns containers are rejected")
  func extremeAspectResampleAndDegenerateICNS() throws {
    let wide = RGBA8Framebuffer(
      width: 16_384, height: 1, clear: RGBA8Pixel(r: 64, g: 128, b: 255, a: 255))
    let resampled = PackageIconSynthesizer.resample(wide, toSquare: 128)
    #expect(resampled.width == 128)
    #expect(resampled.height == 128)
    #expect(resampled.pixel(x: 64, y: 0).a == 0)
    #expect(resampled.pixel(x: 64, y: 63).a == 255)
    #expect(resampled.pixel(x: 64, y: 63).b > 240)

    let rect = RGBA8Framebuffer(
      width: 128, height: 32, clear: RGBA8Pixel(r: 200, g: 50, b: 50, a: 255))
    let fitRect = PackageIconSynthesizer.resample(rect, toSquare: 64)
    #expect(fitRect.width == 64)
    #expect(fitRect.pixel(x: 32, y: 0).a == 0)
    #expect(fitRect.pixel(x: 32, y: 32).r > 190)

    // Non-printable FourCC (\0\0\0\0).
    let nullTagICNS: [UInt8] = [
      0x69, 0x63, 0x6E, 0x73, 0x00, 0x00, 0x00, 0x14,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0C,
      0x01, 0x02, 0x03, 0x04,
    ]
    #expect(!PackageIconSynthesizer.isValidICNS(nullTagICNS))

    // Zero-byte chunk payload (chunk length == 8).
    let emptyChunkICNS: [UInt8] = [
      0x69, 0x63, 0x6E, 0x73, 0x00, 0x00, 0x00, 0x10,
      0x69, 0x63, 0x30, 0x37, 0x00, 0x00, 0x00, 0x08,
    ]
    #expect(!PackageIconSynthesizer.isValidICNS(emptyChunkICNS))

    // Metadata-only TOC chunk with no image chunk.
    let tocOnlyICNS: [UInt8] = [
      0x69, 0x63, 0x6E, 0x73, 0x00, 0x00, 0x00, 0x14,
      0x54, 0x4F, 0x43, 0x20, 0x00, 0x00, 0x00, 0x0C,
      0x69, 0x63, 0x30, 0x37,
    ]
    #expect(!PackageIconSynthesizer.isValidICNS(tocOnlyICNS))
  }

  // MARK: - Blocker 12: Hardened otool -L / otool -l / ldd Parsing

  @Test("otool handles parentheses in paths, universal headers, and LC_RPATH parsing")
  func hardenedOtoolParsing() {
    let otoolL = """
      /tmp/My App (Beta)/App (architecture arm64):
      \t/System/Library/Frameworks/Metal.framework/Versions/A/Metal (compatibility version 1.0.0)
      \t/Users/example/My App (Beta)/lib.dylib (compatibility version 1.0.0, current version 1.0.0)
      /tmp/My App (Beta)/App (architecture x86_64):
      \t/Users/example/My App (Beta)/lib.dylib (compatibility version 1.0.0, current version 1.0.0)
      """
    let report = DynamicDependencyAudit.parseOtoolOutput(
      otoolL, binaryPath: "/tmp/My App (Beta)/App")
    #expect(!report.isPure)
    #expect(report.externalDependencies == ["/Users/example/My App (Beta)/lib.dylib"])

    let otoolLoadCmds = """
      Load command 12
                cmd LC_LOAD_DYLIB
            cmdsize 80
               name @executable_path/../Frameworks/libFake.dylib (offset 24)
      Load command 13
                cmd LC_RPATH
            cmdsize 40
               path /usr/lib/swift (offset 12)
      Load command 14
                cmd LC_RPATH
            cmdsize 48
               path @executable_path/../Frameworks (offset 12)
      """
    let rpaths = DynamicDependencyAudit.parseOtoolRpaths(otoolLoadCmds)
    #expect(rpaths == ["/usr/lib/swift", "@executable_path/../Frameworks"])
  }

  @Test("ldd handles static-pie, empty vdso RHS, forbidden paths, libvulkan, and bundle prefix")
  func hardenedLddParsing() {
    let staticPie = DynamicDependencyAudit.parseLddOutput("\tstatic-pie linked\n")
    #expect(staticPie.isPure)

    let bundleLdd = """
      \tlinux-vdso.so.1 =>  (0x00007ffc3b3f0000)
      \tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f01)
      \tlibswiftCore.so => /home/alice/dist/App.AppDir/usr/lib/libswiftCore.so (0x00007f02)
      """
    let bundleReport = DynamicDependencyAudit.parseLddOutput(
      bundleLdd,
      bundleLibraryPrefix: "/home/alice/dist/App.AppDir/usr/lib"
    )
    #expect(bundleReport.isPure)
    #expect(
      bundleReport.bundleRelativeDependencies == [
        "/home/alice/dist/App.AppDir/usr/lib/libswiftCore.so"
      ])

    let leaky = """
      \tlibswiftCore.so => /home/alice/toolchain/libswiftCore.so (0x00007f01)
      \tlibcustom.so => /usr/local/lib/libcustom.so (0x00007f02)
      \tlibvulkan.so.1 => /lib/x86_64-linux-gnu/libvulkan.so.1 (0x00007f03)
      """
    let leakyReport = DynamicDependencyAudit.parseLddOutput(leaky)
    #expect(!leakyReport.isPure)
    #expect(leakyReport.externalDependencies.count == 3)
  }
}

@Suite("AppPackager Filesystem & Symlink Safety Regressions")
struct AppPackagerFileSystemRegressionTests {
  private static func makeTempDir(prefix: String) throws -> String {
    let dir = PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "serena-reg-\(prefix)-\(UInt32.random(in: 100_000...999_999))"
    )
    try PackageFileSystem.createDirectory(at: dir)
    return dir
  }

  @Test(
    "Directory formats reject an input binary inside the artifact before clearing it",
    arguments: [PackageFormat.app, .portableWin, .msix, .installerWin, .flatpak]
  )
  func protectsStagedBinary(format: PackageFormat) async throws {
    let root = try Self.makeTempDir(prefix: "repackage")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let options = PackageOptions(product: "Foo", format: format, outputDirectory: root)
    let context = try await AppPackager.resolveContext(for: options)
    let directory = PackageFileSystem.joinPath(context.artifactPath, "Contents/MacOS")
    try PackageFileSystem.createDirectory(at: directory)
    let binary = PackageFileSystem.joinPath(directory, "Foo")
    try PackageFileSystem.writeBytes([1, 2, 3], to: binary)
    await #expect(
      throws: PackageError.invalidPath(
        field: "artifact", path: context.artifactPath,
        reason: "overlaps packaging input '\(binary)'"
      )
    ) {
      _ = try await AppPackager.packageForFormat(
        context: context, binaryPath: binary, resourceBundles: []
      )
    }
    #expect(try PackageFileSystem.readBytes(at: binary) == [1, 2, 3])
  }

  @Test("Staging rejects overlapping resource trees but allows a similarly named sibling")
  func protectsResourceTree() async throws {
    let root = try Self.makeTempDir(prefix: "resource-tree")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let options = PackageOptions(product: "Foo", format: .portableWin, outputDirectory: root)
    let context = try await AppPackager.resolveContext(for: options)
    let directory = context.artifactPath
    let bundle = PackageFileSystem.joinPath(directory, "Data.bundle")
    try PackageFileSystem.createDirectory(at: bundle)
    let binary = directory + ".exe"
    try PackageFileSystem.writeBytes([1], to: binary)
    for resource in [bundle, directory, root] {
      #expect(throws: PackageError.self) {
        try context.clearStagingDirectory(
          at: directory, binaryPath: binary, resourceBundles: [resource])
      }
      #expect(PackageFileSystem.isDirectory(at: bundle))
    }
    try context.clearStagingDirectory(at: directory, binaryPath: binary, resourceBundles: [])
    #expect(!PackageFileSystem.fileExists(at: directory))
    #expect(try PackageFileSystem.readBytes(at: binary) == [1])
  }

  #if !os(Windows)
    @Test("Staging protects symlinks both into and out of the artifact")
    func protectsSymlinkedInputs() throws {
      let root = try Self.makeTempDir(prefix: "repackage-link")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let directory = PackageFileSystem.joinPath(root, "Foo.app")
      try PackageFileSystem.createDirectory(at: directory)
      for (source, destination) in [(directory, root), (root, directory)] {
        let binary = PackageFileSystem.joinPath(source, "Foo")
        let link = PackageFileSystem.joinPath(destination, "Link")
        try PackageFileSystem.writeBytes([1], to: binary)
        try PackageFileSystem.createSymbolicLink(at: link, destination: binary)
        #expect(throws: PackageError.self) {
          try PackageFileSystem.removeItemIfExists(at: directory, protecting: [link])
        }
        #expect(try PackageFileSystem.readBytes(at: link) == [1])
      }
      let alias = PackageFileSystem.joinPath(root, "Alias.app")
      try PackageFileSystem.createSymbolicLink(at: alias, destination: directory)
      #expect(throws: PackageError.self) {
        try PackageFileSystem.removeItemIfExists(at: alias, protecting: ["\(directory)/Foo"])
      }
      #expect(PackageFileSystem.isDirectory(at: alias))
    }
  #endif

  @Test("removeItemIfExists rejects root/dot paths; copyItem rejects same-file & descendant copies")
  func filesystemSafetyGuards() throws {
    for forbidden in ["/", "///", ".", ".."] {
      #expect(throws: PackageError.self) {
        try PackageFileSystem.removeItemIfExists(at: forbidden)
      }
    }

    let root = try Self.makeTempDir(prefix: "fs-guards")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    let file = PackageFileSystem.joinPath(root, "sample.bin")
    try PackageFileSystem.writeBytes([1, 2, 3, 4], to: file)

    #expect(throws: PackageError.self) {
      try PackageFileSystem.copyRegularFileFollowingSymlinks(from: file, to: file, overwrite: true)
    }
    // Original file must remain intact after refused self-copy.
    #expect(try PackageFileSystem.readBytes(at: file) == [1, 2, 3, 4])

    let dirA = PackageFileSystem.joinPath(root, "dirA")
    try PackageFileSystem.createDirectory(at: dirA)
    try PackageFileSystem.writeUTF8("keep", to: PackageFileSystem.joinPath(dirA, "note.txt"))
    let nestedDst = PackageFileSystem.joinPath(dirA, "sub/copy")
    #expect(throws: PackageError.self) {
      try PackageFileSystem.copyItem(from: dirA, to: nestedDst, overwrite: true)
    }

    // Missing directory propagates opendir error.
    #expect(throws: PackageError.self) {
      _ = try PackageFileSystem.contentsOfDirectory(at: "\(root)/does-not-exist")
    }
  }

  #if !os(Windows)
    @Test(
      "Symlinked --binary is dereferenced into independent regular copy without mutating source"
    )
    func symlinkedBinaryDereferencedSafely() async throws {
      let root = try Self.makeTempDir(prefix: "sym-bin")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }

      let srcDir = PackageFileSystem.joinPath(root, "src")
      let outDir = PackageFileSystem.joinPath(root, "out")
      try PackageFileSystem.createDirectory(at: srcDir)

      let realBin = PackageFileSystem.joinPath(srcDir, "real-app")
      let originalBytes: [UInt8] = [0x4D, 0x5A, 0x90, 0x00, 0xDE, 0xAD]
      try PackageFileSystem.writeBytes(originalBytes, to: realBin)

      let linkBin = PackageFileSystem.joinPath(srcDir, "link-app")
      try PackageFileSystem.createSymbolicLink(at: linkBin, destination: realBin)

      let options = PackageOptions(
        product: "link-app",
        format: .portableWin,
        outputDirectory: outDir,
        prebuiltBinaryPath: linkBin,
        strip: false,
        sign: .none,
        verify: true
      )
      let result = try await AppPackager.package(options)
      let stagedExe = PackageFileSystem.joinPath(result.artifactPath, "link-app.exe")
      #expect(try PackageFileSystem.readBytes(at: stagedExe) == originalBytes)
      #expect(try PackageFileSystem.readBytes(at: realBin) == originalBytes)

      // Verify staged artifact is a regular file, not a symlink to realBin.
      try PackageFileSystem.removeItemIfExists(at: realBin)
      #expect(try PackageFileSystem.readBytes(at: stagedExe) == originalBytes)
    }
  #endif

  #if os(macOS)
    private static func compileTransitiveDylibFixture(
      root: String
    ) async throws -> (extDir: String, leafReal: String, leafOriginalBytes: [UInt8], appBin: String)
    {
      let extDir = PackageFileSystem.joinPath(root, "ext")
      let binDir = PackageFileSystem.joinPath(root, "bin")
      try PackageFileSystem.createDirectory(at: extDir)
      try PackageFileSystem.createDirectory(at: binDir)

      let compiler = try await Executable.name("clang").resolveExecutablePath(in: .inherit)
      let leafC = PackageFileSystem.joinPath(extDir, "leaf.c")
      let leafReal = PackageFileSystem.joinPath(extDir, "libleaf_real.dylib")
      let leafLink = PackageFileSystem.joinPath(extDir, "libleaf.dylib")
      try PackageFileSystem.writeUTF8("int leaf_val(void) { return 7; }\n", to: leafC)
      let b1 = try await Subprocess.run(
        .path(compiler),
        arguments: ["-dynamiclib", "-install_name", leafLink, "-o", leafReal, leafC],
        output: .discarded,
        error: .string(limit: 16_384)
      )
      #expect(b1.terminationStatus.isSuccess)
      try PackageFileSystem.createSymbolicLink(at: leafLink, destination: leafReal)
      let leafOriginalBytes = try PackageFileSystem.readBytes(at: leafReal)

      let midC = PackageFileSystem.joinPath(extDir, "mid.c")
      let midDylib = PackageFileSystem.joinPath(extDir, "libmid.dylib")
      try PackageFileSystem.writeUTF8(
        "extern int leaf_val(void);\nint mid_val(void) { return leaf_val() * 6; }\n",
        to: midC
      )
      let b2 = try await Subprocess.run(
        .path(compiler),
        arguments: ["-dynamiclib", "-install_name", midDylib, midC, leafLink, "-o", midDylib],
        output: .discarded,
        error: .string(limit: 16_384)
      )
      #expect(b2.terminationStatus.isSuccess)

      let appC = PackageFileSystem.joinPath(binDir, "app.c")
      let appBin = PackageFileSystem.joinPath(binDir, "trans-app")
      try PackageFileSystem.writeUTF8(
        """
        #include <stdio.h>
        extern int mid_val(void);
        int main(void) { printf("TRANS_%d\\n", mid_val()); return 0; }
        """,
        to: appC
      )
      let b3 = try await Subprocess.run(
        .path(compiler),
        arguments: ["-O2", appC, midDylib, "-o", appBin],
        output: .discarded,
        error: .string(limit: 16_384)
      )
      #expect(b3.terminationStatus.isSuccess)
      return (extDir, leafReal, leafOriginalBytes, appBin)
    }

    @Test("macOS .app embeds symlinked + transitive dylibs without mutating originals")
    func macOSSymlinkAndTransitiveDylibEmbedding() async throws {
      let root = try Self.makeTempDir(prefix: "macos-trans")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }

      let outDir = PackageFileSystem.joinPath(root, "dist")
      let fixture = try await Self.compileTransitiveDylibFixture(root: root)

      let options = PackageOptions(
        product: "trans-app",
        format: .app,
        outputDirectory: outDir,
        prebuiltBinaryPath: fixture.appBin,
        displayName: "TransApp",
        strip: true,
        sign: .adHoc,
        verify: true
      )
      let result = try await AppPackager.package(options)
      #expect(result.embeddedLibraries.contains("libmid.dylib"))
      #expect(result.embeddedLibraries.contains("libleaf.dylib"))
      #expect(result.auditReport?.isPure == true)
      #expect(result.signed)
      #expect(result.verified)

      #expect(try PackageFileSystem.readBytes(at: fixture.leafReal) == fixture.leafOriginalBytes)

      try PackageFileSystem.removeItemIfExists(at: fixture.extDir)
      let run = try await Subprocess.run(
        .path(FilePath("\(result.artifactPath)/Contents/MacOS/trans-app")),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(run.terminationStatus.isSuccess)
      #expect(run.standardOutput.contains("TRANS_42"))
    }
  #endif

  @Test(
    "discoverResourceBundles ignores non-dir files/broken symlinks and preserves symlink basenames"
  )
  func resourceBundleDiscoverySkipsPoisonedEntriesAndPreservesSymlinkBasename() throws {
    let root = try Self.makeTempDir(prefix: "serena-res-discovery")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    let firstDir = PackageFileSystem.joinPath(root, "first")
    let secondDir = PackageFileSystem.joinPath(root, "second")
    let backingDir = PackageFileSystem.joinPath(root, "backing_target_dir")
    let outDir = PackageFileSystem.joinPath(root, "out")
    for dir in [firstDir, secondDir, backingDir, outDir] {
      try PackageFileSystem.createDirectory(at: dir)
    }

    // Place a regular file and a broken symlink in firstDir; neither may poison seenNames.
    try PackageFileSystem.writeUTF8(
      "not a dir", to: PackageFileSystem.joinPath(firstDir, "Alpha_Alpha.resources")
    )
    try PackageFileSystem.createSymbolicLink(
      at: PackageFileSystem.joinPath(firstDir, "Beta_Beta.resources"),
      destination: PackageFileSystem.joinPath(root, "does-not-exist")
    )

    // Place valid directory Alpha and a symlinked Beta pointing to a differently named directory.
    let realAlpha = PackageFileSystem.joinPath(secondDir, "Alpha_Alpha.resources")
    try PackageFileSystem.createDirectory(at: realAlpha)
    try PackageFileSystem.writeUTF8("alpha", to: PackageFileSystem.joinPath(realAlpha, "a.txt"))
    try PackageFileSystem.writeUTF8("beta", to: PackageFileSystem.joinPath(backingDir, "b.txt"))
    try PackageFileSystem.createSymbolicLink(
      at: PackageFileSystem.joinPath(secondDir, "Beta_Beta.resources"),
      destination: backingDir
    )

    let discovered = PackageResources.discoverResourceBundles(in: [firstDir, secondDir])
    let names = discovered.map { PackageFileSystem.lastPathComponent(of: $0) }
    #expect(names == ["Alpha_Alpha.resources", "Beta_Beta.resources"])

    let copied = try PackageResources.copyResourceBundles(discovered, into: outDir)
    #expect(copied == ["Alpha_Alpha.resources", "Beta_Beta.resources"])

    // Delete backingDir to confirm Beta_Beta.resources was copied as a real standalone directory.
    try PackageFileSystem.removeItemIfExists(at: backingDir)
    #expect(
      try POSIXFileIO.readUTF8(
        at: PackageFileSystem.joinPath(outDir, "Beta_Beta.resources/b.txt")
      ) == "beta"
    )
  }
}
