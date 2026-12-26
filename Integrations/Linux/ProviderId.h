#pragma once

#include <QRegularExpression>

// Local plugin IDs keep their original spelling. Nexus is a distinct built-in from the CLI catalog.
inline const QRegularExpression &desktopProviderIdPattern() {
    static const QRegularExpression pattern(QStringLiteral("^(?:[a-z0-9-]{1,80}|fireworks_nexus)$"));
    return pattern;
}
