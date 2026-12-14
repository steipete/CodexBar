import Foundation
import Testing
@preconcurrency import UserNotifications
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct SessionQuotaWarningDeliveryTests {
    @Test
    func `threshold quota warnings forward sound preference through system notifications`() {
        var deliveries: [SessionQuotaNotifier.NotificationDelivery] = []
        var onScreenAlerts: [(title: String, message: String)] = []
        let notifier = SessionQuotaNotifier(
            postNotification: { delivery, _ in
                deliveries.append(delivery)
            },
            showOnScreenAlert: { title, message in
                onScreenAlerts.append((title: title, message: message))
            })
        let event = QuotaWarningEvent(
            window: .weekly,
            threshold: 50,
            currentRemaining: 48)

        notifier.postQuotaWarning(
            event: event,
            provider: .codex,
            soundEnabled: true,
            onScreenAlertEnabled: true)
        notifier.postQuotaWarning(
            event: event,
            provider: .codex,
            soundEnabled: false,
            onScreenAlertEnabled: false)

        #expect(deliveries.count == 2)
        #expect(deliveries[0].idPrefix == QuotaWarningNotificationLogic.notificationIDPrefix(
            provider: .codex,
            event: event))
        #expect(deliveries[0].soundEnabled == true)
        #expect(deliveries[0].categoryIdentifier == AppNotifications.quotaWarningCategoryIdentifier)
        #expect(deliveries[1].soundEnabled == false)
        #expect(deliveries[1].categoryIdentifier == AppNotifications.quotaWarningCategoryIdentifier)
        #expect(onScreenAlerts.count == 1)
    }

    @Test
    func `predictive pace warnings forward sound preference through system notifications`() {
        var deliveries: [SessionQuotaNotifier.NotificationDelivery] = []
        var onScreenAlerts: [(title: String, message: String)] = []
        let notifier = SessionQuotaNotifier(
            postNotification: { delivery, _ in
                deliveries.append(delivery)
            },
            showOnScreenAlert: { title, message in
                onScreenAlerts.append((title: title, message: message))
            })
        let event = PredictivePaceWarningEvent(
            window: .session,
            etaSeconds: 30 * 60,
            accountDisplayName: nil)
        let now = Date(timeIntervalSince1970: 1_780_000_000)

        notifier.postPredictivePaceWarning(
            event: event,
            provider: .claude,
            soundEnabled: true,
            onScreenAlertEnabled: false,
            now: now)
        notifier.postPredictivePaceWarning(
            event: event,
            provider: .claude,
            soundEnabled: false,
            onScreenAlertEnabled: true,
            now: now)

        #expect(deliveries.count == 2)
        #expect(deliveries[0].idPrefix == PredictivePaceWarningNotificationLogic.notificationIDPrefix(
            provider: .claude,
            event: event))
        #expect(deliveries[0].soundEnabled == true)
        #expect(deliveries[0].categoryIdentifier == AppNotifications.quotaWarningCategoryIdentifier)
        #expect(deliveries[1].soundEnabled == false)
        #expect(deliveries[1].categoryIdentifier == AppNotifications.quotaWarningCategoryIdentifier)
        #expect(onScreenAlerts.count == 1)
    }

    @Test
    func `system notification content maps quota warning sound preference and foreground options`() {
        let audible = AppNotifications.makeNotificationContent(
            title: "Codex weekly quota warning",
            body: "50% used",
            soundEnabled: true,
            categoryIdentifier: AppNotifications.quotaWarningCategoryIdentifier)
        let silent = AppNotifications.makeNotificationContent(
            title: "Codex weekly quota warning",
            body: "50% used",
            soundEnabled: false,
            categoryIdentifier: AppNotifications.quotaWarningCategoryIdentifier)
        let unrelated = AppNotifications.makeNotificationContent(
            title: "Codex session depleted",
            body: "0% left",
            soundEnabled: true)

        #expect(audible.sound == .default)
        #expect(silent.sound == nil)
        #expect(AppNotifications.presentationOptions(
            categoryIdentifier: audible.categoryIdentifier,
            hasSound: audible.sound != nil) == [.sound])
        #expect(AppNotifications.presentationOptions(
            categoryIdentifier: silent.categoryIdentifier,
            hasSound: silent.sound != nil).isEmpty)
        #expect(AppNotifications.presentationOptions(
            categoryIdentifier: unrelated.categoryIdentifier,
            hasSound: unrelated.sound != nil).isEmpty)
    }
}
