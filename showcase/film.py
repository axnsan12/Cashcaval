"""Cuts the films of device.py into the animations of the site and the stores: gives them their right speed, draws the
taps, trims, and encodes.

A still picture, `<name>.webp`, comes with each animation. It is the poster that shows before the animation loads.
"""
import json
import pathlib
import re
import subprocess

import imageio_ffmpeg
from PIL import Image, ImageDraw

FFMPEG = imageio_ffmpeg.get_ffmpeg_exe()
RATE = 60
# Leaves out the pictures that show nothing new, so that a browser draws only what moves. A picture stays when one of its
# blocks of 8 by 8 pixels differs by more than 2 levels, or when a hundredth of the blocks differ by more than 1. A still
# stretch keeps four pictures a second, so that an animation keeps its length.
ONLY_NEW = "mpdecimate=max=15:hi=128:lo=64:frac=0.01"
SCALE = 720 / 1080
CLOCK = (16, 4, 130, 44)


def ffmpeg(*args):
    run = subprocess.run([FFMPEG, "-hide_banner", "-loglevel", "error", "-y", *map(str, args)], capture_output=True)
    if run.returncode:
        raise RuntimeError(run.stderr.decode("utf-8", "replace"))
    return run.stdout


def pictures(film, filters, width, height, *options):
    """Returns the frames of a film as grey pictures of a small size, one byte per pixel."""
    raw = ffmpeg(*options, "-i", film, "-vf", f"{filters},scale={width}:{height},format=gray", "-f", "rawvideo", "-")
    size = width * height
    return [raw[i:i + size] for i in range(0, len(raw) - size + 1, size)]


def changed(a, b, by):
    """Counts the pixels that differ."""
    return 0 if a == b else sum(abs(x - y) > by for x, y in zip(a, b))


def screen(info):
    width, height, left, top = info["screen"]
    return f"crop={width}:{height}:{left}:{top}"


def marker_time(film, info):
    """Returns when the clock changes to 9:41, in seconds from the start of the film as it was recorded."""
    left, top, right, bottom = CLOCK
    width, height = right - left, bottom - top
    frames = pictures(film, f"fps={RATE},{screen(info)},crop={width}:{height}:{left}:{top}", width, height, "-t", 4)
    # The first frames of a recording are poor, so this looks back from the clock as it stays.
    before = [i for i, frame in enumerate(frames) if changed(frame, frames[-1], 60) > 8]
    if not before:
        raise ValueError(f"{film}: the clock never changes")
    return (before[-1] + 1) / RATE


def duration(film):
    report = subprocess.run([FFMPEG, "-hide_banner", "-i", str(film)], capture_output=True).stderr.decode("utf-8", "replace")
    hours, minutes, seconds = re.search(r"Duration: (\d+):(\d+):([\d.]+)", report).groups()
    return int(hours) * 3600 + int(minutes) * 60 + float(seconds)


def still_parts(frames, rate):
    """Returns the stretches in which nothing moves, as numbers of frames. A frame belongs to one as long as it looks
    like the first one. A blinking cursor changes a few of the small pixels, and doesn't count."""
    parts, first = [], 0
    for i in range(1, len(frames) + 1):
        if i == len(frames) or changed(frames[i], frames[first], 8) > 16:
            if i - first > 0.15 * rate:
                parts.append((first, i))
            first = i
    return parts


def answer_time(film, steps, start, end):
    """Returns when the answer to a wait shows: at the first big change of the picture."""
    rate = 30
    frames = pictures(film, f"{steps},fps={rate},trim=start={start:.3f}:end={end:.3f},setpts=PTS-STARTPTS", 90, 160)
    changes = (i for i, frame in enumerate(frames) if changed(frame, frames[0], 20) > len(frame) * 0.1)
    return start + next(changes, len(frames)) / rate


def kept_parts(count, still, rate, taps, readings, hold, tail):
    """Returns the parts of a film to keep, in seconds from its start. A stretch in which nothing moves is cut down to
    `hold` seconds, unless somebody taps then or needs the time to read, or it is in the last `tail` seconds."""
    drop = [False] * count
    for a, b in still:
        for i in range(a + round(hold * rate), b):
            at = i / rate
            drop[i] = not (any(t - 0.25 <= at <= t + 0.35 for t in taps) or any(a <= at <= b for a, b in readings)
                           or i > count - tail * rate)
    parts = []
    for i in range(count):
        if drop[i]:
            continue
        if parts and parts[-1][1] == i:
            parts[-1][1] = i + 1
        else:
            parts.append([i, i + 1])
    return [(a / rate, b / rate) for a, b in parts]


