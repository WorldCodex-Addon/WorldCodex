local _, ns = ...

-- The character's ruleset: Hardcore (its own auction house, so its own prices: Store.Market) and Self-Found
-- (no trade, mail or auction house: the addon shows no auction prices, Prices.Get). The functions may be
-- missing or answer nothing; then the character is a normal one.

function ns.Hardcore() return ns.Call(C_GameRules and C_GameRules.IsHardcoreActive) == true end

-- What the client said about the character on screen. Never saved: the saved file is the whole account's.
local active = false

-- settings.selfFound: "auto" (the character decides), "on" or "off" (for every character).
function ns.SelfFound()
    local choice = ns.db and ns.db.settings.selfFound
    if choice == "on" then return true end
    if choice == "off" then return false end
    return active
end

local function Read()
    local before = ns.SelfFound()
    active = ns.Call(C_PlayerInfo and C_PlayerInfo.IsSelfFoundActive) == true
    if ns.SelfFound() ~= before then ns.Fire("SETTINGS_CHANGED", "selfFound") end
end
ns.RegisterEvent("PLAYER_LOGIN", Read)
ns.RegisterEvent("PLAYER_ENTERING_WORLD", Read)
