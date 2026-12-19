# Core: the sandboxed-sh API server and the companion binaries it launches
# beside itself (sandboxed-mcp, workspace-mcp, desktop-mcp, sandboxed-node,
# palomactl, orb-locald, ...). Core finds companions next to its own executable,
# so they must stay in one bin/ directory.
#
# Core and all companion binaries are compiled directly from the repository's
# Pure Lean 4 packages (`lean/OrbBin`, `lean/OrbNode`, `lean/OrbCore`,
# `lean/OrbLocald`) with the pinned Lean 4 v4.37.1 toolchain (`lean/lean-toolchain`)
# via `turbo-lean` + `clang`/`lld` and linked against OpenSSL (`libssl`, `libcrypto`)
# and SQLite (`libsqlite3`).
#
# Programs Core spawns at runtime (git, python3, bash, the harness CLIs) are
# looked up on PATH; the service that runs Core provides them.
{
  lib,
  stdenv,
  fetchurl,
  fetchFromGitHub,
  autoPatchelfHook,
  binutils,
  callPackage,
  cctools,
  clang,
  git,
  gnutar,
  lld,
  openssl,
  patchelf,
  python3,
  sqlite,
  zstd,
  wayland ? null,
  libxkbcommon ? null,
  freetype ? null,
  harfbuzz ? null,
  fontconfig ? null,
  libGL ? null,
  vulkan-loader ? null,
  buildDesktop ? false,
  desktopOnly ? false,
  turbo-lean ? null,
}: let
  orbPackageJson = lib.importJSON ../orb/package.json;
  coreLakeManifest = lib.importJSON ../lean/OrbCore/lake-manifest.json;
  desktopLakeManifest = lib.importJSON ../lean/OrbDesktop/lake-manifest.json;
  leanSysPkg =
    lib.findFirst
    (p: p.name == "«lean-sys»" || p.name == "lean-sys")
    (throw "lean-sys entry missing from lean/OrbCore/lake-manifest.json")
    coreLakeManifest.packages;
  leanUiPkg =
    lib.findFirst
    (p: p.name == "«lean-ui»" || p.name == "lean-ui")
    (throw "lean-ui entry missing from lean/OrbDesktop/lake-manifest.json")
    desktopLakeManifest.packages;

  leanVersion = "4.37.1";
  leanArchiveSpec =
    {
      x86_64-linux = {
        artifact = "lean-${leanVersion}-linux.tar.zst";
        sha256 = "dd354d8f12414de3ca9c53290c70c38f4272bd6d6c9b659da24fd3438873bea1";
      };
      aarch64-linux = {
        artifact = "lean-${leanVersion}-linux_aarch64.tar.zst";
        sha256 = "58a922df91f3ffb084639f0cacc2cf370716c520a41d26c2a4da7e22fc31078f";
      };
      aarch64-darwin = {
        artifact = "lean-${leanVersion}-darwin_aarch64.tar.zst";
        sha256 = "0df6123af7fc756bd9f5688afebf700f1bf6412d997e581b27e341afb45c8a75";
      };
      x86_64-darwin = {
        artifact = "lean-${leanVersion}-darwin.tar.zst";
        sha256 = "ec5de78c1ee5749b68de230e7181211d99ab79517b674d63f05ddeee94682b27";
      };
    }.${
      stdenv.hostPlatform.system
    } or (throw "Unsupported system for Lean ${leanVersion}: ${stdenv.hostPlatform.system}");

  leanToolchain = stdenv.mkDerivation {
    pname = "lean4-bin";
    version = leanVersion;
    src = fetchurl {
      url = "https://github.com/leanprover/lean4/releases/download/v${leanVersion}/${leanArchiveSpec.artifact}";
      inherit (leanArchiveSpec) sha256;
    };
    nativeBuildInputs =
      [gnutar zstd]
      ++ lib.optionals stdenv.hostPlatform.isLinux [autoPatchelfHook];
    buildInputs = lib.optionals stdenv.hostPlatform.isLinux [stdenv.cc.cc.lib];
    dontConfigure = true;
    dontBuild = true;
    unpackPhase = ''
      runHook preUnpack
      mkdir -p "$out"
      tar --zstd -xf "$src" --strip-components=1 -C "$out"
      runHook postUnpack
    '';
    installPhase = ''
      runHook preInstall
      # Drop Lean's bundled static OpenSSL archives so Nix's bintools-wrapper
      # (-L.../lib from nativeBuildInputs) cannot shadow Nix's dynamic OpenSSL
      # in buildInputs.
      rm -f "$out/lib/libcrypto.a" "$out/lib/libssl.a"
      test -x "$out/bin/lean"
      test -x "$out/bin/lake"
      runHook postInstall
    '';
  };

  pinnedLeanSys = fetchFromGitHub {
    owner = "lfglabs-dev";
    repo = "lean-sys";
    inherit (leanSysPkg) rev;
    hash = "sha256-oRsnAFlyxALqnSnxS2HmIGfAbyqDWne+4eEUBd5xolY=";
  };

  pinnedLeanUi = fetchFromGitHub {
    owner = "lfglabs-dev";
    repo = "lean-ui";
    inherit (leanUiPkg) rev;
    hash = "sha256-LzouAL6iWbLw3zVVeWAnEvtG5RgbC4n5RxISk/3Hlrg=";
  };

  resolvedTurboLean =
    if turbo-lean != null
    then turbo-lean
    else callPackage ./turbo-lean.nix {};

  # The Lean build is split into one derivation per Lake package layer, so Nix
  # caches each layer and a change rebuilds only the packages that depend on it:
  #
  #   orb-lean-base    lean-sys, orb-spec (lean/Orb), LeanMesh, OrbNetLeaf, OrbBin
  #   orb-lean-node    OrbNode   (sandboxed-node)
  #   orb-lean-core    OrbCore   (orb-core)
  #   orb-lean-locald  OrbLocald (orb-locald)
  #   orb-lean-desktop OrbDesktop (orb-desktop-native)
  #   orb-core         assembles every layer's binaries (no compilation)
  #   orb-desktop-bins (`desktopOnly = true`) assembles only [leanBase leanLocald leanDesktop]
  #
  # Each later layer copies the earlier layer's `.lake` build trees into place, so
  # turbo-lean can reuse them. Every source set below holds only the
  # files that layer compiles, so editing one package leaves the others cached.
  baseLeanFiles = with lib.fileset; [
    ../lean/lakefile.lean
    ../lean/lean-toolchain
    ../lean/turbo-lean.toml
    ../lean/Orb
    ../lean/LeanMesh
    ../lean/OrbNetLeaf
    ../lean/OrbBin
    ../scripts/build_orb_bins.sh
    ../scripts/orb_release.py
    ../scripts/turbo_lean.sh
    ../scripts/ensure_lean_sys.sh
  ];

  leanSource = extra:
    lib.fileset.toSource {
      root = ../.;
      fileset = lib.fileset.unions (baseLeanFiles ++ extra);
    };

  buildEnv = ''
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    export PATH="${clang}/bin:${lld}/bin:${binutils}/bin:${leanToolchain}/bin:$PATH"
    export LEAN_BIN_DIR="${leanToolchain}/bin"
    export CC="${clang}/bin/clang"
    export LEAN_CC="${clang}/bin/clang"
    export LEAN_AR="${binutils}/bin/ar"
    export TURBO_LEAN_BIN="${leanToolchain}/bin/lean"
    export TURBO_LEAN_HOME="$TMPDIR/turbo-lean-state"
    export TURBO_LEAN_STATE_DIR="$TMPDIR/turbo-lean-state"
    export TURBO_LEAN_EMIT_C=1
    export TURBO_LEAN_NO_DAEMON=1
    export TURBO_LEAN_TELEMETRY=off
    export CPATH="${lib.makeSearchPathOutput "dev" "include" [openssl sqlite]}''${CPATH:+:$CPATH}"
    export LIBRARY_PATH="${lib.makeLibraryPath [openssl sqlite]}:${leanToolchain}/lib''${LIBRARY_PATH:+:$LIBRARY_PATH}"

    # Stage pinned `lean-sys` inside `lean/OrbNetLeaf/.lake/packages/lean-sys` so
    # `turbo-lean` and Lake 4.36 build strictly offline inside the Nix sandbox
    # without `.git` network fetches. Keeping `lean-sys` inside `OrbNetLeaf`
    # (rather than at a sibling `../lean-sys` outside the project) lets
    # `turbo-lean` compile `LeanSys` as an in-tree dependency of `OrbNetLeaf`
    # while downstream packages reuse its built `.lake` tree read-only.
    if [ ! -f lean/OrbNetLeaf/.lake/packages/lean-sys/lakefile.lean ]; then
      mkdir -p lean/OrbNetLeaf/.lake/packages
      cp -R "${pinnedLeanSys}" lean/OrbNetLeaf/.lake/packages/lean-sys
      chmod -R u+w lean/OrbNetLeaf/.lake/packages/lean-sys
    fi
    python3 - <<'PY'
    import glob, json, pathlib, re

    lf = pathlib.Path("lean/OrbNetLeaf/lakefile.lean")
    lf.write_text(
        re.sub(
            r'require\s+«lean-sys»\s+from\s+git\s+"[^"]+"\s*@\s*"[^"]+"',
            'require «lean-sys» from ".lake/packages/lean-sys"',
            lf.read_text(),
        )
    )

    for path in glob.glob("lean/*/lake-manifest.json"):
        p = pathlib.Path(path)
        data = json.loads(p.read_text())
        lean_sys_dir = (
            ".lake/packages/lean-sys"
            if p.parent.name == "OrbNetLeaf"
            else "../OrbNetLeaf/.lake/packages/lean-sys"
        )
        new_pkgs = []
        for entry in data.get("packages", []):
            if entry.get("name") in ("«lean-sys»", "lean-sys"):
                new_pkgs.append({
                    "type": "path",
                    "scope": entry.get("scope", ""),
                    "name": entry["name"],
                    "manifestFile": entry.get("manifestFile", "lake-manifest.json"),
                    "inherited": entry.get("inherited", False),
                    "dir": lean_sys_dir,
                    "copy": False,
                    "configFile": entry.get("configFile", "lakefile.lean"),
                })
            else:
                new_pkgs.append(entry)
        data["packages"] = new_pkgs
        p.write_text(json.dumps(data, indent=1) + "\n")
    PY
    patchShebangs scripts
  '';

  commonAttrs = {
    inherit (orbPackageJson) version;

    nativeBuildInputs =
      [
        leanToolchain
        resolvedTurboLean
        clang
        lld
        binutils
        git
        python3
        zstd
      ]
      ++ lib.optionals stdenv.hostPlatform.isLinux [patchelf]
      ++ lib.optionals stdenv.hostPlatform.isDarwin [cctools];

    buildInputs = [
      openssl
      sqlite
    ] ++ lib.optionals (stdenv.hostPlatform.isLinux && wayland != null) [
      wayland
      libxkbcommon
      freetype
      harfbuzz
      fontconfig
      libGL
      vulkan-loader
    ];

    # OrbCore loads libsqlite3 and libcrypto via dlopen() (`orb_core_sqlite.c`),
    # so expose their runtime library paths to `nix develop` (`inputsFrom`) and
    # bake them into DT_RUNPATH during `installPhase` on Linux.
    LD_LIBRARY_PATH = lib.makeLibraryPath [openssl sqlite];

    # lean/OrbDesktop's text renderer includes <hb-ft.h> and <ft2build.h>, which
    # live in subdirectories of the dev outputs.
    LEANUI_TEXT_CFLAGS = lib.optionalString (stdenv.hostPlatform.isLinux && wayland != null)
      "-I${lib.getDev freetype}/include/freetype2 -I${lib.getDev harfbuzz}/include/harfbuzz";

    dontConfigure = true;

    # The test suite runs in CI (`scripts/build_orb_bins.sh --with-tests`);
    # several integration tests expect loopback sockets, git, and runtime tools
    # outside the pure build sandbox.
    doCheck = false;
  };

  # Builds `bins` (names understood by `build_orb_bins.sh --only`) and their
  # imports on top of `deps`, and optionally preserves the `.lake` build trees.
  mkLeanLayer = {
    pname,
    src,
    bins,
    deps ? [],
    keepLake ? false,
    extraSetup ? "",
  }:
    stdenv.mkDerivation (commonAttrs
      // {
        inherit pname src;
        buildPhase = ''
          runHook preBuild
          ${restoreLake deps}
          ${buildEnv}
          ${extraSetup}
          mkdir -p "$TMPDIR/orb-bins"
          ${lib.optionalString keepLake "export ORB_BUILD_PACKAGE_LIBS=1"}
          ${lib.optionalString (deps != []) "export ORB_SKIP_UPSTREAM_DEP_BUILDS=1"}
          ORB_SKIP_TURBO_LEAN=1 ORB_ALLOW_RAW_LAKE_FALLBACK=1 ./scripts/build_orb_bins.sh --out-dir "$TMPDIR/orb-bins" ${lib.concatMapStringsSep " " (b: "--only ${b}") bins}
          runHook postBuild
        '';
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/bin"
          cp -P "$TMPDIR/orb-bins"/* "$out/bin/"
          ${lib.optionalString keepLake ''
            mkdir -p "$out/lake"
            (cd lean && find . -name .lake -type d -prune -exec cp -a --parents {} "$out/lake/" \;)
            find "$out/lake" -name .turbo_verified_sources.json -delete
          ''}
          runHook postInstall
        '';
        dontFixup = true;
      });

  restoreLake = deps:
    lib.concatMapStrings (dep: ''
      cp -a --no-preserve=ownership "${dep}/lake/." lean/
      chmod -R u+w lean
    '')
    deps;

  orbBinBins = [
    "fido-agent-proxy"
    "orb-privd"
    "orb-sudo"
    "lean-mesh"
    "palomactl"
    "sandboxed-mcp"
    "workspace-mcp"
    "desktop-mcp"
    "automation-manager-mcp"
  ];

  leanBase = mkLeanLayer {
    pname = "orb-lean-base";
    src = leanSource [];
    bins = orbBinBins;
    keepLake = true;
  };

  leanNode = mkLeanLayer {
    pname = "orb-lean-node";
    src = leanSource [../lean/OrbNode];
    bins = ["sandboxed-node"];
    deps = [leanBase];
    keepLake = true; # the Core layer reuses OrbNode's build tree
  };

  # OrbCore requires the OrbNode package (`require «orb-node» from "../OrbNode"`),
  # so its source holds OrbNode too and it reuses the Node layer's build tree.
  leanCore = mkLeanLayer {
    pname = "orb-lean-core";
    src = leanSource [../lean/OrbNode ../lean/OrbCore ../orb/src/modelSuccessors.json];
    bins = ["orb-core"];
    deps = [leanBase leanNode];
  };

  leanLocald = mkLeanLayer {
    pname = "orb-lean-locald";
    src = leanSource [../lean/OrbLocald];
    bins = ["orb-locald"];
    deps = [leanBase];
  };

  leanDesktop = mkLeanLayer {
    pname = "orb-lean-desktop";
    src = leanSource [../lean/OrbDesktop ../scripts/ensure_lean_ui.py ../orb/src/modelSuccessors.json ../orb/src/projectHistoryRules.json ../orb/src/voiceLanguages.json];
    bins = ["orb-desktop-native"];
    deps = [leanBase];
    extraSetup = ''
      mkdir -p lean/OrbDesktop/.lake/packages
      rm -rf lean/OrbDesktop/.lake/packages/lean-ui
      cp -R "${pinnedLeanUi}" lean/OrbDesktop/.lake/packages/lean-ui
      chmod -R u+w lean/OrbDesktop/.lake/packages/lean-ui
      python3 - <<'PY'
      import json, pathlib, re

      lf = pathlib.Path("lean/OrbDesktop/lakefile.lean")
      lf.write_text(
          re.sub(
              r'require\s+«lean-ui»\s+from\s+git\s+"[^"]+"\s*@\s*"[^"]+"(?:\s*/\s*"[^"]+")?',
              'require «lean-ui» from ".lake/packages/lean-ui/lean"',
              lf.read_text(),
          )
      )

      mf = pathlib.Path("lean/OrbDesktop/lake-manifest.json")
      data = json.loads(mf.read_text())
      new_pkgs = []
      for entry in data.get("packages", []):
          if entry.get("name") in ("«lean-ui»", "lean-ui"):
              new_pkgs.append({
                  "type": "path",
                  "scope": entry.get("scope", ""),
                  "name": entry["name"],
                  "manifestFile": entry.get("manifestFile", "lake-manifest.json"),
                  "inherited": entry.get("inherited", False),
                  "dir": ".lake/packages/lean-ui/lean",
                  "copy": False,
                  "configFile": entry.get("configFile", "lakefile.lean"),
              })
          else:
              new_pkgs.append(entry)
      data["packages"] = new_pkgs
      mf.write_text(json.dumps(data, indent=1) + "\n")
      PY
    '';
  };

  includeDesktop = (buildDesktop || desktopOnly) && stdenv.hostPlatform.isLinux;
  layers =
    (if desktopOnly then [leanBase leanLocald] else [leanBase leanNode leanCore leanLocald])
    ++ lib.optionals includeDesktop [leanDesktop];
