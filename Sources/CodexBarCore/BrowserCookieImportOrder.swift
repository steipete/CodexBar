import Foundation
#if os(macOS)
import SweetCookieKit
#else
public struct Browser: Sendable, Hashable {
    public init() {}
}

#endif

public typealias BrowserCookieImportOrder = [Browser]

package struct BrowserCookieSelection: Sendable {
    @TaskLocal package static var current: BrowserCookieSelection?
    let provider: UsageProvider
    let browserID: String

    package var displayName: String {
        #if os(macOS)
        Browser(rawValue: self.browserID)?.displayName ?? UsageFormatter.localized("Unavailable")
        #else
        self.browserID
        #endif
    }

    func namingBrowser(in outcome: ProviderFetchOutcome) -> ProviderFetchOutcome {
        guard case let .failure(error) = outcome.result, !(error is CancellationError),
              outcome.attempts.last?.kind == .web else { return outcome }
        let prefix = "\(UsageFormatter.localized("Browser")): \(self.displayName). "
        if let classified = error as? ProviderFetchClassifiedError {
            guard classified.isAuthenticationFailure else { return outcome }
            return .init(result: .failure(ProviderFetchClassifiedError(
                kind: classified.kind,
                message: prefix + classified.message,
                retryAfterSeconds: classified.retryAfterSeconds)), attempts: outcome.attempts)
        }
        return .init(
            result: .failure(BrowserError(message: prefix + error.localizedDescription, underlying: error)),
            attempts: outcome.attempts)
    }

    private struct BrowserError: LocalizedError, ProviderAuthenticationFailure {
        let message: String
        let underlying: any Error
        var errorDescription: String? {
            self.message
        }

        var isAuthenticationFailure: Bool {
            (self.underlying as? any ProviderAuthenticationFailure)?.isAuthenticationFailure == true
        }
    }
}

extension ProviderDescriptor {
    package var automaticCookieBrowsers: BrowserCookieImportOrder {
        #if os(macOS)
        guard self.settingsSection.selectedProfileBrowsers == nil,
              let order = self.metadata.browserCookieOrder, order == Browser.defaultImportOrder else { return [] }
        // Provider-specific by design: independent session stores can restore another account after import fails.
        guard ![UsageProvider.augment, .cursor, .factory].contains(self.id) else { return [] }
        // Provider-specific by design: this importer probes Chrome separately before traversing other browsers.
        guard self.id != .ollama else { return [] }
        return order
        #else
        []
        #endif
    }

    package func automaticCookieBrowser(id: String?, source: ProviderCookieSource?) -> BrowserCookieSelection? {
        guard let id, source == .auto, !self.automaticCookieBrowsers.isEmpty else { return nil }
        return BrowserCookieSelection(provider: self.id, browserID: id)
    }
}

extension [Browser] {
    package func restrictedToBrowser(_ selection: BrowserCookieSelection?) -> [Browser] {
        #if os(macOS)
        if let selection { return self.filter { $0.rawValue == selection.browserID } }
        #endif
        return self
    }

    /// Filters a browser list to sources worth attempting for cookie imports.
    ///
    /// This is intentionally stricter than "app installed": it aims to avoid unnecessary Keychain prompts.
    public func cookieImportCandidates(using detection: BrowserDetection) -> [Browser] {
        Array(self.lazyCookieImportCandidates(using: detection))
    }

    /// Lazily filters browser sources so callers can stop after the first successful cookie import.
    func lazyCookieImportCandidates(using detection: BrowserDetection) -> some Sequence<Browser> {
        self.restrictedToBrowser(BrowserCookieSelection.current).lazy.filter { browser in
            if KeychainAccessGate.isDisabled, browser.usesKeychainForCookieDecryption {
                #if os(macOS)
                if KeychainAccessGate.isExplicitlyDisabled {
                    BrowserCookieAccessGate.recordAccessFailure(for: browser)
                }
                #endif
                return false
            }
            let available = detection.isCookieSourceAvailable(browser)
            #if os(macOS)
            if !available, detection.cookieSourceProfileAccessIssue(browser) == .accessDenied {
                BrowserCookieAccessGate.recordAccessFailure(for: browser, profileDenied: true)
            }
            #endif
            return available && BrowserCookieAccessGate.shouldAttempt(browser)
        }
    }

    /// Filters a browser list to sources with usable profile data on disk.
    public func browsersWithProfileData(using detection: BrowserDetection) -> [Browser] {
        self.filter { detection.hasUsableProfileData($0) }
    }
}

#if os(macOS)
extension Browser {
    var usesKeychainForCookieDecryption: Bool {
        self != .safari && !self.usesGeckoProfileStore
    }
}
#else
extension Browser {
    var usesKeychainForCookieDecryption: Bool {
        false
    }
}
#endif
