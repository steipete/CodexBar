import Foundation
import os.lock
import Testing
@testable import CodexBarCore

#if os(macOS)
import SweetCookieKit

@Suite(.serialized)
struct BrowserDetectionTests {
    private func detection(
        homeDirectory: String,
        installedBrowsers: Set<Browser>) -> BrowserDetection
    {
        let installedAppPaths = Set(installedBrowsers.map { "/Applications/\($0.appBundleName).app" })
        return BrowserDetection(
            homeDirectory: homeDirectory,
            cacheTTL: 0,
            now: Date.init,
            fileExists: { path in
                if path.hasSuffix(".app") {
                    return installedAppPaths.contains(path)
                }
                return FileManager.default.fileExists(atPath: path)
            },
            directoryContents: { path in
                try? FileManager.default.contentsOfDirectory(atPath: path)
            },
            applicationURLs: { [] },
            profileAccessIssue: { _ in nil })
    }

    @Test
    func `Claude desktop discovers a root cookie store without browser profile directories`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("Library/Application Support/Claude")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let detection = self.detection(homeDirectory: home.path, installedBrowsers: [.claudeDesktop])
        #expect(!detection.isCookieSourceAvailable(.claudeDesktop))
        try Data().write(to: root.appendingPathComponent("Cookies"))
        #expect(detection.isCookieSourceAvailable(.claudeDesktop))
        #expect(detection.hasUsableProfileData(.claudeDesktop))
    }

    @Test
    func `Brave Origin imports only from its own installed profile`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let profile = home.appendingPathComponent("Library/Application Support/BraveSoftware/Brave-Origin/Default")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        let detection = self.detection(homeDirectory: home.path, installedBrowsers: [.braveOrigin])
        #expect(!detection.isCookieSourceAvailable(.braveOrigin))
        try Data().write(to: profile.appendingPathComponent("Cookies"))
        #expect(detection.isCookieSourceAvailable(.braveOrigin))
        #expect(!detection.isCookieSourceAvailable(.brave))
        #expect(Browser.defaultImportOrder.browsersWithProfileData(using: detection) == [.braveOrigin])
        #expect(ChromiumLocalStorageDiscovery.defaultBrowsers.contains(.braveOrigin))
    }

    private static func labelIDs(for browser: Browser) -> [String] {
        browser.safeStorageLabels.map { self.labelID(service: $0.service, account: $0.account) }
    }

    private static func labelID(service: String, account: String?) -> String {
        "\(service)|\(account ?? "")"
    }

    @Test(.disabled(
        if: ProcessInfo.processInfo.environment[BrowserCookieAccessGate.allowTestCookieAccessEnvironmentKey] == "1",
        "Default-home cookie access is explicitly enabled for this test run."))
    func `default home detection is suppressed before profile probes`() throws {
        let probeCount = OSAllocatedUnfairLock(initialState: 0)
        let defaultHome = try #require(BrowserCookieClient.defaultHomeDirectories().first)
        let detection = BrowserDetection(
            homeDirectory: defaultHome.path,
            cacheTTL: 0,
            fileExists: { _ in
                probeCount.withLock { $0 += 1 }
                return false
            },
            directoryContents: { _ in
                probeCount.withLock { $0 += 1 }
                return nil
            })

        _ = detection.isCookieSourceAvailable(.chrome)
        #expect(probeCount.withLock { $0 } == 0)
    }

    @Test(.disabled(
        if: ProcessInfo.processInfo.environment[BrowserCookieAccessGate.allowTestCookieAccessEnvironmentKey] == "1",
        "Default-home cookie access is explicitly enabled for this test run."))
    func `default client reports structured suppression before store discovery`() {
        let client = BrowserCookieClient()

        #expect(throws: BrowserCookieStoreAccessSuppressedError.self) {
            _ = try client.codexBarStores(for: .chrome)
        }
        #expect(throws: BrowserCookieStoreAccessSuppressedError.self) {
            _ = try client.codexBarRecords(
                matching: BrowserCookieQuery(domains: ["example.com"]),
                in: .safari)
        }
    }

    @Test
    func `cookie store decision allows production and explicit test opt in`() {
        let defaultHomes = BrowserCookieClient.defaultHomeDirectories()
        let testProcess = "swiftpm-testing-helper"

        #expect(BrowserCookieAccessGate.cookieStoreAccessDecision(
            homeDirectories: defaultHomes,
            processName: testProcess,
            environment: [:]) == .suppressed)
        #expect(BrowserCookieAccessGate.cookieStoreAccessDecision(
            homeDirectories: defaultHomes,
            processName: testProcess,
            environment: [BrowserCookieAccessGate.allowTestCookieAccessEnvironmentKey: "1"]) == .allowed)
        #expect(BrowserCookieAccessGate.cookieStoreAccessDecision(
            homeDirectories: defaultHomes,
            processName: "CodexBar",
            environment: [:]) == .allowed)
    }

    @Test(.disabled(
        if: ProcessInfo.processInfo.environment[BrowserCookieAccessGate.allowTestCookieAccessEnvironmentKey] == "1",
        "Default-home cookie access is explicitly enabled for this test run."))
    func `default safari cookie access is disabled during tests`() {
        #expect(BrowserDetection(cacheTTL: 0).isCookieSourceAvailable(.safari) == false)
    }

    @Test(.disabled(
        if: ProcessInfo.processInfo.environment[BrowserCookieAccessGate.allowTestCookieAccessEnvironmentKey] == "1",
        "Default-home cookie access is explicitly enabled for this test run."))
    func `default cookie candidates exclude safari during tests`() {
        let detection = BrowserDetection(cacheTTL: 0)
        let browsers: [Browser] = [.safari, .chrome, .firefox]
        #expect(browsers.cookieImportCandidates(using: detection).contains(.safari) == false)
    }

    @Test
    func `explicit isolated home keeps safari cookie source available`() {
        let detection = BrowserDetection(homeDirectory: "/tmp/codexbar-browser-detection", cacheTTL: 0)
        #expect(detection.isCookieSourceAvailable(.safari))
    }

    @Test(arguments: [false, true])
    func `profile discovery needs no Keychain permission while record reads stay gated`(
        keychainDisabled: Bool) throws
    {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profile = temp
            .appendingPathComponent("Library/Application Support/Google/Chrome/Default/Network")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: profile.appendingPathComponent("Cookies").path, contents: Data())
        defer { try? FileManager.default.removeItem(at: temp) }

        let client = BrowserCookieClient(configuration: .init(homeDirectories: [temp]))
        let preflights = OSAllocatedUnfairLock(initialState: 0)
        try KeychainAccessGate.withTaskOverrideForTesting(keychainDisabled) {
            try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
                preflights.withLock { $0 += 1 }
                return .interactionRequired
            } operation: {
                try ProviderInteractionContext.$current.withValue(.background) {
                    let stores = try client.codexBarStores(for: .chrome)
                    #expect(stores.count == 1)
                    #expect(preflights.withLock { $0 } == 0)
                    let query = BrowserCookieQuery(domains: ["langdock.com"], domainMatch: .exact)
                    #expect(try client.codexBarRecords(matching: query, in: .chrome).isEmpty)
                    #expect(try client.codexBarRecords(matching: query, in: #require(stores.first)).isEmpty)
                }
            }
        }
    }

    @Test
    func `filter preserves order`() {
        BrowserCookieAccessGate.resetForTesting()

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let firefoxProfile = temp
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("Firefox")
            .appendingPathComponent("Profiles")
            .appendingPathComponent("abc.default-release")
        try? FileManager.default.createDirectory(at: firefoxProfile, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: firefoxProfile.appendingPathComponent("cookies.sqlite").path,
            contents: Data())

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [.firefox])
        let browsers: [Browser] = [.firefox, .safari, .chrome]
        // Chrome is filtered out deterministically because it lacks usable on-disk profile/cookie store data.
        #expect(browsers.cookieImportCandidates(using: detection) == [.firefox, .safari])
    }

    @Test
    func `lazy cookie candidates stop before probing later browsers`() throws {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let chromeCookies = temp
            .appendingPathComponent("Library/Application Support/Google/Chrome/Default/Network/Cookies")
        try FileManager.default.createDirectory(
            at: chromeCookies.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: chromeCookies.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: temp) }

        let edgeProbeCount = OSAllocatedUnfairLock(initialState: 0)
        let detection = BrowserDetection(
            homeDirectory: temp.path,
            cacheTTL: 0,
            fileExists: { path in
                if path == "/Applications/Google Chrome.app" {
                    return true
                }
                if path == "/Applications/Microsoft Edge.app" {
                    edgeProbeCount.withLock { $0 += 1 }
                    return true
                }
                return FileManager.default.fileExists(atPath: path)
            },
            directoryContents: { path in
                try? FileManager.default.contentsOfDirectory(atPath: path)
            })
        var preflightCount = 0

        let firstCandidate = KeychainAccessGate.withTaskOverrideForTesting(false) {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
                preflightCount += 1
                return .allowed
            } operation: {
                ProviderInteractionContext.$current.withValue(.background) {
                    Array([Browser.chrome, .edge]
                        .lazyCookieImportCandidates(using: detection)
                        .prefix(1))
                }
            }
        }

        #expect(firstCandidate == [.chrome])
        #expect(preflightCount == 1)
        #expect(edgeProbeCount.withLock { $0 } == 0)
    }

    @Test
    func `chrome requires profile data`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [.chrome])
        #expect(detection.isCookieSourceAvailable(.chrome) == false)

        let profile = temp
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("Google")
            .appendingPathComponent("Chrome")
            .appendingPathComponent("Default")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        let cookiesDir = profile.appendingPathComponent("Network")
        try FileManager.default.createDirectory(at: cookiesDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cookiesDir.appendingPathComponent("Cookies").path, contents: Data())

        #expect(detection.isCookieSourceAvailable(.chrome) == true)
    }

    @Test
    func `Vivaldi uses its Chromium profile and Safe Storage metadata`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profile = temp
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("Vivaldi")
            .appendingPathComponent("Default")
            .appendingPathComponent("Network")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: profile.appendingPathComponent("Cookies").path, contents: Data())
        defer { try? FileManager.default.removeItem(at: temp) }

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [.vivaldi])

        #expect(Browser.vivaldi.chromiumProfileRelativePath == "Vivaldi")
        #expect(Self.labelIDs(for: .vivaldi).contains("Vivaldi Safe Storage|Vivaldi"))
        #expect(Browser.defaultImportOrder.contains(.vivaldi))
        #expect(detection.isCookieSourceAvailable(.vivaldi))
    }

    @Test
    func `process filters chromium candidates despite false global keychain override`() throws {
        guard ProcessInfo.processInfo.environment["CODEXBAR_ALLOW_TEST_KEYCHAIN_ACCESS"] != "1" else { return }

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let profile = temp
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("Google")
            .appendingPathComponent("Chrome")
            .appendingPathComponent("Default")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        let cookiesDir = profile.appendingPathComponent("Network")
        try FileManager.default.createDirectory(at: cookiesDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cookiesDir.appendingPathComponent("Cookies").path, contents: Data())

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [.chrome])
        let browsers: [Browser] = [.chrome, .safari]
        let candidates = KeychainAccessGate.withStoredOverrideForTesting(false) {
            browsers.cookieImportCandidates(using: detection)
        }
        #expect(candidates == [.safari])
    }

    @Test
    func `interaction metadata does not create a denial cooldown`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        let start = Date(timeIntervalSince1970: 1000)
        var preflightCount = 0

        KeychainAccessGate.withTaskOverrideForTesting(false) {
            ProviderInteractionContext.$current.withValue(.userInitiated) {
                KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
                    preflightCount += 1
                    return .interactionRequired
                } operation: {
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome, now: start) == false)
                }

                KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
                    preflightCount += 1
                    return .allowed
                } operation: {
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome, now: start.addingTimeInterval(60)) == true)
                    #expect(BrowserCookieAccessGate.shouldAttempt(.dia, now: start.addingTimeInterval(60)) == true)
                    #expect(
                        BrowserCookieAccessGate.shouldAttempt(
                            .chrome,
                            now: start.addingTimeInterval((60 * 60 * 6) + 1)) == true)
                }
            }
        }

        #expect(preflightCount == 4)
    }

    @Test
    func `background chromium refresh proceeds when the no-UI preflight already grants access`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        var preflightCount = 0

        KeychainAccessGate.withTaskOverrideForTesting(false) {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
                preflightCount += 1
                return .allowed
            } operation: {
                ProviderInteractionContext.$current.withValue(.background) {
                    // An already-authorized Safe Storage ACL lets a scheduled refresh read cookies
                    // without any prompt, so the gate now consults the strictly no-UI preflight instead
                    // of skipping outright.
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome) == true)
                    #expect(BrowserCookieAccessGate.shouldAttempt(.safari) == true)
                }
            }
        }

        // Only the Keychain-backed browser reaches the preflight; Safari short-circuits before it.
        #expect(preflightCount == 1)
    }

    @Test
    func `background chromium refresh skips when the no-UI preflight requires interaction`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        var preflightCount = 0

        KeychainAccessGate.withTaskOverrideForTesting(false) {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
                preflightCount += 1
                return .interactionRequired
            } operation: {
                ProviderInteractionContext.$current.withValue(.background) {
                    // The no-UI preflight never prompts; when it reports interaction is required the
                    // background refresh still skips, preserving the no-surprise-prompt boundary.
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome) == false)
                    #expect(BrowserCookieAccessGate.shouldAttempt(.safari) == true)
                }
            }
        }

        // The gate must probe the no-UI preflight to learn that interaction is required.
        #expect(preflightCount == 1)
    }

    @Test
    func `recorded browser denial permits background recovery and CLI acknowledged retry`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        let start = Date()
        var preflightCount = 0

        KeychainAccessGate.withTaskOverrideForTesting(false) {
            BrowserCookieAccessGate.recordDenied(for: .arc, now: start)
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
                preflightCount += 1
                return .allowed
            } operation: {
                ProviderInteractionContext.$current.withValue(.background) {
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome, now: start.addingTimeInterval(1)) == true)
                    #expect(BrowserCookieAccessGate.shouldAttempt(.edge, now: start.addingTimeInterval(1)) == true)
                    #expect(BrowserCookieAccessGate.shouldAttempt(.safari, now: start.addingTimeInterval(1)) == true)
                }
                BrowserCookieAccessGate.withExplicitRetry(bypassingCooldown: true) {
                    ProviderInteractionContext.$current.withValue(.userInitiated) {
                        #expect(BrowserCookieAccessGate
                            .shouldAttempt(.chrome, now: start.addingTimeInterval(2)) == true)
                        #expect(BrowserCookieAccessGate.shouldAttempt(.arc, now: start.addingTimeInterval(2)) == true)
                        let read = try? BrowserCookieAccessGate.withRecordReadInteractionPolicy {
                            if BrowserCookieKeychainAccessGate.isUserInteractionDisallowed {
                                throw BrowserCookieError.accessDenied(browser: .arc, details: "Synthetic")
                            }
                            return true
                        }
                        #expect(read == true)
                        BrowserCookieAccessGate.recordAllowed(for: .arc)
                    }
                }
                ProviderInteractionContext.$current.withValue(.userInitiated) {
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome, now: start.addingTimeInterval(3)) == true)
                }
            }
        }

        #expect(preflightCount == 3)
    }

    @Test
    func `denied acknowledged read keeps later reads noninteractive`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        let start = Date()
        BrowserCookieAccessGate.recordDenied(for: .arc, now: start)

        KeychainAccessGate.withTaskOverrideForTesting(false) {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                BrowserCookieAccessGate.withExplicitRetry(bypassingCooldown: true) {
                    ProviderInteractionContext.$current.withValue(.userInitiated) {
                        #expect(BrowserCookieAccessGate.shouldAttempt(.arc, now: start.addingTimeInterval(1)))
                        let read = try? BrowserCookieAccessGate.withRecordReadInteractionPolicy {
                            if BrowserCookieKeychainAccessGate.isUserInteractionDisallowed {
                                throw BrowserCookieError.accessDenied(browser: .arc, details: "Synthetic")
                            }
                            return true
                        }
                        #expect(read == true)

                        BrowserCookieAccessGate.recordDenied(for: .arc, now: start.addingTimeInterval(2))

                        #expect(BrowserCookieAccessGate.shouldAttempt(.arc, now: start.addingTimeInterval(3)))
                        #expect(BrowserCookieAccessGate.shouldAttempt(.edge, now: start.addingTimeInterval(3)))
                        #expect(throws: BrowserCookieError.self) {
                            try BrowserCookieAccessGate.withRecordReadInteractionPolicy {
                                if BrowserCookieKeychainAccessGate.isUserInteractionDisallowed {
                                    throw BrowserCookieError.accessDenied(browser: .arc, details: "Synthetic")
                                }
                                Issue.record("Unexpected second interactive read")
                            }
                        }
                    }
                }
            }
        }
    }

    @Test
    func `chrome keychain preflight queries only chrome labels`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        let chromeLabels = Self.labelIDs(for: .chrome)
        let chromeLabelSet = Set(chromeLabels)
        var queriedLabels: [String] = []

        KeychainAccessGate.withTaskOverrideForTesting(false) {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { service, account in
                let label = Self.labelID(service: service, account: account)
                queriedLabels.append(label)
                return .notFound
            } operation: {
                ProviderInteractionContext.$current.withValue(.userInitiated) {
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome) == true)
                }
            }
        }

        #expect(queriedLabels == chromeLabels)
        #expect(queriedLabels.allSatisfy { chromeLabelSet.contains($0) })
    }

    @Test
    func `dia keychain preflight queries only dia labels`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        let diaLabels = Self.labelIDs(for: .dia)
        let diaLabelSet = Set(diaLabels)
        var queriedLabels: [String] = []

        KeychainAccessGate.withTaskOverrideForTesting(false) {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { service, account in
                let label = Self.labelID(service: service, account: account)
                queriedLabels.append(label)
                return .notFound
            } operation: {
                ProviderInteractionContext.$current.withValue(.userInitiated) {
                    #expect(BrowserCookieAccessGate.shouldAttempt(.dia) == true)
                }
            }
        }

        #expect(queriedLabels == diaLabels)
        #expect(queriedLabels.allSatisfy { diaLabelSet.contains($0) })
    }

    @Test
    func `browser denial suppresses family including manual retries`() throws {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        let start = Date(timeIntervalSince1970: 2000)
        let chromeLabels = Self.labelIDs(for: .chrome)
        let diaLabels = Self.labelIDs(for: .dia)
        let firstChromeLabel = try #require(chromeLabels.first)
        let firstDiaLabel = try #require(diaLabels.first)
        let allowedLabels = Set(chromeLabels + diaLabels)
        var queriedLabels: [String] = []

        KeychainAccessGate.withTaskOverrideForTesting(false) {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { service, account in
                let label = Self.labelID(service: service, account: account)
                queriedLabels.append(label)
                if label == firstChromeLabel {
                    return .allowed
                }
                if label == firstDiaLabel {
                    return .interactionRequired
                }
                return .notFound
            } operation: {
                ProviderInteractionContext.$current.withValue(.userInitiated) {
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome, now: start) == true)
                    #expect(BrowserCookieAccessGate.shouldAttempt(.dia, now: start.addingTimeInterval(1)) == false)
                    BrowserCookieAccessGate.recordDenied(for: .dia, now: start.addingTimeInterval(1))
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome, now: start.addingTimeInterval(60)) == false)
                    #expect(BrowserCookieAccessGate.shouldAttempt(.dia, now: start.addingTimeInterval(60)) == false)
                }
                BrowserCookieAccessGate.withExplicitRetry {
                    ProviderInteractionContext.$current.withValue(.userInitiated) {
                        #expect(BrowserCookieAccessGate
                            .shouldAttempt(.chrome, now: start.addingTimeInterval(61)) == false)
                        #expect(BrowserCookieAccessGate.shouldAttempt(.dia, now: start.addingTimeInterval(61)) == false)
                        #expect(BrowserCookieAccessGate
                            .shouldAttempt(.edge, now: start.addingTimeInterval(61)) == false)
                    }
                }
            }
        }

        #expect(queriedLabels == [firstChromeLabel, firstDiaLabel])
        #expect(queriedLabels.allSatisfy { allowedLabels.contains($0) })
    }

    @Test
    func `dia requires profile data`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [.dia])
        #expect(detection.isCookieSourceAvailable(.dia) == false)

        let profile = temp
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("Dia")
            .appendingPathComponent("User Data")
            .appendingPathComponent("Default")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        let cookiesDir = profile.appendingPathComponent("Network")
        try FileManager.default.createDirectory(at: cookiesDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cookiesDir.appendingPathComponent("Cookies").path, contents: Data())

        #expect(detection.isCookieSourceAvailable(.dia) == true)
    }

    @Test
    func `removed browser with stale cookies is not a candidate`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cookies = temp
            .appendingPathComponent("Library/Application Support/Dia/User Data/Default/Network/Cookies")
        try FileManager.default.createDirectory(
            at: cookies.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cookies.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: temp) }

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [])

        #expect(detection.hasUsableProfileData(.dia))
        #expect(!detection.isCookieSourceAvailable(.dia))
        #expect([Browser.dia].cookieImportCandidates(using: detection).isEmpty)
    }

    @Test
    func `browser uninstall invalidates cookie source immediately`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cookies = temp
            .appendingPathComponent("Library/Application Support/Google/Chrome/Default/Network/Cookies")
        try FileManager.default.createDirectory(
            at: cookies.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cookies.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: temp) }

        let installed = OSAllocatedUnfairLock(initialState: true)
        let detection = BrowserDetection(
            homeDirectory: temp.path,
            cacheTTL: 600,
            now: Date.init,
            fileExists: { path in
                if path == "/Applications/Google Chrome.app" {
                    return installed.withLock { $0 }
                }
                return FileManager.default.fileExists(atPath: path)
            },
            directoryContents: { path in
                try? FileManager.default.contentsOfDirectory(atPath: path)
            },
            // Another host Chrome registration must not survive this test's simulated uninstall.
            applicationURLs: { [] },
            profileAccessIssue: { _ in nil })

        #expect(detection.isCookieSourceAvailable(.chrome))
        installed.withLock { $0 = false }
        #expect(!detection.isCookieSourceAvailable(.chrome))
    }

    @Test(arguments: [true, false])
    func `registered browser outside Applications requires a live registration`(registered: Bool) throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cookies = temp
            .appendingPathComponent("Library/Application Support/Google/Chrome/Default/Network/Cookies")
        try FileManager.default.createDirectory(
            at: cookies.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cookies.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: temp) }

        let appURL = URL(fileURLWithPath: "/Volumes/Tools/Google Chrome.app")
        let detection = BrowserDetection(
            homeDirectory: temp.path,
            cacheTTL: 0,
            now: Date.init,
            fileExists: { path in
                if path.hasSuffix(".app") { return path == appURL.path }
                return FileManager.default.fileExists(atPath: path)
            },
            directoryContents: { path in
                try? FileManager.default.contentsOfDirectory(atPath: path)
            },
            applicationURLs: { registered ? [appURL] : [] },
            profileAccessIssue: { _ in nil })

        #expect(detection.isCookieSourceAvailable(.chrome) == registered)
    }

    @Test
    func `interactive source accepts an installed browser before its cookie store exists`() {
        let home = "/tmp/codexbar-fresh-browser-profile"
        let profileRoot = "\(home)/Library/Application Support/Google/Chrome"
        let applicationPath = "/Applications/Google Chrome.app"
        let freshInstall = BrowserDetection(
            homeDirectory: home,
            cacheTTL: 600,
            now: Date.init,
            fileExists: { $0 == applicationPath },
            directoryContents: { _ in nil },
            applicationURLs: { [] },
            profileAccessIssue: { _ in nil })

        #expect(!freshInstall.isCookieSourceAvailable(.chrome))
        #expect(freshInstall.isInteractiveCookieSourceAvailable(.chrome))

        let inaccessibleProfile = BrowserDetection(
            homeDirectory: home,
            cacheTTL: 600,
            now: Date.init,
            fileExists: { $0 == applicationPath },
            directoryContents: { _ in nil },
            applicationURLs: { [] },
            profileAccessIssue: { _ in .accessDenied })

        #expect(!inaccessibleProfile.isInteractiveCookieSourceAvailable(.chrome))

        let emptyReadableProfile = BrowserDetection(
            homeDirectory: home,
            cacheTTL: 600,
            now: Date.init,
            fileExists: { $0 == applicationPath || $0 == profileRoot },
            directoryContents: { $0 == profileRoot ? [] : nil },
            applicationURLs: { [] },
            profileAccessIssue: { _ in nil })

        #expect(!emptyReadableProfile.isCookieSourceAvailable(.chrome))
        #expect(emptyReadableProfile.isInteractiveCookieSourceAvailable(.chrome))
    }

    @Test
    func `interactive source treats a missing production profile path as fresh`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let detection = BrowserDetection(
            homeDirectory: temp.path,
            cacheTTL: 0,
            fileExists: { path in
                path == "/Applications/Google Chrome.app" || FileManager.default.fileExists(atPath: path)
            },
            directoryContents: { path in
                try? FileManager.default.contentsOfDirectory(atPath: path)
            })

        #expect(detection.isInteractiveCookieSourceAvailable(.chrome))
    }

    @Test
    func `stale registered browser outside Applications is not a candidate`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cookies = temp
            .appendingPathComponent("Library/Application Support/Google/Chrome/Default/Network/Cookies")
        try FileManager.default.createDirectory(
            at: cookies.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cookies.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: temp) }

        let staleAppURL = URL(fileURLWithPath: "/Volumes/Removed/Google Chrome.app")
        let detection = BrowserDetection(
            homeDirectory: temp.path,
            cacheTTL: 0,
            now: Date.init,
            fileExists: { path in
                if path.hasSuffix("/Google Chrome.app") {
                    return false
                }
                return FileManager.default.fileExists(atPath: path)
            },
            directoryContents: { path in
                try? FileManager.default.contentsOfDirectory(atPath: path)
            },
            applicationURLs: { [staleAppURL] },
            profileAccessIssue: { _ in nil })

        #expect(!detection.isCookieSourceAvailable(.chrome))
    }

    @Test
    func `installed browser reports denied profile access`() {
        let home = "/tmp/codexbar-denied-browser-profile"
        let profileRoot = "\(home)/Library/Application Support/Google/Chrome"
        let detection = BrowserDetection(
            homeDirectory: home,
            cacheTTL: 0,
            now: Date.init,
            fileExists: { path in
                path == "/Applications/Google Chrome.app" || path == profileRoot
            },
            directoryContents: { _ in nil },
            applicationURLs: { [] },
            profileAccessIssue: { _ in .accessDenied })

        #expect(detection.cookieSourceProfileAccessIssue(.chrome) == .accessDenied)
        #expect(!detection.isCookieSourceAvailable(.chrome))
        #expect(!detection.isInteractiveCookieSourceAvailable(.chrome))
    }

    @Test
    func `firefox accepts a default release profile`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let profiles = temp
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("Firefox")
            .appendingPathComponent("Profiles")
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [.firefox])
        #expect(detection.isCookieSourceAvailable(.firefox) == false)

        let profile = profiles.appendingPathComponent("abc.default-release")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: profile.appendingPathComponent("cookies.sqlite").path, contents: Data())
        #expect(detection.isCookieSourceAvailable(.firefox) == true)
    }

    @Test
    func `firefox developer edition unlocks the shared Firefox cookie store`() {
        let home = "/tmp/codexbar-firefox-developer-edition"
        let profiles = "\(home)/Library/Application Support/Firefox/Profiles"
        let cookieDB = "\(profiles)/abc.default-release/cookies.sqlite"
        let detection = BrowserDetection(
            homeDirectory: home,
            cacheTTL: 0,
            now: Date.init,
            fileExists: { path in
                path == "/Applications/Firefox Developer Edition.app" ||
                    path == profiles ||
                    path == cookieDB
            },
            directoryContents: { path in
                path == profiles ? ["abc.default-release"] : nil
            },
            applicationURLs: { [] },
            profileAccessIssue: { _ in nil })

        #expect(detection.isCookieSourceAvailable(.firefox))
    }

    @Test
    func `firefox developer edition default profile provides a cookie store`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        // Firefox Developer Edition creates its default profile as `<salt>.dev-edition-default`.
        let profile = temp
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("Firefox")
            .appendingPathComponent("Profiles")
            .appendingPathComponent("abc.dev-edition-default")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: profile.appendingPathComponent("cookies.sqlite").path, contents: Data())

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [.firefoxDeveloperEdition])
        #expect(detection.isCookieSourceAvailable(.firefoxDeveloperEdition) == true)
        #expect(detection.hasUsableProfileData(.firefoxDeveloperEdition) == true)
    }

    @Test
    func `zen accepts uppercase default profile dir`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let profiles = temp
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("zen")
            .appendingPathComponent("Profiles")
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [.zen])
        #expect(detection.isCookieSourceAvailable(.zen) == false)

        let profile = profiles.appendingPathComponent("abc.Default (release)")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: profile.appendingPathComponent("cookies.sqlite").path, contents: Data())
        #expect(detection.isCookieSourceAvailable(.zen) == true)
    }

    @Test(arguments: [
        // Beta ships as Firefox.app, so release Firefox also passes detection.
        (browser: Browser.firefoxBeta, profile: "abc.default-beta", channel: Browser.firefoxBeta),
        (
            browser: Browser.firefoxDeveloperEdition,
            profile: "abc.dev-edition-default",
            channel: Browser.firefoxDeveloperEdition),
        (browser: Browser.firefoxNightly, profile: "abc.default-nightly", channel: Browser.firefoxNightly),
    ])
    func `channel only install stays reachable through shipped provider orders`(
        browser: Browser,
        profile: String,
        channel: Browser) throws
    {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let profileDir = temp
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("Firefox")
            .appendingPathComponent("Profiles")
            .appendingPathComponent(profile)
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: profileDir.appendingPathComponent("cookies.sqlite").path,
            contents: Data())

        let detection = self.detection(homeDirectory: temp.path, installedBrowsers: [browser])
        let orders = ProviderDefaults.metadata.values.compactMap(\.browserCookieOrder)
            .filter { $0.contains(.firefox) }
        for order in orders {
            #expect(order.cookieImportCandidates(using: detection).contains(channel))
        }
    }
}

