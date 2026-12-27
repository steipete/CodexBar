import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct HetznerPluginTests {
    private static let pricingURL = "https://api.hetzner.cloud/v1/pricing"
    private static let tokensURL = "https://api.hetzner.com/v1/inference_tokens?per_page=50&page="
    private static let credential = "fixture-key"

    @Test(arguments: BundledPluginTestSupport.engines)
    func `all pages contribute reported net spend in the billing currency`(
        engine: ProviderPluginEngineKind) async throws
    {
        let firstToken = Self.token(id: 11, net: "2.1400", cap: "10.00")
        let secondToken = Self.token(id: 12, net: "0.3600")
        let usage = try await Self.fetch(engine, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
            .init(Self.tokensURL + "1", Self.page(firstToken, next: 2, count: 2)),
            .init(Self.tokensURL + "2", Self.page(secondToken, number: 2, count: 2)),
            .init(Self.modelsURL(11), Self.modelsPage()),
            .init(Self.modelsURL(12), Self.modelsPage()),
        ])

        #expect(usage.providerCost?.used == 2.50)
        #expect(usage.providerCost?.currencyCode == "EUR")
        #expect(usage.providerCost?.period == "Est. project invoice (excl. VAT)")
        #expect(usage.providerCost?.limit == 0)
        #expect(usage.providerCost?.balance == nil)
        #expect(abs((usage.primary?.usedPercent ?? -1) - 21.4) < 0.000_001)
        #expect(usage.primary?.resetDescription == "€2.14 / €10.00")
        #expect(usage.primary?.quotaLimit == 10)
        #expect(usage.primary?.quotaUnit == "EUR")
        #expect(usage.identity?.loginMethod == "Est. invoice: €2.50")
        #expect(usage.dataConfidence == .exact)
        #expect(usage.secondary == nil)
        let spend = try #require(usage.details.first { $0.title == "Spend" })
        #expect(spend.rows.map(\.label) == [
            "Est. project invoice (excl. VAT)",
            "Consumed this month",
            "Estimate timing",
        ])
        #expect(spend.rows.map(\.value) == ["€2.50", "€2.50", "Deferred under €10"])
        let tokens = try #require(usage.details.first { $0.title == "Inference tokens" })
        #expect(tokens.rows.map(\.label) == ["token-11", "token-12"])
        #expect(tokens.rows[0].value == "€2.14 / €10.00")
        #expect(tokens.rows[1].secondaryValue == "No cap")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `empty projects and reported zero retain the billing currency`(engine: ProviderPluginEngineKind) async throws {
        for tokens in ["", Self.token(id: 1, net: "0.0000")] {
            var replies: [Reply] = [
                .init(Self.pricingURL, #"{"pricing":{"currency":"USD"}}"#),
                .init(Self.tokensURL + "1", Self.page(tokens, count: tokens.isEmpty ? 0 : 1)),
            ]
            if !tokens.isEmpty {
                replies.append(.init(Self.modelsURL(1), Self.modelsPage()))
            }
            let usage = try await Self.fetch(engine, replies: replies)
            #expect(usage.providerCost?.used == 0)
            #expect(usage.providerCost?.currencyCode == "USD")
            #expect(usage.primary == nil)
            #expect(usage.identity?.loginMethod == "Est. invoice: $0.00")
            #expect(usage.details.first { $0.title == "Spend" }?.rows.first?.value == "$0.00")
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `per-model line items round up to the next cent`(engine: ProviderPluginEngineKind) async throws {
        let usage = try await Self.fetch(engine, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
            .init(Self.tokensURL + "1", Self.page(Self.token(id: 7, net: "0.0540"), count: 1)),
            .init(
                Self.modelsURL(7),
                Self.modelsPage(Self.model(
                    id: 11,
                    input: ("12400000", "0.0312"),
                    cached: ("2000000", "0.0041"),
                    output: ("1800000", "0.0187")))),
        ])

        #expect(usage.providerCost?.used == 0.07)
        #expect(usage.details.first { $0.title == "Spend" }?.rows[1].value == "€0.05")
        #expect(usage.details.first { $0.title == "Spend" }?.rows[1].secondaryValue == "€0.07")
        #expect(usage.identity?.loginMethod == "Est. invoice: €0.07")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `zero token net still bills positive model usage`(engine: ProviderPluginEngineKind) async throws {
        let usage = try await Self.fetch(engine, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
            .init(Self.tokensURL + "1", Self.page(Self.token(id: 4, net: "0.0000"), count: 1)),
            .init(
                Self.modelsURL(4),
                Self.modelsPage(Self.model(id: 9, input: ("1000", "0.0000")))),
        ])
        #expect(usage.providerCost?.used == 0.01)
        #expect(usage.identity?.loginMethod == "Est. invoice: €0.01")
        #expect(usage.details.first { $0.title == "Spend" }?.rows.map(\.value) == [
            "€0.01",
            "€0.00",
            "Deferred under €10",
        ])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `combined cost caps publish a primary quota and uncapped tokens omit it`(
        engine: ProviderPluginEngineKind) async throws
    {
        let capped = try await Self.fetch(engine, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
            .init(
                Self.tokensURL + "1",
                Self.page(
                    [
                        Self.token(id: 1, net: "2.0000", cap: "5.00"),
                        Self.token(id: 2, net: "3.0000", cap: "15.00"),
                    ].joined(separator: ","),
                    count: 2)),
            .init(Self.modelsURL(1), Self.modelsPage()),
            .init(Self.modelsURL(2), Self.modelsPage()),
        ])
        #expect(capped.primary?.usedPercent == 25)
        #expect(capped.primary?.resetDescription == "€5.00 / €20.00")

        let uncapped = try await Self.fetch(engine, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
            .init(Self.tokensURL + "1", Self.page(Self.token(id: 3, net: "1.0000"), count: 1)),
            .init(Self.modelsURL(3), Self.modelsPage()),
        ])
        #expect(uncapped.primary == nil)
        #expect(uncapped.providerCost?.used == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `sub-minimum months carry over until the third month or ten units`(
        engine: ProviderPluginEngineKind) async throws
    {
        try await Self.withStorage { storage in
            let october = try await Self.fetch(
                engine,
                clock: Self.clock("2026-10-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "3.0000", currency: "EUR"))
            #expect(october.providerCost?.used == 3)
            #expect(october.details.first { $0.title == "Spend" }?.rows
                .contains { $0.label == "Carried over" } == false)

            let november = try await Self.fetch(
                engine,
                clock: Self.clock("2026-11-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "3.0000", currency: "EUR"))
            #expect(november.providerCost?.used == 6)
            #expect(november.details.first { $0.title == "Spend" }?.rows.contains {
                $0.label == "Carried over" && $0.value == "€3.00"
            } == true)
            #expect(november.details.first { $0.title == "Spend" }?.rows.last?.value
                == "Deferred under €10")

            let december = try await Self.fetch(
                engine,
                clock: Self.clock("2026-12-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "3.0000", currency: "EUR"))
            #expect(december.providerCost?.used == 9)
            #expect(december.details.first { $0.title == "Spend" }?.rows.last?.value == "End of month (3-mo cycle)")
        }

        try await Self.withStorage { storage in
            _ = try await Self.fetch(
                engine,
                clock: Self.clock("2026-10-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "6.0000", currency: "USD"))
            let november = try await Self.fetch(
                engine,
                clock: Self.clock("2026-11-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "5.0000", currency: "USD"))
            #expect(november.providerCost?.used == 11)
            #expect(november.details.first { $0.title == "Spend" }?.rows.last?.value == "End of month (min met)")

            let december = try await Self.fetch(
                engine,
                clock: Self.clock("2026-12-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "2.0000", currency: "USD"))
            #expect(december.providerCost?.used == 2)
            #expect(december.details.first { $0.title == "Spend" }?.rows
                .contains { $0.label == "Carried over" } == false)
        }

        try await Self.withStorage { storage in
            let exactMinimum = try await Self.fetch(
                engine,
                clock: Self.clock("2026-10-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "10.0000", currency: "EUR"))
            #expect(exactMinimum.providerCost?.used == 10)
            #expect(exactMinimum.details.first { $0.title == "Spend" }?.rows.last?.value
                == "End of month (min met)")
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `switching project tokens isolates carryover ledgers without persisting raw secrets`(
        engine: ProviderPluginEngineKind) async throws
    {
        try await Self.withStorage { storage in
            let firstProject = "project-a-fixture-key"
            let secondProject = "project-b-fixture-key"

            _ = try await Self.fetch(
                engine,
                credential: firstProject,
                clock: Self.clock("2026-10-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "3.0000", currency: "EUR"))
            let projectANovember = try await Self.fetch(
                engine,
                credential: firstProject,
                clock: Self.clock("2026-11-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "3.0000", currency: "EUR"))
            #expect(projectANovember.providerCost?.used == 6)

            let projectBNovember = try await Self.fetch(
                engine,
                credential: secondProject,
                clock: Self.clock("2026-11-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "12.0000", currency: "EUR"))
            #expect(projectBNovember.providerCost?.used == 12)
            #expect(projectBNovember.details.first { $0.title == "Spend" }?.rows
                .contains { $0.label == "Carried over" } == false)

            let projectADecember = try await Self.fetch(
                engine,
                credential: firstProject,
                clock: Self.clock("2026-12-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "3.0000", currency: "EUR"))
            #expect(projectADecember.providerCost?.used == 9)
            #expect(projectADecember.details.first { $0.title == "Spend" }?.rows.last?.value
                == "End of month (3-mo cycle)")

            let storedText = try String(
                contentsOf: storage.appendingPathComponent("bundled-hetzner.json"),
                encoding: .utf8)
            #expect(!storedText.contains(firstProject))
            #expect(!storedText.contains(secondProject))
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `excessive pagination fails instead of spinning indefinitely`(
        engine: ProviderPluginEngineKind) async
    {
        var replies: [Reply] = [.init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#)]
        for pageNumber in 1...20 {
            replies.append(.init(
                Self.tokensURL + "\(pageNumber)",
                Self.page(
                    Self.token(id: pageNumber, net: "0.01"),
                    number: pageNumber,
                    next: pageNumber + 1,
                    count: 21)))
        }
        await Self.expectFailure(.parseFailure, engine, replies: replies)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `bad pages and missing currency fail instead of returning a partial total`(
        engine: ProviderPluginEngineKind) async throws
    {
        let pricing = Self.Reply(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#)
        let token = Self.token(id: 1, net: "2.14")
        let first = Self.Reply(Self.tokensURL + "1", Self.page(token, next: 2, count: 2))
        await Self.expectFailure(.parseFailure, engine, replies: [.init(Self.pricingURL, #"{"pricing":{}}"#)])
        await Self.expectFailure(.parseFailure, engine, replies: [
            pricing,
            first,
            .init(
                Self.tokensURL + "2",
                Self.page(token, number: 2, count: 2)),
        ])
        await Self.expectFailure(.parseFailure, engine, replies: [
            pricing,
            .init(
                Self.tokensURL + "1",
                Self.page(Self.token(id: 1, net: "NaN"), count: 1)),
        ])
        await Self.expectFailure(.parseFailure, engine, replies: [
            pricing,
            .init(
                Self.tokensURL + "1",
                Self.page(token, next: 1, count: 2)),
        ])
        await Self.expectFailure(
            .permissionDenied,
            engine,
            replies: [
                pricing,
                first,
                .init(
                    Self.tokensURL + "2",
                    "private-response",
                    status: 403),
            ],
            message: "Hetzner denied access. Use a read-only project token for this project.")
        await Self.expectFailure(
            .authenticationExpired,
            engine,
            replies: [
                .init(Self.pricingURL, "private-response", status: 401),
            ],
            message: "Hetzner rejected the project API token. Replace it in Settings or HETZNER_PROJECT_API_TOKEN.")
        await Self.expectFailure(
            .rateLimited,
            engine,
            replies: [
                .init(Self.pricingURL, "private-response", status: 429),
            ],
            message: "Hetzner is rate limiting requests. Wait and try again.")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `ledger storage failures still publish current-month spend and caps`(
        engine: ProviderPluginEngineKind) async throws
    {
        try await Self.withStorage { storage in
            try Data("{".utf8).write(to: storage.appendingPathComponent("bundled-hetzner.json"))
            let usage = try await Self.fetch(
                engine,
                storageDirectory: storage,
                replies: [
                    .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
                    .init(
                        Self.tokensURL + "1",
                        Self.page(Self.token(id: 1, net: "2.1400", cap: "10.00"), count: 1)),
                    .init(Self.modelsURL(1), Self.modelsPage()),
                ])
            #expect(usage.providerCost?.used == 2.14)
            #expect(usage.primary?.resetDescription == "€2.14 / €10.00")
            #expect(usage.dataConfidence == .exact)
            #expect(usage.details.first { $0.title == "Spend" }?.rows.contains {
                $0.label == "Carried over" && $0.value == "Unavailable"
            } == true)
            #expect(usage.details.first { $0.title == "Spend" }?.rows.contains {
                $0.label == "Estimate timing" && $0.value == "Unavailable"
            } == true)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `model usage outages still publish metered spend and caps`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
            .init(
                Self.tokensURL + "1",
                Self.page(Self.token(id: 1, net: "2.1400", cap: "10.00"), count: 1)),
            .init(Self.modelsURL(1), "unavailable", status: 503),
        ])
        #expect(usage.providerCost?.used == 2.14)
        #expect(usage.providerCost?.period == "Consumed this month")
        #expect(usage.identity?.loginMethod == "Spend: €2.14")
        #expect(usage.primary?.resetDescription == "€2.14 / €10.00")
        #expect(usage.dataConfidence == .exact)
        #expect(usage.details.first { $0.title == "Spend" }?.rows.map(\.label) == [
            "Consumed this month",
            "Carried over",
            "Estimate timing",
        ])
        #expect(usage.details.first { $0.title == "Spend" }?.rows.map(\.value) == [
            "€2.14",
            "Unavailable",
            "Unavailable",
        ])

        let invalidModels = try await Self.fetch(engine, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
            .init(Self.tokensURL + "1", Self.page(Self.token(id: 1, net: "2.1400", cap: "10.00"), count: 1)),
            .init(
                Self.modelsURL(1),
                #"{"models":[],"meta":{"pagination":{"page":1,"next_page":1,"total_entries":1}}}"#),
        ])
        #expect(invalidModels.providerCost?.used == 2.14)
        #expect(invalidModels.primary?.resetDescription == "€2.14 / €10.00")
        #expect(invalidModels.details.first { $0.title == "Spend" }?.rows.contains {
            $0.label == "Estimate timing" && $0.value == "Unavailable"
        } == true)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `bundled storage does not migrate legacy state owned by a user plugin`(
        engine: ProviderPluginEngineKind) async throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let providers = root.appendingPathComponent("providers")
        let storage = root.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: providers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let pluginURL = providers.appendingPathComponent("hetzner.js")
        try Data("""
        defineProvider({
          id: "hetzner",
          name: "Custom Hetzner",
          endpoints: ["https://example.test"],
          settings: [],
          capabilities: ["persistent-storage"],
          fetchUsage(ctx) {
            if (ctx.storage.get("owner") !== "user-plugin") throw Error("user storage missing");
            return { primary: { usedPercent: 5 } };
          }
        });
        """.utf8).write(to: pluginURL)
        let userPayload = #"{"version":1,"values":{"owner":"user-plugin"}}"#
        try Data(userPayload.utf8).write(to: storage.appendingPathComponent("hetzner.json"))
        let loader = UserProviderPluginLoader(
            providersDirectory: providers,
            cacheDirectory: root.appendingPathComponent("cache"),
            storageDirectory: storage)
        try await UserProviderPluginRegistry.$store.withValue(.init()) {
            _ = UserProviderPluginRegistry.refresh(loader: loader)
            _ = try await Self.fetch(
                engine,
                storageDirectory: storage,
                replies: [
                    .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
                    .init(Self.tokensURL + "1", #"{"inference_tokens":[],"meta":{"pagination":{"page":1,"next_page":null,"total_entries":0}}}"#),
                ])
            #expect(FileManager.default.fileExists(atPath: storage.appendingPathComponent("hetzner.json").path))
            #expect(try String(contentsOf: storage.appendingPathComponent("hetzner.json")) == userPayload)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `model transport failures still publish metered spend and caps`(
        engine: ProviderPluginEngineKind) async throws
    {
        let replies: [Reply] = [
            .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
            .init(
                Self.tokensURL + "1",
                Self.page(Self.token(id: 1, net: "2.1400", cap: "10.00"), count: 1)),
        ]
        let sequence = FixtureTransport(replies, credential: Self.credential)
        let throwingTransport = ProviderHTTPTransportHandler { request in
            if request.url?.absoluteString.contains("/models") == true {
                throw NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
            }
            return try await sequence.respond(request)
        }
        let bundle = try #require(CodexBarCoreResources.bundle)
        let url = try #require(bundle.url(forResource: "hetzner", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)
        let runtime = try ProviderPluginRuntime(
            source: source,
            resourceBundle: bundle,
            transport: throwingTransport,
            timeout: BundledPluginTestSupport.timeout,
            contextOptions: BundledPluginTestSupport.contextOptions,
            engine: engine,
            bundledPluginStorage: true)
        let usage = try await runtime.fetchUsage(secrets: ["HETZNER_PROJECT_API_TOKEN": Self.credential])
        #expect(usage.providerCost?.used == 2.14)
        #expect(usage.primary?.resetDescription == "€2.14 / €10.00")
        #expect(usage.details.first { $0.title == "Spend" }?.rows.map(\.value).contains("Deferred under €10") == false)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `concurrent project refreshes keep both invoice ledgers`(
        engine: ProviderPluginEngineKind) async throws
    {
        try await Self.withStorage { storage in
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    _ = try await Self.fetch(
                        engine,
                        credential: "project-a-fixture-key",
                        clock: Self.clock("2026-10-15T12:00:00Z"),
                        storageDirectory: storage,
                        replies: Self.spendReplies(net: "3.0000", currency: "EUR"))
                }
                group.addTask {
                    _ = try await Self.fetch(
                        engine,
                        credential: "project-b-fixture-key",
                        clock: Self.clock("2026-10-15T12:00:00Z"),
                        storageDirectory: storage,
                        replies: Self.spendReplies(net: "4.0000", currency: "EUR"))
                }
                try await group.waitForAll()
            }

            let firstNovember = try await Self.fetch(
                engine,
                credential: "project-a-fixture-key",
                clock: Self.clock("2026-11-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "3.0000", currency: "EUR"))
            let secondNovember = try await Self.fetch(
                engine,
                credential: "project-b-fixture-key",
                clock: Self.clock("2026-11-15T12:00:00Z"),
                storageDirectory: storage,
                replies: Self.spendReplies(net: "4.0000", currency: "EUR"))
            #expect(firstNovember.providerCost?.used == 6)
            #expect(secondNovember.providerCost?.used == 8)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a UTC month boundary restarts collection`(engine: ProviderPluginEngineKind) async throws {
        let oldMonth = Self.token(id: 1, net: "13.37")
        let newMonth = Self.token(id: 1, net: "0.01")
        let clock = """
        let hetznerClockReads = 0;
        Date.now = () => Date.parse(hetznerClockReads++ === 0 ? "2026-12-31T23:59:59Z" : "2027-01-01T00:00:00Z");
        """
        let usage = try await Self.fetch(engine, clock: clock, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"USD"}}"#),
            .init(Self.tokensURL + "1", Self.page(oldMonth, count: 1)),
            .init(Self.modelsURL(1), Self.modelsPage()),
            .init(Self.tokensURL + "1", Self.page(newMonth, count: 1)),
            .init(Self.modelsURL(1), Self.modelsPage()),
        ])
        #expect(usage.providerCost?.used == 0.01)
        #expect(usage.details.first { $0.title == "Spend" }?.rows.first?.value == "$0.01")
    }

    private static func token(id: Int, net: String, cap: String? = nil) -> String {
        let costCap = cap.map { #"{"net":"\#($0)"}"# } ?? "null"
        return """
        {"id":\(id),"name":"token-\(id)","usage":{"net":"\(net)","gross":"20.00"},"cost_cap":\(costCap)}
        """
    }

    private static func page(_ tokens: String, number: Int = 1, next: Int? = nil, count: Int) -> String {
        let nextPage = next.map(String.init) ?? "null"
        return """
        {"inference_tokens":[\(tokens)],
         "meta":{"pagination":{"page":\(number),"next_page":\(nextPage),"total_entries":\(count)}}}
        """
    }

    private static func modelsURL(_ id: Int, page: Int = 1) -> String {
        "https://api.hetzner.com/v1/inference_tokens/\(id)/models?per_page=50&page=\(page)"
    }

    private static func modelsPage(_ models: String = "", count: Int? = nil) -> String {
        let entries = count ?? (models.isEmpty ? 0 : 1)
        return """
        {"models":[\(models)],
         "meta":{"pagination":{"page":1,"next_page":null,"total_entries":\(entries)}}}
        """
    }

    private static func model(
        id: Int,
        input: (String, String)? = nil,
        cached: (String, String)? = nil,
        output: (String, String)? = nil) -> String
    {
        func bucket(_ value: (String, String)?) -> String {
            guard let value else { return "null" }
            return #"{"amount":"\#(value.0)","usage":{"net":"\#(value.1)","gross":"\#(value.1)"}}"#
        }
        return """
        {"id":\(id),"name":"model-\(id)","usages":{
          "unbatched":{"input":\(bucket(input)),"cached":\(bucket(cached)),"output":\(bucket(output)),"hours":null},
          "batched":{"input":null,"cached":null,"output":null,"hours":null}
        }}
        """
    }

    private static func spendReplies(net: String, currency: String) -> [Reply] {
        [
            .init(self.pricingURL, #"{"pricing":{"currency":"\#(currency)"}}"#),
            .init(self.tokensURL + "1", self.page(self.token(id: 1, net: net), count: 1)),
            .init(self.modelsURL(1), self.modelsPage()),
        ]
    }

    private static func clock(_ iso8601: String) -> String {
        "Date.now = () => Date.parse(\"\(iso8601)\");"
    }

    private struct Reply: Sendable {
        let url: String
        let body: String
        let status: Int

        init(_ url: String, _ body: String, status: Int = 200) {
            self.url = url
            self.body = body
            self.status = status
        }
    }

    private actor FixtureTransport {
        private let replies: [Reply]
        private let credential: String
        private(set) var requests = 0

        init(_ replies: [Reply], credential: String) {
            self.replies = replies
            self.credential = credential
        }

        func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
            let reply = try #require(self.replies.indices.contains(self.requests) ? self.replies[self.requests] : nil)
            self.requests += 1
            #expect(request.url?.absoluteString == reply.url)
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(self.credential)")
            return try BundledPluginTestSupport.response(request, body: reply.body, status: reply.status)
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        credential: String = Self.credential,
        clock: String = "",
        storageDirectory: URL? = nil,
        replies: [Reply]) async throws -> UsageSnapshot
    {
        if let storageDirectory {
            return try await self.fetchUsing(
                engine, credential: credential, clock: clock, storageDirectory: storageDirectory, replies: replies)
        }
        return try await self.withStorage { storage in
            try await self.fetchUsing(
                engine, credential: credential, clock: clock, storageDirectory: storage, replies: replies)
        }
    }

    private static func fetchUsing(
        _ engine: ProviderPluginEngineKind,
        credential: String,
        clock: String,
        storageDirectory: URL,
        replies: [Reply]) async throws -> UsageSnapshot
    {
        let fixture = FixtureTransport(replies, credential: credential)
        let bundle = try #require(CodexBarCoreResources.bundle)
        let url = try #require(bundle.url(forResource: "hetzner", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)
        let runtime = try ProviderPluginRuntime(
            source: clock + "\n" + source,
            resourceBundle: bundle,
            transport: ProviderHTTPTransportHandler { try await fixture.respond($0) },
            timeout: BundledPluginTestSupport.timeout,
            contextOptions: BundledPluginTestSupport.contextOptions,
            engine: engine,
            storageDirectory: storageDirectory,
            bundledPluginStorage: true)
        let usage = try await runtime.fetchUsage(secrets: ["HETZNER_PROJECT_API_TOKEN": credential])
        #expect(await fixture.requests == replies.count)
        return usage
    }

    private static func expectFailure(
        _ kind: ProviderFetchClassifiedError.Kind,
        _ engine: ProviderPluginEngineKind,
        replies: [Reply],
        message: String? = nil) async
    {
        do {
            _ = try await self.fetch(engine, replies: replies)
            Issue.record("Expected a classified Hetzner failure")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == kind)
            #expect(!error.message.contains("private-response"))
            if let message {
                #expect(error.message == message)
            }
        } catch {
            Issue.record("Unexpected failure: \(error)")
        }
    }

    private static func withStorage<T>(_ body: (URL) async throws -> T) async throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await body(directory)
    }
}
