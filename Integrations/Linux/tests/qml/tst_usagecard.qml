import QtQuick
import QtQuick.Controls
import QtQuick.Window
import QtTest
import "../../qml" as Desktop
import "../../Shared/Usage.js" as Usage
TestCase {
    name: "UsageCardLayout"
    when: windowShown
    width: 820; height: 700
    QtObject { id: desktop; property var settings: ({showPace: true}) }
    Component { id: card; Desktop.UsageCard {} }
    // A shown window, so a hidden label reads as hidden rather than every label at once.
    Window { id: stage; width: 820; height: 700; visible: true }
    function findText(item, text) {
        if (item.text === text) return item;
        for (var i = 0; i < item.children.length; ++i) {
            var found = findText(item.children[i], text);
            if (found) return found;
        }
        return null;
    }
    function visibleTexts(item, result) {
        result = result || [];
        if (!item.visible) return result;
        if (typeof item.text === "string" && item.text !== "") result.push(item.text);
        for (var i = 0; i < item.children.length; ++i) visibleTexts(item.children[i], result);
        return result;
    }
    // Synthetic Enterprise responses: a monthly limit and no percentage quota windows.
    function enterprise(provider, cost) {
        return Usage.rows(JSON.stringify({provider: provider, usage: {providerCost: cost}}), false)[0];
    }
    function test_planStaysHorizontal() {
        for (var width of [440, 780]) {
            var item = createTemporaryObject(card, this, {width: width,
                entry: {provider: "codex", plan: "prolite", windows: []}});
            verify(item);
            wait(30);
            var plan = findText(item, "prolite");
            verify(plan);
            verify(plan.width >= plan.implicitWidth);
            compare(plan.lineCount, 1);
            verify(plan.mapToItem(item, 0, 0).x + plan.width <= item.width);
        }
    }
    function test_creditLimitShowsAmountsAndReset() {
        var item = createTemporaryObject(card, stage.contentItem, {width: 600, entry: enterprise("codex", {
            used: 38.15399694442749, limit: 1000, currencyCode: "Credits", period: "Monthly credit limit",
            resetsAt: "2099-01-01T00:00:00Z"})});
        verify(item);
        wait(30);
        var texts = visibleTexts(item);
        verify(texts.indexOf("Monthly credit limit") !== -1, texts);
        verify(texts.indexOf("38.2 of 1,000 credits used") !== -1, texts);
        verify(texts.indexOf("96% left") !== -1, texts);
        verify(texts.some(function(text) { return text.indexOf("Resets in ") === 0; }), texts);
        verify(texts.indexOf("No quota windows reported.") === -1, texts);
        verify(texts.indexOf("Reset time unavailable") === -1, texts);
    }
    function test_spendLimitWithoutResetHasNoResetLine() {
        var item = createTemporaryObject(card, stage.contentItem, {width: 600, entry: enterprise("claude", {
            used: 97.98, limit: 1000, currencyCode: "USD", period: "Spend limit"})});
        verify(item);
        wait(30);
        var texts = visibleTexts(item);
        verify(texts.indexOf("Spend limit") !== -1, texts);
        verify(texts.indexOf("$97.98 of $1,000.00 used") !== -1, texts);
        verify(texts.indexOf("90% left") !== -1, texts);
        verify(texts.indexOf("Reset time unavailable") === -1, texts);
        verify(texts.indexOf("No quota windows reported.") === -1, texts);
    }
    function test_quotaWindowStillReportsMissingReset() {
        var item = createTemporaryObject(card, stage.contentItem, {width: 600, entry: {provider: "codex", plan: "",
            windows: [{key: "primary", label: "Session", remaining: 60, resetsAt: "", pace: ""}]}});
        verify(item);
        wait(30);
        var texts = visibleTexts(item);
        verify(texts.indexOf("Reset time unavailable") !== -1, texts);
    }
    function test_creditsShowCapRemainderRounded() {
        var entry = Usage.rows(JSON.stringify({provider: "codex", credits: {remaining: 0,
            codexCreditLimit: {used: 38.15399694442749, limit: 1000, remaining: 961.8460030555725}},
            usage: {providerCost: {used: 38.15399694442749, limit: 1000, currencyCode: "Credits",
                period: "Monthly credit limit"}}}), false)[0];
        var item = createTemporaryObject(card, stage.contentItem, {width: 600, entry: entry});
        verify(item);
        wait(30);
        var texts = visibleTexts(item);
        verify(texts.indexOf("Credits: 961.8") !== -1, texts);
    }
    function test_balanceWithoutLimitKeepsMissingQuotaMessage() {
        var item = createTemporaryObject(card, stage.contentItem, {width: 600, entry: enterprise("codex", {
            used: 0, limit: 0, currencyCode: "Credits", period: "Extra usage"})});
        verify(item);
        wait(30);
        var texts = visibleTexts(item);
        verify(texts.indexOf("No quota windows reported.") !== -1, texts);
        verify(texts.indexOf("Extra usage") === -1, texts);
    }
}
