internal import CAccessKit
private import SerenaA11y
private import SerenaLayout

/// Only the coordinator's current operation owner may use or free the native pointer.
/// Callbacks use the generation token and synchronized trampoline, not the handle.
@safe
internal struct AccessKitNativeAdapter: ~Copyable {
  @unsafe let pointer: UnsafeMutableRawPointer
  let token: UInt
  let callbacks: AccessKitActionTrampolineBox

  @unsafe
  init(_ raw: UnsafeMutableRawPointer, token: UInt, callbacks: AccessKitActionTrampolineBox) {
    unsafe self.pointer = unsafe raw
    self.token = token
    self.callbacks = callbacks
  }
}

@safe
internal enum AccessKitNativeDelivery {
  private struct BuildPayload {
    let update: AccessKitEncodedUpdate
    let callbacks: AccessKitActionTrampolineBox
    var didBuild = false
  }

  static func createAdapter(
    driver: AccessKitLiveDriver,
    windowHandle: UInt,
    initialUpdate: AccessKitEncodedUpdate?,
    libraryBox: AccessKitLibraryBox,
    procs: AccessKitNativeProcs
  ) -> AccessKitNativeAdapter? {
    let trampolineBox = AccessKitActionTrampolineBox(
      driver: driver,
      initialUpdate: initialUpdate,
      procs: procs
    )
    guard
      let token = AccessKitCallbacks.register(
        trampolineBox, library: .init(box: libraryBox, procs: procs)
      )
    else { return nil }
    let rawCtx = unsafe UnsafeMutableRawPointer(bitPattern: token)
    let rawAdapter: UnsafeMutableRawPointer? = unsafe withExtendedLifetime(libraryBox) {
      #if os(Linux)
        return unsafe procs.platformAdapterNew(
          Self.initialTreeTrampoline,
          rawCtx,
          Self.actionHandlerTrampoline,
          rawCtx,
          Self.deactivationTrampoline,
          rawCtx
        )
      #elseif os(macOS) || os(Windows)
        guard let rawWindow = unsafe UnsafeMutableRawPointer(bitPattern: windowHandle) else {
          return nil
        }
        return unsafe procs.platformAdapterNew(
          rawWindow,
          Self.initialTreeTrampoline,
          rawCtx,
          Self.actionHandlerTrampoline,
          rawCtx
        )
      #else
        return nil
      #endif
    }
    guard let adapterPtr = unsafe rawAdapter else {
      AccessKitCallbacks.unregister(token)
      return nil
    }
    return unsafe AccessKitNativeAdapter(adapterPtr, token: token, callbacks: trampolineBox)
  }

  static func freeAdapter(
    _ adapter: consuming AccessKitNativeAdapter,
    libraryBox: AccessKitLibraryBox,
    procs: AccessKitNativeProcs
  ) {
    AccessKitCallbacks.unregister(adapter.token)
    withExtendedLifetime(libraryBox) {
      unsafe procs.platformAdapterFree(adapter.pointer)
    }
  }

  static func pushUpdate(
    _ update: AccessKitEncodedUpdate,
    libraryBox: AccessKitLibraryBox,
    procs: AccessKitNativeProcs,
    adapter: borrowing AccessKitNativeAdapter
  ) -> Bool {
    withExtendedLifetime(libraryBox) {
      var payload = BuildPayload(update: update, callbacks: adapter.callbacks)
      return withUnsafeMutablePointer(to: &payload) { ptr in
        let rawCtx = UnsafeMutableRawPointer(ptr)
        #if os(Linux)
          unsafe procs.platformAdapterUpdateIfActive(
            adapter.pointer, Self.buildTreeUpdateTrampoline, rawCtx
          )
          return unsafe ptr.pointee.didBuild
        #elseif os(macOS) || os(Windows)
          guard let raise = unsafe procs.platformQueuedEventsRaise else {
            return false
          }
          let events = unsafe procs.platformAdapterUpdateIfActive(
            adapter.pointer, Self.buildTreeUpdateTrampoline, rawCtx
          )
          if let events = unsafe events {
            unsafe raise(events)
          }
          return unsafe ptr.pointee.didBuild
        #else
          return false
        #endif
      }
    }
  }

  internal static func decodeTranslatedAction(
    _ request: serena_accesskit_action_request
  ) -> (actionCode: UInt32, targetID: UInt64, textValue: String?, numericValue: Double?) {
    let actionCode = UInt32(unsafe request.action)
    let targetID = unsafe request.target
    let hasData = unsafe request.has_data != 0
    let hasString = unsafe request.has_string_value != 0
    let hasNumeric = unsafe request.has_numeric_value != 0
    let rawNumeric = unsafe request.numeric_value
    let textValue: String? =
      if hasData, hasString, let cStr = unsafe request.string_value {
        unsafe String(cString: cStr)
      } else {
        nil
      }
    let numericValue: Double? =
      if hasData, hasNumeric, rawNumeric.isFinite {
        rawNumeric
      } else {
        nil
      }
    return (actionCode, targetID, textValue, numericValue)
  }

