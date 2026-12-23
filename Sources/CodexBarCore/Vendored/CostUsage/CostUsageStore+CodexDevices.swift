import Foundation

/// Device numbers change across restarts, and a linked session can live on another disk than its folder.
extension CostUsageStore {
    struct CurrentCodexRootDevice {
        var path: String
        var device: String
    }

    static func currentCodexRootDevices(
        rootMtimes: [String: Int64]?) -> [CurrentCodexRootDevice]
    {
        (rootMtimes ?? [:]).keys.compactMap { path in
            let rootURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: rootURL)
            guard let device = Self.device(from: metadata.fileId) else { return nil }
            return CurrentCodexRootDevice(path: Self.normalizedCodexPath(rootURL.path), device: device)
        }.sorted { $0.path.count > $1.path.count }
    }

    /// A linked session can live on another disk than the folder that lists it. One file whose stored identity is
    /// still current vouches for its disk; a few misses mean the disk really has a new device number.
    struct LinkedCodexDevices {
        private static let maximumMisses = 8
        private var confirmed: Set<String> = []
        private var misses: [String: Int] = [:]

        mutating func confirms(
            _ file: CostUsageStoreFile,
            currentIdentity: (String) -> String? = {
                CostUsageScanner.codexFileMetadata(fileURL: URL(fileURLWithPath: $0, isDirectory: false)).fileId
            }) -> Bool
        {
            guard let device = CostUsageStore.device(from: file.scanState.fileIdentity) else { return false }
            if self.confirmed.contains(device) { return true }
            guard self.misses[device, default: 0] < Self.maximumMisses else { return false }
            guard currentIdentity(file.path) == file.scanState.fileIdentity else {
                self.misses[device, default: 0] += 1
                return false
            }
            self.confirmed.insert(device)
            return true
        }
    }

    static func normalizedCodexFileIdentity(
        file: CostUsageStoreFile,
        currentRootDevices: [CurrentCodexRootDevice],
        normalizePath: (String) -> String = CostUsageStore.normalizedCodexPath) -> String?
    {
        guard let identity = file.scanState.fileIdentity,
              let inode = Self.inode(from: identity)
        else { return file.scanState.fileIdentity }
        if let persistedInode = file.inode, persistedInode != inode {
            return identity
        }
        // A root lookup cannot change an identity that every current device would reproduce.
        guard !currentRootDevices.allSatisfy({ identity == "\($0.device):\(inode)" }) else { return identity }
        let filePath = normalizePath(file.path)
        guard let root = currentRootDevices.first(where: { root in
            if filePath == root.path {
                return true
            }
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            return filePath.hasPrefix(prefix)
        }) else { return identity }
        return "\(root.device):\(inode)"
    }

    static func inode(from identity: String?) -> Int64? {
        identity?.split(separator: ":").last.flatMap { Int64($0) }
    }

    private static func device(from identity: String?) -> String? {
        identity?.split(separator: ":", maxSplits: 1).first.map(String.init)
    }
}
