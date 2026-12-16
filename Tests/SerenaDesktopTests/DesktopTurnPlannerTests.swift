import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import Testing

@testable import SerenaDesktop

private struct StructMockWindowHost: LiveWindowHost, Sendable {
  let videoDriverName = "struct-mock"
  let windowState: WindowState
  let clipboard: any ClipboardStore = MemoryClipboard()
  let wakeHandle: any WindowWakeHandle = DesktopChannelWakeHandle {}

  init(isOpen: Bool = true) {
    var ws = WindowState(config: WindowConfig(title: "Struct", width: 200, height: 120))
    ws.isOpen = isOpen
    self.windowState = ws
  }

  func pollEvents() -> [HostEvent] { [] }
  func waitEvents(timeoutMilliseconds _: Int32) -> [HostEvent] { [] }
  func enqueueSynthetic(_: HostEvent) {}
  func present(framebuffer _: HostFramebuffer) {}
  func requestRedraw() {}
  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
  }
  func setCursor(_: CursorStyle) {}
  func setTitle(_: String) {}
  func startTextInput() {}
  func stopTextInput() {}
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) {}
  func close() {}
}

@Suite("DesktopTurnPlanner scheduling, deadlines, and identity")
struct DesktopTurnPlannerTests {
  private final class HostToken: Sendable {}

  private static func primary(
    id: String = "main",
    token: HostToken = HostToken(),
    generation: UInt64 = 1,
    isOpen: Bool = true
  ) -> DesktopPrimaryIdentity {
    DesktopPrimaryIdentity(
      windowID: id,
      hostObjectID: ObjectIdentifier(token),
      generation: generation,
      isOpen: isOpen
    )
  }

  @Test("DesktopPrimaryIdentity works portably for both class and struct LiveWindowHost values")
  func primaryIdentityClassAndStructHosts() {
    let classHostA = MockDesktopWindowHost(
      config: WindowConfig(title: "A", width: 200, height: 120))
    let classHostB = MockDesktopWindowHost(
      config: WindowConfig(title: "B", width: 200, height: 120))

    let idAOpen = DesktopPrimaryIdentity(windowID: "main", host: classHostA, generation: 1)
    let idBOpen = DesktopPrimaryIdentity(windowID: "main", host: classHostB, generation: 1)
    #expect(idAOpen.hostObjectID == ObjectIdentifier(classHostA))
    #expect(idAOpen.isOpen)
    #expect(idAOpen != idBOpen)

    classHostA.close()
    let idAClosed = DesktopPrimaryIdentity(windowID: "main", host: classHostA, generation: 1)
    #expect(!idAClosed.isOpen)
    #expect(idAOpen != idAClosed)

    let structHostOpen = StructMockWindowHost(isOpen: true)
    let structHostClosed = StructMockWindowHost(isOpen: false)
    let structGen1 = DesktopPrimaryIdentity(windowID: "main", host: structHostOpen, generation: 1)
    let structGen2 = DesktopPrimaryIdentity(windowID: "main", host: structHostOpen, generation: 2)
    let structClosed = DesktopPrimaryIdentity(
      windowID: "main", host: structHostClosed, generation: 1)
    #expect(structGen1.hostObjectID == nil)
    #expect(structGen1.isOpen)
    #expect(structGen1 != structGen2)
    #expect(structGen1 != structClosed)
  }

