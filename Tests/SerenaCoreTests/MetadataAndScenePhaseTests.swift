import Testing

@testable import SerenaCore

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("AppMetadata, ScenePhase, & DeviceClass")
struct MetadataAndScenePhaseTests {
  private static func makeTempDir(tag: String) throws -> String {
    let suffix = UInt64.random(in: 100_000...999_999)
    let base = FileManager.default.temporaryDirectory.path
    let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
    let dir = "\(trimmed)/serena-p46-core-\(tag)-\(suffix)"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
  }

  private static func writeUTF8(_ text: String, to path: String) throws {
    let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
    try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
  }

  @Test("ScenePhase and DeviceClass are 1-byte BitwiseCopyable enums with desktop default")
  func scenePhaseAndDeviceClassLayouts() {
    func assertBitwiseCopyable<T: BitwiseCopyable>(_: T.Type) {}
    assertBitwiseCopyable(ScenePhase.self)
    assertBitwiseCopyable(DeviceClass.self)

    #expect(MemoryLayout<ScenePhase>.size == 1)
    #expect(MemoryLayout<DeviceClass>.size == 1)
    #expect(ScenePhase.allCases == [.active, .inactive, .background])
    #expect(DeviceClass.allCases == [.desktop, .tablet, .phone, .tv])
    #if os(macOS) || os(Linux) || os(Windows)
      #expect(DeviceClass.currentDefault == .desktop)
    #endif
  }

  @Test("AppMetadata.resolveDefault honors explicit > serena-metadata.json > serena.json > argv")
  func metadataResolutionPrecedence() throws {
    let root = try Self.makeTempDir(tag: "precedence")
    defer { try? FileManager.default.removeItem(atPath: root) }

    let binDir = "\(root)/bin"
    let execPath = "\(binDir)/DemoApp"
    let workspaceDir = "\(root)/workspace"
    try FileManager.default.createDirectory(atPath: binDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: workspaceDir, withIntermediateDirectories: true)

    // 4. Fallback derived from executablePath when no JSON files exist.
    let argvFallback = AppMetadata.resolveDefault(
      executablePath: execPath,
      workspacePath: workspaceDir
    )
    #expect(argvFallback.identifier == "app.serena.demoapp")
    #expect(argvFallback.displayName == "DemoApp")
    #expect(argvFallback.version == "1.0.0")
    #expect(argvFallback.build == "1")
    #expect(argvFallback.urlSchemes.isEmpty)

    // 3. Workspace serena.json takes precedence over argv fallback.
    let serenaJSON = """
      {
        "name": "demo-app",
        "displayName": "Demo Workspace",
        "bundleId": "com.example.demo.workspace",
        "version": "2.3.4",
        "build": "99",
        "urlSchemes": [
          { "name": "Demo", "schemes": ["demo", "demodev"] }
        ]
      }
      """
    try Self.writeUTF8(serenaJSON, to: "\(workspaceDir)/serena.json")
    let fromWorkspace = AppMetadata.resolveDefault(
      executablePath: execPath,
      workspacePath: workspaceDir
    )
    #expect(fromWorkspace.identifier == "com.example.demo.workspace")
    #expect(fromWorkspace.displayName == "Demo Workspace")
    #expect(fromWorkspace.version == "2.3.4")
    #expect(fromWorkspace.build == "99")
    #expect(fromWorkspace.urlSchemes == ["demo", "demodev"])

    // 2. serena-metadata.json beside executable overrides serena.json.
    let packagedMeta = AppMetadata(
      identifier: "com.example.demo.packaged",
      displayName: "Demo Packaged",
      version: "3.0.0",
      build: "300",
      urlSchemes: ["demopkg"],
      bundleResourceRoot: "/opt/demo/res"
    )
    let encoded = try JSONEncoder().encode(packagedMeta)
    try encoded.write(to: URL(fileURLWithPath: "\(binDir)/serena-metadata.json"))
    let fromPackaged = AppMetadata.resolveDefault(
      executablePath: execPath,
      workspacePath: workspaceDir
    )
    #expect(fromPackaged == packagedMeta)

    // 1. Explicit metadata overrides packaged serena-metadata.json.
    let explicitMeta = AppMetadata(
      identifier: "com.example.demo.explicit",
      displayName: "Demo Explicit",
      version: "9.9.9",
      build: "999",
      urlSchemes: ["explicit"]
    )
    let fromExplicit = AppMetadata.resolveDefault(
      explicit: explicitMeta,
      executablePath: execPath,
      workspacePath: workspaceDir
    )
    #expect(fromExplicit == explicitMeta)
  }

