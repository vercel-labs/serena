import SerenaCore
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Repository Import Policy & Zero-Objective-C Audit")
struct ImportPolicyAuditTests {
  private static let repoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  /// Apple / legacy frameworks banned across every module including macOS leaf targets.
  private static let globallyBannedModules: Set<String> = [
    "UIKit", "Cocoa", "CoreFoundation", "CoreText", "CoreAnimation", "Combine", "SwiftUI",
    "ObjectiveC", "AVFoundation", "CoreMedia", "CoreVideo", "FoundationNetworking",
    "FoundationXML",
  ]

  /// Platform-leaf Apple frameworks permitted strictly inside their assigned macOS leaf target
  /// behind `#if os(macOS)` / `#if canImport(...)` guards with non-public (`internal`/`private`)
  /// import visibility so zero Apple types leak across module boundaries.
  private static let leafAllowlist: [String: Set<String>] = [
    "SerenaMetal": ["Metal", "QuartzCore", "CoreGraphics", "IOSurface"],
    "SerenaMetalInterop": ["Metal", "IOSurface"],
    "SerenaMacWindow": ["AppKit", "QuartzCore"],
    "SerenaMacShell": [
      "AppKit", "Carbon", "Security", "UniformTypeIdentifiers", "UserNotifications", "AudioToolbox",
    ],
    "SerenaMacWebView": ["AppKit", "WebKit", "Network"],
  ]

  private static let cStdlibModules: Set<String> = [
    "Darwin", "Glibc", "Musl", "Android", "WinSDK", "ucrt", "WASILibc",
  ]

  private static let restrictedAppleModules: Set<String> = [
    "AppKit", "Metal", "QuartzCore", "CoreGraphics", "WebKit", "Network", "IOSurface",
    "Carbon", "Security", "UniformTypeIdentifiers", "UserNotifications", "AudioToolbox",
  ]

  @Test("Zero Objective-C (.m) or macOS stub (*_stub.c) files remain in Sources/")
  func zeroObjectiveCFilesInSources() throws {
    let sourcesDir = Self.repoRoot.appendingPathComponent("Sources")
    let files = try Self.collectFiles(under: sourcesDir)
    var violations: [String] = []
    for rel in files {
      if rel.hasSuffix(".m") || rel.hasSuffix(".mm") || rel.hasSuffix("_stub.c")
        || rel.contains("serena_mac_")
      {
        violations.append("Forbidden Objective-C / macOS C-stub file: Sources/\(rel)")
      }
    }
    #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
  }

  @Test("Implementation files are Swift except in designated C leaves")
  func implementationLanguageAudit() throws {
    for root in ["Sources", "Examples", "Plugins", "Macros", "Tools"] {
      let files = try Self.collectFiles(under: Self.repoRoot.appendingPathComponent(root))
      let violations = files.map { "\(root)/\($0)" }.filter { !Self.isAllowedFile($0) }
      #expect(violations.isEmpty, "Unexpected non-Swift files: \(violations)")
    }
  }

  @Test("C exceptions are target-specific and do not permit other languages")
  func implementationLanguageNegativeCases() {
    for path in [
      "Sources/CSDL3Extra/helper.c", "Sources/SerenaUI/include/helper.h",
      "Sources/SerenaCore/module.modulemap", "Sources/CSDL3/helper.C", "Sources/CSDL3/api.cpp",
      "Examples/CSDL3/main.c", "Plugins/helper.py", "Macros/bridge.mm", "Tools/API/main.rs",
      "Sources/SerenaGPU/shader.wgsl", "Sources/CSDL3/gpu.cu", "Sources/CWebGPU/include/file.inc",
      "Sources/SerenaCore/Package.resolved", "Tools/runner",
    ] {
      #expect(!Self.isAllowedFile(path))
    }
    #expect(Self.isAllowedFile("Examples/Demo/Resources/icon.svg"))
    #expect(Self.isAllowedFile("Tools/API/Package.resolved"))
  }

  private static let cLeaves: Set<Substring> = [
    "CAccessKit", "CSDL3", "CWebGPU", "CSerenaAccessKitBridge", "CSerenaAlloc", "CSerenaFonts",
    "CSerenaDesktopServices", "CSerenaMainLoopSignals", "CSerenaWindowsMainLoop",
    "CSerenaSDL3Bridge", "CSerenaSymbols", "CSerenaWebView", "CSerenaWGPUBridge",
  ]

