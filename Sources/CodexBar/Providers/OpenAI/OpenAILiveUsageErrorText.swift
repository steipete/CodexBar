import CodexBarCore
import Foundation

enum OpenAILiveUsageErrorText {
    static func message(_ error: any Error) -> String {
        switch error {
        case OpenAILiveUsageError.missingCredential, OpenAIOrgRateLimitsError.missingCredential:
            L("Configure an OpenAI organization Admin API key in Settings → Providers → OpenAI.")
        case OpenAILiveUsageError.adminKeyRequired, OpenAIOrgRateLimitsError.adminKeyRequired:
            L("An OpenAI organization Admin API key with usage and project read permissions is required.")
        case OpenAILiveUsageError.rateLimited, OpenAIOrgRateLimitsError.rateLimited:
            L("OpenAI API is rate limited.")
        case let OpenAILiveUsageError.apiFailure(code), let OpenAIOrgRateLimitsError.apiFailure(code):
            L("OpenAI API failed (HTTP %d).", code)
        case OpenAILiveUsageError.parseFailure, OpenAIOrgRateLimitsError.parseFailure:
            L("Could not parse the OpenAI API response.")
        case OpenAILiveUsageError.invalidWindow:
            L("Live usage supports 15-minute, 1-hour, and 6-hour windows.")
        default:
            error.localizedDescription
        }
    }
}
