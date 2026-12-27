#!/usr/bin/env python3
"""Linux starts LeanUI + WPE WebKit (`orb-desktop-wpe`) by default; pure LeanUI with --leanui.

GTK3/WebKitGTK (`orb-webkit`, `--leanui-hybrid`) was removed in WPE P4 (docs/ui/leanui-wpe.md).
"""
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = (ROOT / "nix/desktop.nix").read_text()


def main() -> None:
    assert "orb-webkit" not in PACKAGE, "GTK/WebKitGTK launcher must not be present after P4"
    assert "webkitgtk" not in PACKAGE, "webkitgtk dependency must not be present after P4"
    assert "--leanui-hybrid" not in PACKAGE, "--leanui-hybrid must be removed in P4"
    assert 'exec "$(dirname "$0")/orb-desktop-wpe" "$@"' in PACKAGE
    assert "--leanui)" in PACKAGE
    assert "--set LEANUI_WEBVIEW_EMIT_THEME 1" in PACKAGE
    assert "--self-test)" in PACKAGE, "--self-test must route to orb-desktop-native without opening Wayland"
    assert "share/pixmaps/orb.png" in PACKAGE, "desktop icon must be installed"
    print("linux desktop selection: LeanUI + WPE default, pure LeanUI explicit --leanui, --self-test headless, no GTK/WebKitGTK")


if __name__ == "__main__":
    main()
