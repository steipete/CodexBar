import Foundation

enum GrokSettingsReader {
    static let oauthTokenEnvironmentKey = "GROK_OAUTH_TOKEN"

    static func pastedCredentials(environment: [String: String]) -> GrokCredentials? {
        GrokCredentialRouting.normalizedOAuthToken(environment[self.oauthTokenEnvironmentKey])
            .map(GrokCredentials.pasted)
    }

    static func resolvedCredentials(environment: [String: String]) -> GrokCredentials? {
        if let pasted = self.pastedCredentials(environment: environment) {
            return pasted
        }
        if let file = try? GrokCredentialsStore.load(env: environment), !file.isExpired {
            return file
        }
        return nil
    }
}
