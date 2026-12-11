import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.Commons
import "model/Settings.js" as Settings
import "model/Dispatch.js" as Dispatch
import "model/OverviewModel.js" as Model

// Mission Control service — the always-on half of the plugin.
//
// Responsibilities:
//   * hot-corner surfaces (one per configured corner per screen)
//   * the Hyprland custom-event bridge the trackpad gestures dispatch to
//   * startup recovery for a true-hide Show Desktop that never restored
//
// It never paints a window except the invisible corner zones, and it holds no
// timers beyond the short hot-corner dwell. Summoning goes through shell.summon
// so a repeated trigger does not toggle the overlay closed.
Item {
  id: service

  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null
  readonly property string pluginId: (manifest && manifest.id)
    ? String(manifest.id) : "io.github.hornos.mission-control"

  readonly property string settingsPath: Quickshell.env("HOME") + "/.config/omarchy/mission-control.json"
  WatchedFile {
    id: settingsFile
    path: service.settingsPath
    onTextChanged: settingsCache.values = Settings.parse(settingsFile.text)
  }
  QtObject {
    id: settingsCache
    property var values: Settings.cloneDefaults()
  }
  Component.onCompleted: {
    settingsCache.values = Settings.parse(settingsFile.text)
    service.recoverDesktop()
    service.refreshModes()
  }

  // ---- workspace layout modes (warm before the overlay opens) --------------
  //
  // The Spaces bar shows each space's mode as a glyph. The overlay is transient,
  // so the map lives here in the always-loaded service and is kept fresh on the
  // Hyprland events that can change a workspace's layout: creation/destroy/move,
  // config reload, and a focus switch (mode files are written lazily). The
  // overlay reads service.modeById, so the symbol is already correct on open.
  property var modeById: ({})

  Process {
    id: modesProc
    // Same precedence as omarchy-hyprland-workspace-layout-current:
    // per-workspace saved layout file -> default layout -> Hyprland tiledLayout.
    command: ["bash", "-c",
      'md="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/workspace-layouts"; ' +
      'def="$(omarchy-hyprland-workspace-layout-default 2>/dev/null)"; ' +
      'hyprctl workspaces -j | jq -r \'.[] | select(.id|type=="number") | "\(.id) \(.tiledLayout // "dwindle")"\' | ' +
      'while read -r id tiled; do m=""; ' +
      '[ -f "$md/$id.lua" ] && m="$(sed -n \'s/.*mode = "\\([a-z]*\\)".*/\\1/p\' "$md/$id.lua" 2>/dev/null)"; ' +
      '[ -z "$m" ] && m="$def"; printf \'%s\\t%s\\n\' "$id" "${m:-$tiled}"; done']
    stdout: StdioCollector {
      onStreamFinished: {
        var map = ({})
        var lines = String(text || "").split("\n")
        for (var i = 0; i < lines.length; i++) {
          var parts = lines[i].split("\t")
          if (parts.length === 2 && parts[0]) map[parts[0]] = parts[1]
        }
        service.modeById = map
      }
    }
  }

  // Debounce bursts of workspace events into one batched read.
  Timer {
    id: modesTimer
    interval: 150
    onTriggered: modesProc.running = true
  }
  function refreshModes() { modesTimer.restart() }

  // Nerd Font glyphs matching the Omarchy bar's modeGlyph().
  function modeFor(id) {
    var m = service.modeById[String(id)]
    return (m === "scrolling" || m === "floating" || m === "dwindle") ? m : "dwindle"
  }
  function modeGlyph(mode) {
    if (mode === "scrolling") return "󰝥"
    if (mode === "floating") return "󰔶"
    return "󱓻"
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (!event) return
      var name = String(event.name || "")
      // Anything that can create/destroy a workspace, move it between monitors,
      // change which workspace is active, or rewrite a mode file.
      if (name === "createworkspace" || name === "destroyworkspace"
          || name === "moveworkspacev2" || name === "configreloaded"
          || name === "workspacev2" || name === "openwindow" || name === "closewindow"
          || name === "changeworkspaceid")
        service.refreshModes()
    }
  }

  // ---- trigger helpers ----------------------------------------------------
  function trigger(action) {
    var payload = "{}"
    if (action === "app") payload = "{\"app\":\"active\"}"
    else if (action === "desktop") payload = "{\"mode\":\"desktop\"}"
    if (service.shell && typeof service.shell.summon === "function") {
      if (typeof service.shell.isPluginOpen === "function" && service.shell.isPluginOpen(service.pluginId))
        return
      service.shell.summon(service.pluginId, payload)
    }
  }

  function toggle() {
    if (service.shell && typeof service.shell.toggle === "function")
      service.shell.toggle(service.pluginId, "{}")
  }

  // ---- hot corners --------------------------------------------------------
  property var cornerMap: ({
    topLeft: { top: true, left: true, right: false, bottom: false },
    topRight: { top: true, right: true, left: false, bottom: false },
    bottomLeft: { bottom: true, left: true, top: false, right: false },
    bottomRight: { bottom: true, right: true, top: false, left: false }
  })
  readonly property variant cornerNames: ["topLeft", "topRight", "bottomLeft", "bottomRight"]

  function cornerAction(name) {
    return String(settingsCache.values.hotCorners[name] || "off")
  }

  // Flat screens × corners model. A `Variants` (not a Repeater) instantiates
  // one child Window per entry — a Repeater cannot host Window delegates
  // (Windows are not Items), which is why the earlier version failed to load.
  readonly property var cornerModel: {
    var screens = Quickshell.screens || []
    var out = []
    for (var s = 0; s < screens.length; s++) {
      for (var c = 0; c < cornerNames.length; c++) {
        var name = cornerNames[c]
        var action = cornerAction(name)
        if (action === "off") continue
        out.push({ screen: screens[s], corner: name, action: action, edges: cornerMap[name] })
      }
    }
    return out
  }

  Variants {
    model: service.cornerModel
    PanelWindow {
      id: corner
      required property var modelData
      readonly property var info: modelData
      visible: true
      screen: info.screen

      implicitWidth: 4
      implicitHeight: 4
      color: "transparent"
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.namespace: service.pluginId + ".corner." + info.corner
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

      anchors {
        top: info.edges.top
        bottom: info.edges.bottom
        left: info.edges.left
        right: info.edges.right
      }

      MouseArea {
        id: hot
        anchors.fill: parent
        hoverEnabled: true
        property bool armed: true
        onEntered: if (armed) dwell.restart()
        onExited: { dwell.stop(); hot.armed = true }
        onClicked: { dwell.stop(); hot.armed = false; service.trigger(corner.info.action) }
      }
      Timer {
        id: dwell
        interval: service.settingsCache.values.hotCornerDwellMs
        onTriggered: {
          if (!hot.containsMouse || !hot.armed) return
          hot.armed = false
          service.trigger(corner.info.action)
        }
      }
    }
  }

  // ---- gesture / custom-event bridge --------------------------------------
  //
  // input.lua dispatches hl.dsp.event("<id>:<verb>"). Quickshell surfaces these
  // as Hyprland raw events named "custom" with data "<id>:<verb>". Simple verbs
  // (open/toggle/desktop/app) summon here; the live-gesture phases
  // (start/update/finish) are handled by the overlay itself, which shares this
  // service instance and listens for the same events.
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (!event || String(event.name) !== "custom") return
      var data = String(event.data || "")
      var prefix = service.pluginId + ":"
      if (data.indexOf(prefix) !== 0) return
      var verb = data.substring(prefix.length).split(":")[0]
      if (verb === "open") service.trigger("overview")
      else if (verb === "toggle") service.toggle()
      else if (verb === "desktop") service.trigger("desktop")
      else if (verb === "app") service.trigger("app")
    }
  }

  // ---- true-hide Show Desktop recovery ------------------------------------
  //
  // If a previous shell session hid windows to a special workspace and crashed,
  // those windows still carry the omarchy-mc-desktop tag. On startup, restore
  // them so nothing is stranded.
  Process {
    id: desktopScan
    command: ["hyprctl", "clients", "-j"]
    stdout: StdioCollector {
      onStreamFinished: service.restoreHiddenClients(text)
    }
  }
  function recoverDesktop() { desktopScan.running = true }

  function restoreHiddenClients(raw) {
    var data = []
    try { data = JSON.parse(String(raw || "[]")) } catch (e) { return }
    if (!Array.isArray(data)) return
    var restored = 0
    for (var i = 0; i < data.length; i++) {
      var c = data[i]
      var tags = Array.isArray(c && c.tags) ? c.tags : []
      var hidden = tags.indexOf("omarchy-mc-desktop") >= 0
      if (!hidden) continue
      var origin = 0
      for (var t = 0; t < tags.length; t++) {
        var m = String(tags[t]).match(/^omarchy-mc-desktop-from-(\d+)$/)
        if (m) origin = Number(m[1])
      }
      if (origin > 0 && c && c.address) {
        Hyprland.dispatch(Dispatch.moveWindowToWorkspace(c.address, origin, false))
        Hyprland.dispatch(Dispatch.tagWindow(c.address, "omarchy-mc-desktop", false))
        Hyprland.dispatch(Dispatch.tagWindow(c.address, "omarchy-mc-desktop-from-" + origin, false))
        restored++
      }
    }
    if (restored > 0)
      console.log("Mission Control: restored " + restored + " window(s) from an interrupted Show Desktop")
  }
}
