#include "WaywallenControl.hpp"

#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QUrl>
#include <QWebSocketProtocol>
#include <algorithm>
#include <limits>

namespace
{
constexpr quint16 kControlPort = 49273;

QString text(const QByteArray& value) {
    return QString::fromUtf8(value.constData(), value.size());
}

QString propertyText(const QJsonValue& value) {
    if (value.isString()) return value.toString();
    if (value.isBool()) return value.toBool() ? QStringLiteral("true") : QStringLiteral("false");
    if (value.isDouble()) return QString::number(value.toDouble(), 'g', 15);
    if (value.isNull() || value.isUndefined()) return {};
    if (value.isArray()) return QString::fromUtf8(QJsonDocument(value.toArray()).toJson(QJsonDocument::Compact));
    return QString::fromUtf8(QJsonDocument(value.toObject()).toJson(QJsonDocument::Compact));
}

QVariant parseOverride(const QString& type, const QString& value, const QVariant& fallback) {
    if (type == QStringLiteral("bool")) {
        if (value.compare(QStringLiteral("true"), Qt::CaseInsensitive) == 0 || value == QStringLiteral("1"))
            return true;
        if (value.compare(QStringLiteral("false"), Qt::CaseInsensitive) == 0 || value == QStringLiteral("0"))
            return false;
        return fallback;
    }
    if (type == QStringLiteral("slider") || type == QStringLiteral("number") ||
        type == QStringLiteral("integer") || type == QStringLiteral("u32") ||
        type == QStringLiteral("i32")) {
        bool ok = false;
        const double number = value.toDouble(&ok);
        return ok ? QVariant(number) : fallback;
    }
    if (type == QStringLiteral("color")) {
        const QJsonDocument document = QJsonDocument::fromJson(value.toUtf8());
        if (document.isArray()) return document.array().toVariantList();
        QString normalized = value;
        normalized.remove(QLatin1Char('['));
        normalized.remove(QLatin1Char(']'));
        const auto parts = normalized.split(QRegularExpression(QStringLiteral("[,\\s]+")), Qt::SkipEmptyParts);
        QVariantList channels;
        for (const auto& part : parts) {
            bool ok = false;
            const double channel = part.toDouble(&ok);
            if (!ok) return fallback;
            channels.push_back(channel);
        }
        return channels.size() >= 3 ? QVariant(channels) : fallback;
    }
    return value;
}
} // namespace

WaywallenControl::WaywallenControl(QObject* parent)
    : QObject(parent) {
    m_retryTimer.setSingleShot(true);
    m_retryTimer.setInterval(1500);
    connect(&m_retryTimer, &QTimer::timeout, this, &WaywallenControl::retryConnection);
    connect(&m_socket, &QWebSocket::connected, this, &WaywallenControl::onConnected);
    connect(&m_socket, &QWebSocket::disconnected, this, &WaywallenControl::onDisconnected);
    connect(&m_socket, &QWebSocket::binaryMessageReceived,
            this, &WaywallenControl::onBinaryMessage);
    connect(&m_socket,
            QOverload<QAbstractSocket::SocketError>::of(&QWebSocket::error),
            this,
            &WaywallenControl::onSocketError);
}

bool WaywallenControl::readVarint(const uchar*& cursor, const uchar* end, quint64& value) {
    value = 0;
    for (int shift = 0; shift < 70; shift += 7) {
        if (cursor >= end) return false;
        const quint8 byte = *cursor++;
        if (shift == 63 && (byte & 0xfe) != 0) return false;
        value |= quint64(byte & 0x7f) << shift;
        if ((byte & 0x80) == 0) return true;
    }
    return false;
}

bool WaywallenControl::decodeFields(const QByteArray& data, QVector<Field>& result) {
    result.clear();
    const auto* cursor = reinterpret_cast<const uchar*>(data.constData());
    const auto* end = cursor + data.size();
    while (cursor < end) {
        const auto* fieldStart = cursor;
        quint64 key = 0;
        if (!readVarint(cursor, end, key) || key == 0) return false;
        Field field;
        field.number = quint32(key >> 3);
        field.wire = quint8(key & 0x07);
        if (field.number == 0) return false;

        switch (field.wire) {
        case 0:
            if (!readVarint(cursor, end, field.integer)) return false;
            break;
        case 1:
            if (end - cursor < 8) return false;
            cursor += 8;
            break;
        case 2: {
            quint64 length = 0;
            if (!readVarint(cursor, end, length) || length > quint64(end - cursor)) return false;
            field.bytes = QByteArray(reinterpret_cast<const char*>(cursor), qsizetype(length));
            cursor += length;
            break;
        }
        case 5:
            if (end - cursor < 4) return false;
            cursor += 4;
            break;
        default:
            return false;
        }
        field.raw = QByteArray(reinterpret_cast<const char*>(fieldStart),
                               qsizetype(cursor - fieldStart));
        result.push_back(std::move(field));
    }
    return true;
}

void WaywallenControl::appendVarint(QByteArray& output, quint64 value) {
    while (value >= 0x80) {
        output.append(char((value & 0x7f) | 0x80));
        value >>= 7;
    }
    output.append(char(value));
}

void WaywallenControl::appendKey(QByteArray& output, quint32 number, quint8 wire) {
    appendVarint(output, (quint64(number) << 3) | wire);
}

void WaywallenControl::appendInteger(QByteArray& output, quint32 number, quint64 value) {
    appendKey(output, number, 0);
    appendVarint(output, value);
}

void WaywallenControl::appendString(QByteArray& output, quint32 number, const QString& value) {
    appendBytes(output, number, value.toUtf8());
}

void WaywallenControl::appendBytes(QByteArray& output, quint32 number, const QByteArray& value) {
    appendKey(output, number, 2);
    appendVarint(output, quint64(value.size()));
    output.append(value);
}

const WaywallenControl::Field* WaywallenControl::findField(
    const QVector<Field>& fields, quint32 number) {
    for (const auto& field : fields) {
        if (field.number == number) return &field;
    }
    return nullptr;
}

QByteArray WaywallenControl::replaceField(
    const QByteArray& message, quint32 number, const QByteArray& replacement) {
    QVector<Field> fields;
    if (!decodeFields(message, fields)) return message;
    QByteArray output;
    bool inserted = false;
    for (const auto& field : fields) {
        if (field.number == number) {
            if (!inserted) {
                output.append(replacement);
                inserted = true;
            }
        } else {
            output.append(field.raw);
        }
    }
    if (!inserted) output.append(replacement);
    return output;
}

QString WaywallenControl::stringField(const QVector<Field>& fields, quint32 number) {
    const auto* field = findField(fields, number);
    return field && field->wire == 2 ? text(field->bytes) : QString();
}

quint64 WaywallenControl::integerField(
    const QVector<Field>& fields, quint32 number, quint64 fallback) {
    const auto* field = findField(fields, number);
    return field && field->wire == 0 ? field->integer : fallback;
}

QString WaywallenControl::imageUrl(const QString& value) {
    if (value.isEmpty()) return {};
    const QUrl url(value);
    if (url.isValid() && !url.scheme().isEmpty()) return value;
    const QFileInfo info(value);
    return info.exists() ? QUrl::fromLocalFile(info.absoluteFilePath()).toString() : value;
}

