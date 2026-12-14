# Wallpaper Engine wallpapers on KDE Plasma

> **Project status: legacy implementation moved to [Waywallen](https://github.com/waywallen/waywallen).**
>
> This repository preserves the original KDE wallpaper plugin source. The original Vulkan scene renderer is linked into the QML plugin loaded by `plasmashell`; a crash in that renderer can therefore crash the desktop shell. Updating Qt/KF dependencies alone does **not** isolate renderer failures.
>
> For current KDE Plasma 6 systems, use Waywallen and its separate display integration. Its renderer communicates with the KDE integration through the `waywallen-display` protocol and DMA-BUF frames instead of running the Wallpaper Engine renderer inside `plasmashell`.

## Recommended download

The current KDE Plasma stable release is **6.8.4** (1 December 2026). The supported replacement is split into three independently released components:

| Component | Purpose | Download |
|---|---|---|
| **Waywallen** | Wallpaper manager and daemon | [Latest releases](https://github.com/waywallen/waywallen/releases) |
| **waywallen-display** | KDE Plasma 6 wallpaper integration and display client | [Latest releases](https://github.com/waywallen/waywallen-display/releases) |
| **open-wallpaper-engine** | Wallpaper Engine Scene and Web support for Waywallen | [Latest releases](https://github.com/waywallen/open-wallpaper-engine/releases) |

For an x86_64 system, choose the `waywallen-*-x86_64.AppImage`, `waywallen-kde-*-x86_64.zip`, and `open-wallpaper-engine-*-linux-x86_64.zip` assets respectively. ARM64 users should choose the corresponding `aarch64` assets.

Latest published releases checked on 13 December 2026:

- [Waywallen v0.6.3](https://github.com/waywallen/waywallen/releases/tag/v0.6.3) (latest published AppImage; newer source commits may exist)
- [waywallen-display v0.4.10](https://github.com/waywallen/waywallen-display/releases/tag/v0.4.10)
- [open-wallpaper-engine v0.4.2](https://github.com/waywallen/open-wallpaper-engine/releases/tag/v0.4.2)

## Install on KDE Plasma

1. Download and run the Waywallen AppImage from the [Waywallen releases page](https://github.com/waywallen/waywallen/releases). On Linux, make it executable before launching it:

   ```sh
   chmod +x ./waywallen-*-x86_64.AppImage
   ./waywallen-*-x86_64.AppImage
   ```

2. Download the `waywallen-kde-<version>-x86_64.zip` package from [waywallen-display releases](https://github.com/waywallen/waywallen-display/releases), then install it:

   ```sh
   kpackagetool6 --type Plasma/Wallpaper -i ./waywallen-kde-<version>-x86_64.zip
   systemctl --user restart plasma-plasmashell.service
   ```

   Replace the placeholder with the exact filename downloaded. Use `-u` instead of `-i` when upgrading an existing installation.

3. For the stock integration, download the `open-wallpaper-engine-<version>-linux-x86_64.zip` plugin from [open-wallpaper-engine releases](https://github.com/waywallen/open-wallpaper-engine/releases), then install it from Waywallen's **Plugins** page. This is the upstream build and does not include this fork's per-wallpaper Crop/Fit/Stretch and per-wallpaper Volume additions.

   **To retain the old per-wallpaper controls**, use the [compatibility build instructions](docs/FEATURE-PARITY.md): apply the pinned patch to the OWE source, run its `scripts/build_waywallen_plugin.sh`, and install the generated ZIP from `dist/` instead of the stock ZIP.

4. Install Wallpaper Engine on Steam and subscribe to the Workshop wallpapers you want to use. The Waywallen plugin handles local Scene and Web wallpapers; Steam is still needed to subscribe to and download Workshop items.

See the [Waywallen README](https://github.com/waywallen/waywallen), [KDE integration instructions](https://github.com/waywallen/waywallen-display/blob/main/extensions/kde/README.md), and [open-wallpaper-engine README](https://github.com/waywallen/open-wallpaper-engine) for current setup and troubleshooting details.

## Why this repository is legacy

The original implementation couples the renderer to the desktop process:

- `src/CMakeLists.txt` builds `backend_scene` as part of the plugin.
- The plugin links `wescene-renderer-qml` directly into its shared library.
- `src/plugin.cpp` registers the renderer's `SceneObject` as the QML `SceneViewer` type.
- `plugin/contents/ui/backend/Scene.qml` creates that `SceneViewer` directly in the Plasma wallpaper.

That means Vulkan device loss, invalid wallpaper data, a renderer segmentation fault, or another fatal error can take down the process hosting the QML plugin. This is an architectural problem, not a KDE version check.

The replacement architecture keeps the KDE integration as a display client. The Waywallen daemon owns wallpaper management and rendering; `waywallen-display` receives DMA-BUF frames and synchronization fences through its display protocol. A failure in the external rendering side can stop the wallpaper, but does not require loading the Wallpaper Engine Vulkan renderer into `plasmashell`. The KDE QML integration itself remains part of Plasma, so this is process isolation for the renderer, not a claim that every possible bug in the desktop integration is harmless.

More detail: [Renderer isolation and migration notes](docs/RENDERER-ISOLATION.md) and [feature parity](docs/FEATURE-PARITY.md). The optional [OWE compatibility patch](patches/open-wallpaper-engine/0001-preserve-legacy-scene-controls.patch) restores per-scene Crop/Fit/Stretch, 0.1×–16× speed, and per-wallpaper volume on one pinned source revision; it requires rebuilding OWE from source.

## Alternative: the classic plugin

[CaptSilver's maintained continuation](https://github.com/CaptSilver/wallpaper-engine-kde-plugin) is a much newer Qt 6 / Plasma 6 version of the classic plugin. Its [v1.5.1 release](https://github.com/CaptSilver/wallpaper-engine-kde-plugin/releases/tag/v1.5.1) is current as of 13 December 2026.

However, that implementation still links `wescene-renderer-qml` into the plugin loaded by `plasmashell`. It is an option for users who specifically want the classic plugin, but it does **not** satisfy the renderer-process isolation requirement described above.

## Source code in this repository

This repository is retained as a migration/compatibility layer. Its original in-process plugin is still legacy and is not made crash-isolated by this documentation. For current use, follow the Waywallen links above and the feature-parity guide.
