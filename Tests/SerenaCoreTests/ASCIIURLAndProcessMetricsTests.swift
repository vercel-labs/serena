import SerenaCore
import Testing

@Suite("SerenaCore ASCII, URL Sanitizer & ProcessMetrics")
struct ASCIIURLAndProcessMetricsTests {
  @Test("String.trimmingASCIIWhitespace trims only ASCII whitespace and preserves Unicode")
  func trimmingASCIIWhitespace() {
    #expect("".trimmingASCIIWhitespace() == "")
    #expect("   \t\r\n  ".trimmingASCIIWhitespace() == "")
    #expect("hello".trimmingASCIIWhitespace() == "hello")
    #expect("  \t hello \r\n ".trimmingASCIIWhitespace() == "hello")
    #expect("\n\ta b\tc\r\n".trimmingASCIIWhitespace() == "a b\tc")

    // Non-ASCII whitespace (U+00A0 NBSP, U+2003 EM SPACE) is intentionally preserved.
    let nbsp = "\u{00A0}serena\u{00A0}"
    #expect(nbsp.trimmingASCIIWhitespace() == nbsp)
    #expect("  \u{00A0}hi\t ".trimmingASCIIWhitespace() == "\u{00A0}hi")
  }

  @Test("String.lowercasedASCII folds A-Z and preserves non-ASCII scalars verbatim")
  func lowercasedASCII() {
    #expect("".lowercasedASCII() == "")
    #expect("already-lower-123".lowercasedASCII() == "already-lower-123")
    #expect("HTTPS://Serena.DEV/Docs?Q=ABC".lowercasedASCII() == "https://serena.dev/docs?q=abc")
    // Non-ASCII uppercase letters remain untouched.
    #expect("CAFÉ-Ω-AZ".lowercasedASCII() == "cafÉ-Ω-az")
    #expect("[@]AZaz[`]".lowercasedASCII() == "[@]azaz[`]")
  }

  @Test("Opt-in schemes preserve the denylist and restrict file links to local paths")
  func applicationLinks() {
    let schemes: Set<String> = [
      "Hub", "hub+agent", "file", "javascript", "vbscript", "data", "https", "1bad", "bad_name",
    ]
    for raw in [
      "HUB://thread/1", "hub+agent:profile", "file:///docs/Read%20Me.md",
      "file:///docs/file?view=1#page",
    ] {
      #expect(SerenaURLSanitizer.sanitize(raw) == nil)
      #expect(SerenaURLSanitizer.sanitize(raw, allowedSchemes: schemes) == raw)
    }
    for raw in [
      "JaVaScRiPt:alert(1)", "VBScript:msgbox(1)", "data:text/html,ok", "1bad:123",
      "bad_name:123", "https:missing", "hub:", "hub://", "hub:///post", "hub://@evil",
      "hub://bad\\path", "file://server/share", "file:relative", "file:////host/p",
      "file:///dir/..?key", "file:///dir/..#x", "file:///?x", "file:///#x",
      "file:///docs/../open", "file:///docs/%2E%2e/open", "file:///x%00", "file:///a%2fb",
    ] {
      #expect(SerenaURLSanitizer.sanitize(raw, allowedSchemes: schemes) == nil, "Input \(raw)")
    }
  }

  @Test("Combining marks do not hide ASCII scheme, authority or traversal delimiters")
  func markedDelimiters() {
    let blocked = [
      "javascript:\u{301}alert(1)", "data:\u{300}text/html,test", "vbscript:\u{FE0F}x",
    ]
    for value in blocked {
      #expect(SerenaURLSanitizer.sanitize(value) == nil)
      #expect(
        SerenaURLSanitizer.sanitize(value, allowedSchemes: ["javascript", "vbscript", "data"])
          == nil)
    }
    #expect(SerenaURLSanitizer.sanitize("hub:\u{200D}payload") == nil)
    for link in [
      "file:///docs/../\u{301}a", "file:///a%2F\u{301}b", "hub://x\\\u{301}y",
      "//\u{301}example.org", "https://@\u{301}example.org",
    ] {
      #expect(SerenaURLSanitizer.sanitize(link, allowedSchemes: ["file", "hub"]) == nil)
    }
    #expect(SerenaURLSanitizer.sanitize("about/#e\u{301}:a") != nil)
  }

  @Test("SerenaURLSanitizer allows safe schemes/paths and blocks unsafe vectors")
  func urlSanitizerAllowlistAndBlocks() {
    // Allowed URLs & paths (trimmed).
    #expect(
      SerenaURLSanitizer.sanitize("  https://example.com/a?b=1#c  ")
        == "https://example.com/a?b=1#c"
    )
    #expect(
      SerenaURLSanitizer.sanitize("HTTP://Example.com:8080/path")
        == "HTTP://Example.com:8080/path"
    )
    #expect(SerenaURLSanitizer.sanitize("mailto:team@serena.dev") == "mailto:team@serena.dev")
    #expect(SerenaURLSanitizer.sanitize("/docs/getting-started") == "/docs/getting-started")
    #expect(SerenaURLSanitizer.sanitize("./local/index.html") == "./local/index.html")
    #expect(SerenaURLSanitizer.sanitize("../parent/file") == "../parent/file")
    #expect(SerenaURLSanitizer.sanitize("#section-2") == "#section-2")
    #expect(SerenaURLSanitizer.sanitize("relative/path:v1") == "relative/path:v1")
    #expect(SerenaURLSanitizer.sanitize("page?key=a:b") == "page?key=a:b")

    // tel: gated strictly by allowTel.
    #expect(SerenaURLSanitizer.sanitize("tel:+15551234567") == nil)
    #expect(SerenaURLSanitizer.sanitize("tel:+15551234567", allowTel: true) == "tel:+15551234567")
    #expect(SerenaURLSanitizer.sanitize("tel:", allowTel: true) == nil)

    // Blocked dangerous schemes, empty authorities, protocol-relative, backslash, and controls.
    let rejected = [
      "",
      "   \t\n ",
      "javascript:alert(1)",
      "JaVaScRiPt:alert(1)",
      "vbscript:msgbox(1)",
      "data:text/html,<h1>x</h1>",
      "file:///etc/passwd",
      "custom-scheme:payload",
      "//evil.example/path",
      "/\\evil.example",
      "\\evil.example",
      "https://",
      "http://",
      "https://@example.com",
      "https://:8080/path",
      "https://example.com\\evil/path",
      "mailto:",
      "https://example.com/a b",
      "https://example.com/a\nb",
      "https://example.com/a\u{0000}b",
      "https://example.com/a\u{007F}b",
      "https://example.com/a\u{0085}b",
    ]
    for raw in rejected {
      #expect(SerenaURLSanitizer.sanitize(raw, allowTel: true) == nil)
    }
  }

  @Test("ProcessMetrics.residentBytes reports live positive process RSS")
  func processMetricsResidentBytes() {
    let rss = ProcessMetrics.residentBytes()
    #if os(macOS) || os(Linux) || os(Windows) || os(WASI)
      #expect(rss > 0)
    #else
      #expect(rss >= 0)
    #endif
  }
}
