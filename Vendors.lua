local _, ns = ...

-- What merchants sell: recorded from the merchant window (MERCHANT_SHOW / MERCHANT_UPDATE).
-- db.vendors[npcId] = { nm = name, t = last seen, v = visits, sp = { [map] = { [cell] = n } },
--                       i = { [itemId] = { p = price (copper), st = stack, lim = true (limited stock),
--                                          x = { [costItemId] = count } (item costs),
--                                          cu = { [currencyId] = amount } (currency costs: honor, marks) } } }
-- db.currencies[currencyId] = { n = name, ic = icon, lc }: names and icons of the currencies seen at vendors
-- (personal; the client names every currency, these are the fallback and go into share strings)
-- The item list is replaced only by a complete scan, never by a window whose links are still loading.
local V = {}
ns.Vendors = V

local L = ns.L
local Store = ns.Store
local RETRIES = 3

local function Db() return ns.db.vendors end

-- Merchant item i: price, stack size, available (-1 = unlimited). Both API generations.
local function ItemInfo(i)
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
        local ok, info = pcall(C_MerchantFrame.GetItemInfo, i)
        if ok and type(info) == "table" then return info.price, info.stackCount, info.numAvailable end
    end
    if GetMerchantItemInfo then
        local ok, _, _, price, qty, avail = pcall(GetMerchantItemInfo, i)
        if ok then return price, qty, avail end
    end
    return nil
end

local function CurrencyId(link)
    local api = C_CurrencyInfo and C_CurrencyInfo.GetCurrencyIDFromLink
    local id = api and tonumber(ns.Call(api, link))
    return (id and id > 0) and id or tonumber(link:match("currency:(%d+)"))
end

-- Name and icon of a currency in the client's language, nil when the client does not know it.
function V.CurrencyInfo(id)
    local api = C_CurrencyInfo
    local d = api and api.GetBasicCurrencyInfo and ns.Call(api.GetBasicCurrencyInfo, id)
    if type(d) == "table" and ns.Plain(d.name) then return ns.Plain(d.name), ns.Plain(d.icon) end
    d = api and api.GetCurrencyInfo and ns.Call(api.GetCurrencyInfo, id)
    if type(d) == "table" and ns.Plain(d.name) then return ns.Plain(d.name), ns.Plain(d.iconFileID) end
    return nil
end

-- Keeps a currency's name and icon (fallback for currencies the client does not name, and for share strings).
local function RememberCurrency(id, name, icon)
    if type(name) ~= "string" or name == "" then name = V.CurrencyInfo(id) end
    if type(name) ~= "string" or name == "" then return end
    icon = tonumber(icon) or select(2, V.CurrencyInfo(id))
    local lc = GetLocale and GetLocale() or nil
    local rec = ns.db.currencies[id]
    if rec and rec.n == name and rec.lc == lc and (rec.ic == icon or not icon) then return end
    ns.db.currencies[id] = { n = name, ic = icon, lc = lc }
end

-- Name and icon of a currency: the client's, else the remembered one, else "Currency <id>".
function V.Currency(id)
    local name, icon = V.CurrencyInfo(id)
    local rec = ns.db.currencies and ns.db.currencies[id]
    if not name and rec then name = rec.n end
    return name or string.format(ns.L["Currency %d"], id), icon or (rec and rec.ic)
end

-- Non-coin costs of merchant item i: item costs { [itemId] = count }, currency costs { [currencyId] = amount }
-- (honor, marks) and false when a cost could not be read yet (its link still loading).
local function Costs(i)
    if not (GetMerchantItemCostInfo and GetMerchantItemCostItem) then return nil, nil, true end
    local n = tonumber(ns.Call(GetMerchantItemCostInfo, i))
    if not n or n <= 0 then return nil, nil, true end
    local items, currencies, complete = nil, nil, true
    for j = 1, n do
        local ok, texture, value, link, name = pcall(GetMerchantItemCostItem, i, j)
        value, link = ok and tonumber(ns.Plain(value)), ok and ns.Plain(link)
        local id = ns.ItemIdFromLink(link)
        local cid = not id and type(link) == "string" and CurrencyId(link)
        if id and value and value > 0 then
            items = items or {}
            items[id] = value
        elseif cid and value and value > 0 then
            currencies = currencies or {}
            currencies[cid] = value
            RememberCurrency(cid, ns.Plain(name), ns.Plain(texture))
        elseif value and value > 0 then
            complete = false
        end
    end
    return items, currencies, complete
