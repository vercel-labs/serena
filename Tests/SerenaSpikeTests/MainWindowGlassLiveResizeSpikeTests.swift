import SerenaCore
import SerenaHostSPI
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktopServices
@testable import SerenaHost

#if os(macOS) && SerenaMetal
  import AppKit
  import CSDL3
  import QuartzCore
  import SerenaGPU
  import SerenaRuntime
  @testable import SerenaDesktop
  @testable import SerenaMacWindow
#endif

@Suite("Main window glass", .serialized)
struct MainWindowGlassLiveResizeSpikeTests {
  @AppActor
  private func scene() -> WindowSceneDescriptor {
    AppSceneCatalog.resolve(
      scene: Window("Glass", width: 320, height: 200) { Text("Test") }
        .behindWindowMaterial(.hudWindow)
        .themeResolver { scheme, contrast in
          var theme = Theme.preset(for: scheme)
          theme.palette.accent = contrast ? .orange : .purple
          return theme
        }
    ).windows[0]
  }

  @Test @AppActor
  func sceneConfiguration() {
    let window = scene()
    #expect(window.transparent && window.resizable && window.decorations)
    #expect(window.behindWindowMaterial == .hudWindow)
    #expect(window.resolvedTheme().palette.accent == .purple)
    let group = AppSceneCatalog.resolve(
      scene: WindowGroup("Group") { Text("Group") }
        .behindWindowMaterial(.glass(style: .clear, tint: .red), mask: BackdropMask())
    ).windows[0]
    #expect(group.makeWindowConfig().transparent)
    #expect(group.behindWindowMaterial == .glass(style: .clear, tint: .red))
    #expect(group.backdropMask != nil)
  }

  #if os(Linux) || os(Windows)
    @Test
    func finalObserverReleaseOnListener() async throws {
      let owner = Mutex<NativeDisplayObserver?>(nil)
      let returned = Mutex(false)
      // Hold the owner lock until registration is complete, including on a fast listener.
      let active = owner.withLock { slot in
        slot = NativeDisplayObserver(reportInitial: true) { _ in
          owner.withLock { $0 = nil }
          returned.withLock { $0 = true }
        }
        return slot?.isObserving == true
      }
      // Headless Linux may have no GSettings installation to observe.
      guard active else {
        owner.withLock { $0 = nil }
        #if os(Windows)
          Issue.record("Windows listener did not start")
        #endif
        return
      }
      let deadline = ContinuousClock.now + .seconds(3)
      while !returned.withLock({ $0 }) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(returned.withLock { $0 })
    }

    @Test
    func activeDisplayQueryAndTeardown() throws {
      #if os(Linux)
        let driver = "wayland"
      #else
        let driver = "windows"
      #endif
      for _ in 0..<8 {
        let observer = try #require(SystemDisplayMonitor.install(driver: driver) { _ in })
        let color = observer.initial.systemAccentColor
        #expect(color.alpha == 1 && (0...1).contains(color.relativeLuminance))
      }
      #expect(SystemDisplayMonitor.install(driver: "dummy") { _ in } == nil)
    }
  #endif

  #if os(macOS) && SerenaMetal
    @MainActor
    private final class DisplayFixture {
      let center = NotificationCenter()
      let channel: DesktopAppWorkChannel
      init(channel: DesktopAppWorkChannel = DesktopAppWorkChannel()) { self.channel = channel }
      var options = AccessibilityDisplayOptions()
      var theme = HostTheme.light
      lazy var observer = MacDisplayObserver(
        workspaceCenter: center,
        read: { [unowned self] in (self.options, self.theme) },
        send: { [channel] event in channel.pushEvents([event]) })

      func toggle(_ enabled: Bool) -> [HostEvent] {
        post(enabled)
        return channel.drainPending()?.events ?? []
      }

      func post(_ enabled: Bool) {
        _ = observer
        options = AccessibilityDisplayOptions(
          reducedMotion: enabled, reduceTransparency: enabled, increaseContrast: enabled,
          voiceOverEnabled: enabled, systemAccentColor: enabled ? .red : .blue)
        theme = enabled ? .dark : .light
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
      }
    }

