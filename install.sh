#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly REPOSITORY="lueefr/wallpaper-engine-kde-plugin"
readonly RELEASE_TAG="integrated-nightly"
readonly KDE_PACKAGE_ID="com.github.catsout.wallpaperEngineKde"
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
    fail "Execute como seu usuário normal, sem sudo. A instalação é local."
fi

[[ -n "${HOME:-}" && -d "$HOME" ]] || fail "HOME não está definido ou não existe."

case "$(uname -m)" in
    x86_64) ARCH="x86_64" ;;
    aarch64|arm64) ARCH="aarch64" ;;
    *) fail "Arquitetura não suportada: $(uname -m). Disponível: x86_64 e aarch64." ;;
esac

for command_name in curl python3 sha256sum tar kpackagetool6 plasmashell systemctl; do
    command -v "$command_name" >/dev/null 2>&1 \
        || fail "Dependência ausente: $command_name"
done

python3 - <<'PY'
import sys
if sys.version_info < (3, 11):
    raise SystemExit("É necessário Python 3.11 ou superior.")
PY

PLASMA_VERSION="$(plasmashell --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n1 || true)"
[[ -n "$PLASMA_VERSION" ]] || fail "Não foi possível detectar a versão do KDE Plasma."
[[ "${PLASMA_VERSION%%.*}" == "6" ]] \
    || fail "Este pacote requer KDE Plasma 6; versão detectada: $PLASMA_VERSION."

if [[ -z "${XDG_RUNTIME_DIR:-}" || ! -S "${XDG_RUNTIME_DIR}/bus" ]]; then
    fail "A sessão D-Bus do usuário não está disponível. Execute dentro da sessão KDE."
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
        fail "Qt 6 WebSockets não está instalado e nenhum gerenciador compatível foi reconhecido."
    fi

    find_qt_websockets || fail "libQt6WebSockets.so.6 não foi encontrado após a instalação."
}

install_qt_websockets

stop_existing_waywallen() {
    local daemon="org.waywallen.waywallen.Daemon"
    local object="/org/waywallen/waywallen/Daemon"
    local interface="org.waywallen.waywallen.Daemon1"

    command -v busctl >/dev/null 2>&1 \
        || fail "busctl não encontrado; instale systemd completo antes de continuar."

    if ! busctl --user status "$daemon" >/dev/null 2>&1; then
        return 0
    fi

    info "Encerrando a instância Waywallen anterior para evitar conflito de daemon/porta"
    busctl --user call "$daemon" "$object" "$interface" Quit \
        >/dev/null 2>&1 \
        || fail "A instância Waywallen existente não aceitou o comando Quit. Feche-a e execute o instalador novamente."

    for _ in {1..30}; do
        if ! busctl --user status "$daemon" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.5
    done

    fail "A instância Waywallen existente não encerrou. Feche-a e execute o instalador novamente."
}

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
RUNTIME_ROOT="$DATA_HOME/wallpaper-engine-kde-plugin"
APP_DIR="$RUNTIME_ROOT/waywallen.AppDir"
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

asset = next(
    (item for item in release.get("assets", []) if item.get("name") == manifest_name),
    None,
)
if asset is None:
    raise SystemExit(
        f"A release ainda não contém {manifest_name}. "
        "A primeira compilação integrada precisa terminar antes da instalação."
    )
print(asset["browser_download_url"])
PY
)" || fail "Não encontrei o manifesto para $ARCH na release $RELEASE_TAG."

info "Baixando o manifesto e resolvendo os três pacotes separados"
MANIFEST_PATH="$TEMP_DIR/$MANIFEST_NAME"
curl --fail --location --retry 4 --retry-all-errors \
    --connect-timeout 20 "$MANIFEST_URL" --output "$MANIFEST_PATH"

python3 - "$MANIFEST_PATH" "$ARCH" > "$TEMP_DIR/components.list" <<'PY' || fail "O manifesto de downloads está inválido."
import json
import pathlib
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

    artifact = component.get("artifact", "")
    digest = component.get("sha256", "")
    if pathlib.PurePosixPath(artifact).name != artifact or not re.fullmatch(
        r"[A-Za-z0-9._+-]+", artifact
    ):
        raise SystemExit(f"Nome de artefato inválido: {artifact!r}")
    if not re.fullmatch(r"[0-9a-fA-F]{64}", digest):
        raise SystemExit(f"SHA-256 inválido para {key}")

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
    info "Baixando $component separadamente: $artifact"
    curl --fail --location --retry 4 --retry-all-errors \
        --connect-timeout 20 "$BASE_URL/$artifact" --output "$destination"

    printf '%s  %s\n' "$digest" "$destination" | sha256sum --check --status \
        || fail "A validação SHA-256 falhou para $artifact."

    PACKAGES["$component"]="$destination"
done < "$TEMP_DIR/components.list"

for component in waywallen waywallen_display open_wallpaper_engine; do
    [[ -n "${PACKAGES[$component]:-}" && -s "${PACKAGES[$component]}" ]] \
        || fail "O pacote $component não foi baixado."
done

info "Extraindo o runtime Waywallen nativo em segundo plano"
python3 - "${PACKAGES[waywallen]}" <<'PY'
import pathlib
import sys
import tarfile

