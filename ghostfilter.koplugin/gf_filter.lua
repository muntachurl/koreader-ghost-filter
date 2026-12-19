--[[
The live touch filter. Installed once per KOReader process; it wraps
Device.input.handleTouchEv, buffers each input frame, decides per contact
with gf_rules.lua, and replays only what survives.

Modes:
  "filter"  normal use: ghosts are dropped, everything else passes
  "capture" calibration: every contact is swallowed (the UI never sees it)
            and reported to the listener
When the config is disabled, events go straight through untouched.

Safety: any error in our own code turns the filter off for the rest of the
session (touch keeps working, stock behaviour) and is remembered in
Filter.last_error for the menu to show.
]]

local Rules = require("gf_rules")
local logger = require("logger")

local Filter = {
    installed = false,
    broken = false,
    last_error = nil,
    mode = "filter",
    listener = nil,       -- function(contact) called when a contact lifts
    on_blocked = nil,     -- function(contact) called for each ghost blocked in "filter" mode
    log_contacts = true,  -- one crash.log line per contact
    counters = { passed = 0, blocked = 0 },
}

local function log(...) logger.info("[ghostfilter]", ...) end

local EV_SYN, EV_ABS, SYN_REPORT = 0, 3, 0
local ABS_MT_SLOT, ABS_MT_TRACKING_ID = 0x2f, 0x39
local ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TOUCH_MAJOR = 0x35, 0x36, 0x30

--- Can this device's touch driver be filtered safely?
-- Returns true, or false and a reason.
function Filter.supported(input)
    local Input = require("device/input")
    if input.snow_protocol then
        return false, "snow"
    end
    if input.handleTouchEv ~= Input.handleTouchEv and input._abs_ev_handler ~= Input.handleTouchEv then
        return false, "protocol"
    end
    return true
end

