local _, ns = ...

local L = ns.L

-- ---------------------------------------------------------------- farming switch

-- WorldCodex is an item encyclopedia first. Its farming features (goals, tracker, arrow, sessions,
-- "best farm" suggestions) are optional; when a dedicated farming addon is loaded they start
-- switched off. Data collection is the same either way.
ns.FARMING_ADDONS = { "blackthornesfarmer" }

-- Whether an addon's folder name looks like one of FARMING_ADDONS.
local function IsFarmingAddon(name)
    local flat = name:lower():gsub("[^%w]", "")
    for _, pattern in ipairs(ns.FARMING_ADDONS) do
        if flat:find(pattern, 1, true) then return true end
    end
    return false
end

-- Title of a loaded farming addon, or nil.
function ns.OtherFarmingAddon()
    local num = (C_AddOns and C_AddOns.GetNumAddOns) or GetNumAddOns
    local info = (C_AddOns and C_AddOns.GetAddOnInfo) or GetAddOnInfo
    local isLoaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
    if not num or not info or not isLoaded then return nil end
    local ok, n = pcall(num)
    if not ok or type(n) ~= "number" then return nil end
    for i = 1, n do
        local ok2, name, title = pcall(info, i)
        if ok2 and type(name) == "string" and IsFarmingAddon(name) then
            local ok3, loaded = pcall(isLoaded, name)
            if ok3 and loaded then return (type(title) == "string" and title ~= "") and title or name end
        end
    end
    return nil
end

function ns.FarmingOn() return not ns.db or ns.db.settings.farming ~= false end

-- Decided at login (all addons are loaded then) unless the player chose in the options.
function ns.DecideFarming()
    local s = ns.db and ns.db.settings
    if not s or (s.farming ~= nil and not s.farmingAuto) then return end
    local other = ns.OtherFarmingAddon()
    local on = not other
    local changed = s.farming ~= on
    s.farming, s.farmingAuto = on, true
    if other and not ns.db.meta.farmNote then
        ns.db.meta.farmNote = true
        ns.Print(
            string.format(
                L["%s is loaded, so WorldCodex's own farming features (goals, tracker, arrow, sessions) are off. You can switch them on in the options."],
                other
            )
        )
    end
    if changed then ns.Fire("SETTINGS_CHANGED", "farming", on) end
end
ns.RegisterEvent("PLAYER_LOGIN", function() ns.DecideFarming() end)
