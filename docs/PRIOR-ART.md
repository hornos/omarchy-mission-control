# Prior art, Omarchy PRs, and what can be reused

Research date: 2026-12-11. The Omarchy plugin ecosystem already has a large number of overview/exposé projects, including at least five named "Mission Control." The goal of this document is to avoid rebuilding solved parts, respect licences, and identify the real gap.

## 1. The projects that matter

| Project | Licence | State on this machine | What it is | Reuse verdict |
| --- | --- | --- | --- | --- |
| [`community.window-overview`](https://github.com/devmobasa/omarchy-window-overview) (`devmobasa`) | MIT | Installed, disabled | Flat exposé across every workspace: live thumbnails, workspace cells, drag/drop, keyboard, no subprocess. | **Reuse the model and drag/drop patterns.** Best existing reference for reactive Hyprland models and Lua dispatcher syntax. |
| [`prov4/omarchy-mission-control`](https://github.com/prov4/omarchy-mission-control) | MIT | Installed, disabled | Overlay + hot-corner service, live/static window thumbnails, fuzzy search, click-to-focus, IPC payloads for workspace/filter. | **Reuse the hot-corner service, payload shape, fuzzy search, and focus flow.** Closest UX, but no Spaces bar, app expose, or actions. |
| [Omarchy PR #18856](https://github.com/omacom/omarchy/pull/18856) (`bronsontaylor`) | MIT (Omarchy) | Open, mergeable | Adds a built-in `omarchy.window-overview` overlay for **floating workspaces only**: a Spaces strip, window grid, live thumbnails, drag reorder, middle-click, 4-finger-up gesture, tests. | **Reuse the workspace strip/model, optimistic moves, and built-in host conventions.** Also the source of a future `o.workspaces.reorder`. |
| [`matheustimbo/omarchy-overview`](https://github.com/matheustimbo/omarchy-overview) | MIT | Not installed | macOS-style overview of every workspace, driven **1:1 by a 3-finger vertical swipe**; screen still → live thumbnails; spring settle; zoom back into the selected card. | **Reuse the gesture event protocol, screen-still zoom, spring/reduced-motion handling, and wallpaper resolution.** Best motion reference. |
| [`iamcheyan/omarchy-overview-workspaces`](https://github.com/iamcheyan/omarchy-overview-workspaces) | MIT | Not installed | Full-screen workspace overview with live thumbnails, wallpaper cards, native ordering, drag/drop, keyboard. | Secondary reference for wallpaper cards and workspace ordering. |
| [`sehoon123/omarchy-overview`](https://github.com/sehoon123/omarchy-overview) | **No licence file** | Not installed | Very thorough capture architecture: capture bank, capture policy, process adapters, pure JS logic with tests, research notes. | **Ideas only; do not copy code.** No licence means no reuse permission. Read `ARCHITECTURE.md` for concepts. |
| [`dragosol/hyprdrive-omarchy`](https://github.com/dragosol/hyprdrive-omarchy) | **GPL-3.0** | Not installed | Mission-control overview, dock with stacks, Mosaic layout, compositor-rendered windows via a Hyprland plugin, settings panel. | **Concepts only.** GPL code cannot be dropped into an MIT plugin. |
| [`addaui/omarchy-hot-corner-overview`](https://github.com/addaui/omarchy-hot-corner-overview) | MIT | Not installed | Hot-corner overview, added Dec 2026. | Secondary hot-corner reference; prov4 is simpler and already present. |
| [`rmacy/omarchy-mission-control`](https://github.com/rmacy/omarchy-mission-control), [`AndyWeiBoan/omarchy-mission-control`](https://github.com/AndyWeiBoan/omarchy-mission-control), [`joaovitor2763/omarchy-mission-control`](https://github.com/joaovitor2763/omarchy-mission-control), [`yurekvigo/Omarchy-Mission-Control`](https://github.com/yurekvigo/Omarchy-Mission-Control) | MIT | Not installed | More Mission Control variants in the marketplace. | Confirms the name is crowded; only reuse ideas after inspecting the code. |
| [`AyushKr2003/omarchy-overview`](https://github.com/AyushKr2003/omarchy-overview), [`itsmoorgrove/omarchy-overview`](https://github.com/itsmoorgrove/omarchy-overview), [`akshaybapat6365/omarchy-overview`](https://github.com/akshaybapat6365/omarchy-overview) | MIT/varied | Not installed | More workspace overviews with live previews and bar icons. | Landscape only. |

The marketplace registry (`plugins.omarchy.org`, `registry.json`) lists thousands of sources and dozens of overview-adjacent plugins. The feature is clearly in demand; the opportunity is not "another overview" but a complete Spaces/app-expose/show-desktop surface that is fast on weak hardware.

## 2. Omarchy PR #18856 in detail

**Title:** Add workspace overview for floating workspaces  
**Author:** `bronsontaylor`  
**State:** open, mergeable, last updated 2026-12-10  
**Base:** current Omarchy branch with Lua Hyprland config

### What it adds

| File | Role |
| --- | --- |
| `shell/plugins/window-overview/Overview.qml` | ~1,246-line built-in overlay: workspace strip, window grid, drag/drop, keyboard, optimistic moves |
| `shell/plugins/window-overview/OverviewModel.js` | 359 lines of pure logic: address normalisation, workspace block/slot math, entries, reorder plans, mini-window rects, selection |
| `shell/plugins/window-overview/manifest.json` | `kinds: ["overlay"]`, `keepLoaded: true`, id `omarchy.window-overview` |
| `bin/omarchy-hyprland-window-overview` | `show`, `middle-click on/off/toggle` |
| `default/hypr/window-overview.lua` | Middle-click binding enabled only on floating workspaces |
| `default/hypr/gestures.lua` | 4-finger up opens the overview **only when the active workspace is floating** |
| `default/hypr/monitor-workspaces.lua` | Adds `M.reorder(ops)` with temporary IDs and state migration |
| `default/hypr/workspace-modes.lua` | Adds `M.reorder`, `M.is_floating`, mode listeners, saved-mode migration |
| tests | Shell-level tests for open/close, focus, reorder, workspace drag |

### What is directly reusable

1. **`OverviewModel.js`** — the block/slot math matches Omarchy's per-monitor blocks; `workspaceEntries` handles own/guest/new slots; `reorderWorkspacePlan` handles temporary IDs; `miniWindowRects` is a ready-made space-card miniature; `selectionAfterChange`/`moveSelection` are solid.
2. **Workspace strip QML** — scroll viewport, overflow buttons, drag target math, optimistic active workspace, event guards.
3. **Optimistic move/refresh pattern** — `pendingMoves`, `ignoreWorkspaceEventsUntil`, refresh coalescing.
4. **Built-in plugin/host conventions** — `open(payloadJson)`, `close()`, `keepLoaded`, `OverlayWindow`, `Style`/`Commons`, keyboard handling.
5. **`o.workspaces.reorder`** — if merged, the plugin should call it rather than reimplement reorder.

### What it does not solve

- It is scoped to **floating workspaces**; tiled workspaces are deliberately skipped. The Mission Control plugin should work on both.
- It has no **app exposé**, **Show Desktop**, **Quick Look**, **window actions**, or **hot corners**.
- Its gesture is a simple 4-finger-up exec, not 1:1 tracking.
- It depends on core changes (`monitor-workspaces.lua`, `workspace-modes.lua`) that a third-party plugin cannot make.
- It is not merged; do not build on the assumption that `omarchy.window-overview` exists.

## 3. Other Omarchy PRs/issues

| Item | State | Relevance |
| --- | --- | --- |
| [Issue #6592](https://github.com/omacom/omarchy/issues/6592) — "Feature Request: Workspace Overview (similar to GNOME Activities / macOS Mission Control)" | Closed as completed (2026-08-08) | Confirms demand; the closure reflects existing community plugins/built-in work, not a complete Mission Control. |
| [PR #16479](https://github.com/omacom/omarchy/pull/16479) — "Show an app's windows from the dock" | Open | Adds per-app window counts and a hover list in the dock. It is **not** an app-expose overlay, but it is the right integration point for a future "Expose this app" row. Do not depend on it. |
| [PR #15339](https://github.com/omacom/omarchy/pull/15339) — "Add opt-in macOS-style trackpad toggle" | Open | Adds natural scrolling and a 3-finger horizontal workspace swipe, and explicitly leaves a swipe-up overview out: "A swipe-up overview would need a Hyprland plugin … the overview idea can be a separate discussion." Confirms that a full Mission Control surface belongs in a plugin, not in stock Omarchy defaults. |
| [Quickshell issue #22584](https://github.com/omacom/omarchy/issues/22584) | Open | Reports multi-GB Intel Xe GPU memory growth across `OverlayWindow` open/close cycles. Directly informs the single-overlay/static-capture policy. |

## 4. What the successful plugins do differently

### `community.window-overview`

Strengths:

- Fully reactive: `Hyprland.workspaces` / `Hyprland.toplevels`, no subprocess.
- Live `ScreencopyView` thumbnails for every window.
- Workspace cells with wallpaper and mini window layout.
- Drag/drop a window onto another workspace; keyboard navigation; jump keys.
- Comment states every action is a Lua dispatch.

Limits:

- Flat exposé, not macOS Mission Control; no dedicated Spaces bar.
- No app expose, Show Desktop, Quick Look, hot corner, or gesture.
- Live capture for every window is expensive on weak GPUs.
- As a `panel` plugin, it is loaded on demand; the lifecycle differs from a keep-loaded overlay.

Reuse: model, drag/drop, workspace cell layout, Lua dispatch syntax, no-subprocess approach.

### `prov4/omarchy-mission-control`

Strengths:

- Installed and working; small and readable.
- Overlay + hot-corner service, keep-loaded.
- Static thumbnails (`live: false`), which is the right default for this hardware.
- Fuzzy search, keyboard flow, click-to-focus.
- IPC payloads already support `{"workspace":"3"}` and `{"filter":"firefox"}`.

Limits:

- No Spaces bar, app expose, Show Desktop, Quick Look, or window actions.
- Flat grid across all workspaces; no spatial workspace representation.
- Hot corner is top-left only and not configurable.
- No gesture integration.
- No tests.

Reuse: manifest shape, `HotCorner.qml`, payload/fuzzy-search UX, focus-by-click. Its id is already installed, so use a new id and credit it.

### `matheustimbo/omarchy-overview`

Strengths:

- The best motion: screen still → live thumbnails, 1:1 finger tracking, spring settle, zoom back to the chosen card.
- Workspace cards keep the monitor aspect ratio and use the real wallpaper.
- Uses Hyprland `custom` events for gesture start/update/finish, avoiding a process per event. (The project was written against 0.56.2's older callback name; the shape is reusable, but 0.57 uses `finish`.)
- Respects `omarchy toggle animations` and stops captures while closed.
- MIT, no external dependencies.

Limits:

- It is a workspace overview, not a window grid with per-window actions.
- One card per workspace; windows are miniatures, not interactive tiles.
- Requires a Hyprland build with Lua gesture callbacks; documents the 3-finger conflict.
- The gesture consumes the 3-finger vertical direction, which Omarchy already uses.

Reuse: gesture bridge, screen-still zoom, spring/reduced-motion handling, wallpaper symlink resolution, `WlrLayershell.keyboardFocus` trick during tracking.

### `sehoon123/omarchy-overview`

This is the most architecturally ambitious project: capture bank, capture policy, pure JS tests, process adapters, research notes, and a strong separation between shell/QML and logic. It is worth reading for ideas about capture lifecycle and refusal reasons. **It has no licence file, so no code can be copied.** Treat it as a design essay, not a source.

### `dragosol/hyprdrive-omarchy`

A full product: compositor-rendered windows through a Hyprland plugin, dock stacks, Mosaic layout, settings panel, theme integration. It is GPL-3.0. Copying any code into an MIT plugin would force the whole plugin to GPL. Use it only to understand what is possible with compositor integration.

## 5. Gaps the new plugin should fill

| Gap | Existing state | New plugin |
| --- | --- | --- |
| Real Spaces bar | PR #18856 has one, but floating-only and unmerged; community has workspace cells, not a bar | Own/guest/new slots, Omarchy block labels, click-to-switch, drag-to-space |
| App Exposé | None of the installed plugins; PR #16479 is a dock list | Payload-driven app filter with app chips |
| Show Desktop | None | Visual wallpaper mode; optional true hide |
| Quick Look | None | Large preview with live capture |
| Window actions | community has focus/drag; no close/minimize/quit/float | Hover/Quick Look actions |
| Multi-monitor | community exposes all workspaces; no monitor scope/switch | Monitor scope, chips, move-to-monitor |
| Performance on weak GPUs | community uses live for all; prov4 static but no capture policy | Static default, selected live, capture budget |
| Tests | PR #18856 has shell tests; community has little; prov4 none | Pure model tests + integration matrix |
| Gesture + hot corner + keyboard in one surface | Split across projects | One service/overlay with all entry points |

## 6. Licence rules for reuse

- **MIT** (community, prov4, matheustimbo, Omarchy/PR #18856, iamcheyan, AndyWeiBoan, etc.): code may be adapted and relicensed, provided the copyright/permission notice is retained in the repository. Add a `NOTICE.md` listing the source files and their MIT notices.
- **GPL-3.0** (hyprdrive): do not copy code into an MIT plugin. Ideas and interface behaviour are fine; a derivative must be GPL.
- **No licence** (sehoon123): no permission to reuse; do not copy. Ideas are not copyrightable, but code and expressive structure are.
- **Omarchy itself**: MIT. Copying small patterns is fine; if a pattern is generic (plugin host contract, `OverlayWindow` use), implement it independently and credit the source.

## 7. Host/plugin facts confirmed on this machine

- Omarchy plugin kinds: `bar-widget`, `panel`, `overlay`, `menu`, `service`.
- Overlays should declare `kinds: ["overlay"]` and `entryPoints.overlay`; hot-corner/background behavior needs `service` + `keepLoaded: true`.
- `overlay`, `panel`, and `menu` plugins share one Loader; `keepLoaded: true` mounts at startup and survives summons.
- `shell.toggle(id, payload)` checks the plugin's `opened` property if present; otherwise it tracks `openPanelIds`.
- `open(payloadJson)` is called with the raw JSON string; `close()` is called on hide.
- Service plugins get `shell`, `manifest`, `omarchyPath`, and registries injected; they have no visual parent.
- Theme access is `Commons.Color`, `Style.font`, `Style.space`, `Style.duration`, `Style.cornerRadius`; RTL is handled by `OverlayWindow`.
- Hyprland 0.57.2 uses Lua config; classic dispatcher strings fail. Use Lua expressions such as `hl.dsp.focus({ window = "address:0x…" })` and `o.workspaces.focus(slot, monitor)`.
- `Hyprland.dispatch(expression)` executes the Lua expression; built-ins use it for focus, move, close, float, fullscreen, tags, workspace change, and `o.workspaces.*`.
- Quickshell 0.3.2 `ScreencopyView` supports `captureSource`, `live`, `constraintSize`, `sourceSize`, `hasContent`, and `paintCursor`; capture sources are toplevels or screens.
- Current hardware: single `eDP-1` at 1920×1080 scale 1; Hyprland 0.57.2; Quickshell RSS ~620 MB; workspace 1 is in floating mode; one minimized window on `special:minimized`.

## 8. Conclusion

The ecosystem has solved **pieces**: live thumbnails (community), hot corners and fuzzy search (prov4), workspace strips and reorder internals (PR #18856), and gesture-driven zoom (matheustimbo). None has the complete macOS Mission Control surface, and most are not written for weak GPUs.

A new MIT plugin that reuses those pieces with attribution, adds the Spaces bar, App Exposé, Show Desktop, Quick Look, and window actions, and treats capture/memory as a first-class constraint is justified. The alternative — improving prov4 in place — is less work but inherits its flat-grid architecture and would still need most of the new model and UI.
