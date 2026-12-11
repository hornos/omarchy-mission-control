#!/bin/sh
# Print each numeric workspace's layout mode as "<id>\t<mode>", one per line.
#
# Mirrors the precedence of omarchy-hyprland-workspace-layout-current:
#   per-workspace saved layout file  >  default layout  >  Hyprland tiledLayout.
# Modes are "dwindle", "floating", or "scrolling". Kept as a standalone file so
# the QML layer can invoke it with a fixed argv (no shell-string escaping).

md="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/workspace-layouts"
def="$(omarchy-hyprland-workspace-layout-default 2>/dev/null)"
[ -n "$def" ] || def="dwindle"

# id + tiled layout for every numeric workspace.
hyprctl workspaces -j 2>/dev/null |
    jq -r '.[] | select(.id|type=="number") | "\(.id)\t\(.tiledLayout // "dwindle")"' |
    while IFS='	' read -r id tiled; do
        [ -n "$id" ] || continue
        m=""
        if [ -f "$md/$id.lua" ]; then
            # o.workspace_mode({ workspace = "1", mode = "floating" })
            # split on double-quote -> field 4 is the mode.
            m="$(cut -d'"' -f4 "$md/$id.lua" 2>/dev/null)"
        fi
        [ -n "$m" ] || m="$def"
        printf '%s\t%s\n' "$id" "$m"
    done