archive_path = pathlib.Path(sys.argv[1])
required = {
    "waywallen.AppDir/AppRun",
    "waywallen.AppDir/usr/bin/waywallen",
    "waywallen.AppDir/usr/bin/waywallen-layer-shell",
    "waywallen.AppDir/usr/bin/waywallen-x11",
}
with tarfile.open(archive_path, "r:gz") as archive:
    names = set()
    for member in archive.getmembers():
        path = pathlib.PurePosixPath(member.name)
        if path.is_absolute() or ".." in path.parts:
            raise SystemExit(f"Caminho inseguro no runtime: {member.name!r}")
        if not path.parts or path.parts[0] != "waywallen.AppDir":
            raise SystemExit(f"Entrada fora do diretório do runtime: {member.name!r}")
        if member.issym() or member.islnk():
            raise SystemExit(f"Links não são permitidos no runtime: {member.name!r}")
        if not (member.isdir() or member.isfile()):
            raise SystemExit(f"Tipo de arquivo não permitido no runtime: {member.name!r}")
        normalized = member.name.rstrip("/")
        if normalized in names:
            raise SystemExit(f"Entrada duplicada no runtime: {member.name!r}")
        names.add(normalized)
    missing = sorted(required - names)
    if missing:
        raise SystemExit("Runtime incompleto: " + ", ".join(missing))
PY

tar -xzf "${PACKAGES[waywallen]}" -C "$TEMP_DIR"
EXTRACTED_APP_DIR="$TEMP_DIR/waywallen.AppDir"
[[ -x "$EXTRACTED_APP_DIR/AppRun" ]] || fail "O pacote nativo não contém AppRun executável."
[[ -x "$EXTRACTED_APP_DIR/usr/bin/waywallen" ]] || fail "O pacote nativo não contém o daemon Waywallen."
[[ -x "$EXTRACTED_APP_DIR/usr/bin/waywallen-layer-shell" ]] || fail "O pacote nativo não contém waywallen-layer-shell."
[[ -x "$EXTRACTED_APP_DIR/usr/bin/waywallen-x11" ]] || fail "O pacote nativo não contém waywallen-x11."

# Esta distribuição usa somente o daemon. Não há binário gráfico,
# atalho de aplicativo, autostart de desktop ou ícone de tray.
rm -f "$EXTRACTED_APP_DIR/usr/bin/waywallen-ui"
rm -f "$EXTRACTED_APP_DIR/usr/share/applications/org.waywallen.waywallen.desktop"
find "$EXTRACTED_APP_DIR/usr/share/applications" -maxdepth 1 \
    -type f -iname '*waywallen*.desktop' -delete 2>/dev/null || true
find "$EXTRACTED_APP_DIR/usr/share/icons" -type f \
    -iname '*waywallen*' -delete 2>/dev/null || true

mkdir -p "$RUNTIME_ROOT"
NEW_APP_DIR="$RUNTIME_ROOT/.waywallen.AppDir.new-$$"
BACKUP_APP_DIR="$RUNTIME_ROOT/.waywallen.AppDir.backup-$$"
rm -rf "$NEW_APP_DIR" "$BACKUP_APP_DIR"
mv "$EXTRACTED_APP_DIR" "$NEW_APP_DIR"

systemctl --user stop wallpaper-engine-kde.service 2>/dev/null || true
stop_existing_waywallen()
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

info "Instalando o Open Wallpaper Engine automaticamente"
mkdir -p "$PLUGIN_ROOT"
python3 - "${PACKAGES[open_wallpaper_engine]}" "$PLUGIN_ROOT" "$OWE_PLUGIN_ID" <<'PY' || fail "Não foi possível instalar o plugin Open Wallpaper Engine."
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
    manifest_name = next(
        (
            name for name in archive.namelist()
            if pathlib.PurePosixPath(name).name == "plugin.toml"
        ),
        None,
    )
    if manifest_name is None:
        raise SystemExit("O pacote OWE não contém plugin.toml.")
    manifest = tomllib.loads(archive.read(manifest_name).decode("utf-8"))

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
            relative = pathlib.PurePosixPath(entry.filename.replace("\\", "/"))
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

info "Instalando o pacote de wallpaper integrado do KDE Plasma"
if kpackagetool6 --type Plasma/Wallpaper --list 2>/dev/null | grep -Fq "$KDE_PACKAGE_ID"; then
    kpackagetool6 --type Plasma/Wallpaper --upgrade "${PACKAGES[waywallen_display]}" \
        || fail "Não foi possível atualizar o pacote Wallpaper Engine for KDE."
else
    kpackagetool6 --type Plasma/Wallpaper --install "${PACKAGES[waywallen_display]}" \
        || fail "Não foi possível instalar o pacote Wallpaper Engine for KDE."
fi

info "Configurando apenas o serviço headless do renderer"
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
ExecStart="$APP_DIR/AppRun" --no-ui --no-tray --ws-port=$CONTROL_PORT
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
    || fail "Não foi possível iniciar o serviço Waywallen em segundo plano."
systemctl --user restart wallpaper-engine-kde.service

info "Recarregando o provedor de wallpaper do KDE Plasma"
if systemctl --user list-unit-files plasma-plasmashell.service 2>/dev/null \
    | grep -q '^plasma-plasmashell.service'; then
    systemctl --user try-restart plasma-plasmashell.service || true
else
    warn "Reinicie a sessão do Plasma para carregar o pacote atualizado."
fi

printf '\n\033[1;32mInstalação integrada concluída.\033[0m\n'
printf 'Três pacotes separados foram baixados, verificados e instalados automaticamente.\n'
printf 'Waywallen está ativo somente como serviço: --no-ui --no-tray.\n'
printf 'A interface fica em Configurações do sistema → Papel de parede → Wallpaper Engine for KDE.\n'
printf 'Sua biblioteca Steam, wallpapers, banco de dados e configurações existentes foram preservados.\n'
