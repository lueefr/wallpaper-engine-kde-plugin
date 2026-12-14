#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly REPOSITORY="lueefr/wallpaper-engine-kde-plugin"
readonly RELEASE_TAG="integrated-nightly"
readonly PACKAGE_ID="org.waywallen.kde"

info() {
    printf '\n\033[1;36m==> %s\033[0m\n' "$*"
}

fail() {
    printf '\n\033[1;31mErro:\033[0m %s\n' "$*" >&2
    exit 1
}

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    fail "Execute como seu usuário normal, sem sudo. A instalação é local."
fi

[[ -n "${HOME:-}" && -d "$HOME" ]] || fail "HOME não está definido ou não existe."

case "$(uname -m)" in
    x86_64) ARCH="x86_64" ;;
    aarch64|arm64) ARCH="aarch64" ;;
    *)
        fail "Arquitetura não suportada: $(uname -m). Disponível: x86_64 e aarch64."
        ;;
esac

for command_name in curl python3 tar sha256sum kpackagetool6 plasmashell; do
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

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
BIN_DIR="$HOME/.local/bin"
RUNTIME_ROOT="$DATA_HOME/wallpaper-engine-kde-plugin"
APP_DIR="$RUNTIME_ROOT/waywallen.AppDir"
PLUGIN_ROOT="$DATA_HOME/waywallen/plugins"
APPLICATIONS_DIR="$DATA_HOME/applications"
AUTOSTART_DIR="$CONFIG_HOME/autostart"
LAUNCHER="$BIN_DIR/wallpaper-engine-kde"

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

BUNDLE_NAME="wallpaper-engine-kde-integrated-linux-$ARCH.tar.gz"
BASE_URL="https://github.com/$REPOSITORY/releases/download/$RELEASE_TAG"
BUNDLE_PATH="$TEMP_DIR/$BUNDLE_NAME"

info "Baixando o pacote integrado ($ARCH)"
curl --fail --location --retry 4 --retry-all-errors \
    --connect-timeout 20 \
    "$BASE_URL/$BUNDLE_NAME" \
    --output "$BUNDLE_PATH"
curl --fail --location --retry 4 --retry-all-errors \
    --connect-timeout 20 \
    "$BASE_URL/$BUNDLE_NAME.sha256" \
    --output "$BUNDLE_PATH.sha256"

info "Verificando integridade do pacote"
(
    cd "$TEMP_DIR"
    sha256sum --check "$BUNDLE_NAME.sha256"
)

mkdir -p "$TEMP_DIR/bundle"
tar --extract --gzip --no-same-owner --no-same-permissions \
    --file "$BUNDLE_PATH" --directory "$TEMP_DIR/bundle"

BUNDLE_DIR="$TEMP_DIR/bundle"
for required_file in manifest.json waywallen.AppImage waywallen-kde.zip open-wallpaper-engine.zip; do
    [[ -s "$BUNDLE_DIR/$required_file" ]] \
        || fail "O pacote integrado está incompleto: $required_file não encontrado."
done

info "Validando as versões do pacote"
python3 - "$BUNDLE_DIR/manifest.json" "$ARCH" <<'PY'
import json
import sys

path, expected_arch = sys.argv[1:]
with open(path, encoding="utf-8") as file:
    manifest = json.load(file)

if manifest.get("format") != 1:
    raise SystemExit("Formato de pacote desconhecido.")
if manifest.get("architecture") != expected_arch:
    raise SystemExit("A arquitetura do pacote não corresponde ao sistema.")

for key in ("waywallen", "waywallen_display", "open_wallpaper_engine"):
    component = manifest.get("components", {}).get(key)
    if not isinstance(component, dict) or not component.get("version") or not component.get("commit"):
        raise SystemExit(f"Manifesto incompleto: {key}")

print("Waywallen:", manifest["components"]["waywallen"]["version"])
print("KDE display:", manifest["components"]["waywallen_display"]["version"])
print("Open Wallpaper Engine:", manifest["components"]["open_wallpaper_engine"]["version"])
PY

