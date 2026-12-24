import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#else
import Network
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct ProviderProxyEndpoint: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: UInt16

    public init(_ raw: String, requiresPort: Bool = true) throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: value.contains("://") ? value : "http://" + value),
              let scheme = components.scheme?.lowercased(), ["http", "https", "socks5"].contains(scheme),
              let host = components.host, !host.isEmpty,
              let port = components
                  .port ?? (requiresPort ? nil : (scheme == "https" ? 443 : 1080)),
                  let port = UInt16(exactly: port), port != 0,
                  components.user == nil, components.password == nil,
                  components.path.isEmpty || components.path == "/",
                  components.query == nil, components.fragment == nil
        else { throw ProviderProxyError.invalidConfiguration }
        self.scheme = scheme
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.port = port
    }

    /// As curl and Git read it. The proxy resolves the host names, as it does for URLSession.
    var environmentValue: String {
        let host = self.host.contains(":") ? "[\(self.host)]" : self.host
        return "\(self.scheme == "socks5" ? "socks5h" : self.scheme)://\(host):\(self.port)"
    }

    #if !os(Linux)
    var configuration: ProxyConfiguration {
        let endpoint = NWEndpoint.hostPort(host: .init(self.host), port: .init(rawValue: self.port)!)
        var configuration = self.scheme == "socks5"
            ? ProxyConfiguration(socksv5Proxy: endpoint)
            : ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: self.scheme == "https" ? .init() : nil)
        configuration.allowFailover = false
        configuration.excludedDomains = ProviderNetworkProxy.localDestinations
        return configuration
    }
    #endif
}

public enum ProviderProxyError: LocalizedError {
    case invalidConfiguration
    case unsafeCGIProxy
    case connectionFailed
    case webKitRequiresMatchingProxies
    case webKitProtectionUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            "Invalid proxy. Use http://host:port, https://host:port or socks5://host:port without authentication."
        case .unsafeCGIProxy:
            "HTTP_PROXY is unsafe in a CGI environment; set http_proxy explicitly instead."
        case .connectionFailed:
            "Proxy request failed. Check the proxy address and connection; CodexBar did not retry directly."
        case .webKitProtectionUnavailable:
            "This WebKit version cannot safely enforce the proxy. Update macOS before using the web dashboard."
        case .webKitRequiresMatchingProxies:
            "The web dashboard requires matching HTTP and HTTPS proxies. "
                + "Use ALL_PROXY or matching http_proxy and https_proxy values with host exclusions; "
                + "NO_PROXY=* is unsupported. Unset NO_PROXY to use system defaults."
        }
    }
}

/// Selection is process-local. App preferences never modify the environment inherited by provider CLIs.
public enum ProviderNetworkProxy {
    static let localDestinations = ["localhost", "127.0.0.0/8", "::1", "169.254.0.0/16", "fe80::/10", "*.local"]

    enum Selection: Sendable {
        case system
        case app(String)
        case cli([String: String])

        var isEnabled: Bool {
            switch self {
            case .system: false
            case let .app(value): !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case let .cli(environment): environment.contains { $0.key != "REQUEST_METHOD" && !$0.value.isEmpty }
            }
        }

        var noProxy: String? {
            guard case let .cli(environment) = self else { return nil }
            return [environment["no_proxy"], environment["NO_PROXY"]].compactMap(\.self).first { !$0.isEmpty }
        }

        func bypasses(_ url: URL) -> Bool {
            guard self.isEnabled else { return false }
            return ProviderNetworkProxy.bypasses(url, noProxy: self.noProxy)
                || ProviderNetworkProxy.bypasses(
                    url,
                    noProxy: ProviderNetworkProxy.localDestinations.joined(separator: ","))
        }

        func allowsRedirect(from source: URL?, to destination: URL?) -> Bool {
            guard self.isEnabled else { return true }
            guard let source, let destination else { return false }
            do {
                return try self.endpoint(for: source) == self.endpoint(for: destination)
                    && self.bypasses(source) == self.bypasses(destination)
            } catch {
                return false
            }
        }

        func endpoint(for url: URL) throws -> ProviderProxyEndpoint? {
            if self.bypasses(url) { return nil }
            return try self.configuredEndpoint(for: url.scheme)
        }