QVariant WaywallenControl::parsePropertyValue(const QString& type, const QVariant& value) {
    if (type == QStringLiteral("bool")) {
        if (value.metaType().id() == QMetaType::Bool) return value;
        const auto string = value.toString();
        return string.compare(QStringLiteral("true"), Qt::CaseInsensitive) == 0 ||
               string == QStringLiteral("1");
    }
    if (type == QStringLiteral("slider") || type == QStringLiteral("number") ||
        type == QStringLiteral("integer") || type == QStringLiteral("u32") ||
        type == QStringLiteral("i32")) {
        bool ok = false;
        const double number = value.toDouble(&ok);
        return ok ? QVariant(number) : QVariant(0.0);
    }
    if (type == QStringLiteral("color") && value.metaType().id() != QMetaType::QVariantList)
        return parseOverride(type, value.toString(), QVariantList {0.0, 0.0, 0.0, 1.0});
    return value;
}

QVariantMap WaywallenControl::wallpaperFromFields(const QVector<Field>& fields) {
    QVariantMap result;
    const QString id = stringField(fields, 1);
    const QString preview = stringField(fields, 5);
    result.insert(QStringLiteral("id"), id);
    result.insert(QStringLiteral("name"), stringField(fields, 2));
    result.insert(QStringLiteral("type"), stringField(fields, 3));
    result.insert(QStringLiteral("resource"), stringField(fields, 4));
    result.insert(QStringLiteral("preview"), imageUrl(preview));
    result.insert(QStringLiteral("size"), qlonglong(integerField(fields, 7)));
    result.insert(QStringLiteral("width"), quint32(integerField(fields, 8)));
    result.insert(QStringLiteral("height"), quint32(integerField(fields, 9)));
    result.insert(QStringLiteral("rating"), stringField(fields, 10));
    result.insert(QStringLiteral("description"), stringField(fields, 14));
    result.insert(QStringLiteral("externalId"), stringField(fields, 15));
    const bool layoutOverrideSet = integerField(fields, 17) != 0;
    quint32 layoutMode = 0;
    if (const auto* layout = findField(fields, 16); layout && layout->wire == 2) {
        QVector<Field> layoutFields;
        if (decodeFields(layout->bytes, layoutFields))
            layoutMode = quint32(integerField(layoutFields, 1));
    }
    result.insert(QStringLiteral("layoutOverrideSet"), layoutOverrideSet);
    result.insert(QStringLiteral("layoutMode"), layoutMode);

    QVariantList tags;
    for (const auto& field : fields) {
        if (field.number == 11 && field.wire == 2) tags.push_back(text(field.bytes));
    }
    result.insert(QStringLiteral("tags"), tags);
    return result;
}

void WaywallenControl::setConnected(bool value) {
    if (m_connected == value) return;
    m_connected = value;
    emit connectedChanged();
}

void WaywallenControl::setError(const QString& value) {
    if (m_error == value) return;
    m_error = value;
    emit errorChanged();
}

void WaywallenControl::updateBusy() {
    emit busyChanged();
}

void WaywallenControl::connectToDaemon() {
    m_started = true;
    if (m_connected || m_socket.state() == QAbstractSocket::ConnectingState ||
        m_socket.state() == QAbstractSocket::ConnectedState) {
        return;
    }
    m_retryTimer.stop();
    setError({});
    const QUrl endpoint(QStringLiteral("ws://127.0.0.1:%1/").arg(kControlPort));
    m_socket.open(endpoint);
}

void WaywallenControl::retryConnection() {
    if (!m_connected) connectToDaemon();
}

void WaywallenControl::onConnected() {
    m_retryTimer.stop();
    setConnected(true);
    setError({});
    m_started = true;
    refresh();
}

void WaywallenControl::onDisconnected() {
    setConnected(false);
    m_pending.clear();
    updateBusy();
    if (m_started) m_retryTimer.start();
}

void WaywallenControl::onSocketError(QAbstractSocket::SocketError) {
    if (!m_connected) {
        setError(m_socket.errorString());
        if (m_started && !m_retryTimer.isActive()) m_retryTimer.start();
    } else {
        setError(m_socket.errorString());
    }
}

void WaywallenControl::sendRequest(
    quint32 payloadTag, const QByteArray& payload, const QString& operation) {
    if (!m_connected || m_socket.state() != QAbstractSocket::ConnectedState) {
        setError(tr("The Waywallen background service is not connected."));
        connectToDaemon();
        return;
    }

    const bool wasBusy = busy();
    const quint64 requestId = m_nextRequestId++;
    QByteArray request;
    appendInteger(request, 1, requestId);
    appendBytes(request, payloadTag, payload);
    m_pending.insert(requestId, operation);
    if (!wasBusy) updateBusy();

    // The control protocol sends a bare Request from the client. Only
    // daemon-to-client messages are wrapped in ServerFrame.
    if (m_socket.sendBinaryMessage(request) < 0) {
        m_pending.remove(requestId);
        updateBusy();
        setError(m_socket.errorString());
    }
}

void WaywallenControl::refresh() {
    if (!m_connected) {
        connectToDaemon();
        return;
    }
    setError({});
    m_autoDetectRequested = false;
    m_scanRequested = false;
    sendRequest(23, {}, QStringLiteral("display_list"));
    sendRequest(26, {}, QStringLiteral("library_list"));
    sendRequest(19, {}, QStringLiteral("wallpaper_list"));
    sendRequest(50, QByteArray::fromHex("0801"), QStringLiteral("remote_availability"));
    sendRequest(18, {}, QStringLiteral("renderer_plugin_list"));
    sendRequest(24, {}, QStringLiteral("settings_get"));
}

void WaywallenControl::refreshWallpapers() {
    if (!m_connected) {
        connectToDaemon();
        return;
    }
    sendRequest(19, {}, QStringLiteral("wallpaper_list"));
}

void WaywallenControl::scanLibraries() {
    if (!m_connected) {
        connectToDaemon();
        return;
    }
    sendRequest(20, {}, QStringLiteral("wallpaper_scan"));
}

void WaywallenControl::loadWallpaper(const QString& wallpaperId) {
    if (wallpaperId.isEmpty()) return;
    m_selectedWallpaperId = wallpaperId;
    QByteArray body;
    appendString(body, 1, wallpaperId);
    sendRequest(42, body, QStringLiteral("wallpaper_get"));
}

void WaywallenControl::selectWallpaper(const QString& wallpaperId) {
    for (auto& item : m_wallpapers) {
        auto map = item.toMap();
        if (map.value(QStringLiteral("id")).toString() == wallpaperId) {
            map.insert(QStringLiteral("selected"), true);
            item = map;
        } else {
            map.insert(QStringLiteral("selected"), false);
            item = map;
        }
    }
    emit wallpapersChanged();
}

void WaywallenControl::applyWallpaper(
    const QString& wallpaperId, const QVariantList& displayIds) {
    if (wallpaperId.isEmpty()) return;
    QByteArray body;
    appendString(body, 1, wallpaperId);

    // An empty target list intentionally means all active displays/canvases.
    for (const auto& value : displayIds) {
        bool ok = false;
        const quint64 displayId = value.toULongLong(&ok);
        if (!ok || displayId == 0) continue;
        QByteArray target;
        appendInteger(target, 1, displayId);
        appendBytes(body, 5, target);
    }
    sendRequest(22, body, QStringLiteral("wallpaper_apply"));
}

