import SerenaHost
import SerenaHostSPI
import SerenaUI
import Testing

#if os(macOS)
  import SerenaDesktopServices
  import Synchronization
#endif

@Suite("macOS Apple Event kAEGetURL Ingress Hardware Spike", .serialized)
struct MacOpenURLSpikeTests {
  @Test("Deep links, handoff paths, and file reveal actions validate their inputs")
  func deepLinksHandoffAndFileReveal() async {
    #expect(OpenURLValidator.validate("serena://spike/1") == "serena://spike/1")
    #expect(OpenURLValidator.validate("javascript:alert(1)") == nil)
    #expect(SingleInstanceHandoff.socketPath(forIdentifier: "com.serena.spike").utf8.count <= 100)
    let action = RevealFileAction { _ in .launched }
    #expect(await action("/tmp/sample.txt") == .launched)
    #expect(await action("/tmp/../escape") == .invalidPath)
    let result: OpenURLAction.Result = .handled
    #expect(result == .handled)
  }

  #if os(macOS)
    @Test("macOS hardware spike: MacOpenURLBridge install, enqueue, wake, FIFO poll, & bounds")
    func macOpenURLBridgeInstallEnqueueWakePollProof() {
      let bridge = MacOpenURLBridge()
      defer { bridge.uninstall() }

      // Enqueue before install must fail cleanly.
      #expect(!bridge.enqueueForTesting("serena://before-install"))

      let wakes = Mutex<Int>(0)
      #expect(bridge.install { wakes.withLock { $0 += 1 } })
      #expect(bridge.isInstalled)

      #expect(bridge.enqueueForTesting("serena://note/1"))
      #expect(bridge.enqueueForTesting("serena://note/2?view=split"))
      #expect(bridge.enqueueForTesting("serena://note/3"))
      #expect(wakes.withLock { $0 } == 3)

      // Invalid / oversized payloads rejected without waking.
      #expect(!bridge.enqueueForTesting(""))
      #expect(!bridge.enqueueForTesting("serena://bad\0nul"))
      let oversized = "serena://" + String(repeating: "x", count: 4_100)
      #expect(!bridge.enqueueForTesting(oversized))
      #expect(wakes.withLock { $0 } == 3)

      #expect(bridge.pollNext() == "serena://note/1")
      #expect(bridge.pollAll() == ["serena://note/2?view=split", "serena://note/3"])
      #expect(bridge.pollNext() == nil)

      // Bounded ring overflow (cap 64): pushing 80 items retains newest 64 in FIFO order.
      for idx in 0..<80 {
        #expect(bridge.enqueueForTesting("serena://ring/\(idx)"))
      }
      let drained = bridge.pollAll()
      #expect(drained.count == 64)
      #expect(drained.first == "serena://ring/16")
      #expect(drained.last == "serena://ring/79")
      #expect(bridge.pollNext() == nil)

      // bringAppToFront is safe both on and off the main thread.
      MacOpenURLBridge.bringAppToFront()

      bridge.uninstall()
      #expect(!bridge.isInstalled)
      #expect(!bridge.enqueueForTesting("serena://after-uninstall"))
      #expect(bridge.pollAll().isEmpty)
    }

    @Test("macOS hardware spike: concurrent enqueue/poll vs uninstall quiescence (zero UAF/crash)")
    func macOpenURLBridgeConcurrentUninstallStress() async {
      let bridge = MacOpenURLBridge()
      defer { bridge.uninstall() }

      let postUninstallWakes = Mutex<Int>(0)
      for round in 0..<12 {
        let uninstalled = Mutex<Bool>(false)
        #expect(
          bridge.install {
            if uninstalled.withLock({ $0 }) {
              postUninstallWakes.withLock { $0 += 1 }
            }
          }
        )

        await withTaskGroup(of: Void.self) { group in
          group.addTask {
            for idx in 0..<40 {
              _ = bridge.enqueueForTesting("serena://stress/\(round)/\(idx)")
            }
          }
          group.addTask {
            for _ in 0..<40 {
              _ = bridge.pollNext()
            }
          }
          group.addTask {
            try? await Task.sleep(for: .milliseconds(1))
            bridge.uninstall()
            uninstalled.withLock { $0 = true }
          }
        }
        bridge.uninstall()
        uninstalled.withLock { $0 = true }
      }

      #expect(postUninstallWakes.withLock { $0 } == 0)
      #expect(!bridge.isInstalled)
    }

    @Test("Blocker 2 regression: parallel install(wakeA/B) + enqueue + uninstall has zero UAF")
    func macOpenURLBridgeParallelInstallUninstallRace() async {
      let bridge = MacOpenURLBridge()
      defer { bridge.uninstall() }

      let postFinalUninstallWakes = Mutex<Int>(0)
      let finalUninstalled = Mutex<Bool>(false)
      let wakesA = Mutex<Int>(0)
      let wakesB = Mutex<Int>(0)

      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          for _ in 0..<40 {
            _ = bridge.install {
              wakesA.withLock { $0 += 1 }
              if finalUninstalled.withLock({ $0 }) {
                postFinalUninstallWakes.withLock { $0 += 1 }
              }
            }
          }
        }
        group.addTask {
          for _ in 0..<40 {
            _ = bridge.install {
              wakesB.withLock { $0 += 1 }
              if finalUninstalled.withLock({ $0 }) {
                postFinalUninstallWakes.withLock { $0 += 1 }
              }
            }
          }
        }
        group.addTask {
          for idx in 0..<120 {
            _ = bridge.enqueueForTesting("serena://race/\(idx)")
          }
        }
        group.addTask {
          for _ in 0..<30 {
            bridge.uninstall()
          }
        }
      }

      bridge.uninstall()
      finalUninstalled.withLock { $0 = true }
      _ = bridge.enqueueForTesting("serena://after-race")
      #expect(!bridge.isInstalled)
      #expect(postFinalUninstallWakes.withLock { $0 } == 0)
    }
  #endif
}
