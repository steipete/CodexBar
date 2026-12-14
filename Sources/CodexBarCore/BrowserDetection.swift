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
    private let applicationURLs: @Sendable (String) -> [URL]
    private let profileAccessIssue: @Sendable (String) -> BrowserProfileAccessIssue?

    private struct CachedResult {
        let value: Bool
        let timestamp: Date
    }

    private enum ProbeKind: Int, Hashable {
        case appInstalled
        case usableProfileData
        case usableCookieStore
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
            applicationURLs: Self.registeredApplicationURLs,
            profileAccessIssue: Self.probeProfileAccessIssue)
    }

    init(
        homeDirectory: String,
        cacheTTL: TimeInterval,
        now: @escaping @Sendable () -> Date,
        fileExists: @escaping @Sendable (String) -> Bool,
        directoryContents: @escaping @Sendable (String) -> [String]?,
        applicationURLs: @escaping @Sendable (String) -> [URL],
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

    public func isAppInstalled(_ browser: Browser) -> Bool {
        // Safari is always available on macOS.
        if browser == .safari {
            return true
        }

        return self.cachedBool(browser: browser, kind: .appInstalled) {
            self.detectAppInstalled(for: browser)
        }
    }

    /// Returns true when a cookie import attempt for this browser should be allowed.
    ///
    /// This is intentionally stricter than `isAppInstalled`: non-Safari browsers must still be installed,
    /// and Chromium browsers must have profile data (to avoid stale sources and unnecessary Keychain prompts).
    public func isCookieSourceAvailable(_ browser: Browser, applicationURL: URL? = nil) -> Bool {
        let homeURL = URL(fileURLWithPath: self.homeDirectory, isDirectory: true)
        guard BrowserCookieAccessGate.cookieStoreAccessDecision(homeDirectories: [homeURL]) == .allowed else {
            return false
        }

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
        let homeURL = URL(fileURLWithPath: self.homeDirectory, isDirectory: true)
        guard BrowserCookieAccessGate.cookieStoreAccessDecision(homeDirectories: [homeURL]) == .allowed else {
            return false
        }

        if browser == .safari {
            return self.hasReadableSafariCookieSource()
        }

        guard self.hasInstalledApplication(browser, applicationURL: applicationURL),
              let profilePath = self.profilePath(for: browser, homeDirectory: self.homeDirectory)
        else {
            return false
        }

        return self.profileAccessIssue(profilePath) == nil
    }

    func cookieSourceProfileAccessIssue(_ browser: Browser) -> BrowserProfileAccessIssue? {
        let homeURL = URL(fileURLWithPath: self.homeDirectory, isDirectory: true)
        guard BrowserCookieAccessGate.cookieStoreAccessDecision(homeDirectories: [homeURL]) == .allowed,
              browser != .safari,
              self.detectAppInstalled(for: browser),
              let profilePath = self.profilePath(for: browser, homeDirectory: self.homeDirectory)
        else {
            return nil
        }

        return self.profileAccessIssue(profilePath)
    }

    /// Cursor interactive login needs a concrete readable Safari source before it can safely pin Safari. Keep the
    /// general Safari importer best-effort because it can discover new storage paths at read time.
    func hasReadableSafariCookieSource() -> Bool {
        let homeURL = URL(fileURLWithPath: self.homeDirectory, isDirectory: true)
        guard BrowserCookieAccessGate.cookieStoreAccessDecision(homeDirectories: [homeURL]) == .allowed else {
            return false
        }
        return self.safariCookieAccessProbePaths().contains { path in
            self.fileExists(path) && self.profileAccessIssue(path) == nil
        }
    }

    public func hasUsableProfileData(_ browser: Browser) -> Bool {
        self.cachedBool(browser: browser, kind: .usableProfileData) {
            self.detectUsableProfileData(for: browser)
        }
    }

    private func hasUsableCookieStore(_ browser: Browser) -> Bool {
        self.cachedBool(browser: browser, kind: .usableCookieStore) {
            self.detectUsableCookieStore(for: browser)
        }
    }

    public func clearCache() {
        self.cache.withLock { cache in
            cache.removeAll()
        }
    }

    // MARK: - Detection Logic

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
        self.applicationNames(for: browser).contains { appName in
            let appPaths = [
                "/Applications/\(appName).app",
                "\(self.homeDirectory)/Applications/\(appName).app",
            ]
            return appPaths.contains(where: self.fileExists) ||
                self.applicationURLs(appName).contains { self.fileExists($0.path) }
        }
    }

    private func hasInstalledApplication(_ browser: Browser, applicationURL: URL?) -> Bool {
        if let applicationURL {
            return self.fileExists(applicationURL.path)
        }
        return self.detectAppInstalled(for: browser)
    }

    private func detectUsableProfileData(for browser: Browser) -> Bool {
        guard let profilePath = self.profilePath(for: browser, homeDirectory: self.homeDirectory) else {
            return false
        }

        guard self.fileExists(profilePath) else {
            return false
        }

        // For Chromium-based browsers (and Firefox), verify actual profile data exists.
        if self.requiresProfileValidation(browser) {
            return self.hasValidProfileDirectory(for: browser, at: profilePath)
        }

        return true
    }

    private func detectUsableCookieStore(for browser: Browser) -> Bool {
        guard let profilePath = self.profilePath(for: browser, homeDirectory: self.homeDirectory) else {
            return false
        }

        guard self.fileExists(profilePath) else {
            return false
        }

        return self.hasValidCookieStore(for: browser, at: profilePath)
    }

    private func applicationNames(for browser: Browser) -> [String] {
        if browser == .firefox {
            return [browser.appBundleName, "Firefox Developer Edition"]
        }
        return [browser.appBundleName]
    }

    private static func registeredApplicationURLs(named appName: String) -> [URL] {
        let probeURL = URL(string: "https://chatgpt.com")!
        let bundleName = "\(appName).app"
        return NSWorkspace.shared.urlsForApplications(toOpen: probeURL)
            .filter { $0.lastPathComponent == bundleName }
    }

    private func profilePath(for browser: Browser, homeDirectory: String) -> String? {
        if browser == .safari {
            return "\(homeDirectory)/Library/Cookies/Cookies.binarycookies"
        }

        if let relativePath = browser.chromiumProfileRelativePath {
            return "\(homeDirectory)/Library/Application Support/\(relativePath)"
        }

        if let geckoFolder = browser.geckoProfilesFolder {
            return "\(homeDirectory)/Library/Application Support/\(geckoFolder)/Profiles"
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
        return contents.contains { name in
            name == "Default" || name.hasPrefix("Profile ") || name.hasPrefix("user-")
        }
    }

    private func hasValidCookieStore(for browser: Browser, at profilePath: String) -> Bool {
        if browser == .claudeDesktop {
            return self.fileExists("\(profilePath)/Cookies") || self.fileExists("\(profilePath)/Network/Cookies")
        }
        guard let contents = self.directoryContents(profilePath) else { return false }

        if browser.usesGeckoProfileStore {
            return contents.contains { name in
                !name.hasPrefix(".") && self.fileExists("\(profilePath)/\(name)/cookies.sqlite")
            }
        }

        for name in contents where name == "Default" || name.hasPrefix("Profile ") || name.hasPrefix("user-") {
            let cookieDBLegacy = "\(profilePath)/\(name)/Cookies"
            let cookieDBNetwork = "\(profilePath)/\(name)/Network/Cookies"
            if self.fileExists(cookieDBLegacy) || self.fileExists(cookieDBNetwork) {
                return true
            }
        }

        return false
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

    public func isAppInstalled(_ browser: Browser) -> Bool {
        false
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
