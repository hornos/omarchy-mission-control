// Hyprland dispatch-expression builders for Mission Control.
//
// Hyprland 0.57 runs Lua config, so classic dispatcher strings ("workspace 3")
// fail; every action is a Lua expression run through Hyprland.dispatch(). This
// module is pure (no QML, no Hyprland import) so it can be unit-tested with
// node and so every expression the plugin sends the compositor lives in one
// auditable place.
//
// Security rule: never interpolate an unvalidated value into a Lua string.
// Addresses are normalised to 0x-hex and rejected otherwise; monitor names and
// tags are restricted to a safe allow-list and rejected otherwise. Every
// builder returns "" when its input is unsafe, and the caller must not dispatch
// an empty string.

// Normalise an address to lowercase 0x-prefixed hex. Quickshell reports
// addresses without the 0x; hyprctl reports them with it.
function ensure0x(address) {
  var value = String(address == null ? "" : address).trim().toLowerCase()
  if (value.length === 0) return ""
  return value.indexOf("0x") === 0 ? value : "0x" + value
}

function isValidAddress(address) {
  return /^0x[0-9a-f]+$/.test(ensure0x(address))
}

// A Lua window selector, or "" if the address is not a clean hex pointer.
function windowSelector(address) {
  var addr = ensure0x(address)
  if (!isValidAddress(addr)) return ""
  return "hl.get_window('address:" + addr + "')"
}

function isValidWorkspaceId(id) {
  var n = Number(id)
  return isFinite(n) && Number.isInteger(n) && n > 0 && n <= 100000
}

// Hyprland connector names are ASCII (eDP-1, DP-2, HDMI-A-1, DAIJ-1...). Any
// other character is rejected outright rather than escaped, so a hostile class
// or payload can never reach a quoted Lua string.
function safeMonitorName(name) {
  var value = String(name == null ? "" : name)
  return /^[A-Za-z0-9._-]{1,32}$/.test(value) ? value : ""
}

function safeTag(tag) {
  var value = String(tag == null ? "" : tag)
  return /^[A-Za-z0-9:_-]{1,64}$/.test(value) ? value : ""
}

// ---- window actions -------------------------------------------------------

function focusWindow(address) {
  var sel = windowSelector(address)
  return sel === "" ? "" : "hl.dsp.focus({ window = " + sel + " })"
}

function closeWindow(address) {
  var sel = windowSelector(address)
  return sel === "" ? "" : "hl.dsp.window.close({ window = " + sel + " })"
}

function killWindow(address) {
  var sel = windowSelector(address)
  return sel === "" ? "" : "hl.dsp.window.kill({ window = " + sel + " })"
}

function raiseWindow(address) {
  var sel = windowSelector(address)
  return sel === "" ? "" : "hl.dsp.window.alter_zorder({ window = " + sel + ", mode = \"top\" })"
}

function toggleFloat(address) {
  var sel = windowSelector(address)
  return sel === "" ? "" : "hl.dsp.window.float({ action = \"toggle\", window = " + sel + " })"
}

function toggleFullscreen(address) {
  var sel = windowSelector(address)
  return sel === "" ? "" : "hl.dsp.window.fullscreen({ mode = \"fullscreen\", action = \"toggle\", window = " + sel + " })"
}

function centerWindow(address) {
  var sel = windowSelector(address)
  return sel === "" ? "" : "hl.dsp.window.center({ window = " + sel + " })"
}

function tagWindow(address, tag, enabled) {
  var sel = windowSelector(address)
  var safe = safeTag(tag)
  if (sel === "" || safe === "") return ""
  return "hl.dsp.window.tag({ tag = \"" + (enabled ? "+" : "-") + safe + "\", window = " + sel + " })"
}

// Move a window to a numbered workspace. follow defaults to false (silent
// move); pass true to focus the destination too.
function moveWindowToWorkspace(address, workspaceId, follow) {
  var sel = windowSelector(address)
  if (sel === "" || !isValidWorkspaceId(workspaceId)) return ""
  var parts = "workspace = tostring(" + Number(workspaceId) + "), window = " + sel
  if (follow === true) {
    // default behaviour follows; say so explicitly for clarity
    parts += ", follow = true"
  } else {
    parts += ", follow = false"
  }
  return "hl.dsp.window.move({ " + parts + " })"
}