        func configuredEndpoint(for scheme: String?) throws -> ProviderProxyEndpoint? {
            switch self {
            case .system: return nil
            case let .app(value):
                return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : try .init(value)
            case let .cli(environment):
                let key = scheme?.lowercased() == "https" ? "https_proxy" : "http_proxy"
                if key == "http_proxy", environment["REQUEST_METHOD"] != nil,
                   (environment[key] ?? "").isEmpty, !(environment["HTTP_PROXY"] ?? "").isEmpty
                { throw ProviderProxyError.unsafeCGIProxy }
                let value = [key, key.uppercased(), "all_proxy", "ALL_PROXY"]
                    .compactMap { environment[$0] }.first { !$0.isEmpty }
                guard let value else { return nil }
                return try .init(value, requiresPort: false)
            }
        }
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var selection = Selection.system
    }

    private static let state = State()
    @TaskLocal static var selectionForTesting: Selection?

    private static var selection: Selection {
        self.selectionForTesting ?? self.state.lock.withLock { self.state.selection }
    }

    public static func configureApp(proxy: String) {
        self.state.lock.withLock { self.state.selection = .app(proxy) }
    }

    public static func configureCLI(environment: [String: String]) {
        let keys = [
            "http_proxy",
            "https_proxy",
            "all_proxy",
            "no_proxy",
            "HTTP_PROXY",
            "HTTPS_PROXY",
            "ALL_PROXY",
            "NO_PROXY",
            "REQUEST_METHOD",
        ]
        self.state.lock.withLock { self.state.selection = .cli(environment.filter { keys.contains($0.key) }) }
    }

    /// Tells a subprocess that belongs to the app itself, such as a Homebrew update, about the proxy its own requests
    /// use: the app's setting, then the variables it was started with, then the proxy of macOS.
    package static func environment(
        _ base: [String: String],
        forAppSubprocessWith system: [String: Any]) throws -> [String: String]
    {
        let schemes = ["http_proxy", "https_proxy", "all_proxy"]
        var proxies: [String: String] = [:]
        var exceptions = self.localDestinations
        if case .app = self.selection, let proxy = try self.selection.configuredEndpoint(for: nil) {
            for name in schemes {
                proxies[name] = proxy.environmentValue
            }
        } else if schemes.allSatisfy({ (base[$0] ?? "").isEmpty && (base[$0.uppercased()] ?? "").isEmpty }) {
            for (name, key) in zip(schemes, ["HTTP", "HTTPS", "SOCKS"]) {
                guard system[key + "Enable"] as? Int == 1, let host = system[key + "Proxy"] as? String,
                      let port = system[key + "Port"] as? Int
                else { continue }
                let address = host.contains(":") ? "[\(host)]" : host
                let scheme = key == "SOCKS" ? "socks5" : "http"
                proxies[name] = try? ProviderProxyEndpoint("\(scheme)://\(address):\(port)").environmentValue
            }
            let bypassed = ["no_proxy", "NO_PROXY"].compactMap { base[$0] }.filter { !$0.isEmpty }
            // Stands for every host, but only on its own.
            if bypassed.contains("*") { return base }
            exceptions = (system["ExceptionsList"] as? [String] ?? []) + bypassed
        }
        guard !proxies.isEmpty else { return base }
        // curl knows ".local", not "*.local".
        proxies["no_proxy"] = exceptions.map { $0.hasPrefix("*.") ? String($0.dropFirst()) : $0 }.joined(separator: ",")
        return proxies.reduce(into: base) { environment, proxy in
            environment[proxy.key] = proxy.value
            environment[proxy.key.uppercased()] = proxy.value
        }
    }

    static func bypasses(_ url: URL, noProxy: String?) -> Bool {
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[].")),
              let noProxy else { return false }
        return noProxy.split(separator: ",").contains { item in
            let domain = item.trimmingCharacters(in: .whitespaces).lowercased()
            guard !domain.isEmpty else { return false }
            if domain == "*" { return true }
            if domain.contains("/") { return self.matchesSubnet(host, cidr: domain) }
            let suffix = domain.hasPrefix("*.") ? String(domain.dropFirst(2))
                : domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            return host == suffix || host.hasSuffix("." + suffix)
        }
    }

    private static func matchesSubnet(_ host: String, cidr: String) -> Bool {
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let prefix = Int(parts[1]) else { return false }
        let family = host.contains(":") ? AF_INET6 : AF_INET
        let byteCount = family == AF_INET6 ? 16 : 4
        guard (0...(byteCount * 8)).contains(prefix) else { return false }
        var address = [UInt8](repeating: 0, count: byteCount)
        var network = address
        guard address
            .withUnsafeMutableBytes({ inet_pton(family, String(host.prefix { $0 != "%" }), $0.baseAddress) }) == 1,
            network.withUnsafeMutableBytes({ inet_pton(family, String(parts[0]), $0.baseAddress) }) == 1
        else { return false }
        return (0..<prefix).allSatisfy { bit in
            let mask = UInt8(1 << (7 - bit % 8))
            return address[bit / 8] & mask == network[bit / 8] & mask
        }
    }

