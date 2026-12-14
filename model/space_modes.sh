#!/bin/sh
# Print each workspace's layout mode as "<id>\t<mode>", one per line, plus
# "default\t<mode>" for empty spaces that have no saved file yet.
#
# Mirrors the precedence of omarchy-hyprland-workspace-layout-current:
#   per-workspace saved layout file  >  default layout  >  Hyprland tiledLayout.
# Modes are "dwindle", "floating", or "scrolling". Kept as a standalone file so
# the QML layer can invoke it with a fixed argv (no shell-string escaping).

md="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/workspace-layouts"
def="$(omarchy-hyprland-workspace-layout-default 2>/dev/null)"
[ -n "$def" ] || def="dwindle"

printf 'default\t%s\n' "$def"

# Saved per-workspace overrides (covers empty spaces that have a saved layout).
if [ -d "$md" ]; then
    for f in "$md"/*.lua; do
        [ -f "$f" ] || continue
        base="$(basename "$f" .lua)"
        case "$base" in
            *[!0-9]*|"") continue ;;
        esac
        m="$(cut -d'"' -f4 "$f" 2>/dev/null)"
        [ -n "$m" ] && printf '%s\t%s\n' "$base" "$m"
    done
fi

# Live workspaces (may carry a tiledLayout like scrolling without a saved file).
hyprctl workspaces -j 2>/dev/null |
    jq -r '.[] | select(.id|type=="number") | "\(.id)\t\(.tiledLayout // "dwindle")"' |
    while IFS='	' read -r id tiled; do
        [ -n "$id" ] || continue
        m=""
        if [ -f "$md/$id.lua" ]; then
            m="$(cut -d'"' -f4 "$md/$id.lua" 2>/dev/null)"
        fi
        [ -n "$m" ] || m="${tiled:-$def}"
        printf '%s\t%s\n' "$id" "$m"
    done
