# Renderer isolation and migration notes

## Problem in the legacy plugin

The legacy plugin renders a Wallpaper Engine scene through a `SceneViewer` QML item. The item is backed by the Vulkan scene renderer, and both are linked into the Qt QML plugin loaded by Plasma.

The coupling is visible in the source:

1. `src/CMakeLists.txt` adds `backend_scene` to the same build as the Plasma QML plugin.
2. The plugin links `wescene-renderer-qml` directly.
3. `src/plugin.cpp` registers `scenebackend::SceneObject` as the `SceneViewer` QML type.
4. `plugin/contents/ui/backend/Scene.qml` instantiates `SceneViewer`.

The renderer therefore shares an address space with the process hosting the wallpaper package. Vulkan driver faults, invalid native state, memory corruption, and renderer crashes can terminate `plasmashell`. Catching C++ exceptions or restarting a QML component cannot recover from a process-level fault such as SIGSEGV or SIGABRT.

## Current replacement architecture

The original project evolved into [Waywallen](https://github.com/waywallen/waywallen). Its KDE integration is separated into the [waywallen-display](https://github.com/waywallen/waywallen-display) project:

- The Waywallen daemon owns wallpaper management and the rendering side.
- The KDE Plasma extension is a display client built on the `Waywallen.Display` Qt 6 QML plugin.
- The display protocol transports DMA-BUF frames and acquire/release synchronization fences to the desktop integration.
- Wallpaper Engine Scene and Web support is supplied by the separate [open-wallpaper-engine](https://github.com/waywallen/open-wallpaper-engine) plugin.

This keeps the Wallpaper Engine renderer and its Vulkan work outside `plasmashell`. A renderer/daemon failure can make the wallpaper disappear, but the rendering engine is not loaded as native code in the Plasma shell process. The QML display integration still runs in Plasma, so bugs in that integration or in Plasma itself are outside this isolation boundary.

## Why not just move the current C++ renderer to a child process?

The existing QML item is not a standalone renderer executable. It owns the scene object, Vulkan initialization, external-image swapchain, GL import, QSG texture node, pointer input, and lifecycle callbacks. Moving only `SceneWallpaper` to a child process would leave the parent without a safe frame transport and synchronization contract.

A correct in-process-to-out-of-process migration needs a defined protocol:

- Create, resize, pause, resume, and destroy renderer sessions.
- Pass file descriptors using Unix-domain sockets with `SCM_RIGHTS`; do not send raw descriptor numbers.
- Share frame buffers through DMA-BUF and explicitly synchronize access with acquire/release fences.
- Handle device loss, renderer exit, stale frames, display hotplug, and process restart.
- Keep all scene parsing, shader compilation, Vulkan resource ownership, and wallpaper-controlled code outside the Plasma process.
- Make the Plasma-side QML item a narrow presentation/input client, not a wrapper around the Vulkan engine.
- Add an integration test that deliberately crashes the renderer process and verifies that the Plasma host remains alive and can display another wallpaper.

The Waywallen projects already provide this separate display protocol and Plasma integration. Reimplementing the same boundary in this archived plugin would duplicate a maintained subsystem and would require substantially more work than a CMake or Qt API update.

## Compatibility and release references

As of 13 December 2026:

- [KDE Plasma 6.8.4 source release](https://download.kde.org/stable/plasma/6.8.4/)
- [Waywallen v0.6.3](https://github.com/waywallen/waywallen/releases/tag/v0.6.3)
- [waywallen-display v0.4.10](https://github.com/waywallen/waywallen-display/releases/tag/v0.4.10)
- [open-wallpaper-engine v0.4.2](https://github.com/waywallen/open-wallpaper-engine/releases/tag/v0.4.2)
- [Waywallen KDE installation instructions](https://github.com/waywallen/waywallen-display/blob/main/extensions/kde/README.md)

These release links are external projects' downloads. This legacy repository does not publish compatible replacement binaries of its own.
