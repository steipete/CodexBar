import QtQuick
import QtTest
import "../../qml" as Desktop
import "../../Shared/Usage.js" as Usage

TestCase {
    id: testCase
    name: "Dashboard"
    when: windowShown
    QtObject {
        id: desktop
        property var settings: ({showCosts: true})
        property var entries: []
        property var spending: Usage.costs(JSON.stringify([{
            provider: "codex", historyCoverageIsEstablished: false, last30DaysCostUSD: 4,
            provenance: "listPriceEstimate", totals: {}
        }]))
        property bool busy: false
        property bool stale: false
        property string updated: ""
        property string error: ""
        property bool costBusy: false
        property bool costRetryPending: true
        property string costError: ""
        function refresh() {}
        function refreshCosts() {}
        function showWindow(page) {}
        function copySummary() {}
    }
    Component { id: dashboardComponent; Desktop.Dashboard {} }
    function textItem(item, text) {
        if (item.text === text && item.visible) return item;
        for (var i = 0; i < item.children.length; ++i) {
            var found = textItem(item.children[i], text);
            if (found) return found;
        }
        return null;
    }
    function test_continuationKeepsTotalsVisible() {
        const view = createTemporaryObject(dashboardComponent, testCase, {visible: true, selectedTab: 1});
        verify(view);
        waitForRendering(view.contentItem);
        grabImage(view.contentItem).save("spending-pending-synthetic.png");
        verify(textItem(view.contentItem, "History scan incomplete. Automatically continuing in about a minute…"));
        verify(textItem(view.contentItem, "Today  Unavailable     30 days  $4.00"));
        verify(view.refreshing);
        desktop.costRetryPending = false;
        desktop.costBusy = true;
        verify(textItem(view.contentItem, "Reading local history…"));
        verify(view.refreshing);
        desktop.costBusy = false;
        desktop.spending = Usage.costs(JSON.stringify([{
            provider: "codex", historyCoverageIsEstablished: true, last30DaysCostUSD: 12,
            provenance: "listPriceEstimate", totals: {}
        }]));
        verify(textItem(view.contentItem, "Today  $0.00     30 days  $12.00"));
        verify(!view.refreshing);
        waitForRendering(view.contentItem);
        grabImage(view.contentItem).save("spending-complete-synthetic.png");
    }
}
