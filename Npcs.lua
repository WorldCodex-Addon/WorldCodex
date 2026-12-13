local _, ns = ...

-- Where NPCs stand, and what they are.
--   Interactions (talking, merchant, quests, trainer, flight master, bank) record the location: the
--   player stands next to the NPC, and addons cannot read other units' positions, so the player's
--   position is used.
--   Sightings (mouseover, target, nameplates; out of combat and within ~28 yards, CheckInteractDistance)
--   only add name, level, classification and reaction, never a location: 28 yards is too far for the
--   player's position to stand for the NPC's. Records without an interaction role therefore have no
--   location, and such records from other players (made by older versions) are not shown on maps.
--   Creature facts: type and family (attackable mobs the player sees, Collector.ObserveUnit), abilities
--   (spells hostile mobs cast), quest objectives their deaths advanced (Web.lua links them) and, for rare
--   mobs, when and in which zones they were last seen (any sighting, at most one per RARE_INTERVAL).
-- db.npcs[npcId | "go:<objectId>"] = { nm, t, sp = { [map] = { [cell] = n } }, lv = { min, max }, cl,
--                                      r = "hostile" | "neutral" | "friendly", f = { [role] = true },
--                                      ct, cf, ab = { [spellId] = casts }, ko = { [questId] = { [objective] = n } },
--                                      ls = unix time last seen (rares), rz = { [map] = sightings } (rares) }
local Np = {}
ns.Npcs = Np

local Store = ns.Store

Np.MAX_CELLS = 24 -- per NPC over all maps; roaming NPCs keep their first cells
Np.INTERVAL = 120 -- seconds before the same NPC in the same cell counts again
Np.RANGE = 4 -- CheckInteractDistance index 4: follow distance, about 28 yards
Np.ROLES = { gossip = true, vendor = true, quest = true, trainer = true, taxi = true, banker = true }
Np.CLASSIFICATIONS = { elite = true, rare = true, rareelite = true, worldboss = true }
Np.RARE = { rare = true, rareelite = true, worldboss = true }
Np.RARE_INTERVAL = 600 -- seconds before a rare seen again counts as a new sighting
Np.MAX_ABILITIES = 40 -- spells per mob
Np.MAX_QUESTS = 20 -- quests per mob whose kill objectives it advanced
Np.MAX_RARE_ZONES = 8
local MAX_COUNT = 1e7

local recent = {} -- [key] = { map, cell, t }

local function Db() return ns.db.npcs end

-- Unit API call: nil when it fails or the value is secret (combat, instances).
local function Safe(fn, ...)
    if not fn then return nil end
    local ok, a, b = pcall(fn, ...)
    if ok then return ns.Plain(a), ns.Plain(b) end
    return nil
end

-- npc id for creatures; "go:<id>" for objects, only when interacting (quest boards, books)
local function KeyFor(unit, exact)
    local guid = Safe(UnitGUID, unit)
    local gt = ns.GuidType(guid)
    if gt == "Creature" then return ns.GuidId(guid) end
    if exact and gt == "GameObject" then
        local id = ns.GuidId(guid)
        return id and ("go:" .. id) or nil
    end
    return nil
end

local function Reaction(unit)
    local r = Safe(UnitReaction, unit, "player")
    if not r then return nil end
    if r <= 3 then return "hostile" end
    if r == 4 then return "neutral" end
    return "friendly"
end

-- Sightings are kept to NPCs the player came close to (keeps the table small).
local function Near(unit)
    if not CheckInteractDistance then return false end
    return Safe(CheckInteractDistance, unit, Np.RANGE) and true or false
end

local function CellCount(sp)
    local n = 0
    for _, cells in pairs(sp) do
        for _ in pairs(cells) do
            n = n + 1
        end
    end
    return n
end

-- What the share string carries about an NPC (locations aside), to tell whether a record changed.
local function Facts(rec, role)
    local lv = rec.lv or {}
    return table.concat({
        tostring(rec.nm),
        tostring(lv[1]),
        tostring(lv[2]),
        tostring(rec.cl),
        tostring(rec.r),
        tostring(role and rec.f and rec.f[role]),
    }, "|")
end

-- ---------------------------------------------------------------- creature facts

local function Ensure(key)
    local rec = Db()[key]
    if not rec then
        rec = { sp = {} }
        Db()[key] = rec
    end
    return rec
