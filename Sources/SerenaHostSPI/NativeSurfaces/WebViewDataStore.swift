private import Synchronization

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// SOCKS5 endpoint. Proxy failures must never trigger a direct connection.
public struct HostPort: Sendable, Hashable {
  public let host: String
  public let port: UInt16

  public init?(host: String, port: UInt16) {
    guard !host.isEmpty, !host.utf8.contains(0), port > 0 else { return nil }
    self.host = host
    self.port = port
  }
}

public struct WebViewCookie: Sendable, Hashable {
  public let name: String
  public let value: String
  public let domain: String
  public let path: String
  public let isSecure: Bool
  public let isHTTPOnly: Bool
  public let expires: Date?

  public init(
    name: String, value: String, domain: String, path: String = "/",
    isSecure: Bool = false, isHTTPOnly: Bool = false, expires: Date? = nil
  ) {
    self.name = name
    self.value = value
    self.domain = domain
    self.path = path
    self.isSecure = isSecure
    self.isHTTPOnly = isHTTPOnly
    self.expires = expires
  }

  package func matches(_ other: Self) -> Bool {
    name == other.name && path == other.path && domain.lowercased() == other.domain.lowercased()
  }
}

/// A shared browser session. Dropping the last reference also releases its native session.
public final class WebViewDataStore: Sendable, Hashable {
  public static let `default` = WebViewDataStore()
  public let socks5Proxy: HostPort?
  public let persistentIdentifier: UUID?
  private let native = Mutex<(any Sendable)?>(nil)
  private let cookies = Mutex<[WebViewCookie]>([])

  private init(socks5Proxy: HostPort? = nil, persistentIdentifier: UUID? = nil) {
    self.socks5Proxy = socks5Proxy
    self.persistentIdentifier = persistentIdentifier
  }

  /// Select a named on-disk browser profile. Reuse its identifier across launches.
  /// Returns nil for a zero identifier or a host without named browser profiles.
  public static func persistent(identifier: UUID) -> WebViewDataStore? {
    #if os(macOS)
      guard identifier.uuidString != "00000000-0000-0000-0000-000000000000" else { return nil }
      return WebViewDataStore(persistentIdentifier: identifier)
    #else
      return nil
    #endif
  }

  public static func ephemeral(socks5Proxy: HostPort? = nil) -> WebViewDataStore {
    WebViewDataStore(socks5Proxy: socks5Proxy)
  }

  public static func == (lhs: WebViewDataStore, rhs: WebViewDataStore) -> Bool { lhs === rhs }
  public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

  @MainActor
  package func session<T: Sendable>(make: () -> T) -> T {
    if let existing = native.withLock({ $0 as? T }) { return existing }
    let created = make()
    native.withLock { $0 = created }
    return created
  }

  package func portableCookies() -> [WebViewCookie] {
    cookies.withLock { values in
      values.removeAll { ($0.expires ?? .distantFuture) <= Date() }
      return values
    }
  }

  package func updatePortableCookie(_ cookie: WebViewCookie, delete: Bool) {
    cookies.withLock { values in
      values.removeAll { $0.matches(cookie) }
      if !delete { values.append(cookie) }
    }
  }
}
