"""Renders every Cashcaval app-icon file from the SVG masters in this folder.

Usage, with Python 3 and Pillow installed:

    python budget/assets/icon/src/render.py              # writes the files into this repository
    python budget/assets/icon/src/render.py --out DIR    # writes the same tree under DIR instead

A headless Chromium browser (Microsoft Edge or Google Chrome) rasterises the SVGs. The script looks
in the usual install locations; set the CHROME environment variable to the browser's executable to
pick another one. The script writes every launcher, iOS, web, favicon, notification and site icon,
so there is no need to run flutter_launcher_icons afterwards.

Masters:
    icon.svg              full icon on the midnight background
    icon-foreground.svg   the same art on transparent, sized for the adaptive icon's 16% inset
    icon-monochrome.svg   themed-icon layer (alpha only)
    notification.svg      status-bar icon (white silhouette)
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from PIL import Image

SRC = Path(__file__).resolve().parent

RENDER_SIZE = 2048
BACKGROUND = (0x1B, 0x1F, 0x3B)

ANDROID_RES = 'budget/android/app/src/main/res'
DENSITIES = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
IOS_APPICON = 'budget/ios/Runner/Assets.xcassets/AppIcon.appiconset'
IOS_APPICON_SIZES = {
    'Icon-App-20x20@1x.png': 20, 'Icon-App-20x20@2x.png': 40, 'Icon-App-20x20@3x.png': 60,
    'Icon-App-29x29@1x.png': 29, 'Icon-App-29x29@2x.png': 58, 'Icon-App-29x29@3x.png': 87,
    'Icon-App-40x40@1x.png': 40, 'Icon-App-40x40@2x.png': 80, 'Icon-App-40x40@3x.png': 120,
    'Icon-App-50x50@1x.png': 50, 'Icon-App-50x50@2x.png': 100,
    'Icon-App-57x57@1x.png': 57, 'Icon-App-57x57@2x.png': 114,
    'Icon-App-60x60@2x.png': 120, 'Icon-App-60x60@3x.png': 180,
    'Icon-App-72x72@1x.png': 72, 'Icon-App-72x72@2x.png': 144,
    'Icon-App-76x76@1x.png': 76, 'Icon-App-76x76@2x.png': 152,
    'Icon-App-83.5x83.5@2x.png': 167,
    'Icon-App-1024x1024@1x.png': 1024,
}
IOS_LAUNCH = 'budget/ios/Runner/Assets.xcassets/LaunchImage.imageset'
SITE = 'server/cashcaval-site/content/home'


def find_browser():
    """Returns the path of a Chromium-family browser, preferring the CHROME environment variable."""
    if os.environ.get('CHROME'):
        return os.environ['CHROME']
    candidates = [
        r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
        r'C:\Program Files\Microsoft\Edge\Application\msedge.exe',
        r'C:\Program Files\Google\Chrome\Application\chrome.exe',
        r'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe',
        '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
        '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
    ]
    for path in candidates:
        if os.path.exists(path):
            return path
    for name in ('google-chrome', 'chromium', 'chromium-browser', 'microsoft-edge'):
        if shutil.which(name):
            return shutil.which(name)
    sys.exit('No Chromium-family browser found; set CHROME to its executable.')


def rasterise(browser, svg, size, workdir):
    """Renders an SVG to a size x size RGBA image with a transparent page background."""
    html = workdir / f'{svg.stem}.html'
    png = workdir / f'{svg.stem}.png'
    html.write_text(
        '<!DOCTYPE html><html><head><style>html,body{margin:0;padding:0;overflow:hidden;'
        f'background:transparent}}img{{display:block;width:{size}px;height:{size}px}}</style></head>'
        f'<body><img src="{svg.as_uri()}"></body></html>', encoding='utf-8')
    if png.exists():
        png.unlink()
    subprocess.run([browser, '--headless=new', '--disable-gpu', '--hide-scrollbars',
                    '--force-device-scale-factor=1', f'--user-data-dir={workdir / "profile"}',
                    '--default-background-color=00000000', f'--window-size={size},{size}',
                    f'--screenshot={png}', html.as_uri()], check=True, capture_output=True)
    # The Windows launcher can return before the browser has written the screenshot, so wait until
    # the file exists and its size stops changing.
    deadline = time.time() + 60
    last = -1
    while time.time() < deadline:
        if png.exists():
            current = png.stat().st_size
            if current == last and current > 0:
                image = Image.open(png)
                image.load()
                if image.size != (size, size):
                    sys.exit(f'{svg.name} rendered at {image.size}, expected {size}x{size}')
                return image.convert('RGBA')
            last = current
        time.sleep(0.3)
    sys.exit(f'Timed out rendering {svg.name}')


def scaled(image, size):
    """Resizes an RGBA image with premultiplied alpha so edges keep their colour."""
    return image.convert('RGBa').resize((size, size), Image.LANCZOS).convert('RGBA')


def white_alpha(image, size):
    """Resizes the alpha channel only and returns white with that alpha."""
    alpha = image.getchannel('A').resize((size, size), Image.LANCZOS)
    # Drops the faint halo that the resampling filter leaves past the shape's edge.
    alpha = alpha.point(lambda a: 0 if a <= 2 else a)
    result = Image.new('RGBA', (size, size), (255, 255, 255, 0))
    result.putalpha(alpha)
    return result


def art(foreground, size, margin=0):
    """Crops the foreground art to a square around its visible pixels and fits it to size."""
    left, top, right, bottom = foreground.getchannel('A').getbbox()
    side = max(right - left, bottom - top)
    cx, cy = (left + right) / 2, (top + bottom) / 2
    box = (round(cx - side / 2), round(cy - side / 2), round(cx + side / 2), round(cy + side / 2))
    inner = scaled(foreground.crop(box), size - 2 * margin)
    result = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    result.alpha_composite(inner, (margin, margin))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--out', type=Path, help='root to write into (default: the repository)')
    # The masters sit in <repo>/budget/assets/icon/src.
    out = parser.parse_args().out or SRC.parents[3]

    def save(image, relative, mode='RGBA'):
        path = out / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        image.convert(mode).save(path, optimize=True)
        print(f'{relative}  {image.width}x{image.height} {mode}')

    browser = find_browser()
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        full = rasterise(browser, SRC / 'icon.svg', RENDER_SIZE, work)
        foreground = rasterise(browser, SRC / 'icon-foreground.svg', RENDER_SIZE, work)
        monochrome = rasterise(browser, SRC / 'icon-monochrome.svg', RENDER_SIZE, work)
        notification = rasterise(browser, SRC / 'notification.svg', RENDER_SIZE, work)

    # Flutter assets: the sources flutter_launcher_icons reads, and the About page's icon-small.png.
    save(scaled(full, 1024), 'budget/assets/icon/icon.png')
    save(scaled(foreground, 1024), 'budget/assets/icon/icon-foreground.png')
    save(white_alpha(monochrome, 1024), 'budget/assets/icon/icon-monochrome.png')
    save(art(foreground, 200), 'budget/assets/icon/icon-small.png')

    # Android: legacy launcher icon, adaptive foreground and monochrome (108 dp), status-bar icon (24 dp).
    for density, scale in DENSITIES.items():
        save(scaled(full, round(48 * scale)), f'{ANDROID_RES}/mipmap-{density}/ic_launcher.png')
        save(scaled(foreground, round(108 * scale)), f'{ANDROID_RES}/drawable-{density}/ic_launcher_foreground.png')
        save(white_alpha(monochrome, round(108 * scale)), f'{ANDROID_RES}/drawable-{density}/ic_launcher_monochrome.png')
        save(white_alpha(notification, round(24 * scale)), f'{ANDROID_RES}/drawable-{density}/ic_stat_cashcaval.png')

    # iOS: opaque app icons, and the launch screen's art on transparent at 1x, 2x and 3x.
    for name, size in IOS_APPICON_SIZES.items():
        save(scaled(full, size), f'{IOS_APPICON}/{name}', mode='RGB')
    launch = art(foreground, 1000, margin=10)
    for name in ('icon.png', 'icon 1.png', 'icon 2.png'):
        save(launch, f'{IOS_LAUNCH}/{name}')

    # Web: manifest icons (full icon; the art fits the maskable safe zone), the loading screen's art,
    # and favicons without the background.
    for size in (192, 512):
        save(scaled(full, size), f'budget/web/icons/Icon-{size}.png')
        save(scaled(full, size), f'budget/web/icons/Icon-maskable-{size}.png')
    save(art(foreground, 1000, margin=10), 'budget/web/icons/Icon.png')
    save(art(foreground, 32), 'budget/web/favicon.png')
    ico = out / 'budget/web/favicon.ico'
    ico.parent.mkdir(parents=True, exist_ok=True)
    art(foreground, 48).save(ico, format='ICO', sizes=[(16, 16), (32, 32), (48, 48)],
                             append_images=[art(foreground, 16), art(foreground, 32)])
    print('budget/web/favicon.ico  16, 32, 48')

    # Project site: the page icon and the favicon.
    save(scaled(full, 192), f'{SITE}/icon.png')
    save(art(foreground, 32), f'{SITE}/favicon.png')


if __name__ == '__main__':
    main()
