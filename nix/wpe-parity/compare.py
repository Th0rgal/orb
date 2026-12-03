#!/usr/bin/env python3
"""Compare the GTK shell's capture with --leanui-wpe's (docs/ui/leanui-wpe.md, P3 parity).

Usage: compare.py gtk.png wpe.png out_dir sidebar_px titlebar_px
Writes out_dir/parity.json (per-region share of differing pixels and mean channel delta) and
out_dir/diff.png (differing pixels in red over a dimmed GTK capture). Fails only when a capture
is blank or the two differ in size: the deltas themselves are measurements, not a gate yet.
"""
import json, sys
from PIL import Image, ImageChops

gtk_path, wpe_path, out, sb, tb = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
gtk, wpe = Image.open(gtk_path).convert("RGB"), Image.open(wpe_path).convert("RGB")
if gtk.size != wpe.size:
    sys.exit(f"capture sizes differ: gtk {gtk.size}, wpe {wpe.size}")
w, h = gtk.size
regions = {"window": (0, 0, w, h), "sidebar": (0, 0, sb, h), "titlebar": (sb, 0, w, tb), "page": (sb, tb, w, h)}
for name, im in (("gtk", gtk), ("wpe", wpe)):
    for rname, box in regions.items():
        if box[2] <= box[0] or box[3] <= box[1]:
            continue
        colors = im.crop(box).getcolors(maxcolors=1 << 16)
        if colors is not None and len(colors) < 16:
            sys.exit(f"{name} {rname} looks blank ({len(colors)} colours)")
diff = ImageChops.difference(gtk, wpe)
report = {"size": [w, h]}
for name, box in regions.items():
    d = diff.crop(box)
    px = list(d.getdata())
    n = max(1, len(px))
    report[name] = {
        "box": list(box),
        "differing": round(sum(1 for p in px if max(p) > 8) / n, 4),
        "mean_delta": round(sum(sum(p) for p in px) / (3 * n), 2),
    }
mask = diff.convert("L").point(lambda v: 255 if v > 8 else 0)
overlay = Image.blend(gtk, Image.new("RGB", gtk.size, (0, 0, 0)), 0.6)
overlay.paste(Image.new("RGB", gtk.size, (255, 0, 0)), mask=mask)
overlay.save(f"{out}/diff.png")
json.dump(report, open(f"{out}/parity.json", "w"), indent=2)
print(json.dumps(report))
