import ArgumentParser
import Logging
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

private struct TestVersionRootCLI: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "serena",
    version: SerenaCLIInfo.version,
    subcommands: [TestVersionSub.self],
    defaultSubcommand: TestVersionSub.self
  )
  @OptionGroup var global: SerenaGlobalOptions
}

private struct TestVersionSub: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "version")
  @OptionGroup var global: SerenaGlobalOptions
}

@Suite("Bundle.module E2E, DevRunner Session, Scaffolder & Plugin Routing")
struct BundleAndWorkflowTests {
  // MARK: - 1. Real End-to-End SwiftPM .resources Bundle.module Packaging

  #if !os(Windows) && canImport(Subprocess)
    @Test("Real SwiftPM .copy(Assets/logo.png) Bundle.module loads inside relocated packaged app")
    func realSwiftPMBundleModuleLoadsInPackagedLayout() async throws {
      let root = try PackagingTestSupport.makeTempDir(prefix: "bundle-mod")
      defer { PackagingTestSupport.removeTree(root) }

      let pngBytes = PNGCodec.encode(PackageIconSynthesizer.synthesizeDefaultIcon(size: 16))
      let pkgDir = try Self.stageBundleDemoPackage(in: root, pngBytes: pngBytes)
      let outDir = PackageFileSystem.joinPath(root, "dist")

      #if os(macOS)
        try await Self.verifyMacOSBundleDemo(
          root: root,
          pkgDir: pkgDir,
          outDir: outDir,
          pngByteCount: pngBytes.count
        )
      #elseif os(Linux)
        try await Self.verifyLinuxBundleDemo(
          root: root,
          pkgDir: pkgDir,
          outDir: outDir,
          pngByteCount: pngBytes.count
        )
      #endif
    }
  #endif

  // MARK: - 2. DevRunner Workspace Socket, Fallback, Session File & Traits

