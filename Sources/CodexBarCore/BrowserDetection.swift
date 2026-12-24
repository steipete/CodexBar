import Foundation
#if os(macOS)
@preconcurrency import AppKit
import Darwin
import os.lock
import SweetCookieKit

enum BrowserProfileAccessIssue: Equatable {
    case accessDenied
    case unreadable
}

/// Browser presence + profile heuristics.
///
/// Primary goal: avoid triggering unnecessary Keychain prompts (e.g. Chromium “Safe Storage”) by skipping
/// cookie imports from browsers that have no profile data on disk.
public final class BrowserDetection: Sendable {
    public static let defaultCacheTTL: TimeInterval = 60 * 10

    private let cache = OSAllocatedUnfairLock<[CacheKey: CachedResult]>(initialState: [:])
    private let homeDirectory: String
    private let cacheTTL: TimeInterval
    private let now: @Sendable () -> Date
    private let fileExists: @Sendable (String) -> Bool
    private let directoryContents: @Sendable (String) -> [String]?
    private let applicationURLs: @Sendable () -> [URL]
    private let registeredApplications = OSAllocatedUnfairLock<(urls: [URL], timestamp: Date)?>(initialState: nil)
    private let profileAccessIssue: @Sendable (String) -> BrowserProfileAccessIssue?

    private struct CachedResult {
        let value: Bool
        let timestamp: Date
    }

    private enum ProbeKind: Int, Hashable {
        case usableProfileData
        case usableCookieStore
        case installedCookieStore
    }

    private struct CacheKey: Hashable {
        let browser: Browser
        let kind: ProbeKind
    }

