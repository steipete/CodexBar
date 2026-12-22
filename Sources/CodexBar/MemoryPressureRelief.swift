import CodexBarCore
import Darwin

enum MemoryPressureRelief {
    /// Drops decoded Codex ledger rows kept warm between scans, then returns free pages. SQLite stays authoritative.
    static func releaseIdleMemory() {
        CostUsageStoreAccess.releaseIdleScanState()
        _ = malloc_zone_pressure_relief(nil, 0)
    }
}
