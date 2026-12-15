# Wallpaper Engine for KDE Plasma 6

A live wallpaper provider integrated into KDE Plasma 6 settings. It uses the Waywallen runtime for isolated rendering and Open Wallpaper Engine for Wallpaper Engine scenes and web-based wallpapers, while **the entire user interface lives inside Plasma's wallpaper configuration page**.

**This distribution does not include or launch the Waywallen GUI.** The background service starts with `--no-ui --no-tray`; it does not create a window, system tray icon, application launcher, or separate settings screen. The wallpaper library, scene properties, display options, and Workshop controls are all available from the KDE wallpaper provider's configuration page.

## Installation — one command

Requirements: KDE Plasma 6, a user systemd instance, a KDE D-Bus session, an internet connection, and the Steam desktop client for Workshop features.

Preview this pull request:

~~~sh
curl -fL https://raw.githubusercontent.com/lueefr/wallpaper-engine-kde-plugin/maintenance/plasma-6.8-waywallen-isolation/install.sh | bash
~~~

After this pull request is merged into `main`, the permanent installation command will be:

~~~sh
curl -fL https://raw.githubusercontent.com/lueefr/wallpaper-engine-kde-plugin/main/install.sh | bash
~~~

Run the installer once. It detects the system architecture (`x86_64` or `aarch64`), checks the integrated release and its manifest, and automatically downloads **three separate packages**:

1. **Waywallen runtime** — an extractable native package containing the Rust daemon and display backends, without an AppImage or its own user interface.
2. **Wallpaper Engine for KDE** — a Plasma package built from waywallen-display, with this fork's control panel embedded.
3. **Open Wallpaper Engine bundle** — the prebuilt Scene/Web plugin plus the official Waywallen video renderer, automatically installed with its relocatable bridge and FFmpeg runtime libraries. Video and Scene wallpapers do not require a separate renderer download.

Every download is verified against its SHA-256 checksum before installation. The packages are published independently; users do not need to download, extract, or install each component manually.

When Qt 6 WebSockets is missing, the installer installs the dependency using the distribution's package manager (on Arch Linux, it prefers `yay`). This step may request administrative authentication for the system dependency; the remaining installation is performed locally for the current user.

Waywallen runs as a user systemd service with the following command-line options:

~~~sh
waywallen --no-ui --no-tray --ws-port=49273
~~~

The Plasma package reuses the existing provider ID, `com.github.catsout.wallpaperEngineKde`, so installation updates the existing provider instead of adding a duplicate. The installer does not create a Waywallen application launcher or register a graphical startup application. To use the plugin, close and reopen **System Settings** if it was already running during installation, then open **System Settings → Wallpaper** and select **Wallpaper Engine for KDE**. Restart the Plasma session if the provider still does not appear.

## KDE Plasma interface

The wallpaper provider's configuration page has four main areas:

- **Library:** local wallpapers, previews, wallpaper type and canvas, target display selection, an apply action, and controls for the selected wallpaper.
- **Workshop:** item search, Steam QR-code login, sign-out, and wallpaper subscriptions.
- **Settings:** playback, audio, system integration, service options, and shared video renderer settings.
- **Display and service:** detected displays, display names and diagnostics, mouse input forwarding, and backend connection status.

There is no need to open a Waywallen window to select a wallpaper or change its properties. The page communicates with the daemon through its local control protocol and uses the QML module embedded in the Plasma package.

## Preserved scene controls

The included Open Wallpaper Engine plugin preserves these controls:

| Control | Options |
|---|---|
| Display mode | Keep Aspect Ratio (`fit`), Scale and Crop (`crop`), Scale to Fill (`stretch`) |
| Playback speed | 0.1× to 16× |
| Per-wallpaper volume | 0% to 100% |
| Per-wallpaper audio | Enable/disable |
| Mouse parallax | Per-scene property |
| FPS | Renderer frame-rate control |

