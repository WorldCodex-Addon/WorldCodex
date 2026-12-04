local _, ns = ...

-- Item sets: name, item level, pieces and set bonuses, for the item page and the website.
--
-- What the client gives (confirmed in game, .claude/skills/wow-forever-api/references/confirmed.md):
-- - C_Item.GetItemInfo: the set id of an item (16th return, ns.ItemDetails().setId; Items.lua saves it as
--   it.set);
-- - C_Item.GetItemSetInfo(setId): the set's name; C_LootJournal.GetItemSets(): every set of the game
--   (setID, itemLevel, name), read once per session;
-- - C_LootJournal.GetItemSetItems(setId): exists but returned nothing, and the item tooltip shows "(0/0)"
--   without the pieces: the pieces are the items recorded with that set id (own, community) plus whatever
--   the journal gives;
-- - the bonus lines of an item's tooltip, "(2) Set: <text>" (ITEM_SET_BONUS_GRAY; ITEM_SET_BONUS "Set: <text>"
--   without the count once the bonus is active; parsed by Items.lua) in ascending piece count; a text can be
--   empty;
-- - C_Item.GetSetBonusesForSpecializationByItemID(specId, itemId): the bonus spells, in the order of the
--   bonus lines (the descriptions match). Recorded through Spells.lua, so the website gets their texts.
--
-- db.sets[setId] = { n = name, lc, il = item level, i = { journal pieces }, b = { { p = pieces, tx = text,
-- s = spell id } }, t = last read }. A bonus gets its spell only when there are as many spells as lines;
-- otherwise the spells follow as entries of their own ({ s = id }).
local S = {}
ns.Sets = S

local Store = ns.Store

S.MAX_BONUSES = 10
S.MAX_PIECES = 40
local MAX_TEXT = 250

local noted = {} -- set ids whose bonuses were read this session
local members -- setId -> { itemId = true } from the own items, built lazily (Members)
local membersRev

local function Db() return ns.db and ns.db.sets end

local function Id(v)
    v = ns.Plain(v)
    if type(v) == "number" and v > 0 and v < 1e6 and v == math.floor(v) then return v end
    return nil
end

local function Text(v)
    v = ns.Plain(v)
    if type(v) ~= "string" then return nil end
    v = v:gsub("|", ""):gsub("^%s+", ""):gsub("%s+$", "")
    if v == "" then return nil end
    return v:sub(1, MAX_TEXT)
end

-- The set's name from the client (in its language), nil when it does not know the set.
function S.ClientName(setId) return Text(ns.Call(C_Item and C_Item.GetItemSetInfo, setId)) end

-- The pieces the loot journal lists (sorted item ids), nil when it lists none (the usual case here).
local function JournalPieces(setId)
    local list = ns.Call(C_LootJournal and C_LootJournal.GetItemSetItems, setId)
    if type(list) ~= "table" then return nil end
    local out = {}
    for _, e in ipairs(list) do
        e = ns.Plain(e)
        local id = type(e) == "table" and Id(e.itemID)
        if id and #out < S.MAX_PIECES then out[#out + 1] = id end
    end
    table.sort(out)
    return #out > 0 and out or nil
end

local function Rec(setId)
    local db = Db()
    local rec = db[setId]
    if not rec then
        rec = {}
        db[setId] = rec
    end
    return rec
end

local function Same(a, b)
    local Ser = ns.Codec.Serialize
    return Ser(a == nil and false or a) == Ser(b == nil and false or b)
end

-- Saves name, item level and journal pieces of a set. Returns the record and whether it changed.
local function Save(setId, name, il, pieces)
    local rec = Rec(setId)
    local changed = false
    if name then
        if rec.n ~= name then
            rec.n = name
            changed = true
        end
        if Store.Localized(rec) then
            -- the bonus texts are in the old language: read again with the next piece
            rec.b, noted[setId] = nil, nil
            changed = true
        end
    end
    if il and il > 0 and rec.il ~= il then
        rec.il = il
        changed = true
    end
    if pieces and not Same(rec.i, pieces) then
        rec.i = pieces
        changed = true
    end
    if changed then
        rec.t = ns.time()
        Store.Mark(rec)
    end
    return rec, changed
end

-- ---------------------------------------------------------------- bonus spells

