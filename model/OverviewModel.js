// Pure Mission Control model logic.
//
// No QML, no Hyprland, no Quickshell. Loaded by Overview.qml (via
// import ".../OverviewModel.js") and by the node test suite. Everything that
// shapes the compositor data into rows/cards lives here so it is testable and
// so the QML stays about painting.
//
// The window rows are built from `hyprctl clients -j` (all metadata, incl.
// tags, floating, fullscreen, group), then matched to Quickshell toplevels by
// normalised address for the ScreencopyView capture source.

// ---- addresses ------------------------------------------------------------

function ensure0x(address) {
  var value = String(address == null ? "" : address).trim().toLowerCase()
  if (value.length === 0) return ""
  return value.indexOf("0x") === 0 ? value : "0x" + value
}

function isValidAddress(address) {
  return /^0x[0-9a-f]+$/.test(ensure0x(address))
}

// ---- workspace block math (Omarchy per-monitor blocks of ten) ------------

var SLOTS = 10

function blockOf(id) {
  var n = Number(id)
  if (!isFinite(n) || n <= 0) return -1
  return Math.floor((n - 1) / SLOTS)
}

function slotOf(id) {
  var n = Number(id)
  if (!isFinite(n) || n <= 0) return -1
  return ((n - 1) % SLOTS) + 1
}

function workspaceIdForBlockSlot(block, slot) {
  var b = Number(block), s = Number(slot)
  if (!isFinite(b) || b < 0 || !isFinite(s) || s < 1 || s > SLOTS) return -1
  return b * SLOTS + s
}

// First free slot (1-based) in a block, given the set of occupied numeric ids.
function firstFreeSlot(block, occupiedIds) {
  var taken = {}
  var list = occupiedIds || []
  for (var i = 0; i < list.length; i++) {
    var n = Number(list[i])
    if (isValidWorkspaceId(n) && blockOf(n) === block) taken[slotOf(n)] = true
  }
  for (var s = 1; s <= SLOTS; s++) {
    if (!taken[s]) return s
  }
  return 0
}

function isValidWorkspaceId(id) {
  var n = Number(id)
  return isFinite(n) && Number.isInteger(n) && n > 0
}

function isSpecialWorkspace(workspace) {
  if (!workspace) return false
  var id = Number(workspace.id)
  var name = String(workspace.name == null ? "" : workspace.name)
  return (isFinite(id) && id < 0) || name.indexOf("special:") === 0
}

// ---- clients JSON -> window rows -----------------------------------------

// "org.mozilla.firefox" -> "Firefox"; chromium web apps -> their domain.
function appLabel(client) {
  var cls = String((client && (client.class || client.initialClass)) || "")
  if (!cls) return "Window"
  var web = cls.match(/^(?:chrome|chromium|brave|msedge|vivaldi)-([^_]+)__/i)
  if (web) return web[1]
  if (/^(?:chrome|chromium|brave|msedge|vivaldi)-[a-p]{32}/i.test(cls)) return "Web app"
  var parts = cls.split(".")
  var last = parts[parts.length - 1] || cls
  last = last.replace(/[-_]+/g, " ").trim()
  if (!last) return "Window"
  return last.charAt(0).toUpperCase() + last.slice(1)
}

