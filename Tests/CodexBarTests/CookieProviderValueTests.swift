import Foundation
import Testing
@testable import CodexBarCore

struct CookieProviderValueTests {
    @Test
    func `shared header payloads retain separate provider keys and discard origin metadata`() throws {
        let factory = ProviderSettingsSnapshot.make(factory: .init(cookieSource: .off, manualCookieHeader: "factory"))
        #expect(factory.factory?.manualCookieHeader == "factory")
        #expect(factory.factory?.cookieSource == .off)
        #expect(factory.abacus == nil)
        #expect(!AbacusProviderDescriptor.descriptor.settingsSection.canRead(from: factory))

        let registration = FactoryProviderDescriptor.descriptor.settingsSection
        let contribution = try #require(registration.cookieContribution?(.init(
            cookieSource: .manual,
            manualCookieHeader: "fixture",
            manualCookieOrigin: "https://synthetic.invalid")))
        let restored = ProviderSettingsSnapshot(contributions: [contribution])
        #expect(restored.factory?.cookieSource == .manual)
        #expect(restored.factory?.manualCookieHeader == "fixture")
        #expect(restored.factory?.manualCookieOrigin == nil)
    }

    #if os(macOS)
    @Test
    func `shared imported sessions preserve cookie order duplicate names and empty values`() throws {
        let cookies = try ["first", "", "last"].map { value in
            try #require(HTTPCookie(properties: [
                .domain: "synthetic.invalid", .path: "/", .name: "session", .value: value,
            ]))
        }
        let session = FactoryCookieImporter.SessionInfo(cookies: cookies, sourceLabel: "Synthetic browser")
        #expect(ObjectIdentifier(FactoryCookieImporter.SessionInfo.self)
            != ObjectIdentifier(CursorCookieImporter.SessionInfo.self))
        #expect(session.cookieHeader == "session=first; session=; session=last")
        #expect(session.cookies == cookies)
        #expect(session.sourceLabel == "Synthetic browser")
    }
    #endif
}
