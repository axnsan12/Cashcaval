"""Draws HTML pages with a headless Chrome or Edge. CHROME names its executable when it isn't in the usual place."""
import os
import pathlib
import shutil
import subprocess
import tempfile

BROWSERS = [
    os.environ.get("CHROME", ""), "C:/Program Files/Google/Chrome/Application/chrome.exe",
    "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", shutil.which("google-chrome") or "",
    shutil.which("chromium") or "",
]


def draw(html, target, *options):
    """Draws a page into target, as a PDF or as a PNG, by its name."""
    browser = next(b for b in BROWSERS if b and pathlib.Path(b).exists())
    target = pathlib.Path(target).resolve()
    output = f"--print-to-pdf={target}" if target.suffix == ".pdf" else f"--screenshot={target}"
    # The browser may hold on to files of its profile for a moment after it ends.
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
        page = pathlib.Path(folder) / "page.html"
        page.write_text(f"<!DOCTYPE html><meta charset=utf-8>{html}", encoding="utf-8")
        subprocess.run([browser, "--headless", "--disable-gpu", "--hide-scrollbars", "--allow-file-access-from-files",
                        "--no-pdf-header-footer", f"--user-data-dir={folder}/profile", *options, output, page.as_uri()],
                       check=True, capture_output=True)
    if not target.exists():
        raise RuntimeError(f"The browser didn't write {target}")
