import SerenaCore
import SerenaHostSPI
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaDesktopServices

#if os(macOS)
  import SerenaMacShell
#endif

@Suite("Desktop Live OS-Shell Drivers & Production Factory Defaults")
struct DesktopOSDriversTests {
  @Test("Production default factories never return Mock or InMemory test drivers")
  func productionFactoriesNeverReturnMocks() {
    let tray = DesktopOSDrivers.makeSystemTray()
    #expect(!(tray is MockSystemTrayDriver))
    #if os(macOS)
      #expect(tray is MacSystemTrayDriver)
    #else
      #expect(tray is UnsupportedSystemTrayDriver)
    #endif

    let shortcuts = DesktopOSDrivers.makeGlobalShortcut()
    #expect(!(shortcuts is MockGlobalShortcutDriver))
    #if os(macOS)
      #expect(shortcuts is MacGlobalShortcutDriver)
    #else
      #expect(shortcuts is UnsupportedGlobalShortcutDriver)
    #endif

    let notifications = DesktopOSDrivers.makeNotifications()
    #expect(!(notifications is MockOSNotificationDriver))
    #if os(macOS)
      #expect(notifications is MacOSNotificationDriver)
    #elseif os(Linux)
      #expect(notifications is LinuxOSNotificationDriver)
    #else
      #expect(notifications is UnsupportedOSNotificationDriver)
    #endif

    let credentials = SecureCredentialStoreFactory.makeDefault()
    #expect(!(credentials is InMemoryCredentialStore))
    #if os(macOS)
      #expect(credentials is MacKeychainStore)
    #elseif os(Linux)
      #expect(credentials is LinuxSecretStore)
    #elseif os(Windows)
      #expect(credentials is WindowsCredentialStore)
    #else
      #expect(credentials is UnsupportedCredentialStore)
    #endif

    let menus = DesktopOSDrivers.makeNativeMenu()
    #expect(!(menus is MockNativeMenuDriver))
    #if os(macOS)
      #expect(menus is MacNativeMenuDriver)
    #else
      #expect(menus is UnsupportedNativeMenuDriver)
    #endif

    let dialogs = DesktopOSDrivers.makeFileDialog()
    #expect(!(dialogs is MockFileDialogDriver))
    #if os(macOS)
      #expect(dialogs is MacFileDialogDriver)
    #elseif os(Linux)
      #expect(dialogs is LinuxFileDialogDriver)
    #elseif os(Windows)
      #expect(dialogs is Win32FileDialogDriver)
    #else
      #expect(dialogs is UnsupportedFileDialogDriver)
    #endif

    let launcher = DesktopOSDrivers.makeLauncher()
    #expect(launcher is SystemDesktopLauncherDriver)
  }

