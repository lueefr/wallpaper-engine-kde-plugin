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

grep -Fq 'result.status = 3;' "$repo_dir/plugins/org.waywallen.video/src/entry.cpp" \
    || fail "format-incompatibility status was not applied"
grep -Fq 'hypengw/wavsen.git#e234ef5c9d2c36aff01260291564680eebea5126' "$repo_dir/lito.lock" \
    || fail "Polaris VA-API software-decoder fallback was not pinned"
