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
