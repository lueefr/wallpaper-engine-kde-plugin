#!/usr/bin/env bash
set -Eeuo pipefail

readonly EXPECTED_LINE='liimage = { version = "0.1.0", features = ["libjxl"] }'

fail() {
    printf 'Erro de compatibilidade do Waywallen: %s\n' "$*" >&2
    exit 1
}

[[ $# -eq 1 ]] || fail "uso: $0 CAMINHO_DO_WAYWALLEN"

waywallen_dir="$(cd "$1" && pwd -P)"
manifest="$waywallen_dir/ui/lito.toml"
patch_file="$(cd "$(dirname "$0")/.." && pwd -P)/patches/waywallen/0001-disable-unpublished-liimage-libjxl-feature.patch"

[[ -f "$manifest" ]] || fail "ui/lito.toml não encontrado"
[[ -f "$patch_file" ]] || fail "patch de compatibilidade não encontrado"

actual_line="$(grep -F 'liimage = ' "$manifest" || true)"
[[ "$actual_line" == "$EXPECTED_LINE" ]] || fail \
    "a dependência liimage mudou no upstream; revise este patch antes de compilar. Encontrado: $actual_line"

git -C "$waywallen_dir" diff --quiet -- ui/lito.toml \
    || fail "ui/lito.toml já contém alterações locais"

git -C "$waywallen_dir" apply --check "$patch_file" \
    || fail "o patch não se aplica à revisão upstream atual"

git -C "$waywallen_dir" apply "$patch_file"
git -C "$waywallen_dir" diff --check

grep -Fq 'liimage = { version = "0.1.0" }' "$manifest" \
    || fail "a correção de liimage não foi aplicada"

# rstd-std 0.1.19 uses POSIX threads but omitted usage.threads on Linux.
# Patch the exact locked source revision and route every RSTD package through
# that same workspace so no duplicate registry/path package identities appear.
readonly RSTD_COMMIT="5f79a117ba6af41dcde67c02bec8a750a5ca2b8c"
readonly RSTD_PACKAGES=(
    rstd-alloc rstd-argparse rstd-basic rstd-bench rstd-core rstd-cppstd
    rstd-dlopn rstd-json rstd-log rstd-macro rstd-nostd rstd-parse
    rstd-runtime rstd-serde rstd-std rstd-test rstd-toml
)

# VUI 0.1.1 replaces ambiguous Clang/GCC 15 __builtin_fabs calls with
# the RSTD floating-point API, and keeps the VUI packages on one workspace.
readonly VUI_COMMIT="df8ba9154c0a630d8cebd5c944da1342147d1862"
readonly VUI_PACKAGES=(vui vui-compose-plugin vui-host vui-render vui-tools)
vui_dir="$waywallen_dir/build/compat/vui"
mkdir -p "$(dirname "$vui_dir")"
if [[ ! -d "$vui_dir/.git" ]]; then
    [[ ! -e "$vui_dir" ]] || fail "diretório VUI existe, mas não é um repositório Git"
    git clone --filter=blob:none --no-checkout \
        https://github.com/vecren/vui.git "$vui_dir"
fi
git -C "$vui_dir" fetch --depth=1 origin "$VUI_COMMIT"
git -C "$vui_dir" checkout --force --detach "$VUI_COMMIT"
[[ "$(git -C "$vui_dir" rev-parse HEAD)" == "$VUI_COMMIT" ]] \
    || fail "a revisão VUI não corresponde à versão bloqueada 0.1.1"

vui_root="$vui_dir/lito.toml"
vui_state="$vui_dir/core/src/animation/state.cpp"
[[ -f "$vui_root" && -f "$vui_state" ]] \
    || fail "workspace VUI 0.1.1 incompleto"
grep -Fq 'version = "0.1.1"' "$vui_root" \
    || fail "a revisão VUI não declara a versão 0.1.1"
grep -Fq 'rstd::f64(value).abs().to_primitive()' "$vui_state" \
    || fail "VUI 0.1.1 não contém a correção para a chamada ambígua __builtin_fabs"
rstd_dir="$waywallen_dir/build/compat/rstd"
mkdir -p "$(dirname "$rstd_dir")"

if [[ ! -d "$rstd_dir/.git" ]]; then
    [[ ! -e "$rstd_dir" ]] || fail "diretório RSTD existe, mas não é um repositório Git"
    git clone --filter=blob:none --no-checkout \
        https://github.com/litocpp/rstd.git "$rstd_dir"
fi

git -C "$rstd_dir" fetch --depth=1 origin "$RSTD_COMMIT"
git -C "$rstd_dir" checkout --force --detach "$RSTD_COMMIT"
[[ "$(git -C "$rstd_dir" rev-parse HEAD)" == "$RSTD_COMMIT" ]] \
    || fail "a revisão RSTD não corresponde à versão bloqueada 0.1.19"

rstd_root="$rstd_dir/lito.toml"
rstd_manifest="$rstd_dir/src/std/lito.toml"
rstd_fs_api="$rstd_dir/src/std/src/fs/mod.cppm"
[[ -f "$rstd_root" && -f "$rstd_manifest" && -f "$rstd_fs_api" ]] \
    || fail "workspace RSTD 0.1.19 incompleto"
grep -Fq 'version = "0.1.19"' "$rstd_root" \
    || fail "a revisão RSTD não declara a versão 0.1.19"
grep -Fq 'auto nofollow(bool value)' "$rstd_fs_api" \
    || fail "RSTD 0.1.19 não contém OpenOptions::nofollow"
grep -Fq 'auto entries() const -> FsResult<DirEntries>' "$rstd_fs_api" \
    || fail "RSTD 0.1.19 não contém Dir::entries"

python3 - "$rstd_manifest" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text(encoding="utf-8")
linux_threads = """[[when]]
condition = 'target.os == "linux" || target.os == "android"'
[when.usage]
threads = true

"""
windows_block = """[[when]]
condition = 'target.os == "windows"'
[when.usage]
system-libraries = ["ntdll"]
"""

if linux_threads not in source:
    if windows_block not in source:
        raise SystemExit("RSTD 0.1.19 manifest changed; cannot safely add POSIX thread usage.")
    source = source.replace(windows_block, linux_threads + windows_block, 1)

path.write_text(source, encoding="utf-8")
PY

config_file="$waywallen_dir/lito-config.toml"
expected_config="$waywallen_dir/build/compat/lito-config.toml"
{
    printf '%s\\n' '[patch.litocpp]'
    for package in "${RSTD_PACKAGES[@]}"; do
        printf '%s = { path = "build/compat/rstd" }\\n' "$package"
    done
    for package in "${VUI_PACKAGES[@]}"; do
        printf '%s = { path = "build/compat/vui" }\\n' "$package"
    done
} > "$expected_config"

if [[ -e "$config_file" ]]; then
    cmp -s "$expected_config" "$config_file" \\
        || fail "lito-config.toml já existe e não corresponde aos patches locais RSTD/VUI esperados"
else
    cp "$expected_config" "$config_file"
fi

grep -Fq 'threads = true' "$rstd_manifest" \
    || fail "rstd-std não declara o requisito POSIX de threads"
grep -Fq 'rstd-std = { path = "build/compat/rstd" }' "$config_file" \
    || fail "patch local de rstd-std não foi configurado"
grep -Fq 'vui = { path = "build/compat/vui" }' "$config_file" \
    || fail "patch local de VUI não foi configurado"

build_script="$waywallen_dir/scripts/build_appimage.sh"
[[ -f "$build_script" ]] || fail "scripts/build_appimage.sh não encontrado"
[[ -x /usr/bin/pkg-config ]] || fail "/usr/bin/pkg-config não encontrado"

python3 - "$build_script" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text(encoding="utf-8")

dollar = chr(36)
old_packages = (
    '    "sysroot_' + dollar + '{CONDA_TARGET}=2.28"\n'
    '    "mesa-libgbm-devel-conda-' + dollar + '{CONDA_GBM_ARCH}=23.1.4"\n'
    ')'
)
new_packages = (
    old_packages[:-1]
    + '    "libjpeg-turbo=3.2.1"\n'
    + '    "clangdev=22"\n'
    + ')'
)

if new_packages not in source:
    if old_packages not in source:
        raise SystemExit("A lista de dependências Conda mudou no upstream; revise antes de continuar.")
    source = source.replace(old_packages, new_packages, 1)

old_install = r'''    --prefix "$INSTALL_DIR" \
    --config "tools.cmake.search-path=[\"$CONDA_PREFIX\"]"'''
new_install = r'''    --prefix "$INSTALL_DIR" \
    --config "tools.cmake.search-path=[\"$CONDA_PREFIX\"]" \
    --config "tools.pkg-config.executable=\"/usr/bin/pkg-config\"" \
    --config "tools.pkg-config.search-path=[\"$CONDA_PREFIX/lib/pkgconfig\"]" \
    --config "build.linker-options=[\"-L$CONDA_PREFIX/lib\"]"'''

if new_install not in source:
    if old_install not in source:
        raise SystemExit("O comando lito install mudou no upstream; revise antes de continuar.")
    source = source.replace(old_install, new_install, 1)

# rstd-nostd declares these two Linux exception runtime libraries.
# Pin packages with glibc-compatible builds for both native runner architectures.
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

# The nested plugin-host build invokes Clang directly. Lito's linker-options
# do not reach that Cargo sub-build, so expose Conda's ABI libraries through
# Clang's native LIBRARY_PATH search path.
export LIBRARY_PATH="$CONDA_PREFIX/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"

# The protobuf build tool executes protoc-gen-liproto before AppImage staging.
# It therefore needs the same ABI runtime libraries visible to the dynamic loader.
export LD_LIBRARY_PATH="$CONDA_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"


"""
if activate not in source:
    raise SystemExit("Could not locate Conda activation in the Waywallen AppImage script.")
source = source.replace(activate, abi_runtime.rstrip(), 1)

path.write_text(source, encoding="utf-8")
PY

git -C "$waywallen_dir" diff --check

grep -Fq 'libjpeg-turbo=3.2.1' "$build_script" \
    || fail "libjpeg-turbo não foi adicionado ao ambiente Conda"
grep -Fq 'clangdev=22' "$build_script" \
    || fail "clangdev não foi adicionado ao ambiente Conda"
grep -Fq 'libcxxabi=20.1.8' "$build_script" \
    || fail "libcxxabi não foi adicionado ao ambiente Conda"
grep -Fq 'libunwind=1.8.3' "$build_script" \
    || fail "libunwind não foi adicionado ao ambiente Conda"
grep -Fq 'tools.pkg-config.executable=' "$build_script" \
    || fail "o pkg-config nativo não foi configurado"
grep -Fq 'tools.pkg-config.search-path=' "$build_script" \
    || fail "o caminho adicional dos metadados Conda não foi configurado"
grep -Fq 'build.linker-options=' "$build_script" \
    || fail "o caminho das bibliotecas ABI Conda não foi adicionado ao linker"
grep -Fq 'export LIBRARY_PATH="$CONDA_PREFIX/lib' "$build_script" \
    || fail "o Clang não recebeu o caminho das bibliotecas ABI Conda via LIBRARY_PATH"
grep -Fq 'export LD_LIBRARY_PATH="$CONDA_PREFIX/lib' "$build_script" \
    || fail "o protoc não recebeu o caminho das bibliotecas ABI Conda via LD_LIBRARY_PATH"
grep -Fq 'tools.pkg-config.library-path=' "$build_script" \
    && fail "library-path não pode substituir os caminhos pkg-config nativos do sistema"

printf 'Compatibilidade de build aplicada: libjxl opcional e pkg-config nativo com libjpeg-turbo Conda.\n'