  private static let resourceExtensions: Set<String> = [
    "md", "markdown", "tutorial", "txt", "json", "jsonl", "plist", "bin", "ttf", "otf",
    "png", "jpg", "jpeg", "webp", "gif", "svg", "ico", "icns", "pdf", "mp4", "caf",
  ]

  private static func isAllowedFile(_ path: String) -> Bool {
    if path.hasSuffix(".swift") { return true }
    if path == "Tools/WindowsMainLoopSpike/SerenaWindowsProbe.c"
      || path == "Tools/WindowsMainLoopSpike/include/SerenaWindowsProbe.h"
    {
      return true
    }
    if path.hasSuffix("/Package.resolved") {
      let root = repoRoot.appendingPathComponent(path).deletingLastPathComponent()
      return FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path)
    }
    guard let dot = path.lastIndex(of: ".") else { return false }
    let ext = path[path.index(after: dot)...]
    if ext == "c" || ext == "h" || ext == "modulemap" {
      let parts = path.split(separator: "/", maxSplits: 2)
      return parts.count == 3 && parts[0] == "Sources" && cLeaves.contains(parts[1])
    }
    return resourceExtensions.contains(ext.lowercased())
  }

  @Test("All Sources/ and Examples/ Swift files satisfy import policy and portable Foundation")
  func swiftImportPolicyAudit() throws {
    var violations: [String] = []
    for rootName in ["Sources", "Examples"] {
      let dir = Self.repoRoot.appendingPathComponent(rootName)
      let files = try Self.collectFiles(under: dir).filter { $0.hasSuffix(".swift") }
      for rel in files {
        let fullRel = "\(rootName)/\(rel)"
        let url = dir.appendingPathComponent(rel)
        let text = try String(contentsOf: url, encoding: .utf8)
        violations += Self.auditFile(relativePath: fullRel, contents: text)
      }
    }
    #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
  }

  internal enum GuardKind {
    case feIf
    case feElse
    case platformGuard(String)
    case other
  }

  internal struct ParsedImport {
    let module: String
    let isNonExportedLeafImport: Bool
    let isPrivateImport: Bool
  }

  static func auditFile(relativePath: String, contents: String) -> [String] {
    let path = relativePath.split(separator: "/", omittingEmptySubsequences: false)
    let isSourceSwift =
      path.count >= 3 && path[0] == "Sources" && relativePath.hasSuffix(".swift")
      && !path.contains("..") && !path.contains(".") && !path.contains("")
    let sourceModule = isSourceSwift ? String(path[1]) : ""
    var violations: [String] = []
    var importPrefix = ""
    var scanner = SourceScanner()
    var guardStack: [GuardKind] = []
    let lines = contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)

    for (index, rawLine) in lines.enumerated() {
      let lineNumber = index + 1
      let trimmed = scanner.code(in: rawLine).trimmingASCIIWhitespace()
      Self.updateGuardStack(trimmed: trimmed, stack: &guardStack)

      if sourceModule == "SerenaUI" && Self.containsWord("unsafe", in: trimmed) {
        violations.append(
          "\(relativePath):\(lineNumber): SerenaUI must stay free of `unsafe` expressions"
        )
      }

      for part in trimmed.split(separator: ";") {
        let statement = String(part).trimmingASCIIWhitespace()
        guard !statement.isEmpty else { continue }
        guard let parsed = Self.parseImport(from: statement, prefix: &importPrefix) else {
          continue
        }
        if let reason = violation(
          for: parsed, sourceModule: sourceModule, relativePath: relativePath, guards: guardStack
        ) {
          violations.append("\(relativePath):\(lineNumber): \(reason)")
        }
      }
    }
    return violations
  }

  private static func violation(
    for parsed: ParsedImport, sourceModule: String, relativePath: String, guards: [GuardKind]
  ) -> String? {
    let module = parsed.module
    if sourceModule == "SerenaUI" && cStdlibModules.contains(module) {
      return "SerenaUI must not import C stdlib \(module)"
    }
    if globallyBannedModules.contains(module) {
      return "forbidden framework import: \(module)"
    }
    if module == "CSerenaWindowsMainLoop" || module == "CSerenaMainLoopSignals" {
      let windows = module == "CSerenaWindowsMainLoop"
      let file = windows ? "MainLoopOwner.swift" : "MainLoopLinuxSignals.swift"
      let platform = windows ? "os(Windows)" : "os(Linux)"
      guard relativePath == "Sources/SerenaMainLoop/\(file)", parsed.isPrivateImport,
        Self.guardsGuarantee(guards, allowed: [platform])
      else { return "restricted native main loop import \(module)" }
      return nil
    }
    if module == "Foundation" {
      let insideFEElse = guards.contains {
        if case .feElse = $0 { return true }
        return false
      }
      if insideFEElse { return nil }
      if Self.mainLoopFoundationLeaves.contains(relativePath) {
        return Self.mainLoopImportViolation(for: parsed, guards: guards, requireCanImport: false)
      }
      return "bare import Foundation; guard with #if canImport(FoundationEssentials) ... #else"
    }

    let isAppleFramework = restrictedAppleModules.contains(module)
    switch module {
    case "Dispatch":
      if Self.mainLoopDispatchLeaves.contains(relativePath) {
        return Self.mainLoopImportViolation(for: parsed, guards: guards, requireCanImport: true)
      }
      let isBlockingIO = isBlockingFileIO(relativePath)
      let isHeadlessMain = relativePath == "Sources/SerenaAppTooling/AppRunner+HeadlessMain.swift"
      guard isBlockingIO || isHeadlessMain || leafAllowlist[sourceModule] != nil else {
        return "import Dispatch is restricted to blocking I/O, headless main, SerenaMainLoop"
          + " leaves and macOS leaves"
      }
    case "FoundationInternationalization":
      guard sourceModule == "SerenaI18n" else {
        return "import \(module) is restricted to SerenaI18n"
      }
    default:
      guard isAppleFramework else { return nil }
      guard leafAllowlist[sourceModule]?.contains(module) == true else {
        return "import \(module) is restricted to its designated macOS leaf target"
      }
    }

    guard parsed.isNonExportedLeafImport else {
      return "leaf import \(module) must be non-public (internal/private) without @_exported"
    }
    let availability = "canImport(\(module))"
    let allowed: Set<String> = isAppleFramework ? [availability, "os(macOS)"] : [availability]
    if Self.guardsGuarantee(guards, allowed: allowed) { return nil }
    let expected = isAppleFramework ? "\(availability) or #if os(macOS)" : availability
    return "import \(module) must be guarded by #if \(expected)"
  }

  internal static func guardsGuarantee(_ guards: [GuardKind], allowed: Set<String>) -> Bool {
    guards.contains {
      guard case .platformGuard(let condition) = $0 else { return false }
      return Self.conditionGuaranteesPlatform(condition, allowed: allowed)
    }
  }
}

