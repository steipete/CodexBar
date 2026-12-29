import CodexBarCore
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI

struct DashboardManagedCodexCollectionTests {
    @Test(arguments: [false, true])
    func `dashboard CLI separates saved readings from private live account failures`(live: Bool) throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        let environment = try fixture.install()
        let bytes = try fixture.dashboard(
            live ? ["--all-accounts", "--no-cost"] : ["--identity", "redacted"], environment: environment)
        #expect(bytes.last == 0x0A)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["schemaVersion"] as? Int == 1)
        let provider = try #require((json["providers"] as? [[String: Any]])?.first)
        let accounts = try #require(provider["accounts"] as? [[String: Any]])
        try #require(accounts.count == 2)
        #expect(accounts[0]["id"] as? String == "codex-managed:\(fixture.accounts[0].id.uuidString.lowercased())")
        #expect(accounts[0]["active"] as? Bool == true)
        if live {
            // No credentials in either synthetic home. Never substitute the saved 42% reading.
            #expect(accounts[1]["id"] as? String == "codex-managed:\(fixture.accounts[1].id.uuidString.lowercased())")
            #expect(accounts.compactMap { $0["label"] as? String } == ["Account 1", "Account 2"])
            #expect(accounts.allSatisfy { ($0["windows"] as? [Any])?.isEmpty == true })
            #expect(accounts.allSatisfy { $0["error"] as? String == "Account usage unavailable" })
            let jsonText = try #require(String(data: bytes, encoding: .utf8))
            #expect(!jsonText.contains("@"))
        } else {
            #expect((accounts[0]["identity"] as? [String: Any])?["accountEmail"] as? String == "redacted@example.com")
            #expect((accounts[0]["windows"] as? [[String: Any]])?.first?["usedPercent"] as? Double == 42)
        }
        let encodedAccounts = try JSONSerialization.data(withJSONObject: accounts)
        let text = try #require(String(data: encodedAccounts, encoding: .utf8))
        #expect(!text.contains("first@"))
        #expect(!text.contains("second@"))
        #expect(!text.contains("/synthetic/private"))
    }

    @Test(arguments: [false, true])
    func `dashboard CLI labels a renamed account with its name only in full identity`(live: Bool) throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        let environment = try fixture.install(names: [1: "Client work"])
        func labels(_ identity: [String]) throws -> [String] {
            let bytes = try fixture.dashboard(
                ["--no-cost"] + identity + (live ? ["--all-accounts"] : []), environment: environment)
            return try ManagedDashboardFixture.labels(bytes)
        }
        let named = ["first@example.com — Work", "Client work"]
        let neutral = ["Account 1", "Account 2"]
        #expect(try labels(["--identity", "full"]) == named)
        #expect(try labels(["--identity", "redacted"]) == (live
                ? neutral : ["redacted@example.com — Work", "redacted@example.net — Personal"]))
        #expect(try labels([]) == (live ? neutral : named))
    }

    @Test(arguments: [false, true])
    func `a name matching another account's full label keeps both rows distinguishable`(live: Bool) throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        let title = "second@example.net — Personal"
        let environment = try fixture.install(names: [0: title])
        let bytes = try fixture.dashboard(
            ["--no-cost", "--identity", "full"] + (live ? ["--all-accounts"] : []), environment: environment)
        let labels = try ManagedDashboardFixture.labels(bytes)
        #expect(Set(labels).count == 2)
        #expect(labels.allSatisfy { $0.hasPrefix("\(title) · ") })
    }

    @Test(arguments: [false, true])
    func `older metadata without a workspace finds the name through saved usage`(ambiguous: Bool) throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        let account = fixture.accounts[1]
        let older = ManagedCodexAccount(
            id: account.id,
            email: account.email,
            workspaceLabel: account.workspaceLabel,
            managedHomePath: account.managedHomePath,
            createdAt: 100,
            updatedAt: 200,
            lastAuthenticatedAt: nil)
        try JSONEncoder().encode(ManagedCodexAccountSet(version: 1, accounts: [fixture.accounts[0], older]))
            .write(to: fixture.accountsURL)
        if ambiguous {
            var payload = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.cacheURL))
                as? [String: Any])
            var records = try #require(payload["records"] as? [[String: Any]])
            var other = try #require(records.last)
            var identity = try #require(other["accountIdentity"] as? [String: Any])
            identity["workspaceAccountID"] = "other-workspace"
            other["accountIdentity"] = identity
            records.append(other)
            payload["records"] = records
            try JSONSerialization.data(withJSONObject: payload).write(to: fixture.cacheURL)
        }
        let environment = try fixture.install(names: [1: "Client work"])
        let labels = try ManagedDashboardFixture.labels(
            fixture.dashboard(["--no-cost", "--identity", "full"], environment: environment))
        #expect(labels.last == (ambiguous ? "second@example.net — Personal" : "Client work"))
    }

    @Test(arguments: [
        (live: false, identity: ["--identity", "full"], label: "Client work"),
        (live: false, identity: ["--identity", "redacted"], label: "redacted@example.net — Personal"),
        (live: true, identity: ["--identity", "full"], label: "Client work"),
        (live: true, identity: ["--identity", "redacted"], label: "Account 2"),
        (live: true, identity: [], label: "Account 2"),
    ])
    func `authenticated snapshot route follows the identity mode for renamed accounts`(
        live: Bool, identity: [String], label: String) async throws
    {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        var environment = try fixture.install(names: [1: "Client work"])
        environment["CODEXBAR_DASHBOARD_TOKEN"] = "synthetic-token"
        let port = try ManagedDashboardFixture.freePort()
        let server = Process()
        server.executableURL = TestBuildProducts.executableURL(named: "CodexBarCLI")
        server.arguments = ["serve", "--port", "\(port)", "--request-timeout", "10"] + identity +
            (live ? ["--all-accounts"] : [])
        server.environment = environment
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer {
            server.terminate()
            server.waitUntilExit()
        }
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        try await requireEventually(timeout: .seconds(20)) {
            await (try? session.data(from: base.appendingPathComponent("health"))) != nil
        }
        var request = URLRequest(url: base.appendingPathComponent("dashboard/v1/snapshot"))
        let (_, denied) = try await session.data(for: request)
        #expect((denied as? HTTPURLResponse)?.statusCode == 401)
        request.setValue("Bearer synthetic-token", forHTTPHeaderField: "Authorization")
        // Without credentials, live reads use their whole budget. A slow first build answers 504, then heals.
        var body = Data()
        try await requireEventually(timeout: .seconds(60)) {
            let (data, response) = try await session.data(for: request)
            body = data
            return (response as? HTTPURLResponse)?.statusCode == 200
        }
        #expect(try ManagedDashboardFixture.labels(body).last == label)
        let text = try #require(String(data: body, encoding: .utf8))
        #expect(text.contains("Client work") == (identity.last == "full"))
    }

    @Test
    func `reads app written snapshots with stable IDs and independent errors`() throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        let before = try Data(contentsOf: fixture.accountsURL)
        let collection = try #require(fixture.collect())
        let accounts = try #require(collection.accounts)
        #expect(collection.adapterError == nil)
        #expect(accounts.map(\.id.opaqueID) == fixture.accounts.map { $0.id.uuidString.lowercased() })
        #expect(accounts.map(\.isActive) == [true, false])
        #expect(accounts[0].snapshot?.primary?.usedPercent == 42)
        #expect(accounts[0].snapshot?.updatedAt == fixture.updatedAt)
        #expect(accounts[0].error == nil)
        #expect(accounts[1].snapshot == nil)
        #expect(accounts[1].error == "Saved usage refresh failed. Refresh this account in CodexBar.")
        #expect(accounts[1].displayLabel == "second@example.net — Personal")
        #expect(try Data(contentsOf: fixture.accountsURL) == before)
    }

    @Test(arguments: ["email", "workspace", "uuid"])
    func `rejects saved usage belonging to another account`(field: String) throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        var payload = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.cacheURL))
            as? [String: Any])
        var records = try #require(payload["records"] as? [[String: Any]])
        var identity = try #require(records[0]["accountIdentity"] as? [String: Any])
        switch field {
        case "email": identity["normalizedEmail"] = "foreign@example.com"
        case "workspace": identity["workspaceAccountID"] = "other-workspace"
        default: identity["storedAccountID"] = UUID().uuidString
        }
        records[0]["accountIdentity"] = identity
        payload["records"] = records
        try JSONSerialization.data(withJSONObject: payload).write(to: fixture.cacheURL)
        let accounts = try #require(fixture.collect()?.accounts)
        #expect(accounts[0].snapshot == nil)
        #expect(accounts[0].error != nil)
        #expect(accounts[1].error != nil)
    }

    @Test
    func `missing saved usage keeps identities and stable IDs without ambient fallback`() throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.cacheURL)
        let accounts = try #require(fixture.collect()?.accounts)
        #expect(accounts.count == 2)
        #expect(accounts.allSatisfy { $0.snapshot == nil && $0.error != nil })
        #expect(accounts[0].accountEmail == "first@example.com")
    }

    @Test(arguments: ["metadata", "cache", "version"])
    func `whole adapter failures expose fixed diagnostics`(failure: String) throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        let path = failure == "metadata" ? fixture.accountsURL : fixture.cacheURL
        let bytes = failure == "version" ? "{\"version\":999,\"records\":[]}" : "invalid private-path@example.com"
        try Data(bytes.utf8).write(to: path)
        let collection = try #require(fixture.collect())
        #expect(collection.accounts == nil)
        #expect(collection.adapterError != nil)
        #expect(collection.adapterError?.contains("private-path") == false)
    }

    @Test
    func `absent managed accounts and disabled Codex omit enrichment`() throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        #expect(DashboardManagedCodexAccounts.collect(
            config: CodexBarConfig(providers: [ProviderConfig(id: .codex, enabled: false)]),
            accountStoreURL: fixture.accountsURL) == nil)
        try FileManager.default.removeItem(at: fixture.accountsURL)
        #expect(fixture.collect() == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.accountsURL.path))
    }

    @Test
    func `system and profile selections do not mark managed rows active`() throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        for source in [CodexActiveSource.liveSystem, .profileHome(path: "/synthetic/profile")] {
            var config = fixture.config
            config.providers[0].codexActiveSource = source
            let collection = DashboardManagedCodexAccounts.collect(config: config, accountStoreURL: fixture.accountsURL)
            #expect(collection?.accounts?.allSatisfy { !$0.isActive } == true)
        }
    }

    @Test
    func `legacy metadata projection never hydrates credentials or rewrites files`() throws {
        let fixture = try ManagedDashboardFixture()
        defer { fixture.remove() }
        let legacy = ManagedCodexAccountSet(version: 1, accounts: fixture.accounts)
        try JSONEncoder().encode(legacy).write(to: fixture.accountsURL)
        let home = URL(fileURLWithPath: fixture.accounts[0].managedHomePath)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let auth = home.appendingPathComponent("auth.json")
        try Data("synthetic credential sentinel".utf8).write(to: auth)
        let before = try Data(contentsOf: fixture.accountsURL)
        try CodexCredentialFileAccess.withFixtureScope(.init(roots: [fixture.root])) {
            let metadata = try FileManagedCodexAccountStore(fileURL: fixture.accountsURL).loadAccountMetadata()
            #expect(metadata.version == 1)
            #expect(metadata.accounts.allSatisfy { $0.authFingerprint == nil })
            #expect(fixture.collect()?.accounts?.count == 2)
        }
        #expect(try Data(contentsOf: fixture.accountsURL) == before)
        #expect(try String(contentsOf: auth, encoding: .utf8) == "synthetic credential sentinel")
    }
}

