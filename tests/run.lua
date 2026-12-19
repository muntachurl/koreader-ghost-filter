-- Offline tests for the ghost filter plugin. Stubs the KOReader modules it needs.
-- Run from the repository root:  luajit tests/run.lua
package.path = "ghostfilter.koplugin/?.lua;" .. package.path

local fails, passes = 0, 0
local function check(name, cond)
    if cond then passes = passes + 1 else fails = fails + 1; print("FAIL " .. name) end
end

-- Stubs -------------------------------------------------------------------------------
local fed, tasks, handled = {}, {}, {}
local Input = {}
Input.handleTouchEv = function(self, ev)
    table.insert(fed, string.format("%d:%x:%d@%d.%06d", ev.type, ev.code, ev.value, ev.time.sec, ev.time.usec))
    if ev.type == 0 then return { "G" } end
end
Input.voidEv = function() end
package.preload["device/input"] = function() return Input end
package.preload["logger"] = function() return { info = function() end } end
local input = setmetatable({ newFrame = function() end }, { __index = Input })
input.handleTouchEv = Input.handleTouchEv
local UIManager = {
    scheduleIn = function(_, d, f) table.insert(tasks, { d = d, f = f }) end,
    handleInputEvent = function(_, g) table.insert(handled, g) end,
}

local Rules = require("gf_rules")
local Filter = require("gf_filter")
local Analyze = require("gf_analyze")

local cfg = {
    enabled = true, min_major = 30, min_duration_ms = 15,
    zones = {
        { x1 = 0, y1 = 475, x2 = 1072, y2 = 515, min_major = "block" },
        { x1 = 0, y1 = 722, x2 = 1072, y2 = 742, min_major = 40 },
    },
}
check("install", Filter.install(input, UIManager, function() return cfg end) == true)
check("install only once", Filter.install(input, UIManager, function() return cfg end) == true)

local function ev(t, code, value, sec, usec)
    return input:handleTouchEv({ type = t, code = code, value = value, time = { sec = sec, usec = usec } })
end
local function down(slot, id, x, y, maj, sec, usec)
    ev(3, 0x2f, slot, sec, usec); ev(3, 0x39, id, sec, usec); ev(3, 0x35, x, sec, usec)
    ev(3, 0x36, y, sec, usec); if maj then ev(3, 0x30, maj, sec, usec) end
    return ev(0, 0, 0, sec, usec)
end
local function up(slot, sec, usec)
    ev(3, 0x2f, slot, sec, usec); ev(3, 0x39, -1, sec, usec)
    return ev(0, 0, 0, sec, usec)
end
local function count(pat)
    local n = 0
    for _, f in ipairs(fed) do if f:find(pat, 1, true) then n = n + 1 end end
    return n
end
local contacts = {}
Filter.listener = function(c) table.insert(contacts, c) end

