local _, ns = ...

-- Reputation: which mob kills and quest turn-ins change the standing with which faction, and by how much.
-- The client reports a change in chat ("Reputation with X increased by 25.", FACTION_STANDING_INCREASED and
-- its bonus variants, or DECREASED) and, where it exists, with FACTION_STANDING_CHANGED(factionID, standing)
-- (the difference to the standing known before). A change belongs to the quest turned in within WINDOW
-- seconds, else to the mob that died within WINDOW seconds before it, when only one kind of mob did.
--   db.sources[key].rg = { [factionId] = { n, v } }: n = changes seen, v = their sum (negative = losses);
--                        shared as snapshot src `rg` (counts, like loot: the baseline subtracts the own upload)
--   db.factions[factionId] = { n = name, lc }: names the client gave (personal; the client names the
--                        factions the player has met, Factions.Name falls back to these)
local F = {}
ns.Factions = F

local L = ns.L
local Store = ns.Store

F.WINDOW = 2
F.SETTLE = 1 -- seconds a change waits for its turn-in or for the other report of the same change
F.MAX = 20 -- factions per source
F.MAX_VALUE = 1e9

local pending = {} -- { t, fid, v, chat }
local resolving = false
local byName -- lower-case name -> faction id
local standing = {} -- faction id -> standing at the last scan or change
local scannedAt

local function Db() return ns.db.factions end

-- ---------------------------------------------------------------- the client's factions

local function FactionData(fid)
    local api = C_Reputation
    local d = api and api.GetFactionDataByID and ns.Call(api.GetFactionDataByID, fid)
    return type(d) == "table" and d or nil
end

-- Name of a faction in the client's language (also stored for factions the client forgets).
local function Remember(fid, name)
    name = ns.Plain(name)
    if type(fid) ~= "number" or type(name) ~= "string" or name == "" then return end
    local rec = Db()[fid]
    local lc = GetLocale and GetLocale() or nil
    if rec and rec.n == name and rec.lc == lc then return end
    Db()[fid] = { n = name, lc = lc }
end

-- Every faction of the reputation list: names (for the chat lines) and standings (for the event).
function F.Scan()
    byName = {}
    scannedAt = GetTime()
    local api = C_Reputation
    if not (api and api.GetNumFactions and api.GetFactionDataByIndex) then return end
    for i = 1, tonumber(ns.Call(api.GetNumFactions)) or 0 do
        local d = ns.Call(api.GetFactionDataByIndex, i)
        if type(d) == "table" then
            local fid, name = ns.Plain(d.factionID), ns.Plain(d.name)
            local header = ns.Plain(d.isHeader) and not ns.Plain(d.isHeaderWithRep)
            if type(fid) == "number" and fid > 0 and not header then
                if type(name) == "string" then
                    byName[name:lower()] = fid
                    Remember(fid, name)
                end
                local cur = ns.Plain(d.currentStanding)
                if type(cur) == "number" then standing[fid] = cur end
            end
        end
    end
end

-- Faction id for a name from the chat line; the list is read again (at most every 10 s) when unknown.
function F.IdByName(name)
    if type(name) ~= "string" then return nil end
    local key = name:lower()
    if not byName or (not byName[key] and (not scannedAt or GetTime() - scannedAt > 10)) then F.Scan() end
    if byName[key] then return byName[key] end
    for fid, rec in pairs(Db()) do
        if type(rec) == "table" and type(rec.n) == "string" and rec.n:lower() == key then return fid end
    end
    return nil
end

function F.Name(fid)
    local d = FactionData(fid)
    local name = d and ns.Plain(d.name)
    if type(name) == "string" and name ~= "" then
        Remember(fid, name)
        return name
    end
    local rec = Db()[fid]
    if type(rec) == "table" and rec.n then return rec.n end
    return string.format(L["Faction %d"], fid)
end

-- The player's standing: label ("Friendly"), current value within it and its size; nil when unknown.
function F.Standing(fid)
    local d = FactionData(fid)
    if not d then return nil end
    local reaction = ns.Plain(d.reaction)
    local label = type(reaction) == "number" and _G["FACTION_STANDING_LABEL" .. reaction] or nil
    local cur, lo, hi =
        ns.Plain(d.currentStanding), ns.Plain(d.currentReactionThreshold), ns.Plain(d.nextReactionThreshold)
    if type(cur) ~= "number" then return label and { label = label } or nil end
    local out = { label = label, standing = cur }
    if type(lo) == "number" and type(hi) == "number" and hi > lo then
        out.value, out.max = cur - lo, hi - lo
    end
    return out