  @Test("DevRunner defaults to workspace .serena/dev.sock, falls back >100B, and writes session")
  func devRunnerWorkspaceSocketFallbackAndSession() throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "dev-sock")
    defer { PackagingTestSupport.removeTree(root) }

    let shortPath = "/tmp/serena-ws"
    let shortSock = DevOptions.defaultInspectorSocketPath(forPackagePath: shortPath)
    #expect(shortSock == "/tmp/serena-ws/.serena/dev.sock")
    #expect(shortSock.utf8.count <= DevOptions.maxUnixSocketPathBytes)

    let longSegment = String(repeating: "nested-workspace-", count: 6)
    let longPath = PackageFileSystem.joinPath(root, longSegment)
    try PackageFileSystem.createDirectory(at: longPath)
    let longSockA = DevOptions.defaultInspectorSocketPath(forPackagePath: longPath)
    let longSockB = DevOptions.defaultInspectorSocketPath(forPackagePath: longPath)
    #expect(longSockA == longSockB)
    #expect(longSockA.utf8.count <= DevOptions.maxUnixSocketPathBytes)
    #if !os(Windows)
      #expect(longSockA.hasPrefix("/tmp/serena-dev-"))
      #expect(longSockA.hasSuffix(".sock"))
    #endif

    let devOpts = try DevOptions.parse([
      "--package-path", shortPath,
      "--traits", "SerenaMetal,BundledSDL3",
      "--disable-default-traits",
      "--dry-run",
    ])
    #expect(devOpts.inspectorSocketPath == "/tmp/serena-ws/.serena/dev.sock")
    #expect(devOpts.traits == ["SerenaMetal", "BundledSDL3"])
    #expect(devOpts.disableDefaultTraits)

    let devPlan = try DevRunner.plan(devOpts)
    #expect(devPlan.contains { $0.contains("--disable-default-traits") })
    #expect(devPlan.contains { $0.contains("--traits SerenaMetal,BundledSDL3") })
    #expect(devPlan.contains { $0.contains("dev-session.json") })

    let meta = DevSessionMetadata(
      socketPath: longSockA,
      product: "DemoApp",
      packagePath: longPath,
      pid: 12_345,
      startedAtUnixSeconds: 1_700_000_000
    )
    let writtenPath = try DevRunner.writeDevSession(meta, inPackagePath: longPath)
    #expect(writtenPath == PackageFileSystem.joinPath(longPath, ".serena/dev-session.json"))
    #expect(PackageFileSystem.isRegularFile(at: writtenPath))

    let loaded = try DevRunner.readDevSession(inPackagePath: longPath)
    #expect(loaded == meta)

    let snap = SourceTreeSnapshot.capture(roots: ["."], baseDirectory: longPath)
    #expect(snap.entries.keys.allSatisfy { !$0.contains("/.serena/") })

    DevRunner.removeDevSession(inPackagePath: longPath)
    #expect(!PackageFileSystem.fileExists(at: writtenPath))
    #expect(try DevRunner.readDevSession(inPackagePath: longPath) == nil)
  }

  // MARK: - 3. serena version & Scaffolder branch: "main"

  @Test("serena version parses global --log-level flags and prints version banner")
  func serenaVersionWithGlobalFlags() throws {
    let parsedVersion = try TestVersionRootCLI.parseAsRoot(["--log-level", "debug", "version"])
    let versionSub = try #require(parsedVersion as? TestVersionSub)
    #expect(versionSub.global.logLevel == .debug)
    #expect(SerenaCLIInfo.version == "serena \(SerenaCLIInfo.semanticVersion) (Swift 6.4.4+)")
  }

  @Test(
    "release.yml avoids run-block expression injection and verifies tags and SHA256",
    arguments: ["\n", "\r\n"]
  )
  func releaseWorkflowHardeningChecks(lineEnding: String) throws {
    let thisFile = PackageFileSystem.parentDirectory(of: #filePath)
    let testsDir = PackageFileSystem.parentDirectory(of: thisFile)
    let repoRoot = PackageFileSystem.parentDirectory(
      of: PackageFileSystem.parentDirectory(of: testsDir)
    )
    let workflow = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(repoRoot, ".github/workflows/release.yml")
    )
    // Exercise both checkout styles regardless of the host's Git settings.
    let checkout = workflow.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .joined(separator: lineEnding)
    let workflowText = checkout.replacing("\r\n", with: "\n")
    let templateText = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(repoRoot, "Formula/serena.rb.template")
    )

    try Self.checkReleaseGuards(workflowText)
    #expect(workflowText.contains("cancel-in-progress: false"))
    #expect(workflowText.contains("^v[0-9]+\\.[0-9]+\\.[0-9]+([-.][A-Za-z0-9.]+)?$"))
    #expect(workflowText.contains("sha256sum -c SHA256SUMS.txt"))
    #expect(workflowText.contains("^[0-9a-f]{64}$"))
    #expect(workflowText.contains("grep -q '{{' Formula/serena.rb"))

    // Ensure zero `${{ needs.` or `${{ inputs.` or `${{ matrix.` inside any `run:` block.
    var inRunBlock = false
    var runBlockIndent = 0
    for rawLine in workflowText.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(rawLine)
      let indent = line.prefix { $0 == " " }.count
      let trimmed = line.dropFirst(indent)
      if inRunBlock {
        if !trimmed.isEmpty && indent <= runBlockIndent {
          inRunBlock = false
        } else {
          #expect(!line.contains("${{ needs."))
          #expect(!line.contains("${{ inputs."))
          #expect(!line.contains("${{ matrix."))
        }
      }
      if trimmed.hasPrefix("run:") {
        let afterRun = trimmed.dropFirst("run:".count).drop { $0 == " " }
        if afterRun.hasPrefix("|") || afterRun.hasPrefix(">") {
          inRunBlock = true
          runBlockIndent = indent
        } else {
          #expect(!afterRun.contains("${{ needs."))
          #expect(!afterRun.contains("${{ inputs."))
          #expect(!afterRun.contains("${{ matrix."))
        }
      }
    }

    for placeholder in [
      "{{TAG}}", "{{VERSION}}", "{{MACOS_ARM64_SHA256}}",
      "{{LINUX_X86_64_SHA256}}", "{{LINUX_ARM64_SHA256}}",
    ] {
      #expect(templateText.contains(placeholder))
      #expect(workflowText.contains("s|\(placeholder)|"))
    }
  }

  private static func checkReleaseGuards(_ workflow: String) throws {
    #expect(workflow.contains("default: \"v\(SerenaCLIInfo.semanticVersion)\""))
    #expect(workflow.contains("type: boolean\n        default: false"))
    #expect(workflow.contains(#"[ "$PUBLISH" = "true" ] && [ "$GITHUB_REF" != "refs/tags/$TAG" ]"#))
    #expect(workflow.contains("if: needs.resolve-version.outputs.publish == 'true'"))
    #expect(workflow.contains(#"git fetch --no-tags --depth=1 origin "refs/tags/$TAG""#))
    #expect(workflow.contains(#"[ "$TAG_COMMIT" != "$(git rev-parse HEAD)" ]"#))
    #expect(workflow.contains(#"gh release create "$TAG" release-assets/* --verify-tag"#))

    let builds = workflow.split(separator: "- name: Build release serena-cli").dropFirst()
    try #require(builds.count == 3)
    for build in builds {
      #expect(build.contains("VERSION: ${{ needs.resolve-version.outputs.version }}"))
      if build.hasPrefix(" (windows-x86_64)") {
        #expect(build.contains(#"$banner = & .\dist\stage\serena.exe version"#))
        #expect(build.contains(#"if ($banner -cnotlike "serena $env:VERSION *")"#))
      } else {
        #expect(build.contains(#"BANNER="$(./dist/stage/serena version)""#))
        #expect(build.contains(#"if [[ "$BANNER" != "serena ${VERSION} "* ]]"#))
      }
    }
  }

  @Test("ProjectScaffolder defaults to branch: main and ignores .serena/ in .gitignore")
  func scaffolderDefaultsToMainBranch() throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "scaffold-main")
    defer { PackagingTestSupport.removeTree(root) }

    let projectDir = PackageFileSystem.joinPath(root, "MainApp")
    let opts = try InitOptions.parse(["MainApp", "--output", projectDir])
    #expect(opts.serenaVersion == nil)
    #expect(opts.serenaPath == nil)

    _ = try ProjectScaffolder.scaffold(opts)
    let packageSwift = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(projectDir, "Package.swift")
    )
    #expect(
      packageSwift.contains(
        ".package(url: \"https://github.com/vercel-labs/serena.git\", branch: \"main\")"
      )
    )
    #expect(!packageSwift.contains("from: \"0.2.0\""))

    let gitignore = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(projectDir, ".gitignore")
    )
    #expect(gitignore.contains(".serena/"))
  }
}