Properties exposed by each wallpaper are displayed dynamically in the Library area. Per-wallpaper volume is combined with Waywallen's global volume.

Legacy options without a direct equivalent — battery percentage limits, disabling randomization while paused, favorites toggling, Workshop ID sorting, and the legacy QtMultimedia/MPV selector — are documented as differences rather than being presented as preserved features. See [FEATURE-PARITY.md](docs/FEATURE-PARITY.md).

The OWE package also contains the official `org.waywallen.video` plugin. Its renderer, the Waywallen bridge library, and the FFmpeg libraries it was built against are installed together under the Waywallen user data directory. Renderer binaries use relative `$ORIGIN` library paths, so they do not depend on the build runner's Conda directory or the host's FFmpeg SONAME.

## Steam Workshop integration

The installer already installs the OWE plugin and registers it with Waywallen. From Plasma, users can search the Workshop, start QR-code login, subscribe to items, and check which subscribed items are available locally.

**Subscribing to an item does not download its files by itself.** OWE/Waywallen handles the subscription, while the Steam desktop client downloads the item into the local library. Keep Steam running while the download is in progress. Once the files are available locally, use **Refresh** on the wallpaper page to update the library. There is no need to install the OWE plugin manually or configure a second GUI.

## Renderer isolation

The Vulkan renderer for scene and web wallpapers runs outside the `plasmashell` process and is supervised by the Waywallen daemon. The Plasma display plugin receives frames through the display protocol and DMA-BUF, and forwards mouse input. A renderer crash does not share the shell's process address space.

The display QML client and configuration page are still loaded by Plasma. Bugs in those components, or in Plasma itself, remain outside this renderer isolation boundary. See [RENDERER-ISOLATION.md](docs/RENDERER-ISOLATION.md) for details.

## Upstream versions and build

The integrated distribution resolves and records the upstream commits used for each release:

- **Waywallen:** the latest commit on `main`, compiled directly with Cargo. Only the headless daemon and display backends are included.
- **waywallen-display:** the latest published release, rebuilt with this fork's controller and Plasma settings page.
- **Open Wallpaper Engine:** a commit explicitly supported by the compatibility patch. If upstream changes, the build stops until the patch has been reviewed.

The Waywallen runtime is compiled directly from the upstream Rust crate. This distribution does not build `waywallen-ui`, Vui/Material3, or the generic image/video plugins. Wallpaper Engine support is provided by the separate OWE plugin.

Only Open Wallpaper Engine uses the Conda environment with `clangdev=22`, `libcxxabi=20.1.8`, and `libunwind=1.8.3` for its C++ build toolchain.

The [build-integrated-bundle.yml](.github/workflows/build-integrated-bundle.yml) workflow builds all three packages for x86_64 and aarch64, integrates the Plasma control panel, creates SHA-256 manifests, and publishes the `integrated-nightly` release only after every required build and validation step succeeds.

The installer is [install.sh](install.sh). The QML/Protobuf client integration is in [integrations/waywallen-display](integrations/waywallen-display).

Upstream projects:

- [Waywallen](https://github.com/waywallen/waywallen)
- [waywallen-display](https://github.com/waywallen/waywallen-display)
- [Open Wallpaper Engine](https://github.com/waywallen/open-wallpaper-engine)

The legacy implementation, which loaded the renderer inside the Plasma process, is archived in [OLD-README.md](OLD-README.md) for reference only.

## Incremental build cache

The Waywallen runtime, Open Wallpaper Engine, and KDE package each use an independent GitHub Actions cache for every architecture. Cache keys are computed once, before build steps modify source checkouts, and the exact same key is used for both cache restoration and saving.

When a component's inputs have not changed, the workflow restores its previously validated final artifact and skips that component's build. Changing one component does not invalidate the other two components' caches. A cache is saved only after that component has built successfully, passed validation, and had its artifact uploaded.
