import Foundation
import Testing
@testable import CodexBarCore
#if os(macOS)
import SweetCookieKit
#endif

@Suite(.serialized)
struct OllamaUsageFetcherTests {
    @Test
    func `session authentication errors point to current recovery page`() {
        #expect(OllamaUsageError.notLoggedIn.errorDescription?.contains("https://ollama.com/signin") == true)
        #expect(OllamaUsageError.invalidCredentials.errorDescription?.contains("https://ollama.com/signin") == true)
        #expect(OllamaUsageError.noSessionCookie.errorDescription?.contains("https://ollama.com/signin") == true)
    }

    @Test
    func `attaches cookie for ollama hosts`() {
        #expect(OllamaUsageFetcher.shouldAttachCookie(to: URL(string: "https://ollama.com/settings")))
        #expect(OllamaUsageFetcher.shouldAttachCookie(to: URL(string: "https://www.ollama.com")))
        #expect(OllamaUsageFetcher.shouldAttachCookie(to: URL(string: "https://app.ollama.com/path")))
    }

    @Test
    func `rejects non ollama hosts`() {
        #expect(!OllamaUsageFetcher.shouldAttachCookie(to: URL(string: "https://example.com")))
        #expect(!OllamaUsageFetcher.shouldAttachCookie(to: URL(string: "https://ollama.com.evil.com")))
        #expect(!OllamaUsageFetcher.shouldAttachCookie(to: nil))
    }

    @Test
    func `rejects non https ollama urls`() {
        #expect(!OllamaUsageFetcher.shouldAttachCookie(to: URL(string: "http://ollama.com/settings")))
        #expect(!OllamaUsageFetcher.shouldAttachCookie(to: URL(string: "http://www.ollama.com")))
        #expect(!OllamaUsageFetcher.shouldAttachCookie(to: URL(string: "http://app.ollama.com/path")))
    }

