import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaDesktopServices

@Suite("Taskbar button lifetime")
struct TaskbarBadgeTests {
  private enum Call: Sendable, Equatable {
    case overlay(UInt, String?)
    case detached(UInt)
  }

  private final class Recorder: Sendable {
    let calls = Mutex<[Call]>([])

    func driver() -> TaskbarBadges {
      TaskbarBadges(
        apply: { [self] window, label in calls.withLock { $0.append(.overlay(window, label)) } },
        detach: { [self] window in calls.withLock { $0.append(.detached(window)) } })
    }

    var recorded: [Call] { calls.withLock { $0 } }
  }

  @Test
  func earlyBadgeWaitsForCreationAndReplaysAfterExplorerRestart() {
    let recorder = Recorder()
    let taskbar = recorder.driver()
    let feedback = DesktopFeedback(badgeDriver: taskbar)
    defer { feedback.shutdown() }
    var env = EnvironmentValues()
    feedback.apply(to: &env)
    env.appBadge.setBadge("7")
    feedback.pollEvents()
    #expect(taskbar.register(101))
    #expect(!taskbar.register(101))
    env.appBadge.setBadge("8")
    feedback.pollEvents()
    taskbar.setReady(true, window: 999)
    #expect(recorder.recorded.isEmpty)
    taskbar.setReady(true, window: 101)
    taskbar.setReady(true, window: 101)
    #expect(recorder.recorded == [.overlay(101, "8"), .overlay(101, "8")])
    taskbar.setReady(false, window: 101)
    env.appBadge.setBadge("9")
    feedback.pollEvents()
    #expect(recorder.recorded.count == 2)
    taskbar.setReady(true, window: 101)
    #expect(recorder.recorded.last == .overlay(101, "9"))
    taskbar.remove(101)
    #expect(taskbar.register(102))
    taskbar.setReady(true, window: 102)
    #expect(recorder.recorded.last == .overlay(102, "9"))
  }

  @Test
  func clearBeforeReadyDoesNotResurrectThePriorLabel() {
    let recorder = Recorder()
    let taskbar = recorder.driver()
    #expect(taskbar.register(1))
    #expect(taskbar.register(2))
    taskbar.setBadge("42")
    taskbar.setReady(true, window: 1)
    taskbar.setBadge(nil)
    taskbar.setReady(true, window: 2)
    taskbar.setReady(true, window: 1)
    #expect(recorder.recorded == [.overlay(1, "42"), .overlay(1, nil)])
    taskbar.remove(1)
    taskbar.remove(2)
    taskbar.setBadge("3")
    taskbar.setReady(true, window: 1)
    #expect(recorder.recorded.count == 2)
    #expect(taskbar.register(1))
    taskbar.setReady(true, window: 1)
    #expect(recorder.recorded.last == .overlay(1, "3"))
  }

  @Test
  func shutdownClearsAndDetachesExactlyOnce() {
    let recorder = Recorder()
    let taskbar = recorder.driver()
    #expect(taskbar.register(77))
    taskbar.setReady(true, window: 77)
    taskbar.setBadge("5")
    taskbar.shutdown()
    taskbar.shutdown()
    taskbar.setBadge("6")
    #expect(!taskbar.register(77))
    taskbar.setReady(true, window: 77)
    #expect(recorder.recorded == [.overlay(77, "5"), .overlay(77, nil), .detached(77)])
  }
}
