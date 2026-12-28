# /// script
# requires-python = ">=3.9"
# dependencies = ["pillow"]
#
# [[tool.uv.index]]
# url = "https://pypi.org/simple"
# default = true
# ///
"""Builds one self-contained HTML page with each screenshot above its caption.

Usage: uv run scripts/screenshot_sheet.py SPEC.json OUT.html

SPEC.json:
  {"title": "...", "lead": "...",
   "shots": [{"file": "...", "title": "...", "caption": "..."}]}

Relative "file" paths resolve against the folder of SPEC.json. The images are scaled to at most
540 px wide and embedded as JPEG, so OUT.html is a single file that can be sent or attached.
uv installs Pillow, which the script block above lists. To run the script with plain Python, install
Pillow first.
"""
import base64
import html
import io
import json
import sys
from pathlib import Path

from PIL import Image

MAX_WIDTH = 540


def embed(path: Path) -> str:
    """Returns the image at `path` as a scaled JPEG data URL."""
    image = Image.open(path).convert("RGB")
    width = min(MAX_WIDTH, image.width)
    image = image.resize((width, round(image.height * width / image.width)), Image.LANCZOS)
    buffer = io.BytesIO()
    image.save(buffer, "JPEG", quality=88)
    return "data:image/jpeg;base64," + base64.b64encode(buffer.getvalue()).decode()


def main() -> None:
    spec_path = Path(sys.argv[1])
    out = Path(sys.argv[2])
    spec = json.loads(spec_path.read_text(encoding="utf-8"))

    figures = []
    for number, shot in enumerate(spec["shots"], 1):
        title = html.escape(shot["title"])
        caption = html.escape(shot["caption"])
        source = embed(spec_path.parent / shot["file"])
        figures.append(
            f'<figure>\n  <img src="{source}" alt="{title}">\n'
            f"  <figcaption><b>{number}. {title}</b><br>{caption}</figcaption>\n</figure>"
        )

    title = html.escape(spec["title"])
    lead = html.escape(spec.get("lead", ""))
    out.write_text(
        f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<style>
  body {{ margin: 0; padding: 24px; background: #f4f4f6; color: #1d1d22;
         font: 15px/1.5 system-ui, -apple-system, "Segoe UI", sans-serif; }}
  h1 {{ font-size: 20px; margin: 0 0 4px; }}
  p.lead {{ margin: 0 0 20px; color: #55555f; }}
  main {{ display: grid; gap: 20px; align-items: start;
          grid-template-columns: repeat(auto-fill, minmax(280px, 1fr)); }}
  figure {{ margin: 0; background: #fff; border-radius: 12px; padding: 12px;
           box-shadow: 0 1px 3px rgba(0,0,0,.08); }}
  img {{ width: 100%; height: auto; border-radius: 8px; display: block; }}
  figcaption {{ margin-top: 10px; }}
</style></head><body>
<h1>{title}</h1>
<p class="lead">{lead}</p>
<main>
{chr(10).join(figures)}
</main>
</body></html>
""",
        encoding="utf-8",
    )
    print(f"{out} ({out.stat().st_size // 1024} KB, {len(figures)} screenshots)")


if __name__ == "__main__":
    main()
