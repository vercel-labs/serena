// swift-tools-version: 6.4

import PackageDescription

let apps = [
  ("serena-hub-reference", "SerenaHubReference"),
  ("serena-trail", "SerenaTrail"),
  ("serena-press", "SerenaPress"),
  ("serena-beat", "SerenaBeat"),
  ("serena-showcase", "SerenaShowcase"),
  ("serena-agent-workspace", "SerenaAgentWorkspace"),
  ("serena-studio", "SerenaStudio"),
  ("serena-mail", "SerenaMail"),
  ("serena-settings", "SerenaSettings"),
  ("serena-launcher", "SerenaLauncher"),
  ("serena-voice-hud", "SerenaVoiceHUD"),
]

let strictSettings: [SwiftSetting] = [
  .treatAllWarnings(as: .error),
  .strictMemorySafety(),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("ImmutableWeakCaptures"),
]

func appTarget(_ name: String) -> Target {
  var dependencies: [Target.Dependency] = [
    .product(name: "Serena", package: "serena"),
    .product(name: "SerenaAppTooling", package: "serena"),
  ]
  if [
    "SerenaShowcase", "SerenaHubReference", "SerenaMail", "SerenaSettings", "SerenaLauncher",
    "SerenaStudio",
  ].contains(name) {
    dependencies.append(.product(name: "SerenaKit", package: "serena"))
  }
  if name == "SerenaStudio" || name == "SerenaShowcase" {
    dependencies.append(.product(name: "SerenaInspector", package: "serena"))
  }
  if name == "SerenaShowcase" || name == "SerenaLauncher" {
    dependencies.append(.product(name: "SerenaMotion", package: "serena"))
  }
  if ["SerenaLauncher", "SerenaVoiceHUD", "SerenaTrail"].contains(name) {
    dependencies.append(.product(name: "SerenaRender", package: "serena"))
  }
  if name == "SerenaHubReference" {
    dependencies += [
      .product(name: "SerenaCode", package: "serena"),
      .product(name: "SerenaMarkdown", package: "serena"),
      .product(name: "SerenaMermaid", package: "serena"),
      .product(name: "SerenaCharts", package: "serena"),
      .product(name: "SerenaWebView", package: "serena"),
    ]
  }
  if name == "SerenaStudio" {
    dependencies += [
      .product(name: "SerenaCode", package: "serena"),
      .product(name: "SerenaMarkdown", package: "serena"),
      .product(name: "SerenaMermaid", package: "serena"),
      .product(name: "ArgumentParser", package: "swift-argument-parser"),
      .product(name: "Logging", package: "swift-log"),
      .product(name: "NIOCore", package: "swift-nio"),
      .product(name: "NIOHTTP1", package: "swift-nio"),
      .product(name: "NIOPosix", package: "swift-nio"),
      .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
      .product(name: "Subprocess", package: "swift-subprocess"),
      .product(name: "SystemPackage", package: "swift-system"),
    ]
  }
  return .executableTarget(
    name: name,
    dependencies: dependencies,
    path: name,
    resources: name == "SerenaHubReference" ? [.copy("Geist")] : [],
    swiftSettings: strictSettings
  )
}

let appTests = ["Trail", "Press", "Beat", "Mail", "VoiceHUD", "Studio", "HubReference", "Showcase"]
  .map { app in
    var dependencies: [Target.Dependency] = [
      .target(name: "Serena\(app)"),
      .product(name: "Serena", package: "serena"),
      .product(name: "SerenaTesting", package: "serena"),
      .product(name: "SerenaRender", package: "serena"),
    ]
    if app == "Mail" || app == "Showcase" {
      dependencies.append(.product(name: "SerenaKit", package: "serena"))
    }
    if app == "Studio" {
      dependencies.append(.product(name: "SerenaAppTooling", package: "serena"))
      dependencies.append(.product(name: "Subprocess", package: "swift-subprocess"))
    }
    return Target.testTarget(
      name: "\(app)Tests",
      dependencies: dependencies,
      swiftSettings: strictSettings
    )
  }

let package = Package(
  name: "SerenaExamples",
  platforms: [.macOS("27.0")],
  products: apps.map { .executable(name: $0.0, targets: [$0.1]) },
  dependencies: [
    .package(name: "serena", path: ".."),
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.0"),
    .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.13.0"),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.0", traits: []),
    .package(url: "https://github.com/apple/swift-system.git", from: "1.9.0"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.17.0"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.0"),
  ],
  targets: apps.map { appTarget($0.1) } + appTests + [
    .testTarget(
      name: "KitTests",
      dependencies: [
        .product(name: "SerenaKit", package: "serena"),
        .product(name: "Serena", package: "serena"),
        .product(name: "SerenaTesting", package: "serena"),
        .product(name: "SerenaRender", package: "serena"),
      ],
      swiftSettings: strictSettings
    ),
    .testTarget(
      name: "SerenaBrowserTests",
      dependencies: [
        .product(name: "Serena", package: "serena"),
        .product(name: "SerenaWebView", package: "serena"),
        .product(name: "SerenaTesting", package: "serena"),
      ],
      swiftSettings: strictSettings
    ),
    .testTarget(
      name: "DiagnosticsTests",
      dependencies: [
        .product(name: "Serena", package: "serena"),
        .product(name: "SerenaPerf", package: "serena"),
        .product(name: "SerenaTesting", package: "serena"),
      ],
      swiftSettings: strictSettings
    ),
    .target(
      name: "MainActorSDKFixture",
      dependencies: [],
      path: "MainActorSDKFixture",
      swiftSettings: strictSettings
    ),
    .testTarget(
      name: "SerenaConsumerTests",
      dependencies: [
        .product(name: "Serena", package: "serena"),
        .target(name: "MainActorSDKFixture"),
        .product(name: "Subprocess", package: "swift-subprocess"),
      ],
      swiftSettings: strictSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
