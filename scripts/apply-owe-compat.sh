#!/usr/bin/env bash
set -euo pipefail

expected_commit="07621bc70b497b362753063d4afe518139806cc4"
repo_dir="${1:-}"

if [[ -z "$repo_dir" ]]; then
    printf 'Usage: %s /path/to/open-wallpaper-engine\n' "$0" >&2
    exit 2
fi

if ! git -C "$repo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    printf 'Not a Git working tree: %s\n' "$repo_dir" >&2
    exit 2
fi

actual_commit="$(git -C "$repo_dir" rev-parse HEAD)"
if [[ "$actual_commit" != "$expected_commit" ]]; then
    printf 'Unsupported open-wallpaper-engine revision.\nExpected: %s\nActual:   %s\n' \
        "$expected_commit" "$actual_commit" >&2
    exit 1
fi

if [[ -n "$(git -C "$repo_dir" status --porcelain)" ]]; then
    printf 'Refusing to patch a dirty working tree: %s\n' "$repo_dir" >&2
    exit 1
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
patch_file="$script_dir/../patches/open-wallpaper-engine/0001-preserve-legacy-scene-controls.patch"

if [[ ! -f "$patch_file" ]]; then
    printf 'Compatibility patch not found: %s\n' "$patch_file" >&2
    exit 1
fi

if ! git -C "$repo_dir" apply --check "$patch_file"; then
    printf 'Patch does not apply cleanly; no files were changed.\n' >&2
    exit 1
fi

git -C "$repo_dir" apply "$patch_file"

metadata_patch="$script_dir/../patches/open-wallpaper-engine/0002-workshop-statistics.patch"
if [[ ! -f "$metadata_patch" ]]; then
    printf 'Workshop metadata patch not found: %s\\n' "$metadata_patch" >&2
    exit 1
fi
if ! git -C "$repo_dir" apply --check "$metadata_patch"; then
    printf 'Workshop metadata patch does not apply cleanly.\\n' >&2
    exit 1
fi
git -C "$repo_dir" apply "$metadata_patch"

python3 - "$repo_dir/scripts/build_waywallen_plugin.sh" "$script_dir/apply-waywallen-video-fallback.sh" <<'PY'
import pathlib
import shlex
import sys

path = pathlib.Path(sys.argv[1])
video_fallback = pathlib.Path(sys.argv[2]).resolve()
source = path.read_text(encoding="utf-8")

# Lito inspects ClangConfig.cmake while resolving its C++ module toolchain.
# clang/clangxx provide the compiler binaries; clangdev provides that CMake SDK.
dollar = chr(36)
old_packages = (
    '    "sysroot_' + dollar + '{CONDA_TARGET}=2.28"\n'
    '    "mesa-libgbm-devel-conda-' + dollar + '{CONDA_GBM_ARCH}=23.1.4"\n'
    ')'
)
new_packages = old_packages[:-1] + '    "clangdev=22"\n)'
if new_packages not in source:
    if old_packages not in source:
        raise SystemExit("The OWE Conda target package list changed; review before building.")
    source = source.replace(old_packages, new_packages, 1)

anchors = (
    r'    --config "tools.pkg-config.search-path=[\"$CONDA_PREFIX/lib/pkgconfig\"]"',
    r'    --config "tools.pkg-config.search-path=[\"$BRIDGE_INSTALL_DIR/lib/pkgconfig\",\"$CONDA_PREFIX/lib/pkgconfig\"]"',
)
pkg_executable = '    --config "tools.pkg-config.executable=\\\"/usr/bin/pkg-config\\\"" ' + chr(92)

if "tools.pkg-config.executable=" in source:
    raise SystemExit("pkg-config executable is already configured; refusing to patch twice.")

# The upstream builder forcibly checks out WAYWALLEN_REF immediately before
# building the bridge and renderer. Inject the compatibility patch after that
# checkout so the forced reset cannot discard it.
video_anchor = 'info "Preparing shared waywallen build dependencies"' + chr(10)
video_call = (
    'info "Applying VA-API DRM PRIME import fallback"' + chr(10)
    + f'bash {shlex.quote(str(video_fallback))} "$WAYWALLEN_SRC"' + chr(10)
)
if video_call not in source:
    if source.count(video_anchor) != 1:
        raise SystemExit("Could not inject the VA-API fallback after the pinned Waywallen checkout.")
    source = source.replace(video_anchor, video_call + video_anchor, 1)

for item in anchors:
    if source.count(item) != 1:
        raise SystemExit(f"Unsupported Lito install command: {item}")
    source = source.replace(item, pkg_executable + chr(10) + item, 1)

activate = 'conda activate "$ENV_PREFIX"\nset -u'
abi_runtime = """conda activate "$ENV_PREFIX"
set -u

info "Installing standalone C++ exception ABI libraries"
conda install -p "$ENV_PREFIX" --yes --override-channels \\
    -c https://repo.anaconda.com/pkgs/main \\
    -c conda-forge \\
    "libcxxabi=20.1.8" "libunwind=1.8.3"
[[ -e "$ENV_PREFIX/lib/libc++abi.so" ]] || fail "libc++abi linker library not found"
[[ -e "$ENV_PREFIX/lib/libunwind.so" ]] || fail "libunwind linker library not found"
"""
if activate not in source:
    raise SystemExit("Could not locate Conda activation in the OWE build script.")
source = source.replace(activate, abi_runtime.rstrip(), 1)

# The `nodefaults` sentinel belongs in environment.yml, not in .condarc's
# channels list. Writing it into .condarc makes Conda request a literal
# https://conda.anaconda.org/nodefaults channel during environment updates.
nodefaults_lines = [
    line for line in source.splitlines(keepends=True)
    if "printf '  - nodefaults" in line
]
if len(nodefaults_lines) != 1:
    raise SystemExit("Could not locate the invalid nodefaults entry in the Conda configuration writer.")
source = "".join(
    line for line in source.splitlines(keepends=True)
    if "printf '  - nodefaults" not in line
)

path.write_text(source, encoding="utf-8")
PY

bash -n "$repo_dir/scripts/build_waywallen_plugin.sh"
grep -Fq 'clangdev=22' "$repo_dir/scripts/build_waywallen_plugin.sh" \
    || {
        printf 'Could not add clangdev to the OWE Conda toolchain.\n' >&2
        exit 1
    }

grep -Fq 'libcxxabi=20.1.8' "$repo_dir/scripts/build_waywallen_plugin.sh" \
    || {
        printf 'Could not add libcxxabi to the OWE Conda toolchain.\n' >&2
        exit 1
    }
grep -Fq 'libunwind=1.8.3' "$repo_dir/scripts/build_waywallen_plugin.sh" \
    || {
        printf 'Could not add libunwind to the OWE Conda toolchain.\n' >&2
        exit 1
    }

grep -Fq 'tools.pkg-config.executable=' "$repo_dir/scripts/build_waywallen_plugin.sh" \
    || {
        printf 'Could not configure the system pkg-config executable.\n' >&2
        exit 1
    }

printf 'Applied legacy scene controls and selected the system pkg-config provider.\n'
grep -Fq 'apply-waywallen-video-fallback.sh' "$repo_dir/scripts/build_waywallen_plugin.sh" \\
    || {
        printf 'Could not inject the VA-API fallback after the Waywallen checkout.\\n' >&2
        exit 1
    }

printf 'Review with: git -C %q diff --check && git -C %q diff\n' "$repo_dir" "$repo_dir"
