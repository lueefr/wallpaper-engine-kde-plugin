#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
installer="$repo_root/install.sh"
tmp="$(mktemp -d)"
cleanup() {
    rm -rf "$tmp"
}
trap cleanup EXIT INT TERM

mkdir -p "$tmp/bin" "$tmp/qt6" "$tmp/tmp" "$tmp/runtime" \
    "$tmp/home" "$tmp/data" "$tmp/config"
: > "$tmp/qt6/libQt6WebSockets.so.6"

export PATH="$tmp/bin:$PATH"
export HOME="$tmp/home"
export XDG_DATA_HOME="$tmp/data"
export XDG_CONFIG_HOME="$tmp/config"
export XDG_RUNTIME_DIR="$tmp/runtime"
export TMPDIR="$tmp/tmp"
export QT6_LIBRARY_PATHS="$tmp/qt6"
export TEST_FIXTURE_ROOT="$tmp/fixtures/good"
export TEST_COMMAND_LOG="$tmp/commands.log"
export TEST_CURL_LOG="$tmp/curl.log"
export TEST_KDE_INSTALLED=0

python3 - "$XDG_RUNTIME_DIR/bus" <<'PY'
import socket
import sys

bus = socket.socket(socket.AF_UNIX)
bus.bind(sys.argv[1])
bus.close()
PY

cat > "$tmp/bin/curl" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail

url=""
output=""
while (($#)); do
    case "$1" in
        --output)
            output="$2"
            shift 2
            ;;
        http://*|https://*)
            url="$1"
            shift
            ;;
        *)
            shift
            ;;
    esac
done

[[ -n "$url" && -n "$output" ]] || {
    printf 'Unexpected curl arguments: %s\n' "$*" >&2
    exit 2
}
printf '%s\n' "$url" >> "$TEST_CURL_LOG"

case "$url" in
    */releases/tags/integrated-nightly)
        source="$TEST_FIXTURE_ROOT/release.json"
        ;;
    */integrated-waywallen-manifest-x86_64.json)
        source="$TEST_FIXTURE_ROOT/integrated-waywallen-manifest-x86_64.json"
        ;;
    */waywallen-runtime-test-x86_64.tar.gz)
        source="$TEST_FIXTURE_ROOT/waywallen-runtime-test-x86_64.tar.gz"
        ;;
    */open-wallpaper-engine-test.zip)
        source="$TEST_FIXTURE_ROOT/open-wallpaper-engine-test.zip"
        ;;
    */wallpaper-engine-kde-test.zip)
        source="$TEST_FIXTURE_ROOT/wallpaper-engine-kde-test.zip"
        ;;
    *)
        printf 'Unexpected download URL: %s\n' "$url" >&2
        exit 3
        ;;
esac

[[ -s "$source" ]] || {
    printf 'Fixture is missing: %s\n' "$source" >&2
    exit 4
}
cp "$source" "$output"
SH

cat > "$tmp/bin/plasmashell" <<'SH'
#!/usr/bin/env bash
printf 'plasmashell 6.6.5\n'
SH

cat > "$tmp/bin/kpackagetool6" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail

if [[ " $* " == *" --list "* ]]; then
    if [[ "$TEST_KDE_INSTALLED" == "1" ]]; then
        printf 'com.github.catsout.wallpaperEngineKde\n'
    else
        printf 'another.wallpaper.provider\n'
    fi
    exit 0
fi

printf 'kpackagetool6 %s\n' "$*" >> "$TEST_COMMAND_LOG"
if [[ " $* " == *" --install "* || " $* " == *" --upgrade "* ]]; then
    archive="${@: -1}"
    python3 - "$archive" "$XDG_DATA_HOME/plasma/wallpapers" <<'PY'
import pathlib
import stat
import sys
import zipfile

archive_path = pathlib.Path(sys.argv[1])
destination = pathlib.Path(sys.argv[2])
destination.mkdir(parents=True, exist_ok=True)
with zipfile.ZipFile(archive_path) as package:
    for entry in package.infolist():
        relative = pathlib.PurePosixPath(entry.filename.replace("\\\\", "/"))
        parts = tuple(part for part in relative.parts if part not in ("", ".", "./"))
        if not parts or relative.is_absolute() or any(part == ".." for part in parts):
            raise SystemExit(f"Unsafe package fixture path: {entry.filename!r}")
        output = destination.joinpath(*parts)
        if entry.is_dir():
            output.mkdir(parents=True, exist_ok=True)
            continue
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_bytes(package.read(entry))
        permissions = (entry.external_attr >> 16) & 0o777
        if permissions:
            output.chmod(permissions)
PY
fi
SH

