import Foundation
import Network
import Testing
import WebKit
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct ProviderNetworkProxyTests {
    @MainActor
    @Test
    func `WebKit installs the proxy before navigation and identifies connection errors`() async throws {
        let cache = OpenAIDashboardWebViewCache()
        defer { cache.evictAll() }
        cache.prepareForTesting = { _, _, _ in throw URLError(.cannotConnectToHost) }
        let store = WKWebsiteDataStore.nonPersistent()
        let url = try #require(URL(string: "https://fixture.invalid/usage"))
        await ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:1")) {
            await #expect(throws: URLError.self) {
                _ = try await cache.acquire(websiteDataStore: store, usageURL: url, logger: nil)
            }
        }
        #expect(store.proxyConfigurations.count == 1)
        #expect(!store.proxyConfigurations[0].allowFailover)
    }

    @Test(arguments: [
        // The app's setting wins over everything else.
        ("socks5://[::1]:1080", ["HTTPS_PROXY": "http://base:1"], "socks5h://[::1]:1080", "socks5h://[::1]:1080"),
        ("", ["HTTPS_PROXY": "http://base:1"], nil, nil),
        ("", ["NO_PROXY": "*"], nil, nil),
        ("", ["NO_PROXY": "mirror.invalid"], "http://[::1]:7891", "socks5h://127.0.0.1:7892"),
    ] as [(String, [String: String], String?, String?)])
    func `an update by Homebrew uses the same proxy as the app`(
        setting: String, base: [String: String], https: String?, all: String?) throws
    {
        let system: [String: Any] = [
            "HTTPEnable": 0, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890,
            "HTTPSEnable": 1, "HTTPSProxy": "::1", "HTTPSPort": 7891,
            "SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 7892,
            "ExceptionsList": ["*.local", "*example.com", "169.254/16"],
        ]
        let environment = try ProviderNetworkProxy.$selectionForTesting.withValue(.app(setting)) {
            try ProviderNetworkProxy.environment(base, forAppSubprocessWith: system)
        }
        guard let https else {
            #expect(environment == base)
            return
        }
        for (name, value) in [("https_proxy", https), ("all_proxy", all)] {
            #expect(environment[name] == value)
            #expect(environment[name.uppercased()] == value)
        }
        #expect(environment["http_proxy"] == (setting.isEmpty ? nil : https))
        let exceptions = try #require(environment["no_proxy"])
        #expect(exceptions == environment["NO_PROXY"])
        #expect(setting.isEmpty ? exceptions == ".local,example.com,169.254/16,mirror.invalid" : exceptions
            .hasSuffix(",.local"))
    }

    @Test
    func `without a proxy a subprocess keeps its environment`() throws {
        let broken: [String: Any] = ["HTTPSEnable": 1, "HTTPSProxy": "proxy.invalid", "HTTPSPort": 0]
        let direct: [String: Any] = [
            "HTTPSEnable": 1, "HTTPSProxy": "proxy.invalid", "HTTPSPort": 80, "ExceptionsList": ["*"],
        ]
        for system in [[:], broken, direct] {
            #expect(try ProviderNetworkProxy
                .environment(["HOME": "/x"], forAppSubprocessWith: system) == ["HOME": "/x"])
        }
    }

    @Test
    func `proxy endpoint types disable direct failover and preserve session isolation`() throws {
        let baseConfiguration = CodexAuthenticatedHTTPTransport.makeConfiguration()
        let delegate = ProviderHTTPRedirectGuardDelegate()
        let base = URLSession(configuration: baseConfiguration, delegate: delegate, delegateQueue: nil)
        defer { base.invalidateAndCancel() }
        let request = try URLRequest(url: #require(URL(string: "https://fixture.invalid/usage")))
        for scheme in ["http", "https", "socks5"] {
            let raw = "\(scheme)://127.0.0.1:8080"
            let proxy = try ProviderProxyEndpoint(raw)
            #expect(proxy.scheme == scheme)
            #expect(proxy.host == "127.0.0.1")
            #expect(proxy.port == 8080)
            #expect(!proxy.configuration.allowFailover)
            try ProviderNetworkProxy.$selectionForTesting.withValue(.app(raw)) {
                let session = try ProviderNetworkProxy.session(for: request, copying: base)
                defer { session.invalidateAndCancel() }
                #expect(session !== base)
                #expect(session.delegate === delegate)
                #expect(session.configuration.httpCookieStorage == nil)
                #expect(session.configuration.urlCredentialStorage == nil)
                #expect(session.configuration.urlCache == nil)
                #expect(session.configuration.proxyConfigurations.count == 1)
                #expect(!session.configuration.proxyConfigurations[0].allowFailover)
                #expect(try ProviderNetworkProxy.webKitConfigurations()?.first?.allowFailover == false)
            }
        }
        try ProviderNetworkProxy.$selectionForTesting.withValue(.app("")) {
            let configurations = try ProviderNetworkProxy.webKitConfigurations()
            #expect(configurations?.isEmpty == true)
        }
        #expect(try ProviderProxyEndpoint("[::1]:8080").host == "::1")
        for raw in [
            "http://user:synthetic@proxy.invalid:80",
            "ftp://proxy.invalid:80",
            "host",
            "host:0",
            "host:65536",
            "http://host:80/path",
            "http://host:80?q=1",
        ] {
            #expect(throws: ProviderProxyError.self) { try ProviderProxyEndpoint(raw) }
        }
    }

    @Test
    func `CLI proxy selection respects URL scheme fallback and no proxy`() throws {
        let http = try #require(URL(string: "http://api.fixture.invalid/usage"))
        let https = try #require(URL(string: "https://api.fixture.invalid/usage"))
        #expect(try ProviderProxyEndpoint("http://proxy.invalid", requiresPort: false).port == 1080)
        #expect(try ProviderProxyEndpoint("https://proxy.invalid", requiresPort: false).port == 443)
        #expect(try ProviderProxyEndpoint("socks5://proxy.invalid", requiresPort: false).port == 1080)
        let environment = [
            "HTTP_PROXY": "http://127.0.0.1:8001",
            "HTTPS_PROXY": "https://127.0.0.1:8002",
            "ALL_PROXY": "socks5://127.0.0.1:8003",
        ]
        let selection = ProviderNetworkProxy.Selection.cli(environment)
        #expect(try selection.endpoint(for: http)?.port == 8001)
        #expect(try selection.endpoint(for: https)?.port == 8002)
        #expect(try ProviderNetworkProxy.Selection.cli(["ALL_PROXY": #require(environment["ALL_PROXY"])])
            .endpoint(for: https)?.port == 8003)
        #expect(try ProviderNetworkProxy.Selection.cli(environment.merging(["NO_PROXY": ".fixture.invalid"]) { $1 })
            .endpoint(for: https) == nil)
        #expect(try !ProviderNetworkProxy.bypasses(
            #require(URL(string: "https://notfixture.invalid")),
            noProxy: "fixture.invalid"))
        #expect(ProviderNetworkProxy.bypasses(https, noProxy: "*"))
        #expect(try ProviderNetworkProxy.bypasses(#require(URL(string: "http://127.0.0.1")), noProxy: "127.0.0.0/8"))
        #expect(try !ProviderNetworkProxy.bypasses(#require(URL(string: "http://192.0.2.1")), noProxy: "127.0.0.0/8"))
        #expect(throws: ProviderProxyError.self) {
            try ProviderNetworkProxy.Selection.cli(["HTTP_PROXY": "http://127.0.0.1:8080", "REQUEST_METHOD": "GET"])
                .endpoint(for: http)
        }
        #expect(try ProviderNetworkProxy.Selection.system.endpoint(for: https) == nil)
        #expect(try ProviderNetworkProxy.Selection.app("").endpoint(for: https) == nil)
    }

    @Test
    func `CLI redirects cannot escape a NO_PROXY route`() async throws {
        let server = try HTTPRedirectTestServer(
            status: 302, crossOrigin: true, destination: "https://fixture.invalid/capture")
        let port = try await server.start()
        defer { server.stop() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 3
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let request = try URLRequest(url: #require(URL(string: "http://127.0.0.1:\(port)/api/billing/overview")))
        try await ProviderNetworkProxy.$selectionForTesting.withValue(.cli([
            "ALL_PROXY": "http://127.0.0.1:1", "NO_PROXY": "127.0.0.1",
        ])) {
            let (_, response) = try await session.proxyData(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 302)
        }
        #expect(server.requests.value.count == 1)
    }

    @Test
    func `loopback origins stay direct with an unreachable app proxy`() async throws {
        let received = LockIsolated(0)
        let server = CLILocalHTTPServer(host: "127.0.0.1", port: 0) { _ in
            received.setValue(received.value + 1)
            return CLILocalHTTPResponse(status: .ok, body: Data("synthetic-origin".utf8))
        }
        let (ready, listening) = AsyncStream<Void>.makeStream()
        let serving = Task {
            defer { listening.finish() }
            try await server.run { _ = listening.yield() }
        }
        defer { server.stop() }
        var readiness = ready.makeAsyncIterator()
        try #require(await readiness.next() != nil)
        let port = try #require(server.listeningPort)
        var request = try URLRequest(url: #require(URL(string: "http://127.0.0.1:\(port)/")))
        request.timeoutInterval = 3
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        _ = try await session.data(for: request)
        #expect(received.value == 1)
        try await ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:1")) {
            _ = try await session.proxyData(for: request)
        }
        #expect(received.value == 2)
        try await ProviderNetworkProxy.$selectionForTesting.withValue(.cli([
            "ALL_PROXY": "http://127.0.0.1:1", "NO_PROXY": "127.0.0.1",
        ])) {
            _ = try await session.proxyData(for: request)
        }
        #expect(received.value == 3)
        server.stop()
        try await serving.value
    }

    @Test
    func `remote requests use CONNECT and closed or refusing proxies fail without direct fallback`() async throws {
        let proxy = try SyntheticConnectProxy()
        let port = try await proxy.start()
        defer { proxy.stop() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let request = try URLRequest(url: #require(URL(string: "http://192.0.2.1/usage")))
        try await ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:\(port)")) {
            let (data, response) = try await session.proxyData(for: request)
            #expect(String(data: data, encoding: .utf8) == "synthetic-proxy")
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
        }
        #expect(proxy.requests.value.first?.hasPrefix("CONNECT 192.0.2.1:80 ") == true)
        #expect(proxy.requests.value.last?.hasPrefix("GET /usage ") == true)
        proxy.stop()

        for scheme in ["http", "https", "socks5"] {
            try await ProviderNetworkProxy.$selectionForTesting.withValue(.app("\(scheme)://127.0.0.1:\(port)")) {
                let routed = try ProviderNetworkProxy.session(for: request, copying: session)
                defer { routed.invalidateAndCancel() }
                #expect(routed.configuration.proxyConfigurations.first?.allowFailover == false)
                let underlying = await #expect(throws: URLError.self) { try await routed.data(for: request) }
                #expect(underlying?.code == .cannotConnectToHost)
                let error = await #expect(throws: URLError.self) {
                    try await session.proxyData(for: request)
                }
                #expect(error?.localizedDescription.contains("did not retry directly") == true)
            }
        }
        let refusing = try SyntheticConnectProxy(refuses: true)
        let refusingPort = try await refusing.start()
        defer { refusing.stop() }
        await ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:\(refusingPort)")) {
            await #expect(throws: URLError.self) { try await session.proxyData(for: request) }
        }
        #expect(refusing.requests.value.first?.hasPrefix("CONNECT 192.0.2.1:80 ") == true)
    }

    @Test
    func `WebKit keeps CLI exclusions attached to the proxy across destinations`() throws {
        try ProviderNetworkProxy.$selectionForTesting.withValue(.cli([
            "ALL_PROXY": "http://127.0.0.1:8080", "NO_PROXY": "direct.invalid",
        ])) {
            let proxies = try #require(try ProviderNetworkProxy.webKitConfigurations())
            #expect(proxies.count == 1)
            var exclusions: [String] = []
            // The Swift overlay getter can return [] even when native exclusions are present.
            nw_proxy_config_enumerate_excluded_domains(proxies[0]._nw) { exclusions.append(String(cString: $0)) }
            #expect(exclusions.contains("direct.invalid"))
            #expect(exclusions.contains("*.local"))
            #expect(!proxies[0].allowFailover)
        }
    }

    @Test
    func `local destinations bypass while remote routes and redirects remain protected`() throws {
        let selection = ProviderNetworkProxy.Selection.app("http://127.0.0.1:8080")
        for host in [
            "localhost",
            "127.0.0.2",
            "[::1]",
            "169.254.1.2",
            "[fe80::1]",
            "[fe80::1%25lo0]",
            "fixture.local.",
        ] {
            let url = try #require(URL(string: "https://\(host)/"))
            #expect(try selection.endpoint(for: url) == nil)
            #expect(selection.bypasses(url))
        }
        let remote = try #require(URL(string: "https://fixture.invalid/"))
        let local = try #require(URL(string: "https://localhost/"))
        #expect(try selection.endpoint(for: remote) != nil)
        #expect(!selection.allowsRedirect(from: local, to: remote))
        #expect(!selection.allowsRedirect(from: remote, to: local))
        #expect(selection.allowsRedirect(from: remote, to: remote.appendingPathComponent("next")))
        let base = URLSession(
            configuration: .ephemeral,
            delegate: ProviderHTTPRedirectGuardDelegate(),
            delegateQueue: nil)
        defer { base.invalidateAndCancel() }
        try ProviderNetworkProxy.$selectionForTesting.withValue(selection) {
            let direct = try ProviderNetworkProxy.session(for: URLRequest(url: local), copying: base)
            defer { direct.invalidateAndCancel() }
            #expect(direct.configuration.proxyConfigurations.isEmpty)
            #expect(direct.configuration.connectionProxyDictionary?.isEmpty == true)
            #expect(direct.delegate === base.delegate)
        }
        let cli = ProviderNetworkProxy.Selection.cli([
            "HTTP_PROXY": "http://127.0.0.1:8080", "HTTPS_PROXY": "http://127.0.0.1:8081",
            "NO_PROXY": "direct.invalid",
        ])
        #expect(!cli.allowsRedirect(from: URL(string: "http://fixture.invalid"), to: remote))
        #expect(!cli.allowsRedirect(from: URL(string: "https://direct.invalid"), to: remote))
        #expect(!cli.allowsRedirect(from: remote, to: URL(string: "https://direct.invalid")))
    }

    @Test
    func `concurrent user plugin requests keep separate state across routed sessions`() async throws {
        let proxy = try SyntheticConnectProxy()
        let port = try await proxy.start()
        defer { proxy.stop() }
        let client = UserProviderPluginHTTPClient(maximumResponseBytes: 1024)
        let request = try URLRequest(url: #require(URL(string: "http://192.0.2.1/usage")))
        try await ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:\(port)")) {
            try await withThrowingTaskGroup(of: Data.self) { group in
                for _ in 0..<2 {
                    group.addTask { try await client.data(for: request).0 }
                }
                for try await data in group {
                    #expect(String(data: data, encoding: .utf8) == "synthetic-proxy")
                }
            }
        }
        #expect(proxy.requests.value.filter { $0.hasPrefix("CONNECT ") }.count == 2)
    }

    @Test
    func `proxied transport errors retain retry classification`() throws {
        let request = try URLRequest(url: #require(URL(string: "https://api.example.test/usage")))
        ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:8080")) {
            let error = ProviderNetworkProxy.connectionError(URLError(.timedOut), for: request)
            #expect((error as? URLError)?.code == .timedOut)
            #expect(ProviderHTTPRetryPolicy.transientIdempotent.shouldRetry(
                request: request, attempt: 0, error: error))
            #expect(error.localizedDescription.contains("did not retry directly"))
        }
    }

    @Test
    func `Gemini curl fallback never bypasses the app proxy`() async throws {
        let request = try URLRequest(url: #require(URL(
            string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")))
        let fallbackCalls = LockIsolated(0)
        let loader = GeminiStatusProbe.dataLoaderWithCurlFallback(
            primary: { _ in throw URLError(.timedOut) },
            fallback: { request in
                fallbackCalls.setValue(fallbackCalls.value + 1)
                guard let url = request.url,
                      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                else { throw URLError(.badServerResponse) }
                return (Data(), response)
            })

        for proxy in ["http://127.0.0.1:8080", "socks5://127.0.0.1:1080", "invalid://unused"] {
            await ProviderNetworkProxy.$selectionForTesting.withValue(.app(proxy)) {
                #expect(ProviderNetworkProxy.appSettingCarries(request))
                await #expect(throws: URLError.self) { try await loader(request) }
            }
        }
        #expect(fallbackCalls.value == 0)

        // Direct routes keep the curl fallback for URLSession timeouts. So does a proxy from the environment,
        // because curl reads the same variables.
        for selection: ProviderNetworkProxy.Selection in [
            .system,
            .app(""),
            .cli(["ALL_PROXY": "http://127.0.0.1:8080"]),
            .cli(["ALL_PROXY": "http://127.0.0.1:8080", "NO_PROXY": "googleapis.com"]),
        ] {
            try await ProviderNetworkProxy.$selectionForTesting.withValue(selection) {
                #expect(!ProviderNetworkProxy.appSettingCarries(request))
                _ = try await loader(request)
            }
        }
        #expect(fallbackCalls.value == 4)
    }

    @Test
    func `WebKit rejects CLI routes it cannot enforce`() {
        for environment in [
            ["NO_PROXY": "chatgpt.com"],
            ["http_proxy": "http://127.0.0.1:8080"],
            ["http_proxy": "http://127.0.0.1:8080", "https_proxy": "http://127.0.0.1:8081"],
        ] {
            ProviderNetworkProxy.$selectionForTesting.withValue(.cli(environment)) {
                #expect(throws: ProviderProxyError.self) {
                    try ProviderNetworkProxy.webKitConfigurations()
                }
            }
        }
    }

    @Test
    func `WebKit rejects global bypass without a supported direct route`() {
        ProviderNetworkProxy.$selectionForTesting.withValue(.cli([
            "HTTPS_PROXY": "invalid://unused", "NO_PROXY": " * ",
        ])) {
            #expect(throws: ProviderProxyError.self) {
                try ProviderNetworkProxy.webKitConfigurations()
            }
        }
    }

    @MainActor
    @Test
    func `proxied WebKit views disable direct transports before navigation`() throws {
        let features = try #require(
            WKPreferences.perform(NSSelectorFromString("_features"))?.takeUnretainedValue() as? [NSObject])
        let transports = features.filter {
            ["WebTransportEnabled", "PeerConnectionEnabled", "WebAuthenticationEnabled"]
                .contains($0.value(forKey: "key") as? String ?? "")
        }
        #expect(transports.contains { $0.value(forKey: "key") as? String == "PeerConnectionEnabled" })
        #expect(transports.contains { $0.value(forKey: "key") as? String == "WebAuthenticationEnabled" })
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let preferences = configuration.preferences
        let setter = NSSelectorFromString("_setEnabled:forFeature:")
        let getter = NSSelectorFromString("_isEnabledForFeature:")
        let setEnabled = unsafeBitCast(
            preferences.method(for: setter),
            to:
            (@convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void).self)
        let isEnabled = unsafeBitCast(
            preferences.method(for: getter),
            to:
            (@convention(c) (AnyObject, Selector, AnyObject) -> Bool).self)
        for feature in transports {
            setEnabled(preferences, setter, true, feature)
            #expect(isEnabled(preferences, getter, feature))
        }
        try ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:8080")) {
            try ProviderNetworkProxy.configureWebKit(configuration)
        }
        for feature in transports {
            #expect(!isEnabled(preferences, getter, feature))
        }
    }

    @MainActor
    @Test
    func `shared WebKit stores install the launch route only once`() throws {
        let store = WKWebsiteDataStore.nonPersistent()
        try ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:8080")) {
            _ = try OpenAICreditsPurchaseWindowController.makeConfiguration(websiteDataStore: store)
        }
        // A second caller must reuse the installed route without parsing or setting it again.
        try ProviderNetworkProxy.$selectionForTesting.withValue(.app("invalid")) {
            _ = try OpenAICreditsPurchaseWindowController.makeConfiguration(websiteDataStore: store)
        }
        #expect(store.proxyConfigurations.count == 1)
    }

    @MainActor
    @Test
    func `credit purchase views configure the proxy before they can load`() throws {
        try ProviderNetworkProxy.$selectionForTesting.withValue(.app("socks5://127.0.0.1:8080")) {
            let store = WKWebsiteDataStore.nonPersistent()
            let configuration = try OpenAICreditsPurchaseWindowController.makeConfiguration(websiteDataStore: store)
            #expect(configuration.websiteDataStore === store)
            #expect(store.proxyConfigurations.count == 1)
            #expect(store.proxyConfigurations.first?.allowFailover == false)
        }
    }
}

