#pragma once

#include <QColor>
#include <QPainter>
#include <QPixmap>
#include <QVariant>

inline QPixmap trayMeterPixmap(const QVariantList &windows, const QVariantMap &settings,
                              bool stale, const QColor &highlight) {
    QPixmap pixmap(64, 64); pixmap.fill(Qt::transparent);
    QPainter painter(&pixmap); painter.setRenderHint(QPainter::Antialiasing);
    painter.setPen(Qt::NoPen);
    const int trackCount = windows.size() == 1 ? 1 : 2;
    for (int index = 0; index < trackCount; ++index) {
        const qreal top = trackCount == 1 ? (pixmap.height() - 15) / 2.0 : 12 + index * 25;
        const QRectF track(5, top, 54, 15);
        painter.setBrush(QColor("#777777")); painter.drawRoundedRect(track, 4, 4);
        if (index >= windows.size()) continue;
        const double remaining = qBound(0.0, windows[index].toMap().value("remaining").toDouble(), 100.0);
        const bool warning = settings.value("warningColors").toBool() &&
            remaining <= settings.value("notifyThreshold").toInt();
        painter.setBrush(stale ? QColor("#aaaaaa") : warning ? QColor("#e59642") : highlight);
        const double value = settings.value("quotaDisplay") == "used" ? 100 - remaining : remaining;
        painter.drawRoundedRect(QRectF(track.x(), track.y(), track.width() * value / 100, track.height()), 4, 4);
    }
    painter.end();
    return pixmap;
}
