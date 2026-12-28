#if os(macOS)
import Darwin
import Foundation

/// The notification carries only a request ID. The image stays in a per-request private directory
/// until the requesting CLI copies it to the user-selected destination.
public struct UsageSnapshotExportRequest: Sendable {
    public static func notification(for processID: Int32) -> Notification.Name {
        Notification.Name("com.steipete.codexbar.usageSnapshotExport.v1.\(processID)")
    }

    public let id: UUID
    public let directory: URL
    public var response: URL {
        self.directory.appendingPathComponent("snapshot.png")
    }

    public init(id: UUID = UUID()) throws {
        // Both processes need the same per-user directory, independently of their environments.
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &path, path.count)
        guard length > 1, length <= path.count else {
            throw CocoaError(.fileNoSuchFile)
        }
        let root = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        self.id = id
        self.directory = root
            .appendingPathComponent("codexbar-snapshot-\(id.uuidString)", isDirectory: true)
    }

    public func prepare() throws {
        try FileManager.default.createDirectory(
            at: self.directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
    }

    public func isPrivateDirectory() -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: self.directory.path) else {
            return false
        }
        return attributes[.type] as? FileAttributeType == .typeDirectory
            && attributes[.ownerAccountID] as? UInt32 == geteuid()
            && attributes[.posixPermissions] as? Int == 0o700
    }
}
#endif
