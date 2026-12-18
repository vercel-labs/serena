# Native Wayland windows and Linux services

**Recommendation.** Qualify an SDL build with native Wayland and X11 support first.
Treat desktop services as a separate experiment. Neither task requires a Swift Wayland
protocol implementation, a second event loop, or a mandatory GTK dependency.

## What the Linux package contains

The [pinned SDL3 archive][pins] in `deps-2026.12.3` contains static libraries for
x86_64 and aarch64. The [build recipe][recipe] enables video and disables SDL GPU,
rendering, dialogs and tray support. `SDL_WAYLAND_SHARED=ON` controls how dependencies
are loaded. It cannot establish that a Wayland driver was compiled.

Both archive slices expose X11, offscreen and dummy video bootstrap symbols and lack
a Wayland bootstrap. Enumerating the bundled library with `SDL_GetNumVideoDrivers` and
`SDL_GetVideoDriver` on Linux arm64 returned `x11`, `offscreen`, `dummy` and `evdev`.
These checks describe this particular artifact. The x86_64 evidence is static.
A window opened through XWayland still uses SDL's X11 driver.

To inspect the pinned artifact in a clean directory on Linux, use GNU binutils and
verify the archive against the [recorded digest][pins] before unpacking.

```sh
archive=SerenaSDL3-linux.artifactbundle.zip
gh release download deps-2026.12.3 --repo vercel-labs/serena --pattern "$archive"
digest=e05b1e34e3a6f03b1cc8e4656680808d96bdffba330128977fec76b6c070a38a
printf '%s  %s\n' "$digest" "$archive" | sha256sum --check - && unzip -q "$archive"
find . -name '*.a' -exec nm -A -g --defined-only {} + | grep -i bootstrap
```

