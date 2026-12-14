# Omarchy Mission Control

A macOS Mission Control-style overview for the [Omarchy](https://omarchy.org/) shell: every window on the desktop as a thumbnail, a Spaces bar for switching and arranging workspaces, app-specific window views, Show Desktop, Quick Look, hot corners, and a trackpad gesture.

**Status: implemented and running.** The plugin exists as `io.github.hornos.mission-control` and loads in the Omarchy shell on this machine (Omarchy 4.6.1, Hyprland 0.57.2 Lua config, Quickshell 0.3.2, one 1920×1080 `eDP-1`, Intel Sandy Bridge iGPU + AMD Turks dGPU). The model layer has 34 passing unit tests; the overlay, app exposé, Show Desktop, Quick Look, hot corner, search, keyboard navigation and window actions were verified live with zero QML errors.

## Install

```bash
omarchy plugin add https://github.com/hornos/omarchy-mission-control.git --enable
```

Then restart the shell so the keep‑loaded overlay mounts (`omarchy restart shell`). See [Usage](#use) for how to open it.

## Runtime layout

| File | Role |
| --- | --- |
| `manifest.json` | `overlay` + `service`, `keepLoaded: true` |
| `Overview.qml` | The overlay surface (spaces bar, window grid, search, Quick Look, desktop mode, toasts) |
| `Service.qml` | Hot corners, gesture/custom-event bridge, Show Desktop crash recovery |
| `model/OverviewModel.js` | Pure model: payload, block/slot math, filtering, layout, capture plan |
| `model/Dispatch.js` | Validated Hyprland Lua dispatch builders |
| `model/Settings.js` | Defaults + validation for `~/.config/omarchy/mission-control.json` |
| `i18n/en.json` | English strings (Omarchy falls back to English for other languages) |

## Development (local checkout)

```bash
omarchy plugin validate .
node --test test/          # 34 model/dispatch/settings tests
# Live-test from this folder (no push): copy into the plugins dir and enable.
DEST=~/.config/omarchy/plugins/io.github.hornos.mission-control
mkdir -p "$DEST" && cp -r manifest.json Overview.qml Service.qml model i18n "$DEST"/
omarchy plugin enable io.github.hornos.mission-control
```

Because the overlay is `keepLoaded`, editing `Overview.qml` needs a shell restart to recompile it (`omarchy restart shell`); `Service.qml` and the model files reload on save.

## Use

```bash
omarchy-shell shell summon io.github.hornos.mission-control '{}'
omarchy-shell shell summon io.github.hornos.mission-control '{"app":"active"}'
omarchy-shell shell summon io.github.hornos.mission-control '{"mode":"desktop"}'
omarchy-shell shell summon io.github.hornos.mission-control '{"workspace":3,"query":"mail"}'
```

Suggested keybind (Hyprland Lua, in `~/.config/hypr/bindings.lua` — uses `hl.dsp.event` for instant zero-subprocess toggling) and safe gesture:

```lua
o.bind("F3", "Mission Control", hl.dsp.event("io.github.hornos.mission-control:toggle"))
o.bind("CTRL + UP", "Mission Control", hl.dsp.event("io.github.hornos.mission-control:toggle"))
o.bind("CTRL + DOWN", "App Exposé", hl.dsp.event("io.github.hornos.mission-control:toggle-app"))

hl.gesture({
  fingers = 4, direction = "up",
  action = function() hl.dispatch(hl.dsp.event("io.github.hornos.mission-control:open")) end,
})
```

Keyboard while open: arrows/`hjkl` move, `Enter` focus, `Space` Quick Look, `x`/`m`/`f` close/minimize/float, `d` Show Desktop, `a` app exposé, `w` (or the **All apps** button) back to all windows, `g` scope, `1`–`0` preview a space (press again to switch), `Esc` back out, type to search.

### Spaces

The Spaces bar mirrors Omarchy's default: the focused monitor's **first five slots (1–5) always show, empty included**, sized to fit the full width so every space is visible at once, then any higher occupied workspaces, then guest spaces from an unplugged monitor. Each card shows its **workspace layout mode as a glyph beside the number** (floating `󰔶`, scrolling `󰝥`, tiled `󱓻`), read with the same precedence as Omarchy's bar.

- **Click a space** → previews that space's windows in the grid (a `Preview` badge marks the card). Nothing switches yet.
- **Click it again / double‑click / press its number twice** → actually switch to it.
- **`⟲ All windows`** (footer) or **`Esc`** → leave the preview and show the whole overview.
- **New space:** once 1–5 are all occupied a `+` card appears for slot 6; switching to any empty slot creates it in Hyprland (and an empty slot you leave is garbage‑collected, like the bar).

Open a specific space's preview directly: `omarchy-shell shell summon io.github.hornos.mission-control '{"workspace":3}'`.

Settings live in `~/.config/omarchy/mission-control.json` (hot corners, capture budget, live-selected, scope, gesture profile). Defaults are safe: static captures, top-left hot corner opens the overview.

## What is implemented vs. deferred

Implemented: all-windows overview, Spaces bar (own/guest/new, Omarchy block labels), app exposé via payload + chips, visual Show Desktop, Quick Look, window actions (focus/close/minimize/float/fullscreen/move-to-space/move-to-monitor), drag-a-window-onto-a-space, hot corners, keybind + 4-finger gesture event bridge, static-first capture policy, settings validation, and Show Desktop crash recovery in the service.

Deferred by design (see [`docs/PLAN.md`](docs/PLAN.md) §6.3): **workspace reorder** — the plugin detects and defers to upstream `o.workspaces.reorder` (PR #18856) rather than faking it by moving windows. **True-hide Show Desktop** is a documented stretch (the recovery code path is in place; the visual mode is the default). Per-space wallpapers and Dashboard remain out of scope.

## Documents

| Document | What is in it |
| --- | --- |
| [`docs/PLAN.md`](docs/PLAN.md) | Feature map from the Mission Control guide, recommended architecture, phases, performance budget, risks, and open decisions |
| [`docs/PRIOR-ART.md`](docs/PRIOR-ART.md) | The Omarchy overview/mission-control landscape, PR review, licences, and exactly what can be reused from each project |
| [`docs/IMPLEMENTATION-NOTES.md`](docs/IMPLEMENTATION-NOTES.md) | Concrete file layout, manifest, IPC payload, Hyprland dispatch snippets, gesture config, capture policy, and test commands |

## The short version

Build a new third-party shell plugin with the id `io.github.hornos.mission-control`, reusing the MIT-licensed parts of [`community.window-overview`](https://github.com/devmobasa/omarchy-window-overview), [`prov4/omarchy-mission-control`](https://github.com/prov4/omarchy-mission-control), the open Omarchy PR [#18856](https://github.com/omacom/omarchy/pull/18856), and [`matheustimbo/omarchy-overview`](https://github.com/matheustimbo/omarchy-overview).

What none of them have together:

- A real **Spaces bar** with Omarchy's per-monitor workspace blocks, empty slots, switching, and window drag-to-space.
- **App Exposé** through an IPC payload (`{"app":"firefox"}` or `{"app":"active"}`).
- **Show Desktop** without disturbing window state.
- **Quick Look** of a selected window.
- **Window actions** (focus, close, minimize, quit, float, move to space).
- A **performance-first capture policy** for weak GPUs: static by default, live only for the selected tile, one long-lived overlay.

The plan deliberately does **not** fake features Hyprland cannot support (per-space wallpapers, macOS-style reordering, fullscreen apps as separate Spaces). Those are documented as limitations or stretch goals.
