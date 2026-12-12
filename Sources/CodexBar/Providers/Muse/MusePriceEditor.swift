import AppKit
import CodexBarCore

/// Edits only the selected Muse entry in the shared app/CLI pricing file.
struct MusePriceOverrides {
    private let url: URL
    private let original: Data?
    private let entries: [String: Any]

    enum EditError: LocalizedError {
        case invalidFile
        case invalidRate
        case globalOverride
        case changed

        var errorDescription: String? {
            switch self {
            case .invalidFile: L("Check the format of custom-pricing.json.")
            case .invalidRate: L("Enter three nonnegative prices or clear all three fields.")
            case .globalOverride: L("Edit the global price for this model in custom-pricing.json.")
            case .changed: L("Prices changed on disk. Reopen the editor.")
            }
        }
    }

    init(url: URL) throws {
        self.url = url
        self.original = try Self.read(url)
        guard let data = self.original else {
            self.entries = [:]
            return
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EditError.invalidFile
        }
        self.entries = object
    }

    private static func read(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    var pricing: CostUsageCustomPricing {
        self.original.map(CostUsageCustomPricing.parse) ?? .empty
    }

    func save(model: String, input: String, cacheRead: String, output: String) throws {
        guard self.pricing.entries[model] == nil else { throw EditError.globalOverride }
        let key = "muse/\(model)"
        let matches = self.entries.keys
            .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
        guard matches.count <= 1 else { throw EditError.invalidFile }
        let target = matches.first ?? key
        var updated = self.entries
        var fields = updated[target] as? [String: Any] ?? [:]
        guard updated[target] == nil || updated[target] is [String: Any] else { throw EditError.invalidFile }
        let values = ["input": input, "cacheRead": cacheRead, "output": output]
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        fields.removeValue(forKey: "cache_read")
        if values.values.allSatisfy(\.isEmpty) {
            for name in Array(values.keys) + ["cacheWrite", "cache_write", "cacheCreation", "cache_creation"] {
                fields.removeValue(forKey: name)
            }
        } else {
            for (name, raw) in values {
                guard let value = Double(raw), value.isFinite, value >= 0 else { throw EditError.invalidRate }
                fields[name] = value
            }
        }
        updated[target] = fields.isEmpty ? nil : fields
        let data = try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys])
        guard try Self.read(self.url) == self.original else { throw EditError.changed }
        try data.write(to: self.url, options: .atomic)
    }
}

@MainActor
final class MusePriceEditor: NSObject {
    private let picker = NSPopUpButton()
    private let input = NSTextField()
    private let cached = NSTextField()
    private let output = NSTextField()
    private let overrides: MusePriceOverrides

    static func models(
        in days: [CostUsageDailyReport.Entry],
        pricing: CostUsageCustomPricing = .empty) -> [String]
    {
        let full = "muse-wonder-full-1.0"
        let observed = days.flatMap { $0.modelBreakdowns ?? [] }.map { $0.modelName.lowercased() }
        let saved = pricing.entries.keys.compactMap { key in
            key.hasPrefix("muse/") ? String(key.dropFirst("muse/".count)) : nil
        }
        return [full] + Set((observed + saved).filter { $0.hasPrefix("muse-") && $0 != full }).sorted()
    }

    static func edit(days: [CostUsageDailyReport.Entry]) -> Bool {
        do {
            let overrides = try MusePriceOverrides(url: CostUsageCustomPricing.defaultFileURL())
            let models = self.models(in: days, pricing: overrides.pricing)
            let editor = MusePriceEditor(overrides: overrides)
            return withExtendedLifetime(editor) { editor.show(models: models) }
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    private init(overrides: MusePriceOverrides) {
        self.overrides = overrides
        super.init()
    }

    @objc private func loadRates() {
        guard let model = self.picker.titleOfSelectedItem else { return }
        let rates = self.overrides.pricing.rates(providerID: "muse", model: model)
        self.input.stringValue = rates?.input.map { String($0) } ?? ""
        self.cached.stringValue = rates?.cacheRead.map { String($0) } ?? ""
        self.output.stringValue = rates?.output.map { String($0) } ?? ""
    }

    private func show(models: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("Model pricing")
        alert.informativeText = L("USD per million tokens. Published rates apply by default.")
            + " " + L("Enter three nonnegative prices or clear all three fields.")
        alert.addButton(withTitle: L("Save"))
        alert.addButton(withTitle: L("Cancel"))
        self.picker.addItems(withTitles: models)
        self.picker.target = self
        self.picker.action = #selector(self.loadRates)
        self.loadRates()
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: L("Model")), self.picker],
            [NSTextField(labelWithString: L("Input")), self.input],
            [NSTextField(labelWithString: L("Cached input")), self.cached],
            [NSTextField(labelWithString: L("Output")), self.output],
        ])
        grid.column(at: 1).width = 240
        grid.setFrameSize(grid.fittingSize)
        alert.accessoryView = grid
        alert.window.initialFirstResponder = self.input
        while alert.runModal() == .alertFirstButtonReturn, let model = self.picker.titleOfSelectedItem {
            do {
                try self.overrides.save(
                    model: model,
                    input: self.input.stringValue,
                    cacheRead: self.cached.stringValue,
                    output: self.output.stringValue)
                return true
            } catch {
                alert.informativeText = error.localizedDescription
            }
        }
        return false
    }
}
