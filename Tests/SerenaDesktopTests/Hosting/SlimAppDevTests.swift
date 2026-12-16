import SerenaA11y
import SerenaCore
import SerenaDesktop
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

private struct Phase45SlimPreviewView: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Text(colorScheme == .dark ? "slim-theme:dark" : "slim-theme:light")
  }
}

@AppActor
private struct Phase45SlimPreviewApp: App {
  var body: some Scene {
    WindowGroup("Default Slim Title") {
      Phase45SlimPreviewView()
    }
    .defaultSize(width: 640, height: 480)
    .preferredColorScheme(.light)
  }
}

@Suite("Slim App Dev-Mode Overrides", .serialized)
struct SlimAppDevTests {
  @Test("SlimAppDevOverrides resolves SERENA_DEV_* env variables via SerenaConfiguration")
  func resolvesEnvironmentOverrides() {
    let resolved = SerenaConfiguration.withValues([
      "SERENA_DEV_TITLE": "  Env Dev Title  ",
      "SERENA_DEV_THEME": "DARK",
      "SERENA_DEV_SIZE": "1024x640",
    ]) {
      SlimAppDevOverrides.resolve(arguments: [])
    }

    #expect(resolved.title == "Env Dev Title")
    #expect(resolved.colorScheme == .dark)
    #expect(resolved.size == SlimAppWindowSize(width: 1024, height: 640))
    #expect(resolved.width == 1024)
    #expect(resolved.height == 640)
    #expect(!resolved.isEmpty)
  }

  @Test("SlimAppDevOverrides resolves CLI flags (--flag value & --flag=value) and ignores unknown")
  func resolvesCLIFlags() {
    let split = SlimAppDevOverrides.resolve(
      arguments: [
        "--unrelated", "foo",
        "--title", "CLI Title",
        "--theme", "light",
        "--size", "1280X720",
        "--",
        "--title", "Ignored Post Terminator",
        "--theme", "dark",
        "--size", "800x600",
      ],
      config: [:]
    )
    #expect(split.title == "CLI Title")
    #expect(split.colorScheme == .light)
    #expect(split.size == SlimAppWindowSize(width: 1280, height: 720))

    let equals = SlimAppDevOverrides.resolve(
      arguments: ["--title=Inline Title", "--theme=Dark", "--size=900x540"],
      config: [:]
    )
    #expect(equals.title == "Inline Title")
    #expect(equals.colorScheme == .dark)
    #expect(equals.size == SlimAppWindowSize(width: 900, height: 540))
  }

  @Test("CLI flags take precedence over env vars per field while preserving unset env fields")
  func cliPrecedenceOverEnv() {
    let resolved = SerenaConfiguration.withValues([
      "SERENA_DEV_TITLE": "Env Title",
      "SERENA_DEV_THEME": "light",
      "SERENA_DEV_SIZE": "1024x640",
    ]) {
      SlimAppDevOverrides.resolve(arguments: ["--title", "CLI Title", "--theme=dark"])
    }

    #expect(resolved.title == "CLI Title")
    #expect(resolved.colorScheme == .dark)
    #expect(resolved.size == SlimAppWindowSize(width: 1024, height: 640))
  }

  @Test("SlimAppDevOverrides clamps valid positive sizes to 120...8192 and rejects invalid inputs")
  func clampingAndInvalidRejection() {
    let clampedLow = SlimAppDevOverrides.resolve(arguments: ["--size", "40x80"], config: [:])
    #expect(clampedLow.size == SlimAppWindowSize(width: 120, height: 120))

    let clampedHigh = SlimAppDevOverrides.resolve(
      arguments: ["--size", "12000x9999"], config: [:]
    )
    #expect(clampedHigh.size == SlimAppWindowSize(width: 8_192, height: 8_192))

    let invalidSizes = [
      "",
      "   ",
      "1024",
      "1024x",
      "x640",
      "1024x640x2",
      "0x640",
      "1024x0",
      "-100x640",
      "1024x-400",
      "NaNx640",
      "1024xNaN",
      "infx640",
      "-infx640",
      "1024x+inf",
      "1024.5x640",
      "abcxdef",
      "999999999999999999999999x640",
    ]
    for raw in invalidSizes {
      #expect(SlimAppDevOverrides.parseSize(raw) == nil, "Expected rejection for '\(raw)'")
      let resolved = SlimAppDevOverrides.resolve(arguments: ["--size", raw], config: [:])
      #expect(resolved.size == nil)
    }

    let invalidThemes = ["", "auto", "system", "high-contrast", "light dark", "dark\0"]
    for raw in invalidThemes {
      #expect(SlimAppDevOverrides.parseTheme(raw) == nil, "Expected rejection for '\(raw)'")
    }

    let invalidTitles = ["", "   ", "bad\0title", "line1\nline2", "tab\there", "del\u{007F}char"]
    for raw in invalidTitles {
      #expect(SlimAppDevOverrides.parseTitle(raw) == nil, "Expected rejection for '\(raw)'")
    }

    // Dangling flags without values do not crash and yield empty overrides.
    #expect(SlimAppDevOverrides.resolve(arguments: ["--title"], config: [:]).isEmpty)
    #expect(SlimAppDevOverrides.resolve(arguments: ["--theme"], config: [:]).isEmpty)
    #expect(SlimAppDevOverrides.resolve(arguments: ["--size"], config: [:]).isEmpty)
  }

  @Test("DesktopAppLauncher applies SERENA_DEV_* overrides to initial window config and theme")
  func desktopLauncherAppliesSlimDevOverridesEndToEnd() async throws {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)

    let capturedConfig = Mutex<WindowConfig?>(nil)
    let capturedLabels = Mutex<[String]>([])
    let controller = DesktopAppController()
    let options = DesktopLaunchOptions(
      preferNativeWebGPU: false,
      visible: false,
      enableAccessibility: false, useMockLaunchContext: true
    )

    _ = try await runOffCooperativePool(name: "test.p45.slimdev") {
      try SerenaConfiguration.withValues([
        "SERENA_DEV_TITLE": "Live Dev Preview",
        "SERENA_DEV_THEME": "dark",
        "SERENA_DEV_SIZE": "1024x640",
      ]) {
        try DesktopAppLauncher.run(
          makeApp: { Phase45SlimPreviewApp() },
          options: options,
          controller: controller,
          windowFactory: { cfg in
            capturedConfig.withLock { $0 = cfg }
            return MockDesktopWindowHost(config: cfg)
          },
          onWindowsReady: { handles in
            if let handle = handles.first {
              let tree = await handle.appHost.semanticTree
              let labels = tree.nodes.values.compactMap(\.label)
              capturedLabels.withLock { $0 = labels }
            }
            controller.requestStop()
          }
        )
      }
    }

    let cfg = try #require(capturedConfig.withLock { $0 })
    #expect(cfg.title == "Live Dev Preview")
    #expect(cfg.width == 1024)
    #expect(cfg.height == 640)
    #expect(capturedLabels.withLock { $0 }.contains("slim-theme:dark"))
  }
}
