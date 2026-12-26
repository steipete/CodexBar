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
    void nexusCatalogEntryCanBeSavedDirectlyAndInACustomList() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        const auto originalConfig = qgetenv("XDG_CONFIG_HOME");
        const auto restore = qScopeGuard([&] {
            if (originalConfig.isNull()) qunsetenv("XDG_CONFIG_HOME");
            else qputenv("XDG_CONFIG_HOME", originalConfig);
        });
        qputenv("XDG_CONFIG_HOME", temporary.path().toUtf8());
        QFile cli(temporary.filePath("fake-cli"));
        QVERIFY(cli.open(QIODevice::WriteOnly));
        cli.write("#!/bin/sh\n"
                  "if [ \"$1\" = config ]; then\n"
                  "  echo '[{\"provider\":\"fireworks_nexus\",\"displayName\":\"Fireworks Nexus\"},"
                  "{\"provider\":\"unknown_plugin\",\"displayName\":\"Invalid\"}]'\n"
                  "else echo '[]'; fi\n");
        cli.close();
        QVERIFY(cli.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));

        const QString id = "fireworks_nexus";
        const QStringList order{"fireworks", id};
        {
            DesktopController controller(cli.fileName());
            QTRY_COMPARE(controller.providers().size(), 1);
            QCOMPARE(controller.providers().first().toMap().value("provider").toString(), id);
            QVERIFY(!controller.saveSettings({{"provider", "unknown_plugin"}}));
            QVERIFY(controller.saveSettings({{"provider", id}}));
            QVERIFY(controller.saveSettings({{"provider", "custom"}, {"providerOrder", order}}));
        }
        DesktopController restored(cli.fileName());
        QCOMPARE(restored.settings().value("provider").toString(), QString("custom"));
        QCOMPARE(restored.settings().value("providerOrder").toStringList(), order);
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
