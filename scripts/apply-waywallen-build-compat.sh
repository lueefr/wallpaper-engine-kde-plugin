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

printf 'Compatibilidade de build aplicada: solicitação libjxl opcional desativada.\n'