// Map `hyprctl clients -j` into normalised window rows.
//
// opts.includeSpecial: also return windows on special workspaces (minimized,
// scratchpad). Default false: normal overview excludes them, and minimized
// windows surface through the minimized section instead.
function normalizeClients(clients, opts) {
  var options = opts || {}
  var includeSpecial = options.includeSpecial === true
  var list = Array.isArray(clients) ? clients : []
  var out = []
  for (var i = 0; i < list.length; i++) {
    var c = list[i]
    if (!c || !c.address) continue
    if (c.mapped === false || c.hidden === true) continue
    var addr = ensure0x(c.address)
    if (addr === "") continue
    var ws = c.workspace || {}
    var special = isSpecialWorkspace(ws)
    var workspaceName = String(ws.name == null ? "" : ws.name)
    var minimized = workspaceName === "special:minimized"
    // Special workspaces are excluded unless explicitly requested; minimized
    // windows ride on special:minimized and surface through their own section.
    if (special) {
      if (!includeSpecial) continue
      if (minimized && options.showMinimized === false) continue
    }

    var at = Array.isArray(c.at) ? c.at : [0, 0]
    var size = Array.isArray(c.size) ? c.size : [0, 0]
    var floating = c.floating === true || String(c.floating) === "1" || c.floating === 1
    var fullscreen = Number(c.fullscreenState) > 0
    var tags = Array.isArray(c.tags) ? c.tags : []
    var grouped = Array.isArray(c.grouped) ? c.grouped.length : 0

    out.push({
      address: addr,
      title: clampText(String(c.title || c.initialTitle || ""), 240),
      app: appLabel(c),
      appClass: String(c.class || c.initialClass || ""),
      workspaceId: isValidWorkspaceId(ws.id) ? Number(ws.id) : (special ? Number(ws.id) : 0),
      workspaceName: workspaceName || String(ws.id == null ? "" : ws.id),
      special: special,
      minimized: minimized,
      monitor: Number(c.monitor),
      at: [Number(at[0]) || 0, Number(at[1]) || 0],
      size: [Number(size[0]) || 0, Number(size[1]) || 0],
      floating: floating,
      fullscreen: fullscreen,
      pinned: c.pinned === true,
      grouped: grouped,
      pid: Number(c.pid) > 0 ? Math.floor(Number(c.pid)) : 0,
      tags: tags,
      focusOrder: typeof c.focusHistoryID === "number" ? c.focusHistoryID : 9999,
      haystack: (appLabel(c) + " " + String(c.class || "") + " " + String(c.title || "")).toLowerCase()
    })
  }
  out.sort(function (a, b) { return a.focusOrder - b.focusOrder })
  return out
}

function clampText(text, max) {
  var value = String(text == null ? "" : text)
  return value.length > max ? value.slice(0, max) : value
}

// ---- payload -------------------------------------------------------------

// Clamp a string to a length and strip control characters so it is safe to
// bind into QML text and into search.
function sanitizeString(value, max) {
  var s = String(value == null ? "" : value)
  // Drop C0 control characters and DEL so titles/search never carry control
  // codes into QML or logs. Uses escape ranges to avoid literal control bytes.
  s = s.replace(/[\x00-\x1F\x7F]/g, "")
  var cap = max || 128
  return s.length > cap ? s.slice(0, cap) : s
}

function parsePayload(raw) {
  var obj = null
  if (raw && typeof raw === "object") obj = raw
  else {
    try {
      var parsed = JSON.parse(String(raw == null || raw === "" ? "{}" : raw))
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) obj = parsed
    } catch (e) {
      obj = null
    }
  }
  if (!obj) obj = {}

  var scope = obj.scope === "all" ? "all" : "monitor"
  var mode = (obj.mode === "app" || obj.mode === "desktop") ? obj.mode : "overview"
  if (obj.desktop === true) mode = "desktop"

  var workspace = 0
  if (obj.workspace !== undefined && obj.workspace !== null && obj.workspace !== "") {
    var n = Number(obj.workspace)
    if (isValidWorkspaceId(n)) workspace = n
  }

  var app = ""
  if (typeof obj.app === "string") app = sanitizeString(obj.app, 128).trim()
  if (app.toLowerCase() === "active") app = "active"
  if (app && mode === "overview") mode = "app"

  var select = ""
  if (typeof obj.select === "string" && isValidAddress(obj.select.replace(/^address:/, ""))) {
    select = ensure0x(obj.select.replace(/^address:/, ""))
  }

  if (mode === "app" && app === "" && workspace > 0) {
    // a workspace-only payload is still an overview scoped to that space
    mode = "overview"
  }

  return {
    scope: scope,
    mode: mode,
    workspace: workspace,
    app: app,
    query: sanitizeString(obj.query, 128),
    select: select,
    desktop: mode === "desktop"
  }
}

// ---- filtering / search --------------------------------------------------

function fuzzyScore(haystack, needle) {
  if (!needle) return 0
  var score = 0, hi = 0, run = 0
  for (var ni = 0; ni < needle.length; ni++) {
    var ch = needle.charAt(ni)
    if (ch === " ") { run = 0; continue }
    var found = haystack.indexOf(ch, hi)
    if (found < 0) return -1
    if (found === hi && ni > 0) run++
    else run = 0
    var prev = found > 0 ? haystack.charAt(found - 1) : " "
    var wordStart = /[\s\-_.:\/|]/.test(prev)
    score += 1 + run * 3 + (wordStart ? 4 : 0) - Math.min(found - hi, 10) * 0.1
    hi = found + 1
  }
  if (haystack.indexOf(needle.trim()) >= 0) score += needle.trim().length * 2
  return score
}