end

function F.Description(fid)
    local d = FactionData(fid)
    local text = d and ns.Plain(d.description)
    return type(text) == "string" and text ~= "" and text or nil
end

-- ---------------------------------------------------------------- collecting

-- A pattern from one of the client's format strings: %s and %d (also positional ones) become captures,
-- bonus percentages (%.1f) any number.
local function Pattern(fmt)
    local p = fmt:gsub("%%%d*%$?%.?%d*f", "\002"):gsub("%%%d*%$?[sd]", "\001")
    p = p:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    p = p:gsub("\001", "(.-)"):gsub("\002", "[%%d%%.,]+")
    return "^" .. p .. "$"
end
F.Pattern = Pattern

local FORMATS = {
    { "FACTION_STANDING_INCREASED", "Reputation with %s increased by %d.", 1 },
    { "FACTION_STANDING_INCREASED_ACH_BONUS", "Reputation with %s increased by %d. (+%.1f bonus)", 1 },
    { "FACTION_STANDING_INCREASED_BONUS", "Reputation with %s increased by %d. (+%.1f Refer-A-Friend bonus)", 1 },
    {
        "FACTION_STANDING_INCREASED_DOUBLE_BONUS",
        "Reputation with %s increased by %d. (+%.1f Refer-A-Friend bonus) (+%.1f bonus)",
        1,
    },
    { "FACTION_STANDING_DECREASED", "Reputation with %s decreased by %d.", -1 },
}
local patterns