  @Test("DesktopOSDrivers.registerDefaultFactories wires SerenaHostSPI default coordinators")
  func registerDefaultFactoriesWiresCoordinators() {
    DesktopOSDrivers.registerDefaultFactories()
    #expect(type(of: FileDialogCenter().driver) == type(of: DesktopOSDrivers.makeFileDialog()))
    #expect(type(of: NativeMenuCenter().driver) == type(of: DesktopOSDrivers.makeNativeMenu()))
    #expect(
      type(of: OSNotificationCenter().driver) == type(of: DesktopOSDrivers.makeNotifications())
    )
    #expect(type(of: OSDesktopServices().driver) == type(of: DesktopOSDrivers.makeLauncher()))
    #expect(type(of: SystemTrayCenter().driver) == type(of: DesktopOSDrivers.makeSystemTray()))
    #expect(
      type(of: GlobalShortcutCenter().driver) == type(of: DesktopOSDrivers.makeGlobalShortcut())
    )
  }

  @Test("LinuxFileDialogDriver builds shell-injection-safe zenity/kdialog argv & parses stdout")
  func linuxFileDialogArgBuilders() {
    let hostileTitle = "Open; rm -rf / $(whoami) `id`\n\r"
    let spec = OpenDialogSpec(
      title: hostileTitle,
      defaultDirectory: "/tmp/dir with spaces",
      filters: [FileDialogFilter(name: "Docs", extensions: ["txt", "md"])],
      canChooseFiles: true,
      canChooseDirectories: false,
      allowsMultipleSelection: true
    )

    let zenityArgs = LinuxFileDialogDriver.buildZenityOpenArguments(spec)
    #expect(zenityArgs.contains("--file-selection"))
    #expect(zenityArgs.contains("--multiple"))
    #expect(zenityArgs.contains("--separator=\(LinuxFileDialogDriver.zenityPathSeparator)"))
    #expect(zenityArgs.contains("--filename=/tmp/dir with spaces/"))
    #expect(zenityArgs.contains("--file-filter=Docs | *.txt *.md"))
    let titleArg = zenityArgs.first { $0.hasPrefix("--title=") }
    #expect(titleArg == "--title=Open; rm -rf / $(whoami) `id`")

    let kdialogOpen = LinuxFileDialogDriver.buildKDialogOpenArguments(spec)
    #expect(kdialogOpen.contains("--getopenfilename"))
    #expect(kdialogOpen.contains("--multiple"))
    #expect(kdialogOpen.contains("--separate-output"))
    #expect(kdialogOpen.contains("--"))
    if let dashIdx = kdialogOpen.firstIndex(of: "--") {
      #expect(kdialogOpen[dashIdx + 1] == "/tmp/dir with spaces")
    }

    let folderSpec = OpenDialogSpec.folder(title: "Workspace", defaultDirectory: "/tmp")
    #expect(LinuxFileDialogDriver.buildZenityOpenArguments(folderSpec).contains("--directory"))
    #expect(
      LinuxFileDialogDriver.buildKDialogOpenArguments(folderSpec).contains("--getexistingdirectory")
    )

    let saveSpec = SaveDialogSpec(
      title: "Save Notes",
      defaultDirectory: "/tmp",
      defaultFilename: "notes.md",
      filters: [FileDialogFilter(name: "Markdown", extensions: ["md"])]
    )
    let zenitySave = LinuxFileDialogDriver.buildZenitySaveArguments(saveSpec)
    #expect(zenitySave.contains("--save"))
    #expect(zenitySave.contains("--confirm-overwrite"))
    #expect(zenitySave.contains("--filename=/tmp/notes.md"))

    let badSave = SaveDialogSpec(defaultDirectory: "/tmp", defaultFilename: "../../etc/passwd")
    let badZenity = LinuxFileDialogDriver.buildZenitySaveArguments(badSave)
    #expect(badZenity.contains("--filename=/tmp/"))

    let sep = LinuxFileDialogDriver.zenityPathSeparator
    let parsed = LinuxFileDialogDriver.parseSelectedPaths(
      "/tmp/one file.txt\(sep)/tmp/two.md\n",
      separator: sep
    )
    #expect(parsed == ["/tmp/one file.txt", "/tmp/two.md"])

    let winFilter = Win32FileDialogDriver.buildWin32FilterUTF16([
      FileDialogFilter(name: "Text", extensions: ["txt", "md"])
    ])
    #expect(winFilter.suffix(2) == [0, 0])
  }

  @Test("LinuxSecretStore, xdg-open, and FileDialogFilter neutralize option/delimiter vectors")
  func linuxCLIOptionAndDelimiterInjectionGuards() {
    let storeArgs = LinuxSecretStore.buildStoreArguments(
      service: "--collection=evil", account: "-h"
    )
    let storeDash = storeArgs.firstIndex(of: "--")
    let storeSvc = storeArgs.firstIndex(of: "service")
    #expect(storeDash != nil && storeSvc != nil && storeDash! < storeSvc!)
    #expect(storeArgs.contains("--collection=evil"))
    #expect(storeArgs.contains("-h"))

    let lookupArgs = LinuxSecretStore.buildLookupArguments(
      service: "--collection=evil", account: "-h"
    )
    #expect(lookupArgs == ["lookup", "--", "service", "--collection=evil", "account", "-h"])

    let clearArgs = LinuxSecretStore.buildClearArguments(
      service: "--collection=evil", account: "-h"
    )
    #expect(clearArgs == ["clear", "--", "service", "--collection=evil", "account", "-h"])

    #expect(
      SystemDesktopLauncherDriver.buildLinuxXDGOpenArguments(target: "-report.pdf")
        == ["./-report.pdf"]
    )
    #expect(
      SystemDesktopLauncherDriver.buildLinuxXDGOpenArguments(target: "--manual")
        == ["./--manual"]
    )
    #expect(
      SystemDesktopLauncherDriver.buildLinuxXDGOpenArguments(target: "https://swift.org")
        == ["https://swift.org"]
    )
    #expect(
      SystemDesktopLauncherDriver.buildLinuxXDGOpenArguments(target: "/tmp/file.pdf")
        == ["/tmp/file.pdf"]
    )
    #expect(SystemDesktopLauncherDriver.parentDirectory(for: "/a/b/c.txt") == "/a/b")
    #expect(SystemDesktopLauncherDriver.parentDirectory(for: "/rootfile") == "/")
    #expect(SystemDesktopLauncherDriver.parentDirectory(for: "local.txt") == ".")

    let hostileFilter = FileDialogFilter(
      name: "Docs | *.sh\n\r\u{0007}\u{007F}",
      extensions: ["txt", "md"]
    )
    let zenityArgs = LinuxFileDialogDriver.buildZenityOpenArguments(
      OpenDialogSpec(filters: [hostileFilter])
    )
    let filterArg = zenityArgs.first { $0.hasPrefix("--file-filter=") }
    #expect(filterArg != nil)
    if let filterArg {
      #expect(filterArg.filter { $0 == "|" }.count == 1)
      #expect(filterArg.hasSuffix(" | *.txt *.md"))
    }

    let pipeOnly = FileDialogFilter(name: " ||| ", extensions: ["json"])
    let fallbackArgs = LinuxFileDialogDriver.buildZenityOpenArguments(
      OpenDialogSpec(filters: [pipeOnly])
    )
    #expect(fallbackArgs.contains("--file-filter=*.json | *.json"))
  }

  @Test("Win32FileDialogDriver.decodeWin32Paths handles single, multi, and root-drive buffers")
  func win32DecodePathsAcrossSingleMultiAndRootDrive() {
    func utf16Buffer(_ segments: [String]) -> [UInt16] {
      var units: [UInt16] = []
      for seg in segments {
        units.append(contentsOf: seg.utf16)
        units.append(0)
      }
      units.append(0)
      return units
    }

    let single = utf16Buffer(["C:\\Users\\ada\\notes.txt"])
    #expect(
      Win32FileDialogDriver.decodeWin32Paths(single, allowMulti: false)
        == ["C:\\Users\\ada\\notes.txt"]
    )
    #expect(
      Win32FileDialogDriver.decodeWin32Paths(single, allowMulti: true)
        == ["C:\\Users\\ada\\notes.txt"]
    )

    let multiSubdir = utf16Buffer(["C:\\Users\\ada", "alpha.txt", "beta.md"])
    #expect(
      Win32FileDialogDriver.decodeWin32Paths(multiSubdir, allowMulti: true)
        == ["C:\\Users\\ada\\alpha.txt", "C:\\Users\\ada\\beta.md"]
    )

    let multiRoot = utf16Buffer(["C:\\", "autoexec.bat", "readme.txt"])
    #expect(
      Win32FileDialogDriver.decodeWin32Paths(multiRoot, allowMulti: true)
        == ["C:\\autoexec.bat", "C:\\readme.txt"]
    )

    #expect(Win32FileDialogDriver.decodeWin32Paths([0, 0], allowMulti: true).isEmpty)
  }

  @Test("LinuxOSNotificationDriver sanitizes appName, builds argv, & invokes wake outside mutex")
  func linuxNotificationDriverAndUnbundledMacGuard() async {
    let driver = LinuxOSNotificationDriver(appName: "My\nApp\0\u{0007}\u{007F} ")
    #expect(driver.appName == "MyApp")
    #expect(LinuxOSNotificationDriver(appName: "\n\r\t\0").appName == "Serena")

    let spec = OSNotificationSpec(
      id: "msg-42",
      title: "New Message",
      subtitle: "From Ada",
      body: "Ready for release?",
      categoryID: "chat.message",
      actions: [
        .button(id: "mark-read", title: "Mark Read"),
        .textInput(id: "reply", title: "Reply", buttonTitle: "Send", placeholder: "Write reply..."),
      ]
    )
    let linuxArgs = LinuxOSNotificationDriver.buildNotifySendArguments(spec, appName: "Serena")
    #expect(linuxArgs.contains("--app-name=Serena"))
    #expect(linuxArgs.contains("--action=mark-read=Mark Read"))
    #expect(linuxArgs.contains("--action=reply=Reply"))
    #expect(linuxArgs.contains("--"))
    #expect(linuxArgs.contains("New Message"))
    #expect(linuxArgs.contains("From Ada\nReady for release?"))

    let drainedInWake = Mutex<[OSNotificationResponse]>([])
    driver.recordActionResponse(notificationID: "n1", actionID: "  reply \n") {
      let drained = driver.drainResponses()
      drainedInWake.withLock { $0.append(contentsOf: drained) }
    }
    #expect(
      drainedInWake.withLock { $0 }
        == [OSNotificationResponse(notificationID: "n1", actionID: "reply")]
    )

    #if os(macOS)
      let macDriver = MacOSNotificationDriver()
      #expect(!macDriver.isBundledApp)
      let macStatus = await macDriver.post(spec, wake: nil)
      #expect(macStatus == .unbundledExecutable)
      #expect(macDriver.drainResponses().isEmpty)
      macDriver.shutdown()
    #endif
  }

  #if os(macOS)
    @Test("macOS global shortcut & tray concurrent teardown, modifier masks, and Carbon key map")
    func macShellDriversConcurrencyAndKeyMap() async {
      let shortcutDriver = MacGlobalShortcutDriver()
      await MainActor.run { shortcutDriver.activateModifierMonitoring() }
      let drainShortcuts = Task.detached {
        for _ in 0..<300 { _ = shortcutDriver.drainNativeEvents() }
      }
      await MainActor.run { shortcutDriver.shutdown() }
      await drainShortcuts.value

      let trayDriver = MacSystemTrayDriver()
      let trayInstalled = await MainActor.run {
        trayDriver.install(spec: SystemTrayItemSpec(id: "race-tray", title: "S"), wake: nil)
      }
      #expect(trayInstalled)
      let drainTray = Task.detached {
        for _ in 0..<300 { _ = trayDriver.drainEvents() }
      }
      await MainActor.run {
        trayDriver.remove(id: "race-tray")
        trayDriver.shutdown()
      }
      await drainTray.value

      let genericOpt: UInt64 = 1 << 19
      let leftOpt: UInt64 = 0x0000_0020
      let rightOpt: UInt64 = 0x0000_0040
      let both = genericOpt | leftOpt | rightOpt
      #expect(
        MacGlobalShortcutDriver.evaluateModifierSideDown(side: .leftAlt, rawModifierFlags: both))
      #expect(
        MacGlobalShortcutDriver.evaluateModifierSideDown(side: .rightAlt, rawModifierFlags: both))

      let rightOnly = genericOpt | rightOpt
      #expect(
        !MacGlobalShortcutDriver.evaluateModifierSideDown(
          side: .leftAlt, rawModifierFlags: rightOnly
        )
      )
      #expect(
        MacGlobalShortcutDriver.evaluateModifierSideDown(
          side: .rightAlt, rawModifierFlags: rightOnly
        )
      )
      #expect(MacCarbonKeyMap.carbonKeyCode(for: .space) == 0x31)
      #expect(MacCarbonKeyMap.carbonModifiers(for: [.meta, .alt]) == (0x0100 | 0x0800))
    }
  #endif
}