void WaywallenControl::setWallpaperProperty(
    const QString& wallpaperId, const QString& key, const QVariant& value) {
    if (wallpaperId.isEmpty() || key.isEmpty()) return;
    QByteArray body;
    appendString(body, 1, wallpaperId);
    appendString(body, 2, key);
    QString wireValue;
    const int valueType = value.metaType().id();
    if (valueType == QMetaType::Bool)
        wireValue = value.toBool() ? QStringLiteral("true") : QStringLiteral("false");
    else if (valueType == QMetaType::Double || valueType == QMetaType::Float ||
             valueType == QMetaType::Int || valueType == QMetaType::UInt ||
             valueType == QMetaType::LongLong || valueType == QMetaType::ULongLong)
        wireValue = QString::number(value.toDouble(), 'g', 15);
    else
        wireValue = value.toString();
    appendString(body, 3, wireValue);
    sendRequest(43, body, QStringLiteral("wallpaper_property_set:") + wallpaperId);
}

void WaywallenControl::resetWallpaperProperty(
    const QString& wallpaperId, const QString& key) {
    if (wallpaperId.isEmpty() || key.isEmpty()) return;
    QByteArray body;
    appendString(body, 1, wallpaperId);
    appendString(body, 2, key);
    appendInteger(body, 4, 1);
    sendRequest(43, body, QStringLiteral("wallpaper_property_set:") + wallpaperId);
}

void WaywallenControl::setWallpaperLayout(const QString& wallpaperId, int fillMode) {
    if (wallpaperId.isEmpty()) return;
    if (fillMode != 1 && fillMode != 2 && fillMode != 7) {
        setError(tr("Unsupported display scaling mode."));
        return;
    }
    QByteArray layout;
    appendInteger(layout, 1, quint64(fillMode));
    QByteArray body;
    appendString(body, 1, wallpaperId);
    appendBytes(body, 3, layout);
    sendRequest(59, body, QStringLiteral("wallpaper_layout_set:") + wallpaperId);
}

void WaywallenControl::setVideoSetting(const QString& key, const QVariant& value) {
    if (key.isEmpty() || !m_videoSchema.contains(key)) return;
    if (!m_settingsLoaded || !m_hasGlobalSettings) {
        setError(tr("Video renderer settings have not been loaded yet."));
        return;
    }

    QString wireValue;
    if (value.metaType().id() == QMetaType::Bool)
        wireValue = value.toBool() ? QStringLiteral("true") : QStringLiteral("false");
    else
        wireValue = value.toString();
    m_pluginSettings[QStringLiteral("waywallen-video")].insert(key, wireValue);

    saveSettings(QStringLiteral("video_setting_set:") + key);
}

void WaywallenControl::setGlobalSetting(const QString& key, const QVariant& value) {
    if (!m_settingsLoaded || !m_hasGlobalSettings || key.isEmpty()) {
        setError(tr("Global settings have not been loaded yet."));
        return;
    }
    QVariantMap updated = m_globalSettingsMap;
    QByteArray replacement;
    bool valid = true;
    const bool boolean = value.toBool();

    if (key == QStringLiteral("queue_mode")) {
        const QString mode = value.toString();
        if (mode != QStringLiteral("sequential") &&
            mode != QStringLiteral("shuffle") &&
            mode != QStringLiteral("random")) valid = false;
        else {
            updated.insert(key, mode);
            appendString(replacement, 11, mode);
            m_globalSettings = replaceField(m_globalSettings, 11, replacement);
        }
    } else if (key == QStringLiteral("rotation_secs")) {
        const uint seconds = qBound(0u, value.toUInt(), 86400u);
        updated.insert(key, seconds);
        appendInteger(replacement, 12, seconds);
        m_globalSettings = replaceField(m_globalSettings, 12, replacement);
    } else if (key == QStringLiteral("audio_fade_ms")) {
        const uint milliseconds = qBound(0u, value.toUInt(), 10000u);
        updated.insert(key, milliseconds);
        appendInteger(replacement, 17, milliseconds);
        m_globalSettings = replaceField(m_globalSettings, 17, replacement);
    } else if (key == QStringLiteral("plugin_update_notifications")) {
        updated.insert(key, boolean);
        appendInteger(replacement, 18, boolean ? 0 : 1);
        m_globalSettings = replaceField(m_globalSettings, 18, replacement);
    } else if (key == QStringLiteral("duplicate_renderers_for_same_wallpaper") ||
               key == QStringLiteral("mute_when_other_audio") ||
               key == QStringLiteral("audio_capture_enabled") ||
               key == QStringLiteral("pointer_forwarding_enabled") ||
               key == QStringLiteral("hide_tray_icon") ||
               key == QStringLiteral("debug_logging_enabled")) {
        const QHash<QString, quint32> tags {
            {QStringLiteral("duplicate_renderers_for_same_wallpaper"), 19},
            {QStringLiteral("mute_when_other_audio"), 21},
            {QStringLiteral("audio_capture_enabled"), 22},
            {QStringLiteral("pointer_forwarding_enabled"), 25},
            {QStringLiteral("hide_tray_icon"), 26},
            {QStringLiteral("debug_logging_enabled"), 27}
        };
        updated.insert(key, boolean);
        appendInteger(replacement, tags.value(key), boolean ? 1 : 0);
        m_globalSettings = replaceField(m_globalSettings, tags.value(key), replacement);
    } else if (key == QStringLiteral("master_audio_enabled") ||
               key == QStringLiteral("master_volume")) {
        if (key == QStringLiteral("master_audio_enabled")) updated.insert(key, boolean);
        else updated.insert(key, qBound(0, value.toInt(), 100));
        QByteArray renderer;
        appendInteger(renderer, 1, updated.value(QStringLiteral("master_audio_enabled"), true).toBool() ? 1 : 0);
        appendInteger(renderer, 2, updated.value(QStringLiteral("master_volume"), 100).toUInt());
        const QString output = updated.value(QStringLiteral("audio_output")).toString();
        if (!output.isEmpty()) appendString(renderer, 3, output);
        appendBytes(replacement, 20, renderer);
        m_globalSettings = replaceField(m_globalSettings, 20, replacement);
    } else valid = false;

    if (!valid) {
        setError(tr("Unsupported global setting: %1").arg(key));
        return;
    }
    m_globalSettingsMap = updated;
    emit globalSettingsChanged();
    saveSettings(QStringLiteral("global_setting_set:") + key);
}

void WaywallenControl::saveSettings(const QString& operation) {
    QByteArray body;
    appendBytes(body, 1, m_globalSettings);
    for (auto plugin = m_pluginSettings.cbegin(); plugin != m_pluginSettings.cend(); ++plugin) {
        QByteArray values;
        for (auto setting = plugin.value().cbegin(); setting != plugin.value().cend(); ++setting) {
            QByteArray mapEntry;
            appendString(mapEntry, 1, setting.key());
            appendString(mapEntry, 2, setting.value());
            appendBytes(values, 1, mapEntry);
        }
        QByteArray pluginSettings;
        appendBytes(pluginSettings, 1, values);
        QByteArray pluginEntry;
        appendString(pluginEntry, 1, plugin.key());
        appendBytes(pluginEntry, 2, pluginSettings);
        appendBytes(body, 2, pluginEntry);
    }
    sendRequest(25, body, operation);
}

void WaywallenControl::searchWorkshop(const QString& query) {
    searchWorkshop(query, QString(), {}, {}, {}, false);
}

