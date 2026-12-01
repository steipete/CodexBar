#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

package enum PrivateLockFile {
    /// The caller must close the returned descriptor.
    package static func openDescriptor(at url: URL, fileManager: FileManager = .default) throws -> Int32 {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = url.path.withCString { open($0, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600)) }
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              status.st_uid == getuid(), status.st_nlink == 1, fchmod(descriptor, mode_t(0o600)) == 0
        else {
            _ = close(descriptor)
            throw POSIXError(.EPERM)
        }
        return descriptor
    }
}
