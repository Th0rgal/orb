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
    # capture NAME WIDTH HEIGHT COMMAND...: start a headless Weston at WIDTHxHEIGHT, run COMMAND
    # in its own session (its orb-locald included), wait until two consecutive captures are
    # identical (stabilized), save $out/NAME.png, then stop the session and compositor.
    capture() {
      name=$1; w=$2; h=$3; shift 3
      sock="wl-parity-$name"
      export WAYLAND_DISPLAY="$sock"
      weston --backend=headless --renderer=pixman --width="$w" --height="$h" --shell=kiosk \
        --socket="$WAYLAND_DISPLAY" --idle-time=0 --debug >"$out/weston-$name.log" 2>&1 &
      wpid=$!
      for _ in $(seq 100); do [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] && break; sleep 0.1; done
      mkdir -p "$TMPDIR/home-$name"
      HOME="$TMPDIR/home-$name" setsid "$@" >"$out/$name.log" 2>&1 &
      pid=$!
      sleep 8
      prev=""
      for i in $(seq 1 18); do
        kill -0 "$pid" 2>/dev/null || { echo "$name exited early:"; cat "$out/$name.log"; exit 1; }
        rm -f "$TMPDIR"/shots/*.png
        (cd "$TMPDIR/shots" && weston-screenshooter)
        cur="$TMPDIR/shot-$name-$i.png"
        mv "$TMPDIR"/shots/*.png "$cur"
        if [ -n "$prev" ] && cmp -s "$prev" "$cur"; then
          cp "$cur" "$out/$name.png"
          break
        fi
        prev="$cur"
        cp "$cur" "$out/$name.png"
        sleep 2
      done
      kill -TERM -- "-$pid" 2>/dev/null || true
      for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
      kill -KILL -- "-$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      kill "$wpid" 2>/dev/null || true
      wait "$wpid" 2>/dev/null || true
    }
    capture gtk 1280 800 ${orb-desktop-wpe}/bin/orb-desktop
    capture gtk-repeat 1280 800 ${orb-desktop-wpe}/bin/orb-desktop
    capture wpe 1280 800 ${orb-desktop-wpe}/bin/orb-desktop --leanui-wpe
    capture gtk-1600 1600 1000 ${orb-desktop-wpe}/bin/orb-desktop
    capture wpe-1600 1600 1000 ${orb-desktop-wpe}/bin/orb-desktop --leanui-wpe

    # The GTK sidebar is 220 px wide and its title bar 35 px tall (linux_shell/gtk_chrome.c).
    mkdir -p "$out/noise" "$out/1600x1000"
    python3 ${./compare.py} "$out/gtk.png" "$out/gtk-repeat.png" "$out/noise" 220 35 >/dev/null
    python3 ${./compare.py} "$out/gtk-1600.png" "$out/wpe-1600.png" "$out/1600x1000" 220 35 >/dev/null
    python3 ${./compare.py} "$out/gtk.png" "$out/wpe.png" "$out" 220 35 | tee "$out/summary"
    python3 -c '
import json, pathlib
out = pathlib.Path("'"$out"'")
main = json.loads((out / "parity.json").read_text())
main["gtk_self_noise"] = json.loads((out / "noise/parity.json").read_text())
main["scenarios"] = {
  "1280x800": {k: main[k] for k in ("size", "window", "sidebar", "titlebar", "page")},
  "1600x1000": json.loads((out / "1600x1000/parity.json").read_text()),
}
(out / "parity.json").write_text(json.dumps(main, indent=2))
print(json.dumps(main))
' | tee "$out/summary"
  ''
