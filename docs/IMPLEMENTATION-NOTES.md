# Implementation notes

Concrete notes for building the plugin described in [`PLAN.md`](PLAN.md). Nothing here is runtime code yet; these are the interfaces, file layout, dispatches and checks the implementation should start from. Everything was verified against Omarchy 4.6.1, Hyprland 0.57.2 (Lua config), Quickshell 0.3.2 on 2026-12-11.

## 1. Repository layout

```
.
├── manifest.json                 # schemaVersion 1, overlay + service, keepLoaded
├── Overview.qml                  # root Item; owns OverlayWindow, payload, keyboard
├── Service.qml                   # hot corners, custom events, crash recovery
├── components/
│   ├── SpacesBar.qml
│   ├── SpaceCard.qml
│   ├── WindowGrid.qml
│   ├── WindowTile.qml
│   ├── QuickLook.qml
│   ├── SearchBar.qml
│   └── Toast.qml
├── model/
│   ├── OverviewModel.js          # pure logic; Node-testable
│   └── Dispatch.js               # every Hyprland expression in one place
├── i18n/
│   └── en.json
├── test/
│   └── model.test.js
├── LICENSE                       # MIT
├── NOTICE.md                     # upstream MIT notices
└── README.md
```

`Dispatch.js` is deliberately separate: when Hyprland changes its Lua API, one file needs fixing and one test suite pins the exact strings.

