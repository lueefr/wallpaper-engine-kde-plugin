#!/usr/bin/env bash
set -Eeuo pipefail

fail() {
    printf 'Erro na integração KDE: %s\n' "$*" >&2
    exit 1
}

[[ $# -eq 1 ]] || fail "uso: $0 CAMINHO_DO_WAYWALLEN-DISPLAY"
display_dir="$(cd "$1" && pwd -P)"
source_root="$(cd "$(dirname "$0")/.." && pwd -P)/integrations/waywallen-display"

[[ -f "$display_dir/plugins/qml/CMakeLists.txt" ]] || fail "CMakeLists.txt do módulo QML não encontrado"
[[ -f "$display_dir/extensions/kde/package/contents/ui/config.qml" ]] || fail "config.qml upstream não encontrado"

python3 - "$display_dir" "$source_root" <<'PY'
import json
import pathlib
import shutil
import sys

display = pathlib.Path(sys.argv[1])
source = pathlib.Path(sys.argv[2])
cmake_path = display / "plugins/qml/CMakeLists.txt"
cmake = cmake_path.read_text(encoding="utf-8")

old_find = "find_package(Qt6 6.2 REQUIRED COMPONENTS Quick Gui Qml DBus)"
new_find = "find_package(Qt6 6.2 REQUIRED COMPONENTS Quick Gui Qml DBus WebSockets)"
if old_find not in cmake:
    raise SystemExit("A declaração Qt6 do upstream mudou; revise a integração antes de continuar.")
cmake = cmake.replace(old_find, new_find, 1)

old_sources = "        WaywallenDisplay.hpp\n        WindowPattern.hpp"
new_sources = (
    "        WaywallenDisplay.hpp\n"
    "        WaywallenControl.hpp\n"
    "        WaywallenControl.cpp\n"
    "        WaywallenControlProperties.cpp\n"
    "        WindowPattern.hpp"
)
if old_sources not in cmake:
    raise SystemExit("A lista de fontes QML upstream mudou; revise a integração antes de continuar.")
cmake = cmake.replace(old_sources, new_sources, 1)

old_link = "    Qt6::DBus\n    waywallen_display_static)"
new_link = "    Qt6::DBus\n    Qt6::WebSockets\n    waywallen_display_static)"
if old_link not in cmake:
    raise SystemExit("O bloco de link QML upstream mudou; revise a integração antes de continuar.")
cmake = cmake.replace(old_link, new_link, 1)
cmake_path.write_text(cmake, encoding="utf-8")

for name in (
    "WaywallenControl.hpp",
    "WaywallenControl.cpp",
    "WaywallenControlProperties.cpp",
):
    source_file = source / "plugins/qml" / name
    if not source_file.is_file():
        raise SystemExit(f"Arquivo de integração ausente: {source_file}")
    shutil.copy2(source_file, display / "plugins/qml" / name)

cpp_path = display / "plugins/qml/WaywallenControl.cpp"
cpp = cpp_path.read_text(encoding="utf-8")
old_connect = """void WaywallenControl::connectToDaemon() {
    if (m_connected || m_socket.state() == QAbstractSocket::ConnectingState ||
        m_socket.state() == QAbstractSocket::ConnectedState) {
        return;
    }
"""
new_connect = """void WaywallenControl::connectToDaemon() {
    m_started = true;
    if (m_connected || m_socket.state() == QAbstractSocket::ConnectingState ||
        m_socket.state() == QAbstractSocket::ConnectedState) {
        return;
    }
"""
if old_connect not in cpp:
    raise SystemExit("O ponto de conexão do cliente mudou; revise o retry antes de compilar.")
cpp = cpp.replace(old_connect, new_connect, 1)

old_signal = "&QWebSocket::errorOccurred"
if old_signal not in cpp:
    raise SystemExit("O sinal de erro QWebSocket não foi encontrado.")
cpp = cpp.replace(
    old_signal,
    "QOverload<QAbstractSocket::SocketError>::of(&QWebSocket::error)",
    1,
)

old_numeric = """    if (value.metaType().id() == QMetaType::Bool)
        wireValue = value.toBool() ? QStringLiteral("true") : QStringLiteral("false");
    else if (value.canConvert<double>())
        wireValue = QString::number(value.toDouble(), 'g', 15);
    else
        wireValue = value.toString();
"""
new_numeric = """    const int valueType = value.metaType().id();
    if (valueType == QMetaType::Bool)
        wireValue = value.toBool() ? QStringLiteral("true") : QStringLiteral("false");
    else if (valueType == QMetaType::Double || valueType == QMetaType::Float ||
             valueType == QMetaType::Int || valueType == QMetaType::UInt ||
             valueType == QMetaType::LongLong || valueType == QMetaType::ULongLong)
        wireValue = QString::number(value.toDouble(), 'g', 15);
    else
        wireValue = value.toString();
"""
if old_numeric not in cpp:
    raise SystemExit("A serialização das propriedades mudou; revise o patch de tipos.")
cpp = cpp.replace(old_numeric, new_numeric, 1)
cpp_path.write_text(cpp, encoding="utf-8")

config_source = source / "extensions/kde/package/contents/ui/config.qml"
if not config_source.is_file():
    raise SystemExit("A configuração integrada do Plasma não foi encontrada.")
shutil.copy2(
    config_source,
    display / "extensions/kde/package/contents/ui/config.qml",
)

metadata_path = display / "extensions/kde/package/metadata.json"
metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
plugin = metadata.setdefault("KPlugin", {})
plugin["Name"] = "Wallpaper Engine for KDE"
plugin["Description"] = (
    "Wallpaper Engine scenes, web wallpapers and Steam Workshop in KDE Plasma"
)
plugin["Website"] = "https://github.com/lueefr/wallpaper-engine-kde-plugin"
metadata_path.write_text(
    json.dumps(metadata, indent=4, ensure_ascii=False) + "\n",
    encoding="utf-8",
)

if "Qt6::WebSockets" not in cmake:
    raise SystemExit("Qt WebSockets não foi adicionado ao módulo.")
print("Painel integrado do Plasma e cliente WebSocket instalados na árvore de build.")
PY

git -C "$display_dir" diff --check
