#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly REPOSITORY="lueefr/wallpaper-engine-kde-plugin"
readonly RELEASE_TAG="integrated-nightly"
readonly KDE_PACKAGE_ID="org.waywallen.kde"
readonly OWE_PLUGIN_ID="org.waywallen.open-wallpaper-engine"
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
    fail "Execute como seu usuário normal, sem sudo. O runtime e o plugin são instalados por usuário."
fi

[[ -n "${HOME:-}" && -d "$HOME" ]] || fail "HOME não está definido ou não existe."

case "$(uname -m)" in
    x86_64) ARCH="x86_64" ;;
    aarch64|arm64) ARCH="aarch64" ;;
    *) fail "Arquitetura não suportada: $(uname -m). Disponível: x86_64 e aarch64." ;;
esac

for command_name in curl python3 tar sha256sum kpackagetool6 plasmashell systemctl; do
    command -v "$command_name" >/dev/null 2>&1 \
        || fail "Dependência ausente: $command_name"
done

python3 - <<'PY' || exit 1
import sys
if sys.version_info < (3, 11):
    print("É necessário Python 3.11 ou superior.", file=sys.stderr)
    raise SystemExit(1)
PY

PLASMA_VERSION="$(plasmashell --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n1 || true)"
[[ -n "$PLASMA_VERSION" ]] || fail "Não foi possível detectar a versão do KDE Plasma."
[[ "${PLASMA_VERSION%%.*}" == "6" ]] \
    || fail "Este pacote requer KDE Plasma 6; versão detectada: $PLASMA_VERSION."

if [[ -z "${XDG_RUNTIME_DIR:-}" || ! -S "${XDG_RUNTIME_DIR}/bus" ]]; then
    fail "A sessão D-Bus do usuário não está disponível. Execute este instalador dentro da sessão KDE."
fi

find_qt_websockets() {
    local found
    found="$(find /usr/lib /usr/lib64 /lib /lib64 \
        -name 'libQt6WebSockets.so.6' -print -quit 2>/dev/null || true)"
    [[ -n "$found" ]]
}

install_qt_websockets() {
    find_qt_websockets && return 0
    info "Instalando a dependência Qt WebSockets do painel Plasma"
    if command -v yay >/dev/null 2>&1; then
        yay -S --needed --noconfirm qt6-websockets \
            || fail "Não foi possível instalar qt6-websockets."
    elif command -v pacman >/dev/null 2>&1; then
        command -v sudo >/dev/null 2>&1 || fail "sudo é necessário para instalar qt6-websockets."
        sudo pacman -S --needed --noconfirm qt6-websockets \
            || fail "Não foi possível instalar qt6-websockets."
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
        fail "Qt 6 WebSockets não está instalado e não reconheci um gerenciador de pacotes suportado."
    fi
    find_qt_websockets || fail "A instalação terminou, mas libQt6WebSockets.so.6 não foi encontrado."
}

install_qt_websockets

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
RUNTIME_ROOT="$DATA_HOME/wallpaper-engine-kde-plugin"
APP_DIR="$RUNTIME_ROOT/waywallen.AppDir"
PLUGIN_ROOT="$DATA_HOME/waywallen/plugins"
SERVICE_DIR="$CONFIG_HOME/systemd/user"
SERVICE_FILE="$SERVICE_DIR/wallpaper-engine-kde.service"
PACKAGE_ID="$KDE_PACKAGE_ID"

