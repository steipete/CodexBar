#pragma once

#include <QRegularExpression>
#include <QString>

// A registered built-in provider may reserve an ID outside the local plugin grammar so it does
// not claim an installed local plugin's saved configuration or approvals. Keep this in sync with
// ProviderInstanceID.isValidLocalID and UsageProvider in Sources/CodexBarCore.
inline bool isAcceptedProviderID(const QString &id) {
    static const QRegularExpression localID(QStringLiteral("^[a-z0-9-]{1,80}$"));
    return id == QStringLiteral("fireworks_nexus") || localID.match(id).hasMatch();
}