end

-- One more for t[key]; a new key only while t has fewer than `limit` keys. False when not counted.
local function Bump(t, key, limit, by)
    local n = t[key]
    if n == nil then
        local c = 0
        for _ in pairs(t) do
            c = c + 1
        end
        if c >= limit then return false end
    end
    t[key] = math.min((n or 0) + (by or 1), MAX_COUNT)
    return true
end

-- id (second result) of UnitCreatureType / UnitCreatureFamily: the same in every client language
local function UnitTypeId(fn, unit)
    local _, id = Safe(fn, unit)
    return type(id) == "number" and id > 0 and id or nil
end

-- Creature type and family of an attackable mob (Collector.ObserveUnit), once per mob.
function Np.NoteCreature(unit, npcId)
    if type(npcId) ~= "number" or not ns.db then return end
    local rec = Db()[npcId]
    if rec and rec.ct then return end
    local ct = UnitTypeId(UnitCreatureType, unit)
    if not ct then return end
    rec = Ensure(npcId)
    rec.ct, rec.cf = ct, UnitTypeId(UnitCreatureFamily, unit)
    Store.Mark(rec)
end

-- A cast is reported once for every unit token that shows the caster (target, nameplate, ...).
local casts, castCount = {}, 0

-- Whether the client hides this unit's casts right now (C_Secrets; the event's spell id and cast GUID are
-- flagged SecretWhenUnitSpellCastRestricted on this client). nil when the client cannot say.
local function CastsHidden(unit)
    local f = C_Secrets and C_Secrets.ShouldUnitSpellCastingBeSecret
    if not f then return nil end
    local ok, hidden = pcall(f, unit)
    return ok and ns.Plain(hidden) == true
end

-- UNIT_SPELLCAST_SUCCEEDED(unit, castGUID, spellID) of a hostile mob: one of its abilities. Each step is
-- counted ("mob casts: ...", /worldcodex diag perf, saved as diagCounts; hidden values in secretLog), so a
-- session in game shows where casts are lost: not confirmed in game yet, and none was recorded so far.
function Np.OnCast(unit, castGUID, spellId)
    unit = ns.Plain(unit, "mob cast: unit")
    if unit == "player" or type(unit) ~= "string" or not ns.db then return end
    local guid = ns.Call(UnitGUID, unit)
    if ns.GuidType(guid) ~= "Creature" then return end
    ns.Count("mob casts: seen")
    if CastsHidden(unit) then ns.Count("mob casts: hidden by the client") end
    spellId = ns.Plain(spellId, "mob cast: spell id")
    if type(spellId) ~= "number" or spellId <= 0 then return ns.Count("mob casts: no spell id") end
    castGUID = ns.Plain(castGUID, "mob cast: cast guid")
    if type(castGUID) == "string" then
        if casts[castGUID] then return end
        castCount = castCount + 1
        if castCount > 200 then
            casts, castCount = {}, 1
        end
        casts[castGUID] = true
    end
    -- totems and guardians of players are creatures too
    if ns.Call(UnitPlayerControlled, unit) then return ns.Count("mob casts: player controlled") end
    if UnitCanAttack and not ns.Call(UnitCanAttack, "player", unit) then return ns.Count("mob casts: not hostile") end
    local npcId = ns.GuidId(guid)
    if not npcId then return end
    local rec = Ensure(npcId)
    rec.ab = rec.ab or {}
    local new = rec.ab[spellId] == nil
    if not Bump(rec.ab, spellId, Np.MAX_ABILITIES) then return end
    ns.Count("mob casts: recorded")
    if new and ns.Spells then ns.Spells.Record(spellId) end
    Store.Mark(rec)
end

-- The death of this mob advanced objective `index` of the quest (Web.lua links them).
function Np.NoteObjectiveKill(npcId, questId, index, by)
    if type(npcId) ~= "number" or type(questId) ~= "number" or type(index) ~= "number" or not ns.db then return end
    local rec = Ensure(npcId)
    rec.ko = rec.ko or {}
    local per = rec.ko[questId]
    if not per then
        if not Bump(rec.ko, questId, Np.MAX_QUESTS, 0) then return end
        per = {}
        rec.ko[questId] = per
    end
    if Bump(per, index, 10, by) then Store.Mark(rec) end
end