    @Test
    func `recognizes current ollama sign in redirects`() {
        #expect(OllamaUsageFetcher.isSignInRedirect(URL(string: "https://ollama.com/signin")))
        #expect(OllamaUsageFetcher.isSignInRedirect(URL(
            string: "https://api.workos.com/user_management/authorize?client_id=test")))
        #expect(OllamaUsageFetcher.isSignInRedirect(URL(
            string: "https://auth.workos.com/user_management/authorize?client_id=test")))
        // The real unauthenticated chain lands on the WorkOS-hosted Ollama sign-in
        // page on the `signin.ollama.com` subdomain (verified live); that terminal
        // landing must also classify as a sign-in redirect.
        #expect(OllamaUsageFetcher.isSignInRedirect(URL(
            string: "https://signin.ollama.com/?client_id=test&authorization_session_id=x")))
        #expect(!OllamaUsageFetcher.isSignInRedirect(URL(string: "https://ollama.com/settings")))
        #expect(!OllamaUsageFetcher.isSignInRedirect(URL(string: "https://api.workos.com/other")))
        #expect(!OllamaUsageFetcher.isSignInRedirect(URL(string: "http://ollama.com/signin")))
        #expect(!OllamaUsageFetcher.isSignInRedirect(URL(
            string: "http://auth.workos.com/user_management/authorize?client_id=test")))
        #expect(!OllamaUsageFetcher.isSignInRedirect(URL(
            string: "https://example.com/user_management/authorize?client_id=test")))
    }

    @Test(arguments: [nil, "", "   ", "\n\t"] as [String?])
    func `empty manual cookie explains how to configure a header or automatic cookies`(header: String?) {
        do {
            _ = try OllamaUsageFetcher.resolveManualCookieHeader(
                override: header,
                manualCookieMode: true)
            Issue.record("Expected empty manual cookie error")
        } catch {
            #expect(error.localizedDescription.contains("Manual"))
            #expect(error.localizedDescription.contains("Auto"))
            #expect(error.localizedDescription.contains("https://ollama.com/settings"))
            #expect(error.localizedDescription != OllamaUsageError.noSessionCookie.localizedDescription)
        }
    }

    @Test
    func `auto mode without header does not force manual error`() throws {
        let resolved = try OllamaUsageFetcher.resolveManualCookieHeader(
            override: nil,
            manualCookieMode: false)
        #expect(resolved == nil)
    }

    @Test
    func `manual mode without recognized session cookie throws no session cookie`() {
        do {
            _ = try OllamaUsageFetcher.resolveManualCookieHeader(
                override: "analytics_session_id=noise; theme=dark",
                manualCookieMode: true)
            Issue.record("Expected OllamaUsageError.noSessionCookie")
        } catch OllamaUsageError.noSessionCookie {
            // expected
        } catch {
            Issue.record("Expected OllamaUsageError.noSessionCookie, got \(error)")
        }
    }

    @Test
    func `manual mode with recognized session cookie accepts header`() throws {
        let resolved = try OllamaUsageFetcher.resolveManualCookieHeader(
            override: "next-auth.session-token.0=abc; theme=dark",
            manualCookieMode: true)
        #expect(resolved?.contains("next-auth.session-token.0=abc") == true)
    }

    @Test
    func `manual mode accepts secure session cookie header`() throws {
        let resolved = try OllamaUsageFetcher.resolveManualCookieHeader(
            override: "__Secure-session=abc; theme=dark",
            manualCookieMode: true)
        #expect(resolved?.contains("__Secure-session=abc") == true)
    }

    @Test
    func `raw ollama token account becomes a secure session cookie`() throws {
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Primary",
            token: "account-token",
            addedAt: 0,
            lastUsed: nil)
        let settings = ProviderCookieSettingsResolver.resolve(
            provider: .ollama,
            configuredSource: .auto,
            configuredHeader: nil,
            selectedAccount: account)

        #expect(settings.cookieSource == .manual)
        #expect(settings.manualCookieHeader == "__Secure-session=account-token")
        let resolved = try OllamaUsageFetcher.resolveManualCookieHeader(
            override: settings.manualCookieHeader,
            manualCookieMode: true)
        #expect(resolved == "__Secure-session=account-token")
    }

    @Test
    func `padded ollama token account becomes a secure session cookie`() throws {
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Primary",
            token: " \n opaque-session== \t",
            addedAt: 0,
            lastUsed: nil)
        let settings = ProviderCookieSettingsResolver.resolve(
            provider: .ollama,
            configuredSource: .auto,
            configuredHeader: nil,
            selectedAccount: account)

        #expect(settings.manualCookieHeader == "__Secure-session=opaque-session==")
        let resolved = try OllamaUsageFetcher.resolveManualCookieHeader(
            override: settings.manualCookieHeader,
            manualCookieMode: true)
        #expect(resolved == "__Secure-session=opaque-session==")
    }

    @Test
    func `empty ollama token account does not synthesize a session cookie`() {
        let header = normalizedOllamaTokenAccountHeader(
            " \n\t ")

        #expect(header.isEmpty)
    }

    @Test
    func `ollama token account preserves unrecognized multi cookie header`() {
        let header = "theme=dark; locale=en"
        let normalized = normalizedOllamaTokenAccountHeader(
            header)

        #expect(normalized == header)
    }

    @Test
    func `ollama token account normalizes explicit cookie header`() throws {
        let header = "Cookie: __Secure-session=opaque-session=="
        let normalized = normalizedOllamaTokenAccountHeader(
            header)

        #expect(normalized == "__Secure-session=opaque-session==")
        let resolved = try OllamaUsageFetcher.resolveManualCookieHeader(
            override: normalized,
            manualCookieMode: true)
        #expect(resolved == "__Secure-session=opaque-session==")
    }

    @Test(arguments: ["opaque-cookie:value", "prefixCOOKIE:value"])
    func `cookie marker inside ollama session value is not treated as a header`(token: String) {
        let normalized = TokenAccountSupportCatalog.normalizedCookieHeader(
            for: .ollama,
            token: token)

        #expect(normalized == "__Secure-session=\(token)")
    }

    @Test
    func `lowercase secure session cookie name is canonicalized`() {
        let normalized = TokenAccountSupportCatalog.normalizedCookieHeader(
            for: .ollama,
            token: "__secure-session=abc")

        #expect(normalized == "__Secure-session=abc")
    }

    @Test
    func `unknown single cookie shape is treated as an opaque session value`() {
        let normalized = TokenAccountSupportCatalog.normalizedCookieHeader(
            for: .ollama,
            token: "foo=bar")

        #expect(normalized == "__Secure-session=foo=bar")
    }

    @Test
    func `embedded cookie marker in session value is preserved as value data`() {
        let token = "my-cookie:session=abc"
        let normalized = TokenAccountSupportCatalog.normalizedCookieHeader(
            for: .ollama,
            token: token)

        let expected = "__Secure-session=\(token)"
        #expect(normalized == expected)
        let resolved = try? OllamaUsageFetcher.resolveManualCookieHeader(
            override: normalized,
            manualCookieMode: true)
        #expect(resolved == expected)
    }

    @Test(arguments: ["abc123", "opaque-session=="])
    func `cookie prefixed bare value becomes a secure session cookie`(value: String) throws {
        let normalized = TokenAccountSupportCatalog.normalizedCookieHeader(
            for: .ollama,
            token: "Cookie: \(value)")
        let expected = "__Secure-session=\(value)"

        #expect(normalized == expected)
        #expect(try OllamaUsageFetcher.resolveManualCookieHeader(
            override: normalized,
            manualCookieMode: true) == expected)
    }

    @Test(arguments: [
        "curl https://ollama.com -H 'Cookie: __Secure-session=abc'",
        "curl https://ollama.com -H Cookie:__Secure-session=abc",
        "curl https://ollama.com --cookie '__Secure-session=abc'",
        "curl https://ollama.com -b'__Secure-session=abc'",
    ])
    func `ollama token account retains supported curl cookie forms`(token: String) throws {
        let normalized = TokenAccountSupportCatalog.normalizedCookieHeader(
            for: .ollama,
            token: token)

        #expect(normalized == "__Secure-session=abc")
        #expect(try OllamaUsageFetcher.resolveManualCookieHeader(
            override: normalized,
            manualCookieMode: true) == "__Secure-session=abc")
    }

    @Test
    func `mixed ollama header canonicalizes default cookie regardless of order`() {
        let normalized = TokenAccountSupportCatalog.normalizedCookieHeader(
            for: .ollama,
            token: "wos-session=old; __secure-session=current")

        #expect(normalized == "wos-session=old; __Secure-session=current")
    }

    @Test
    func `ollama token account rejects multiline opaque values`() {
        let normalized = TokenAccountSupportCatalog.normalizedCookieHeader(
            for: .ollama,
            token: "abc\r\nX-Test: injected")

        #expect(normalized.isEmpty)
    }

    @Test
    func `ollama token account preserves secure session cookie header`() {
        let header = "__Secure-session=opaque-session=="
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Primary",
            token: header,
            addedAt: 0,
            lastUsed: nil)
        let settings = ProviderCookieSettingsResolver.resolve(
            provider: .ollama,
            configuredSource: .auto,
            configuredHeader: nil,
            selectedAccount: account)

        #expect(settings.manualCookieHeader == header)
    }

    @Test
    func `ollama token account preserves another recognized cookie header`() throws {
        let header = "wos-session=account-token"
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Primary",
            token: header,
            addedAt: 0,
            lastUsed: nil)
        let settings = ProviderCookieSettingsResolver.resolve(
            provider: .ollama,
            configuredSource: .auto,
            configuredHeader: nil,
            selectedAccount: account)

        #expect(settings.manualCookieHeader == header)
        let resolved = try OllamaUsageFetcher.resolveManualCookieHeader(
            override: settings.manualCookieHeader,
            manualCookieMode: true)
        #expect(resolved == header)
    }

    @Test
    func `manual mode accepts workos session cookie header`() throws {
        let resolved = try OllamaUsageFetcher.resolveManualCookieHeader(
            override: "wos-session=abc; theme=dark",
            manualCookieMode: true)
        #expect(resolved?.contains("wos-session=abc") == true)
    }

    @Test(arguments: [
        "Cookie: aid=aux; wos-session=abc; theme=dark",
        "curl https://ollama.com/settings -H 'Cookie: aid=aux; wos-session=abc; theme=dark'",
    ])
    func `manual mode strips capture syntax when workos session follows another cookie`(header: String) throws {
        let resolved = try OllamaUsageFetcher.resolveManualCookieHeader(
            override: header,
            manualCookieMode: true)

        #expect(resolved == "aid=aux; wos-session=abc; theme=dark")
    }

    @Test
    func `retry policy retries only for auth errors`() {
        #expect(OllamaUsageFetcher.shouldRetryWithNextCookieCandidate(after: OllamaUsageError.invalidCredentials))
        #expect(OllamaUsageFetcher.shouldRetryWithNextCookieCandidate(after: OllamaUsageError.notLoggedIn))
        #expect(OllamaUsageFetcher.shouldRetryWithNextCookieCandidate(
            after: OllamaUsageParser.ParseFailure.missingUsageData))
        #expect(!OllamaUsageFetcher.shouldRetryWithNextCookieCandidate(
            after: OllamaUsageError.parseFailed("Missing Ollama usage data.")))
        #expect(!OllamaUsageFetcher.shouldRetryWithNextCookieCandidate(
            after: OllamaUsageError.parseFailed("Unexpected parser mismatch.")))
        #expect(!OllamaUsageFetcher.shouldRetryWithNextCookieCandidate(after: OllamaUsageError.networkError("timeout")))
    }

    #if os(macOS)
    @Test
    func `cookie access errors map only unambiguous recovery paths`() {
        let safari = OllamaCookieImporter.accessError(from: BrowserCookieError.accessDenied(
            browser: .safari,
            details: "Enable Full Disk Access."))
        guard case .safariCookieAccessDenied = safari else {
            Issue.record("Expected Safari Full Disk Access error")
            return
        }

        let brave = OllamaCookieImporter.accessError(from: BrowserCookieError.accessDenied(
            browser: .brave,
            details: "macOS Keychain denied access."))
        guard case let .browserCookieDecryptionDenied(browserName) = brave else {
            Issue.record("Expected Brave Keychain denial")
            return
        }
        #expect(browserName == "Brave")

        let cancelled = OllamaCookieImporter.accessError(from: BrowserCookieError.keychainCancelled(
            browser: .opera,
            details: "Synthetic cancellation"))
        guard case .browserCookieDecryptionDenied("Opera") = cancelled else {
            Issue.record("Expected Opera Keychain denial")
            return
        }

        let ambiguous = OllamaCookieImporter.accessError(from: BrowserCookieError.loadFailed(
            browser: .brave,
            details: "SQLite failed"))
        #expect(ambiguous == nil)
    }

    @Test
    func `multi browser import skips safari access error after chrome was read`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }
        var attemptedBrowsers: [Browser] = []

        do {
            _ = try OllamaCookieImporter.importSessions(
                preferredSources: [.chrome],
                allowFallbackBrowsers: true,
                loadFallbackSources: { _ in [.safari] },
                loadSessions: { browser, _ in
                    attemptedBrowsers.append(browser)
                    if browser == .safari {
                        throw BrowserCookieError.accessDenied(
                            browser: .safari,
                            details: "Full Disk Access denied")
                    }
                    return []
                })
            Issue.record("Expected OllamaUsageError.noSessionCookie")
        } catch OllamaUsageError.noSessionCookie {
            #expect(attemptedBrowsers == [.chrome, .safari])
        } catch {
            Issue.record("Expected OllamaUsageError.noSessionCookie, got \(error)")
        }
    }

    @Test
    func `automatic fallback skips safari access error when preferred browser is unavailable`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }
        var attemptedBrowsers: [Browser] = []

        do {
            _ = try OllamaCookieImporter.importSessions(
                preferredSources: [],
                allowFallbackBrowsers: true,
                loadFallbackSources: { _ in [.safari] },
                loadSessions: { browser, _ in
                    attemptedBrowsers.append(browser)
                    throw BrowserCookieError.accessDenied(
                        browser: browser,
                        details: "Full Disk Access denied")
                })
            Issue.record("Expected OllamaUsageError.noSessionCookie")
        } catch OllamaUsageError.noSessionCookie {
            #expect(attemptedBrowsers == [.safari])
        } catch {
            Issue.record("Expected OllamaUsageError.noSessionCookie, got \(error)")
        }
    }

    @Test
    func `automatic fallback keeps non safari access error after safari denial`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        do {
            _ = try OllamaCookieImporter.importSessions(
                preferredSources: [.chrome],
                allowFallbackBrowsers: true,
                loadFallbackSources: { _ in [.safari, .brave] },
                loadSessions: { browser, _ in
                    if browser == .chrome {
                        return []
                    }
                    throw BrowserCookieError.accessDenied(
                        browser: browser,
                        details: "Access denied")
                })
            Issue.record("Expected Brave Keychain denial")
        } catch let OllamaUsageError.browserCookieDecryptionDenied(browserName) {
            #expect(browserName == "Brave")
        } catch {
            Issue.record("Expected Brave Keychain denial, got \(error)")
        }
    }

    @Test
    func `fallback browser gates stay lazy when chrome has a session`() throws {
        var loadedFallbackSources = false
        let sessions = try OllamaCookieImporter.importSessions(
            preferredSources: [.chrome],
            allowFallbackBrowsers: true,
            loadFallbackSources: { _ in
                loadedFallbackSources = true
                return [.safari]
            },
            loadSessions: { browser, _ in
                #expect(browser == .chrome)
                return [OllamaCookieImporter.SessionInfo(
                    cookies: [Self.makeCookie(name: "session", value: "auth")],
                    sourceLabel: "Chrome Profile")]
            })

        #expect(sessions.map(\.sourceLabel) == ["Chrome Profile"])
        #expect(!loadedFallbackSources)
    }

    @Test
    func `explicit safari import surfaces safari access error`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }

        do {
            _ = try OllamaCookieImporter.importSessions(
                preferredSources: [.safari],
                allowFallbackBrowsers: false,
                loadFallbackSources: { _ in [] },
                loadSessions: { browser, _ in
                    throw BrowserCookieError.accessDenied(
                        browser: browser,
                        details: "Full Disk Access denied")
                })
            Issue.record("Expected Safari Full Disk Access error")
        } catch OllamaUsageError.safariCookieAccessDenied {
            // expected
        } catch {
            Issue.record("Expected Safari Full Disk Access error, got \(error)")
        }
    }

    @Test
    func `cookie cooldown maps only the browser that was denied`() {
        let now = Date(timeIntervalSince1970: 1000)

        // Other suites reset the process-wide gate while this one runs.
        BrowserCookieAccessGate.withIsolatedStateForTesting {
            KeychainAccessGate.withTaskOverrideForTesting(false) {
                BrowserCookieAccessGate.recordDenied(for: .brave, now: now)

                let brave = OllamaCookieImporter.suppressedAccessError(
                    for: .brave,
                    now: now.addingTimeInterval(1))
                guard case let .browserCookieDecryptionDenied(browserName) = brave else {
                    Issue.record("Expected stored Brave Keychain denial")
                    return
                }
                #expect(browserName == "Brave")
                #expect(OllamaCookieImporter.suppressedAccessError(
                    for: .chrome,
                    now: now.addingTimeInterval(1)) == nil)
            }
        }
    }

    @Test
    func `disabled Keychain access maps to browser recovery hint`() {
        KeychainAccessGate.withTaskOverrideForTesting(true) {
            let error = OllamaCookieImporter.suppressedAccessError(for: .brave)
            guard case let .browserCookieDecryptionDisabled(browserName) = error else {
                Issue.record("Expected disabled Brave Keychain error")
                return
            }
            #expect(browserName == "Brave")
        }
    }

    @Test
    func `manual refresh can authorize a browser needing interaction`() async {
        // This override models a gated key, not a recorded user denial.
        await BrowserCookieAccessGate.withDeniedBrowsersForTesting([.brave]) {
            KeychainAccessGate.withTaskOverrideForTesting(false) {
                BrowserCookieAccessGate.withExplicitRetry {
                    ProviderInteractionContext.$current.withValue(.userInitiated) {
                        var accessError: OllamaUsageError?
                        let shouldAttempt = OllamaCookieImporter.shouldAttemptCookieSource(
                            .brave,
                            accessError: &accessError)
                        #expect(shouldAttempt)
                        #expect(accessError == nil)
                    }
                }
            }
        }
    }

    @Test
    func `cookie selector skips session like noise and finds recognized cookie`() throws {
        let first = OllamaCookieImporter.SessionInfo(
            cookies: [Self.makeCookie(name: "analytics_session_id", value: "noise")],
            sourceLabel: "Profile A")
        let second = OllamaCookieImporter.SessionInfo(
            cookies: [Self.makeCookie(name: "__Secure-next-auth.session-token", value: "auth")],
            sourceLabel: "Profile B")

        let selected = try OllamaCookieImporter.selectSessionInfos(from: [first, second])
        #expect(selected.first?.sourceLabel == "Profile B")
    }

    @Test
    func `cookie selector throws when no recognized session cookie exists`() {
        let candidates = [
            OllamaCookieImporter.SessionInfo(
                cookies: [Self.makeCookie(name: "analytics_session_id", value: "noise")],
                sourceLabel: "Profile A"),
            OllamaCookieImporter.SessionInfo(
                cookies: [Self.makeCookie(name: "tracking_session", value: "noise")],
                sourceLabel: "Profile B"),
        ]

        do {
            _ = try OllamaCookieImporter.selectSessionInfos(from: candidates)
            Issue.record("Expected OllamaUsageError.noSessionCookie")
        } catch OllamaUsageError.noSessionCookie {
            // expected
        } catch {
            Issue.record("Expected OllamaUsageError.noSessionCookie, got \(error)")
        }
    }

    @Test
    func `cookie selector accepts chunked next auth session token cookie`() throws {
        let candidate = OllamaCookieImporter.SessionInfo(
            cookies: [Self.makeCookie(name: "next-auth.session-token.0", value: "chunk0")],
            sourceLabel: "Profile C")

        let selected = try OllamaCookieImporter.selectSessionInfos(from: [candidate])
        #expect(selected.first?.sourceLabel == "Profile C")
    }

    @Test
    func `cookie selector accepts secure session cookie`() throws {
        let candidate = OllamaCookieImporter.SessionInfo(
            cookies: [Self.makeCookie(name: "__Secure-session", value: "auth")],
            sourceLabel: "Profile D")

        let selected = try OllamaCookieImporter.selectSessionInfos(from: [candidate])
        #expect(selected.first?.sourceLabel == "Profile D")
    }

    @Test
    func `cookie selector accepts workos session cookie`() throws {
        let candidate = OllamaCookieImporter.SessionInfo(
            cookies: [Self.makeCookie(name: "wos-session", value: "auth")],
            sourceLabel: "WorkOS Profile")

        let selected = try OllamaCookieImporter.selectSessionInfos(from: [candidate])
        #expect(selected.first?.sourceLabel == "WorkOS Profile")
    }

    @Test
    func `cookie selector keeps recognized candidates in order`() throws {
        let first = OllamaCookieImporter.SessionInfo(
            cookies: [Self.makeCookie(name: "session", value: "stale")],
            sourceLabel: "Chrome Profile A")
        let second = OllamaCookieImporter.SessionInfo(
            cookies: [Self.makeCookie(name: "next-auth.session-token.0", value: "valid")],
            sourceLabel: "Chrome Profile B")
        let noise = OllamaCookieImporter.SessionInfo(
            cookies: [Self.makeCookie(name: "analytics_session_id", value: "noise")],
            sourceLabel: "Chrome Profile C")

        let selected = try OllamaCookieImporter.selectSessionInfos(from: [first, noise, second])
        #expect(selected.map(\.sourceLabel) == ["Chrome Profile A", "Chrome Profile B"])
    }

    @Test
    func `cookie selector does not fallback when fallback disabled`() {
        let preferred = [
            OllamaCookieImporter.SessionInfo(
                cookies: [Self.makeCookie(name: "analytics_session_id", value: "noise")],
                sourceLabel: "Chrome Profile"),
        ]
        let fallback = [
            OllamaCookieImporter.SessionInfo(
                cookies: [Self.makeCookie(name: "next-auth.session-token.0", value: "chunk0")],
                sourceLabel: "Safari Profile"),
        ]

        do {
            _ = try OllamaCookieImporter.importSessions(
                preferredSources: [.chrome],
                allowFallbackBrowsers: false,
                loadFallbackSources: { _ in [.safari] },
                loadSessions: { browser, _ in browser == .chrome ? preferred : fallback })
            Issue.record("Expected OllamaUsageError.noSessionCookie")
        } catch OllamaUsageError.noSessionCookie {
            // expected
        } catch {
            Issue.record("Expected OllamaUsageError.noSessionCookie, got \(error)")
        }
    }

    @Test
    func `cookie selector falls back to non chrome candidate when fallback enabled`() throws {
        let preferred = [
            OllamaCookieImporter.SessionInfo(
                cookies: [Self.makeCookie(name: "analytics_session_id", value: "noise")],
                sourceLabel: "Chrome Profile"),
        ]
        let fallback = [
            OllamaCookieImporter.SessionInfo(
                cookies: [Self.makeCookie(name: "next-auth.session-token.0", value: "chunk0")],
                sourceLabel: "Safari Profile"),
        ]

        let selected = try OllamaCookieImporter.importSessions(
            preferredSources: [.chrome],
            allowFallbackBrowsers: true,
            loadFallbackSources: { _ in [.safari] },
            loadSessions: { browser, _ in browser == .chrome ? preferred : fallback })
        #expect(selected.first?.sourceLabel == "Safari Profile")
    }

    @Test
    func `cookie selector can fall back to comet secure session cookie`() throws {
        let fallback = [
            OllamaCookieImporter.SessionInfo(
                cookies: [Self.makeCookie(name: "__Secure-session", value: "auth")],
                sourceLabel: "Comet Profile"),
        ]

        let selected = try OllamaCookieImporter.importSessions(
            preferredSources: [.chrome],
            allowFallbackBrowsers: true,
            loadFallbackSources: { _ in [.comet] },
            loadSessions: { browser, _ in browser == .chrome ? [] : fallback })
        #expect(selected.first?.sourceLabel == "Comet Profile")
    }

    private static func makeCookie(
        name: String,
        value: String,
        domain: String = "ollama.com") -> HTTPCookie
    {
        HTTPCookie(
            properties: [
                .name: name,
                .value: value,
                .domain: domain,
                .path: "/",
            ])!
    }
    #endif
}
