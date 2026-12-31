local ADDON, ns = ...

local Store = {}
ns.Store = Store

local L = ns.L
local SCHEMA = 3
local DB
local CopyHist

Store.DEFAULTS = {
    tooltip = true,
    tooltipSources = 3,
    tooltipUnit = true,
    tooltipBars = true,
    tooltipObject = true,
    tooltipObjectHook = false,
    tooltipPageHint = true,
    altClickPage = false,
    autoScanAH = true,
    priceAddon = "auto", -- auction prices of other addons: "auto", "own" or one addon (AH/Addons.lua)
    sync = true,
    useGuild = true,
    useCommunity = true,
    streakAlerts = true,
    countGroupKills = true,
    useCombatLog = false,
    tracker = true,
    arrow = true,
    minimap = true,
    minimapAngle = 220,
    mapIcons = true, -- WorldCodex icons on the world map (UI/MapPins.lua; also in its map button's menu)
    mapButton = true, -- the WorldCodex button at the top left of the world map
    kpiAnnounce = true, -- achievements, Codex levels and weekly challenges in chat (Progress.lua)
    uploadReminder = true, -- chat reminder to upload once 100 drops are not in the community data, invitation at login for players who never uploaded (Progress.lua)
    updateNotice = true, -- tell guild/group your addon version, say when someone has a newer one (Sync.lua)
    tooltipLuck = true, -- drops so far against everyone else's chance (Luck.lua)
    tooltipUses = true, -- what an item is good for (Uses.lua)
    tooltipKnown = true, -- known sources nobody recorded a drop from (Known.lua) in item tooltips
    selfFound = "auto", -- Self-Found view: "auto", "on" or "off" (Util/Ruleset.lua)
    debug = false,
}

local function Tbl(t) return type(t) == "table" and t or {} end

local MAX_SEALS = 32 -- seals listed in meta.sealedAt (Store.Seal)

-- Realm of the prices: GetNormalizedRealmName can be "" early in loading (and was on WoW Forever);
-- an empty name made the website drop every uploaded price. WoW Forever has no realms (one server for
-- everybody) and its saved files had no realm at all, so a client without a realm name is FOREVER_REALM:
-- every Forever player shares one market per faction.
Store.FOREVER_REALM = "Forever"

-- Hardcore characters have their own auction house: their realm text ends with this (merge.py keeps such
-- markets apart from the others by it; realm names themselves have no "-", RealmName).
local HARDCORE_SUFFIX = "-Hardcore"

local function RealmName()
    local r = GetNormalizedRealmName and ns.Call(GetNormalizedRealmName)
    if (type(r) ~= "string" or r == "") and GetRealmName then r = ns.Call(GetRealmName) end
    r = type(r) == "string" and r:gsub("[%s%-|]", "") or ""
    if r == "" then r = Store.FOREVER_REALM end
    return ns.Hardcore() and r .. HARDCORE_SUFFIX or r
end

local function NewUid()
    local a = math.random(0, 0x7fffffff)
    local b = (math.floor((ns.time() or 0) + (GetTime() or 0) * 1000)) % 0x7fffffff
    return string.format("%08x%08x", a, b)
end

-- An item record. `src` (the sources it dropped from) exists only once it dropped (Store.ItemSources):
-- most records are items seen at the auction house, and an empty table each cost thousands of tables.
local function EnsureItem(itemId)
    local it = DB.items[itemId]
    if not it then
        it = {}
        DB.items[itemId] = it
    end
    return it
end

local pendingInfo = {}

-- Item facts kept for export and the website (the client only knows items it has cached):
-- n name (client language), ql quality, v vendor sell price, il item level, rq required level,
-- cl / sc class and subclass ids, eq equip slot token, ic icon, sk stack size, bd bind type.
local ITEM_FACTS = { "n", "ql", "v", "il", "rq", "cl", "sc", "bd", "eq", "ic", "sk" }

-- An item's name was just written in the client's language. A record named in another language
-- (rec.lc, see Store.Localized) also had its effect texts read in that language: they are dropped and
-- read again (Items.lua). Returns true when the record had another language.
local function ItemNamed(it, itemId)
    if not Store.Localized(it) then return false end
    if it.fx ~= nil or it.dv ~= nil then
        it.fx, it.dv = nil, nil
        local items = ns.Items
        if items and items.Queue then pcall(items.Queue, itemId) end
    end
    return true
end

function Store.RefreshItemInfo(itemId)
    local it = EnsureItem(itemId)
    local d = ns.ItemDetails(itemId)
    if d.name then
        local old = {}
        for _, f in ipairs(ITEM_FACTS) do
            old[f] = it[f]
        end
        it.n = d.name
        local relocalized = ItemNamed(it, itemId)
        it.ql = d.quality
        if d.sellPrice and d.sellPrice > 0 then it.v = d.sellPrice end
        it.il = (d.ilvl and d.ilvl > 0) and d.ilvl or nil
        it.rq = (d.minLevel and d.minLevel > 0) and d.minLevel or nil
        it.cl, it.sc, it.bd = d.classId, d.subclassId, d.bind
        it.eq = d.equipLoc
        it.ic = d.texture
        it.sk = (d.stack and d.stack > 1) and d.stack or nil
        pendingInfo[itemId] = nil
        for _, f in ipairs(ITEM_FACTS) do
            if relocalized or old[f] ~= it[f] then
                Store.Mark(it)
                break
            end
        end
        return true
    end
    pendingInfo[itemId] = true
    return false
end

function Store.Item(itemId)
    local it = EnsureItem(itemId)
    if not it.n then Store.RefreshItemInfo(itemId) end
    return it
end

-- The set of sources an item dropped from ({ [source key] = true }), created on first use.
function Store.ItemSources(itemId)
    local it = Store.Item(itemId)
    it.src = Tbl(it.src)
    return it.src
end

local function Instant(itemId)
    local f = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if not f then return nil end
    local ok, _, _, _, equipLoc, icon, classId, subclassId = pcall(f, itemId)
    if not ok then return nil end
    return ns.Plain(equipLoc), ns.Plain(icon), ns.Plain(classId), ns.Plain(subclassId)
end

-- An item the auction house showed (full scan, browse results, item searches): its facts are recorded
-- for the item pages, the export and the website, also for items that never dropped for the player.
-- hint = { n, ql, ic } as the auction house names the item, or nil. With a hint, an item the client has
-- not cached gets no load request (a full scan lists thousands): it is recorded from the hint (plus what
-- GetItemInfoInstant knows without the cache) when the hint has a name, and completed whenever the
-- client loads it (GET_ITEM_INFO_RECEIVED). Returns true when the record changed.
function Store.NoteItem(itemId, hint)
    itemId = ns.Plain(itemId)
    if not DB or type(itemId) ~= "number" or itemId <= 0 then return false end
    local it = DB.items[itemId]
    -- complete facts (bd comes only from GetItemInfo): nothing to add
    if it and it.n and it.bd ~= nil and it.lc == nil then return false end
    local name = type(hint) == "table" and ns.Plain(hint.n) or nil
    if type(name) ~= "string" or name == "" then name = nil end
    if hint and not name then
        local cached = C_Item and C_Item.IsItemDataCachedByID
        local ok, yes = false, false
        if cached then
            ok, yes = pcall(cached, itemId)
        end
        if not (ok and yes) then
            pendingInfo[itemId] = true
            return false
        end
    end
    if Store.RefreshItemInfo(itemId) then return true end
    if not name then return false end
    it = EnsureItem(itemId)
    local changed = false
    local function Set(f, v)
        if v ~= nil and it[f] == nil then
            it[f] = v
            changed = true
        end
    end
    Set("n", name:sub(1, 120))
    local ql, ic = ns.Plain(hint.ql), ns.Plain(hint.ic)
    Set("ql", type(ql) == "number" and ql >= 0 and ql <= 10 and ql or nil)
    local equipLoc, icon, classId, subclassId = Instant(itemId)
    Set("ic", (type(ic) == "number" and ic > 0 and ic) or (type(icon) == "number" and icon > 0 and icon) or nil)
    Set("cl", type(classId) == "number" and classId or nil)
    Set("sc", type(subclassId) == "number" and subclassId or nil)
    Set("eq", type(equipLoc) == "string" and equipLoc ~= "" and equipLoc or nil)
    if changed then Store.Mark(it) end
    return changed
end

-- ---------------------------------------------------------------- migrations

local function MigrateV1(db)
    if type(db.kills) ~= "table" then return end
    db.sources = Tbl(db.sources)
    for k, kills in pairs(db.kills) do
        local rec = db.sources[k] or { kind = "mob", kills = 0, attempts = 0, loot = {}, streak = {} }
        rec.name = rec.name or (type(db.names) == "table" and db.names[k]) or nil
        rec.kills = kills
        if type(db.corpses) == "table" and db.corpses[k] then rec.attempts = db.corpses[k] end
        if type(db.loot) == "table" and type(db.loot[k]) == "table" then
            for itemId, l in pairs(db.loot[k]) do
                rec.loot[itemId] = { d = l.d or 0, q = l.q or 0 }
            end
        end
        db.sources[k] = rec
    end
    db.kills, db.corpses, db.loot, db.names = nil, nil, nil, nil
end

local function MigrateV2(db)
    db.items = Tbl(db.items)
    local function item(id)
        local it = db.items[id]
        if not it then
            it = { src = {} }
            db.items[id] = it
        end
        return it
    end
    for id, name in pairs(Tbl(db.itemNames)) do
        item(id).n = name
    end
    for id, v in pairs(Tbl(db.prices)) do
        if tonumber(v) and v > 0 then item(id).v = v end
    end
    for key, rec in pairs(Tbl(db.sources)) do
        for id in pairs(Tbl(rec.loot)) do
            item(id).src[key] = true
        end
    end
    local oldAh = Tbl(db.ah)
    db.ah = {}
    for id, r in pairs(oldAh) do
        if type(r) == "table" and type(r.listings) == "table" and next(r.listings) then
            local list = {}
            for p, q in pairs(r.listings) do
                list[#list + 1] = { p = p, q = q }
            end
            ns.Prices.Commit(id, list, r.t, db)
        elseif type(r) == "table" and r.days then
            db.ah[id] = r
        end
    end
    db.itemNames, db.prices = nil, nil
end

-- ---------------------------------------------------------------- name languages

-- Names are saved in the client's language at the time they were read. rec.lc names that language
-- when it is not db.meta.locale (the client's language now); nil = the current language. A language
-- switch stamps every named record that has no lc with the old language (StampLocale), and a name
-- written again clears it (Store.Localized). Snapshots carry a record's lc when it has one, so names
-- recorded before a switch are not shared as names of the new language.
local function LOCALE_OK(v) return type(v) == "string" and v:match("^%a%a%a%a$") ~= nil end

-- A name of `rec` was just written in the current language. Returns true when the record had another
-- language (the caller then has news for the next share string).
function Store.Localized(rec)
    if type(rec) == "table" and rec.lc ~= nil then
        rec.lc = nil
        return true
    end
    return false
end

-- section, field that holds the name (trainer services carry their own nm and lc)
local NAMED = {
    { "sources", "name" },
    { "items", "n" },
    { "vendors", "nm" },
    { "npcs", "nm" },
    { "trainers", "nm" },
    { "spells", "n" },
    { "sets", "n" },
}

local function StampOne(r, field, old, now)
    if r.lc == now then
        r.lc = nil
    elseif r.lc == nil and r[field] ~= nil then
        r.lc = old
    end
end

local function StampLocale(db, old, now)
    for _, sec in ipairs(NAMED) do
        local t = db[sec[1]]
        if type(t) == "table" then
            for _, r in pairs(t) do
                if type(r) == "table" then
                    StampOne(r, sec[2], old, now)
                    if sec[1] == "trainers" and type(r.s) == "table" then
                        for _, e in pairs(r.s) do
                            if type(e) == "table" then StampOne(e, "nm", old, now) end
                        end
                    end
                end
            end
        end
    end
end

-- Counts kept per seal (Store.Keep) are only needed for seals from `oldest` on (nil = all).
local function PruneVersions(rec, oldest)
    if type(rec.ver) ~= "table" then
        rec.ver = nil
        return
    end
    for seal in pairs(rec.ver) do
        if oldest and seal < oldest then rec.ver[seal] = nil end
    end
    if next(rec.ver) == nil then rec.ver = nil end
end

-- Forever's own dungeons Krol'dok (instance 3039) and City of Dalaran (2959) give the map outside without
-- a position, so before ns.PlayerZone their sources counted that map as their zone. The open world always
-- has a position, so zone counts on these maps belong to the dungeon (tools/merge.py _DUNGEON_MAPS).
-- Rare sightings (npc rz) keep theirs: they count the map also where there is a position.
Store.DUNGEON_MAPS = { [1415] = -3039, [1416] = -2959 }

local function MoveDungeonZones(db)
    if db.meta.dungeonZones then return end
    for _, rec in pairs(db.sources) do
        local zn = type(rec) == "table" and rec.zn
        if type(zn) == "table" then
            local moved = false
            for map, instance in pairs(Store.DUNGEON_MAPS) do
                if type(zn[map]) == "number" then
                    zn[instance] = (zn[instance] or 0) + zn[map]
                    zn[map] = nil
                    moved = true
                end
            end
            if moved then Store.Mark(rec, db) end
        end
    end
    db.meta.dungeonZones = true
end

-- Versions up to 1.4.0 kept an installation once per sender name and once more for its imported strings, so its
-- counts were added twice: only the newest record stays.
local function DropDuplicatePeers(peers)
    local newest = {}
    for id, peer in pairs(peers) do
        local uid = type(peer) == "table" and peer.uid
        if type(peer) ~= "table" then
            peers[id] = nil
        elseif uid and uid ~= "?" then
            local other = newest[uid]
            local rev, otherRev = peer.rev or 0, other and peers[other].rev or 0
            if not other then
                newest[uid] = id
            elseif rev > otherRev or (rev == otherRev and (peer.t or 0) > (peers[other].t or 0)) then
                peers[other] = nil
                newest[uid] = id
            else
                peers[id] = nil
            end
        end
    end
end

-- Every table of the saved file, with its default (also after a wipe).
local function EnsureTables(db)
    db.sources = Tbl(db.sources)
    db.items = Tbl(db.items)
    db.ah = Tbl(db.ah)
    -- smaller saved file and less memory, readable by older versions: no empty source sets on items,
    -- and the daily price history of an item as one string (Prices.Pack)
    for _, it in pairs(db.items) do
        if type(it) == "table" and type(it.src) == "table" and next(it.src) == nil then it.src = nil end
    end
    if ns.Prices and ns.Prices.Pack then
        for _, rec in pairs(db.ah) do
            ns.Prices.Pack(rec)
        end
    end
    db.maps = Tbl(db.maps)
    db.displays = Tbl(db.displays) -- npc id -> creature display id (portraits; personal, never shared)
    -- website-only data (Web.lua): quests, items; dropped by Web.Drop once uploaded (older versions also
    -- kept mobs in db.web.m: Npcs.lua moves them into the NPC records)
    db.web = Tbl(db.web)
    for _, section in ipairs({ "q", "i" }) do
        db.web[section] = Tbl(db.web[section])
    end
    db.peers = Tbl(db.peers)
    DropDuplicatePeers(db.peers)
    -- records of the modules of the same names
    for _, section in ipairs({
        "vendors",
        "currencies",
        "recipes",
        "trainers",
        "spells",
        "sets",
        "npcs",
        "factions",
        "questStarts",
    }) do
        db[section] = Tbl(db[section])
    end
    db.farm = Tbl(db.farm)
    db.farm.hist = Tbl(db.farm.hist)
    db.farm.goals = Tbl(db.farm.goals)
    db.wishlist = Tbl(db.wishlist) -- item ids in the player's order (Wishlist.lua); personal, never shared
    db.kpi = Tbl(db.kpi)
    db.kpi.cal = Tbl(db.kpi.cal)
    db.kpi.days = Tbl(db.kpi.days)
    -- game KPIs (Progress.lua): kills and attempts per day, achievements earned, highest values reached,
    -- pioneer finds, personal records, farming goals reached and completed weekly challenges
    db.kpi.act = Tbl(db.kpi.act)
    db.kpi.ach = Tbl(db.kpi.ach)
    db.kpi.best = Tbl(db.kpi.best)
    db.kpi.pio = Tbl(db.kpi.pio)
    db.kpi.rec = Tbl(db.kpi.rec)
    db.kpi.goals = Tbl(db.kpi.goals)
    db.kpi.goals.done = db.kpi.goals.done or 0
    db.kpi.weekly = db.kpi.weekly or 0
    db.baseline = Tbl(db.baseline)
    db.baseline.src = Tbl(db.baseline.src)
    db.totals = Tbl(db.totals)
    db.totals.kills = db.totals.kills or 0
    db.totals.attempts = db.totals.attempts or 0
    db.totals.items = db.totals.items or 0
end

-- Installation, language, market and settings.
local function EnsureMeta(db)
    db.meta = Tbl(db.meta)
    db.meta.uid = db.meta.uid or NewUid()
    db.meta.rev = db.meta.rev or 0
    db.meta.created = db.meta.created or ns.time()
    -- uploads carry the client language so shared names can be shown per locale; names saved in an
    -- earlier language keep it per record (StampLocale)
    local locale = GetLocale and GetLocale()
    if not LOCALE_OK(locale) then locale = nil end
    if locale and LOCALE_OK(db.meta.locale) and db.meta.locale ~= locale then
        StampLocale(db, db.meta.locale, locale)
    end
    db.meta.locale = locale or db.meta.locale
    -- auction prices belong to a realm, ruleset and faction (no character names are stored): db.ah holds those
    -- of meta.market, db.ahm the other markets' (Store.UseMarket). Prices from before that belong to the realm
    -- and faction saved with them.
    db.ahm = Tbl(db.ahm)
    if not db.meta.market and db.meta.faction and (db.meta.realm or "") ~= "" then
        db.meta.market = db.meta.realm .. "|" .. db.meta.faction
    end
    db.meta.realm = RealmName()
    db.settings = Tbl(db.settings)
    for k, v in pairs(Store.DEFAULTS) do
        if db.settings[k] == nil then db.settings[k] = v end
    end
    -- positions of the stand-alone frames the player dragged (tracker, arrow; Widgets.KeepPosition)
    db.settings.framePos = Tbl(db.settings.framePos)
    -- "Bags only" of the item lists is no longer saved (ticked after every login, UI/Browser.lua)
    db.settings.browserBagsOnly = nil
    db.recent = Tbl(db.recent) -- pages opened last, { type =, id = } (UI/Page.lua); personal, never shared
end

-- Prepares the records' revisions and returns the oldest seal whose kept counts may still be needed.
local function EnsureRevisions(db)
    -- Records carry rv, the revision of their last change, so share strings can leave out what this
    -- installation's upload in the community file already has (Store.Snapshot opts.since). Records
    -- from before rv existed count as changed now; the current revision may already be uploaded.
    db.meta.sealed = db.meta.sealed or db.meta.rev
    db.meta.sealedAt = Tbl(db.meta.sealedAt)
    -- once MAX_SEALS seals are listed, counts kept for older seals are no longer needed
    local oldestSeal, listed = nil, 0
    for seal in pairs(db.meta.sealedAt) do
        listed = listed + 1
        if not oldestSeal or seal < oldestSeal then oldestSeal = seal end
    end
    if listed < MAX_SEALS then oldestSeal = nil end
    if not db.meta.rvInit then
        for _, section in ipairs({ db.sources, db.items, db.ah, db.vendors, db.npcs, db.recipes, db.trainers }) do
            if type(section) == "table" then
                for _, r in pairs(section) do
                    if type(r) == "table" and r.rv == nil then r.rv = db.meta.rev end
                end
            end
        end
        db.meta.rvInit = true
    end
    return oldestSeal
end

-- Defaults of every source record; oldestSeal as EnsureRevisions returns it.
local function NormalizeSources(db, oldestSeal)
    MoveDungeonZones(db)
    -- empty loot windows without a source used to land here; nothing to learn from them
    local other = db.sources["kind:other"]
    if type(other) == "table" and type(other.loot) == "table" and not next(other.loot) then
        db.sources["kind:other"] = nil
    end
    for key, rec in pairs(db.sources) do
        if type(rec) ~= "table" then
            db.sources[key] = nil
        else
            rec.kind = rec.kind or "other"
            rec.kills = rec.kills or 0
            rec.attempts = rec.attempts or 0
            rec.gk = rec.gk or 0
            rec.ga = rec.ga or 0
            rec.money = rec.money or 0
            rec.loot = Tbl(rec.loot)
            rec.streak = Tbl(rec.streak)
            rec.spawns = Tbl(rec.spawns)
            -- records from before loot-based counting: assume every kill was looted
            if rec.kind == "mob" and rec.lb == nil then rec.lb = rec.kills end
            PruneVersions(rec, oldestSeal)
        end
    end
end

local function Normalize(db)
    EnsureTables(db)
    EnsureMeta(db)
    NormalizeSources(db, EnsureRevisions(db))
end

function Store.Init(saved)
    local db = type(saved) == "table" and saved or {}
    if type(MobLootDB) == "table" and not db.sources then
        for k, v in pairs(MobLootDB) do
            db[k] = v
        end
    end
    MobLootDB = nil
    MigrateV1(db)
    if (db.version or 1) < 3 then
        db.sources = Tbl(db.sources)
        MigrateV2(db)
    end
    Normalize(db)
    db.version = SCHEMA
    DB = db
    ns.db = db
    Store.RebuildIndex()
    Store.UpdateBaseline()
    return db
end

ns.RegisterEvent("ADDON_LOADED", function(name)
    if name ~= ADDON then return end
    -- "ItemsDB" was this addon's earlier name: its saved data is taken over once (the old file has to
    -- be renamed to WorldCodex.lua, see README) and the old variable is not saved again.
    local saved = WorldCodexDB
    if type(saved) ~= "table" and type(ItemsDB) == "table" then saved = ItemsDB end
    WorldCodexDB = Store.Init(saved)
    ItemsDB = nil
    Store.Prune(true)
    ns.Fire("DB_READY", ns.db)
end)

-- The market of the character on screen, "<realm>|<faction>" (a Hardcore realm ends with "-Hardcore"); nil
-- while the faction is not known.
function Store.Market()
    local meta = DB.meta
    return meta.realm and meta.faction and (meta.realm .. "|" .. meta.faction) or nil
end

-- Puts the current character's auction prices into db.ah and stores the other market's away, so that prices
-- of different rulesets and factions never mix. A switch opens a new revision (meta.marketRev): the next upload
-- differs from the last one even when nothing else changed, and a delta on an older base sends every price of
-- the market (Store.Snapshot).
function Store.UseMarket()
    local market = Store.Market()
    local old = DB.meta.market
    if not market or market == old then return end
    DB.meta.market = market
    if not old then return end -- prices without a market yet: they become this one's
    DB.ahm[old] = { ah = DB.ah, full = DB.meta.lastFullScan }
    local saved = Tbl(DB.ahm[market])
    DB.ahm[market] = nil
    DB.ah, DB.meta.lastFullScan = Tbl(saved.ah), saved.full
    DB.meta.rev = DB.meta.rev + 1
    DB.meta.marketRev = DB.meta.rev
    Store.gen = Store.gen + 1 -- the share string carries another market's prices now
    Store.indexDirty = true
    ns.Fire("DATA_CHANGED", "market")
    ns.Fire("PRICES_UPDATED")
end

local function UpdateMarket()
    if not DB then return end
    DB.meta.realm = RealmName()
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    if faction == "Alliance" or faction == "Horde" then DB.meta.faction = faction end
    Store.UseMarket()
end
ns.RegisterEvent("PLAYER_ENTERING_WORLD", UpdateMarket)
ns.RegisterEvent("PLAYER_LOGIN", UpdateMarket)

ns.RegisterEvent("PLAYER_LOGOUT", function()
    if not DB then return end
    DB.meta.saved = ns.time()
    -- the saved file can be uploaded: its revision is published (see Store.Mark)
    Store.Seal(DB.meta.rev)
end)

ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function(itemId, success)
    if DB and pendingInfo[itemId] and success ~= false then Store.RefreshItemInfo(itemId) end
end)

-- ---------------------------------------------------------------- personal data

-- Sample size for drop rates. Mobs: corpses that were looted or confirmed empty (rec.lb); kills that
-- were never looted are left out. Everything else: loot attempts.
function Store.Base(rec)
    if not rec then return 0 end
    if rec.kind == "mob" then
        if rec.lb then return rec.lb end
        if (rec.kills or 0) > 0 then return rec.kills end
    end
    return rec.attempts or 0
end

function Store.EnsureSource(key, name, kind)
    local rec = DB.sources[key]
    if not rec then
        rec = {
            name = name,
            kind = kind or "other",
            kills = 0,
            attempts = 0,
            gk = 0,
            ga = 0,
            money = 0,
            loot = {},
            streak = {},
            spawns = {},
            first = ns.time(),
            lb = (kind == "mob") and 0 or nil,
        }
        DB.sources[key] = rec
    end
    if name and name ~= "" then
        rec.name = name
        if Store.Localized(rec) then Store.Mark(rec) end
    end
    if kind and (rec.kind == "other" or not rec.kind) then rec.kind = kind end
    if not rec.name then Store.NameFromCache(key, rec) end
    return rec
end

-- ---------------------------------------------------------------- creature names

-- Unit names are secret in instances on Midnight-era clients, so a dungeon mob can be recorded by its
-- npc id alone (the loot window names the corpse's GUID, not the mob). Such records get their name
-- from the npc id (ns.CreatureName): right away when the client has the creature cached, else a few
-- seconds later (the first lookup asks the server). Displays never wait: Store.SourceMeta falls
-- back to the creature cache too.
local unnamed = {} -- source key -> failed tries; false = given up for this session
local NAME_TRIES = 30
local NAME_EVERY = 2

local function CreatureOf(key)
    if type(key) == "number" then return key end
    return ns.Lookup and ns.Lookup.NpcId and ns.Lookup.NpcId(key) or nil
end

function Store.QueueName(key)
    if unnamed[key] == nil and CreatureOf(key) then unnamed[key] = 0 end
end

-- Names a record from the creature cache now, or queues it.
function Store.NameFromCache(key, rec)
    local npc = CreatureOf(key)
    if not npc then return end
    local name = ns.CreatureName(npc)
    if name then
        rec.name = name
        if Store.Localized(rec) then Store.Mark(rec) end
    else
        Store.QueueName(key)
    end
end

-- Returns how many names were found.
function Store.ResolveNames(limit)
    if not next(unnamed) then return 0 end
    local found, looked = 0, 0
    for key, tries in pairs(unnamed) do
        if looked >= (limit or 10) then break end
        local rec = DB.sources[key]
        -- unnamed records, and names saved in another language (asked again in this one)
        if not rec or (rec.name and rec.lc == nil) then
            unnamed[key] = nil
        elseif tries ~= false then
            looked = looked + 1
            local name, why = ns.CreatureName(CreatureOf(key))
            if name then
                rec.name = name
                Store.Localized(rec)
                Store.Mark(rec)
                unnamed[key] = nil
                found = found + 1
            elseif why == "secret" then
                break -- hidden here (instance): not a failed try, asked again after leaving
            else
                unnamed[key] = tries + 1 < NAME_TRIES and tries + 1 or false
            end
        end
    end
    if found > 0 then ns.Fire("DATA_CHANGED", "names") end
    return found
end

-- A new zone (leaving a dungeon): names given up on are asked again.
ns.RegisterEvent("PLAYER_ENTERING_WORLD", function()
    for key, tries in pairs(unnamed) do
        if tries == false then unnamed[key] = 0 end
    end
end)

ns.On("DB_READY", function(db)
    for key, rec in pairs(db.sources) do
        if not rec.name or rec.lc ~= nil then Store.QueueName(key) end
    end
    ns.Every(NAME_EVERY, function() Store.ResolveNames(10) end)
end)

-- Change tracking for exports. rec.rv is the revision of a record's last change. A revision that was
-- published (share string built, saved file written at logout) is sealed: the next change opens a
-- new one, so "changed after the upload with revision R" is exactly rv > R.
Store.gen = 0 -- bumped on every marked change (export cache key)

function Store.Mark(rec, db)
    db = db or DB
    local meta = db and db.meta
    if type(meta) ~= "table" or not meta.rev then return end
    if db == DB then Store.Keep(rec) end
    if meta.sealed and meta.rev <= meta.sealed then meta.rev = meta.rev + 1 end
    rec.rv = meta.rev
    Store.gen = Store.gen + 1
end

-- Seals kept in meta.sealedAt (revision -> time it was sealed, the last MAX_SEALS): a delta's price
-- history starts at the day its base was sealed (Report.ExportString; Store.Snapshot sends all days after a
-- market switch), and source counts are kept per seal (Store.Keep).
function Store.Seal(rev)
    if not (DB and rev and rev > (DB.meta.sealed or -1)) then return end
    DB.meta.sealed = rev
    local at = DB.meta.sealedAt
    at[rev] = ns.time()
    local revs = {}
    for r in pairs(at) do
        revs[#revs + 1] = r
    end
    if #revs > MAX_SEALS then
        table.sort(revs)
        for i = 1, #revs - MAX_SEALS do
            at[revs[i]] = nil
        end
    end
end

-- When revision `rev` was sealed (unix time), or nil.
function Store.SealedAt(rev) return DB and DB.meta.sealedAt[rev] end

-- Revision of this installation's upload in the shipped community file (contributors[uid]), or nil.
function Store.DeltaBase()
    local c = Store.Community()
    local rev = c and type(c.contributors) == "table" and c.contributors[DB.meta.uid]
    if type(rev) == "number" and rev > 0 and rev <= DB.meta.rev then return rev end
    return nil
end

local function Touch(rec)
    Store.Keep(rec)
    rec.last = ns.time()
    DB.meta.rev = DB.meta.rev + 1
    rec.rv = DB.meta.rev
    Store.gen = Store.gen + 1
    local day = math.floor(rec.last / 86400)
    DB.kpi.days[day] = true
end

-- ---------------------------------------------------------------- quest items

-- A quest item only drops while a quest in the log still needs it, so attempts without that quest say
-- nothing about its rate. rec.qb[itemId] = { n, d, q, h } counts the attempts made while the item was
-- needed (ns.Quests.Needed) and what dropped in them; rec.loot keeps all drops. Objectives only name
-- their item: until it drops once, its attempts wait under the name in rec.qp.
-- Items: it.qd = objective name (dropped while needed), it.qx = drops no quest asked for (up to 2).
local QUEST_CLASS, QUEST_BIND = 12, 4
local FREE_DROPS = 2 -- that many drops without a quest: an ordinary drop after all
local questNames -- objective name -> { [itemId] = true }, or false (not a quest item)
local sharedQuest = {} -- itemId -> true: quest item according to a shared layer (RebuildIndex)

local function QuestNames()
    if not questNames then
        questNames = {}
        for id, it in pairs(DB.items) do
            if type(it) == "table" and type(it.qd) == "string" then
                questNames[it.qd] = questNames[it.qd] or {}
                questNames[it.qd][id] = true
            end
        end
    end
    return questNames
end

-- "gated" (only drops with its quest), "free" (a quest item that drops anyway) or nil (ordinary or
-- not known).
function Store.QuestState(itemId)
    local it = DB.items[itemId]
    if not it then return nil end
    if (it.qx or 0) >= FREE_DROPS then return "free" end
    return it.qd and "gated" or nil
end

-- Whether an item's rate only counts attempts made while its quest was active.
function Store.IsGated(itemId)
    local state = Store.QuestState(itemId)
    if state then return state == "gated" end
    if Store.indexDirty then Store.RebuildIndex() end
    return sharedQuest[itemId] == true
end

-- Quest items by class or binding; everything else ("bring 10 linen cloth") drops with or without.
local function IsQuestItem(itemId, it)
    local class = it.cl
    if not class and C_Item and C_Item.GetItemInfoInstant then
        local ok, _, _, _, _, _, c = pcall(C_Item.GetItemInfoInstant, itemId)
        class = ok and c or nil
    end
    if class == QUEST_CLASS then return true end
    if it.bd == nil then Store.RefreshItemInfo(itemId) end
    return it.cl == QUEST_CLASS or it.bd == QUEST_BIND
end

local function QuestBase(rec, itemId)
    rec.qb = rec.qb or {}
    local b = rec.qb[itemId]
    if not b then
        b = { n = 0, d = 0, q = 0 }
        rec.qb[itemId] = b
    end
    return b
end

-- The item behind an objective name is known now: attempts waiting under the name move to it.
local function LearnQuestName(name, itemId, quest)
    local names = QuestNames()
    if quest then
        if names[name] and names[name][itemId] then return end
        names[name] = names[name] or {}
        names[name][itemId] = true
    else
        if names[name] ~= nil then return end
        names[name] = false
    end
    for _, rec in pairs(DB.sources) do
        local n = rec.qp and rec.qp[name]
        if n then
            if quest then
                Store.Keep(rec)
                local b = QuestBase(rec, itemId)
                b.n = b.n + n
                Store.Mark(rec)
            end
            rec.qp[name] = nil
            if not next(rec.qp) then rec.qp = nil end
        end
    end
end

-- One attempt: every item needed right now gets one more. Returns the needed items { [id] = true }.
function Store.CountNeeded(rec, needed)
    if not needed or rec.kind == "quest" then return nil end
    local names, ids = QuestNames(), {}
    for name in pairs(needed.names) do
        local known = names[name]
        if known then
            for id in pairs(known) do
                if Store.QuestState(id) == "gated" then
                    local b = QuestBase(rec, id)
                    b.n = b.n + 1
                end
                ids[id] = true
            end
        elseif known == nil then
            rec.qp = rec.qp or {}
            rec.qp[name] = (rec.qp[name] or 0) + 1
        end
    end
    return ids
end

-- One drop of an item, next to rec.loot: counted for the quest it was needed for, or noted as a drop
-- nobody asked for.
local function CountQuestDrop(rec, it, itemId, qty, name, needed)
    if not needed or rec.kind == "quest" then return end
    name = name or it.n
    local objective, ambiguous = ns.Quests.Match(needed.names, name)
    if not IsQuestItem(itemId, it) then
        if objective == name then LearnQuestName(objective, itemId, false) end
        return
    end
    if objective then
        LearnQuestName(objective, itemId, true) -- before qd: the lazily built name list reads it
        if it.qd ~= objective then
            it.qd = objective
            Store.Mark(it)
        end
        local b = QuestBase(rec, itemId)
        b.d, b.q = b.d + 1, b.q + qty
        b.h = b.h or {}
        b.h[qty] = (b.h[qty] or 0) + 1
    elseif not ambiguous and needed.complete and (it.qx or 0) < FREE_DROPS and not ns.Quests.RecentlyNeeded(name) then
        it.qx = (it.qx or 0) + 1
        Store.Mark(it)
    end
end

-- Counts of an item in an own record: n, d, q, histogram. `gated`: only while its quest was active.
function Store.OwnCounts(rec, itemId, gated)
    local x = rec.loot[itemId]
    if not gated or rec.kind == "quest" then
        return Store.Base(rec), x and x.d or 0, x and x.q or 0, x and x.h or nil
    end
    local b = rec.qb and rec.qb[itemId]
    if b then return b.n, math.min(b.d, b.n), b.q, b.h end
    -- never dropped for us: attempts are still under the objective's name
    local it = DB.items[itemId]
    local name = rec.qp and ((it and it.n) or ns.ItemInfo(itemId))
    return name and rec.qp[name] or 0, 0, 0, nil
end

-- The same for a shared record (or the baseline): s.qb[itemId] = attempts of a quest item. Records
-- without it were made before quest items were counted separately and say nothing about the rate.
local function SharedCounts(s, itemId, gated)
    local e = type(s.l) == "table" and s.l[itemId] or nil
    local n = type(s.qb) == "table" and s.qb[itemId] or nil
    if not n then
        if gated and s.k ~= "quest" then return 0, 0, 0, nil end
        n = s.n or 0
    end
    if type(e) ~= "table" then return n, 0, 0, nil end
    return n, e[1] or 0, e[2] or 0, e[3]
end

-- Loot of an own record as it is shared: l[id] = { d, q, hist }, qb[id] = attempts of quest items.
-- `all` also lists quest items that never dropped here.
local function SharedLoot(rec, all)
    local l, qb = {}, nil
    for id in pairs(rec.loot) do
        local state = rec.kind ~= "quest" and Store.QuestState(id) or nil
        local n, d, q, h = Store.OwnCounts(rec, id, state == "gated")
        l[id] = { d, q, CopyHist(h) }
        if state then
            qb = qb or {}
            qb[id] = n
        end
    end
    if all then
        for id, b in pairs(rec.qb or {}) do
            if not rec.loot[id] and Store.QuestState(id) == "gated" then
                qb = qb or {}
                qb[id] = b.n
            end
        end
    end
    return l, qb
end

-- Reputation changes of a source ({ [factionId] = { n, v } }, Factions.lua), copied.
local function CopyReputation(rg)
    if type(rg) ~= "table" then return nil end
    local out = {}
    for fid, e in pairs(rg) do
        out[fid] = { e[1], e[2] }
    end
    return out
end

-- Counts of an own source as an upload shares them (the baseline's form): { n, l, qb, m, k, rg, cm }.
local function SharedState(rec)
    local l, qb = SharedLoot(rec, true)
    local cm = rec.ca and { rec.mc or 0, rec.ca } or nil
    return { n = Store.Base(rec), l = l, qb = qb, m = rec.money, k = rec.kind, rg = CopyReputation(rec.rg), cm = cm }
end

-- The baseline (UpdateBaseline) needs a source's counts at the uploaded revision, and uploads are sealed
-- revisions (share string built, saved file written). So before a source's first change after a seal S its
-- counts are kept: rec.ver[S] = { f = rv before the change, n, l, qb, m, k }, valid for every revision from
-- f up to that change ({ f = 0 }: the source did not exist yet). Every writer of shared counts calls this
-- before it changes anything (Mark and Touch do too). Versions of seals no longer in meta.sealedAt are
-- dropped at login (Normalize), those older than the community file's revision by UpdateBaseline.
function Store.Keep(rec)
    local seal = DB and DB.meta.sealed
    if not seal or type(rec) ~= "table" or type(rec.loot) ~= "table" then return end
    if rec.rv and rec.rv > seal then return end
    rec.ver = rec.ver or {}
    if rec.ver[seal] then return end
    if rec.rv == nil then
        rec.ver[seal] = { f = 0 }
        return
    end
    local v = SharedState(rec)
    v.f = rec.rv
    rec.ver[seal] = v
end

-- A source's counts at revision `rev` (Store.Keep), or nil when it had none; without a kept version the
-- current counts.
local function StateAt(rec, rev)
    if rec.rv == nil or rec.rv <= rev then return SharedState(rec) end
    local best
    for seal in pairs(rec.ver or {}) do
        if seal >= rev and (not best or seal < best) then best = seal end
    end
    local v = best and rec.ver[best]
    if not (v and v.f <= rev) then return SharedState(rec) end
    if v.f == 0 then return nil end
    return { n = v.n, l = v.l, qb = v.qb, m = v.m, k = v.k, rg = v.rg, cm = v.cm }
end

-- `skip(itemId)`: quest items that could not drop in this attempt keep their streak.
local function StreakAlerts(key, rec, skip)
    if not DB.settings.streakAlerts then return end
    for itemId in pairs(rec.loot) do
        local streak = rec.streak[itemId] or 0
        if streak >= 5 and not skip(itemId) then
            local d, n = Store.Combined(key, itemId)
            local p = n > 0 and d / n or 0
            if p > 0 and p < 1 and streak == ns.Stats.AttemptsFor(p, 0.95) then
                ns.Print(
                    string.format(
                        L["dry streak: %s has not dropped from %s in %d attempts (rate %s, chance of this < 5%%)"],
                        ns.ItemName(itemId, true),
                        rec.name or "?",
                        streak,
                        ns.Pct(p)
                    )
                )
            end
        end
    end
end

-- `drops`: what this attempt gave ({ [itemId] = ... }): no dry attempt for those.
local function BumpStreaks(key, rec, neededIds, drops)
    local function skip(itemId)
        if drops and drops[itemId] then return true end
        return rec.kind ~= "quest" and Store.IsGated(itemId) and not (neededIds and neededIds[itemId])
    end
    for itemId in pairs(rec.loot) do
        if not skip(itemId) then rec.streak[itemId] = (rec.streak[itemId] or 0) + 1 end
    end
    StreakAlerts(key, rec, skip)
end

function Store.CountKill(key, rec, grouped)
    Store.Keep(rec)
    rec.kills = rec.kills + 1
    if grouped then rec.gk = rec.gk + 1 end
    DB.totals.kills = DB.totals.kills + 1
    local now = GetTime()
    if rec.lk and now - rec.lk < 300 and now > rec.lk then
        rec.pk = (rec.pk or 0) + 1
        rec.ps = (rec.ps or 0) + (now - rec.lk)
    end
    rec.lk = now
    Touch(rec)
    ns.Fire("KILL", key, rec)
end

-- A mob corpse enters the drop-rate base (looted, or confirmed to have nothing on it). `needed` here
-- and below: items the quest log needed (ns.Quests.Needed), nil = not known.
function Store.CountLootBase(key, rec, empty, needed, drops)
    Store.Keep(rec)
    rec.lb = (rec.lb or 0) + 1
    if empty then rec.ek = (rec.ek or 0) + 1 end
    Touch(rec)
    BumpStreaks(key, rec, Store.CountNeeded(rec, needed), drops)
end

function Store.CountAttempt(key, rec, grouped, needed, drops)
    Store.Keep(rec)
    rec.attempts = rec.attempts + 1
    if grouped then rec.ga = rec.ga + 1 end
    DB.totals.attempts = DB.totals.attempts + 1
    Touch(rec)
    if rec.kind ~= "mob" then
        local now = GetTime()
        if rec.lk and now - rec.lk < 300 and now > rec.lk then
            rec.pk = (rec.pk or 0) + 1
            rec.ps = (rec.ps or 0) + (now - rec.lk)
        end
        rec.lk = now
        BumpStreaks(key, rec, Store.CountNeeded(rec, needed), drops)
    end
    ns.Fire("ATTEMPT", key, rec)
end

function Store.AddDrop(key, rec, itemId, qty, name, grouped, needed)
    Store.Keep(rec)
    local it = Store.Item(itemId)
    if name and name ~= "" then
        it.n = name
        if ItemNamed(it, itemId) then Store.Mark(it) end
    end
    it.src = Tbl(it.src)
    it.src[key] = true
    local l = rec.loot[itemId]
    if not l then
        l = { d = 0, q = 0 }
        rec.loot[itemId] = l
    end
    qty = math.max(1, math.floor(qty or 1))
    l.d = l.d + 1
    l.q = l.q + qty
    -- how often each stack size came from one kill / node / container
    l.h = l.h or {}
    l.h[qty] = (l.h[qty] or 0) + 1
    if grouped then l.g = (l.g or 0) + 1 end
    CountQuestDrop(rec, it, itemId, qty, name, needed)
    rec.streak[itemId] = 0
    Store.Mark(rec)
    DB.totals.items = DB.totals.items + qty
    Store.IndexAdd(itemId, key)
end

function Store.AddMoney(rec, copper)
    Store.Keep(rec)
    rec.money = (rec.money or 0) + copper
    Store.Mark(rec)
end

-- One coin drop: total, how often coin dropped, smallest and largest amount.
function Store.AddCoin(rec, copper)
    Store.Keep(rec)
    copper = math.floor(copper + 0.5)
    if copper <= 0 then return end
    rec.money = (rec.money or 0) + copper
    rec.mc = (rec.mc or 0) + 1
    rec.mmin = math.min(rec.mmin or copper, copper)
    rec.mmax = math.max(rec.mmax or copper, copper)
    Store.Mark(rec)
end

function Store.CellKey(x, y)
    local cx = math.min(99, math.max(0, math.floor(x * 100)))
    local cy = math.min(99, math.max(0, math.floor(y * 100)))
    return cx * 100 + cy
end

function Store.CellXY(cell) return (math.floor(cell / 100) + 0.5) / 100, (cell % 100 + 0.5) / 100 end

-- In instances the client gives no position, only the zone: such sources count zones (rec.zn =
-- { [map] = count }) so pages can still say where they are.
function Store.AddZone(rec, map)
    if not map then return end
    rec.zn = type(rec.zn) == "table" and rec.zn or {}
    rec.zn[map] = (rec.zn[map] or 0) + 1
    Store.Mark(rec)
    if not DB.maps[map] then ns.MapName(map) end
end

-- Where the player is now: a spawn cell, else the instance or zone alone (ns.PlayerZone).
function Store.AddLocation(rec)
    local map, x, y = ns.PlayerZone()
    if x then
        Store.AddSpawn(rec, map, x, y)
    else
        Store.AddZone(rec, map)
    end
end

function Store.AddSpawn(rec, map, x, y)
    if not map or not x then return end
    local m = rec.spawns[map]
    if not m then
        m = {}
        rec.spawns[map] = m
    end
    local cell = Store.CellKey(x, y)
    m[cell] = (m[cell] or 0) + 1
    Store.Mark(rec)
    if not DB.maps[map] then ns.MapName(map) end
end

-- ---------------------------------------------------------------- layers

-- The shipped file packs each source (tools/merge.py write_lua, `packed = 1`): nm, k, n and m are plain
-- fields, everything else (l, qb, sp, zn, cm, lv, ...) is one Codec string in `_`, decoded on first
-- read through a metatable. A table per loot entry for the whole world would cost tens of MB; strings
-- cost a seventh of that. Decoded bodies are kept for the BODY_CACHE most recently read records (two
-- generations, so a full scan never holds more than twice that). Readers see ordinary records.
local BODY_CACHE = 400
local hotBodies, coldBodies, hotCount = {}, {}, 0
local preparedCommunity

-- Item stats with their names: the file lists the names once (statKeys) and items have positions in that
-- list as keys (merge.py _lua_items). Older files have the names themselves and no list.
local function NamedStats(st)
    local names = preparedCommunity.statKeys
    if type(st) ~= "table" or type(names) ~= "table" then return st end
    local out = {}
    for i, v in pairs(st) do
        out[names[i] or i] = v
    end
    return out
end

local function Body(rec)
    local body = hotBodies[rec]
    if body then return body end
    body = coldBodies[rec]
    if not body then
        body = ns.Codec.Deserialize(rawget(rec, "_"))
        if type(body) ~= "table" then body = {} end
        body.st = NamedStats(body.st)
    end
    if hotCount >= BODY_CACHE then
        coldBodies, hotBodies, hotCount = hotBodies, {}, 0
    end
    hotBodies[rec] = body
    hotCount = hotCount + 1
    return body
end

local PackedRecord = { __index = function(rec, field) return Body(rec)[field] end }

local function Community()
    local c = WorldCodex_CommunityData
    if type(c) ~= "table" or type(c.sources) ~= "table" then return nil end
    if preparedCommunity ~= c then
        preparedCommunity = c
        hotBodies, coldBodies, hotCount = {}, {}, 0
        if c.packed then
            for _, section in ipairs({ c.sources, type(c.items) == "table" and c.items or {} }) do
                for _, rec in pairs(section) do
                    if type(rec) == "table" and type(rawget(rec, "_")) == "string" then
                        setmetatable(rec, PackedRecord)
                    end
                end
            end
        end
    end
    return c
end
Store.Community = Community

-- The community item index of a packed file (ix[itemId] = Codec list of source keys), nil otherwise.
local function CommunityIndex(c)
    if c and c.packed and type(c.ix) == "table" then return c.ix end
    return nil
end

-- ---------------------------------------------------------------- community items and prices

-- What the community file knows about an item (merge.py `_lua_items`): n ql il rq plain, the rest
-- (v bd set st wd; bd only when not 0) packed; older files also cl sc eq plain and ic iv du un sk us,
-- fx = {locale = effects} packed. nil when community data is off or the file has no items (older files).
local function CommunityItem(itemId)
    if not (DB and DB.settings.useCommunity) then return nil end
    local c = Community()
    local rec = c and type(c.items) == "table" and c.items[itemId]
    return type(rec) == "table" and rec or nil
end
Store.CommunityItem = CommunityItem

-- The item's name in the client's language when an uploader had it (inames), else the default name.
function Store.CommunityItemName(itemId)
    local rec = CommunityItem(itemId)
    if not rec then return nil end
    local names = WorldCodex_CommunityData.inames
    local loc = type(names) == "table" and names[GetLocale and GetLocale() or "enUS"]
    local name = type(loc) == "table" and loc[itemId] or nil
    if type(name) == "string" then return name end
    return type(rec.n) == "string" and rec.n or nil
end

-- Effect texts of a community item in the client's language, else English, else any language.
local function CommunityEffects(rec)
    local fx = rec.fx
    if type(fx) ~= "table" then return nil end
    local list = fx[GetLocale and GetLocale() or "enUS"] or fx.enUS or fx.enGB
    if not list then
        local _, any = next(fx)
        list = any
    end
    return type(list) == "table" and list or nil
end

-- Fields merge.py keeps plain in community items (_ITEM_PLAIN, older files also cl sc eq); everything else
-- is in the packed "_".
local ITEM_PLAIN = { n = true, ql = true, il = true, rq = true, cl = true, sc = true, eq = true }

-- Facts the client gives for every item, also one it has not loaded (GetItemInfoInstant, confirmed on
-- Forever): position in Instant's returns. The community file leaves them out (merge.py _lua_items).
local INSTANT = { eq = 1, ic = 2, cl = 3, sc = 4 }

-- One fact of an item: the own record (db.items) first, else the client's item data (INSTANT), else the
-- community file. For lists, sorting and search where an item the client has not cached would otherwise
-- show nothing. Never creates db.items entries.
function Store.ItemFact(itemId, field)
    local it = DB and DB.items[itemId]
    local v = it and it[field]
    if v ~= nil then return v end
    if field == "n" then return Store.CommunityItemName(itemId) end
    if INSTANT[field] then
        v = select(INSTANT[field], Instant(itemId))
        if v ~= nil and v ~= "" then return v end
    end
    local rec = CommunityItem(itemId)
    if not rec then return nil end
    if field == "fx" then return CommunityEffects(rec) end
    -- plain fields: a missing one must not decode the packed rest (searches read thousands of items)
    if ITEM_PLAIN[field] then return rawget(rec, field) end
    return rec[field]
end

local DETAIL_FIELDS = { "iv", "du", "set", "un", "us", "st", "wd" }

-- The item details (stats, weapon damage; older files also durability and effects) the community recorded, as a
-- record shaped like db.items (`dv` set, `community` = true) for Report.ItemDetailRows; nil when the
-- community has none.
function Store.CommunityItemDetails(itemId)
    local rec = CommunityItem(itemId)
    if not rec then return nil end
    local out, any = { dv = true, community = true }, false
    for _, f in ipairs(DETAIL_FIELDS) do
        local v = rec[f]
        if v ~= nil then
            out[f], any = v, true
        end
    end
    out.fx = CommunityEffects(rec)
    if out.fx then any = true end
    return any and out or nil
end

-- Community price of the item (merge.py `_lua_prices`: medians of the last 14 days of every realm and
-- faction {t, mi, md, mn, mx, q, n = days}), nil when unknown or community data is off.
function Store.CommunityPrice(itemId)
    local market = Store.CommunityMarket()
    local p = market and market[itemId]
    return type(p) == "table" and p.t and p or nil
end

-- Keys of the community file's pooled prices: every realm and faction together (merge.py ALL_MARKETS), and
-- the same for the Hardcore ruleset (HARDCORE_MARKETS).
Store.ALL_MARKETS, Store.HARDCORE_MARKETS = "*", "hc"

-- The community file's prices: { [itemId] = medians } or nil. Files before the pooled prices had them per
-- market only: then the player's realm and faction.
function Store.CommunityMarket()
    if not (DB and DB.settings.useCommunity) then return nil end
    local c = Community()
    local prices = c and type(c.prices) == "table" and c.prices
    if not prices then return nil end
    local hardcore = (DB.meta.realm or ""):sub(-#HARDCORE_SUFFIX) == HARDCORE_SUFFIX
    local market = prices[hardcore and Store.HARDCORE_MARKETS or Store.ALL_MARKETS]
    if type(market) ~= "table" then market = prices[Store.Market() or ""] end
    return type(market) == "table" and market or nil
end

local function IsContributor(uid)
    local c = Community()
    return c and uid and type(c.contributors) == "table" and c.contributors[uid] and true or false
end
Store.IsContributor = IsContributor

-- Calls fn(layer, src, peer) for each shared layer that is switched on: guild peers that are not
-- community contributors (their data is already in the community file), then the community file.
-- Further arguments are passed on to fn.
local function SharedTables(fn, ...)
    if DB.settings.useGuild then
        for _, peer in pairs(DB.peers) do
            if type(peer.src) == "table" and not IsContributor(peer.uid) then fn("guild", peer.src, peer, ...) end
        end
    end
    local c = Community()
    if c and DB.settings.useCommunity then fn("community", c.sources, nil, ...) end
end
Store.SharedTables = SharedTables

-- Same as SharedTables for one source: fn(layer, record, peer).
-- Without a closure: lists call it tens of thousands of times.
local function VisitShared(layer, src, peer, key, fn)
    local s = src[key]
    if type(s) == "table" then fn(layer, s, peer) end
end
local function EachShared(key, fn) SharedTables(VisitShared, key, fn) end
Store.EachShared = EachShared

-- When the community file already contains our own (older) upload, only data gathered
-- after the baseline is added on top, so nothing is counted twice.
function Store.UpdateBaseline()
    local c = Community()
    if not c then return end
    if not IsContributor(DB.meta.uid) then
        DB.baseline = { src = {} }
        return
    end
    if DB.baseline.gen == c.generated then return end
    -- the counts at the uploaded revision (Store.Keep); without one (file of another rev) the current counts
    local rev = tonumber(c.contributors[DB.meta.uid])
    local src = {}
    -- sources of the upload that the merge left out (outliers): the file's counts do not contain them
    local rejected = {}
    local list = type(c.rejected) == "table" and c.rejected[DB.meta.uid]
    for _, key in ipairs(type(list) == "table" and list or {}) do
        rejected[key] = true
    end
    -- sources the merge took a part out of (loot booked under a wrong cast): what the file's counts hold of them
    local cleaned = type(c.cleaned) == "table" and c.cleaned[DB.meta.uid]
    cleaned = type(cleaned) == "table" and cleaned or {}
    for key, rec in pairs(DB.sources) do
        if c.sources[key] and not rejected[key] then
            if type(cleaned[key]) == "table" then
                src[key] = cleaned[key]
            elseif rev then
                src[key] = StateAt(rec, rev)
            else
                src[key] = SharedState(rec)
            end
        end
        -- later files have this revision or a newer one: older versions are not needed again
        for seal in pairs(rev and rec.ver or {}) do
            if seal < rev then rec.ver[seal] = nil end
        end
        if rec.ver and next(rec.ver) == nil then rec.ver = nil end
    end
    DB.baseline = { gen = c.generated, src = src }
end

function CopyHist(h)
    if type(h) ~= "table" then return nil end
    local c = {}
    for k, v in pairs(h) do
        c[k] = v
    end
    return c
end
Store.CopyHist = CopyHist

-- Stack-size histogram of an item at a source over all layers: { [size] = count }, total.
function Store.QtyHist(key, itemId)
    local merged, total = {}, 0
    local function add(h, sign)
        if type(h) ~= "table" then return end
        for size, cnt in pairs(h) do
            merged[size] = (merged[size] or 0) + sign * cnt
        end
    end
    local gated = Store.IsGated(itemId)
    local rec = DB.sources[key]
    if rec and rec.loot[itemId] then add(select(4, Store.OwnCounts(rec, itemId, gated)), 1) end
    -- the player's upload (baseline) comes out of the community layer, as in Store.Parts
    local b = DB.baseline.src[key]
    EachShared(key, function(layer, s)
        add(select(4, SharedCounts(s, itemId, gated)), 1)
        if layer == "community" and b then add(select(4, SharedCounts(b, itemId, gated)), -1) end
    end)
    for size, cnt in pairs(merged) do
        if cnt <= 0 then
            merged[size] = nil
        else
            total = total + cnt
        end
    end
    return merged, total
end

local function HasQuestBase(s, itemId) return type(s.qb) == "table" and s.qb[itemId] ~= nil end

-- Per-layer counts for (source, item): list of { layer, n, d, q }, layers without observations left
-- out. "me" is the full personal record. When the community file contains the player's own upload,
-- that part (the baseline) is taken out of the community layer, so each layer shows whose data it is
-- and nothing is counted twice (same sides as Store.Compare).
function Store.Parts(key, itemId)
    local parts = {}
    local rec = DB.sources[key]
    local gated = Store.IsGated(itemId)
    if rec then
        local n, d, q = Store.OwnCounts(rec, itemId, gated)
        if n > 0 or d > 0 then parts[#parts + 1] = { layer = "me", n = n, d = d, q = q } end
    end
    local own = #parts
    local b = DB.baseline.src[key]
    local guild
    EachShared(key, function(layer, s)
        local n, d, q = SharedCounts(s, itemId, gated)
        if layer == "guild" then
            guild = guild or { layer = "guild", n = 0, d = 0, q = 0 }
            guild.n, guild.d, guild.q = guild.n + n, guild.d + d, guild.q + q
        else
            if b then
                local bn, bd, bq = SharedCounts(b, itemId, gated or HasQuestBase(s, itemId))
                n, d, q = math.max(0, n - bn), math.max(0, d - bd), math.max(0, q - bq)
            end
            if n > 0 or d > 0 then parts[#parts + 1] = { layer = "community", n = n, d = d, q = q } end
        end
    end)
    if guild and guild.n > 0 then table.insert(parts, own + 1, guild) end
    return parts
end

function Store.Combined(key, itemId)
    local n, d, q = 0, 0, 0
    local parts = Store.Parts(key, itemId)
    for i = 1, #parts do
        n, d, q = n + parts[i].n, d + parts[i].d, q + parts[i].q
    end
    return math.min(d, n), n, q, parts
end

-- Personal numbers against everyone else's for (source, item). `mine` is the full personal record;
-- `community` has the player's own upload (the baseline) taken out, so `others` = guild + community
-- never contains the player. Each side: { n, d, q, h = {[size]=count} }.
function Store.Compare(key, itemId)
    local function side() return { n = 0, d = 0, q = 0, h = {} } end
    local out = { mine = side(), guild = side(), community = side(), others = side() }
    local function add(t, n, d, q, h, sign)
        t.n, t.d, t.q = t.n + sign * (n or 0), t.d + sign * (d or 0), t.q + sign * (q or 0)
        if type(h) == "table" then
            for size, cnt in pairs(h) do
                t.h[size] = (t.h[size] or 0) + sign * cnt
            end
        end
    end
    local rec = DB.sources[key]
    local gated = Store.IsGated(itemId)
    if rec then
        local n, d, q, h = Store.OwnCounts(rec, itemId, gated)
        add(out.mine, n, d, q, h, 1)
    end
    local counted = gated
    EachShared(key, function(layer, s)
        local n, d, q, h = SharedCounts(s, itemId, gated)
        add(out[layer], n, d, q, h, 1)
        if layer == "community" and HasQuestBase(s, itemId) then counted = true end
    end)
    local b = DB.baseline.src[key]
    if b and out.community.n > 0 then
        local n, d, q, h = SharedCounts(b, itemId, counted)
        add(out.community, n, d, q, h, -1)
    end
    local c = out.community
    c.n, c.d, c.q = math.max(0, c.n), math.max(0, c.d), math.max(0, c.q)
    for size, cnt in pairs(c.h) do
        if cnt <= 0 then c.h[size] = nil end
    end
    add(out.others, out.guild.n, out.guild.d, out.guild.q, out.guild.h, 1)
    add(out.others, c.n, c.d, c.q, c.h, 1)
    for _, t in pairs(out) do
        t.d = math.min(t.d, t.n)
    end
    return out
end

-- Attempts and coin of a source's shared record, without the player's own upload in the community file.
local function SharedAttempts(key, layer, s)
    local b = layer == "community" and DB.baseline.src[key]
    if not b then return s.n or 0, s.m or 0 end
    return math.max(0, (s.n or 0) - (b.n or 0)), math.max(0, (s.m or 0) - (b.m or 0))
end

-- Per-attempt coin of a source, personal against everyone else: { mine = {n, m}, others = {n, m} }.
function Store.CompareSource(key)
    local out = { mine = { n = 0, m = 0 }, others = { n = 0, m = 0 } }
    local rec = DB.sources[key]
    if rec then
        out.mine.n, out.mine.m = Store.Base(rec), rec.money or 0
    end
    EachShared(key, function(layer, s)
        local n, m = SharedAttempts(key, layer, s)
        out.others.n, out.others.m = out.others.n + n, out.others.m + m
    end)
    return out
end

-- Name in the player's language: own record, then the community name for this client's locale, then
-- a guild peer with the same locale, then any shared name.
function Store.SourceMeta(key)
    local rec = DB.sources[key]
    -- an own name saved in another client language (rec.lc) comes after the names in this one
    if rec and rec.name and rec.lc == nil then return rec.name, rec.kind end
    local kind = rec and rec.kind
    local c = DB.settings.useCommunity and Community() or nil
    local s = c and c.sources[key]
    local locale = GetLocale and GetLocale()
    local names = c and type(c.names) == "table" and c.names[locale]
    if names and names[key] then return names[key], kind or (s and s.k) or "other" end
    local fallback, fallbackKind
    for _, peer in pairs(DB.settings.useGuild and DB.peers or {}) do
        local p = peer.src and peer.src[key]
        if p and p.nm then
            if (p.lc or peer.lc) == locale then return p.nm, kind or p.k end
            fallback, fallbackKind = fallback or p.nm, fallbackKind or p.k
        end
    end
    if rec and rec.name then return rec.name, kind end
    if s and s.nm then return s.nm, kind or s.k end
    if fallback then return fallback, kind or fallbackKind end
    -- a mob recorded by npc id only (dungeons): the client's creature cache knows its name
    local npc = CreatureOf(key)
    local cached = npc and ns.CreatureName(npc)
    if cached then return cached, kind or (s and s.k) or "mob" end
    return tostring(key), kind or (s and s.k) or "other"
end

-- Level range and classification of a mob: own record, else the shared layers (lv, cl).
function Store.SourceLevel(key)
    local rec = DB.sources[key]
    if rec and rec.lmin then return rec.lmin, rec.lmax or rec.lmin, rec.cls end
    local lmin, lmax, cls
    EachShared(key, function(_, s)
        if type(s.lv) == "table" then
            lmin = math.min(lmin or s.lv[1], s.lv[1])
            lmax = math.max(lmax or s.lv[2], s.lv[2])
        end
        cls = cls or s.cl
    end)
    return lmin, lmax, cls
end

function Store.SourceBaseCombined(key)
    local n, money = 0, 0
    local rec = DB.sources[key]
    if rec then
        n = Store.Base(rec)
        money = rec.money or 0
    end
    EachShared(key, function(layer, s)
        local sn, sm = SharedAttempts(key, layer, s)
        n, money = n + sn, money + sm
    end)
    return n, money
end

-- Per-attempt summary of a source over all layers: items, stacks and coin.
function Store.SourceSummary(key)
    local n, money = Store.SourceBaseCombined(key)
    local out = { n = n, items = 0, stacks = 0, coin = n > 0 and money / n or 0 }
    if n <= 0 then return out end
    for id in pairs(Store.SourceItems(key)) do
        local d, nn, q = Store.Combined(key, id)
        if nn > 0 then
            -- an item only some attempts could give (quest items) counts per attempt of the source
            local per = math.max(n, nn)
            out.items = out.items + q / per
            out.stacks = out.stacks + d / per
        end
    end
    local mc, ca, mmin, mmax = 0, 0, nil, nil
    local function add(c)
        if not c then return end
        mc, ca = mc + (c[1] or 0), ca + (c[2] or 0)
        if c[3] then mmin = math.min(mmin or c[3], c[3]) end
        if c[4] then mmax = math.max(mmax or c[4], c[4]) end
    end
    local rec = DB.sources[key]
    if rec and rec.ca then add({ rec.mc or 0, rec.ca, rec.mmin, rec.mmax }) end
    local b = DB.baseline.src[key]
    EachShared(key, function(layer, s)
        local cm = type(s.cm) == "table" and s.cm or nil
        if cm and b and layer == "community" and type(b.cm) == "table" then
            cm =
                { math.max(0, (cm[1] or 0) - (b.cm[1] or 0)), math.max(0, (cm[2] or 0) - (b.cm[2] or 0)), cm[3], cm[4] }
        end
        add(cm)
    end)
    if ca > 0 then out.coinChance = mc / ca end
    out.coinMin, out.coinMax = mmin, mmax
    out.imax = rec and rec.imax
    return out
end

function Store.SourceItems(key)
    local ids = {}
    local rec = DB.sources[key]
    if rec then
        for id in pairs(rec.loot) do
            ids[id] = true
        end
    end
    EachShared(key, function(_, s)
        for id in pairs(type(s.l) == "table" and s.l or {}) do
            ids[id] = true
        end
    end)
    return ids
end

-- Other modules add locations that are not loot spawns (NPC sightings, vendors): fn(key, add).
local spawnProviders = {}
function Store.AddSpawnProvider(fn) spawnProviders[#spawnProviders + 1] = fn end

function Store.Spawns(key)
    local merged = {}
    local function add(sp)
        if type(sp) ~= "table" then return end
        for map, cells in pairs(sp) do
            if type(cells) == "table" then
                local m = merged[map]
                if not m then
                    m = {}
                    merged[map] = m
                end
                for cell, n in pairs(cells) do
                    m[cell] = (m[cell] or 0) + (tonumber(n) or 0)
                end
            end
        end
    end
    local rec = DB.sources[key]
    if rec then add(rec.spawns) end
    EachShared(key, function(_, s) add(s.sp) end)
    for _, fn in ipairs(spawnProviders) do
        fn(key, add)
    end
    return merged
end

-- Where a source was recorded, per zone: spawn cells and zone-only counts (instances) over all
-- layers, { [map] = count }.
function Store.ZoneCounts(key)
    local out = {}
    for map, cells in pairs(Store.Spawns(key)) do
        local w = 0
        for _, n in pairs(cells) do
            w = w + n
        end
        if w > 0 then out[map] = w end
    end
    local function add(zn)
        if type(zn) ~= "table" then return end
        for map, n in pairs(zn) do
            if type(map) == "number" then out[map] = (out[map] or 0) + (tonumber(n) or 0) end
        end
    end
    local rec = DB.sources[key]
    if rec then add(rec.zn) end
    EachShared(key, function(_, s) add(s.zn) end)
    return out
end

-- itemId -> { [sourceKey] = true } over all layers; a packed community file keeps its own index
-- (communityIndex), read per item by SourcesForItem instead of being copied in here.
local index = {}
local communityIndex
Store.indexDirty = true

function Store.RebuildIndex()
    index = {}
    sharedQuest, questNames = {}, nil
    local c = Community()
    communityIndex = DB.settings.useCommunity and CommunityIndex(c) or nil
    if communityIndex then
        for id in pairs(type(c.qi) == "table" and c.qi or {}) do
            sharedQuest[id] = true
        end
    end
    local function add(id, key)
        local t = index[id]
        if not t then
            t = {}
            index[id] = t
        end
        t[key] = true
    end
    for key, rec in pairs(DB.sources) do
        for id in pairs(rec.loot) do
            add(id, key)
        end
    end
    SharedTables(function(layer, src)
        if layer == "community" and communityIndex then return end
        for key, s in pairs(src) do
            if type(s) == "table" then
                for id in pairs(type(s.l) == "table" and s.l or {}) do
                    add(id, key)
                end
                for id in pairs(type(s.qb) == "table" and s.qb or {}) do
                    sharedQuest[id] = true
                end
            end
        end
    end)
    Store.indexDirty = false
end

-- The index follows the layer switches.
ns.On("SETTINGS_CHANGED", function(key)
    if key == nil or key == "useGuild" or key == "useCommunity" then Store.indexDirty = true end
end)

function Store.IndexAdd(itemId, key)
    if Store.indexDirty then return end
    local t = index[itemId]
    if not t then
        t = {}
        index[itemId] = t
    end
    t[key] = true
end

-- The set `own` ({ [key] = true } or nil) plus the keys of one entry of a community index (a Codec list of
-- source keys: merge.py ix, zx, rx), as a new set; `own` itself when there is no such entry.
function Store.WithPackedKeys(own, packed)
    if type(packed) ~= "string" then return own or {} end
    local out = {}
    for key in pairs(own or {}) do
        out[key] = true
    end
    local keys = ns.Codec.Deserialize(packed)
    for _, key in pairs(type(keys) == "table" and keys or {}) do
        out[key] = true
    end
    return out
end

function Store.SourcesForItem(itemId)
    if Store.indexDirty then Store.RebuildIndex() end
    return Store.WithPackedKeys(index[itemId], communityIndex and communityIndex[itemId])
end

function Store.AllItemIds()
    if Store.indexDirty then Store.RebuildIndex() end
    local ids = {}
    for id in pairs(index) do
        ids[id] = true
    end
    for id in pairs(communityIndex or {}) do
        ids[id] = true
    end
    for id in pairs(DB.items) do
        ids[id] = true
    end
    for id in pairs(DB.ah) do
        ids[id] = true
    end
    -- what the community recorded (mostly seen at the auction house) and its prices
    local c = DB.settings.useCommunity and Community()
    if c and type(c.items) == "table" then
        for id in pairs(c.items) do
            ids[id] = true
        end
    end
    for id in pairs(Store.CommunityMarket() or {}) do
        ids[id] = true
    end
    Store.TradeItemIds(ids)
    return ids
end

-- Adds what vendors sell and what recipes make or use (every layer) to the set ids; returns ids.
function Store.TradeItemIds(ids, ownOnly)
    ids = ids or {}
    for _, name in ipairs({ "Vendors", "Crafting" }) do
        local mod = ns[name]
        for _, l in ipairs(mod and mod.Layers and mod.Layers() or {}) do
            if not ownOnly or l.layer == "me" then
                for key, rec in pairs(l.t) do
                    if type(rec) == "table" then
                        if name == "Crafting" and type(key) == "number" then ids[key] = true end
                        local list = name == "Vendors" and rec.i or rec.r
                        if type(list) == "table" then
                            for id in pairs(list) do
                                if type(id) == "number" then ids[id] = true end
                            end
                        end
                    end
                end
            end
        end
    end
    return ids
end

function Store.AllSourceKeys()
    local keys = {}
    for key in pairs(DB.sources) do
        keys[key] = true
    end
    SharedTables(function(_, src)
        for key in pairs(src) do
            keys[key] = true
        end
    end)
    return keys
end

function Store.HasSource(key)
    if DB.sources[key] then return true end
    local found = false
    EachShared(key, function() found = true end)
    return found
end

-- One section of every layer that is switched on: own records first, then guild peers (`peerField`), then the
-- community file (`section`): { { layer = "me"|"guild"|"community", t = records, lc = a peer's language } }.
function Store.Layers(own, peerField, section)
    local out = { { layer = "me", t = own } }
    if DB.settings.useGuild then
        for _, peer in pairs(DB.peers) do
            if type(peer[peerField]) == "table" and not Store.IsContributor(peer.uid) then
                out[#out + 1] = { layer = "guild", t = peer[peerField], lc = peer.lc }
            end
        end
    end
    local c = Store.Community()
    if c and DB.settings.useCommunity and type(c[section]) == "table" then
        out[#out + 1] = { layer = "community", t = c[section] }
    end
    return out
end

-- ---------------------------------------------------------------- snapshots (sync / export)

local function TopCells(spawns, limit)
    local out = {}
    for map, cells in pairs(spawns or {}) do
        local arr = {}
        for cell, n in pairs(cells) do
            arr[#arr + 1] = { cell, n }
        end
        table.sort(arr, function(a, b) return a[2] > b[2] end)
        local m = {}
        for i = 1, math.min(limit, #arr) do
            m[arr[i][1]] = arr[i][2]
        end
        if next(m) then out[map] = m end
    end
    return out
end

-- Keys of a table, so a job can walk it across frames while the game adds keys (pairs cannot).
local function Keys(t)
    local keys, n = {}, 0
    for k in pairs(t) do
        n = n + 1
        keys[n] = k
    end
    return keys
end

-- Daily price history of a share string: per shared price (`ah`), its saved day string
-- ("day:mi,md,mn,mx,q,c;...") of the last `days` days, from day `since` on when that is later (a delta of the
-- same market: what its base does not have yet).
local function PriceHistory(ah, days, since, Yield)
    local out = {}
    local from = ns.Prices.Day() - days + 1
    if since and since > from then from = since end
    for _, id in ipairs(Keys(ah)) do
        out[id] = ns.Prices.DaysSince(DB.ah[id], from)
        Yield()
    end
    return out
end

-- A vendor record for a snapshot, with names and icons of the currencies its offers cost (for the website).
local function VendorSnapshot(v)
    local items, cy = {}, nil
    local known = type(DB.currencies) == "table" and DB.currencies or {}
    for id, e in pairs(v.i) do
        items[id] = { p = e.p, st = e.st, lim = e.lim, x = e.x, cu = e.cu }
        for cid in pairs(type(e.cu) == "table" and e.cu or {}) do
            local c = known[cid]
            if c then
                cy = cy or {}
                cy[cid] = { n = c.n, ic = c.ic, lc = c.lc }
            end
        end
    end
    return { nm = v.nm, lc = v.lc, sp = TopCells(v.sp, 4), i = items, cy = cy }
end

-- One part of a snapshot: Convert(record) of every record that has something to send (Convert may return nil)
-- and passes Wanted(record, id).
local function Section(records, Wanted, Convert)
    if type(records) ~= "table" then return nil end
    local out = {}
    for _, key in ipairs(Keys(records)) do
        local r = records[key]
        if r and Wanted(r, key) then out[key] = Convert(r) end
        ns.Yield()
    end
    return out
end

local function SourceSnapshot(rec, opts)
    local l, qb = SharedLoot(rec, opts.questBases)
    return {
        nm = rec.name,
        -- language of nm when it is not the snapshot's lc (saved before a language switch)
        lc = rec.lc,
        k = rec.kind,
        n = Store.Base(rec),
        m = rec.money,
        l = l,
        qb = qb,
        sp = TopCells(rec.spawns, opts.cells or 8),
        zn = type(rec.zn) == "table" and next(rec.zn) and rec.zn or nil,
        ch = rec.choice,
        rp = rec.rep,
        cm = rec.ca and { rec.mc or 0, rec.ca, rec.mmin, rec.mmax } or nil,
        lv = rec.lmin and { rec.lmin, rec.lmax or rec.lmin } or nil,
        cl = rec.cls,
        qg = rec.gid,
        qt = rec.tid,
        rq = rec.req,
        si = rec.si,
        rg = rec.rg,
    }
end

-- Item facts for the website: names in the uploader's language, levels, icons, details (Items.lua).
local ITEM_FIELDS = {
    "n",
    "ql",
    "v",
    "il",
    "rq",
    "cl",
    "sc",
    "eq",
    "ic",
    "sk",
    "bd",
    "lc",
    "iv",
    "st",
    "wd",
    "du",
    "set",
    "un",
    "us",
    "fx",
}
local function ItemSnapshot(e)
    if not e.n then return nil end
    local out = {}
    for _, field in ipairs(ITEM_FIELDS) do
        out[field] = e[field]
    end
    return out
end

local function NpcSnapshot(r)
    return {
        nm = r.nm,
        lc = r.lc,
        sp = TopCells(r.sp, 8),
        lv = r.lv,
        cl = r.cl,
        r = r.r,
        f = r.f,
        -- creature facts (Npcs.lua): type, family, abilities, objective kills, rare sightings
        ct = r.ct,
        cf = r.cf,
        ab = r.ab,
        ko = r.ko,
        ls = r.ls,
        rz = r.rz,
    }
end

local function RecipeSnapshot(r) return { pf = r.pf, mn = r.mn, mx = r.mx, r = r.r, sid = r.sid } end

-- In the recorder's language (Spells.lua).
local function SpellSnapshot(r)
    if not r.n then return nil end
    return { n = r.n, rk = r.rk, ic = r.ic, ds = r.ds, lc = r.lc }
end

-- Item sets (Sets.lua): name, item level, pieces the journal lists, bonuses.
local function SetSnapshot(r) return { n = r.n, lc = r.lc, il = r.il, i = r.i, b = r.b } end

-- What a trainer teaches (Trainers.lua).
local function TrainerSnapshot(r)
    if type(r.s) ~= "table" or not next(r.s) then return nil end
    local s = {}
    for key, e in pairs(r.s) do
        s[key] = { c = e.c, lv = e.lv, sk = e.sk, it = e.it, nm = e.nm, lc = e.lc }
    end
    return { nm = r.nm, lc = r.lc, tt = r.tt, pf = r.pf, cls = r.cls, s = s }
end

-- Latest auction prices, at most opts.ahMaxAge old. opts.ahRelevant (guild sync): only items that drop from
-- recorded sources or are farming goals, not every item of a full auction house scan.
local function AuctionSnapshot(opts, Wanted)
    local cutoff = ns.time() - (opts.ahMaxAge or 3 * 86400)
    local function Relevant(id)
        if not opts.ahRelevant then return true end
        local it = DB.items[id]
        return (it and type(it.src) == "table" and next(it.src) ~= nil) or (DB.farm.goals[id] ~= nil)
    end
    return Section(DB.ah, function(r, id)
        local last = r.last
        return last and last.t and last.t >= cutoff and last.md and Wanted(r) and Relevant(id)
    end, function(r)
        local last = r.last
        return { t = last.t, mi = last.mi, md = last.md, mn = last.mn, mx = last.mx, q = last.q }
    end)
end

-- The compact per-player snapshot (guild sync, share strings). opts.since: only records changed
-- after that revision (rv > since; records without rv count as changed). Such a snapshot is a delta
-- (v = 2, base = since) and only means something on top of the upload with that revision. Its prices are
-- complete when the market was switched after the base: uploads up to there carried another market's prices, so
-- changes of this one from before the base may never have been sent.
-- Inside a job (ns.RunJob) it yields between records; it never yields inside a live table's pairs.
function Store.Snapshot(opts)
    opts = opts or {}
    local minN = opts.minN or 1
    local since = opts.since
    local rev = DB.meta.rev
    local function Changed(r) return not since or r.rv == nil or r.rv > since end
    local switched = since and (DB.meta.marketRev or 0) > since
    local src = Section(
        DB.sources,
        function(rec) return Store.Base(rec) >= minN and Changed(rec) end,
        function(rec) return SourceSnapshot(rec, opts) end
    )
    -- Vendors, recipes, trainers and the like are facts, not counts: shared through export strings and the
    -- community file only (guild sync leaves them out to keep addon messages small).
    local vd = opts.vendors
        and Section(DB.vendors, function(v) return type(v.i) == "table" and Changed(v) end, VendorSnapshot)
    local it = opts.items and Section(DB.items, Changed, ItemSnapshot)
    local np = opts.npcs and Section(DB.npcs, Changed, NpcSnapshot)
    local rc = opts.recipes and Section(DB.recipes, Changed, RecipeSnapshot)
    local sl = opts.spells and Section(DB.spells, Changed, SpellSnapshot)
    local is = opts.sets and Section(DB.sets, Changed, SetSnapshot)
    -- website-only data (Web.lua)
    local lc = GetLocale and GetLocale() or nil
    local web = opts.web and ns.Web and ns.Web.Snapshot(Changed, ns.Yield, lc) or {}
    local tr = opts.trainers and Section(DB.trainers, Changed, TrainerSnapshot)
    local ah = opts.ah and AuctionSnapshot(opts, function(r) return switched or Changed(r) end)
    local ahSince = not switched and opts.ahSince or nil
    return {
        v = since and 2 or 1,
        base = since,
        uid = DB.meta.uid,
        rev = rev,
        t = ns.time(),
        lc = lc,
        src = src,
        ah = ah or nil,
        ahd = ah and opts.ahHistory and PriceHistory(ah, opts.ahHistory, ahSince, ns.Yield) or nil,
        vd = vd or nil,
        rc = rc or nil,
        np = np or nil,
        tr = tr or nil,
        sl = sl or nil,
        is = is or nil,
        it = it or nil,
        wq = web.wq,
        wi = web.wi,
        -- auction prices only mean something per realm and faction
        rl = ah and DB.meta.realm or nil,
        fc = ah and DB.meta.faction or nil,
    }
end

local function Num(v, maxv)
    v = tonumber(v)
    if not v or v ~= v or v < 0 or v == math.huge then return nil end
    if maxv and v > maxv then return nil end
    return v
end

-- A whole number 1..maxv, else nil.
local function PosInt(v, maxv)
    v = Num(v, maxv)
    if v and v >= 1 and v == math.floor(v) then return v end
    return nil
end

-- A table key that is an item, npc or quest id (numbers only: "5" would be another key than 5).
local function Id(key) return type(key) == "number" and PosInt(key, 1e8) or nil end

-- A map id, or a negative instance id (ns.InstanceZone), as table key.
local function MapId(key)
    if type(key) ~= "number" or key == 0 or key ~= math.floor(key) or math.abs(key) >= 1e7 then return nil end
    return key
end

-- { [map] = { [cell] = count } } with at most maxMaps maps and maxCells cells on each.
local function CleanCells(sp, maxMaps, maxCells)
    local out, maps = {}, 0
    for map, cells in pairs(type(sp) == "table" and sp or {}) do
        maps = maps + 1
        if maps > maxMaps then break end
        if MapId(map) and type(cells) == "table" then
            local m, c = {}, 0
            for cell, n in pairs(cells) do
                c = c + 1
                if c > maxCells then break end
                n = Num(n, 1e7)
                if n and type(cell) == "number" and Num(cell, 9999) and cell == math.floor(cell) then m[cell] = n end
            end
            out[map] = m
        end
    end
    return out
end

-- { lowest, highest } level, nil when it makes no sense.
local function CleanLevels(lv)
    if type(lv) ~= "table" then return nil end
    local a, b = Num(lv[1], 100), Num(lv[2], 100)
    if a and b and a >= 1 and a <= b then return { a, b } end
    return nil
end

local function Str(v)
    if type(v) ~= "string" then return nil end
    return v:sub(1, 80):gsub("|", "")
end

-- a record's own name language (Store.Localized), e.g. "deDE"
local function Locale(v)
    if LOCALE_OK(v) then return v end
    return nil
end

local CLASSIFICATIONS = { elite = true, rare = true, rareelite = true, worldboss = true }

-- npc id, or "go:<objectId>" for quests given or taken by objects
local function NpcKey(v)
    if type(v) == "number" and v > 0 and v < 1e8 and v == math.floor(v) then return v end
    if type(v) == "string" and v:match("^go:%d+$") and #v <= 20 then return v end
    return nil
end

local function ItemCounts(t, limit, maxCount)
    if type(t) ~= "table" then return nil end
    local out, c = nil, 0
    for id, n in pairs(t) do
        c = c + 1
        if c > limit then break end
        n = Num(n, maxCount)
        if Id(id) and n and n >= 1 then
            out = out or {}
            out[id] = n
        end
    end
    return out
end

local function CleanVendors(vd)
    local out, count = {}, 0
    for npc, v in pairs(vd) do
        count = count + 1
        if count > 5000 then break end
        if NpcKey(npc) and type(npc) == "number" and type(v) == "table" and type(v.i) == "table" then
            local items, c = {}, 0
            for id, e in pairs(v.i) do
                c = c + 1
                if c > 300 then break end
                local price = Id(id) and type(e) == "table" and Num(e.p, 1e9)
                if price then
                    items[id] = {
                        p = price,
                        st = Num(e.st, 1000) or 1,
                        lim = e.lim == true or nil,
                        x = ItemCounts(e.x, 5, 1e6),
                        cu = ItemCounts(e.cu, 5, 1e7),
                    }
                end
            end
            out[npc] = { nm = Str(v.nm), lc = Locale(v.lc), sp = CleanCells(v.sp, 200, 16), i = items }
        end
    end
    return out
end

-- { [id] = count } with at most `limit` entries: ids 1..maxKey (negative too with `signed`, map ids of
-- instances), counts 1..1e7; nil when none is valid.
local function Counts(t, limit, maxKey, signed)
    if type(t) ~= "table" then return nil end
    local out, c = nil, 0
    for k, n in pairs(t) do
        c = c + 1
        if c > limit then break end
        local key = type(k) == "number"
            and k == math.floor(k)
            and k ~= 0
            and math.abs(k) <= maxKey
            and (signed or k > 0)
        n = PosInt(n, 1e7)
        if key and n then
            out = out or {}
            out[k] = n
        end
    end
    return out
end

-- Quest objectives a mob's death advanced: { [questId] = { [objective] = kills } }, at most 20 quests.
local function CleanObjectiveKills(ko)
    if type(ko) ~= "table" then return nil end
    local out, n = nil, 0
    for questId, per in pairs(ko) do
        local c = Id(questId) and Counts(per, 10, 10)
        if c then
            out = out or {}
            out[questId] = c
            n = n + 1
            if n >= 20 then break end
        end
    end
    return out
end

-- Reputation changes of a source: { [factionId] = { n, v } }, n 1..1e7, |v| <= 1e9.
local function CleanReputation(rg)
    if type(rg) ~= "table" then return nil end
    local out, c = nil, 0
    for fid, e in pairs(rg) do
        c = c + 1
        if c > 20 then break end
        local n, v = type(e) == "table" and PosInt(e[1], 1e7), type(e) == "table" and tonumber(e[2])
        if Id(fid) and n and v and v == math.floor(v) and math.abs(v) <= 1e9 then
            out = out or {}
            out[fid] = { n, v }
        end
    end
    return out
end

local REACTIONS = { hostile = true, neutral = true, friendly = true }
local ROLES = { gossip = true, vendor = true, quest = true, trainer = true, taxi = true, banker = true }

local function CleanNpcs(np)
    local out, count = {}, 0
    for key, r in pairs(np) do
        count = count + 1
        if count > 20000 then break end
        if NpcKey(key) and type(r) == "table" then
            local f
            for role, v in pairs(type(r.f) == "table" and r.f or {}) do
                if ROLES[role] and v == true then
                    f = f or {}
                    f[role] = true
                end
            end
            out[key] = {
                nm = Str(r.nm),
                lc = Locale(r.lc),
                sp = CleanCells(r.sp, 8, 24),
                lv = CleanLevels(r.lv),
                cl = CLASSIFICATIONS[r.cl] and r.cl or nil,
                r = REACTIONS[r.r] and r.r or nil,
                f = f,
                ct = PosInt(r.ct, 1000),
                cf = PosInt(r.cf, 10000),
                ab = Counts(r.ab, 40, 1e8),
                ko = CleanObjectiveKills(r.ko),
                ls = PosInt(r.ls, 4e9),
                rz = Counts(r.rz, 8, 1e7, true),
            }
        end
    end
    return out
end

-- Spells (Spells.lua): name, rank, icon, description in the uploader's language.
local function CleanSpells(sl)
    local out, count = {}, 0
    for id, r in pairs(sl) do
        count = count + 1
        if count > 20000 then break end
        local okId = type(id) == "number" and id > 0 and id < 1e8 and id == math.floor(id)
        if okId and type(r) == "table" and Str(r.n) then
            local icon = Num(r.ic, 1e9)
            local ds = type(r.ds) == "string" and r.ds:sub(1, 1000):gsub("|", "") or nil
            out[id] =
                { n = Str(r.n), rk = Str(r.rk), ic = icon and icon >= 1 and icon or nil, ds = ds, lc = Locale(r.lc) }
        end
    end
    return out
end

-- A set's journal pieces (≤ 40 item ids), nil when none is valid.
local function CleanSetPieces(list)
    local out = {}
    for _, item in ipairs(type(list) == "table" and list or {}) do
        if #out >= 40 then break end
        item = PosInt(item, 1e8)
        if item then out[#out + 1] = item end
    end
    return out[1] and out or nil
end

-- A set's bonuses (≤ 10 of { p = pieces, tx = text, s = spell }), nil when none is valid.
local function CleanSetBonuses(list)
    local out = {}
    for _, x in ipairs(type(list) == "table" and list or {}) do
        if #out >= 10 then break end
        local tx = type(x) == "table" and type(x.tx) == "string" and x.tx ~= "" and (x.tx:sub(1, 250):gsub("|", ""))
        local e = type(x) == "table" and { p = PosInt(x.p, 50), s = PosInt(x.s, 1e8), tx = tx or nil } or {}
        if e.p or e.s or e.tx then out[#out + 1] = e end
    end
    return out[1] and out or nil
end

-- Item sets (Sets.lua): name, item level, journal pieces, bonuses.
local function CleanSets(is)
    local out, count = {}, 0
    for id, r in pairs(is) do
        count = count + 1
        if count > 5000 then break end
        if Id(id) and type(r) == "table" then
            local e = { n = Str(r.n), lc = Locale(r.lc), il = PosInt(r.il, 1000) }
            e.i, e.b = CleanSetPieces(r.i), CleanSetBonuses(r.b)
            if e.n or e.il or e.i or e.b then out[id] = e end
        end
    end
    return out
end

local TRAINER_KINDS = { class = true, profession = true, pet = true, general = true }

local function CleanTrainers(tr)
    local out, count = {}, 0
    for npc, r in pairs(tr) do
        count = count + 1
        if count > 5000 then break end
        if type(npc) == "number" and NpcKey(npc) and type(r) == "table" and type(r.s) == "table" then
            local s, c = {}, 0
            for key, e in pairs(r.s) do
                c = c + 1
                if c > 400 then break end
                local okKey = (type(key) == "number" and key > 0 and key < 1e8 and key == math.floor(key))
                    or (type(key) == "string" and #key <= 80 and key:match("^n:.") ~= nil)
                if okKey and type(e) == "table" then
                    local it = Num(e.it, 1e8)
                    s[type(key) == "string" and key:gsub("|", "") or key] = {
                        c = Num(e.c, 1e9),
                        lv = Num(e.lv, 100),
                        sk = Num(e.sk, 1000),
                        it = it and it >= 1 and it or nil,
                        nm = type(key) == "string" and Str(e.nm) or nil,
                        lc = type(key) == "string" and Locale(e.lc) or nil,
                    }
                end
            end
            if next(s) then
                local tt = TRAINER_KINDS[r.tt] and r.tt or "general"
                local pf = tt == "profession" and type(r.pf) == "string" and #r.pf <= 24 and r.pf:match("^%w+$")
                local cls = tt == "class" and type(r.cls) == "string" and #r.cls <= 20 and r.cls:match("^%u+$")
                out[npc] = { nm = Str(r.nm), lc = Locale(r.lc), tt = tt, pf = pf or nil, cls = cls or nil, s = s }
            end
        end
    end
    return out
end

local EFFECT_TRIGGERS = { use = true, equip = true, proc = true, learn = true }

-- Item details (Items.lua) from an untrusted snapshot, copied onto `out`.
local function CleanItemDetails(out, e)
    out.iv, out.du, out.set = Num(e.iv, 40), Num(e.du, 1000), Num(e.set, 1e6)
    out.un, out.us = Num(e.un, 100), Num(e.us, 1e7)
    if type(e.st) == "table" then
        local st, n = {}, 0
        for k, v in pairs(e.st) do
            if type(k) == "string" and #k <= 48 and k:match("^[%u%d_]+$") and type(v) == "number" then
                if v == v and math.abs(v) < 1e6 and n < 40 then
                    st[k] = v
                    n = n + 1
                end
            end
        end
        if n > 0 then out.st = st end
    end
    if type(e.wd) == "table" then
        local lo, hi, speed = Num(e.wd[1], 1e5), Num(e.wd[2], 1e5), Num(e.wd[3], 10000)
        if lo and hi and hi >= lo then out.wd = { lo, hi, speed } end
    end
    if type(e.fx) == "table" then
        local fx = {}
        for i = 1, math.min(#e.fx, 8) do
            local x = e.fx[i]
            local text = type(x) == "table" and type(x[2]) == "string" and x[2]:sub(1, 250):gsub("|", "")
            if text and text ~= "" and EFFECT_TRIGGERS[x[1]] then fx[#fx + 1] = { x[1], text } end
        end
        if #fx > 0 then out.fx = fx end
    end
end

local function CleanItems(it)
    local out, count = {}, 0
    for id, e in pairs(it) do
        count = count + 1
        if count > 50000 then break end
        if Id(id) and type(e) == "table" and Str(e.n) then
            local icon = e.ic
            if not ((type(icon) == "number" and icon > 0) or (type(icon) == "string" and #icon <= 120)) then
                icon = nil
            end
            out[id] = {
                n = Str(e.n),
                lc = Locale(e.lc),
                ql = Num(e.ql, 10),
                v = Num(e.v, 1e9),
                il = Num(e.il, 1000),
                rq = Num(e.rq, 100),
                cl = Num(e.cl, 100),
                sc = Num(e.sc, 100),
                eq = type(e.eq) == "string" and e.eq:match("^INVTYPE_[%u_]+$") and e.eq or nil,
                ic = icon,
                sk = Num(e.sk, 10000),
                bd = Num(e.bd, 10),
            }
            CleanItemDetails(out[id], e)
        end
    end
    return out
end

local function CleanRecipes(rc)
    local out, count = {}, 0
    for key, r in pairs(rc) do
        count = count + 1
        if count > 5000 then break end
        local okKey = Id(key) or (type(key) == "string" and #key <= 20 and key:match("^enchant:%d+$"))
        local reagents = type(r) == "table" and ItemCounts(r.r, 12, 1000)
        local pf = type(r) == "table" and type(r.pf) == "string" and r.pf:match("^%w+$") and #r.pf <= 24 and r.pf
        if okKey and reagents and pf then
            local mn, mx = Num(r.mn, 100) or 1, Num(r.mx, 100) or 1
            local sid = Num(r.sid, 1e8)
            out[key] = { pf = pf, mn = mn, mx = math.max(mn, mx), r = reagents, sid = sid and sid >= 1 and sid or nil }
        end
    end
    return out
end

-- Attempts of quest items (0 is valid: known to drop, never tried with the quest), at most the source's n.
local function CleanQuestBases(qb, n)
    local out, bases = nil, 0
    for id, qn in pairs(type(qb) == "table" and qb or {}) do
        bases = bases + 1
        if bases > 500 then break end
        qn = Num(qn, n)
        if Id(id) and qn then
            out = out or {}
            out[id] = qn
        end
    end
    return out
end

-- Drops per stack size, nil when they are more than the item's d drops.
local function CleanHist(hist, d)
    if type(hist) ~= "table" then return nil end
    local h, total, sizes = nil, 0, 0
    for size, cnt in pairs(hist) do
        sizes = sizes + 1
        if sizes > 50 then break end
        cnt = Num(cnt, 1e7)
        if type(size) == "number" and PosInt(size, 10000) and cnt then
            h = h or {}
            h[size] = cnt
            total = total + cnt
        end
    end
    if total > d then return nil end
    return h
end

local function CleanLoot(l, n, qb)
    local out = {}
    for id, e in pairs(type(l) == "table" and l or {}) do
        if Id(id) and type(e) == "table" then
            local d, q = Num(e[1]), Num(e[2], 1e12)
            if d and q and d <= (qb and qb[id] or n) then out[id] = { d, q, CleanHist(e[3], d) } end
        end
    end
    return out
end

local function CleanZones(zn)
    local out, zones = nil, 0
    for map, cnt in pairs(type(zn) == "table" and zn or {}) do
        zones = zones + 1
        if zones > 16 then break end
        cnt = Num(cnt, 1e7)
        if MapId(map) and cnt and cnt >= 1 then
            out = out or {}
            out[map] = cnt
        end
    end
    return out
end

-- Rewards to choose from, only of items in the cleaned loot l.
local function CleanChoices(ch, l)
    local out
    for id, v in pairs(type(ch) == "table" and ch or {}) do
        if type(id) == "number" and v == true and l[id] then
            out = out or {}
            out[id] = true
        end
    end
    return out
end

local function CleanCoin(cm)
    if type(cm) ~= "table" then return nil end
    local mc, ca = Num(cm[1], 1e7), Num(cm[2], 1e7)
    if mc and ca and mc <= ca then return { mc, ca, Num(cm[3], 1e9), Num(cm[4], 1e9) } end
    return nil
end

-- One source record, nil without attempts.
local function CleanSource(x)
    local n = Num(x.n, 1e7)
    if not n or n <= 0 then return nil end
    local qb = CleanQuestBases(x.qb, n)
    local l = CleanLoot(x.l, n, qb)
    return {
        nm = Str(x.nm),
        lc = Locale(x.lc),
        k = Str(x.k) or "other",
        n = n,
        m = Num(x.m, 1e12) or 0,
        l = l,
        qb = qb,
        sp = CleanCells(x.sp, 200, 64),
        zn = CleanZones(x.zn),
        ch = CleanChoices(x.ch, l),
        rp = (x.rp == "daily" or x.rp == "weekly") and x.rp or nil,
        cm = CleanCoin(x.cm),
        lv = CleanLevels(x.lv),
        cl = CLASSIFICATIONS[x.cl] and x.cl or nil,
        qg = NpcKey(x.qg),
        qt = NpcKey(x.qt),
        rq = ItemCounts(x.rq, 20, 1000),
        si = PosInt(x.si, 1e8),
        rg = CleanReputation(x.rg),
    }
end

-- Latest auction prices; scans from the future (a wrong clock) are left out, they would never get old.
local function CleanPrices(ah)
    local out, latest = {}, ns.time() + 86400
    for id, a in pairs(type(ah) == "table" and ah or {}) do
        local t, md = nil, nil
        if Id(id) and type(a) == "table" then
            t, md = Num(a.t, latest), Num(a.md, 1e12)
        end
        if t and md then
            out[id] =
                { t = t, mi = Num(a.mi, 1e12), md = md, mn = Num(a.mn, 1e12), mx = Num(a.mx, 1e12), q = Num(a.q, 1e12) }
        end
    end
    return out
end

-- The optional sections and what cleans them.
local CLEANERS = {
    vd = CleanVendors,
    rc = CleanRecipes,
    np = CleanNpcs,
    tr = CleanTrainers,
    sl = CleanSpells,
    is = CleanSets,
    it = CleanItems,
}

-- A record in the snapshot's own language needs no lc of its own.
local function DropOwnLocale(out)
    if not out.lc then return end
    for _, f in ipairs({ "src", "vd", "np", "tr", "sl", "is", "it", "wq", "wi" }) do
        for _, r in pairs(out[f] or {}) do
            if r.lc == out.lc then r.lc = nil end
            for _, e in pairs(f == "tr" and r.s or {}) do
                if e.lc == out.lc then e.lc = nil end
            end
        end
    end
end

-- Cleans a snapshot from an untrusted source. Returns a sanitized copy or nil, error.
function Store.ValidateSnapshot(s)
    if type(s) ~= "table" or type(s.src) ~= "table" then return nil, "bad format" end
    -- v = 2: a delta, only the records changed after revision `base` (Store.Snapshot opts.since)
    local base = s.v == 2 and PosInt(s.base, 1e12) or nil
    if s.v ~= 1 and not base then return nil, "bad format" end
    local out = {
        v = base and 2 or 1,
        base = base,
        uid = Str(s.uid) or "?",
        rev = Num(s.rev, 1e12) or 0,
        t = Num(s.t, 1e12) or 0,
        src = {},
        ah = CleanPrices(s.ah),
    }
    local count = 0
    for key, x in pairs(s.src) do
        count = count + 1
        if count > 20000 then return nil, "too many sources" end
        local okKey = Id(key) or (type(key) == "string" and #key <= 80)
        if okKey and type(x) == "table" then out.src[key] = CleanSource(x) end
    end
    for field, Clean in pairs(CLEANERS) do
        if type(s[field]) == "table" then out[field] = Clean(s[field]) end
    end
    -- website-only sections (not kept for peers)
    if ns.Web then
        local web = ns.Web.Validate(s)
        out.wq, out.wi = web.wq, web.wi
    end
    out.lc = Locale(s.lc)
    DropOwnLocale(out)
    if type(s.rl) == "string" and #s.rl <= 40 and not s.rl:find("|", 1, true) then out.rl = s.rl end
    if s.fc == "Alliance" or s.fc == "Horde" then out.fc = s.fc end
    return out
end

-- Auction prices a peer shared, {} when they were received on a character of another market.
function Store.PeerPrices(peer)
    local market = Store.Market()
    if type(peer.ah) ~= "table" or (peer.market and market and peer.market ~= market) then return {} end
    return peer.ah
end

-- The peer record of an installation (its characters and its imported strings share one uid): record, peer id.
function Store.PeerOf(uid)
    if type(uid) ~= "string" or uid == "?" then return nil end
    for id, peer in pairs(DB.peers) do
        if peer.uid == uid then return peer, id end
    end
    return nil
end

local PEER_SECTIONS = { "src", "vd", "rc", "np", "tr" }

-- Lays a delta's records over the earlier import. The records kept from that keep its language.
local function LayPeerDelta(old, clean)
    if old.lc and old.lc ~= clean.lc then
        for _, f in ipairs({ "src", "vd", "np", "tr" }) do
            for _, r in pairs(type(old[f]) == "table" and old[f] or {}) do
                if type(r) == "table" and r.lc == nil then r.lc = old.lc end
            end
        end
    end
    for _, f in ipairs(PEER_SECTIONS) do
        if clean[f] and next(clean[f]) then
            old[f] = type(old[f]) == "table" and old[f] or {}
            for k, v in pairs(clean[f]) do
                old[f][k] = v
            end
        end
    end
    if next(clean.ah) then
        local market = Store.Market()
        -- prices of another market are not mixed with these
        if type(old.ah) ~= "table" or old.market ~= market then old.ah = {} end
        for id, a in pairs(clean.ah) do
            old.ah[id] = a
        end
        old.market = market
    end
    old.lc = clean.lc or old.lc
    return old
end

function Store.ImportPeer(peerId, snap, label)
    local clean, err = Store.ValidateSnapshot(snap)
    if not clean then return false, err end
    if clean.uid == DB.meta.uid then return false, "that is your own data" end
    -- auction prices of another realm or faction would be wrong here
    local otherRealm = clean.rl and DB.meta.realm and clean.rl ~= DB.meta.realm
    local otherFaction = clean.fc and DB.meta.faction and clean.fc ~= DB.meta.faction
    if otherRealm or otherFaction then clean.ah = {} end
    local old, oldId = Store.PeerOf(clean.uid)
    if old and (old.rev or 0) > clean.rev then return false, L["you already have newer data from that player"] end
    local peer
    if clean.base then
        -- a delta only holds what changed after the import it builds on
        if not old or (old.rev or 0) < clean.base then
            return false, L["this string only holds changes; import a full share string from that player first"]
        end
        peer = LayPeerDelta(old, clean)
        peer.name = peer.name or label or peerId
    else
        peer = {
            uid = clean.uid,
            name = label or peerId,
            ah = clean.ah,
            market = Store.Market(), -- whose prices `ah` are (Store.PeerPrices)
            lc = clean.lc,
        }
        for _, f in ipairs(PEER_SECTIONS) do
            peer[f] = clean[f]
        end
    end
    peer.rev, peer.t = clean.rev, ns.time()
    -- one record per installation: counted under two names, its data would count twice
    if oldId then DB.peers[oldId] = nil end
    DB.peers[peerId] = peer
    Store.indexDirty = true
    ns.Fire("DATA_CHANGED", "peer", peerId)
    return true
end

-- ---------------------------------------------------------------- maintenance

-- Removes sources with almost no data that nothing was added to for 90 days, and old peers. Quests and objects
-- stay: one turn-in or one opened chest is all most of them ever give. `loading`: before DB_READY.
function Store.Prune(loading)
    local now = ns.time()
    local removed = 0
    for key, rec in pairs(DB.sources) do
        local keep = type(key) == "string" and (key:find("^quest:") or key:find("^go:"))
        if not keep and Store.Base(rec) < 3 and (rec.last or rec.first or now) < now - 90 * 86400 then
            for id in pairs(rec.loot) do
                local it = DB.items[id]
                if it and it.src then it.src[key] = nil end
            end
            DB.sources[key] = nil
            removed = removed + 1
        end
    end
    for id, peer in pairs(DB.peers) do
        if (peer.t or 0) < now - 30 * 86400 then DB.peers[id] = nil end
    end
    local cutoff = math.floor(now / 86400) - 60
    for day in pairs(DB.kpi.days) do
        if day < cutoff then DB.kpi.days[day] = nil end
    end
    for day in pairs(DB.kpi.act) do
        if day < cutoff then DB.kpi.act[day] = nil end
    end
    Store.indexDirty = true
    if not loading then
        Store.gen = Store.gen + 1
        ns.Fire("DATA_CHANGED", "prune")
    end
    return removed
end

function Store.Wipe()
    for k in pairs(DB) do
        DB[k] = nil
    end
    Store.Init(DB)
    WorldCodexDB = DB
    UpdateMarket()
    ns.Fire("DATA_CHANGED", "wipe")
end

return Store
