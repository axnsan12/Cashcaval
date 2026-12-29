# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow"]
#
# [[tool.uv.index]]
# url = "https://pypi.org/simple"
# default = true
# ///
"""Draws the pictures that combine several screens, from the output of record.py.

    uv run showcase/graphics.py <output folder> <picture of the web app>

Writes featureGraphic.png (1024 x 500, for the stores) and web-app.webp (the web app and a phone, for the site).
"""
import pathlib
import sys
import tempfile

from PIL import Image

from browser import draw

ROOT = pathlib.Path(__file__).resolve().parent.parent
FONTS = ROOT / "budget" / "assets" / "fonts"
ICON = ROOT / "budget" / "assets" / "icon" / "src" / "icon.svg"
STYLE = f"""
@font-face {{ font-family: Nunito; src: url("{(FONTS / 'NunitoSans-Regular.ttf').as_uri()}"); }}
@font-face {{ font-family: Nunito; font-weight: 800; src: url("{(FONTS / 'NunitoSans-ExtraBold.ttf').as_uri()}"); }}
* {{ box-sizing: border-box; margin: 0; }}
html, body {{ height: 100%; }}
body {{ font-family: Nunito, sans-serif; overflow: hidden; }}
.phone {{ position: absolute; border-radius: 26px; border: 7px solid #0d1022; box-shadow: 0 18px 50px rgb(0 0 0 / .45); }}
"""


def render(body, width, height, target):
    with tempfile.TemporaryDirectory() as folder:
        picture = pathlib.Path(folder) / "page.png"
        draw(f"<style>{STYLE}</style>{body}", picture, f"--window-size={width},{height}")
        Image.open(picture).convert("RGB").save(target, **({"quality": 84} if str(target).endswith("webp") else {"optimize": True}))


def main():
    folder, web = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve()
    shot = lambda name: (folder / f"{name}.png").as_uri()
    render(f"""
      <style>body {{ background: radial-gradient(circle at 78% 40%, #3a4390, #1b1f3b 62%); color: #fff; }}</style>
      <img src="{ICON.as_uri()}" style="position:absolute;left:64px;top:92px;width:112px;border-radius:26px">
      <h1 style="position:absolute;left:64px;top:222px;font-size:64px;font-weight:800;letter-spacing:-1px">Cashcaval</h1>
      <p style="position:absolute;left:66px;top:312px;width:340px;font-size:27px;line-height:1.3;color:#cfd4ff">
        Expense tracking<br>without headaches</p>
      <img class="phone" src="{shot('statement')}" style="width:262px;left:716px;top:58px;transform:rotate(5deg)">
      <img class="phone" src="{shot('home')}" style="width:262px;left:512px;top:24px;transform:rotate(-4deg)">
      """, 1024, 500, folder / "featureGraphic.png")
    render(f"""
      <style>body {{ background: linear-gradient(160deg, #e8eafb, #c9cff7); }}</style>
      <img src="{web.as_uri()}" style="position:absolute;left:36px;top:150px;width:980px;border-radius:16px;
        box-shadow:0 18px 50px rgb(27 31 59 / .3)">
      <img class="phone" src="{shot('home')}" style="width:350px;left:310px;top:560px;border-radius:34px">
      """, 720, 1280, folder / "web-app.webp")


if __name__ == "__main__":
    main()
