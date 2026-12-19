--[[
Where the plugin keeps things, all inside KOReader's settings folder:
  ghostfilter.lua         config, undo history, per-area hit counts (LuaSettings)
  ghostfilter_ghosts.txt  contacts recorded with hands off the screen
  ghostfilter_taps.txt    contacts from the guided tap test
Recording files hold one contact per line: "x y major dur_ms frames span".
]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local Rules = require("gf_rules")

local Store = {}

local MAX_HISTORY = 5

local function dir() return DataStorage:getSettingsDir() end

function Store.path(name) return dir() .. "/ghostfilter" .. name end

function Store.settings()
    if not Store._settings then
        Store._settings = LuaSettings:open(Store.path(".lua"))
        if not Store._settings:readSetting("hits_since") then
            Store._settings:saveSetting("hits_since", os.time())
            Store._settings:flush()
        end
    end
    return Store._settings
end

function Store.config()
    if not Store._config then
        Store._config = Store.settings():readSetting("config") or Rules.default()
    end
    return Store._config
end

--- Replace the config, keeping the old one for "Undo".
function Store.setConfig(cfg, label)
    local s = Store.settings()
    local history = s:readSetting("history") or {}
    table.insert(history, 1, { config = Store.config(), label = label, time = os.time() })
    while #history > MAX_HISTORY do table.remove(history) end
    s:saveSetting("history", history)
    s:saveSetting("config", cfg)
    s:flush()
    Store._config = cfg
end

--- Restore the previous config. Returns false if there is none.
function Store.undo()
    local s = Store.settings()
    local history = s:readSetting("history") or {}
    local prev = table.remove(history, 1)
    if not prev then return false end
    s:saveSetting("history", history)
    s:saveSetting("config", prev.config)
    s:flush()
    Store._config = prev.config
    return true
end

--- Has a filter ever been saved (by the wizard or by hand)?
function Store.isSetUp()
    return Store.settings():readSetting("config") ~= nil
end

function Store.hasHistory()
    local h = Store.settings():readSetting("history")
    return h ~= nil and #h > 0
end

function Store.setEnabled(on)
    local cfg = Store.config()
    cfg.enabled = on and true or false
    Store.settings():saveSetting("config", cfg)
    Store.settings():flush()
end

-- Per-area hit counts ---------------------------------------------------------
-- How many ghosts each filter area has blocked, so setup can tell whether an
-- area it is about to drop is still doing something. Keyed by the area's rect.

function Store.zoneKey(z)
    return string.format("%d,%d,%d,%d", z.x1, z.y1, z.x2, z.y2)
end

function Store.hits()
    if not Store._hits then
        Store._hits = Store.settings():readSetting("zone_hits") or {}
    end
    return Store._hits
end

--- When counting started (first time the plugin ran).
function Store.hitsSince()
    return Store.settings():readSetting("hits_since")
end

function Store.noteHit(z, now)
    local hits = Store.hits()
    local k = Store.zoneKey(z)
    local e = hits[k] or { n = 0 }
    e.n = e.n + 1
    e.last = now
    hits[k] = e
    Store._hits_dirty = true
end

function Store.flushHits()
    if not Store._hits_dirty then return end
    Store.settings():saveSetting("zone_hits", Store._hits)
    Store.settings():flush()
    Store._hits_dirty = false
end

-- Recordings ---------------------------------------------------------------

local function fileFor(kind) return Store.path("_" .. kind .. ".txt") end

function Store.append(kind, contacts)
    if #contacts == 0 then return end
    local fh = io.open(fileFor(kind), "a")
    if not fh then return end
    for _, c in ipairs(contacts) do
        fh:write(string.format("%s %s %s %d %d %d\n",
            c.x or "-", c.y or "-", c.major or "-", c.dur_ms or 0, c.frames or 0, c.span or 0))
    end
    fh:close()
end

function Store.load(kind)
    local out = {}
    local fh = io.open(fileFor(kind), "r")
    if not fh then return out end
    for line in fh:lines() do
        local x, y, m, d, f, s = line:match("^(%S+) (%S+) (%S+) (%S+) (%S+) (%S+)")
        if x then
            table.insert(out, { x = tonumber(x), y = tonumber(y), major = tonumber(m),
                                dur_ms = tonumber(d), frames = tonumber(f), span = tonumber(s) })
        end
    end
    fh:close()
    return out
end

function Store.clear(kind) os.remove(fileFor(kind)) end

return Store
