local _, ns = ...

-- "Get it yourself": every way to an item without the auction house, the easiest first: vendor, quest reward,
-- drop or gathering, crafting with a profession the character has, and known sources nobody confirmed. Ways
-- that are dangerous (the creature is elite or more than DANGER_LEVELS above the character) or no longer open
-- (a finished quest) come last. The whole answer for Self-Found characters (ns.SelfFound).
local Wy = {}
ns.Ways = Wy

local L = ns.L

local DANGER_LEVELS = 3
local MAX_PER_KIND = 5
local MAX_DEPTH = 2 -- crafting: the item's reagents, and theirs
local ORDER = { vendor = 1, quest = 2, drop = 3, craft = 4, known = 5 }
local DANGEROUS_CLASS = { elite = true, rareelite = true, worldboss = true }

local cache = {}
local function Forget() cache = {} end
ns.On("DATA_CHANGED", Forget)
ns.On("SETTINGS_CHANGED", Forget)
for _, event in ipairs({ "PLAYER_LEVEL_UP", "SKILL_LINES_CHANGED", "NEW_RECIPE_LEARNED" }) do
    ns.RegisterEvent(event, Forget)
end

local function ZoneName(key)
    local zone = ns.Lookup.Zones(key, 1)[1]
    return zone and zone.name or nil
end

local function PlayerLevel()
    local level = ns.Call(UnitLevel, "player")
    return type(level) == "number" and level > 0 and level or nil
end

-- Whether the creature behind a key is too strong to meet alone with one life.
function Wy.Dangerous(key, level, cls)
    if not ns.Lookup.NpcId(key) then return false end
    if DANGEROUS_CLASS[cls] then return true end
    local own = PlayerLevel()
    return own ~= nil and level ~= nil and level > own + DANGER_LEVELS
end

local Add = {}

