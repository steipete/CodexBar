import Crypto
import Foundation

/// Request identities are compared but never shown, and a long history keeps hundreds of thousands of them.
enum CostUsageIdentity {
    /// Swift stores strings up to this many UTF-8 bytes inline, without a heap allocation.
    static let inlineLength = 15
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    /// Replaces a long identity with 90 bits of its SHA-256. Short and already compact identities are unchanged,
    /// so values stored by earlier versions can be compacted whenever they are read.
    static func compact(_ identity: String) -> String {
        guard identity.utf8.count > self.inlineLength else { return identity }
        var identity = identity
        let digest = identity.withUTF8 { bytes in
            var hasher = SHA256()
            hasher.update(bufferPointer: UnsafeRawBufferPointer(bytes))
            return hasher.finalize()
        }
        return digest.withUnsafeBytes { bytes in
            String(unsafeUninitializedCapacity: self.inlineLength) { output in
                for index in 0..<self.inlineLength {
                    let bit = index * 6
                    let pair = UInt16(bytes[bit / 8]) << 8 | UInt16(bytes[bit / 8 + 1])
                    output[index] = self.alphabet[Int(pair >> (10 - bit % 8)) & 0x3F]
                }
                return self.inlineLength
            }
        }
    }
}

extension CostUsageScanner {
    /// Claude identifiers keep their blank and non-ASCII forms, which the row key compares by content.
    static func compactClaudeIdentifier(_ identifier: String) -> String {
        guard let first = identifier.utf8.first, first > 0x20, identifier.utf8.allSatisfy({ $0 < 0x7F })
        else { return identifier }
        return CostUsageIdentity.compact(identifier)
    }
}

extension CostUsageScanner.CodexRequestLedgerState {
    /// Earlier versions stored the full text of every key and response identifier. Sources can supply short ones too,
    /// so one compact entry says nothing about the others.
    var storesFullIdentities: Bool {
        func isFull(_ identity: String) -> Bool {
            identity.utf8.count > CostUsageIdentity.inlineLength
        }
        return self.responseIDs.contains(where: isFull)
            || self.legacyRowIndices.keys.contains(where: isFull)
            || self.mirroredResponses?.contains { isFull($0.key) || isFull($0.value) } == true
            || self.pendingLedgerMirrors?.contains(where: isFull) == true
            || self.pendingLegacyMirrors?.contains(where: isFull) == true
            || self.pendingLedgerResponseID.map(isFull) == true
            || self.pendingLedgerPricingResponseID.map(isFull) == true
    }

    func compactingIdentities() -> Self {
        var state = self
        func compact(_ identities: Set<String>) -> Set<String> {
            Set(identities.lazy.map(CostUsageIdentity.compact))
        }
        state.responseIDs = compact(self.responseIDs)
        state.mirroredResponses = self.mirroredResponses.map { responses in
            Dictionary(responses.lazy.map {
                (CostUsageIdentity.compact($0.key), CostUsageIdentity.compact($0.value))
            }, uniquingKeysWith: { first, _ in first })
        }
        state.legacyRowIndices = Dictionary(self.legacyRowIndices.lazy.map {
            (CostUsageIdentity.compact($0.key), $0.value)
        }, uniquingKeysWith: { first, _ in first })
        state.pendingLedgerMirrors = self.pendingLedgerMirrors.map(compact)
        state.pendingLegacyMirrors = self.pendingLegacyMirrors.map(compact)
        state.pendingLedgerResponseID = self.pendingLedgerResponseID.map(CostUsageIdentity.compact)
        state.pendingLedgerPricingResponseID = self.pendingLedgerPricingResponseID.map(CostUsageIdentity.compact)
        return state
    }
}
