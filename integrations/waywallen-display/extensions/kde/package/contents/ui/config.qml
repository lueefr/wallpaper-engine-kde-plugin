import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts

ColumnLayout {
    id: root
    spacing: 0
    implicitWidth: 960
    implicitHeight: 560

    // The native WW.WaywallenControl and Workshop UI live in
    // WaywallenConfigurationContent.qml, loaded asynchronously below.

    property var configDialog
    property var wallpaperConfiguration: typeof wallpaper !== "undefined" ? wallpaper.configuration : null
    property var parentLayout: typeof appearanceRoot !== "undefined" ? appearanceRoot.parentLayout : null

    property string cfg_DisplayName
    property string cfg_DisplayNameDefault
    property bool cfg_ShowDiagnostics
    property bool cfg_ShowDiagnosticsDefault
    property bool cfg_MouseForward
    property bool cfg_MouseForwardDefault
    property bool cfg_AccentColorFromWallpaper
    property bool cfg_AccentColorFromWallpaperDefault

    signal configurationChanged()

    Loader {
        id: contentLoader
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumWidth: 640
        Layout.minimumHeight: 480
        asynchronous: false
        source: Qt.resolvedUrl("WaywallenConfigurationContent.qml")

        onLoaded: {
            if (item)
                item.host = root;
        }

        onStatusChanged: {
            if (status === Loader.Error)
                console.error("Wallpaper Engine configuration QML failed to load: "
                              + source + "\n" + contentLoader.item);
        }
    }

    Connections {
        target: contentLoader.item
        function onConfigurationChanged() {
            root.configurationChanged()
        }
    }

    QQC2.Label {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: contentLoader.status === Loader.Error
        wrapMode: Text.Wrap
        color: "tomato"
        text: "Wallpaper Engine settings could not be loaded. Check the QML error above or in the System Settings log."
    }
}
