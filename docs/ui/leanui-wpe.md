# LeanUI web view on WPE WebKit

Goal: run the Orb web UI inside a LeanUI window with no GTK at all, replacing the retired GTK3 +
WebKitGTK shell (`linux_shell/`, removed in P4 below).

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
  comes from the same workflow on a GitHub-hosted runner, once per pinned version (a managed VM
  would have needed the cache's write credentials).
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

`LeanUI.WebView` (from #2288) keeps its Lean API. Since P1 its C backend
(`lean/OrbDesktop/c/lean_ui_webview.c`) spawns `orb-webview-host` through
`lean_ui_webview_ipc.c` when the host is installed (`$ORB_WEBVIEW_HOST`, or next to the
executable), and otherwise keeps the deterministic software stand-in used by `--self-test`.

## P1 as built

- Wire format: `lean/OrbDesktop/c/lean_ui_webview_proto.h`, one `SOCK_SEQPACKET` socketpair, the
  host's end passed as `--fd 3`. The host says `HELLO(version)` first; LeanUI falls back to software
  when it does not.
- Host (`lean/OrbDesktop/webview-host/`): a `WPEDisplayHeadless` whose `WPEViewHeadless`
  `render_buffer` vfunc is replaced (the class struct is public ABI). Each buffer, SHM or DMA-BUF
  (`wpe_buffer_import_to_pixels`), is copied into a sealed memfd and sent as a frame;
  `wpe_view_buffer_rendered`/`released` wait for LeanUI's `FRAME_DONE`, so WebKit never runs
  ahead of LeanUI. P2 replaces the copy with the DMA-BUF itself.
- Sizes on the wire are buffer pixels; the host divides by `scale120 / 120` for WebKit's
  logical sizes and pointer coordinates. Keys are evdev codes, translated with WPE's XKB keymap.
- Test: `nix build .#orb-webview-host.tests.e2e` runs `test-webview-host` in the build sandbox
  (no compositor, Mesa llvmpipe, WebKit's bubblewrap off because the Nix sandbox has no user
  namespaces): page load, pixels, `orbNative` messages, `eval` and its errors,
  `window.__orbReceive`, click coordinates, typing into a focused input, resize and scale 2.
  The omarchnix nightly runs it on both architectures.

## P2 as built

- `Prim.image` draws a `RasterImage` (premultiplied RGBA8, a generation, and optionally a
  `DmabufImage`) from `VulkanContext.images` slot 0, on the CPU rasterizer and the GPU (binding 5
  `uImage`). The texel rule is integer and identical on both paths. Destinations past `2^22` and
  scales past 32-bit sampling are drawn by neither path (`RasterImage.dstFits`, `scaleFits`).
- DMA-BUFs are imported with `VK_EXT_external_memory_dma_buf` (+ `VK_EXT_image_drm_format_modifier`
  when present, LINEAR otherwise) and acquired from `VK_QUEUE_FAMILY_FOREIGN_EXT`. A replaced
  texture is destroyed two frames later, once both frame slots have waited for it.
- Protocol v2: LeanUI announces `ORB_WV_CAP_DMABUF`; the host then sends WebKit's buffer itself
  (`ORB_WV_FRAME_DMABUF`, one fd per plane) and keeps it until `FRAME_DONE`; SHM buffers are copied.
- `orb-desktop-native --bench-webview N` measures acquire and present times for both paths and the
  pixel delta; the omarchnix `wpewebkit-bench` workflow runs it on dgx-spark's GPU.

## P3 as built (so far)

- Shell mode of the host (`ORB_UI_ROOT`): the GTK shell's web setup on WPE, i.e. `orb://` and
  `tauri://localhost` confined to the UI root, the Tauri bridge from `orb_init_script.h` (shared
  with the GTK shell), confined navigation, and orb-locald started from `ORB_LOCALD_BIN`.
- `orb-desktop-native --leanui-wpe` (`OrbDesktop/WpeShell.lean`): the web view fills a LeanUI
  window, input is forwarded in device pixels with XKB keysyms, and the window sleeps on the
  compositor and on the host's socket. Packaged as `orb-desktop-wpe` (`orb-desktop --leanui-wpe`),
  kept apart from `orb-desktop` so that its closure does not pull in WebKit before the switch.
- Next: the native sidebar fed by `native_chrome_sync_state`, the palette and window commands,
  IME (text-input-v3) and cursors, then screenshot parity and the m2air.
- Screenshot parity with the GTK shell: `nix build .#orb-wpe-parity` runs `orb-desktop` (GTK) and
  `orb-desktop --leanui-wpe` under a headless Weston (kiosk, pixman, 1280x800) in the build sandbox,
  each with a fresh HOME and its own orb-locald, and compares the captures; the omarchnix nightly
  runs it on dgx-spark. First run (aarch64, orb `60045047`), share of differing pixels:
  window 1.65 %, page 0.58 %, title bar 1.43 %, sidebar 6.64 %
  ([GTK](wpe-parity/gtk.png), [--leanui-wpe](wpe-parity/wpe.png), [diff](wpe-parity/diff.png),
  [numbers](wpe-parity/parity.json)). In the page pane, the same UI is rendered by WebKitGTK vs WPE
  WebKit; the remaining differences are the composer caret (the WPE window gives the page focus at
  start), text rasterization/metrics, and a slight horizontal shift at the composer edges. The
  sidebar is LeanUI's renderer (the one `--leanui-hybrid` embeds) rather than GTK widgets, and
  differs in: a search button in the toolbar, the back arrow drawn enabled before any history,
  the `⌘N` hint on the selected New Agent row, "Archived" drawn as a row with a leading chevron
  instead of a section header with a trailing one, and glyph rasterization (FreeType through LeanUI
  vs Pango).
- Wheel scrolling & clipboard: wheel events (`ORB_WV_IN_SCROLL`) dispatch DOM `WheelEvent`s at the
  pointer and scroll the nearest scrollable ancestor (or `document.scrollingElement`) when not
  prevented, checked by `orb-webview-host.tests.e2e` (`scrollY 180, wheel events 3`). Clipboard
  (`host_clipboard.c`) hooks `WPEClipboard` to `wl-copy` / `wl-paste` when `WAYLAND_DISPLAY` is set.

## P4 as built

- `linux_shell/`, `webkitgtk_4_1`, `gtk3`, `orb-webkit`, `orb-sidebar-host.so`, and
  `--leanui-hybrid` are removed.
- `orb-desktop` defaults to `orb-desktop-wpe` (`orb-desktop-native --leanui-wpe` + out-of-process
  `orb-webview-host`), with `--leanui` kept for the pure LeanUI trial.
- Verified on `dgx-spark` (aarch64, `orb-webview-host.tests.e2e` 19/19 + 10/10, GTK-vs-GTK noise
  0.00%, 1280×800 window diff 1.17% / page 0.57%, 1600×1000 window diff 0.77% / page 0.36%) and on
  `m2air` (Apple M2 GPU: `--self-test` ok, 61 fps, 10/10 zero-copy DMA-BUF at 0.013 ms acquire,
  `static_max_channel_delta = 0`).

## Phases

| Phase | Scope | Done when |
| --- | --- | --- |
| P0 | `nix/wpewebkit` (2.54.5) + `nixpkgs-wpe` pin, omarchnix nightly + OVH cache, weekly watch | the aarch64 build is in the OVH cache and MiniBrowser renders a page |
| P1 | `orb-webview-host`, socket protocol, SHM frames; replace the placeholder backend | `orb-webview-host.tests.e2e` green on aarch64 and x86_64: load a page, click, type, JS round trip, pixels (IME moves to P3 with text-input-v3) |
| P2 | DMA-BUF import in Vulkan; real `.image` prim | frame timings; pixel delta against the SHM path |
| P3 | `--leanui-wpe`: native sidebar + web pane, URI scheme, `orb-locald` bootstrap | screenshot parity with the GTK shell; tested on the m2air |
| P4 | remove the GTK3/WebKitGTK shell after parity | **done**: `linux_shell/` and `webkitgtk` removed, `--leanui-wpe` is `orb-desktop`'s default |

### System appearance

In Auto, the WPE host's latest system scheme takes precedence over a stale
WebKit media query. Cache notifications received before page load and replay
on every load. A dark → light → dark switch must update the page and sidebar
together. A manual preference survives switches, and returning to Auto uses
the latest scheme immediately. Without a host notification use matchMedia.
