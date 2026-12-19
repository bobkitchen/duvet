#!/usr/bin/env python3
"""Build the blind listening page (out/index.html) from out/manifest.json.

render.py calls this for you. Run it by hand only to rebuild the page:
    python3 make_page.py out/
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

TEMPLATE = Path(__file__).resolve().parent / "page_template.html"
MARKER = "/*__MANIFEST__*/null"


def write_page(out: Path, manifest: dict) -> Path:
    html = TEMPLATE.read_text(encoding="utf-8")
    if MARKER not in html:
        raise RuntimeError("page_template.html is missing the manifest marker")
    # Only what the page needs; "</" is escaped so the JSON cannot close the <script> tag.
    page_data = {k: manifest[k] for k in ("run_id", "created", "settings", "engine_titles", "clips")}
    blob = json.dumps(page_data).replace("</", "<\\/")
    page = out / "index.html"
    page.write_text(html.replace(MARKER, blob), encoding="utf-8")
    return page


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: python3 make_page.py out/")
    out_dir = Path(sys.argv[1])
    data = json.loads((out_dir / "manifest.json").read_text())
    print(write_page(out_dir, data))
