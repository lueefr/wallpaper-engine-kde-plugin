#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly REPOSITORY="lueefr/wallpaper-engine-kde-plugin"
readonly RELEASE_TAG="integrated-nightly"
readonly KDE_PACKAGE_ID="com.github.catsout.wallpaperEngineKde"
readonly OWE_PLUGIN_ID="org.waywallen.open-wallpaper-engine"
readonly VIDEO_PLUGIN_ID="org.waywallen.video"
readonly CONTROL_PORT="49273"

info() {
    printf '\n\033[1;36m==> %s\033[0m\n' "$*"
}

warn() {
    printf '\n\033[1;33mAviso:\033[0m %s\n' "$*" >&2
}

fail() {
    printf '\n\033[1;31mErro:\033[0m %s\n' "$*" >&2
    exit 1
}

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    fail "Run this installer as your regular user, without sudo. Installation is user-local."
fi

[[ -n "${HOME:-}" && -d "$HOME" ]] || fail "HOME is not set or does not exist."

case "$(uname -m)" in
    x86_64) ARCH="x86_64" ;;
    aarch64|arm64) ARCH="aarch64" ;;
    *) fail "Unsupported architecture: $(uname -m). Supported architectures: x86_64 and aarch64." ;;
esac

for command_name in curl python3 sha256sum tar kpackagetool6 plasmashell systemctl; do
    command -v "$command_name" >/dev/null 2>&1 \
        || fail "Missing dependency: $command_name"
done

python3 - <<'PY'
import sys
if sys.version_info < (3, 11):
    raise SystemExit("É necessário Python 3.11 ou superior.")
PY

PLASMA_VERSION="$(plasmashell --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n1 || true)"
[[ -n "$PLASMA_VERSION" ]] || fail "Could not detect the KDE Plasma version."
[[ "${PLASMA_VERSION%%.*}" == "6" ]] \
    || fail "Este pacote requer KDE Plasma 6; versão detectada: $PLASMA_VERSION."

if [[ -z "${XDG_RUNTIME_DIR:-}" || ! -S "${XDG_RUNTIME_DIR}/bus" ]]; then
    fail "The user D-Bus session is unavailable. Run this installer from inside your KDE session."
fi

find_qt_websockets() {
    local lib_dir
    local matches
    local search_paths="${QT6_LIBRARY_PATHS:-/usr/lib:/usr/lib64:/lib:/lib64:/usr/local/lib}"
    local -a library_dirs=()
    IFS=: read -r -a library_dirs <<< "$search_paths"
    shopt -s nullglob
    for lib_dir in "${library_dirs[@]}"; do
        [[ -d "$lib_dir" ]] || continue
        matches=("$lib_dir"/libQt6WebSockets.so.6*)
        if (("${#matches[@]}")); then
            shopt -u nullglob
            return 0
        fi
    done
    shopt -u nullglob
    return 1
}

install_qt_websockets() {
    find_qt_websockets && return 0
    info "Instalando a dependência Qt 6 WebSockets do painel Plasma"

    if command -v yay >/dev/null 2>&1; then
        yay -S --needed --noconfirm qt6-websockets \
            || fail "Could not install qt6-websockets."
    elif command -v pacman >/dev/null 2>&1; then
        command -v sudo >/dev/null 2>&1 || fail "sudo é necessário para instalar qt6-websockets."
        sudo pacman -S --needed --noconfirm qt6-websockets \
            || fail "Could not install qt6-websockets."
    elif command -v apt-get >/dev/null 2>&1; then
        command -v sudo >/dev/null 2>&1 || fail "sudo é necessário para instalar libqt6websockets6."
        sudo apt-get update
        sudo apt-get install -y libqt6websockets6
    elif command -v dnf >/dev/null 2>&1; then
        command -v sudo >/dev/null 2>&1 || fail "sudo é necessário para instalar qt6-qtwebsockets."
        sudo dnf install -y qt6-qtwebsockets
    elif command -v zypper >/dev/null 2>&1; then
        command -v sudo >/dev/null 2>&1 || fail "sudo é necessário para instalar libQt6WebSockets6."
        sudo zypper --non-interactive install libQt6WebSockets6
    else
        fail "Qt 6 WebSockets is not installed, and no supported package manager was found."
    fi

    find_qt_websockets || fail "libQt6WebSockets.so.6 was not found after installation."
}

install_qt_websockets

