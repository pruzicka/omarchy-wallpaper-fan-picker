#!/usr/bin/env python3
"""Find every wallpaper the deck can show and describe each one as a JSON line.

The first line is {"meta": {...}}. Each later line is one wallpaper:
  p  path              t  thumbnail (jpg in the cache)
  g  group (theme name, or Wallpapers/<subfolder>)
  c  five swatches, most common first (hex)
  k  card scheme: primary, secondary, tertiary, surface, on-surface (hex)
  h  hue of the seed colour (0-360, -1 for greys)   l  its lightness (0-1)
  m  modification time (epoch seconds)             v  1 for a video

Wallpapers already in the cache come out at once; the rest follow as their
thumbnails and colours are made, a few at a time, at low priority.
"""

import colorsys
import concurrent.futures
import hashlib
import json
import os
import re
import subprocess
import sys

HOME = os.path.expanduser("~")
CACHE = os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.join(HOME, ".cache"), "omarchy-wallpaper-fan-picker")
INDEX = os.path.join(CACHE, "index.json")
STATE = os.path.join(HOME, ".local/state/omarchy/current")
IMAGE_EXTS = (".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp")
VIDEO_EXTS = (".mp4", ".m4v", ".mov", ".webm", ".mkv", ".avi")
INDEX_VERSION = 3