    @Test @MainActor
    func workspaceSnapshotAndNotificationLifetime() throws {
      let observer = try #require(SystemDisplayMonitor.install(driver: "cocoa") { _ in })
      let workspace = NSWorkspace.shared
      let values = observer.initial
      #expect(values.reduceTransparency == workspace.accessibilityDisplayShouldReduceTransparency)
      #expect(values.reducedMotion == workspace.accessibilityDisplayShouldReduceMotion)
      #expect(values.increaseContrast == workspace.accessibilityDisplayShouldIncreaseContrast)
      #expect(values.voiceOverEnabled == workspace.isVoiceOverEnabled)
      #expect(observer.theme != nil)
      let fixture = DisplayFixture()
      let events = fixture.toggle(true)
      #expect(events == [.accessibilityDisplayChange(fixture.options), .themeChange(.dark)])
      #expect(fixture.toggle(true).isEmpty)
      let reverse = fixture.toggle(false)
      #expect(reverse == [.accessibilityDisplayChange(fixture.options), .themeChange(.light)])
    }

    @Test @MainActor
    func titledWindow() async throws {
      SerenaGPUBackend.registerAsDefaultPipelineBackend()
      let descriptor = await scene()
      let config = descriptor.makeWindowConfig()
      let flags = SDL3WindowHost.buildWindowFlags(
        config: config, visible: true, overlaySpec: nil, videoDriverName: "cocoa")
      #expect(flags & UInt64(SERENA_SDL_WINDOW_TRANSPARENT) != 0)
      let host = try SDL3WindowHost(config: config)
      defer { host.close() }
      let windowHandle = try #require(host.nativeWindowHandle)
      let window = try #require(MacThread0Trampoline.checkedNSWindow(from: windowHandle))
      let surface = try host.extractNativeSurface()
      let channel = DesktopAppWorkChannel()
      let render = DesktopRenderSignalChannel()
      let (state, hardware) = await DesktopWindowLoop.startWindowAppState(
        descriptor: descriptor, width: 320, height: 200, safeAreaInsets: .zero,
        scale: 1, preferNativeWebGPU: true, clipboard: host.clipboard,
        wake: host.wakeHandle, openWindowAction: .default, appChannel: channel,
        renderChannel: render
      )
      #expect(hardware)
      let pipeline = state.renderPipeline
      state.backdrop.install(on: host)
      try await pipeline.attachSurface(surface, width: 320, height: 200, transparent: true)
      await pipeline.setPresentsWithTransaction(true)
      do {
        try await exercise(window, state: state)
        let controls = DesktopShellControlStore(
          initialWindowState: host.windowState, wakeHandle: host.wakeHandle)
        let clock = DesktopWindowLoop.SessionClock()
        let context = DesktopWindowContext(
          windowID: descriptor.id, descriptor: descriptor, host: host, appState: state,
          shellControls: controls, appChannel: channel, renderChannel: render, a11yBridge: nil,
          controller: DesktopAppController(),
          statsStore: DesktopSessionStatsStore(windowsOpened: 1, videoDriver: "cocoa"),
          options: DesktopLaunchOptions(preferNativeWebGPU: true),
          elapsedSeconds: { clock.elapsedSeconds() })
        context.markHardwareSurfaceAttached()
        try await exerciseChannels(window, context: context)
        await pipeline.setPresentsWithTransaction(false)
        await state.clearWakeAndDetachSurface()
      } catch {
        await state.clearWakeAndDetachSurface()
        throw error
      }
    }