stop_existing_waywallen() {
    local daemon="org.waywallen.waywallen.Daemon"
    local object="/org/waywallen/waywallen/Daemon"
    local interface="org.waywallen.waywallen.Daemon1"

    command -v busctl >/dev/null 2>&1 \
        || fail "busctl was not found. Install the full systemd package before continuing."

    if ! busctl --user status "$daemon" >/dev/null 2>&1; then
        return 0
    fi

    info "Encerrando a instância Waywallen anterior para evitar conflito de daemon/porta"
    busctl --user call "$daemon" "$object" "$interface" Quit \
        >/dev/null 2>&1 \
        || fail "The existing Waywallen instance did not accept the Quit command. Close it and run the installer again."

    for _ in {1..30}; do
        if ! busctl --user status "$daemon" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.5
    done

    fail "The existing Waywallen instance did not stop. Close it and run the installer again."
}

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
RUNTIME_ROOT="$DATA_HOME/wallpaper-engine-kde-plugin"
RUNTIME_DIR="$RUNTIME_ROOT/waywallen-runtime"
PLUGIN_ROOT="$DATA_HOME/waywallen/plugins"
SERVICE_DIR="$CONFIG_HOME/systemd/user"
SERVICE_FILE="$SERVICE_DIR/wallpaper-engine-kde.service"

