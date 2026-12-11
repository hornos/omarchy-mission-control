# Omarchy Mission Control — Implementation Spec

**Status:** Draft (implementation-ready planning spec)  
**Date:** 2026-12-11  
**Target workspace:** `/home/sysop/omarchy-mission-control`  
**Plugin id (planned):** `io.github.hornos.mission-control`  
**License (planned):** MIT

This document specifies how to implement a macOS Mission Control-style overview plugin for the Omarchy shell. It is based on:

- the feature reference: [OWC — Expert Tips for Setting Up & Using Mission Control on a Mac](https://eshop.macsales.com/blog/49131-tips-for-using-mission-control-on-a-mac/)
- the live machine/environment in this workspace: Omarchy 4.6.1, Hyprland 0.57.2 (Lua config), Quickshell 0.3.2, one `eDP-1` 1920×1080 display, Intel HD 3000 + AMD Turks GPU
- existing Omarchy plugin/PR prior art (see [`docs/PRIOR-ART.md`](docs/PRIOR-ART.md))

This spec is intentionally detailed. It describes the intended implementation; it does not claim the implementation exists.

---

## 1. Summary

Build a third-party Omarchy shell plugin that provides a Mission Control surface with:

- **All windows overview** — every top-level window shown as a thumbnail, grouped by workspace.
- **Spaces bar** — a strip of workspace/space cards for the focused monitor (and guests), with switch, new-space, and drag-to-space behavior.
- **App Exposé** — filter the overview to one application (`active` app or explicit class/app id).
- **Show Desktop** — a safe visual desktop mode in v1; optional true hide/restore mode as a stretch feature.
- **Quick Look** — enlarge a selected window preview inside the overlay.
- **Window actions** — focus, close, minimize, float/fullscreen toggle, move to workspace/monitor, force quit (confirmed).
- **Entry points** — keybinding/IPC, hot corner, and trackpad gesture bridge.

The plugin must be usable on weak GPUs. The default capture policy is static thumbnails on open, with live capture only for the selected tile or Quick Look, and a single long-lived overlay.

---

## 2. Goals

1. Deliver the Mission Control workflows that matter on a Hyprland/Omarchy desktop: find a window, switch spaces, move windows between spaces, inspect one app's windows, and temporarily clear the view.
2. Feel native to Omarchy: theme colors/fonts/radii/motion, keyboard conventions, Lua dispatcher style, plugin manifest/host contract.
3. Be safe by default: no shell interpolation, no network access, plain-text rendering of window metadata, bounded inputs.
4. Be performance-conscious on weak GPUs: no per-open overlay churn, no live capture of every tile by default, no background polling.
5. Reuse proven MIT-licensed patterns where appropriate, with attribution.

## 3. Non-goals (v1)

- **Dashboard widgets** (removed from modern macOS; not a window-management feature).
- **Native macOS Space semantics** (separate per-space wallpapers, fullscreen app as separate Space object, Split View creation UI).
- **Workspace reorder implemented inside the plugin**. Reorder depends on Omarchy core state (`monitor-workspaces.lua`, workspace modes, minimized tags). The plugin should only enable reorder if upstream `o.workspaces.reorder` is available.
- **True desktop icon management**. Omarchy has no desktop icon layer; Show Desktop is visual.
- **Window content editing/interaction** inside thumbnails. Thumbnails are previews, not embedded interactive surfaces.
- **Dock integration in v1**. PR #16479 is relevant but not merged/required.
- **Automatic install of Hyprland keybinds/gestures**. The plugin ships docs/snippets; user config remains user-owned.

## 4. Environment and compatibility

### 4.1 Verified environment

| Component | Verified value |
| --- | --- |
| OS | Arch Linux (Omarchy) |
| Omarchy | 4.6.1 |
| Hyprland | 0.57.2, Lua config (`configProvider=lua`) |
| Quickshell | 0.3.2 |
| Display | `eDP-1`, 1920×1080, scale 1 |
| GPU | Intel HD 3000 + AMD Turks (weak) |
| Workspace model | Omarchy per-monitor 10-slot blocks; active module `/usr/share/omarchy/default/hypr/monitor-workspaces.lua` |
| Plugin host | `~/.config/omarchy/plugins/<id>/`, loaded by Omarchy shell |

### 4.2 Compatibility requirements

- Hyprland >= 0.57 with Lua dispatch/config API (`hl.dsp.*`, `hl.gesture`, `hl.dispatch`).
- Quickshell 0.3.x with `ScreencopyView`, Hyprland bindings, and layer-shell support.
- Omarchy shell plugin host with `overlay` + `service` kinds, `keepLoaded`, `open(payloadJson)`, `close()`, `opened`, and `shell.summon/hide/toggle/isPluginOpen`.

### 4.3 Known API notes

- Classic Hyprland dispatcher strings fail under Lua config; use Lua expressions.
- Live gesture callbacks in Hyprland 0.57 are `start`, `update`, `finish` (`finish`, not `end`).
- `hl.dsp.event(name)` takes one string; structured gesture data must be encoded into that string.
- Quickshell toplevel addresses are typically without `0x`; Hyprland clients use `0x...`. Normalize to lowercase `0x...`.

---

## 5. Terminology

| Term | Meaning |
| --- | --- |
| **Overview** | The full Mission Control surface. |
| **Space** | An Omarchy/Hyprland workspace presented as a Mission Control space card. |
| **Own slot** | A workspace slot in the focused monitor's 10-ID block. |
| **Guest workspace** | A workspace belonging to another monitor's block that is currently shown on this monitor (unplugged/merged case). |
| **New space slot** | A synthetic card representing the first free own slot. Selecting/moving to it creates/enters that workspace. |
| **App Exposé** | Overview filtered to one application's windows. |
| **Show Desktop** | Mode where windows are visually obscured by wallpaper/scrim; no window state changes in v1. |
| **Quick Look** | Large preview of selected window inside the overlay. |
| **Tile** | A window thumbnail card in the grid. |
| **Capture** | A `ScreencopyView` frame or live stream of a toplevel/screen. |

---

## 6. User-facing behavior

### 6.1 Primary scenarios

1. **See all windows**
   - User triggers Mission Control.
   - Overlay opens on the focused monitor.
   - Spaces bar shows current monitor spaces.
   - Window grid shows windows grouped by workspace, with the active workspace emphasized.
   - User clicks a window or presses Enter: overlay closes and that window is focused.

2. **Switch space**
   - User clicks a space card or presses a number key.
   - Focused workspace changes using Omarchy's slot-aware focus.
   - Overlay closes by default.

3. **Move window to another space**
   - User drags a window tile onto a space card.
   - Plugin dispatches a silent move (`follow = false`).
   - Tile moves optimistically; UI reconciles on Hyprland events.
   - A small toast confirms the move.

4. **App Exposé**
   - User triggers Mission Control with `{"app":"active"}` (or a specific class).
   - Grid shows only windows matching that app.
   - App chips allow switching to another app or “All”.

5. **Show Desktop**
   - User presses `d`, uses a desktop hot corner, or summons `{"mode":"desktop"}`.
   - Wallpaper/scrim covers windows; a hint chip explains how to return.
   - Esc/click/shortcut returns.

6. **Quick Look**
   - User selects a tile and presses Space.
   - A large preview opens with metadata and actions.
   - Left/Right move selection; Space/Esc exits Quick Look; Enter focuses.

7. **Window actions**
   - User closes/minimizes/floats a selected window from tile actions or keyboard.
   - Overlay updates after Hyprland state changes.

### 6.2 Entry points

| Entry point | Mechanism | Default |
| --- | --- | --- |
| Keybinding | `omarchy-shell shell toggle io.github.hornos.mission-control '{}'` | recommended `SUPER + GRAVE` (user-configured) |
| Hot corner | Service-owned 3–4 px layer-shell surface | top-left = overview |
| Gesture (safe) | 4-finger up emits custom Hyprland event | opt-in snippet |
| Gesture (macOS profile) | 3-finger vertical live gesture | opt-in snippet; conflicts with stock 3-finger up/down |
| IPC/script | `omarchy-shell shell summon/toggle ... <json>` | supported |
| Future dock action | external caller uses IPC | not implemented in v1 |

---

## 7. Plugin package

### 7.1 File layout

```text
io.github.hornos.mission-control/
├── manifest.json
├── Overview.qml
├── Service.qml
├── components/
│   ├── SpacesBar.qml
│   ├── SpaceCard.qml
│   ├── WindowGrid.qml
│   ├── WindowTile.qml
│   ├── QuickLook.qml
│   ├── SearchBar.qml
│   ├── ActionBar.qml
│   ├── Toast.qml
│   └── KeyHints.qml
├── model/
│   ├── OverviewModel.js
│   ├── Dispatch.js
│   └── Settings.js
├── i18n/
│   └── en.json
├── test/
│   ├── model.test.mjs
│   ├── dispatch.test.mjs
│   └── settings.test.mjs
├── README.md
├── LICENSE
└── NOTICE.md
```

Notes:
- `model/*.js` must be plain JS modules testable with `node --test`.
- QML files should contain rendering/binding logic; heavy data shaping belongs in `model/`.
- No symlinks in the plugin folder.

### 7.2 Manifest

```json
{
  "$schema": "https://raw.githubusercontent.com/omarchy/omarchy/main/schemas/plugin.json",
  "schemaVersion": 1,
  "id": "io.github.hornos.mission-control",
  "name": "Mission Control",
  "version": "0.1.0",
  "author": "hornos",
  "license": "MIT",
  "repository": "https://github.com/hornos/omarchy-mission-control",
  "description": "Mission Control for Omarchy: Spaces, window overview, app expose, show desktop, Quick Look, and window actions.",
  "kinds": ["overlay", "service"],
  "keepLoaded": true,
  "entryPoints": {
    "overlay": "Overview.qml",
    "service": "Service.qml"
  }
}
```

Validation constraints:
- `schemaVersion` is numeric `1`.
- `id` does not use reserved `omarchy.*`.
- Entry point files exist and are relative.
- `service` and `overlay` kinds both have entry points.

### 7.3 Installation / dev workflow

```bash
omarchy plugin validate .
mkdir -p ~/.config/omarchy/plugins
rm -rf ~/.config/omarchy/plugins/io.github.hornos.mission-control
cp -r . ~/.config/omarchy/plugins/io.github.hornos.mission-control
omarchy plugin enable io.github.hornos.mission-control
omarchy-shell shell listPlugins
omarchy-shell shell toggle io.github.hornos.mission-control '{}'
```

`omarchy plugin add` is for git URLs; local development uses copy/symlink-free install into the config plugins dir.

---

## 8. Runtime architecture

### 8.1 Component responsibilities

| Component | Responsibility |
| --- | --- |
| `Overview.qml` | Root overlay state machine; payload parsing; model refresh; keyboard handling; dispatching actions; owns `OverlayWindow`. |
| `Service.qml` | Hot corners, Hyprland custom event bridge, optional startup recovery for true-hide mode, settings load/watch. |
| `SpacesBar.qml` | Renders space cards and handles switch/drag target feedback. |
| `WindowGrid.qml` | Lays out windows/spaces; selection navigation; drag source behavior. |
| `WindowTile.qml` | Renders thumbnail, title, badges, action affordances. |
| `QuickLook.qml` | Large selected preview and detail/actions. |
| `OverviewModel.js` | Pure transforms: normalization, workspace entries, filtering, layout helpers, selection, capture plan. |
| `Dispatch.js` | Pure builders for Hyprland Lua dispatch expressions; address/name validation. |
| `Settings.js` | Defaults, validation, merge, migration. |

### 8.2 Host contract

The shell mounts the overlay entry point and injects:
- `shell`
- `manifest`
- `omarchyPath`
- registries (available but not required)

The overlay root item must implement:

```qml
property bool opened: false
function open(payloadJson) { /* parse + show */ }
function close() { /* hide + cleanup */ }
```

Behavioral rules:
- `shell.toggle(id, payload)` checks `opened` when present.
- `open(payloadJson)` receives the raw JSON string, or `""`.
- `close()` is called by host hide flows.
- The plugin should call `shell.hide(id)` for user-initiated dismissals so host state (`openPanelIds`) stays consistent.
- Do not create/destroy `OverlayWindow` per open; keep the root loaded.

### 8.3 State machine

States:

```text
CLOSED
  -> OPENING (parse payload, refresh models, plan captures)
OPEN_OVERVIEW
  -> OPEN_APP (filtered mode)
  -> OPEN_DESKTOP (visual desktop mode)
  -> QUICK_LOOK
  -> DRAGGING_WINDOW
  -> CLOSING
QUICK_LOOK
  -> OPEN_OVERVIEW / OPEN_APP
  -> CLOSING
OPEN_DESKTOP
  -> OPEN_OVERVIEW
  -> CLOSING
```

State variables (minimum):

```js
opened: bool
mode: "overview" | "app" | "desktop"
scope: "monitor" | "all"
activeMonitorName: string
activeWorkspaceId: int
selectedAddress: string
query: string
appFilter: string
appFilterResolvedFromActive: bool
quickLook: bool
drag: { active, address, sourceWorkspaceId, hoverSpaceId, pointer }
pendingMoves: [{ address, fromWorkspaceId, toWorkspaceId, ts }]
toasts: []
captureEpoch: int
```

---

## 9. Data models

### 9.1 IPC payload schema

Input: JSON string passed to `open(payloadJson)`.

```json
{
  "scope": "monitor",
  "mode": "overview",
  "workspace": 3,
  "app": "firefox",
  "query": "mail",
  "select": "address:0x55d2c1e0",
  "desktop": false
}
```

Validation:

| Field | Type | Rule | Default |
| --- | --- | --- | --- |
| `scope` | string | `"monitor"` or `"all"` | `"monitor"` |
| `mode` | string | `"overview"`, `"app"`, `"desktop"` | `"overview"`; `"app"` when `app` non-empty; `"desktop"` when `desktop===true` |
| `workspace` | number/string | integer > 0 and <= 100000 | focused workspace |
| `app` | string | trimmed, max 128 chars; `"active"` special | `""` |
| `query` | string | trimmed, max 128 chars | `""` |
| `select` | string | `address:0x[0-9a-fA-F]+` or empty | empty |
| `desktop` | bool | boolean | `false` |

Invalid payload behavior:
- Parse error / wrong type => defaults.
- Unknown keys => ignored.
- Invalid field => that field defaults.

### 9.2 Normalized internal window model

```js
{
  address: "0x55d2c1e0",        // normalized
  rawAddress: "...",             // original
  title: "README.md — nvim",
  appId: "org.kde.foot",        // class/initialClass normalized
  appLabel: "Foot",
  workspaceId: 3,
  workspaceName: "3",
  monitorName: "eDP-1",
  monitorId: 0,
  at: { x: 0, y: 0 },
  size: { w: 1280, h: 720 },
  floating: true,
  fullscreen: false,
  minimized: false,
  special: false,
  hidden: false,
  pid: 1234,
  waylandHandle: <toplevel>,
  sourceSize: { w: 1280, h: 720 }
}
```

Normalization rules:
- `address = ensure0x(address).toLowerCase()`.
- Ignore invalid addresses.
- `minimized = workspaceName startsWith "special:minimized" or workspaceId < 0 && name indicates minimized`.
- `special = workspaceId < 0 || workspaceName startsWith "special:"`.
- `appId = initialClass || class || ""`.
- `title` may be empty; display fallback is app label then `Untitled window`.

### 9.3 Workspace entry model

```js
{
  id: 3,                        // real workspace id, or synthetic target id for "new"
  slot: 3,                      // 1..10
  block: 0,
  kind: "own" | "guest" | "new",
  monitorName: "eDP-1",
  label: "3",
  occupied: true,
  active: false,
  urgent: false,
  windows: [/* window refs/addresses */],
  guestSource: "DP-1" | null
}
```

Computation:
- Determine focused monitor's block from state file `~/.local/state/omarchy/monitors/workspaces` when available; fallback to active workspace id block.
- Own slots are `block*10 + 1 .. block*10 + 10`.
- Include occupied own slots, current slot, and empty slots up to the highest occupied own slot plus one free “new” slot.
- Append guest workspaces (positive ids whose block != focused block but currently visible on focused monitor / present in merged state) after own slots.
- Never include special workspaces as space cards.

### 9.4 Monitor model

```js
{
  name: "eDP-1",
  id: 0,
  description: "Apple Computer Inc iMac",
  activeWorkspaceId: 1,
  focused: true,
  width: 1920,
  height: 1080,
  scale: 1,
  x: 0,
  y: 0
}
```

### 9.5 Capture plan model

```js
{
  address: "0x...",
  mode: "static" | "live" | "none",
  constraintWidth: 480,
  constraintHeight: 270,
  reason: "selected" | "quicklook" | "visible" | "overflow" | "closed"
}
```

---

## 10. UI specification

### 10.1 Overlay layout

```text
┌──────────────────────────────────────────────────────────────────────┐
│ Spaces bar (top, centered/scrollable)                                │
│ [1][2][3][+ ] [guest 11]                                             │
├──────────────────────────────────────────────────────────────────────┤
│ Search / app chips / scope indicator (compact row)                   │
├──────────────────────────────────────────────────────────────────────┤
│                                                                      │
│  Workspace card / window grid                                        │
│  ┌───────────────┐  ┌───────────────┐  ┌───────────────┐            │
│  │  tile  tile   │  │  tile         │  │  empty        │            │
│  │  tile         │  │  tile  tile   │  │               │            │
│  └───────────────┘  └───────────────┘  └───────────────┘            │
│                                                                      │
├──────────────────────────────────────────────────────────────────────┤
│ Footer hints / toasts                                                │
└──────────────────────────────────────────────────────────────────────┘
```

The overlay uses `Ui.OverlayWindow`:
- `shown: root.opened`
- fullscreen, transparent color
- theme-aware scrim/background
- exclusive keyboard focus except during live gesture tracking

### 10.2 Visual rules

- Use Omarchy theme tokens (`Commons.Color.*`, `Style.*`).
- No hardcoded fonts; use shell font families.
- No bounce animations. Use `Style.duration()` and cubic/ease-out curves.
- Reduced motion: opacity/instant transitions; no zoom animation.
- RTL: inherit `OverlayWindow` mirroring.
- Every text surface that shows window/app metadata uses `textFormat: Text.PlainText`.

### 10.3 Spaces bar

Each space card shows:
- wallpaper thumbnail/background (static image, not live capture)
- slot label (`1`..`10`) or guest label
- active indicator
- mini window rectangles (max 8) positioned proportionally
- window count badge
- optional monitor badge for guests

Interactions:
- click: focus workspace
- click empty/new: focus first free own slot
- drag window tile over card: highlight as drop target
- hover: show action row (`move here` hint; future delete/reorder controls disabled/hidden in v1)

v1 deletion rule:
- only empty non-active spaces may show a close affordance, and it simply switches away / lets Hyprland GC the empty workspace.
- never offer destructive deletion of occupied spaces.

### 10.4 Window grid

Default mode: **workspace cards** containing window tiles. This is closer to Mission Control than a flat exposé and scales better to multiple spaces.

Each workspace card:
- header: `Space N` / monitor badge / window count
- body: window tiles arranged by actual window geometry scaled into card bounds
- overlapping windows get deterministic offset so all are selectable

Tile content:
- thumbnail (`ScreencopyView`)
- app icon (best effort)
- title (elided, plain text)
- badges: fullscreen, floating, minimized, special
- selected ring

Tile actions (hover/selected):
- Focus (default click/Enter)
- Close (`x`)
- Minimize (`m`)
- Float toggle (`f`)
- Quick Look (`Space`)

### 10.5 App Exposé mode

Triggered by payload `app` or key `a`.

UI differences:
- header shows app name/icon and window count
- chips: `All windows`, current app, other apps present
- windows are shown in a uniform grid sorted by workspace then recent/position
- no empty workspace cards except optionally current workspace context

`app: "active"` resolution:
1. use `Hyprland.activeToplevel` class/initialClass/title if available
2. fallback `hyprctl activewindow -j`
3. if no active window, open normal overview and toast “No active window”

### 10.6 Quick Look

- centered panel, max ~80% width/height
- live preview of selected toplevel
- metadata: title, app, workspace, monitor, floating/fullscreen state
- actions row: Focus, Close, Minimize, Float, Fullscreen
- left/right or `[`/`]` changes selected window while staying in Quick Look
- `Space` or `Esc` closes Quick Look; `Enter` focuses window

### 10.7 Show Desktop (visual v1)

- wallpaper fills the overlay
- subtle dark scrim
- small chip: “Desktop — click, Esc, or Super+Grave to return”
- no Spaces bar interaction except optional small top strip; default is minimal
- no window state mutation

### 10.8 Empty/loading/error states

- No windows: “No windows” with hint to open an app / close overview.
- No matching search: “No matching windows”.
- Capture unavailable: solid themed placeholder + app icon/title.
- Invalid payload: ignore invalid fields, open default overview.

---

## 11. Interaction specification

### 11.1 Keyboard

| Key | Overview | Quick Look |
| --- | --- | --- |
| `Esc` | clear search, else close | close Quick Look |
| `Enter` | focus selected window / activate selected space | focus selected window |
| `Arrow keys` / `hjkl` | move selection spatially | previous/next where applicable |
| `Tab` / `Shift+Tab` | next/previous tile | next/previous tile |
| `Space` | open Quick Look | close Quick Look |
| `/` or printable chars | start/continue search | n/a (Esc first) |
| `Backspace` | delete search char | n/a |
| `1..9,0` | jump to own slot 1..10 | same |
| `x` | close selected window | close selected window |
| `m` | minimize selected window | minimize selected window |
| `f` | toggle float | toggle float |
| `F` / `Shift+F` | toggle fullscreen | toggle fullscreen |
| `d` | toggle Show Desktop mode | n/a |
| `a` | App Exposé for selected app | n/a |
| `g` | toggle scope monitor/all | n/a |
| `?` | toggle key-hints panel | toggle key-hints panel |

Rules:
- keyboard handler consumes handled events.
- when search input is active, printable keys go to search; navigation keys still work.
- do not close on arrow keys or modifier-only keys.

### 11.2 Pointer

- click tile: focus window.
- click empty grid area: close (except drag).
- click space: switch space.
- drag tile: move window to space.
- mouse wheel over spaces bar: horizontal scroll.
- middle click on tile: optional close window (disabled by default; can be setting).

### 11.3 Drag and drop

Drag source: window tile.
Drop targets: space cards (v1), optionally monitor columns (v1 if easy).

Algorithm:
1. pointer down on tile stores candidate.
2. drag starts after threshold (~8 px).
3. hover target resolves to nearest space card.
4. on drop:
   - if target is same workspace: no-op
   - if target is `new`: resolve to first free own slot id
   - call `Dispatch.moveWindowToWorkspace(address, targetId, false)`
   - add pending move `{address, from, to, ts}`
   - optimistically update model
5. on Hyprland move event / refresh timeout: clear pending move.
6. on drop failure / invalid target: animate tile back / restore model.

No reorder drag for spaces in v1.

### 11.4 Gestures

#### Safe default (recommended)

User adds to `~/.config/hypr/input.lua`:

```lua
hl.gesture({
  fingers = 4,
  direction = "up",
  action = function()
    hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:open"))
  end,
})
```

Service behavior on `io.github.hornos.mission-control:open`:
- if overlay open: focus search / no-op (do not close)
- if closed: `shell.summon(id, "{}")`

#### macOS profile (opt-in)

```lua
hl.gesture({ fingers = 3, direction = "up", action = "unset" })
hl.gesture({ fingers = 3, direction = "down", action = "unset" })

hl.gesture({
  fingers = 3,
  direction = "vertical",
  action = {
    start = function(e)
      hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:start:" .. e.time_ms))
    end,
    update = function(e)
      hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:update:" .. e.delta.y))
    end,
    finish = function(e)
      hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:finish:" .. (e.cancelled and "1" or "0")))
    end,
  },
})
```

Service/overlay tracking:
- `start`: open overlay in tracking mode, `keyboardFocus=None`, progress 0.
- `update`: accumulate delta; progress = clamp(startProgress - deltaY / distance, 0, 1).
- `finish`: settle by velocity/threshold; if closing, animate out then hide.
- fallback: 45 ms no-update timer ends gesture as lift.
- while tracking, ignore normal close-on-Esc logic except explicit cancel.

### 11.5 Hot corners

Service creates one `PanelWindow` per corner per screen.

Defaults:

| Corner | Action |
| --- | --- |
| top-left | overview |
| top-right | off |
| bottom-left | off |
| bottom-right | desktop/off (configurable) |

Dwell:
- default 120 ms
- trigger once per entry
- re-arm only after pointer leaves
- ignore when overlay is already open for same action

Action mapping:
- `overview` -> summon `{}`
- `app` -> summon `{"app":"active"}`
- `desktop` -> summon `{"mode":"desktop"}`
- `off` -> no-op

---

## 12. Hyprland integration

### 12.1 Data sources

- `Hyprland.toplevels` / `Hyprland.toplevels.values`
- `Hyprland.workspaces` / `Hyprland.workspaces.values`
- `Hyprland.monitors` / `Hyprland.focusedMonitor`
- `Hyprland.activeToplevel` (if exposed)
- raw events via `Connections { target: Hyprland; function onRawEvent(event) { ... } }`

Fallback commands (only when needed, no shell interpolation): fixed argv `hyprctl` calls.

### 12.2 Dispatch builder API (`model/Dispatch.js`)

All builders return a Lua expression string or `""` when invalid.

```js
focusWindow(address)
closeWindow(address)
killWindow(address)
toggleFloat(address)
toggleFullscreen(address)
moveWindowToWorkspace(address, workspaceId, follow)
moveWindowToMonitor(address, monitorName, follow)
focusWorkspaceId(workspaceId)
focusOmarchySlot(slot, monitorName)
tagWindow(address, tag, enabled)
showDesktopMove(address, specialName) // stretch
```

Examples:

```lua
hl.dsp.focus({ window = hl.get_window('address:0x123abc') })
hl.dsp.window.close({ window = hl.get_window('address:0x123abc') })
hl.dsp.window.move({ workspace = tostring(3), window = hl.get_window('address:0x123abc'), follow = false })
hl.dsp.focus({ workspace = tostring(3) })
o.workspaces.focus(3, "eDP-1")
```

Validation:
- address must match `/^0x[0-9a-fA-F]+$/` after normalization.
- workspace ids positive integers.
- monitor names JSON-string escaped and rejected on control chars/newlines.
- tags restricted to `[A-Za-z0-9:_-]+`.

### 12.3 Event handling

Refresh triggers (coalesced by 50–100 ms timer while open):
- `openwindow`, `closewindow`, `movewindow`, `movewindowv2`
- `workspace`, `workspacev2`, `activespecial`
- `focusedmon`, `monitoradded`, `monitorremoved`
- `activewindow`, `activewindowv2` (for app-active resolution)
- `windowtitle*` events can be ignored unless selected/quick-look title changed

The overlay must not rebuild the whole model on every raw event if only selection/title changed.

### 12.4 Workspace semantics

- Own slot focus: `o.workspaces.focus(slot, monitorName)`.
- Guest workspace focus: `hl.dsp.focus({ workspace = tostring(id) })`.
- New slot: use first free id in focused monitor block (`block*10 + n`).
- Special workspaces are excluded from space cards.
- Minimized windows are identified by `special:minimized` and/or `omarchy-minimized-from-*` tag convention.

### 12.5 Minimize/restore

Minimize action for a normal window on workspace `W`:

```lua
hl.dsp.window.tag({ tag = "+omarchy-minimized-from-W", window = hl.get_window('address:0x...') })
hl.dsp.window.move({ workspace = "special:minimized", window = hl.get_window('address:0x...'), follow = false })
```

Restore action for minimized window:

```lua
hl.dsp.window.move({ workspace = tostring(W), window = hl.get_window('address:0x...') })
hl.dsp.window.tag({ tag = "-omarchy-minimized-from-W", window = hl.get_window('address:0x...') })
```

This matches Omarchy's existing minimize convention.

---

## 13. Capture specification

### 13.1 Policy

Default policy is `static-first`.

| Context | `captureSource` | `live` | When cleared |
| --- | --- | --- | --- |
| Tile visible, not selected | toplevel | `false` | overlay close / tile removed |
| Tile selected (dwell >= 150 ms) | toplevel | `true` | selection changes / close |
| Quick Look | selected toplevel | `true` | quick look closes |
| Space card | none | n/a | n/a |
| Overlay closed | `null` | n/a | immediately |

### 13.2 Constraints

- `constraintSize: Qt.size(Math.ceil(width * dpr), Math.ceil(height * dpr))`
- max tiles captured: 60 (configurable)
- overflow tiles: placeholder with “+N more windows”
- per-tile fallback: if capture has no content after 500 ms, show placeholder
- do not paint cursor in thumbnails; optional in Quick Look (default off)

### 13.3 Performance safeguards

- coalesce model refreshes (50–100 ms)
- avoid `live: true` for all tiles
- no capture while `opened === false`
- no screen-still capture when animations are disabled
- single overlay instance (`keepLoaded: true`)

### 13.4 Transparent/glassy windows

Screencopy frames can punch holes for transparent pixels. Mitigation:
- paint an opaque themed card background behind every thumbnail
- optionally render thumbnail in a layered item as matheustimbo does

---

## 14. Settings specification

Config file: `~/.config/omarchy/mission-control.json`

```json
{
  "version": 1,
  "defaultScope": "monitor",
  "showSpecialWorkspaces": false,
  "showMinimizedWindows": true,
  "maxCapturedTiles": 60,
  "liveSelectedTile": true,
  "liveQuickLook": true,
  "hotCorners": {
    "topLeft": "overview",
    "topRight": "off",
    "bottomLeft": "off",
    "bottomRight": "off"
  },
  "hotCornerDwellMs": 120,
  "showDesktopMode": "visual",
  "gestureProfile": "safe",
  "enableMiddleClickClose": false
}
```

Rules:
- missing file => defaults
- invalid JSON => defaults + warning log
- unknown keys ignored
- invalid values clamped/defaulted per key
- writes are atomic (temp + rename)
- no secrets, no window content, no telemetry

---

## 15. Security and privacy

This plugin runs unsandboxed in the shell process.

Required controls:
- **No network access.**
- **No shell command strings built from untrusted data.** Use `Hyprland.dispatch()` with validated builders; use fixed-argv process calls only when unavoidable.
- **Plain text rendering** for all window titles/classes/app names (`Text.PlainText`).
- **Input validation** for payload JSON, settings, addresses, workspace ids, monitor names, tags.
- **Bounded resource use**: cap query length, tile count, mini-rect count, toasts.
- **No arbitrary file reads** except known config/state paths and wallpaper symlink target validation.
- **No writes outside** plugin config/state path.
- **No eval / dynamic QML loading from remote/user-controlled paths.**

Threats and mitigations:

| Threat | Mitigation |
| --- | --- |
| Malicious window title contains markup/URL-like payload | `Text.PlainText`, elide, max length |
| Malicious address/payload injected into dispatch | strict hex/int allow-list validators |
| Large window counts freeze UI | cap tiles, coalesce refresh, static captures |
| GPU memory growth | one overlay, null capture sources on close, static default |
| Stale Show Desktop hide state (stretch) | startup recovery scan + explicit restore command |

---

## 16. Errors, recovery, and logging

- All recoverable errors log with `console.warn`/`console.error` and a plugin prefix.
- Never throw uncaught exceptions from `open()`/`close()`/event handlers.
- If model refresh fails, keep previous good model and show a non-blocking toast.
- If a dispatch fails or target disappears, remove pending move and refresh.
- If wallpaper cannot be resolved, use themed solid background.
- If monitor disappears while open, `OverlayWindow` remaps; plugin refreshes model and clamps selection.

Debug logging (development only, behind a local flag):
- payload received
- selected action dispatch (address redacted to short form)
- capture plan counts
- refresh reason

---

## 17. Testing and acceptance criteria

### 17.1 Automated tests

`node --test` for model/dispatch/settings:

- address normalization (`ABC`, `0xABC`, invalid, empty)
- payload parsing defaults and bounds
- workspace block/slot math (1-10, 11-20, guests)
- workspace entry synthesis (occupied, empty, new slot)
- filtering and ranking (title/class/query/app chips)
- selection movement and selection-after-refresh
- capture plan (static default, selected live, cap)
- dispatch builders reject invalid addresses/ids/names
- settings merge/clamp

### 17.2 Static checks

```bash
omarchy plugin validate .
qmllint Overview.qml Service.qml components/*.qml
```

### 17.3 Manual acceptance matrix

| Area | Case | Expected |
| --- | --- | --- |
| Open/close | keybinding toggle | opens/closes, no orphan focus |
| Open/close | hot corner top-left | opens once per dwell |
| Open/close | 4-finger gesture | opens; repeated event does not flicker-close |
| Windows | 1/20/60 windows | usable layout, no crash |
| Search | type app/title fragment | filters live; Enter focuses first result |
| App Exposé | summon `{"app":"active"}` | only active app windows shown |
| Spaces | click space 2 | switches to space 2 |
| Drag/drop | drag tile to space 3 | window moves silently, toast shown |
| Minimize | press `m` | window goes to minimized special workspace with tag |
| Quick Look | Space | large preview opens; Esc returns |
| Show Desktop | `d` | wallpaper mode; Esc returns |
| Multi-monitor | scope all | monitor groups shown |
| Reduced motion | animations off | no zoom animation |
| Capture cleanup | close overlay | no live captures/timers remain |

### 17.4 Performance acceptance

On the target weak-GPU machine:
- first open paints within ~300 ms after warm shell (target; measure).
- no visible full-screen stutter during normal open/close.
- open/close 50 times: no unbounded growth in RSS/GPU memory; investigate any persistent climb.
- with overlay closed: zero active window captures and zero periodic timers above 1s.

### 17.5 Definition of done

v1 is done when:
- manifest validates;
- automated tests pass;
- overview/app exposé/show desktop/quick look/window actions work from keyboard and pointer;
- hot corner and safe gesture bridge work;
- no unsafe interpolation/plain-text violations;
- docs include install, keybind, gesture snippets, limitations, and attribution.

---

## 18. Implementation phases

### Phase 0 — Scaffold
- Create manifest, root QML files, model skeletons, tests.
- Validate manifest and load plugin.

### Phase 1 — Read-only overview
- window/workspace models
- static grid + spaces bar
- selection, search, focus action
- close/escape behavior

### Phase 2 — Spaces and movement
- drag/drop move to space
- monitor/all scope
- minimize/restore + badges
- toasts and pending-move reconciliation

### Phase 3 — Exposé / Desktop / Quick Look
- app filter/chips
- visual Show Desktop
- Quick Look and actions

### Phase 4 — Input polish and hardening
- hot corner config
- gesture bridge docs/snippets
- performance pass
- tests/docs/NOTICE

### Phase 5 — Stretch
- true hide/show desktop with recovery
- reorder when `o.workspaces.reorder` exists
- dock integration hooks

---

## 19. Open decisions

1. **Grid shape default:** workspace cards (recommended) vs flat exposé.
2. **Default keybinding:** `SUPER + GRAVE` recommended; avoid conflicts with user binds.
3. **Gesture default:** ship safe 4-finger up snippet; macOS 3-finger profile opt-in.
4. **Show Desktop mode:** visual default; true hide opt-in later.
5. **Scope default:** focused monitor (recommended).
6. **Special workspaces:** hide by default; show minimized as badge/section.
7. **Middle click closes tile:** off by default.

---

## 20. References

- OWC guide: https://eshop.macsales.com/blog/49131-tips-for-using-mission-control-on-a-mac/
- Omarchy plugin skill: `/usr/share/omarchy/default/agents/skills/omarchy-make-plugin/SKILL.md`
- PR #18856: https://github.com/omacom/omarchy/pull/18856
- PR #15339: https://github.com/omacom/omarchy/pull/15339
- PR #16479: https://github.com/omacom/omarchy/pull/16479
- Issue #22584 (Quickshell GPU memory): https://github.com/omacom/omarchy/issues/22584
- Hyprland gestures (0.57): https://wiki.hypr.land/0.57.0/configuring/core/binds/gestures
- Hyprland dispatchers (0.57): https://wiki.hypr.land/0.57.0/configuring/core/dispatchers
- Local prior art notes: [`docs/PRIOR-ART.md`](docs/PRIOR-ART.md)
- Local implementation notes: [`docs/IMPLEMENTATION-NOTES.md`](docs/IMPLEMENTATION-NOTES.md)
