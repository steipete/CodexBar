import Foundation

enum ClaudeCredentialTestFixture {
    static func data(
        accessToken: String,
        expiresAt: Date = Date(timeIntervalSinceNow: 3600),
        refreshToken: String? = nil) -> Data
    {
        let millis = Int(expiresAt.timeIntervalSince1970 * 1000)
        let refreshField: String = {
            guard let refreshToken else { return "" }
            return ",\n            \"refreshToken\": \"\(refreshToken)\""
        }()
        let json = """
        {
          "claudeAiOauth": {
            "accessToken": "\(accessToken)",
            "expiresAt": \(millis),
            "scopes": ["user:profile"]\(refreshField)
          }
        }
        """
        return Data(json.utf8)
    }
}