extension ImportPolicyAuditTests {
  private static func containsWord(_ word: String, in text: String) -> Bool {
    let haystack = Array(text.utf8)
    let needle = Array(word.utf8)
    guard needle.count <= haystack.count else { return false }
    func isIdent(_ b: UInt8) -> Bool {
      (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
        || (b >= 0x30 && b <= 0x39) || b == 0x5F
    }
    var i = 0
    while i <= haystack.count - needle.count {
      var matched = true
      for j in 0..<needle.count where haystack[i + j] != needle[j] {
        matched = false
        break
      }
      if matched {
        let leftOK = i == 0 || !isIdent(haystack[i - 1])
        let rightIdx = i + needle.count
        let rightOK = rightIdx == haystack.count || !isIdent(haystack[rightIdx])
        if leftOK && rightOK { return true }
      }
      i += 1
    }
    return false
  }

  /// A positive, allowed guard must hold on every side of `||`.
  private static func conditionGuaranteesPlatform(
    _ rawExpr: String, allowed: Set<String>
  ) -> Bool {
    let expr = Self.stripOuterParens(rawExpr)
    guard !expr.isEmpty, Self.hasBalancedParens(expr) else { return false }
    let disjuncts = Self.splitTopLevel(expr, separator: "||")
    if disjuncts.count > 1 {
      return disjuncts.allSatisfy { Self.conditionGuaranteesPlatform($0, allowed: allowed) }
    }
    let conjuncts = Self.splitTopLevel(expr, separator: "&&")
    if conjuncts.count > 1 {
      guard !conjuncts.contains(where: \.isEmpty) else { return false }
      return conjuncts.contains { Self.conditionGuaranteesPlatform($0, allowed: allowed) }
    }
    if expr.hasPrefix("!") { return false }
    return allowed.contains(expr)
  }

  private static func hasBalancedParens(_ text: String) -> Bool {
    var depth = 0
    for ch in text {
      if ch == "(" {
        depth += 1
      } else if ch == ")" {
        depth -= 1
        if depth < 0 { return false }
      }
    }
    return depth == 0
  }

  private static func stripOuterParens(_ input: String) -> String {
    var s = input.trimmingASCIIWhitespace()
    while s.hasPrefix("(") && s.hasSuffix(")") {
      var depth = 0
      var wrapsWhole = true
      for (i, ch) in s.enumerated() {
        if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }
        if depth == 0 && i < s.count - 1 {
          wrapsWhole = false
          break
        }
      }
      guard wrapsWhole else { break }
      s = String(s.dropFirst().dropLast()).trimmingASCIIWhitespace()
    }
    return s
  }

