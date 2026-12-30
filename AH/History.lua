local _, ns = ...

-- Price history: one summary per scan (last) plus a daily rollup kept for KEEP_DAYS days.
local P = {}
ns.Prices = P

local DAY = 86400
local KEEP_DAYS = 60
local WINDOW_DAYS = 14

function P.Day(t) return math.floor((t or ns.time()) / DAY) end

-- ---------------------------------------------------------------- daily history

-- The daily rollups of an item are saved as one string rec.hd = "day:mi,md,mn,mx,q,c;..." (days in
-- order) instead of a table per day: a full scan records thousands of items and each keeps up to
-- KEEP_DAYS days, which as tables cost hundreds of thousands of tables in memory and in the saved file.
-- Older saved files had rec.days = { [day] = { mi, md, mn, mx, q, c } }; P.Pack converts them (Store
-- Normalize). A new field name, so an older addon version sees no history instead of a string where it
-- expects a table.
local FIELDS = { "mi", "md", "mn", "mx", "q", "c" }

local function Num(v)
    if v == nil then return "" end
    return tostring(v)
end

local function EncodeDay(day, d)
    return string.format(
        "%d:%s,%s,%s,%s,%s,%s",
        day,
        Num(d.mi),
        Num(d.md),
        Num(d.mn),
        Num(d.mx),
        Num(d.q),
        Num(d.c or 1)
    )
end

