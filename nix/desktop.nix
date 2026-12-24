{lib, stdenv, callPackage, nodejs, pnpm, fetchPnpmDeps, pnpmConfigHook, vulkan-loader ? null, openssl ? null, makeBinaryWrapper, python3, pulseaudio, wl-clipboard, zenity, glib-networking, revision ? "local checkout", buildTime ? "", buildCommits ? "", turbo-lean ? null, orb-desktop-bins ? null, orb-webview-host}:

let
  desktopBins =
    if orb-desktop-bins != null
    then orb-desktop-bins
    else callPackage ./package.nix {inherit turbo-lean; desktopOnly = true;};
  # Lazily retained in passthru for CI (`.github/workflows/nix.yml` builds
  # `.#orb-desktop.core` for live sidebar tests); building `orb-desktop`
  # itself never evaluates or compiles `OrbCore` or `OrbNode`.
  core = callPackage ./package.nix {inherit turbo-lean;};
  uiManifest = [ ../orb/package.json ../orb/pnpm-lock.yaml ../orb/pnpm-workspace.yaml ];
  uiSource = files: lib.fileset.toSource {
    root = ../orb;
    fileset = lib.fileset.unions (uiManifest ++ files);
  };
  webUi = stdenv.mkDerivation {
    pname = "orb-ui";
    inherit (desktopBins) version;
    src = uiSource [ ../orb/src ../orb/public ../orb/index.html ../orb/tsconfig.json ../orb/vite.config.ts ];
    pnpmDeps = fetchPnpmDeps {
      pname = "orb-desktop";
      inherit (desktopBins) version;
      src = uiSource [];
      fetcherVersion = 5;
      hash = "sha256-SXch5FjgfTkWAWJBHz8TAY2l4gcXZyW3y0mMxX6BtZ8=";
    };
    nativeBuildInputs = [nodejs pnpm pnpmConfigHook];
    ORB_BUILD_ID = revision;
    ORB_BUILD_TIME = buildTime;
    ORB_BUILD_COMMITS = buildCommits;
    buildPhase = "pnpm build";
    installPhase = "cp -r dist $out";
  };