  @Test("AppMetadata discovers macOS ../Resources and Linux ../share/<name> metadata layouts")
  func metadataBundleLayoutDiscovery() throws {
    let root = try Self.makeTempDir(tag: "layouts")
    defer { try? FileManager.default.removeItem(atPath: root) }

    // macOS .app layout: Contents/MacOS/MyApp -> Contents/Resources/serena-metadata.json
    let macMeta = AppMetadata(
      identifier: "com.example.macapp",
      displayName: "MacApp",
      version: "1.2.0",
      build: "12",
      urlSchemes: ["macapp"]
    )
    let macMetaPath = "\(root)/MyApp.app/Contents/Resources/serena-metadata.json"
    try Self.writeUTF8(
      String(decoding: try JSONEncoder().encode(macMeta), as: UTF8.self), to: macMetaPath)
    let resolvedMac = AppMetadata.resolveDefault(
      executablePath: "\(root)/MyApp.app/Contents/MacOS/MyApp",
      workspacePath: root
    )
    #expect(resolvedMac == macMeta)

    // Linux AppDir layout: usr/bin/linux-app -> usr/share/linux-app/serena-metadata.json
    let linuxMeta = AppMetadata(
      identifier: "com.example.linuxapp",
      displayName: "LinuxApp",
      version: "1.4.0",
      build: "14",
      urlSchemes: ["linuxapp"]
    )
    let linuxMetaPath = "\(root)/AppDir/usr/share/linux-app/serena-metadata.json"
    try Self.writeUTF8(
      String(decoding: try JSONEncoder().encode(linuxMeta), as: UTF8.self),
      to: linuxMetaPath
    )
    let resolvedLinux = AppMetadata.resolveDefault(
      executablePath: "\(root)/AppDir/usr/bin/linux-app",
      workspacePath: root
    )
    #expect(resolvedLinux == linuxMeta)

    // Windows .exe stripping in fallback derivation.
    let winFallback = AppMetadata.resolveDefault(
      executablePath: "C:\\Program Files\\Studio\\MyStudio.exe",
      workspacePath: root
    )
    #expect(winFallback.displayName == "MyStudio")
    #expect(winFallback.identifier == "app.serena.mystudio")
  }

  @Test("AppMetadata resolves safe OS preference directories and neutralizes traversal vectors")
  func preferencesDirectoryPathsAndSanitization() {
    let macPath = AppMetadata.preferencesDirectoryPath(
      identifier: "com.acme.Studio",
      platform: .macOS,
      environment: ["HOME": "/Users/example"]
    )
    #expect(macPath == "/Users/example/Library/Application Support/com.acme.Studio")

    let linuxXDG = AppMetadata.preferencesDirectoryPath(
      identifier: "com.acme.Studio",
      platform: .linux,
      environment: ["HOME": "/home/alice", "XDG_CONFIG_HOME": "/home/alice/.xdg/"]
    )
    #expect(linuxXDG == "/home/alice/.xdg/com.acme.Studio")

    let linuxFallback = AppMetadata.preferencesDirectoryPath(
      identifier: "com.acme.Studio",
      platform: .linux,
      environment: ["HOME": "/home/alice"]
    )
    #expect(linuxFallback == "/home/alice/.config/com.acme.Studio")

    // Relative XDG_CONFIG_HOME violates the XDG spec and must fall back to $HOME/.config.
    let linuxRelativeXDG = AppMetadata.preferencesDirectoryPath(
      identifier: "com.acme.Studio",
      platform: .linux,
      environment: ["HOME": "/home/alice", "XDG_CONFIG_HOME": "relative/config"]
    )
    #expect(linuxRelativeXDG == "/home/alice/.config/com.acme.Studio")

    let winAppData = AppMetadata.preferencesDirectoryPath(
      identifier: "com.acme.Studio",
      platform: .windows,
      environment: ["APPDATA": "C:\\Users\\alice\\AppData\\Roaming"]
    )
    #expect(winAppData == "C:\\Users\\alice\\AppData\\Roaming\\com.acme.Studio")

    let winFallback = AppMetadata.preferencesDirectoryPath(
      identifier: "com.acme.Studio",
      platform: .windows,
      environment: ["USERPROFILE": "C:\\Users\\alice"]
    )
    #expect(winFallback == "C:\\Users\\alice\\AppData\\Roaming\\com.acme.Studio")

    // Adversarial identifiers must never introduce traversal (`..`), slashes, or NUL bytes.
    let adversarial = [
      "../../../etc/passwd",
      "a\0b/c\\d..e",
      "...",
      "/",
      "",
    ]
    for raw in adversarial {
      let safe = AppMetadata.sanitizeIdentifier(raw)
      #expect(!safe.isEmpty)
      #expect(!safe.contains(".."))
      #expect(!safe.contains("/"))
      #expect(!safe.contains("\\"))
      #expect(!safe.utf8.contains(0))
      #expect(safe != ".")
    }

    let meta = AppMetadata(identifier: "../../evil\0/path", displayName: "Evil")
    let hostPrefPath = meta.preferencesDirectoryPath(environment: [
      "HOME": "/tmp/sandbox-home",
      "XDG_CONFIG_HOME": "/tmp/sandbox-xdg",
      "APPDATA": "C:\\Sandbox\\AppData",
    ])
    #expect(!hostPrefPath.contains(".."))
    #expect(!hostPrefPath.utf8.contains(0))

    // Windows reserved device names are prefixed safely.
    for reserved in ["CON", "prn", "AUX", "NUL", "com1", "COM9", "lpt1", "LPT9", "nul.app"] {
      let safe = AppMetadata.sanitizeIdentifier(reserved)
      #expect(safe.hasPrefix("app-"))
    }
  }

