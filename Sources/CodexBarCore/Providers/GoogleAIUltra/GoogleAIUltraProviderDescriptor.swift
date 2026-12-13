#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

public enum GoogleAIUltraProviderDescriptor {
    public static let guideURL = "https://aistudio.google.com/docs/google-ai-plan-in-other-apps"
    public static let exportCommand = """
    (umask 077 && mkdir -p "$HOME/.codexbar" && cd "$HOME/.codexbar" && \
    tmp=$(mktemp googleaiultra.XXXXXXXX) && trap 'rm -f "$tmp"' EXIT && \
    hermes usage --provider google-ai-ultra --json > "$tmp" && mv -f "$tmp" googleaiultra.json)
    """

    public static let descriptor = Self.spec.makeDescriptor(
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .cli],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [HermesReport()] })))

    public static let spec = PluginProviderSpec(
        id: .googleaiultra,
        displayName: "Google AI Ultra",
        shortDisplayName: "AI Ultra",
        sessionLabel: "Monthly allowance",
        weeklyLabel: "Monthly allowance",
        dashboardURL: Self.guideURL,
        color: ProviderColor(hex: 0x4285F4),
        confetti: [0x4285F4, 0xEA4335, 0xFBBC04],
        noDataMessage: "Google AI Ultra cost summary is not available.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary]),
        aliases: ["google-ai-ultra", "ai-ultra"])

    /// Even a usage query can open Hermes's credential vault. Only consume the user's explicit export.
    private struct HermesReport: ProviderFetchStrategy {
        let id = "googleaiultra.cli"
        let kind = ProviderFetchKind.cli

        func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
            let home = SettingsValue.cleaned(context.env["HOME"]).map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser
            let url = home.appendingPathComponent(".codexbar/googleaiultra.json")
            let isolated = ProcessInfo.processInfo.environment[ProviderSessionStoreFile.isolationEnvironmentKey] == "1"
            guard !(isolated || TestProcessSafety.isRunning) ||
                home.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.path,
                let data = Self.read(url)
            else {
                throw ProviderFetchClassifiedError(
                    kind: .providerUnavailable,
                    message: "Save the output of `hermes usage --provider google-ai-ultra --json` "
                        + "to ~/.codexbar/googleaiultra.json.")
            }
            // Re-reading an export must never advance the observation time.
            guard let json = String(bytes: data, encoding: .utf8),
                  let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let capturedAt = ISO8601DateParser.parse(report["fetched_at"] as? String),
                  capturedAt <= Date()
            else {
                throw ProviderFetchClassifiedError(kind: .parseFailure, message: "Invalid Hermes usage report.")
            }
            let runtime = try ProviderPluginRuntime(bundledPlugin: "googleaiultra")
            guard runtime.manifest.id == UsageProvider.googleaiultra.instanceID else {
                throw ProviderPluginError.invalidManifest("Unexpected Google AI Ultra plugin identifier")
            }
            let usage = try await runtime.fetchUsage(
                settings: ["REPORT": json], now: capturedAt)
            return self.makeResult(usage: usage, sourceLabel: "Hermes CLI", observedAt: capturedAt)
        }

        private static func read(_ url: URL) -> Data? {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return nil }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            let limit = 65536
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
                  let data = try? file.read(upToCount: limit + 1), data.count <= limit else { return nil }
            return data
        }
    }
}
