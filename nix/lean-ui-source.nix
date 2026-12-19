# Both the desktop client and WPE host compile the same protocol headers.
{lib, fetchFromGitHub}: let
  desktopLakeManifest = lib.importJSON ../lean/OrbDesktop/lake-manifest.json;
  leanUiPkg =
    lib.findFirst
    (p: p.name == "«lean-ui»" || p.name == "lean-ui")
    (throw "lean-ui entry missing from lean/OrbDesktop/lake-manifest.json")
    desktopLakeManifest.packages;
in
  fetchFromGitHub {
    owner = "lfglabs-dev";
    repo = "lean-ui";
    inherit (leanUiPkg) rev;
    hash = "sha256-LzouAL6iWbLw3zVVeWAnEvtG5RgbC4n5RxISk/3Hlrg=";
  }
