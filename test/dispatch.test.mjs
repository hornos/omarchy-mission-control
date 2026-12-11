import test from "node:test"
import assert from "node:assert/strict"
import { createRequire } from "node:module"

const require = createRequire(import.meta.url)
const d = require("../model/Dispatch.js")

test("address normalisation and validation", () => {
  assert.equal(d.ensure0x("ABC"), "0xabc")
  assert.equal(d.ensure0x("0x1234"), "0x1234")
  assert.ok(d.isValidAddress("0xdeadbeef"))
  assert.ok(!d.isValidAddress("0xnothex"))
  assert.ok(!d.isValidAddress(""))
  assert.equal(d.windowSelector("0xnothex"), "")
})

test("focus / close / kill selectors", () => {
  assert.equal(d.focusWindow("0x1a2b"), "hl.dsp.focus({ window = hl.get_window('address:0x1a2b') })")
  assert.equal(d.closeWindow("1a2b"), "hl.dsp.window.close({ window = hl.get_window('address:0x1a2b') })")
  assert.equal(d.killWindow("0x1"), "hl.dsp.window.kill({ window = hl.get_window('address:0x1') })")
  assert.equal(d.focusWindow("bad()"), "")
})

test("float / fullscreen / center", () => {
  assert.equal(d.toggleFloat("0x1"), "hl.dsp.window.float({ action = \"toggle\", window = hl.get_window('address:0x1') })")
  assert.equal(d.toggleFullscreen("0x1"), "hl.dsp.window.fullscreen({ mode = \"fullscreen\", action = \"toggle\", window = hl.get_window('address:0x1') })")
  assert.equal(d.centerWindow("0x1"), "hl.dsp.window.center({ window = hl.get_window('address:0x1') })")
})

test("move to workspace", () => {
  assert.equal(
    d.moveWindowToWorkspace("0x1", 3, false),
    "hl.dsp.window.move({ workspace = tostring(3), window = hl.get_window('address:0x1'), follow = false })"
  )
  assert.ok(d.moveWindowToWorkspace("0x1", 3, true).includes("follow = true"))
  assert.equal(d.moveWindowToWorkspace("0x1", -1), "", "rejects non-positive id")
  assert.equal(d.moveWindowToWorkspace("0x1", "x"), "", "rejects non-numeric id")
  assert.equal(d.moveWindowToWorkspace("not-hex", 3), "")
})

test("move to monitor rejects unsafe names", () => {
  assert.equal(
    d.moveWindowToMonitor("0x1", "DP-2", false),
    "hl.dsp.window.move({ monitor = \"DP-2\", window = hl.get_window('address:0x1'), follow = false })"
  )
  assert.equal(d.moveWindowToMonitor("0x1", 'DP-2"; os.execute("x")', false), "")
  assert.equal(d.moveWindowToMonitor("0x1", "", false), "")
  assert.equal(d.safeMonitorName("eDP-1"), "eDP-1")
  assert.equal(d.safeMonitorName('bad name"'), "")
})

test("tags are allow-listed", () => {
  assert.equal(d.tagWindow("0x1", "mytag", true), "hl.dsp.window.tag({ tag = \"+mytag\", window = hl.get_window('address:0x1') })")
  assert.equal(d.tagWindow("0x1", 'evil"tag', true), "")
  assert.ok(d.tagWindow("0x1", "tag", false).includes("-tag"))
})

test("workspace focus and omarchy slot", () => {
  assert.equal(d.focusWorkspaceId(4), "hl.dsp.focus({ workspace = tostring(4) })")
  assert.equal(d.focusWorkspaceId(0), "")
  assert.equal(d.focusOmarchySlot(3, "eDP-1"), "o.workspaces.focus(3, \"eDP-1\")")
  assert.equal(d.focusOmarchySlot(11, "eDP-1"), "", "slot must be 1..10")
  assert.equal(d.focusOmarchySlot(3, "bad name"), "")
})

test("change workspace id", () => {
  assert.equal(d.changeWorkspaceId(2, 5), "hl.dsp.workspace.change_id({ workspace = 2, id = 5 })")
  assert.equal(d.changeWorkspaceId(2, 0), "")
})

test("minimize follows the Omarchy convention", () => {
  const steps = d.minimizeWindow("0x1", 4)
  assert.equal(steps.length, 2)
  assert.ok(steps[0].includes("+omarchy-minimized-from-4"))
  assert.ok(steps[1].includes("special:minimized"))
  assert.deepEqual(d.minimizeWindow("not-hex", 4), [])
  assert.deepEqual(d.minimizeWindow("0x1", -1), [])
})

test("restore moves then clears the tag", () => {
  const steps = d.restoreWindow("0x1", 4)
  assert.equal(steps.length, 2)
  assert.ok(steps[0].includes("workspace = tostring(4)"))
  assert.ok(steps[0].includes("follow") === false, "restore follows by default (no follow=false)")
  assert.ok(steps[1].includes("-omarchy-minimized-from-4"))
})

test("injection attempts produce empty strings", () => {
  const evil = "0x1'); hl.exec('rm -rf /') // "
  assert.equal(d.focusWindow(evil), "")
  assert.equal(d.closeWindow(evil), "")
  assert.equal(d.moveWindowToWorkspace(evil, 2), "")
  assert.equal(d.tagWindow(evil, "x", true), "")
})
