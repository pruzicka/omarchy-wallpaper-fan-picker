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
INDEX_VERSION = 4

# Bounds, so a wide, deep or linked folder, or one oversized file, can't run
# the scan away. One budget covers every folder read, the themes' included:
# MAX_ENTRIES counts every directory entry looked at, media or not, and
# MAX_FILES the wallpapers kept. Pictures too big to be a wallpaper are
# skipped instead of decoded, and every decoder runs under hard limits.
MAX_DEPTH = 6
MAX_FILES = 5000
MAX_ENTRIES = 50_000
MAX_IMAGE_BYTES = 256 << 20
MAX_PIXELS = 120_000_000          # 8K is 33 megapixels
MAX_SIDE = 20_000
MAGICK_LIMITS = ["-limit", "memory", "512MiB", "-limit", "map", "1GiB", "-limit", "disk", "1GiB",
                 "-limit", "area", "160MP", "-limit", "width", "20KP", "-limit", "height", "20KP"]
# ffmpegthumbnailer has no limits of its own: cap its address space, the
# size of any file it writes, and its CPU time.
VIDEO_LIMITS = ["prlimit", "--as=%d" % (3 << 30), "--fsize=%d" % (32 << 20), "--cpu=30", "--"]


def read(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read(4096).strip()
    except OSError:
        return ""


class Budget:
    def __init__(self):
        self.files = MAX_FILES
        self.entries = MAX_ENTRIES

    def listing(self, folder):
        """Up to the remaining entry budget of folder's entries, sorted by name.
        Stops reading a listing once the budget is spent rather than taking
        and sorting all of it."""
        taken = []
        try:
            with os.scandir(folder) as it:
                for e in it:
                    if self.entries <= 0:
                        break
                    self.entries -= 1
                    if not e.name.startswith("."):
                        taken.append(e)
        except OSError:
            pass
        taken.sort(key=lambda e: e.name)
        return taken

    def keep(self, path):
        if self.files <= 0:
            return False
        self.files -= 1
        return True


def is_media(entry):
    try:
        return entry.name.lower().endswith(IMAGE_EXTS + VIDEO_EXTS) and entry.is_file()
    except OSError:
        return False


def media_in(folder, budget, recursive=False):
    """Media files in folder, sorted, within budget. Recursion follows links to
    folders, but never into one it has already been in and never deeper than
    MAX_DEPTH."""
    out = []
    visited = set()
    stack = [(folder, 0)]
    while stack and budget.files > 0 and budget.entries > 0:
        here, depth = stack.pop()
        try:
            st = os.stat(here)
        except OSError:
            continue
        if not os.path.isdir(here) or (st.st_dev, st.st_ino) in visited:
            continue
        visited.add((st.st_dev, st.st_ino))
        subdirs = []
        for e in budget.listing(here):
            if is_media(e):
                if budget.keep(e.path):
                    out.append(e.path)
            elif recursive and depth < MAX_DEPTH:
                try:
                    if e.is_dir():
                        subdirs.append(e.path)
                except OSError:
                    pass
        stack.extend((d, depth + 1) for d in reversed(subdirs))
    return out


def sources():
    """(path, group) pairs: the current theme first, then every other theme, then ~/Wallpapers and ~/Pictures/Wallpapers."""
    budget = Budget()
    theme = read(os.path.join(STATE, "theme.name"))
    found = []
    # The current theme is a copy under ~/.local/state; Omarchy's background
    # link points into that copy, so use it and skip the theme's original.
    found += [(p, theme) for p in media_in(os.path.join(STATE, "theme/backgrounds"), budget)]
    found += [(p, theme) for p in media_in(os.path.join(HOME, ".config/omarchy/backgrounds", theme), budget)]
    theme_dirs = {}
    for base in (os.path.join(os.environ.get("OMARCHY_PATH", "/usr/share/omarchy"), "themes"),
                 os.path.join(HOME, ".config/omarchy/themes")):
        for e in budget.listing(base):
            theme_dirs[e.name] = e.path  # user themes override stock ones
    for name in sorted(theme_dirs):
        if name == theme:
            continue
        found += [(p, name) for p in media_in(os.path.join(theme_dirs[name], "backgrounds"), budget)]
        found += [(p, name) for p in media_in(os.path.join(HOME, ".config/omarchy/backgrounds", name), budget)]
    for pictures in (os.path.join(HOME, "Wallpapers"), os.path.join(HOME, "Pictures/Wallpapers")):
        for p in media_in(pictures, budget, recursive=True):
            rel = os.path.relpath(p, pictures).split(os.sep)
            found.append((p, "Wallpapers/" + rel[0] if len(rel) > 1 else "Wallpapers"))
    seen, unique = set(), []
    for p, g in found:
        real = os.path.realpath(p)
        if real not in seen:
            seen.add(real)
            unique.append((p, g))
    return theme, unique


def admissible(path):
    """Width and height of a picture fit to be a wallpaper, from its header
    alone; None for anything too big, or unreadable."""
    try:
        if os.path.getsize(path) > MAX_IMAGE_BYTES:
            return None
    except OSError:
        return None
    r = subprocess.run(["timeout", "10", "magick", "identify"] + MAGICK_LIMITS + ["-ping", "-format", "%w %h\\n", path + "[0]"],
                       stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    try:
        w, h = (int(v) for v in r.stdout.split()[:2])
    except ValueError:
        return None
    if r.returncode != 0 or w <= 0 or h <= 0 or w * h > MAX_PIXELS or max(w, h) > MAX_SIDE:
        return None
    return w, h


def fits(w, h):
    return isinstance(w, int) and isinstance(h, int) and 0 < w <= MAX_SIDE and 0 < h <= MAX_SIDE and w * h <= MAX_PIXELS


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
            r = subprocess.run(nice + VIDEO_LIMITS + ["timeout", "20", "ffmpegthumbnailer", "-i", path, "-o", thumb, "-s", "720", "-q", "8"],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if r.returncode != 0 or not os.path.exists(thumb):
                try:
                    os.remove(thumb)
                except OSError:
                    pass
                return None
        source = thumb
        size = admissible(thumb)
    else:
        # Read only the header first, and skip a picture too big to be a
        # wallpaper rather than decode it: here, or later in the shell's preview.
        size = admissible(path)
    if not size:
        return None
    cmd = nice + ["timeout", "60", "magick"] + MAGICK_LIMITS + ["-define", "jpeg:size=1600x1600", source + "[0]", "-auto-orient"]
    if not video:
        cmd += ["-thumbnail", "x420", "-quality", "86", "-write", thumb]
    cmd += ["-resize", "64x64!", "-colors", "8", "-depth", "8", "-format", "%c", "histogram:info:-"]
    r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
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
    return {"t": thumb, "c": swatches, "k": k, "h": hue, "l": light, "w": size[0], "z": size[1]}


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
        # A cache hit is admitted again on the size recorded with it, so an
        # entry can't skip the checks a fresh file goes through.
        if (cached and cached.get("sig") == sig and os.path.exists(cached.get("t", ""))
                and fits(cached.get("w"), cached.get("z"))):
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
