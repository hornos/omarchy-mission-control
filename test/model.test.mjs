import test from "node:test"
import assert from "node:assert/strict"
import { createRequire } from "node:module"

const require = createRequire(import.meta.url)
const model = require("../model/OverviewModel.js")

test("address normalisation", () => {
  assert.equal(model.ensure0x("5611d9f7fd30"), "0x5611d9f7fd30")
  assert.equal(model.ensure0x("0xABC"), "0xabc")
  assert.equal(model.ensure0x(""), "")
  assert.equal(model.ensure0x(null), "")
  assert.ok(model.isValidAddress("0x1a2b3c"))
  assert.ok(model.isValidAddress("1A2B3C"))
  assert.ok(!model.isValidAddress("0xzz"))
  assert.ok(!model.isValidAddress("address:0x123"))
  assert.ok(!model.isValidAddress(""))
})

test("workspace block/slot math", () => {
  assert.equal(model.blockOf(1), 0)
  assert.equal(model.blockOf(10), 0)
  assert.equal(model.blockOf(11), 1)
  assert.equal(model.blockOf(20), 1)
  assert.equal(model.slotOf(1), 1)
  assert.equal(model.slotOf(10), 10)
  assert.equal(model.slotOf(11), 1)
  assert.equal(model.slotOf(14), 4)
  assert.equal(model.workspaceIdForBlockSlot(1, 3), 13)
  assert.equal(model.blockOf(-1), -1)
})

test("firstFreeSlot", () => {
  assert.equal(model.firstFreeSlot(0, [1, 2, 3]), 4)
  assert.equal(model.firstFreeSlot(0, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]), 0)
  assert.equal(model.firstFreeSlot(0, []), 1)
  // ids from other blocks ignored
  assert.equal(model.firstFreeSlot(0, [11, 12]), 1)
})

test("appLabel", () => {
  assert.equal(model.appLabel({ class: "org.mozilla.firefox" }), "Firefox")
  assert.equal(model.appLabel({ class: "foot" }), "Foot")
  assert.equal(model.appLabel({ class: "chromium-www.gmail.com__-Default" }), "www.gmail.com")
  assert.equal(model.appLabel({}), "Window")
})

test("normalizeClients filters and sorts", () => {
  const clients = [
    { address: "0x1", mapped: true, class: "org.mozilla.firefox", title: "Inbox", workspace: { id: 2, name: "2" }, at: [10, 20], size: [800, 600], pid: 4242, focusHistoryID: 5 },
    { address: "0x2", mapped: true, class: "foot", title: "zsh", workspace: { id: 1, name: "1" }, at: [0, 0], size: [1000, 500], focusHistoryID: 1 },
    { address: "0x3", mapped: false, class: "hidden", workspace: { id: 1, name: "1" } },
    { address: "0x4", mapped: true, class: "stash", workspace: { id: -99, name: "special:minimized" }, at: [0, 0], size: [10, 10], focusHistoryID: 3 },
  ]
  const rows = model.normalizeClients(clients)
  assert.equal(rows.length, 2, "unmapped and special excluded")
  assert.deepEqual(rows.map(r => r.address), ["0x2", "0x1"], "sorted by focus order")
  assert.equal(rows[0].workspaceId, 1)
  assert.equal(rows[0].app, "Foot")
  assert.equal(rows[0].pid, 0)
  assert.equal(rows[1].pid, 4242)

  const withMin = model.normalizeClients(clients, { includeSpecial: true })
  assert.ok(withMin.some(r => r.minimized && r.address === "0x4"))

  const noMin = model.normalizeClients(clients, { includeSpecial: true, showMinimized: false })
  assert.ok(!noMin.some(r => r.address === "0x4"))
})

test("sanitizeString strips control chars and clamps", () => {
  assert.equal(model.sanitizeString("a\u0000b\u001Fc", 10), "abc")
  assert.equal(model.sanitizeString("x".repeat(200), 128).length, 128)
  assert.equal(model.sanitizeString(null), "")
})

test("parsePayload normalises and defaults", () => {
  assert.deepEqual(model.parsePayload(""), {
    scope: "monitor", mode: "overview", workspace: 0, app: "", query: "", select: "", desktop: false
  })
  const p = model.parsePayload('{"scope":"all","app":"firefox","query":"mail"}')
  assert.equal(p.scope, "all")
  assert.equal(p.mode, "app", "app present promotes mode")
  assert.equal(p.app, "firefox")
  assert.equal(p.query, "mail")

  assert.equal(model.parsePayload('{"workspace":"5"}').workspace, 5)
  assert.equal(model.parsePayload('{"workspace":-3}').workspace, 0)
  assert.equal(model.parsePayload('{"desktop":true}').mode, "desktop")
  assert.equal(model.parsePayload('{"app":"active"}').app, "active")
  assert.equal(model.parsePayload("}{not json").mode, "overview", "bad json -> defaults")
  assert.equal(model.parsePayload("[1,2,3]").mode, "overview", "array -> defaults")

  const sel = model.parsePayload('{"select":"address:0xABCDEF"}')
  assert.equal(sel.select, "0xabcdef")
  assert.equal(model.parsePayload('{"select":"0xzz"}').select, "")
})