in
stdenv.mkDerivation {
  pname = "orb-desktop";
  version = desktopBins.version;
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../macos_shell/icons/icon.png
      ../scripts/orb-signer-linux.py
      ../nix/orb-desktop.hyprland.conf
      ../nix/orb-desktop.hyprland.lua
    ];
  };
  passthru = {inherit core desktopBins webUi orb-webview-host;};
  dontConfigure = true;
  dontBuild = true;
  nativeBuildInputs = [makeBinaryWrapper];
  installPhase = ''
    mkdir -p "$out/bin" "$out/share/applications" "$out/share/orb-desktop" "$out/share/pixmaps"
    if [ -f "$src/macos_shell/icons/icon.png" ]; then
      install -m 0644 "$src/macos_shell/icons/icon.png" "$out/share/pixmaps/orb.png"
    fi
    install -m 0755 "$src/scripts/orb-signer-linux.py" "$out/bin/orb-signer"
    sed -i "1s|^#!.*|#!${python3}/bin/python3|" "$out/bin/orb-signer"
    ${lib.optionalString (openssl != null) ''
      sed -i 's|os.environ.get("ORB_OPENSSL_BIN", "")|os.environ.get("ORB_OPENSSL_BIN", "${openssl}/bin/openssl")|' "$out/bin/orb-signer"
    ''}
    chmod 0755 "$out/bin/orb-signer"
    makeBinaryWrapper "${desktopBins}/bin/orb-locald" "$out/bin/orb-locald" \
      --set-default ORB_SIGNER_BIN "$out/bin/orb-signer" \
      --prefix PATH : "${lib.makeBinPath ([python3] ++ lib.optional (openssl != null) openssl)}"
    makeBinaryWrapper "${desktopBins}/bin/orb-desktop-native" "$out/bin/orb-desktop-native" \
      --set ORB_ACCOUNT_LAUNCHER "$out/bin/orb-desktop" \
      --set ORB_SIGNER_BIN "$out/bin/orb-signer" \
      --set ORB_LOCALD_BIN "$out/bin/orb-locald" \
      --prefix GIO_EXTRA_MODULES : "${glib-networking}/lib/gio/modules" \
      --prefix PATH : "${lib.makeBinPath ([python3 pulseaudio wl-clipboard zenity] ++ lib.optional (openssl != null) openssl)}" \
      --suffix LD_LIBRARY_PATH : "${lib.optionalString (vulkan-loader != null) "${lib.makeLibraryPath [vulkan-loader]}:"}/run/opengl-driver/lib"
    # LeanUI + WPE WebKit, no GTK (docs/ui/leanui-wpe.md P4): default Linux desktop shell.
    makeBinaryWrapper "${desktopBins}/bin/orb-desktop-native" "$out/bin/orb-desktop-wpe" \
      --add-flags "--leanui-wpe" \
      --set LEANUI_WEBVIEW_EMIT_THEME 1 \
      --set ORB_WEBVIEW_HOST "${orb-webview-host}/bin/orb-webview-host" \
      --set ORB_LOCALD_BIN "$out/bin/orb-locald" --set ORB_UI_ROOT "${webUi}" \
      --set ORB_SIGNER_BIN "$out/bin/orb-signer" \
      --set ORB_ACCOUNT_LAUNCHER "$out/bin/orb-desktop" \
      --prefix GIO_EXTRA_MODULES : "${glib-networking}/lib/gio/modules" \
      --prefix PATH : "${lib.makeBinPath ([python3 pulseaudio wl-clipboard zenity] ++ lib.optional (openssl != null) openssl)}" \
      --suffix LD_LIBRARY_PATH : "${lib.optionalString (vulkan-loader != null) "${lib.makeLibraryPath [vulkan-loader]}:"}/run/opengl-driver/lib"
    install -m 0644 "$src/nix/orb-desktop.hyprland.conf" "$out/share/orb-desktop/hyprland.conf"
    install -m 0644 "$src/nix/orb-desktop.hyprland.lua" "$out/share/orb-desktop/hyprland.lua"
    cat > "$out/bin/orb-desktop" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
# LeanUI + WPE WebKit is the default; pure LeanUI is available with --leanui.
case "''${1:-}" in
  --leanui) shift; exec "$(dirname "$0")/orb-desktop-native" "$@" ;;
  --self-test) exec "$(dirname "$0")/orb-desktop-native" "$@" ;;
  --leanui-wpe)
    shift
    if [ "''${1:-}" = --self-test ]; then
      exec "$(dirname "$0")/orb-desktop-native" "$@"
    fi
    ;;
esac
exec "$(dirname "$0")/orb-desktop-wpe" "$@"
SH
    chmod 0755 "$out/bin/orb-desktop"
    ln -s orb-desktop "$out/bin/orb"
    cat > "$out/share/applications/orb-desktop.desktop" <<EOF
[Desktop Entry]
Name=Orb
Comment=Orb desktop client
Exec=$out/bin/orb-desktop
Icon=orb
Terminal=false
Type=Application
Categories=Development;Utility;
StartupWMClass=orb-desktop
EOF
    cat > "$out/share/applications/orb-leanui.desktop" <<EOF
[Desktop Entry]
Name=Orb LeanUI
Comment=Native Orb desktop trial
Exec=$out/bin/orb-desktop --leanui
Icon=orb
Terminal=false
Type=Application
Categories=Development;Utility;
StartupWMClass=orb-desktop
Actions=About;

[Desktop Action About]
Name=About Orb LeanUI
Exec=${zenity}/bin/zenity --info --title="About Orb LeanUI" --text="Orb LeanUI · ${revision}"
EOF
  '';
  meta = {
    description = "Orb Linux desktop: LeanUI + WPE WebKit (no GTK)";
    mainProgram = "orb-desktop";
    platforms = lib.platforms.linux;
  };
}