function Add.vendor(out, itemId)
    local offers = {}
    for npc in pairs(ns.Vendors.ForItem(itemId)) do
        local offer = ns.Vendors.Offer(npc, itemId)
        if offer then
            offers[#offers + 1] = { kind = "vendor", key = npc, name = ns.Vendors.Name(npc), offer = offer }
        end
    end
    table.sort(offers, function(a, b)
        if (a.offer.p or 0) ~= (b.offer.p or 0) then return (a.offer.p or 0) < (b.offer.p or 0) end
        return a.key < b.key
    end)
    for i = 1, math.min(MAX_PER_KIND, #offers) do
        offers[i].zone = ZoneName(offers[i].key)
        out[#out + 1] = offers[i]
    end
end

-- Quest rewards, drops and everything else that was recorded: surest rate first.
function Add.source(out, itemId)
    local m = ns.Lookup.ItemModel(itemId)
    local rows, count = {}, {}
    for _, section in ipairs(m.order) do
        for _, r in ipairs(m.sections[section]) do
            rows[#rows + 1] = r
        end
    end
    table.sort(rows, ns.Lookup.RowOrder)
    for _, r in ipairs(rows) do
        local kind = r.kind == "quest" and "quest" or "drop"
        count[kind] = (count[kind] or 0) + 1
        if count[kind] <= MAX_PER_KIND then
            out[#out + 1] = {
                kind = kind,
                key = r.key,
                name = ns.Nav.Label(r),
                zone = ZoneName(r.key),
                level = r.lmax or r.lmin,
                rate = r.rate,
                closed = r.done or nil,
                danger = Wy.Dangerous(r.key, r.lmax or r.lmin, r.cls) or nil,
            }
        end
    end
end

local Collect

-- `path` = the items being crafted on the way here: a recipe that needs one of them is no way.
function Add.craft(out, itemId, depth, path)
    local r = depth <= MAX_DEPTH and ns.Crafting.Get(itemId)
    if not r then return end
    local learned = ns.Crafting.Learned(itemId)
    if not learned and not ns.Crafting.HasProfession(r.pf) then return end
    path[itemId] = true
    local reagents, open = {}, true
    for id, n in pairs(r.r) do
        if path[id] then open = false end
        reagents[#reagents + 1] = { itemId = id, n = n }
    end
    if open then
        for _, e in ipairs(reagents) do
            e.way = Collect(e.itemId, depth + 1, path)[1]
        end
        table.sort(reagents, function(a, b) return a.itemId < b.itemId end)
        out[#out + 1] = {
            kind = "craft",
            name = ns.Crafting.ProfessionName(r.pf),
            learned = learned,
            sid = ns.Crafting.SpellOf(itemId),
            reagents = reagents,
        }
    end
    path[itemId] = nil
end

function Add.known(out, itemId)
    for i, r in ipairs(ns.Lookup.ItemModel(itemId).known or {}) do
        if i > MAX_PER_KIND then break end
        local zone = ns.Known.ZoneText(r.key)
        local lmin, lmax, cls = ns.Store.SourceLevel(r.key)
        out[#out + 1] = {
            kind = "known",
            key = r.key,
            name = ns.Known.Name(r.key),
            zone = zone ~= "" and zone or nil,
            estimate = ns.Known.EstimateText(r),
            danger = Wy.Dangerous(r.key, lmax or lmin, cls) or nil,
        }
    end
end

function Collect(itemId, depth, path)
    local out = {}
    Add.vendor(out, itemId)
    Add.source(out, itemId)
    Add.craft(out, itemId, depth, path)
    Add.known(out, itemId)
    for i, w in ipairs(out) do
        w.index = i -- table.sort is not stable
    end
    local function Last(w) return (w.danger or w.closed) and 1 or 0 end
    table.sort(out, function(a, b)
        if Last(a) ~= Last(b) then return Last(a) < Last(b) end
        if ORDER[a.kind] ~= ORDER[b.kind] then return ORDER[a.kind] < ORDER[b.kind] end
        return a.index < b.index
    end)
    return out
end

local function CollectAll(itemId) return Collect(itemId, 1, {}) end

-- Every way to the item: { kind = "vendor"|"quest"|"drop"|"craft"|"known", name, key, zone, level, rate, offer
-- (vendor's offer), learned, sid (recipe spell) and reagents = { {itemId, n, way} } (craft), danger, closed }. Read-only.
function Wy.For(itemId) return ns.Remember(cache, itemId, CollectAll) end

-- The easiest way to a reagent of `product`: not a recipe that needs the product itself. nil = none known.
function Wy.ForReagent(itemId, product)
    for _, w in ipairs(Wy.For(itemId)) do
        local loop = false
        for _, e in ipairs(w.reagents or {}) do
            loop = loop or e.itemId == product
        end
        if not loop then return w end
    end
end

-- Whether there is any way at all (cheap: for lists).
function Wy.Has(itemId)
    if next(ns.Store.SourcesForItem(itemId)) or next(ns.Vendors.ForItem(itemId)) then return true end
    if ns.Known.ForItem(itemId) then return true end
    local r = ns.Crafting.Get(itemId)
    return r ~= nil and (ns.Crafting.HasProfession(r.pf) or ns.Crafting.Learned(itemId))
end

-- Short facts about a way, e.g. "Westfall · level 12 · 4.2% · dangerous" (without a vendor's price).
function Wy.Facts(w)
    local parts = { w.zone }
    if w.level then parts[#parts + 1] = string.format(L["level %d"], w.level) end
    if w.kind == "drop" then parts[#parts + 1] = ns.Pct(w.rate) end
    if w.kind == "craft" and not w.learned then parts[#parts + 1] = L["recipe not learned"] end
    if w.kind == "known" then
        parts[#parts + 1] = w.estimate
        parts[#parts + 1] = L["not confirmed yet"]
    end
    if w.closed then parts[#parts + 1] = L["done"] end
    if w.danger then parts[#parts + 1] = L["dangerous"] end
    return table.concat(parts, " · ")
end

return Wy
