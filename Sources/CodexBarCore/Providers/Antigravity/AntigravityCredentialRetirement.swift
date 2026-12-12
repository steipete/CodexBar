import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Removes only CodexBar's retired copies. Never opens agy's credentials or the Keychain.
public enum AntigravityCredentialRetirement {
    public static func run(home: URL, legacyAccountsURL: URL, fileManager: FileManager = .default) throws {
        let credentialsURL = home.appendingPathComponent(".codexbar/antigravity/oauth_creds.json")
        let removal = Result {
            // A redirected CodexBar directory could point at agy's own oauth_creds.json.
            for directory in [home.appendingPathComponent(".codexbar"), credentialsURL.deletingLastPathComponent()] {
                let attributes = try? fileManager.attributesOfItem(atPath: directory.path)
                if attributes?[.type] as? FileAttributeType == .typeSymbolicLink {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
            // unlink cannot recurse if the retired credential path is unexpectedly a directory.
            if unlink(credentialsURL.path) != 0, errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        guard fileManager.fileExists(atPath: legacyAccountsURL.path) else { return try removal.get() }
        try PrivateFileWriteLock.withLock(for: legacyAccountsURL, fileManager: fileManager) {
            let data = try Data(contentsOf: legacyAccountsURL)
            guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var providers = root["providers"] as? [String: Any],
                  providers.removeValue(forKey: UsageProvider.antigravity.rawValue) != nil
            else { return }
            root["providers"] = providers
            try CredentialFileWriter.writePrivate(
                JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
                to: legacyAccountsURL)
        }
        try removal.get()
    }
}
