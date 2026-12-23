import Foundation
import Testing
@testable import CodexBarCore

@Suite(CostUsageClaudeCacheFixtures())
struct CostUsageScanMemoryTests {
    @Test(arguments: [CostUsageReportContext.regular, .spendDashboard])
    func `loading the all-time Claude history first drops the idle Codex ledger`(
        context: CostUsageReportContext) async throws
    {
        let fixture = try ReadWorkFixture(fileCount: 1, rowsPerFile: 2)
        defer { fixture.env.cleanup() }
        var options = fixture.options
        options.forceRescan = true
        var hooks = CostUsageStoreTestHooks.current
        hooks.scanStoreOverride = fixture.store
        func loadClaude() throws {
            try CostUsageStoreTestHooks.$current.withValue(hooks) {
                _ = try CostUsageScanner.loadClaudeReportProjectionsCancellable(
                    since: fixture.now,
                    until: fixture.now,
                    now: fixture.now,
                    options: options,
                    reportContext: context,
                    checkCancellation: nil)
            }
        }
        let scan = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
        try loadClaude()
        // A scan in progress still holds its receipt.
        #expect(await fixture.store.keepsDecodedScan)
        scan.release()
        #expect(await fixture.store.keepsDecodedScan)
        try loadClaude()
        #expect(await fixture.store.keepsDecodedScan == (context == .regular))
    }
}

extension CostUsageStore {
    fileprivate var keepsDecodedScan: Bool {
        self.retainedCodexScan != nil
    }
}
