import Foundation

/// Finds Claude transcripts. Every refresh needs the current list, but nearly all folders stay as they are, so a
/// folder's listing is kept until its status-change time moves. An unchanged tree costs one `stat` per folder and file.
final class CostUsageClaudeInventory: @unchecked Sendable {
    typealias Stamps = [String: CostUsageClaudeFileStamp]

    static let shared = CostUsageClaudeInventory()

    private final class Folder {
        let name: String
        /// Set only while the listing below can be reused.
        var version: Version?
        var transcripts: [String] = []
        var folders: [Folder] = []

        init(name: String) {
            self.name = name
        }
    }

    /// Adding, removing or renaming an entry moves the change time, as do the folder's own flags and permissions.
    private struct Version: Equatable {
        let device: dev_t
        let inode: ino_t
        let changedSeconds: Int
        let changedNanoseconds: Int
        let isHidden: Bool

        /// Returns nil for a missing path and for anything but a folder.
        init?(folderAtPath path: String) throws {
            var info = stat()
            guard path.withCString({ lstat($0, &info) }) == 0 else {
                if errno == ENOENT || errno == ENOTDIR { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return nil }
            #if os(Linux)
            let changed = info.st_ctim
            self.isHidden = false
            #else
            let changed = info.st_ctimespec
            self.isHidden = info.st_flags & UInt32(UF_HIDDEN) != 0
            #endif
            self.device = info.st_dev
            self.inode = info.st_ino
            self.changedSeconds = changed.tv_sec
            self.changedNanoseconds = changed.tv_nsec
        }

        /// A change in the same clock tick as the listing would leave the time as it was. HFS+ counts whole seconds.
        func isSettled(at seconds: Int) -> Bool {
            seconds - self.changedSeconds > 2
        }
    }

    private struct Walk {
        let startedSeconds: Int
        let checkCancellation: CostUsageScanner.CancellationCheck?
        var stamps: Stamps = [:]
    }

    private let lock = NSLock()
    private var trees: [String: Folder] = [:]
    /// The app reads a handful of roots. The bound only matters to processes that see many.
    private let capacity = 16

