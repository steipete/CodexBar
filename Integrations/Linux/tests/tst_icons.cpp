#include "../ProviderIconProvider.h"
#include "../TrayIcon.h"
#include <QtTest>

class ProviderIconsTest : public QObject {
    Q_OBJECT
private slots:
    void trayMetersDistinguishAbsentWindowsFromZeroRemaining() {
        const QVariantMap settings{{"quotaDisplay", "remaining"}, {"warningColors", false}};
        const QVariantMap quota{{"remaining", 52.0}};
        const QColor highlight("#318ac7");
        const auto single = trayMeterPixmap({quota}, settings, false, highlight).toImage();
        QVERIFY(single.pixelColor(32, 32).alpha() > 0);
        QCOMPARE(single.pixelColor(32, 16).alpha(), 0);
        const auto two = trayMeterPixmap({quota, QVariantMap{{"remaining", 0.0}}},
                                         settings, false, highlight).toImage();
        QVERIFY(two.pixelColor(32, 16).alpha() > 0);
        QCOMPARE(two.pixelColor(32, 44), QColor("#777777"));
        const auto missing = trayMeterPixmap({}, settings, false, highlight).toImage();
        QCOMPARE(missing.pixelColor(32, 16), QColor("#777777"));
        QCOMPARE(missing.pixelColor(32, 44), QColor("#777777"));
    }
    void missingAssetUsesVisibleMonogram() {
        ProviderIconProvider provider;
        for (const auto &name : {"openai", "azure-openai", "alibabatokenplan", "moonshot"}) {
            QSize size;
            const auto image = provider.requestImage(QString(name) + "?color=fefefe", &size, QSize(36, 36));
            QVERIFY2(!image.isNull(), name);
            QCOMPARE(size, QSize(36, 36));
            bool foreground = false;
            bool background = false;
            for (int y = 0; y < image.height(); ++y) {
                for (int x = 0; x < image.width(); ++x) {
                    const auto pixel = image.pixelColor(x, y);
                    foreground |= pixel.alpha() > 200 && pixel.lightness() < 40;
                    background |= pixel.alpha() > 200 && pixel.lightness() > 240;
                }
            }
            QVERIFY2(foreground, name);
            QVERIFY2(background, name);
        }
    }
    void existingAssetKeepsTintAndInvalidNamesStayEmpty() {
        ProviderIconProvider provider;
        const auto image = provider.requestImage("codex?color=123456", nullptr, QSize(48, 48));
        QVERIFY(!image.isNull());
        QCOMPARE(image.size(), QSize(48, 48));
        bool tinted = false;
        for (int y = 0; y < image.height(); ++y)
            for (int x = 0; x < image.width(); ++x)
                tinted |= image.pixelColor(x, y) == QColor("#123456");
        QVERIFY(tinted);
        const auto nexus = provider.requestImage("fireworks_nexus?color=123456", nullptr, QSize(48, 48));
        QVERIFY(!nexus.isNull());
        QCOMPARE(nexus.size(), QSize(48, 48));
        bool nexusTinted = false;
        for (int y = 0; y < nexus.height(); ++y)
            for (int x = 0; x < nexus.width(); ++x)
                nexusTinted |= nexus.pixelColor(x, y) == QColor("#123456");
        QVERIFY(nexusTinted);
        QVERIFY(provider.requestImage("../outside", nullptr, QSize(36, 36)).isNull());
        QVERIFY(provider.requestImage("other_provider", nullptr, QSize(36, 36)).isNull());
    }
};

QTEST_MAIN(ProviderIconsTest)
#include "tst_icons.moc"
