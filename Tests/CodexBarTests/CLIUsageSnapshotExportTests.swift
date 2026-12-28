import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIUsageSnapshotExportTests {
    @Test
    func `snapshot accepts an output path with spaces`() throws {
        let program = Program(descriptors: CodexBarCLI.commandDescriptors(for: "snapshot"))
        let invocation = try program.resolve(arguments: ["snapshot", "--output", "/tmp/usage snapshot.png"])

        #expect(invocation.path == ["snapshot"])
        #expect(invocation.parsedValues.options["output"] == ["/tmp/usage snapshot.png"])
    }

    @Test
    func `request notifications target a single app process`() {
        #expect(UsageSnapshotExportRequest.notification(for: 42) != UsageSnapshotExportRequest.notification(for: 43))
    }

    @Test
    func `request directory is private and scoped to the request ID`() throws {
        let request = try UsageSnapshotExportRequest()
        let other = try UsageSnapshotExportRequest()
        try request.prepare()
        defer { try? FileManager.default.removeItem(at: request.directory) }

        #expect(request.isPrivateDirectory())
        #expect(try UsageSnapshotExportRequest(id: request.id).response == request.response)
        #expect(request.response != other.response)
        #expect(!other.isPrivateDirectory())

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: request.directory.path)
        #expect(!request.isPrivateDirectory())
    }
}