local rareSeen = {} -- npc id -> GetTime() of the last counted sighting

-- A rare mob in sight (any distance, also in combat): when and in which zone it was seen.
local function NoteRare(unit, key)
    if type(key) ~= "number" then return end
    local cls = Safe(UnitClassification, unit)
    if not Np.RARE[cls] or Safe(UnitIsDead, unit) then return end
    local now = GetTime()
    if rareSeen[key] and now - rareSeen[key] < Np.RARE_INTERVAL then return end
    rareSeen[key] = now
    local rec = Ensure(key)
    rec.cl = cls
    local live = Safe(UnitName, unit)
    if live then
        rec.nm = live
        Store.Localized(rec)
    end
    rec.ls = ns.time()
    local map = ns.PlayerLocation() or (ns.InstanceZone and ns.InstanceZone())
    if map then
        rec.rz = rec.rz or {}
        Bump(rec.rz, map, Np.MAX_RARE_ZONES)
    end
    Store.Mark(rec)
end

-- Website data of older versions (db.web.m: type, family, abilities; db.web.q[..].km: objective kills)
-- moves into the NPC records once.
local function MigrateMob(npc, r)
    local rec = Ensure(npc)
    rec.ct, rec.cf = rec.ct or r.ct, rec.cf or r.cf
    rec.ab = rec.ab or {}
    for spell, n in pairs(type(r.ab) == "table" and r.ab or {}) do
        local have = rec.ab[spell] or 0
        if type(n) == "number" and have < n then Bump(rec.ab, spell, Np.MAX_ABILITIES, n - have) end
    end
    if not next(rec.ab) then rec.ab = nil end
    Store.Mark(rec)
end

local function MigrateKills(questId, km)
    for index, per in pairs(km) do
        for npc, n in pairs(type(per) == "table" and per or {}) do
            if type(n) == "number" and n > 0 then Np.NoteObjectiveKill(npc, questId, index, n) end
        end
    end
end

local function MigrateWebData(db)
    local web = type(db.web) == "table" and db.web or nil
    if not web then return end
    for npc, r in pairs(type(web.m) == "table" and web.m or {}) do
        if type(npc) == "number" and type(r) == "table" then MigrateMob(npc, r) end
    end
    web.m = nil
    for questId, q in pairs(type(web.q) == "table" and web.q or {}) do
        if type(q) == "table" and type(q.km) == "table" then
            MigrateKills(questId, q.km)
            q.km = nil
            if not (q.tx or q.ob or q.xp) then web.q[questId] = nil end
        end
    end
end