info "Preparando o runtime Waywallen"
mkdir -p "$RUNTIME_ROOT"
STAGE_DIR="$RUNTIME_ROOT/.install-stage-$$"
mkdir -p "$STAGE_DIR"
(
    cd "$STAGE_DIR"
    "$BUNDLE_DIR/waywallen.AppImage" --appimage-extract >/dev/null
)

[[ -x "$STAGE_DIR/squashfs-root/AppRun" ]] \
    || fail "Não foi possível extrair o AppImage do Waywallen."

NEW_APP_DIR="$RUNTIME_ROOT/.waywallen.AppDir.new-$$"
BACKUP_APP_DIR="$RUNTIME_ROOT/.waywallen.AppDir.backup-$$"
rm -rf "$NEW_APP_DIR" "$BACKUP_APP_DIR"
mv "$STAGE_DIR/squashfs-root" "$NEW_APP_DIR"

if [[ -e "$APP_DIR" ]]; then
    mv "$APP_DIR" "$BACKUP_APP_DIR"
fi
if ! mv "$NEW_APP_DIR" "$APP_DIR"; then
    if [[ -e "$BACKUP_APP_DIR" ]]; then
        mv "$BACKUP_APP_DIR" "$APP_DIR"
    fi
    fail "Não foi possível ativar o novo runtime Waywallen."
fi
rm -rf "$BACKUP_APP_DIR"
[[ -x "$APP_DIR/AppRun" ]] || fail "O AppRun do Waywallen não é executável."

info "Instalando o plugin Open Wallpaper Engine com os controles preservados"
mkdir -p "$PLUGIN_ROOT"
python3 - "$BUNDLE_DIR/open-wallpaper-engine.zip" "$PLUGIN_ROOT" <<'PY'
import os
import pathlib
import re
import shutil
import stat
import sys
import tempfile
import tomllib
import zipfile

archive_path, root_text = sys.argv[1:]
root = pathlib.Path(root_text)
root.mkdir(parents=True, exist_ok=True)

with zipfile.ZipFile(archive_path) as archive:
    try:
        manifest_data = archive.read("plugin.toml").decode("utf-8")
    except KeyError:
        raise SystemExit("O pacote OWE não contém plugin.toml na raiz.")

manifest = tomllib.loads(manifest_data)
plugin_id = manifest.get("plugin", {}).get("id", "")
if not isinstance(plugin_id, str) or not re.fullmatch(r"[A-Za-z0-9._-]+", plugin_id):
    raise SystemExit(f"ID de plugin inválido: {plugin_id!r}")

stage = pathlib.Path(tempfile.mkdtemp(prefix=".owe-install-", dir=root))
backup = root / f".{plugin_id}.backup-{os.getpid()}"
target = root / plugin_id

try:
    with zipfile.ZipFile(archive_path) as archive:
        for entry in archive.infolist():
            name = entry.filename
            relative = pathlib.PurePosixPath(name)

            if not name or relative.is_absolute() or "\\" in name:
                raise SystemExit(f"Caminho inválido no ZIP: {name!r}")
            if any(part in ("", ".", "..") for part in relative.parts):
                raise SystemExit(f"Caminho inseguro no ZIP: {name!r}")

            mode = entry.external_attr >> 16
            if stat.S_ISLNK(mode):
                raise SystemExit(f"Links simbólicos não são aceitos no ZIP: {name!r}")

            destination = stage.joinpath(*relative.parts)
            if entry.is_dir():
                destination.mkdir(parents=True, exist_ok=True)
                continue

            destination.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as source, destination.open("wb") as output:
                shutil.copyfileobj(source, output)

            permissions = mode & 0o777
            if permissions:
                destination.chmod(permissions)

    if not (stage / "plugin.toml").is_file():
        raise SystemExit("plugin.toml desapareceu durante a extração.")
    if not (stage / "files.txt").is_file():
        raise SystemExit("O pacote OWE não contém files.txt.")

    if target.is_symlink():
        raise SystemExit(f"O diretório de plugin existente é um link simbólico: {target}")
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

    print(f"Plugin instalado: {plugin_id}")
