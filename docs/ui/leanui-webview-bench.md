# LeanUI.WebView Benchmark Log (`m2air` Apple M2 AGX + Hyprland & `uruk` Lavapipe)

## Baseline (2026-11-28, `m2air` NixOS aarch64, Hyprland, `/dev/dri/renderD128` AGX)

### 1. Current Hybrid Mode (`orb-desktop-native --gtk-sidebar-host` + WebKitGTK 2.54.1/2.54.2)
Measured on live `m2air` session (`ps -eo pid,rss,comm`):
- `orb-desktop-native --gtk-sidebar-host`: **367.9 MiB RSS**
- `WebKitWebProcess`: **692.8 MiB RSS**
- `WebKitNetworkProcess`: **98.6 MiB RSS**
- **Combined Hybrid (GTK4 + WebKitGTK) RSS**: **~1,159 MiB (~1.16 GiB)**

### 2. Pure LeanUI Native (`orb-desktop-native`, Vulkan AGX, 1470×923)
Measured on `m2air` (`ORB_LEANUI_GPU=1 --verify-repaint --bench 10`):
- `cold_ms`: **18.36 ms**
- `transcript_open_ms`: **11.19 ms**
- `frame_p50_ms`: **10.41 ms**
- `frame_p99_ms`: **13.93 ms**
- `error_count`: **0**
- Binary size: **~17 MiB**

---

## Milestone 1: Portable `LeanUI.WebView` API + C11 Leaf Shim (`lean_ui_webview.c`)
- **C shim size**: `lean/OrbDesktop/c/lean_ui_webview.c` = **211 LOC** (≤ 220 LOC invariant, `-std=gnu11 -O2 -Wall -Wextra -Werror -fPIC`).
- **Zero GTK / Zero Rust**: dynamically probes `libWPEWebKit-2.0` + `libWPEBackend-fdo-1.0` via `dlopen` with deterministic RGBA8 software fallback for headless CI.
- **Portable ABI**: `wvBackendInfo`, `wvCreate`, `wvDestroy`, `wvResize`, `wvLoad`, `wvEvalJs`, `wvPostMessage`, `wvPollMessages`, `wvSendInput`, `wvAcquireFrame` (supports both RGBA8 SHM and zero-copy DMA-BUF descriptors).
- **Self-test**: wired into `orb-desktop-native --self-test`.

## Milestone 2: Dynamic WPE WebKit Backend (`lean_ui_webview_wpe.c`) & NixOS Packaging Note
- Added `lean/OrbDesktop/c/lean_ui_webview_wpe.c` (**111 LOC ≤ 220**, `-std=gnu11 -O2 -Wall -Wextra -Werror -fPIC`) dynamically loading `libWPEWebKit-2.0`, `libWPEBackend-fdo-1.0`, `libwpe-1.0`, and `libglib-2.0` via `dlopen` with zero GTK dependency.
- Added `lean/OrbDesktop/tests/test_leanui_webview.py` verifying the ≤ 220 LOC invariant, zero GTK headers, and `--self-test` execution.
- **NixOS (`m2air`) finding**: `nixpkgs` provides `libwpe` and `libwpe-fdo` out of the box, but does **not** yet package `wpewebkit` (only `webkitgtk_4_1` / `webkitgtk_6_0`). Packaging `wpewebkit` in `omarchnix` / `orb/nix/` is the next step to activate zero-copy DMA-BUF → Vulkan WebView frames on `m2air` AGX.


## Superseded (P1, 2026-11-30)

`lean_ui_webview_wpe.c` and the libwpe/fdo `dlopen` probe are gone. WebKit now runs out of process
in `orb-webview-host`, built from Orb's own pinned WPE WebKit (`nix/wpewebkit`); see
[leanui-wpe.md](leanui-wpe.md).