extension BundleAndWorkflowTests {
  #if !os(Windows)
    private static func stageBundleDemoPackage(
      in root: String,
      pngBytes: [UInt8]
    ) throws -> String {
      let pkgDir = PackageFileSystem.joinPath(root, "BundleDemo")
      let assetsDir = PackageFileSystem.joinPath(pkgDir, "Sources/BundleDemo/Assets")
      try PackageFileSystem.createDirectory(at: assetsDir)
      try PackageFileSystem.writeBytes(
        pngBytes,
        to: PackageFileSystem.joinPath(assetsDir, "logo.png")
      )

      let manifestSwift = """
        // swift-tools-version: 6.4
        import PackageDescription

        let package = Package(
          name: "BundleDemo",
          platforms: [.macOS("15.0")],
          targets: [
            .executableTarget(
              name: "BundleDemo",
              resources: [.copy("Assets/logo.png")]
            ),
          ]
        )
        """
      try POSIXFileIO.writeUTF8(
        manifestSwift,
        to: PackageFileSystem.joinPath(pkgDir, "Package.swift")
      )

      let serenaManifest = """
        {
          "displayName": "BundleDemoApp",
          "bundleId": "dev.serena.bundledemo",
          "minimumOSVersion": "27.0",
          "desktopCategories": ["Development", "Graphics"],
          "startupWMClass": "dev.serena.bundledemo.wm"
        }
        """
      try POSIXFileIO.writeUTF8(
        serenaManifest,
        to: PackageFileSystem.joinPath(pkgDir, "serena.json")
      )

      let mainSwift = """
        import Foundation
        #if canImport(Darwin)
          import Darwin
        #elseif canImport(Glibc)
          import Glibc
        #elseif canImport(Musl)
          import Musl
        #endif

        guard let url = Bundle.module.url(forResource: "logo", withExtension: "png") else {
          print("MISSING_LOGO")
          exit(2)
        }
        let data = try Data(contentsOf: url)
        let magic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(data.prefix(8)) == magic else {
          print("BAD_PNG_MAGIC")
          exit(3)
        }
        print("BUNDLE_MODULE_OK:\\(data.count):\\(Bundle.module.bundlePath)")
        """
      try POSIXFileIO.writeUTF8(
        mainSwift,
        to: PackageFileSystem.joinPath(pkgDir, "Sources/BundleDemo/main.swift")
      )
      return pkgDir
    }
  #endif

