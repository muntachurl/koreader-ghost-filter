--[[
Ghost touch filter for KOReader.
Menu: Tools → More tools → Ghost touch filter.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

-- Load every module now: the plugin's folder is only on package.path while it loads.
local Filter = require("gf_filter")
local Store = require("gf_store")
local UI = require("gf_ui")

local function log(...) logger.info("[ghostfilter]", ...) end

-- Older single-file patches that also hook the touch handler (e.g. 2-ghost-filter.lua).
local function findLegacyPatches()
    local found = {}
    local dir = DataStorage:getDataDir() .. "/patches"
    if lfs.attributes(dir, "mode") ~= "directory" then return found end
    for f in lfs.dir(dir) do
        if f:match("%.lua$") then
            local fh = io.open(dir .. "/" .. f, "r")
            if fh then
                local src = fh:read("*a")
                fh:close()
                if src:find("handleTouchEv", 1, true) and src:lower():find("ghost", 1, true) then
                    table.insert(found, dir .. "/" .. f)
                end
            end
        end
    end
    return found
end

-- Install once per KOReader run (the plugin is instantiated again for each view).
if not Filter.installed and not Filter.install_attempted and Device:isTouchDevice() then
    Filter.install_attempted = true
    Filter.install_ok, Filter.install_why = Filter.install(Device.input, UIManager, Store.config)
end

-- Count, per filter area, the ghosts it blocks (saved every few minutes and
-- whenever KOReader saves its settings). Setup uses this before dropping an area.
local hits_flush_scheduled = false
Filter.on_blocked = function(c)
    if not c.x or not c.y then return end
    for _, z in ipairs(Store.config().zones or {}) do
        if c.x >= z.x1 and c.x <= z.x2 and c.y >= z.y1 and c.y <= z.y2 then
            Store.noteHit(z, os.time())
        end
    end
    if not hits_flush_scheduled then
        hits_flush_scheduled = true
        UIManager:scheduleIn(300, function()
            hits_flush_scheduled = false
            Store.flushHits()
        end)
    end
end

local GhostFilter = WidgetContainer:extend{
    name = "ghostfilter",
    is_doc_only = false,
}

function GhostFilter:init()
    self.ui.menu:registerToMainMenu(self)
    self:startDevCommands()
end

function GhostFilter:onFlushSettings()
    Store.flushHits()
end

function GhostFilter:statusText()
    if not Device:isTouchDevice() then return _("Status: no touchscreen") end
    if #findLegacyPatches() > 0 then return _("Status: an older ghost-filter patch is active") end
    if not Filter.installed then
        if Filter.install_why == "snow" then
            return _("Status: this Kindle's touch driver isn't supported yet")
        end
        return _("Status: touch driver not supported")
    end
    if Filter.broken then return _("Status: turned itself off after an error") end
    local cfg = Store.config()
    if not cfg.enabled then
        return Store.isSetUp() and _("Status: off") or _("Status: not set up yet")
    end
    return T(_("Status: on, %1 ghosts blocked since start"), Filter.counters.blocked)
end

function GhostFilter:usable()
    return Filter.installed and not Filter.broken
end

function GhostFilter:setup()
    UIManager:show(ConfirmBox:new{
        text = _("Setup has three steps:\n\n1. Leave your Kindle untouched while it records ghost touches.\n2. Tap 12 targets so it learns what your real taps look like.\n3. Check the suggested filter and apply it.\n\nGhosts can't press anything while it records."),
        ok_text = _("Start"),
        ok_callback = function() self:chooseDuration(true) end,
    })
end

function GhostFilter:chooseDuration(then_taps)
    local dialog
    local function pick(sec)
        UIManager:close(dialog)
        UI.recordGhosts(sec, function(n)
            if then_taps then
                UIManager:show(ConfirmBox:new{
                    text = T(_("Found %1 ghost touches.\n\nNext, tap 12 targets: some normally, some lightly."), n),
                    ok_text = _("Continue"),
                    ok_callback = function() UI.tapTest(function() UI.review(function() self:applied() end) end) end,
                    cancel_callback = function() UI.review(function() self:applied() end) end,
                })
            else
                UI.review(function() self:applied() end)
            end
        end)
    end
    dialog = ButtonDialog:new{
        title = _("How long should it record?\nGhosts that come and go need longer recordings."),
        buttons = {
            { { text = _("10 minutes"), callback = function() pick(600) end } },
            { { text = _("30 minutes"), callback = function() pick(1800) end } },
            { { text = _("1 hour"), callback = function() pick(3600) end } },
            { { text = _("Overnight (8 hours, keep it charging)"), callback = function() pick(8 * 3600) end } },
        },
    }
    UIManager:show(dialog)
end

function GhostFilter:applied()
    UIManager:show(InfoMessage:new{ text = _("Ghost touch filter is on."), timeout = 3 })
end

function GhostFilter:addToMainMenu(menu_items)
    menu_items.ghost_filter = {
        text = _("Ghost touch filter"),
        sorting_hint = "more_tools",
        sub_item_table_func = function() return self:menuItems() end,
    }
end

function GhostFilter:menuItems()
    local items = {
        {
            text_func = function() return self:statusText() end,
            keep_menu_open = true,
            callback = function() end,
            separator = true,
        },
    }
    local legacy = findLegacyPatches()
    if #legacy > 0 then
        table.insert(items, {
            text = _("Turn off the older ghost-filter patch"),
            callback = function()
                for _, p in ipairs(legacy) do
                    os.rename(p, p .. ".disabled")
                    log("disabled legacy patch", p)
                end
                UIManager:askForRestart(_("The older patch is turned off. Restart KOReader to use this plugin."))
            end,
            separator = true,
        })
    end
    table.insert(items, {
        text = _("Filter on"),
        enabled_func = function() return self:usable() and Store.isSetUp() end,
        checked_func = function() return Store.config().enabled end,
        callback = function() Store.setEnabled(not Store.config().enabled) end,
    })
    table.insert(items, {
        text = _("Set up"),
        enabled_func = function() return self:usable() end,
        callback = function() self:setup() end,
    })
    table.insert(items, {
        text = _("Record more ghosts"),
        help_text = _("Adds to earlier recordings, then suggests an updated filter. Useful if ghosts show up in new places or only in some conditions, such as while charging."),
        enabled_func = function() return self:usable() end,
        callback = function() self:chooseDuration(false) end,
    })
    table.insert(items, {
        text = _("Redo the tap test"),
        enabled_func = function() return self:usable() end,
        callback = function() UI.tapTest(function() UI.review(function() self:applied() end) end) end,
    })
    table.insert(items, {
        text = _("Show current filter"),
        callback = function() UI.showCurrent() end,
        separator = true,
    })
    table.insert(items, {
        text = _("Undo last change"),
        enabled_func = function() return Store.hasHistory() end,
        callback = function()
            UIManager:show(ConfirmBox:new{
                text = _("Go back to the filter you had before the last change?"),
                ok_text = _("Undo"),
                ok_callback = function() Store.undo() end,
            })
        end,
    })
    table.insert(items, {
        text = _("Delete recordings"),
        callback = function()
            UIManager:show(ConfirmBox:new{
                text = _("Delete all recorded ghosts and test taps? The current filter stays as it is."),
                ok_text = _("Delete"),
                ok_callback = function() Store.clear("ghosts"); Store.clear("taps") end,
            })
        end,
    })
    return items
end

-- Developer remote control ----------------------------------------------------------
-- Only active if <settings>/ghostfilter_dev exists. Write a command to
-- /tmp/ghostfilter_cmd (e.g. over SSH): setup | record <sec> | taptest | review | current | close | restart
function GhostFilter:startDevCommands()
    if GhostFilter.dev_started then return end
    if lfs.attributes(Store.path("_dev"), "mode") ~= "file" then return end
    GhostFilter.dev_started = true
    local function poll()
        local fh = io.open("/tmp/ghostfilter_cmd", "r")
        if fh then
            local cmd = (fh:read("*l") or ""):gsub("%s+$", "")
            fh:close()
            os.remove("/tmp/ghostfilter_cmd")
            log("dev command:", cmd)
            local arg = tonumber(cmd:match("^record (%d+)"))
            if cmd == "setup" then self:setup()
            elseif arg then UI.recordGhosts(arg, function() UI.review() end)
            elseif cmd == "taptest" then UI.tapTest(function() UI.review() end)
            elseif cmd == "review" then UI.review(function() self:applied() end)
            elseif cmd == "current" then UI.showCurrent()
            elseif cmd == "restart" then UIManager:restartKOReader()
            elseif cmd == "close" then
                local top = UIManager:getTopmostVisibleWidget()
                if top and top.finish then top:finish(true)
                elseif top and top.close then top:close()
                elseif top then UIManager:close(top) end
            end
        end
        UIManager:scheduleIn(2, poll)
    end
    UIManager:scheduleIn(2, poll)
end

return GhostFilter
