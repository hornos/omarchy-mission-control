# Notices and attribution

This plugin is original code written for Omarchy. It follows patterns proven in
existing MIT-licensed Omarchy overview plugins and the Omarchy core shell. Where
a specific technique was adapted, the source is listed here. No GPL or
unlicensed code was copied.

## MIT-licensed prior art (ideas and patterns adapted, not vendored)

- `community.window-overview` (devmobasa, MIT) — reactive Hyprland model shape,
  workspace cells, drag/drop onto a workspace, `DragHandler` + `DropArea` with
  window address as the drag payload, and the Lua dispatch syntax
  (`hl.dsp.*` / `hl.get_window('address:0x...')`).
- `io.github.prov4.mission-control` (Josip Povreslo, MIT) — hot-corner
  `PanelWindow` + dwell `Timer` pattern, static `ScreencopyView` thumbnails with
  `constraintSize`, type-to-search fuzzy matching, and the `{workspace, filter}`
  IPC payload idea.
- Omarchy core and PR #18856 (omacom/omarchy, MIT) — plugin manifest/host
  contract (`open(payloadJson)` / `close()` / `opened`), `OverlayWindow`,
  `Border.surfaceSpec`, per-monitor 10-slot workspace blocks, and the optimistic
  move / `pendingMoves` reconciliation.
- `matheustimbo/omarchy-overview` (MIT) — custom-event gesture bridge, wallpaper
  symlink resolution, `WlrLayershell.keyboardFocus` handling during live tracking.
- Omarchy `omarchy-hyprland-window-minimize` (MIT) — the `special:minimized` +
  `omarchy-minimized-from-<workspace>` tag convention reused by the minimize and
  restore actions so the dock can bring windows back.

## Not used

- `dragosol/hyprdrive-omarchy` — GPL-3.0; consulted for concepts only, no code.
- `sehoon123/omarchy-overview` — no licence; consulted for architecture ideas
  only, no code.