## 2. Manifest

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
  "description": "macOS-style Mission Control for Omarchy: Spaces, app windows, Show Desktop, Quick Look and window actions.",
  "kinds": ["overlay", "service"],
  "keepLoaded": true,
  "entryPoints": {
    "overlay": "Overview.qml",
    "service": "Service.qml"
  }
}
```

Validation rules that matter (from `omarchy plugin validate`):

- `schemaVersion` must be the number `1`, not `"1"`.
- `id` cannot start with `omarchy.` and cannot contain `..`.
- every `entryPoints` value must be a relative path to an existing regular file;
- a `service` kind requires `entryPoints.service`; an `overlay` kind requires `entryPoints.overlay`;
- no symlinks anywhere in the plugin folder (except inside `.git`).

`keepLoaded: true` makes the shell mount the overlay at startup and keep it alive. That is required for the one-overlay policy and for hot corners to work without a summon.

## 3. Host contract and lifecycle

Omarchy's shell mounts the overlay through a `Loader`, injects `shell`, `manifest`, `omarchyPath` and the registries, then calls:

- `open(payloadJson)` on `summon`/`toggle` — the argument is the raw JSON string (or `""`);
- `close()` on `hide` — including when the user presses a global close shortcut;
- reads the root's `opened` property to decide whether `toggle` means open or close.

The overlay root should be:

```qml
Item {
  id: root
  property var shell: null
  property var manifest: null
  property bool opened: false

  readonly property string pluginId: (manifest && manifest.id)
    || "io.github.hornos.mission-control"

  function open(payloadJson) {
    var payload = OverviewModel.parsePayload(payloadJson)
    // reset selection, resolve app = "active", populate model
    root.opened = true
  }

  function close() {
    root.opened = false
    // drop capture sources and stop timers
  }

  // Esc, click-out, and the "close" action all use this so the host's
  // openPanelIds and the root's opened state stay in sync.
  function dismiss() {
    if (shell && typeof shell.hide === "function") shell.hide(root.pluginId)
    else root.close()
  }

  OverlayWindow {
    shown: root.opened
    shownKeyboardFocus: root.tracking
      ? WlrKeyboardFocus.None
      : WlrKeyboardFocus.Exclusive
  }
}
```

Rules:

- **Do not** bind `OverlayWindow.visible` directly. Drive `shown`; `OverlayWindow` owns visibility, layer placement, monitor remapping and RTL.
- **Do not** create a new `OverlayWindow` per open. It is `keepLoaded` for a reason: repeated overlay creation is the suspected cause of the GPU-memory growth reported in Quickshell issue #22584.
- When `opened` becomes false, null every `ScreencopyView.captureSource` and stop every timer. Static captures are one-shot, but nulling the source releases the buffer and makes "no captures while closed" testable.
- `dismiss()` must go through `shell.hide()`; setting `opened = false` alone leaves `shell.openPanelIds[id] === true`, and the next `toggle` will try to hide an already-hidden overlay.

The service gets `shell` and `manifest` injected the same way, but has no visual parent. It may use `shell.summon(pluginId, payload)`, `shell.toggle(...)`, `shell.hide(...)` and `shell.isPluginOpen(...)`.

## 4. IPC payload

`open()` receives a string. Parse defensively: if parsing fails or the value is not an object, use defaults. Ignore unknown keys.

```json
{
  "scope": "monitor",
  "mode": "overview",
  "workspace": 3,
  "app": "firefox",
  "query": "mail",
  "select": "address:0x55d2c1e0"
}
```

| Key | Validation | Default |
| --- | --- | --- |
| `scope` | `"monitor"` or `"all"` | `"monitor"` |
| `mode` | `"overview"`, `"app"`, `"desktop"` | `"overview"` (`"app"` if `app` is set) |
| `workspace` | integer > 0, ≤ 10 000 | active workspace |
| `app` | string ≤ 128 chars, or `"active"` | `""` |
| `query` | string ≤ 128 chars | `""` |
| `select` | `address:` + `/^0x[0-9a-fA-F]+$/` | first tile |
| `desktop` | boolean | `false` |

`"active"` resolves before the model is built, from `Hyprland.activeToplevel` (fall back to `hyprctl activewindow -j` only if the property is unavailable). If there is no active window, fall back to the default overview rather than showing an empty app grid.

Commands:

```bash
omarchy-shell shell toggle io.github.hornos.mission-control '{}'
omarchy-shell shell summon io.github.hornos.mission-control '{"app":"active"}'
omarchy-shell shell summon io.github.hornos.mission-control '{"mode":"desktop"}'
omarchy-shell shell summon io.github.hornos.mission-control '{"workspace":3,"query":"mail"}'
```

`toggle` is for keybindings; `summon` is for hot corners and gestures so a second trigger does not close the overlay.

## 5. Pure model API

Keep `OverviewModel.js` free of QML imports and Hyprland calls. Suggested exports:

```js
parsePayload(json)                         -> normalized payload
ensure0x(address) / isValidAddress(a)      -> string / bool
blockOf(id) / slotOf(id) / workspaceId(block, slot)
parseMonitorBlocks(text)                   -> { identity: block }
workspaceEntries(monitor, workspaces, merged, activeId)
windowFilter(windows, query)               -> matched windows, ranked
windowsForWorkspace(windows, id, pendingMoves)
miniWindowRects(windows, cardWidth, cardHeight, maxRects)
flattenTiles(entries)                      -> keyboard order
moveSelection(tiles, index, direction, columns)
selectionAfterRefresh(tiles, previousAddress)
resolveDrop(tile, spaceCard)               -> target workspace id or null
capturePlan(windows, scope, selected)      -> [{address, live, width, height}]
```

Why a pure model: the community overview and PR #18856 both show that the hard parts (address forms, block math, optimistic moves, selection after events) are testable without a compositor. It also keeps the QML delegate small, which matters on this GPU.

Address rule:

- Quickshell reports addresses **without** `0x`;
- `hyprctl` reports them **with** `0x`;
- normalise to lowercase `0x…` before comparing or interpolating.

## 6. Hyprland dispatches

All actions go through `Hyprland.dispatch(expression)` or `hyprctl dispatch <lua expression>`; classic dispatcher strings such as `hyprctl dispatch workspace 9` fail under `configProvider=lua`.

Use these exact forms:

| Action | Expression |
| --- | --- |
| Focus window | `hl.dsp.focus({ window = hl.get_window('address:0x…') })` |
| Focus workspace | `hl.dsp.focus({ workspace = tostring(3) })` |
| Close | `hl.dsp.window.close({ window = hl.get_window('address:0x…') })` |
| Force kill | `hl.dsp.window.kill({ window = hl.get_window('address:0x…') })` |
| Toggle float | `hl.dsp.window.float({ action = "toggle", window = hl.get_window('address:0x…') })` |
| Toggle fullscreen | `hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle", window = hl.get_window('address:0x…') })` |
| Move to workspace (silent) | `hl.dsp.window.move({ workspace = tostring(3), window = hl.get_window('address:0x…'), follow = false })` |
| Move to workspace (follow) | same without `follow = false` |
| Move to monitor | `hl.dsp.window.move({ monitor = "DP-1", window = hl.get_window('address:0x…'), follow = false })` |
| Add/remove tag | `hl.dsp.window.tag({ tag = "+name", window = hl.get_window('address:0x…') })` |
| Change workspace id | `hl.dsp.workspace.change_id({ workspace = 3, id = 4 })` |
| Focus Omarchy slot | `o.workspaces.focus(3, "eDP-1")` |