void WaywallenControl::searchWorkshop(
    const QString& query, const QString& sortKey,
    const QVariantList& requiredTags, const QVariantList& excludedTags,
    const QVariantMap& filterMatchModes, bool append) {
    if (!m_connected) {
        connectToDaemon();
        return;
    }
    if (m_sourceId.isEmpty()) {
        setError(tr("The Wallpaper Engine Workshop source is not available."));
        return;
    }
    if (append && !m_workshopHasMore) return;

    QByteArray body;
    appendString(body, 1, m_sourceId);
    appendString(body, 2, query);
    appendString(body, 3, sortKey);
    if (!append) m_workshopPage = 1;
    else ++m_workshopPage;
    appendInteger(body, 4, m_workshopPage);
    for (const auto& value : requiredTags) appendString(body, 5, value.toString());
    for (auto it = filterMatchModes.cbegin(); it != filterMatchModes.cend(); ++it) {
        QByteArray entry;
        appendString(entry, 1, it.key());
        appendString(entry, 2, it.value().toString());
        appendBytes(body, 7, entry);
    }
    for (const auto& value : excludedTags) appendString(body, 8, value.toString());

    m_workshopAppend = append;
    if (!append) {
        m_workshopHasMore = false;
        m_workshopDetails.clear();
        m_selectedWorkshopId.clear();
        emit workshopDetailsChanged();
        emit workshopHasMoreChanged();
    }
    sendRequest(51, body, QStringLiteral("remote_search"));
}

void WaywallenControl::loadWorkshopDetails(const QString& itemId) {
    if (itemId.isEmpty() || m_sourceId.isEmpty()) return;
    m_selectedWorkshopId = itemId;
    m_workshopDetails.clear();
    for (const auto& item : m_workshopItems) {
        const QVariantMap candidate = item.toMap();
        if (candidate.value(QStringLiteral("id")).toString() == itemId) {
            m_workshopDetails = candidate;
            break;
        }
    }
    m_workshopDetails.insert(QStringLiteral("id"), itemId);
    emit workshopDetailsChanged();
    QByteArray body;
    appendString(body, 1, m_sourceId);
    appendString(body, 2, itemId);
    sendRequest(52, body, QStringLiteral("remote_details"));
}

void WaywallenControl::subscribeWorkshopItem(const QString& itemId, bool subscribed) {
    if (itemId.isEmpty() || m_sourceId.isEmpty()) return;
    QByteArray body;
    appendString(body, 1, m_sourceId);
    appendString(body, 2, itemId);
    appendInteger(body, 3, subscribed ? 1 : 0);
    sendRequest(71, body, QStringLiteral("subscription_set:") + itemId);
}

void WaywallenControl::beginSteamLogin() {
    if (m_sourceId.isEmpty()) {
        setError(tr("The Open Wallpaper Engine source was not found."));
        return;
    }
    QByteArray body;
    appendString(body, 1, m_sourceId);
    appendString(body, 2, QStringLiteral("steam_sign_in"));
    sendRequest(69, body, QStringLiteral("plugin_action:steam_sign_in"));
    m_loginStatus = tr("Waiting for Steam QR code…");
    emit loginStatusChanged();
}

void WaywallenControl::signOutSteam() {
    if (m_sourceId.isEmpty()) return;
    QByteArray body;
    appendString(body, 1, m_sourceId);
    appendString(body, 2, QStringLiteral("steam_sign_out"));
    sendRequest(69, body, QStringLiteral("plugin_action:steam_sign_out"));
}

void WaywallenControl::cancelSteamLogin() {
    if (m_loginSessionId.isEmpty()) return;
    QByteArray body;
    appendString(body, 1, m_loginSessionId);
    sendRequest(72, body, QStringLiteral("qr_login_cancel"));
    m_loginSessionId.clear();
    m_qrImage.clear();
    m_loginStatus = tr("Login cancelled.");
    emit qrImageChanged();
    emit loginStatusChanged();
}

void WaywallenControl::onBinaryMessage(const QByteArray& message) {
    QVector<Field> frame;
    if (!decodeFields(message, frame)) {
        setError(tr("Received an invalid control frame from Waywallen."));
        return;
    }
    if (const auto* response = findField(frame, 1); response && response->wire == 2) {
        handleResponse(response->bytes);
        return;
    }
    if (const auto* event = findField(frame, 2); event && event->wire == 2) {
        handleEvent(event->bytes);
    }
}

void WaywallenControl::handleResponse(const QByteArray& payload) {
    QVector<Field> response;
    if (!decodeFields(payload, response)) {
        setError(tr("Received an invalid response from Waywallen."));
        return;
    }
    const quint64 requestId = integerField(response, 1);
    const QString operation = m_pending.take(requestId);
    updateBusy();
    if (operation.isEmpty()) return;

    const quint64 status = integerField(response, 2);
    const quint64 errorCode = integerField(response, 4);
    if (status != 1 || errorCode != 0) {
        const QString message = stringField(response, 3);
        setError(message.isEmpty() ? tr("Waywallen rejected a control request (%1).").arg(errorCode)
                                  : message);
        if (operation.startsWith(QStringLiteral("wallpaper_property_set:")) ||
            operation.startsWith(QStringLiteral("wallpaper_layout_set:"))) {
            loadWallpaper(operation.section(QLatin1Char(':'), 1));
        } else if (operation.startsWith(QStringLiteral("video_setting_set:")) ||
                   operation.startsWith(QStringLiteral("global_setting_set:"))) {
            sendRequest(24, {}, QStringLiteral("settings_get"));
        } else if (operation == QStringLiteral("remote_search")) {
            if (m_workshopAppend && m_workshopPage > 1) --m_workshopPage;
            m_workshopAppend = false;
        }
        return;
    }

    if (operation == QStringLiteral("renderer_plugin_list")) {
        const auto* result = findField(response, 18);
        if (result && result->wire == 2) handleRendererPluginList(result->bytes);
    } else if (operation == QStringLiteral("settings_get")) {
        const auto* result = findField(response, 24);
        if (result && result->wire == 2) handleSettingsGet(result->bytes);
    } else if (operation.startsWith(QStringLiteral("video_setting_set:")) ||
               operation.startsWith(QStringLiteral("global_setting_set:"))) {
        sendRequest(24, {}, QStringLiteral("settings_get"));
    } else if (operation.startsWith(QStringLiteral("wallpaper_layout_set:"))) {
        loadWallpaper(operation.section(QLatin1Char(':'), 1));
    } else if (operation == QStringLiteral("display_list")) {
        const auto* result = findField(response, 23);
        if (result && result->wire == 2) handleDisplayList(result->bytes);
    } else if (operation == QStringLiteral("library_list")) {
        const auto* result = findField(response, 26);
        if (result && result->wire == 2) handleLibraryList(result->bytes);
    } else if (operation == QStringLiteral("library_auto_detect")) {
        const auto* result = findField(response, 29);
        if (result && result->wire == 2) handleLibraryAutoDetect(result->bytes);
    } else if (operation == QStringLiteral("wallpaper_list")) {
        const auto* result = findField(response, 19);
        if (result && result->wire == 2) handleWallpaperList(result->bytes);
    } else if (operation == QStringLiteral("wallpaper_get")) {
        const auto* result = findField(response, 42);
        if (result && result->wire == 2) handleWallpaperGet(result->bytes);
    } else if (operation == QStringLiteral("wallpaper_scan")) {
        // WallpaperSyncFinished arrives as a server event when scanning ends.
    } else if (operation.startsWith(QStringLiteral("wallpaper_property_set:"))) {
        loadWallpaper(operation.section(QLatin1Char(':'), 1));
    } else if (operation == QStringLiteral("remote_availability")) {
        const auto* result = findField(response, 50);
        if (result && result->wire == 2) handleRemoteAvailability(result->bytes);
    } else if (operation == QStringLiteral("remote_search")) {
        const auto* result = findField(response, 51);
        if (result && result->wire == 2) handleRemoteSearch(result->bytes);
    } else if (operation == QStringLiteral("remote_details")) {
        const auto* result = findField(response, 52);
        if (result && result->wire == 2) handleRemoteDetails(result->bytes);
    } else if (operation.startsWith(QStringLiteral("plugin_action:"))) {
        const auto* result = findField(response, 69);
        if (result && result->wire == 2) {
            QVector<Field> action;
            if (decodeFields(result->bytes, action)) {
                if (integerField(action, 1) == 0) {
                    setError(stringField(action, 2));
                    m_loginStatus = stringField(action, 2);
                } else if (operation.endsWith(QStringLiteral("steam_sign_in"))) {
                    m_loginSessionId = stringField(action, 3);
                    m_loginStatus = tr("Scan the QR code with Steam to finish signing in.");
                } else {
                    m_loginSessionId.clear();
                    m_qrImage.clear();
                    m_loginStatus = tr("Signed out of Steam.");
                    emit qrImageChanged();
                    sendRequest(50, QByteArray::fromHex("0801"), QStringLiteral("remote_availability"));
                }
                emit loginStatusChanged();
            }
        }
    } else if (operation == QStringLiteral("subscription_status")) {
        const auto* result = findField(response, 70);
        if (result && result->wire == 2) handleSubscriptionStatus(result->bytes);
    } else if (operation.startsWith(QStringLiteral("subscription_set:"))) {
        const auto* result = findField(response, 71);
        if (result && result->wire == 2) {
            QVector<Field> subscription;
            if (!decodeFields(result->bytes, subscription) ||
                integerField(subscription, 1) == 0) {
                setError(stringField(subscription, 2));
            } else {
                QByteArray body;
                appendString(body, 1, m_sourceId);
                appendString(body, 2, operation.section(QLatin1Char(':'), 1));
                sendRequest(70, body, QStringLiteral("subscription_status"));
            }
        }
    } else if (operation == QStringLiteral("wallpaper_apply")) {
        setError({});
        refreshWallpapers();
    } else if (operation == QStringLiteral("qr_login_cancel")) {
        setError({});
    }
}

