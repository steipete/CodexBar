import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@Test
func `ProviderTokenAccountData encoding`() throws {
    let now = Date().timeIntervalSince1970
    let account = ProviderTokenAccount(
        id: UUID(),
        label: "user@example.com",
        token: "test-token",
        addedAt: now,
        lastUsed: now)
    let data = ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0)

    let encoder = JSONEncoder()
    let encoded = try encoder.encode(data)

    let decoder = JSONDecoder()
    let decoded = try decoder.decode(ProviderTokenAccountData.self, from: encoded)

    #expect(decoded.version == 1)
    #expect(decoded.accounts.count == 1)
    #expect(decoded.accounts[0].label == "user@example.com")
    #expect(decoded.activeIndex == 0)
}

@Test
func `FileTokenAccountStore loads the legacy accounts file`() throws {
    let fileURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("codexbar-token-accounts-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: fileURL) }
    try Data("""
    {
      "version": 1,
      "providers": {
        "zai": {
          "version": 1,
          "activeIndex": 0,
          "accounts": [{
            "id": "6F1B0B3E-2D0B-4E43-9C5B-0C3A8E7B1F10",
            "label": "user@example.com",
            "token": "test-token",
            "addedAt": 1700000000,
            "usageScope": "team",
            "organizationId": "org-test",
            "workspaceID": "proj-test"
          }]
        },
        "retired-provider": { "version": 1, "activeIndex": 0, "accounts": [] }
      }
    }
    """.utf8).write(to: fileURL)

    let loaded = try FileTokenAccountStore(fileURL: fileURL).loadAccounts()

    #expect(loaded.keys.map(\.rawValue) == ["zai"])
    #expect(loaded[.zai]?.accounts.count == 1)
    #expect(loaded[.zai]?.accounts[0].label == "user@example.com")
    #expect(loaded[.zai]?.accounts[0].usageScope == "team")
    #expect(loaded[.zai]?.accounts[0].organizationID == "org-test")
    #expect(loaded[.zai]?.accounts[0].workspaceID == "proj-test")
}