Safety: build the address in JS, validate it with `/^0x[0-9a-fA-F]+$/`, then interpolate. Never put a title, class, search term or unvalidated payload into a Lua string. Monitor names come from Hyprland but should still be quoted with `JSON.stringify(name)` and rejected if they contain quotes/newlines.

## 7. Workspaces and Spaces

Omarchy's active module is `/usr/share/omarchy/default/hypr/monitor-workspaces.lua` (not the older-looking `~/.config/hypr/monitor-workspaces.lua`, which is a stale personal copy and is not required by the current config).

- Each monitor owns a block of ten IDs: block `0` → `1–10`, block `1` → `11–20`.
- `block = Math.floor((id - 1) / 10)`, `slot = id - block * 10`.
- The bar labels the focused monitor's own workspaces `1–10`, not `11–20`.
- The block assignment is persisted at `~/.local/state/omarchy/monitors/workspaces`, one line per monitor:

  ```
  0	eDP-1	Apple Computer Inc iMac
  ```

  Fields are `block`, connector, identity (the monitor's `description`). Match identity to `Hyprland.monitors` by `description` (or `make + " " + model`), not by connector, because a dock can rename connectors.
- Unplugged monitors' workspaces are “guests” on the monitor they landed on. They are listed after own slots, with the guest's original identity or a monitor name as a badge.
- A guest workspace is focused with `hl.dsp.focus({ workspace = "<id>" })`; an own slot uses `o.workspaces.focus(slot, monitorName)` so Omarchy can reclaim it.
- Empty non-persistent workspaces disappear when they lose focus. The “new space” card should therefore switch to the first free slot rather than try to create a persistent workspace.
- There is **no** native reorder. Do not fake it by moving windows. Enable drag-reorder only if `o.workspaces.reorder` exists (PR #18856); otherwise the drag handle is disabled with an explanatory tooltip.

Recommended `workspaceEntries` output:

```
{ id, slot, block, kind: "own"|"guest"|"new", monitor, windows, occupied }
```

Sort own slots first, then guests by id, then exactly one `new` slot if a free slot exists.

## 8. Capture policy

The target machine has an Intel HD 3000 and an AMD Turks GPU; live captures for every tile are not acceptable.

| State | Capture |
| --- | --- |
| Overview open, idle | `live: false` for every tile (`ScreencopyView` captures one frame). |
| Selected tile | May go `live: true` after a short hover dwell (150–200 ms), then stop when selection moves. |
| Quick Look | `live: true`; stop on close/back. |
| Space cards | No captures; wallpaper + mini rects. |
| Overlay closed | `captureSource: null` on every tile. |

- Size each tile with `constraintSize: Qt.size(tileWidth * dpr, tileHeight * dpr)`. Do not ask for source resolution.
- Cap the visible tiles at about 60. If there are more, prefer the focused monitor and the selected workspace, and show “+N more”.
- Use `hasContent`/`stopped` to show a themed placeholder instead of a transparent hole. `matheustimbo` documents that transparent windows punch holes through the overlay; keep each tile over a solid card background and consider `layer.enabled` for glassy windows.
- Reveal the grid only after the visible tiles have content, or after a bounded timeout (~250 ms), so the first frame is not a flash of empty cards. `OverlayWindow` already does this for geometry/scale; the plugin should do the same for captures.
- A full-screen still for the open/close zoom is optional and off when animations are disabled. Capture the target screen before the overlay is revealed; do not leave a live screen capture running while the overview is closed.

## 9. Gestures

### Safe default (4-finger up)

Add to `~/.config/hypr/input.lua`, not to a plugin file:

```lua
hl.gesture({
  fingers = 4,
  direction = "up",
  action = function()
    hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:open"))
  end,
})
```

`Service.qml` listens on `Hyprland` raw events:

```qml
Connections {
  target: Hyprland
  function onRawEvent(event) {
    if (!event || event.name !== "custom") return
    var data = String(event.data || "")
    if (data !== "io.github.hornos.mission-control:open") return
    // summon, not toggle, so a repeated event does not close the overlay
  }
}
```

This spawns no process and does not conflict with Omarchy's 4-finger left/right/down gestures.

### macOS profile (3-finger vertical, 1:1)

Hyprland 0.57 live gestures use **`start`, `update`, and `finish`** — not `end`. `start`/`update` receive a table with `delta.x`, `delta.y`, `fingers`, `time_ms`, `type`; `finish` receives `cancelled`, `time_ms`, `type`.

```lua
-- macOS profile only: these replace Omarchy's qconsole/menu gestures.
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

- `hl.dsp.event(name)` only takes one string, so encode the delta in the event name. QML receives it as `event.data`.
- Keep a 45 ms release timer as a fallback anyway: an occasional missed `finish` must not leave the overlay tracking forever.
- While tracking, set `OverlayWindow.shownKeyboardFocus: WlrKeyboardFocus.None`; changing keyboard focus mid-gesture can stop Hyprland delivering updates. Take keyboard focus on `finish`.
- Settle from finger velocity, not just position. Use `Style.duration()` so reduced-motion users get an instant settle.
- Install instructions must say the macOS profile disables the 3-finger up (AI console) and 3-finger down (Omarchy menu) gestures. The safe default does not.

## 10. Hot corners

Use one 3–4 px `PanelWindow` per configured corner per screen:

```qml
PanelWindow {
  screen: modelData
  anchors { top: true; left: true }
  implicitWidth: 4
  implicitHeight: 4
  color: "transparent"
  exclusionMode: ExclusionMode.Ignore
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    property bool armed: true
    onEntered: if (armed) dwell.restart()
    onExited: { dwell.stop(); armed = true }
    onClicked: { dwell.stop(); armed = false; root.trigger("overview") }
  }
  Timer {
    id: dwell
    interval: root.dwellMs
    onTriggered: {
      if (!parent.containsMouse || !parent.armed) return
      parent.armed = false
      root.trigger(root.cornerAction)
    }
  }
}
```

- Default: top-left = `overview`, other corners `off`.
- Actions: `overview`, `app`, `desktop`, `off`.
- Use `shell.summon(id, payload)`; if `shell.isPluginOpen(id)` is true, do nothing.
- The timer only exists while the pointer is in the corner; no polling.

## 11. Show Desktop

### v1: visual

- Resolve the wallpaper with `readlink -f ~/.local/state/omarchy/current/background`, verify the result is a regular file with an image suffix, and display it under a dark scrim.
- Draw the Spaces bar and a small “Show Desktop · click or Esc to return” chip.
- Any click, `Esc`, the shortcut or the hot corner returns to the overlay/desktop.
- No tags, no moves, no recovery.

### Stretch: true hide

Mirror Omarchy's minimize convention, not a new one:

- Tag each hidden window `+omarchy-mc-desktop` and `+omarchy-mc-desktop-from-<workspaceId>`.
- Move it to `special:mission-control-desktop` with `follow = false`.
- Restore by reading the `omarchy-mc-desktop-from-*` tag, moving each window back with `follow = false`, then removing both tags.
- On service startup, scan for `omarchy-mc-desktop` windows. If tags exist but the overlay is not showing, restore them; this handles a shell crash while Show Desktop was active.
- Skip fullscreen windows, windows already on special workspaces, and pinned/floating dialogs that make no sense to hide.
- Never hide windows without a visible exit affordance.

## 12. Settings

Use `~/.config/omarchy/mission-control.json`, not `shell.json` internals:

```json
{
  "version": 1,
  "gesture": "four-finger-up",
  "hotCorners": {
    "topLeft": "overview",
    "topRight": "off",
    "bottomLeft": "off",
    "bottomRight": "off"
  },
  "capture": {
    "mode": "static",
    "liveSelected": true,
    "maxTiles": 60
  },
  "showDesktop": "visual",
  "defaultScope": "monitor",
  "showMinimized": true
}
```

Read it with `FileView`/`Quickshell.Io` plus a JSON parse; validate every value against an allow-list and fall back per key, not for the whole file. Never write user titles or window data into this file. Writes should be atomic (write temp, rename) and only when the user changes a setting.

## 13. Keyboard

`Keys.onPressed` on the overlay's focus item, not a global grab:

| Key | Action |
| --- | --- |
| arrows / `hjkl` | move selection |
| `Tab` / `Shift+Tab` | next/previous |
| `1`–`9`, `0` | jump to slot 1–10 |
| `Enter` | focus selected window, or switch to selected space |
| `Space` | Quick Look |
| `Esc` | Quick Look → search → close |
| `/` or printable | search |
| `x` / `m` / `f` / `d` / `a` / `?` | close, minimize, float, desktop, app expose, help |

Set `event.accepted = true` for every handled key so typing never leaks to the focused application. Do not use `Text.AutoText` anywhere: window titles are attacker-controlled. Use `Text.PlainText`, and clamp displayed titles (~120 chars) and search terms (~128 chars).

## 14. Testing commands

```bash
cd ~/omarchy-mission-control
omarchy plugin validate .
command -v qmllint >/dev/null && qmllint Overview.qml Service.qml components/*.qml
node --test test/

# local development: the shell only loads plugins from its config directory,
# and the folder must not contain symlinks
mkdir -p ~/.config/omarchy/plugins
rm -rf ~/.config/omarchy/plugins/io.github.hornos.mission-control
cp -r . ~/.config/omarchy/plugins/io.github.hornos.mission-control
omarchy plugin enable io.github.hornos.mission-control
omarchy-shell shell listPlugins
omarchy-shell shell toggle io.github.hornos.mission-control '{}'

# once published: omarchy plugin add https://github.com/hornos/omarchy-mission-control.git --enable --yes
```

Manual checks:

- open from keybind, 4-finger up, top-left hot corner;
- 0, 1, 20 and 60 windows; empty spaces; guests; minimized; fullscreen; grouped windows;
- two monitors, unplug/replug while open;
- theme switch, animations off, RTL language, fractional scale;
- drag a tile to a space that Hyprland rejects, and confirm the tile returns;
- shell restart while Show Desktop is active (stretch mode);
- open/close 50 times and compare `drm-resident-gtt` and RSS;
- confirm no `ScreencopyView.captureSource`, timers or child processes remain while closed.

Regression script outline:

```bash
# open, assert overlay is open
omarchy-shell shell summon io.github.hornos.mission-control '{}'
# focus a known window through the overlay's own action
# move a known window to workspace 2, then verify with hyprctl clients -j
# close, assert shell.isPluginOpen(...) is false
```

## 15. Packaging and attribution

- MIT `LICENSE` for the new plugin. Keep the copyright line neutral or the author's.
- `NOTICE.md` lists adapted files and their MIT notices: `community.window-overview` (model patterns), `prov4/omarchy-mission-control` (hot-corner/payload patterns), Omarchy/PR #18856 (workspace model and host conventions), `matheustimbo/omarchy-overview` (gesture/zoom patterns).
- Do not copy from `dragosol/hyprdrive-omarchy` (GPL-3.0) or `sehoon123/omarchy-overview` (no licence).
- README should state the plugin id, minimum Omarchy/Hyprland versions, how to bind the key, how to opt into the macOS gesture profile, and the known limitations (no Dashboard, no native reorder until upstream, visual Show Desktop by default).

## 16. Known sharp edges

| Edge | Handling |
| --- | --- |
| `open(payloadJson)` receives `""` on a plain summon | Parse to `{}`, never `JSON.parse("")` unguarded. |
| Root `opened` and host `openPanelIds` disagree | Always close through `shell.hide()`; never set `opened = false` alone. |
| Quickshell addresses lack `0x` | Normalise before comparing and dispatching. |
| Address injected into Lua | Validate hex first; escape monitor names with `JSON.stringify`. |
| Stale `~/.config/hypr/monitor-workspaces.lua` | Do not read it; the active module and state live under `/usr/share/omarchy/default/hypr` and `~/.local/state/omarchy/monitors`. |
| Workspace modes (`floating`) | A workspace's mode is saved in `~/.local/state/omarchy/workspace-layouts/<id>.lua`; moving windows out of a floating workspace should not assume they were tiled. |
| `ScreencopyView` on glassy windows | Put each tile over an opaque card background; transparent pixels can punch through the overlay. |
| Live gesture `finish` | 0.57 uses `finish`; keep the 45 ms timer only as a fallback. |
| Overlay GPU growth | One `keepLoaded` overlay; static captures; null sources on close. |
| Reorder | Do not emulate it with window moves; gate on `o.workspaces.reorder`. |
