import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension CostUsageScanner {
    /// The quoted markers the Codex line router checks before parsing a line.
    ///
    /// Every marker starts with `"`, so one pass that visits each quote finds every occurrence.
    /// For each flag the answer equals `line.containsAscii(marker)`, without rescanning the line once per marker.
    struct CodexLineMarkers: OptionSet {
        let rawValue: UInt16

        init(rawValue: UInt16) {
            self.rawValue = rawValue
        }

        static let tokenUsageRecord = Self(rawValue: 1 << 0)
        static let usage = Self(rawValue: 1 << 1)
        static let eventMsg = Self(rawValue: 1 << 2)
        static let turnContext = Self(rawValue: 1 << 3)
        static let sessionMeta = Self(rawValue: 1 << 4)
        static let interAgentCommunicationMetadata = Self(rawValue: 1 << 5)
        static let typeEventMsg = Self(rawValue: 1 << 6)
        static let tokenCount = Self(rawValue: 1 << 7)
        static let taskStarted = Self(rawValue: 1 << 8)
        static let taskComplete = Self(rawValue: 1 << 9)
        static let threadSettingsApplied = Self(rawValue: 1 << 10)

        static let all: [(flag: Self, marker: String)] = [
            (.tokenUsageRecord, #""token_usage_record""#),
            (.usage, #""usage""#),
            (.eventMsg, #""event_msg""#),
            (.turnContext, #""turn_context""#),
            (.sessionMeta, #""session_meta""#),
            (.interAgentCommunicationMetadata, #""inter_agent_communication_metadata""#),
            (.typeEventMsg, #""type":"event_msg""#),
            (.tokenCount, #""token_count""#),
            (.taskStarted, #""task_started""#),
            (.taskComplete, #""task_complete""#),
            (.threadSettingsApplied, #""thread_settings_applied""#),
        ]

        /// Markers grouped by the byte after the opening quote.
        private static let byFirstLetter: [UInt8: [(flag: Self, bytes: [UInt8])]] = Dictionary(
            grouping: Self.all.map { (flag: $0.flag, bytes: Array($0.marker.utf8)) },
            by: { $0.bytes[1] })
        private static let tMarkers = Self.byFirstLetter[UInt8(ascii: "t")] ?? []
        private static let uMarkers = Self.byFirstLetter[UInt8(ascii: "u")] ?? []
        private static let eMarkers = Self.byFirstLetter[UInt8(ascii: "e")] ?? []
        private static let sMarkers = Self.byFirstLetter[UInt8(ascii: "s")] ?? []
        private static let iMarkers = Self.byFirstLetter[UInt8(ascii: "i")] ?? []

        init(scanning line: Data) {
            var found: Self = []
            line.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                let count = raw.count
                func record(_ candidates: [(flag: Self, bytes: [UInt8])], at index: Int) {
                    for candidate in candidates where !found.contains(candidate.flag) {
                        guard candidate.bytes.count <= count - index else { continue }
                        let equal = candidate.bytes.withUnsafeBufferPointer { marker in
                            memcmp(base.advanced(by: index), marker.baseAddress!, marker.count) == 0
                        }
                        if equal { found.insert(candidate.flag) }
                    }
                }
                var offset = 0
                // A marker needs at least the quote and one more byte.
                while offset < count - 1 {
                    guard let hit = memchr(base.advanced(by: offset), 0x22, count - 1 - offset) else { break }
                    let index = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                    switch base[index + 1] {
                    case UInt8(ascii: "t"): record(Self.tMarkers, at: index)
                    case UInt8(ascii: "u"): record(Self.uMarkers, at: index)
                    case UInt8(ascii: "e"): record(Self.eMarkers, at: index)
                    case UInt8(ascii: "s"): record(Self.sMarkers, at: index)
                    case UInt8(ascii: "i"): record(Self.iMarkers, at: index)
                    default: break
                    }
                    offset = index + 1
                }
            }
            self = found
        }
    }
}