    public convenience init(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        cacheTTL: TimeInterval = BrowserDetection.defaultCacheTTL,
        now: @escaping @Sendable () -> Date = Date.init,
        fileExists: @escaping @Sendable (String) -> Bool = { path in FileManager.default.fileExists(atPath: path) },
        directoryContents: @escaping @Sendable (String) -> [String]? = { path in
            // Gecko roots end in Profiles. Match GeckoCookieImporter, including Finder-hidden folders.
            guard path.hasSuffix("/Profiles") else { return try? FileManager.default.contentsOfDirectory(atPath: path) }
            let entries = try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: path, isDirectory: true),
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])
            return entries?.compactMap { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? url.lastPathComponent : nil
            }
        })
    {
        self.init(
            homeDirectory: homeDirectory,
            cacheTTL: cacheTTL,
            now: now,
            fileExists: fileExists,
            directoryContents: directoryContents,
            // Every browser registers for https links.
            applicationURLs: {
                NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://chatgpt.com")!)
            },
            profileAccessIssue: Self.probeProfileAccessIssue)
    }

    init(
        homeDirectory: String,
        cacheTTL: TimeInterval,
        now: @escaping @Sendable () -> Date,
        fileExists: @escaping @Sendable (String) -> Bool,
        directoryContents: @escaping @Sendable (String) -> [String]?,
        applicationURLs: @escaping @Sendable () -> [URL],
        profileAccessIssue: @escaping @Sendable (String) -> BrowserProfileAccessIssue?)
    {
        self.homeDirectory = homeDirectory
        self.cacheTTL = cacheTTL
        self.now = now
        self.fileExists = fileExists
        self.directoryContents = directoryContents
        self.applicationURLs = applicationURLs
        self.profileAccessIssue = profileAccessIssue
    }

    /// Returns true when a cookie import attempt for this browser should be allowed.
    ///
    /// This is intentionally stricter than app presence: non-Safari browsers must still be installed,
    /// and Chromium browsers must have profile data (to avoid stale sources and unnecessary Keychain prompts).
    public func isCookieSourceAvailable(_ browser: Browser, applicationURL: URL? = nil) -> Bool {
        guard self.isCookieStoreAccessAllowed else { return false }

        // Safari does not need Keychain decryption and can still yield cookies if its storage path changes.
        if browser == .safari {
            return true
        }

        // Do not cache app presence here: uninstalling a browser must remove it from the next import attempt.
        guard self.hasInstalledApplication(browser, applicationURL: applicationURL) else { return false }

        // For browsers that typically require keychain-backed decryption, ensure an actual cookie store exists.
        if self.requiresProfileValidation(browser) {
            return self.hasUsableCookieStore(browser)
        }

        return self.hasUsableProfileData(browser)
    }

    /// Interactive login can create a browser profile or cookie store after launch. Allow an installed browser when
    /// its profile root is absent or readable, while rejecting a known profile root that CodexBar cannot inspect.
    /// The concrete application URL lets callers recognize renamed bundles after separately validating their bundle ID.
    /// Ordinary background imports remain stricter and still require an existing cookie store.
    func isInteractiveCookieSourceAvailable(_ browser: Browser, applicationURL: URL? = nil) -> Bool {
        guard self.isCookieStoreAccessAllowed else { return false }

        // Cursor interactive login needs a concrete readable Safari source before it can safely pin Safari. The
        // general Safari importer stays best-effort because it can discover new storage paths at read time.
        if browser == .safari {
            return self.safariCookieAccessProbePaths().contains { path in
                self.fileExists(path) && self.profileAccessIssue(path) == nil
            }
        }

        guard self.hasInstalledApplication(browser, applicationURL: applicationURL),
              let profilePath = self.profilePath(for: browser)
        else {
            return false
        }

        return self.profileAccessIssue(profilePath) == nil
    }

    func cookieSourceProfileAccessIssue(_ browser: Browser) -> BrowserProfileAccessIssue? {
        guard self.isCookieStoreAccessAllowed,
              browser != .safari,
              self.detectAppInstalled(for: browser),
              let profilePath = self.profilePath(for: browser)
        else {
            return nil
        }

        return self.profileAccessIssue(profilePath)
    }

    public func hasUsableProfileData(_ browser: Browser) -> Bool {
        self.cachedBool(browser: browser, kind: .usableProfileData) {
            guard let path = self.existingProfilePath(for: browser) else { return false }
            // For Chromium-based browsers (and Firefox), verify actual profile data exists.
            return !self.requiresProfileValidation(browser) || self.hasValidProfileDirectory(for: browser, at: path)
        }
    }

    /// Settings can redraw often. Cache the installation check too, without running an import or Keychain preflight.
    package func hasInstalledCookieStore(_ browser: Browser) -> Bool {
        self.cachedBool(browser: browser, kind: .installedCookieStore) {
            guard self.isCookieStoreAccessAllowed else { return false }
            if browser == .safari {
                let home = URL(fileURLWithPath: self.homeDirectory, isDirectory: true)
                let client = BrowserCookieClient(configuration: .init(homeDirectories: [home]))
                // The importer also returns a placeholder when no Safari database exists.
                return (try? client.codexBarStores(for: .safari))?.contains { $0.databaseURL != nil } == true
            }
            return self.detectAppInstalled(for: browser) && self.hasUsableCookieStore(browser)
        }
    }

    private func hasUsableCookieStore(_ browser: Browser) -> Bool {
        self.cachedBool(browser: browser, kind: .usableCookieStore) {
            self.existingProfilePath(for: browser).map { self.hasValidCookieStore(for: browser, at: $0) } ?? false
        }
    }

    public func clearCache() {
        self.cache.withLock { $0.removeAll() }
        self.registeredApplications.withLock { $0 = nil }
    }

    // MARK: - Detection Logic

    private var isCookieStoreAccessAllowed: Bool {
        BrowserCookieAccessGate.cookieStoreAccessDecision(
            homeDirectories: [URL(fileURLWithPath: self.homeDirectory, isDirectory: true)]) == .allowed
    }

    private func cachedBool(browser: Browser, kind: ProbeKind, compute: () -> Bool) -> Bool {
        let now = self.now()
        let key = CacheKey(browser: browser, kind: kind)
        if let cached = self.cache.withLock({ cache in cache[key] }) {
            if now.timeIntervalSince(cached.timestamp) < self.cacheTTL {
                return cached.value
            }
        }

        let result = compute()
        self.cache.withLock { cache in
            cache[key] = CachedResult(value: result, timestamp: now)
        }
        return result
    }

    private func detectAppInstalled(for browser: Browser) -> Bool {
        let appNames = browser == .firefox
            ? [browser.appBundleName, "Firefox Developer Edition"]
            : [browser.appBundleName]
        return appNames.contains { appName in
            let bundleName = "\(appName).app"
            return self.fileExists("/Applications/\(bundleName)")
                || self.fileExists("\(self.homeDirectory)/Applications/\(bundleName)")
                || self.registeredApplicationURLs().contains {
                    $0.lastPathComponent == bundleName && self.fileExists($0.path)
                }
        }
    }

    /// One import pass asks about every known browser, most of them twice. Those questions share one LaunchServices
    /// query. The lifetime stays far below any refresh interval, and callers still check that each bundle exists,
    /// so the next pass notices installs and removals.
    private func registeredApplicationURLs() -> [URL] {
        let now = self.now()
        // Query under the lock, so providers that refresh at the same time wait for one answer.
        return self.registeredApplications.withLock { registered in
            if let registered, (0..<5).contains(now.timeIntervalSince(registered.timestamp)) {
                return registered.urls
            }
            let urls = self.applicationURLs()
            registered = (urls, now)
            return urls
        }
    }

    private func hasInstalledApplication(_ browser: Browser, applicationURL: URL?) -> Bool {
        if let applicationURL {
            return self.fileExists(applicationURL.path)
        }
        return self.detectAppInstalled(for: browser)
    }

    private func existingProfilePath(for browser: Browser) -> String? {
        guard let path = self.profilePath(for: browser), self.fileExists(path) else { return nil }
        return path
    }

    private func profilePath(for browser: Browser) -> String? {
        if browser == .safari {
            return "\(self.homeDirectory)/Library/Cookies/Cookies.binarycookies"
        }

        if let relativePath = browser.chromiumProfileRelativePath {
            return "\(self.homeDirectory)/Library/Application Support/\(relativePath)"
        }

        if let geckoFolder = browser.geckoProfilesFolder {
            return "\(self.homeDirectory)/Library/Application Support/\(geckoFolder)/Profiles"
        }

        return nil
    }

    /// Directories Cursor's Safari importer may need to traverse. Probing directory metadata detects Full Disk Access
    /// failures without opening or parsing the cookie files themselves.
    private func safariCookieAccessProbePaths() -> [String] {
        [
            "\(self.homeDirectory)/Library/Cookies",
            "\(self.homeDirectory)/Library/Containers/com.apple.Safari/Data/Library/Cookies",
            "\(self.homeDirectory)/Library/Containers/com.apple.Safari/Data/Library/WebKit/WebsiteDataStore",
            "\(self.homeDirectory)/Library/WebKit/WebsiteDataStore",
        ]
    }

    private func requiresProfileValidation(_ browser: Browser) -> Bool {
        // Helium does not use the Default/Profile* pattern.
        browser != .helium && (browser.usesGeckoProfileStore || browser.usesChromiumProfileStore)
    }

    private func hasValidProfileDirectory(for browser: Browser, at profilePath: String) -> Bool {
        if browser.usesGeckoProfileStore { return self.hasValidCookieStore(for: browser, at: profilePath) }
        guard let contents = self.directoryContents(profilePath) else { return false }

        if browser == .claudeDesktop { return self.hasValidCookieStore(for: browser, at: profilePath) }

        // Check for Default/ or Profile*/ subdirectories for Chromium browsers.
        return contents.contains(where: Self.isChromiumProfileName)
    }

    private static func isChromiumProfileName(_ name: String) -> Bool {
        name == "Default" || name.hasPrefix("Profile ") || name.hasPrefix("user-")
    }

    private func hasChromiumCookies(in directory: String) -> Bool {
        self.fileExists("\(directory)/Cookies") || self.fileExists("\(directory)/Network/Cookies")
    }

    private func hasValidCookieStore(for browser: Browser, at profilePath: String) -> Bool {
        if browser == .claudeDesktop {
            return self.hasChromiumCookies(in: profilePath)
        }
        guard let contents = self.directoryContents(profilePath) else { return false }

        if browser.usesGeckoProfileStore {
            return contents.contains { name in
                !name.hasPrefix(".") && self.fileExists("\(profilePath)/\(name)/cookies.sqlite")
            }
        }

        return contents.contains { name in
            Self.isChromiumProfileName(name) && self.hasChromiumCookies(in: "\(profilePath)/\(name)")
        }
    }

    static func selectedChromiumProfileAccessIssue(
        profileID: String,
        browser: Browser,
        homeDirectories: [URL],
        listDirectory: (String) throws -> [String] = FileManager.default.contentsOfDirectory(atPath:))
        -> BrowserProfileAccessIssue?
    {
        guard BrowserCookieAccessGate.cookieStoreAccessDecision(homeDirectories: homeDirectories) == .allowed else {
            return nil
        }
        let profile = URL(fileURLWithPath: profileID).standardizedFileURL
        let root = profile.deletingLastPathComponent()
        guard ChromiumProfileLocator.roots(for: [browser], homeDirectories: homeDirectories)
            .contains(where: { $0.url.standardizedFileURL.path == root.path }) else { return nil }

        for directory in [root, profile] {
            do {
                _ = try listDirectory(directory.path)
            } catch {
                if self.isPermissionError(error) { return .accessDenied }
            }
        }
        return nil
    }

    private static func probeProfileAccessIssue(_ path: String) -> BrowserProfileAccessIssue? {
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: path)
            return nil
        } catch {
            if self.isPermissionError(error) {
                return .accessDenied
            }
            if self.isMissingFileError(error) {
                return nil
            }
            return .unreadable
        }
    }

    private static func isMissingFileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == CocoaError.fileNoSuchFile.rawValue ||
           nsError.code == CocoaError.fileReadNoSuchFile.rawValue
        {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOENT) {
            return true
        }
        guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
        return Self.isMissingFileError(underlying)
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == CocoaError.fileReadNoPermission.rawValue
        {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain,
           nsError.code == Int(EACCES) || nsError.code == Int(EPERM)
        {
            return true
        }
        guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
        return Self.isPermissionError(underlying)
    }
}

#else

// MARK: - Non-macOS stub

public struct BrowserDetection: Sendable {
    public static let defaultCacheTTL: TimeInterval = 0

    public init(
        homeDirectory: String = "",
        cacheTTL: TimeInterval = BrowserDetection.defaultCacheTTL,
        now: @escaping @Sendable () -> Date = Date.init,
        fileExists: @escaping @Sendable (String) -> Bool = { _ in false },
        directoryContents: @escaping @Sendable (String) -> [String]? = { _ in nil })
    {
        _ = homeDirectory
        _ = cacheTTL
        _ = now
        _ = fileExists
        _ = directoryContents
    }

    public func isCookieSourceAvailable(_ browser: Browser, applicationURL: URL? = nil) -> Bool {
        _ = applicationURL
        return false
    }

    public func hasUsableProfileData(_ browser: Browser) -> Bool {
        false
    }

    public func clearCache() {}
}

#endif