void WaywallenControl::handleEvent(const QByteArray& payload) {
    QVector<Field> event;
    if (!decodeFields(payload, event)) return;

    // Refresh the library only after the daemon reports that its source scan
    // finished; do not rely on a fixed delay after the fire-and-forget request.
    if (const auto* scan = findField(event, 11); scan && scan->wire == 2) {
        QVector<Field> result;
        if (decodeFields(scan->bytes, result)) {
            const QString error = stringField(result, 2);
            if (!error.isEmpty()) setError(error);
            refreshWallpapers();
        }
    }

    if (const auto* login = findField(event, 23); login && login->wire == 2)
        handleQrLoginProgress(login->bytes);
    if (findField(event, 24))
        sendRequest(50, QByteArray::fromHex("0801"), QStringLiteral("remote_availability"));
}

void WaywallenControl::handleWallpaperList(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;
    QVariantList items;
    for (const auto& field : result) {
        if (field.number != 1 || field.wire != 2) continue;
        QVector<Field> entry;
        if (!decodeFields(field.bytes, entry)) continue;
        auto item = wallpaperFromFields(entry);
        item.insert(QStringLiteral("selected"),
                    item.value(QStringLiteral("id")).toString() == m_selectedWallpaperId);
        items.push_back(item);
    }
    std::sort(items.begin(), items.end(), [](const QVariant& left, const QVariant& right) {
        return left.toMap().value(QStringLiteral("name")).toString().compare(
            right.toMap().value(QStringLiteral("name")).toString(), Qt::CaseInsensitive) < 0;
    });
    m_wallpapers = items;
    emit wallpapersChanged();
}

void WaywallenControl::handleWallpaperGet(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;
    const auto* entryField = findField(result, 1);
    if (!entryField || entryField->wire != 2) return;
    QVector<Field> entry;
    if (!decodeFields(entryField->bytes, entry)) return;
    QVariantMap selected = wallpaperFromFields(entry);
    if (!selected.value(QStringLiteral("layoutOverrideSet")).toBool())
        selected.insert(QStringLiteral("layoutMode"), m_defaultFillMode);

    const QString schemaText = stringField(entry, 12);
    const QString overridesText = stringField(entry, 13);
    const QJsonDocument schemaDocument = QJsonDocument::fromJson(schemaText.toUtf8());
    const QJsonDocument overrideDocument = QJsonDocument::fromJson(overridesText.toUtf8());
    const QJsonObject schema = schemaDocument.object();
    const QJsonObject overrides = overrideDocument.object();
    QVariantList properties;

    for (auto it = schema.begin(); it != schema.end(); ++it) {
        if (!it.value().isObject()) continue;
        const QJsonObject definition = it.value().toObject();
        const QString type = definition.value(QStringLiteral("type")).toString();
        if (type.isEmpty() || type == QStringLiteral("text") || type == QStringLiteral("group"))
            continue;

        QVariant defaultValue = definition.value(QStringLiteral("value")).toVariant();
        QVariant value = defaultValue;
        if (overrides.contains(it.key()))
            value = parseOverride(type, propertyText(overrides.value(it.key())), defaultValue);

        QVariantMap property;
        property.insert(QStringLiteral("key"), it.key());
        property.insert(QStringLiteral("text"), definition.value(QStringLiteral("text")).toString(it.key()));
        property.insert(QStringLiteral("type"), type);
        property.insert(QStringLiteral("value"), parsePropertyValue(type, value));
        property.insert(QStringLiteral("defaultValue"), parsePropertyValue(type, defaultValue));
        property.insert(QStringLiteral("min"), definition.value(QStringLiteral("min")).toVariant());
        property.insert(QStringLiteral("max"), definition.value(QStringLiteral("max")).toVariant());
        property.insert(QStringLiteral("step"), definition.value(QStringLiteral("step")).toVariant());
        property.insert(QStringLiteral("suffix"), definition.value(QStringLiteral("suffix")).toString());
        property.insert(QStringLiteral("choices"), definition.value(QStringLiteral("choices")).toVariant());
        property.insert(QStringLiteral("options"), definition.value(QStringLiteral("options")).toVariant());
        property.insert(QStringLiteral("order"), definition.value(QStringLiteral("order")).toInt());
        properties.push_back(property);
    }
    std::sort(properties.begin(), properties.end(), [](const QVariant& left, const QVariant& right) {
        return left.toMap().value(QStringLiteral("order")).toInt() <
               right.toMap().value(QStringLiteral("order")).toInt();
    });
    selected.insert(QStringLiteral("properties"), properties);
    selected.insert(QStringLiteral("schemaAvailable"), !schema.isEmpty());
    m_selectedWallpaper = selected;
    selectWallpaper(m_selectedWallpaperId);
    emit selectedWallpaperChanged();
}