def read(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return ""


def media_in(folder, recursive=False):
    out = []
    if not os.path.isdir(folder):
        return out
    if recursive:
        for root, dirs, files in os.walk(folder, followlinks=True):
            dirs[:] = sorted(d for d in dirs if not d.startswith("."))
            out += [os.path.join(root, f) for f in sorted(files)]
    else:
        out = [os.path.join(folder, f) for f in sorted(os.listdir(folder))]
    return [p for p in out if p.lower().endswith(IMAGE_EXTS + VIDEO_EXTS) and os.path.isfile(p)]


def sources():
    """(path, group) pairs: the current theme first, then every other theme, then ~/Wallpapers and ~/Pictures/Wallpapers."""
    theme = read(os.path.join(STATE, "theme.name"))
    found = []
    # The current theme is a copy under ~/.local/state; Omarchy's background
    # link points into that copy, so use it and skip the theme's original.
    found += [(p, theme) for p in media_in(os.path.join(STATE, "theme/backgrounds"))]
    found += [(p, theme) for p in media_in(os.path.join(HOME, ".config/omarchy/backgrounds", theme))]
    theme_dirs = {}
    for base in (os.path.join(os.environ.get("OMARCHY_PATH", "/usr/share/omarchy"), "themes"),
                 os.path.join(HOME, ".config/omarchy/themes")):
        if os.path.isdir(base):
            for name in sorted(os.listdir(base)):
                theme_dirs[name] = os.path.join(base, name)  # user themes override stock ones
    for name in sorted(theme_dirs):
        if name == theme:
            continue
        found += [(p, name) for p in media_in(os.path.join(theme_dirs[name], "backgrounds"))]
        found += [(p, name) for p in media_in(os.path.join(HOME, ".config/omarchy/backgrounds", name))]
    for pictures in (os.path.join(HOME, "Wallpapers"), os.path.join(HOME, "Pictures/Wallpapers")):
        for p in media_in(pictures, recursive=True):
            rel = os.path.relpath(p, pictures).split(os.sep)
            found.append((p, "Wallpapers/" + rel[0] if len(rel) > 1 else "Wallpapers"))
    seen, unique = set(), []
    for p, g in found:
        real = os.path.realpath(p)
        if real not in seen:
            seen.add(real)
            unique.append((p, g))
    return theme, unique


HIST = re.compile(r"^\s*(\d+):\s*\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)")


def hexc(rgb):
    return "#%02x%02x%02x" % tuple(max(0, min(255, round(v * 255))) for v in rgb)


def tone(h, s, l):
    return hexc(colorsys.hls_to_rgb(h % 1.0, l, s))


def scheme(colours):
    """Pick a seed (common and colourful) and build a small tonal scheme from it."""
    best, seed = -1, colours[0][1]
    for count, rgb in colours:
        h, l, s = colorsys.rgb_to_hls(*rgb)
        chroma = max(rgb) - min(rgb)
        score = count * (0.03 + chroma) * (1.0 - abs(l - 0.5))
        if score > best:
            best, seed = score, rgb
    h, l, s = colorsys.rgb_to_hls(*seed)
    grey = max(seed) - min(seed) < 0.06
    sat = 0.08 if grey else max(0.35, min(0.75, s))
    k = [
        tone(h, sat, 0.72),               # primary
        tone(h, sat * 0.45, 0.68),        # secondary
        tone(h + 1 / 6, sat * 0.8, 0.70), # tertiary
        tone(h, sat * 0.35, 0.11),        # surface
        tone(h, sat * 0.25, 0.90),        # on surface
    ]
    return k, (-1 if grey else round(h * 360, 1)), round(l, 3)


def analyse(path, video, key):
    thumb = os.path.join(CACHE, key + ".jpg")
    source = path
    nice = ["nice", "-n", "15", "ionice", "-c", "3"]
    if video:
        if not os.path.exists(thumb):
            r = subprocess.run(nice + ["timeout", "20", "ffmpegthumbnailer", "-i", path, "-o", thumb, "-s", "720", "-q", "8"],
                               capture_output=True)
            if r.returncode != 0 or not os.path.exists(thumb):
                return None
        source = thumb
    cmd = nice + ["timeout", "60", "magick", source + "[0]", "-auto-orient"]
    if not video:
        cmd += ["-thumbnail", "x420", "-quality", "86", "-write", thumb]
    cmd += ["-resize", "64x64!", "-colors", "8", "-depth", "8", "-format", "%c", "histogram:info:-"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    colours = []
    for line in r.stdout.splitlines():
        m = HIST.match(line)
        if m:
            colours.append((int(m.group(1)), tuple(float(m.group(i)) / 255 for i in (2, 3, 4))))
    if not colours or not os.path.exists(thumb):
        return None
    colours.sort(key=lambda c: -c[0])
    k, hue, light = scheme(colours)
    swatches = [hexc(rgb) for _, rgb in colours[:5]]
    while len(swatches) < 5:
        swatches.append(swatches[-1])
    return {"t": thumb, "c": swatches, "k": k, "h": hue, "l": light}


def main():
    os.makedirs(CACHE, exist_ok=True)
    theme, found = sources()
    try:
        with open(INDEX, encoding="utf-8") as f:
            index = json.load(f)
        if index.get("version") != INDEX_VERSION:
            index = {}
    except (OSError, ValueError):
        index = {}
    entries = index.get("entries", {})

    current = os.path.realpath(os.path.join(STATE, "background"))
    out = sys.stdout
    out.write(json.dumps({"meta": {"theme": theme, "current": current, "total": len(found)}}) + "\n")
    out.flush()

    fresh, todo = {}, []
    for path, group in found:
        try:
            st = os.stat(path)
        except OSError:
            continue
        sig = "%d:%d" % (st.st_size, int(st.st_mtime))
        video = path.lower().endswith(VIDEO_EXTS)
        base = {"p": path, "g": group, "m": int(st.st_mtime), "v": 1 if video else 0}
        cached = entries.get(path)
        if cached and cached.get("sig") == sig and os.path.exists(cached.get("t", "")):
            fresh[path] = cached
            out.write(json.dumps({**base, **{k: cached[k] for k in "tckhl"}}) + "\n")
        else:
            key = hashlib.md5((path + "\t" + sig).encode("utf-8", "surrogateescape")).hexdigest()
            todo.append((base, sig, video, key))
    out.flush()

    def save():
        tmp = "%s.%d.tmp" % (INDEX, os.getpid())
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({"version": INDEX_VERSION, "entries": fresh}, f)
        os.replace(tmp, INDEX)

    if todo:
        workers = max(1, min(4, (os.cpu_count() or 2) // 2))
        with concurrent.futures.ThreadPoolExecutor(workers) as pool:
            jobs = {pool.submit(analyse, b["p"], v, key): (b, sig) for b, sig, v, key in todo}
            for n, job in enumerate(concurrent.futures.as_completed(jobs), 1):
                b, sig = jobs[job]
                try:
                    info = job.result()
                except Exception:  # a broken file must not stop the rest
                    info = None
                if not info:
                    continue
                fresh[b["p"]] = {"sig": sig, **info}
                out.write(json.dumps({**b, **info}) + "\n")
                out.flush()
                if n % 20 == 0:
                    save()
    save()

    # Drop thumbnails nothing points at any more.
    keep = {os.path.basename(e["t"]) for e in fresh.values()}
    for name in os.listdir(CACHE):
        if name.endswith(".jpg") and name not in keep:
            try:
                os.remove(os.path.join(CACHE, name))
            except OSError:
                pass


if __name__ == "__main__":
    try:
        main()
    except BrokenPipeError:
        pass
