import CodexBarCore
import Commander
import Foundation

#if os(macOS)
import AppKit
#endif

struct SnapshotOptions: CommanderParsable {
    @Option(name: .long("output"), help: "Write the usage snapshot PNG to this file")
    var output: String?
}

private enum SnapshotExportError: LocalizedError {
    case missingOutput
    case unsupportedPlatform
    case appNotRunning
    case noResponse
    case unavailable

    var errorDescription: String? {
        switch self {
        case .missingOutput: "Usage: codexbar snapshot --output <path>"
        case .unsupportedPlatform: "Usage snapshot PNG export requires the macOS CodexBar app."
        case .appNotRunning: "Start the CodexBar app before exporting a usage snapshot."
        case .noResponse: "CodexBar did not respond. Make sure the app supports CLI snapshot export."
        case .unavailable: "No shareable usage snapshot is available. Refresh Usage & Spend and try again."
        }
    }
}

extension CodexBarCLI {
    static func runSnapshot(_ values: ParsedValues) async throws {
        guard let path = values.options["output"]?.last, !path.isEmpty else {
            throw SnapshotExportError.missingOutput
        }
        #if os(macOS)
        let output = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let image = try await Self.requestUsageSnapshot()
        try image.write(to: output, options: .atomic)
        #else
        throw SnapshotExportError.unsupportedPlatform
        #endif
    }

    #if os(macOS)
    private static func requestUsageSnapshot() async throws -> Data {
        let bundleIDs = ["com.steipete.codexbar", "com.steipete.codexbar.debug"]
        // Prefer the release app when release and debug are both running.
        guard let app = bundleIDs.lazy.compactMap({
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).first
        }).first
        else {
            throw SnapshotExportError.appNotRunning
        }

        let request = try UsageSnapshotExportRequest()
        try request.prepare()
        defer { try? FileManager.default.removeItem(at: request.directory) }

        DistributedNotificationCenter.default().postNotificationName(
            UsageSnapshotExportRequest.notification(for: app.processIdentifier),
            object: request.id.uuidString,
            userInfo: nil,
            deliverImmediately: true)

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        repeat {
            if FileManager.default.fileExists(atPath: request.response.path) {
                let image = try Data(contentsOf: request.response)
                guard !image.isEmpty else { throw SnapshotExportError.unavailable }
                return image
            }
            try await Task.sleep(for: .milliseconds(50))
        } while clock.now < deadline
        throw SnapshotExportError.noResponse
    }
    #endif
}