void WaywallenControl::handleRendererPluginList(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;

    m_videoSchema.clear();
    for (const auto& field : result) {
        if (field.number != 1 || field.wire != 2) continue;
        QVector<Field> renderer;
        if (!decodeFields(field.bytes, renderer)) continue;
        if (stringField(renderer, 1) != QStringLiteral("waywallen-video")) continue;

        for (const auto& settingField : renderer) {
            if (settingField.number != 6 || settingField.wire != 2) continue;
            QVector<Field> schema;
            if (!decodeFields(settingField.bytes, schema)) continue;
            const QString key = stringField(schema, 1);
            if (key.isEmpty()) continue;

            QString type;
            switch (integerField(schema, 2)) {
            case 1: type = QStringLiteral("u32"); break;
            case 2: type = QStringLiteral("f32"); break;
            case 3: type = QStringLiteral("string"); break;
            case 4: type = QStringLiteral("bool"); break;
            case 5: type = QStringLiteral("i32"); break;
            default: continue;
            }

            QString label = key;
            if (key == QStringLiteral("loop_file")) label = tr("Loop playback");
            else if (key == QStringLiteral("hwdec")) label = tr("Hardware decoding");
            else if (key == QStringLiteral("render_node")) label = tr("Render node");
            else if (key == QStringLiteral("volume")) label = tr("Volume");
            else if (key == QStringLiteral("enable_audio")) label = tr("Enable audio");
            else if (key == QStringLiteral("fps")) label = tr("Frame rate");
            else if (key == QStringLiteral("resolution")) label = tr("Render resolution");
            else if (key == QStringLiteral("custom_extent")) label = tr("Custom resolution");

            QVariantMap spec;
            spec.insert(QStringLiteral("key"), key);
            spec.insert(QStringLiteral("type"), type);
            spec.insert(QStringLiteral("label"), label);
            spec.insert(QStringLiteral("defaultValue"), stringField(schema, 3));
            spec.insert(QStringLiteral("min"), stringField(schema, 7));
            spec.insert(QStringLiteral("max"), stringField(schema, 8));
            spec.insert(QStringLiteral("step"), stringField(schema, 9));
            spec.insert(QStringLiteral("order"), int(integerField(schema, 12)));

            QVariantList choices;
            for (const auto& choice : schema) {
                if (choice.number == 10 && choice.wire == 2)
                    choices.push_back(text(choice.bytes));
            }
            spec.insert(QStringLiteral("choices"), choices);
            m_videoSchema.insert(key, spec);
        }
        break;
    }
    rebuildVideoSettings();
}

void WaywallenControl::handleSettingsGet(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;

    m_globalSettings.clear();
    m_hasGlobalSettings = false;
    if (const auto* global = findField(result, 1); global && global->wire == 2) {
        m_hasGlobalSettings = true;
        m_globalSettings = global->bytes;
        QVector<Field> globalFields;
        if (decodeFields(m_globalSettings, globalFields)) {
            if (const auto* layout = findField(globalFields, 3); layout && layout->wire == 2) {
                QVector<Field> layoutFields;
                if (decodeFields(layout->bytes, layoutFields))
                    m_defaultFillMode = quint32(integerField(layoutFields, 1, 3));
            }
        }
    }

    m_pluginSettings.clear();
    for (const auto& field : result) {
        if (field.number != 2 || field.wire != 2) continue;
        QVector<Field> mapEntry;
        if (!decodeFields(field.bytes, mapEntry)) continue;
        const QString pluginName = stringField(mapEntry, 1);
        const auto* settingsField = findField(mapEntry, 2);
        if (pluginName.isEmpty() || !settingsField || settingsField->wire != 2) continue;

        QVector<Field> settings;
        if (!decodeFields(settingsField->bytes, settings)) continue;
        QMap<QString, QString> values;
        for (const auto& valueField : settings) {
            if (valueField.number != 1 || valueField.wire != 2) continue;
            QVector<Field> valueEntry;
            if (!decodeFields(valueField.bytes, valueEntry)) continue;
            const QString key = stringField(valueEntry, 1);
            if (!key.isEmpty())
                values.insert(key, stringField(valueEntry, 2));
        }
        m_pluginSettings.insert(pluginName, values);
    }

    QVariantMap globalValues;
    globalValues.insert(QStringLiteral("queue_mode"), QStringLiteral("sequential"));
    globalValues.insert(QStringLiteral("rotation_secs"), 0);
    globalValues.insert(QStringLiteral("audio_fade_ms"), 250);
    globalValues.insert(QStringLiteral("plugin_update_notifications"), true);
    globalValues.insert(QStringLiteral("duplicate_renderers_for_same_wallpaper"), false);
    globalValues.insert(QStringLiteral("master_audio_enabled"), true);
    globalValues.insert(QStringLiteral("master_volume"), 100);
    globalValues.insert(QStringLiteral("mute_when_other_audio"), false);
    globalValues.insert(QStringLiteral("audio_capture_enabled"), true);
    globalValues.insert(QStringLiteral("pointer_forwarding_enabled"), true);
    globalValues.insert(QStringLiteral("hide_tray_icon"), false);
    globalValues.insert(QStringLiteral("debug_logging_enabled"), false);

    if (!m_globalSettings.isEmpty()) {
        QVector<Field> globalFields;
        if (decodeFields(m_globalSettings, globalFields)) {
            const QString queueMode = stringField(globalFields, 11);
            if (!queueMode.isEmpty()) globalValues.insert(QStringLiteral("queue_mode"), queueMode);
            globalValues.insert(QStringLiteral("rotation_secs"), quint32(integerField(globalFields, 12)));
            globalValues.insert(QStringLiteral("audio_fade_ms"), quint32(integerField(globalFields, 17, 250)));
            globalValues.insert(QStringLiteral("plugin_update_notifications"), integerField(globalFields, 18) == 0);
            globalValues.insert(QStringLiteral("duplicate_renderers_for_same_wallpaper"), integerField(globalFields, 19) != 0);
            globalValues.insert(QStringLiteral("mute_when_other_audio"), integerField(globalFields, 21) != 0);
            globalValues.insert(QStringLiteral("audio_capture_enabled"), integerField(globalFields, 22, 1) != 0);
            globalValues.insert(QStringLiteral("pointer_forwarding_enabled"), integerField(globalFields, 25, 1) != 0);
            globalValues.insert(QStringLiteral("hide_tray_icon"), integerField(globalFields, 26) != 0);
            globalValues.insert(QStringLiteral("debug_logging_enabled"), integerField(globalFields, 27) != 0);
            if (const auto* renderer = findField(globalFields, 20); renderer && renderer->wire == 2) {
                QVector<Field> rendererFields;
                if (decodeFields(renderer->bytes, rendererFields)) {
                    globalValues.insert(QStringLiteral("master_audio_enabled"), integerField(rendererFields, 1, 1) != 0);
                    globalValues.insert(QStringLiteral("master_volume"), quint32(integerField(rendererFields, 2, 100)));
                    globalValues.insert(QStringLiteral("audio_output"), stringField(rendererFields, 3));
                }
            }
        }
    }
    m_globalSettingsMap = globalValues;
    emit globalSettingsChanged();
    m_settingsLoaded = true;
    rebuildVideoSettings();

    if (!m_selectedWallpaperId.isEmpty() &&
        !m_selectedWallpaper.value(QStringLiteral("layoutOverrideSet")).toBool()) {
        m_selectedWallpaper.insert(QStringLiteral("layoutMode"), m_defaultFillMode);
        emit selectedWallpaperChanged();
    }
}

