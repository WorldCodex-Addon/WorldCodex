local _, ns = ...

-- Auction house data of other addons: Auctionator, TradeSkillMaster and Auctioneer. Prices.lua reads them
-- before WorldCodex's own scans, AH/Scanner.lua does not scan while one of them does, and item tooltips leave
-- out a price such an addon already shows. Display only: nothing read here is saved, shared or exported.
local X = {}
ns.PriceAddons = X

local CALLER = "WorldCodex"
local DAY = 86400
local HOUR = 3600

-- _G[name][...] without errors for missing tables.
local function Path(name, ...)
    local v = _G[name]
    for i = 1, select("#", ...) do
        if type(v) ~= "table" then return nil end
        v = v[(select(i, ...))]
    end
    return v
end

local function PathTable(...)
    local v = Path(...)
    return type(v) == "table" and v or nil
end

-- A price or quantity as a whole number, nil when there is none.
local function Amount(v)
    v = ns.Plain(v)
    if type(v) ~= "number" or v ~= v or v <= 0 or v == math.huge then return nil end
    return math.max(1, math.floor(v + 0.5))
end

-- An adapter's Read(itemId) returns a price record as AH/History.lua keeps them, or nil:
--   last = { t = time or nil when unknown, mi, md, mn, mx, q }, days = { [day] = { mi, md, mn, mx, q } } or nil,
--   market = the addon's own market value (else it is worked out from the days),
--   single = it saves only the cheapest price of a look, so there is no range, average or highest price to show.
-- scans: it reads the auction house itself. FetchesList(): its scans ask for the full list of auctions
-- (C_AuctionHouse.ReplicateItems, which the server answers once per 15 minutes) and not, page by page, for the
-- lowest price of every item (browse results). InTooltip(itemId, rec or nil, tooltip): its tooltip lines show a price.
-- EachId(fn): calls fn for the items it knows, where the addon can list them.

-- ---------------------------------------------------------------- Auctionator

-- Public API v1 (Source/API/v1) for prices; the daily history is only in its database object
-- (Source/Database/Mixin.lua): db["<itemId>"] = { m = cheapest price at the last look, h = { ["<day>"] = highest
-- cheapest price of that day }, l = { ["<day>"] = lowest one, when different }, a = { ["<day>"] = quantity } }.
local Auctionator = { id = "auctionator", name = "Auctionator", scans = true }

local function AuctionatorApi(name) return Path("Auctionator", "API", "v1", name) end

function Auctionator.Loaded() return type(AuctionatorApi("GetAuctionPriceByItemID")) == "function" end

-- Its option "alternate slower scan mode", off by default.
function Auctionator.FetchesList()
    local option = Path("Auctionator", "Config", "Options", "REPLICATE_SCAN")
    return option ~= nil and ns.Call(Path("Auctionator", "Config", "Get"), option) == true
end

-- Its day numbers count from 2020-01-01, local time.
local function AuctionatorDayStart(day)
    return (Path("Auctionator", "Constants", "SCAN_DAY_0") or 1577836800) + day * DAY
end

-- When a price of the day that began at `start` was seen: the last scan when it was on that day.
local function AuctionatorTime(start)
    local t = start
    for _, field in ipairs({ "TimeOfLastReplicateScan", "TimeOfLastBrowseScan" }) do
        local scan = tonumber(Path("Auctionator", "SavedState", field)) or 0
        if scan < start + DAY then t = math.max(t, scan) end
    end
    return math.min(t, ns.time())
end

local function AuctionatorDays(entry)
    local days, newest = {}, nil
    for key, high in pairs(type(entry.h) == "table" and entry.h or {}) do
        local day, mx = tonumber(key), Amount(high)
        if day and mx then
            local mi = Amount(type(entry.l) == "table" and entry.l[key]) or mx
            -- one price per day, as Auctionator has no other than the cheapest: the middle when it moved that day
            local mid = math.floor((mi + mx) / 2 + 0.5)
            -- noon: the UTC day (Prices.Day) with the same date
            days[ns.Prices.Day(AuctionatorDayStart(day) + DAY / 2)] =
                { mi = mid, md = mid, mn = mid, mx = mid, q = Amount(type(entry.a) == "table" and entry.a[key]) }
            newest = math.max(newest or day, day)
        end
    end
    return days, newest
end