// Filter by query (fzf AND over space-separated terms). Returns new array with
// a `score` field, highest first. Empty query returns the input order.
function filterWindows(windows, query) {
  var needle = String(query || "").toLowerCase().trim()
  var list = windows || []
  if (needle === "") {
    return list.map(function (w) { return Object.assign({}, w, { score: 0 }) })
  }
  var terms = needle.split(/\s+/).filter(function (t) { return t.length > 0 })
  var scored = []
  for (var i = 0; i < list.length; i++) {
    var w = list[i]
    var total = 0, ok = true
    for (var t = 0; t < terms.length; t++) {
      var s = fuzzyScore(w.haystack || "", terms[t])
      if (s < 0) { ok = false; break }
      total += s
    }
    if (ok) scored.push(Object.assign({}, w, { score: total }))
  }
  scored.sort(function (a, b) { return b.score - a.score || a.focusOrder - b.focusOrder })
  return scored
}

function windowsForApp(windows, appClass) {
  var needle = String(appClass || "").toLowerCase()
  if (needle === "" || needle === "active") return (windows || []).slice()
  return (windows || []).filter(function (w) {
    return String(w.appClass || "").toLowerCase() === needle ||
      String(w.app || "").toLowerCase() === needle
  })
}

// All rows on a specific workspace id (used for the space-select preview).
function windowsForWorkspace(windows, workspaceId) {
  var id = Number(workspaceId)
  if (!isValidWorkspaceId(id)) return []
  return (windows || []).filter(function (w) { return Number(w.workspaceId) === id })
}

function appGroups(windows) {
  var byApp = {}
  var order = []
  var list = windows || []
  for (var i = 0; i < list.length; i++) {
    var w = list[i]
    var key = w.appClass || w.app || "unknown"
    if (!byApp[key]) { byApp[key] = { appClass: key, label: w.app || key, count: 0 }; order.push(key) }
    byApp[key].count++
  }
  var groups = order.map(function (k) { return byApp[k] })
  groups.sort(function (a, b) { return b.count - a.count || String(a.label).localeCompare(String(b.label)) })
  return groups
}

// ---- workspace entries (space cards) -------------------------------------

// Build the ordered space-card list for the Spaces bar.
//
// inputs:
//   workspaces: array of { id, name } from Hyprland (regular + special mixed)
//   windows: normalized window rows (may include minimized via special flag)
//   focusedBlock: which block is "own"
//   activeId: currently focused workspace id
//   visibleSlots: how many own slots always show, empty included (Omarchy bar = 5)
//
// Own slots are the block's first `visibleSlots` (occupied or not, matching the
// bar), then any higher occupied own slots, then guest workspaces from other
// blocks currently on this monitor. A synthetic "new" card appears only when all
// `visibleSlots` defaults are filled, pointing at the next free slot. Special /
// minimized workspaces are never cards.
function workspaceEntries(workspaces, windows, focusedBlock, activeId, visibleSlots) {
  var wsList = workspaces || []
  var winList = windows || []
  var VISIBLE = Math.max(1, Number(visibleSlots) || 5)

  var existing = {}
  for (var i = 0; i < wsList.length; i++) {
    var ws = wsList[i]
    if (!ws || isSpecialWorkspace(ws)) continue
    var id = Number(ws.id)
    if (isValidWorkspaceId(id)) existing[id] = ws
  }
  var ownIds = []
  for (var k in existing) { var n = Number(k); if (blockOf(n) === Number(focusedBlock)) ownIds.push(n) }

  var entries = []

  // Always-on default slots, in bar order (empty ones are selectable and create
  // the space on switch, exactly like clicking a dim slot in the bar).
  for (var s = 1; s <= VISIBLE; s++) {
    var sid = workspaceIdForBlockSlot(focusedBlock, s)
    if (existing[sid]) entries.push(makeWorkspaceEntry(sid, existing[sid], winList, "own", focusedBlock))
    else entries.push(makeEmptyEntry(sid, s, focusedBlock))
  }

  // Higher occupied own slots, ordered after the defaults.
  ownIds.filter(function (id) { return id > workspaceIdForBlockSlot(focusedBlock, VISIBLE) })
    .sort(function (a, b) { return a - b })
    .forEach(function (id) { entries.push(makeWorkspaceEntry(id, existing[id], winList, "own", focusedBlock)) })

  // Guests: regular workspaces from other blocks currently shown on this monitor.
  var guests = []
  for (var k2 in existing) {
    var id2 = Number(k2)
    if (!isSpecialWorkspace(existing[k2]) && blockOf(id2) !== Number(focusedBlock)) guests.push(id2)
  }
  guests.sort(function (a, b) { return a - b })
  for (var g = 0; g < guests.length; g++)
    entries.push(makeWorkspaceEntry(guests[g], existing[guests[g]], winList, "guest", focusedBlock))

  // "New space" only when the default slots are all occupied: go to the first
  // free slot at or beyond VISIBLE+1 (Hyprland creates it on the switch).
  var allVisibleTaken = true
  for (var s2 = 1; s2 <= VISIBLE; s2++)
    if (!existing[workspaceIdForBlockSlot(focusedBlock, s2)]) { allVisibleTaken = false; break }
  if (allVisibleTaken) {
    var nextFree = VISIBLE + 1
    while (existing[workspaceIdForBlockSlot(focusedBlock, nextFree)]) nextFree++
    if (nextFree <= SLOTS) {
      entries.push({
        id: workspaceIdForBlockSlot(focusedBlock, nextFree), slot: nextFree, block: focusedBlock,
        kind: "new", label: String(nextFree), occupied: false, active: false, urgent: false,
        windows: [], count: 0, guestSource: null
      })
    }
  }

  for (var e = 0; e < entries.length; e++) {
    entries[e].active = entries[e].id === Number(activeId)
  }
  return entries
}

