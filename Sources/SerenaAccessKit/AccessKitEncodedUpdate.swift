package import SerenaA11y
private import SerenaLayout

/// Structured flat + binary C-ABI-ready tree update for AT-SPI, UIA, and NSAccessibility.
package struct AccessKitEncodedUpdate: Sendable, Equatable {
  package static let wireMagic: (UInt8, UInt8, UInt8, UInt8) = (0x53, 0x41, 0x31, 0x31)
  package static let wireVersion: UInt16 = 1
  package static let wireHeaderByteCount = 52
  package static let wireRecordByteCount = 100

  package let sequenceNumber: UInt64
  package let isInitialTree: Bool
  package let rootChanged: Bool
  package let focusChanged: Bool
  package let rootID: SemanticNodeID
  package let focusedID: SemanticNodeID?
  package let nodes: [AccessKitNodeRecord]
  /// Native-only children. The deterministic inspection wire retains document byte offsets.
  internal let textDocuments: [SemanticNodeID: AccessKitTextDocument]
  package let removedNodeIDs: [SemanticNodeID]
  package let childIDs: [SemanticNodeID]
  package let customActionSlices: [AccessKitStringSlice]
  package let customActionNames: [String]
  package let stringTable: [UInt8]
  package let wireBytes: [UInt8]

  /// Safely decodes a UTF-8 `slice` from `stringTable`, returning `nil` if absent or invalid.
  package func string(for slice: AccessKitStringSlice) -> String? {
    guard slice.offset >= 0,
      let start = Int(exactly: slice.offset),
      let len = Int(exactly: slice.length),
      start <= stringTable.count,
      len <= stringTable.count - start
    else {
      return nil
    }
    return String(decoding: stringTable[start..<(start + len)], as: UTF8.self)
  }

  /// Returns the flat child ID slice belonging to `record`.
  package func children(for record: AccessKitNodeRecord) -> ArraySlice<SemanticNodeID> {
    guard let start = Int(exactly: record.children.start),
      let count = Int(exactly: record.children.count),
      start <= childIDs.count,
      count <= childIDs.count - start
    else {
      return []
    }
    return childIDs[start..<(start + count)]
  }

  /// Returns the custom action name slice belonging to `record`.
  package func customActions(for record: AccessKitNodeRecord) -> ArraySlice<String> {
    guard let start = Int(exactly: record.customActions.start),
      let count = Int(exactly: record.customActions.count),
      start <= customActionNames.count,
      count <= customActionNames.count - start
    else {
      return []
    }
    return customActionNames[start..<(start + count)]
  }

  /// Encodes a minimal `SemanticTreeDiff` into flat C-ABI tables and deterministic wire bytes.
  internal static func encode(_ changes: AccessKitTreeDiff, sequenceNumber: UInt64) -> Self {
    let diff = changes.semantic
    let isInitialTree = diff.oldRootID == nil
    var textDocuments: [SemanticNodeID: AccessKitTextDocument] = [:]
    var records: [AccessKitNodeRecord] = []
    records.reserveCapacity(diff.added.count + diff.updated.count)
    var flatChildren: [SemanticNodeID] = []
    var stringTable: [UInt8] = []
    var customActionSlices: [AccessKitStringSlice] = []
    var customActionNames: [String] = []

    let changedNodes = (diff.added + diff.updated).sorted { $0.id < $1.id }
    for node in changedNodes {
      if let document = changes.documents[node.id] { textDocuments[node.id] = document }
      records.append(
        buildRecord(
          node: node,
          focusedID: diff.newFocusedID,
          flatChildren: &flatChildren,
          stringTable: &stringTable,
          customActionSlices: &customActionSlices,
          customActionNames: &customActionNames
        )
      )
    }

    let wire = serializeWire(
      sequenceNumber: sequenceNumber,
      isInitialTree: isInitialTree,
      diff: diff,
      records: records,
      childIDs: flatChildren,
      customActionSlices: customActionSlices,
      stringTable: stringTable
    )

    return Self(
      sequenceNumber: sequenceNumber,
      isInitialTree: isInitialTree,
      rootChanged: diff.rootChanged,
      focusChanged: diff.focusChanged,
      rootID: diff.newRootID,
      focusedID: diff.newFocusedID,
      nodes: records,
      textDocuments: textDocuments,
      removedNodeIDs: diff.removed,
      childIDs: flatChildren,
      customActionSlices: customActionSlices,
      customActionNames: customActionNames,
      stringTable: stringTable,
      wireBytes: wire
    )
  }

  private static func buildRecord(
    node: SemanticNode,
    focusedID: SemanticNodeID?,
    flatChildren: inout [SemanticNodeID],
    stringTable: inout [UInt8],
    customActionSlices: inout [AccessKitStringSlice],
    customActionNames: inout [String]
  ) -> AccessKitNodeRecord {
    let childrenRange = appendChildren(node.children, into: &flatChildren)
    let customStartCount = customActionSlices.count
    let mask = encodeActions(
      node.supportedActions,
      stringTable: &stringTable,
      customActionSlices: &customActionSlices,
      customActionNames: &customActionNames
    )
    let customRange = makeIndexRange(
      start: customStartCount,
      count: customActionSlices.count - customStartCount
    )
    let states =
      focusedID == node.id
      ? node.states.union(.focused)
      : node.states.subtracting(.focused)
    let bounds = LayoutRect(
      x: canonicalFloat(node.bounds.x, clampNonNegative: false),
      y: canonicalFloat(node.bounds.y, clampNonNegative: false),
      width: canonicalFloat(node.bounds.width, clampNonNegative: true),
      height: canonicalFloat(node.bounds.height, clampNonNegative: true)
    )

    return AccessKitNodeRecord(
      id: node.id,
      roleCode: AccessKitRoleCode(semanticRole: node.role),
      statesBits: states.rawValue,
      liveRegionCode: node.liveRegion.rawValue,
      actionMask: mask,
      bounds: bounds,
      setIndex: node.setIndex.map { Int32(clamping: max($0, 0)) } ?? -1,
      setSize: node.setSize.map { Int32(clamping: max($0, 0)) } ?? -1,
      selectionStart: node.textSelection.map { Int32(clamping: max($0.lowerBound, 0)) } ?? -1,
      selectionEnd: node.textSelection.map { Int32(clamping: max($0.upperBound, 0)) } ?? -1,
      key: appendString(node.key, into: &stringTable),
      label: appendString(node.label, into: &stringTable),
      value: appendString(node.value, into: &stringTable),
      description: appendString(node.description, into: &stringTable),
      children: childrenRange,
      customActions: customRange
    )
  }

  private static func canonicalFloat(_ value: Float, clampNonNegative: Bool) -> Float {
    guard value.isFinite else { return 0.0 }
    let adjusted = clampNonNegative ? max(value, 0.0) : value
    return adjusted == 0.0 ? 0.0 : adjusted
  }

  private static func appendChildren(
    _ children: [SemanticNodeID],
    into flatChildren: inout [SemanticNodeID]
  ) -> AccessKitIndexRange {
    let limit = Int(clamping: UInt32.max)
    guard flatChildren.count <= limit,
      children.count <= limit - flatChildren.count,
      let start = UInt32(exactly: flatChildren.count),
      let count = UInt32(exactly: children.count)
    else {
      return AccessKitIndexRange(start: 0, count: 0)
    }
    flatChildren.append(contentsOf: children)
    return AccessKitIndexRange(start: start, count: count)
  }

  private static func makeIndexRange(start: Int, count: Int) -> AccessKitIndexRange {
    guard let s = UInt32(exactly: start), let c = UInt32(exactly: count) else {
      return AccessKitIndexRange(start: 0, count: 0)
    }
    return AccessKitIndexRange(start: s, count: c)
  }

  private static func appendString(
    _ value: String?,
    into table: inout [UInt8]
  ) -> AccessKitStringSlice {
    guard let value else { return .absent }
    let bytes = value.utf8
    let maxSlab = Int(Int32.max)
    guard table.count <= maxSlab,
      bytes.count <= maxSlab - table.count,
      let offset = Int32(exactly: table.count),
      let length = UInt32(exactly: bytes.count)
    else {
      return .absent
    }
    table.append(contentsOf: bytes)
    return AccessKitStringSlice(offset: offset, length: length)
  }

  private static func encodeActions(
    _ actions: [SemanticAction],
    stringTable: inout [UInt8],
    customActionSlices: inout [AccessKitStringSlice],
    customActionNames: inout [String]
  ) -> AccessKitActionMask {
    var mask: AccessKitActionMask = []
    let maxActions = Int(clamping: UInt32.max)
    for action in actions {
      switch action {
      case .press: mask.insert(.press)
      case .focus: mask.insert(.focus)
      case .blur: mask.insert(.blur)
      case .setValue: mask.insert(.setValue)
      case .increment: mask.insert(.increment)
      case .decrement: mask.insert(.decrement)
      case .scrollIntoView: mask.insert(.scrollIntoView)
      case .expand: mask.insert(.expand)
      case .collapse: mask.insert(.collapse)
      case .select: mask.insert(.select)
      case .showContextMenu: mask.insert(.showContextMenu)
      case .custom(let name):
        guard customActionSlices.count < maxActions else { continue }
        let slice = appendString(name, into: &stringTable)
        guard slice.offset >= 0 else { continue }
        customActionSlices.append(slice)
        customActionNames.append(name)
        mask.insert(.hasCustomActions)
      }
    }
    return mask
  }

  private static func serializeWire(
    sequenceNumber: UInt64,
    isInitialTree: Bool,
    diff: SemanticTreeDiff,
    records: [AccessKitNodeRecord],
    childIDs: [SemanticNodeID],
    customActionSlices: [AccessKitStringSlice],
    stringTable: [UInt8]
  ) -> [UInt8] {
    guard let nodeCount = UInt32(exactly: records.count),
      let removedCount = UInt32(exactly: diff.removed.count),
      let childCount = UInt32(exactly: childIDs.count),
      let customCount = UInt32(exactly: customActionSlices.count),
      let stringByteCount = UInt32(exactly: stringTable.count)
    else {
      return []
    }
    var buf: [UInt8] = []
    let capacity =
      wireHeaderByteCount + records.count * wireRecordByteCount
      + (diff.removed.count + childIDs.count + customActionSlices.count) * 8
      + stringTable.count
    buf.reserveCapacity(capacity)
    buf.append(contentsOf: [wireMagic.0, wireMagic.1, wireMagic.2, wireMagic.3])
    appendLE(wireVersion, to: &buf)
    var flags: UInt16 = 0
    if isInitialTree { flags |= 1 << 0 }
    if diff.rootChanged { flags |= 1 << 1 }
    if diff.focusChanged { flags |= 1 << 2 }
    if diff.newFocusedID != nil { flags |= 1 << 3 }
    appendLE(flags, to: &buf)
    appendLE(sequenceNumber, to: &buf)
    appendLE(diff.newRootID.rawValue, to: &buf)
    appendLE(diff.newFocusedID?.rawValue ?? 0, to: &buf)
    appendLE(nodeCount, to: &buf)
    appendLE(removedCount, to: &buf)
    appendLE(childCount, to: &buf)
    appendLE(customCount, to: &buf)
    appendLE(stringByteCount, to: &buf)

    for rec in records { appendRecord(rec, to: &buf) }
    for removedID in diff.removed { appendLE(removedID.rawValue, to: &buf) }
    for childID in childIDs { appendLE(childID.rawValue, to: &buf) }
    for slice in customActionSlices { appendSlice(slice, to: &buf) }
    buf.append(contentsOf: stringTable)
    return buf
  }

  private static func appendRecord(_ rec: AccessKitNodeRecord, to buf: inout [UInt8]) {
    appendLE(rec.id.rawValue, to: &buf)
    buf.append(rec.roleCode.rawValue)
    buf.append(rec.liveRegionCode)
    appendLE(UInt16(0), to: &buf)
    let words: [UInt32] = [
      rec.statesBits, rec.actionMask.rawValue,
      rec.bounds.x.bitPattern, rec.bounds.y.bitPattern,
      rec.bounds.width.bitPattern, rec.bounds.height.bitPattern,
      UInt32(bitPattern: rec.setIndex), UInt32(bitPattern: rec.setSize),
      UInt32(bitPattern: rec.selectionStart), UInt32(bitPattern: rec.selectionEnd),
      UInt32(bitPattern: rec.key.offset), rec.key.length,
      UInt32(bitPattern: rec.label.offset), rec.label.length,
      UInt32(bitPattern: rec.value.offset), rec.value.length,
      UInt32(bitPattern: rec.description.offset), rec.description.length,
      rec.children.start, rec.children.count,
      rec.customActions.start, rec.customActions.count,
    ]
    for word in words { appendLE(word, to: &buf) }
  }

  private static func appendSlice(_ slice: AccessKitStringSlice, to buf: inout [UInt8]) {
    appendLE(UInt32(bitPattern: slice.offset), to: &buf)
    appendLE(slice.length, to: &buf)
  }

  private static func appendLE(_ value: UInt16, to buf: inout [UInt8]) {
    buf.append(UInt8(truncatingIfNeeded: value))
    buf.append(UInt8(truncatingIfNeeded: value >> 8))
  }

  private static func appendLE(_ value: UInt32, to buf: inout [UInt8]) {
    buf.append(UInt8(truncatingIfNeeded: value))
    buf.append(UInt8(truncatingIfNeeded: value >> 8))
    buf.append(UInt8(truncatingIfNeeded: value >> 16))
    buf.append(UInt8(truncatingIfNeeded: value >> 24))
  }

  private static func appendLE(_ value: UInt64, to buf: inout [UInt8]) {
    appendLE(UInt32(truncatingIfNeeded: value), to: &buf)
    appendLE(UInt32(truncatingIfNeeded: value >> 32), to: &buf)
  }
}
