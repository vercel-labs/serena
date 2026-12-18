package import SerenaHostSPI

#if os(macOS)
  private import SerenaMacShell
#endif

/// Selects the platform drivers used by live desktop sessions and default shell coordinators.
package enum DesktopOSDrivers: Sendable {
  /// Idempotently registers all live OS-shell driver factories for the current platform.
  package static func registerDefaultFactories() {
    var factories = DesktopShellDriverRegistry.Factories()
    factories.fileDialog = { makeFileDialog() }
    factories.globalShortcut = { makeGlobalShortcut() }
    factories.nativeMenu = { makeNativeMenu() }
    factories.desktopLauncher = { makeLauncher() }
    factories.osNotification = { makeNotifications() }
    factories.systemTray = { makeSystemTray() }
    DesktopShellDriverRegistry.install(factories)
  }

  package static func makeFileDialog() -> any FileDialogDriver {
    #if os(macOS)
      return MacFileDialogDriver()
    #elseif os(Linux)
      return LinuxFileDialogDriver()
    #elseif os(Windows)
      return Win32FileDialogDriver()
    #else
      return UnsupportedFileDialogDriver()
    #endif
  }

  package static func makeGlobalShortcut() -> any GlobalShortcutDriver {
    #if os(macOS)
      return MacGlobalShortcutDriver()
    #else
      return UnsupportedGlobalShortcutDriver()
    #endif
  }

  package static func makeNativeMenu() -> any NativeMenuDriver {
    #if os(macOS)
      return MacNativeMenuDriver()
    #else
      return UnsupportedNativeMenuDriver()
    #endif
  }

  package static func makeLauncher(
    policy: DesktopLauncherPolicy = .init()
  ) -> any DesktopLauncherDriver {
    SystemDesktopLauncherDriver(policy: policy)
  }

  package static func makeNotifications() -> any OSNotificationDriver {
    #if os(macOS)
      return MacOSNotificationDriver()
    #elseif os(Linux)
      return LinuxOSNotificationDriver()
    #else
      return UnsupportedOSNotificationDriver()
    #endif
  }

  package static func makeSystemTray() -> any SystemTrayDriver {
    #if os(macOS)
      return MacSystemTrayDriver()
    #else
      return UnsupportedSystemTrayDriver()
    #endif
  }
}
