# foxdock

Minimal vertical dock for SnowFoxOS v4, written in C against pure
Xlib. No GTK, no GLib, no toolkit — expected RSS around 5–10 MB.

## Why Imlib2

Icons in modern `.desktop` files are PNG or SVG. `libxpm` only reads
XPM; handling PNG and scaling would mean pulling in libpng +
libjpeg + custom scalers. Imlib2 already does all of that and is a
small, stable dependency (single library, no daemon, no session
bus). We deliberately avoid GTK/GLib because the whole point of
foxdock is to keep the process footprint tiny.

## Runtime contract

- Reads `~/.config/snowfox/palette.conf` (written atomically by
  `snowfox theme` / `lib/theme_engine.sh`).
- Reads `~/.config/foxdock/dock.conf` (`name;icon;exec` per line,
  optional `icon_size=NN` and `padding=NN` header keys).
  Defaults: `icon_size=32`, `padding=6`. Valid icon sizes are
  32 and 48; any other value is honoured but not tuned for.
- **Entry source is either/or, never both.** If `dock.conf` exists
  and contains at least one `name;icon;exec` line, those entries
  are the dock — no additional auto-scan happens. Only when
  `dock.conf` is missing or yields zero entries does foxdock scan
  `/usr/share/applications` with a minimal `.desktop` parser
  (Name/Icon/Exec/NoDisplay only — no GLib). This avoids
  duplicate icons and keeps the user's file authoritative.
- Sets `WM_CLASS` to `FoxDock`/`FoxDock` so the documented i3 rule
  actually matches:
  `for_window [class="FoxDock"] border none, sticky enable`.
- Registers `_NET_WM_STRUT_PARTIAL` on the left edge so i3
  reserves space automatically. This is the primary mechanism;
  no i3 `for_window` rule is required for the space reservation.
  The plan still recommends the sticky rule for cross-workspace
  visibility:
  `for_window [class="FoxDock"] border none, sticky enable`.
- Click and hover hit-testing only counts the icon tiles themselves
  (`[padding + i*(icon_size+padding), +icon_size)`); clicks in the
  padding gaps or in the empty space below the last icon do nothing.
- Hover fills the hovered entry's whole slot row edge to edge:
  full dock width and the full slot (tile plus surrounding
  padding). The first row touches the top edge, the last row runs
  down to the bottom edge; the shape mask keeps the rounded
  corners round and the border is drawn on top.
- All painting goes into an offscreen pixmap first and reaches the
  window in a single `XCopyArea`, so hover changes and reloads do
  not flicker.
- Paints a thin polybar-style accent border (`BORDER_WIDTH` = 2 px
  in `draw.c`) on the top, bottom and right edge; the left edge
  sits flush against the screen border and stays bare. At the
  rounded right corners the border follows `CORNER_RADIUS` as
  quarter arcs whose outer edge lies exactly on the shape-mask
  radius, so the mask clips nothing away. Follows the palette
  accent on live reload.

## SIGHUP contract (theme live-reload)

`snowfox theme <name>` calls `pkill -HUP -x foxdock` after the
palette has been written. foxdock treats every SIGHUP as a full
reload of `~/.config/snowfox/palette.conf`, followed by a
repaint. There is no restart, no session-bus round-trip.

Two invariants that the reload path MUST honour, because
`palette.conf` is written by an external process:

1. **Idempotent.** Sending SIGHUP N times in a row leaves the
   dock in the same state as sending it once. No accumulated
   state, no leak, no double-registration.
2. **Crash-safe.** A malformed, truncated, or half-written
   `palette.conf` must never take foxdock down. On any parse
   failure, `palette_reload()` returns non-zero and foxdock
   keeps the currently loaded palette and continues running.
   (The theme engine writes the file atomically via
   `mktemp` + `mv`, so a real half-write should never be
   observable — but the dock does not rely on that.)

If the palette file is absent at startup, foxdock initialises
with zeroed pixel values (black background) and stays alive.
It is a comfort feature, not a critical component.

## Icon themes

The `icon_theme` key of `palette.conf` selects the icon theme
(default `Papirus-Dark`). Icon lookup order: the configured
theme (`48x48`, `32x32`, `scalable` under
`/usr/share/icons/<theme>/apps`), then hicolor, then
`/usr/share/pixmaps`. Absolute icon paths in `dock.conf` or
`.desktop` files are used as-is. The value is sanitized: path
separators, `;` and control characters are rejected, and the
name is capped at 63 bytes.

Raster formats (PNG, XPM) are preferred over SVG: depending on
the imlib2 build, SVG is either not decodable at all or decodes
to garbage. If only an SVG exists, it is rasterized once via
`rsvg-convert`, `inkscape`, `convert` or `magick` (whichever is
found first) and cached under `~/.cache/foxdock/`; the cache key
includes size and mtime of the source file. Without a
rasterizer a placeholder rectangle is drawn instead; SnowFoxOS
therefore installs `librsvg2-bin`.

With `FOXDOCK_DEBUG=1` each icon logs its resolved file and the
dimensions imlib2 decoded, plus the reason for any fallback
(not found / not decodable / degenerate size / no rasterizer).

## Tooltip

Hovering an icon for 500 ms (`TOOLTIP_DELAY_MS` in `main.c`)
shows the entry name in a tooltip window to the right of the
dock (`_NET_WM_WINDOW_TYPE_TOOLTIP`, accent border). The tooltip
follows palette reloads; hiding is automatic on leave, click or
reload.

## Event loop

The main loop blocks in `poll()` on the X connection instead of
spin-polling at a fixed rate, so an idle dock produces no
recurring wakeups. The poll only carries a timeout while a
tooltip trigger is pending. Signals (SIGHUP/SIGTERM/SIGINT/
SIGUSR1) interrupt `poll()` and are handled at the top of the
loop.

## Debugging

Set `FOXDOCK_DEBUG=1` to enable per-event logging (motion,
enter/leave, tooltip internals). Without it the only output is
the startup summary, so `.xsession-errors` stays clean.

## Build

    make
    sudo make install

Requires `libx11-dev` and `libimlib2-dev`.

## Not in v4.0

Window list, tray, drag & drop. Planned for v4.1 if needed.

## Reference

The `## Runtime contract` section above is the canonical
description of foxdock's inputs and signals. `PROJECT_STRUCTURE.md`
should link to it rather than duplicate it.