    /// Service AppKit's tracking mode without polling SDL or asking the backdrop to install.
    @MainActor
    private func trackUntil(_ ready: () -> Bool) -> Bool {
      let deadline = ContinuousClock.now + .seconds(3)
      while !ready(), ContinuousClock.now < deadline {
        _ = RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.005))
      }
      return ready()
    }

    @MainActor
    private func exerciseChannels(_ window: NSWindow, context: DesktopWindowContext) async throws {
      let observer = DisplayFixture(channel: context.appChannel)
      let errors = DesktopErrorBox()
      let workers = DesktopWindowWorkers(context: context).start(reportingTo: errors)
      let state = context.appState
      let pipeline = state.renderPipeline
      do {
        await state.appHost.environment.setBehindWindowMaterial(.glass(tint: .green))
        try #require(trackUntil { !window.isOpaque })
        for enabled in [true, false] {
          let width: Float = enabled ? 352 : 380
          window.setContentSize(NSSize(width: CGFloat(width), height: 200))
          context.shellControls.updateLiveResizeSize(logicalWidth: width, logicalHeight: 200)
          context.renderChannel.setPresentsWithTransaction(true)
          context.appChannel.pushEvents([
            .liveResizeChange(true), .resize(width: width, height: 200),
          ])
          observer.post(enabled)
          try #require(trackUntil { window.isOpaque == enabled })
          let deadline = ContinuousClock.now + .seconds(3)
          var alpha: UInt8?
          repeat {
            let frame = try await pipeline.captureFramebuffer()
            alpha = frame.pixel(x: 300, y: 190).a
            if alpha == (enabled ? 255 : 0), await state.appHost.isTransparent == !enabled,
              await state.appHost.environment.reduceTransparency == enabled
            {
              break
            }
            try await Task.sleep(for: .milliseconds(5))
          } while ContinuousClock.now < deadline
          #expect(await state.appHost.environment.reduceTransparency == enabled)
          #expect(await state.appHost.isTransparent == !enabled)
          #expect(alpha == (enabled ? 255 : 0))
          #expect(await pipeline.presentsWithTransaction)
        }
        #expect(context.statsStore.framesPresented >= 2)
      } catch {
        workers.cancel()
        await workers.value
        throw error
      }
      workers.cancel()
      await workers.value
      if let error = errors.take() { throw error }
    }

    @MainActor
    private func exercise(
      _ window: NSWindow, state: DesktopWindowAppState
    ) async throws {
      let pipeline = state.renderPipeline
      let content = try #require(window.contentView)
      let frame = try #require(unsafe content.superview)
      let layer = try #require(content.subviews.compactMap { $0.layer as? CAMetalLayer }.first)
      #expect(window.styleMask.contains([.titled, .resizable, .fullSizeContentView]))
      #expect(window.titlebarAppearsTransparent)
      #expect(window.standardWindowButton(.closeButton)?.isHidden == false)
      let fixture = DisplayFixture()
      let sequence: [BehindWindowMaterial] = [
        .hudWindow, .none, .glass(style: .clear, tint: .red),
        .glass(tint: .red), .glass(), .sidebar, .none,
      ]
      for (index, material) in sequence.enumerated() {
        let width = 320 + index * 12
        window.setContentSize(NSSize(width: width, height: 200))
        try await pipeline.resizeSurface(width: width, height: 200)
        let reduced = index == 3
        if index != 3 {
          await state.appHost.environment.setBehindWindowMaterial(material, mask: BackdropMask())
        }
        let events = fixture.toggle(reduced)
        _ = try await state.dispatchBatch(events, elapsedSeconds: { Double(index) })
        try #require(trackUntil { window.isOpaque == (reduced || material == .none) })
        _ = await state.commitScene(at: Double(index), collectSemanticTree: false)
        let result = try await pipeline.renderAndPresentFrame(at: Double(index))
        #expect(result.status == .presented || result.status == .suboptimalPresented)
        let env = await state.appHost.environment
        #expect(env.reducedMotion == reduced && env.reduceTransparency == reduced)
        #expect(env.voiceOverEnabled == reduced && env.increaseContrast == reduced)
        #expect(env.systemAccentColor == (reduced ? .red : .blue))
        #expect(env.theme.palette.accent == (reduced ? .orange : .purple))
        #expect(env.colorScheme == (reduced ? .dark : .light))
        let transparent = !reduced && material != .none
        let committed = await state.appHost.isTransparent
        #expect(committed == transparent)
        let image = try await pipeline.captureFramebuffer()
        let pixel = image.pixel(x: 300, y: 190)
        #expect(pixel.a == (transparent ? 0 : 255))
        if reduced { #expect(pixel.r == 255 && pixel.b < 200) }
        #expect(window.isOpaque != transparent && layer.isOpaque != transparent)
        #expect(layer.presentsWithTransaction)
        let backdrop = frame.subviews.first {
          $0.identifier?.rawValue == "com.serena.behindWindowMaterial"
        }
        #expect((backdrop != nil) == transparent)
        if let backdrop {
          let back = try #require(frame.subviews.firstIndex(of: backdrop))
          let front = try #require(frame.subviews.firstIndex(of: content))
          #expect(back < front)
          #expect(backdrop.frame == frame.bounds)
          #expect(backdrop.layer?.cornerRadius == 0)
          #expect(backdrop.layer?.mask != nil)
          if case .glass(let style, _) = material {
            let glass = try #require(backdrop as? NSGlassEffectView)
            #expect(glass.style == (style == .regular ? .regular : .clear))
          }
        }
      }
    }
  #endif
}