function makeEmptyEntry(id, slot, block) {
  return {
    id: Number(id), slot: slot, block: block, kind: "own",
    label: String(slot), occupied: false, active: false, urgent: false,
    windows: [], count: 0, guestSource: null
  }
}

function makeWorkspaceEntry(id, ws, winList, kind, block) {
  var wins = winList.filter(function (w) { return w.workspaceId === Number(id) })
  return {
    id: Number(id),
    slot: slotOf(id),
    block: block,
    kind: kind,
    label: String((ws && ws.name) || id),
    occupied: wins.length > 0,
    active: false,
    urgent: false,
    windows: wins.map(function (w) { return w.address }),
    count: wins.length,
    guestSource: null
  }
}

// ---- layout helpers ------------------------------------------------------

// Fit n tiles into a W×H box with `gap`, choosing the column count whose uniform
// cells are largest while (a) staying within the box so nothing overflows, and
// (b) keeping cells near the target aspect `aspect` (w/h). Returns
// { cols, rows, cellW, cellH, fits }. When even the minimum cells can't fit,
// fits=false and the caller may allow scrolling.
function fitGrid(count, boxW, boxH, gap, aspect, minCellW, minCellH) {
  var n = Math.max(0, Number(count) || 0)
  var W = Number(boxW), H = Number(boxH)
  var g = Math.max(0, Number(gap) || 0)
  var a = Number(aspect) > 0 ? Number(aspect) : 1.6
  var minW = Math.max(1, Number(minCellW) || 96)
  var minH = Math.max(1, Number(minCellH) || 72)
  if (n === 0 || !(W > 0) || !(H > 0))
    return { cols: n > 0 ? 1 : 0, rows: n > 0 ? 1 : 0, cellW: 0, cellH: 0, fits: n === 0 }

  var best = null
  for (var cols = 1; cols <= n; cols++) {
    var rows = Math.ceil(n / cols)
    var cellW = (W - (cols - 1) * g) / cols
    var cellH = (H - (rows - 1) * g) / rows
    if (cellW <= 0 || cellH <= 0) continue
    // penalise cells far from the target aspect; prefer larger area
    var area = cellW * cellH
    var ratioPenalty = Math.abs(Math.log((cellW / cellH) / a))
    var score = area * (1 / (1 + ratioPenalty))
    if (!best || score > best.score)
      best = { cols: cols, rows: rows, cellW: cellW, cellH: cellH, score: score,
               fits: cellW >= minW && cellH >= minH }
  }
  if (!best) {
    // extremely tight: single column, let it scroll
    return { cols: 1, rows: n, cellW: W, cellH: Math.max(minH, (H - (n - 1) * g) / n), fits: false }
  }
  return { cols: best.cols, rows: best.rows, cellW: best.cellW, cellH: best.cellH, fits: best.fits }
}

// Columns for `count` near-square items on a wide area.
function gridColumns(count, maxColumns) {
  var n = Math.max(0, Number(count) || 0)
  if (n === 0) return 1
  var cols = Math.ceil(Math.sqrt(n))
  if (maxColumns) cols = Math.min(cols, Math.max(1, Number(maxColumns)))
  return Math.max(1, cols)
}

