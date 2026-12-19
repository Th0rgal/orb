# orb-webview-host: runs WPE WebKit out of process for LeanUI.WebView (docs/ui/leanui-wpe.md).
# Built from the same `nixpkgs-wpe` package set as `wpewebkit`, so it shares WebKit's closure and
# glibc; orb-desktop-native only speaks lean_ui_webview_proto.h to it over a socket.
#
# `passthru.tests.e2e` runs test-webview-host in the build sandbox: no compositor, no GPU (Mesa
# llvmpipe through EGL surfaceless), WebKit's bubblewrap sandbox off because the Nix sandbox
# already forbids user namespaces.
{
  lib,
  stdenv,
  fetchFromGitHub,
  pkg-config,
  wpewebkit,
  libxkbcommon,
  runCommand,
  makeFontsConf,
  fontconfig,
  dejavu_fonts,
  mesa,
}: let
  desktopLakeManifest = lib.importJSON ../../lean/OrbDesktop/lake-manifest.json;
  leanUiPkg =
    lib.findFirst
    (p: p.name == "«lean-ui»" || p.name == "lean-ui")
    (throw "lean-ui entry missing from lean/OrbDesktop/lake-manifest.json")
    desktopLakeManifest.packages;
  src = fetchFromGitHub {
    owner = "lfglabs-dev";
    repo = "lean-ui";
    inherit (leanUiPkg) rev;
    hash = "sha256-ivkYs93in3viOQI4kRegQGokQHTC+0Bo4yxh1JKUYzY=";
  };
  host = stdenv.mkDerivation {
    pname = "orb-webview-host";
    version = "0.1.0";
    inherit src;
    nativeBuildInputs = [pkg-config];
    # WPEPlatform's public headers include xkbcommon, which wpe-platform-2.0.pc does not require.
    buildInputs = [wpewebkit libxkbcommon];
    buildPhase = ''
      runHook preBuild
      flags="-std=gnu11 -O2 -Wall -Wextra -Werror -Ic"
      $CC $flags webview-host/host_main.c webview-host/host_view.c webview-host/host_input.c webview-host/host_shell.c webview-host/host_locald.c webview-host/host_ime.c webview-host/host_clipboard.c webview-host/host_theme.c -o orb-webview-host \
        $(pkg-config --cflags --libs wpe-webkit-2.0 wpe-platform-headless-2.0) -lm
      $CC $flags webview-host/test_host.c c/lean_ui_webview_ipc.c c/lean_ui_webview_spawn.c -o test-webview-host
      $CC $flags webview-host/test_shell.c c/lean_ui_webview_ipc.c c/lean_ui_webview_spawn.c -o test-webview-shell
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -Dm755 orb-webview-host test-webview-host test-webview-shell -t "$out/bin"
      runHook postInstall
    '';
    passthru.tests.e2e =
      runCommand "orb-webview-host-e2e" {
        # fontconfig's own conf.d: the default (/etc/fonts/conf.d) is missing in the sandbox, and
        # without its aliases CSS generic families (sans-serif...) get a font with no metrics.
        FONTCONFIG_FILE = makeFontsConf {
          fontDirectories = [dejavu_fonts];
          includes = ["${fontconfig.out}/etc/fonts/conf.d"];
        };
        __EGL_VENDOR_LIBRARY_FILENAMES = "${mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
        LIBGL_ALWAYS_SOFTWARE = "1";
        WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS = "1";
        ORB_WEBVIEW_HOST = "${host}/bin/orb-webview-host";
      } ''
        set -o pipefail
        export HOME="$TMPDIR" XDG_RUNTIME_DIR="$TMPDIR/run"
        mkdir -p "$XDG_RUNTIME_DIR" "$out"
        ${host}/bin/test-webview-host "$out/frame.ppm" | tee "$out/log"
        ${host}/bin/test-webview-shell | tee -a "$out/log"
      '';
    meta = {
      description = "Out-of-process WPE WebKit view for LeanUI";
      platforms = lib.platforms.linux;
      mainProgram = "orb-webview-host";
    };
  };
in
  host