private final class SyntheticConnectProxy: @unchecked Sendable {
    let requests = LockIsolated<[String]>([])
    private let listener: NWListener
    private let queue = DispatchQueue(label: "SyntheticConnectProxy")
    private let refuses: Bool

    init(refuses: Bool = false) throws {
        self.refuses = refuses
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        self.listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        self.listener.newConnectionHandler = { [self] connection in
            connection.start(queue: self.queue)
            self.receive(connection, buffer: Data())
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.listener.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(returning: self.listener.port!.rawValue)
                case let .failed(error):
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            self.listener.start(queue: self.queue)
        }
    }

    func stop() { self.listener.cancel() }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [self] data, _, complete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            guard error == nil, buffer.count <= 8192,
                  let request = String(data: buffer, encoding: .utf8) else { connection.cancel(); return }
            guard request.contains("\r\n\r\n") else {
                if complete { connection.cancel() } else { self.receive(connection, buffer: buffer) }
                return
            }
            self.requests.setValue(self.requests.value + [request])
            let tunnel = request.hasPrefix("CONNECT ") && !self.refuses
            let reply = tunnel ? "HTTP/1.1 200 Connection Established\r\n\r\n"
                : self.refuses ? "HTTP/1.1 502 Refused\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                : "HTTP/1.1 200 OK\r\nContent-Length: 15\r\nConnection: close\r\n\r\nsynthetic-proxy"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { [self] error in
                if tunnel, error == nil { self.receive(connection, buffer: Data()) } else { connection.cancel() }
            })
        }
    }
}