[[ "$DATA_HOME" = /* && "$CONFIG_HOME" = /* ]] \
    || fail "XDG_DATA_HOME e XDG_CONFIG_HOME precisam ser caminhos absolutos."

TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/wallpaper-engine-kde.XXXXXXXX")"
cleanup() {
    rm -rf "$TEMP_DIR"
}
trap cleanup EXIT INT TERM

API_URL="https://api.github.com/repos/$REPOSITORY/releases/tags/$RELEASE_TAG"
RELEASE_JSON="$TEMP_DIR/release.json"
MANIFEST_NAME="integrated-waywallen-manifest-$ARCH.json"
BASE_URL="https://github.com/$REPOSITORY/releases/download/$RELEASE_TAG"

info "Checking the latest integrated distribution"
curl --fail --location --retry 4 --retry-all-errors \
    --connect-timeout 20 \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "$API_URL" --output "$RELEASE_JSON"

MANIFEST_URL="$(python3 - "$RELEASE_JSON" "$MANIFEST_NAME" <<'PY'
import json
import sys

release_path, manifest_name = sys.argv[1:]
with open(release_path, encoding="utf-8") as file:
    release = json.load(file)

asset = next(
    (item for item in release.get("assets", []) if item.get("name") == manifest_name),
    None,
)
if asset is None:
    raise SystemExit(
        f"The release does not contain {manifest_name} yet. "
        "The first integrated build must finish before installation can proceed."
    )
print(asset["browser_download_url"])
PY
)" || fail "Could not find the manifest for $ARCH in release $RELEASE_TAG."

info "Downloading the manifest and resolving the three separate packages"
MANIFEST_PATH="$TEMP_DIR/$MANIFEST_NAME"
curl --fail --location --retry 4 --retry-all-errors \
    --connect-timeout 20 "$MANIFEST_URL" --output "$MANIFEST_PATH"

python3 - "$MANIFEST_PATH" "$ARCH" > "$TEMP_DIR/components.list" <<'PY' || fail "The download manifest is invalid."
import json
import pathlib
import re
import sys

manifest_path, expected_arch = sys.argv[1:]
with open(manifest_path, encoding="utf-8") as file:
    manifest = json.load(file)

if manifest.get("format") != 2:
    raise SystemExit("Unsupported manifest format.")
if manifest.get("architecture") != expected_arch:
    raise SystemExit("The manifest architecture does not match this system.")
if manifest.get("release_tag") != "integrated-nightly":
    raise SystemExit("The manifest does not belong to the expected integrated release.")

for key in ("waywallen", "waywallen_display", "open_wallpaper_engine"):
    component = manifest.get("components", {}).get(key)
    if not isinstance(component, dict):
        raise SystemExit(f"Missing component in manifest: {key}")

    artifact = component.get("artifact", "")
    digest = component.get("sha256", "")
    if pathlib.PurePosixPath(artifact).name != artifact or not re.fullmatch(
        r"[A-Za-z0-9._+-]+", artifact
    ):
        raise SystemExit(f"Invalid artifact name: {artifact!r}")
    if not re.fullmatch(r"[0-9a-fA-F]{64}", digest):
        raise SystemExit(f"Invalid SHA-256 digest for {key}")

    print(f"{key}\t{artifact}\t{digest}")
    print(
        f"  {key}: {component.get('version', 'versão desconhecida')} "
        f"({component.get('commit', 'sem commit')})",
        file=sys.stderr,
    )
PY

declare -A PACKAGES=()
while IFS=$'\t' read -r component artifact digest; do
    [[ -n "$component" && -n "$artifact" && -n "$digest" ]] || continue

    destination="$TEMP_DIR/$artifact"
    info "Downloading $component separately: $artifact"
    curl --fail --location --retry 4 --retry-all-errors \
        --connect-timeout 20 "$BASE_URL/$artifact" --output "$destination"

    printf '%s  %s\n' "$digest" "$destination" | sha256sum --check --status \
        || fail "A validação SHA-256 falhou para $artifact."

    PACKAGES["$component"]="$destination"
done < "$TEMP_DIR/components.list"

for component in waywallen waywallen_display open_wallpaper_engine; do
    [[ -n "${PACKAGES[$component]:-}" && -s "${PACKAGES[$component]}" ]] \
        || fail "The $component package was not downloaded."
done

info "Extracting the native Waywallen runtime"
python3 - "${PACKAGES[waywallen]}" <<'PY'
import pathlib
import sys
import tarfile

archive_path = pathlib.Path(sys.argv[1])
required = {
    "waywallen-runtime/waywallen-launcher",
    "waywallen-runtime/bin/waywallen",
    "waywallen-runtime/bin/waywallen-layer-shell",
    "waywallen-runtime/bin/waywallen-x11",
}
with tarfile.open(archive_path, "r:gz") as archive:
    names = set()
    for member in archive.getmembers():
        path = pathlib.PurePosixPath(member.name)
        if path.is_absolute() or ".." in path.parts:
            raise SystemExit(f"Unsafe path in runtime archive: {member.name!r}")
        if not path.parts or path.parts[0] != "waywallen-runtime":
            raise SystemExit(f"Runtime archive entry is outside the runtime directory: {member.name!r}")
        if member.issym() or member.islnk():
            raise SystemExit(f"Links are not allowed in the runtime archive: {member.name!r}")
        if not (member.isdir() or member.isfile()):
            raise SystemExit(f"Unsupported file type in runtime archive: {member.name!r}")
        normalized = member.name.rstrip("/")
        if normalized in names:
            raise SystemExit(f"Duplicate entry in runtime archive: {member.name!r}")
        names.add(normalized)
    missing = sorted(required - names)
    if missing:
        raise SystemExit("Incomplete runtime archive: " + ", ".join(missing))
PY

tar -xzf "${PACKAGES[waywallen]}" -C "$TEMP_DIR"
EXTRACTED_RUNTIME_DIR="$TEMP_DIR/waywallen-runtime"
[[ -x "$EXTRACTED_RUNTIME_DIR/waywallen-launcher" ]] || fail "The native package does not contain an executable launcher."
[[ -x "$EXTRACTED_RUNTIME_DIR/bin/waywallen" ]] || fail "The native package does not contain the Waywallen daemon."
[[ -x "$EXTRACTED_RUNTIME_DIR/bin/waywallen-layer-shell" ]] || fail "The native package does not contain waywallen-layer-shell."
[[ -x "$EXTRACTED_RUNTIME_DIR/bin/waywallen-x11" ]] || fail "The native package does not contain waywallen-x11."

mkdir -p "$RUNTIME_ROOT"
mkdir -p "$RUNTIME_ROOT"
NEW_RUNTIME_DIR="$RUNTIME_ROOT/.waywallen-runtime.new-$$"
BACKUP_RUNTIME_DIR="$RUNTIME_ROOT/.waywallen-runtime.backup-$$"
rm -rf "$NEW_RUNTIME_DIR" "$BACKUP_RUNTIME_DIR"
mv "$EXTRACTED_RUNTIME_DIR" "$NEW_RUNTIME_DIR"

systemctl --user stop wallpaper-engine-kde.service 2>/dev/null || true
stop_existing_waywallen()
if [[ -e "$RUNTIME_DIR" ]]; then
    mv "$RUNTIME_DIR" "$BACKUP_RUNTIME_DIR"
fi

if ! mv "$NEW_RUNTIME_DIR" "$RUNTIME_DIR"; then
    if [[ -e "$BACKUP_RUNTIME_DIR" ]]; then
        mv "$BACKUP_RUNTIME_DIR" "$RUNTIME_DIR"
    fi
    fail "Could not activate the Waywallen runtime."
fi
rm -rf "$BACKUP_RUNTIME_DIR"

info "Installing Open Wallpaper Engine automatically"
mkdir -p "$PLUGIN_ROOT"
python3 - "${PACKAGES[open_wallpaper_engine]}" "$PLUGIN_ROOT" "$OWE_PLUGIN_ID" "$VIDEO_PLUGIN_ID" <<'PY' || fail "Could not install the Open Wallpaper Engine and video runtime bundle."
import os
import pathlib
import shutil
import stat
import sys
import tempfile
import tomllib
import zipfile

archive_path, root_text, expected_id, expected_video_id = sys.argv[1:]
root = pathlib.Path(root_text)
root.mkdir(parents=True, exist_ok=True)

def remove_path(path):
    if path.is_symlink() or not path.is_dir():
        path.unlink(missing_ok=True)
    elif path.exists():
        shutil.rmtree(path)

def read_plugin_id(path):
    if not path.is_file():
        raise SystemExit(f"Plugin manifest is missing: {path}")
    data = tomllib.loads(path.read_text(encoding="utf-8"))
    return data.get("plugin", {}).get("id", "")

stage = pathlib.Path(tempfile.mkdtemp(prefix=".owe-install-", dir=root))
main_stage = stage / "main"
video_stage = stage / "video"
runtime_stage = stage / "runtime"
main_stage.mkdir()
video_stage.mkdir()
runtime_stage.mkdir()

targets = [
    (root / expected_id, main_stage),
    (root / expected_video_id, video_stage),
    (root.parent / ".runtime", runtime_stage),
]
backups = []
installed = []

try:
    with zipfile.ZipFile(archive_path) as archive:
        names = archive.namelist()
        if "plugin.toml" not in names:
            raise SystemExit("The OWE package does not contain plugin.toml.")
        manifest = tomllib.loads(archive.read("plugin.toml").decode("utf-8"))
        plugin_id = manifest.get("plugin", {}).get("id", "")
        if plugin_id != expected_id:
            raise SystemExit(f"Unexpected OWE plugin ID: {plugin_id!r}")

        for entry in archive.infolist():
            relative = pathlib.PurePosixPath(entry.filename.replace("\\", "/"))
            parts = tuple(part for part in relative.parts if part not in ("", ".", "./"))
            if not parts:
                continue
            if relative.is_absolute() or any(part == ".." for part in parts):
                raise SystemExit(f"Unsafe path in ZIP archive: {entry.filename!r}")

            if parts[0] == "bundled-plugins":
                if len(parts) == 1:
                    continue
                if parts[1] != expected_video_id:
                    raise SystemExit(f"Unexpected bundled plugin path: {entry.filename!r}")
                destination = video_stage.joinpath(*parts[2:])
                is_runtime = False
            elif parts[0] == "bundled-runtime":
                if len(parts) == 1:
                    continue
                destination = runtime_stage.joinpath(*parts[1:])
                is_runtime = True
            else:
                destination = main_stage.joinpath(*parts)
                is_runtime = False

            mode = entry.external_attr >> 16
            if stat.S_ISLNK(mode):
                if not is_runtime:
                    raise SystemExit(f"Symbolic links are not allowed in plugin files: {entry.filename!r}")
                target_text = archive.read(entry).decode("utf-8")
                target_path = pathlib.PurePosixPath(target_text)
                if target_path.is_absolute() or ".." in target_path.parts or not target_path.parts:
                    raise SystemExit(f"Unsafe runtime library symlink: {entry.filename!r}")
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.symlink_to(target_text)
                continue

            if entry.is_dir():
                destination.mkdir(parents=True, exist_ok=True)
                continue

            destination.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as source, destination.open("wb") as output:
                shutil.copyfileobj(source, output)

            permissions = mode & 0o777
            if permissions:
                destination.chmod(permissions)

    if not (main_stage / "files.txt").is_file():
        raise SystemExit("The extracted OWE package is incomplete.")
    if read_plugin_id(main_stage / "plugin.toml") != expected_id:
        raise SystemExit("The extracted OWE plugin ID does not match the expected ID.")

    if not (video_stage / "files.txt").is_file():
        raise SystemExit("The bundled Waywallen video plugin is incomplete.")
    if read_plugin_id(video_stage / "plugin.toml") != expected_video_id:
        raise SystemExit("The bundled video plugin ID does not match the expected ID.")
    video_renderer = video_stage / "bin" / "waywallen-video-renderer"
    if not video_renderer.is_file():
        raise SystemExit("The bundled Waywallen video renderer is missing.")
    video_renderer.chmod(video_renderer.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)

    runtime_lib = runtime_stage / "lib"
    required_libraries = (
        "libwaywallen-bridge.so",
        "libavcodec.so.61",
        "libavformat.so.61",
        "libavutil.so.59",
        "libswscale.so.8",
        "libswresample.so.5",
    )
    missing = [name for name in required_libraries if not (runtime_lib / name).exists()]
    if missing:
        raise SystemExit("The bundled renderer runtime is incomplete: " + ", ".join(missing))

    for target, source in targets:
        if target.is_symlink():
            raise SystemExit(f"Refusing to replace a plugin/runtime symlink: {target}")

    try:
        for target, source in targets:
            backup = stage / f"backup-{target.name}"
            had_backup = target.exists()
            if had_backup:
                os.replace(target, backup)
            backups.append((target, backup, had_backup))
            try:
                os.replace(source, target)
            except Exception:
                if had_backup and backup.exists():
                    os.replace(backup, target)
                raise
            installed.append(target)
    except Exception:
        for target, backup, had_backup in reversed(backups):
            if target in installed:
                remove_path(target)
            if had_backup and backup.exists():
                os.replace(backup, target)
        raise

    print("OWE, Waywallen video renderer, bridge and FFmpeg runtime installed.")
finally:
    shutil.rmtree(stage, ignore_errors=True)
PY

info "Installing the integrated KDE Plasma wallpaper package"
if kpackagetool6 --type Plasma/Wallpaper --list 2>/dev/null | grep -Fq "$KDE_PACKAGE_ID"; then
    kpackagetool6 --type Plasma/Wallpaper --upgrade "${PACKAGES[waywallen_display]}" \
        || fail "Could not upgrade the Wallpaper Engine for KDE package."
else
    kpackagetool6 --type Plasma/Wallpaper --install "${PACKAGES[waywallen_display]}" \
        || fail "Could not install the Wallpaper Engine for KDE package."
fi

KDE_QML_PLUGIN="$DATA_HOME/plasma/wallpapers/$KDE_PACKAGE_ID/contents/ui/Plugin/WaywallenDisplayEmbed/libwaywallen-display-qml.so"
[[ -f "$KDE_QML_PLUGIN" ]] || fail "The embedded Waywallen QML plugin library was not installed."
chmod 755 "$KDE_QML_PLUGIN" || fail "Could not make the embedded Waywallen QML plugin executable."

info "Configuring the headless renderer service only"
SERVICE_DIR="$CONFIG_HOME/systemd/user"
SERVICE_FILE="$SERVICE_DIR/wallpaper-engine-kde.service"
mkdir -p "$SERVICE_DIR"
SERVICE_TMP="$SERVICE_FILE.tmp-$$"

cat > "$SERVICE_TMP" <<EOF
[Unit]
Description=Wallpaper Engine for KDE (background renderer)
After=graphical-session.target
Wants=graphical-session.target

[Service]
Type=simple
ExecStart="$RUNTIME_DIR/waywallen-launcher" --no-ui --no-tray --ws-port=$CONTROL_PORT
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
EOF
mv "$SERVICE_TMP" "$SERVICE_FILE"

# Remove launchers created by earlier versions of this fork. Do not touch
# the user's Steam library, wallpaper files, Waywallen database or settings.
rm -f "$HOME/.local/bin/wallpaper-engine-kde"
rm -f "$DATA_HOME/applications/wallpaper-engine-kde.desktop"
rm -f "$CONFIG_HOME/autostart/wallpaper-engine-kde.desktop"

systemctl --user daemon-reload
systemctl --user enable --now wallpaper-engine-kde.service \
    || fail "Could not start the Waywallen background service."
systemctl --user restart wallpaper-engine-kde.service

info "Reloading the KDE Plasma wallpaper provider"
if systemctl --user list-unit-files plasma-plasmashell.service 2>/dev/null \
    | grep -q '^plasma-plasmashell.service'; then
    systemctl --user try-restart plasma-plasmashell.service || true
else
    warn "Restart your Plasma session to load the updated package."
fi

if command -v pgrep >/dev/null 2>&1 && pgrep -x systemsettings >/dev/null 2>&1; then
    warn "System Settings is already running. Close all System Settings windows and reopen it to load the updated QML module."
fi

printf '\n\033[1;32mIntegrated installation completed.\033[0m\n'
printf 'Three separate packages were downloaded, verified, and installed automatically.\n'
printf 'Waywallen is running only as a background service: --no-ui --no-tray.\n'
printf 'Open System Settings → Wallpaper → Wallpaper Engine for KDE to use the interface.\n'
printf 'Your existing Steam library, wallpapers, database, and settings have been preserved.\n'
