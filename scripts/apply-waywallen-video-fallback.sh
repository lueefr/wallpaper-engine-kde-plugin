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

helper = r"""
bool fallback_vaapi_to_software(
    HostState& host,
    rstd::Option<rstd::boxed::Box<wavsen::video::VideoDecoder>>& decoder,
    const wavsen::video::Producer& producer, const Options& opt,
    uint32_t decoder_width, uint32_t decoder_height,
    wavsen::video::HwAccel& hwaccel, wavsen::video::YuvToRgba& yuv,
    RetainedFrame& frame, bool decode_first_frame) {
    using wavsen::video::FrameKind;
    using wavsen::video::HwAccel;

    if (hwaccel != HwAccel::Auto || decoder.is_none() ||
        decoder->get()->kind() != FrameKind::VaapiDrm) {
        return false;
    }

    auto drained = yuv.drain_submissions(rstd::u64(1'000'000'000));
    if (drained.is_err()) {
        rstd_error("waywallen-video-renderer: drain before VA-API fallback failed: {}",
                   std::move(drained).unwrap_err().message.as_str());
        return false;
    }
    auto invalidated = yuv.invalidate_targets();
    if (invalidated.is_err()) {
        rstd_error("waywallen-video-renderer: invalidate before VA-API fallback failed: {}",
                   std::move(invalidated).unwrap_err().message.as_str());
        return false;
    }

    frame = RetainedFrame {};
    (void)decoder.take();

    wavsen::video::OpenOpts sw_opts {
        HwAccel::None, rstd::string::String::make(as_rstd_str(opt.render_node))
    };
    auto reopened = wavsen::video::VideoDecoder::open_with_vk(
        as_rstd_str(opt.video_path),
        rstd::u32(decoder_width),
        rstd::u32(decoder_height),
        host.loop_value.load(std::memory_order_acquire),
        producer,
        sw_opts);
    if (reopened.is_err()) {
        rstd_error("waywallen-video-renderer: software decoder fallback failed: {}",
                   std::move(reopened).unwrap_err().message.as_str());
        return false;
    }

    decoder = rstd::Some(std::move(reopened).unwrap());
    hwaccel = HwAccel::None;
    publish_hwdec_tag(host, decoder->get()->kind());

    if (decode_first_frame) {
        auto pulled = decode_frame(**decoder, frame);
        if (pulled.is_err() || pulled.unwrap() == wavsen::video::NextFrame::Eof) {
            rstd_error("waywallen-video-renderer: first software frame decode failed");
            return false;
        }
        frame.valid = true;
    }

    rstd_warn("waywallen-video-renderer: VA-API DRM PRIME import failed; "
              "continuing with software decoding");
    return true;
}
"""

marker = "auto convert_retained("
if source.count(marker) != 1:
    raise SystemExit("Unsupported Waywallen video source: expected one convert_retained function.")
if helper.strip() not in source:
    source = source.replace(marker, helper + "\n" + marker, 1)

old_signature = """bool apply_video_target(HostState& host, wavsen::video::VideoDecoder& decoder,
                        wavsen::video::YuvToRgba& yuv, RetainedFrame& frame,
                        const waywallen_render_target_config_t& config) {"""
new_signature = """bool apply_video_target(
    HostState& host,
    rstd::Option<rstd::boxed::Box<wavsen::video::VideoDecoder>>& decoder,
    const wavsen::video::Producer& producer, const Options& opt,
    uint32_t decoder_width, uint32_t decoder_height,
    wavsen::video::HwAccel& hwaccel, wavsen::video::YuvToRgba& yuv,
    RetainedFrame& frame, const waywallen_render_target_config_t& config) {"""
if source.count(old_signature) != 1:
    raise SystemExit("Unsupported Waywallen video source: apply_video_target signature changed.")
source = source.replace(old_signature, new_signature, 1)

apply_start = source.index(new_signature)
apply_end = source.index("int run_selftest(", apply_start)
apply_block = source[apply_start:apply_end]
old_decode = "auto pulled = decode_frame(decoder, frame);"
if apply_block.count(old_decode) != 1:
    raise SystemExit("Unsupported initial target frame decode expression.")
apply_block = apply_block.replace(old_decode, "auto pulled = decode_frame(**decoder, frame);", 1)

old_conversion = """auto converted = convert_retained(yuv, slot, frame);
        if (converted.is_err()) {
            message = to_std_string(rstd::move(converted).unwrap_err().message);
            return false;
        }
        int sync_fd = rstd::move(converted).unwrap();"""
