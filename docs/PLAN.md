# Mission Control for Omarchy — Implementation Plan

## 1. Objective

Build an Omarchy shell plugin that turns the current desktop into a Mission Control-style overview:

- every top-level window appears as a thumbnail, grouped by the workspace it lives on;
- a Spaces bar at the top shows the workspaces of the focused monitor, plus guest workspaces that Omarchy has merged onto it;
- windows can be focused, dragged to another space, closed, minimized, quick-looked, or moved between monitors;
- a single app's windows can be exposed without showing everything else;
- Show Desktop and a trackpad gesture/hot corner open the same surface;
- the whole thing feels native to Omarchy: same theme colours, fonts, corner radii, motion, translations, and keyboard conventions.

The feature reference is the OWC guide, [*Expert Tips for Setting Up & Using Mission Control on a Mac*](https://eshop.macsales.com/blog/49131-tips-for-using-mission-control-on-a-mac/). The guide is a macOS document; this plan maps each feature to what Hyprland and Omarchy can actually do, and states where the two diverge.

## 2. What the guide asks for, mapped to Omarchy

| Mission Control feature | macOS behaviour | Omarchy / Hyprland reality | Plan |
| --- | --- | --- | --- |
| **View all open windows** | All windows as thumbnails, current Space first | `Hyprland.toplevels` + `ScreencopyView` over the toplevel-export protocol; works across workspaces | Full-screen overlay with a window grid. Default scope is the focused monitor; a toggle shows all monitors. |
| **View one app's windows** | App Exposé, from the Dock or a shortcut | Hyprland knows `class`/`initialClass` and title; no native app-expose surface | IPC payload `{"app":"firefox"}` or `{"app":"active"}`; filter the grid and show app chips. |
| **Hide windows / show desktop** | Windows slide away, desktop and icons remain | No native show-desktop; Omarchy has no desktop icons; moving every window is invasive | **v1: visual Show Desktop** — wallpaper layer, click/Esc returns. **Stretch: true hide** via tagged special workspace, with crash recovery. |
| **Multiple monitors** | Each display can have its own Spaces | Omarchy assigns each monitor a block of ten workspace IDs and tracks guests when a monitor is unplugged | `scope: "monitor"` by default; `"all"` groups cards by monitor. Move window/monitor actions. |
| **Spaces management** | Create, switch, reorder, delete; drag apps/windows to a Space | Workspaces are numeric; Omarchy owns block assignment; new workspaces are created on first switch; empty workspaces disappear when unfocused | Spaces bar with own slots, guest workspaces, and one "new space" slot. Click switches. Moving windows between spaces works. Reorder is upstream-dependent (see §6.3). |
| **Dashboard widgets** | Dashboard is a widget layer | Dashboard was removed from macOS; Omarchy has panels/widgets but no dashboard surface | **Out of scope.** Not part of the window-management problem. |
| **Hot corners** | Any corner can open Mission Control, App Windows, Desktop, etc. | A plugin can create tiny layer-shell surfaces and watch pointer dwell | Service plugin with configurable corner actions; default top-left = overview, others off. |
| **Gestures / shortcuts** | Three-finger swipe up; three-finger swipe down for app windows; keyboard shortcuts | Hyprland Lua gestures, Omarchy defaults already use 3-finger up/down and 4-finger left/right/down | Safe default: **4-finger up**. Optional macOS profile: 3-finger vertical, which requires unsetting Omarchy's qconsole/menu gestures. |
| **Quick Look** | Space over a thumbnail enlarges it | No native window preview | Large in-overlay preview with live capture; Space toggles, arrows move, Esc backs out. |
| **Full-screen apps as Spaces** | A fullscreen app becomes its own Space | Hyprland fullscreen is a window state on the same workspace | Render fullscreen windows as large cards with a fullscreen badge. Do not pretend they are separate spaces. |
| **Split-screen** | Two fullscreen apps share a fullscreen Space | Hyprland groups/`snap` are the closest concept | Show group members as one card with a stack badge; no split-screen creation in v1. |
| **Drag window/app to a Space** | Drag thumbnail or Dock icon onto the Spaces bar | `hl.dsp.window.move` with a specific address | Drag a window tile onto a space card; optimistic move, then reconcile with Hyprland events. |
| **Assign an app to a Space** | Dock → Options → Assign To | Hyprland window rules | Out of scope for v1; a later "pin app to this space" action would write Omarchy window rules, which is a separate feature. |

## 3. Recommended product decisions

These are the decisions the implementation should start from. Alternatives are listed so they can be changed before coding.

| Decision | Recommendation | Why |
| --- | --- | --- |
| **New plugin vs. fork** | New plugin, vendoring MIT code with attribution | The existing plugins are each missing a different half of the feature set; a fork inherits architectural limits (static-only captures, no Spaces bar, no tests). A new id avoids colliding with the installed `io.github.prov4.mission-control`. |
| **Plugin id** | `io.github.hornos.mission-control` | Third-party ids must not use the reserved `omarchy.` prefix; this id is unused in the marketplace registry. |
| **Plugin kinds** | `overlay` + `service`, `keepLoaded: true` | The overlay is the UI; the service owns hot corners, gesture events, and stale Show Desktop recovery. `keepLoaded` keeps one layer surface and one capture tree alive instead of cycling overlays. |
| **Default scope** | Focused monitor | Matches macOS "Displays have separate Spaces" and Omarchy's per-monitor blocks. A visible toggle switches to all monitors. |
| **Default captures** | Static on open; live only for the selected tile/Quick Look | The target machine's GPUs are weak, and Quickshell has a reported overlay-cycle GPU leak (issue #22584). Static thumbnails are sufficient for a transient overview. |
| **Default open gesture** | `SUPER + GRAVE` and 4-finger up | `SUPER + UP`, `SUPER + TAB`, and the 3-finger vertical gestures are already taken by Omarchy. 4-finger up is free and does not conflict with 4-finger down (fullscreen). |
| **Show Desktop** | Visual wallpaper mode in v1 | No window moves, no stranded windows, instant, and visually identical on a desktop with no icons. True hiding is isolated as a stretch feature. |
| **Reorder Spaces** | Defer until Omarchy exposes `o.workspaces.reorder` | PR #18856 implements reorder in core, including mode files and minimized tags. Reimplementing it in a plugin would duplicate fragile state migration. |
| **Search** | Type-to-search window titles, classes, and workspace labels | Reuse the fuzzy-search interaction proven by prov4; keep it optional and plain-text safe. |
| **Settings** | Plugin-owned JSON at `~/.config/omarchy/mission-control.json`, validated with defaults | Third-party plugins do not get a settings API from `shell.json`; a small validated file is simpler and safer than undocumented host internals. |

## 4. Architecture

```
Hyprland (Lua config)
  ├─ toplevels / workspaces / monitors  ──►  Quickshell Hyprland models
  ├─ hl.dsp.* dispatches               ◄──  Hyprland.dispatch("hl.dsp...")
  └─ custom gesture events             ──►  Service.qml (onRawEvent)

Service.qml
  ├─ hot-corner layer surfaces (one per screen)
  ├─ gesture event bridge  ──► shell.summon("io.github.hornos.mission-control", payload)
  └─ startup recovery for stale Show Desktop tags

Overview.qml  (single keep-loaded OverlayWindow)
  ├─ SpacesBar.qml      → SpaceCard.qml (wallpaper, app blocks, slot label, hover actions)
  ├─ WindowGrid.qml     → WindowTile.qml (ScreencopyView, title, actions, drag source)
  ├─ QuickLook.qml      → large preview + metadata
  ├─ SearchBar.qml
  ├─ Toast.qml
  └─ OverviewModel.js   (pure, unit-tested)
```

### Host contract

Omarchy's shell loads `entryPoints.overlay` and, for a keep-loaded plugin, mounts it at startup. It calls:

- `open(payloadJson)` to show;
- `close()` to hide;
- `opened` (if the root defines it) to answer `shell.toggle()`.

The service receives `shell` and `manifest` by property injection. It opens the overlay with `shell.toggle(manifest.id, JSON.stringify(payload))`, or `shell.summon(...)` when an explicit open is needed.

The overlay uses the theme-aware `OverlayWindow` from `qs.Ui`, which handles fullscreen layer placement, keyboard focus, monitor remapping, and RTL mirroring. Do not hand-roll a `PanelWindow` for the overview.

### Pure model

All logic that can be tested without QML lives in `OverviewModel.js`:

- address normalisation (`0x` prefix, lowercase);
- workspace block/slot math for Omarchy's per-monitor blocks;
- workspace entries (own, guest, new slot);
- window filtering by workspace, monitor, app, and search query;
- spatial navigation and selection-after-refresh;
- mini-window rectangles for space cards;
- drag/drop target resolution;
- payload validation;
- capture planning (which windows to capture, at what size, live or static);
- Show Desktop state/tag helpers (stretch).

This mirrors the split that makes PR #18856 testable and keeps QML files focused on rendering.

## 5. Data and interaction model

### 5.1 Windows

Use `Hyprland.toplevels` as the source of truth. For each top-level window:

- skip child/transient windows (`wayland.parent`) unless they are the only representation of a dialog;
- keep `address`, `title`, `class`/`initialClass`, `workspace.id`, `monitor`, `at`, `size`, `floating`, `fullscreen`, `muted`/`tags`;
- normalise the address to `0x…` before dispatching;
- derive the display workspace through `pendingMoves` while a drag/move is in flight, so the UI does not jump before Hyprland confirms.

Special workspaces (`special:minimized`, scratchpad, qconsole) are not part of the Spaces bar. Minimized windows get a "Minimized" badge and a restore action; all other special-workspace windows are hidden by default, with an optional "Special" chip.

### 5.2 Workspaces and spaces

Omarchy's `monitor-workspaces.lua` gives each monitor a block of ten IDs: laptop `1–10`, next monitor `11–20`, and so on. It also records guests when a monitor is unplugged.

- The Spaces bar shows the focused monitor's own slots (occupied, empty, and one "new" slot) followed by guests.
- Slot labels are `1…10` (the same labels as Omarchy's bar), not "Desktop 1".
- Clicking an own slot calls `o.workspaces.focus(slot, monitorName)`, which reclaims guests and switches correctly. Clicking a guest calls `hl.dsp.focus({ workspace = id })`.
- Clicking the "new" slot switches to the first free slot, creating it. This is the Omarchy equivalent of the macOS `+`; it enters the new space rather than staying in the overview.
- Deleting an empty space: switch away, let Hyprland drop it. Deleting a non-empty space is deferred; it requires moving windows first and a confirmation.
- Reorder is deferred to the upstream `o.workspaces.reorder` from PR #18856 (see §6.3).

### 5.3 Monitors

- `scope: "monitor"` (default): only the focused monitor's spaces and windows, plus guests.
- `scope: "all"`: cards grouped in monitor columns; window actions can move a window to another monitor.
- On monitor focus change while the overview is open, keep the open scope stable rather than jumping; show a monitor chip to switch.
- When a monitor disconnects, `OverlayWindow` remaps to a live output; refresh the model and keep the selection if the window still exists.

### 5.4 IPC payload

`open(payloadJson)` accepts a JSON string. Validate it strictly; unknown keys are ignored, malformed input opens the default overview.

```json
{
  "scope": "monitor",
  "mode": "overview",
  "workspace": 3,
  "app": "firefox",
  "query": "",
  "desktop": false,
  "select": "address:0x55d2…"
}
```

| Key | Type | Meaning |
| --- | --- | --- |
| `scope` | `"monitor"` \| `"all"` | Which monitors to include |
| `mode` | `"overview"` \| `"app"` \| `"desktop"` | Surface to show |
| `workspace` | positive integer | Start on this workspace, not the active one |
| `app` | string, or `"active"` | Filter to one app; `"active"` resolves the focused window's class |
| `query` | string, max 128 chars | Pre-fill the search box |
| `desktop` | boolean | Shorthand for `mode: "desktop"` |
| `select` | `"address:0x…"` | Preselect a tile |

Examples:

```bash
omarchy-shell shell toggle io.github.hornos.mission-control '{}'
omarchy-shell shell summon io.github.hornos.mission-control '{"app":"active"}'
omarchy-shell shell summon io.github.hornos.mission-control '{"mode":"desktop"}'
omarchy-shell shell summon io.github.hornos.mission-control '{"workspace":3,"query":"mail"}'
```

## 6. Feature specifications

### 6.1 Window grid

- Full-screen overlay with the Spaces bar at the top and a footer of keyboard hints.
- Current workspace is the anchor card; other workspaces appear as adjacent cards in the grid (like matheustimbo's workspace zoom) or as sections in one grid (like community's exposé). Recommended: **workspace cards in the main grid**, each card containing its windows positioned by their real `at`/`size` ratios.
- Overlapping windows are offset in a deterministic spiral so every thumbnail is visible; the selected window rises above its neighbours.
- Empty workspaces show wallpaper + slot label + "No windows".
- App mode replaces workspace cards with one grid of the app's windows, grouped by title/workspace.
- All-monitor mode lays out monitor columns with a monitor name header; cards keep the monitor's aspect ratio.
- Selection ring uses the theme accent; hover and keyboard selection are the same state.

### 6.2 Spaces bar

- Horizontally scrollable row of space cards, centred, with edge scroll buttons when it overflows.
- Each card: wallpaper background, tint/label, mini window rectangles (up to 8, from real geometry), window count, and a hover row:
  - `+` on the new slot;
  - `×` on empty spaces;
  - drag handle on all spaces;
  - monitor name on guest cards.
- Click switches and closes the overview. `Alt`/`Option`-click switches and keeps the overview open if Hyprland focus transitions can be made reliable; otherwise this is a stretch.
- Drop a window tile onto a card to move it silently (`follow = false`), with an optimistic tile position and a toast: "Moved Firefox to space 2".
- Space cards use wallpaper + icon/colour blocks rather than live captures; live capture of every space would multiply streams on weak hardware.
- The current card is visually anchored; switching spaces while the overview is open re-renders in place if the host allows it, otherwise the overlay closes and reopens once.

### 6.3 Reordering spaces

Hyprland has no first-class space order; Omarchy's block assignment is part of its per-monitor model. PR #18856 adds `o.workspaces.reorder(ops)` to `monitor-workspaces.lua`:

- stages workspace IDs through temporary IDs with `hl.dsp.workspace.change_id`;
- migrates saved layout files, runtime modes, and `omarchy-minimized-from-*` tags;
- refreshes the bar and dock.

**Plan:** do not reimplement this in the plugin. Ship v1 without reorder. If the PR lands, detect `o.workspaces.reorder` at runtime and enable drag-reorder; if it does not land, contribute the reorder helper upstream as a focused PR. Until then, dragging a space card can be disabled or shown as "Reorder needs Omarchy 4.x with workspace reorder support".

### 6.4 App Exposé

- Entry points: `{"app":"active"}` keybinding, `{"app":"<class>"}` from scripts, and a later dock integration.
- Resolve `"active"` from `Hyprland.activeToplevel` (or `hyprctl activewindow`) before filtering; if there is no active window, fall back to the default overview.
- Show app name, window count, and a chip row of all apps with windows (`All`, `Firefox 3`, `Terminal 2`, …). Clicking a chip switches the filter without leaving the overlay.
- Windows are laid out in a uniform grid, not by desktop geometry, so equal-sized previews are easy to compare.
- Enter/click focuses the selected window and closes; the underlying workspace switches if the window is elsewhere.

### 6.5 Show Desktop

**v1 — visual mode.**

- Render the current wallpaper (resolve `~/.local/state/omarchy/current/background` with `readlink -f`) full-screen over a dark scrim.
- A small floating chip says "Show Desktop · click or Esc to return"; the bar can be drawn as a simple themed strip or left out.
- Keyboard input is captured by the overlay; any click, Esc, or the Show Desktop shortcut returns to the overview/desktop.
- No window moves, no tags, no crash-recovery risk.

**Stretch — true hide.**

For users who need the real desktop interactive:

- tag every visible window `omarchy-mc-desktop` plus `omarchy-mc-desktop-from-<workspaceId>`;
- move them to `special:mission-control-desktop` with `follow = false`;
- restore by reading the tags and moving each window back;
- on service startup, detect stale tags (e.g. a shell crash while shown) and restore them;
- skip fullscreen windows and special-workspace windows;
- expose it as `desktopMode: "hide"`, with visual mode as the default.

### 6.6 Quick Look

- Space toggles a large preview of the selected window (up to ~80% of the screen), with title, class, workspace, and action hints.
- Live capture only while Quick Look is open; stop on close.
- Arrows move to the next/previous window while staying in Quick Look; Esc backs out to the grid; Enter focuses the window.
- For windows that refuse capture or are minimized, show a themed placeholder with title/class.

### 6.7 Window and app actions

| Action | Implementation | Notes |
| --- | --- | --- |
| Focus | `Hyprland.dispatch('hl.dsp.focus({ window = "address:0x…" })')` | Close the overlay first, then dispatch on the next tick; `alter_zorder` to top if needed. |
| Close | `hl.dsp.window.close({ window = "address:0x…" })` | Polite close request; no confirmation. |
| Minimize | tag `omarchy-minimized-from-<workspace>` and move to `special:minimized`, mirroring `omarchy-hyprland-window-minimize` | Restores through the dock; reuse the existing tag convention. |
| Force quit | `hl.dsp.window.kill({ window = … })` | Requires an explicit confirmation/menu item. |
| Float toggle | `hl.dsp.window.float({ action = "toggle", window = … })` | Useful from Quick Look. |
| Fullscreen | `hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle", window = … })` | Respect Omarchy's tiled-fullscreen conventions where possible. |
| Move to space | `hl.dsp.window.move({ workspace = targetId, follow = false, window = … })` | Optimistic `pendingMoves`; reconcile on `movewindow`/`movewindowv2`. |
| Move to monitor | `hl.dsp.window.move({ monitor = name, window = … })` | Only in all-monitor scope. |
| Close all app windows | call `toplevel.close()` for each window, or `hl.dsp.window.close` | No force quit without confirmation. |

### 6.8 Search and keyboard

Search matches title, class, workspace label, and app name, case-insensitively, with space-separated terms. Results reorder live; the grid filters to matches but keeps workspace context.

Keyboard map (active only while the overlay holds exclusive keyboard focus):

| Key | Action |
| --- | --- |
| `← ↑ → ↓`, `h j k l` | Move selection |
| `Tab` / `Shift+Tab` | Next/previous tile |
| `1–9`, `0` | Jump to space 1–10 |
| `Enter` | Focus selected window / switch to selected space |
| `Space` | Quick Look |
| `Esc` | Back out of Quick Look/search, then close |
| `/` or typing | Search |
| `x` | Close selected window |
| `m` | Minimize selected window |
| `f` | Toggle float |
| `d` | Show Desktop |
| `a` | App Exposé for the selected window |
| `?` | Keyboard help |
| `Ctrl+←/→` | Switch scope/monitor (when applicable) |

All displayed window titles and classes use `Text.PlainText`; search input is length-clamped and never interpreted as markup.

### 6.9 Hot corners

- A `PanelWindow` of 3–4 px at each configured corner, on every screen, layer `Overlay`, keyboard focus `None`, `ExclusionMode.Ignore`.
- `MouseArea` with `hoverEnabled`; a `Timer` (default 120 ms) fires once per entry; leaving re-arms.
- Default: top-left = overview; other corners = off. Configuration supports `overview`, `app`, `desktop`, `off` per corner.
- Do not fire while the pointer is merely passing through: require dwell and reset on exit.

### 6.10 Gestures

**Safe default — 4-finger up.**

```lua
-- ~/.config/hypr/input.lua
hl.gesture({
  fingers = 4,
  direction = "up",
  action = function()
    hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:open"))
  end,
})
```

The service listens for `Hyprland` `custom` events with that prefix and calls `shell.summon(...)`, so a repeated swipe does not accidentally close the overlay. This avoids spawning a process per gesture and does not conflict with Omarchy's 4-finger left/right/down binds.

**macOS profile — 3-finger vertical with 1:1 tracking (opt-in).**

Hyprland 0.57 supports live gesture callbacks with `start`, `update`, and `finish` (the last one is `finish`, not `end`). The event bridge follows matheustimbo/omarchy-overview, with the current callback name:

```lua
hl.gesture({
  fingers = 3,
  direction = "vertical",
  action = {
    start = function(e) hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:start:" .. e.time_ms)) end,
    update = function(e) hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:update:" .. e.delta.y)) end,
    finish = function(e) hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:finish:" .. (e.cancelled and "1" or "0"))) end,
  },
})
```

This requires unsetting Omarchy's 3-finger up (qconsole) and 3-finger down (menu) first; the install docs must say so clearly. If the user does not want to give those up, they keep the safe default.

- While tracking, keep `WlrLayershell.keyboardFocus: None` so Hyprland keeps delivering updates; take keyboard focus only when the gesture finishes.
- Keep a 45 ms release timer as a fallback: a missed `finish` must not leave the overlay tracking forever.
- Settle with a spring from finger velocity; use `Style.duration()` so reduced-motion users get instant transitions.

### 6.11 Motion

- Open: zoom from a still of the real screen (bar/borders/wallpaper included) into the workspace grid; hand over to live/static thumbnails once stable.
- Close: zoom back into the selected card/window.
- Space switch: short horizontal slide, under 300 ms.
- Use `Style.duration(ms)`, `Style.easeOut`, and `Easing.OutCubic`; no bounce, no scale from zero. Exits shorter than entrances.
- If animations are off, no full-screen screen-still capture is needed.

## 7. Performance budget

The target machine is a 2011 iMac-class machine with Intel HD 3000 + AMD Turks graphics. The plugin must be usable there, not just on a modern GPU.

| Concern | Policy |
| --- | --- |
| Overlay lifetime | One `keepLoaded` overlay for the session; never destroy/recreate it per open. This also mitigates the overlay-cycle GPU leak in Quickshell issue #22584. |
| Captures | Static `ScreencopyView` (`live: false`) on open by default. Live only for the selected tile / Quick Look. Stop streams when the overlay closes. |
| Capture resolution | `constraintSize` at the rendered tile size × devicePixelRatio; never full resolution for thumbnails. |
| Capture count | Cap at ~60 tiles; prioritize the focused monitor and current workspace. Space cards use icons/geometry, not captures. |
| Models | Diff arrays; do not reassign `Hyprland.workspaces.values` or rebuild every Repeater on each event. Coalesce refresh events with a short timer. |
| Drag/move | `pendingMoves` for optimistic UI; debounce refreshes; ignore workspace events while a drag is settling. |
| Timers | Only while the overlay is open or a hot corner is armed. No polling processes. |
| Subprocesses | None in the steady state. `readlink`/`hyprctl` only for open-time facts, with fixed argv arrays and `execDetached`/`Process`. |
| Memory test | Open/close 50 times; record `drm-resident-gtt`, RSS, and GPU memory. Growth must be bounded. |
| Startup | No captures, no timers beyond hot corners until the first open. |

## 8. Security and privacy

Plugins run inside the unsandboxed, long-lived `omarchy-shell` process. The plugin must earn that trust.

- **No network access.** No telemetry, no remote icon/font fetches.
- **No shell interpolation.** Use argv arrays (`Process`/`Quickshell.execDetached`) or direct Hyprland dispatches; never build a shell string from a window title, class, address, or payload.
- **Validate IPC.** Parse JSON defensively; clamp strings, validate enums/integers, reject unknown/unsafe fields. Never `eval`.
- **Plain text everywhere.** Window titles and app names are attacker-controlled; set `textFormat: Text.PlainText` on every sink, including tooltips/notifications.
- **Bounded data.** Cap window count, title length, search query length, and space card miniatures.
- **No file writes outside the plugin's config path.** Read the wallpaper symlink read-only; resolve it with `readlink -f` and verify it is a regular image file.
- **Explicit capability.** Document that the plugin reads window metadata and dispatches Hyprland actions; it does not capture audio, network, or files.
- **Licence hygiene.** Keep MIT notices for adapted code; do not copy GPL or unlicensed code.

## 9. Phases and acceptance criteria

### Phase 0 — Scaffold and host integration

- Plugin folder with `manifest.json`, `Overview.qml`, `Service.qml`, `OverviewModel.js`, `i18n/en.json`, `LICENSE`, `README.md`.
- `omarchy plugin validate` passes; the plugin loads in the running shell.
- IPC open/close works: `omarchy-shell shell toggle …`, `summon` with payload.
- Theme colours/fonts/radius follow the active theme; RTL mirroring inherited from `OverlayWindow`.

**Done when:** an empty overlay opens from a keybind and closes with Esc, with no QML warnings.

### Phase 1 — Core overview (MVP)

- Focused-monitor window grid with static thumbnails.
- Click focuses; arrows/hjkl/Tab navigate; Enter focuses; Esc closes.
- Search by title/class; empty states.
- Hot corner (top-left) and `SUPER + GRAVE`; 4-finger up event bridge.
- Space cards with wallpaper, slot labels, window counts, click-to-switch.
- One long-lived overlay; captures stop on close.

**Done when:** usable on the target machine with ≤ 20 windows, open in under ~200 ms to first paint, no capture streams after close.

### Phase 2 — Spaces and drag/drop

- Own/guest/new slots; `o.workspaces.focus` integration.
- Drag a window tile onto a space card; optimistic move + toast.
- Move to monitor in all-monitor scope.
- Empty-space delete affordance (only empty spaces in v1).
- Minimized badge/restore; fullscreen badge.
- Optional keep-open-on-switch if reliable.

**Done when:** a window can be moved between spaces without leaving the overview, and the UI reconciles even if Hyprland rejects the move.

### Phase 3 — App Exposé, Show Desktop, Quick Look, actions

- Payload-driven app filter; `"active"` resolution; app chips.
- Visual Show Desktop; `d` shortcut; hot-corner action.
- Quick Look with live capture; actions (close/minimize/float/quit with confirmation).
- Search filters within app mode.

**Done when:** all guide features except Dashboard/space-reorder/true-hide are reachable from keyboard and pointer.

### Phase 4 — Polish, performance, packaging

- 1:1 gesture profile and screen-still zoom; reduced-motion support.
- Perf pass on the target machine; memory open/close loop; capture-count budget.
- Translations (at least English; catalogs for the top Omarchy languages), RTL check.
- Tests, docs, screenshots, marketplace listing metadata.
- Optional: true Show Desktop (tagged special workspace), space reorder if upstream lands, dock integration.

**Done when:** open/close loop shows no unbounded memory growth, all tests pass, and a fresh `omarchy plugin add … --enable` works on a clean profile.

## 10. Testing

### Unit (Node, no Quickshell)

`node --test test/` over `OverviewModel.js`:

- address normalisation (`0x`, uppercase, invalid, empty);
- block/slot math for 1–10, 11–20, guests, unplugged monitors;
- workspace entries: occupied, empty, new slot, guest ordering;
- filtering by workspace/monitor/app/query; fuzzy terms; no results;
- selection after refresh, wrap-around navigation;
- drag target resolution and optimistic moves;
- payload validation: wrong types, huge strings, unknown keys, `"active"`;
- capture plan: count cap, resolution cap, live/static choice;
- Show Desktop tag helpers (stretch).

### QML / integration

- `omarchy plugin validate .`
- `qmllint` on all QML files, if installed.
- Load the plugin, watch `omarchy-shell` logs for QML errors and binding loops.
- `omarchy agent look plugin .` only applies when the plugin exposes a bar widget; for the overlay, open it and capture the screen with `grim` for visual review.
- Manual matrix:
  - 1 monitor and 2 monitors; unplug/replug;
  - tiled and floating workspace modes;
  - 0, 1, 20, 60 windows;
  - empty spaces, guests, special/minimized, fullscreen, grouped windows;
  - shell restart while open and while Show Desktop is active;
  - theme switch, animations off, RTL language, scale 1 and fractional scale;
  - drag/drop accepted, rejected, and interrupted by a window closing.
- Performance:
  - measure first-paint time, open/close latency, and capture count;
  - open/close 50× and compare `drm-resident-gtt`/RSS;
  - confirm no timers/processes/captures while closed.

### Regression / upstream

- Keep a small script that opens the overlay, focuses a window, moves a window to space 2, closes, and verifies the window landed.
- If reorder is enabled, verify workspace modes, saved layout files, and minimized tags move with the IDs (the PR's test cases are the model).

## 11. Risks and mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| Quickshell overlay GPU leak (#22584) | Multi-GB GPU memory growth after repeated opens | Single keep-loaded overlay; static captures; open/close loop test; report/avoid if the leak persists. |
| Weak GPUs (HD 3000/Turks) | Low frame rate, jank | Static default, selected-only live, tile-size captures, no per-space captures, reduced motion. |
| Hyprland Lua API churn | Dispatches break on upgrade | Isolate all dispatches in one JS module; feature-detect `o.workspaces`; test on 0.57.2 and document minimum. |
| Omarchy workspace block changes | Wrong slot math, guests misfiled | Read `~/.local/state/omarchy/monitors/workspaces` when present; derive from `Hyprland.workspaces`; fall back to block-of-active. |
| Reorder not available | Missing macOS feature | Defer; use upstream `o.workspaces.reorder` when merged; never fake reorder by moving windows silently. |
| Show Desktop hides windows and shell crashes | Stranded windows on a hidden special workspace | v1 is visual-only; if true hide is added, tags + startup recovery + test crash case. |
| Drag/drop races Hyprland events | Tiles jump back or duplicate | `pendingMoves`, debounce, reconcile on move events, cancel on Esc. |
| Window titles contain markup | Resource load/injection in `Text.AutoText` | `Text.PlainText` everywhere; clamp lengths; no rich-text sinks. |
| Plugin runs unsandboxed | Broad access | No network, no shell interpolation, minimal reads, documented behavior. |
| Many existing alternatives | Duplicate effort / marketplace noise | Differentiate on Spaces + app expose + show desktop + performance; contribute generic fixes upstream. |
| Name collision | Install/update confusion | Unique id `io.github.hornos.mission-control`; README explains relation to prov4/community. |

## 12. Open decisions

1. **Grid shape:** workspace cards (macOS-like) vs. one flat exposé grid (community-like). Recommended: workspace cards; flat mode as a toggle.
2. **Default keybinding:** `SUPER + GRAVE` proposed; alternatives `CTRL + ALT + UP` (prov4 convention) or `SUPER + ALT + SPACE`. Must verify against the user's existing binds.
3. **Default gesture:** 4-finger up (safe) vs. replacing 3-finger vertical (macOS-authentic). Recommended: ship 4-finger up, document the macOS profile.
4. **Show Desktop:** visual v1 vs. true hide in v1. Recommended: visual v1.
5. **Reorder:** defer vs. bundle a Lua helper. Recommended: defer and upstream.
6. **Minimized/special windows:** include with badges vs. hide behind a chip. Recommended: include minimized with a badge; hide the rest.
7. **Settings:** plugin JSON vs. `shell.json` subtree. Recommended: plugin JSON with validation.
8. **Distribution:** personal plugin vs. marketplace submission. If marketplace, follow the verification/security checklist and keep the security baseline clean.

## 13. Definition of done

- All six Mission Control tasks from the guide are reachable, except Dashboard (not applicable) and space reorder (documented limitation until upstream support).
- The overview opens from a keybind, a 4-finger gesture, and a hot corner; closes with Esc/click.
- A window can be found by title/class, focused, quick-looked, closed, minimized, and moved to another space.
- App Exposé and Show Desktop work from the keyboard and IPC.
- The plugin is usable on the target iMac-class hardware with no unbounded memory growth across repeated open/close cycles.
- `omarchy plugin validate` passes, tests pass, and the README documents installation, shortcuts, limitations, and licences.
