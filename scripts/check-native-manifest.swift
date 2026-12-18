// Check resolved manifest declarations without fetching any native archives.
#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

struct Manifest: Decodable {
  struct Target: Decodable {
    let type: String
    let name: String
    let url: String?
    let checksum: String?
    let dependencies: [Dependency]
    let settings: [Setting]
  }

  struct Setting: Decodable {
    struct Kind: Decodable {
      struct Value: Decodable { let _0: String }
      struct Flag: Decodable {}
      let define: Value?
      let treatAllWarnings: Value?
      let strictMemorySafety: Flag?
    }
    let kind: Kind
  }

  struct Dependency: Decodable {
    struct Edge: Decodable {
      struct Condition: Decodable {
        let traits: [String]?
        let platformNames: [String]?
      }
      let name: String
      let traits: [String]?
      let platforms: [String]?

      init(from decoder: any Decoder) throws {
        var values = try decoder.unkeyedContainer()
        name = try values.decode(String.self)
        let condition = try values.decodeIfPresent(Condition.self)
        traits = condition?.traits
        platforms = condition?.platformNames
      }
    }
    struct Product: Decodable {
      struct Condition: Decodable { let platformNames: [String]? }
      let name: String
      let platforms: [String]?

      init(from decoder: any Decoder) throws {
        var values = try decoder.unkeyedContainer()
        name = try values.decode(String.self)
        _ = try values.decodeIfPresent(String.self)  // package
        _ = try values.decodeIfPresent([String: String].self)  // module aliases
        platforms = try values.decodeIfPresent(Condition.self)?.platformNames
      }
    }
    let byName: Edge?
    let target: Edge?
    let product: Product?
  }
  let targets: [Target]
}

let release = "deps-2026.12.3"
let base = "https://github.com/vercel-labs/serena/releases/download/\(release)"
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let file = URL(fileURLWithPath: "docs/native/\(release).json")
let pins = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
let libraries = ["SDL3": "CSDL3Bin", "AccessKit": "CAccessKitBin", "WGPU": "CWGPUNativeBin"]
#if os(macOS)
  let host = "macos"
#elseif os(Windows)
  let host = "windows"
#else
  let host = "linux"
#endif

// Check the declared graph even on hosts where the conditional C targets are inactive.
func checkBoundaries(_ targets: [Manifest.Target]) {
  let graph = Dictionary(
    uniqueKeysWithValues: targets.map { target in
      (target.name, target.dependencies.compactMap { ($0.target ?? $0.byName)?.name })
    })
  func closure(of name: String) -> Set<String> {
    precondition(graph[name] != nil, "Missing target \(name)")
    var pending = [name]
    var visited: Set<String> = []
    while let next = pending.popLast() {
      if visited.insert(next).inserted {
        pending.append(contentsOf: graph[next] ?? [])
      }
    }
    return visited
  }

  let native: Set<String> = [
    "SerenaAccessKit", "CAccessKit", "CSerenaAccessKitBridge",
    "SerenaDesktopServices", "CSerenaDesktopServices", "CSDL3", "CSerenaSDL3Bridge",
  ]
  for target in ["SerenaA11y", "SerenaUI", "SerenaTesting", "SerenaInspector"] {
    let leaked = closure(of: target).intersection(native)
    precondition(leaked.isEmpty, "\(target) depends on desktop adapters: \(leaked.sorted())")
  }
  let owners = [
    "CAccessKit": "SerenaAccessKit", "CSerenaAccessKitBridge": "SerenaAccessKit",
    "CSerenaDesktopServices": "SerenaDesktopServices",
    "CSDL3": "SerenaHost", "CSerenaSDL3Bridge": "SerenaHost",
  ]
  let services = targets.first { $0.name == "SerenaDesktopServices" }?.dependencies ?? []
  let bridge = services.compactMap(\.target).first { $0.name == "CSerenaDesktopServices" }
  let subprocess = services.compactMap(\.product).first { $0.name == "Subprocess" }
  precondition(
    Set(bridge?.platforms ?? []) == ["linux", "windows"],
    "Desktop service C calls are specific to Linux and Windows")
  precondition(
    subprocess?.platforms == ["linux"], "Desktop service helper processes are specific to Linux")

  for (bridge, owner) in owners {
    precondition(closure(of: owner).contains(bridge), "\(owner) must own \(bridge)")
    for other in Set(owners.values) where other != owner {
      precondition(!closure(of: other).contains(bridge), "\(other) must not depend on \(bridge)")
    }
  }
}

func check(_ mode: String, platform: String, includeWGPU: Bool = true, off: Bool = false) throws {
  let data = try Data(contentsOf: root.appendingPathComponent("\(mode).json"))
  let targets = try JSONDecoder().decode(Manifest.self, from: data).targets
  checkBoundaries(targets)
  let inspector = targets.first { $0.name == "SerenaInspector" }
  let sockets = inspector?.dependencies.compactMap(\.product).first { $0.name == "NIOPosix" }
  let platforms = Set(sockets?.platforms ?? [])
  precondition(
    platforms.isSuperset(of: ["macos", "ios", "linux", "windows", "android"])
      && !platforms.contains("wasi"),
    "Inspector socket support missing on native platforms or enabled on WASI in \(mode)")
  let expected = libraries.filter { !off && ($0.key != "WGPU" || includeWGPU) }
  let names = Set(targets.filter { $0.type == "binary" }.map(\.name))
  precondition(names == Set(expected.values), "Unexpected binaries in \(mode): \(names)")
  let flags = targets.first { $0.name == "SerenaGPU" }?.settings.map(\.kind) ?? []
  precondition(flags.contains { $0.strictMemorySafety != nil }, "Missing strict memory safety")
  precondition(flags.contains { $0.treatAllWarnings?._0 == "error" }, "Warnings must be errors")
  let definesWGPU = flags.contains { $0.define?._0 == "SERENA_HAS_BUNDLED_WGPU" }
  precondition(definesWGPU == (expected["WGPU"] != nil), "WebGPU flag disagrees with \(mode)")
  for (family, name) in libraries {
    let bridge = targets.first { $0.name == "CSerena\(family)Bridge" }
    guard let edges = bridge?.dependencies.compactMap(\.target) else {
      fatalError("Missing bridge for \(name)")
    }
    guard expected[family] != nil else {
      precondition(edges.isEmpty, "Unexpected dependencies for \(name)")
      continue
    }
    let archive = "Serena\(family)-\(platform).artifactbundle.zip"
    let binary = targets.first { $0.name == name }
    precondition(edges.count == 1 && edges[0].name == name, "Missing edge for \(name)")
    precondition(edges[0].traits == ["Bundled" + family], "Incorrect trait for \(name)")
    precondition(binary?.url == "\(base)/\(archive)", "Wrong URL for \(name)")
    precondition(pins[archive] != nil && binary?.checksum == pins[archive], "Bad pin for \(name)")
  }
}

try check("default", platform: host, includeWGPU: host != "macos")
try check("parity", platform: host)
try check("all", platform: "all")
try check("off", platform: host, off: true)
try check("override", platform: "all", off: true)
print("Verified native downloads and trait conditions on \(host)")