[Surface extraction][surface] already reads SDL's Wayland display and surface properties.
The [Wayland bridge][bridge] can locate protocol functions. Neither check proves a
window can complete configure, present or receive text input. [Rune's loader][rune]
keeps the native library alive alongside live objects. Apply that principle to the
SDL driver, window, surface and any optional shared display.

## Prove the video driver independently of the GPU

1. Build both Linux slices with Wayland, protocol definitions, input and decoration
   development packages installed. Explicitly require both video backends. Keep the
   dynamic system library policy and the narrow SDL feature set. Save the dependency
   versions, CMake capability report, binary digest and enumerated driver names.
   Fail packaging if either driver is absent. Test each slice on its target architecture.
2. In a Wayland session, select a known Wayland-enabled shared SDL through
   `SERENA_SDL3_LIB`. Force the driver in the lifecycle probe because that probe
   otherwise prefers X11 when `DISPLAY` is set. Confirm the printed driver. Then
   repeat on X11, including a system without a Wayland session. Test unset overrides
   separately to establish what a packaged application selects.

   ```sh
   export SERENA_LIFECYCLE_PROBE=1
   export SERENA_SDL3_LIB=/absolute/path/to/libSDL3.so.0
   export SERENA_DISABLE_BUNDLED_DEPS=1
   SERENA_LIFECYCLE_VIDEO_DRIVER=wayland SDL_VIDEO_DRIVER=wayland \
     swift run --disable-default-traits serena-lifecycle
   SERENA_LIFECYCLE_VIDEO_DRIVER=x11 SDL_VIDEO_DRIVER=x11 \
     swift run --disable-default-traits serena-lifecycle
   unset SERENA_SDL3_LIB SERENA_DISABLE_BUNDLED_DEPS
   ```

3. Exercise a visible application under a real compositor. Confirm the native driver,
   display and surface identities, Vulkan adapter and actual presentation. Test damage
   after resize, scale changes across monitors, IME composition, focus, clipboard,
   drag and drop, pointer capture, wake from idle and closing one of two windows.
   Force a failure between surface acquisition and presentation. Prove the renderer
   detaches before SDL destroys the window and the display. Test the optional WebKitGTK
   child separately with the same display owner and its bounded pump.
4. Repeat with the candidate archive linked statically and overrides unset. For arm64
   use `--disable-default-traits --traits BundledSDL3,BundledWGPU` to omit the
   x86_64-only AccessKit archive. Verify the linked library selection. Compare
   startup time, idle wakeups, event-to-present latency and packaged dependencies
   against X11. Keep X11 available. Publish an immutable release and pin checksums
   only after both architectures pass. Document any untested compositor explicitly.

The lifecycle probe runs without a live GPU requirement. An offscreen Lavapipe test
also cannot prove compositor presentation. Capture the two independent results.
Keep accessibility availability separate as well. The bundled Linux AccessKit
artifact targets x86_64. Test AT-SPI with an appropriate provider on each architecture.

## Deliver a portal file dialog first

[File dialogs][dialogs] currently invoke `zenity` or `kdialog`. Notifications use
[`notify-send`][notify]. Keep [driver selection][drivers] in `SerenaDesktopServices`.
Use a private transport behind the existing Swift driver contract and test the protocol
against a private session bus. [Rune's portal implementation][portal] is useful for
its request cancellation and separate deadlines. Its [notifications][notifications]
illustrate that desktop notification delivery has a different lifetime from a dialog.

- [Shell sessions][shell] share a file dialog center. Pass a package-only parent
  capability from the invoking window through the request, or give each window its own
  driver. Avoid inferring a parent from whichever window is focused when the bus replies.
- Model one file chooser request with `StateMachine` and an `Attempt`. Bind it to
  the initiating window generation. Export a valid Wayland parent handle or the X11
  window ID. Revoke an exported handle on every terminal path. Never send a pointer
  as a portal parent identifier.
- Subscribe for the response before issuing the call. Correlate the request token,
  sender and actual returned object path. Bound service discovery and method calls.
  Leave user think time open. On task cancellation or window close, close an active
  request, dispose its subscription and complete the caller exactly once. Handle
  cancellation during method dispatch and a service restart with a late reply.
- Distinguish unavailable service, user dismissal, denial, invalid result and I/O
  failure inside the transport before mapping to `FileDialogResult`. Allow the helper
  fallback only for unavailability when policy permits.
  Never open a second picker after dismissal or denial. Validate URI schemes, escaping,
  non-ASCII paths, multiple selections, save confirmation and document portal grants.
- Reuse the private bus setup pattern in [the wake test][wake]. Script immediate,
  delayed, duplicate, malformed and out-of-order responses from a fake service.
  Include two windows choosing concurrently. Confirm no callbacks, tasks or exported
  handles survive shutdown and no desktop thread blocks on the bus.

Keep the implementation opt-in until the cancellation matrix and real GNOME and KDE
sessions pass. Then evaluate notifications and URL opening independently. Require a
measured capability gap in SDL itself before proposing a first-party Wayland host.

[pins]: ../docs/native/deps-2026.12.3.json
[recipe]: ../scripts/deps/build-sdl3.sh
[surface]: ../Sources/SerenaHost/SDL3/SDL3WindowHost+Surface.swift
[bridge]: ../Sources/SerenaHost/SDL3/SDL3AndWaylandBridge.swift
[drivers]: ../Sources/SerenaDesktopServices/DesktopOSDrivers.swift
[shell]: ../Sources/SerenaDesktop/DesktopShellRuntime.swift
[dialogs]: ../Sources/SerenaDesktopServices/FileDialogDrivers.swift
[notify]: ../Sources/SerenaDesktopServices/LinuxOSNotificationDriver.swift
[wake]: ../scripts/test-desktop-wake.py
[rune]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-wayland/src/ffi.rs
[portal]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-shell/src/file_dialog/portal.rs
[notifications]: https://github.com/anomalyco/rune/blob/e8662cdb58efd2596547d165b05d22959afdc26b/crates/rune-notify/src/linux.rs
