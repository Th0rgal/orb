# Screenshot parity between the GTK shell (`orb-desktop`) and `orb-desktop --leanui-wpe`
# (docs/ui/leanui-wpe.md, P3). Both run in the build sandbox under a headless Weston (kiosk shell,
# pixman, 1280x800), each with a fresh HOME and its own orb-locald, and are captured with
# weston-screenshooter after the same settle time. The output holds both captures, a diff image
# and parity.json (per-region share of differing pixels): a measurement, not yet a gate. Needs
# WebKit, so it runs where the omarchnix nightly has it (`nix build .#orb-wpe-parity`).
{
  lib,
  runCommand,
  weston,
  mesa,
  makeFontsConf,
  fontconfig,
  dejavu_fonts,
  inter,
  python3,
  util-linux,
  procps,
  orb-desktop-wpe,
}: let
  python = python3.withPackages (ps: [ps.pillow]);
  settle = 30;
in
  runCommand "orb-wpe-parity" {
    nativeBuildInputs = [weston python util-linux procps];
    FONTCONFIG_FILE = makeFontsConf {
      fontDirectories = [dejavu_fonts inter];
      includes = ["${fontconfig.out}/etc/fonts/conf.d"];
    };
    # Software rendering only: Mesa llvmpipe for EGL (both WebKits), lavapipe for LeanUI.
    __EGL_VENDOR_LIBRARY_FILENAMES = "${mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
    LIBGL_ALWAYS_SOFTWARE = "1";
    WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS = "1";
    WEBKIT_DISABLE_COMPOSITING_MODE = "1";
    NO_AT_BRIDGE = "1";
    GDK_BACKEND = "wayland";
  } ''
    export XDG_RUNTIME_DIR="$TMPDIR/run" WAYLAND_DISPLAY=wl-parity
    export VK_ICD_FILENAMES="$(echo ${mesa}/share/vulkan/icd.d/lvp_icd.*.json)"
    mkdir -p "$XDG_RUNTIME_DIR" "$out" "$TMPDIR/shots" && chmod 700 "$XDG_RUNTIME_DIR"
    weston --backend=headless --renderer=pixman --width=1280 --height=800 --shell=kiosk \
      --socket="$WAYLAND_DISPLAY" --idle-time=0 --debug >"$out/weston.log" 2>&1 &
    weston_pid=$!
    for _ in $(seq 100); do [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] && break; sleep 0.1; done

    # capture NAME COMMAND...: run COMMAND in its own session (its orb-locald included), let it
    # settle, capture the output, then stop the whole session.
    capture() {
      name=$1; shift
      mkdir -p "$TMPDIR/home-$name"
      HOME="$TMPDIR/home-$name" setsid "$@" >"$out/$name.log" 2>&1 &
      pid=$!
      sleep ${toString settle}
      kill -0 "$pid" 2>/dev/null || { echo "$name exited early:"; cat "$out/$name.log"; exit 1; }
      rm -f "$TMPDIR"/shots/*.png
      (cd "$TMPDIR/shots" && weston-screenshooter)
      mv "$TMPDIR"/shots/*.png "$out/$name.png"
      kill -TERM -- "-$pid" 2>/dev/null || true
      for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
      kill -KILL -- "-$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    }
    capture gtk ${orb-desktop-wpe}/bin/orb-desktop
    capture wpe ${orb-desktop-wpe}/bin/orb-desktop --leanui-wpe
    kill "$weston_pid" 2>/dev/null || true

    # The GTK sidebar is 220 px wide and its title bar 35 px tall (linux_shell/gtk_chrome.c).
    python3 ${./compare.py} "$out/gtk.png" "$out/wpe.png" "$out" 220 35 | tee "$out/summary"
  ''
