import CodexBarCore
import Darwin

enum MemoryPressureRelief {
    /// `includingIdleScans` also drops the decoded Codex ledger kept warm between scans. SQLite stays authoritative.
    static func release(includingIdleScans: Bool = true) async {
        // Free pages first: a busy scan store can delay the second pass.
        _ = malloc_zone_pressure_relief(nil, 0)
        guard includingIdleScans else { return }
        await CostUsageStoreAccess.releaseIdleScans()
        _ = malloc_zone_pressure_relief(nil, 0)
    }
}