  internal static func decodeActionPayloadForTesting(
    action: UInt8,
    target: UInt64,
    hasData: Bool,
    stringValue: String?,
    hasNumericValue: Bool,
    numericValue: Double
  ) -> (actionCode: UInt32, targetID: UInt64, textValue: String?, numericValue: Double?) {
    if let stringValue {
      return stringValue.withCString { cStr in
        let req = unsafe serena_accesskit_action_request(
          action: action,
          target: target,
          has_data: hasData ? 1 : 0,
          has_string_value: 1,
          has_numeric_value: hasNumericValue ? 1 : 0,
          string_value: cStr,
          numeric_value: numericValue
        )
        return unsafe decodeTranslatedAction(req)
      }
    }
    let req = unsafe serena_accesskit_action_request(
      action: action,
      target: target,
      has_data: hasData ? 1 : 0,
      has_string_value: 0,
      has_numeric_value: hasNumericValue ? 1 : 0,
      string_value: nil,
      numeric_value: numericValue
    )
    return unsafe decodeTranslatedAction(req)
  }

  private static let initialTreeTrampoline: AccessKitNativeProcs.TreeUpdateFactoryFn = { rawCtx in
    guard let rawCtx = unsafe rawCtx else { return nil }
    let box = AccessKitCallbacks.context(UInt(bitPattern: rawCtx))
    return unsafe box?.activate()
  }

  private static let actionHandlerTrampoline: AccessKitNativeProcs.ActionHandlerFn = {
    rawRequest, rawCtx in
    guard let rawRequest = unsafe rawRequest, let rawCtx = unsafe rawCtx else { return }
    let token = UInt(bitPattern: rawCtx)
    guard let box = AccessKitCallbacks.context(token) else {
      unsafe AccessKitCallbacks.freeLateRequest(rawRequest, token: token)
      return
    }
    var translated = unsafe serena_accesskit_action_request()
    unsafe serena_accesskit_translate_action_request(rawRequest, &translated)
    let decoded = unsafe decodeTranslatedAction(translated)
    unsafe box.procs.actionRequestFree(rawRequest)
    guard let driver = box.actionTarget else { return }
    guard
      let action = driver.translateActionCode(
        decoded.actionCode,
        targetID: decoded.targetID,
        textValue: decoded.textValue,
        numericValue: decoded.numericValue
      )
    else { return }
    let callback = driver.nativeOpLock.withLock { slot -> AccessKitActionCallback? in
      guard slot.activeToken == token else { return nil }
      return slot.actionCallback
    }
    callback?(action)
  }

  private static let deactivationTrampoline: AccessKitNativeProcs.DeactivationHandlerFn = { raw in
    guard let raw = unsafe raw else { return }
    AccessKitCallbacks.context(UInt(bitPattern: raw))?.deactivate()
  }

  private static let buildTreeUpdateTrampoline: AccessKitNativeProcs.TreeUpdateFactoryFn = {
    rawCtx in
    guard let rawCtx = unsafe rawCtx else { return nil }
    let payloadPtr = unsafe rawCtx.assumingMemoryBound(to: BuildPayload.self)
    let update = unsafe payloadPtr.pointee.update
    let callbacks = unsafe payloadPtr.pointee.callbacks
    let delivery = callbacks.updateForFactory(update)
    guard let built = unsafe buildNativeTreeUpdate(from: delivery, procs: callbacks.procs) else {
      preconditionFailure("AccessKit failed to allocate a required tree update")
    }
    unsafe payloadPtr.pointee.didBuild = true
    return unsafe built
  }

  static func buildNativeTreeUpdate(
    from update: AccessKitEncodedUpdate,
    procs: AccessKitNativeProcs
  ) -> UnsafeMutableRawPointer? {
    let focusID = (update.focusedID ?? update.rootID).rawValue
    let count = update.textDocuments.values.reduce(update.nodes.count) { $0 + $1.ids.count }
    guard
      let treeUpdate = unsafe procs.treeUpdateWithCapacityAndFocus(
        UInt(count),
        focusID
      )
    else {
      return nil
    }
    unsafe buildNodes(from: update, procs: procs) { id, node in
      unsafe procs.treeUpdatePushNode(treeUpdate, id, node)
    }
    if update.isInitialTree || update.rootChanged {
      if let treePtr = unsafe procs.treeNew(update.rootID.rawValue) {
        unsafe procs.treeUpdateSetTree(treeUpdate, treePtr)
      }
    }
    return unsafe treeUpdate
  }

}

