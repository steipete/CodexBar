import QtQuick
import QtTest
import "../../Shared/Usage.js" as Usage

TestCase {
    name: "UsageFormat"
    function test_onlyIncompleteCodexHistoryContinues() {
        function pending(row) { return Usage.costs(JSON.stringify([row]))[0].codexHistoryPending; }
        verify(pending({provider: "codex", historyCoverageIsEstablished: false}));
        verify(!pending({provider: "codex", historyCoverageIsEstablished: true}));
        verify(!pending({provider: "codex"}));
        verify(!pending({provider: "codex", historyCoverageIsEstablished: false, error: "Synthetic failure"}));
        verify(!pending({provider: "claude", historyCoverageIsEstablished: false}));
    }
    function test_providerDisplayNames() {
        compare(Usage.providerName("fireworks_nexus"), "Fireworks Nexus");
        compare(Usage.providerName("codex"), "Codex");
    }
    function test_nexusCommandTimeout() {
        var nexus = Usage.command({provider: "fireworks_nexus", executable: "codexbar"});
        compare(nexus[0], "timeout");
        compare(nexus[1], "--kill-after=5");
        compare(nexus[2], "135");
        compare(Usage.command({provider: "custom", executable: "codexbar"})[2], "60");
        compare(Usage.command({provider: "codex", executable: "codexbar"})[2], "60");
    }
    function test_nexusWindowTitlesKeepCadence() {
        var rows = Usage.rows(JSON.stringify([{
            provider: "fireworks_nexus",
            rateWindowLabels: {primary: "Session", secondary: "Trial"},
            usage: {
                primary: {usedPercent: 52, windowMinutes: 300, resetsAt: "2030-01-01T00:00:00Z"},
                secondary: {usedPercent: 30, windowMinutes: 11520, resetsAt: "2030-01-08T00:00:00Z"}
            }
        }]), false);
        compare(rows[0].windows[0].label, "Session");
        compare(rows[0].windows[0].minutes, 300);
        compare(rows[0].windows[1].label, "Trial");
        compare(rows[0].windows[1].minutes, 11520);
        rows = Usage.rows(JSON.stringify([{
            provider: "fireworks_nexus",
            rateWindowLabels: {primary: "Session", secondary: "Monthly"},
            usage: {secondary: {usedPercent: 30, windowMinutes: 11520, resetsAt: "2030-01-31T00:00:00Z"}}
        }]), false);
        compare(rows[0].windows[0].label, "Monthly");
        compare(rows[0].windows[0].minutes, 11520);
    }
    function test_tokenGrouping_data() {
        return [
            {tag: "billions", value: 2992687053, expected: "2,992,687,053"},
            {tag: "input", value: 2979214406, expected: "2,979,214,406"},
            {tag: "output", value: 13472647, expected: "13,472,647"},
            {tag: "small", value: 999, expected: "999"},
            {tag: "boundary", value: 1000, expected: "1,000"},
            {tag: "rounding", value: 999.6, expected: "1,000"},
            {tag: "zero", value: 0, expected: "0"},
            {tag: "missing", value: null, expected: "—"}
        ];
    }
    function test_tokenGrouping(data) {
        compare(Usage.count(data.value), data.expected);
    }
}
