# Wallpaper Fan Picker

A wallpaper picker for [Omarchy](https://omarchy.org). Your wallpapers are paint-chip cards
fanned out like a hand along the foot of the screen. Each card shows the five main colours
of its picture, and the card in front is previewed full-screen behind the deck.

It runs inside the Omarchy shell as a plugin, takes its fonts from your theme, and sets the
wallpaper with Omarchy's own `omarchy-theme-bg-set`, so the usual transition and the theme's
background link work as before.

Inspired by [qs-wallpaperpicker](https://github.com/dhrruvsharma/qs-wallpaperpicker) by
[u/dhruvsha](https://www.reddit.com/user/dhruvsha/), a wallpaper picker for Quickshell on
Hyprland. All credit for the idea and the design goes to them.

**On a Mac?** The same deck is available as a menu bar app for macOS:
[pruzicka/wallpaper-picker](https://github.com/pruzicka/wallpaper-picker)
(`brew install pruzicka/tap/wallpaper-picker`).

![Wallpaper Fan Picker: every theme's backgrounds, sorted by colour](preview.png)

## Install

```sh
omarchy plugin add https://github.com/pruzicka/omarchy-wallpaper-fan-picker --enable
```

It needs `python3` and ImageMagick (`magick`), both on Omarchy already, and
`ffmpegthumbnailer` for video backgrounds.

To open it with **Super+Ctrl+W** instead of Omarchy's own background switcher, add this to
`~/.config/hypr/bindings.lua`:

```lua
hl.unbind("SUPER + CTRL + W")
o.bind("SUPER + CTRL + W", "Wallpaper fan picker", { panel = "pruzicka.wallpaper-fan-picker" })
```

Or open it from anywhere with:

```sh
omarchy-shell shell toggle pruzicka.wallpaper-fan-picker ''
```

## Remove

```sh
omarchy plugin remove pruzicka.wallpaper-fan-picker
```

This deletes the plugin folder. If you added the Super+Ctrl+W binding, take those lines out
of `~/.config/hypr/bindings.lua`. Omarchy's own background switcher then gets the key back.
To delete the thumbnails, colours and favourites too:

```sh
rm -rf ~/.cache/omarchy-wallpaper-fan-picker ~/.local/state/omarchy-wallpaper-fan-picker
```

## What's in the deck

- **This theme**: the current theme's backgrounds, and your own for it in
  `~/.config/omarchy/backgrounds/<theme>`.
- **All themes**: every installed theme's backgrounds, so you can borrow one from another theme.
- **Favourites**: the cards you've marked with `F`.
- Your own folders: images in `~/Wallpapers` or `~/Pictures/Wallpapers`. Each subfolder
  becomes a collection of its own.

Images (jpg, png, webp, gif, bmp) and video backgrounds both work. The first time you open
the deck it makes thumbnails and reads the colours in the background, which takes about
half a minute for Omarchy's 120 or so stock backgrounds. After that it opens instantly from
the cache in `~/.cache/omarchy-wallpaper-fan-picker`.

The scan has limits so that an odd folder or file can't run it away: your folders are read
up to 6 levels deep and 50,000 entries in all, the deck holds up to 5,000 wallpapers, and a
picture over 256 MB, 120 megapixels or 20,000 pixels a side is skipped. Thumbnails are made
with ImageMagick and ffmpegthumbnailer under fixed memory, disk and time limits.

## Keys

| | |
|---|---|
| `←` `→`, `h` `l`, scroll | browse |
| `Enter`, click the front card | set as wallpaper |
| click another card | bring it to the front |
| `F`, right-click | favourite |
| `S` | sort: name → colour → newest |
| `R` | random |
| `Tab` / `Shift+Tab` | next / previous collection |
| `Home` `End` `PgUp` `PgDn` | jump |
| `Space` | hold to peek at the wallpaper, tap to toggle |
| `Esc`, click outside | close |

Favourites, the sort order and the last collection are kept in
`~/.local/state/omarchy-wallpaper-fan-picker/state.json`.

## Files

| File | What's in it |
|---|---|
| `manifest.json` | the plugin manifest (an `overlay` plugin) |
| `Picker.qml` | the overlay: the hand, the preview, keys and state |
| `scan.py` | finds the wallpapers, makes thumbnails and colour schemes with ImageMagick, caches them |
| `i18n/` | strings (English, Czech) |
| `preview.png` | the screenshot |

After changing `Picker.qml`, run `omarchy-restart-shell`: the shell keeps a loaded overlay
cached, so saving the file isn't enough.

## Licence

[GPL-3.0](LICENSE), the same as qs-wallpaperpicker, whose design this plugin is modelled on.
