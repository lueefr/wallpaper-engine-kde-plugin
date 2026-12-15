#!/usr/bin/env bash
set -Eeuo pipefail

fail() {
    printf 'Could not patch Waywallen video compatibility: %s\\n' "$*" >&2
    exit 1
}

repo_dir="${1:-}"
if [[ -z "$repo_dir" || ! -f "$repo_dir/plugins/org.waywallen.video/src/entry.cpp" ]]; then
    fail "usage: $0 /path/to/waywallen"
fi

python3 - "$repo_dir/plugins/org.waywallen.video/src/entry.cpp" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text(encoding="utf-8")

old = """        auto converted = convert_retained(yuv, slot, frame);
        if (converted.is_err()) {
            message = to_std_string(rstd::move(converted).unwrap_err().message);
            return false;
        }"""

new = """        auto converted = convert_retained(yuv, slot, frame);
        if (converted.is_err()) {
            // Let the coordinator blacklist this DMA-BUF scheme and retry an
            // alternate format/modifier when Vulkan cannot import a VA-API frame.
            result.status = 3;
            message = to_std_string(rstd::move(converted).unwrap_err().message);
            return false;
        }"""

if new in source:
    print("VA-API render-target fallback patch is already applied.")
elif source.count(old) == 1:
    path.write_text(source.replace(old, new, 1), encoding="utf-8")
    print("Applied VA-API DRM PRIME import fallback.")
else:
    raise SystemExit(
        "Unsupported Waywallen video renderer source: expected one convert_retained "
        "error branch. Review the upstream change before building."
    )
PY

python3 - "$repo_dir/lito.lock" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text(encoding="utf-8")
old = "source = \"git+https://github.com/hypengw/wavsen.git#399340ecfd0dec5e91d7d80b0f73952e8ed5c477\""
new = "source = \"git+https://github.com/hypengw/wavsen.git#e234ef5c9d2c36aff01260291564680eebea5126\""

if new in source:
    print("Polaris VA-API software-decoder fallback pin is already applied.")
elif source.count(old) == 1:
    path.write_text(source.replace(old, new, 1), encoding="utf-8")
    print("Pinned wavsen to the merged Polaris VA-API fallback.")
else:
    raise SystemExit(
        "Unsupported Waywallen wavsen lock entry: expected the pinned upstream "
        "revision 399340ecfd0dec5e91d7d80b0f73952e8ed5c477. Review the lockfile before building."
    )
PY

WAVSEN_COMMIT="e234ef5c9d2c36aff01260291564680eebea5126"
WAVSEN_SOURCE="https://github.com/hypengw/wavsen/archive/${WAVSEN_COMMIT}.tar.gz"
WAVSEN_DIR="$repo_dir/vendor/wavsen"
WAVSEN_STAMP="$WAVSEN_DIR/.waywallen-patched-revision"

if [[ ! -f "$WAVSEN_STAMP" ]] || ! grep -Fqx "$WAVSEN_COMMIT" "$WAVSEN_STAMP"; then
    work_dir="$(mktemp -d)"
    trap 'rm -rf "$work_dir"' EXIT
    mkdir -p "$work_dir/source" "$repo_dir/vendor"
    curl --fail --location --retry 3 --retry-all-errors --connect-timeout 20 \
        "$WAVSEN_SOURCE" --output "$work_dir/wavsen.tar.gz"
    tar -xzf "$work_dir/wavsen.tar.gz" --strip-components=1 -C "$work_dir/source"

    python3 - "$work_dir/source/src/ffi/ffmpeg/image.cppm" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text(encoding="utf-8")
old = """    auto owner = rstd::sync::Arc<image::Pixels>::try_make(memory.unwrap_unchecked());
    if (owner.is_err()) return AVERROR(ENOMEM);
    auto  pixels  = owner.unwrap_unchecked();
    auto* data    = pixels->data_mut();
    auto  raw     = rstd::move(pixels).into_raw();"""
new = """    auto  pixels  = memory.unwrap_unchecked();
    auto* data    = pixels.data_mut();
    auto  owner   = rstd::sync::Arc<image::Pixels>::try_make(rstd::move(pixels));
    if (owner.is_err()) return AVERROR(ENOMEM);
    auto  raw     = rstd::move(owner).unwrap_unchecked().into_raw();"""

if new in source:
    print("Wavsen mutable-pixel ownership fix is already applied.")
elif source.count(old) == 1:
    path.write_text(source.replace(old, new, 1), encoding="utf-8")
    print("Applied Lito-compatible mutable-pixel ownership fix.")
else:
    raise SystemExit(
        "Unsupported wavsen FFmpeg image buffer source: expected one Arc-backed "
        "mutable-pixel allocation block."
    )
PY

    printf '%s\n' "$WAVSEN_COMMIT" > "$work_dir/source/.waywallen-patched-revision"
    rm -rf "$WAVSEN_DIR"
    mv "$work_dir/source" "$WAVSEN_DIR"
    rm -rf "$work_dir"
    trap - EXIT
fi

python3 - "$repo_dir/.lito/config.toml" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
header = '[patch."https://github.com/hypengw/wavsen.git"]'
entry = 'path = "vendor/wavsen"'
source = path.read_text(encoding="utf-8") if path.exists() else ""

if header in source:
    section = source.split(header, 1)[1].split("\n[", 1)[0]
    if entry not in section:
        raise SystemExit(
            "The existing wavsen Lito patch section conflicts with vendor/wavsen."
        )
else:
    path.parent.mkdir(parents=True, exist_ok=True)
    suffix = "" if not source or source.endswith("\n") else "\n"
    source += suffix + header + "\n" + entry + "\n"
    path.write_text(source, encoding="utf-8")
    print("Configured the pinned local wavsen source override.")
PY

grep -Fq "auto* data    = pixels.data_mut();" "$WAVSEN_DIR/src/ffi/ffmpeg/image.cppm" \
    || fail "the Lito-compatible wavsen ownership fix is missing"
grep -Fq "$WAVSEN_COMMIT" "$WAVSEN_STAMP" \
    || fail "the pinned wavsen source revision marker is missing"
grep -Fq 'path = "vendor/wavsen"' "$repo_dir/.lito/config.toml" \
    || fail "the local wavsen Lito source override is missing"

grep -Fq 'result.status = 3;' "$repo_dir/plugins/org.waywallen.video/src/entry.cpp" \
    || fail "format-incompatibility status was not applied"
grep -Fq 'hypengw/wavsen.git#e234ef5c9d2c36aff01260291564680eebea5126' "$repo_dir/lito.lock" \
    || fail "Polaris VA-API software-decoder fallback was not pinned"
