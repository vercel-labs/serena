import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - Blocker 1 Fixtures (Unmount While Sheet Presented)

@AppActor
@Observable
private final class UnmountSheetModel {
  var showHost = true
  var showSheet = true
  var dismissCount = 0
}

private struct UnmountSheetHostView: View {
  @Bindable var model: UnmountSheetModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if model.showHost {
        Text("Host")
          .id("unmount-sheet-host")
          .sheet(
            isPresented: $model.showSheet,
            onDismiss: { model.dismissCount += 1 },
            content: { Text("Presented Sheet").id("unmount-sheet-body") }
          )
      } else {
        Text("Gone").id("unmount-sheet-gone")
      }
    }
    .frame(width: 420, height: 280)
  }
}

// MARK: - Blocker 2 Fixtures (ObservedSubtree Portal ContainedNodeIDs)

@AppActor
@Observable
private final class ObservedSheetModel {
  var showSheet = true
  var note = ""
  var actionCount = 0
}

private struct ObservedSheetPortalView: View {
  @Bindable var model: ObservedSheetModel

  var body: some View {
    ObservedSubtree(id: "obs-sheet-sub") {
      Text("Owner")
        .id("obs-sheet-owner")
        .sheet(isPresented: $model.showSheet) {
          VStack(alignment: .leading, spacing: 8) {
            TextField("Note", text: $model.note).id("obs-sheet-field")
            Button("Save") { model.actionCount += 1 }.id("obs-sheet-save")
          }
        }
    }
    .frame(width: 480, height: 320)
  }
}

// MARK: - Blocker 7a Fixtures (Back-to-Back Escape on Stacked Presentations)

@AppActor
@Observable
private final class StackedEscapeModel {
  var showSheet = true
  var showAlert = false
  var showPopover = false
  var sheetDismissCount = 0
}

private struct StackedEscapeDemoView: View {
  @Bindable var model: StackedEscapeModel

  var body: some View {
    Text("Root")
      .frame(width: 480, height: 320)
      .id("stack-esc-root")
      .sheet(
        isPresented: $model.showSheet,
        onDismiss: { model.sheetDismissCount += 1 },
        content: {
          VStack(alignment: .leading, spacing: 8) {
            Button("Pop") { model.showPopover = true }
              .id("stack-esc-pop-btn")
              .popover(isPresented: $model.showPopover) {
                Text("Top Popover").id("stack-esc-popover")
              }
          }
          .id("stack-esc-sheet")
          .alert("Top Alert", isPresented: $model.showAlert) {
            Button("OK") {}.id("stack-esc-alert-ok")
          }
        }
      )
  }
}

// MARK: - Regression Tests

extension PresentationsTests {
  @Test("Unmounting a host view while its sheet is presented fires onDismiss exactly once")
  @AppActor
  func sheetUnmountWhilePresentedFiresOnDismissOnce() async throws {
    let model = UnmountSheetModel()
    let host = await SerenaAppHost.start(
      root: UnmountSheetHostView(model: model),
      width: 420,
      height: 280
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "unmount-sheet-body") != nil)
    #expect(model.dismissCount == 0)