  private static func splitTopLevel(_ input: String, separator: String) -> [String] {
    let chars = Array(input)
    let sep = Array(separator)
    var out: [String] = []
    var current = ""
    var depth = 0
    var i = 0
    var split = false
    while i < chars.count {
      if chars[i] == "(" {
        depth += 1
        current.append(chars[i])
        i += 1
      } else if chars[i] == ")" {
        depth = max(0, depth - 1)
        current.append(chars[i])
        i += 1
      } else if depth == 0 && i + sep.count <= chars.count
        && Array(chars[i..<(i + sep.count)]) == sep
      {
        out.append(current.trimmingASCIIWhitespace())
        current = ""
        split = true
        i += sep.count
      } else {
        current.append(chars[i])
        i += 1
      }
    }
    let tail = current.trimmingASCIIWhitespace()
    if split || !tail.isEmpty { out.append(tail) }
    return out
  }

  private static func updateGuardStack(trimmed: String, stack: inout [GuardKind]) {
    guard trimmed.first == "#" else { return }
    let directive = trimmed.prefix { $0 == "#" || $0.isLetter }
    if directive == "#if" {
      stack.append(Self.classifyCondition(String(trimmed.dropFirst(directive.count))))
    } else if directive == "#elseif", !stack.isEmpty {
      stack[stack.count - 1] = Self.classifyCondition(String(trimmed.dropFirst(directive.count)))
    } else if directive == "#else", !stack.isEmpty {
      if case .feIf = stack[stack.count - 1] {
        stack[stack.count - 1] = .feElse
      } else {
        stack[stack.count - 1] = .other
      }
    } else if directive == "#endif", !stack.isEmpty {
      stack.removeLast()
    }
  }

  private static func classifyCondition(_ expr: String) -> GuardKind {
    let clean = expr.trimmingASCIIWhitespace()
    if clean == "canImport(FoundationEssentials)" {
      return .feIf
    }
    return clean.isEmpty ? .other : .platformGuard(clean)
  }

  private static func isBlockingFileIO(_ path: String) -> Bool {
    let base = "Sources/SerenaCore/BlockingFileIO"
    if path == base + ".swift" { return true }
    guard path.hasPrefix(base + "+"), path.hasSuffix(".swift") else { return false }
    let suffix = path.dropFirst(base.count + 1).dropLast(".swift".count)
    return !suffix.isEmpty && !suffix.contains("/")
  }

