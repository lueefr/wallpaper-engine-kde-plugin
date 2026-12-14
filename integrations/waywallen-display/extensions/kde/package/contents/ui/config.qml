import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts

ColumnLayout {
    id: root
    spacing: 0
    implicitWidth: 960
    implicitHeight: 560

    // The native WW.WaywallenControl and Workshop UI live in
    // WaywallenConfigurationContent.qml, loaded by the root component.

    property var configDialog
    property var wallpaperConfiguration: typeof wallpaper !== "undefined" ? wallpaper.configuration : null
    property var parentLayout: typeof appearanceRoot !== "undefined" ? appearanceRoot.parentLayout : null
    property var contentComponent: null
    property string loadError: ""

    property string cfg_DisplayName
    property string cfg_DisplayNameDefault
    property bool cfg_ShowDiagnostics
    property bool cfg_ShowDiagnosticsDefault
    property bool cfg_MouseForward
    property bool cfg_MouseForwardDefault
    property bool cfg_AccentColorFromWallpaper
    property bool cfg_AccentColorFromWallpaperDefault

    signal configurationChanged()

    function reportLoadError(message) {
        root.loadError = message && String(message).length > 0
                ? String(message)
                : "The QML component could not be instantiated. Check the System Settings log for the first QML error.";
        console.error("Wallpaper Engine configuration QML failed to load:\n"
                      + root.loadError);
    }

    function loadConfiguration() {
        root.contentComponent = Qt.createComponent(
                    Qt.resolvedUrl("WaywallenConfigurationContent.qml"),
                    Component.PreferSynchronous);

        if (!root.contentComponent) {
            root.reportLoadError("Qt.createComponent() returned no component.");
            return;
        }

        if (root.contentComponent.status === Component.Error) {
            root.reportLoadError(root.contentComponent.errorString());
            return;
        }

        if (root.contentComponent.status === Component.Ready) {
            contentLoader.sourceComponent = root.contentComponent;
            return;
        }

        root.contentComponent.statusChanged.connect(function() {
            if (root.contentComponent.status === Component.Error) {
                root.reportLoadError(root.contentComponent.errorString());
            } else if (root.contentComponent.status === Component.Ready) {
                contentLoader.sourceComponent = root.contentComponent;
            }
        });
    }

    Component.onCompleted: root.loadConfiguration()

    Loader {
        id: contentLoader
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumWidth: 640
        Layout.minimumHeight: 480
        asynchronous: false

        onLoaded: {
            if (item)
                item.host = root;
        }

        onStatusChanged: {
            if (status === Loader.Error && root.loadError.length === 0)
                root.reportLoadError("");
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
        visible: root.loadError.length > 0 || contentLoader.status === Loader.Error
        wrapMode: Text.Wrap
        color: "tomato"
        text: root.loadError.length > 0
              ? "Wallpaper Engine settings could not be loaded:\n" + root.loadError
              : "Wallpaper Engine settings could not be loaded. Check the System Settings log for the first QML error."
    }
}