  @Test("Deadline resolution handles indefinite, rounded positive, clamped max, and expiry")
  func deadlineResolution() {
    #expect(
      DesktopTurnPlanner.resolveDeadlineMilliseconds(
        maxDurationSeconds: nil, elapsedSeconds: 10.0) == -1)
    #expect(
      DesktopTurnPlanner.resolveDeadlineMilliseconds(
        maxDurationSeconds: 1.0, elapsedSeconds: 0.9991) == 1)
    #expect(
      DesktopTurnPlanner.resolveDeadlineMilliseconds(
        maxDurationSeconds: 1.0, elapsedSeconds: 0.75) == 250)
    #expect(
      DesktopTurnPlanner.resolveDeadlineMilliseconds(
        maxDurationSeconds: .greatestFiniteMagnitude, elapsedSeconds: 0.0) == Int32.max)
    #expect(
      DesktopTurnPlanner.resolveDeadlineMilliseconds(
        maxDurationSeconds: 1.0, elapsedSeconds: 1.0) == nil)
    #expect(
      DesktopTurnPlanner.resolveDeadlineMilliseconds(
        maxDurationSeconds: 1.0, elapsedSeconds: 1.25) == nil)
    #expect(
      DesktopTurnPlanner.resolveDeadlineMilliseconds(
        maxDurationSeconds: .nan, elapsedSeconds: 0.0) == nil)
  }

  @Test("A session can expire at its deadline while the first window is starting")
  func durationExpiryDuringStartup() {
    var input = DesktopTurnPlanner.Input(
      hasSession: true, hasStartupTask: true, maxDurationSeconds: 0.15, elapsedSeconds: 0.1499)
    #expect(DesktopTurnPlanner.plan(input).strategy == .waitDaemonGate(timeoutMilliseconds: 1))

    input.elapsedSeconds = 0.15
    let expired = DesktopTurnPlanner.plan(input)
    #expect(expired.strategy == .stopDueToDurationExpiry)
    #expect(!expired.shouldRecordIdleWait)
  }

  @Test("Duration expiry stops active sessions unless stop is already requested")
  func durationExpiryStrategy() {
    let token = HostToken()
    let id = Self.primary(token: token)
    var input = DesktopTurnPlanner.Input(
      hasSession: true,
      isLive: true,
      isAvailableActive: true,
      maxDurationSeconds: 2.0,
      elapsedSeconds: 2.5,
      previousPrimary: id,
      currentPrimary: id,
      hasActiveMainLoop: true
    )
    let expired = DesktopTurnPlanner.plan(input)
    #expect(expired.strategy == .stopDueToDurationExpiry)
    #expect(!expired.shouldRecordIdleWait)

    input.isStopRequested = true
    let alreadyStopping = DesktopTurnPlanner.plan(input)
    #expect(alreadyStopping.strategy == .waitMainLoop(timeoutMilliseconds: -1))
  }

  @Test("Primary identity detects handoff, close, host replacement, and same-ID reopen")
  func primaryIdentityAndGenerationChanges() {
    let tokenA = HostToken()
    let tokenB = HostToken()
    let first = Self.primary(id: "main", token: tokenA, generation: 1, isOpen: true)

    let cases: [(DesktopPrimaryIdentity?, DesktopPrimaryIdentity?)] = [
      (nil, first),
      (first, nil),
      (first, Self.primary(id: "main", token: tokenA, generation: 2, isOpen: true)),
      (first, Self.primary(id: "main", token: tokenB, generation: 1, isOpen: true)),
      (first, Self.primary(id: "main", token: tokenA, generation: 1, isOpen: false)),
      (first, Self.primary(id: "detail", token: tokenA, generation: 1, isOpen: true)),
    ]

    for (previous, current) in cases {
      let input = DesktopTurnPlanner.Input(
        hasSession: true,
        isLive: true,
        isAvailableActive: true,
        previousPrimary: previous,
        currentPrimary: current,
        hasActiveMainLoop: true
      )
      let plan = DesktopTurnPlanner.plan(input)
      #expect(plan.strategy == .continueImmediately)
      #expect(plan.timeoutMilliseconds == 0)
      #expect(!plan.shouldRecordIdleWait)
    }
  }

  @Test("Runnable work excludes blocked startup/non-live queues and counts live work")
  func runnableWorkAccounting() {
    let token = HostToken()
    let id = Self.primary(token: token)

    // Non-live phase (e.g. startup bootstrap) parks window/open/panel work until live/active.
    var nonLive = DesktopTurnPlanner.Input(
      hasSession: true,
      isLive: false,
      isAvailableActive: false,
      hasStartupTask: true,
      previousPrimary: id,
      currentPrimary: id,
      hasBufferedWindowEvents: true,
      hasPendingWindowBridgeRequests: true,
      hasPendingShellUpdates: true,
      hasPendingOpenURLs: true,
      hasPendingOpenWindowRequests: true,
      hasPendingPanelRequests: true,
      hasActiveMainLoop: true
    )
    #expect(!DesktopTurnPlanner.hasRunnableWork(nonLive))
    #expect(DesktopTurnPlanner.plan(nonLive).strategy == .waitMainLoop(timeoutMilliseconds: -1))

    // Commands, native backlog, and retirements are runnable even during startup/teardown.
    for mutation: (inout DesktopTurnPlanner.Input) -> Void in [
      { $0.hasPendingCommands = true },
      { $0.hasPendingNativeBacklog = true },
      { $0.hasPendingRetirements = true },
      { $0.isReadyToExit = true },
    ] {
      var candidate = nonLive
      mutation(&candidate)
      #expect(DesktopTurnPlanner.hasRunnableWork(candidate))
      #expect(DesktopTurnPlanner.plan(candidate).strategy == .continueImmediately)
    }

    // Live but not `.available(.active)` (e.g. opening/draining a peer) parks open/panel requests
    // while counting buffered peer events, window bridge, shell updates, and open URLs.
    nonLive.isLive = true
    nonLive.hasBufferedWindowEvents = false
    nonLive.hasPendingWindowBridgeRequests = false
    nonLive.hasPendingShellUpdates = false
    nonLive.hasPendingOpenURLs = false
    #expect(!DesktopTurnPlanner.hasRunnableWork(nonLive))

    for mutation: (inout DesktopTurnPlanner.Input) -> Void in [
      { $0.hasBufferedWindowEvents = true },
      { $0.hasPendingWindowBridgeRequests = true },
      { $0.hasPendingShellUpdates = true },
      { $0.hasPendingOpenURLs = true },
    ] {
      var candidate = nonLive
      mutation(&candidate)
      #expect(DesktopTurnPlanner.hasRunnableWork(candidate))
    }

    // Once `.available(.active)`, open-window and panel requests become runnable.
    nonLive.isAvailableActive = true
    #expect(DesktopTurnPlanner.hasRunnableWork(nonLive))
  }

  @Test("Overlay fade 8 ms and Linux provider 16 ms caps preserve tighter deadlines")
  func timeoutCaps() {
    let token = HostToken()
    let id = Self.primary(token: token)
    let base = DesktopTurnPlanner.Input(
      hasSession: true,
      isLive: true,
      isAvailableActive: true,
      previousPrimary: id,
      currentPrimary: id,
      hasActiveMainLoop: true
    )

    // Indefinite wait stays -1 with no caps.
    #expect(DesktopTurnPlanner.plan(base).strategy == .waitMainLoop(timeoutMilliseconds: -1))

    // Active provider caps indefinite and loose waits to 16 ms, preserves tighter 5 ms deadline.
    var withProvider = base
    withProvider.providerTimeoutCapMilliseconds = 16
    #expect(
      DesktopTurnPlanner.plan(withProvider).strategy == .waitMainLoop(timeoutMilliseconds: 16))
    withProvider.maxDurationSeconds = 0.200
    withProvider.elapsedSeconds = 0.0
    #expect(
      DesktopTurnPlanner.plan(withProvider).strategy == .waitMainLoop(timeoutMilliseconds: 16))
    withProvider.maxDurationSeconds = 0.005
    #expect(DesktopTurnPlanner.plan(withProvider).strategy == .waitMainLoop(timeoutMilliseconds: 5))

    // Overlay fade 8 ms wins over 16 ms provider cap and indefinite wait, preserves 3 ms deadline.
    var withFade = base
    withFade.hasActiveOverlayFade = true
    withFade.providerTimeoutCapMilliseconds = 16
    #expect(DesktopTurnPlanner.plan(withFade).strategy == .waitMainLoop(timeoutMilliseconds: 8))
    withFade.maxDurationSeconds = 0.003
    #expect(DesktopTurnPlanner.plan(withFade).strategy == .waitMainLoop(timeoutMilliseconds: 3))
  }

  @Test("Blocking strategies separate native main loop, Cocoa host/app loop, and daemon gate")
  func blockingStrategies() {
    let token = HostToken()
    let id = Self.primary(token: token)

    // macOS / mock host with primary window drains with timeout 0 when runnable work exists.
    let busyPrimary = DesktopTurnPlanner.Input(
      hasSession: true,
      isLive: true,
      isAvailableActive: true,
      previousPrimary: id,
      currentPrimary: id,
      hasPendingCommands: true,
      hasActiveMainLoop: false
    )
    let busyPlan = DesktopTurnPlanner.plan(busyPrimary)
    #expect(busyPlan.strategy == .waitPrimaryHost(timeoutMilliseconds: 0))
    #expect(!busyPlan.shouldRecordIdleWait)

    // Idle macOS / mock host records idle wait and blocks on primary host.
    var idlePrimary = busyPrimary
    idlePrimary.hasPendingCommands = false
    let idlePlan = DesktopTurnPlanner.plan(idlePrimary)
    #expect(idlePlan.strategy == .waitPrimaryHost(timeoutMilliseconds: -1))
    #expect(idlePlan.shouldRecordIdleWait)

    // Windowless macOS Cocoa daemon uses waitMacCocoaAppLoop; non-native uses waitDaemonGate.
    let cocoaDaemon = DesktopTurnPlanner.Input(
      hasSession: true,
      isLive: true,
      isAvailableActive: true,
      hasActiveMainLoop: false,
      usesMacCocoaRunLoop: true
    )
    #expect(
      DesktopTurnPlanner.plan(cocoaDaemon).strategy == .waitMacCocoaAppLoop(timeoutMilliseconds: -1)
    )

    var busyDaemon = cocoaDaemon
    busyDaemon.hasPendingCommands = true
    let busyDaemonPlan = DesktopTurnPlanner.plan(busyDaemon)
    #expect(busyDaemonPlan.strategy == .waitMacCocoaAppLoop(timeoutMilliseconds: 0))
    #expect(!busyDaemonPlan.shouldRecordIdleWait)

    var mockDaemon = cocoaDaemon
    mockDaemon.usesMacCocoaRunLoop = false
    #expect(
      DesktopTurnPlanner.plan(mockDaemon).strategy == .waitDaemonGate(timeoutMilliseconds: -1))

    mockDaemon.hasPendingCommands = true
    #expect(DesktopTurnPlanner.plan(mockDaemon).strategy == .continueImmediately)

    // Active MainLoopOwner continues immediately on timeout 0 and waits in main loop otherwise.
    var nativeMain = busyPrimary
    nativeMain.hasActiveMainLoop = true
    #expect(DesktopTurnPlanner.plan(nativeMain).strategy == .continueImmediately)
    nativeMain.hasPendingCommands = false
    let nativeIdle = DesktopTurnPlanner.plan(nativeMain)
    #expect(nativeIdle.strategy == .waitMainLoop(timeoutMilliseconds: -1))
    #expect(nativeIdle.shouldRecordIdleWait)
  }
}
