#!/usr/bin/env bash
set -Eeuo pipefail

fail() {
    printf 'Failed to package the OWE runtime: %s\n' "$*" >&2
    exit 1
}

[[ $# -eq 2 ]] || fail "Usage: $0 OPEN_WALLPAPER_ENGINE_SRC WAYWALLEN_SRC"

PROJECT_DIR="$(cd -- "$1" && pwd -P)"
WAYWALLEN_SRC="$(cd -- "$2" && pwd -P)"
BUILD_TYPE="${BUILD_TYPE:-Release}"
OWE_CONDA_PREFIX="${OWE_CONDA_PREFIX:-$PROJECT_DIR/build/conda-envs/owe-plugin}"
BRIDGE_INSTALL_DIR="${BRIDGE_INSTALL_DIR:-$PROJECT_DIR/build/waywallen-bridge-install}"
BUNDLE_DIR="$PROJECT_DIR/build/waywallen-plugin-bundle"
VIDEO_INSTALL_DIR="$PROJECT_DIR/build/waywallen-video-plugin-install"
DIST_DIR="${DIST_DIR:-$PROJECT_DIR/dist}"
VIDEO_PLUGIN_ID="org.waywallen.video"

case "$BUILD_TYPE" in
    Debug) LITO_PROFILE="debug" ;;
    Release) LITO_PROFILE="release" ;;
    RelWithDebInfo) LITO_PROFILE="relwithdebinfo" ;;
    *) fail "Unsupported BUILD_TYPE: $BUILD_TYPE" ;;
esac

for tool in conda patchelf ldd readelf python3 cmake unzip; do
    command -v "$tool" >/dev/null 2>&1 || fail "Required tool not found: $tool"
done

[[ -d "$OWE_CONDA_PREFIX/conda-meta" ]] || fail "OWE Conda environment not found: $OWE_CONDA_PREFIX"
[[ -f "$BRIDGE_INSTALL_DIR/lib/libwaywallen-bridge.so" ]] \
    || fail "Waywallen bridge library was not built: $BRIDGE_INSTALL_DIR/lib/libwaywallen-bridge.so"
[[ -d "$BUNDLE_DIR" && -f "$BUNDLE_DIR/plugin.toml" ]] \
    || fail "The OWE plugin bundle is missing: $BUNDLE_DIR"

CONDA_BASE="$(conda info --base)"
# shellcheck disable=SC1091
source "$CONDA_BASE/etc/profile.d/conda.sh"
conda activate "$OWE_CONDA_PREFIX"
export CONDA_PREFIX="$OWE_CONDA_PREFIX"

LITO_BIN="${LITO_BIN:-$HOME/.local/bin/lito}"
[[ -x "$LITO_BIN" ]] || fail "Lito executable not found: $LITO_BIN"

rm -rf "$VIDEO_INSTALL_DIR"
mkdir -p "$VIDEO_INSTALL_DIR"

printf '\n==> Building the official Waywallen video renderer\n'
"$LITO_BIN" -C "$WAYWALLEN_SRC" install \
    -p waywallen-video-plugin \
    --no-config \
    --profile "$LITO_PROFILE" \
    --prefix "$VIDEO_INSTALL_DIR" \
    --config "tools.pkg-config.executable=\"/usr/bin/pkg-config\"" \
    --config "tools.pkg-config.search-path=[\"$BRIDGE_INSTALL_DIR/lib/pkgconfig\",\"$CONDA_PREFIX/lib/pkgconfig\"]"

VIDEO_SOURCE="$VIDEO_INSTALL_DIR/share/waywallen/plugins/$VIDEO_PLUGIN_ID"
VIDEO_BINARY="$VIDEO_INSTALL_DIR/bin/waywallen-video-renderer"
[[ -d "$VIDEO_SOURCE" ]] || fail "The video plugin files were not installed: $VIDEO_SOURCE"
[[ -x "$VIDEO_BINARY" ]] || fail "The video renderer binary was not installed: $VIDEO_BINARY"

BUNDLED_PLUGINS="$BUNDLE_DIR/bundled-plugins"
VIDEO_BUNDLE="$BUNDLED_PLUGINS/$VIDEO_PLUGIN_ID"
RUNTIME_BUNDLE="$BUNDLE_DIR/bundled-runtime"
RUNTIME_LIB="$RUNTIME_BUNDLE/lib"
rm -rf "$BUNDLED_PLUGINS" "$RUNTIME_BUNDLE"
mkdir -p "$BUNDLED_PLUGINS" "$VIDEO_BUNDLE/bin" "$RUNTIME_LIB"
cp -a "$VIDEO_SOURCE/." "$VIDEO_BUNDLE/"
install -m0755 "$VIDEO_BINARY" "$VIDEO_BUNDLE/bin/waywallen-video-renderer"

