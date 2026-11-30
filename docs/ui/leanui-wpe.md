# LeanUI web view on WPE WebKit

Goal: run the Orb web UI inside a LeanUI window with no GTK at all, replacing the GTK3 +
WebKitGTK shell (`linux_shell/`) once it reaches parity.

## Decisions (2026-11-30)

- **WPE WebKit, built by us.** nixpkgs only ships the GTK port of WebKit, and Ubuntu 24.04
  ships no WPE WebKit. `nix/wpewebkit/package.nix` builds the same WebKit source tree as
  `-DPORT=WPE` with the WPEPlatform API (headless + Wayland platforms; DRM off) and without the
  legacy libwpe/WPEBackend-fdo API.
- **Pinned, never rebuilt by accident.** It is built from its own `nixpkgs-wpe` flake input
  (a fixed revision in `flake.nix`), so `nix flake update` or a consumer's
  `inputs.nixpkgs.follows` does not change its derivation. Version bumps are deliberate PRs.
- **Built at night on dgx-spark.** The `wpewebkit nightly` workflow in `Th0rgal/omarchnix`
  checks every night whether the pinned aarch64-linux build is in the OVH Nix cache
  (`omarchnix-nix-cache-gra`) and builds and pushes it on dgx-spark when it is not. Dispatch it
  with a bump branch as `orb_ref` to build the bump before merging it. The m2air and every other
  aarch64 machine substitute it; none compiles WebKit. The x86_64-linux build (CI and VM tests)
  is produced once per pinned version on a lean.ci VM and pushed to the same cache.
- **Security bumps.** `.github/workflows/wpewebkit-watch.yml` compares the pin with the newest
  stable release (even minor version) every Monday and opens an issue when it is behind.
- **Out of process.** WebKit and GLib live in a separate `orb-webview-host` process linked
  against the pinned closure. The LeanUI process loads neither, so its glibc and nixpkgs stay
  independent of WebKit's, and a WebKit crash only restarts the view.

## Architecture

```
orb-desktop-native (LeanUI, Lean 4)          orb-webview-host (C, WPE WebKit 2.x)
  LeanUI.WebView widget  <── Unix socket ──>  WPEPlatform headless display + WPEView
  Vulkan: import DMA-BUF                       WebKitWebView (UI process side)
  as a sampled image                           └─ WebProcess / NetworkProcess (bubblewrap)
```

Socket protocol (versioned, little-endian messages):

| Direction | Message |
| --- | --- |
| LeanUI → host | `create(w, h, scale)`, `resize`, `load_uri`, `load_html`, `eval_js`, `post_message`, `pointer`, `axis`, `key`, `ime`, `focus`, `frame_done(id)` |
| host → LeanUI | `frame(id, w, h, fourcc, modifier, planes)` with the DMA-BUF fds in `SCM_RIGHTS` (SHM fd as fallback), `message(json)`, `eval_result`, `cursor`, `title`, `load_state`, `crashed` |

- Frames are WPEPlatform buffers (`WPEBufferDMABuf`, or `WPEBufferSHM` without a GPU). The host
  holds a buffer until LeanUI acknowledges it with `frame_done`, which is the backpressure.
- LeanUI imports the DMA-BUF into Vulkan (`VK_EXT_external_memory_dma_buf`,
  `VK_EXT_image_drm_format_modifier`) and samples it in the same instanced pass as the rest of
  the chrome, so clips, rounded corners, overlays (the `Cmd+Shift+F` palette) and backdrop blur
  apply to web content. Today the `.image` prim is a placeholder rectangle; it becomes this.
- Input comes from LeanUI's Wayland seat: the web view is an ordinary widget with a hit region
  and keyboard focus; keys are xkb keysyms with modifiers, text input (IME) goes through
  text-input-v3 as for other LeanUI editors.
- JS bridge: the host registers the same `window.webkit.messageHandlers` names as the GTK shell,
  so `orb/src` runs unchanged in both shells.
- The web UI is served from `ORB_UI_ROOT` through a custom URI scheme with the same origin as the
  GTK shell's `tauri://localhost`, which keeps `localStorage`.

`LeanUI.WebView` (from #2288) keeps its Lean API; its current C backend is a placeholder (it
paints a colour derived from the URL and never creates a WebKit view) and is replaced by the
socket client in P1.

## Phases

| Phase | Scope | Done when |
| --- | --- | --- |
| P0 | `nix/wpewebkit` (2.54.3) + `nixpkgs-wpe` pin, omarchnix nightly + OVH cache, weekly watch | the aarch64 build is in the OVH cache and MiniBrowser renders a page |
| P1 | `orb-webview-host`, socket protocol, SHM frames; replace the placeholder backend | CI under headless Weston + lavapipe: load a page, click, type, IME, JS round trip, pixels |
| P2 | DMA-BUF import in Vulkan; real `.image` prim | frame timings; pixel delta against the SHM path |
| P3 | `--leanui-wpe`: native sidebar + web pane, URI scheme, `orb-locald` bootstrap | screenshot parity with the GTK shell; tested on the m2air |
| P4 | remove the GTK3/WebKitGTK shell after parity | — |