def between(parts):
    return "+".join(f"between(t,{a:.4f},{b - 0.001:.4f})" for a, b in parts) or "0"


def dot(folder):
    """Draws the round mark of a finger."""
    size, scale = 76, 4
    picture = Image.new("RGBA", (size * scale, size * scale), (0, 0, 0, 0))
    ImageDraw.Draw(picture).ellipse((6 * scale, 6 * scale, (size - 6) * scale, (size - 6) * scale), fill=(27, 31, 59, 90),
                                    outline=(255, 255, 255, 235), width=4 * scale)
    file = folder / "dot.png"
    picture.resize((size, size), Image.LANCZOS).save(file)
    return file, size


def cut(film, target, still=None, quality=36, width=540, hold=0.4):
    """Writes target.webm and target.webp. `still` is the second that the picture shows, the last one by default. A film
    that goes on in <film>-2.webm and so on is joined."""
    film, target = pathlib.Path(film), pathlib.Path(target)
    films = [film, *sorted(film.parent.glob(f"{film.stem}-[0-9].webm"))]
    if len(films) == 1:
        cut_one(film, target.with_suffix(".webm"), quality, width, hold)
    else:
        parts = [film.parent / f"{part.stem}-cut.webm" for part in films]
        for part, result in zip(films, parts):
            cut_one(part, result, quality, width, hold)
        joined = film.parent / "parts.txt"
        joined.write_text("".join(f"file '{part.name}'\n" for part in parts), encoding="utf-8")
        ffmpeg("-f", "concat", "-i", joined, "-c", "copy", target.with_suffix(".webm"))
        for file in [joined, *parts]:
            file.unlink()
    length = duration(target.with_suffix(".webm"))
    at = length - 0.2 if still is None else still
    ffmpeg("-ss", f"{at:.2f}", "-i", target.with_suffix(".webm"), "-frames:v", 1, "-c:v", "libwebp", "-quality", 82, target.with_suffix(".webp"))
    return length


def cut_one(film, target, quality, width, hold):
    info = json.loads(film.with_suffix(".json").read_text(encoding="utf-8"))
    start, length = info["start"], info["length"]
    # What the film shows of the steps, at the right speed.
    first = marker_time(film, info) + start * info["slow"]
    steps = (f"{screen(info)},trim=start={first:.3f}:duration={length * info['slow']:.3f},"
             f"setpts=(PTS-STARTPTS)/{info['slow']}")
    # Slower stretches, and stretches to leave out.
    slower, skipped = info.get("slower", []), []
    for opened, shown, answered in info["waits"]:
        slower.append((opened, shown, info["slow"]))
        skipped.append((shown - start, answer_time(film, steps, shown - start, answered - start)))
    slower = [(a - start, b - start, factor - 1) for a, b, factor in slower]
    changes = slower + [(a, b, -1) for a, b in skipped]

    def moment(at):
        """Returns when something shows that was recorded at a time."""
        return at - start + sum(factor * min(max(at - start - a, 0), b - a) for a, b, factor in changes)

    if changes:
        moved = "+".join(f"({factor})*clip(T-{a:.4f},0,{b - a:.4f})" for a, b, factor in changes)
        # The recorder writes no picture while nothing moves. The steady rate keeps the last one from being left out.
        steps += f",fps={RATE * info['slow']},select='not({between(skipped)})',setpts='(T+{moved})/TB'"
    taps = [(moment(at), *rest) for at, *rest in info["taps"]]
    rate = 30
    frames = pictures(film, f"{steps},fps={rate}", 90, 160)
    quiet = still_parts(frames, rate)
    parts = kept_parts(len(frames), quiet, rate, [t[0] for t in taps],
                       [(moment(a), moment(b)) for a, b in info["readings"]], hold, 1.4 if info["last"] else 0)
    # Shows one frame for as long as nothing moves, so that a cursor doesn't blink at the wrong speed.
    frozen = between([((a + 1) / rate, b / rate) for a, b in quiet])
    chain, last = [f"[0:v]{steps},select='not({frozen})',fps={RATE},tpad=stop_mode=clone:stop_duration=4,"
                   f"trim=duration={len(frames) / rate:.3f}[v0]"], "v0"
    mark, size = dot(film.parent)
    # The mark comes a moment before the touch, so that a viewer sees where it lands.
    for i, (at, x, y, kind, *more) in enumerate(taps):
        left, top, shown = f"{x * SCALE - size / 2:.1f}", f"{y * SCALE - size / 2:.1f}", 0.15
        if kind == "swipe":
            to_x, to_y, seconds = more
            shown = seconds + 0.06
            # The same movement as device.eased.
            part = f"(st(0,clip((t-{at:.3f})/{seconds:.3f},0,1))*0+ld(0)*(2-ld(0)))"
            left = f"{left}+({(to_x - x) * SCALE:.1f})*{part}"
            top = f"{top}+({(to_y - y) * SCALE:.1f})*{part}"
        chain.append(f"[{last}][1:v]overlay=x='{left}':y='{top}':enable='between(t,{at - 0.15:.3f},{at + shown:.3f})'[v{i + 1}]")
        last = f"v{i + 1}"
    chain.append(f"[{last}]select='{between(parts)}',setpts=N/{RATE}/TB,fps={RATE},scale={width}:-2:flags=lanczos,"
                 f"format=yuv420p,{ONLY_NEW}[out]")
    ffmpeg("-i", film, "-i", mark, "-filter_complex", ";".join(chain), "-map", "[out]", "-fps_mode", "vfr", "-an",
           "-c:v", "libvpx-vp9", "-crf", quality, "-b:v", 0, "-row-mt", 1, "-g", 240, target)


