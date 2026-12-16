import SerenaCore
import SerenaDesktop
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

private struct Blocker8LiveKeyframeApp: App {
  var body: some Scene {
    WindowGroup("KF") {
      KeyframeAnimator(initialValue: 0.0, repeating: false) { x in
        Box().frame(width: 20, height: 20).background(.white).offset(x: Float(x), y: 0)
          .id("live-kf")
      } keyframes: { _ in
        KeyframeTrack(\.self) { LinearKeyframe(100.0, duration: 0.06) }
      }
      .frame(width: 200, height: 100)
    }
    .defaultSize(width: 200, height: 100)
  }
}

@Suite("Live window animation")
struct WindowMotionTests {
  @Test("Blocker 8: DesktopWindowLoop workers step KeyframeAnimator live and park on finish")
  func desktopWindowLoopStepsKeyframeAnimatorLive() async throws {
    let controller = DesktopAppController()
    let options = DesktopLaunchOptions(
      preferNativeWebGPU: false,
      visible: false,
      enableAccessibility: false, useMockLaunchContext: true
    )
    let finalX = Mutex<Double>(0.0)
    let stats = try await runOffCooperativePool(name: "test.desktop.keyframes") {
      try DesktopAppLauncher.run(
        makeApp: { Blocker8LiveKeyframeApp() },
        options: options,
        controller: controller,
        windowFactory: { cfg in MockDesktopWindowHost(config: cfg) },
        onWindowsReady: { handles in
          let handle = handles[0]
          let settled = await waitUntilDesktopCondition(timeoutMilliseconds: 2000) {
            let x = await handle.appHost.presentedNode(forKey: "live-kf")?.offset.x ?? 0.0
            finalX.withLock { $0 = x }
            return x >= 99.0
          }
          #expect(settled)
          controller.requestStop()
        }
      )
    }
    #expect(stats.framesPresented >= 2)
    #expect(finalX.withLock { $0 } >= 99.0)
  }
}
