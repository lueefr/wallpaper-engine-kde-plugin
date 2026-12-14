#!/usr/bin/env bash
set -Eeuo pipefail
fail() { printf 'Falha ao construir o runtime Waywallen nativo: %s\n' "$*" >&2; exit 1; }
[[ $# -eq 5 ]] || fail "uso: $0 WAYWALLEN_SRC DISPLAY_SRC OUTPUT_DIR ARCH VERSION"
waywallen_dir="$(cd "$1" && pwd -P)"
display_dir="$(cd "$2" && pwd -P)"
output_dir="$3"
expected_arch="$4"
version="$5"
[[ -f "$waywallen_dir/Cargo.toml" && -f "$waywallen_dir/Cargo.lock" ]] || fail "checkout Waywallen sem Cargo.toml/Cargo.lock"
[[ -f "$display_dir/Cargo.toml" && -f "$display_dir/Cargo.lock" ]] || fail "checkout waywallen-display sem Cargo.toml/Cargo.lock"
case "$(uname -m)" in
    x86_64) actual_arch="x86_64" ;;
    aarch64|arm64) actual_arch="aarch64" ;;
    *) fail "arquitetura do runner não suportada: $(uname -m)" ;;
esac
[[ "$actual_arch" == "$expected_arch" ]] || fail "runner $actual_arch não corresponde à arquitetura pedida $expected_arch"
for command_name in cargo glslangValidator protoc pkg-config tar ldd; do
    command -v "$command_name" >/dev/null 2>&1 || fail "ferramenta necessária não encontrada: $command_name"
done
pkg-config --exists libpulse || fail "libpulse-dev é necessário para compilar o adaptador de áudio"
pkg-config --exists egl glesv2 vulkan || fail "headers pkg-config de EGL, GLESv2 e Vulkan são necessários"

printf '\n==> Compilando somente o daemon Rust, sem waywallen-ui/Vui\n'
cargo build --manifest-path "$waywallen_dir/Cargo.toml" --locked --release --bin waywallen
printf '\n==> Compilando os backends nativos de display\n'
cargo build --manifest-path "$display_dir/Cargo.toml" --locked --release --features x11 \
    --bin waywallen-layer-shell --bin waywallen-x11

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/waywallen-runtime.XXXXXXXX")"
cleanup() { rm -rf "$tmp_dir"; }
trap cleanup EXIT INT TERM
runtime_dir="$tmp_dir/waywallen-runtime"
mkdir -p "$runtime_dir/bin" "$runtime_dir/share/licenses/waywallen" "$runtime_dir/share/licenses/waywallen-display"
install -m0755 "$waywallen_dir/target/release/waywallen" "$runtime_dir/bin/waywallen"
install -m0755 "$display_dir/target/release/waywallen-layer-shell" "$runtime_dir/bin/waywallen-layer-shell"
install -m0755 "$display_dir/target/release/waywallen-x11" "$runtime_dir/bin/waywallen-x11"
install -m0644 "$waywallen_dir/LICENSE" "$runtime_dir/share/licenses/waywallen/LICENSE"
install -m0644 "$display_dir/LICENSE" "$runtime_dir/share/licenses/waywallen-display/LICENSE"
cat > "$runtime_dir/waywallen-launcher" <<'APPEOF'
#!/usr/bin/env bash
set -Eeuo pipefail
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
HERE="$(cd -- "$(dirname -- "$SELF")" && pwd -P)"
export WAYWALLEN_LAUNCHER="$SELF"
export PATH="$HERE/bin${PATH:+:$PATH}"
exec "$HERE/bin/waywallen" "$@"
APPEOF
chmod 0755 "$runtime_dir/waywallen-launcher"
for binary in waywallen waywallen-layer-shell waywallen-x11; do
    binary_path="$runtime_dir/bin/$binary"
    [[ -x "$binary_path" ]] || fail "binário ausente ou não executável: $binary"
    ldd "$binary_path" > "$tmp_dir/$binary.ldd" || fail "não foi possível inspecionar dependências de $binary"
    missing="$(grep 'not found' "$tmp_dir/$binary.ldd" || true)"
    [[ -z "$missing" ]] || fail "$binary possui dependência dinâmica ausente: $missing"
done
mkdir -p "$output_dir"
archive="$output_dir/waywallen-runtime-$version-$expected_arch.tar.gz"
rm -f "$archive"
tar -C "$tmp_dir" -czf "$archive" waywallen-runtime
tar -tzf "$archive" > "$tmp_dir/archive.list" || fail "Não foi possível listar o runtime empacotado"
grep -Fxq 'waywallen-runtime/waywallen-launcher' "$tmp_dir/archive.list" || fail "Launcher ausente no pacote"
for binary in waywallen waywallen-layer-shell waywallen-x11; do
    grep -Fxq "waywallen-runtime/bin/$binary" "$tmp_dir/archive.list" || fail "$binary ausente no pacote"
done
printf '\nRuntime nativo criado: %s\n' "$archive"
