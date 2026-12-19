--[[
Ghost filter rules: the one place that decides whether a contact is a ghost.
Used by the live filter (gf_filter.lua) and by the analysis (gf_analyze.lua) so that
the numbers shown in the wizard match what the filter will actually do.

Coordinates are KOReader's touch coordinates *after* the device adjust hooks,
i.e. unrotated framebuffer pixels (same as the screen in portrait).

Config shape:
  {
    enabled = true,
    min_major = 30,          -- contacts with a smaller touch_major are ghosts (0 = off)
    min_duration_ms = 15,    -- contacts that lift sooner are ghosts (0 = off)
    zones = {                -- areas where ghosts start
      { x1 = 0, y1 = 475, x2 = 1072, y2 = 515, min_major = "block" }, -- drop everything
      { x1 = 0, y1 = 722, x2 = 1072, y2 = 742, min_major = 40 },      -- stricter size
    },
  }
]]

local Rules = {}

Rules.BLOCK = "block"

function Rules.default()
    return { enabled = false, min_major = 0, min_duration_ms = 0, zones = {} }
end

local function inZone(z, x, y)
    return x >= z.x1 and x <= z.x2 and y >= z.y1 and y <= z.y2
end

--- Decide at touch-down. Returns nil if the contact may pass (subject to the
--- duration rule), or a short reason string if it is a ghost.
-- x, y may be nil when the panel never reported a position for this slot.
-- major is nil when the panel did not report a size for this contact.
function Rules.atDown(cfg, x, y, major)
    if x == nil or y == nil then return "nopos" end
    local min_major = cfg.min_major or 0
    for _, z in ipairs(cfg.zones or {}) do
        if inZone(z, x, y) then
            if z.min_major == Rules.BLOCK then return "zone" end
            if type(z.min_major) == "number" and z.min_major > min_major then
                min_major = z.min_major
            end
        end
    end
    if min_major > 0 then
        -- A size rule is only set up when the panel reports sizes; a contact that
        -- arrives without one is a glitch (seen in real ghost recordings).
        if major == nil then return "nosize" end
        if major < min_major then return "size" end
    end
    return nil
end

--- Full decision for a finished contact (used by the analysis).
-- c = { x = , y = , major = , dur_ms = }
function Rules.classify(cfg, c)
    local r = Rules.atDown(cfg, c.x, c.y, c.major)
    if r then return r end
    if (cfg.min_duration_ms or 0) > 0 and c.dur_ms ~= nil and c.dur_ms < cfg.min_duration_ms then
        return "short"
    end
    return nil
end

return Rules
