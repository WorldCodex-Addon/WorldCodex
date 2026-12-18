local _, ns = ...

local L = ns.L

-- ---------------------------------------------------------------- text and numbers

function ns.Trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

-- Copper rounded to a whole number, and its gold, silver and copper parts.
local function SplitCoin(copper)
    copper = math.floor((tonumber(copper) or 0) + 0.5)
    return copper, math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
end

-- The amount with the client's coin icons, nil when the client cannot draw them. The global
-- GetCoinTextureString does not exist on WoW Forever (in-game API dump).
local function CoinIcons(copper)
    local icons = (C_CurrencyInfo and C_CurrencyInfo.GetCoinTextureString) or GetCoinTextureString
    if not icons then return nil end
    local ok, text = pcall(icons, copper)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

function ns.Coin(copper)
    local total, g, s, c = SplitCoin(copper)
    local icons = CoinIcons(total)
    if icons then return icons end
    if g > 0 then return string.format("%dg %ds %dc", g, s, c) end
    if s > 0 then return string.format("%ds %dc", s, c) end
    return string.format("%dc", c)
end

function ns.ShortCoin(copper)
    local _, g, s, c = SplitCoin(copper)
    if g >= 100 then return string.format("%dg", g) end
    if g > 0 then return string.format("%dg%02ds", g, s) end
    if s > 0 then return string.format("%ds%02dc", s, c) end
    return string.format("%dc", c)
end

-- Short amount with the client's coin icons (rounded like ns.ShortCoin: whole gold from 100 gold,
-- whole silver from 1 gold); for tables and lists. Falls back to ns.ShortCoin.
function ns.CoinShort(copper)
    local total, g = SplitCoin(copper)
    if g >= 100 then
        total = g * 10000
    elseif g > 0 then
        total = math.floor(total / 100) * 100
    end
    return CoinIcons(total) or ns.ShortCoin(total)
end

function ns.Pct(p) return string.format("%.1f%%", (p or 0) * 100) end

function ns.Age(seconds)
    seconds = math.max(0, seconds or 0)
    if seconds < 60 then return L["<1 min"] end
    if seconds < 3600 then return string.format(L["%d min"], math.floor(seconds / 60)) end
    if seconds < 86400 then return string.format(L["%d h"], math.floor(seconds / 3600)) end
    return string.format(L["%d d"], math.floor(seconds / 86400))
end

function ns.Duration(minutes)
    if not minutes or minutes ~= minutes or minutes == math.huge then return "?" end
    if minutes < 1 then return L["<1 min"] end
    if minutes < 90 then return string.format(L["%d min"], math.floor(minutes + 0.5)) end
    return string.format(L["%.1f h"], minutes / 60)
end

function ns.Split(s, sep)
    local out = {}
    for part in (s .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do
        out[#out + 1] = part
    end
    return out
end