    func stamps(
        in roots: [URL],
        now: Date = Date(),
        checkCancellation: CostUsageScanner.CancellationCheck? = nil) throws -> Stamps
    {
        var walk = Walk(startedSeconds: Int(now.timeIntervalSince1970), checkCancellation: checkCancellation)
        for root in roots {
            try checkCancellation?()
            // A root that exists but cannot be inspected must fail the scan, not silently drop its sources.
            guard let existingRootPath = try Self.candidates(for: root.path).first(where: Self.exists) else { continue }
            let existingRoot = existingRootPath == root.path ? root : URL(fileURLWithPath: existingRootPath)
            if existingRoot.pathExtension == "jsonl",
               let stamp = try CostUsageClaudeFileStamp.readPersistentIfPresent(at: existingRoot)
            {
                walk.stamps[existingRoot.path] = stamp
                continue
            }
            // Match FileManager's physical enumeration paths, including /private/var. The spelling
            // participates in cache identity and breaks ties between a transcript and a Cowork audit.
            guard let physical = realpath(existingRootPath, nil) else {
                if errno == ENOENT || errno == ENOTDIR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { free(physical) }
            let path = String(cString: physical)
            // A walk owns its tree. A second one that starts meanwhile lists the folders itself.
            let tree = self.lock.withLock { self.trees.removeValue(forKey: path) } ?? Folder(name: path)
            defer {
                self.lock.withLock {
                    if self.trees.count >= self.capacity { self.trees.removeAll() }
                    self.trees[path] = tree
                }
            }
            let rootVersion = try Version(folderAtPath: path)
            let volumeHint = rootVersion.flatMap {
                CostUsageClaudeFileStamp.volumeHint(forFolderAtPath: path, device: $0.device)
            }
            try Self.visit(
                tree,
                path: path,
                isRoot: true,
                preloadedVersion: rootVersion,
                volumeHint: volumeHint,
                walk: &walk)
        }
        return walk.stamps
    }

    private static func visit(
        _ folder: Folder,
        path: String,
        isRoot: Bool = false,
        preloadedVersion: Version? = nil,
        volumeHint: CostUsageClaudeFileStamp.VolumeHint? = nil,
        walk: inout Walk) throws
    {
        try walk.checkCancellation?()
        let version = if let preloadedVersion {
            preloadedVersion
        } else {
            try Version(folderAtPath: path)
        }
        if version == nil || folder.version != version {
            folder.version = nil
            folder.transcripts = []
            // A folder that disappears meanwhile must not hide its siblings.
            guard let version, try isRoot || (!version.isHidden && !self.isPackage(path)) else {
                folder.folders = []
                return
            }
            if try self.list(folder, path: path, walk: &walk), version.isSettled(at: walk.startedSeconds) {
                folder.version = version
            }
        }
        for name in folder.transcripts {
            let file = path + "/" + name
            // Transcripts are most of the tree; one stat answers both questions Foundation would ask.
            if let stamp = try CostUsageClaudeFileStamp.readVisible(file, volumeHint: volumeHint), stamp.size > 0 {
                walk.stamps[file] = stamp
            }
        }
        for child in folder.folders {
            try self.visit(child, path: path + "/" + child.name, volumeHint: volumeHint, walk: &walk)
        }
    }

    /// Most entries are workspace artifacts. Filter by directory-entry type and name before creating file URLs.
    /// Returns whether the folder's change time covers everything that was found.
    private static func list(_ folder: Folder, path: String, walk: inout Walk) throws -> Bool {
        let known = Dictionary(folder.folders.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        folder.folders = []
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT || errno == ENOTDIR { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { closedir(stream) }
        var isComplete = self.recordsFolderChanges(descriptor)
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                return isComplete
            }
            try walk.checkCancellation?()
            let type = Int(entry.pointee.d_type)
            let mayBeFolder = type == Int(DT_DIR) || type == Int(DT_UNKNOWN)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes -> String? in
                let name = bytes.baseAddress!.assumingMemoryBound(to: CChar.self)
                let dot = CChar(UInt8(ascii: "."))
                guard name.pointee != dot else { return nil }
                if !mayBeFolder {
                    guard let suffix = strrchr(name, Int32(dot)),
                          strcasecmp(suffix, ".jsonl") == 0 else { return nil }
                }
                return String(validatingCString: name)
            }
            guard let name else { continue }
            #if DEBUG
            CostUsageScanner.recordClaudeScanWork(.inventoryURL)
            #endif
            switch type {
            case Int(DT_REG):
                folder.transcripts.append(name)
            case Int(DT_DIR):
                folder.folders.append(known[name] ?? Folder(name: name))
            default:
                // Links and entries without a type can change without changing this folder.
                isComplete = false
                let url = URL(fileURLWithPath: path + "/" + name)
                if type == Int(DT_UNKNOWN), try Version(folderAtPath: url.path) != nil {
                    folder.folders.append(known[name] ?? Folder(name: name))
                } else if url.pathExtension.lowercased() == "jsonl",
                          try self.isVisible(url, keys: [.isHiddenKey]),
                          let stamp = try CostUsageClaudeFileStamp.readPersistentIfPresent(at: url), stamp.size > 0
                {
                    walk.stamps[url.path] = stamp
                }
            }
        }
    }

    /// Only file systems known to move a folder's change time with its entries may skip a listing.
    private static func recordsFolderChanges(_ descriptor: Int32) -> Bool {
        #if canImport(Darwin)
        var info = statfs()
        guard fstatfs(descriptor, &info) == 0 else { return false }
        let name = withUnsafeBytes(of: &info.f_fstypename) { bytes in
            String(cString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        return name == "apfs" || name == "hfs"
        #else
        return false
        #endif
    }

    /// Packages have an extension, so Foundation is asked only about names with one. Asking it about every folder took
    /// longer than reading them.
    private static func isPackage(_ path: String) throws -> Bool {
        let name = path.utf8.reversed().prefix { $0 != UInt8(ascii: "/") }
        guard name.contains(UInt8(ascii: ".")) else { return false }
        return try !self.isVisible(URL(fileURLWithPath: path, isDirectory: true), keys: [.isPackageKey])
    }

    private static func isVisible(_ url: URL, keys: Set<URLResourceKey>) throws -> Bool {
        try autoreleasepool {
            do {
                let values = try url.resourceValues(forKeys: keys)
                return values.isHidden != true && values.isPackage != true
            } catch {
                if CostUsageClaudeFileStamp.isMissingFileError(error) { return false }
                throw error
            }
        }
    }

    private static func exists(atPath path: String) throws -> Bool {
        var info = stat()
        guard path.withCString({ stat($0, &info) }) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
        }
        return true
    }

    private static func candidates(for rootPath: String) -> [String] {
        if rootPath.hasPrefix("/var/") {
            return ["/private" + rootPath, rootPath]
        }
        if rootPath.hasPrefix("/private/var/") {
            return [rootPath, String(rootPath.dropFirst("/private".count))]
        }
        return [rootPath]
    }
}
