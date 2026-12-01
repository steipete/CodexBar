import Foundation
import Testing
@testable import CodexBarCore

#if os(macOS)
import SweetCookieKit

struct StepFunCookieImporterTests {
    @Test
    func `extracts only applicable Oasis-Token cookies`() {
        let sources = [
            Self.source(
                label: "Chrome",
                records: [
                    Self.cookie(name: "Oasis-Token", value: "access...refresh"),
                    Self.cookie(name: "Oasis-Token", value: "wrong-host", domain: "example.com"),
                    Self.cookie(name: "Oasis-Token", value: "wrong-path", path: "/admin"),
                    Self.cookie(name: "unrelated", value: "ignored"),
                ]),
        ]

        let sessions = StepFunCookieImporter.sessionInfos(from: sources)

        #expect(sessions.count == 1)
        #expect(sessions.first?.token == "access...refresh")
        #expect(sessions.first?.sourceLabel == "Chrome")
    }

    @Test
    func `ignores empty Oasis-Token cookies`() {
        let sources = [Self.source(label: "Safari", records: [Self.cookie(name: "Oasis-Token", value: "  ")])]
        #expect(StepFunCookieImporter.sessionInfos(from: sources).isEmpty)
    }

    @Test
    func `cookie query targets the StepFun host and excludes expired cookies`() {
        let query = StepFunCookieImporter.cookieQuery(referenceDate: Date(timeIntervalSince1970: 1_800_000_000))

        #expect(query.domains == ["platform.stepfun.com"])
        #expect(query.domainMatch == .exact)
        #expect(query.includeExpired == false)
        #expect(query.referenceDate == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test
    func `international cookie query and extraction target platform stepfun ai`() {
        let query = StepFunCookieImporter.cookieQuery(region: .international)
        let sources = [Self.source(
            label: "Chrome",
            records: [
                Self.cookie(name: "Oasis-Token", value: "international-token", domain: ".platform.stepfun.ai"),
                Self.cookie(name: "Oasis-Token", value: "china-token", domain: "platform.stepfun.com"),
            ])]

        #expect(query.domains == ["platform.stepfun.ai"])
        #expect(StepFunCookieImporter.sessionInfos(from: sources, region: .international).map(\.token) ==
            ["international-token"])
    }

    @Test
    func `accepts an Oasis-Token scoped to the exact API path`() {
        let path = "/api/step.openapi.devcenter.Dashboard/QueryStepPlanRateLimit"
        let sources = [Self.source(
            label: "Chrome",
            records: [Self.cookie(name: "Oasis-Token", value: "token", path: path)])]

        #expect(StepFunCookieImporter.sessionInfos(from: sources).first?.token == "token")
    }

    @Test
    func `session candidates use the shared browser traversal and query`() throws {
        BrowserCookieAccessGate.resetForTesting()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let profile = temp
            .appendingPathComponent("Library/Application Support/Firefox/Profiles/abc.default-release")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: profile.appendingPathComponent("cookies.sqlite").path,
            contents: Data())
        let detection = BrowserDetection(
            homeDirectory: temp.path,
            cacheTTL: 0,
            fileExists: { path in
                path == "/Applications/Firefox.app" || FileManager.default.fileExists(atPath: path)
            })
        let source = Self.source(
            label: "Firefox",
            records: [Self.cookie(name: "Oasis-Token", value: "access...refresh")])

        let sessions = try BrowserCookieAccessGate.withShouldAttemptOverrideForTesting(true) {
            try StepFunCookieImporter.sessionCandidates(browserDetection: detection, loadRecords: { browser, query, _ in
                #expect(browser == .safari || browser == .firefox)
                #expect(query.domains == ["platform.stepfun.com"])
                #expect(query.domainMatch == .exact)
                return [source]
            })
        }

        #expect(sessions.first(where: { _ in true })?.token == "access...refresh")
    }

    private static func source(label: String, records: [BrowserCookieRecord]) -> BrowserCookieStoreRecords {
        BrowserCookieStoreRecords(
            store: BrowserCookieStore(
                browser: .chrome,
                profile: BrowserProfile(id: label, name: label),
                kind: .primary,
                label: label,
                databaseURL: nil),
            records: records)
    }

    private static func cookie(
        name: String,
        value: String,
        domain: String = "platform.stepfun.com",
        path: String = "/") -> BrowserCookieRecord
    {
        BrowserCookieRecord(
            domain: domain,
            name: name,
            path: path,
            value: value,
            expires: nil,
            isSecure: true,
            isHTTPOnly: true)
    }
}
#endif
