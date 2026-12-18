import SerenaCore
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

@Suite("macOS Packaged Dynamic Dependency Verification")
struct MacOSDependencyVerificationTests {
  @Test("Per-slice otool parser separates architectures, required/weak loads, and ignores LC_ID")
  func perSliceOtoolParserSeparation() {
    let sample = """
      /tmp/fat (architecture x86_64):
      Mach header
            magic  cputype cpusubtype  caps    filetype ncmds sizeofcmds      flags
      MH_MAGIC_64   X86_64        ALL  0x00     EXECUTE    10        500   PIE
      Load command 0
                cmd LC_ID_DYLIB
               name @rpath/self.dylib (offset 24)
      Load command 1
                cmd LC_LOAD_DYLIB
               name @rpath/libserenahelper.dylib (offset 24)
      Load command 2
                cmd LC_LOAD_WEAK_DYLIB
               name @rpath/libopt.dylib (offset 24)
      /tmp/fat (architecture arm64):
      Mach header
            magic  cputype cpusubtype  caps    filetype ncmds sizeofcmds      flags
      MH_MAGIC_64    ARM64        ALL  0x00     EXECUTE    11        540   PIE
      Load command 0
                cmd LC_REEXPORT_DYLIB
               name @rpath/libserenahelper.dylib (offset 24)
      Load command 1
                cmd LC_RPATH
               path @executable_path/../Frameworks (offset 12)
      """
    let slices = MacOSDynamicDependencyAudit.parseOtoolLoadOutput(sample)
    #expect(slices.count == 2)
    #expect(slices[0].cputype == "X86_64" && slices[0].rpaths.isEmpty)
    #expect(slices[0].required == ["@rpath/libserenahelper.dylib"])
    #expect(slices[0].weak == ["@rpath/libopt.dylib"])
    #expect(slices[1].cputype == "ARM64" && slices[1].rpaths == ["@executable_path/../Frameworks"])
    #expect(slices[1].required == ["@rpath/libserenahelper.dylib"])
    #expect(
      MacOSDynamicDependencyAudit.parseOtoolLoadOutput("/tmp/fake: is not an object file").isEmpty
    )
  }

  #if os(macOS)
    @Test(
      "Rejects missing required @rpath/@loader_path/@executable_path in .app and single-binary",
      arguments: [
        ("@rpath/libserenahelper.dylib", [String]()),
        ("@rpath/libserenahelper.dylib", ["-Wl,-rpath,/usr/lib/swift"]),
        ("@loader_path/libserenahelper.dylib", []),
        ("@executable_path/../Frameworks/libserenahelper.dylib", []),
      ]
    )
    func rejectsMissingRequiredRelativeDependencies(
      installName: String, extraLinkArgs: [String]
    ) async throws {
      let root = try Self.makeTempDir("missing")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let dylib = "\(root)/libserenahelper.dylib"
      let bin = "\(root)/repro-app"
      try await Self.buildHelperDylib(at: dylib, installName: installName)
      try await Self.buildCallerApp(at: bin, dylib: dylib, extraArgs: extraLinkArgs)

      for format in [PackageFormat.app, .singleBinary] {
        await #expect(throws: PackageError.self) {
          _ = try await AppPackager.package(
            PackageOptions(
              product: "repro-app", format: format,
              outputDirectory: "\(root)/dist-\(format.rawValue)", prebuiltBinaryPath: bin,
              displayName: "ReproApp", strip: false, sign: .none, verify: true
            )
          )
        }
      }
    }

    @Test("Rejects outside-bundle LC_RPATH and @executable_path/@loader_path bundle escapes")
    func rejectsOutsideBundleResolutions() async throws {
      let root = try Self.makeTempDir("outside")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let extDir = "\(root)/ext"
      try PackageFileSystem.createDirectory(at: extDir)

      let extLib = "\(extDir)/libserenahelper.dylib"
      try await Self.buildHelperDylib(at: extLib, installName: "@rpath/libserenahelper.dylib")
      let absRpathBin = "\(root)/abs-rpath-app"
      try await Self.buildCallerApp(
        at: absRpathBin, dylib: extLib, extraArgs: ["-Wl,-rpath,\(extDir)"]
      )
      await #expect(throws: PackageError.self) {
        _ = try await AppPackager.package(
          PackageOptions(
            product: "abs-rpath-app", format: .app, outputDirectory: "\(root)/d1",
            prebuiltBinaryPath: absRpathBin, strip: false, sign: .none, verify: true
          )
        )
      }

      for prefix in ["@executable_path", "@loader_path"] {
        let escLib = "\(extDir)/libesc.dylib"
        try await Self.buildHelperDylib(
          at: escLib, installName: "\(prefix)/../../../ext/libesc.dylib")
        let escBin = "\(root)/esc-app"
        try await Self.buildCallerApp(at: escBin, dylib: escLib)
        await #expect(throws: PackageError.self) {
          _ = try await AppPackager.package(
            PackageOptions(
              product: "esc-app", format: .app, outputDirectory: "\(root)/d-\(prefix.count)",
              prebuiltBinaryPath: escBin, strip: false, sign: .none, verify: true
            )
          )
        }
      }
    }

    @Test("Rejects chained absolute symlinks, missing intermediate .., and EXECUTE targets")
    func rejectsPathSymlinkAndExecuteTargetBypasses() async throws {
      let root = try Self.makeTempDir("path-bypasses")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let extDir = "\(root)/ext"
      let appRoot = "\(root)/Manual.app"
      let macDir = "\(appRoot)/Contents/MacOS"
      let fwDir = "\(appRoot)/Contents/Frameworks"
      for dir in [extDir, macDir, fwDir] { try PackageFileSystem.createDirectory(at: dir) }

      let realLib = "\(fwDir)/libreal.dylib"
      try await Self.buildHelperDylib(at: realLib, installName: "@rpath/libserenahelper.dylib")
      try PackageFileSystem.createSymbolicLink(at: "\(fwDir)/libabs.dylib", destination: realLib)
      try PackageFileSystem.createSymbolicLink(
        at: "\(fwDir)/libserenahelper.dylib", destination: "libabs.dylib"
      )

      // Chained relative -> absolute symlink must fail.
      let chainBin = "\(macDir)/chain-app"
      try await Self.buildCallerApp(
        at: chainBin, dylib: realLib, extraArgs: ["-Wl,-rpath,@executable_path/../Frameworks"]
      )
      #expect(
        !(try await MacOSDynamicDependencyAudit.verify(
          binaryPath: chainBin, appBundlePath: appRoot)).isPure)

      // Missing intermediate `../Missing/../Frameworks` must not collapse to `../Frameworks`.
      let missLib = "\(extDir)/libmiss.dylib"
      try await Self.buildHelperDylib(
        at: missLib, installName: "@executable_path/../Missing/../Frameworks/libreal.dylib"
      )
      let missBin = "\(macDir)/miss-app"
      try await Self.buildCallerApp(at: missBin, dylib: missLib)
      #expect(
        !(try await MacOSDynamicDependencyAudit.verify(
          binaryPath: missBin, appBundlePath: appRoot)).isPure)

      // EXECUTE main binary cannot satisfy a DYLIB edge (`@executable_path/exec-target`).
      let execStub = "\(extDir)/exec-target"
      try await Self.buildHelperDylib(at: execStub, installName: "@executable_path/exec-target")
      let execBin = "\(macDir)/exec-target"
      try await Self.buildCallerApp(at: execBin, dylib: execStub)
      #expect(
        !(try await MacOSDynamicDependencyAudit.verify(
          binaryPath: execBin, appBundlePath: appRoot)).isPure)
    }

    @Test("Rejects wrong-architecture DYLIB and universal binary with one slice missing LC_RPATH")
    func rejectsArchitectureMismatchAndPartialFatRpaths() async throws {
      let root = try Self.makeTempDir("slice-bypasses")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let extDir = "\(root)/ext"
      let appRoot = "\(root)/Slice.app"
      let macDir = "\(appRoot)/Contents/MacOS"
      let fwDir = "\(appRoot)/Contents/Frameworks"
      for dir in [extDir, macDir, fwDir] { try PackageFileSystem.createDirectory(at: dir) }

      #if arch(arm64)
        let wrongArch = "x86_64"
      #else
        let wrongArch = "arm64"
      #endif
      let wrongFw = "\(fwDir)/libwrongarch.dylib"
      let hostStub = "\(extDir)/libwrongarch.dylib"
      try await Self.buildHelperDylib(
        at: wrongFw, installName: "@rpath/libwrongarch.dylib", archs: [wrongArch]
      )
      try await Self.buildHelperDylib(at: hostStub, installName: "@rpath/libwrongarch.dylib")
      let archBin = "\(macDir)/arch-app"
      try await Self.buildCallerApp(
        at: archBin, dylib: hostStub, extraArgs: ["-Wl,-rpath,@executable_path/../Frameworks"]
      )
      #expect(
        !(try await MacOSDynamicDependencyAudit.verify(
          binaryPath: archBin, appBundlePath: appRoot)).isPure)

      let fatLib = "\(fwDir)/libfat.dylib"
      try await Self.buildHelperDylib(
        at: fatLib, installName: "@rpath/libfat.dylib", archs: ["arm64", "x86_64"]
      )
      let armSlice = "\(root)/fat-arm64"
      let x86Slice = "\(root)/fat-x86_64"
      let fatBin = "\(macDir)/fat-app"
      try await Self.buildCallerApp(
        at: armSlice, dylib: fatLib,
        extraArgs: ["-arch", "arm64", "-Wl,-rpath,@executable_path/../Frameworks"]
      )
      try await Self.buildCallerApp(
        at: x86Slice, dylib: fatLib,
        extraArgs: ["-arch", "x86_64", "-Wl,-headerpad_max_install_names"])
      try await Self.runTool("lipo", ["-create", armSlice, x86Slice, "-output", fatBin])
      #expect(
        !(try await MacOSDynamicDependencyAudit.verify(
          binaryPath: fatBin, appBundlePath: appRoot)).isPure)
      try await MacOSArtifacts.ensureFrameworkRpath(binary: fatBin)
      try await MacOSArtifacts.ensureFrameworkRpath(binary: fatBin)
      #expect(
        try await MacOSDynamicDependencyAudit.verify(
          binaryPath: fatBin, appBundlePath: appRoot
        ).isPure)
    }

    @Test("Allows embedded dylib, Swift OS runtime, weak absent dylib, and executes relocated")
    func allowsPackagedDylibAndSwiftRuntimeAcrossRelocation() async throws {
      let root = try Self.makeTempDir("relocate")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let extDir = "\(root)/ext"
      let distDir = "\(root)/dist"
      let movedDir = "\(root)/relocated"
      for dir in [extDir, movedDir] { try PackageFileSystem.createDirectory(at: dir) }

      // 1. Explicitly embedded external dylib + absent weak @rpath dylib survives deletion & move.
      let reqLib = "\(extDir)/libserenahelper.dylib"
      let optLib = "\(extDir)/liboptional.dylib"
      try await Self.buildHelperDylib(at: reqLib, installName: reqLib)
      try await Self.buildHelperDylib(at: optLib, installName: "@rpath/liboptional.dylib")
      let appSrc = "\(root)/app.c"
      let appBin = "\(root)/reloc-app"
      try PackageFileSystem.writeUTF8(
        """
        #include <stdio.h>
        extern int serena_magic(void);
        int main(void) { printf("RELOC_%d\\n", serena_magic()); return 0; }
        """,
        to: appSrc
      )
      try await Self.runTool(
        "clang", ["-O2", appSrc, reqLib, "-Wl,-weak_library,\(optLib)", "-o", appBin])

      let result = try await AppPackager.package(
        PackageOptions(
          product: "reloc-app", format: .app, outputDirectory: distDir, prebuiltBinaryPath: appBin,
          displayName: "RelocApp", strip: true, sign: .adHoc, verify: true
        )
      )
      #expect(result.verified && result.auditReport?.isPure == true)
      #expect(result.embeddedLibraries == ["libserenahelper.dylib"])

      try PackageFileSystem.removeItemIfExists(at: extDir)
      let movedApp = "\(movedDir)/MovedRelocApp.app"
      try PackageFileSystem.copyItem(from: result.artifactPath, to: movedApp)
      try PackageFileSystem.removeItemIfExists(at: result.artifactPath)
      let runMoved = try await Subprocess.run(
        .path(FilePath("\(movedApp)/Contents/MacOS/reloc-app")),
        output: .string(limit: 8_192), error: .string(limit: 8_192)
      )
      #expect(runMoved.terminationStatus.isSuccess && runMoved.standardOutput.contains("RELOC_42"))

      // 2. Real Swift binary (macOS Swift OS runtime + LC_RPATH /usr/lib/swift) verifies & moves.
      let swiftSrc = "\(root)/swiftprobe.swift"
      let swiftBin = "\(root)/swift-probe"
      try PackageFileSystem.writeUTF8("print(\"SWIFT_OK\")\n", to: swiftSrc)
      try await Self.runTool("swiftc", [swiftSrc, "-o", swiftBin])
      let swiftPkg = try await AppPackager.package(
        PackageOptions(
          product: "swift-probe", format: .app, outputDirectory: distDir,
          prebuiltBinaryPath: swiftBin, displayName: "SwiftProbe", strip: false, sign: .adHoc,
          verify: true
        )
      )
      #expect(swiftPkg.verified && swiftPkg.auditReport?.isPure == true)
      let movedSwift = "\(movedDir)/MovedSwiftProbe.app"
      try PackageFileSystem.copyItem(from: swiftPkg.artifactPath, to: movedSwift)
      let runSwift = try await Subprocess.run(
        .path(FilePath("\(movedSwift)/Contents/MacOS/swift-probe")),
        output: .string(limit: 8_192), error: .string(limit: 8_192)
      )
      #expect(runSwift.terminationStatus.isSuccess && runSwift.standardOutput.contains("SWIFT_OK"))
    }
  #endif
}