test("parsePayload clamps query length", () => {
  const long = "a".repeat(500)
  assert.equal(model.parsePayload(JSON.stringify({ query: long })).query.length, 128)
})

test("fuzzy + filterWindows", () => {
  const rows = model.normalizeClients([
    { address: "0xa", mapped: true, class: "firefox", title: "Mozilla Firefox", workspace: { id: 1, name: "1" }, focusHistoryID: 1 },
    { address: "0xb", mapped: true, class: "foot", title: "bash", workspace: { id: 1, name: "1" }, focusHistoryID: 2 },
  ])
  const hit = model.filterWindows(rows, "moz")
  assert.equal(hit[0].address, "0xa")
  assert.equal(model.filterWindows(rows, "zzzznomatch").length, 0)
  assert.equal(model.filterWindows(rows, "").length, 2)
})

test("windowsForApp + windowsForWorkspace + appGroups", () => {
  const rows = model.normalizeClients([
    { address: "0x1", mapped: true, class: "firefox", title: "a", workspace: { id: 1, name: "1" } },
    { address: "0x2", mapped: true, class: "firefox", title: "b", workspace: { id: 1, name: "1" } },
    { address: "0x3", mapped: true, class: "foot", title: "c", workspace: { id: 2, name: "2" } },
  ])
  assert.equal(model.windowsForApp(rows, "firefox").length, 2)
  assert.equal(model.windowsForWorkspace(rows, 2).length, 1)
  assert.equal(model.windowsForWorkspace(rows, 2)[0].address, "0x3")
  assert.equal(model.windowsForWorkspace(rows, 99).length, 0)
  const groups = model.appGroups(rows)
  assert.equal(groups[0].appClass, "firefox")
  assert.equal(groups[0].count, 2)
})

test("workspaceEntries: shows 5 default slots (empty included) + guests", () => {
  const workspaces = [
    { id: 1, name: "1" }, { id: 2, name: "2" }, { id: 11, name: "11" },
    { id: -99, name: "special:minimized" },
  ]
  const windows = [
    { address: "0x1", workspaceId: 1, app: "a" },
    { address: "0x2", workspaceId: 2, app: "b" },
  ]
  const entries = model.workspaceEntries(workspaces, windows, 0, 2)
  // Omarchy bar default: slots 1..5 always shown, even when empty
  const own = entries.filter(e => e.kind === "own")
  assert.deepEqual(own.map(e => e.slot), [1, 2, 3, 4, 5])
  // empty default slots are present and selectable
  const slot3 = entries.find(e => e.slot === 3)
  assert.equal(slot3.occupied, false)
  assert.equal(slot3.count, 0)
  // no synthetic "new" card while a default slot is free
  assert.ok(!entries.some(e => e.kind === "new"))
  // guest from another block follows the own slots
  const guest = entries.find(e => e.kind === "guest")
  assert.equal(guest.id, 11)
  // exactly one active, and special/minimized never a card
  assert.equal(entries.filter(e => e.active).length, 1)
  assert.equal(entries.find(e => e.active).id, 2)
  assert.ok(!entries.some(e => e.id < 0))
})

test("workspaceEntries: all 5 full adds a 'new' card at slot 6", () => {
  const workspaces = [
    { id: 1, name: "1" }, { id: 2, name: "2" }, { id: 3, name: "3" },
    { id: 4, name: "4" }, { id: 5, name: "5" },
  ]
  const windows = workspaces.map(w => ({ address: "0x" + w.id, workspaceId: w.id }))
  const entries = model.workspaceEntries(workspaces, windows, 0, 1)
  const news = entries.find(e => e.kind === "new")
  assert.ok(news, "a new-space card appears once defaults are full")
  assert.equal(news.slot, 6)
  assert.equal(news.id, 6)
})

test("fitGrid keeps everything inside the box", () => {
  // 6 tiles in a 1200x600 box, gap 12, ~1.6 aspect: 3 cols x 2 rows fits.
  const g = model.fitGrid(6, 1200, 600, 12, 1.6, 96, 72)
  assert.equal(g.rows * g.cols >= 6, true)
  assert.ok(g.fits)
  // total content must not exceed the box
  const usedH = g.rows * g.cellH + (g.rows - 1) * 12
  const usedW = g.cols * g.cellW + (g.cols - 1) * 12
  assert.ok(usedH <= 600.5, "height fits: " + usedH)
  assert.ok(usedW <= 1200.5, "width fits: " + usedW)
})

