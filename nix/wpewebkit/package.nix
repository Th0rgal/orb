# WPE WebKit for LeanUI's out-of-process web view (`orb-webview-host`, docs/ui/leanui-wpe.md).
#
# nixpkgs ships only the GTK port. This is the same WebKit source tree built as `-DPORT=WPE`,
# with the WPEPlatform API (headless + Wayland; DRM off) and without the legacy libwpe/fdo API,
# introspection, documentation or WebDriver. It mirrors nixpkgs' `webkitgtk_6_0` derivation.
#
# Pinned on purpose: flake.nix builds it from its own `nixpkgs-wpe` input, so bumping Orb's
# nixpkgs never rebuilds WebKit. A bump of `version` (and, when needed, `nixpkgs-wpe`) is a
# deliberate change: the nightly job in Th0rgal/omarchnix builds it on dgx-spark and pushes it
# to the OVH Nix cache before the bump is merged.
{
  lib,
  clangStdenv,
  fetchurl,
  replaceVars,
  addDriverRunpath,
  bison,
  cmake,
  gettext,
  gperf,
  ninja,
  perl,
  pkg-config,
  python3,
  ruby,
  glib,
  unifdef,
  wayland-scanner,
  at-spi2-core,
  bubblewrap,
  enchant,
  expat,
  flite,
  fontconfig,
  freetype,
  gst_all_1,
  harfbuzzFull,
  hyphen,
  icu,
  lcms2,
  libGL,
  libavif,
  libbacktrace,
  libdrm,
  libepoxy,
  libgbm,
  libgcrypt,
  libgpg-error,
  libintl,
  libjpeg,
  libjxl,
  libpng,
  libpthread-stubs,
  libseccomp,
  libsoup_3,
  libsysprof-capture,
  libtasn1,
  libwebp,
  libxkbcommon,
  libxml2,
  libxslt,
  pcre2,
  sqlite,
  systemdLibs,
  wayland,
  wayland-protocols,
  woff2,
  xdg-dbus-proxy,
  zlib,
}:

clangStdenv.mkDerivation (finalAttrs: {
  pname = "wpewebkit";
  version = "2.54.3";

  outputs = [ "out" "dev" ];

  # Can't be linked within a 4GB address space (nixpkgs#153528).
  separateDebugInfo = true;

  src = fetchurl {
    url = "https://wpewebkit.org/releases/wpewebkit-${finalAttrs.version}.tar.xz";
    # sha256 787afd32ae23eac061621465390f44a462e874a9ebaba0b65521d7237fa8a5e4, as published in
    # https://wpewebkit.org/releases/wpewebkit-2.54.3.tar.xz.sums
    hash = "sha256-eHr9Mq4j6sBhYhRlOQ9EpGLodKnrq6C2VSHXI3+opeQ=";
  };

  patches = [
    # From nixpkgs' webkitgtk: let the bubblewrap sandbox see /nix/store and the GL driver link.
    (replaceVars ./fix-bubblewrap-paths.patch {
      inherit (builtins) storeDir;
      inherit (addDriverRunpath) driverLink;
    })
  ];

  nativeBuildInputs = [
    bison
    cmake
    gettext
    gperf
    ninja
    perl
    perl.pkgs.FileCopyRecursive # used by copy-user-interface-resources.pl
    pkg-config
    python3
    ruby
    glib # gdbus-codegen, glib-mkenums
    unifdef
    wayland-scanner
  ];

  buildInputs = [
    at-spi2-core # atk + atk-bridge (USE_ATK)
    enchant
    expat
    flite
    fontconfig # Skia (gtk4 brings it in for webkitgtk)
    freetype
    gst_all_1.gst-plugins-bad
    gst_all_1.gst-plugins-base
    harfbuzzFull
    hyphen
    icu
    lcms2
    libGL
    libavif
    libbacktrace
    libdrm
    libepoxy
    libgbm
    libgcrypt
    libgpg-error
    libintl
    libjpeg
    libjxl
    libpng
    libpthread-stubs
    libseccomp
    libsysprof-capture
    libtasn1
    libwebp
    libxkbcommon
    libxml2
    libxslt
    pcre2 # required by glib-2.0.pc
    sqlite
    systemdLibs
    wayland
    wayland-protocols
    woff2
    zlib
  ];

  propagatedBuildInputs = [
    glib
    libsoup_3
  ];

  cmakeFlags = [
    "-DPORT=WPE"
    "-DENABLE_WPE_PLATFORM=ON"
    "-DENABLE_WPE_PLATFORM_HEADLESS=ON"
    "-DENABLE_WPE_PLATFORM_WAYLAND=ON"
    "-DENABLE_WPE_PLATFORM_DRM=OFF"
    "-DENABLE_WPE_LEGACY_API=OFF"
    "-DENABLE_WPE_QT_API=OFF"
    "-DENABLE_INTROSPECTION=OFF"
    "-DENABLE_DOCUMENTATION=OFF"
    "-DENABLE_WEBDRIVER=OFF"
    # Kept: MiniBrowser is the smoke test that the build renders a page.
    "-DENABLE_MINIBROWSER=ON"
    "-DBWRAP_EXECUTABLE=${lib.getExe bubblewrap}"
    "-DDBUS_PROXY_EXECUTABLE=${lib.getExe xdg-dbus-proxy}"
  ];

  postPatch = ''
    patchShebangs .
  '';

  requiredSystemFeatures = [ "big-parallel" ];

  meta = {
    description = "Web content rendering engine, WPE port (WPEPlatform API), pinned for Orb's LeanUI web view";
    homepage = "https://wpewebkit.org/";
    license = lib.licenses.bsd2;
    platforms = lib.platforms.linux;
    pkgConfigModules = [
      "wpe-webkit-2.0"
      "wpe-web-process-extension-2.0"
      "wpe-platform-2.0"
      "wpe-platform-headless-2.0"
      "wpe-platform-wayland-2.0"
    ];
  };
})
