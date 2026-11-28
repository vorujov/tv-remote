"""Builds remote.html from remote.src.html by inlining the Reicon icons it uses.

Reicon (https://reicon.dev) — MIT licensed. vendor/reicon/icons.json holds just the
icons the page uses, taken from the reicon@1.2.5 package: {name: [meta, {"O": outline
SVG body, "F": filled SVG body}]}. To use another icon, add its entry from that package.

Usage: python3 -I tools/make_page.py vendor/reicon/icons.json web/remote.src.html <out.html>
In the template, write <!--ICONS--> where the sprite goes and reference icons as
<use href="#ri-NAME-o"/> (outline) or <use href="#ri-NAME-f"/> (filled).
"""
import json
import re
import sys

icons_path, src_path, out_path = sys.argv[1:4]
icons = json.load(open(icons_path, encoding="utf-8"))
src = open(src_path, encoding="utf-8").read()

used = sorted(set(re.findall(r"#ri-([a-z0-9-]+)-([of])\b", src)))
missing = [n for n, _ in used if n not in icons]
if missing:
    sys.exit("missing icons: " + ", ".join(missing))

symbols = []
for name, weight in used:
    inner = icons[name][1]["O" if weight == "o" else "F"]
    symbols.append(f'<symbol id="ri-{name}-{weight}" viewBox="0 0 24 24">{inner}</symbol>')

sprite = ('<!-- Icons: Reicon (reicon.dev), MIT licence -->\n'
          '<svg width="0" height="0" style="position:absolute" aria-hidden="true">'
          + "".join(symbols) + "</svg>")
out = src.replace("<!--ICONS-->", sprite)
open(out_path, "w", encoding="utf-8").write(out)
print(f"{len(used)} icons inlined -> {out_path} ({len(out)//1024} KB)")
