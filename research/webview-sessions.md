# WebKit profile, challenge and transfer probes

Run the focused probes on macOS with Swift 6.4.4 using
`swift test --filter WebViewSandbox`. Network tests use loopback only.

* `namedStores` selects a WebKit website data store by UUID. A second token with the same
  identifier must see the first cookie. A different UUID must see an empty cookie store.
  The probe removes both temporary profiles. The portable suite rejects the all-zero UUID
  before calling WebKit, whose API documents an exception for that value. The profile
  factory returns nil on systems without named stores. This check covers profile selection
  in a running application. WebKit owns persistence across process launches and cookie expiry.
* `protectionSpace` serves an HTTP Basic challenge on a random loopback port. It checks
  the transport, port, host, method, realm, proxy bit and failure count before declining.
  The page URL alone cannot identify a subresource's protection space. The portable challenge
  carries no proposed credential and WebKit uses supplied credentials for the request only.
* `download` deliberately holds a response open. The probe waits for a positive byte count
  from WebKit's Progress observations, cancels, then waits for both removal of the staged
  file and a terminal cancelled status. Closing the native surface also stops its transfers.
  A completed transfer reports its final URL only after the move succeeds. Portable tests
  cover a racing destination file, delayed writer cancellation and out-of-order updates.

Swift 6.4.4 on arm64 macOS 27 passed the 10 portable tests and 12 live WebKit tests.
The loopback challenge requires the SDK's async delegate selector
`webView(_:respondTo:)`. The download probe observed a positive byte count before
cancellation and verified cleanup and stream completion.