test("fitGrid edge cases", () => {
  assert.equal(model.fitGrid(0, 1200, 600, 12, 1.6, 96, 72).cols, 0)
  const one = model.fitGrid(1, 1200, 600, 12, 1.6, 96, 72)
  assert.equal(one.cols, 1)
  assert.equal(one.rows, 1)
  // many tiles in a small box: still reports cellH/cellW and a fits flag
  const many = model.fitGrid(20, 800, 400, 10, 1.6, 96, 72)
  assert.ok(many.cols >= 1 && many.rows >= 1)
  assert.equal(typeof many.fits, "boolean")
})

test("gridColumns", () => {
  assert.equal(model.gridColumns(0), 1)
  assert.equal(model.gridColumns(1), 1)
  assert.equal(model.gridColumns(4), 2)
  assert.equal(model.gridColumns(9), 3)
  assert.equal(model.gridColumns(20, 4), 4)
})

test("miniWindowRects scales geometry", () => {
  const wins = [
    { address: "0x1", at: [0, 0], size: [100, 100] },
    { address: "0x2", at: [100, 100], size: [100, 100] },
  ]
  const rects = model.miniWindowRects(wins, 200, 200, 8)
  assert.equal(rects.length, 2)
  // bounding box 0..200 mapped into 200x200 -> first near 0,0 size ~100
  assert.ok(rects[0].x <= 1)
  assert.ok(rects[0].width > 50 && rects[0].width <= 101)
  assert.equal(model.miniWindowRects([{ address: "x", at: [0, 0], size: [0, 0] }], 10, 10, 8).length, 0)

  // Monitor-relative scaling: a small centered window does not fill the card
  const small = [{ address: "0x3", at: [760, 240], size: [400, 600] }]
  const monRects = model.miniWindowRects(small, 192, 108, 8, 1920, 1080)
  assert.equal(monRects.length, 1)
  assert.ok(monRects[0].width >= 38 && monRects[0].width <= 42, "width ~40: " + monRects[0].width)
  assert.ok(monRects[0].x >= 74 && monRects[0].x <= 78, "x ~76: " + monRects[0].x)
})

test("applyPendingMoves overrides workspace optimistically and expires stale entries", () => {
  const now = 10000
  const wins = [
    { address: "0x1", workspaceId: 1, workspaceName: "1", minimized: false, special: false },
    { address: "0x2", workspaceId: 1, workspaceName: "1", minimized: false, special: false },
  ]
  const moves = [
    { address: "0x1", to: 4, ts: now - 300 },
    { address: "0x2", to: 5, ts: now - 5000 }, // expired
  ]
  const out = model.applyPendingMoves(wins, moves, now)
  assert.equal(out[0].workspaceId, 4)
  assert.equal(out[1].workspaceId, 1, "expired move ignored")
})

test("minimizedOrigin reads omarchy-minimized-from tag", () => {
  assert.equal(model.minimizedOrigin({ tags: ["omarchy-floating-workspace", "omarchy-minimized-from-3"] }), 3)
  assert.equal(model.minimizedOrigin({ tags: [] }), 0)
  assert.equal(model.minimizedOrigin(null), 0)
})

test("selection navigation", () => {
  assert.equal(model.moveSelection(0, "right", 4, 2), 1)
  assert.equal(model.moveSelection(1, "down", 4, 2), 3)
  assert.equal(model.moveSelection(0, "left", 4, 2), 0, "clamps")
  assert.equal(model.moveSelection(3, "down", 4, 2), 3, "clamps last")
  assert.equal(model.moveSelection(0, "up", 0, 2), -1, "empty")
  assert.equal(model.cycleSelection(-1, 1, 3), 0)
  assert.equal(model.cycleSelection(0, -1, 3), 2, "wraps")
})

test("selectionAfterChange keeps stable address", () => {
  assert.equal(model.selectionAfterChange(["0x1", "0x2", "0x3"], "0x2", 1), 1)
  assert.equal(model.selectionAfterChange(["0x1", "0x3"], "0x2", 1), 1, "fallback clamp")
  assert.equal(model.selectionAfterChange([], "0x1", 0), -1)
})

test("capturePlan caps and live selection", () => {
  const rows = []
  for (let i = 0; i < 100; i++) rows.push({ address: "0x" + (i + 10) })
  const plan = model.capturePlan(rows, { maxTiles: 60, selectedAddress: "0x10", liveSelected: true })
  assert.equal(plan.captured, 60)
  assert.equal(plan.overflow, 40)
  assert.equal(plan.tiles[0].live, true)
  assert.equal(plan.tiles[0].mode, "live")
  assert.equal(plan.tiles[80].mode, "none")
  assert.equal(plan.tiles[80].reason, "overflow")
})

test("show desktop tag helpers", () => {
  const w = { tags: ["omarchy-mc-desktop", "omarchy-mc-desktop-from-4"] }
  assert.ok(model.isDesktopHidden(w))
  assert.equal(model.desktopOrigin(w), 4)
  assert.ok(!model.isDesktopHidden({ tags: [] }))
  assert.equal(model.desktopFromTag(7), "omarchy-mc-desktop-from-7")
})
