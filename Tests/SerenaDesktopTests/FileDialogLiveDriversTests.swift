import SerenaHostSPI
import Testing

@testable import SerenaDesktopServices

@Suite("File Dialog Live Drivers Cancellation & Error Classification")
struct FileDialogLiveDriversTests {
  @Test("LinuxFileDialogDriver distinguishes explicit cancel from crash, failure, and bad output")
  func linuxFileDialogClassificationAndPathPreservation() {
    let sep = LinuxFileDialogDriver.zenityPathSeparator
    func classify(
      tool: String = "zenity", exit: Int32? = nil, sig: Int32? = nil,
      out: String = "", err: String = "", s: String? = sep
    ) -> FileDialogResult {
      LinuxFileDialogDriver.classifyToolResult(
        tool: tool, exitCode: exit, signal: sig, stdout: out, stderr: err, separator: s
      )
    }

    #expect(classify(exit: 1) == .cancelled)
    #expect(classify(exit: 1, err: "Gtk-Message: 10:00:00: mapped without parent\n") == .cancelled)
    #expect(classify(exit: 1, err: "QStandardPaths: XDG_RUNTIME_DIR not set\n") == .cancelled)

    #expect(
      classify(exit: 1, err: "MESA-ERROR: failed to create display\n")
        == .unavailable("zenity failed (exit code 1): MESA-ERROR: failed to create display")
    )
    #expect(
      classify(tool: "kdialog", exit: 1, err: "qt.qpa.wayland: Failed to create wl_display\n")
        == .unavailable("kdialog failed (exit code 1): qt.qpa.wayland: Failed to create wl_display")
    )
    #expect(
      classify(exit: 1, err: "Anzeige kann nicht geöffnet werden\n")
        == .unavailable("zenity failed (exit code 1): Anzeige kann nicht geöffnet werden")
    )
    #expect(
      classify(exit: 1, err: "\u{1B}[31mFailed to open display\u{1B}[0m\u{0007}\n")
        == .unavailable("zenity failed (exit code 1): Failed to open display")
    )
    #expect(!classify(exit: 1, out: "/tmp/unexpected\n").isCancelled)

    #expect(classify(sig: 11) == .unavailable("zenity terminated by signal 11"))
    #expect(classify(exit: 5) == .unavailable("zenity failed (exit code 5)"))
    #expect(
      classify(exit: 255, err: "err\n\tline2")
        == .unavailable("zenity failed (exit code 255): err line2")
    )

    for badOut in ["", "\n", "   \n", "/tmp/a\0b\n", "/tmp/a\(sep)\(sep)/tmp/b\n"] {
      let res = classify(exit: 0, out: badOut)
      #expect(!res.isCancelled && res.paths.isEmpty)
    }
    // Single-selection kdialog/zenity and save panels (separator: nil) preserve embedded LF.
    #expect(
      classify(tool: "kdialog", exit: 0, out: "/tmp/a\nb.txt\n", s: nil)
        == .selected(["/tmp/a\nb.txt"])
    )
    #expect(classify(exit: 0, out: "/tmp/a.txt\n\n", s: nil) == .selected(["/tmp/a.txt\n"]))
    #expect(
      classify(exit: 0, out: "/tmp/a\nb.txt\(sep)/tmp/c.md\n", s: sep)
        == .selected(["/tmp/a\nb.txt", "/tmp/c.md"])
    )

    let noisy = "\u{1B}[31m" + String(repeating: "x", count: 260) + "\0\n\u{007F}"
    let clean = LinuxFileDialogDriver.sanitizeErrorDetail(noisy)
    #expect(clean.count == 200 && clean.hasSuffix("...") && !clean.contains("\u{1B}"))
  }

  @Test("Win32FileDialogDriver distinguishes cancel from CommDlgExtendedError and bad buffer")
  func win32FileDialogClassificationAndMalformedBuffers() async {
    let validSingle: [UInt16] = Array("C:\\a.txt".utf16) + [0, 0]
    let missingListTerm: [UInt16] = Array("C:\\dir".utf16) + [0] + Array("a.txt".utf16) + [0]
    let loneSurrogate: [UInt16] = [0xD800, 0, 0]

    #expect(
      Win32FileDialogDriver.classifyWin32Result(
        accepted: false, extendedError: 0, fileBuffer: [0, 0], allowMulti: false
      ) == .cancelled
    )
    #expect(
      Win32FileDialogDriver.classifyWin32Result(
        accepted: false, extendedError: 0x3003, fileBuffer: [0, 0], allowMulti: true
      ) == .unavailable("Win32 file dialog failed (CommDlgExtendedError 0x3003)")
    )
    #expect(
      Win32FileDialogDriver.classifyWin32Result(
        accepted: false, extendedError: 0xFFFF, fileBuffer: [0, 0], allowMulti: false
      ) == .unavailable("Win32 file dialog failed (CommDlgExtendedError 0xFFFF)")
    )
    #expect(
      Win32FileDialogDriver.classifyWin32Result(
        accepted: true, extendedError: 0xFFFF, fileBuffer: validSingle, allowMulti: false
      ) == .selected(["C:\\a.txt"])
    )
    for badBuf in [[0, 0], [], missingListTerm, loneSurrogate] {
      let res = Win32FileDialogDriver.classifyWin32Result(
        accepted: true, extendedError: 0, fileBuffer: badBuf, allowMulti: true
      )
      #expect(!res.isCancelled && res.paths.isEmpty)
    }

    #if !os(Windows)
      let driver = Win32FileDialogDriver()
      #expect(!(await driver.showOpenPanel(.files())).isCancelled)
      #expect(!(await driver.showSavePanel(SaveDialogSpec())).isCancelled)
    #endif
  }
}