  // Attributes, visibility, the import keyword and the module can occupy separate lines.
  private static func parseImport(from statement: String, prefix: inout String) -> ParsedImport? {
    let line = prefix + statement
    prefix = ""
    let tokens = line.split(whereSeparator: \.isWhitespace)
    var idx = 0
    var isExported = false
    while idx < tokens.count && tokens[idx].hasPrefix("@") {
      if tokens[idx] == "@_exported" { isExported = true }
      idx += 1
    }
    var explicitlyScoped = false
    var isPrivate = false
    let modifiers: Set<Substring> = ["public", "package", "internal", "private", "fileprivate"]
    if idx < tokens.count && modifiers.contains(tokens[idx]) {
      isPrivate = tokens[idx] == "private"
      explicitlyScoped = isPrivate || tokens[idx] == "internal"
      idx += 1
    }
    if idx == tokens.count {
      prefix = line + " "
      return nil
    }
    guard tokens[idx] == "import" else { return nil }
    idx += 1
    let kinds: Set<Substring> = [
      "typealias", "struct", "class", "enum", "protocol", "let", "var", "func",
    ]
    if idx < tokens.count && kinds.contains(tokens[idx]) {
      idx += 1
    }
    guard idx < tokens.count else {
      prefix = line + " "
      return nil
    }
    let name = tokens[idx].drop(while: { $0 == "`" })
    let module = name.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
    guard !module.isEmpty else { return nil }
    return ParsedImport(
      module: String(module),
      isNonExportedLeafImport: explicitlyScoped && !isExported,
      isPrivateImport: isPrivate && !isExported
    )
  }

  /// Mask literals and comments before splitting statements. Interpolations resume Swift code
  /// and may contain nested strings with their own raw delimiters.
  private struct SourceScanner {
    private struct Literal {
      let closing: [UInt8]
      let escape: [UInt8]
      var interpolationDepth = 0
    }

    private var literals: [Literal] = []
    private var commentDepth = 0

    mutating func code(in line: Substring) -> String {
      let bytes = Array(line.utf8)
      var out: [UInt8] = []
      out.reserveCapacity(bytes.count)
      var i = 0
      while i < bytes.count {
        let byte = bytes[i]
        if let literal = literals.last, literal.interpolationDepth == 0 {
          if byte == 0x22 && bytes[i...].starts(with: literal.closing) {
            i += literal.closing.count
            literals.removeLast()
          } else if byte == 0x5C && bytes[i...].starts(with: literal.escape) {
            i += literal.escape.count
            if i < bytes.count && bytes[i] == 0x28 {
              literals[literals.count - 1].interpolationDepth = 1
            }
            i += 1
          } else {
            i += 1
          }
          continue
        }

        if byte == 0x2F && i + 1 < bytes.count && bytes[i + 1] == 0x2A {
          commentDepth += 1
          out.append(0x20)
          i += 2
        } else if commentDepth > 0 {
          if byte == 0x2A && i + 1 < bytes.count && bytes[i + 1] == 0x2F {
            commentDepth -= 1
            i += 2
          } else {
            i += 1
          }
        } else if byte == 0x2F && i + 1 < bytes.count && bytes[i + 1] == 0x2F {
          break
        } else if byte == 0x22 {
          let hashes = Array(out.reversed().prefix { $0 == 0x23 })
          out.removeLast(hashes.count)
          out.append(0x20)
          let quotes = bytes[i...].starts(with: [0x22, 0x22, 0x22]) ? 3 : 1
          let closing = Array(repeating: UInt8(0x22), count: quotes) + hashes
          literals.append(Literal(closing: closing, escape: [0x5C] + hashes))
          i += quotes
        } else {
          if !literals.isEmpty {
            if byte == 0x28 { literals[literals.count - 1].interpolationDepth += 1 }
            if byte == 0x29 { literals[literals.count - 1].interpolationDepth -= 1 }
          }
          out.append(byte)
          i += 1
        }
      }
      return String(decoding: out, as: UTF8.self)
    }
  }

  private static func collectFiles(under root: URL) throws -> [String] {
    var result: [String] = []
    let fm = FileManager.default
    let rootPath = root.standardizedFileURL.path
    guard fm.fileExists(atPath: rootPath) else { return [] }
    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    var stack: [String] = [rootPath]
    while let current = stack.popLast() {
      let names = try fm.contentsOfDirectory(atPath: current)
      for name in names where !name.hasPrefix(".") {
        let full = current.hasSuffix("/") ? current + name : current + "/" + name
        let attrs = try fm.attributesOfItem(atPath: full)
        if (attrs[.type] as? FileAttributeType) == .typeDirectory {
          stack.append(full)
        } else if full.hasPrefix(prefix) {
          result.append(String(full.dropFirst(prefix.count)))
        }
      }
    }
    return result.sorted()
  }
}
