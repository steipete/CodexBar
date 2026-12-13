import AppKit
import CodexBarCore
import Foundation
import SwiftUI

struct GoogleAIUltraProviderImplementation: ProviderImplementation {
    static let signInCommand = "hermes auth add google-ai-ultra"

    let id: UsageProvider = .googleaiultra
    let supportsLoginFlow: Bool = true

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { _ in "api" }
    }

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        // An expired access token still counts, so the card can say how to renew it.
        GoogleAIUltraSettingsReader.isSignedIn(environment: context.environment)
    }

    /// Google ends the sign-in after 7 days, so the menu always offers the way back in.
    @MainActor
    func loginMenuAction(context _: ProviderMenuLoginContext)
        -> (label: String, action: MenuDescriptor.MenuAction)?
    {
        let signedIn = GoogleAIUltraSettingsReader.isSignedIn(environment: ProcessInfo.processInfo.environment)
        let label = signedIn ? L("Sign in again with Hermes Agent…") : L("Sign in with Hermes Agent…")
        return (label, .openTerminal(command: Self.signInCommand))
    }

    @MainActor
    func runLoginFlow(context: ProviderLoginContext) async -> Bool {
        // The sign-in is Hermes Agent's: it opens Google's consent page and stores the result itself.
        context.controller.openTerminal(command: Self.signInCommand)
        return false
    }

    @MainActor
    func settingsActions(context: ProviderSettingsContext) -> [ProviderSettingsActionsDescriptor] {
        let status = Self.statusText(
            GoogleAIUltraSettingsReader.signInStatus(environment: ProcessInfo.processInfo.environment))
        return [
            ProviderSettingsActionsDescriptor(
                id: "googleaiultra-hermes-login",
                title: "Hermes Agent login",
                subtitle: status + " CodexBar never renews the token; Hermes Agent does when it uses a Google "
                    + "model, or run `hermes auth refresh google-ai-ultra`. "
                    + "Set GOOGLE_AI_ULTRA_ACCESS_TOKEN or HERMES_HOME to override.",
                actions: [
                    ProviderSettingsActionDescriptor(
                        id: "googleaiultra-hermes-sign-in",
                        title: "Sign in with Hermes Agent",
                        style: .bordered,
                        isVisible: nil,
                        perform: { await context.runLoginFlow() }),
                    ProviderSettingsActionDescriptor(
                        id: "googleaiultra-open-guide",
                        title: "Open Google's guide",
                        style: .link,
                        isVisible: nil,
                        perform: {
                            if let url = URL(string: GoogleAIUltraProviderDescriptor.guideURL) {
                                NSWorkspace.shared.open(url)
                            }
                        }),
                ],
                isVisible: nil),
        ]
    }

    static func statusText(_ status: GoogleAIUltraSettingsReader.SignInStatus) -> String {
        switch status {
        case let .ready(_, signInExpiresAt):
            let base = "Reading the Google sign-in Hermes Agent stored in "
                + "~/.hermes/credentials/google_accounts.json."
            guard let signInExpiresAt else { return base }
            let until = signInExpiresAt.formatted(date: .abbreviated, time: .shortened)
            return base + " Google ends this sign-in on \(until); sign in again after that."
        case .needsRenewal:
            return "The Google access token Hermes Agent stored has expired."
        case let .unavailable(error):
            return error.errorDescription ?? "Google AI Ultra sign-in is not available."
        }
    }
}
