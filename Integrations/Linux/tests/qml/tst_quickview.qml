import QtQuick
import QtTest
import "../../qml" as Desktop
import "../../Shared/Usage.js" as Usage

TestCase {
    id: testCase
    name: "QuickView"
    when: windowShown
    QtObject {
        id: desktop
        property var settings: ({showCosts: true, quotaDisplay: "remaining", resetDisplay: "countdown",
            showPace: true, warningColors: true, notifyThreshold: 10})
        property var entries: [{provider: "codex", accountLabel: "", plan: "Synthetic plan",
            windows: [{label: "Session", remaining: 60, resetsAt: "2030-01-01T00:00:00Z", pace: ""}],
            credits: null, error: "", status: "", details: []}]
        property var spending: []
        property bool busy: false
        property bool stale: false
        property string updated: "just now"
        property string error: ""
        property bool costBusy: false
        property string costError: ""
        signal changed()
        function refresh() {}
        function fitQuickView(window, compact) {}
        function updateQuickViewMask(window, compact) { testCase.maskUpdateCount++; }
        function showWindow(page) {}
    }
    property int maskUpdateCount: 0
    property var view: null
    Component { id: viewComponent; Desktop.QuickView {} }

    function textItem(item, text) {
        if (item.text === text && item.visible) return item;
        for (var i = 0; i < item.children.length; ++i) {
            var found = textItem(item.children[i], text);
            if (found) return found;
        }
        return null;
    }
    function shown(text) { return textItem(view.contentItem, text) !== null; }
    function init() {
        maskUpdateCount = 0;
        desktop.settings = {showCosts: true, quotaDisplay: "remaining", resetDisplay: "countdown",
            showPace: true, warningColors: true, notifyThreshold: 10};
        desktop.spending = [{provider: "codex", today: 3, month: 12, tokens: 100, provenance: "local",
            coverage: "History may be incomplete", error: "Synthetic provider cost error"}];
        desktop.costError = "Local spending could not be refreshed. Previous data may be stale.";
        desktop.costBusy = false;
        view = createTemporaryObject(viewComponent, testCase, {visible: true});
        verify(view);
    }
    function test_retainedCostShowsRefreshError() {
        tryVerify(function() { return shown(desktop.costError); });
        verify(shown("Today $3.00  ·  Last 30 days $12.00"));
    }
    function test_partialCostShowsCoverageAndProviderError() {
        tryVerify(function() { return shown("History may be incomplete"); });
        verify(shown("Synthetic provider cost error"));
    }
    function test_firstFailureIsVisibleWithoutCachedTotals() {
        desktop.spending = [];
        tryVerify(function() { return shown(desktop.costError); });
    }
    function test_refreshingRetainedCostIsVisible() {
        desktop.costError = "";
        desktop.costBusy = true;
        tryVerify(function() { return shown("Reading local history…"); });
    }
    function test_disabledCostsHideErrorsAndTotals() {
        desktop.settings = {showCosts: false, quotaDisplay: "remaining", resetDisplay: "countdown",
            showPace: true, warningColors: true, notifyThreshold: 10};
        tryVerify(function() { return !shown("Cost across accounts"); });
        verify(!shown(desktop.costError));
    }
    function test_syntheticRender() {
        tryVerify(function() { return shown("Cost across accounts"); });
        grabImage(view.contentItem).save("quick-view-synthetic.png");
    }
    function test_overviewShowsAntigravityWeeklyPools() {
        const previousEntries = desktop.entries;
        const antigravity = {
            provider: "antigravity", accountLabel: "", windows: [
                {label: "Gemini 5-hour", minutes: 300, remaining: 97},
                {label: "Claude/GPT weekly", minutes: 10080, remaining: 0},
                {label: "Gemini weekly", minutes: 10080, remaining: 72}
            ]
        };
        try {
            view.selectedIndex = -1;
            desktop.entries = previousEntries.concat([antigravity]);
            waitForRendering(view.contentItem);
            grabImage(view.contentItem).save("antigravity-overview-synthetic.png");
            verify(shown("Gemini weekly") && shown("Claude/GPT weekly"));
            verify(shown("72% left") && shown("0% left") && shown("60% left"));
            verify(!shown("97% left"));
            desktop.settings = Object.assign({}, desktop.settings, {quotaDisplay: "used"});
            verify(shown("28% used") && shown("100% used"));
            desktop.entries = previousEntries.concat([Object.assign({}, antigravity, {
                windows: antigravity.windows.filter(quota => quota.label !== "Claude/GPT weekly")
            })]);
            verify(shown("Gemini weekly"));
            verify(!shown("Claude/GPT weekly"));
            desktop.entries = previousEntries.concat([Object.assign({}, antigravity, {
                windows: antigravity.windows.filter(quota => quota.minutes !== 10080)
            })]);
            verify(!shown("Gemini weekly") && !shown("Claude/GPT weekly"));
            verify(shown("3% used"));
            desktop.entries = previousEntries.concat([Object.assign({}, antigravity, {windows: []})]);
            verify(shown("—"));
        } finally {
            desktop.entries = previousEntries;
        }
    }
    function test_tabQuotaFillMatchesDisplayPreference() {
        var fill = findChild(view.contentItem, "tabQuotaFill-0");
        verify(fill);
        tryCompare(fill, "width", fill.parent.width * 0.6);

        desktop.settings = {showCosts: true, quotaDisplay: "used", resetDisplay: "countdown",
            showPace: true, warningColors: true, notifyThreshold: 10};
        tryCompare(fill, "width", fill.parent.width * 0.4);
    }
    function test_pinnedMaskRefreshDoesNotMoveWindow() {
        view.setPinned(true);
        tryVerify(function() { return maskUpdateCount > 0; });
        const x = view.x;
        const y = view.y;
        const width = view.width;
        const height = view.height;
        const previousUpdates = maskUpdateCount;
        desktop.changed();
        tryVerify(function() { return maskUpdateCount > previousUpdates; });
        compare(view.x, x);
        compare(view.y, y);
        compare(view.width, width);
        compare(view.height, height);
    }
    function test_pinAndExpandPreservesSizeAndShowsLiveQuota() {
        view.width = 510;
        view.height = 550;
        const flags = view.flags;
        const pin = textItem(view.contentItem, "Pin compact");
        verify(pin);
        mouseClick(pin);
        tryCompare(view, "height", 40);
        verify(view.flags & Qt.WindowStaysOnTopHint);
        compare(view.minimumWidth, view.width);
        compare(view.maximumWidth, view.width);
        compare(view.minimumHeight, view.height);
        compare(view.maximumHeight, view.height);
        verify(shown("Session") && shown("60% left"));
        desktop.settings = Object.assign({}, desktop.settings, {quotaDisplay: "used"});
        tryVerify(function() { return shown("40% used"); });
        mouseClick(findChild(view.contentItem, "expandQuickView"));
        tryCompare(view, "height", 550);
        compare(view.width, 510);
        verify(view.maximumWidth > view.width && view.maximumHeight > view.height);
        compare(view.flags, flags);
        verify(shown("Cost across accounts"));
    }
    function test_capsuleRefreshStatus() {
        desktop.settings = Object.assign({}, desktop.settings, {refreshSeconds: 300});
        view.setPinned(true);
        verify(shown("✓"));
        compare(view.refreshCadence, "Every 5 min");
        view.capsuleNow = Date.parse("2029-12-29T20:00:00Z");
        verify(shown("Resets in 2d 4h"));
        view.capsuleNow = Date.parse("2030-01-01T00:00:00Z");
        verify(shown("Reset due"));
        desktop.busy = true;
        verify(shown("↻"));
        desktop.busy = false;
        desktop.stale = true;
        verify(shown("◷"));
        desktop.error = "Synthetic refresh failure";
        verify(shown("!"));
        desktop.error = "";
        desktop.stale = false;
        desktop.settings = Object.assign({}, desktop.settings, {refreshSeconds: 90});
        compare(view.refreshCadence, "Every 90 s");
    }
    function test_providerPaneShowsPrepaidBalanceWithStatus() {
        const previousEntries = desktop.entries;
        try {
            desktop.entries = Usage.rows(JSON.stringify([{provider: "venice",
                status: {indicator: "none", description: "All Systems Operational"},
                usage: {details: [{title: "Credits", rows: [{label: "Balance", value: "$12.34"}]}]}}]), false);
            view.selectedIndex = 0;
            tryVerify(function() { return shown("All Systems Operational"); });
            verify(shown("Balance: $12.34"));
            verify(!shown("No quota windows reported."));
            view.selectedIndex = -1;
            tryVerify(function() { return shown("$12.34"); });
            verify(!shown("—"));
            view.setPinned(true);
            compare(view.capsuleStatus, "Up to date");
            compare(view.capsuleSummary, "Venice · Balance $12.34");
            verify(shown("$12.34"));
        } finally {
            view.setPinned(false);
            desktop.entries = previousEntries;
        }
    }
    function test_providerPaneShowsMonthlyLimits() {
        const previousEntries = desktop.entries;
        try {
            // Synthetic Enterprise responses: monthly limits and no percentage quota windows.
            desktop.entries = Usage.rows(JSON.stringify([
                {provider: "codex", usage: {providerCost: {used: 38.15399694442749, limit: 1000,
                    currencyCode: "Credits", period: "Monthly credit limit", resetsAt: "2099-01-01T00:00:00Z"}}},
                {provider: "claude", usage: {providerCost: {used: 97.98, limit: 1000, currencyCode: "USD",
                    period: "Spend limit"}}}]), false);
            view.selectedIndex = 0;
            tryVerify(function() { return shown("38.2 of 1,000 credits used · 96% left"); });
            verify(shown("Monthly credit limit"));
            verify(!shown("No quota windows reported."));
            verify(!shown("Reset time unavailable"));
            view.selectedIndex = 1;
            tryVerify(function() { return shown("$97.98 of $1,000.00 used · 90% left"); });
            verify(shown("Spend limit"));
            verify(!shown("No quota windows reported."));
            verify(!shown("Reset time unavailable"));
            desktop.settings = Object.assign({}, desktop.settings, {quotaDisplay: "used"});
            tryVerify(function() { return shown("$97.98 of $1,000.00 used · 10% used"); });
        } finally {
            desktop.entries = previousEntries;
        }
    }
    function test_providerPaneShowsCapRemainderAsCredits() {
        const previousEntries = desktop.entries;
        try {
            desktop.entries = Usage.rows(JSON.stringify([{provider: "codex", credits: {remaining: 0,
                codexCreditLimit: {used: 38.15399694442749, limit: 1000, remaining: 961.8460030555725}},
                usage: {providerCost: {used: 38.15399694442749, limit: 1000, currencyCode: "Credits",
                    period: "Monthly credit limit"}}}]), false);
            view.selectedIndex = 0;
            tryVerify(function() { return shown("961.8 remaining"); });
        } finally {
            desktop.entries = previousEntries;
        }
    }
    function test_headlineSurfacesShowMonthlyLimitWithoutQuotaWindows() {
        const previousEntries = desktop.entries;
        try {
            // Synthetic Enterprise responses: monthly limits and no percentage quota windows.
            desktop.entries = Usage.rows(JSON.stringify([
                {provider: "codex", usage: {providerCost: {used: 38.15399694442749, limit: 1000,
                    currencyCode: "Credits", period: "Monthly credit limit", resetsAt: "2099-01-01T00:00:00Z"}}},
                {provider: "claude", usage: {providerCost: {used: 97.98, limit: 1000, currencyCode: "USD",
                    period: "Spend limit"}}}]), false);
            const fill = findChild(view.contentItem, "tabQuotaFill-0");
            verify(fill);
            tryCompare(fill, "width", fill.parent.width * 0.96);
            view.selectedIndex = -1;
            tryVerify(function() { return shown("96% left") && shown("90% left"); });
            verify(!shown("—"));
            view.selectedIndex = 1;
            view.setPinned(true);
            compare(view.capsuleStatus, "Up to date");
            verify(shown("Spend limit") && shown("90% left"));
            verify(view.capsuleSummary.indexOf("Spend limit 90% left") !== -1, view.capsuleSummary);
            const expand = findChild(view.contentItem, "expandQuickView");
            verify(expand.statusDescription.indexOf("Reset time unavailable") === -1, expand.statusDescription);
        } finally {
            view.setPinned(false);
            desktop.entries = previousEntries;
        }
    }
    function test_capsuleProviderWithoutQuotaWindows() {
        const previousEntries = desktop.entries;
        try {
            desktop.entries = Usage.rows(JSON.stringify({provider: "vertexai", usage: {}}), false);
            view.setPinned(true);
            compare(view.capsuleStatus, "No usage");
            verify(shown("…"));

            desktop.entries = Usage.rows(JSON.stringify({provider: "vertexai", error: "Synthetic failure"}), false);
            compare(view.capsuleStatus, "Refresh failed");
            verify(shown("!"));
        } finally {
            desktop.entries = previousEntries;
        }
    }
}
