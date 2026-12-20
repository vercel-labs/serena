#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension Docs {
  // .spi.yml has one block list: the catalog, then supporting targets in dependency order.
  func targets() throws -> [String] {
    let spi = try String(contentsOf: root.appending(path: ".spi.yml"), encoding: .utf8)
    let lines = spi.split(whereSeparator: \.isNewline).filter {
      let content = $0.drop(while: { $0 == " " })
      return !content.isEmpty && !content.hasPrefix("#")
    }
    let header: [Substring] = [
      "version: 1", "builder:", "  configs:", "    - documentation_targets:",
    ]
    guard !spi.contains("\t"), lines.starts(with: header) else {
      throw Failure("Expected one documentation_targets block in .spi.yml")
    }
    let modules = try lines.dropFirst(header.count).map { line in
      guard let match = line.wholeMatch(of: #/        - ([A-Za-z_][A-Za-z0-9_]*) */#) else {
        throw Failure("Invalid documentation_targets entry in .spi.yml: \(line)")
      }
      return String(match.1)
    }
    guard modules.first == "Serena", modules.count > 1, Set(modules).count == modules.count
    else { throw Failure("Expected Serena and supporting documentation_targets in .spi.yml") }
    return modules
  }

  func build() throws {
    let site = Site(directory: output, base: base)
    try site.check()
    try checkPaths()
    let modules = try targets()
    let docc = try resolveDocC()
    print("Using docc: \(docc)")
    let work = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: work) }
    try stageGraphs(modules, in: work)
    func archive(_ name: String) -> String { work.appending(path: "\(name).doccarchive").path }
    var dependencies: [String] = []
    for module in modules.dropFirst() + ["Serena"] {
      print("Building DocC archive for \(module)...")
      var args = [docc, "convert"]
      if module == "Serena" { args.append(root.appending(path: "Sources/Serena/Serena.docc").path) }
      if strict { args.append("--warnings-as-errors") }
      args += [
        "--fallback-display-name", module, "--fallback-bundle-identifier", "dev.serena.\(module)",
        "--additional-symbol-graph-dir", work.appending(path: "graphs/\(module)").path,
        "--enable-experimental-external-link-support", "--no-transform-for-static-hosting",
        "--output-path", archive(module),
      ]
      try run(args + dependencies)
      dependencies += ["--dependency", archive(module)]
    }
    let combined = archive("Combined")
    try run(
      [docc, "merge"] + modules.map(archive) + [
        "--synthesized-landing-page-name", "Serena", "--synthesized-landing-page-kind", "Package",
        "--output-path", combined,
      ])
    try run([
      docc, "process-archive", "transform-for-static-hosting", combined,
      "--hosting-base-path", base, "--output-path", work.appending(path: "site").path,
    ])
    try prepareEntry(in: work.appending(path: "site"))
    try site.publish(from: work, root: root, prebuilt: prebuilt)
    print("Documentation site built successfully at \(output.path)")
  }

  // DocC leaves the archive root untransformed. Reuse its base-aware package shell
  // for rewrites so each deep link loads the same assets as a static article.
  func prepareEntry(in archive: URL) throws {
    let shell = archive.appending(path: "documentation/index.html")
    guard kind(shell) == .typeRegular,
      kind(archive.appending(path: "documentation/serena/index.html")) == .typeRegular,
      kind(archive.appending(path: "data/documentation/serena.json")) == .typeRegular
    else { throw Failure("Missing DocC package or Serena module page") }
    var html = try String(contentsOf: shell, encoding: .utf8)
    guard let script = html.firstRange(of: "<script"),
      html.contains("src=\"/\(base)/js/"), html.contains("href=\"/\(base)/css/")
    else { throw Failure("Missing DocC assets under /\(base)/") }

    // The DocC router only handles documentation and tutorial paths. Normalize
    // the base URL before it starts, preserving deep links, queries and fragments.
    let landing = """
      <script>
      (() => {
        const root = "/\(base)";
        const path = location.pathname.replace(/\\/$/, "");
        if (path === root || path === root + "/index" || path === root + "/index.html") {
          const destination = root + "/documentation/serena/" + location.search + location.hash;
          history.replaceState(history.state, "", destination);
        }
      })();
      </script>
      """
    html.insert(contentsOf: landing, at: script.lowerBound)
    try Data(html.utf8).write(to: archive.appending(path: "index.html"), options: .atomic)
  }

  func stageGraphs(_ modules: [String], in work: URL) throws {
    let files = FileManager.default
    let raw: URL
    if skipBuild {
      guard let graphs, kind(graphs) == .typeDirectory else {
        throw Failure("--skip-build needs an existing --symbol-graph-dir")
      }
      raw = graphs
    } else {
      // A fresh compiler output path forces SwiftPM to emit even unchanged modules' graphs.
      raw = work.appending(path: "raw")
      try files.createDirectory(at: raw, withIntermediateDirectories: false)
      for module in modules {
        try run([
          "swift", "build", "--package-path", root.path, "--scratch-path", scratch.path,
          "--target", module, "-Xswiftc", "-emit-symbol-graph", "-Xswiftc",
          "-emit-symbol-graph-dir",
          "-Xswiftc", raw.path,
        ])
      }
    }
    func owner(_ name: String) -> String? {
      guard name.hasSuffix(".symbols.json") else { return nil }
      return modules.first { name == "\($0).symbols.json" || name.hasPrefix("\($0)@") }
    }
    let names = try files.contentsOfDirectory(atPath: raw.path).filter { owner($0) != nil }
    let grouped = Dictionary(grouping: names, by: owner)
    for module in modules {
      guard let matches = grouped[module] else {
        throw Failure("Missing symbol graph for module '\(module)' in '\(raw.path)'")
      }
      let stage = work.appending(path: "graphs/\(module)")
      try files.createDirectory(at: stage, withIntermediateDirectories: true)
      for name in matches {
        let source = raw.appending(path: name)
        guard kind(source) == .typeRegular else { throw Failure("Invalid graph: \(source.path)") }
        try files.copyItem(at: source, to: stage.appending(path: name))
      }
    }
    guard !skipBuild, let graphs else { return }
    try files.createDirectory(at: graphs, withIntermediateDirectories: true)
    guard kind(graphs) == .typeDirectory else { throw Failure("Invalid --symbol-graph-dir") }
    let existing = try files.contentsOfDirectory(atPath: graphs.path).filter { owner($0) != nil }
    try replaceGraphs(existing, in: graphs, with: names, from: raw)
  }

  func replaceGraphs(_ existing: [String], in graphs: URL, with names: [String], from raw: URL)
    throws
  {
    let previous = existing.map { graphs.appending(path: $0) }
    guard previous.allSatisfy({ kind($0) == .typeRegular }) else {
      throw Failure("Invalid symbol graph in \(graphs.path)")
    }
    for graph in previous { try FileManager.default.removeItem(at: graph) }
    for name in names {
      try FileManager.default.copyItem(
        at: raw.appending(path: name), to: graphs.appending(path: name))
    }
  }
}
