#if os(macOS)
import Foundation

extension OpenAIDashboardFetcher {
    nonisolated static func shouldWaitForPageIdentity(
        verifiedSignedInEmail: String?, pageSignedInEmail: String?) -> Bool
    {
        CodexIdentityResolver.normalizeEmail(verifiedSignedInEmail) != nil
            && CodexIdentityResolver.normalizeEmail(pageSignedInEmail) == nil
    }

    nonisolated static func snapshotForUnpairedPage(
        apiData: DashboardAPIData?,
        verifiedSignedInEmail: String?,
        pageSignedInEmail: String?,
        previous: OpenAIDashboardSnapshot?) throws -> OpenAIDashboardSnapshot?
    {
        guard let apiData,
              let verifiedSignedInEmail,
              !verifiedSignedInEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let pageSignedInEmail,
              !pageSignedInEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !self.dashboardEmailsMatch(verifiedSignedInEmail, pageSignedInEmail)
        else { return nil }
        guard apiData.hasUsageData else {
            throw FetchError.noDashboardData(body: "Dashboard page identity does not match the authenticated session.")
        }
        return self.snapshotByMergingAPI(
            apiData: apiData,
            verifiedEmail: verifiedSignedInEmail,
            previous: previous)
    }

    nonisolated static func snapshotByMergingAPI(
        apiData: DashboardAPIData,
        verifiedEmail: String,
        previous: OpenAIDashboardSnapshot?,
        updatedAt: Date = Date()) -> OpenAIDashboardSnapshot
    {
        let email = verifiedEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = self.reusableSnapshot(previous, email: email, accountID: apiData.accountID)
        let current = OpenAIDashboardSnapshot(
            signedInEmail: email.isEmpty ? nil : email,
            accountID: apiData.accountID,
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            primaryLimit: apiData.primaryLimit,
            secondaryLimit: apiData.secondaryLimit,
            extraRateWindows: apiData.extraRateWindows.isEmpty ? nil : apiData.extraRateWindows,
            creditsRemaining: apiData.creditsRemaining,
            creditsAvailable: apiData.creditsAvailable,
            balanceIsWorkspace: apiData.balanceIsWorkspace,
            codexCreditLimit: apiData.codexCreditLimit,
            codexMonthlyCreditsUsed: apiData.codexMonthlyCreditsUsed,
            // Prefer the page-derived plan (more specific, e.g. Pro Lite) over the generic API plan_type.
            accountPlan: previous?.accountPlan ?? apiData.accountPlan,
            updatedAt: updatedAt)
        return self.fillingMissingPageFields(current, from: previous)
    }

    nonisolated static func fillingMissingPageFields(
        _ snapshot: OpenAIDashboardSnapshot,
        from previous: OpenAIDashboardSnapshot?) -> OpenAIDashboardSnapshot
    {
        guard let previous = self.reusableSnapshot(
            previous, email: snapshot.signedInEmail, accountID: snapshot.accountID)
        else { return snapshot }
        // An explicit current response can withhold a balance deliberately; do not restore the previous one.
        let usesCurrentBalance = snapshot.creditsRemaining != nil || snapshot.creditsAvailable != nil
        return OpenAIDashboardSnapshot(
            signedInEmail: snapshot.signedInEmail,
            accountID: snapshot.accountID,
            codeReviewRemainingPercent: snapshot.codeReviewRemainingPercent
                ?? previous.codeReviewRemainingPercent,
            codeReviewLimit: snapshot.codeReviewLimit ?? previous.codeReviewLimit,
            creditEvents: snapshot.creditEvents.isEmpty ? previous.creditEvents : snapshot.creditEvents,
            dailyBreakdown: snapshot.dailyBreakdown.isEmpty ? previous.dailyBreakdown : snapshot.dailyBreakdown,
            usageBreakdown: snapshot.usageBreakdown.isEmpty ? previous.usageBreakdown : snapshot.usageBreakdown,
            creditsPurchaseURL: snapshot.creditsPurchaseURL ?? previous.creditsPurchaseURL,
            primaryLimit: snapshot.primaryLimit ?? previous.primaryLimit,
            secondaryLimit: snapshot.secondaryLimit ?? previous.secondaryLimit,
            extraRateWindows: snapshot.extraRateWindows ?? previous.extraRateWindows,
            creditsRemaining: usesCurrentBalance ? snapshot.creditsRemaining : previous.creditsRemaining,
            creditsAvailable: snapshot.creditsAvailable ?? previous.creditsAvailable,
            balanceIsWorkspace: usesCurrentBalance ? snapshot.balanceIsWorkspace : previous.balanceIsWorkspace,
            codexCreditLimit: snapshot.codexMonthlyCreditsUsed == nil
                ? snapshot.codexCreditLimit ?? previous.codexCreditLimit : nil,
            codexMonthlyCreditsUsed: snapshot.codexCreditLimit == nil
                ? snapshot.codexMonthlyCreditsUsed ?? previous.uncappedCredits(inMonthOf: snapshot.updatedAt) : nil,
            accountPlan: snapshot.accountPlan ?? previous.accountPlan,
            subscriptionExpiresAt: snapshot.subscriptionExpiresAt ?? previous.subscriptionExpiresAt,
            subscriptionRenewsAt: snapshot.subscriptionRenewsAt ?? previous.subscriptionRenewsAt,
            updatedAt: snapshot.updatedAt)
    }

    /// The previous snapshot, when it belongs to the same login and account.
    private nonisolated static func reusableSnapshot(
        _ previous: OpenAIDashboardSnapshot?, email: String?, accountID: String?) -> OpenAIDashboardSnapshot?
    {
        guard let previous, self.dashboardEmailsMatch(email, previous.signedInEmail) else { return nil }
        let currentID = ManagedCodexAccount.normalizeWorkspaceAccountID(accountID)
        let previousID = ManagedCodexAccount.normalizeWorkspaceAccountID(previous.accountID)
        // Legacy personal dashboards and page-only refreshes predate API account IDs.
        if !previous.requiresWorkspaceBalanceScope, currentID == nil || previousID == nil { return previous }
        return currentID != nil && currentID == previousID ? previous : nil
    }

    private nonisolated static func dashboardEmailsMatch(_ first: String?, _ second: String?) -> Bool {
        guard let first = CodexIdentityResolver.normalizeEmail(first) else { return false }
        return first == CodexIdentityResolver.normalizeEmail(second)
    }
}

extension OpenAIDashboardSnapshot {
    fileprivate func uncappedCredits(inMonthOf date: Date) -> Double? {
        guard let used = self.codexMonthlyCreditsUsed,
              Calendar(identifier: .gregorian).isDate(self.updatedAt, equalTo: date, toGranularity: .month)
        else { return nil }
        return used
    }
}
#endif
