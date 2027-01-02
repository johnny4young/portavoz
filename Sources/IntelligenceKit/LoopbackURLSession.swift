import Foundation

/// Ephemeral `URLSession` isolated from system proxies, caches, cookies, and
/// credential storage so loopback model calls never route through an OS proxy.
public enum LoopbackURLSession {
    public static let shared = URLSession(configuration: makeConfiguration())

    public static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        // Non-nil empty dictionary disables system HTTP/PAC proxy lookup on loopback.
        configuration.connectionProxyDictionary = [:]
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        return configuration
    }
}