end

local function SameCounts(a, b)
    a, b = a or {}, b or {}
    for id, n in pairs(a) do
        if b[id] ~= n then return false end
    end
    for id in pairs(b) do
        if a[id] == nil then return false end
    end
    return true
end

-- Same merchant list (prices, stacks, limits, item and currency costs)?
local function SameItems(a, b)
    if type(a) ~= "table" then return false end
    local function same(x, y)
        if x.p ~= y.p or x.st ~= y.st or (x.lim or false) ~= (y.lim or false) then return false end
        return SameCounts(x.x, y.x) and SameCounts(x.cu, y.cu)
    end
    for id, e in pairs(b) do
        if not a[id] or not same(a[id], e) then return false end
    end
    for id in pairs(a) do
        if not b[id] then return false end
    end
    return true
end

local visit -- { npc, counted } for the open merchant window
local open = false

-- Reads the open merchant window. Returns true when the list was stored.
function V.Scan(attempt)
    attempt = attempt or 1
    local guid = ns.Call(UnitGUID, "npc")
    local gt = ns.GuidType(guid)
    if gt ~= "Creature" and gt ~= "Vehicle" then return false end
    local npc = ns.GuidId(guid)
    local n = GetMerchantNumItems and GetMerchantNumItems() or 0
    if not npc or n <= 0 then return false end
    local items, complete = {}, true
    for i = 1, n do
        local link = GetMerchantItemLink and GetMerchantItemLink(i)
        local id = ns.ItemIdFromLink(link)
        local price, stack, avail = ItemInfo(i)
        local costs, currencies, costsRead = Costs(i)
        -- a cost still loading waits for a retry; the last attempt keeps the costs that could be read
        if not id or not price or not (costsRead or attempt >= RETRIES) then
            complete = false
        else
            local e = { p = math.max(0, math.floor(price)), st = math.max(1, math.floor(stack or 1)) }
            if avail and avail >= 0 then e.lim = true end
            e.x, e.cu = costs, currencies
            if not costsRead then
                -- still not readable: better the costs known from the last visit than an offer without them
                local before = Db()[npc] and type(Db()[npc].i) == "table" and Db()[npc].i[id]
                if before then
                    e.x, e.cu = before.x or costs, before.cu or currencies
                end
            end
            items[id] = e
        end
    end
    if not complete then
        if attempt < RETRIES then ns.After(0.5, function() V.Scan(attempt + 1) end) end
        return false
    end
    local rec = Db()[npc]
    if not rec then
        rec = { sp = {}, v = 0 }
        Db()[npc] = rec
    end
    local live = ns.Call(UnitName, "npc")
    local name = live or rec.nm
    -- only a different list, name or a new location is news for the next share string
    local changed = name ~= rec.nm or not SameItems(rec.i, items)
    rec.nm = name
    -- a name in this client's language (Store.Localized)
    if live and Store.Localized(rec) then changed = true end
    rec.t = ns.time()
    rec.i = items
    if not visit or visit.npc ~= npc or not visit.counted then
        rec.v = (rec.v or 0) + 1
        visit = { npc = npc, counted = true }
        local map, x, y = ns.PlayerLocation()
        if map and x then
            rec.sp[map] = rec.sp[map] or {}
            local cell = Store.CellKey(x, y)
            rec.sp[map][cell] = (rec.sp[map][cell] or 0) + 1
            changed = true
        end
    end
    if changed then Store.Mark(rec) end
    V.indexDirty = true
    ns.Fire("DATA_CHANGED", "vendor", npc)
    return true
