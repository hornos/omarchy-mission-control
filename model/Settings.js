// Settings defaults, validation and merge for Mission Control.
//
// The plugin owns ~/.config/omarchy/mission-control.json. Third-party plugins
// get no settings API from shell.json, so this is a small, self-contained
// validated file: unknown keys are ignored, invalid values fall back per key,
// and numbers are clamped. Pure (no QML) so it is testable.

var DEFAULTS = {
  version: 1,
  defaultScope: "monitor",
  showSpecialWorkspaces: false,
  showMinimizedWindows: true,
  maxCapturedTiles: 60,
  liveSelectedTile: true,
  liveQuickLook: true,
  frostedGlass: true,
  glassBlur: 0.6,
  glassDim: 0.32,
  hotCorners: {
    topLeft: "overview",
    topRight: "off",
    bottomLeft: "off",
    bottomRight: "off"
  },
  hotCornerDwellMs: 120,
  showDesktopMode: "visual",
  gestureProfile: "safe",
  enableMiddleClickClose: false
}

var CORNERS = ["topLeft", "topRight", "bottomLeft", "bottomRight"]
var CORNER_ACTIONS = ["overview", "app", "desktop", "off"]
var SCOPES = ["monitor", "all"]
var DESKTOP_MODES = ["visual", "hide"]
var GESTURES = ["safe", "macos", "off"]

function number(value, min, max, fallback) {
  var n = Number(value)
  if (!isFinite(n)) return fallback
  n = Math.floor(n)
  if (n < min) return min
  if (n > max) return max
  return n
}

// Fractional clamp for 0..1-ish float settings (blur strength, dim).
function fraction(value, min, max, fallback) {
  var n = Number(value)
  if (!isFinite(n)) return fallback
  if (n < min) return min
  if (n > max) return max
  return n
}

function boolean(value, fallback) {
  if (value === true || value === false) return value
  if (value === "true") return true
  if (value === "false") return false
  return fallback
}

function pick(value, allowed, fallback) {
  var v = String(value == null ? "" : value)
  return allowed.indexOf(v) >= 0 ? v : fallback
}

// Merge an untrusted parsed object onto a fresh copy of the defaults.
function merge(raw) {
  var src = (raw && typeof raw === "object" && !Array.isArray(raw)) ? raw : {}
  var out = {
    version: 1,
    defaultScope: pick(src.defaultScope, SCOPES, DEFAULTS.defaultScope),
    showSpecialWorkspaces: boolean(src.showSpecialWorkspaces, DEFAULTS.showSpecialWorkspaces),
    showMinimizedWindows: boolean(src.showMinimizedWindows, DEFAULTS.showMinimizedWindows),
    maxCapturedTiles: number(src.maxCapturedTiles, 1, 200, DEFAULTS.maxCapturedTiles),
    liveSelectedTile: boolean(src.liveSelectedTile, DEFAULTS.liveSelectedTile),
    liveQuickLook: boolean(src.liveQuickLook, DEFAULTS.liveQuickLook),
    frostedGlass: boolean(src.frostedGlass, DEFAULTS.frostedGlass),
    glassBlur: fraction(src.glassBlur, 0, 1, DEFAULTS.glassBlur),
    glassDim: fraction(src.glassDim, 0, 0.9, DEFAULTS.glassDim),
    hotCorners: {},
    hotCornerDwellMs: number(src.hotCornerDwellMs, 0, 1000, DEFAULTS.hotCornerDwellMs),
    showDesktopMode: pick(src.showDesktopMode, DESKTOP_MODES, DEFAULTS.showDesktopMode),
    gestureProfile: pick(src.gestureProfile, GESTURES, DEFAULTS.gestureProfile),
    enableMiddleClickClose: boolean(src.enableMiddleClickClose, DEFAULTS.enableMiddleClickClose)
  }
  var corners = (src.hotCorners && typeof src.hotCorners === "object") ? src.hotCorners : {}
  for (var i = 0; i < CORNERS.length; i++) {
    var name = CORNERS[i]
    out.hotCorners[name] = pick(corners[name], CORNER_ACTIONS, DEFAULTS.hotCorners[name])
  }
  return out
}

function parse(rawText) {
  try {
    var parsed = JSON.parse(String(rawText || "{}"))
    return merge(parsed)
  } catch (e) {
    return cloneDefaults()
  }
}

function cloneDefaults() {
  return merge(DEFAULTS)
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    DEFAULTS: DEFAULTS,
    merge: merge,
    parse: parse,
    cloneDefaults: cloneDefaults
  }
}
