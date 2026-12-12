import CodexBarCore
import Foundation

extension CodexBarCLI {
    /// Adapts the shared dashboard snapshot producer to the authenticated HTTP
    /// route. Auth, response caching, and `Cache-Control: no-store` remain owned
    /// by the surrounding serve request path.
    static func serveDashboardSnapshot(
        context: DashboardSnapshotContext,
        identityMode: DashboardIdentityMode,
        providers: [UsageProvider]? = nil,
        plugins: [DashboardLocalPlugin],
        pluginOperations: CLIServeOperationCoordinator<DashboardProviderPayload>,
        usageBarsShowUsed: Bool = false) async -> CLILocalHTTPResponse
    {
        var producer = DashboardSnapshotProducer.live(context: context)
        producer.usageBarsShowUsed = { usageBarsShowUsed }
        return await withTaskGroup(of: DashboardProviderPayload.self) { group in
            for plugin in plugins {
                group.addTask {
                    await pluginOperations.value(
                        for: plugin.id,
                        fingerprint: context.usage.configFingerprint,
                        deadline: context.usage.providerDeadline,
                        timeoutValue: plugin.row(message: "Plugin usage timed out."))
                    {
                        do {
                            try await pluginOperations.waitForRefreshInterval(
                                for: plugin.id,
                                minimumInterval: context.usage.forceRefresh
                                    ? Self.serveForcedRefreshMinimumInterval : .zero)
                            return await plugin.fetch()
                        } catch {
                            return plugin.row(message: "Plugin usage timed out.")
                        }
                    }
                }
            }
            let result: DashboardSnapshotResult
            do {
                result = try await producer.collect(
                    config: context.config,
                    refreshInterval: context.usage.refreshInterval,
                    codexBarVersion: context.codexBarVersion,
                    identityMode: identityMode,
                    providers: providers)
            } catch {
                group.cancelAll()
                return Self.serveError(status: .internalServerError, message: error.localizedDescription)
            }

            var pluginRows: [DashboardProviderPayload] = []
            for await row in group {
                pluginRows.append(row)
            }
            return Self.serveJSON(
                result.payload.appendingPlugins(pluginRows),
                usageCacheKeys: result.usageCacheKeys)
        }
    }
}