extension BrowserDetectionTests {
    @Test
    func `Safari needs a real cookie store and may have only a WebKit profile`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profile = home.appendingPathComponent("Library/WebKit/WebsiteDataStore/Personal/Cookies")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let detection = BrowserDetection(homeDirectory: home.path, cacheTTL: 0)
        #expect(!detection.hasInstalledCookieStore(.safari))
        try Data().write(to: profile.appendingPathComponent("Cookies.binarycookies"))
        #expect(detection.hasInstalledCookieStore(.safari))
    }

    @Test(arguments: [Browser.firefox, .zen])
    func `Gecko requires a visible profile with a cookie store regardless of its name`(browser: Browser) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = try #require(browser.geckoProfilesFolder)
        let profiles = home.appendingPathComponent("Library/Application Support/\(folder)/Profiles")
        let detection = BrowserDetection(homeDirectory: home.path, cacheTTL: 0, fileExists: { path in
            path == "/Applications/\(browser.appBundleName).app" || FileManager.default.fileExists(atPath: path)
        })
        let hidden = profiles.appendingPathComponent(".hidden.default")
        let work = profiles.appendingPathComponent("xyz.work")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try Data().write(to: hidden.appendingPathComponent("cookies.sqlite"))
        #expect(!detection.hasUsableProfileData(browser))
        #expect(!detection.isCookieSourceAvailable(browser))

        var archived = profiles.appendingPathComponent("archive.default")
        try FileManager.default.moveItem(at: hidden, to: archived)
        var flags = URLResourceValues()
        flags.isHidden = true
        try archived.setResourceValues(flags)
        #expect(!detection.isCookieSourceAvailable(browser))

        try Data().write(to: work.appendingPathComponent("cookies.sqlite"))
        #expect(detection.hasUsableProfileData(browser))
        #expect(detection.isCookieSourceAvailable(browser))
    }
}