  @Test("AppMetadata follows symlinks, rejects oversized files, and never hangs on POSIX FIFOs")
  func metadataSymlinkOversizedAndFIFOSafety() throws {
    let root = try Self.makeTempDir(tag: "bounded-io")
    defer { try? FileManager.default.removeItem(atPath: root) }

    // 1. Symlinked serena-metadata.json and serena.json resolve cleanly.
    let targetMeta = AppMetadata(
      identifier: "com.acme.symlinked",
      displayName: "Symlinked App",
      version: "2.0.0",
      build: "20"
    )
    let realMetaPath = "\(root)/real-meta.json"
    try JSONEncoder().encode(targetMeta).write(to: URL(fileURLWithPath: realMetaPath))
    let symBinDir = "\(root)/sym-bin"
    try FileManager.default.createDirectory(atPath: symBinDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: "\(symBinDir)/serena-metadata.json",
      withDestinationPath: "../real-meta.json"
    )
    let resolvedSymMeta = AppMetadata.resolveDefault(
      executablePath: "\(symBinDir)/SymApp",
      workspacePath: root
    )
    #expect(resolvedSymMeta == targetMeta)

    let realManifestPath = "\(root)/real-serena.json"
    try Self.writeUTF8(
      #"{"bundleId":"com.acme.symmanifest","displayName":"SymManifest","version":"3.2.1"}"#,
      to: realManifestPath
    )
    let symWorkspace = "\(root)/sym-workspace"
    try FileManager.default.createDirectory(atPath: symWorkspace, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: "\(symWorkspace)/serena.json",
      withDestinationPath: "../real-serena.json"
    )
    let resolvedSymManifest = AppMetadata.resolveDefault(
      executablePath: "\(root)/missing-bin/SymApp",
      workspacePath: symWorkspace
    )
    #expect(resolvedSymManifest.identifier == "com.acme.symmanifest")
    #expect(resolvedSymManifest.displayName == "SymManifest")

    // 2. Oversized (> 1 MiB) serena-metadata.json is rejected cleanly without OOM.
    let overBinDir = "\(root)/over-bin"
    try FileManager.default.createDirectory(atPath: overBinDir, withIntermediateDirectories: true)
    let oversizedPayload = Data(repeating: 0x20, count: AppMetadata.maxMetadataFileBytes + 64)
    try oversizedPayload.write(to: URL(fileURLWithPath: "\(overBinDir)/serena-metadata.json"))
    let resolvedOver = AppMetadata.resolveDefault(
      executablePath: "\(overBinDir)/OverApp",
      workspacePath: root
    )
    #expect(resolvedOver.identifier == "app.serena.overapp")
    #expect(resolvedOver.displayName == "OverApp")

    // 3. POSIX mkfifo at serena-metadata.json and serena.json does not hang and falls back cleanly.
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let fifoBinDir = "\(root)/fifo-bin"
      let fifoWorkspace = "\(root)/fifo-ws"
      try FileManager.default.createDirectory(atPath: fifoBinDir, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(
        atPath: fifoWorkspace, withIntermediateDirectories: true
      )
      let metaFifo = "\(fifoBinDir)/serena-metadata.json"
      let manifestFifo = "\(fifoWorkspace)/serena.json"
      #expect(metaFifo.withCString { unsafe mkfifo($0, 0o600) } == 0)
      #expect(manifestFifo.withCString { unsafe mkfifo($0, 0o600) } == 0)

      let resolvedFifo = AppMetadata.resolveDefault(
        executablePath: "\(fifoBinDir)/FifoApp",
        workspacePath: fifoWorkspace
      )
      #expect(resolvedFifo.identifier == "app.serena.fifoapp")
      #expect(resolvedFifo.displayName == "FifoApp")
    #endif
  }
}
