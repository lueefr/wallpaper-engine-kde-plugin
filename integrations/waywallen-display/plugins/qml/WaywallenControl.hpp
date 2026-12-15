#pragma once

#include <QAbstractSocket>
#include <QHash>
#include <QMap>
#include <QObject>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>
#include <QWebSocket>
#include <qqml.h>

class WaywallenControl : public QObject {
    Q_OBJECT
    QML_ELEMENT

    Q_PROPERTY(bool connected READ connected NOTIFY connectedChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(QString error READ error NOTIFY errorChanged)
    Q_PROPERTY(QVariantList wallpapers READ wallpapers NOTIFY wallpapersChanged)
    Q_PROPERTY(QVariantList displays READ displays NOTIFY displaysChanged)
    Q_PROPERTY(QVariantList libraries READ libraries NOTIFY librariesChanged)
    Q_PROPERTY(QVariantMap selectedWallpaper READ selectedWallpaper NOTIFY selectedWallpaperChanged)
    Q_PROPERTY(QVariantList workshopItems READ workshopItems NOTIFY workshopItemsChanged)
    Q_PROPERTY(QVariantList workshopFilters READ workshopFilters NOTIFY workshopFiltersChanged)
    Q_PROPERTY(QVariantList workshopSorts READ workshopSorts NOTIFY workshopSortsChanged)
    Q_PROPERTY(QVariantMap workshopDetails READ workshopDetails NOTIFY workshopDetailsChanged)
    Q_PROPERTY(bool workshopHasMore READ workshopHasMore NOTIFY workshopHasMoreChanged)
    Q_PROPERTY(QVariantMap globalSettings READ globalSettings NOTIFY globalSettingsChanged)
    Q_PROPERTY(QVariantList videoSettings READ videoSettings NOTIFY videoSettingsChanged)
    Q_PROPERTY(QString qrImage READ qrImage NOTIFY qrImageChanged)
    Q_PROPERTY(QString loginStatus READ loginStatus NOTIFY loginStatusChanged)
    Q_PROPERTY(QVariantMap remoteActions READ remoteActions NOTIFY remoteActionsChanged)
    Q_PROPERTY(QVariantMap remoteStatus READ remoteStatus NOTIFY remoteStatusChanged)
    Q_PROPERTY(QString remoteAvatar READ remoteAvatar NOTIFY remoteAvatarChanged)

public:
    explicit WaywallenControl(QObject* parent = nullptr);

    bool connected() const { return m_connected; }
    bool busy() const { return !m_pending.isEmpty(); }
    QString error() const { return m_error; }
    QVariantList wallpapers() const { return m_wallpapers; }
    QVariantList displays() const { return m_displays; }
    QVariantList libraries() const { return m_libraries; }
    QVariantMap selectedWallpaper() const { return m_selectedWallpaper; }
    QVariantList workshopItems() const { return m_workshopItems; }
    QVariantList workshopFilters() const { return m_workshopFilters; }
    QVariantList workshopSorts() const { return m_workshopSorts; }
    QVariantMap workshopDetails() const { return m_workshopDetails; }
    bool workshopHasMore() const { return m_workshopHasMore; }
    QVariantMap globalSettings() const { return m_globalSettingsMap; }
    QVariantList videoSettings() const { return m_videoSettings; }
    QString qrImage() const { return m_qrImage; }
    QString loginStatus() const { return m_loginStatus; }
    QVariantMap remoteActions() const { return m_remoteActions; }
    QVariantMap remoteStatus() const { return m_remoteStatus; }
    QString remoteAvatar() const { return m_remoteAvatar; }

    Q_INVOKABLE void connectToDaemon();
    Q_INVOKABLE void refresh();
    Q_INVOKABLE void refreshWallpapers();
    Q_INVOKABLE void scanLibraries();
    Q_INVOKABLE void loadWallpaper(const QString& wallpaperId);
    Q_INVOKABLE void applyWallpaper(const QString& wallpaperId,
                                    const QVariantList& displayIds = {});
    Q_INVOKABLE void setWallpaperProperty(const QString& wallpaperId,
                                          const QString& key,
                                          const QVariant& value);
    Q_INVOKABLE void setWallpaperPropertyString(const QString& wallpaperId,
                                                const QString& key,
                                                const QString& value);
    Q_INVOKABLE void resetWallpaperProperty(const QString& wallpaperId,
                                            const QString& key);
    Q_INVOKABLE void setWallpaperLayout(const QString& wallpaperId, int fillMode);
    Q_INVOKABLE void setVideoSetting(const QString& key, const QVariant& value);
    Q_INVOKABLE void setGlobalSetting(const QString& key, const QVariant& value);
    Q_INVOKABLE void searchWorkshop(const QString& query);
    Q_INVOKABLE void searchWorkshop(const QString& query,
                                    const QString& sortKey,
                                    const QVariantList& requiredTags,
                                    const QVariantList& excludedTags,
                                    const QVariantMap& filterMatchModes,
                                    bool append);
    Q_INVOKABLE void loadWorkshopDetails(const QString& itemId);
    Q_INVOKABLE void subscribeWorkshopItem(const QString& itemId, bool subscribed);
    Q_INVOKABLE void beginSteamLogin();
    Q_INVOKABLE void signOutSteam();
    Q_INVOKABLE void cancelSteamLogin();

signals:
    void connectedChanged();
    void busyChanged();
    void errorChanged();
    void wallpapersChanged();
    void displaysChanged();
    void librariesChanged();
    void selectedWallpaperChanged();
    void workshopItemsChanged();
    void workshopFiltersChanged();
    void workshopSortsChanged();
    void workshopDetailsChanged();
    void workshopHasMoreChanged();
    void globalSettingsChanged();
    void videoSettingsChanged();
    void qrImageChanged();
    void loginStatusChanged();
    void remoteActionsChanged();
    void remoteStatusChanged();
    void remoteAvatarChanged();

private slots:
    void onConnected();
    void onDisconnected();
    void onBinaryMessage(const QByteArray& message);
    void onSocketError(QAbstractSocket::SocketError error);
    void retryConnection();

private:
    struct Field {
        quint32 number {};
        quint8 wire {};
        quint64 integer {};
        QByteArray bytes;
        QByteArray raw;
    };

    static bool readVarint(const uchar*& cursor, const uchar* end, quint64& value);
    static bool decodeFields(const QByteArray& data, QVector<Field>& result);
    static void appendVarint(QByteArray& output, quint64 value);
    static void appendKey(QByteArray& output, quint32 number, quint8 wire);
    static void appendInteger(QByteArray& output, quint32 number, quint64 value);
    static void appendString(QByteArray& output, quint32 number, const QString& value);
    static void appendBytes(QByteArray& output, quint32 number, const QByteArray& value);
    static const Field* findField(const QVector<Field>& fields, quint32 number);
    static QByteArray replaceField(const QByteArray& message, quint32 number,
                                   const QByteArray& replacement);
    static QString stringField(const QVector<Field>& fields, quint32 number);
    static quint64 integerField(const QVector<Field>& fields, quint32 number, quint64 fallback = 0);
    static QString imageUrl(const QString& value);
    static QVariant parsePropertyValue(const QString& type, const QVariant& value);
    static QVariantMap wallpaperFromFields(const QVector<Field>& fields);

    void sendRequest(quint32 payloadTag, const QByteArray& payload, const QString& operation);
    void handleResponse(const QByteArray& payload);
    void handleEvent(const QByteArray& payload);
    void setConnected(bool value);
    void setError(const QString& value);
    void updateBusy();
    void handleWallpaperList(const QByteArray& payload);
    void handleWallpaperGet(const QByteArray& payload);
    void handleRendererPluginList(const QByteArray& payload);
    void handleSettingsGet(const QByteArray& payload);
    void rebuildVideoSettings();
    void handleDisplayList(const QByteArray& payload);
    void handleLibraryList(const QByteArray& payload);
    void handleLibraryAutoDetect(const QByteArray& payload);
    void handleRemoteAvailability(const QByteArray& payload);
    void handleRemoteSearch(const QByteArray& payload);
    void handleRemoteDetails(const QByteArray& payload);
    void handleSubscriptionStatus(const QByteArray& payload);
    void saveSettings(const QString& operation);
    void handleQrLoginProgress(const QByteArray& payload);
    void selectWallpaper(const QString& wallpaperId);

    QWebSocket m_socket;
    QTimer m_retryTimer;
    QHash<quint64, QString> m_pending;
    quint64 m_nextRequestId { 1 };
    bool m_connected {};
    bool m_started {};
    bool m_autoDetectRequested {};
    bool m_scanRequested {};
    QString m_error;
    QString m_sourceId { QStringLiteral("wallpaper_engine") };
    QString m_selectedWallpaperId;
    QString m_loginSessionId;
    QString m_qrImage;
    QString m_loginStatus;
    QVariantMap m_remoteActions;
    QVariantMap m_remoteStatus;
    QString m_remoteAvatar;
    QString m_selectedWorkshopId;
    quint32 m_workshopPage { 1 };
    bool m_workshopAppend {};
    bool m_workshopHasMore {};
    QVariantList m_wallpapers;
    QVariantList m_displays;
    QVariantList m_libraries;
    QVariantList m_workshopItems;
    QVariantList m_workshopFilters;
    QVariantList m_workshopSorts;
    QVariantMap m_workshopDetails;
    QVariantList m_videoSettings;
    QVariantMap m_globalSettingsMap;
    QVariantMap m_selectedWallpaper;
    QHash<QString, QVariantMap> m_videoSchema;
    QMap<QString, QMap<QString, QString>> m_pluginSettings;
    QByteArray m_globalSettings;
    quint32 m_defaultFillMode { 3 };
    bool m_settingsLoaded {};
    bool m_hasGlobalSettings {};
};
