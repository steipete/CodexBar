#include "../DesktopController.h"

#include <QDir>
#include <QFile>
#include <QScopeGuard>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QtTest>

class AccountActionsTest : public QObject {
    Q_OBJECT
private slots:
    void nexusMinimumDeadlineFollowsEffectiveSelection() {
        QCOMPARE(DesktopController::usageDeadlineMs("fireworks_nexus", false), 145000);
        QCOMPARE(DesktopController::usageDeadlineMs("all", false), 145000);
        QCOMPARE(DesktopController::usageDeadlineMs("enabled", true, true), 145000);
        QCOMPARE(DesktopController::usageDeadlineMs("enabled", false, true), 60000);
        QCOMPARE(DesktopController::usageDeadlineMs("enabled", false, false), 145000);
        QCOMPARE(DesktopController::usageDeadlineMs("both", true), 60000);
        QCOMPARE(DesktopController::usageDeadlineMs("codex", true), 60000);
    }
    void enabledRefreshReloadsCatalogWithoutChangingSelectionOrAccountScope() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        const auto restore = [](const char *name) {
            const bool wasSet = qEnvironmentVariableIsSet(name);
            const auto value = qgetenv(name);
            return qScopeGuard([=] { wasSet ? qputenv(name, value) : qunsetenv(name); });
        };
        const auto home = restore("HOME");
        const auto config = restore("XDG_CONFIG_HOME");
        const auto catalog = restore("CATALOG_PATH");
        const auto calls = restore("CALLS_PATH");
        const auto fail = restore("CATALOG_FAIL_PATH");
        qputenv("HOME", temporary.path().toUtf8());
        qputenv("XDG_CONFIG_HOME", (temporary.path() + "/config").toUtf8());
        const auto catalogPath = temporary.filePath("catalog.json");
        const auto callsPath = temporary.filePath("calls.log");
        const auto failPath = temporary.filePath("fail-catalog");
        qputenv("CATALOG_PATH", catalogPath.toUtf8());
        qputenv("CALLS_PATH", callsPath.toUtf8());
        qputenv("CATALOG_FAIL_PATH", failPath.toUtf8());
        const auto write = [](const QString &path, const QByteArray &content) {
            QFile file(path);
            return file.open(QIODevice::WriteOnly) && file.write(content) == content.size();
        };
        QVERIFY(write(catalogPath,
            R"([{"provider":"fireworks_nexus","displayName":"Fireworks Nexus","enabled":true},)"
            R"({"provider":"codex","displayName":"Codex","enabled":false}])"));
        const auto fakePath = temporary.filePath("fake-cli");
        const QByteArray script = R"(#!/usr/bin/env python3
import json, os, sys, time
catalog = open(os.environ["CATALOG_PATH"]).read() if os.path.exists(os.environ["CATALOG_PATH"]) else "[]"
if len(sys.argv) > 1 and sys.argv[1] == "config":
    time.sleep(0.4)
    if os.path.exists(os.environ["CATALOG_FAIL_PATH"]):
        sys.exit(1)
    sys.stdout.write(catalog)
    sys.exit(0)
args = sys.argv[1:]
with open(os.environ["CALLS_PATH"], "a") as log:
    log.write(" ".join(args) + chr(10))
rows = []
if "--provider" in args:
    provider = args[args.index("--provider") + 1]
    rows.append({"provider": provider, "usage": {"primary": {"usedPercent": 12, "windowMinutes": 300,
        "resetsAt": "2030-01-01T00:00:00Z"}, "updatedAt": "2026-01-01T00:00:00Z"}})
else:
    for item in json.loads(catalog):
        if item.get("enabled"):
            rows.append({"provider": item["provider"], "usage": {"primary": {"usedPercent": 12,
                "windowMinutes": 300, "resetsAt": "2030-01-01T00:00:00Z"}, "updatedAt": "2026-01-01T00:00:00Z"}})
print(json.dumps(rows))
)";
        QVERIFY(write(fakePath, script));
        QVERIFY(QFile::setPermissions(fakePath,
            QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        DesktopController controller(fakePath);
        QVERIFY(controller.saveSettings(QVariantMap{
            {"provider", "enabled"}, {"accountIndex", 2}, {"allAccounts", true}}));
        const auto entryProviders = [&] {
            QStringList out;
            for (const auto &entry : controller.entries()) out.append(entry.toMap().value("provider").toString());
            return out;
        };
        const auto readCalls = [&] {
            QFile file(callsPath);
            return file.open(QIODevice::ReadOnly) ? QString::fromUtf8(file.readAll()) : QString();
        };
        QTRY_VERIFY_WITH_TIMEOUT(entryProviders().contains("fireworks_nexus"), 8000);
        QTRY_VERIFY_WITH_TIMEOUT(!controller.busy(), 8000);
        QCOMPARE(controller.currentUsageDeadlineMs(), 145000);
        const QString firstCalls = readCalls();
        QVERIFY(firstCalls.contains("usage --format json --json-only --status"));
        QVERIFY(!firstCalls.contains("--provider "));
        QVERIFY(!firstCalls.contains("--all-accounts"));
        QVERIFY(!firstCalls.contains("--account-index"));
        QVERIFY(write(catalogPath,
            R"([{"provider":"fireworks_nexus","displayName":"Fireworks Nexus","enabled":false},)"
            R"({"provider":"codex","displayName":"Codex","enabled":true}])"));
        controller.refresh();
        QTRY_VERIFY_WITH_TIMEOUT(entryProviders() == QStringList{"codex"}, 8000);
        QTRY_VERIFY_WITH_TIMEOUT(!controller.busy(), 8000);
        QCOMPARE(controller.currentUsageDeadlineMs(), 60000);
        QVERIFY(readCalls().count("usage --format json") == 2);
        QVERIFY(write(failPath, QByteArray("1")));
        controller.refresh();
        QTRY_VERIFY_WITH_TIMEOUT(readCalls().count("usage --format json") == 3, 8000);
        QTRY_VERIFY_WITH_TIMEOUT(!controller.busy(), 8000);
        QCOMPARE(controller.currentUsageDeadlineMs(), 145000);
        QCOMPARE(entryProviders(), QStringList{"codex"});
    }
    void onlySupportedActionsReachTheTerminal() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        const QByteArray originalPath = qgetenv("PATH");
        qputenv("HOME", temporary.path().toUtf8());
        qputenv("XDG_CONFIG_HOME", (temporary.path() + "/config").toUtf8());
        qputenv("PATH", temporary.path().toUtf8());
        const auto writeExecutable = [&](const QString &name, const QByteArray &content) {
            QFile file(temporary.filePath(name));
            if (!file.open(QIODevice::WriteOnly) || file.write(content) != content.size()) return false;
            return file.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        };
        QVERIFY(writeExecutable("codex", "#!/bin/sh\nexit 0\n"));
        QVERIFY(writeExecutable("claude", "#!/bin/sh\nexit 0\n"));
        QVERIFY(writeExecutable("fake-cli", "#!/bin/sh\nprintf '[]'\n"));
        qputenv("ACCOUNT_TEST_LOG", temporary.filePath("arguments").toUtf8());
        // Make the create-before-write race deterministic, including on fast runners.
        QVERIFY(writeExecutable("xdg-terminal-exec",
            "#!/bin/sh\nexec > \"$ACCOUNT_TEST_LOG\"\n/bin/sleep 0.2\nprintf '%s\\n' \"$@\"\n"));
        DesktopController controller(temporary.filePath("fake-cli"));
        QVERIFY(!controller.accountAction("codex;anything", "login"));
        QVERIFY(!controller.accountAction("codex", "unrecognized"));
        QVERIFY(!QFile::exists(temporary.filePath("arguments")));
        // The shell's redirect creates the log before printf fills it, so wait for the contents,
        // not just the file.
        const auto logged = [&] {
            QFile file(temporary.filePath("arguments"));
            return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray();
        };
        QVERIFY(controller.accountAction("claude", "login"));
        QTRY_COMPARE(logged(), QByteArray("--hold\n--\n") + temporary.filePath("claude").toUtf8() + "\nauth\nlogin\n");
        QVERIFY(QFile::remove(temporary.filePath("arguments")));
        QVERIFY(controller.accountAction("codex", "logout"));
        QTRY_COMPARE(logged(), QByteArray("--hold\n--\n") + temporary.filePath("codex").toUtf8() + "\nlogout\n");
        qputenv("PATH", originalPath);
    }

    // The tray meter draws the first provider's quota windows, or its monthly spend or credit limit
    // when it reports none, as the macOS menu bar does. Genuine quota windows always win.
    void trayMeterFallsBackToMonthlyLimitWithoutQuotaWindows() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        // Restore the environment even when a check returns early, so later slots keep the real home.
        const auto restore = [](const char *name) {
            const bool wasSet = qEnvironmentVariableIsSet(name);
            const auto value = qgetenv(name);
            return qScopeGuard([=] { wasSet ? qputenv(name, value) : qunsetenv(name); });
        };
        const auto home = restore("HOME");
        const auto config = restore("XDG_CONFIG_HOME");
        const auto fake = restore("FAKE_USAGE");
        qputenv("HOME", temporary.path().toUtf8());
        qputenv("XDG_CONFIG_HOME", (temporary.path() + "/config").toUtf8());
        const auto usage = temporary.filePath("usage.json");
        qputenv("FAKE_USAGE", usage.toUtf8());
        const auto write = [](const QString &path, const QByteArray &content) {
            QFile file(path);
            return file.open(QIODevice::WriteOnly) && file.write(content) == content.size();
        };
        // Synthetic Enterprise response: a monthly credit limit and no percentage quota windows.
        const QByteArray limitOnly = R"([{"provider":"codex","usage":{"providerCost":{"used":38.15399694442749,)"
            R"("limit":1000,"currencyCode":"Credits","period":"Monthly credit limit"}}}])";
        QVERIFY(write(usage, limitOnly));
        QVERIFY(write(temporary.filePath("fake-cli"), "#!/bin/sh\ncat \"$FAKE_USAGE\"\n"));
        QVERIFY(QFile::setPermissions(temporary.filePath("fake-cli"),
            QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        DesktopController controller(temporary.filePath("fake-cli"));
        const auto first = [&] {
            const auto windows = controller.trayWindows();
            return windows.isEmpty() ? QVariantMap() : windows.first().toMap();
        };
        controller.refresh();
        QTRY_COMPARE_WITH_TIMEOUT(first().value("key").toString(), QString("limit"), 15000);
        QCOMPARE(controller.trayWindows().size(), 1);
        QCOMPARE(first().value("remaining").toInt(), 96);
        QCOMPARE(controller.entries().first().toMap().value("windows").toList().size(), 0);

        QVERIFY(write(usage, R"([{"provider":"codex","usage":{"primary":{"usedPercent":40,"windowMinutes":300},)"
            R"("providerCost":{"used":38.15,"limit":1000,"currencyCode":"Credits","period":"Monthly credit limit"}}}])"));
        controller.refresh();
        QTRY_COMPARE_WITH_TIMEOUT(first().value("key").toString(), QString("primary"), 15000);
        QCOMPARE(controller.trayWindows().size(), 1);
        QCOMPARE(first().value("remaining").toInt(), 60);
    }
};

QTEST_GUILESS_MAIN(AccountActionsTest)
#include "tst_accounts.moc"