function Auctionator.Read(itemId)
    local price = Amount(ns.Call(AuctionatorApi("GetAuctionPriceByItemID"), CALLER, itemId))
    if not price then return nil end
    local entry = PathTable("Auctionator", "Database", "db", tostring(itemId))
    local days, newest
    if entry then
        days, newest = AuctionatorDays(entry)
    else
        local age = ns.Call(AuctionatorApi("GetAuctionAgeByItemID"), CALLER, itemId)
        newest = type(age) == "number" and math.floor((ns.time() - AuctionatorDayStart(0)) / DAY) - age or nil
    end
    -- last seen before its history begins: too old to go before other prices
    if not newest then return nil end
    local today = days and days[ns.Prices.Day(AuctionatorDayStart(newest) + DAY / 2)]
    -- the newest day ends with the price shown everywhere else
    if today then
        today.mi, today.md, today.mn, today.mx = price, price, price, price
    end
    return {
        single = true,
        market = price,
        last = {
            t = AuctionatorTime(AuctionatorDayStart(newest)),
            mi = price,
            md = price,
            mn = price,
            mx = price,
            q = today and today.q,
        },
        days = days,
    }
end

function Auctionator.EachId(fn)
    for key, entry in pairs(PathTable("Auctionator", "Database", "db") or {}) do
        -- gear variants ("gr:...") and pets ("p:...") have other keys
        local id = type(key) == "string" and type(entry) == "table" and key:match("^%d+$")
        if id then fn(tonumber(id)) end
    end
end

function Auctionator.InTooltip(_, rec, tt)
    if not rec or (tt ~= GameTooltip and tt ~= ItemRefTooltip) then return false end
    local option = Path("Auctionator", "Config", "Options", "AUCTION_TOOLTIPS")
    return option == nil or ns.Call(Path("Auctionator", "Config", "Get"), option) ~= false
end

-- ---------------------------------------------------------------- TradeSkillMaster

-- TSM_API (App/API.lua). Its prices come from the TSM desktop app, not from scans in game, and the API does
-- not say how old they are.
local TSM = { id = "tsm", name = "TradeSkillMaster" }

function TSM.Loaded() return type(Path("TSM_API", "GetCustomPriceValue")) == "function" end

function TSM.Read(itemId)
    local get, item = Path("TSM_API", "GetCustomPriceValue"), "i:" .. itemId
    local market, min = Amount(ns.Call(get, "DBMarket", item)), Amount(ns.Call(get, "DBMinBuyout", item))
    if not (market or min) then return nil end
    -- DBHistorical is left out: a long-term average of market values, not of what is listed now
    return { single = not market or nil, market = market or min, last = { mi = min, md = market or min } }
end

-- Its settings are saved flat: "<scope>@<scope key>@<namespace>@<key>", " " = the global scope.
local function TsmSetting(key) return Path("TradeSkillMasterDB", "g@ @tooltipOptions@" .. key) end

function TSM.InTooltip(_, rec)
    if not rec or TsmSetting("enabled") == false then return false end
    local modifier = TsmSetting("tooltipShowModifier")
    if modifier == "alt" and not IsAltKeyDown() then return false end
    if modifier == "ctrl" and not IsControlKeyDown() then return false end
    local lines = TsmSetting("moduleTooltips")
    lines = type(lines) == "table" and type(lines.AuctionDB) == "table" and lines.AuctionDB or {}
    -- not saved yet: on by default
    return (rec.last.mi ~= nil and lines.minBuyout ~= false) or lines.marketValue ~= "none"
end

-- ---------------------------------------------------------------- Auctioneer

-- Two different addons have this name. This one is "Auctioneer" 12.x (Auctioneer:Statistics, its API.md) with a
-- history of hourly cheapest prices.
local Auctioneer = { id = "auctioneer", name = "Auctioneer", scans = true }

local function Statistics() return Path("Auctioneer", "Statistics") end

function Auctioneer.Loaded() return type(Statistics()) == "function" end