-- Names of creature types and families (the client's own, in its language).
function Np.TypeName(ct)
    local info = ct
        and C_CreatureInfo
        and C_CreatureInfo.GetCreatureTypeInfo
        and ns.Call(C_CreatureInfo.GetCreatureTypeInfo, ct)
    return type(info) == "table" and ns.Plain(info.name) or nil
end

function Np.FamilyName(cf)
    local info = cf
        and C_CreatureInfo
        and C_CreatureInfo.GetCreatureFamilyInfo
        and ns.Call(C_CreatureInfo.GetCreatureFamilyInfo, cf)
    return type(info) == "table" and ns.Plain(info.name) or nil
end

-- Records the unit (an interaction when `role` is given; only interactions store a location).
-- Returns true when something was stored.
function Np.Record(unit, role)
    local exact = role ~= nil
    local key = KeyFor(unit, exact)
    if not key then return false end
    if not exact then
        NoteRare(unit, key)
        if ns.InCombat() or Safe(UnitIsPlayer, unit) or Safe(UnitPlayerControlled, unit) then return false end
        if Safe(UnitIsDead, unit) or not Near(unit) then return false end
    end
    local map, x, y = ns.PlayerLocation()
    local rec = Db()[key]
    if not rec then
        rec = { sp = {} }
        Db()[key] = rec
    end
    local before = Facts(rec, role)
    local live = Safe(UnitName, unit)
    rec.nm = live or rec.nm
    -- a name in this client's language (Store.Localized): news for the next share string
    local relocalized = live and Store.Localized(rec)
    rec.t = ns.time()
    if type(key) == "number" then
        local lvl = Safe(UnitLevel, unit)
        if lvl and lvl > 0 then
            rec.lv = rec.lv or { lvl, lvl }
            rec.lv[1], rec.lv[2] = math.min(rec.lv[1], lvl), math.max(rec.lv[2], lvl)
        end
        local cls = Safe(UnitClassification, unit)
        rec.cl = Np.CLASSIFICATIONS[cls] and cls or rec.cl
        rec.r = Reaction(unit) or rec.r
    end
    if role and Np.ROLES[role] then
        rec.f = rec.f or {}
        rec.f[role] = true
    end
    -- a sighting that changes nothing is no news for the next share string
    if relocalized or Facts(rec, role) ~= before then Store.Mark(rec) end
    if exact and map and x then
        local cell = Store.CellKey(x, y)
        local last = recent[key]
        local now = GetTime()
        if not (last and last.map == map and last.cell == cell and now - last.t < Np.INTERVAL) then
            recent[key] = { map = map, cell = cell, t = now }
            local m = rec.sp[map] or {}
            if m[cell] or CellCount(rec.sp) < Np.MAX_CELLS then
                m[cell] = (m[cell] or 0) + 1
                rec.sp[map] = m
                Store.Mark(rec)
            end
        end
    end
    return true
end

-- ---------------------------------------------------------------- layers and readers

function Np.Layers()
    local out = { { layer = "me", t = Db() } }
    if ns.db.settings.useGuild then
        for _, peer in pairs(ns.db.peers) do
            if type(peer.np) == "table" and not Store.IsContributor(peer.uid) then
                out[#out + 1] = { layer = "guild", t = peer.np, lc = peer.lc }
            end
        end
    end
    local c = Store.Community()
    if c and ns.db.settings.useCommunity and type(c.npcs) == "table" then
        out[#out + 1] = { layer = "community", t = c.npcs }
    end
    return out
end

-- Counts of one field over the layers, { [key] = n } (nested one level for ko). The community file
-- holds the player's own upload: when the player is a contributor, only what it has beyond the own counts
-- is added (NPC records have no baseline, so this is the closest estimate that never counts twice).
-- Adds the counts of t to out (t one level deeper with `nested`), less what `minus` has under the same keys.
local function AddCounts(out, t, minus, nested)
    for k, v in pairs(t) do
        local m = type(minus) == "table" and minus[k] or nil
        if nested then
            if type(v) == "table" then
                local sub = out[k] or {}
                AddCounts(sub, v, m, false)
                out[k] = next(sub) and sub or nil
            end
        elseif type(v) == "number" then
            local n = v - (type(m) == "number" and m or 0)
            if n > 0 then out[k] = (out[k] or 0) + n end
        end
    end
end

local function LayeredCounts(key, field, nested)
    local out, own = {}, nil
    local contributor = Store.IsContributor(ns.db.meta.uid)
    for _, l in ipairs(Np.Layers()) do
        local rec = l.t[key]
        local t = type(rec) == "table" and rec[field]
        if type(t) == "table" then
            if l.layer == "me" then own = t end
            AddCounts(out, t, l.layer == "community" and contributor and own or nil, nested)
        end
    end
    return out
end
Np.LayeredCounts = LayeredCounts

-- The creature's classification ("elite", "rare", ...) from the first layer that knows it (cheaper than
-- Np.Info, which also adds up the count fields).
function Np.Classification(key)
    for _, l in ipairs(Np.Layers()) do
        local rec = l.t[key]
        if type(rec) == "table" and type(rec.cl) == "string" then return rec.cl end
    end
    return nil
end

-- All layers combined: { nm, lv, cl, r, f, ct, cf, ls, ab = { [spellId] = casts },
-- ko = { [questId] = { [objective] = kills } }, rz = { [map] = sightings } } (locations come through
-- Store.Spawns). ls = the latest sighting of any layer, own = the player's own.
function Np.Info(key)
    local info
    for _, l in ipairs(Np.Layers()) do
        local rec = l.t[key]
        if type(rec) == "table" then
            info = info or { f = {} }
            info.nm = info.nm or rec.nm
            if type(rec.lv) == "table" and rec.lv[1] then
                info.lv = info.lv and { math.min(info.lv[1], rec.lv[1]), math.max(info.lv[2], rec.lv[2]) }
                    or { rec.lv[1], rec.lv[2] }
            end
            info.cl = info.cl or rec.cl
            info.r = info.r or rec.r
            info.ct = info.ct or (type(rec.ct) == "number" and rec.ct or nil)
            info.cf = info.cf or (type(rec.cf) == "number" and rec.cf or nil)
            if type(rec.ls) == "number" then
                info.ls = math.max(info.ls or 0, rec.ls)
                if l.layer == "me" then info.ownSeen = rec.ls end
            end
            for role in pairs(type(rec.f) == "table" and rec.f or {}) do
                info.f[role] = true
            end
        end
    end
    if info then
        info.ab = LayeredCounts(key, "ab")
        info.ko = LayeredCounts(key, "ko", true)
        info.rz = LayeredCounts(key, "rz")
    end
    return info
end

-- Name in the player's language: own record, community name for this locale, a guild peer with the
-- same locale, then any shared name.
function Np.Name(key)
    local own = Db()[key]
    -- an own name saved in another client language (own.lc) comes after the names in this one
    if own and own.nm and own.lc == nil then return own.nm end
    local locale = GetLocale and GetLocale()
    local c = ns.db.settings.useCommunity and Store.Community() or nil
    local names = c and type(c.names) == "table" and c.names[locale]
    if names and names[key] then return names[key] end
    local any
    for _, l in ipairs(Np.Layers()) do
        local rec = l.t[key]
        if type(rec) == "table" and rec.nm then
            local lc = rec.lc or l.lc
            if lc == locale then return rec.nm end
            any = any or rec.nm
        end
    end
    return any
end

function Np.AllIds()
    local ids = {}
    for _, l in ipairs(Np.Layers()) do
        for key in pairs(l.t) do
            ids[key] = true
        end
    end
    return ids
end

-- Locations come from interactions, so only records with a role count.
local function HasRole(rec) return type(rec.f) == "table" and next(rec.f) ~= nil end
Np.HasRole = HasRole

-- Locations for maps and pages: NPC interaction spots of every layer; vendors' merchant locations
-- only when there are none (they were recorded at the same moment).
Store.AddSpawnProvider(function(key, add)
    if not ns.db.npcs then return end
    local found = false
    for _, l in ipairs(Np.Layers()) do
        local rec = l.t[key]
        if type(rec) == "table" and type(rec.sp) == "table" and next(rec.sp) and HasRole(rec) then
            add(rec.sp)
            found = true
        end
    end
    if not found and ns.Vendors and type(key) == "number" then
        for _, l in ipairs(ns.Vendors.Layers()) do
            local v = l.t[key]
            if type(v) == "table" and type(v.sp) == "table" then add(v.sp) end
        end
    end
end)

ns.On("DB_READY", function(db)
    db.npcs = type(db.npcs) == "table" and db.npcs or {}
    MigrateWebData(db)
    ns.RegisterEvent("UNIT_SPELLCAST_SUCCEEDED", Np.OnCast)
    -- Older versions stored sighting locations as well; records without an interaction had only
    -- those, so their locations are dropped once.
    if not db.meta.npcInteractOnly then
        for _, rec in pairs(db.npcs) do
            if type(rec) == "table" and not HasRole(rec) then rec.sp = {} end
        end
        db.meta.npcInteractOnly = true
    end
    local function Interaction(role)
        return function() Np.Record("npc", role) end
    end
    ns.RegisterEvent("GOSSIP_SHOW", Interaction("gossip"))
    ns.RegisterEvent("MERCHANT_SHOW", Interaction("vendor"))
    ns.RegisterEvent("QUEST_GREETING", Interaction("quest"))
    ns.RegisterEvent("QUEST_DETAIL", Interaction("quest"))
    ns.RegisterEvent("QUEST_PROGRESS", Interaction("quest"))
    ns.RegisterEvent("QUEST_COMPLETE", Interaction("quest"))
    ns.RegisterEvent("TRAINER_SHOW", Interaction("trainer"))
    ns.RegisterEvent("TAXIMAP_OPENED", Interaction("taxi"))
    ns.RegisterEvent("BANKFRAME_OPENED", Interaction("banker"))
    ns.RegisterEvent("UPDATE_MOUSEOVER_UNIT", function() Np.Record("mouseover") end)
    ns.RegisterEvent("PLAYER_TARGET_CHANGED", function() Np.Record("target") end)
    ns.RegisterEvent("NAME_PLATE_UNIT_ADDED", function(unit)
        if unit then Np.Record(unit) end
    end)
end)

return Np
