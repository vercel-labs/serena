internal import SerenaA11y

/// Run IDs live only in the native projection. Updating a field replaces its child list,
/// retiring runs when lines disappear, a field becomes secure, or its subtree is removed.
internal struct AccessKitTextDocument: Sendable, Equatable {
  let layout: SemanticTextLayout
  let ids: [SemanticNodeID]

  struct Position: Equatable {
    let id: SemanticNodeID
    let character: Int
  }

  static func project(
    _ nodes: [SemanticNodeID: SemanticNode]
  ) -> [SemanticNodeID: AccessKitTextDocument] {
    let editors = nodes.values.filter {
      ($0.role == .textField || $0.role == .multilineTextField)
        && $0.textSelection != nil && $0.value != nil
    }.sorted { $0.id < $1.id }
    var result: [SemanticNodeID: AccessKitTextDocument] = [:]
    var allocated: Set<SemanticNodeID> = []
    for editor in editors {
      guard let value = editor.value else { continue }
      let layout: SemanticTextLayout
      if let shape = editor.textLayout, shape.source.utf8.elementsEqual(value.utf8) {
        layout = shape
      } else if let plain = SemanticTextLayout(source: value, fallbackBounds: editor.bounds) {
        layout = plain
      } else {
        continue
      }
      // Start at a deterministic permutation of the owner. Reserve all reachable app IDs
      // first, including unchanged nodes omitted from this delta and synthetic inline links.
      var candidate = editor.id.rawValue &* 0x9E37_79B9_7F4A_7C15
      let ids = layout.runs.map { _ in
        repeat {
          candidate &+= 1
        } while nodes[SemanticNodeID(candidate)] != nil
          || !allocated.insert(SemanticNodeID(candidate)).inserted
        return SemanticNodeID(candidate)
      }
      result[editor.id] = Self(layout: layout, ids: ids)
    }
    return result
  }

  func selection(start: Int32, end: Int32) -> (anchor: Position, focus: Position)? {
    guard start >= 0, end >= start else { return nil }
    let lower = position(at: Int(start), upstream: start == end && layout.upstream)
    let upper = start == end ? lower : position(at: Int(end), upstream: true)
    return layout.head == Int(start) ? (upper, lower) : (lower, upper)
  }

  private func position(at offset: Int, upstream: Bool) -> Position {
    let runs = layout.runs
    var index = 0
    while index + 1 < runs.count {
      let run = runs[index]
      if offset < run.end || (offset == run.end && upstream && !run.endsParagraph) { break }
      index += 1
    }
    let run = runs[index]
    var byte = run.start
    var character = 0
    for length in run.lengths {
      byte += Int(length)
      if byte > offset { break }
      character += 1
    }
    return Position(id: ids[index], character: character)
  }
}

/// The native provider projects text children for every reachable editor before comparing
/// snapshots. A new application node can displace a run ID owned by an unchanged editor.
internal struct AccessKitTreeDiff {
  let semantic: SemanticTreeDiff
  let documents: [SemanticNodeID: AccessKitTextDocument]

  init(from previous: SemanticTree?, to next: SemanticTree) {
    let before = previous.map(SemanticTreeProjection.init)
    let after = SemanticTreeProjection(next)
    let previousDocuments = before.map { AccessKitTextDocument.project($0.nodes) } ?? [:]
    let documents = AccessKitTextDocument.project(after.nodes)
    self.semantic = .diff(from: before, to: after) { id in
      previousDocuments[id]?.ids != documents[id]?.ids
    }
    self.documents = documents
  }
}
