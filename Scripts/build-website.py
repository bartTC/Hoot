"""Build the static Hoot website for a stable GitHub release."""

import argparse
import re
import shutil
from pathlib import Path

SITE = Path(__file__).resolve().parents[1] / "Website"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if not re.fullmatch(r"v?[0-9]+\.[0-9]+\.[0-9]+", args.tag):
        parser.error(f"Unexpected stable release tag: {args.tag!r}")

    html = (SITE / "index.html").read_text(encoding="utf-8")
    html = html.replace("{{TAG}}", args.tag)
    html = html.replace("{{VERSION}}", args.tag.removeprefix("v"))

    shutil.copytree(SITE / "assets", args.output / "assets", dirs_exist_ok=True)
    (args.output / "index.html").write_text(html, encoding="utf-8")