#if os(macOS)
  extension MacOSDependencyVerificationTests {
    @Test("Rejects ambiguous duplicate CPU slices and preserves inherited loader rpaths")
    func rejectsAmbiguousCPUSlicesAndPreservesInheritedRpaths() async throws {
      let root = try Self.makeTempDir("dupcpu-rpath")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let appRoot = "\(root)/Inherit.app"
      let macDir = "\(appRoot)/Contents/MacOS"
      let subDir = "\(appRoot)/Contents/Frameworks/Sub"
      let extraDir = "\(appRoot)/Contents/Frameworks/Extra"
      let movedDir = "\(root)/moved"
      for dir in [macDir, subDir, extraDir, movedDir] {
        try PackageFileSystem.createDirectory(at: dir)
      }

      // 1. Inherited @loader_path rpath from libmid -> libleaf (also in extraLibraries).
      let leafLib = "\(extraDir)/libleaf.dylib"
      try await Self.buildHelperDylib(at: leafLib, installName: "@rpath/libleaf.dylib")
      let midSrc = "\(root)/mid.c"
      let midLib = "\(subDir)/libmid.dylib"
      try PackageFileSystem.writeUTF8(
        "extern int serena_magic(void);\nint mid_magic(void) { return serena_magic(); }\n",
        to: midSrc
      )
      try await Self.runTool(
        "clang",
        [
          "-dynamiclib", "-install_name", "@rpath/libmid.dylib",
          "-Wl,-rpath,@loader_path/../Extra", midSrc, leafLib, "-o", midLib,
        ]
      )
      let appSrc = "\(root)/inherit.c"
      let appBin = "\(macDir)/inherit-app"
      try PackageFileSystem.writeUTF8(
        """
        #include <stdio.h>
        extern int mid_magic(void);
        int main(void) { printf("INHERIT_%d\\n", mid_magic()); return 0; }
        """,
        to: appSrc
      )
      try await Self.runTool(
        "clang",
        ["-O2", appSrc, midLib, "-Wl,-rpath,@executable_path/../Frameworks/Sub", "-o", appBin]
      )
      let inheritReport = try await MacOSDynamicDependencyAudit.verify(
        binaryPath: appBin, appBundlePath: appRoot, extraLibraries: [midLib, leafLib]
      )
      #expect(inheritReport.isPure)
      #expect(inheritReport.bundleRelativeDependencies.contains("@rpath/libleaf.dylib"))
      let movedApp = "\(movedDir)/InheritMoved.app"
      try PackageFileSystem.copyItem(from: appRoot, to: movedApp)
      let runMoved = try await Subprocess.run(
        .path(FilePath("\(movedApp)/Contents/MacOS/inherit-app")),
        output: .string(limit: 8_192), error: .string(limit: 8_192)
      )
      #expect(
        runMoved.terminationStatus.isSuccess && runMoved.standardOutput.contains("INHERIT_42"))

      // 2. Duplicate CPU type slices (arm64 + arm64e both ARM64) must be rejected explicitly.
      let a1 = "\(root)/dup_arm64.dylib"
      let a2 = "\(root)/dup_arm64e.dylib"
      let dupLib = "\(subDir)/libdup.dylib"
      try await Self.buildHelperDylib(at: a1, installName: "@rpath/libdup.dylib", archs: ["arm64"])
      try await Self.buildHelperDylib(at: a2, installName: "@rpath/libdup.dylib", archs: ["arm64e"])
      try await Self.runTool("lipo", ["-create", a1, a2, "-output", dupLib])
      let dupBin = "\(macDir)/dup-app"
      try await Self.buildCallerApp(
        at: dupBin, dylib: a1,
        extraArgs: ["-arch", "arm64", "-Wl,-rpath,@executable_path/../Frameworks/Sub"]
      )
      let dupReport = try await MacOSDynamicDependencyAudit.verify(
        binaryPath: dupBin, appBundlePath: appRoot
      )
      #expect(!dupReport.isPure)
    }

    @Test("Every helper rechecks shared libraries with its own executable root")
    func helperRoots() async throws {
      let root = try Self.makeTempDir("helper-roots")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let main = "\(root)/main"
      let first = "\(root)/A/runner"
      let second = "\(root)/B/runner"
      let mid = "\(root)/Shared/mid.dylib"
      let leaf = "\(root)/A/leaf.dylib"
      for dir in ["A", "B", "Shared"] {
        try PackageFileSystem.createDirectory(at: "\(root)/\(dir)")
      }
      try await Self.buildHelperDylib(at: leaf, installName: "@executable_path/leaf.dylib")
      try PackageFileSystem.writeUTF8(
        "extern int serena_magic(void); int shared(void) { return serena_magic(); }",
        to: "\(root)/mid.c")
      try await Self.runTool(
        "clang",
        [
          "-dynamiclib", "-install_name", "@rpath/mid.dylib", "\(root)/mid.c", leaf, "-o", mid,
        ])
      try PackageFileSystem.writeUTF8(
        "extern int shared(void); int main(void) { return shared(); }", to: "\(root)/runner.c")
      try await Self.runTool(
        "clang",
        [
          "\(root)/runner.c", mid, "-o", first, "-Wl,-rpath,@executable_path/../Shared",
        ])
      try PackageFileSystem.copyItem(from: first, to: second)
      try PackageFileSystem.writeUTF8("int main(void) { return 0; }", to: "\(root)/main.c")
      try await Self.runTool("clang", ["\(root)/main.c", "-o", main])

      func audit(_ helpers: [String]) async throws -> DynamicDependencyAuditReport {
        try await MacOSDynamicDependencyAudit.verify(
          binaryPath: main, appBundlePath: root, extraLibraries: [mid, leaf],
          extraExecutables: helpers)
      }
      #expect(try await audit([first]).isPure)
      let report = try await audit([first, second])
      #expect(report.externalDependencies.contains { $0.contains(second) && $0.contains("leaf") })
      try PackageFileSystem.copyItem(from: leaf, to: "\(root)/B/leaf.dylib")
      #expect(try await audit([first, second]).isPure)
      await #expect(throws: PackageError.self) { try await audit([mid]) }
      await #expect(throws: PackageError.self) {
        try await MacOSDynamicDependencyAudit.verify(
          binaryPath: main, appBundlePath: root, expectedSDK: "999.0")
      }
    }

    @Test("Frameworks and custom helpers require both slices, pinned upstream helpers may be thin")
    func universalCode() async throws {
      let root = try Self.makeTempDir("universal-code")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let fat = "\(root)/fat"
      let thin = "\(root)/thin"
      try await Self.buildHelperDylib(
        at: fat, installName: "@rpath/fat", archs: ["arm64", "x86_64"])
      try await Self.buildHelperDylib(at: thin, installName: "@rpath/thin", archs: ["arm64"])
      let vendor = HelperBinary(
        source: "vendor", destination: thin,
        signing: .preserveUpstreamSignature(expectedTeamID: "HX7739G8FX"))
      func verify(_ artifacts: MacOSArtifacts) async throws {
        let staged = MacOSPackager.StagedMacOSBundle(
          binaryPath: fat, binarySizeBytes: 1, copiedBundles: [], copiedBundlePaths: [],
          embeddedNames: [], embeddedDylibPaths: [], artifacts: artifacts)
        try await MacOSPackager.verifyUniversalMacOSBinaries(staged: staged)
      }
      try await verify(MacOSArtifacts(libraries: [fat], executables: [thin], helpers: [vendor]))
      await #expect(throws: PackageError.self) {
        try await verify(MacOSArtifacts(libraries: [thin]))
      }
      await #expect(throws: PackageError.self) {
        try await verify(MacOSArtifacts(executables: [thin]))
      }
    }

    private static func makeTempDir(_ tag: String) throws -> String {
      let dir = PackageFileSystem.joinPath(
        POSIXFileIO.temporaryDirectory,
        "serena-macdep-\(tag)-\(UInt32.random(in: 100_000...999_999))"
      )
      try PackageFileSystem.createDirectory(at: dir)
      return dir
    }

    private static func runTool(_ name: String, _ args: [String]) async throws {
      let res = try await Subprocess.run(
        .name(name), arguments: Arguments(args), output: .discarded,
        error: .string(limit: 16_384)
      )
      #expect(res.terminationStatus.isSuccess, "\(name) failed: \(res.standardError)")
    }

    private static func buildHelperDylib(
      at path: String, installName: String, archs: [String] = []
    ) async throws {
      let src = path + ".c"
      try PackageFileSystem.writeUTF8("int serena_magic(void) { return 42; }\n", to: src)
      let archArgs = archs.flatMap { ["-arch", $0] }
      try await Self.runTool(
        "clang", archArgs + ["-dynamiclib", "-install_name", installName, "-o", path, src]
      )
    }

    private static func buildCallerApp(
      at path: String, dylib: String, extraArgs: [String] = []
    ) async throws {
      let src = path + ".c"
      let code = """
        #include <stdio.h>
        extern int serena_magic(void);
        int main(void) { printf("MAGIC_%d\\n", serena_magic()); return 0; }
        """
      try PackageFileSystem.writeUTF8(code, to: src)
      try await Self.runTool("clang", ["-O2", src, dylib] + extraArgs + ["-o", path])
    }
  }
#endif