in
  # Node, Core, Locald and Desktop build in parallel on top of the base layer;
  # this derivation only gathers the selected layers' binaries and fixes their
  # runtime paths.
  stdenv.mkDerivation {
      pname = if desktopOnly then "orb-desktop-bins" else "orb-core";
      inherit (orbPackageJson) version;
      dontUnpack = true;
      dontConfigure = true;
      dontBuild = true;
      nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [patchelf];
      inherit (commonAttrs) buildInputs LD_LIBRARY_PATH;
      # Downstream overrides add `autoPatchelfHook` (omarchnix's orb-desktop does), which
      # rewrites DT_RUNPATH after `postFixup` and drops the dlopen()ed libraries again.
      # `runtimeDependencies` is what autoPatchelf keeps in every binary's RUNPATH.
      runtimeDependencies = lib.optionals stdenv.hostPlatform.isLinux ([
        (lib.getLib openssl)
        (lib.getLib sqlite)
      ] ++ lib.optionals (includeDesktop && vulkan-loader != null) [
        (lib.getLib vulkan-loader)
      ]);

      installPhase = ''
        runHook preInstall

        mkdir -p "$out/bin"
        for f in ${lib.concatMapStringsSep " " (l: "${l}/bin/*") layers}; do
          if [ -L "$f" ]; then
            cp -P "$f" "$out/bin/$(basename "$f")"
          else
            install -m 0755 "$f" "$out/bin/"
          fi
        done

        runHook postInstall
      '';

      # `libsqlite3` and `libcrypto` are loaded with dlopen(), not DT_NEEDED, so the
      # fixup phase's `patchelf --shrink-rpath` removes them from DT_RUNPATH when they
      # are added during install: `orb-locald` then fails every `sqlite3_open`
      # ("sqlite_open_failed", drafts and UI cache unavailable). Add them after fixup.
      postFixup = lib.optionalString stdenv.hostPlatform.isLinux ''
        for f in "$out/bin"/*; do
          if [ ! -L "$f" ] && [ -f "$f" ]; then
            patchelf --add-rpath "${lib.makeLibraryPath ([openssl sqlite] ++ lib.optionals (includeDesktop && vulkan-loader != null) [vulkan-loader])}" "$f"
          fi
        done
      '';

      # Fail the build if a binary cannot resolve the libraries it dlopen()s.
      doInstallCheck = stdenv.hostPlatform.isLinux;
      installCheckPhase = ''
        for b in ${if desktopOnly then "orb-locald" else "orb-locald orb-core"}; do
          if [ -f "$out/bin/$b" ]; then
            patchelf --print-rpath "$out/bin/$b" | grep -q "${lib.getLib sqlite}/lib" \
              || { echo "$b: sqlite missing from DT_RUNPATH" >&2; exit 1; }
          fi
        done
        ${lib.optionalString (includeDesktop && vulkan-loader != null) ''
        if [ -f "$out/bin/orb-desktop-native" ]; then
          patchelf --print-rpath "$out/bin/orb-desktop-native" | grep -q "${lib.getLib vulkan-loader}/lib" \
            || { echo "orb-desktop-native: vulkan-loader missing from DT_RUNPATH" >&2; exit 1; }
        fi
        ''}${lib.optionalString desktopOnly ''
        for forbidden in orb-core sandboxed-sh sandboxed-node; do
          if [ -e "$out/bin/$forbidden" ]; then
            echo "$forbidden: must not be present in desktopOnly output" >&2
            exit 1
          fi
        done
        test -x "$out/bin/orb-locald" || { echo "orb-locald missing from desktopOnly output" >&2; exit 1; }
        ${lib.optionalString stdenv.hostPlatform.isLinux ''
        test -x "$out/bin/orb-desktop-native" || { echo "orb-desktop-native missing from desktopOnly output" >&2; exit 1; }
        ''}
        ''}
      '';

      passthru =
        {inherit leanBase leanLocald leanDesktop;}
        // lib.optionalAttrs (!desktopOnly) {inherit leanNode leanCore;};

      meta = {
        description =
          if desktopOnly
          then "Orb desktop Lean binaries (orb-locald, orb-desktop-native, and companion tools)"
          else "Self-hosted orchestrator for AI coding agents";
        homepage = "https://orb.thomas.md";
        mainProgram = if desktopOnly then "orb-locald" else "orb-core";
        platforms = lib.platforms.linux ++ lib.platforms.darwin;
      };
    }