def smoothness(film):
    """Returns how long a picture stays while something moves, in ms: the usual time, and the one that a tenth of them
    exceed. 17 is a new picture in every frame. Longer than 0.15 seconds counts as standing still."""
    frames = pictures(film, f"fps={RATE}", 270, 480)
    new = [i for i in range(1, len(frames)) if changed(frames[i][::5], frames[i - 1][::5], 5) > 6]
    gaps = sorted(gap for gap in (b - a for a, b in zip(new, new[1:])) if gap <= 0.15 * RATE) or [0]
    return [round(gaps[int(part * len(gaps))] * 1000 / RATE) for part in (0.5, 0.9)]


def jumps(film):
    """Returns the seconds at which a big part of the picture changes at once, with nothing moving just before or after:
    there the recorder missed an animation."""
    rate = 30
    frames = pictures(film, f"fps={rate}", 90, 160)
    changes = [changed(a, b, 8) for a, b in zip(frames, frames[1:])]
    return [round((i + 1) / rate, 1) for i, count in enumerate(changes)
            if count > 1500 and sum(near > 100 for near in changes[max(0, i - 3):i] + changes[i + 1:i + 4]) <= 1]


def camera(picture, target, slow):
    """Films a picture the way a hand holds a camera over it: a minute that repeats without a seam. The emulator plays it
    as what its camera sees. The hand moves `slow` times slower, like everything else in a film."""
    seconds = 20 * slow

    def sway(size, *waves):
        # Whole numbers of waves, so that the end meets the start.
        return "+".join(f"{size * share}*sin(2*PI*{count}*t/{seconds}+{phase})" for share, count, phase in waves)
    turn = sway(0.012, (0.7, 5, 0), (0.3, 13, 1))
    left = sway(26, (0.7, 4, 0.5), (0.3, 11, 2))
    top = sway(22, (0.6, 5, 2), (0.4, 9, 0.3))
    ffmpeg("-loop", 1, "-framerate", 24, "-t", seconds, "-i", picture, "-vf",
           f"rotate='{turn}':bilinear=1,crop=1010:1360:'(iw-ow)/2+{left}':'(ih-oh)/2+{top}',vignette=PI/6,noise=alls=3:allf=t,"
           # The emulator's camera shows only this part of a video, whatever its size.
           "pad=1700:2280:0:490,format=yuv420p", "-c:v", "libx264", "-crf", 18, "-preset", "veryfast", target)


def gif(webm, target, width=320, rate=25):
    """Writes the animation as a GIF, for forms that take no video."""
    ffmpeg("-i", webm, "-vf", f"fps={rate},scale={width}:-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=128[p];[b][p]paletteuse=dither=bayer:bayer_scale=4",
           "-loop", 0, target)


def mp4(webm, target):
    """Writes the film as MP4, which every video site takes."""
    ffmpeg("-i", webm, "-vf", f"fps={RATE}", "-c:v", "libx264", "-crf", 20, "-preset", "slow", "-movflags", "+faststart",
           target)