void WaywallenControl::rebuildVideoSettings() {
    QVariantList items;
    const auto values = m_pluginSettings.value(QStringLiteral("waywallen-video"));
    QList<QVariantMap> ordered;
    ordered.reserve(m_videoSchema.size());

    for (auto it = m_videoSchema.cbegin(); it != m_videoSchema.cend(); ++it) {
        QVariantMap spec = it.value();
        const QString key = it.key();
        const QString raw = values.value(key, spec.value(QStringLiteral("defaultValue")).toString());
        const QString type = spec.value(QStringLiteral("type")).toString();
        QVariant value = raw;
        if (type == QStringLiteral("bool")) {
            value = raw.compare(QStringLiteral("true"), Qt::CaseInsensitive) == 0 || raw == QStringLiteral("1");
        } else if (type == QStringLiteral("u32") || type == QStringLiteral("i32") ||
                   type == QStringLiteral("f32")) {
            bool ok = false;
            const double number = raw.toDouble(&ok);
            value = ok ? QVariant(number) : QVariant(0.0);
        }
        spec.insert(QStringLiteral("value"), value);
        ordered.push_back(spec);
    }

    std::sort(ordered.begin(), ordered.end(), [](const QVariantMap& left, const QVariantMap& right) {
        return left.value(QStringLiteral("order")).toInt() < right.value(QStringLiteral("order")).toInt();
    });
    for (const auto& item : ordered) items.push_back(item);
    if (m_videoSettings == items) return;
    m_videoSettings = items;
    emit videoSettingsChanged();
}

void WaywallenControl::handleDisplayList(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;
    QVariantList displays;
    for (const auto& field : result) {
        if (field.number != 1 || field.wire != 2) continue;
        QVector<Field> display;
        if (!decodeFields(field.bytes, display)) continue;
        QVariantMap item;
        item.insert(QStringLiteral("id"), QVariant::fromValue<qulonglong>(integerField(display, 1)));
        item.insert(QStringLiteral("name"), stringField(display, 2));
        item.insert(QStringLiteral("width"), quint32(integerField(display, 3)));
        item.insert(QStringLiteral("height"), quint32(integerField(display, 4)));
        item.insert(QStringLiteral("selectable"), integerField(display, 20) != 0);
        item.insert(QStringLiteral("role"), quint32(integerField(display, 25)));
        item.insert(QStringLiteral("canvasId"), stringField(display, 17));
        displays.push_back(item);
    }
    m_displays = displays;
    emit displaysChanged();
}

void WaywallenControl::handleLibraryList(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;
    QVariantList libraries;
    for (const auto& field : result) {
        if (field.number != 1 || field.wire != 2) continue;
        QVector<Field> library;
        if (!decodeFields(field.bytes, library)) continue;
        QVariantMap item;
        item.insert(QStringLiteral("id"), qlonglong(integerField(library, 1)));
        item.insert(QStringLiteral("path"), stringField(library, 2));
        item.insert(QStringLiteral("source"), stringField(library, 3));
        item.insert(QStringLiteral("name"), stringField(library, 4));
        libraries.push_back(item);
    }
    m_libraries = libraries;
    emit librariesChanged();

    if (m_libraries.isEmpty() && !m_autoDetectRequested) {
        m_autoDetectRequested = true;
        sendRequest(29, {}, QStringLiteral("library_auto_detect"));
    } else if (!m_scanRequested) {
        m_scanRequested = true;
        scanLibraries();
    }
}

void WaywallenControl::handleLibraryAutoDetect(const QByteArray& payload) {
    Q_UNUSED(payload);
    sendRequest(26, {}, QStringLiteral("library_list"));
    if (!m_scanRequested) {
        m_scanRequested = true;
        scanLibraries();
    }
}

void WaywallenControl::handleRemoteAvailability(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;
    for (const auto& field : result) {
        if (field.number != 1 || field.wire != 2) continue;
        QVector<Field> source;
        if (!decodeFields(field.bytes, source)) continue;
        const QString id = stringField(source, 1);
        const QString name = stringField(source, 2);
        const QString ownerPluginId = stringField(source, 7);
        const bool isOweSource =
            ownerPluginId == QStringLiteral("org.waywallen.open-wallpaper-engine") ||
            id.contains(QStringLiteral("wallpaper_engine"), Qt::CaseInsensitive) ||
            name.contains(QStringLiteral("Wallpaper Engine"), Qt::CaseInsensitive);
        if (isOweSource) {
            if (!id.isEmpty()) m_sourceId = id;
            QVariantList sorts;
            QVariantList filters;
            QVariantMap actions;
            QVariantMap status;
            QString avatar;
            for (const auto& sourceField : source) {
                if (sourceField.wire != 2) continue;
                if (sourceField.number == 4) {
                    QVector<Field> sort;
                    if (!decodeFields(sourceField.bytes, sort)) continue;
                    QVariantMap item;
                    item.insert(QStringLiteral("key"), stringField(sort, 1));
                    item.insert(QStringLiteral("label"), stringField(sort, 2));
                    QVariantList options;
                    for (const auto& sortField : sort) {
                        if (sortField.number != 4 || sortField.wire != 2) continue;
                        QVector<Field> option;
                        if (!decodeFields(sortField.bytes, option)) continue;
                        options.push_back(QVariantMap {
                            {QStringLiteral("key"), stringField(option, 1)},
                            {QStringLiteral("label"), stringField(option, 2)}
                        });
                    }
                    item.insert(QStringLiteral("options"), options);
                    if (!item.value(QStringLiteral("key")).toString().isEmpty()) sorts.push_back(item);
                } else if (sourceField.number == 10) {
                    QVector<Field> action;
                    if (!decodeFields(sourceField.bytes, action)) continue;
                    const QString actionId = stringField(action, 1);
                    if (!actionId.isEmpty()) {
                        actions.insert(actionId, QVariantMap {
                            {QStringLiteral("label"), stringField(action, 2)},
                            {QStringLiteral("visible"), integerField(action, 6) != 0},
                            {QStringLiteral("enabled"), integerField(action, 7) != 0}
                        });
                    }
                } else if (sourceField.number == 11) {
                    QVector<Field> row;
                    if (!decodeFields(sourceField.bytes, row)) continue;
                    const QString statusId = stringField(row, 1);
                    if (!statusId.isEmpty()) {
                        status.insert(statusId, QVariantMap {
                            {QStringLiteral("label"), stringField(row, 2)},
                            {QStringLiteral("value"), stringField(row, 5)}
                        });
                    }
                } else if (sourceField.number == 14) {
                    avatar = text(sourceField.bytes);
                } else if (sourceField.number == 15) {
                    QVector<Field> filter;
                    if (!decodeFields(sourceField.bytes, filter)) continue;
                    QVariantMap item;
                    item.insert(QStringLiteral("id"), stringField(filter, 1));
                    item.insert(QStringLiteral("title"), stringField(filter, 2));
                    item.insert(QStringLiteral("type"), quint32(integerField(filter, 3)));
                    item.insert(QStringLiteral("description"), stringField(filter, 5));
                    item.insert(QStringLiteral("supportsExclusion"), integerField(filter, 12) != 0);
                    QVariantList options;
                    for (const auto& filterField : filter) {
                        if (filterField.number != 4 || filterField.wire != 2) continue;
                        QVector<Field> option;
                        if (!decodeFields(filterField.bytes, option)) continue;
                        options.push_back(QVariantMap {
                            {QStringLiteral("value"), stringField(option, 1)},
                            {QStringLiteral("label"), stringField(option, 2)}
                        });
                    }
                    item.insert(QStringLiteral("options"), options);
                    if (!item.value(QStringLiteral("id")).toString().isEmpty()) filters.push_back(item);
                }
            }
            if (m_workshopSorts != sorts) {
                m_workshopSorts = sorts;
                emit workshopSortsChanged();
            }
            if (m_workshopFilters != filters) {
                m_workshopFilters = filters;
                emit workshopFiltersChanged();
            }
            if (m_remoteActions != actions) {
                m_remoteActions = actions;
                emit remoteActionsChanged();
            }
            if (m_remoteStatus != status) {
                m_remoteStatus = status;
                emit remoteStatusChanged();
            }
            if (m_remoteAvatar != avatar) {
                m_remoteAvatar = avatar;
                emit remoteAvatarChanged();
            }
        }
    }
}