end

-- ---------------------------------------------------------------- layers and readers

-- Vendor tables of every layer that is switched on: own first, then guild peers, then community.
function V.Layers() return Store.Layers(Db(), "vd", "vendors") end

-- The vendor record to show: the player's own (most recent for them), else the first shared one.
function V.Get(npc)
    for _, l in ipairs(V.Layers()) do
        local rec = l.t[npc]
        if type(rec) == "table" and type(rec.i) == "table" then return rec, l.layer end
    end
    return nil
end

-- One offer of a vendor, from the first layer that has it (only offers that cost item `cost`, when given), and
-- that layer's record: the indexes below are over all layers, V.Get gives one whole record.
function V.Offer(npc, itemId, cost)
    for _, l in ipairs(V.Layers()) do
        local rec = l.t[npc]
        local e = type(rec) == "table" and type(rec.i) == "table" and rec.i[itemId]
        if type(e) == "table" and (not cost or (type(e.x) == "table" and e.x[cost])) then return e, rec end
    end
    return nil
end

-- Vendor name in the player's language (community names are kept per locale).
function V.Name(npc)
    local rec, layer = V.Get(npc)
    -- the own name unless it was saved in another client language (rec.lc)
    if (layer ~= "me" or rec.lc ~= nil) and ns.db.settings.useCommunity then
        local c = Store.Community()
        local names = c and type(c.names) == "table" and c.names[GetLocale and GetLocale() or ""]
        local n = names and names["vendor:" .. tostring(npc)]
        if n then return n end
    end
    return rec and rec.nm or string.format(L["NPC %s"], tostring(npc))
end

local index -- itemId -> { [npc] = true }
local costIndex -- cost itemId (token, currency item) -> { [npc] = { [itemId bought] = count } }
V.indexDirty = true

-- Adds one offer of a vendor to the indexes: what it sells, and what its item costs pay for.
local function IndexOffer(npc, id, e)
    index[id] = index[id] or {}
    index[id][npc] = true
    for cost, n in pairs(type(e) == "table" and type(e.x) == "table" and e.x or {}) do
        local per = costIndex[cost] or {}
        costIndex[cost] = per
        per[npc] = per[npc] or {}
        per[npc][id] = per[npc][id] or n
    end
end

local function Rebuild()
    index, costIndex = {}, {}
    for _, l in ipairs(V.Layers()) do
        for npc, rec in pairs(l.t) do
            for id, e in pairs(type(rec) == "table" and type(rec.i) == "table" and rec.i or {}) do
                IndexOffer(npc, id, e)
            end
        end
    end
    V.indexDirty = false
end

function V.ForItem(itemId)
    if ns.MustBuild(index, V.indexDirty) then Rebuild() end
    return index and index[itemId] or {}
end

-- What the item pays for at vendors: { [npc] = { [itemId bought] = count of this item } }.
function V.ForCurrency(itemId)
    if ns.MustBuild(costIndex, V.indexDirty) then Rebuild() end
    return costIndex and costIndex[itemId] or {}
end

function V.AllIds()
    local ids = {}
    for _, l in ipairs(V.Layers()) do
        for npc in pairs(l.t) do
            ids[npc] = true
        end
    end
    return ids
end

ns.On("DATA_CHANGED", function(what)
    if what ~= "vendor" and what ~= "loot" then V.indexDirty = true end
end)
ns.On("SETTINGS_CHANGED", function() V.indexDirty = true end)

ns.On("DB_READY", function(db)
    ns.RegisterEvent("MERCHANT_SHOW", function()
        visit, open = nil, true
        ns.After(0.2, function()
            if open then V.Scan() end
        end)
    end)
    local token = 0
    ns.RegisterEvent("MERCHANT_UPDATE", function()
        token = token + 1
        local mine = token
        ns.After(0.5, function()
            if mine == token and open then V.Scan() end
        end)
    end)
    ns.RegisterEvent("MERCHANT_CLOSED", function()
        visit, open = nil, false
    end)
end)

return V
