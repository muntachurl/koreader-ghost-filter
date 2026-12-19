--[[
Wizard screens: hands-off recording, guided tap test, results.

During recording and the tap test the filter runs in "capture" mode: every
contact is swallowed (so ghosts can't press anything) and reported to us.
That is why these screens have no buttons. To stop early: press and hold
anywhere for 3 seconds, then lift.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local MultiConfirmBox = require("ui/widget/multiconfirmbox")
local PluginShare = require("pluginshare")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Screen = Device.screen
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template

local Analyze = require("gf_analyze")
local Filter = require("gf_filter")
local Rules = require("gf_rules")
local Store = require("gf_store")

local UI = {}

local STOP_HOLD_MS = 3000
local TAP_IDLE_TIMEOUT = 180 -- seconds without progress before the tap test gives up

-- Touch coordinates are unrotated; the screen may be rotated.
local function toView(x, y)
    local g = { ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 } }
    local ok = pcall(Device.input.gesture_detector.adjustGesCoordinate, Device.input.gesture_detector, g)
    if not ok then return x, y end
    return g.pos.x, g.pos.y
end

function UI.nativeSize()
    local w, h = Screen:getWidth(), Screen:getHeight()
    local rot = Screen:getTouchRotation()
    if rot == 1 or rot == 3 then w, h = h, w end
    return w, h
end

local function fmtTime(sec)
    sec = math.max(0, math.floor(sec))
    local h, m, s = math.floor(sec / 3600), math.floor(sec % 3600 / 60), sec % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%d:%02d", m, s)
end

local function keepAwake(on)
    if on then
        UIManager:preventStandby()
        PluginShare.pause_auto_suspend = true
    else
        UIManager:allowStandby()
        PluginShare.pause_auto_suspend = false
    end
end

-- A full-screen page with a title and text; subclasses can draw on top.
local Page = InputContainer:extend{
    title = "",
    body = "",
    covers_fullscreen = true,
}

function Page:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self:build()
end

function Page:build()
    local w = math.floor(self.dimen.w * 0.85)
    self[1] = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE, bordersize = 0, padding = 0,
        CenterContainer:new{
            dimen = self.dimen:copy(),
            VerticalGroup:new{
                align = "center",
                TextWidget:new{ text = self.title, face = Font:getFace("tfont", 26), bold = true, max_width = w },
                VerticalSpan:new{ width = Size.span.vertical_large * 2 },
                TextBoxWidget:new{ text = self.body, face = Font:getFace("cfont", 21), width = w, alignment = "center" },
            },
        },
    }
end

function Page:refresh(mode)
    self:build()
    UIManager:setDirty(self, function() return mode or "ui", self.dimen end)
end

-- Capture session plumbing -------------------------------------------------

local function startCapture(on_contact)
    Filter.mode = "capture"
    Filter.listener = on_contact
    keepAwake(true)
end

local function stopCapture()
    Filter.mode = "filter"
    Filter.listener = nil
    keepAwake(false)
end

-- Step 1: hands-off recording ------------------------------------------------

local HandsOff = Page:extend{}

function HandsOff:init()
    self.title = _("Don't touch the screen")
    self.found = {}
    self.deadline = os.time() + self.duration
    self:setBody()
    Page.init(self)
    startCapture(function(c) self:onContact(c) end)
    self.tick = function() self:onTick() end
    UIManager:scheduleIn(1, self.tick)
end

function HandsOff:setBody()
    self.body = T(_("Recording ghost touches. Leave the Kindle where it is.\n\nTime left: %1\nGhosts found: %2\n\nTo stop early, press and hold anywhere for 3 seconds, then lift."),
        fmtTime(self.deadline - os.time()), #self.found)
end

function HandsOff:onContact(c)
    if c.dur_ms >= STOP_HOLD_MS then
        return self:finish(true)
    end
    table.insert(self.found, c)
end

function HandsOff:onTick()
    if self.done then return end
    if os.time() >= self.deadline then return self:finish(false) end
    self:setBody()
    self:refresh()
    -- e-ink: update every 10 s for the first minute, then every minute
    local left = self.deadline - os.time()
    local elapsed = self.duration - left
    UIManager:scheduleIn(math.max(1, math.min(elapsed < 60 and 10 or 60, left)), self.tick)
end

function HandsOff:finish(stopped_early)
    if self.done then return end
    self.done = true
    UIManager:unschedule(self.tick)
    stopCapture()
    Store.append("ghosts", self.found)
    UIManager:close(self, "full")
    if self.on_done then self.on_done(#self.found, stopped_early) end
end

function HandsOff:onSuspend()
    self:finish(true)
end

-- Step 2: guided tap test ----------------------------------------------------

local TapTest = Page:extend{}

function TapTest:init()
    self.title = _("Tap the targets")
    self.targets = {}
    local cols, rows = { 0.15, 0.5, 0.85 }, { 0.12, 0.37, 0.63, 0.88 }
    local light = false
    for _, fy in ipairs(rows) do
        for _, fx in ipairs(cols) do
            table.insert(self.targets, { fx = fx, fy = fy, light = light })
            light = not light
        end
    end
    self.idx = 1
    self.taps = {}
    self.radius = math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * 0.09)
    self:setBody()
    Page.init(self)
    startCapture(function(c) self:onContact(c) end)
    self.watchdog = function() self:finish(true) end
    UIManager:scheduleIn(TAP_IDLE_TIMEOUT, self.watchdog)
end

function TapTest:setBody()
    local t = self.targets[self.idx]
    self.body = T(_("Target %1 of %2: %3\n\nPress and hold for 3 seconds to cancel."),
        self.idx, #self.targets, t and (t.light and _("tap it LIGHTLY") or _("tap it normally")) or "")
end

function TapTest:build()
    -- instructions go in the half of the screen away from the target
    local t = self.targets[self.idx]
    local half = math.floor(self.dimen.h / 2)
    local w = math.floor(self.dimen.w * 0.85)
    local box = CenterContainer:new{
        dimen = Geom:new{ w = self.dimen.w, h = half },
        VerticalGroup:new{
            align = "center",
            TextWidget:new{ text = self.title, face = Font:getFace("tfont", 26), bold = true, max_width = w },
            VerticalSpan:new{ width = Size.span.vertical_large * 2 },
            TextBoxWidget:new{ text = self.body, face = Font:getFace("cfont", 21), width = w, alignment = "center" },
        },
    }
    local gap = VerticalSpan:new{ width = half }
    local lower = t and t.fy < 0.5
    self[1] = VerticalGroup:new{ align = "left", lower and gap or box, lower and box or gap }
end

function TapTest:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    InputContainer.paintTo(self, bb, x, y)
    local t = self.targets[self.idx]
    if not t then return end
    local cx, cy = math.floor(self.dimen.w * t.fx), math.floor(self.dimen.h * t.fy)
    local r = self.radius
    bb:paintBorder(cx - r, cy - r, 2 * r, 2 * r, 3, Blitbuffer.COLOR_BLACK)
    bb:paintRect(cx - r, cy - 1, 2 * r, 3, Blitbuffer.COLOR_BLACK)
    bb:paintRect(cx - 1, cy - r, 3, 2 * r, Blitbuffer.COLOR_BLACK)
    bb:paintRect(cx - 8, cy - 8, 17, 17, Blitbuffer.COLOR_BLACK)
end

function TapTest:onContact(c)
    if c.dur_ms >= STOP_HOLD_MS then return self:finish(true) end
    local t = self.targets[self.idx]
    if not t or not c.x then return end
    local vx, vy = toView(c.x, c.y)
    local cx, cy = self.dimen.w * t.fx, self.dimen.h * t.fy
    if (vx - cx) ^ 2 + (vy - cy) ^ 2 > (self.radius * 1.3) ^ 2 then return end -- not aimed at the target
    table.insert(self.taps, c)
    self.idx = self.idx + 1
    UIManager:unschedule(self.watchdog)
    if self.idx > #self.targets then return self:finish(false) end
    UIManager:scheduleIn(TAP_IDLE_TIMEOUT, self.watchdog)
    self:setBody()
    self:refresh("ui")
end

function TapTest:finish(cancelled)
    if self.done then return end
    self.done = true
    UIManager:unschedule(self.watchdog)
    stopCapture()
    if not cancelled then
        Store.clear("taps")
        Store.append("taps", self.taps)
    end
    UIManager:close(self, "full")
    if self.on_done then self.on_done(not cancelled) end
end

function TapTest:onSuspend()
    self:finish(true)
end

-- Results ----------------------------------------------------------------------

local HeatMap = Widget:extend{}

function HeatMap:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
end

function HeatMap:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local sx, sy = self.width / Screen:getWidth(), self.height / Screen:getHeight()
    local nw, nh = UI.nativeSize()
    local function pt(nx, ny)
        -- areas may extend past the screen edge; keep the drawing inside the map
        nx = math.max(0, math.min(nw - 1, nx))
        ny = math.max(0, math.min(nh - 1, ny))
        local vx, vy = toView(nx, ny)
        return x + math.floor(vx * sx), y + math.floor(vy * sy)
    end
    bb:paintRect(x, y, self.width, self.height, Blitbuffer.COLOR_WHITE)
    for _, z in ipairs(self.config.zones or {}) do
        local ax, ay = pt(z.x1, z.y1)
        local bx, by = pt(z.x2, z.y2)
        local color = z.min_major == Rules.BLOCK and Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_LIGHT_GRAY
        bb:paintRect(math.min(ax, bx), math.min(ay, by), math.max(2, math.abs(bx - ax)), math.max(2, math.abs(by - ay)), color)
    end
    -- areas of the current filter that this suggestion would drop: outlined
    for _, z in ipairs(self.dropped or {}) do
        local ax, ay = pt(z.x1, z.y1)
        local bx, by = pt(z.x2, z.y2)
        local rx, ry = math.min(ax, bx), math.min(ay, by)
        local rw, rh = math.max(6, math.abs(bx - ax)), math.max(6, math.abs(by - ay))
        bb:paintBorder(rx - 2, ry - 2, rw + 4, rh + 4, 2, Blitbuffer.COLOR_BLACK)
    end
    for _, c in ipairs(self.taps) do
        if c.x then
            local px, py = pt(c.x, c.y)
            bb:paintBorder(px - 5, py - 5, 11, 11, 2, Blitbuffer.COLOR_DARK_GRAY)
        end
    end
    for _, c in ipairs(self.ghosts) do
        if c.x then
            local px, py = pt(c.x, c.y)
            bb:paintRect(px - 2, py - 2, 5, 5, Blitbuffer.COLOR_BLACK)
        end
    end
    bb:paintBorder(x, y, self.width, self.height, 2, Blitbuffer.COLOR_BLACK)
end

local Results = InputContainer:extend{ covers_fullscreen = true }

local function noteText(n)
    if n.code == "no_size" then
        return _("Your screen doesn't report touch size, so only position and duration rules are used.")
    elseif n.code == "few_ghosts" then
        return T(_("Only %1 ghosts were recorded. Record for longer for a better filter."), n.n)
    elseif n.code == "few_taps" then
        return _("The tap test wasn't finished, so size limits are left off.")
    elseif n.code == "spread_out" then
        return _("Ghosts are spread across the screen, so the filter can only partly help. This often means a hardware fault, such as a damaged or lifting screen layer.")
    elseif n.code == "big_zone_partial" or n.code == "big_zone_skipped" then
        return _("One large ghost area can't be blocked without also blocking real taps there; it gets a size limit instead.")
    end
    return n.code
end

function Results:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    local w = math.floor(self.dimen.w * 0.9)
    local map_h = math.floor(self.dimen.h * 0.42)
    local map_w = math.floor(map_h * self.dimen.w / self.dimen.h)
    local s = self.stats
    local lines = {}
    if s.ghosts > 0 then
        table.insert(lines, T(_("Blocks %1 of %2 recorded ghosts (%3%)."), s.ghosts_blocked, s.ghosts,
            math.floor(s.ghosts_blocked * 100 / s.ghosts + 0.5)))
    else
        table.insert(lines, _("No ghosts recorded yet."))
    end
    if s.taps > 0 then
        table.insert(lines, T(_("Would also block %1 of your %2 test taps."), s.taps_blocked, s.taps))
    end
    local cfg = self.config
    local nz = #(cfg.zones or {})
    table.insert(lines, T(_("Rules: %1, size limit %2, shortest touch %3 ms."),
        T(N_("1 zone", "%1 zones", nz), nz), cfg.min_major > 0 and cfg.min_major or _("off"), cfg.min_duration_ms))
    for _, n in ipairs(self.notes or {}) do table.insert(lines, noteText(n)) end
    local nd = #(self.dropped or {})
    if nd > 0 then
        table.insert(lines, T(N_("Your current filter has 1 more area that this recording didn't find ghosts in (outlined). You'll choose whether to keep it.",
                                 "Your current filter has %1 more areas that this recording didn't find ghosts in (outlined). You'll choose whether to keep them.", nd), nd))
    end
    local legend = _("■ ghost   □ your tap   dark grey = blocked   light grey = stricter size")
    if nd > 0 then legend = legend .. "   " .. _("outline = current area not in this suggestion") end

    local buttons = {}
    if self.on_apply then
        table.insert(buttons, { text = _("Cancel"), callback = function() self:close() end })
        table.insert(buttons, { text = _("Apply"), callback = function() self:close(); self.on_apply() end })
    else
        table.insert(buttons, { text = _("Close"), callback = function() self:close() end })
    end

    self[1] = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE, bordersize = 0, padding = 0,
        CenterContainer:new{
            dimen = self.dimen:copy(),
            VerticalGroup:new{
                align = "center",
                TextWidget:new{ text = self.title or _("Suggested filter"), face = Font:getFace("tfont", 24), bold = true },
                VerticalSpan:new{ width = Size.span.vertical_large },
                HeatMap:new{ width = map_w, height = map_h, config = cfg, ghosts = self.ghosts, taps = self.taps,
                             dropped = self.dropped },
                VerticalSpan:new{ width = Size.span.vertical_default },
                TextBoxWidget:new{ text = legend, face = Font:getFace("cfont", 16),
                                   width = w, alignment = "center" },
                VerticalSpan:new{ width = Size.span.vertical_large },
                TextBoxWidget:new{ text = table.concat(lines, "\n"), face = Font:getFace("cfont", 19), width = w },
                VerticalSpan:new{ width = Size.span.vertical_large },
                ButtonTable:new{ width = w, buttons = { buttons }, zero_sep = true, show_parent = self },
            },
        },
    }
end

function Results:close()
    UIManager:close(self, "full")
end

function UI.showResults(opts)
    UIManager:show(Results:new(opts), "full")
end

-- Flows --------------------------------------------------------------------------

local function ago(t)
    local d = os.time() - t
    if d < 90 then return _("just now") end
    if d < 90 * 60 then return T(_("%1 minutes ago"), math.floor(d / 60 + 0.5)) end
    if d < 36 * 3600 then return T(_("%1 hours ago"), math.floor(d / 3600 + 0.5)) end
    return T(_("%1 days ago"), math.floor(d / 86400 + 0.5))
end

-- Plain-words position of an area, plus what it has done since counting began.
function UI.describeZone(z)
    local w, h = UI.nativeSize()
    local where
    local down = math.floor((math.max(0, z.y1) + math.min(h, z.y2)) / 2 * 100 / h + 0.5)
    if z.x1 <= 0 and z.x2 >= w - 1 then
        where = T(_("Strip across the screen, %1% of the way down"), down)
    else
        local across = math.floor((z.x1 + z.x2) / 2 * 100 / w + 0.5)
        where = T(_("Area %1% across, %2% down"), across, down)
    end
    local e = Store.hits()[Store.zoneKey(z)]
    local did
    if e and e.n > 0 then
        did = T(N_("blocked 1 ghost, last one %2", "blocked %1 ghosts, last one %2", e.n), e.n, ago(e.last))
    else
        did = T(_("no ghosts blocked here since %1"), os.date("%d %b", Store.hitsSince() or os.time()))
    end
    return where .. ": " .. did
end

--- Ask whether to keep areas the new config would drop, then call done(cfg).
local function askAboutDropped(new_cfg, dropped, ghosts, taps, done)
    local kept_cfg = Analyze.withZones(new_cfg, dropped)
    local items = {}
    for _, z in ipairs(dropped) do table.insert(items, "• " .. UI.describeZone(z)) end
    local n = #dropped
    local text = T(N_("Your current filter has 1 area this recording didn't find ghosts in:\n\n%2\n\nShort recordings can miss ghosts that only appear now and then. Keep this area in the new filter?",
                      "Your current filter has %1 areas this recording didn't find ghosts in:\n\n%2\n\nShort recordings can miss ghosts that only appear now and then. Keep these areas in the new filter?", n),
        n, table.concat(items, "\n"))
    if #taps > 0 then
        local ev = Analyze.evaluate(kept_cfg, ghosts, taps)
        text = text .. "\n\n" .. T(_("Keeping would block %1 of your %2 test taps."), ev.taps_blocked, ev.taps)
    end
    UIManager:show(MultiConfirmBox:new{
        text = text,
        choice1_text = _("Remove"),
        choice1_callback = function() done(new_cfg) end,
        choice2_text = _("Keep"),
        choice2_callback = function() done(kept_cfg) end,
    })
end

--- Analyse everything recorded so far and offer to apply it.
function UI.review(on_applied)
    local ghosts, taps = Store.load("ghosts"), Store.load("taps")
    local w, h = UI.nativeSize()
    local r = Analyze.suggest(ghosts, taps, w, h)
    local dropped = Store.isSetUp() and Analyze.droppedZones(Store.config(), r.config) or {}
    local function apply(cfg)
        Store.setConfig(cfg, "wizard")
        if on_applied then on_applied() end
    end
    UI.showResults{
        config = r.config, stats = r.stats, notes = r.notes, ghosts = ghosts, taps = taps, dropped = dropped,
        on_apply = function()
            if #dropped == 0 then return apply(r.config) end
            askAboutDropped(r.config, dropped, ghosts, taps, apply)
        end,
    }
end

--- Show what the current filter does on the recordings.
function UI.showCurrent()
    local ghosts, taps = Store.load("ghosts"), Store.load("taps")
    local cfg = Store.config()
    UI.showResults{ title = _("Current filter"), config = cfg, stats = Analyze.evaluate(cfg, ghosts, taps),
                    ghosts = ghosts, taps = taps }
end

function UI.recordGhosts(duration, on_done)
    UIManager:show(HandsOff:new{ duration = duration, on_done = on_done }, "full")
end

function UI.tapTest(on_done)
    UIManager:show(TapTest:new{ on_done = on_done }, "full")
end

return UI
