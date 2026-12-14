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
    */waywallen-test-x86_64.AppImage)
        source="$TEST_FIXTURE_ROOT/waywallen-test-x86_64.AppImage"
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
import zipfile

root = pathlib.Path(os.environ["TEST_FIXTURE_ROOT"])
root.mkdir(parents=True, exist_ok=True)

appimage = root / "waywallen-test-x86_64.AppImage"
appimage.write_text(
    """#!/usr/bin/env bash
set -Eeuo pipefail
[[ "$1" == "--appimage-extract" ]] || exit 2
mkdir -p squashfs-root/usr/bin \
    squashfs-root/usr/share/applications \
    squashfs-root/usr/share/icons/hicolor/scalable/apps
printf '#!/usr/bin/env bash\\nexit 0\\n' > squashfs-root/AppRun
printf '#!/usr/bin/env bash\\nexit 0\\n' > squashfs-root/usr/bin/waywallen
printf '#!/usr/bin/env bash\\nexit 0\\n' > squashfs-root/usr/bin/waywallen-ui
printf '[Desktop Entry]\\nName=Waywallen\\n' \
    > squashfs-root/usr/share/applications/org.waywallen.waywallen.desktop
printf '<svg/>\\n' \
    > squashfs-root/usr/share/icons/hicolor/scalable/apps/org.waywallen.waywallen.svg
chmod +x squashfs-root/AppRun squashfs-root/usr/bin/waywallen \
    squashfs-root/usr/bin/waywallen-ui
""",
    encoding="utf-8",
)
appimage.chmod(0o755)

owe = root / "open-wallpaper-engine-test.zip"
with zipfile.ZipFile(owe, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    archive.writestr(
        "plugin.toml",
        '[plugin]\nid = "org.waywallen.open-wallpaper-engine"\nname = "Wallpaper Engine"\nversion = "test"\n',
    )
    archive.writestr("files.txt", "renderer.bin\n")
    archive.writestr("renderer.bin", "test renderer")

kde = root / "wallpaper-engine-kde-test.zip"
with zipfile.ZipFile(kde, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("package-test.txt", "integrated KDE package")

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

components = {
    "waywallen": appimage,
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

app_dir="$XDG_DATA_HOME/wallpaper-engine-kde-plugin/waywallen.AppDir"
plugin_dir="$XDG_DATA_HOME/waywallen/plugins/org.waywallen.open-wallpaper-engine"
service_file="$XDG_CONFIG_HOME/systemd/user/wallpaper-engine-kde.service"

[[ -x "$app_dir/AppRun" ]]
[[ -x "$app_dir/usr/bin/waywallen" ]]
[[ ! -e "$app_dir/usr/bin/waywallen-ui" ]]
[[ ! -e "$app_dir/usr/share/applications/org.waywallen.waywallen.desktop" ]]
[[ -f "$plugin_dir/plugin.toml" && -f "$plugin_dir/files.txt" ]]
[[ -f "$service_file" ]]
grep -Fq -- '--no-ui --no-tray --ws-port=49273' "$service_file"
grep -Fq 'kpackagetool6 --type Plasma/Wallpaper --install' "$TEST_COMMAND_LOG"
grep -Fq 'systemctl --user enable --now wallpaper-engine-kde.service' "$TEST_COMMAND_LOG"
grep -Fq '/integrated-waywallen-manifest-x86_64.json' "$TEST_CURL_LOG"
grep -Fq '/waywallen-test-x86_64.AppImage' "$TEST_CURL_LOG"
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
