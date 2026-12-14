#!/usr/bin/env bash
set -Eeuo pipefail

fail() {
    printf 'KDE integration error: %s\n' "$*" >&2
    exit 1
}

[[ $# -eq 1 ]] || fail "uso: $0 CAMINHO_DO_WAYWALLEN-DISPLAY"
display_dir="$(cd "$1" && pwd -P)"
source_root="$(cd "$(dirname "$0")/.." && pwd -P)/integrations/waywallen-display"

[[ -f "$display_dir/plugins/qml/CMakeLists.txt" ]] || fail "QML module CMakeLists.txt was not found"
[[ -f "$display_dir/extensions/kde/package/contents/ui/config.qml" ]] || fail "Upstream config.qml was not found"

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
        raise SystemExit(f"Missing integration file: {source_file}")
    shutil.copy2(source_file, display / "plugins/qml" / name)

config_dir = source / "extensions/kde/package/contents/ui"
for name in ("config.qml", "WaywallenConfigurationContent.qml"):
    config_source = config_dir / name
    if not config_source.is_file():
        raise SystemExit(f"The integrated Plasma configuration file was not found: {name}")
    shutil.copy2(
        config_source,
        display / "extensions/kde/package/contents/ui" / name,
    )

# Keep the package ID used by the original Wallpaper Engine for KDE
# provider so kpackagetool6 upgrades it instead of adding a second entry.
package_id = "com.github.catsout.wallpaperEngineKde"
for path in (
    display / "CMakeLists.txt",
    display / "plugins/qml/CMakeLists.txt",
):
    content = path.read_text(encoding="utf-8")
    content, path_count = content.replace("org.waywallen.kde/", package_id + "/"), content.count(
        "org.waywallen.kde/"
    )
    if path_count == 0:
        raise SystemExit(f"No KDE package paths found to migrate in {path}")
    if path == display / "CMakeLists.txt":
        content, root_count = content.replace(
            "DESTINATION org.waywallen.kde",
            f"DESTINATION {package_id}",
        ), content.count("DESTINATION org.waywallen.kde")
        if root_count < 2:
            raise SystemExit("The upstream KDE package/install destinations changed.")
    path.write_text(content, encoding="utf-8")

metadata_path = display / "extensions/kde/package/metadata.json"
metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
plugin = metadata.setdefault("KPlugin", {})
plugin["Id"] = package_id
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
    raise SystemExit("Qt WebSockets was not added to the module.")
if plugin.get("Id") != package_id:
    raise SystemExit("The legacy Plasma package ID was not preserved.")
for path in (display / "CMakeLists.txt", display / "plugins/qml/CMakeLists.txt"):
    if "org.waywallen.kde/contents/" in path.read_text(encoding="utf-8"):
        raise SystemExit(f"Um caminho do pacote ainda usa o ID antigo: {path}")
if not (display / "plugins/qml/WaywallenControl.cpp").is_file():
    raise SystemExit("The control client was not copied.")
print("Painel integrado do Plasma e cliente WebSocket instalados na árvore de build.")
PY

git -C "$display_dir" diff --check
