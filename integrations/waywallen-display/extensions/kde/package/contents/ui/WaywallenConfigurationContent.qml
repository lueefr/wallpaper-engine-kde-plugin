import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import QtQuick.Dialogs
import org.kde.kirigami as Kirigami
import "Plugin/WaywallenDisplayEmbed" as WW

ColumnLayout {
    id: root
    spacing: Kirigami.Units.largeSpacing
    implicitWidth: 960
    implicitHeight: 560

    property var host
    property string libraryFilter: ""
    property var filteredWallpapers: {
        const query = root.libraryFilter.trim().toLowerCase();
        if (!query) return control.wallpapers;
        return control.wallpapers.filter(function(item) {
            return String(item.name || "").toLowerCase().includes(query)
                || String(item.type || "").toLowerCase().includes(query);
        });
    }

    property int selectedTab: 0
    property string _probeError: ""
    property string _libVersion: ""
    property var targetModel: {
        var result = [{ label: "All displays", id: "" }];
        for (var i = 0; i < control.displays.length; ++i) {
            var display = control.displays[i];
            if (display.selectable) {
                result.push({
                    label: display.name + " (" + display.width + " × " + display.height + ")",
                    id: String(display.id)
                });
            }
        }
        return result;
    }

    signal configurationChanged()

    WW.WaywallenControl {
        id: control
    }

    function applyWallpaper(id) {
        var targets = [];
        if (targetSelector.currentIndex > 0 && targetSelector.currentValue !== "") {
            targets.push(Number(targetSelector.currentValue));
        }
        control.applyWallpaper(id, targets);
    }

    function layoutIndex(value) {
        const mode = Number(value);
        if (mode === 2) return 0;
        if (mode === 1) return 1;
        if (mode === 7) return 2;
        return -1;
    }

    function colorFromProperty(value) {
        const channels = Array.isArray(value) ? value : [0, 0, 0, 1];
        const channel = function(index, fallback) {
            const number = Number(channels[index]);
            return isFinite(number) ? Math.max(0, Math.min(1, number)) : fallback;
        };
        return Qt.rgba(channel(0, 0), channel(1, 0), channel(2, 0), channel(3, 1));
    }

    function colorToWire(value) {
        return [value.r, value.g, value.b, value.a]
            .map(function(channel) { return Number(channel).toFixed(4); })
            .join(" ");
    }

    function videoSettingValue(key) {
        const settings = control.videoSettings || [];
        for (let i = 0; i < settings.length; ++i) {
            if (settings[i].key === key) return settings[i].value;
        }
        return "";
    }

    function videoChoiceLabel(key, value) {
        const labels = {
            loop_file: { "inf": "Loop", "no": "Play once" },
            hwdec: { "auto": "Automatic", "vaapi": "VA-API", "vulkan": "Vulkan", "none": "Software decoding" },
            resolution: { "-2": "Automatic", "-1": "Custom", "0": "Original", "1": "720p", "2": "1080p", "3": "1440p", "4": "2160p" }
        };
        const options = labels[key];
        return options && options[String(value)] ? options[String(value)] : String(value);
    }

    function propertyLabel(value) {
        return String(value || "")
            .replace(/<style>[\s\S]*?<\/style>/gi, "")
            .replace(/<[^>]*>/g, "")
            .trim();
    }

    function _probeModule() {
        const c = Qt.createComponent("Plugin/PluginInfo.qml", Component.PreferSynchronous, root);
        if (!c) {
            root._probeError = "Failed to load the Waywallen display module.";
            root._libVersion = "";
            return;
        }
        const finish = () => {
            if (c.status === Component.Error) {
                root._probeError = c.errorString();
                root._libVersion = "";
            } else if (c.status === Component.Ready) {
                root._probeError = "";
                const obj = c.createObject(root);
                if (obj) {
                    root._libVersion = obj.version || "";
                    obj.destroy();
                }
            }
        };
        if (c.status === Component.Loading)
            c.statusChanged.connect(finish);
        else
            finish();
    }

    Component.onCompleted: {
        root._probeModule();
        control.connectToDaemon();
    }

    QQC2.TabBar {
        id: tabs
        Layout.fillWidth: true
        currentIndex: root.selectedTab
        onCurrentIndexChanged: root.selectedTab = currentIndex

        QQC2.TabButton { text: "Library" }
        QQC2.TabButton { text: "Workshop" }
        QQC2.TabButton { text: "Display and service" }
    }

    StackLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        currentIndex: root.selectedTab

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Kirigami.Units.mediumSpacing

            RowLayout {
                Layout.fillWidth: true
                QQC2.Label {
                    Layout.fillWidth: true
                    text: control.connected
                          ? "Service connected"
                          : "Connecting to the background service…"
                    color: control.connected ? Kirigami.Theme.positiveTextColor
                                             : Kirigami.Theme.neutralTextColor
                }
                QQC2.Button {
                    text: "Refresh"
                    enabled: control.connected && !control.busy
                    onClicked: control.refresh()
                }
            }

            RowLayout {
                Layout.fillWidth: true
                QQC2.Label {
                    Layout.fillWidth: true
                    visible: control.libraries.length > 0
                    text: control.libraries.length === 1
                          ? "Library: " + control.libraries[0].path
                          : control.libraries.length + " Steam libraries found"
                    elide: Text.ElideMiddle
                }
                QQC2.ComboBox {
                    id: targetSelector
                    Layout.preferredWidth: 280
                    model: root.targetModel
                    textRole: "label"
                    valueRole: "id"
                }
            }

            RowLayout {
                Layout.fillWidth: true
                QQC2.TextField {
                    Layout.fillWidth: true
                    placeholderText: "Filter wallpapers…"
                    text: root.libraryFilter
                    onTextEdited: root.libraryFilter = text
                }
                QQC2.Button {
                    text: "Clear"
                    visible: root.libraryFilter.length > 0
                    enabled: root.libraryFilter.length > 0
                    onClicked: root.libraryFilter = ""
                }
                QQC2.Label {
                    text: root.filteredWallpapers.length + " wallpapers"
                    opacity: 0.7
                }
            }

            QQC2.Label {
                Layout.fillWidth: true
                visible: control.wallpapers.length === 0
                wrapMode: Text.Wrap
                text: control.connected
                      ? "No local wallpapers were found. Make sure Wallpaper Engine is installed through Steam, then click Refresh."
                      : "The Waywallen service is not available yet. It will reconnect automatically."
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: Kirigami.Units.largeSpacing

                GridView {
                    id: localWallpapers
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 360
                    clip: true
                    cellWidth: Math.max(200, Math.min(290,
                        width / Math.max(1, Math.floor(width / 240))))
                    cellHeight: 184
                    model: root.filteredWallpapers
                    currentIndex: -1
                    boundsBehavior: Flickable.StopAtBounds

                    delegate: QQC2.ItemDelegate {
                        width: localWallpapers.cellWidth - Kirigami.Units.smallSpacing
                        height: localWallpapers.cellHeight - Kirigami.Units.smallSpacing
                        padding: Kirigami.Units.smallSpacing
                        highlighted: String(control.selectedWallpaper.id || "") === String(modelData.id)
                        onClicked: control.loadWallpaper(String(modelData.id))

                        contentItem: ColumnLayout {
                            spacing: Kirigami.Units.smallSpacing

                            Item {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 108

                                Rectangle {
                                    anchors.fill: parent
                                    color: Kirigami.Theme.alternateBackgroundColor
                                    radius: Kirigami.Units.smallSpacing
                                }
                                Image {
                                    anchors.fill: parent
                                    source: modelData.preview || ""
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                    cache: true
                                    visible: source.toString().length > 0
                                }
                                QQC2.Label {
                                    anchors.centerIn: parent
                                    visible: !modelData.preview
                                    text: modelData.type === "scene" ? "3D" :
                                          modelData.type === "video" ? "VIDEO" : "WEB"
                                    opacity: 0.65
                                }
                            }

                            QQC2.Label {
                                Layout.fillWidth: true
                                text: modelData.name
                                elide: Text.ElideRight
                                font.bold: true
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                QQC2.Label {
                                    Layout.fillWidth: true
                                    text: modelData.type
                                    opacity: 0.7
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                }
                                QQC2.Button {
                                    text: "Apply"
                                    enabled: control.connected
                                    onClicked: root.applyWallpaper(String(modelData.id))
                                }
                            }
                        }
                    }

                    QQC2.ScrollBar.vertical: QQC2.ScrollBar {}
                }

                QQC2.ScrollView {
                    Layout.preferredWidth: 340
                    Layout.minimumWidth: 280
                    Layout.fillHeight: true
                    clip: true

                    ColumnLayout {
                        width: parent.width
                        spacing: Kirigami.Units.mediumSpacing

                        QQC2.Label {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.id === undefined
                            text: "Select a wallpaper to view its details and properties."
                            opacity: 0.7
                            wrapMode: Text.Wrap
                        }

                        Image {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 190
                            source: control.selectedWallpaper.preview || ""
                            fillMode: Image.PreserveAspectFit
                            asynchronous: true
                            visible: control.selectedWallpaper.id !== undefined
                        }

                        QQC2.Label {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.id !== undefined
                            text: control.selectedWallpaper.name || ""
                            font.bold: true
                            font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.15
                            wrapMode: Text.Wrap
                        }

                        QQC2.Label {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.id !== undefined
                            text: (control.selectedWallpaper.type || "")
                                  + (control.selectedWallpaper.width > 0
                                     ? " · " + control.selectedWallpaper.width
                                       + "×" + control.selectedWallpaper.height : "")
                            opacity: 0.7
                        }

                        QQC2.Button {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.id !== undefined
                            text: "Apply wallpaper"
                            enabled: control.connected
                            onClicked: root.applyWallpaper(String(control.selectedWallpaper.id))
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.id !== undefined
                            spacing: Kirigami.Units.smallSpacing

                            QQC2.Label {
                                Layout.fillWidth: true
                                text: "Display scaling"
                                font.bold: true
                            }
                            QQC2.Label {
                                Layout.fillWidth: true
                                visible: root.layoutIndex(control.selectedWallpaper.layoutMode) < 0
                                text: "The current display default is active. Choose a mode to override it."
                                wrapMode: Text.Wrap
                                opacity: 0.7
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                            }
                            QQC2.ComboBox {
                                Layout.fillWidth: true
                                textRole: "label"
                                valueRole: "value"
                                model: [
                                    { label: "Fit to resolution", value: 2 },
                                    { label: "Stretch to resolution", value: 1 },
                                    { label: "Keep original resolution (1:1)", value: 7 }
                                ]
                                currentIndex: root.layoutIndex(control.selectedWallpaper.layoutMode)
                                onActivated: control.setWallpaperLayout(
                                                 String(control.selectedWallpaper.id),
                                                 Number(currentValue))
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.type === "video" &&
                                     control.videoSettings.length > 0
                            spacing: Kirigami.Units.smallSpacing

                            Kirigami.Separator { Layout.fillWidth: true }
                            QQC2.Label {
                                Layout.fillWidth: true
                                text: "Video renderer options"
                                font.bold: true
                            }
                            QQC2.Label {
                                Layout.fillWidth: true
                                text: "These renderer settings apply to all video wallpapers."
                                opacity: 0.7
                                wrapMode: Text.Wrap
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                            }

                            Repeater {
                                model: control.videoSettings
                                delegate: Loader {
                                    Layout.fillWidth: true
                                    visible: modelData.key !== "custom_extent" ||
                                             String(root.videoSettingValue("resolution")) === "-1"
                                    sourceComponent: {
                                        if (modelData.choices && modelData.choices.length > 0)
                                            return rendererChoiceEditor;
                                        if (modelData.type === "bool")
                                            return rendererBoolEditor;
                                        if (modelData.type === "u32" ||
                                            modelData.type === "i32" ||
                                            modelData.type === "f32")
                                            return rendererSliderEditor;
                                        return rendererTextEditor;
                                    }

                                    Component {
                                        id: rendererBoolEditor
                                        QQC2.CheckBox {
                                            text: modelData.label
                                            checked: Boolean(modelData.value)
                                            onToggled: control.setVideoSetting(modelData.key, checked)
                                        }
                                    }

                                    Component {
                                        id: rendererSliderEditor
                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 0
                                            RowLayout {
                                                Layout.fillWidth: true
                                                QQC2.Label {
                                                    Layout.fillWidth: true
                                                    text: modelData.label
                                                }
                                                QQC2.Label {
                                                    text: Number(modelData.value).toLocaleString()
                                                }
                                            }
                                            QQC2.Slider {
                                                Layout.fillWidth: true
                                                from: modelData.min !== "" ? Number(modelData.min) : 0
                                                to: modelData.max !== "" ? Number(modelData.max) : 100
                                                stepSize: modelData.step !== "" ? Math.max(0.001, Number(modelData.step)) : 1
                                                value: Number(modelData.value)
                                                onPressedChanged: {
                                                    if (!pressed)
                                                        control.setVideoSetting(modelData.key, value);
                                                }
                                            }
                                        }
                                    }

                                    Component {
                                        id: rendererChoiceEditor
                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            QQC2.Label { text: modelData.label }
                                            QQC2.ComboBox {
                                                Layout.fillWidth: true
                                                textRole: "label"
                                                valueRole: "value"
                                                model: modelData.choices.map(function(value) {
                                                    return {
                                                        label: root.videoChoiceLabel(modelData.key, value),
                                                        value: String(value)
                                                    };
                                                })
                                                Component.onCompleted: {
                                                    const index = indexOfValue(String(modelData.value));
                                                    if (index >= 0) currentIndex = index;
                                                }
                                                onActivated: control.setVideoSetting(modelData.key, String(currentValue))
                                            }
                                        }
                                    }

                                    Component {
                                        id: rendererTextEditor
                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            QQC2.Label { text: modelData.label }
                                            QQC2.TextField {
                                                Layout.fillWidth: true
                                                text: String(modelData.value)
                                                onEditingFinished: control.setVideoSetting(modelData.key, text)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Kirigami.Separator {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.id !== undefined
                        }

                        QQC2.Label {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.id !== undefined
                            text: "Wallpaper properties"
                            font.bold: true
                        }

                        QQC2.Label {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.schemaAvailable === false ||
                                     (control.selectedWallpaper.properties || []).length === 0
                            opacity: 0.7
                            wrapMode: Text.Wrap
                            text: "This wallpaper does not expose editable properties."
                        }

                        Repeater {
                            model: control.selectedWallpaper.properties || []

                            delegate: Loader {
                                Layout.fillWidth: true
                                sourceComponent: {
                                    if ((modelData.options && modelData.options.length > 0) ||
                                        (modelData.choices && modelData.choices.length > 0))
                                        return choiceEditor;
                                    if (modelData.type === "bool")
                                        return boolEditor;
                                    if (modelData.type === "slider" || modelData.type === "number")
                                        return sliderEditor;
                                    if (modelData.type === "color")
                                        return colorEditor;
                                    return textEditor;
                                }

                                Component {
                                    id: boolEditor
                                    QQC2.CheckBox {
                                        text: root.propertyLabel(modelData.text)
                                        checked: Boolean(modelData.value)
                                        onToggled: control.setWallpaperProperty(
                                                       control.selectedWallpaper.id,
                                                       modelData.key, checked)
                                    }
                                }

                                Component {
                                    id: sliderEditor
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 0
                                        RowLayout {
                                            Layout.fillWidth: true
                                            QQC2.Label {
                                                Layout.fillWidth: true
                                                text: root.propertyLabel(modelData.text)
                                            }
                                            QQC2.Label {
                                                text: Number(modelData.value).toLocaleString()
                                                       + (modelData.suffix || "")
                                            }
                                        }
                                        QQC2.Slider {
                                            Layout.fillWidth: true
                                            from: modelData.min !== undefined ? Number(modelData.min) : 0
                                            to: modelData.max !== undefined ? Number(modelData.max) : 100
                                            stepSize: modelData.step !== undefined
                                                      ? Math.max(0.001, Number(modelData.step)) : 1
                                            value: modelData.value !== undefined ? Number(modelData.value) : 0
                                            onPressedChanged: {
                                                if (!pressed)
                                                    control.setWallpaperProperty(
                                                        control.selectedWallpaper.id,
                                                        modelData.key, value);
                                            }
                                        }
                                    }
                                }

                                Component {
                                    id: choiceEditor
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        QQC2.Label { text: root.propertyLabel(modelData.text) }
                                        QQC2.ComboBox {
                                            Layout.fillWidth: true
                                            readonly property bool hasOptions:
                                                modelData.options && modelData.options.length > 0
                                            model: hasOptions ? modelData.options : modelData.choices
                                            textRole: hasOptions ? "label" : ""
                                            valueRole: hasOptions ? "value" : ""
                                            Component.onCompleted: {
                                                const index = hasOptions
                                                    ? indexOfValue(modelData.value)
                                                    : model.indexOf(modelData.value);
                                                if (index >= 0) currentIndex = index;
                                            }
                                            onActivated: control.setWallpaperPropertyString(
                                                             control.selectedWallpaper.id,
                                                             modelData.key,
                                                             hasOptions ? String(currentValue) : currentText)
                                        }
                                    }
                                }

                                Component {
                                    id: colorEditor
                                    RowLayout {
                                        Layout.fillWidth: true
                                        QQC2.Label {
                                            Layout.fillWidth: true
                                            text: root.propertyLabel(modelData.text)
                                        }
                                        Rectangle {
                                            Layout.preferredWidth: 30
                                            Layout.preferredHeight: 24
                                            radius: Kirigami.Units.smallSpacing
                                            color: root.colorFromProperty(modelData.value)
                                            border.color: Kirigami.Theme.disabledTextColor
                                        }
                                        QQC2.Button {
                                            text: "Choose color"
                                            onClicked: wallpaperColorDialog.open()
                                        }
                                        ColorDialog {
                                            id: wallpaperColorDialog
                                            title: "Choose wallpaper color"
                                            selectedColor: root.colorFromProperty(modelData.value)
                                            onAccepted: control.setWallpaperPropertyString(
                                                            control.selectedWallpaper.id,
                                                            modelData.key,
                                                            root.colorToWire(selectedColor))
                                        }
                                    }
                                }

                                Component {
                                    id: textEditor
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        QQC2.Label { text: root.propertyLabel(modelData.text) }
                                        QQC2.TextField {
                                            Layout.fillWidth: true
                                            text: modelData.value === undefined
                                                  ? "" : String(modelData.value)
                                            onAccepted: control.setWallpaperPropertyString(
                                                            control.selectedWallpaper.id,
                                                            modelData.key, text)
                                            onEditingFinished: control.setWallpaperPropertyString(
                                                                   control.selectedWallpaper.id,
                                                                   modelData.key, text)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Kirigami.InlineMessage {
                Layout.fillWidth: true
                visible: control.error.length > 0
                type: Kirigami.MessageType.Error
                text: control.error
            }
        }

        QQC2.ScrollView {
            clip: true
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                width: parent.width
                spacing: Kirigami.Units.mediumSpacing

                QQC2.Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: "Search and subscribe to Steam Workshop wallpapers without opening the Waywallen GUI."
                }

                RowLayout {
                    Layout.fillWidth: true
                    QQC2.TextField {
                        id: workshopQuery
                        Layout.fillWidth: true
                        placeholderText: "Search the Workshop…"
                        onAccepted: control.searchWorkshop(text)
                    }
                    QQC2.Button {
                        text: "Search"
                        enabled: control.connected && workshopQuery.text.length > 0
                        onClicked: control.searchWorkshop(workshopQuery.text)
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    QQC2.Button {
                        text: "Sign in with Steam"
                        enabled: control.connected
                        onClicked: control.beginSteamLogin()
                    }
                    QQC2.Button {
                        text: "Sign out of Steam"
                        enabled: control.connected
                        onClicked: control.signOutSteam()
                    }
                    QQC2.Button {
                        text: "Cancel"
                        visible: control.qrImage.length > 0
                        onClicked: control.cancelSteamLogin()
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    visible: control.qrImage.length > 0
                    spacing: Kirigami.Units.largeSpacing
                    Image {
                        Layout.preferredWidth: 150
                        Layout.preferredHeight: 150
                        source: control.qrImage
                        fillMode: Image.PreserveAspectFit
                    }
                    QQC2.Label {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        text: control.loginStatus
                    }
                }

                QQC2.Label {
                    Layout.fillWidth: true
                    visible: control.qrImage.length === 0 && control.loginStatus.length > 0
                    text: control.loginStatus
                    wrapMode: Text.Wrap
                }

                QQC2.Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    opacity: 0.7
                    text: "Subscriptions are handled by Steam. Keep the Steam desktop client running so it can download subscribed items. The installer already installs the OWE plugin; no manual installation is required."
                }

                ListView {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.min(contentHeight, 360)
                    clip: true
                    spacing: Kirigami.Units.smallSpacing
                    model: control.workshopItems

                    delegate: QQC2.Frame {
                        width: ListView.view.width
                        implicitHeight: 92
                        padding: Kirigami.Units.smallSpacing

                        RowLayout {
                            anchors.fill: parent
                            spacing: Kirigami.Units.mediumSpacing
                            Image {
                                Layout.preferredWidth: 112
                                Layout.preferredHeight: 76
                                source: modelData.preview
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                QQC2.Label {
                                    Layout.fillWidth: true
                                    text: modelData.title
                                    font.bold: true
                                    wrapMode: Text.Wrap
                                    maximumLineCount: 2
                                }
                                QQC2.Label {
                                    text: modelData.author
                                    opacity: 0.7
                                }
                                QQC2.Button {
                                    text: modelData.subscribed ? "Unsubscribe" : "Subscribe"
                                    enabled: control.connected
                                    onClicked: control.subscribeWorkshopItem(
                                                   modelData.id, !modelData.subscribed)
                                }
                            }
                        }
                    }
                }

                Kirigami.InlineMessage {
                    Layout.fillWidth: true
                    visible: control.error.length > 0
                    type: Kirigami.MessageType.Error
                    text: control.error
                }
            }
        }

        QQC2.ScrollView {
            clip: true
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                width: parent.width
                spacing: Kirigami.Units.mediumSpacing

                QQC2.TextField {
                    Layout.fillWidth: true
                    text: host.cfg_DisplayName
                    placeholderText: "Automatic per-display name"
                    onTextChanged: host.cfg_DisplayName = text
                }
                QQC2.CheckBox {
                    text: "Show display diagnostics"
                    checked: host.cfg_ShowDiagnostics
                    onToggled: host.cfg_ShowDiagnostics = checked
                }
                QQC2.CheckBox {
                    text: "Forward mouse events to the wallpaper"
                    checked: host.cfg_MouseForward
                    onToggled: host.cfg_MouseForward = checked
                }
                QQC2.CheckBox {
                    text: "Use the wallpaper's accent color"
                    checked: host.cfg_AccentColorFromWallpaper
                    onToggled: host.cfg_AccentColorFromWallpaper = checked
                }

                QQC2.Label {
                    Layout.fillWidth: true
                    text: "Detected displays"
                    font.bold: true
                }
                Repeater {
                    model: control.displays
                    delegate: QQC2.Label {
                        Layout.fillWidth: true
                        text: modelData.name + " — " + modelData.width + "×" + modelData.height
                               + (modelData.selectable ? "" : " (unavailable)")
                    }
                }

                QQC2.Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: "The rendering service runs in the background. The Waywallen GUI is neither installed nor launched."
                    opacity: 0.75
                }

                QQC2.Label {
                    Layout.fillWidth: true
                    text: "waywallen-display " + root._libVersion
                    visible: root._libVersion.length > 0
                }
                QQC2.Label {
                    Layout.fillWidth: true
                    visible: root._probeError.length > 0
                    text: root._probeError
                    color: Kirigami.Theme.negativeTextColor
                    wrapMode: Text.Wrap
                }
            }
        }
    }
}
