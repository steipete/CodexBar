import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct MusePriceEditorTests {
    private let model = "muse-wonder-full-1.0"

    @Test
    func `Muse price edits preserve other models and distinguish free from missing`() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let empty = try MusePriceOverrides(url: url)
        try empty.save(model: "muse-spark-1.3", input: "2", cacheRead: "0", output: "5")
        let initial = try MusePriceOverrides(url: url)
        try initial.save(model: self.model, input: " 3 ", cacheRead: "0", output: "12.5")
        let updated = try MusePriceOverrides(url: url)
        let rates = updated.pricing.rates(providerID: "muse", model: self.model)
        #expect(rates == .init(input: 3, output: 12.5, cacheRead: 0))
        #expect(throws: MusePriceOverrides.EditError.changed) {
            try initial.save(model: self.model, input: "", cacheRead: "", output: "")
        }
        try updated.save(model: self.model, input: "", cacheRead: "", output: "")
        let cleared = try MusePriceOverrides(url: url)
        #expect(cleared.pricing.entries == initial.pricing.entries)
    }

    @Test
    func `invalid prices and malformed files are never saved`() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let empty = try MusePriceOverrides(url: url)
        for bad in ["", "-1", "inf", "nan", "unknown"] {
            #expect(throws: MusePriceOverrides.EditError.invalidRate) {
                try empty.save(model: self.model, input: bad, cacheRead: "0", output: "1")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try Data("[]".utf8).write(to: url)
        #expect(throws: MusePriceOverrides.EditError.invalidFile) { try MusePriceOverrides(url: url) }
        #expect(try Data(contentsOf: url) == Data("[]".utf8))
    }

    @MainActor
    @Test
    func `saved prices remain editable outside the current history window`() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("""
        {"muse/muse-example":{"cache_write":1,"cache_read":2,"input":3,"output":4},"other/model":{"input":1}}
        """.utf8).write(to: url)
        let overrides = try MusePriceOverrides(url: url)
        #expect(MusePriceEditor.models(in: [], pricing: overrides.pricing) == [self.model, "muse-example"])
        try overrides.save(model: "muse-example", input: "", cacheRead: "", output: "")
        let cleared = try MusePriceOverrides(url: url)
        #expect(cleared.pricing.entries == ["other/model": .init(input: 1)])
    }

    @MainActor
    @Test
    func `model picker includes Wonder Full before first use and deduplicates observed models`() {
        let day = CostUsageDailyReport.Entry(
            date: "2026-08-31",
            inputTokens: 10,
            outputTokens: 10,
            totalTokens: 20,
            costUSD: nil,
            modelsUsed: nil,
            modelBreakdowns: [.init(modelName: "muse-example", costUSD: nil, totalTokens: 20)])
        #expect(MusePriceEditor.models(in: []) == [self.model])
        #expect(MusePriceEditor.models(in: [day, day]) == [self.model, "muse-example"])
    }
}