void WaywallenControl::handleRemoteSearch(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;
    const QString error = stringField(result, 3);
    if (!error.isEmpty()) {
        setError(error);
        return;
    }
    if (!error.isEmpty()) {
        setError(error);
        if (m_workshopAppend && m_workshopPage > 1) --m_workshopPage;
        m_workshopAppend = false;
        return;
    }
    QVariantList items = m_workshopAppend ? m_workshopItems : QVariantList {};
    for (const auto& field : result) {
        if (field.number != 1 || field.wire != 2) continue;
        QVector<Field> item;
        if (!decodeFields(field.bytes, item)) continue;
        QVariantMap value;
        value.insert(QStringLiteral("id"), stringField(item, 1));
        value.insert(QStringLiteral("title"), stringField(item, 2));
        value.insert(QStringLiteral("preview"), imageUrl(stringField(item, 3)));
        value.insert(QStringLiteral("author"), stringField(item, 4));
        value.insert(QStringLiteral("downloaded"), integerField(item, 5) != 0);
        value.insert(QStringLiteral("sourceId"), stringField(item, 6));
        value.insert(QStringLiteral("type"), stringField(item, 7));
        value.insert(QStringLiteral("width"), quint32(integerField(item, 9)));
        value.insert(QStringLiteral("height"), quint32(integerField(item, 10)));
        QVariantList badges;
        for (const auto& badgeField : item) {
            if (badgeField.number != 13 || badgeField.wire != 2) continue;
            QVector<Field> badge;
            if (!decodeFields(badgeField.bytes, badge)) continue;
            badges.push_back(QVariantMap {
                {QStringLiteral("id"), stringField(badge, 1)},
                {QStringLiteral("text"), stringField(badge, 2)}
            });
        }
        value.insert(QStringLiteral("badges"), badges);
        items.push_back(value);
    }
    m_workshopItems = items;
    m_workshopAppend = false;
    m_workshopHasMore = integerField(result, 2) != 0;
    emit workshopItemsChanged();
    emit workshopHasMoreChanged();
    setError({});

    // Subscription state is independent of the downloaded flag from a search result.
    if (!m_workshopItems.isEmpty()) {
        QByteArray body;
        appendString(body, 1, m_sourceId);
        for (const auto& item : m_workshopItems)
            appendString(body, 2, item.toMap().value(QStringLiteral("id")).toString());
        sendRequest(70, body, QStringLiteral("subscription_status"));
    }
}

void WaywallenControl::handleRemoteDetails(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;
    const QString error = stringField(result, 4);
    if (!error.isEmpty()) {
        setError(error);
        return;
    }
    QVariantMap details = m_workshopDetails;
    details.insert(QStringLiteral("description"), stringField(result, 1));
    details.insert(QStringLiteral("size"), stringField(result, 2));
    details.insert(QStringLiteral("width"), quint32(integerField(result, 5)));
    details.insert(QStringLiteral("height"), quint32(integerField(result, 6)));
    details.insert(QStringLiteral("webUrl"), stringField(result, 7));
    const QString author = stringField(result, 8);
    if (!author.isEmpty()) details.insert(QStringLiteral("author"), author);
    details.insert(QStringLiteral("authorAvatar"), stringField(result, 9));
    details.insert(QStringLiteral("authorUrl"), stringField(result, 11));
    details.insert(QStringLiteral("authorId"), stringField(result, 12));
    QVariantList tags;
    QVariantList fields;
    for (const auto& field : result) {
        if (field.number == 3 && field.wire == 2) tags.push_back(text(field.bytes));
        else if (field.number == 10 && field.wire == 2) {
            QVector<Field> detailField;
            if (!decodeFields(field.bytes, detailField)) continue;
            fields.push_back(QVariantMap {
                {QStringLiteral("key"), stringField(detailField, 1)},
                {QStringLiteral("label"), stringField(detailField, 2)},
                {QStringLiteral("value"), stringField(detailField, 3)},
                {QStringLiteral("url"), stringField(detailField, 4)}
            });
        }
    }
    details.insert(QStringLiteral("tags"), tags);
    details.insert(QStringLiteral("fields"), fields);
    m_workshopDetails = details;
    emit workshopDetailsChanged();
    setError({});
}

void WaywallenControl::handleSubscriptionStatus(const QByteArray& payload) {
    QVector<Field> result;
    if (!decodeFields(payload, result)) return;
    const QString error = stringField(result, 2);
    if (!error.isEmpty()) {
        setError(error);
        return;
    }

    QHash<QString, bool> states;
    for (const auto& field : result) {
        if (field.number != 1 || field.wire != 2) continue;
        QVector<Field> state;
        if (!decodeFields(field.bytes, state)) continue;
        const QString id = stringField(state, 1);
        if (!id.isEmpty())
            states.insert(id, integerField(state, 2) == 2);
    }

    bool changed = false;
    for (auto& item : m_workshopItems) {
        QVariantMap value = item.toMap();
        const QString id = value.value(QStringLiteral("id")).toString();
        if (!states.contains(id)) continue;
        value.insert(QStringLiteral("subscribed"), states.value(id));
        item = value;
        if (id == m_selectedWorkshopId)
            m_workshopDetails.insert(QStringLiteral("subscribed"), states.value(id));
        changed = true;
    }
    if (changed) {
        emit workshopItemsChanged();
        emit workshopDetailsChanged();
    }
    setError({});
}

void WaywallenControl::handleQrLoginProgress(const QByteArray& payload) {
    QVector<Field> progress;
    if (!decodeFields(payload, progress)) return;
    const QString sessionId = stringField(progress, 1);
    if (!sessionId.isEmpty()) m_loginSessionId = sessionId;
    const QString image = stringField(progress, 5);
    if (image != m_qrImage) {
        m_qrImage = image;
        emit qrImageChanged();
    }
    const QString error = stringField(progress, 7);
    const QString displayValue = stringField(progress, 6);
    const QString title = stringField(progress, 8);
    const QString instruction = stringField(progress, 9);
    const quint64 state = integerField(progress, 4);
    if (!error.isEmpty()) {
        m_loginStatus = error;
    } else if (!instruction.isEmpty()) {
        m_loginStatus = instruction;
    } else if (!title.isEmpty()) {
        m_loginStatus = title;
    } else if (state == 5) {
        m_loginStatus = displayValue.isEmpty()
                            ? tr("Steam login completed.")
                            : tr("Connected to Steam as %1").arg(displayValue);
        m_loginSessionId.clear();
        if (!m_qrImage.isEmpty()) {
            m_qrImage.clear();
            emit qrImageChanged();
        }
    } else if (state == 6) {
        m_loginStatus = tr("Steam QR login expired. Start again.");
    } else if (state == 7) {
        m_loginStatus = tr("Steam login failed.");
    } else if (state == 8) {
        m_loginStatus = tr("Steam login cancelled.");
    } else if (state == 3) {
        m_loginStatus = tr("Confirm this login in the Steam mobile app.");
    } else if (state == 2 || state == 4) {
        m_loginStatus = tr("Scan the QR code with the Steam mobile app.");
    } else {
        m_loginStatus = tr("Starting Steam login…");
    }
    emit loginStatusChanged();
    if (state == 5) {
        sendRequest(50, QByteArray::fromHex("0801"), QStringLiteral("remote_availability"));
    }
}