-- Filter: duration rule --------------------------------------------------------------
fed = {}
down(0, 10, 300, 900, 60, 100, 0); up(0, 100, 2000)
check("2 ms contact dropped", count("3:39:10") == 0 and count("3:39:-1") == 0)
check("2 ms contact reported as short", contacts[#contacts].verdict == "short" and contacts[#contacts].dur_ms == 2)

fed = {}
down(0, 11, 300, 900, 60, 200, 0)
check("tap held at first", count("3:39:11") == 0)
local res = up(0, 200, 120000)
local i_down, i_up
for i, f in ipairs(fed) do
    if f == "3:39:11@200.000000" then i_down = i end
    if f == "3:39:-1@200.120000" then i_up = i end
end
check("tap replayed with original time, down before up", i_down and i_up and i_down < i_up)
check("gestures returned", type(res) == "table" and #res >= 1)
check("tap reported as passed", contacts[#contacts].verdict == nil and contacts[#contacts].dur_ms == 120)

fed = {}; tasks = {}
down(0, 12, 300, 900, 60, 300, 0)
check("hold timer scheduled", #tasks == 1 and tasks[1].d > 0.015 and tasks[1].d < 0.05)
tasks[1].f()
check("still finger released by timer", count("3:39:12@300.000000") == 1)
up(0, 301, 0)
check("later lift passes", count("3:39:-1@301.000000") == 1)

fed = {}; tasks = {}
down(0, 13, 300, 900, 60, 400, 0)
ev(3, 0x2f, 0, 400, 20000); ev(3, 0x36, 910, 400, 20000); ev(0, 0, 0, 400, 20000)
check("moving contact released on 2nd frame", count("3:39:13@400.000000") == 1 and count("3:36:910@400.020000") == 1)
tasks[1].f()
check("stale timer does nothing", count("3:39:13") == 1)
up(0, 400, 300000)
check("span measured", contacts[#contacts].span == 10)

-- Filter: position and size rules -------------------------------------------------------
fed = {}
down(0, 14, 300, 900, 20, 500, 0); up(0, 500, 100000)
check("small contact blocked", count("3:39:14") == 0 and contacts[#contacts].verdict == "size")
fed = {}
down(0, 15, 300, 732, 35, 600, 0); up(0, 600, 100000)
down(0, 16, 300, 900, 35, 601, 0); up(0, 601, 100000)
check("zone size limit stricter", count("3:39:15") == 0 and count("3:39:16") == 1)
fed = {}
down(0, 17, 300, 500, 90, 700, 0); up(0, 700, 100000)
check("block zone drops even big contacts", count("3:39:17") == 0 and contacts[#contacts].verdict == "zone")
fed = {}
down(1, 18, 500, 900, nil, 710, 0); up(1, 710, 100000)
check("size rule on: contact without a size is blocked", count("3:39:18") == 0 and contacts[#contacts].verdict == "nosize")
cfg.min_major = 0
fed = {}
down(1, 19, 500, 900, nil, 720, 0); up(1, 720, 100000)
check("size rule off: contact without a size passes", count("3:39:19") == 1)
cfg.min_major = 30

-- Two fingers: a ghost in one slot must not hide the real finger in the other
fed = {}
ev(3, 0x2f, 0, 800, 0); ev(3, 0x39, 20, 800, 0); ev(3, 0x35, 300, 800, 0); ev(3, 0x36, 495, 800, 0); ev(3, 0x30, 60, 800, 0)
ev(3, 0x2f, 1, 800, 0); ev(3, 0x39, 21, 800, 0); ev(3, 0x35, 600, 800, 0); ev(3, 0x36, 1000, 800, 0); ev(3, 0x30, 60, 800, 0)
ev(0, 0, 0, 800, 0)
up(0, 800, 50000); up(1, 800, 100000)
check("ghost slot dropped, real slot kept", count("3:39:20") == 0 and count("3:39:21") == 1)

-- Capture mode ------------------------------------------------------------------------
fed = {}; contacts = {}
Filter.mode = "capture"
down(0, 30, 300, 900, 80, 900, 0); up(0, 900, 150000)
check("capture swallows everything", count("3:39:30") == 0)
check("capture reports the contact", #contacts == 1 and contacts[1].x == 300 and contacts[1].major == 80 and contacts[1].dur_ms == 150)
Filter.mode = "filter"

-- on_blocked hook: called for ghosts in filter mode only -----------------------------------
local blocked_seen = {}
Filter.on_blocked = function(c) table.insert(blocked_seen, c) end
down(0, 32, 300, 500, 90, 920, 0); up(0, 920, 100000)      -- in a block zone
down(0, 33, 300, 900, 60, 921, 0); up(0, 921, 100000)      -- real tap
Filter.mode = "capture"
down(0, 34, 300, 500, 90, 922, 0); up(0, 922, 100000)      -- capture: not reported as blocked
Filter.mode = "filter"
check("on_blocked: one call, for the ghost", #blocked_seen == 1 and blocked_seen[1].y == 500 and blocked_seen[1].verdict == "zone")
Filter.on_blocked = nil

-- Disabled config passes straight through ------------------------------------------------
fed = {}
cfg.enabled = false
down(0, 31, 300, 500, 5, 950, 0); up(0, 950, 1000)
check("disabled: nothing filtered", count("3:39:31") == 1 and count("3:39:-1") == 1)
cfg.enabled = true

-- Safety: an error in our code turns the filter off, touch keeps working --------------------
fed = {}
local real_atDown = Rules.atDown
Rules.atDown = function() error("boom") end
down(0, 40, 300, 900, 60, 1000, 0)
check("error: filter marks itself broken", Filter.broken == true and Filter.last_error:find("boom") ~= nil)
check("error: frame handed over untouched", count("3:39:40") == 1)
up(0, 1000, 100000)
check("error: later events pass", count("3:39:-1@1000.100000") == 1)
Rules.atDown = real_atDown

-- Analysis ----------------------------------------------------------------------------------
-- Synthetic recording shaped like the real KT5 data: a hot spot at y=732 (small),
-- a row of ghosts across X at y~1265, a few scattered ones; real taps 40-90 in size.
local rnd = 12345
local function rand(a, b) rnd = (rnd * 1103515245 + 12345) % 2147483648; return a + rnd % (b - a + 1) end
local ghosts, taps = {}, {}
for _ = 1, 60 do table.insert(ghosts, { x = rand(500, 510), y = 732, major = rand(8, 28), dur_ms = rand(0, 120) }) end
for _ = 1, 40 do table.insert(ghosts, { x = rand(0, 1072), y = rand(1258, 1272), major = rand(10, 38), dur_ms = rand(0, 3) }) end
for _ = 1, 10 do table.insert(ghosts, { x = rand(0, 1072), y = rand(0, 1448), major = rand(5, 25), dur_ms = rand(10, 100) }) end
for i = 1, 12 do table.insert(taps, { x = rand(100, 1000), y = rand(100, 1400), major = 40 + i * 4, dur_ms = rand(60, 200) }) end

local r = Analyze.suggest(ghosts, taps, 1072, 1448)
check("analysis: size limit below every real tap", r.config.min_major > 0 and r.config.min_major < 44)
check("analysis: duration within half the shortest tap", r.config.min_duration_ms >= 5 and r.config.min_duration_ms <= 30)
local hit732, row1265 = false, false
for _, z in ipairs(r.config.zones) do
    if z.y1 <= 732 and z.y2 >= 732 and z.x1 <= 505 and z.x2 >= 505 then hit732 = true end
    if z.y1 <= 1265 and z.y2 >= 1265 and z.x1 == 0 and z.x2 == 1072 then row1265 = true end
end
check("analysis: finds the y=732 hot spot", hit732)
check("analysis: finds the y~1265 row as a full-width band", row1265)
check("analysis: blocks no real taps", r.stats.taps_blocked == 0)
check("analysis: blocks most ghosts", r.stats.ghosts_blocked >= 100)

local r2 = Analyze.suggest({}, {}, 1072, 1448)
check("analysis: empty data gives a safe config", #r2.config.zones == 0 and r2.config.min_major == 0)
local codes = {}
for _, n in ipairs(r2.notes) do codes[n.code] = true end
check("analysis: empty data explained", codes.few_ghosts and codes.few_taps)

local spread = {}
for _ = 1, 200 do table.insert(spread, { x = rand(0, 1072), y = rand(0, 1448), major = rand(45, 90), dur_ms = rand(50, 150) }) end
local r3 = Analyze.suggest(spread, taps, 1072, 1448)
local spread_note = false
for _, n in ipairs(r3.notes) do if n.code == "spread_out" then spread_note = true end end
check("analysis: ghosts all over the screen flagged as likely hardware", spread_note)
check("analysis: no huge blocked areas for spread-out ghosts", r3.stats.taps_blocked == 0)

local nosize = {}
for _, g in ipairs(ghosts) do table.insert(nosize, { x = g.x, y = g.y, dur_ms = g.dur_ms }) end
local nstaps = {}
for _, t in ipairs(taps) do table.insert(nstaps, { x = t.x, y = t.y, dur_ms = t.dur_ms }) end
local r4 = Analyze.suggest(nosize, nstaps, 1072, 1448)
check("analysis: no size data -> size rule off", r4.config.min_major == 0)
check("analysis: no size data -> small hot spots blocked", #r4.config.zones > 0)

-- Real recording: KT5, 2026-12-18, 81 ghosts on one sensor line (y=732) across the width.
local real = {}
for line in io.lines("tests/fixtures/kt5_ghosts_2026-12-18.txt") do
    local x, y, m, d = line:match("^(%S+) (%S+) (%S+) (%S+)")
    table.insert(real, { x = tonumber(x), y = tonumber(y), major = tonumber(m), dur_ms = tonumber(d) })
end
local rr = Analyze.suggest(real, taps, 1072, 1448)
local band
for _, z in ipairs(rr.config.zones) do
    if z.y1 <= 732 and z.y2 >= 732 and z.x1 == 0 and z.x2 == 1072 then band = z end
end
check("real data: one full-width band over y=732", band ~= nil)
check("real data: band is thin", band and band.y2 - band.y1 <= 40)
check("real data: no other zones", #rr.config.zones == 1)
check("real data: blocks nearly all ghosts", rr.stats.ghosts_blocked >= #real - 1)
check("real data: blocks no real taps", rr.stats.taps_blocked == 0)

-- Dropped areas: what the current filter covers that a suggestion doesn't --------------------
local old = { zones = {
    { x1 = 0, y1 = 475, x2 = 1072, y2 = 515, min_major = "block" },
    { x1 = 0, y1 = 1125, x2 = 1072, y2 = 1175, min_major = "block" },
    { x1 = 0, y1 = 722, x2 = 1072, y2 = 742, min_major = 40 },
} }
local new = { enabled = true, min_major = 13, min_duration_ms = 30, zones = {
    { x1 = 0, y1 = 720, x2 = 1072, y2 = 747, min_major = "block" },   -- covers the 722-742 strip
    { x1 = 0, y1 = 490, x2 = 600, y2 = 500, min_major = "block" },    -- only a sliver of 475-515
} }
local dz = Analyze.droppedZones(old, new)
check("dropped: strip covered by a new band is not dropped", #dz == 2)
check("dropped: barely-overlapping strip counts as dropped", dz[1] and dz[1].y1 == 475)
check("dropped: missing strip is dropped, rule kept", dz[2] and dz[2].y1 == 1125 and dz[2].min_major == "block")
check("dropped: nothing dropped from an empty config", #Analyze.droppedZones({ zones = {} }, new) == 0)
check("dropped: nil config handled", #Analyze.droppedZones(nil, new) == 0)
local merged = Analyze.withZones(new, dz)
check("keep: merged config has old and new areas", #merged.zones == 4 and merged.min_major == 13)
check("keep: original suggestion untouched", #new.zones == 2)
check("keep: kept strip blocks ghosts there", Rules.classify(merged, { x = 500, y = 1150, major = 80, dur_ms = 100 }) == "zone")

print(string.format("%d passed, %d failed", passes, fails))
os.exit(fails == 0 and 0 or 1)
