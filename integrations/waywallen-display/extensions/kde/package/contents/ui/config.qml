import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import "Plugin/WaywallenDisplayEmbed" as WW

ColumnLayout {
    id: root
    spacing: Kirigami.Units.largeSpacing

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

    property int selectedTab: 0
    property string _probeError: ""
    property string _libVersion: ""
    property var targetModel: {
        var result = [{ label: "Todas as telas", id: "" }];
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

    function propertyLabel(value) {
        return String(value || "")
            .replace(/<style>[\s\S]*?<\/style>/gi, "")
            .replace(/<[^>]*>/g, "")
            .trim();
    }

    function _probeModule() {
        const c = Qt.createComponent("Plugin/PluginInfo.qml", Component.PreferSynchronous, root);
        if (!c) {
            root._probeError = "Não foi possível carregar o módulo de exibição Waywallen.";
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

        QQC2.TabButton { text: "Biblioteca" }
        QQC2.TabButton { text: "Workshop" }
        QQC2.TabButton { text: "Tela e serviço" }
    }

    StackLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        currentIndex: root.selectedTab

        ScrollView {
            clip: true
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                width: parent.width
                spacing: Kirigami.Units.mediumSpacing

                RowLayout {
                    Layout.fillWidth: true
                    QQC2.Label {
                        Layout.fillWidth: true
                        text: control.connected
                              ? "Serviço conectado"
                              : "Conectando ao serviço em segundo plano…"
                        color: control.connected ? Kirigami.Theme.positiveTextColor
                                                 : Kirigami.Theme.neutralTextColor
                    }
                    QQC2.Button {
                        text: "Atualizar"
                        enabled: control.connected && !control.busy
                        onClicked: control.refresh()
                    }
                }

                QQC2.Label {
                    Layout.fillWidth: true
                    visible: control.libraries.length > 0
                    text: control.libraries.length === 1
                          ? "Biblioteca: " + control.libraries[0].path
                          : control.libraries.length + " bibliotecas Steam encontradas"
                    elide: Text.ElideMiddle
                }

                QQC2.ComboBox {
                    id: targetSelector
                    Layout.fillWidth: true
                    model: root.targetModel
                    textRole: "label"
                    valueRole: "id"
                }

                QQC2.Label {
                    visible: control.wallpapers.length === 0
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: control.connected
                          ? "Nenhum wallpaper local foi encontrado. Verifique se o Wallpaper Engine está instalado no Steam e clique em Atualizar."
                          : "O serviço Waywallen ainda não está disponível. Ele será reconectado automaticamente."
                }

                ListView {
                    id: localWallpapers
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.min(contentHeight, 330)
                    clip: true
                    spacing: Kirigami.Units.smallSpacing
                    model: control.wallpapers

                    delegate: QQC2.Frame {
                        width: ListView.view.width
                        implicitHeight: 104
                        padding: Kirigami.Units.smallSpacing

                        RowLayout {
                            anchors.fill: parent
                            spacing: Kirigami.Units.mediumSpacing

                            QQC2.Label {
                                Layout.preferredWidth: 34
                                text: modelData.type === "scene" ? "3D" :
                                      modelData.type === "video" ? "▶" : "WEB"
                                horizontalAlignment: Text.AlignHCenter
                            }

                            Image {
                                Layout.preferredWidth: 116
                                Layout.preferredHeight: 82
                                source: modelData.preview
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                                cache: true
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2
                                QQC2.Label {
                                    Layout.fillWidth: true
                                    text: modelData.name
                                    elide: Text.ElideRight
                                    font.bold: true
                                }
                                QQC2.Label {
                                    Layout.fillWidth: true
                                    text: modelData.type + (modelData.width > 0
                                          ? " · " + modelData.width + "×" + modelData.height : "")
                                    opacity: 0.7
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    QQC2.Button {
                                        text: "Aplicar"
                                        enabled: control.connected
                                        onClicked: root.applyWallpaper(modelData.id)
                                    }
                                    QQC2.Button {
                                        text: "Propriedades"
                                        onClicked: control.loadWallpaper(modelData.id)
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

                ColumnLayout {
                    Layout.fillWidth: true
                    visible: control.selectedWallpaper.id !== undefined
                    spacing: Kirigami.Units.smallSpacing

                    QQC2.Label {
                        Layout.fillWidth: true
                        text: "Propriedades · " + (control.selectedWallpaper.name || "")
                        font.bold: true
                        font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.1
                        wrapMode: Text.Wrap
                    }

                    QQC2.Label {
                        Layout.fillWidth: true
                        visible: control.selectedWallpaper.schemaAvailable === false ||
                                 (control.selectedWallpaper.properties || []).length === 0
                        opacity: 0.7
                        wrapMode: Text.Wrap
                        text: "Este wallpaper não expõe propriedades editáveis."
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
                                id: textEditor
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    QQC2.Label { text: modelData.text }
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

                Kirigami.InlineMessage {
                    Layout.fillWidth: true
                    visible: control.error.length > 0
                    type: Kirigami.MessageType.Error
                    text: control.error
                }
            }
        }

        ScrollView {
            clip: true
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                width: parent.width
                spacing: Kirigami.Units.mediumSpacing

                QQC2.Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: "Pesquise e assine wallpapers do Steam Workshop sem abrir a interface do Waywallen."
                }

                RowLayout {
                    Layout.fillWidth: true
                    QQC2.TextField {
                        id: workshopQuery
                        Layout.fillWidth: true
                        placeholderText: "Pesquisar no Workshop…"
                        onAccepted: control.searchWorkshop(text)
                    }
                    QQC2.Button {
                        text: "Pesquisar"
                        enabled: control.connected && workshopQuery.text.length > 0
                        onClicked: control.searchWorkshop(workshopQuery.text)
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    QQC2.Button {
                        text: "Entrar com Steam"
                        enabled: control.connected
                        onClicked: control.beginSteamLogin()
                    }
                    QQC2.Button {
                        text: "Sair da Steam"
                        enabled: control.connected
                        onClicked: control.signOutSteam()
                    }
                    QQC2.Button {
                        text: "Cancelar"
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
                    text: "A assinatura é feita pelo serviço Steam. Para que o cliente Steam baixe os itens assinados, mantenha o Steam desktop aberto. O instalador já prepara o plugin OWE; não é necessário instalá-lo manualmente."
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
                                    text: modelData.subscribed ? "Remover assinatura" : "Assinar"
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

        ScrollView {
            clip: true
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                width: parent.width
                spacing: Kirigami.Units.mediumSpacing

                QQC2.TextField {
                    Layout.fillWidth: true
                    text: cfg_DisplayName
                    placeholderText: "Nome automático por tela"
                    onTextChanged: cfg_DisplayName = text
                }
                QQC2.CheckBox {
                    text: "Exibir diagnóstico do display"
                    checked: cfg_ShowDiagnostics
                    onToggled: cfg_ShowDiagnostics = checked
                }
                QQC2.CheckBox {
                    text: "Encaminhar eventos do mouse ao wallpaper"
                    checked: cfg_MouseForward
                    onToggled: cfg_MouseForward = checked
                }
                QQC2.CheckBox {
                    text: "Usar a cor de destaque do wallpaper"
                    checked: cfg_AccentColorFromWallpaper
                    onToggled: cfg_AccentColorFromWallpaper = checked
                }

                QQC2.Label {
                    Layout.fillWidth: true
                    text: "Telas detectadas"
                    font.bold: true
                }
                Repeater {
                    model: control.displays
                    delegate: QQC2.Label {
                        Layout.fillWidth: true
                        text: modelData.name + " — " + modelData.width + "×" + modelData.height
                               + (modelData.selectable ? "" : " (indisponível)")
                    }
                }

                QQC2.Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: "O serviço de renderização funciona em segundo plano e não instala nem inicia a interface gráfica do Waywallen."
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