cat > "$tmp/bin/systemctl" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail

printf 'systemctl %s\n' "$*" >> "$TEST_COMMAND_LOG"
if [[ " $* " == *" list-unit-files "* ]]; then
    printf 'plasma-plasmashell.service enabled\n'
fi
SH

cat > "$tmp/bin/busctl" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == "--user" && "$2" == "status" ]]; then
    exit 1
fi
printf 'Unexpected busctl command: %s\n' "$*" >&2
exit 2
SH

chmod +x "$tmp/bin/curl" "$tmp/bin/plasmashell" "$tmp/bin/kpackagetool6" \
    "$tmp/bin/systemctl" "$tmp/bin/busctl"

python3 - "$TEST_FIXTURE_ROOT" <<'PY'
import hashlib
import json
import os
import pathlib
import stat
import zipfile

root = pathlib.Path(os.environ["TEST_FIXTURE_ROOT"])
root.mkdir(parents=True, exist_ok=True)

import io
import tarfile

runtime = root / "waywallen-runtime-test-x86_64.tar.gz"
runtime_files = {
    "waywallen-runtime/waywallen-launcher": b"#!/usr/bin/env bash\nexec \"$(dirname \"$0\")/bin/waywallen\" \"$@\"\n",
    "waywallen-runtime/bin/waywallen": b"#!/usr/bin/env bash\nexit 0\n",
    "waywallen-runtime/bin/waywallen-layer-shell": b"#!/usr/bin/env bash\nexit 0\n",
    "waywallen-runtime/bin/waywallen-x11": b"#!/usr/bin/env bash\nexit 0\n",
}
with tarfile.open(runtime, "w:gz") as archive:
    for name, content in runtime_files.items():
        info = tarfile.TarInfo(name)
        info.size = len(content)
        info.mode = 0o755
        archive.addfile(info, io.BytesIO(content))

