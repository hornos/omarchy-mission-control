import test from "node:test"
import assert from "node:assert/strict"
import { createRequire } from "node:module"

const require = createRequire(import.meta.url)
const settings = require("../model/Settings.js")

test("defaults round-trip", () => {
  const s = settings.cloneDefaults()
  assert.equal(s.defaultScope, "monitor")
  assert.equal(s.maxCapturedTiles, 60)
  assert.equal(s.hotCorners.topLeft, "overview")
  assert.equal(s.hotCorners.bottomRight, "off")
})

test("merge ignores unknown keys and applies valid values", () => {
  const s = settings.merge({ defaultScope: "all", bogus: 123, maxCapturedTiles: 10 })
  assert.equal(s.defaultScope, "all")
  assert.equal(s.maxCapturedTiles, 10)
  assert.ok(!("bogus" in s))
})

test("merge clamps and falls back", () => {
  assert.equal(settings.merge({ maxCapturedTiles: 9999 }).maxCapturedTiles, 200)
  assert.equal(settings.merge({ maxCapturedTiles: -5 }).maxCapturedTiles, 1)
  assert.equal(settings.merge({ maxCapturedTiles: "abc" }).maxCapturedTiles, 60)
  assert.equal(settings.merge({ defaultScope: "bogus" }).defaultScope, "monitor")
  assert.equal(settings.merge({ hotCornerDwellMs: 5000 }).hotCornerDwellMs, 1000)
})

test("bad enum / corner values fall back", () => {
  const s = settings.merge({ hotCorners: { topLeft: "launch-nukes", topRight: "app" } })
  assert.equal(s.hotCorners.topLeft, "overview")
  assert.equal(s.hotCorners.topRight, "app")
  assert.equal(settings.merge({ gestureProfile: "wrong" }).gestureProfile, "safe")
  assert.equal(settings.merge({ showDesktopMode: "wrong" }).showDesktopMode, "visual")
})

test("parse tolerates malformed JSON", () => {
  const s = settings.parse("}{ not json")
  assert.equal(s.defaultScope, "monitor")
  assert.equal(settings.parse("").defaultScope, "monitor")
})

test("boolean coercion", () => {
  assert.equal(settings.merge({ liveSelectedTile: "false" }).liveSelectedTile, false)
  assert.equal(settings.merge({ showMinimizedWindows: true }).showMinimizedWindows, true)
  assert.equal(settings.merge({ showMinimizedWindows: "yes" }).showMinimizedWindows, true, "non-bool falls back to default true")
})