extension BrowserDetectionTests {
    @Test
    func `one import pass asks LaunchServices once and the next pass asks again`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cookies = home
            .appendingPathComponent("Library/Application Support/Firefox/Profiles/a.default/cookies.sqlite")
        try FileManager.default.createDirectory(
            at: cookies.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: cookies)
        defer { try? FileManager.default.removeItem(at: home) }

        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1000))
        let registered = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let queries = OSAllocatedUnfairLock(initialState: 0)
        let appURL = URL(fileURLWithPath: "/Volumes/Tools/Firefox.app")
        let detection = BrowserDetection(
            homeDirectory: home.path,
            cacheTTL: 600,
            now: { clock.withLock { $0 } },
            fileExists: { path in
                path.hasSuffix(".app") ? path == appURL.path : FileManager.default.fileExists(atPath: path)
            },
            directoryContents: { try? FileManager.default.contentsOfDirectory(atPath: $0) },
            applicationURLs: {
                queries.withLock { $0 += 1 }
                return registered.withLock { $0 }
            },
            profileAccessIssue: { _ in nil })
        let browsers = Browser.defaultImportOrder.filter { $0 != .safari }

        KeychainAccessGate.withTaskOverrideForTesting(false) {
            #expect(browsers.count > 10)
            #expect(browsers.cookieImportCandidates(using: detection).isEmpty)
            #expect(queries.withLock { $0 } == 1)

            registered.withLock { $0 = [appURL] }
            clock.withLock { $0 += 60 }
            #expect(browsers.cookieImportCandidates(using: detection).contains(.firefox))
            #expect(queries.withLock { $0 } == 2)
        }
    }
}

#else

struct BrowserDetectionTests {
    @Test
    func `non mac OS returns no browsers`() {
        #expect(BrowserDetection(cacheTTL: 0).isCookieSourceAvailable(Browser()) == false)
    }

    @Test
    func `non mac OS filter returns empty`() {
        let detection = BrowserDetection(cacheTTL: 0)
        let browsers = [Browser(), Browser()]
        #expect(browsers.cookieImportCandidates(using: detection).isEmpty == true)
    }
}
#endif
