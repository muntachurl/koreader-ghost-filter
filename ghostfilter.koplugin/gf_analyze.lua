--[[
Turns recordings into a suggested filter config.

  ghosts: contacts recorded while nobody touched the screen (all are ghosts)
  taps:   contacts from the guided tap test (all are real)
  each contact: { x =, y =, major = (nil if the panel has no size), dur_ms = }

Pure Lua, no KOReader dependencies, so it can be tested anywhere.
]]

local Rules = require("gf_rules")

local Analyze = {}

local CELL = 16          -- grid size for hotspot search, px
local ROW = 8            -- row height for band search, px
local PAD = 8            -- padding added around each zone, px
local MAX_BLOCK_H = 64   -- zones taller than this are never fully blocked
local DEFAULT_DURATION = 15
local MAX_DURATION = 30

local function sorted(list, key)
    local out = {}
    for _, c in ipairs(list) do
        if c[key] ~= nil then table.insert(out, c[key]) end
    end
    table.sort(out)
    return out
end

local function percentile(s, p)
    if #s == 0 then return nil end
    local i = math.max(1, math.min(#s, math.ceil(#s * p)))
    return s[i]
end

local function inRect(z, c)
    return c.x ~= nil and c.y ~= nil and c.x >= z.x1 and c.x <= z.x2 and c.y >= z.y1 and c.y <= z.y2
end

-- Connected components of hot cells (8-neighbour) -> bounding boxes in px.
local function cellZones(hot, w, h)
    local seen, zones = {}, {}
    for key in pairs(hot) do
        if not seen[key] then
            local cx0, cy0 = key:match("(%-?%d+),(%-?%d+)")
            local stack = { { tonumber(cx0), tonumber(cy0) } }
            seen[key] = true
            local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
            while #stack > 0 do
                local c = table.remove(stack)
                x1, y1 = math.min(x1, c[1]), math.min(y1, c[2])
                x2, y2 = math.max(x2, c[1]), math.max(y2, c[2])
                for dx = -1, 1 do
                    for dy = -1, 1 do
                        local k = (c[1] + dx) .. "," .. (c[2] + dy)
                        if hot[k] and not seen[k] then
                            seen[k] = true
                            table.insert(stack, { c[1] + dx, c[2] + dy })
                        end
                    end
                end
            end
            table.insert(zones, {
                x1 = math.max(0, x1 * CELL - PAD), y1 = math.max(0, y1 * CELL - PAD),
                x2 = math.min(w, (x2 + 1) * CELL - 1 + PAD), y2 = math.min(h, (y2 + 1) * CELL - 1 + PAD),
            })
        end
    end
    return zones
end

-- Full-width bands from rows where ghosts gather and spread out along X
-- (a faulty sensor line). Rows whose ghosts sit in one spot are left to cellZones.
local function rowZones(list, w, h, threshold)
    local count, xmin, xmax = {}, {}, {}
    for _, c in ipairs(list) do
        if c.y and c.x then
            local r = math.floor(c.y / ROW)
            count[r] = (count[r] or 0) + 1
            xmin[r] = math.min(xmin[r] or c.x, c.x)
            xmax[r] = math.max(xmax[r] or c.x, c.x)
        end
    end
    local rows = {}
    for r, n in pairs(count) do
        if n >= threshold and (xmax[r] - xmin[r]) >= w * 0.4 then table.insert(rows, r) end
    end
    table.sort(rows)
    local zones, cur = {}, nil
    for _, r in ipairs(rows) do
        if cur and r <= cur.r2 + 1 then
            cur.r2 = r
        else
            cur = { r1 = r, r2 = r }
            table.insert(zones, cur)
        end
    end
    for i, z in ipairs(zones) do
        zones[i] = { x1 = 0, x2 = w, y1 = math.max(0, z.r1 * ROW - PAD), y2 = math.min(h, (z.r2 + 1) * ROW - 1 + PAD) }
    end
    return zones
end

local function count(list, cfg)
    local n = 0
    for _, c in ipairs(list) do
        if Rules.classify(cfg, c) then n = n + 1 end
    end
    return n
end

--- Main entry. Returns { config =, stats =, notes = { {code =, ...}, ... } }
function Analyze.suggest(ghosts, taps, w, h)
    local notes = {}
    local cfg = { enabled = true, min_major = 0, min_duration_ms = DEFAULT_DURATION, zones = {} }

    local tap_major = sorted(taps, "major")
    local ghost_major = sorted(ghosts, "major")
    local has_major = #tap_major > 0 or #ghost_major > 0
    if not has_major then table.insert(notes, { code = "no_size" }) end
    if #ghosts < 5 then table.insert(notes, { code = "few_ghosts", n = #ghosts }) end
    if #taps < 5 then table.insert(notes, { code = "few_taps", n = #taps }) end

    -- Duration: never more than half the shortest real tap.
    local tap_dur = sorted(taps, "dur_ms")
    if #tap_dur > 0 then
        local cap = math.floor(tap_dur[1] * 0.5 / 5) * 5
        local want = DEFAULT_DURATION
        for _, c in ipairs(ghosts) do
            if c.dur_ms and c.dur_ms >= DEFAULT_DURATION and c.dur_ms < MAX_DURATION then
                want = MAX_DURATION
                break
            end
        end
        cfg.min_duration_ms = math.max(0, math.min(cap, want))
    end

    -- Size: below nearly every real tap, with a 15% margin for lighter taps in daily use.
    local tap_floor
    if #tap_major >= 5 then
        local allowed = math.floor(#tap_major * 0.02)
        tap_floor = tap_major[allowed + 1]
        cfg.min_major = math.floor(tap_floor * 0.85)
    end

    -- Zones: where ghosts start, first as compact hotspots, then as rows.
    if #ghosts >= 5 then
        local threshold = math.max(3, math.ceil(#ghosts * 0.02))
        -- Rows first, so one faulty line becomes one band rather than many spots.
        local zones = rowZones(ghosts, w, h, threshold)
        local cells = {}
        for _, c in ipairs(ghosts) do
            local covered = false
            for _, z in ipairs(zones) do
                if inRect(z, c) then covered = true break end
            end
            if not covered and c.x and c.y then
                local k = math.floor(c.x / CELL) .. "," .. math.floor(c.y / CELL)
                cells[k] = (cells[k] or 0) + 1
            end
        end
        local hot = {}
        for k, n in pairs(cells) do
            if n >= threshold then hot[k] = true end
        end
        for _, z in ipairs(cellZones(hot, w, h)) do table.insert(zones, z) end

        for _, z in ipairs(zones) do
            local inside = {}
            for _, c in ipairs(ghosts) do
                if inRect(z, c) then table.insert(inside, c) end
            end
            z.ghosts = #inside
            local zmaj = sorted(inside, "major")
            local small = (z.y2 - z.y1) <= MAX_BLOCK_H or (z.x2 - z.x1) <= MAX_BLOCK_H
            if #zmaj > 0 and tap_floor then
                -- A recording only samples the ghosts; the ones that leak later are the
                -- bigger ones from the same spot. So a hot spot always gets the stricter
                -- limit (the smallest real tap) instead of the global one with its margin.
                local need = percentile(zmaj, 0.95) + 1
                if need <= tap_floor then
                    z.min_major = tap_floor
                elseif small then
                    z.min_major = Rules.BLOCK
                else
                    z.min_major = tap_floor
                    table.insert(notes, { code = "big_zone_partial", zone = z })
                end
            elseif small then
                z.min_major = Rules.BLOCK
            else
                table.insert(notes, { code = "big_zone_skipped", zone = z })
            end
        end
        for _, z in ipairs(zones) do
            if z.min_major ~= nil then
                table.insert(cfg.zones, { x1 = z.x1, y1 = z.y1, x2 = z.x2, y2 = z.y2, min_major = z.min_major })
            end
        end
    end

    local stats = {
        ghosts = #ghosts, taps = #taps,
        ghosts_blocked = count(ghosts, cfg),
        taps_blocked = count(taps, cfg),
    }
    if #ghosts >= 20 and stats.ghosts_blocked < #ghosts * 0.5 then
        table.insert(notes, { code = "spread_out" })
    end
    return { config = cfg, stats = stats, notes = notes }
end

local function rectArea(z)
    return math.max(1, z.x2 - z.x1) * math.max(1, z.y2 - z.y1)
end

local function overlap(a, b)
    local w = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
    local h = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
    if w <= 0 or h <= 0 then return 0 end
    return w * h
end

--- Areas of the current config that a new config would no longer cover.
-- An old area counts as covered when at least half of it lies inside one new area.
function Analyze.droppedZones(old_cfg, new_cfg)
    local dropped = {}
    for _, oz in ipairs((old_cfg and old_cfg.zones) or {}) do
        local best = 0
        for _, nz in ipairs(new_cfg.zones or {}) do
            best = math.max(best, overlap(oz, nz))
        end
        if best < rectArea(oz) * 0.5 then
            table.insert(dropped, { x1 = oz.x1, y1 = oz.y1, x2 = oz.x2, y2 = oz.y2, min_major = oz.min_major })
        end
    end
    return dropped
end

--- A copy of cfg with extra areas added.
function Analyze.withZones(cfg, extra)
    local out = {}
    for k, v in pairs(cfg) do out[k] = v end
    out.zones = {}
    for _, z in ipairs(cfg.zones or {}) do table.insert(out.zones, z) end
    for _, z in ipairs(extra) do
        table.insert(out.zones, { x1 = z.x1, y1 = z.y1, x2 = z.x2, y2 = z.y2, min_major = z.min_major })
    end
    return out
end

--- How well would a config do on these recordings?
function Analyze.evaluate(cfg, ghosts, taps)
    return {
        ghosts = #ghosts, taps = #taps,
        ghosts_blocked = count(ghosts, cfg),
        taps_blocked = count(taps, cfg),
    }
end

return Analyze
