local _, ns = ...

local L = ns.L

-- ---------------------------------------------------------------- text and numbers

-- 22946 -> "22.946" on a German client (the client's own grouping), else plain.
function ns.Num(n)
    n = math.floor((tonumber(n) or 0) + 0.5)
    if BreakUpLargeNumbers then
        local ok, s = pcall(BreakUpLargeNumbers, n)
        if ok and type(s) == "string" then return s end
    end
    return tostring(n)
end

-- One more (or `by`) for t[key], at most `max`; a new key only while t has fewer than `limit` keys. False when
-- not counted.
function ns.Bump(t, key, limit, max, by)
    local n = t[key]
    if n == nil then
        local c = 0
        for _ in pairs(t) do
            c = c + 1
        end
        if c >= limit then return false end
    end
    t[key] = math.min((n or 0) + (by or 1), max)
    return true
end

-- Puts `value` first in `list`, nil adds nothing (table.insert(list, 1, nil) shifts the list and leaves a hole).
function ns.Prepend(list, value)
    if value ~= nil then table.insert(list, 1, value) end
end

-- Text to use as the replacement of gsub.
function ns.EscapeRepl(s) return (s:gsub("%%", "%%%%")) end

-- A pattern from one of the client's format strings ("You receive loot: %sx%d."): each %s (also positional ones
-- like "%1$s") becomes the capture `text`, each %d the capture `number`, a decimal (%.1f) any number without a
-- capture, everything else literal. Not anchored.
function ns.FormatPattern(fmt, text, number)
    local p = fmt:gsub("%%%d*%$?%.?%d*f", "\003"):gsub("%%%d*%$?s", "\001"):gsub("%%%d*%$?d", "\002")
    p = p:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    return (p:gsub("\001", ns.EscapeRepl(text)):gsub("\002", ns.EscapeRepl(number)):gsub("\003", "[%%d%%.,]+"))
end

-- The keys of a table as a list, in no order: for loops with ns.Yield over tables that can change meanwhile.
function ns.Keys(t)
    local out = {}
    for key in pairs(t) do
        out[#out + 1] = key
    end
    return out
end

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

-- The rows of `list` in the order of before(a, b), as a new list. For jobs: table.sort cannot yield, so this
-- sorts short runs and merges them in pairs.
local RUN = 256
function ns.Sorted(list, before)
    local runs = {}
    for from = 1, #list, RUN do
        local run = {}
        for i = from, math.min(from + RUN - 1, #list) do
            run[#run + 1] = list[i]
        end
        table.sort(run, before)
        runs[#runs + 1] = run
        ns.Yield(64)
    end
    while #runs > 1 do
        local merged = {}
        for n = 1, #runs, 2 do
            local a, b, out, i, j = runs[n], runs[n + 1] or {}, {}, 1, 1
            while a[i] or b[j] do
                if not b[j] or (a[i] and not before(b[j], a[i])) then
                    out[#out + 1], i = a[i], i + 1
                else
                    out[#out + 1], j = b[j], j + 1
                end
                ns.Yield()
            end
            merged[#merged + 1] = out
        end
        runs = merged
    end
    return runs[1] or {}
end
