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
    printf 'Compatibility patch not found: %s\\n' "$patch_file" >&2
    exit 1
fi

if ! git -C "$repo_dir" apply --check "$patch_file"; then
    printf 'Patch does not apply cleanly; no files were changed.\n' >&2
    exit 1
fi

git -C "$repo_dir" apply "$patch_file"
printf 'Applied legacy scene controls to open-wallpaper-engine.\n'
printf 'Review with: git -C %q diff --check && git -C %q diff\n' "$repo_dir" "$repo_dir"