new_conversion = """int sync_fd = -1;
        auto converted = convert_retained(yuv, slot, frame);
        if (converted.is_err()) {
            const auto conversion_error =
                to_std_string(rstd::move(converted).unwrap_err().message);
            if (! fallback_vaapi_to_software(host, decoder, producer, opt,
                                             decoder_width, decoder_height,
                                             hwaccel, yuv, frame, true)) {
                message = conversion_error;
                host.events->request_stop(ExitCause::Failure);
                return false;
            }
            auto software_converted = convert_retained(yuv, slot, frame);
            if (software_converted.is_err()) {
                message = to_std_string(std::move(software_converted).unwrap_err().message);
                host.events->request_stop(ExitCause::Failure);
                return false;
            }
            sync_fd = std::move(software_converted).unwrap();
        } else {
            sync_fd = std::move(converted).unwrap();
        }"""
if apply_block.count(old_conversion) != 1:
    raise SystemExit("Unsupported initial render-target conversion branch.")
apply_block = apply_block.replace(old_conversion, new_conversion, 1)
source = source[:apply_start] + apply_block + source[apply_end:]

old_call = "if (apply_video_target(host, **decoder, *yuv, retained, config)) {"
new_call = """const auto previous_hwaccel = hwaccel;
                    if (apply_video_target(host, decoder, *producer, opt,
                                           even_w, even_h, hwaccel, *yuv,
                                           retained, config)) {"""
if source.count(old_call) != 1:
    raise SystemExit("Unsupported apply_video_target call site.")
source = source.replace(old_call, new_call, 1)

old_after = """                        last_submitted_pts        = retained.pts();
                        if (initial && playback.enabled()) {"""
new_after = """                        last_submitted_pts        = retained.pts();
                        if (previous_hwaccel != hwaccel) {
                            playback.reopen();
                            frame_rate_limit.reset();
                            presenter.reset();
                            audio_clock.reset();
                            if (auto* player = current_av_player()) player->seek_to_start();
                            prev_pts = rstd::f64(-1.0);
                        }
                        if (initial && playback.enabled()) {"""
if source.count(old_after) != 1:
    raise SystemExit("Unsupported target-success state update.")
source = source.replace(old_after, new_after, 1)

old_runtime_error = """if (cv_res.is_err()) {
                ww_bridge_pool_abort_acquired_slot(host.pool, &acquired.identity);
                rstd_error("waywallen-video-renderer: yuv conversion failed: {}",
                           std::move(cv_res).unwrap_err().message.as_str());
                host.events->request_stop(ExitCause::Failure);
                return LoopStep::again();
            }"""
new_runtime_error = """if (cv_res.is_err()) {
                const auto conversion_error =
                    to_std_string(std::move(cv_res).unwrap_err().message);
                ww_bridge_pool_abort_acquired_slot(host.pool, &acquired.identity);
                if (fkind == wavsen::video::FrameKind::VaapiDrm &&
                    hwaccel == wavsen::video::HwAccel::Auto) {
                    next_retained = RetainedFrame {};
                    retained = RetainedFrame {};
                    if (fallback_vaapi_to_software(host, decoder, *producer, opt,
                                                   even_w, even_h, hwaccel, *yuv,
                                                   decoded, false)) {
                        playback.reopen();
                        frame_rate_limit.reset();
                        presenter.reset();
                        audio_clock.reset();
                        if (auto* player = current_av_player()) player->seek_to_start();
                        prev_pts = rstd::f64(-1.0);
                        rstd_warn("waywallen-video-renderer: current VA-API frame was discarded; "
                                  "resuming from the beginning with software decoding");
                        return LoopStep::again();
                    }
                }
                rstd_error("waywallen-video-renderer: yuv conversion failed: {}",
                           conversion_error);
                host.events->request_stop(ExitCause::Failure);
                return LoopStep::again();
            }"""
if source.count(old_runtime_error) != 1:
    raise SystemExit("Unsupported streaming conversion error branch.")
source = source.replace(old_runtime_error, new_runtime_error, 1)

conversion_branch = apply_block[apply_block.index("auto converted = convert_retained"):]
if "result.status = 3;" in conversion_branch:
    raise SystemExit("VA-API conversion failures must not be marked as allocation-scheme rejection.")
if source.count("fallback_vaapi_to_software(") != 3:
    raise SystemExit("Expected one fallback helper and two guarded call sites.")

path.write_text(source, encoding="utf-8")
print("Applied runtime VA-API DRM PRIME to software-decoder fallback.")
PYPY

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