private struct ManagedDashboardFixture {
    let root: URL
    let accountsURL: URL
    let cacheURL: URL
    let accounts: [ManagedCodexAccount]
    let config: CodexBarConfig
    let updatedAt = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.root = root
        self.accountsURL = self.root.appendingPathComponent("managed-codex-accounts.json")
        self.cacheURL = self.root.appendingPathComponent("codex-account-snapshots.json")
        self.accounts = ["first@example.com", "second@example.net"].enumerated().map { index, email in
            ManagedCodexAccount(
                id: UUID(),
                email: email,
                workspaceLabel: index == 0 ? "Work" : "Personal",
                workspaceAccountID: "workspace-\(index)",
                managedHomePath: root.appendingPathComponent("home-\(index)").path,
                createdAt: 100,
                updatedAt: 200,
                lastAuthenticatedAt: nil)
        }
        var provider = ProviderConfig(id: .codex, enabled: true, source: .oauth)
        provider.codexActiveSource = .managedAccount(id: self.accounts[0].id)
        self.config = CodexBarConfig(providers: [provider])
        try FileManagedCodexAccountStore(fileURL: self.accountsURL).storeAccounts(
            ManagedCodexAccountSet(version: 3, accounts: self.accounts))
        let usage = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 42,
                windowMinutes: 300,
                resetsAt: self.updatedAt.addingTimeInterval(3600),
                resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            updatedAt: self.updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: .codex,
                accountEmail: "first@example.com",
                accountOrganization: nil,
                loginMethod: "plus"))
        let snapshots = self.accounts.enumerated().map { index, account in
            CodexAccountUsageSnapshot(
                account: CodexVisibleAccount(
                    id: account.email,
                    email: account.email,
                    workspaceAccountID: account.workspaceAccountID,
                    storedAccountID: account.id,
                    selectionSource: .managedAccount(id: account.id),
                    isActive: index == 0,
                    isLive: false,
                    canReauthenticate: false,
                    canRemove: false),
                snapshot: index == 0 ? usage : nil,
                error: index == 0 ? nil : "Refresh failed for private@example.com at /synthetic/private/auth.json",
                sourceLabel: "oauth")
        }
        FileCodexAccountUsageSnapshotStore(fileURL: self.cacheURL).store(snapshots)
    }

    func collect() -> DashboardAccountsInput? {
        DashboardManagedCodexAccounts.collect(config: self.config, accountStoreURL: self.accountsURL)
    }

    /// Installs the stores where the built CLI looks for them. `names` maps account positions to names.
    func install(names: [Int: String] = [:]) throws -> [String: String] {
        let appDirectory = self.root.appendingPathComponent("Library/Application Support/CodexBar")
        try FileManager.default.createDirectory(at: appDirectory, withIntermediateDirectories: true)
        for url in [self.accountsURL, self.cacheURL] {
            try FileManager.default.copyItem(at: url, to: appDirectory.appendingPathComponent(url.lastPathComponent))
        }
        var provider = try #require(self.config.providerConfig(for: UsageProvider.codex.instanceID))
        if !names.isEmpty {
            provider.codexAccountNames = names.reduce(into: [:]) { result, name in
                result[self.visibleAccount(name.key).customNameKey] = name.value
            }
        }
        let configURL = self.root.appendingPathComponent("config.json")
        try CodexBarConfigStore(fileURL: configURL).save(CodexBarConfig(providers: [provider]))
        return try CodexCredentialFileAccess.FixtureScope(roots: [self.root]).childEnvironment(base: [
            "HOME": self.root.path,
            "CFFIXED_USER_HOME": self.root.path,
            "CODEX_HOME": self.root.appendingPathComponent(".codex").path,
            "CODEXBAR_CONFIG": configURL.path,
            "PATH": "/usr/bin:/bin",
            "CODEXBAR_TEST_SESSION_FILE_ISOLATION": "1",
            "CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS": "1",
            "CODEXBAR_DISABLE_KEYCHAIN_ACCESS": "1",
        ])
    }

    private func visibleAccount(_ index: Int) -> CodexVisibleAccount {
        let account = self.accounts[index]
        return CodexVisibleAccount(
            id: account.email,
            email: account.email,
            workspaceAccountID: account.workspaceAccountID,
            storedAccountID: account.id,
            selectionSource: .managedAccount(id: account.id),
            isActive: index == 0,
            isLive: false,
            canReauthenticate: false,
            canRemove: false)
    }

    func dashboard(_ arguments: [String], environment: [String: String]) throws -> Data {
        let process = Process()
        process.executableURL = TestBuildProducts.executableURL(named: "CodexBarCLI")
        process.arguments = ["dashboard", "--timeout", "10"] + arguments
        process.environment = environment
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return bytes
    }

    static func labels(_ bytes: Data) throws -> [String] {
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let row = try #require((json["providers"] as? [[String: Any]])?.first)
        return try #require(row["accounts"] as? [[String: Any]]).compactMap { $0["label"] as? String }
    }

    /// The CLI takes a fixed port, so ask the system for one that is free now.
    static func freePort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        try #require(bound)
        return UInt16(bigEndian: address.sin_port)
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
}