// Mini window rectangles for a space-card preview. Places each window as a
// small block scaled from its real geometry into (w,h), clamped to maxRects.
// When monitor bounds (screenW, screenH) are given, scales against the real
// desktop area (0..screenW, 0..screenH) so a single small window sits at its
// true relative position and size instead of filling the card.
function miniWindowRects(windows, w, h, maxRects, screenW, screenH) {
  var list = windows || []
  var cap = Math.max(0, Number(maxRects) || 8)
  var rects = []
  for (var i = 0; i < list.length && rects.length < cap; i++) {
    var win = list[i]
    if (!win) continue
    var sw = Number(win.size && win.size[0]) || 0
    var sh = Number(win.size && win.size[1]) || 0
    if (sw <= 0 || sh <= 0) continue
    var rx = (Number(win.at && win.at[0]) || 0)
    var ry = (Number(win.at && win.at[1]) || 0)
    rects.push({ address: win.address, x: rx, y: ry, w: sw, h: sh })
  }
  if (rects.length === 0) return []
  var monW = Number(screenW) || 0, monH = Number(screenH) || 0
  var minX, minY, cw, ch
  if (monW > 0 && monH > 0) {
    minX = 0; minY = 0; cw = monW; ch = monH
  } else {
    minX = Infinity; minY = Infinity
    var maxX = -Infinity, maxY = -Infinity
    for (var r = 0; r < rects.length; r++) {
      minX = Math.min(minX, rects[r].x); minY = Math.min(minY, rects[r].y)
      maxX = Math.max(maxX, rects[r].x + rects[r].w); maxY = Math.max(maxY, rects[r].y + rects[r].h)
    }
    cw = Math.max(1, maxX - minX); ch = Math.max(1, maxY - minY)
  }
  var scale = Math.min(w / cw, h / ch)
  var ox = (w - cw * scale) / 2
  var oy = (h - ch * scale) / 2
  var out = []
  for (var k = 0; k < rects.length; k++) {
    var b = rects[k]
    var bx = Math.max(0, Math.min(w - 2, ox + (b.x - minX) * scale))
    var by = Math.max(0, Math.min(h - 2, oy + (b.y - minY) * scale))
    var bw = Math.max(2, Math.min(w - bx, b.w * scale))
    var bh = Math.max(2, Math.min(h - by, b.h * scale))
    out.push({
      address: b.address,
      x: bx,
      y: by,
      width: bw,
      height: bh
    })
  }
  return out
}

// Apply optimistic pendingMoves ({ address, to, ts }) to normalized window rows
// so drag-to-space updates the UI immediately while Hyprland reconciles.
function applyPendingMoves(windows, pendingMoves, now) {
  var list = windows || []
  var moves = pendingMoves || []
  if (moves.length === 0) return list
  var t = Number(now) || Date.now()
  var byAddr = {}
  for (var i = 0; i < moves.length; i++) {
    var m = moves[i]
    if (!m || !m.address || !isValidWorkspaceId(m.to)) continue
    if (t - (Number(m.ts) || 0) > 2000) continue
    byAddr[ensure0x(m.address)] = Number(m.to)
  }
  var hasAny = false
  for (var k in byAddr) { hasAny = true; break }
  if (!hasAny) return list
  return list.map(function (w) {
    var dest = byAddr[w.address]
    if (!dest || Number(w.workspaceId) === dest) return w
    return Object.assign({}, w, {
      workspaceId: dest,
      workspaceName: String(dest),
      minimized: false,
      special: false
    })
  })
}

// Extract the origin workspace id from an Omarchy minimize tag
// ("omarchy-minimized-from-<N>"), or 0 if absent.
function minimizedOrigin(window) {
  var tags = (window && window.tags) || []
  for (var i = 0; i < tags.length; i++) {
    var m = String(tags[i]).match(/^omarchy-minimized-from-(\d+)$/)
    if (m) return Number(m[1])
  }
  return 0
}

// ---- selection / navigation ----------------------------------------------