    // Unmount host while sheet is still presented -> onDismiss fires once post-commit.
    model.showHost = false
    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.semanticTree.node(forKey: "unmount-sheet-body") == nil)
    #expect(model.dismissCount == 1)

    // Subsequent commits must not double-fire onDismiss.
    _ = try await host.commitAndRender(at: 0.04)
    #expect(model.dismissCount == 1)

    // Remount dismissed (showSheet == false) then unmount -> must not fire onDismiss.
    model.showSheet = false
    model.showHost = true
    _ = try await host.commitAndRender(at: 0.06)
    model.showHost = false
    _ = try await host.commitAndRender(at: 0.08)
    #expect(model.dismissCount == 1)
  }

  @Test("ObservedSubtree invalidates for focus, button press, and TextField edits inside a sheet")
  @AppActor
  func observedSubtreeInvalidatesPortalSheetFocusPressAndTextField() async throws {
    let model = ObservedSheetModel()
    let host = await SerenaAppHost.start(
      root: ObservedSheetPortalView(model: model),
      width: 480,
      height: 320
    )

    _ = try await host.commitAndRender(at: 0.0)
    let evals0 = host.evaluationCount(forSubtree: "obs-sheet-sub")

    // 1. Focusing the field invalidates its observed subtree and paints an outset ring.
    #expect(await host.invokeSemanticAction(.focus, on: "obs-sheet-field") == true)
    _ = try await host.commitAndRender(at: 0.02)
    let evalsAfterFocus = host.evaluationCount(forSubtree: "obs-sheet-sub")
    #expect(evalsAfterFocus > evals0)
    let focusedDesc = try #require(
      Self.findDescriptor(key: "obs-sheet-field", in: host.lowerDescriptor())
    )
    #expect(focusedDesc.visual.borderWidth == 1)
    #expect(focusedDesc.visual.focusRingWidth > 0)

    // 2. Type into TextField inside portal sheet -> updates model and rendered semantic value.
    try await host.dispatch(
      .key(KeyEvent(code: .h, text: "h", isDown: true, timestamp: 0.04)),
      at: 0.04
    )
    try await host.dispatch(
      .key(KeyEvent(code: .i, text: "i", isDown: true, timestamp: 0.05)),
      at: 0.05
    )
    _ = try await host.commitAndRender(at: 0.06)
    #expect(model.note == "hi")
    #expect(host.semanticTree.node(forKey: "obs-sheet-field")?.value == "hi")

    // 3. Pointer down on Save button -> invalidates ObservedSubtree & applies pressed opacity.
    let saveRect = try #require(host.layoutRect(forKey: "obs-sheet-save"))
    let savePt = SIMD2<Float>(saveRect.x + 8, saveRect.y + saveRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: savePt, button: .primary, phase: .down, timestamp: 0.08)),
      at: 0.08
    )
    _ = try await host.commitAndRender(at: 0.09)
    let pressedBtn = try #require(await host.presentedNode(forKey: "obs-sheet-save"))
    #expect(abs(pressedBtn.opacity - 0.85) < 0.01)

    try await host.dispatch(
      .pointer(PointerEvent(position: savePt, button: .primary, phase: .up, timestamp: 0.10)),
      at: 0.10
    )
    _ = try await host.commitAndRender(at: 0.11)
    #expect(model.actionCount == 1)
    let releasedBtn = try #require(await host.presentedNode(forKey: "obs-sheet-save"))
    #expect(abs(releasedBtn.opacity - 1.0) < 0.01)
  }

  private static func findDescriptor(key: String, in node: NodeDescriptor) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let found = findDescriptor(key: key, in: child) {
        return found
      }
    }
    return nil
  }

  @Test("Back-to-back Escape keys before commit dismiss both stacked alert/popover and sheet")
  @AppActor
  func backToBackEscapesDismissStackedPresentationsWithoutSwallowing() async throws {
    let model = StackedEscapeModel()
    model.showSheet = true
    model.showAlert = true
    let host = await SerenaAppHost.start(
      root: StackedEscapeDemoView(model: model),
      width: 480,
      height: 320
    )

    // Case 1: Alert stacked atop Sheet -> two Escapes back-to-back before commit dismiss both.
    _ = try await host.commitAndRender(at: 0.0)
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.02)), at: 0.02)
    #expect(model.showAlert == false)
    #expect(model.showSheet == true)
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.03)), at: 0.03)
    #expect(model.showSheet == false)
    #expect(model.sheetDismissCount == 1)
    _ = try await host.commitAndRender(at: 0.04)
    #expect(host.semanticTree.node(forKey: "stack-esc-sheet") == nil)

    // Case 2: Popover stacked atop Sheet -> two Escapes back-to-back before commit dismiss both.
    model.showSheet = true
    model.showPopover = true
    _ = try await host.commitAndRender(at: 0.06)
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.08)), at: 0.08)
    #expect(model.showPopover == false)
    #expect(model.showSheet == true)
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.09)), at: 0.09)
    #expect(model.showSheet == false)
    #expect(model.sheetDismissCount == 2)
  }
}