owe = root / "open-wallpaper-engine-test.zip"
with zipfile.ZipFile(owe, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    archive.writestr(
        "plugin.toml",
        '[plugin]\nid = "org.waywallen.open-wallpaper-engine"\nname = "Wallpaper Engine"\nversion = "test"\n',
    )
    archive.writestr("files.txt", "bin/owe-scene\n")
    for path, content in (
        ("bin/owe-scene", b"mock OWE scene renderer"),
        ("bin/weweb/owe-web", b"mock OWE web renderer"),
    ):
        info = zipfile.ZipInfo(path)
        info.external_attr = (stat.S_IFREG | 0o755) << 16
        archive.writestr(info, content)

    archive.writestr(
        "bundled-plugins/org.waywallen.video/plugin.toml",
        '[plugin]\nid = "org.waywallen.video"\nname = "Video"\nversion = "test"\n',
    )
    archive.writestr(
        "bundled-plugins/org.waywallen.video/files.txt",
        "bin/waywallen-video-renderer\n",
    )
    video_binary = zipfile.ZipInfo(
        "bundled-plugins/org.waywallen.video/bin/waywallen-video-renderer"
    )
    video_binary.external_attr = (stat.S_IFREG | 0o755) << 16
    archive.writestr(video_binary, b"mock Waywallen video renderer")

    for library in (
        "libwaywallen-bridge.so",
        "libavcodec.so.61",
        "libavformat.so.61",
        "libavutil.so.59",
        "libswscale.so.8",
        "libswresample.so.5",
    ):
        info = zipfile.ZipInfo("bundled-runtime/lib/" + library)
        info.external_attr = (stat.S_IFREG | 0o755) << 16
        archive.writestr(info, b"mock shared library")

    link = zipfile.ZipInfo("bundled-runtime/lib/libwaywallen-bridge.so.0")
    link.create_system = 3
    link.external_attr = (stat.S_IFLNK | 0o777) << 16
    archive.writestr(link, "libwaywallen-bridge.so")

kde = root / "wallpaper-engine-kde-test.zip"
with zipfile.ZipFile(kde, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("com.github.catsout.wallpaperEngineKde/metadata.json", "{}")
    qml_plugin = (
        "com.github.catsout.wallpaperEngineKde/contents/ui/Plugin/"
        "WaywallenDisplayEmbed/libwaywallen-display-qml.so"
    )
    info = zipfile.ZipInfo(qml_plugin)
    info.external_attr = (stat.S_IFREG | 0o644) << 16
    archive.writestr(info, b"mock QML plugin library")

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

components = {
    "waywallen": runtime,
    "open_wallpaper_engine": owe,
    "waywallen_display": kde,
}
manifest = {
    "format": 2,
    "release_tag": "integrated-nightly",
    "architecture": "x86_64",
    "components": {
        key: {"artifact": path.name, "sha256": digest(path), "version": "test"}
        for key, path in components.items()
    },
}
manifest_path = root / "integrated-waywallen-manifest-x86_64.json"
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

release = {
    "assets": [{
        "name": manifest_path.name,
        "browser_download_url": (
            "https://github.com/lueefr/wallpaper-engine-kde-plugin/"
            "releases/download/integrated-nightly/" + manifest_path.name
        ),
    }]
}
(root / "release.json").write_text(json.dumps(release), encoding="utf-8")
PY

printf 'Running a clean install with three independent, hash-verified artifacts...\n'
"$installer"

runtime_dir="$XDG_DATA_HOME/wallpaper-engine-kde-plugin/waywallen-runtime"
plugin_dir="$XDG_DATA_HOME/waywallen/plugins/org.waywallen.open-wallpaper-engine"
video_plugin_dir="$XDG_DATA_HOME/waywallen/plugins/org.waywallen.video"
renderer_runtime_dir="$XDG_DATA_HOME/waywallen/.runtime/lib"
service_file="$XDG_CONFIG_HOME/systemd/user/wallpaper-engine-kde.service"

[[ -x "$runtime_dir/waywallen-launcher" ]]
[[ -x "$runtime_dir/bin/waywallen" ]]
[[ -x "$runtime_dir/bin/waywallen-layer-shell" ]]
[[ -x "$runtime_dir/bin/waywallen-x11" ]]
[[ ! -e "$runtime_dir/bin/waywallen-ui" ]]
[[ -f "$plugin_dir/plugin.toml" && -f "$plugin_dir/files.txt" ]]
[[ -x "$plugin_dir/bin/owe-scene" ]]
[[ -f "$video_plugin_dir/plugin.toml" && -f "$video_plugin_dir/files.txt" ]]
[[ -x "$video_plugin_dir/bin/waywallen-video-renderer" ]]
[[ -s "$renderer_runtime_dir/libwaywallen-bridge.so" ]]
[[ -s "$renderer_runtime_dir/libavcodec.so.61" ]]
[[ -L "$renderer_runtime_dir/libwaywallen-bridge.so.0" ]]
[[ "$(readlink "$renderer_runtime_dir/libwaywallen-bridge.so.0")" == "libwaywallen-bridge.so" ]]
[[ -f "$service_file" ]]
qml_plugin="$XDG_DATA_HOME/plasma/wallpapers/com.github.catsout.wallpaperEngineKde/contents/ui/Plugin/WaywallenDisplayEmbed/libwaywallen-display-qml.so"
[[ -x "$qml_plugin" ]]
grep -Fq -- '--no-ui --no-tray --ws-port=49273' "$service_file"
grep -Fq 'kpackagetool6 --type Plasma/Wallpaper --install' "$TEST_COMMAND_LOG"
grep -Fq 'systemctl --user enable --now wallpaper-engine-kde.service' "$TEST_COMMAND_LOG"
grep -Fq '/integrated-waywallen-manifest-x86_64.json' "$TEST_CURL_LOG"
grep -Fq '/waywallen-runtime-test-x86_64.tar.gz' "$TEST_CURL_LOG"
grep -Fq '/open-wallpaper-engine-test.zip' "$TEST_CURL_LOG"
grep -Fq '/wallpaper-engine-kde-test.zip' "$TEST_CURL_LOG"
! grep -Fq 'waywallen-ui' "$service_file"

printf 'Running an upgrade to verify the existing Plasma package is replaced...\n'
export TEST_KDE_INSTALLED=1
"$installer"
grep -Fq 'kpackagetool6 --type Plasma/Wallpaper --upgrade' "$TEST_COMMAND_LOG"

printf 'Checking that a bad SHA-256 aborts before touching installed components...\n'
cp -a "$TEST_FIXTURE_ROOT" "$tmp/fixtures/bad"
export TEST_FIXTURE_ROOT="$tmp/fixtures/bad"
python3 - "$TEST_FIXTURE_ROOT/integrated-waywallen-manifest-x86_64.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as file:
    manifest = json.load(file)
manifest["components"]["open_wallpaper_engine"]["sha256"] = "0" * 64
with open(path, "w", encoding="utf-8") as file:
    json.dump(manifest, file)
PY

before="$(wc -l < "$TEST_COMMAND_LOG")"
if "$installer"; then
    printf 'Installer unexpectedly accepted an invalid SHA-256.\n' >&2
    exit 1
fi
after="$(wc -l < "$TEST_COMMAND_LOG")"
[[ "$before" == "$after" ]]

printf '\nInstaller end-to-end checks passed: clean install, upgrade, headless service and SHA-256 rejection.\n'