extension AccessKitNativeDelivery {
  /// The receiver takes ownership of each complete node exactly once.
  @unsafe
  static func buildNodes(
    from update: AccessKitEncodedUpdate, procs: AccessKitNativeProcs,
    push: (UInt64, UnsafeMutableRawPointer) -> Void
  ) {
    for record in update.nodes {
      guard let nodePtr = unsafe procs.nodeNew(record.roleCode.nativeAccessKitRole) else {
        preconditionFailure("Missing native AccessKit node")
      }
      unsafe procs.nodeSetBounds(nodePtr, rect(record.bounds))
      if record.liveRegionCode != 0 {
        unsafe procs.nodeSetLive(nodePtr, record.liveRegionCode)
      }
      if let label = update.string(for: record.label) {
        label.withCString { cLabel in
          unsafe procs.nodeSetLabel(nodePtr, cLabel)
        }
      }
      if let value = update.string(for: record.value) {
        nativeValue(value).withCString { cValue in
          unsafe procs.nodeSetValue(nodePtr, cValue)
        }
      }
      if (record.statesBits & SemanticStates.disabled.rawValue) != 0 {
        unsafe procs.nodeSetDisabled(nodePtr)
      }
      if (record.statesBits & SemanticStates.selected.rawValue) != 0 {
        unsafe procs.nodeSetSelected(nodePtr, true)
      } else if record.actionMask.contains(.select) {
        unsafe procs.nodeSetSelected(nodePtr, false)
      }
      unsafe applyActionMask(record.actionMask, to: nodePtr, procs: procs)
      if let document = update.textDocuments[record.id] {
        unsafe buildRuns(document, record: record, parent: nodePtr, procs: procs, push: push)
      }
      for childID in update.children(for: record) {
        unsafe procs.nodePushChild(nodePtr, childID.rawValue)
      }
      unsafe push(record.id.rawValue, nodePtr)
    }
  }

  @unsafe
  private static func buildRuns(
    _ document: AccessKitTextDocument, record: AccessKitNodeRecord,
    parent: UnsafeMutableRawPointer, procs: AccessKitNativeProcs,
    push: (UInt64, UnsafeMutableRawPointer) -> Void
  ) {
    let text = procs.text
    for (index, run) in document.layout.runs.enumerated() {
      guard let child = unsafe procs.nodeNew(AccessKitRoleCode.textRun.nativeAccessKitRole) else {
        preconditionFailure("Missing native AccessKit text run")
      }
      let id = document.ids[index].rawValue
      unsafe procs.nodePushChild(parent, id)
      unsafe procs.nodeSetBounds(child, rect(run.bounds))
      nativeValue(run.value).withCString { unsafe procs.nodeSetValue(child, $0) }
      unsafe text.setDirection(child, run.rightToLeft ? 1 : 0)
      if run.continuesLine {
        unsafe text.setPrevious(child, document.ids[index - 1].rawValue)
      }
      if index + 1 < document.ids.count, document.layout.runs[index + 1].continuesLine {
        unsafe text.setNext(child, document.ids[index + 1].rawValue)
      }
      // AccessKit copies each slice synchronously. Empty vectors default to empty on new nodes.
      run.lengths.withUnsafeBufferPointer { buffer in
        if let base = buffer.baseAddress {
          unsafe text.setLengths(child, buffer.count, base)
        }
      }
      run.wordStarts.withUnsafeBufferPointer { buffer in
        if let base = buffer.baseAddress {
          unsafe text.setWordStarts(child, buffer.count, base)
        }
      }
      if !run.positions.isEmpty {
        run.positions.withUnsafeBufferPointer { buffer in
          if let base = buffer.baseAddress {
            unsafe text.setPositions(child, buffer.count, base)
          }
        }
        run.widths.withUnsafeBufferPointer { buffer in
          if let base = buffer.baseAddress {
            unsafe text.setWidths(child, buffer.count, base)
          }
        }
      }
      unsafe push(id, child)
    }
    if let selection = document.selection(start: record.selectionStart, end: record.selectionEnd) {
      let anchor = selection.anchor
      let focus = selection.focus
      let value = serena_accesskit_raw_text_selection(
        anchor: .init(node: anchor.id.rawValue, character_index: anchor.character),
        focus: .init(node: focus.id.rawValue, character_index: focus.character))
      unsafe text.setSelection(parent, value)
    }
  }

  // A NUL would truncate the native value and invalidate the run's byte counts.
  private static func nativeValue(_ value: String) -> String {
    guard value.utf8.contains(0) else { return value }
    return String(decoding: value.utf8.map { $0 == 0 ? 32 : $0 }, as: UTF8.self)
  }

  private static func rect(_ bounds: LayoutRect) -> serena_accesskit_rect {
    serena_accesskit_rect(
      x0: Double(bounds.x), y0: Double(bounds.y),
      x1: Double(bounds.x) + Double(bounds.width), y1: Double(bounds.y) + Double(bounds.height))
  }

  private static func applyActionMask(
    _ mask: AccessKitActionMask,
    to nodePtr: UnsafeMutableRawPointer,
    procs: AccessKitNativeProcs
  ) {
    let pairs: [(AccessKitActionMask, AccessKitCActionCode)] = [
      (.press, .click),
      (.select, .click),
      (.focus, .focus),
      (.blur, .blur),
      (.setValue, .setValue),
      (.increment, .increment),
      (.decrement, .decrement),
      (.scrollIntoView, .scrollIntoView),
      (.collapse, .collapse),
      (.expand, .expand),
      (.showContextMenu, .showContextMenu),
    ]
    for (flag, code) in pairs where mask.contains(flag) {
      unsafe procs.nodeAddAction(nodePtr, UInt8(code.rawValue))
    }
  }
}
