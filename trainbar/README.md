# trainbar

A strip pinned to the top of one display that shows the next Metro-North trains
from your station to Grand Central, with a live map of every train on the line.

- Next 4 departures: big time, leave-by countdown, PEAK / OFF-PEAK, on-time or delay
- Backup column: trains you can only catch at a second station (they skip yours)
- Line map: every live train moving along its real-time timetable (pink = southbound, teal = northbound)
- Vulpes look: OLED black, pink + teal, scanlines, type-out text

Data is MTA's public GTFS schedule plus the GTFS-Realtime feed. No API key needed.

## Pieces

| File | What it does |
|---|---|
| `trainbar-data` | uv script. Fetches and merges schedule + live feed, prints JSON. Run it by hand to debug. |
| `trainbar.html` | The page. Hammerspoon pushes the JSON in via `window.trainbar(data)`. |
| `../hammerspoon/trainbar.lua` | Borderless always-on-top `hs.webview`, refresh every 45 s, menu bar icon. |

## Setup

Needs [Hammerspoon](https://www.hammerspoon.org) and [uv](https://docs.astral.sh/uv/).
Load it from `init.lua`:

```lua
_G.trainbar = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/trainbar.lua"))
```

Then create `~/.config/trainbar.json`:

```json
{ "from": "<stop_id>", "backup": "<stop_id>", "leave_min": 15 }
```

| Key | Default | Meaning |
|---|---|---|
| `from` | required | your station's `stop_id` (from `stops.txt` in the [static GTFS zip](https://rrgtfsfeeds.s3.amazonaws.com/gtfsmnr.zip)) |
| `backup` | none | second station for the backup column |
| `to` | `"1"` | destination (Grand Central) |
| `route` | `"1"` | line `route_id` (Hudson) |
| `count` | `4` | departures shown |
| `backup_count` | `8` | backup rows |
| `leave_min` | none | minutes from your door to the platform |
| `height` | `300` | bar height in px (set by dragging or by the menu) |
| `show` | `false` | whether the bar is up (set by Show / Hide in the menu) |

The bar goes on the screen whose name contains `DELL`; change `dell()` in
`trainbar.lua` for yours.

## Controls

- Off until you ask for it. Train icon in the menu bar: Show / Hide, height presets, refresh.
  The choice is saved as `"show"` in the config, so a Hammerspoon reload never brings the bar back.
  A hidden bar runs nothing: no window, no fetching.
- Drag the bar's bottom edge to resize (120–600 px; the edge glows pink on hover); the layout scales to fit.
  Borderless windows have no native resize edge, so the page posts the drag to Hammerspoon
  through `webkit.messageHandlers.trainbar`.
- `hs -c "trainbarToggle()"` shows or hides it from a shell
- Window snaps that call `trainbar.inset(screen, frame)` leave the strip clear
- When the bar appears or changes height, windows it would cover are moved out from under it
  (top edge down to the strip; a small one moves down whole). They go back when it hides,
  unless you moved them since.