-- Its data points ({ price, count, timeslice = hours since 1970 }) per day and the newest one.
local function PointDays(points)
    local byDay, newest = {}, nil
    for _, point in ipairs(points) do
        local price, hour = Amount(point.price), tonumber(point.timeslice)
        if price and hour then
            local day = ns.Prices.Day(hour * HOUR)
            local d = byDay[day] or { prices = {} }
            byDay[day] = d
            d.prices[#d.prices + 1] = price
            d.q = math.max(d.q or 0, Amount(point.count) or 0)
            if not newest or hour > newest.hour then
                newest = { hour = hour, price = price, q = Amount(point.count) }
            end
        end
    end
    local days = {}
    for day, d in pairs(byDay) do
        table.sort(d.prices)
        -- one price per day: the middle of its hours, on the newest day the price shown everywhere else
        local price = d.prices[math.ceil(#d.prices / 2)]
        if day == ns.Prices.Day(newest.hour * HOUR) then price = newest.price end
        days[day] = { mi = price, md = price, mn = price, mx = price, q = d.q > 0 and d.q or nil }
    end
    return days, newest
end

local function StatRecord(stat)
    if type(stat) ~= "table" then return nil end
    local days, newest = PointDays(type(stat.points) == "table" and stat.points or {})
    -- the value its own tooltip shows: the median of its data points
    local best = Amount(ns.Call(stat.Best, stat))
    if newest then
        local p = newest.price
        return {
            single = true,
            market = best or p,
            last = { t = math.min(newest.hour * HOUR, ns.time()), mi = p, md = p, mn = p, mx = p, q = newest.q },
            days = days,
        }
    end
    return best and { market = best, last = { md = best } } or nil
end

local function StatisticsRecord(key)
    -- a text key: a number finds nothing in 12.x (it looks up a misspelled variable)
    local stats = ns.Call(Statistics(), _G.Auctioneer, key)
    for _, stat in ipairs(type(stats) == "table" and stats or {}) do
        local rec = StatRecord(stat)
        if rec then return rec end
    end
    return nil
end

function Auctioneer.Read(itemId)
    local rec = StatisticsRecord(tostring(itemId))
    if rec then return rec end
    -- gear is kept per item level
    local ilvl = tonumber(ns.Store.ItemFact(itemId, "il"))
    return ilvl and StatisticsRecord(itemId .. ":" .. ilvl) or nil
end

function Auctioneer.EachId(fn)
    for id in pairs(PathTable("AuctioneerData", "itemHasLevel") or {}) do
        if type(id) == "number" then fn(id) end
    end
end

-- It always adds its statistics.
function Auctioneer.InTooltip(_, rec) return rec ~= nil end

-- ---------------------------------------------------------------- Auctioneer (Forever), the 4.x suite

-- "Auctioneer (Forever)" on CurseForge (Auc-Advanced and its modules; read from 4.0.17). It has the listings of its
-- last scan (the "image", loaded when the auction house opens for the first time in a session) and a market
-- value from its statistics, but no price per day. Neither may be asked item by item while a list is built:
-- QueryImage walks the whole image for each new item, GetMarketValue integrates price distributions and calls
-- GetItemInfo for an item id. So the image is read once in the background, and market values are worked out a
-- few milliseconds per frame for the items somebody asked for.
local Suite = { id = "auctioneer", name = "Auctioneer", scans = true }

local VALUE_BUDGET_MS = 4
local IMAGE_CHECK = 60 -- seconds between looks for a newer image

local image = {} -- [itemId] = scan summary with t
local links = {} -- [itemId] = item link from the image
local values = {} -- [itemId] = market value, false = it has none
local wanted, queued = {}, {} -- items whose market value is still to be worked out
local imageStamp

local Changed -- below

local function MarketValue() return Path("AucAdvanced", "API", "GetMarketValue") end

function Suite.Loaded() return type(MarketValue()) == "function" end

function Suite.FetchesList() return true end

local function Want(itemId)
    if queued[itemId] then return end
    queued[itemId] = true
    wanted[#wanted + 1] = itemId
end

function Suite.Read(itemId)
    local last, market = image[itemId], values[itemId]
    if market == nil then Want(itemId) end
    if not (last or market) then return nil end
    return { market = market or nil, last = last or { md = market } }
end

function Suite.EachId(fn)
    for id in pairs(image) do
        fn(id)
    end
    for id, value in pairs(values) do
        if value and not image[id] then fn(id) end
    end
end

-- The value of the setting ModTTShow that hides its lines: a modifier key that must (not) be held.
local function HiddenByKey(mode)
    local isDown = { alt = IsAltKeyDown, shift = IsShiftKeyDown, ctrl = IsControlKeyDown }
    local no, key = tostring(mode):match("^(n?o?)(%a+)$")
    local down = isDown[key]
    if not down then return false end
    return (down() and true or false) == (no == "no")
end

function Suite.InTooltip(itemId)
    local get = Path("AucAdvanced", "Settings", "GetSetting")
    local mode = ns.Call(get, "ModTTShow")
    if mode == "never" or HiddenByKey(mode) then return false end
    if ns.Call(get, "tooltip.marketprice.show") == false then return false end
    -- one item, which its own tooltip lines ask for too (it keeps the result)
    return Amount(ns.Call(MarketValue(), itemId)) ~= nil
end

-- Works out wanted market values. An item the client has not loaded is left for later: asking for thousands of
-- them at once makes the client load none.
local function StepValues()
    if #wanted == 0 or not Suite.Loaded() or (InCombatLockdown and InCombatLockdown()) then return end
    local clock = debugprofilestop
    local deadline = clock and clock() + VALUE_BUDGET_MS
    local isCached = C_Item and C_Item.IsItemDataCachedByID
    repeat
        local id = table.remove(wanted)
        queued[id] = nil
        local item = links[id] or ((not isCached or ns.Call(isCached, id)) and id)
        if item then
            values[id] = Amount(ns.Call(MarketValue(), item)) or false
            if values[id] then Suite.changed = true end
        end
    until #wanted == 0 or (deadline and clock() >= deadline)
    if #wanted == 0 and Suite.changed then
        Suite.changed = false
        Changed()
    end
end

-- When the image last changed; nil while Auctioneer has not loaded it (asking would load it: a long freeze).
local function ImageStamp()
    local isLoaded = C_AddOns and C_AddOns.IsAddOnLoaded
    if not (Suite.Loaded() and ns.Call(isLoaded, "Auc-ScanData")) then return nil end
    local stats = ns.Call(Path("AucAdvanced", "Scan", "GetScanStats"))
    return type(stats) == "table" and stats.ImageUpdated or nil
end

-- One listing of the image into found[itemId] = { levels = { [unit price] = quantity }, t, link }.
local function AddListing(found, row, C)
    local id, count, buyout = row[C.ITEMID], Amount(row[C.COUNT]), Amount(row[C.BUYOUT])
    if not (id and count and buyout) then return end
    -- not found again by a later scan
    if bit.band(tonumber(row[C.FLAG]) or 0, C.FLAG_UNSEEN or 2) ~= 0 then return end
    local f = found[id] or { levels = {}, t = 0 }
    found[id] = f
    local unit = buyout / count
    f.levels[unit] = (f.levels[unit] or 0) + count
    f.t = math.max(f.t, tonumber(row[C.TIME]) or 0)
    -- the plain item rather than one with a random suffix
    if not f.link or (row[C.SUFFIX] or 0) == 0 then f.link = row[C.LINK] end
end

-- Background job: the whole image as one summary per item, like an own full scan.
local function ReadImage()
    local scan, C = PathTable("AucAdvanced", "Scan"), PathTable("AucAdvanced", "Const")
    local size = scan and C and ns.Call(scan.GetImageSize) or 0
    local found = {}
    for i = 1, size do
        local row = ns.Call(scan.GetImageItem, i)
        if type(row) == "table" then AddListing(found, row, C) end
        ns.Yield()
    end
    local newImage, newLinks = {}, {}
    for id, f in pairs(found) do
        local s = ns.Stats.SummarizeLevels(f.levels)
        if s then
            newImage[id] = { t = f.t > 0 and f.t or imageStamp, mi = s.mi, md = s.md, mn = s.mn, mx = s.mx, q = s.q }
            newLinks[id] = f.link
        end
        ns.Yield()
    end
    image, links = newImage, newLinks
end

local function CheckImage()
    local stamp = ImageStamp()
    if not stamp or stamp == imageStamp then return end
    imageStamp = stamp
    ns.RunJob("auctioneerImage", ReadImage, function(ok)
        if not ok then return end
        -- its statistics learned from the scan too
        values, wanted, queued = {}, {}, {}
        for id in pairs(image) do
            Want(id)
        end
        Changed()
    end)
end

-- ---------------------------------------------------------------- choice

local ADDONS = { Auctionator, TSM, Auctioneer, Suite } -- in the order they are asked

-- settings.priceAddon: "auto" (every loaded addon in the order above, item by item), "own" (only WorldCodex's
-- own prices and scans) or the id of one addon. An item the addons know nothing of has WorldCodex's own price.
local function Choice() return ns.db and ns.db.settings.priceAddon or "auto" end

local function Used(addon)
    local choice = Choice()
    return (choice == "auto" or choice == addon.id) and addon.Loaded()
end

-- Records read, until the prices change. Weak: a list of every item reads thousands of them once.
local records = setmetatable({}, { __mode = "v" })
local NONE = {} -- read, no addon has a price

function X.Forget() records = setmetatable({}, { __mode = "v" }) end

-- The price record of another addon and that addon's name, or nil.
function X.Read(itemId)
    local found = records[itemId]
    if not found then
        found = NONE
        for _, addon in ipairs(ADDONS) do
            local rec = Used(addon) and addon.Read(itemId)
            if rec then
                found = { rec = rec, name = addon.name }
                break
            end
        end
        records[itemId] = found
    end
    return found.rec, found.name
end

function X.EachId(fn)
    for _, addon in ipairs(ADDONS) do
        if addon.EachId and Used(addon) then addon.EachId(fn) end
    end
end

local function FindScanner(fits)
    if Choice() == "own" then return nil end
    for _, addon in ipairs(ADDONS) do
        if addon.scans and addon.Loaded() and fits(addon) then return addon.name end
    end
    return nil
end

-- Name of the loaded addon that scans the auction house, nil when WorldCodex has to do it itself.
function X.Scanner()
    return FindScanner(function() return true end)
end

-- Name of the loaded addon that fetches the full list of auctions, which WorldCodex then reads along with
-- (AH/Modern.lua). nil: WorldCodex can ask for the list without using up another addon's request.
function X.FullScanner()
    return FindScanner(function(addon) return addon.FetchesList ~= nil and addon.FetchesList() end)
end

-- Whether another addon's lines in this tooltip already show the item's auction price.
function X.InTooltip(itemId, tt)
    if Choice() == "own" then return false end
    for _, addon in ipairs(ADDONS) do
        if addon.Loaded() and addon.InTooltip(itemId, addon.Read(itemId), tt) then return true end
    end
    return false
end

-- /worldcodex diag prices <item id or link>
function X.Diagnose(itemId)
    local out = { "price source: " .. Choice() .. ", full scans: " .. (X.FullScanner() or "WorldCodex") }
    for _, addon in ipairs(ADDONS) do
        local line = addon.name .. ": not loaded"
        if addon.Loaded() then
            local rec = itemId and addon.Read(itemId)
            line = addon.name .. ": loaded"
            if rec then
                local days = 0
                for _ in pairs(rec.days or {}) do
                    days = days + 1
                end
                line = string.format(
                    "%s, min %s, market %s, seen %s, days %d, in its tooltip: %s",
                    line,
                    tostring(rec.last.mi),
                    tostring(rec.market),
                    rec.last.t and ns.date("%Y-%m-%d %H:%M", rec.last.t) or "?",
                    days,
                    tostring(addon.InTooltip(itemId, rec, GameTooltip))
                )
            elseif itemId then
                line = line .. ", no price of this item"
            end
        end
        out[#out + 1] = line
    end
    return out
end

-- ---------------------------------------------------------------- updates

local UPDATE_DELAY = 3 -- the addons still work through their results; several updates count as one
local pending = false

function Changed()
    if pending then return end
    pending = true
    ns.After(UPDATE_DELAY, function()
        pending = false
        -- "addon": no own price and no item name changed
        ns.Fire("PRICES_UPDATED", nil, "addon")
    end)
end

local function AnyUsed()
    for _, addon in ipairs(ADDONS) do
        if Used(addon) then return addon end
    end
    return nil
end

-- Said once per addon: why WorldCodex shows other prices than before.
local function Announce()
    local addon = AnyUsed()
    if not addon or ns.SelfFound() or ns.db.meta.priceNote == addon.id then return end
    ns.db.meta.priceNote = addon.id
    ns.Print(
        string.format(
            X.FullScanner()
                    and ns.L["%s is loaded: WorldCodex shows its auction prices and does not scan the auction house itself. You can change that in the options."]
                or ns.L["%s is loaded: WorldCodex shows its auction prices. You can change that in the options."],
            addon.name
        )
    )
end

-- first of all listeners (this file loads before the ones that read prices)
ns.On("PRICES_UPDATED", X.Forget)
ns.On("SETTINGS_CHANGED", function(key)
    X.Forget()
    if key == "priceAddon" then ns.Fire("PRICES_UPDATED") end
end)

ns.RegisterEvent("PLAYER_LOGIN", function()
    ns.Call(AuctionatorApi("RegisterForDBUpdate"), CALLER, Changed)
    -- some load their prices only now
    ns.After(UPDATE_DELAY, function()
        X.Forget()
        CheckImage()
        if ns.db then Announce() end
    end)
end)
ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function()
    if not AnyUsed() then return end
    Changed()
    ns.After(UPDATE_DELAY, CheckImage)
end)
ns.Every(IMAGE_CHECK, CheckImage)
ns.OnUpdate(StepValues)

return X