finally:
    if stage.exists():
        shutil.rmtree(stage, ignore_errors=True)
    if backup.exists() and target.exists():
        shutil.rmtree(backup, ignore_errors=True)
PY

info "Instalando a integração KDE Plasma"
if kpackagetool6 --type Plasma/Wallpaper --list 2>/dev/null | grep -Fq "$PACKAGE_ID"; then
    kpackagetool6 --type Plasma/Wallpaper --upgrade "$BUNDLE_DIR/waywallen-kde.zip"
else
    kpackagetool6 --type Plasma/Wallpaper --install "$BUNDLE_DIR/waywallen-kde.zip"
fi

info "Criando o comando de inicialização"
mkdir -p "$BIN_DIR" "$APPLICATIONS_DIR" "$AUTOSTART_DIR"
if [[ -e "$LAUNCHER" && ! -L "$LAUNCHER" ]]; then
    fail "Já existe um arquivo em $LAUNCHER. Renomeie-o antes de continuar."
fi
ln -sfn "$APP_DIR/AppRun" "$LAUNCHER"

python3 - "$LAUNCHER" "$APP_DIR" "$APPLICATIONS_DIR" "$AUTOSTART_DIR" <<'PY'
import pathlib
import sys

launcher, app_dir, applications_dir, autostart_dir = map(pathlib.Path, sys.argv[1:])
icon = app_dir / "usr/share/icons/hicolor/scalable/apps/org.waywallen.waywallen.svg"
icon_value = str(icon) if icon.is_file() else "preferences-desktop-wallpaper"

def desktop_quote(value):
    text = str(value).replace("\\", "\\\\").replace('"', '\\"').replace("%", "%%")
    return f'"{text}"'

applications_dir.mkdir(parents=True, exist_ok=True)
autostart_dir.mkdir(parents=True, exist_ok=True)

application = "\n".join([
    "[Desktop Entry]",
    "Type=Application",
    "Name=Wallpaper Engine (Waywallen)",
    "Comment=Gerenciador de papéis de parede animados para KDE Plasma",
    f"Exec={desktop_quote(launcher)}",
    f"Icon={icon_value}",
    "Terminal=false",
    "Categories=Graphics;",
    "StartupNotify=true",
    "",
])
(application_path := applications_dir / "wallpaper-engine-kde.desktop").write_text(
    application, encoding="utf-8"
)

autostart = "\n".join([
    "[Desktop Entry]",
    "Type=Application",
    "Name=Wallpaper Engine (Waywallen)",
    "Comment=Inicia o serviço de papéis de parede",
    f"Exec={desktop_quote(launcher)} --no-ui",
    f"TryExec={desktop_quote(launcher)}",
    f"Icon={icon_value}",
    "Terminal=false",
    "X-GNOME-Autostart-enabled=true",
    "",
])
(autostart_dir / "wallpaper-engine-kde.desktop").write_text(
    autostart, encoding="utf-8"
)
PY

info "Iniciando o serviço nesta sessão"
if [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
    nohup "$LAUNCHER" --no-ui >/dev/null 2>&1 &
else
    printf 'Sessão D-Bus não detectada; o Waywallen iniciará no próximo login.\n'
fi

printf '\n\033[1;32mInstalação concluída.\033[0m\n'
printf 'Waywallen e os dois componentes KDE/OWE foram instalados juntos.\n'
printf 'Runtime: %s\n' "$APP_DIR"
printf 'Plugin OWE: %s\n' "$PLUGIN_ROOT"
printf 'Atalho: %s\n' "$LAUNCHER"
printf '\nReinicie o Plasma ou encerre e inicie a sessão para recarregar o plugin KDE.\n'
printf 'Depois, abra Configurar área de trabalho e papel de parede e selecione “Waywallen”.\n'
printf 'O Steam continua necessário apenas para assinar/baixar itens do Workshop.\n'
