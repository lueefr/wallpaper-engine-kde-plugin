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
grep -Fq 'tools.pkg-config.library-path=' "$build_script" \
    && fail "library-path não pode substituir os caminhos pkg-config nativos do sistema"

printf 'Compatibilidade de build aplicada: libjxl opcional e pkg-config nativo com libjpeg-turbo Conda.\n'