function moveWindowToMonitor(address, monitorName, follow) {
  var sel = windowSelector(address)
  var mon = safeMonitorName(monitorName)
  if (sel === "" || mon === "") return ""
  var parts = "monitor = \"" + mon + "\", window = " + sel
  parts += follow === true ? ", follow = true" : ", follow = false"
  return "hl.dsp.window.move({ " + parts + " })"
}

// ---- workspace actions ----------------------------------------------------

function focusWorkspaceId(workspaceId) {
  if (!isValidWorkspaceId(workspaceId)) return ""
  return "hl.dsp.focus({ workspace = tostring(" + Number(workspaceId) + ") })"
}

// Omarchy's slot-aware focus (reclaims guests, respects per-monitor blocks).
// Falls back to plain focus if the caller only has a raw id.
function focusOmarchySlot(slot, monitorName) {
  var n = Number(slot)
  var mon = safeMonitorName(monitorName)
  if (!isFinite(n) || !Number.isInteger(n) || n < 1 || n > 10 || mon === "") return ""
  return "o.workspaces.focus(" + n + ", \"" + mon + "\")"
}

function changeWorkspaceId(workspaceId, newId) {
  if (!isValidWorkspaceId(workspaceId) || !isValidWorkspaceId(newId)) return ""
  return "hl.dsp.workspace.change_id({ workspace = " + Number(workspaceId) + ", id = " + Number(newId) + " })"
}

// ---- Omarchy minimise convention -----------------------------------------
//
// Mirrors /usr/share/omarchy/bin/omarchy-hyprland-window-minimize: a minimized
// window waits on special:minimized and carries an
// omarchy-minimized-from-<workspace> tag so the dock can restore it. The dock
// reads those tags, so we reuse them rather than inventing our own.

function minimizeTag(workspaceId) {
  return "omarchy-minimized-from-" + Number(workspaceId)
}

// Returns an ordered list of dispatch strings to minimise `address` that lives
// on numbered workspace `fromWorkspace`. Empty list if inputs are unsafe or the
// window is not on a normal workspace.
function minimizeWindow(address, fromWorkspace) {
  var n = Number(fromWorkspace)
  if (!isValidAddress(address) || !isValidWorkspaceId(n)) return []
  return [
    tagWindow(address, minimizeTag(n), true),
    "hl.dsp.window.move({ workspace = \"special:minimized\", window = " + windowSelector(address) + ", follow = false })"
  ].filter(function (s) { return s !== "" })
}

// Restore a minimized window to `toWorkspace` and clear its minimize tags for
// every source workspace (only the matching tag exists, but clearing the common
// pattern keeps state tidy). The dock uses follow-on-move; we follow here too.
function restoreWindow(address, toWorkspace) {
  var n = Number(toWorkspace)
  if (!isValidAddress(address) || !isValidWorkspaceId(n)) return []
  return [
    "hl.dsp.window.move({ workspace = tostring(" + n + "), window = " + windowSelector(address) + " })",
    tagWindow(address, minimizeTag(n), false)
  ].filter(function (s) { return s !== "" })
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    ensure0x: ensure0x,
    isValidAddress: isValidAddress,
    windowSelector: windowSelector,
    isValidWorkspaceId: isValidWorkspaceId,
    safeMonitorName: safeMonitorName,
    safeTag: safeTag,
    focusWindow: focusWindow,
    closeWindow: closeWindow,
    killWindow: killWindow,
    raiseWindow: raiseWindow,
    toggleFloat: toggleFloat,
    toggleFullscreen: toggleFullscreen,
    centerWindow: centerWindow,
    tagWindow: tagWindow,
    moveWindowToWorkspace: moveWindowToWorkspace,
    moveWindowToMonitor: moveWindowToMonitor,
    focusWorkspaceId: focusWorkspaceId,
    focusOmarchySlot: focusOmarchySlot,
    changeWorkspaceId: changeWorkspaceId,
    minimizeTag: minimizeTag,
    minimizeWindow: minimizeWindow,
    restoreWindow: restoreWindow
  }
}
