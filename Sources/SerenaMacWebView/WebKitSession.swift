#if os(macOS)
  private import Network
  package import SerenaHostSPI
  internal import WebKit

  @MainActor
  package final class WebKitSession {
    internal let store: WKWebsiteDataStore

    private init(_ token: WebViewDataStore) {
      if let identifier = token.persistentIdentifier {
        store = WKWebsiteDataStore(forIdentifier: identifier)
      } else {
        store = token === WebViewDataStore.default ? .default() : .nonPersistent()
      }
      if let proxy = token.socks5Proxy {
        let endpoint = NWEndpoint.hostPort(
          host: .init(proxy.host), port: .init(integerLiteral: proxy.port)
        )
        var configuration = ProxyConfiguration(socksv5Proxy: endpoint)
        configuration.allowFailover = false
        store.proxyConfigurations = [configuration]
      }
    }

    internal static func resolve(_ token: WebViewDataStore) -> WebKitSession {
      token.session { WebKitSession(token) }
    }

    package static func cookies(_ token: WebViewDataStore) async -> [WebViewCookie] {
      let cookies = await resolve(token).store.httpCookieStore.allCookies()
      return cookies.map {
        WebViewCookie(
          name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
          isSecure: $0.isSecure, isHTTPOnly: $0.isHTTPOnly, expires: $0.expiresDate
        )
      }
    }

    package static func update(
      _ cookie: WebViewCookie, token: WebViewDataStore, delete: Bool
    ) async throws {
      let jar = resolve(token).store.httpCookieStore
      var properties: [HTTPCookiePropertyKey: Any] = [
        .name: cookie.name, .value: cookie.value, .domain: cookie.domain, .path: cookie.path,
      ]
      if let expires = cookie.expires { properties[.expires] = expires }
      if cookie.isSecure { properties[.secure] = "TRUE" }
      if cookie.isHTTPOnly { properties[.init("HttpOnly")] = "TRUE" }
      guard let native = HTTPCookie(properties: properties),
        !cookie.isHTTPOnly || native.isHTTPOnly
      else { throw NativeSurfaceError.creationFailed("Invalid cookie properties") }
      if delete { await jar.deleteCookie(native) } else { await jar.setCookie(native) }
    }
  }
#endif