// Move selection across a grid of `count` items laid out in `columns`.
// Returns the new index, or the old one when out of range / empty.
function moveSelection(index, direction, count, columns) {
  var n = Math.max(0, Number(count) || 0)
  if (n === 0) return -1
  var cols = Math.max(1, Number(columns) || 1)
  var cur = Number(index)
  if (cur < 0 || cur >= n) cur = 0
  var row = Math.floor(cur / cols), col = cur % cols
  if (direction === "right") col++
  else if (direction === "left") col--
  else if (direction === "down") row++
  else if (direction === "up") row--
  else return cur
  if (col < 0) { col = 0 }
  if (col >= cols) col = cols - 1
  var next = row * cols + col
  if (next < 0) next = 0
  if (next >= n) next = n - 1
  return next
}

function cycleSelection(index, delta, count) {
  var n = Math.max(0, Number(count) || 0)
  if (n === 0) return -1
  var cur = Number(index)
  if (cur < 0) cur = delta >= 0 ? -1 : 0
  return ((cur + delta) % n + n) % n
}

// Given a new list of addresses (order matters) and the previously selected
// address, return the index to keep the selection stable, falling back to
// clamping the old index.
function selectionAfterChange(previousAddresses, address, previousIndex) {
  var list = previousAddresses || []
  if (address) {
    for (var i = 0; i < list.length; i++) if (list[i] === address) return i
  }
  if (list.length === 0) return -1
  var idx = Number(previousIndex)
  if (!isFinite(idx) || idx < 0) return 0
  return Math.min(idx, list.length - 1)
}

// ---- capture plan --------------------------------------------------------

// Decide how to capture each visible window. Static by default; live for the
// selected tile / quick-look only; never over the maxTiles cap.
function capturePlan(windows, opts) {
  var options = opts || {}
  var max = Math.max(0, Number(options.maxTiles) || 60)
  var list = windows || []
  var plan = []
  for (var i = 0; i < list.length; i++) {
    var w = list[i]
    var live = false, mode = "static"
    if (options.quickLook && w.address === options.selectedAddress) {
      live = true; mode = "live"
    } else if (options.liveSelected && w.address === options.selectedAddress) {
      live = true; mode = "live"
    }
    if (i >= max) {
      plan.push({ address: w.address, mode: "none", live: false, reason: "overflow" })
      continue
    }
    plan.push({ address: w.address, mode: mode, live: live, reason: w.address === options.selectedAddress ? "selected" : "visible" })
  }
  return {
    tiles: plan,
    captured: Math.min(list.length, max),
    overflow: Math.max(0, list.length - max)
  }
}

// ---- Show Desktop (stretch) tag helpers ----------------------------------

function desktopTag() { return "omarchy-mc-desktop" }
function desktopFromTag(workspaceId) { return "omarchy-mc-desktop-from-" + Number(workspaceId) }
function isDesktopHidden(window) {
  var tags = (window && window.tags) || []
  for (var i = 0; i < tags.length; i++) if (String(tags[i]) === desktopTag()) return true
  return false
}
function desktopOrigin(window) {
  var tags = (window && window.tags) || []
  for (var i = 0; i < tags.length; i++) {
    var m = String(tags[i]).match(/^omarchy-mc-desktop-from-(\d+)$/)
    if (m) return Number(m[1])
  }
  return 0
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    SLOTS: SLOTS,
    ensure0x: ensure0x,
    isValidAddress: isValidAddress,
    blockOf: blockOf,
    slotOf: slotOf,
    workspaceIdForBlockSlot: workspaceIdForBlockSlot,
    firstFreeSlot: firstFreeSlot,
    isValidWorkspaceId: isValidWorkspaceId,
    isSpecialWorkspace: isSpecialWorkspace,
    appLabel: appLabel,
    normalizeClients: normalizeClients,
    clampText: clampText,
    sanitizeString: sanitizeString,
    parsePayload: parsePayload,
    fuzzyScore: fuzzyScore,
    filterWindows: filterWindows,
    windowsForApp: windowsForApp,
    windowsForWorkspace: windowsForWorkspace,
    appGroups: appGroups,
    workspaceEntries: workspaceEntries,
    gridColumns: gridColumns,
    fitGrid: fitGrid,
    miniWindowRects: miniWindowRects,
    applyPendingMoves: applyPendingMoves,
    minimizedOrigin: minimizedOrigin,
    moveSelection: moveSelection,
    cycleSelection: cycleSelection,
    selectionAfterChange: selectionAfterChange,
    capturePlan: capturePlan,
    desktopTag: desktopTag,
    desktopFromTag: desktopFromTag,
    isDesktopHidden: isDesktopHidden,
    desktopOrigin: desktopOrigin
  }
}
