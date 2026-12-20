import Testing

@testable import Docs

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite
struct DocsTests {
  let files = FileManager.default
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  func write(_ text: String, _ name: String) throws {
    let url = root.appending(path: name)
    try files.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  @Test func combinedSiteAndPrebuiltBundle() throws {
    defer { try? files.removeItem(at: root) }
    try write(
      """
      // swift-tools-version: 6.4
      import PackageDescription
      let package = Package(name: "Fixture", platforms: [.macOS("27.0")], targets: [
        .target(name: "Serena", dependencies: ["Guide"]), .target(name: "Guide")
      ])
      """, "Package.swift")
    try writeTargets(["Serena", "Guide"])
    try write("public struct Example {}", "Sources/Serena/Example.swift")
    try write("# ``Serena``\n\nSee ``/Guide/Chapter``.", "Sources/Serena/Serena.docc/Serena.md")
    try write("public struct Chapter {}", "Sources/Guide/Chapter.swift")
    try write("brief", "llms.txt")
    try write("guide", "llms-full.txt")
    try write(
      """
      {"headers":[{"source":"/llms.txt","headers":[{"key":"X-Test","value":"yes"}]}],
      "rewrites":[{"source":"/docs/documentation/:path*","destination":"/docs/index.html"}]}
      """, "vercel.json")
    try homepageFixture()
    try write("keep", "site/other")
    try write("keep", "external/Other.symbols.json")
    try write("stale", "external/Guide@Extra.symbols.json")
    let args = [
      "--out-dir", root.appending(path: "site").path,
      "--scratch-path", root.appending(path: "swift build").path,
      "--symbol-graph-dir", root.appending(path: "external").path,
      "--strict", "--vercel-prebuilt", "--hosting-base-path", "/api/v1.0/",
    ]
    try Docs(root: root, arguments: args).build()
    #expect(kind(root.appending(path: "external/Guide@Extra.symbols.json")) == nil)
    try Docs(root: root, arguments: args + ["--skip-build"]).build()
    for name in [
      "site/other", "site/api/v1.0/index.html", "site/llms.txt", "site/llms-full.txt",
      "site/api/v1.0/documentation/serena/index.html", "external/Other.symbols.json",
      ".vercel/output/static/api/v1.0/index.html", ".vercel/output/static/llms-full.txt",
    ] {
      #expect(kind(root.appending(path: name)) == .typeRegular, "Missing \(name)")
    }
    try checkHomepage()
    try checkDocumentationEntry()
    let config = try String(
      contentsOf: root.appending(path: ".vercel/output/config.json"), encoding: .utf8)
    #expect(config.contains(#"^/api/v1\\.0/documentation(?:/.*)?/?$"#))
    #expect(config.contains(#"/api/v1.0/index.html"#))
    #expect(config.filter { !$0.isWhitespace }.contains(#""X-Test":"yes""#))
    let bundle = Site(
      directory: root.appending(path: ".vercel/output"), base: "static/api/v1.0", bundle: true)
    try bundle.check()
    try write("unrelated", ".vercel/output/static/api/llms.txt")
    #expect(throws: Failure.self) { try bundle.check() }
    try files.removeItem(at: root.appending(path: ".vercel/output/static/api/llms.txt"))
    try write("# ``Serena``\n\nSee ``Nowhere``.", "Sources/Serena/Serena.docc/Serena.md")
    #expect(throws: Failure.self) {
      try Docs(root: root, arguments: args + ["--skip-build"]).build()
    }
    #expect(kind(root.appending(path: "site/api/v1.0/index.html")) == .typeRegular)
    let site = Site(directory: root.appending(path: "site"), base: "api/v1.0")
    try site.check()
    try write("sentinel", "site/llms.txt")
    #expect(throws: Failure.self) { try site.check() }
    let marker = try String(contentsOf: root.appending(path: "site/llms.txt"), encoding: .utf8)
    #expect(marker == "sentinel")
  }