python3 - "$VIDEO_BUNDLE" <<'PY'
import pathlib
import sys

plugin = pathlib.Path(sys.argv[1])
old = "../../../../bin/waywallen-video-renderer"
new = "bin/waywallen-video-renderer"

for path in (plugin / "plugin.toml", plugin / "files.txt"):
    if not path.is_file():
        raise SystemExit(f"Video plugin package file is missing: {path.name}")
    content = path.read_text(encoding="utf-8")
    if content.count(old) != 1:
        raise SystemExit(
            f"Expected one upstream renderer path in {path.name}; "
            f"found {content.count(old)}"
        )
    path.write_text(content.replace(old, new), encoding="utf-8")
PY

# Resolve the complete non-system dependency closure while the build prefixes
# still exist. The final archive is relocated under the user's Waywallen data
# directory and must not reference the GitHub runner or its Conda environment.
export LD_LIBRARY_PATH="$BRIDGE_INSTALL_DIR/lib:$CONDA_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
python3 - "$RUNTIME_LIB" "$CONDA_PREFIX" "$BRIDGE_INSTALL_DIR" \
    "$BUNDLE_DIR/bin/owe-scene" \
    "$BUNDLE_DIR/bin/weweb/owe-web" \
    "$VIDEO_BUNDLE/bin/waywallen-video-renderer" <<'PY'
import hashlib
import os
import pathlib
import re
import shutil
import subprocess
import sys

destination = pathlib.Path(sys.argv[1])
allowed_roots = [pathlib.Path(value).resolve() for value in sys.argv[2:4]]
binaries = [pathlib.Path(value).resolve() for value in sys.argv[4:]]
destination.mkdir(parents=True, exist_ok=True)

def inside(path: pathlib.Path, root: pathlib.Path) -> bool:
    try:
        path.relative_to(root)
        return True
    except ValueError:
        return False