  #if os(macOS)
    private static func verifyMacOSBundleDemo(
      root: String,
      pkgDir: String,
      outDir: String,
      pngByteCount: Int
    ) async throws {
      let appResult = try await AppPackager.package(
        PackageOptions(
          product: "BundleDemo",
          format: .app,
          outputDirectory: outDir,
          packagePath: pkgDir,
          strip: true,
          sign: .adHoc,
          verify: true
        )
      )
      #expect(appResult.artifactPath == PackageFileSystem.joinPath(outDir, "BundleDemoApp.app"))
      #expect(appResult.copiedResourceBundles.contains("BundleDemo_BundleDemo.bundle"))
      #expect(appResult.verified)

      let linuxTar = try await Self.stageLinuxTarballFromMacOSBundle(
        root: root,
        pkgDir: pkgDir,
        outDir: outDir,
        appPath: appResult.artifactPath
      )
      #expect(linuxTar.copiedResourceBundles.contains("BundleDemo_BundleDemo.bundle"))

      // Delete original source + .build tree to prove packaged .app loads from Contents/Resources.
      PackagingTestSupport.removeTree(pkgDir)

      let run = try await Subprocess.run(
        .path(FilePath("\(appResult.artifactPath)/Contents/MacOS/BundleDemo")),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(run.terminationStatus.isSuccess, "stderr: \(run.standardError)")
      #expect(run.standardOutput.contains("BUNDLE_MODULE_OK:\(pngByteCount):"))
      let expectedBundle = "BundleDemoApp.app/Contents/Resources/BundleDemo_BundleDemo.bundle"
      #expect(run.standardOutput.contains(expectedBundle))

      try await Self.verifyUnpackedLinuxTarball(
        root: root,
        tarballPath: linuxTar.artifactPath,
        pngByteCount: pngByteCount
      )
    }

    private static func stageLinuxTarballFromMacOSBundle(
      root: String,
      pkgDir: String,
      outDir: String,
      appPath: String
    ) async throws -> PackageResult {
      let linuxStage = PackageFileSystem.joinPath(root, "linux-stage")
      try PackageFileSystem.createDirectory(at: linuxStage)
      try PackageFileSystem.copyRegularFileFollowingSymlinks(
        from: PackageFileSystem.joinPath(appPath, "Contents/MacOS/BundleDemo"),
        to: PackageFileSystem.joinPath(linuxStage, "BundleDemo"),
        overwrite: true
      )
      try PackageFileSystem.copyItem(
        from: PackageFileSystem.joinPath(
          appPath,
          "Contents/Resources/BundleDemo_BundleDemo.bundle"
        ),
        to: PackageFileSystem.joinPath(linuxStage, "BundleDemo_BundleDemo.bundle"),
        overwrite: true
      )
      return try await AppPackager.package(
        PackageOptions(
          product: "BundleDemo",
          format: .tarball,
          outputDirectory: outDir,
          packagePath: pkgDir,
          prebuiltBinaryPath: PackageFileSystem.joinPath(linuxStage, "BundleDemo"),
          strip: false,
          verify: true
        )
      )
    }

    private static func verifyUnpackedLinuxTarball(
      root: String,
      tarballPath: String,
      pngByteCount: Int
    ) async throws {
      let extractDir = PackageFileSystem.joinPath(root, "unpacked-linux")
      try PackageFileSystem.createDirectory(at: extractDir)
      let extract = try await Subprocess.run(
        .name("tar"),
        arguments: ["-xzf", tarballPath, "-C", extractDir],
        output: .discarded,
        error: .string(limit: 8_192)
      )
      #expect(extract.terminationStatus.isSuccess)
      let desktopPath = PackageFileSystem.joinPath(
        extractDir,
        "BundleDemoApp.AppDir/dev.serena.bundledemo.desktop"
      )
      let desktopText = try POSIXFileIO.readUTF8(at: desktopPath)
      #expect(desktopText.contains("Categories=Development;Graphics;"))
      #expect(desktopText.contains("StartupWMClass=dev.serena.bundledemo.wm"))

      let nestedLogo = PackageFileSystem.joinPath(
        extractDir,
        "BundleDemoApp.AppDir/usr/bin/BundleDemo_BundleDemo.bundle/Contents/Resources/logo.png"
      )
      let flatLogo = PackageFileSystem.joinPath(
        extractDir,
        "BundleDemoApp.AppDir/usr/bin/BundleDemo_BundleDemo.bundle/logo.png"
      )
      #expect(
        PackageFileSystem.isRegularFile(at: nestedLogo)
          || PackageFileSystem.isRegularFile(at: flatLogo)
      )

      let appRun = try await Subprocess.run(
        .path(FilePath("\(extractDir)/BundleDemoApp.AppDir/AppRun")),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(appRun.terminationStatus.isSuccess, "stderr: \(appRun.standardError)")
      #expect(appRun.standardOutput.contains("BUNDLE_MODULE_OK:\(pngByteCount):"))
    }
  #elseif os(Linux)
    private static func verifyLinuxBundleDemo(
      root: String,
      pkgDir: String,
      outDir: String,
      pngByteCount: Int
    ) async throws {
      // Bundle.module uses Foundation. This resource-only fixture has no desktop target.
      let tarResult = try await AppPackager.package(
        PackageOptions(
          product: "BundleDemo",
          format: .tarball,
          outputDirectory: outDir,
          packagePath: pkgDir,
          strip: true,
          staticSwiftStdlib: true,
          verify: true
        )
      )
      #expect(tarResult.verified && tarResult.embeddedLibraries.isEmpty)
      let hasBundle =
        tarResult.copiedResourceBundles.contains("BundleDemo_BundleDemo.resources")
        || tarResult.copiedResourceBundles.contains("BundleDemo_BundleDemo.bundle")
      #expect(hasBundle)

      PackagingTestSupport.removeTree(pkgDir)
      let extractDir = PackageFileSystem.joinPath(root, "unpacked")
      try PackageFileSystem.createDirectory(at: extractDir)
      let extract = try await Subprocess.run(
        .name("tar"),
        arguments: ["-xzf", tarResult.artifactPath, "-C", extractDir],
        output: .discarded,
        error: .string(limit: 8_192)
      )
      #expect(extract.terminationStatus.isSuccess)

      let run = try await Subprocess.run(
        .path(FilePath("\(extractDir)/BundleDemoApp.AppDir/AppRun")),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(run.terminationStatus.isSuccess, "stderr: \(run.standardError)")
      #expect(run.standardOutput.contains("BUNDLE_MODULE_OK:\(pngByteCount):"))
    }
  #endif
}