  @Test(arguments: [
    "site", "site/api", "site/api/docs", "site/llms.txt", "site/vercel.json", "site/index.html",
    "site/home",
  ])
  func danglingSymlinks(_ path: String) throws {
    defer { try? files.removeItem(at: root) }
    let site = Site(directory: root.appending(path: "site"), base: "api/docs")
    let link = root.appending(path: path)
    try files.createDirectory(
      at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "elsewhere"))
    #expect(throws: Failure.self) { try site.check() }
    #expect(kind(link) == .typeSymbolicLink)
  }

  @Test func protectsUnrecognizedDirectoriesAndSidecars() throws {
    defer { try? files.removeItem(at: root) }
    for base in ["llms.txt", "LLMS-full.TXT/test", "vercel.json", "index.html", "home/x"] {
      #expect(throws: Failure.self) { try Site(directory: root, base: base).check() }
    }
    try write("user-owned", "docs/linkable-entities.json")
    try write("user-owned", ".vercel/output/file")
    #expect(throws: Failure.self) { try Site(directory: root, base: "docs").check() }
    let bundle = Site(
      directory: root.appending(path: ".vercel/output"), base: "static/docs",
      bundle: true)
    #expect(throws: Failure.self) { try bundle.check() }
    try write("user-owned", "llms-full.txt")
    #expect(throws: Failure.self) { try Site(directory: root, base: "other").check() }
  }

  func writeTargets(_ names: [String]) throws {
    let header = """
      version: 1
      builder:
        configs:
          # Catalog first, then supporting targets.
          - documentation_targets:
      """
    try write(header + names.map { "\n        - \($0)" }.joined(), ".spi.yml")
  }

  @Test func publicLibraryTargets() throws {
    struct Manifest: Decodable {
      struct Product: Decodable {
        struct Kind: Decodable { let library: [String]? }
        let type: Kind
        let targets: [String]
      }
      let products: [Product]
    }
    defer { try? files.removeItem(at: root) }
    let repo = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../..").standardizedFileURL
    let data = try run(
      ["swift", "package", "--scratch-path", root.path, "dump-package"], in: repo, quiet: true)
    let products = try JSONDecoder().decode(Manifest.self, from: data).products
    let libraries = products.filter { $0.type.library != nil }.flatMap(\.targets)
    let targets = try Docs(root: repo, arguments: []).targets()
    #expect(Set(targets) == Set(libraries))
  }

  @Test func targetOrder() throws {
    defer { try? files.removeItem(at: root) }
    let targets = ["Serena", "SerenaI18n", "Guide"]
    try writeTargets(targets)
    #expect(try Docs(root: root, arguments: []).targets() == targets)
  }

  @Test(arguments: [
    ["Guide", "Serena"], ["Serena"], ["Serena", "../Guide"], ["Serena", "Guide", "Guide"],
    ["Serena", "Guide", "1Invalid"], ["Serena", "Guide\n        MissingDash"],
    ["Serena", "Guide\n    - documentation_targets:\n        - Extra"],
  ])
  func targetNames(_ targets: [String]) throws {
    defer { try? files.removeItem(at: root) }
    try writeTargets(targets)
    #expect(throws: Failure.self) { try Docs(root: root, arguments: []).targets() }
  }

  @Test(arguments: ["static/config.json", "static/api/llms.txt", "llms-full.txt"])
  func bundleRejectsMisplacedSidecars(_ path: String) throws {
    defer { try? files.removeItem(at: root) }
    let bundle = Site(directory: root, base: "static/api/docs", bundle: true)
    try write("unrelated", path)
    #expect(throws: Failure.self) { try bundle.check() }
  }

  @Test func overlappingDirectories() throws {
    defer { try? files.removeItem(at: root) }
    let output = root.appending(path: "site")
    try files.createDirectory(at: output, withIntermediateDirectories: true)
    try files.createSymbolicLink(at: root.appending(path: "alias"), withDestinationURL: output)
    let args = ["--out-dir", output.path, "--symbol-graph-dir"]
    for name in ["site", "site/docs/graphs", "alias/subdir", "alias", "."] {
      let docs = try Docs(root: root, arguments: args + [root.appending(path: name).path])
      #expect(throws: Failure.self) { try docs.checkPaths() }
    }
    let sibling = args + [root.appending(path: "site-graphs").path]
    try Docs(root: root, arguments: sibling).checkPaths()
    let inside = sibling + ["--scratch-path", root.appending(path: "alias/docs/swiftpm").path]
    #expect(throws: Failure.self) { try Docs(root: root, arguments: inside).checkPaths() }
    try Docs(root: root, arguments: inside + ["--skip-build"]).checkPaths()
    let vercel = ["--vercel-prebuilt", "--out-dir", root.appending(path: ".vercel/output").path]
    #expect(throws: Failure.self) { try Docs(root: root, arguments: vercel).checkPaths() }
  }

  @Test func refusesLiveSourceAndOutputSymlinks() throws {
    defer { try? files.removeItem(at: root) }
    try write("{}", "vercel.json")
    try write("brief", "llms.txt")
    let link = root.appending(path: "llms-full.txt")
    try files.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "llms.txt"))
    let site = Site(directory: root.appending(path: "out"), base: "docs")
    let work = root.appending(path: "work")
    try write("{}", "work/site/linkable-entities.json")
    #expect(throws: Failure.self) { try site.publish(from: work, root: root, prebuilt: false) }
    #expect(kind(site.directory) == nil)
    try files.createSymbolicLink(at: site.directory, withDestinationURL: work)
    #expect(throws: Failure.self) { try site.check() }
    #expect(kind(link) == .typeSymbolicLink)
  }

  @Test(arguments: [true, false])
  func graphPreflight(_ symlink: Bool) throws {
    defer { try? files.removeItem(at: root) }
    let names = ["Guide.symbols.json", "Guide@Other.symbols.json"]
    try write("cached", names[0])
    let second = root.appending(path: names[1])
    if symlink {
      try files.createSymbolicLink(at: second, withDestinationURL: root.appending(path: names[0]))
    } else {
      try files.createDirectory(at: second, withIntermediateDirectories: true)
    }
    let docs = try Docs(root: root, arguments: [])
    #expect(throws: Failure.self) { try docs.replaceGraphs(names, in: root, with: [], from: root) }
    let first = try String(contentsOf: root.appending(path: names[0]), encoding: .utf8)
    #expect(first == "cached")
    #expect(kind(second) == (symlink ? .typeSymbolicLink : .typeDirectory))
  }

  @Test func graphIsolation() throws {
    defer { try? files.removeItem(at: root) }
    let docs = try Docs(root: root, arguments: ["--skip-build", "--symbol-graph-dir", root.path])
    try write("{}", "Guide.symbols.json")
    try write("{}", "Guide@Swift.symbols.json")
    try write("{}", "GuideExtra.symbols.json")
    let work = root.appending(path: "work")
    #expect(throws: Failure.self) { try docs.stageGraphs(["Missing"], in: work) }
    try docs.stageGraphs(["Guide"], in: work)
    let stage = work.appending(path: "graphs/Guide")
    let names = try files.contentsOfDirectory(atPath: stage.path)
    #expect(Set(names) == ["Guide.symbols.json", "Guide@Swift.symbols.json"])
  }

  @Test(arguments: [
    "/", "//docs", "a//b", "./x", "a/../x", "a%20b", "a#b", "a?b", "a*", "home", "/Home/guide/",
    "index.html", "INDEX.HTML/nested", "vercel.json", "llms.txt/x",
  ])
  func unsafeBase(_ path: String) {
    #expect(throws: Failure.self) {
      try Docs(root: URL(filePath: "."), arguments: ["--hosting-base-path", path])
    }
  }
}