function Filter.install(input, UIManager, getConfig)
    if Filter.installed then return true end
    local ok, why = Filter.supported(input)
    if not ok then
        log("not installed, unsupported touch driver:", why)
        return false, why
    end

    local orig_touch = input.handleTouchEv
    if orig_touch == input.voidEv and input._abs_ev_handler then
        -- touch input is currently ignored; wrap the real handler
        orig_touch = input._abs_ev_handler
    end

    local frame, slot = {}, 0
    local ghost, track, held, pos = {}, {}, {}, {}

    local function safeFeed(self, e)
        local ok2, res = pcall(orig_touch, self, e)
        if ok2 then return res end
        log("touch handler error, resetting:", res)
        pcall(self.newFrame, self)
    end

    local function evSec(t) return tonumber(t.sec) + tonumber(t.usec) / 1e6 end

    local function collect(out, res)
        if type(res) == "table" then
            for _, g in ipairs(res) do table.insert(out, g) end
        end
    end

    -- Feed a list of surviving events to KOReader, with slot markers. A contact
    -- that reuses a slot gets its full position re-sent, since KOReader may not
    -- have seen the slot's earlier (ghost) positions.
    local function replay(self, events)
        local cur
        for _, e in ipairs(events) do
            if cur ~= e.slot then
                safeFeed(self, { type = EV_ABS, code = ABS_MT_SLOT, value = e.slot, time = e.time })
                cur = e.slot
            end
            safeFeed(self, e)
            if e.code == ABS_MT_TRACKING_ID and e.value >= 0 and pos[e.slot] then
                for _, code in ipairs({ ABS_MT_POSITION_X, ABS_MT_POSITION_Y }) do
                    local v = pos[e.slot][code]
                    if v then safeFeed(self, { type = EV_ABS, code = code, value = v, time = e.time }) end
                end
            end
        end
    end

    local function flushHeld(self, s, out)
        local h = held[s]
        if not h then return end
        held[s] = nil
        for _, f in ipairs(h.frames) do
            replay(self, f.events)
            collect(out, safeFeed(self, { type = EV_SYN, code = SYN_REPORT, value = 0, time = f.syn }))
        end
    end

    local function finish(s, verdict, now)
        local c = track[s]
        if not c then return end
        track[s] = nil
        c.verdict = verdict or c.verdict
        c.dur_ms = math.floor((now - c.t0) * 1000 + 0.5)
        c.span = (c.ymax or 0) - (c.ymin or 0)
        c.t0 = nil; c.ymin = nil; c.ymax = nil
        if c.verdict then
            Filter.counters.blocked = Filter.counters.blocked + 1
        else
            Filter.counters.passed = Filter.counters.passed + 1
        end
        if Filter.log_contacts and Filter.mode == "filter" then
            log(string.format("%s x=%s y=%s major=%s dur=%dms frames=%d span=%d",
                c.verdict and ("blocked(" .. c.verdict .. ")") or "passed",
                tostring(c.x), tostring(c.y), tostring(c.major), c.dur_ms, c.frames, c.span))
        end
        if Filter.listener then
            local ok2, err = pcall(Filter.listener, c)
            if not ok2 then log("listener error:", err) end
        end
        if Filter.on_blocked and c.verdict and Filter.mode == "filter" then
            local ok2, err = pcall(Filter.on_blocked, c)
            if not ok2 then log("on_blocked error:", err) end
        end
    end

    local function core(self, ev, cfg)
        local syn = { sec = ev.time.sec, usec = ev.time.usec }
        local now = evSec(syn)
        local capture = Filter.mode == "capture"
        local min_dur = capture and 0 or (cfg.min_duration_ms or 0)

        -- latest positions/sizes per slot, from this frame
        local maj_now = {}
        for _, e in ipairs(frame) do
            if e.code == ABS_MT_POSITION_X or e.code == ABS_MT_POSITION_Y then
                pos[e.slot] = pos[e.slot] or {}
                pos[e.slot][e.code] = e.value
            elseif e.code == ABS_MT_TOUCH_MAJOR then
                maj_now[e.slot] = e.value
            end
        end

        local lifted, started = {}, {}
        for _, e in ipairs(frame) do
            if e.code == ABS_MT_TRACKING_ID then
                if e.value >= 0 then
                    local p = pos[e.slot] or {}
                    local x, y, major = p[ABS_MT_POSITION_X], p[ABS_MT_POSITION_Y], maj_now[e.slot]
                    local verdict = capture and "capture" or Rules.atDown(cfg, x, y, major)
                    ghost[e.slot] = verdict ~= nil
                    track[e.slot] = { t0 = now, x = x, y = y, major = major, frames = 0,
                                      ymin = y, ymax = y, verdict = verdict }
                    if not verdict and min_dur > 0 then started[e.slot] = true end
                else
                    lifted[e.slot] = true
                end
            end
        end

        for s in pairs(started) do
            local h = { t0 = now, frames = {} }
            held[s] = h
            UIManager:scheduleIn(min_dur / 1000 + 0.005, function()
                -- Still down after min_dur with no new frame: release it now.
                if held[s] ~= h then return end
                local out = {}
                flushHeld(input, s, out)
                for _, g in ipairs(out) do UIManager:handleInputEvent(g) end
            end)
        end

        local through, held_ev = {}, {}
        for _, e in ipairs(frame) do
            if e.code ~= ABS_MT_SLOT and not ghost[e.slot] then
                if held[e.slot] then
                    held_ev[e.slot] = held_ev[e.slot] or {}
                    table.insert(held_ev[e.slot], e)
                else
                    table.insert(through, e)
                end
            end
        end
        for s, evs in pairs(held_ev) do
            table.insert(held[s].frames, { events = evs, syn = syn })
        end

        for s, c in pairs(track) do
            local p = pos[s]
            local y = p and p[ABS_MT_POSITION_Y]
            if y then c.ymin = math.min(c.ymin or y, y); c.ymax = math.max(c.ymax or y, y) end
            c.frames = c.frames + 1
        end

        local out = {}
        for s, h in pairs(held) do
            local age_ms = (now - h.t0) * 1000
            if lifted[s] and age_ms < min_dur then
                held[s] = nil
                finish(s, "short", now)
            elseif lifted[s] or age_ms >= min_dur then
                flushHeld(self, s, out)
            end
        end
        for s in pairs(lifted) do
            finish(s, nil, now)
            ghost[s] = nil
        end

        replay(self, through)
        frame = {}
        collect(out, safeFeed(self, ev))
        return out
    end

    local filtered = function(self, ev)
        if Filter.broken then return safeFeed(self, ev) end
        local cfg = getConfig()
        if not cfg.enabled and Filter.mode ~= "capture" and next(held) == nil and next(track) == nil then
            frame = {}
            return safeFeed(self, ev)
        end
        if ev.type == EV_ABS then
            if ev.code == ABS_MT_SLOT then slot = ev.value end
            -- copy: the cdata buffer is reused after we return
            table.insert(frame, { type = ev.type, code = ev.code, value = ev.value,
                                  time = { sec = ev.time.sec, usec = ev.time.usec }, slot = slot })
            return
        end
        if ev.type ~= EV_SYN or ev.code ~= SYN_REPORT then
            return safeFeed(self, ev)
        end
        local ok2, res = pcall(core, self, ev, cfg.enabled and cfg or Rules.default())
        if ok2 then return res end
        -- Our bug: stop filtering, hand this frame over untouched.
        Filter.broken = true
        Filter.last_error = tostring(res)
        log("filter error, turning myself off for this session:", res)
        for _, e in ipairs(frame) do safeFeed(self, e) end
        frame, held, track, ghost = {}, {}, {}, {}
        return safeFeed(self, ev)
    end

    if input.handleTouchEv == input.voidEv then
        -- touch is ignored right now; we take effect when it is restored
        input._abs_ev_handler = filtered
    else
        input.handleTouchEv = filtered
        if input._abs_ev_handler == orig_touch then input._abs_ev_handler = filtered end
    end
    Filter.installed = true
    log("installed")
    return true
end

return Filter