    static func session(for request: URLRequest, copying base: URLSession) throws -> URLSession {
        #if os(Linux)
        return base // FoundationNetworking/libcurl owns proxy environment handling, including redirects.
        #else
        let selection = self.selection
        guard selection.isEnabled, let url = request.url else { return base }
        let proxy = try selection.endpoint(for: url)
        let bypass = selection.bypasses(url)
        let configuration = base.configuration
        if proxy != nil || bypass {
            configuration.connectionProxyDictionary = bypass ? [:] : nil
            configuration.proxyConfigurations = proxy.map { [$0.configuration] } ?? []
        }
        if proxy != nil { configuration.urlCredentialStorage = nil }
        return URLSession(
            configuration: configuration,
            delegate: base.delegate ?? ProxyRedirectGuard(selection: selection),
            delegateQueue: base.delegateQueue)
        #endif
    }

    static func allowsRedirect(from source: URL?, to destination: URL?) -> Bool {
        #if os(Linux)
        true // FoundationNetworking/curl reselects the proxy for each redirect.
        #else
        self.selection.allowsRedirect(from: source, to: destination)
        #endif
    }

    /// Whether the app's proxy setting carries this request, or is invalid. A subprocess such as curl does not know
    /// that setting and would connect directly. It does read the proxy variables the command line uses.
    static func appSettingCarries(_ request: URLRequest) -> Bool {
        let selection = self.selection
        guard case .app = selection, let url = request.url else { return false }
        do {
            return try selection.endpoint(for: url) != nil
        } catch {
            return true
        }
    }

    public static func connectionError(_ error: Error, for request: URLRequest) -> Error {
        #if os(Linux)
        return error
        #else
        guard let url = request.url, (try? self.selection.endpoint(for: url)) != nil,
              !(error is CancellationError), (error as? URLError)?.code != .cancelled
        else { return error }
        if let error = error as? URLError {
            var userInfo = error.userInfo
            userInfo[NSLocalizedDescriptionKey] = ProviderProxyError.connectionFailed.localizedDescription
            return URLError(error.code, userInfo: userInfo)
        }
        return ProviderProxyError.connectionFailed
        #endif
    }

    #if !os(Linux)
    public static func webKitConfigurations() throws -> [ProxyConfiguration]? {
        let selection = self.selection
        if case let .app(value) = selection {
            return selection.isEnabled ? try [ProviderProxyEndpoint(value).configuration] : []
        }
        if selection.noProxy?.split(separator: ",").contains(where: {
            $0.trimmingCharacters(in: .whitespaces) == "*"
        }) == true {
            throw ProviderProxyError.webKitRequiresMatchingProxies
        }
        // A WebKit store has one route for every navigation and subresource, regardless of scheme.
        let http = try selection.configuredEndpoint(for: "http")
        let https = try selection.configuredEndpoint(for: "https")
        guard http == https else { throw ProviderProxyError.webKitRequiresMatchingProxies }
        guard var proxy = https?.configuration else {
            guard selection.noProxy == nil else { throw ProviderProxyError.webKitRequiresMatchingProxies }
            return nil
        }
        // Assign once: the Swift overlay getter can hide native exclusions, making += discard them.
        proxy.excludedDomains = self.localDestinations + (selection.noProxy?.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? [])
        return [proxy]
    }
    #endif
}

#if !os(Linux)
private final class ProxyRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let selection: ProviderNetworkProxy.Selection

    init(selection: ProviderNetworkProxy.Selection) {
        self.selection = selection
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest) async -> URLRequest?
    {
        self.selection.allowsRedirect(from: response.url, to: request.url) ? request : nil
    }
}
#endif

extension URLSession {
    public func proxyData(
        for request: URLRequest,
        delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (Data, URLResponse)
    {
        let session = try ProviderNetworkProxy.session(for: request, copying: self)
        defer { if session !== self { session.finishTasksAndInvalidate() } }
        do {
            return try await session.data(for: request, delegate: delegate)
        } catch {
            throw ProviderNetworkProxy.connectionError(error, for: request)
        }
    }
}
