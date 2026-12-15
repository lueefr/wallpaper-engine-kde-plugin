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
            const searchable = [
                item.name || item.title || "",
                item.type || "",
                item.id || "",
                item.externalId || item.workshopid || ""
            ].join(" ").toLowerCase();
            return searchable.includes(query);
        });
    }

    property int selectedTab: 0
    property bool workshopAutoLoadPending: false
    property string workshopSortKey: ""
    property var workshopTagSelection: ({})
    property var workshopFilterExclusions: ({})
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

    onSelectedTabChanged: {
        if (selectedTab === 1) {
            root.workshopAutoLoadPending = true;
            Qt.callLater(root.ensureWorkshopFeed);
        }
    }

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

    function colorText(value) {
        const normalized = String(value || "")
                           .split("[").join(" ")
                           .split("]").join(" ");
        const channels = Array.isArray(value)
                       ? value
                       : normalized.split(/[,\s]+/).filter(Boolean);
        const format = function(index) {
            const number = Number(channels[index]);
            return isFinite(number) ? String(Math.round(number * 1000) / 1000) : "0";
        };
        return format(0) + ", " + format(1) + ", " + format(2);
    }

    function setWorkshopTag(filter, value, selected) {
        const selection = Object.assign({}, root.workshopTagSelection);
        if (Number(filter.type) === 1 && selected) {
            for (const option of (filter.options || []))
                delete selection[String(option.value)];
        }
        if (selected) selection[String(value)] = true;
        else delete selection[String(value)];
        root.workshopTagSelection = selection;
    }

    function setWorkshopFilterExclusion(filterId, enabled) {
        const exclusions = Object.assign({}, root.workshopFilterExclusions);
        if (enabled) exclusions[String(filterId)] = true;
        else delete exclusions[String(filterId)];
        root.workshopFilterExclusions = exclusions;
    }

    function workshopSelectedTags() {
        const required = [];
        const excluded = [];
        for (const filter of control.workshopFilters || []) {
            const destination = root.workshopFilterExclusions[String(filter.id)]
                               ? excluded : required;
            for (const option of filter.options || []) {
                const value = String(option.value);
                if (root.workshopTagSelection[value]) destination.push(value);
            }
        }
        return { required: required, excluded: excluded };
    }

    function searchWorkshop(append) {
        const tags = root.workshopSelectedTags();
        const sorts = control.workshopSorts || [];
        const sortKey = root.workshopSortKey ||
                        (sorts.length > 0 ? String(sorts[0].key) : "");
        if (sortKey.length > 0) root.workshopSortKey = sortKey;
        control.searchWorkshop(workshopQuery.text, sortKey,
                               tags.required, tags.excluded, ({}), append);
    }

    function ensureWorkshopFeed() {
        if (!root.workshopAutoLoadPending || root.selectedTab !== 1) return;
        if (!control.connected || control.busy || (control.workshopSorts || []).length === 0) return;
        root.workshopAutoLoadPending = false;
        root.searchWorkshop(false);
    }

    function remoteAction(id) {
        const actions = control.remoteActions || ({});
        return actions[id] || ({});
    }

    function remoteStatus(id) {
        const statuses = control.remoteStatus || ({});
        return statuses[id] || ({});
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

    Connections {
        target: control

        function onConnectedChanged() {
            if (control.connected && root.selectedTab === 1) {
                root.workshopAutoLoadPending = true;
                Qt.callLater(root.ensureWorkshopFeed);
            }
        }

        function onWorkshopSortsChanged() {
            Qt.callLater(root.ensureWorkshopFeed);
        }

        function onBusyChanged() {
            if (!control.busy) Qt.callLater(root.ensureWorkshopFeed);
        }
    }

    QQC2.TabBar {
        id: tabs
        Layout.fillWidth: true
        currentIndex: root.selectedTab
        onCurrentIndexChanged: root.selectedTab = currentIndex

        QQC2.TabButton { text: "Library" }
        QQC2.TabButton { text: "Workshop" }
        QQC2.TabButton { text: "Settings" }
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
                    text: root.filteredWallpapers.length + " wallpapers"
                    opacity: 0.7
                }
                QQC2.Button {
                    text: "Refresh"
                    enabled: control.connected && !control.busy
                    onClicked: control.refresh()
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
                    cellHeight: 195
                    model: root.filteredWallpapers
                    currentIndex: -1
                    boundsBehavior: Flickable.StopAtBounds

                    delegate: QQC2.ItemDelegate {
                        width: localWallpapers.cellWidth - Kirigami.Units.smallSpacing
                        height: localWallpapers.cellHeight - Kirigami.Units.smallSpacing
                        padding: Kirigami.Units.smallSpacing
                        highlighted: String(control.selectedWallpaper.id || "") === String(modelData.id)
                        onClicked: control.loadWallpaper(String(modelData.id))

                        background: Rectangle {
                            radius: 4
                            color: highlighted ? Kirigami.Theme.highlightColor : "transparent"
                            border.color: highlighted ? Kirigami.Theme.highlightColor : "transparent"
                            border.width: highlighted ? 2 : 0
                        }

                        contentItem: ColumnLayout {
                            spacing: Kirigami.Units.smallSpacing

                            Item {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 116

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
                                Rectangle {
                                    anchors.top: parent.top
                                    anchors.left: parent.left
                                    anchors.margins: Kirigami.Units.smallSpacing
                                    z: 1
                                    width: typeBadge.implicitWidth + 12
                                    height: typeBadge.implicitHeight + 6
                                    radius: 2
                                    color: "#4a4138"
                                    border.color: "#9d9179"
                                    border.width: 1
                                    visible: Boolean(modelData.type)

                                    QQC2.Label {
                                        id: typeBadge
                                        anchors.centerIn: parent
                                        text: String(modelData.type || "unknown").toUpperCase()
                                        color: "white"
                                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                                    }
                                }
                            }

                            QQC2.Label {
                                Layout.fillWidth: true
                                text: modelData.name
                                elide: Text.ElideRight
                                font.bold: true
                                color: highlighted ? Kirigami.Theme.highlightedTextColor
                                                   : Kirigami.Theme.textColor
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                Item { Layout.fillWidth: true }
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
                            Layout.preferredHeight: 280
                            source: control.selectedWallpaper.preview || ""
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            visible: control.selectedWallpaper.id !== undefined
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            visible: control.selectedWallpaper.id !== undefined
                            spacing: Kirigami.Units.smallSpacing

                            QQC2.Label {
                                Layout.fillWidth: true
                                text: control.selectedWallpaper.name || ""
                                font.bold: true
                                font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.15
                                elide: Text.ElideRight
                            }
                            QQC2.Label {
                                text: control.selectedWallpaper.type || ""
                                opacity: 0.7
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                            }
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
                            visible: control.selectedWallpaper.type === "video" &&
                                     root.videoSettingValue("volume") !== ""
                            spacing: Kirigami.Units.smallSpacing

                            RowLayout {
                                Layout.fillWidth: true
                                QQC2.Label { Layout.fillWidth: true; text: "Video volume" }
                                QQC2.Label {
                                    text: Math.round(Number(root.videoSettingValue("volume"))) + "%"
                                }
                            }
                            QQC2.Slider {
                                Layout.fillWidth: true
                                from: 0
                                to: 100
                                stepSize: 1
                                value: Number(root.videoSettingValue("volume"))
                                onPressedChanged: {
                                    if (!pressed)
                                        control.setVideoSetting("volume", Math.round(value));
                                }
                            }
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

                            QQC2.Label {
                                Layout.fillWidth: true
                                text: "Current display"
                                font.bold: true
                            }
                            QQC2.ComboBox {
                                id: targetSelector
                                Layout.fillWidth: true
                                model: root.targetModel
                                textRole: "label"
                                valueRole: "id"
                            }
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
                                            radius: 2
                                            color: root.colorFromProperty(modelData.value)
                                            border.color: Kirigami.Theme.disabledTextColor
                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: wallpaperColorDialog.open()
                                            }
                                        }
                                        QQC2.TextField {
                                            Layout.preferredWidth: 110
                                            text: root.colorText(modelData.value)
                                            readOnly: true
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

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Kirigami.Units.mediumSpacing

            QQC2.Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: "Search, filter, sort and subscribe to Steam Workshop wallpapers."
            }
            RowLayout {
                Layout.fillWidth: true
                QQC2.TextField {
                    id: workshopQuery
                    Layout.fillWidth: true
                    placeholderText: "Search the Workshop…"
                    onAccepted: root.searchWorkshop(false)
                }
                QQC2.ComboBox {
                    id: workshopSort
                    Layout.preferredWidth: 210
                    model: control.workshopSorts
                    textRole: "label"
                    valueRole: "key"
                    onActivated: root.workshopSortKey = String(currentValue)
                    function selectDefault() {
                        if (count === 0) return;
                        const index = indexOfValue(root.workshopSortKey || control.workshopSorts[0].key);
                        currentIndex = index >= 0 ? index : 0;
                        root.workshopSortKey = String(currentValue);
                    }
                    onModelChanged: Qt.callLater(selectDefault)
                    Component.onCompleted: Qt.callLater(selectDefault)
                }
                QQC2.Button {
                    id: workshopFiltersButton
                    text: "Filters"
                    icon.name: "view-filter"
                    enabled: control.workshopFilters.length > 0
                    onClicked: workshopFilterPopup.open()
                }
                QQC2.Button {
                    text: "Search"
                    enabled: control.connected && !control.busy &&
                             workshopQuery.text.trim().length > 0
                    onClicked: root.searchWorkshop(false)
                }
            }
            QQC2.Popup {
                id: workshopFilterPopup
                x: Math.max(0, Math.min(root.width - width, workshopFiltersButton.x))
                y: workshopFiltersButton.y + workshopFiltersButton.height
                width: Math.min(600, root.width - 24)
                height: Math.min(560, root.height - 100)
                modal: false
                focus: true
                padding: Kirigami.Units.largeSpacing
                closePolicy: QQC2.Popup.CloseOnEscape | QQC2.Popup.CloseOnPressOutside
                contentItem: QQC2.ScrollView {
                    clip: true
                    ColumnLayout {
                        width: parent.width
                        spacing: Kirigami.Units.mediumSpacing
                        RowLayout {
                            Layout.fillWidth: true
                            QQC2.Label { Layout.fillWidth: true; text: "Workshop filters"; font.bold: true }
                            QQC2.Button {
                                text: "Clear"
                                onClicked: {
                                    root.workshopTagSelection = ({});
                                    root.workshopFilterExclusions = ({});
                                }
                            }
                            QQC2.Button { text: "Done"; onClicked: workshopFilterPopup.close() }
                        }
                        Repeater {
                            model: control.workshopFilters
                            delegate: ColumnLayout {
                                id: workshopFilterGroup
                                property var filterData: modelData
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing
                                QQC2.Label {
                                    Layout.fillWidth: true
                                    text: workshopFilterGroup.filterData.title
                                    font.bold: true
                                }
                                QQC2.Label {
                                    Layout.fillWidth: true
                                    visible: String(workshopFilterGroup.filterData.description || "").length > 0
                                    text: workshopFilterGroup.filterData.description || ""
                                    opacity: 0.7
                                    wrapMode: Text.Wrap
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                }
                                Flow {
                                    Layout.fillWidth: true
                                    spacing: Kirigami.Units.smallSpacing
                                    Repeater {
                                        model: workshopFilterGroup.filterData.options || []
                                        delegate: QQC2.CheckBox {
                                            text: modelData.label
                                            checked: Boolean(root.workshopTagSelection[String(modelData.value)])
                                            onToggled: root.setWorkshopTag(workshopFilterGroup.filterData,
                                                                           modelData.value, checked)
                                        }
                                    }
                                }
                                QQC2.CheckBox {
                                    visible: workshopFilterGroup.filterData.supportsExclusion
                                    text: "Exclude selected values"
                                    checked: Boolean(root.workshopFilterExclusions[String(workshopFilterGroup.filterData.id)])
                                    onToggled: root.setWorkshopFilterExclusion(workshopFilterGroup.filterData.id, checked)
                                }
                                Kirigami.Separator { Layout.fillWidth: true }
                            }
                        }
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: Kirigami.Units.largeSpacing
                GridView {
                    id: workshopGrid
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 360
                    clip: true
                    cellWidth: Math.max(180, Math.min(250, width / Math.max(1, Math.floor(width / 220))))
                    cellHeight: 190
                    model: control.workshopItems
                    currentIndex: -1
                    boundsBehavior: Flickable.StopAtBounds
                    delegate: QQC2.ItemDelegate {
                        width: workshopGrid.cellWidth - Kirigami.Units.smallSpacing
                        height: workshopGrid.cellHeight - Kirigami.Units.smallSpacing
                        padding: Kirigami.Units.smallSpacing
                        highlighted: String(control.workshopDetails.id || "") === String(modelData.id)
                        onClicked: control.loadWorkshopDetails(String(modelData.id))

                        background: Rectangle {
                            radius: 4
                            color: highlighted ? Kirigami.Theme.highlightColor : "transparent"
                            border.color: highlighted ? Kirigami.Theme.highlightColor : "transparent"
                            border.width: highlighted ? 2 : 0
                        }

                        contentItem: ColumnLayout {
                            spacing: Kirigami.Units.smallSpacing
                            Item {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 112
                                Rectangle {
                                    anchors.fill: parent
                                    radius: Kirigami.Units.smallSpacing
                                    color: Kirigami.Theme.alternateBackgroundColor
                                }
                                Image {
                                    anchors.fill: parent
                                    source: modelData.preview || ""
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                    cache: true
                                }
                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.margins: Kirigami.Units.smallSpacing
                                    radius: 2
                                    color: "#4a4138"
                                    border.color: "#9d9179"
                                    border.width: 1
                                    width: typeLabel.implicitWidth + 10
                                    height: typeLabel.implicitHeight + 4
                                    QQC2.Label {
                                        id: typeLabel
                                        anchors.centerIn: parent
                                        text: String(modelData.type || "wallpaper").toUpperCase()
                                        color: "white"
                                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                                    }
                                }
                            }
                            QQC2.Label {
                                Layout.fillWidth: true
                                text: modelData.title || ""
                                font.bold: true
                                maximumLineCount: 2
                                wrapMode: Text.Wrap
                                elide: Text.ElideRight
                                color: highlighted ? Kirigami.Theme.highlightedTextColor
                                                   : Kirigami.Theme.textColor
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                QQC2.Label {
                                    Layout.fillWidth: true
                                    text: modelData.author || ""
                                    opacity: 0.7
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                    elide: Text.ElideRight
                                }
                                QQC2.Label {
                                    text: modelData.subscribed ? "Subscribed" : ""
                                    visible: Boolean(modelData.subscribed)
                                    color: Kirigami.Theme.positiveTextColor
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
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
                            visible: control.workshopDetails.id === undefined
                            text: "Select a Workshop item to preview its details."
                            opacity: 0.7
                            wrapMode: Text.Wrap
                        }
                        Image {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 280
                            source: control.workshopDetails.preview || ""
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            visible: control.workshopDetails.id !== undefined
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            visible: control.workshopDetails.id !== undefined
                            spacing: Kirigami.Units.smallSpacing

                            QQC2.Label {
                                Layout.fillWidth: true
                                text: control.workshopDetails.title || ""
                                font.bold: true
                                font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.15
                                elide: Text.ElideRight
                            }
                            QQC2.Label {
                                text: control.workshopDetails.type || ""
                                opacity: 0.7
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                            }
                        }
                        QQC2.Button {
                            Layout.fillWidth: true
                            visible: control.workshopDetails.id !== undefined
                            text: control.workshopDetails.subscribed ? "Unsubscribe" : "Subscribe"
                            enabled: control.connected && !control.busy
                            onClicked: control.subscribeWorkshopItem(
                                           String(control.workshopDetails.id),
                                           !Boolean(control.workshopDetails.subscribed))
                        }
                        QQC2.Button {
                            Layout.fillWidth: true
                            visible: false
                            text: "Open Workshop page"
                            onClicked: Qt.openUrlExternally(control.workshopDetails.webUrl)
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            visible: false
                            spacing: Kirigami.Units.mediumSpacing
                            QQC2.Label {
                                Layout.fillWidth: true
                                visible: String(control.workshopDetails.description || "").length > 0
                                text: control.workshopDetails.description || ""
                                wrapMode: Text.Wrap
                            }
                            QQC2.Label {
                                Layout.fillWidth: true
                                visible: (control.workshopDetails.tags || []).length > 0
                                text: "Tags"
                                font.bold: true
                            }
                            Flow {
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing
                                Repeater {
                                    model: control.workshopDetails.tags || []
                                    delegate: QQC2.Label {
                                        text: modelData
                                        padding: 5
                                        background: Rectangle {
                                            radius: Kirigami.Units.smallSpacing
                                            color: Kirigami.Theme.alternateBackgroundColor
                                        }
                                    }
                                }
                            }
                            QQC2.Label {
                                Layout.fillWidth: true
                                visible: (control.workshopDetails.fields || []).length > 0
                                text: "Statistics and details"
                                font.bold: true
                            }
                            Repeater {
                                model: control.workshopDetails.fields || []
                                delegate: RowLayout {
                                    Layout.fillWidth: true
                                    QQC2.Label {
                                        Layout.fillWidth: true
                                        text: modelData.label || modelData.key
                                        opacity: 0.7
                                    }
                                    QQC2.Label {
                                        text: modelData.value || ""
                                        font.bold: true
                                    }
                                }
                            }
                        }
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                QQC2.Button {
                    text: "Load more"
                    visible: control.workshopHasMore
                    enabled: control.connected && !control.busy
                    onClicked: root.searchWorkshop(true)
                }
                QQC2.Label {
                    Layout.fillWidth: true
                    visible: control.error.length > 0
                    text: control.error
                    color: Kirigami.Theme.negativeTextColor
                    wrapMode: Text.Wrap
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Kirigami.Units.largeSpacing

            QQC2.ScrollView {
                Layout.preferredWidth: 380
                Layout.minimumWidth: 280
                Layout.fillHeight: true
                clip: true
                QQC2.ScrollBar.horizontal.policy: QQC2.ScrollBar.AlwaysOff

                ColumnLayout {
                    width: parent.width
                    spacing: Kirigami.Units.smallSpacing
                    QQC2.Label { Layout.fillWidth: true; text: "Playback and audio"; font.bold: true }
                    QQC2.CheckBox {
                        text: "Enable wallpaper audio"
                        checked: Boolean(control.globalSettings.master_audio_enabled)
                        onToggled: control.setGlobalSetting("master_audio_enabled", checked)
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        QQC2.Label { Layout.fillWidth: true; text: "Master volume" }
                        QQC2.Label {
                            text: Number(control.globalSettings.master_volume === undefined ? 100 :
                                         control.globalSettings.master_volume) + "%"
                        }
                    }
                    QQC2.Slider {
                        Layout.fillWidth: true
                        from: 0
                        to: 100
                        stepSize: 1
                        value: Number(control.globalSettings.master_volume === undefined ? 100 :
                                      control.globalSettings.master_volume)
                        onPressedChanged: {
                            if (!pressed) control.setGlobalSetting("master_volume", Math.round(value));
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        QQC2.Label { Layout.fillWidth: true; text: "Audio fade duration" }
                        QQC2.Label { text: Number(control.globalSettings.audio_fade_ms || 0) + " ms" }
                    }
                    QQC2.Slider {
                        Layout.fillWidth: true
                        from: 0
                        to: 3000
                        stepSize: 50
                        value: Number(control.globalSettings.audio_fade_ms || 250)
                        onPressedChanged: {
                            if (!pressed) control.setGlobalSetting("audio_fade_ms", Math.round(value));
                        }
                    }
                    Kirigami.Separator { Layout.fillWidth: true }
                    QQC2.Label { Layout.fillWidth: true; text: "Playback behavior"; font.bold: true }
                    RowLayout {
                        Layout.fillWidth: true
                        QQC2.Label { Layout.fillWidth: true; text: "Queue mode" }
                        QQC2.ComboBox {
                            Layout.preferredWidth: 210
                            model: [
                                { label: "Sequential", value: "sequential" },
                                { label: "Shuffle", value: "shuffle" },
                                { label: "Random", value: "random" }
                            ]
                            textRole: "label"
                            valueRole: "value"
                            Component.onCompleted: {
                                const index = indexOfValue(String(control.globalSettings.queue_mode || "sequential"));
                                if (index >= 0) currentIndex = index;
                            }
                            onActivated: control.setGlobalSetting("queue_mode", String(currentValue))
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        QQC2.Label { Layout.fillWidth: true; text: "Automatic rotation interval" }
                        QQC2.Label {
                            text: Number(control.globalSettings.rotation_secs || 0) === 0
                                  ? "Off" : Number(control.globalSettings.rotation_secs) + " s"
                        }
                    }
                    QQC2.Slider {
                        Layout.fillWidth: true
                        from: 0
                        to: 3600
                        stepSize: 30
                        value: Number(control.globalSettings.rotation_secs || 0)
                        onPressedChanged: {
                            if (!pressed) control.setGlobalSetting("rotation_secs", Math.round(value));
                        }
                    }
                    Kirigami.Separator { Layout.fillWidth: true }
                    QQC2.Label { Layout.fillWidth: true; text: "System integration"; font.bold: true }
                    QQC2.CheckBox {
                        text: "Mute wallpapers while another application plays audio"
                        checked: Boolean(control.globalSettings.mute_when_other_audio)
                        onToggled: control.setGlobalSetting("mute_when_other_audio", checked)
                    }
                    QQC2.CheckBox {
                        text: "Allow audio-responsive wallpapers to capture system audio"
                        checked: Boolean(control.globalSettings.audio_capture_enabled)
                        onToggled: control.setGlobalSetting("audio_capture_enabled", checked)
                    }
                    QQC2.CheckBox {
                        text: "Forward pointer input to interactive wallpapers"
                        checked: Boolean(control.globalSettings.pointer_forwarding_enabled)
                        onToggled: control.setGlobalSetting("pointer_forwarding_enabled", checked)
                    }
                    QQC2.CheckBox {
                        text: "Use a separate renderer for each display"
                        checked: Boolean(control.globalSettings.duplicate_renderers_for_same_wallpaper)
                        onToggled: control.setGlobalSetting("duplicate_renderers_for_same_wallpaper", checked)
                    }
                    Kirigami.Separator { Layout.fillWidth: true }
                    QQC2.Label { Layout.fillWidth: true; text: "Service"; font.bold: true }
                    QQC2.CheckBox {
                        text: "Show plugin update notifications"
                        checked: Boolean(control.globalSettings.plugin_update_notifications)
                        onToggled: control.setGlobalSetting("plugin_update_notifications", checked)
                    }
                    QQC2.CheckBox {
                        text: "Hide the Waywallen tray icon"
                        checked: Boolean(control.globalSettings.hide_tray_icon)
                        onToggled: control.setGlobalSetting("hide_tray_icon", checked)
                    }
                    QQC2.CheckBox {
                        text: "Enable debug logging"
                        checked: Boolean(control.globalSettings.debug_logging_enabled)
                        onToggled: control.setGlobalSetting("debug_logging_enabled", checked)
                    }
                    Kirigami.Separator { Layout.fillWidth: true }
                }
            }

            Rectangle {
                Layout.preferredWidth: 1
                Layout.fillHeight: true
                color: Kirigami.Theme.disabledTextColor
                opacity: 0.35
            }

            QQC2.ScrollView {
                Layout.preferredWidth: 380
                Layout.minimumWidth: 280
                Layout.fillHeight: true
                clip: true
                QQC2.ScrollBar.horizontal.policy: QQC2.ScrollBar.AlwaysOff

                ColumnLayout {
                    width: parent.width
                    spacing: Kirigami.Units.smallSpacing
                    QQC2.Label { Layout.fillWidth: true; text: "Video renderer"; font.bold: true }
                    QQC2.Label {
                        Layout.fillWidth: true
                        text: "These settings are shared by all video wallpapers."
                        opacity: 0.7
                        wrapMode: Text.Wrap
                    }
                    Repeater {
                        model: control.videoSettings
                        delegate: Loader {
                            Layout.fillWidth: true
                            visible: modelData.key !== "custom_extent" ||
                                     String(root.videoSettingValue("resolution")) === "-1"
                            sourceComponent: {
                                if (modelData.choices && modelData.choices.length > 0) return rendererChoiceEditor;
                                if (modelData.type === "bool") return rendererBoolEditor;
                                if (modelData.type === "u32" || modelData.type === "i32" ||
                                    modelData.type === "f32") return rendererSliderEditor;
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
                                    RowLayout {
                                        Layout.fillWidth: true
                                        QQC2.Label { Layout.fillWidth: true; text: modelData.label }
                                        QQC2.Label { text: Number(modelData.value).toLocaleString() }
                                    }
                                    QQC2.Slider {
                                        Layout.fillWidth: true
                                        from: modelData.min !== "" ? Number(modelData.min) : 0
                                        to: modelData.max !== "" ? Number(modelData.max) : 100
                                        stepSize: modelData.step !== "" ? Math.max(0.001, Number(modelData.step)) : 1
                                        value: Number(modelData.value)
                                        onPressedChanged: {
                                            if (!pressed) control.setVideoSetting(modelData.key, value);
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
                    Kirigami.InlineMessage {
                        Layout.fillWidth: true
                        visible: control.error.length > 0
                        type: Kirigami.MessageType.Error
                        text: control.error
                    }
                }
            }

            Item { Layout.fillWidth: true }
        }

        QQC2.ScrollView {
            clip: true
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                width: parent.width
                spacing: Kirigami.Units.smallSpacing

                QQC2.TextField {
                    Layout.preferredWidth: 600
                    text: host.cfg_DisplayName
                    placeholderText: "Automatic per-display name"
                    onTextChanged: host.cfg_DisplayName = text
                }
                QQC2.Label {
                    Layout.fillWidth: true
                    visible: false
                    text: "Steam account"
                    font.bold: true
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.largeSpacing
                    visible: control.remoteAvatar.length > 0 ||
                             String(root.remoteStatus("steam_account").value || "").length > 0
                    Image {
                        Layout.preferredWidth: 72
                        Layout.preferredHeight: 72
                        visible: control.remoteAvatar.length > 0
                        source: control.remoteAvatar
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        cache: true
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        QQC2.Label {
                            Layout.fillWidth: true
                            visible: String(root.remoteStatus("steam_account").value || "").length > 0
                            text: String(root.remoteStatus("steam_account").value || "")
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                        }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    QQC2.Button {
                        text: "Sign in with Steam"
                        visible: control.qrImage.length === 0 &&
                                 (root.remoteAction("steam_sign_in").visible === undefined ||
                                  Boolean(root.remoteAction("steam_sign_in").visible))
                        enabled: control.connected && !control.busy &&
                                 (root.remoteAction("steam_sign_in").enabled === undefined ||
                                  Boolean(root.remoteAction("steam_sign_in").enabled))
                        onClicked: control.beginSteamLogin()
                    }
                    QQC2.Button {
                        text: "Sign out of Steam"
                        visible: control.qrImage.length === 0 &&
                                 Boolean(root.remoteAction("steam_sign_out").visible)
                        enabled: control.connected && !control.busy &&
                                 Boolean(root.remoteAction("steam_sign_out").enabled)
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
                        Layout.preferredWidth: 112
                        Layout.preferredHeight: 112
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
                    visible: false
                    wrapMode: Text.Wrap
                    opacity: 0.7
                    text: "Steam handles Workshop subscriptions and downloads them through the Steam desktop client."
                }
                Kirigami.Separator { Layout.fillWidth: true; visible: false }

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
