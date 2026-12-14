import Testing
@preconcurrency import UserNotifications
@testable import CodexBar

@Suite(.serialized)
struct QuotaWarningNotificationLogicTests {
    @MainActor
    @Test(arguments: [true, false])
    func `quota and pace warnings forward the sound preference to macOS`(soundEnabled: Bool) {
        let notifier = SessionQuotaNotifier()
        var sounds: [Bool] = []
        notifier.warningPoster = { _, _, _, sound in sounds.append(sound) }

        notifier.postQuotaWarning(
            event: .init(window: .weekly, threshold: 50, currentRemaining: 49),
            provider: .codex,
            soundEnabled: soundEnabled)
        #expect(sounds == [soundEnabled])

        notifier.postPredictivePaceWarning(
            event: .init(window: .session, etaSeconds: 600, accountDisplayName: nil),
            provider: .codex,
            soundEnabled: soundEnabled)
        #expect(sounds == [soundEnabled, soundEnabled])
    }

    @Test(arguments: [true, false])
    func `only audible warning content requests foreground sound`(soundEnabled: Bool) {
        let content = AppNotifications.makeNotificationContent(
            title: "Weekly quota warning",
            body: "49% remaining",
            soundEnabled: soundEnabled,
            categoryIdentifier: AppNotifications.quotaWarningCategoryIdentifier)
        #expect(content.sound == (soundEnabled ? UNNotificationSound.default : nil))
        let options = AppNotifications.presentationOptions(
            categoryIdentifier: content.categoryIdentifier,
            hasSound: content.sound != nil)
        #expect(options == (soundEnabled ? [.sound] : []))
    }

    @Test
    func `quota warning copy includes current remaining and threshold`() {
        Self.withAppLanguage("en") {
            let copy = QuotaWarningNotificationLogic.notificationCopy(
                providerName: "Codex",
                window: .session,
                threshold: 20,
                currentRemaining: 12.4)

            #expect(copy.title == "Codex session quota low")
            #expect(copy.body == "12% left. Reached your 20% session warning threshold.")
        }
    }

    @Test
    func `quota warning copy clamps current remaining`() {
        Self.withAppLanguage("en") {
            let copy = QuotaWarningNotificationLogic.notificationCopy(
                providerName: "Codex",
                window: .weekly,
                threshold: 50,
                currentRemaining: -3)

            #expect(copy.title == "Codex weekly quota low")
            #expect(copy.body == "0% left. Reached your 50% weekly warning threshold.")
        }
    }

    @Test
    func `quota warning copy includes account when provided`() {
        Self.withAppLanguage("en") {
            let copy = QuotaWarningNotificationLogic.notificationCopy(
                providerName: "Codex",
                window: .session,
                threshold: 50,
                currentRemaining: 45,
                accountDisplayName: "person@example.com")

            #expect(copy.title == "Codex session quota low")
            #expect(copy.body == "Account person@example.com. 45% left. Reached your 50% session warning threshold.")
        }
    }

    @Test
    func `quota warning copy uses the extra-window display label when provided`() {
        Self.withAppLanguage("en") {
            let copy = QuotaWarningNotificationLogic.notificationCopy(
                providerName: "Claude",
                window: .weekly,
                threshold: 50,
                currentRemaining: 45,
                windowDisplayLabel: "Fable only")

            #expect(copy.title == "Claude Fable only quota low")
            #expect(copy.body == "45% left. Reached your 50% Fable only warning threshold.")
        }
    }

    @Test
    func `extra-window notification identifiers are independent`() {
        let fable = QuotaWarningEvent(
            window: .weekly,
            threshold: 50,
            currentRemaining: 45,
            windowID: "claude-weekly-scoped-fable")
        let routines = QuotaWarningEvent(
            window: .weekly,
            threshold: 50,
            currentRemaining: 45,
            windowID: "claude-routines")

        let ids = [fable, routines].map {
            QuotaWarningNotificationLogic.notificationIDPrefix(provider: .claude, event: $0)
        }
        #expect(Set(ids).count == 2)
        #expect(ids[0].contains("claude-weekly-scoped-fable"))
        #expect(ids[1].contains("claude-routines"))
    }

    @Test
    func `quota warning copy follows Traditional Chinese app language`() {
        Self.withAppLanguage("zh-Hant") {
            let copy = QuotaWarningNotificationLogic.notificationCopy(
                providerName: "Codex",
                window: .session,
                threshold: 50,
                currentRemaining: 45,
                accountDisplayName: "person@example.com")

            #expect(copy.title == "Codex 工作階段配額偏低")
            #expect(copy.body == "帳號 person@example.com。剩餘 45%。已達到 50% 工作階段提醒門檻。")
        }
    }

    private static let crossingCases: [(Double?, Double, Set<Int>, Int?)] = [
        (60, 55, [], nil),
        (55, 45, [], 50),
        (55, 45, [50], nil),
        (80, 10, [], 20),
        (nil, 10, [], 20),
    ]

    @Test(arguments: Self.crossingCases)
    func `threshold crossings honor startup severity and already fired warnings`(
        previous: Double?, current: Double, fired: Set<Int>, expected: Int?)
    {
        let crossed = QuotaWarningNotificationLogic.crossedThreshold(
            previousRemaining: previous,
            currentRemaining: current,
            thresholds: [50, 20],
            alreadyFired: fired)
        #expect(crossed == expected)
    }

    @Test
    func `warning marks threshold and higher thresholds fired`() {
        let fired = QuotaWarningNotificationLogic.firedThresholdsAfterWarning(
            threshold: 20,
            thresholds: [50, 20])

        #expect(fired == [50, 20])
    }

    @Test
    func `recovery clears only thresholds below current remaining`() {
        let cleared = QuotaWarningNotificationLogic.thresholdsToClear(
            currentRemaining: 30,
            alreadyFired: [50, 20])

        #expect(cleared == [20])
    }

    @Test
    func `zero threshold does not post quota warning`() {
        let crossed = QuotaWarningNotificationLogic.crossedThreshold(
            previousRemaining: 10,
            currentRemaining: 0,
            thresholds: [10, 0],
            alreadyFired: [10])

        #expect(crossed == nil)
        #expect(QuotaWarningNotificationLogic.firedThresholdsAfterWarning(threshold: 10, thresholds: [10, 0]) == [10])
    }

    private static func withAppLanguage(_ language: String, perform body: () -> Void) {
        CodexBarLocalizationOverride.$appLanguage.withValue(language, operation: body)
    }
}