[[ "$DATA_HOME" = /* && "$CONFIG_HOME" = /* ]] \
    || fail "XDG_DATA_HOME e XDG_CONFIG_HOME precisam ser caminhos absolutos."

TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/wallpaper-engine-kde.XXXXXXXX")"
STAGE_DIR=""
cleanup() {
    rm -rf "$TEMP_DIR"
    if [[ -n "$STAGE_DIR" && -d "$STAGE_DIR" ]]; then
        rm -rf "$STAGE_DIR"
    fi
}
trap cleanup EXIT INT TERM

API_URL="https://api.github.com/repos/$REPOSITORY/releases/tags/$RELEASE_TAG"
RELEASE_JSON="$TEMP_DIR/release.json"
MANIFEST_NAME="integrated-waywallen-manifest-$ARCH.json"
BASE_URL="https://github.com/$REPOSITORY/releases/download/$RELEASE_TAG"

info "Consultando a distribuição integrada mais recente"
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
asset = next((item for item in release.get("assets", []) if item.get("name") == manifest_name), None)
if asset is None:
    raise SystemExit(
        f"A release não contém {manifest_name}. "
        "A primeira compilação integrada pode ainda não ter sido publicada."
    )
print(asset["browser_download_url"])
PY
)" || fail "Não encontrei o manifesto para $ARCH na release $RELEASE_TAG."

info "Baixando o manifesto e resolvendo os três pacotes separados"
MANIFEST_PATH="$TEMP_DIR/$MANIFEST_NAME"
curl --fail --location --retry 4 --retry-all-errors \
    --connect-timeout 20 "$MANIFEST_URL" --output "$MANIFEST_PATH"

python3 - "$MANIFEST_PATH" "$ARCH" > "$TEMP_DIR/components.list" <<'PY'
import json
import re
import sys

manifest_path, expected_arch = sys.argv[1:]
with open(manifest_path, encoding="utf-8") as file:
    manifest = json.load(file)

if manifest.get("format") != 2:
    raise SystemExit("Formato de manifesto não suportado.")
if manifest.get("architecture") != expected_arch:
    raise SystemExit("A arquitetura do manifesto não corresponde ao sistema.")
if manifest.get("release_tag") != "integrated-nightly":
    raise SystemExit("O manifesto não pertence à release integrada esperada.")

for key in ("waywallen", "waywallen_display", "open_wallpaper_engine"):
    component = manifest.get("components", {}).get(key)
    if not isinstance(component, dict):
        raise SystemExit(f"Componente ausente no manifesto: {key}")
    asset = component.get("artifact", "")
    digest = component.get("sha256", "")
    if not re.fullmatch(r"[A-Za-z0-9._+-]+", asset):
        raise SystemExit(f"Nome de artefato inseguro: {asset!r}")
    if not re.fullmatch(r"[0-9a-fA-F]{64}", digest):
        raise SystemExit(f"SHA-256 inválido para {key}")
    print(f"{key}\t{asset}\t{digest}")
    print(
        f"  {component.get('version', 'versão desconhecida')} "
        f"({component.get('commit', 'sem commit')})",
        file=sys.stderr,
    )
PY

declare -A PACKAGES
while IFS=$'\t' read -r component asset digest; do
    [[ -n "$component" && -n "$asset" && -n "$digest" ]] || continue
    destination="$TEMP_DIR/$asset"
    info "Baixando $component: $asset"
    curl --fail --location --retry 4 --retry-all-errors \
        --connect-timeout 20 "$BASE_URL/$asset" --output "$destination"
    if [[ "$component" == "waywallen" ]]; then
        chmod +x "$destination"
    fi
    printf '%s  %s\n' "$digest" "$destination" | sha256sum --check --status \
        || fail "A validação SHA-256 falhou para $asset."
    PACKAGES["$component"]="$destination"
done < "$TEMP_DIR/components.list"

for component in waywallen waywallen_display open_wallpaper_engine; do
    [[ -n "${PACKAGES[$component]:-}" && -s "${PACKAGES[$component]}" ]] \
        || fail "O pacote $component não foi baixado."
done

info "Preparando o runtime Waywallen sem interface gráfica"
mkdir -p "$RUNTIME_ROOT"
STAGE_DIR="$RUNTIME_ROOT/.install-stage-$$"
mkdir -p "$STAGE_DIR"
(
    cd "$STAGE_DIR"
    "${PACKAGES[waywallen]}" --appimage-extract >/dev/null
)

NEW_APP_DIR="$RUNTIME_ROOT/.waywallen.AppDir.new-$$"
BACKUP_APP_DIR="$RUNTIME_ROOT/.waywallen.AppDir.backup-$$"
rm -rf "$NEW_APP_DIR" "$BACKUP_APP_DIR"
[[ -x "$STAGE_DIR/squashfs-root/AppRun" ]] \
    || fail "O pacote Waywallen não contém AppRun."
[[ -x "$STAGE_DIR/squashfs-root/usr/bin/waywallen" ]] \
    || fail "O pacote Waywallen não contém o daemon."

# The distribution uses Waywallen only as a background rendering service.
# Remove its separate desktop UI and menu integration from the installed tree.
rm -f "$STAGE_DIR/squashfs-root/usr/bin/waywallen-ui"
rm -f "$STAGE_DIR/squashfs-root/usr/share/applications/org.waywallen.waywallen.desktop"
find "$STAGE_DIR/squashfs-root/usr/share/applications" -maxdepth 1 \
    -type f -iname '*waywallen*.desktop' -delete 2>/dev/null || true
rm -f "$STAGE_DIR/squashfs-root/usr/share/icons/hicolor/scalable/apps/org.waywallen.waywallen.svg"
chmod +x "$STAGE_DIR/squashfs-root/AppRun"
mv "$STAGE_DIR/squashfs-root" "$NEW_APP_DIR"

systemctl --user stop wallpaper-engine-kde.service 2>/dev/null || true
if [[ -e "$APP_DIR" ]]; then
    mv "$APP_DIR" "$BACKUP_APP_DIR"
fi
if ! mv "$NEW_APP_DIR" "$APP_DIR"; then
    if [[ -e "$BACKUP_APP_DIR" ]]; then
        mv "$BACKUP_APP_DIR" "$APP_DIR"
    fi
    fail "Não foi possível ativar o runtime Waywallen."
fi
rm -rf "$BACKUP_APP_DIR"

info "Instalando o Open Wallpaper Engine dentro do Waywallen"
mkdir -p "$PLUGIN_ROOT"
python3 - "${PACKAGES[open_wallpaper_engine]}" "$PLUGIN_ROOT" "$OWE_PLUGIN_ID" <<'PY'
import os
import pathlib
import re
import shutil
import stat
import sys
import tempfile
import tomllib
import zipfile

archive_path, root_text, expected_id = sys.argv[1:]
root = pathlib.Path(root_text)
root.mkdir(parents=True, exist_ok=True)

with zipfile.ZipFile(archive_path) as archive:
    manifest_info = next(
        (
            item for item in archive.infolist()
            if pathlib.PurePosixPath(item.filename).name == "plugin.toml"
        ),
        None,
    )
    if manifest_info is None:
        raise SystemExit("O pacote OWE não contém plugin.toml.")
    manifest = tomllib.loads(archive.read(manifest_info).decode("utf-8"))

plugin_id = manifest.get("plugin", {}).get("id", "")
if plugin_id != expected_id:
    raise SystemExit(f"ID OWE inesperado: {plugin_id!r}")
if not re.fullmatch(r"[A-Za-z0-9._-]+", plugin_id):
    raise SystemExit("ID de plugin inseguro.")

stage = pathlib.Path(tempfile.mkdtemp(prefix=".owe-install-", dir=root))
backup = root / f".{plugin_id}.backup-{os.getpid()}"
target = root / plugin_id

try:
    with zipfile.ZipFile(archive_path) as archive:
        for entry in archive.infolist():
            raw = entry.filename.replace("\\", "/")
            relative = pathlib.PurePosixPath(raw)
            parts = tuple(part for part in relative.parts if part not in ("", ".", "./"))
            if not parts:
                continue
            if relative.is_absolute() or any(part == ".." for part in parts):
                raise SystemExit(f"Caminho inseguro no ZIP: {entry.filename!r}")

            mode = entry.external_attr >> 16
            if stat.S_ISLNK(mode):
                raise SystemExit(f"Link simbólico não permitido no ZIP: {entry.filename!r}")

            destination = stage.joinpath(*parts)
            if entry.is_dir():
                destination.mkdir(parents=True, exist_ok=True)
                continue

            destination.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as source, destination.open("wb") as output:
                shutil.copyfileobj(source, output)
            permissions = mode & 0o777
            if permissions:
                destination.chmod(permissions)

    if not (stage / "plugin.toml").is_file() or not (stage / "files.txt").is_file():
        raise SystemExit("O pacote OWE extraído está incompleto.")

    if target.is_symlink():
        raise SystemExit(f"O diretório OWE existente é um link simbólico: {target}")
    if target.exists():
        os.replace(target, backup)

    try:
        os.replace(stage, target)
    except Exception:
        if backup.exists():
            os.replace(backup, target)
        raise

    if backup.exists():
        shutil.rmtree(backup)
    print(f"Plugin OWE instalado: {plugin_id}")
finally:
    if stage.exists():
        shutil.rmtree(stage, ignore_errors=True)
    if backup.exists() and target.exists():
        shutil.rmtree(backup, ignore_errors=True)
PY

info "Instalando o painel integrado nas configurações do Plasma"
if kpackagetool6 --type Plasma/Wallpaper --list 2>/dev/null | grep -Fq "$PACKAGE_ID"; then
    kpackagetool6 --type Plasma/Wallpaper --upgrade "${PACKAGES[waywallen_display]}"
else
    kpackagetool6 --type Plasma/Wallpaper --install "${PACKAGES[waywallen_display]}"
fi

info "Configurando o serviço de renderização em segundo plano"
mkdir -p "$SERVICE_DIR"
SERVICE_TMP="$SERVICE_FILE.tmp-$$"
cat > "$SERVICE_TMP" <<EOF
[Unit]
Description=Wallpaper Engine for KDE (background renderer)
After=graphical-session.target
Wants=graphical-session.target

[Service]
Type=simple
ExecStart="$APP_DIR/AppRun" --no-ui --no-tray --ws-port=$CONTROL_PORT
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
EOF
mv "$SERVICE_TMP" "$SERVICE_FILE"

# Remove only launchers/autostart entries created by earlier versions of this fork.
rm -f "$HOME/.local/bin/wallpaper-engine-kde"
rm -f "$DATA_HOME/applications/wallpaper-engine-kde.desktop"
rm -f "$CONFIG_HOME/autostart/wallpaper-engine-kde.desktop"

systemctl --user daemon-reload
systemctl --user enable --now wallpaper-engine-kde.service \
    || fail "Não foi possível iniciar o serviço Waywallen em segundo plano."
systemctl --user restart wallpaper-engine-kde.service

info "Recarregando o provedor de wallpaper do KDE Plasma"
if systemctl --user list-unit-files plasma-plasmashell.service 2>/dev/null \
    | grep -q '^plasma-plasmashell.service'; then
    systemctl --user try-restart plasma-plasmashell.service || true
else
    warn "Reinicie a sessão do Plasma para carregar o novo pacote de wallpaper."
fi

printf '\n\033[1;32mInstalação integrada concluída.\033[0m\n'
printf 'Os três pacotes foram baixados separadamente e instalados em conjunto.\n'
printf 'Waywallen está ativo somente como serviço: --no-ui --no-tray.\n'
printf 'A interface e os controles ficam em Configurações do sistema → Papel de parede → Wallpaper Engine for KDE.\n'
printf 'A biblioteca, as configurações pessoais e os wallpapers existentes do Waywallen foram preservados.\n'
