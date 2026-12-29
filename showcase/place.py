# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow"]
#
# [[tool.uv.index]]
# url = "https://pypi.org/simple"
# default = true
# ///
"""Copies the output of record.py and graphics.py to where the site and the stores read it.

    uv run showcase/place.py <output folder>

The site gets the files that its pages name. The stores get the pictures in STORE, in that order.
"""
import pathlib
import re
import shutil
import sys

from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parent.parent
SITE = ROOT / "server" / "cashcaval-site" / "content" / "home"
IMAGES = ROOT / "fastlane" / "metadata" / "android" / "en-US" / "images"
ICON = ROOT / "budget" / "assets" / "icon" / "icon.png"
# Google Play takes eight pictures of a phone at most.
STORE = ["home", "transactions", "bank-transactions", "review", "statement", "budget", "currency", "refunds"]


def main():
    output = pathlib.Path(sys.argv[1])
    pages = [page.read_text(encoding="utf-8") for page in SITE.rglob("*.html")]
    named = sorted({name for page in pages for name in re.findall(r"media/([\w-]+\.web[mp])", page)})
    (SITE / "media").mkdir(exist_ok=True)
    for name in named:
        target, picture = SITE / "media" / name, output / f"{pathlib.Path(name).stem}.png"
        if picture.exists():
            Image.open(picture).convert("RGB").resize((720, 1280), Image.LANCZOS).save(target, quality=82, method=6)
        else:
            shutil.copyfile(output / name, target)
    for file in (SITE / "media").iterdir():
        if file.name not in named:
            print(f"No page names {file.name}")
    screenshots = IMAGES / "phoneScreenshots"
    screenshots.mkdir(parents=True, exist_ok=True)
    for file in screenshots.glob("*.png"):
        file.unlink()
    for i, name in enumerate(STORE, 1):
        shutil.copyfile(output / f"{name}.png", screenshots / f"{i}_{name}.png")
    shutil.copyfile(output / "featureGraphic.png", IMAGES / "featureGraphic.png")
    Image.open(ICON).convert("RGBA").resize((512, 512), Image.LANCZOS).save(IMAGES / "icon.png", optimize=True)


if __name__ == "__main__":
    main()
