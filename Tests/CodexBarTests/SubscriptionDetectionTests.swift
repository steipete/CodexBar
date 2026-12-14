import CodexBarCore
import Foundation
import Testing

struct SubscriptionDetectionTests {
    // MARK: - Subscription plans should be detected

    @Test
    func `detects max plan`() {
        #expect(ClaudePlan.isSubscriptionLoginMethod("Claude Max") == true)
        #expect(ClaudePlan.isSubscriptionLoginMethod("Max") == true)
        #expect(ClaudePlan.isSubscriptionLoginMethod("claude max") == true)
        #expect(ClaudePlan.isSubscriptionLoginMethod("MAX") == true)
    }

    @Test
    func `detects pro plan`() {
        #expect(ClaudePlan.isSubscriptionLoginMethod("Claude Pro") == true)
        #expect(ClaudePlan.isSubscriptionLoginMethod("Pro") == true)
        #expect(ClaudePlan.isSubscriptionLoginMethod("pro") == true)
    }

    @Test
    func `detects ultra plan`() {
        #expect(ClaudePlan.isSubscriptionLoginMethod("Claude Ultra") == true)
        #expect(ClaudePlan.isSubscriptionLoginMethod("Ultra") == true)
        #expect(ClaudePlan.isSubscriptionLoginMethod("ultra") == true)
    }

    @Test
    func `detects team plan`() {
        #expect(ClaudePlan.isSubscriptionLoginMethod("Claude Team") == true)
        #expect(ClaudePlan.isSubscriptionLoginMethod("Team") == true)
        #expect(ClaudePlan.isSubscriptionLoginMethod("team") == true)
    }

    @Test
    func `enterprise plan does not count as subscription`() {
        #expect(ClaudePlan.isSubscriptionLoginMethod("Claude Enterprise") == false)
        #expect(ClaudePlan.isSubscriptionLoginMethod("Enterprise") == false)
    }

    // MARK: - Non-subscription plans should return false

    @Test
    func `nil login method returns false`() {
        #expect(ClaudePlan.isSubscriptionLoginMethod(nil) == false)
    }

    @Test
    func `empty login method returns false`() {
        #expect(ClaudePlan.isSubscriptionLoginMethod("") == false)
        #expect(ClaudePlan.isSubscriptionLoginMethod("   ") == false)
    }

    @Test
    func `unknown plan returns false`() {
        #expect(ClaudePlan.isSubscriptionLoginMethod("API") == false)
        #expect(ClaudePlan.isSubscriptionLoginMethod("Free") == false)
        #expect(ClaudePlan.isSubscriptionLoginMethod("Unknown") == false)
        #expect(ClaudePlan.isSubscriptionLoginMethod("Claude") == false)
    }

    @Test
    func `api key users return false`() {
        // API users typically don't have a login method or have non-subscription identifiers
        #expect(ClaudePlan.isSubscriptionLoginMethod("api_key") == false)
        #expect(ClaudePlan.isSubscriptionLoginMethod("console") == false)
    }
}
