# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0]

First working release of the Mission Control shell plugin
(`io.github.hornos.mission-control`) for Omarchy on Hyprland 0.57 (Lua config).

### Added

- **Window overview** — every mapped window as a thumbnail, grouped by the
  focused monitor's spaces, current workspace first.
- **Spaces bar** — Omarchy per‑monitor 10‑slot blocks: own spaces, guest
  workspaces, and a "new space" card; click to switch (`o.workspaces.focus`).
- **App Exposé** — filter to one app via the `{"app": …}` payload, `"active"`
  resolution, and clickable app chips.
- **Show Desktop** — a visual wallpaper mode (`{"mode":"desktop"}`), with a
  tagged special‑workspace crash‑recovery path in the service for a future true
  hide.
- **Window previews** — every tile shows its title plus an accent `(N)` tag for
  the space it lives on (`(min)` for minimized), always visible even for long
  titles.
- **All apps button** — a header pill (and the `w` key) that returns to the
  initial state: all windows across all apps/spaces.
- **Quick Look** — enlarged live preview with Focus/Close/Minimize/Float/
  Fullscreen actions.
- **Window actions** — focus, close, minimize (Omarchy dock convention),
  force‑quit (confirmed), toggle float/fullscreen, move to space, move to
  monitor.
- **Drag to space** — drop a window tile onto a space card to move it silently.
- **Search** — live fuzzy search over titles, classes, and workspace labels.
- **Entry points** — shell `summon`/`toggle`/`hide` with a validated JSON
  payload, hot corners, and a Hyprland custom‑event trackpad‑gesture bridge.
- **Frosted‑glass backdrop** — a one‑shot blurred desktop still behind the
  overlay (`ScreencopyView` + `MultiEffect`), no self‑feedback.
- **Letterboxed previews** — thumbnails preserve the real window aspect on a
  distinct canvas with a rim, so smaller windows' edges are visible.
- **Settings** — `~/.config/omarchy/mission-control.json` with validated,
  clamped defaults (scope, capture budget, live tiles, hot corners, glass).
- **Tests & docs** — 34 unit tests for the pure model/dispatch/settings layer,
  plus `spec.md` and `docs/{PLAN,PRIOR-ART,IMPLEMENTATION-NOTES}.md`.

### Known limitations

- **Workspace reorder** is intentionally absent until upstream
  `o.workspaces.reorder` (Omarchy PR #18856) lands; the plugin does not fake it
  by moving windows.
- True‑hide Show Desktop and the 1:1 macOS 3‑finger gesture profile are opt‑in
  stretch features; the safe default (4‑finger up event) ships instead.
- Requires a shell restart (`omarchy restart shell`) to recompile the
  keep‑loaded overlay after editing `Overview.qml`.
