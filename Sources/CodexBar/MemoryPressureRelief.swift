import CodexBarCore
import Darwin

enum MemoryPressureRelief {
    /// `includingIdleScans` also drops the decoded Codex ledger kept warm between scans. SQLite stays authoritative.
    static func release(includingIdleScans: Bool = true) async {
        if includingIdleScans { await CostUsageStoreAccess.releaseIdleScans() }
        _ = malloc_zone_pressure_relief(nil, 0)
    }
}
