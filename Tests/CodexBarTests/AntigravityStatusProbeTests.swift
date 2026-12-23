import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityStatusProbeTests {
    @Test
    func `named rate windows default legacy payloads to known usage`() throws {
        let json = """
        {
          "id": "legacy-window",
          "title": "Legacy Window",
          "window": {
            "usedPercent": 42,
            "windowMinutes": null,
            "resetsAt": null,
            "resetDescription": null,
            "nextRegenPercent": null
          }
        }
        """

        let decoded = try JSONDecoder().decode(NamedRateWindow.self, from: Data(json.utf8))

        #expect(decoded.usageKnown)
    }
}

extension UsageSnapshot {
    static var antigravityCompactFallbackFixture: UsageSnapshot {
        UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            extraRateWindows: [NamedRateWindow(
                id: "antigravity-compact-fallback-MODEL_PLACEHOLDER_NEW",
                title: "Experimental Model",
                window: RateWindow(usedPercent: 64, windowMinutes: nil, resetsAt: nil, resetDescription: nil))],
            updatedAt: Date())
    }
}
