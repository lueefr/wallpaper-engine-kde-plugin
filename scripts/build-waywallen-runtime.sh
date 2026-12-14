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

tmp_dir="$(mktemp -d "\${TMPDIR:-/tmp}/waywallen-runtime.XXXXXXXX")"
cleanup() { rm -rf "$tmp_dir"; }
trap cleanup EXIT INT TERM
app_dir="$tmp_dir/waywallen.AppDir"
mkdir -p "$app_dir/usr/bin" "$app_dir/usr/share/licenses/waywallen" "$app_dir/usr/share/licenses/waywallen-display"
install -m0755 "$waywallen_dir/target/release/waywallen" "$app_dir/usr/bin/waywallen"
install -m0755 "$display_dir/target/release/waywallen-layer-shell" "$app_dir/usr/bin/waywallen-layer-shell"
install -m0755 "$display_dir/target/release/waywallen-x11" "$app_dir/usr/bin/waywallen-x11"
install -m0644 "$waywallen_dir/LICENSE" "$app_dir/usr/share/licenses/waywallen/LICENSE"
install -m0644 "$display_dir/LICENSE" "$app_dir/usr/share/licenses/waywallen-display/LICENSE"
cat > "$app_dir/AppRun" <<'APPEOF'
#!/usr/bin/env bash
set -Eeuo pipefail
SELF="$(readlink -f "\${BASH_SOURCE[0]}")"
HERE="$(cd -- "$(dirname -- "$SELF")" && pwd -P)"
export WAYWALLEN_LAUNCHER="$SELF"
export PATH="$HERE/usr/bin\${PATH:+:$PATH}"
if [[ -d "$HERE/usr/lib" ]]; then
    export LD_LIBRARY_PATH="$HERE/usr/lib\${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
exec "$HERE/usr/bin/waywallen" "$@"
APPEOF
chmod 0755 "$app_dir/AppRun"
for binary in waywallen waywallen-layer-shell waywallen-x11; do
    binary_path="$app_dir/usr/bin/$binary"
    [[ -x "$binary_path" ]] || fail "binário ausente ou não executável: $binary"
    ldd "$binary_path" > "$tmp_dir/$binary.ldd" || fail "não foi possível inspecionar dependências de $binary"
    missing="$(grep 'not found' "$tmp_dir/$binary.ldd" || true)"
    [[ -z "$missing" ]] || fail "$binary possui dependência dinâmica ausente: $missing"
done
mkdir -p "$output_dir"
archive="$output_dir/waywallen-runtime-$version-$expected_arch.tar.gz"
rm -f "$archive"
tar -C "$tmp_dir" -czf "$archive" waywallen.AppDir
tar -tzf "$archive" | grep -Fxq 'waywallen.AppDir/AppRun' || fail "AppRun ausente no pacote"
for binary in waywallen waywallen-layer-shell waywallen-x11; do
    tar -tzf "$archive" | grep -Fxq "waywallen.AppDir/usr/bin/$binary" || fail "$binary ausente no pacote"
done
printf '\nRuntime nativo criado: %s\n' "$archive"
