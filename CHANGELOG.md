# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.4]

Force Kill (`kill -9`) with confirmation, plus shell crash fix for kill/close.

### Added

- **Force Kill button** — each window tile's hover action pill and Quick Look
  now include a `󰚌 Force Kill` action (`Shift+X` shortcut, also documented in
  the `?` help card).
- **Force Kill confirmation modal** — centered themed popup displaying the app
  name, window title, `PID`, SIGKILL warning text, and `Cancel (Esc)` /
  `Kill (-9) (Enter)` buttons (with `Y`/`N` keys and click-outside to cancel).
- **`model.pid`** preserved on normalized windows to display the PID in the
  confirmation modal.

### Fixed

- **omarchy-shell restart on Kill / Close** — Dispatching `hl.dsp.window.kill`
  (SIGKILL) while Quickshell still held an active `ScreencopyView` session on
  that window's Wayland foreign-toplevel object caused a fatal
  `wl_display: invalid object` protocol error that exited and restarted
  `omarchy-shell`. Added `detachWindow()` which stops live capture, clears
  `captureSource` and removes the tile delegate *before* sending the kill or
  close signal through a 75 ms `terminateTimer`, ensuring only the targeted app
  terminates safely.

## [0.1.3]

Top-bar Space card interactions and rock-solid drag preview stability.

### Added

- **Bidirectional window highlight** — hovering or selecting a window tile
  highlights its matching miniature rectangle inside the top Spaces bar
  (raised above overlapping windows via `z`), and hovering a mini-window
  highlights its matching bottom tile.
- **Drag miniature windows between Spaces** — miniature window rectangles in
  the top Spaces bar can be dragged directly onto another Space card using the
  shared drag ghost and optimistic move pipeline, while single/double-click
  still previews/switches the Space.

### Fixed

- **Eliminated bottom preview flicker & icon flashes after dragging** —
  switched the bottom grid to an in-place diffed `ListModel` (`tileModel`) so
  rebuilds mutate/move existing rows instead of destroying and recreating
  `ScreencopyView` delegates.
- **Prevented preview loss on hidden/resized apps (`foot`, `spotifast`, Chromium/Electron, GTK)**:
  - `syncToplevelMap()` reuses existing Wayland handles for known addresses
    and only swaps the map when windows are added/removed (stopping capture
    rebind storms on `Hyprland.refreshToplevels()`).
  - Limited `live: true` streaming to non-minimized windows on the active
    workspace and stopped `live` immediately on `beginWindowDrag()`.
  - Bound `ScreencopyView.constraintSize` to the fixed container `boxW × boxH`
    (breaking the `sourceSize` ↔ `constraintSize` resize feedback loop).
  - Wrapped tile and Quick Look `ScreencopyView`s in `layer.enabled: true`
    items over the opaque card backing so transparent/resized buffers blend
    cleanly instead of punching holes through the overlay.
  - Added bounded self-healing recapture on `ScreencopyView.onStopped`.

## [0.1.2]

Instant open performance pass and zero-subprocess keybinds.

### Improved

- **Eliminated ~1.5 s open stall** — `DesktopMode` wallpaper `Image` now binds
  `source` only while in desktop mode with `asynchronous: true` (drops
  `root.opened = true` from 776 ms to 3 ms on 6K wallpapers).
- **Shared Space-card wallpaper cache** — fixed `320×180` `sourceSize` +
  `cache: true` + `asynchronous: true` so the wallpaper decodes once across all
  Space cards.
- **Quarter-res frosted glass** — `desktopShot` captures at `width/4 × height/4`
  with `blurMax: 24` (1/16th GPU bandwidth, identical visual blur).
- **Cached app icon lookups** — `_iconCache` avoids repeated `DesktopEntries`
  disk lookups on every rebuild.
- **Instant frame-1 tiles** — `syncToplevelMap()` populates capture sources
  synchronously before mapping while `clientsProc` reconciles in the background.
- **Zero-subprocess keybinds** — added `toggle-app` custom-event verb in
  `Service.qml` and switched recommended `F3`/`Ctrl+↑`/`Ctrl+↓` binds to
  `hl.dsp.event(...)` (~10 ms dispatch).
- **Fixed `Service.qml` startup warning** on `hotCornerDwellMs` (`dwellMs`).

## [0.1.1]

macOS Mission Control polish, GPU/capture leak fixes, and keyboard/search refinements.

### Added

- **Miniature desktop Space cards** — each Space card shows the desktop wallpaper
  behind monitor‑relative miniature window rectangles.
- **Floating drag ghost** — dragging a window dims the source tile and shows a
  floating card with app icon, label, and target space (`→ N`) under the pointer.
- **Tile app icons & hover actions** — app icon in each tile's title bar and a
  top‑right hover action pill (Quick Look, Minimize, Close).
- **Keyboard shortcuts overlay (`?`)** — full shortcut reference card.
- **Fullscreen toggle (`Shift+F`)** and Quick Look window cycling (`←`/`→`/`[`/`]`).
- **Smooth entrance motion** — `Style.duration(180)` + `Style.easeOut` scale/fade
  (respects `omarchy toggle animations`).

### Fixed

- **Quick Look capture leak** — `captureSource` and `live` are now bound only
  while Quick Look is open.
- **Live-selected tile dwell (180 ms)** — prevents Screencopy thrashing on weak
  GPUs while sweeping the pointer across tiles.
- **Search vs. shortcuts collision** — explicit search mode (`/` or `Ctrl+F` or
  clicking the search pill) with `Ctrl+Backspace`/`Ctrl+U` editing so typing
  never triggers single-key actions.
- **Async race on `{"app":"active"}` & `select`** — resolved after `hyprctl clients -j`
  completes, with `focusOrder === 0` fallback.
- **Minimized window restore** — activating a minimized tile restores it to its
  `omarchy-minimized-from-<N>` origin workspace.
- **Optimistic drag-to-space** — `applyPendingMoves()` updates tiles and space
  cards immediately on drop.
- **Upgraded Quick Look & Show Desktop** — aspect‑preserved Quick Look with
  metadata header, themed action pills, and click‑outside close; edge‑to‑edge
  Show Desktop wallpaper.
- **Service mode tracking** — merged duplicate Hyprland connections, added
  `modesStale` burst guard, and emitted default + saved layout overrides in
  `model/space_modes.sh`.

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