local function SpellList(specId, itemId)
    local list = ns.Call(C_Item and C_Item.GetSetBonusesForSpecializationByItemID, specId, itemId)
    if type(list) ~= "table" then return nil end
    local out = {}
    for _, id in ipairs(list) do
        id = ns.Plain(id)
        if type(id) == "number" and id > 0 and id < 1e8 and #out < S.MAX_BONUSES then out[#out + 1] = id end
    end
    return #out > 0 and out or nil
end

local function CurrentSpec()
    local C = C_SpecializationInfo
    if not (C and C.GetSpecialization and C.GetSpecializationInfo) then return nil end
    local index = ns.Call(C.GetSpecialization)
    return type(index) == "number" and ns.Call(C.GetSpecializationInfo, index) or nil
end

-- Every spec id of every class (sets of other classes may give no spells for the player's spec).
local function AllSpecs()
    local out = {}
    local count = (C_SpecializationInfo and C_SpecializationInfo.GetNumSpecializationsForClassID)
        or GetNumSpecializationsForClassID
    local classes = ns.Call(GetNumClasses)
    if not (count and GetSpecializationInfoForClassID and type(classes) == "number") then return out end
    for class = 1, math.min(classes, 30) do
        local n = ns.Call(count, class)
        for i = 1, type(n) == "number" and math.min(n, 5) or 0 do
            local spec = ns.Call(GetSpecializationInfoForClassID, class, i)
            if type(spec) == "number" then out[#out + 1] = spec end
        end
    end
    return out
end

-- The bonus spells of the set an item belongs to: with the player's spec, else with the first spec of any
-- class that gives some.
function S.BonusSpells(itemId)
    local spec = CurrentSpec()
    local list = spec and SpellList(spec, itemId)
    if list then return list end
    for _, other in ipairs(AllSpecs()) do
        list = other ~= spec and SpellList(other, itemId)
        if list then return list end
    end
    return nil
end

-- Bonus records from the tooltip lines ({ pieces | nil, text | nil }) and the spells. Lines of an active
-- bonus have no piece count: the one recorded before at that place is kept.
local function Bonuses(lines, spells, old)
    lines, spells = lines or {}, spells or {}
    local paired = #lines == #spells
    local out = {}
    for i, l in ipairs(lines) do
        if #out >= S.MAX_BONUSES then break end
        local p = l[1] or (type(old) == "table" and type(old[i]) == "table" and old[i].p) or nil
        out[#out + 1] = { p = p, tx = l[2], s = paired and spells[i] or nil }
    end
    if not paired then
        for _, s in ipairs(spells) do
            if #out < S.MAX_BONUSES then out[#out + 1] = { s = s } end
        end
    end
    return #out > 0 and out or nil
end

-- Items.lua read an item of the set: `lines` = its tooltip's bonus lines. Records name, bonuses and their
-- spells, once per set and session.
function S.Note(setId, itemId, lines)
    setId = Id(setId)
    if not setId or noted[setId] or not Db() then return false end
    local spells = S.BonusSpells(itemId)
    local rec, changed = Save(setId, S.ClientName(setId))
    if not (lines and #lines > 0) and not spells then return changed end
    noted[setId] = true
    for _, s in ipairs(spells or {}) do
        if ns.Spells then ns.Spells.Record(s) end
    end
    local b = Bonuses(lines, spells, rec.b)
    if not Same(rec.b, b) then
        rec.b = b
        rec.t = ns.time()
        Store.Mark(rec)
        changed = true
    end
    if changed then members = nil end
    return changed
end

-- Every set the loot journal lists: name, item level and (if it gives them) the pieces, which are queued
-- for their item details. Returns the number of sets read.
function S.ScanJournal()
    if not Db() then return 0 end
    local list = ns.Call(C_LootJournal and C_LootJournal.GetItemSets)
    if type(list) ~= "table" then return 0 end
    local n = 0
    for _, e in ipairs(list) do
        e = ns.Plain(e)
        local setId = type(e) == "table" and Id(e.setID)
        if setId then
            local il = ns.Plain(e.itemLevel)
            local pieces = JournalPieces(setId)
            Save(setId, Text(e.name) or S.ClientName(setId), type(il) == "number" and math.floor(il) or nil, pieces)
            for _, id in ipairs(pieces or {}) do
                if ns.Items then ns.Items.Queue(id) end
            end
            n = n + 1
        end
    end
    return n
end

-- ---------------------------------------------------------------- readers

-- The community file's set (merge.py `_lua_sets`: n, il, i = pieces, b = { { p, s } }), nil when community
-- data is off or the file has none.
function S.Community(setId)
    if not (ns.db and ns.db.settings.useCommunity) then return nil end
    local c = WorldCodex_CommunityData
    local rec = type(c) == "table" and type(c.sets) == "table" and c.sets[setId]
    return type(rec) == "table" and rec or nil
end

-- The set id of an item: the client's, else the own record's, else the community's.
function S.ForItem(itemId)
    local d = ns.ItemDetails(itemId)
    if d.setId then return d.setId end
    local it = ns.db.items[itemId]
    if it and Id(it.set) then return it.set end
    local c = Store.CommunityItemDetails(itemId)
    return c and Id(c.set) or nil
end

local function OwnMembers()
    local rev = ns.db.meta.rev
    if not members or membersRev ~= rev then
        members, membersRev = {}, rev
        for id, it in pairs(ns.db.items) do
            local setId = type(it) == "table" and Id(it.set)
            if setId then
                members[setId] = members[setId] or {}
                members[setId][id] = true
            end
        end
    end
    return members
end

-- The known pieces of a set (sorted item ids): own items with that set id, the journal's pieces and the
-- community's.
function S.Pieces(setId)
    local seen = {}
    for id in pairs(OwnMembers()[setId] or {}) do
        seen[id] = true
    end
    local rec = Db() and Db()[setId]
    local c = S.Community(setId)
    for _, list in ipairs({ rec and rec.i, c and c.i }) do
        for _, id in ipairs(type(list) == "table" and list or {}) do
            seen[id] = true
        end
    end
    local out = {}
    for id in pairs(seen) do
        out[#out + 1] = id
    end
    table.sort(out)
    return out
end

-- Every set id known: recorded sets, the community's and the set ids of own items.
function S.AllIds()
    local out = {}
    for setId in pairs(Db() or {}) do
        out[setId] = true
    end
    local c = WorldCodex_CommunityData
    if ns.db.settings.useCommunity and type(c) == "table" and type(c.sets) == "table" then
        for setId in pairs(c.sets) do
            out[setId] = true
        end
    end
    for setId in pairs(OwnMembers()) do
        out[setId] = true
    end
    return out
end

-- The set's name: the client's, else the recorded one in this language, else the community's, else any.
function S.Name(setId)
    local rec = Db() and Db()[setId] or {}
    local c = S.Community(setId) or {}
    return S.ClientName(setId) or (rec.lc == nil and rec.n) or c.n or rec.n
end

-- Everything known about a set: { id, name, il, pieces, bonuses = { { p, text, s } } }. Bonus texts in
-- the client's language: the tooltip's text recorded in this language, else the spell's description.
function S.Info(setId)
    local rec = Db() and Db()[setId] or {}
    local c = S.Community(setId) or {}
    local sameLanguage = rec.lc == nil
    local name = S.Name(setId)
    local bonuses = {}
    local own = type(rec.b) == "table" and rec.b or nil
    for _, b in ipairs(own or (type(c.b) == "table" and c.b) or {}) do
        if type(b) == "table" then
            local text = sameLanguage and own and b.tx or nil
            if not text and b.s and ns.Spells then text = ns.Spells.Info(b.s).desc end
            bonuses[#bonuses + 1] = { p = b.p, s = b.s, text = text }
        end
    end
    return {
        id = setId,
        name = name or ("#" .. setId),
        il = rec.il or c.il,
        pieces = S.Pieces(setId),
        bonuses = bonuses,
    }
end

ns.On("DB_READY", function(db)
    db.sets = type(db.sets) == "table" and db.sets or {}
    -- the journal once per session, settled after login; again when it says it changed
    local scheduled = false
    local function Scan()
        if ns.InCombat() then return ns.After(30, Scan) end
        scheduled = false
        S.ScanJournal()
    end
    local function Later(seconds)
        if scheduled then return end
        scheduled = true
        ns.After(seconds, Scan)
    end
    Later(20)
    ns.RegisterEvent("LOOT_JOURNAL_ITEM_UPDATE", function() Later(2) end)
    -- set pieces read before sets were recorded: read again for their bonuses
    ns.After(16, function()
        for id, it in pairs(db.items) do
            local setId = type(it) == "table" and Id(it.set)
            local rec = setId and db.sets[setId]
            if setId and not (rec and rec.b) and ns.Items then ns.Items.Requeue(id) end
        end
    end)
end)

return S