function P.EncodeDays(days)
    local order = {}
    for day, d in pairs(days) do
        if type(day) == "number" and type(d) == "table" and d.md then order[#order + 1] = day end
    end
    table.sort(order)
    local parts = {}
    for i, day in ipairs(order) do
        parts[i] = EncodeDay(day, days[day])
    end
    return table.concat(parts, ";")
end

function P.DecodeDays(hd)
    local days = {}
    if type(hd) ~= "string" then return days end
    for day, body in hd:gmatch("(%d+):([^;]*)") do
        local d, i = {}, 0
        for v in (body .. ","):gmatch("([^,]*),") do
            i = i + 1
            if FIELDS[i] then d[FIELDS[i]] = tonumber(v) end
        end
        if d.md then
            d.c = d.c or 1
            days[tonumber(day)] = d
        end
    end
    return days
end

-- The saved day string of a price record from `day` on ("day:mi,md,mn,mx,q,c;..." as saved, days in
-- order), or nil when it has no such day. Share strings carry it as is (Store.Snapshot opts.ahHistory), so
-- no day tables are built for thousands of items.
local function From(hd, day)
    if type(hd) ~= "string" or hd == "" then return nil end
    local from = 1
    while true do
        local d = tonumber(hd:match("^(%d+):", from))
        if not d then return nil end
        if d >= day then return hd:sub(from) end
        local nextPart = hd:find(";", from, true)
        if not nextPart then return nil end
        from = nextPart + 1
    end
end

function P.DaysSince(rec, day)
    if type(rec) ~= "table" then return nil end
    return From(type(rec.days) == "table" and P.EncodeDays(rec.days) or rec.hd, day)
end

-- The histories decoded last, kept while the record holds the same string. Only a few: a list of every item
-- decodes thousands of them once, and keeping them took more memory than all saved data.
local MAX_DECODED = 200
local decoded, decodedCount = {}, 0

-- The daily rollups of a price record: { [day] = { mi, md, mn, mx, q, c } }. Read-only for callers.
function P.Days(rec)
    if type(rec) ~= "table" then return {} end
    if type(rec.days) == "table" then return rec.days end -- not packed yet (P.Pack)
    local hd = rec.hd
    local cache = decoded[rec]
    if cache and cache.hd == hd then return cache.days end
    local days = P.DecodeDays(hd)
    if decodedCount >= MAX_DECODED then
        decoded, decodedCount = {}, 0
    end
    if not cache or decodedCount == 0 then decodedCount = decodedCount + 1 end
    decoded[rec] = { hd = hd, days = days }
    return days
end

-- Converts an older record's day tables into rec.hd. Returns true when it changed the record.
function P.Pack(rec)
    if type(rec) ~= "table" or rec.days == nil then return false end
    local days = type(rec.days) == "table" and rec.days or {}
    rec.days = nil
    local hd = P.EncodeDays(days)
    rec.hd = hd ~= "" and hd or nil
    return true
end

-- The scan summary s as a day's rollup: a new day, or averaged into the day's earlier scans.
local function MergeDay(d, s)
    if not d then return { mi = s.mi, md = s.md, mn = s.mn, mx = s.mx, q = s.q, c = 1 } end
    local c = d.c or 1
    d.mi = math.min(d.mi or s.mi, s.mi)
    d.mx = math.max(d.mx or s.mx, s.mx)
    d.md = math.floor((d.md * c + s.md) / (c + 1) + 0.5)
    d.mn = math.floor(((d.mn or s.mn) * c + s.mn) / (c + 1) + 0.5)
    d.q = math.floor(((d.q or s.q) * c + s.q) / (c + 1) + 0.5)
    d.c = c + 1
    return d
end

local function AddDecoded(hd, day, s)
    local days = P.DecodeDays(hd) -- a copy: the cached one stays valid until hd changes
    days[day] = MergeDay(days[day], s)
    for k in pairs(days) do
        if k < day - KEEP_DAYS then days[k] = nil end
    end
    return P.EncodeDays(days)
end

-- A scan of the newest saved day or a later one changes only the end of the day string (days in order):
-- a full scan commits thousands of items, and decoding and encoding each one's KEEP_DAYS days cost a
-- millisecond per few items. nil when the day lies before the last saved one (AddDecoded).
local function AddToEnd(hd, day, s)
    if type(hd) ~= "string" or hd == "" then return EncodeDay(day, MergeDay(nil, s)) end
    local start = (hd:match(".*();") or 0) + 1
    local lastDay = tonumber(hd:match("^(%d+):", start))
    if not lastDay or day < lastDay then return nil end
    local head, merged
    if day == lastDay then
        local d = P.DecodeDays(hd:sub(start))[day]
        if not d then return nil end
        head, merged = hd:sub(1, start - 1), MergeDay(d, s)
    else
        head, merged = hd .. ";", MergeDay(nil, s)
    end
    return From(head .. EncodeDay(day, merged), day - KEEP_DAYS)
end

-- listings: array of { p, q }; or levels = { [unit price] = quantity } from a full scan.
function P.Commit(itemId, listings, t, db, levels)
    db = db or ns.db
    t = t or ns.time()
    local rec = db.ah[itemId]
    if not rec then
        rec = {}
        db.ah[itemId] = rec
    end
    P.Pack(rec)
    -- a new scan is new data for the next share string
    if ns.Store and ns.Store.Mark then ns.Store.Mark(rec, db) end
    local s = levels and ns.Stats.SummarizeLevels(levels) or ns.Stats.Summarize(listings or {})
    if not s then
        rec.last = { t = t, q = 0 }
        return rec
    end
    rec.last = { t = t, mi = s.mi, md = s.md, mn = s.mn, mx = s.mx, q = s.q }
    local day = P.Day(t)
    rec.hd = AddToEnd(rec.hd, day, s) or AddDecoded(rec.hd, day, s)
    return rec
end

local function PeerLatest(itemId)
    local best
    if not ns.db.settings.useGuild then return nil end
    for _, peer in pairs(ns.db.peers) do
        local a = ns.Store.PeerPrices(peer)[itemId]
        if a and a.t and (not best or a.t > best.t) then best = a end
    end
    return best
end

-- Asking prices cost nothing: one player listing a grey item for 45,000 gold moved its market value to
-- thousands of gold for weeks. So a day (or scan) whose median is more than ODD_FACTOR times the item's
-- usual price does not count for the market value, the average and the highest price. Only too high ones:
-- a low offer can really be bought.
-- The usual price is taken from every saved day (weight halved every USUAL_HALF_LIFE days, so a price that
-- really rose is followed after a while) and, when given, the community's median, which counts like one
-- fresh day. It lies a little below the middle of them (USUAL_QUANTILE): with two days that disagree, the
-- cheaper one is believed.
local ODD_FACTOR, USUAL_HALF_LIFE, USUAL_QUANTILE = 5, 14, 0.4

-- The usual price of a price record, nil without any data.
local function Usual(rec, community)
    local days = P.Days(rec)
    local newest = 0
    for day in pairs(days) do
        newest = math.max(newest, day)
    end
    local points = {}
    for day, d in pairs(days) do
        points[#points + 1] = { v = d.md, w = 0.5 ^ ((newest - day) / USUAL_HALF_LIFE) }
    end
    if community then points[#points + 1] = { v = community, w = 1 } end
    return ns.Stats.WeightedQuantile(points, USUAL_QUANTILE)
end

local function UsualOf(itemId, rec)
    local shared = ns.Store.CommunityPrice(itemId)
    return Usual(rec, shared and shared.md)
end

-- The price record that counts: another auction house addon's (and its name), else the player's own scans'.
local function RecordOf(itemId)
    local rec, addon = ns.PriceAddons.Read(itemId)
    if rec then return rec, addon end
    return ns.db.ah[itemId]
end

-- The record whose days are shown: the own one when the addon has a price but no days.
local function HistoryOf(itemId)
    local rec, addon = RecordOf(itemId)
    if addon and not (rec.days and next(rec.days)) then return ns.db.ah[itemId] end
    return rec, addon
end

local function IsOdd(price, usual) return usual ~= nil and price > usual * ODD_FACTOR end

-- The highest price that is still believable for an item (the price chart cuts off above it), nil when
-- nothing is known about it.
function P.Ceiling(itemId)
    local usual = UsualOf(itemId, (HistoryOf(itemId)))
    return usual and usual * ODD_FACTOR
end

-- The own daily rollups of the last WINDOW_DAYS days: { points = { {x = day, v = median} }, avgs, max,
-- min, days }; days with an odd price (see Usual) count only for min and days.
local function OwnWindow(rec, usual)
    local today = P.Day()
    local w = { points = {}, avgs = {}, days = 0 }
    for day, d in pairs(rec and P.Days(rec) or {}) do
        if day > today - WINDOW_DAYS then
            w.days = w.days + 1
            if not IsOdd(d.md, usual) then
                w.points[#w.points + 1] = { x = day, v = d.md }
                w.avgs[#w.avgs + 1] = d.mn
                w.max = math.max(w.max or 0, d.mx)
            end
            w.min = math.min(w.min or d.mi, d.mi)
        end
    end
    return w
end

-- Market value from the player's own scans only (the full export): the trend of the own daily medians of
-- the last WINDOW_DAYS days without odd ones, else the latest own scan's median (the usual price when that
-- is odd).
function P.OwnMarket(rec)
    local usual = Usual(rec)
    local market = ns.Stats.EWMA(OwnWindow(rec, usual).points, 3)
    if market then return math.floor(market + 0.5) end
    local md = rec and rec.last and rec.last.md
    return md and IsOdd(md, usual) and usual or md or nil
end

-- Returns a price summary table or nil when nothing is known. The prices of another auction house addon come
-- first (AH/Addons.lua; origin "addon", addon = its name, t/age/qty nil when it does not say), then the player's
-- own latest scan, then a guild member's (newest), then the community file's 14-day median of every realm and faction
-- (shipped with the addon, so usually a week or more old; origin "community", days = days the median covers).
-- Self-Found characters have no auction house, so for them no item has a price here, in Ids or in History:
-- every reader then falls back to vendor prices.
-- single = the addon saves only the cheapest price of a look: avg/max/min14 are nil.
-- priced = there is a price to show; false when the item was looked for and none was listed.
function P.Get(itemId)
    local db = ns.db
    if not db or ns.SelfFound() then return nil end
    local rec, addon = RecordOf(itemId)
    -- an own scan that found nothing listed is own data too (nothing on sale now, the history stays)
    local last = rec and rec.last
    local origin = addon and "addon" or "me"
    if not last then
        last, origin = PeerLatest(itemId), "guild"
        if not (last and last.md) then
            last, origin = ns.Store.CommunityPrice(itemId), "community"
        end
    end
    if not last or not (last.t or addon) then return nil end
    local usual = UsualOf(itemId, rec)
    local w = OwnWindow(rec, usual)
    local function Believable(price) return price and IsOdd(price, usual) and usual or price end
    local market = addon and rec.market or ns.Stats.EWMA(w.points, 3)
    local avg = ns.Stats.Mean(w.avgs)
    local maxv, min14, days = w.max, w.min, w.days
    local p = {
        min = last.mi,
        median = last.md,
        avg = avg and math.floor(avg + 0.5) or Believable(last.mn),
        max = maxv or Believable(last.mx),
        market = market and math.floor(market + 0.5) or Believable(last.md),
        min14 = min14,
        qty = last.q or (not addon and 0 or nil),
        t = last.t,
        age = last.t and ns.time() - last.t,
        days = (origin == "community" and days == 0) and (tonumber(last.n) or 0) or days,
        origin = origin,
        addon = addon,
        priced = last.mi ~= nil or (addon ~= nil and rec.market ~= nil),
    }
    if addon and rec.single then
        p.single, p.avg, p.max, p.min14 = true, nil, nil, nil
    end
    return p
end

function P.Value(itemId)
    local g = P.Get(itemId)
    if g and g.market and g.market > 0 then return g.market end
    return nil
end

-- Every item with a price from any layer: other addons that can list theirs, own scans, guild members' (when switched on) and the
-- community file's prices (every realm and faction pooled).
function P.Ids()
    local ids = {}
    if ns.SelfFound() then return ids end
    ns.PriceAddons.EachId(function(id) ids[id] = true end)
    for id in pairs(ns.db.ah) do
        ids[id] = true
    end
    if ns.db.settings.useGuild then
        for _, peer in pairs(ns.db.peers) do
            for id in pairs(ns.Store.PeerPrices(peer)) do
                ids[id] = true
            end
        end
    end
    for id in pairs(ns.Store.CommunityMarket() or {}) do
        ids[id] = true
    end
    return ids
end

function P.Vendor(itemId)
    local it = ns.db.items[itemId]
    if it and it.v then return it.v end
    local _, _, sell = ns.ItemInfo(itemId)
    if sell and sell > 0 then
        if it then it.v = sell end
        return sell
    end
    -- not in the client's cache yet: what the community recorded
    local shared = ns.Store.CommunityItem(itemId)
    local v = shared and tonumber(shared.v)
    return v and v > 0 and v or 0
end

-- Best realistic value of one unit: AH market if known, else vendor price.
function P.UnitValue(itemId) return P.Value(itemId) or P.Vendor(itemId) end

-- The daily rollups, oldest first, and the name of the addon they are from (nil: own scans). An addon's days
-- hold the range of the cheapest price only, not of every listing.
function P.History(itemId)
    local out = {}
    if ns.SelfFound() then return out end
    local rec, addon = HistoryOf(itemId)
    if not rec then return out end
    for day, d in pairs(P.Days(rec)) do
        out[#out + 1] = { day = day, d = d }
    end
    table.sort(out, function(a, b) return a.day < b.day end)
    return out, addon
end

return P
