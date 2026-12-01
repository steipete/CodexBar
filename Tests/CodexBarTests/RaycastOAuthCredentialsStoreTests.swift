import Foundation
import Testing
@testable import CodexBarCore

struct RaycastOAuthCredentialsStoreTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test
    func `credentials round trip as an owner only file`() throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("nested").appendingPathComponent("oauth_creds.json")
        let store = RaycastOAuthCredentialsStore(fileURL: fileURL)
        #expect(try store.load() == nil)
        #expect(FileManager.default.fileExists(atPath: fileURL.deletingLastPathComponent().path) == false)

        let stored = Self.sample(expiresAt: Self.now)
        try store.save(stored)
        #expect(try store.load() == stored)
        #expect(Self.mode(of: fileURL) & 0o777 == 0o600)
        #expect(stored.displayIdentity == "ada")

        try store.deleteIfPresent()
        #expect(try store.load() == nil)
        #expect(FileManager.default.fileExists(atPath: fileURL.path) == false)
    }

    @Test
    func `two stores share the sibling lock sequentially`() async throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("oauth_creds.json")
        let lockURL = root.appendingPathComponent("oauth_creds.lock")
        let first = RaycastOAuthCredentialsStore(fileURL: fileURL, lockURL: lockURL)
        let second = RaycastOAuthCredentialsStore(fileURL: fileURL, lockURL: lockURL)
        let stored = Self.sample(expiresAt: Self.now)
        try await first.withRefreshLock {
            try first.save(stored)
        }
        let loaded = try await second.withRefreshLock {
            try second.load()
        }
        #expect(loaded == stored)
        #expect(Self.mode(of: lockURL) & 0o777 == 0o600)
        try second.deleteIfPresent()
        #expect(FileManager.default.fileExists(atPath: lockURL.path))
        #expect(try second.load() == nil)
    }

    @Test
    func `refresh margin is strict and a missing expiry refreshes`() {
        let margin = RaycastOAuthConfig.refreshMargin
        var credentials = Self.sample(expiresAt: Self.now.addingTimeInterval(margin))
        #expect(credentials.needsRefresh(now: Self.now, margin: margin) == false)
        credentials.expiresAt = Self.now.addingTimeInterval(margin - 1)
        #expect(credentials.needsRefresh(now: Self.now, margin: margin))
        credentials.expiresAt = Self.now
        #expect(credentials.needsRefresh(now: Self.now, margin: margin))
        credentials.expiresAt = nil
        #expect(credentials.needsRefresh(now: Self.now, margin: margin))
        credentials.username = "  "
        credentials.email = " ada@example.com "
        #expect(credentials.displayIdentity == "ada@example.com")
    }

    private static func sample(expiresAt: Date?) -> RaycastOAuthCredentials {
        RaycastOAuthCredentials(
            accessToken: "access",
            refreshToken: "refresh",
            expiresAt: expiresAt,
            scope: "read write",
            username: "ada",
            email: "ada@example.com",
            name: "Ada")
    }

    private static func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-raycast-oauth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func mode(of url: URL) -> Int {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let permissions = attributes[.posixPermissions] as? NSNumber
        else { return -1 }
        return permissions.intValue
    }
}