def digest(path: pathlib.Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()

copied = set()
for binary in binaries:
    if not binary.is_file():
        raise SystemExit(f"Renderer binary is missing: {binary}")
    result = subprocess.run(
        ["ldd", str(binary)],
        check=False,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        env=os.environ.copy(),
    )
    if result.returncode != 0:
        raise SystemExit(f"ldd failed for {binary}:\n{result.stdout}")
    if "not found" in result.stdout:
        raise SystemExit(f"Unresolved build dependency for {binary}:\n{result.stdout}")

    for line in result.stdout.splitlines():
        match = re.match(r"^\s*(\S+)\s+=>\s+(\S+)", line)
        if not match:
            continue
        soname, resolved_text = match.groups()
        if resolved_text == "not":
            raise SystemExit(f"Unresolved dependency for {binary}: {line.strip()}")
        resolved = pathlib.Path(resolved_text).resolve(strict=True)
        if not any(inside(resolved, root) for root in allowed_roots):
            continue
        if not resolved.is_file():
            raise SystemExit(f"Resolved runtime dependency is not a file: {resolved}")

        output = destination / resolved.name
        if output.exists():
            if not output.is_file() or digest(output) != digest(resolved):
                raise SystemExit(f"Conflicting runtime library name: {resolved.name}")
        else:
            shutil.copy2(resolved, output)

        if soname and "/" not in soname and soname != output.name:
            link = destination / soname
            if link.is_symlink():
                if os.readlink(link) != output.name:
                    raise SystemExit(f"Conflicting SONAME symlink: {soname}")
            elif link.exists():
                if not link.is_file() or digest(link) != digest(output):
                    raise SystemExit(f"Conflicting SONAME file: {soname}")
            else:
                link.symlink_to(output.name)
        copied.add(soname)

bridge = destination / "libwaywallen-bridge.so"
if not bridge.is_file():
    raise SystemExit("The OWE runtime dependency closure does not contain libwaywallen-bridge.so.")

required_ffmpeg = (
    "libavcodec.so.61",
    "libavformat.so.61",
    "libavutil.so.59",
    "libswscale.so.8",
    "libswresample.so.5",
)
missing = [name for name in required_ffmpeg if not (destination / name).exists()]
if missing:
    raise SystemExit("The bundled FFmpeg runtime is incomplete: " + ", ".join(missing))

print(f"Bundled {len(copied)} non-system shared-library dependencies.")
PY

printf '\n==> Relocating OWE and video renderer library paths\n'
patchelf --set-rpath '$ORIGIN/../../../.runtime/lib' "$BUNDLE_DIR/bin/owe-scene"
patchelf --set-rpath '$ORIGIN:$ORIGIN/../../../../.runtime/lib' "$BUNDLE_DIR/bin/weweb/owe-web"
patchelf --set-rpath '$ORIGIN/../../../.runtime/lib' "$VIDEO_BUNDLE/bin/waywallen-video-renderer"

while IFS= read -r -d '' library; do
    patchelf --set-rpath '$ORIGIN' "$library"
done < <(find "$RUNTIME_LIB" -maxdepth 1 -type f -name 'lib*.so*' -print0)

unset LD_LIBRARY_PATH

# Validate the ELF RUNPATHs from the exact directory layout created by the
# installer: waywallen/plugins/<plugin>/bin and waywallen/.runtime/lib.
validation_root="$(mktemp -d "${TMPDIR:-/tmp}/owe-relocation-test.XXXXXXXX")"
validation_waywallen="$validation_root/waywallen"
validation_plugins="$validation_waywallen/plugins"
validation_owe="$validation_plugins/org.waywallen.open-wallpaper-engine"
validation_video="$validation_plugins/org.waywallen.video"
validation_runtime="$validation_waywallen/.runtime/lib"
mkdir -p "$validation_owe" "$validation_video" "$validation_runtime"
cp -a "$BUNDLE_DIR/." "$validation_owe/"
rm -rf "$validation_owe/bundled-plugins" "$validation_owe/bundled-runtime"
cp -a "$VIDEO_BUNDLE/." "$validation_video/"
cp -a "$RUNTIME_LIB/." "$validation_runtime/"

cleanup_validation() {
    rm -rf -- "$validation_root"
}
trap cleanup_validation EXIT

for binary in \
    "$validation_owe/bin/owe-scene" \
    "$validation_owe/bin/weweb/owe-web" \
    "$validation_video/bin/waywallen-video-renderer"; do
    dependencies="$(ldd "$binary")" || fail "Could not inspect relocated renderer: $binary"
    if grep -q 'not found' <<< "$dependencies"; then
        printf '%s\n' "$dependencies" >&2
        fail "The packaged renderer still has unresolved shared-library dependencies: $binary"
    fi
    dynamic_paths="$(readelf -d "$binary" | grep -E 'RPATH|RUNPATH' || true)"
    grep -Fq '$ORIGIN' <<< "$dynamic_paths" \
        || fail "The renderer does not have a relocatable RUNPATH: $binary"
    if grep -Fq "$PROJECT_DIR" <<< "$dynamic_paths"; then
        fail "A renderer still contains the build checkout in RUNPATH: $binary"
    fi
done
cleanup_validation
trap - EXIT

shopt -s nullglob
packages=("$DIST_DIR"/open-wallpaper-engine-*-linux-"$(uname -m)".zip)
(( ${#packages[@]} == 1 )) || fail "Expected one OWE archive in $DIST_DIR; found ${#packages[@]}"
package_path="${packages[0]}"
rm -f "$package_path"

printf '\n==> Repacking OWE, video plugin and relocatable runtime dependencies\n'
cmake -E chdir "$BUNDLE_DIR" cmake -E tar cf "$package_path" --format=zip .
unzip -t "$package_path" >/dev/null

python3 - "$package_path" <<'PY'
import sys
import zipfile

required = (
    "plugin.toml",
    "bin/owe-scene",
    "bin/weweb/owe-web",
    "bundled-plugins/org.waywallen.video/plugin.toml",
    "bundled-plugins/org.waywallen.video/files.txt",
    "bundled-plugins/org.waywallen.video/bin/waywallen-video-renderer",
    "bundled-runtime/lib/libwaywallen-bridge.so",
    "bundled-runtime/lib/libavcodec.so.61",
    "bundled-runtime/lib/libavformat.so.61",
    "bundled-runtime/lib/libavutil.so.59",
    "bundled-runtime/lib/libswscale.so.8",
    "bundled-runtime/lib/libswresample.so.5",
)
with zipfile.ZipFile(sys.argv[1]) as archive:
    names = set(archive.namelist())
    missing = [name for name in required if name not in names]
    if missing:
        raise SystemExit("OWE package is missing required runtime files: " + ", ".join(missing))
print("Validated OWE renderer, Waywallen video plugin, bridge and FFmpeg runtime.")
PY

printf 'Packaged OWE and video runtimes: %s\n' "$package_path"
