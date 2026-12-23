import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageIdentityTests {
    @Test
    func `compact identities are stable inline and distinct`() {
        // Stored values depend on this result; changing it would split requests from their earlier copies.
        #expect(CostUsageIdentity.compact("msg_01AbCdEfGhIjKlMnOpQrStUv") == "U9AuKqzm9vLZ3Df")
        for short in ["", "one", "fifteen-bytes-!"] {
            #expect(CostUsageIdentity.compact(short) == short)
        }
        let compact = Set((0..<20000).map { CostUsageIdentity.compact("synthetic-identity-\($0)") })
        #expect(compact.count == 20000)
        #expect(compact.allSatisfy { $0.utf8.count == CostUsageIdentity.inlineLength })
        #expect(compact.allSatisfy { CostUsageIdentity.compact($0) == $0 })
    }

    @Test
    func `Claude identifiers with blank or non ASCII content keep their text`() {
        for identifier in [
            String(repeating: " ", count: 20),
            "  leading-space-identifier",
            "msg_caf\u{e9}_identifier",
        ] {
            #expect(CostUsageScanner.compactClaudeIdentifier(identifier).utf8.elementsEqual(identifier.utf8))
        }
        let identifier = "req_011AbCdEfGhIjKlMnOpQrStUv"
        #expect(CostUsageScanner.compactClaudeIdentifier(identifier) == CostUsageIdentity.compact(identifier))
    }

    @Test
    func `ledger text from an earlier version matches new observations`() throws {
        let key = ["turn", "100", "20", "10", "0", "", "", "", "2026-01-01T00:00:00.000Z"].joined(separator: "\u{1F}")
        let response = "resp_0123456789abcdef0123456789abcdef"
        var stored = CostUsageScanner.CodexRequestLedgerState()
        stored.responseIDs = [response]
        stored.mirroredResponses = [key: response]
        stored.legacyRowIndices = [key: 7]
        stored.pendingLedgerMirrors = [key]
        stored.pendingLegacyMirrors = [key]
        stored.pendingLedgerResponseID = response
        stored.pendingLedgerPricingResponseID = response
        let state = try JSONDecoder().decode(
            CostUsageScanner.CodexRequestLedgerState.self, from: JSONEncoder().encode(stored)).compactingIdentities()
        let compactKey = CostUsageIdentity.compact(key)
        let compactResponse = CostUsageIdentity.compact(response)
        #expect(state.responseIDs == [compactResponse])
        #expect(state.mirroredResponses == [compactKey: compactResponse])
        #expect(state.legacyRowIndices == [compactKey: 7])
        #expect(state.pendingLedgerMirrors == [compactKey])
        #expect(state.pendingLegacyMirrors == [compactKey])
        #expect(state.pendingLedgerResponseID == compactResponse)
        #expect(state.pendingLedgerPricingResponseID == compactResponse)
        #expect(state.compactingIdentities() == state)
    }
}
