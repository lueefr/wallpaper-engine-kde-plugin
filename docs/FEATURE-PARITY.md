# Feature parity: legacy KDE plugin and Waywallen

This integration keeps the Wallpaper Engine renderer in Waywallen's renderer process. It does not load OWE's Vulkan code into `plasmashell`.

The compatibility patch in `patches/open-wallpaper-engine/0001-preserve-legacy-scene-controls.patch` targets exactly:

`waywallen/open-wallpaper-engine@07621bc70b497b362753063d4afe518139806cc4`

It extends the Scene renderer's user properties and runtime controls. It must be applied to that exact source revision and built from source; the published `open-wallpaper-engine v0.4.2` ZIP does not contain this downstream patch.

## Preserved and mapped controls

| Legacy plugin feature | Waywallen implementation |
|---|---|
| Keep Aspect Ratio | Per-scene **Display mode → Keep Aspect Ratio** (`fit`) from the compatibility patch |
| Scale and Crop | Per-scene **Display mode → Scale and Crop** (`crop`) from the compatibility patch |
| Scale to Fill | Per-scene **Display mode → Scale to Fill** (`stretch`) from the compatibility patch |
| Playback speed 0.1×–16× | Per-scene Playback speed property; patch raises the OWE limit from 4× to 16× |
| Per-wallpaper volume | Per-scene Volume property; scales the global renderer volume |
| Per-wallpaper mute | Existing OWE **Enable audio** property |
| Scene mouse input/parallax | Existing OWE **Mouse parallax** property plus Waywallen pointer forwarding |
| Scene FPS | OWE renderer setting, 1–240 FPS |
| Global wallpaper volume | Waywallen renderer audio settings |
| Crop, rotation, position and flip at output | Waywallen target layout: Fit/Crop/Stretch/Center, horizontal/vertical location, rotation, and flips |

**Important layout rule:** the patched OWE Scene mode changes the scene camera's own fill behavior. To use it as the single source of crop/fit/stretch behavior, set the Waywallen display/canvas output layout to **Stretch**. The standard Waywallen target layout remains available when the same framing should apply consistently to every wallpaper on that display.

## Features that are similar but not identical

- **Pause policy:** Waywallen supports Any Window, Focused, Maximized, Fullscreen, session lock/inactive, Game Mode, and On Battery, with current-display/all-display scopes and a resume delay. The legacy battery percentage threshold is not present in Waywallen's current settings schema; only the on-battery condition is available.
- **Randomization and playlists:** Waywallen has sequential, shuffle, and random playlists, interval rotation, smart playlists, and per-display playlist assignment. This is more flexible than the old randomizer, but the old “do not randomize while paused” toggle is not a one-to-one setting.
- **Filters and sorting:** Waywallen provides smart filters, wallpaper type, tags, content rating, orientation/aspect-ratio filters, and sorting by name, size, or modification time. The old explicit favorites toggle and Workshop-ID sort are not currently equivalent native controls.
- **Video backend:** Waywallen uses the separate video renderer with hardware-decoding choices (auto, VA-API, Vulkan, or none). The old QtMultimedia/MPV backend selector and MPV stats overlay are not carried over as identical options.
- **Layout scope:** the compatibility patch makes the three legacy fill modes per Scene wallpaper. Waywallen's extra output controls (Center, placement, rotation, and flips) are saved per display/canvas, not per wallpaper, so their scope differs from a per-wallpaper rotation setting in the old plugin.

## Apply the compatibility patch

1. Clone the source and check out the pinned revision:

   ```sh
   git clone https://github.com/waywallen/open-wallpaper-engine.git
   cd open-wallpaper-engine
   git checkout 07621bc70b497b362753063d4afe518139806cc4
   ```

2. Apply the patch from this repository:

   ```sh
   bash /path/to/wallpaper-engine-kde-plugin/scripts/apply-owe-compat.sh "$PWD"
   ```

3. Build the patched plugin from the pinned source using the upstream release helper (it installs the bridge, builds the plugin bundle, and writes the ZIP to `dist/`):

   ```sh
   ./scripts/build_waywallen_plugin.sh
   ```

   The script requires the toolchain listed in the pinned [BUILD.md](https://github.com/waywallen/open-wallpaper-engine/blob/07621bc70b497b362753063d4afe518139806cc4/BUILD.md), including Conda, Clang 22, and lito. It fetches the Waywallen bridge from its upstream `main` by default; override `WAYWALLEN_REF` only when intentionally testing a different bridge revision.

4. In Waywallen, open **Plugins**, install the generated `dist/open-wallpaper-engine-*-linux-x86_64.zip`, and restart the renderer/session if Waywallen asks. Do not install the stock v0.4.2 ZIP over this build: that would replace the patched renderer with the upstream one.

The patch script refuses other revisions and dirty working trees. It checks that the patch applies before changing any source files. The upstream build helper then packages the patched renderer; it does not modify the installed Waywallen daemon or the KDE display package.

## Validation status

The patch is pinned to an inspected source revision and has not yet been compiled or run against Steam Workshop wallpapers. Treat it as an unverified compatibility patch until the upstream build and runtime tests pass. In particular, test live changes to display mode, speed, volume, and audio enable/disable while a scene wallpaper is active.
