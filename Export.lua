local _, ns = ...

-- Export of everything WorldCodex collected (the player's own data; guild and community data are
-- not the player's and stay out): drops, quests, items, auction prices and their history,
-- vendors, recipes, trainers, spells, item sets, NPCs, map names and personal statistics, as JSON (backup, own
-- tools). The compact share string for uploads lives in Report.ExportString.
local Ex = {}
ns.Export = Ex

local L = ns.L
local Store = ns.Store

Ex.FORMAT = 1 -- version of the full export structure (docs/interface.md)

Ex.SECTIONS = {
    { id = "sources", label = L["Drops"] },
    { id = "quests", label = L["Quests"] },
    { id = "items", label = L["Items"] },
    { id = "prices", label = L["Prices"] },
    { id = "history", label = L["Price history"] },
    { id = "vendors", label = L["Vendors"] },
    { id = "recipes", label = L["Recipes"] },
    { id = "trainers", label = L["Trainers"] },
    { id = "spells", label = L["Spells"] },
    { id = "sets", label = L["Item sets"] },
    { id = "npcs", label = L["NPCs"] },
    { id = "maps", label = L["Maps"] },
    { id = "personal", label = L["Sessions & goals"] },
}

-- Bookkeeping that means nothing outside the addon: `rv` (revision of a record's last change) and `ver`
-- (counts kept per seal, Store.Keep).
local INTERNAL = { rv = true, ver = true }

-- Deep copy without the internal bookkeeping.
local function Copy(v)
    if type(v) ~= "table" then return v end
    local c = {}
    for k, x in pairs(v) do
        if not INTERNAL[k] then c[k] = Copy(x) end
    end
    return c
end

local function Sorted(t, numeric)
    local keys = {}
    for k in pairs(t or {}) do
        keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
        if numeric and type(a) == "number" and type(b) == "number" then return a < b end
        if type(a) ~= type(b) then return type(a) == "number" end
        return tostring(a) < tostring(b)
    end)
    return keys
end
Ex.Sorted = Sorted

local function Cell(map, cell)
    local x, y = Store.CellXY(cell)
    return { map = map, zone = ns.MapName(map), x = math.floor(x * 1000) / 10, y = math.floor(y * 1000) / 10 }
end

-- The most counted cell of { [map] = { [cell] = count } } as Cell(), or nil.
local function BusiestCell(spawns)
    local map, cell, most
    for m, cells in pairs(spawns or {}) do
        for c, n in pairs(cells) do
            if not most or n > most then
                map, cell, most = m, c, n
            end
        end
    end
    return map and Cell(map, cell) or nil
end

-- ---------------------------------------------------------------- sections

local function QuestId(key) return ns.Quests and ns.Quests.IdFromKey(key) end

local function Sources()
    local out = {}
    for key, rec in pairs(ns.db.sources) do
        if not QuestId(key) then
            local c = Copy(rec)
            c.n = Store.Base(rec) -- the rate denominator, so rates can be computed without our rules
            -- quest items: only attempts made while their quest was active, with their own denominator
            for id, l in pairs(c.loot) do
                if Store.IsGated(id) then
                    l.n, l.d, l.q, l.h = Store.OwnCounts(rec, id, true)
                    l.h = Copy(l.h)
                    l.g = nil -- grouped drops are counted over every attempt, not only those with the quest
                end
            end
            c.qb, c.qp = nil, nil
            c.lk = nil -- session clock, meaningless outside the game
            out[key] = c
        end
    end
    return out
end

local function Quests()
    local out = {}
    for key, rec in pairs(ns.db.sources) do
        local qid = QuestId(key)
        if qid then
            local rewards = {}
            for id, l in pairs(rec.loot) do
                rewards[id] = {
                    perTurnIn = rec.attempts > 0 and l.q / rec.attempts or 0,
                    times = l.d,
                    total = l.q,
                    choice = rec.choice and rec.choice[id] or nil,
                }
            end
            local accept = BusiestCell(rec.spawns) -- where the quest was taken
            out[qid] = {
                title = rec.name,
                lc = rec.lc, -- language of the title when not `locale` (saved before a language switch)
                repeats = rec.rep,
                giver = rec.giver,
                giverKey = rec.gid,
                turnInKey = rec.tid,
                startItem = rec.si,
                required = Copy(rec.req),
                turnIns = rec.attempts,
                money = rec.money,
                lmin = rec.lmin, -- quest level
                lmax = rec.lmax,
                zn = Copy(rec.zn), -- turn-ins without a position (instances): { [map] = count }
                rg = Copy(rec.rg), -- reputation changes: { [factionId] = { n, sum } }
                rewards = rewards,
                accepted = accept,
                first = rec.first,
                last = rec.last,
            }
        end
    end
    -- accepted, not yet turned in
    for qid, s in pairs(ns.db.questStarts or {}) do
        if not out[qid] then
            out[qid] = {
                title = s.title,
                giver = s.giver,
                giverKey = s.gid,
                startItem = s.si,
                inProgress = true,
                accepted = s.map and s.x and {
                    map = s.map,
                    zone = ns.MapName(s.map),
                    x = math.floor(s.x * 1000) / 10,
                    y = math.floor(s.y * 1000) / 10,
                } or nil,
            }
        end
    end
    return out
end

-- Every item id the data mentions.
local function ItemIds()
    local ids = {}
    local function add(id)
        if type(id) == "number" then ids[id] = true end
    end
    for id in pairs(ns.db.items) do
        add(id)
    end
    for id in pairs(ns.db.ah) do
        add(id)
    end
    for _, rec in pairs(ns.db.sources) do
        for id in pairs(rec.loot) do
            add(id)
        end
        for id in pairs(type(rec.req) == "table" and rec.req or {}) do
            add(id)
        end
        add(rec.si)
    end
    for _, v in pairs(ns.db.vendors or {}) do
        for id, e in pairs(v.i or {}) do
            add(id)
            for cost in pairs(e.x or {}) do
                add(cost)
            end
        end
    end
    for _, t in pairs(ns.db.trainers or {}) do
        for _, e in pairs(t.s or {}) do
            add(e.it)
        end
    end
    for product, r in pairs(ns.db.recipes or {}) do
        add(product)
        for id in pairs(r.r or {}) do
            add(id)
        end
    end
    for _, s in pairs(ns.db.sets) do
        for _, id in pairs(s.i or {}) do
            add(id)
        end
    end
    for id in pairs(ns.db.farm.goals) do
        add(id)
    end
    for _, s in pairs(ns.db.questStarts) do
        add(s.si)
    end
    return ids
end

local function Items()
    local out = {}
    for id in pairs(ItemIds()) do
        local it = ns.db.items[id]
        local e = it and Copy(it) or {}
        e.src = nil -- the item -> source index is rebuilt from the drops
        e.dv = nil -- when Items.lua read the details: internal
        if not e.n then
            -- not looted ourselves (prices, vendors, recipes): ask the client cache
            local d = ns.ItemDetails(id)
            if d.name then
                e.n, e.ql, e.v, e.il, e.rq = d.name, d.quality, d.sellPrice, d.ilvl, d.minLevel
                e.cl, e.sc, e.eq, e.ic, e.sk, e.bd = d.classId, d.subclassId, d.equipLoc, d.texture, d.stack, d.bind
            end
        end
        out[id] = e
    end
    return out
end

local function Prices(history)
    local out = {}
    for id, rec in pairs(ns.db.ah) do
        if history then
            local days = ns.Prices.Days(rec)
            if next(days) then out[id] = Copy(days) end
        elseif rec.last then
            local c = Copy(rec.last)
            c.market = ns.Prices.OwnMarket(rec)
            out[id] = c
        end
    end
    return out
end

local function Personal()
    local db = ns.db
    return {
        totals = Copy(db.totals),
        sessions = Copy(db.farm.hist),
        currentSession = Copy(db.farm.cur),
        goals = Copy(db.farm.goals),
        activeDays = Copy(db.kpi.days),
        calibration = Copy(db.kpi.cal),
        created = db.meta.created,
    }
end

local BUILD = {
    sources = Sources,
    quests = Quests,
    items = Items,
    prices = function() return Prices(false) end,
    history = function() return Prices(true) end,
    vendors = function() return Copy(ns.db.vendors or {}) end,
    recipes = function() return Copy(ns.db.recipes or {}) end,
    trainers = function() return Copy(ns.db.trainers or {}) end,
    spells = function() return Copy(ns.db.spells or {}) end,
    sets = function() return Copy(ns.db.sets or {}) end,
    npcs = function() return Copy(ns.db.npcs or {}) end,
    maps = function() return Copy(ns.db.maps) end,
    personal = Personal,
}

-- selection: { [sectionId] = true } or nil for everything
function Ex.Collect(selection)
    local db = ns.db
    local out = {
        format = Ex.FORMAT,
        addon = ns.VERSION,
        exported = ns.time(),
        uid = db.meta.uid,
        rev = db.meta.rev,
        locale = db.meta.locale,
        realm = db.meta.realm,
        faction = db.meta.faction,
    }
    for _, s in ipairs(Ex.SECTIONS) do
        if not selection or selection[s.id] then out[s.id] = BUILD[s.id]() end
        ns.Yield() -- never inside a section: it reads live tables
    end
    return out
end

-- ---------------------------------------------------------------- JSON

local ESC =
    { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function JsonString(s)
    return '"' .. s:gsub('[%c"\\]', function(c) return ESC[c] or string.format("\\u%04x", c:byte()) end) .. '"'
end

-- Fields that are maps by id (or number), and how many levels of ids they have: always written as objects,
-- also when the ids happen to be 1..n.
local ID_LEVELS = {
    sources = 1,
    quests = 1,
    items = 1,
    prices = 1,
    history = 2,
    vendors = 1,
    recipes = 1,
    trainers = 1,
    spells = 1,
    sets = 1,
    npcs = 1,
    maps = 1,
    loot = 1,
    h = 1,
    spawns = 2,
    sp = 2,
    zn = 1,
    streak = 1,
    choice = 1,
    rg = 1,
    fails = 1,
    required = 1,
    rewards = 1,
    req = 1,
    r = 1,
    s = 1,
    x = 1,
    cu = 1,
    ab = 1,
    ko = 2,
    rz = 1,
    goals = 1,
    activeDays = 1,
    calibration = 1,
}
-- the same field name for an id map (a vendor's items) and a list (an item set's pieces)
local function IdLevels(key, v)
    if key == "i" then return type(v) == "table" and type(select(2, next(v))) == "table" and 1 or 0 end
    return ID_LEVELS[key] or 0
end

-- 1..n without gaps -> JSON array, everything else -> object with string keys
local function IsArray(t)
    local n = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then return false end
        n = n + 1
    end
    return n > 0 and n == #t
end

local function Json(v, out, levels)
    ns.Yield()
    local tv = type(v)
    if tv == "nil" then
        out[#out + 1] = "null"
    elseif tv == "boolean" then
        out[#out + 1] = v and "true" or "false"
    elseif tv == "number" then
        if v ~= v or v == math.huge or v == -math.huge then
            out[#out + 1] = "null"
        elseif v == math.floor(v) and math.abs(v) < 2 ^ 53 then
            out[#out + 1] = string.format("%d", v)
        else
            out[#out + 1] = string.format("%.10g", v)
        end
    elseif tv == "string" then
        out[#out + 1] = JsonString(v)
    elseif tv == "table" then
        if (levels or 0) <= 0 and IsArray(v) then
            out[#out + 1] = "["
            for i = 1, #v do
                if i > 1 then out[#out + 1] = "," end
                Json(v[i], out)
            end
            out[#out + 1] = "]"
        else
            out[#out + 1] = "{"
            local first = true
            for _, k in ipairs(Sorted(v)) do
                if not first then out[#out + 1] = "," end
                first = false
                out[#out + 1] = JsonString(tostring(k))
                out[#out + 1] = ":"
                Json(v[k], out, levels and levels > 1 and levels - 1 or IdLevels(k, v[k]))
            end
            out[#out + 1] = "}"
        end
    else
        out[#out + 1] = "null"
    end
end

function Ex.JsonEncode(v)
    local out = {}
    Json(v, out)
    return table.concat(out)
end

function Ex.Json(selection) return Ex.JsonEncode(Ex.Collect(selection)) end

-- The same over several frames: done(text) or done(nil, err).
function Ex.JsonAsync(selection, done)
    ns.RunJob("json", function() return Ex.Json(selection) end, function(ok, res)
        if ok then
            done(res)
        else
            done(nil, res)
        end
    end)
end

return Ex