local function Patterns()
    if patterns then return patterns end
    patterns = {}
    for _, f in ipairs(FORMATS) do
        local fmt = _G[f[1]]
        if type(fmt) ~= "string" or fmt == "" then fmt = f[2] end
        patterns[#patterns + 1] = { p = Pattern(fmt), sign = f[3] }
    end
    -- the longer (bonus) lines first: the plain pattern would match them with the bonus in the name
    table.sort(patterns, function(a, b) return #a.p > #b.p end)
    return patterns
end

-- Faction name and signed amount of a reputation chat line, or nil.
function F.ParseLine(text)
    if type(text) ~= "string" then return nil end
    for _, e in ipairs(Patterns()) do
        local a, b = text:match(e.p)
        if a and b then
            local name, amount = a, tonumber(b)
            if not amount then
                name, amount = b, tonumber(a)
            end
            if amount then return name, amount * e.sign end
        end
    end
    return nil
end

local Resolve

local function Note(fid, v, chat)
    if type(fid) ~= "number" or fid <= 0 or type(v) ~= "number" or v == 0 then return end
    pending[#pending + 1] = { t = GetTime(), fid = fid, v = v, chat = chat }
    if not resolving then
        resolving = true
        ns.After(F.SETTLE, Resolve)
    end
end

function F.OnChat(text)
    local name, amount = F.ParseLine(ns.Plain(text))
    if not name then return end
    Note(F.IdByName(name), amount, true)
end

function F.OnStandingChanged(fid, updated)
    fid, updated = ns.Plain(fid), ns.Plain(updated)
    if type(fid) ~= "number" or type(updated) ~= "number" then return end
    local before = standing[fid]
    standing[fid] = updated
    if before and updated ~= before then Note(fid, updated - before, false) end
end

-- The source a change at moment t belongs to: the quest just turned in, else the only kind of mob that
-- died shortly before.
local function SourceAt(t)
    local key, at
    if ns.Quests then
        key, at = ns.Quests.LastTurnIn()
    end
    if key and math.abs(at - t) <= F.WINDOW then return key end
    return ns.Collector.OnlyKillBetween(t - F.WINDOW, t + 0.5)
end

-- Adds one change of v with faction fid to an own source.
function F.Add(key, fid, v)
    local rec = key ~= nil and ns.db.sources[key]
    if not rec then return false end
    local rg = rec.rg or {}
    if not rg[fid] then
        local c = 0
        for _ in pairs(rg) do
            c = c + 1
        end
        if c >= F.MAX then return false end
    end
    Store.Keep(rec)
    local e = rg[fid] or { 0, 0 }
    e[1] = math.min(e[1] + 1, 1e7)
    e[2] = math.max(-F.MAX_VALUE, math.min(F.MAX_VALUE, e[2] + v))
    rg[fid] = e
    rec.rg = rg
    Store.Mark(rec)
    F.dirty = true
    return true
end

-- Changes reported twice (chat line and event) count once: the chat line's amount when there is one.
Resolve = function()
    resolving = false
    local now, waiting, ready = GetTime(), {}, {}
    for _, e in ipairs(pending) do
        if now - e.t < F.SETTLE - 0.05 then
            waiting[#waiting + 1] = e
        else
            ready[#ready + 1] = e
        end
    end
    pending = waiting
    local chatFor = {}
    for _, e in ipairs(ready) do
        if e.chat then chatFor[e.fid] = true end
    end
    local added = false
    for _, e in ipairs(ready) do
        if e.chat or not chatFor[e.fid] then added = F.Add(SourceAt(e.t), e.fid, e.v) or added end
    end
    if added then ns.Fire("DATA_CHANGED", "reputation") end
    if pending[1] then
        resolving = true
        ns.After(F.SETTLE, Resolve)
    end
end

-- ---------------------------------------------------------------- readers

local function Valid(e) return type(e) == "table" and type(e[1]) == "number" and e[1] > 0 and type(e[2]) == "number" end

-- Reputation changes of a source over all layers: { [factionId] = { n, v } }. The community layer
-- without the player's own upload (DB.baseline), like drop counts.
function F.ForSource(key)
    local out = {}
    local function add(rg, minus)
        for fid, e in pairs(type(rg) == "table" and rg or {}) do
            if type(fid) == "number" and Valid(e) then
                local n, v = e[1], e[2]
                local m = minus and minus[fid]
                if Valid(m) then
                    n, v = n - m[1], v - m[2]
                end
                if n > 0 then
                    local o = out[fid] or { 0, 0 }
                    o[1], o[2] = o[1] + n, o[2] + v
                    out[fid] = o
                end
            end
        end
    end
    local rec = ns.db.sources[key]
    if rec then add(rec.rg) end
    Store.EachShared(key, function(layer, s)
        local base = layer == "community" and ns.db.baseline.src[key]
        add(s.rg, base and base.rg)
    end)
    return out
end

-- Community faction index (merge.py rx[factionId] = Codec list of source keys), nil in older files.
local function CommunityIndex()
    local c = ns.db.settings.useCommunity and Store.Community() or nil
    return c and type(c.rx) == "table" and c.rx or nil
end

local index, indexRev, indexGen

-- factionId -> { [sourceKey] = true } of the own and guild layers (the community index is read per faction).
local function Index()
    local gen = Store.gen
    if index and indexRev == ns.db.meta.rev and indexGen == gen and not F.dirty then return index end
    index, indexRev, indexGen, F.dirty = {}, ns.db.meta.rev, gen, false
    local function add(key, rg)
        for fid in pairs(type(rg) == "table" and rg or {}) do
            if type(fid) == "number" then
                index[fid] = index[fid] or {}
                index[fid][key] = true
            end
        end
    end
    for key, rec in pairs(ns.db.sources) do
        add(key, rec.rg)
    end
    Store.SharedTables(function(layer, src)
        if layer == "community" then return end
        for key, s in pairs(src) do
            if type(s) == "table" then add(key, s.rg) end
        end
    end)
    return index
end
ns.On("DATA_CHANGED", function() F.dirty = true end)
ns.On("SETTINGS_CHANGED", function() F.dirty = true end)

-- Sources that change the standing with a faction: { [key] = true }.
function F.Sources(fid)
    local rx = CommunityIndex()
    return Store.WithPackedKeys(Index()[fid], rx and rx[fid])
end

-- Every faction with recorded changes or a known name: { [factionId] = true }.
function F.AllIds()
    local ids = {}
    for fid in pairs(Index()) do
        ids[fid] = true
    end
    for fid in pairs(CommunityIndex() or {}) do
        ids[fid] = true
    end
    for fid in pairs(Db()) do
        ids[fid] = true
    end
    return ids
end

ns.On("DB_READY", function(db)
    db.factions = type(db.factions) == "table" and db.factions or {}
    ns.RegisterEvent("CHAT_MSG_COMBAT_FACTION_CHANGE", F.OnChat)
    ns.RegisterEvent("FACTION_STANDING_CHANGED", F.OnStandingChanged)
    ns.RegisterEvent("UPDATE_FACTION", function()
        if not scannedAt or GetTime() - scannedAt > 2 then F.Scan() end
    end)
    ns.RegisterEvent("PLAYER_ENTERING_WORLD", F.Scan)
end)

return F
