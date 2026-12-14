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
        implicitWidth: root.implicitWidth
        implicitHeight: root.implicitHeight
        asynchronous: true

        Component.onCompleted: setSource(
            Qt.resolvedUrl("WaywallenConfigurationContent.qml"),
            { "host": root }
        )
    }

    Connections {
        target: contentLoader.item
        function onConfigurationChanged() {
            root.configurationChanged()
        }
    }

    QQC2.Label {
        Layout.fillWidth: true
        visible: contentLoader.status === Loader.Error
        wrapMode: Text.Wrap
        text: "The Wallpaper Engine settings panel could not be loaded. Check the System Settings log for QML errors."
    }
}
