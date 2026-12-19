#!/usr/bin/env python3
"""Verify Orb's GLSL matches the pinned LeanUI sources and embedded SPIR-V."""

from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "lean/OrbDesktop/.lake/packages/lean-ui"


def main():
    if sys.argv[1:] != ["--check"]:
        sys.exit("Regenerate shaders in lfglabs-dev/lean-ui, then update Orb's dependency pin and shader sources.")
    subprocess.run([sys.executable, ROOT / "scripts/ensure_lean_ui.py"], check=True)
    for name in ("scene_sdf.glsl", "blur_box.comp.glsl"):
        if (ROOT / "shaders" / name).read_bytes() != (PACKAGE / "shaders" / name).read_bytes():
            sys.exit(f"shaders/{name} differs from the pinned lean-ui source")
    subprocess.run([sys.executable, PACKAGE / "scripts/gen_leanui_shaders.py", "--check"], check=True)


if __name__ == "__main__":
    main()
