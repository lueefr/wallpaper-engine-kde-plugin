#include "WaywallenControl.hpp"

void WaywallenControl::setWallpaperPropertyString(
    const QString& wallpaperId, const QString& key, const QString& value) {
    if (wallpaperId.isEmpty() || key.isEmpty()) return;
    QByteArray body;
    appendString(body, 1, wallpaperId);
    appendString(body, 2, key);
    appendString(body, 3, value);
    sendRequest(43, body, QStringLiteral("wallpaper_property_set:") + wallpaperId);
}
