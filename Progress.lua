local _, ns = ...

-- The game side of the KPI page (UI/PageKPI.lua; the developer KPIs stay in KPI.lua): what the player
-- recorded per category against the community data, a Codex level from experience points (XP) for
-- everything recorded, tiered achievements, three weekly challenges, personal records and the rank
-- among the community's contributors. Everything is measured on the personal layer.
--
-- G.Check() measures (G.Scan: one pass over the own data with plain lookups in the community file,
-- nothing decoded), awards achievements, levels and challenges and announces them in chat
-- (settings.kpiAnnounce). It runs in the background at most every CHECK_EVERY seconds after a change,
-- never in combat, and whenever the KPI page is shown.
--
-- Saved in db.kpi (defaults in Store Normalize): ach[id][tier] = time earned; pio[category][key] = true
-- for entries recorded while the community data did not know them, and sources the community file has
-- only from the player's own upload (Pioneer, never shrinks), pioN their number; best[metric] = highest value reached; rec = personal records; act[day] = kills and attempts
-- per day (60 days); goals.done; week = this week's challenges; weekly = challenges completed; level =
-- the last announced Codex level; found / foundN = discoveries (NoteDiscovery); achInit = the first check (awards silently) has run; shared = own
-- drops in the last share string the player confirmed as uploaded (sharedAt = when); remind = { t, d } of the last upload reminder;
-- invited = day (epoch days) of the last invitation to contribute (G.Invite).
local G = {}
ns.Progress = G

local L = ns.L
local Store = ns.Store

local CHECK_EVERY = 30
local RARE_MIN_N = 30 -- observations a drop chance needs before it counts for the rarest find
G.SESSION_MIN = 900 -- gold per hour only from sessions of at least 15 minutes
G.POINTS = 10 -- achievement points per tier
local BACKFILL = 1 -- version of the one-time pass that fills the records from older data
local DAY = 86400
local KEEP_DAYS = 60
G.REMIND_DROPS = 100 -- unshared drops before the upload reminder, and the growth before the next one
G.REMIND_EVERY = DAY -- at most one upload reminder a day
local INVITE_DELAY = 20 -- seconds after login: after the message of the day (Motd.lua)
local inviteDue = false -- G.Invite runs soon: the upload reminder lets it go first
local BaselineDrops
local dirty = true
local SOUND_ACHIEVEMENT, SOUND_LEVEL = 8960, 888

-- ---------------------------------------------------------------- categories and XP

-- What the Codex counts. board = field of the community file's per-contributor summary (merge.py
-- `board`), xp = experience points per entry. Recipes and spells come by the hundred from one
-- profession or trainer window, so they give little.
G.CATS = {
    {
        id = "items",
        board = "it",
        xp = 5,
        icon = "Interface\\Icons\\INV_Misc_Bag_08",
        label = L["Looted items"],
        tip = L["Every item that drops for you is recorded with its source: loot, gather, fish and open containers."],
    },
    {
        id = "creatures",
        board = "cr",
        xp = 10,
        icon = "Interface\\Icons\\Ability_Tracking",
        label = L["Creatures"],
        tip = L["Loot the creatures you kill; empty corpses count too."],
    },
    {
        id = "gathering",
        board = "ga",
        xp = 5,
        icon = "Interface\\Icons\\Trade_Herbalism",
        label = L["Gathering & more"],
        tip = L["Herbs, veins, skinning, fishing spots, chests, pickpocketing and containers."],
    },
    {
        id = "quests",
        board = "qu",
        xp = 5,
        icon = "Interface\\GossipFrame\\AvailableQuestIcon",
        label = L["Quests"],
        tip = L["Turn in quests: their rewards and quest givers are recorded."],
    },
    {
        id = "vendors",
        board = "vd",
        xp = 10,
        icon = "Interface\\Icons\\INV_Misc_Coin_02",
        label = L["Vendors"],
        tip = L["Open a merchant window: the vendor's wares and prices are recorded."],
    },
    {
        id = "trainers",
        board = "tr",
        xp = 10,
        icon = "Interface\\Icons\\INV_Misc_Book_11",
        label = L["Trainers"],
        tip = L["Open a trainer's window: everything the trainer teaches is recorded."],
    },
    {
        id = "recipes",
        board = "rc",
        xp = 1,
        icon = "Interface\\Icons\\INV_Scroll_03",
        label = L["Recipes"],
        tip = L["Open your profession window: its recipes and reagents are recorded."],
    },
    {
        id = "spells",
        board = "sl",
        xp = 1,
        icon = "Interface\\Icons\\Spell_Holy_SealOfWisdom",
        label = L["Spells"],
        tip = L["Spells are recorded from trainers and recipes."],
    },
    {
        id = "npcs",
        board = "np",
        xp = 3,
        icon = "Interface\\Icons\\INV_Letter_02",
        label = L["NPCs"],
        tip = L["Talk to NPCs (gossip, vendors, quests, trainers, flight masters, banks): where they stand is recorded."],
    },
    {
        id = "obs",
        board = "o",
        xp = 1,
        icon = "Interface\\Icons\\INV_Misc_Note_01",
        label = L["Kills & attempts"],
        tip = L["Every looted corpse and every gathering attempt makes the drop rates surer."],
        total = true, -- a sum, not a set of entries
    },
}
local CAT = {}
for _, c in ipairs(G.CATS) do
    CAT[c.id] = c
end
G.CAT = CAT

-- XP of a set of counts ({ [category] = number }): the same for the player and for the contributors
-- in the community file's board.
function G.Xp(counts)
    local xp = 0
    for _, c in ipairs(G.CATS) do
        xp = xp + c.xp * (tonumber(counts[c.id]) or 0)
    end
    return xp
end

-- XP needed for a level: each level takes 100 XP more than the one before.
function G.XpFor(level) return 50 * level * (level - 1) end

function G.Level(xp)
    xp = math.max(0, tonumber(xp) or 0)
    local lvl = math.max(1, math.floor((1 + math.sqrt(1 + xp / 12.5)) / 2))
    while G.XpFor(lvl + 1) <= xp do
        lvl = lvl + 1
    end
    while lvl > 1 and G.XpFor(lvl) > xp do
        lvl = lvl - 1
    end
    return lvl
end

G.TITLES = {
    { level = 1, name = L["Apprentice"], icon = "Interface\\Icons\\INV_Misc_Note_01" },
    { level = 10, name = L["Journeyman"], icon = "Interface\\Icons\\INV_Scroll_03" },
    { level = 20, name = L["Expert"], icon = "Interface\\Icons\\INV_Misc_Book_08" },
    { level = 30, name = L["Artisan"], icon = "Interface\\Icons\\INV_Misc_Book_11" },
    { level = 40, name = L["Master"], icon = "Interface\\Icons\\INV_Misc_Book_09" },
    { level = 50, name = L["Grand Master"], icon = "Interface\\Icons\\INV_Crown_01" },
}

function G.Title(level)
    local t = G.TITLES[1]
    for _, e in ipairs(G.TITLES) do
        if level >= e.level then t = e end
    end
    return t
end

G.Num = ns.Num

-- ---------------------------------------------------------------- community

-- The community file when it is switched on and has data (an empty file says nothing about what is new).
local function CommunityOn()
    local c = Store.Community()
    if not c or not ns.db.settings.useCommunity then return nil end
    if (tonumber(c.generated) or 0) <= 0 or next(c.sources) == nil then return nil end
    return c
end
G.CommunityOn = CommunityOn

-- Codex category of a source: pooled sources (kind:<kind>) are not places anyone discovers.
local function SourceCat(key, kind)
    if type(key) == "string" and key:find("^kind:") then return nil end
    if kind == "mob" then return "creatures" end
    if kind == "quest" then return "quests" end
    return "gathering"
end
G.SourceCat = SourceCat

local function Size(t)
    local n = 0
    for _ in pairs(type(t) == "table" and t or {}) do
        n = n + 1
    end
    return n
end

-- What the community file knows, per category: items (the packed file's item index), spells (what
-- its trainers teach and its recipes' spells) and counts. Built once per file; reads only the plain
-- fields of packed sources.
local indexOf, index
local function CommunityIndex(c)
    if indexOf == c then return index end
    local items
    if c.packed and type(c.ix) == "table" then
        items = c.ix
    else
        items = {}
        for _, rec in pairs(c.sources) do
            if type(rec) == "table" and type(rec.l) == "table" then
                for id in pairs(rec.l) do
                    items[id] = true
                end
            end
        end
    end
    local spells = {}
    for _, t in pairs(type(c.trainers) == "table" and c.trainers or {}) do
        if type(t) == "table" and type(t.s) == "table" then
            for key in pairs(t.s) do
                if type(key) == "number" then spells[key] = true end
            end
            ns.Yield(8)
        end
    end
    for product, r in pairs(type(c.recipes) == "table" and c.recipes or {}) do
        local sid = type(r) == "table" and tonumber(r.sid) or tonumber(tostring(product):match("^enchant:(%d+)$"))
        if sid then spells[sid] = true end
        ns.Yield()
    end
    local counts = { obs = 0, creatures = 0, gathering = 0, quests = 0 }
    for key, rec in pairs(c.sources) do
        if type(rec) == "table" then
            local n = tonumber(rec.n) or 0
            counts.obs = counts.obs + n
            local cat = n > 0 and SourceCat(key, rec.k)
            if cat then counts[cat] = counts[cat] + 1 end
        end
        ns.Yield()
    end
    counts.items, counts.spells = Size(items), Size(spells)
    counts.vendors, counts.recipes = Size(c.vendors), Size(c.recipes)
    counts.trainers, counts.npcs = Size(c.trainers), 0
    for _, r in pairs(type(c.npcs) == "table" and c.npcs or {}) do
        if type(r) == "table" and ns.Npcs.HasRole(r) then counts.npcs = counts.npcs + 1 end
    end
    indexOf, index = c, { items = items, spells = spells, counts = counts }
    return index
end

-- The other contributors of the community file (its board, written by merge.py): { counts, xp } each,
-- without the player's own upload. nil when the file has no board or community data is switched off.
local boardOf, boardList
function G.Board()
    local c = Store.Community()
    if not c or not ns.db.settings.useCommunity or type(c.board) ~= "table" then return nil end
    if boardOf == c then return boardList end
    local me = ns.db.meta.uid
    local list = {}
    for uid, e in pairs(c.board) do
        if uid ~= me and type(e) == "table" then
            local counts = {}
            for _, cat in ipairs(G.CATS) do
                counts[cat.id] = tonumber(e[cat.board]) or 0
            end
            list[#list + 1] = { counts = counts, xp = G.Xp(counts) }
        end
    end
    boardOf, boardList = c, list
    return list
end

-- Place of `value` (the player's XP, or a category count with `cat`) among the contributors: rank
-- (1 = the most), the number of players including the player, and the best other value. nil without a
-- board.
function G.Rank(value, cat)
    local list = G.Board()
    if not list or #list == 0 then return nil end
    local ahead, top = 0, 0
    for _, e in ipairs(list) do
        local v = cat and e.counts[cat] or e.xp
        if v > value then ahead = ahead + 1 end
        if v > top then top = v end
    end
    return ahead + 1, #list + 1, top
end

-- ---------------------------------------------------------------- measuring

local function Has(t, key) return type(t) == "table" and t[key] ~= nil end

-- Days in a row with recorded data: the current run (ending today, or yesterday before today's first
-- data) and the longest run in the kept days.
local function Streaks(days, today)
    local cur, d = 0, today
    if not days[d] then d = d - 1 end
    while days[d] do
        cur = cur + 1
        d = d - 1
    end
    local longest, run = 0, 0
    for day = today - KEEP_DAYS, today do
        if days[day] then
            run = run + 1
            if run > longest then longest = run end
        else
            run = 0
        end
    end
    return cur, longest
end

-- Drops in the own data (every item looted, each drop once) and in the part of it the community file
-- already has (db.baseline, the player's upload).
function G.OwnDrops()
    local d = 0
    for _, rec in pairs(ns.db.sources) do
        for _, l in pairs(rec.loot) do
            d = d + (tonumber(l.d) or 0)
        end
    end
    return d
end

-- Drop pairs in the own data: an item that dropped from a source, counted once however often it dropped.
function G.OwnPairs()
    local n = 0
    for _, rec in pairs(ns.db.sources) do
        if Store.Base(rec) > 0 then
            for _, l in pairs(rec.loot) do
                if (tonumber(l.d) or 0) > 0 then n = n + 1 end
            end
        end
    end
    return n
end

BaselineDrops = function()
    local d = 0
    for _, b in pairs(ns.db.baseline.src) do
        for _, e in pairs(type(b.l) == "table" and b.l or {}) do
            d = d + (type(e) == "table" and tonumber(e[1]) or 0)
        end
    end
    return d
end

-- The player confirmed in the export window that a share string was uploaded: the drops it carried
-- (`drops`, counted when it was built; default: all own drops) count as shared, so the upload reminder
-- waits for new ones (the community file takes some time to include an upload).
function G.NoteShared(drops)
    local kpi = ns.db.kpi
    kpi.shared = math.max(tonumber(kpi.shared) or 0, tonumber(drops) or G.OwnDrops())
    kpi.sharedAt = ns.time()
    dirty = true
end

-- One pass over the player's own data. Returns the stats every view reads: own[category] and
-- new[category] (not in the community file; for obs: not uploaded yet), comm[category] (nil without
-- community data), total[category] (yours, guild and community together, each entry once) and the
-- metrics of the achievements. New pioneer finds are saved on the way.
function G.Scan()
    local db = ns.db
    local kpi = db.kpi
    local c = CommunityOn()
    local idx = c and CommunityIndex(c)
    local own, new = {}, {}
    for _, cat in ipairs(G.CATS) do
        own[cat.id], new[cat.id] = 0, 0
    end
    local mine = {} -- category -> { [key] = true }: the own entries, for the totals
    for _, cat in ipairs(G.CATS) do
        mine[cat.id] = {}
    end
    -- known = the community file has it; sole = it has it only from the player's own upload
    local function Add(cat, key, known, sole)
        own[cat] = own[cat] + 1
        mine[cat][key] = true
        if not idx then return end
        if not known then new[cat] = new[cat] + 1 end
        if not known or sole then
            local set = kpi.pio[cat]
            if not set then
                set = {}
                kpi.pio[cat] = set
            end
            if not set[key] then
                set[key] = true
                kpi.pioN = (kpi.pioN or 0) + 1
            end
        end
    end
    local zones = {}
    local function Zones(sp)
        if type(sp) ~= "table" then return end
        for map in pairs(sp) do
            zones[map] = true
        end
    end

    for id, it in pairs(db.items) do
        if type(it) == "table" and type(it.src) == "table" and next(it.src) ~= nil then
            Add("items", id, idx and idx.items[id] ~= nil)
        end
    end
    local coin, obs, gathers = 0, 0, 0
    for key, rec in pairs(db.sources) do
        local n = Store.Base(rec)
        obs = obs + n
        coin = coin + (tonumber(rec.money) or 0)
        local cat = n > 0 and SourceCat(key, rec.kind)
        if cat == "gathering" then gathers = gathers + n end
        if cat then
            local shared, b = c and c.sources[key], db.baseline.src[key]
            Add(
                cat,
                key,
                shared ~= nil,
                shared ~= nil and b ~= nil and (tonumber(shared.n) or 0) <= (tonumber(b.n) or 0)
            )
        end
        Zones(rec.spawns)
        Zones(rec.zn)
    end
    local uploaded = 0
    for _, b in pairs(db.baseline.src) do
        uploaded = uploaded + (tonumber(b.n) or 0)
    end
    local drops = G.OwnDrops()
    own.obs = obs
    new.obs = idx and math.max(0, obs - uploaded) or 0
    for npc, v in pairs(db.vendors or {}) do
        if type(v) == "table" and type(v.i) == "table" then
            Add("vendors", npc, Has(c and c.vendors, npc))
            Zones(v.sp)
        end
    end
    for npc, t in pairs(db.trainers or {}) do
        if type(t) == "table" and type(t.s) == "table" and next(t.s) ~= nil then
            Add("trainers", npc, Has(c and c.trainers, npc))
        end
    end
    for key, r in pairs(db.recipes or {}) do
        if type(r) == "table" then Add("recipes", key, Has(c and c.recipes, key)) end
    end
    for id, sp in pairs(db.spells or {}) do
        if type(sp) == "table" and sp.n then Add("spells", id, idx and idx.spells[id] ~= nil) end
    end
    for key, r in pairs(db.npcs or {}) do
        if type(r) == "table" and ns.Npcs.HasRole(r) then
            Add("npcs", key, Has(c and c.npcs, key))
            Zones(r.sp)
        end
    end

    -- Totals: every entry of a category in the layers that are switched on (yours, what guild members
    -- shared, the community file), each counted once; kills and attempts are summed.
    local extra, seen = {}, {}
    for _, cat in ipairs(G.CATS) do
        extra[cat.id], seen[cat.id] = 0, {}
    end
    local function Other(cat, key, inCommunity)
        if mine[cat][key] or inCommunity or seen[cat][key] then return end
        seen[cat][key] = true
        extra[cat] = extra[cat] + 1
    end
    local function Each(t) return pairs(type(t) == "table" and t or {}) end
    local guildObs = 0
    Store.SharedTables(function(layer, src, peer)
        if layer ~= "guild" then return end
        for key, x in pairs(src) do
            if type(x) == "table" then
                local n = tonumber(x.n) or 0
                guildObs = guildObs + n
                local cat = n > 0 and SourceCat(key, x.k)
                if cat then Other(cat, key, Has(c and c.sources, key)) end
                for id, e in Each(x.l) do
                    if type(e) == "table" and (tonumber(e[1]) or 0) > 0 then
                        Other("items", id, idx and idx.items[id] ~= nil)
                    end
                end
            end
        end
        for npc, v in Each(peer.vd) do
            if type(v) == "table" then Other("vendors", npc, Has(c and c.vendors, npc)) end
        end
        for npc, t in Each(peer.tr) do
            if type(t) == "table" then
                Other("trainers", npc, Has(c and c.trainers, npc))
                for key in Each(t.s) do
                    if type(key) == "number" then Other("spells", key, idx and idx.spells[key] ~= nil) end
                end
            end
        end
        for key, r in Each(peer.rc) do
            if type(r) == "table" then
                Other("recipes", key, Has(c and c.recipes, key))
                local sid = tonumber(r.sid) or tonumber(tostring(key):match("^enchant:(%d+)$"))
                if sid then Other("spells", sid, idx and idx.spells[sid] ~= nil) end
            end
        end
        for key, r in Each(peer.np) do
            if type(r) == "table" and ns.Npcs.HasRole(r) then Other("npcs", key, Has(c and c.npcs, key)) end
        end
    end)
    local total = {}
    for _, cat in ipairs(G.CATS) do
        local id = cat.id
        if cat.total then
            -- the community sums include the player's upload
            total[id] = own[id] + (idx and math.max(0, idx.counts[id] - uploaded) or 0) + guildObs
        else
            total[id] = (idx and idx.counts[id] + new[id] or own[id]) + extra[id]
        end
    end

    local best = kpi.best
    local function Best(k, v)
        if v > (best[k] or 0) then best[k] = v end
        return best[k] or v
    end
    local cur, longest = Streaks(kpi.days, math.floor(ns.time() / DAY))
    local s = {
        own = own,
        new = new,
        total = total,
        comm = idx and idx.counts or nil,
        community = c ~= nil,
        uploaded = uploaded,
        drops = drops,
        -- drops not shared yet: neither in the community file (baseline) nor in a share string built since
        unshared = math.max(0, drops - math.max(BaselineDrops(), tonumber(kpi.shared) or 0)),
        zones = Best("zones", Size(zones)),
        coin = Best("coin", coin),
        prices = Best("prices", Size(db.ah)),
        peers = Best("peers", Size(db.peers)),
        streak = cur,
        longest = Best("streak", longest),
        contributor = Best("contributor", Store.IsContributor(db.meta.uid) and 1 or 0),
        pioneer = kpi.pioN or 0,
        finds = (kpi.pioN or 0) - Size(kpi.pio.recipes) - Size(kpi.pio.spells),
        gathers = gathers,
        found = kpi.foundN or 0,
        goals = kpi.goals.done,
        gph = kpi.rec.gph and kpi.rec.gph.v or 0,
        rare = kpi.rec.rare and kpi.rec.rare.p or nil,
        weekly = kpi.weekly,
    }
    s.xp = G.Xp(own)
    s.level = G.Level(s.xp)
    return s
end

-- Value of a metric: a category count or one of the stats.
function G.Metric(s, name)
    if CAT[name] then return s.own[name] end
    return s[name]
end

-- ---------------------------------------------------------------- achievements

-- Tiered achievements; desc has the tier's threshold as %s, note (optional) explains the measure.
-- lower = lower values are better (a drop chance), fmt = how the threshold reads ("coin", "pct", else a
-- number), farming = only with the farming features on, auction = not for Self-Found characters.
G.ACH = {
    {
        id = "collector",
        metric = "items",
        icon = "Interface\\Icons\\INV_Misc_Bag_08",
        name = L["Collector"],
        desc = L["Loot %s different items."],
        tiers = { 25, 100, 250, 500, 1000, 2500 },
    },
    {
        id = "bestiary",
        metric = "creatures",
        icon = "Interface\\Icons\\Ability_Tracking",
        name = L["Bestiary"],
        desc = L["Record the loot of %s different creatures."],
        tiers = { 10, 50, 150, 400, 1000 },
    },
    {
        id = "gatherer",
        metric = "gathering",
        icon = "Interface\\Icons\\Trade_Herbalism",
        name = L["Gatherer"],
        desc = L["Record %s gathering spots, chests or containers."],
        tiers = { 10, 50, 150, 400 },
    },
    {
        id = "questlog",
        metric = "quests",
        icon = "Interface\\GossipFrame\\AvailableQuestIcon",
        name = L["Quest Chronicler"],
        desc = L["Record the rewards of %s quests."],
        tiers = { 10, 50, 150, 400, 1000 },
    },
    {
        id = "merchant",
        metric = "vendors",
        icon = "Interface\\Icons\\INV_Misc_Coin_02",
        name = L["Merchant's Friend"],
        desc = L["Record the wares of %s vendors."],
        tiers = { 5, 25, 75, 200 },
    },
    {
        id = "student",
        metric = "trainers",
        icon = "Interface\\Icons\\INV_Misc_Book_11",
        name = L["Eager Student"],
        desc = L["Record what %s trainers teach."],
        tiers = { 3, 10, 30, 75 },
    },
    {
        id = "recipes",
        metric = "recipes",
        icon = "Interface\\Icons\\INV_Scroll_03",
        name = L["Recipe Book"],
        desc = L["Record %s recipes."],
        tiers = { 25, 100, 300, 800 },
    },
    {
        id = "spells",
        metric = "spells",
        icon = "Interface\\Icons\\Spell_Holy_SealOfWisdom",
        name = L["Spellbook"],
        desc = L["Record %s spells."],
        tiers = { 25, 100, 300, 800 },
    },
    {
        id = "socialite",
        metric = "npcs",
        icon = "Interface\\Icons\\INV_Letter_02",
        name = L["Well Connected"],
        desc = L["Talk to %s NPCs."],
        tiers = { 10, 50, 150, 400 },
    },
    {
        id = "statistician",
        metric = "obs",
        icon = "Interface\\Icons\\INV_Misc_Note_01",
        name = L["Statistician"],
        desc = L["Count %s kills and gathering attempts."],
        tiers = { 100, 1000, 5000, 20000, 100000 },
    },
    {
        id = "pioneer",
        metric = "pioneer",
        icon = "Interface\\Icons\\INV_Misc_Spyglass_02",
        name = L["Pioneer"],
        desc = L["Record %s entries the community data did not know yet."],
        note = L["Counts everything you recorded while the community data did not have it yet, and sources it has only from your own upload. It stays counted when the community catches up."],
        tiers = { 1, 10, 50, 200, 1000 },
    },
    {
        id = "explorer",
        metric = "zones",
        icon = "Interface\\Icons\\INV_Misc_Map_01",
        name = L["Explorer"],
        desc = L["Record data in %s zones."],
        tiers = { 5, 15, 30, 60 },
    },
    {
        id = "treasure",
        metric = "coin",
        fmt = "coin",
        icon = "Interface\\Icons\\Racial_Dwarf_FindTreasure",
        name = L["Treasure Hunter"],
        desc = L["Loot %s in coin."],
        tiers = { 100000, 1000000, 10000000, 100000000 },
    },
    {
        id = "lucky",
        metric = "rare",
        fmt = "pct",
        lower = true,
        icon = "Interface\\Icons\\INV_Misc_Gift_01",
        name = L["Lucky Find"],
        desc = L["Loot an item with a drop chance below %s."],
        note = L["The chance when you found the item, from at least 30 observations; quest rewards do not count."],
        tiers = { 0.05, 0.01, 0.002 },
    },
    {
        id = "dedicated",
        metric = "longest",
        icon = "Interface\\Icons\\INV_Misc_PocketWatch_01",
        name = L["Dedicated"],
        desc = L["Record data on %s days in a row."],
        tiers = { 3, 7, 14, 30 },
    },
    {
        id = "contributor",
        metric = "contributor",
        icon = "Interface\\Icons\\INV_Misc_Book_09",
        name = L["Contributor"],
        desc = L["Be part of the community data that comes with the addon."],
        note = L["Upload your share string (/wcx upload): once the community data with it comes with an update, this is yours."],
        tiers = { 1 },
    },
    {
        id = "team",
        metric = "peers",
        icon = "Interface\\Icons\\Spell_Holy_PrayerOfHealing02",
        name = L["Team Player"],
        desc = L["Exchange data with %s guild or group members."],
        tiers = { 1, 3, 10 },
    },
    {
        id = "market",
        metric = "prices",
        auction = true,
        icon = "Interface\\Icons\\INV_Misc_Coin_01",
        name = L["Market Watcher"],
        desc = L["Record auction prices of %s items."],
        tiers = { 100, 1000, 5000 },
    },
    {
        id = "goals",
        metric = "goals",
        farming = true,
        icon = "Interface\\Icons\\Ability_Hunter_SniperShot",
        name = L["Goal Getter"],
        desc = L["Reach %s farming goals."],
        tiers = { 1, 5, 25, 100 },
    },
    {
        id = "goldrush",
        metric = "gph",
        fmt = "coin",
        farming = true,
        icon = "Interface\\Icons\\INV_Misc_Coin_04",
        name = L["Gold Rush"],
        desc = L["Farm %s per hour in one session of 15 minutes or more."],
        tiers = { 50000, 200000, 500000, 1000000, 2500000 },
    },
    {
        id = "weekly",
        metric = "weekly",
        icon = "Interface\\Icons\\Spell_Nature_TimeStop",
        name = L["Diligent"],
        desc = L["Complete %s weekly challenges."],
        tiers = { 1, 5, 15, 40 },
    },
}
local ACH = {}
for _, def in ipairs(G.ACH) do
    ACH[def.id] = def
end
G.ACH_BY_ID = ACH

-- The achievement of each Codex category (for the Codex tab).
G.CAT_ACH = {
    items = "collector",
    creatures = "bestiary",
    gathering = "gatherer",
    quests = "questlog",
    vendors = "merchant",
    trainers = "student",
    recipes = "recipes",
    spells = "spells",
    npcs = "socialite",
    obs = "statistician",
}

function G.Visible(def)
    if def.auction and ns.SelfFound() then return false end
    return not def.farming or ns.FarmingOn()
end

local ROMAN = { "I", "II", "III", "IV", "V", "VI", "VII", "VIII" }

function G.TierName(def, tier)
    if #def.tiers <= 1 or not tier or tier < 1 then return def.name end
    return def.name .. " " .. (ROMAN[tier] or tostring(tier))
end

function G.Format(def, v)
    if v == nil then return "-" end
    if def.fmt == "coin" then return ns.Coin(v) end
    if def.fmt == "pct" then
        if v < 0.01 then return string.format("%.2f%%", v * 100) end
        return ns.Pct(v)
    end
    return G.Num(v)
end

function G.TierText(def, tier) return string.format(def.desc, G.Format(def, def.tiers[tier] or def.tiers[#def.tiers])) end

-- Number of tiers a value has reached.
local function Reached(def, v)
    if type(v) ~= "number" then return 0 end
    local t = 0
    for i, th in ipairs(def.tiers) do
        local ok
        if def.lower then
            ok = v > 0 and v <= th
        else
            ok = v >= th
        end
        if not ok then break end
        t = i
    end
    return t
end

-- What the KPI page shows of an achievement: tier = tiers earned, next = the next threshold (nil when
-- all are earned), frac = progress towards it (0..1), last = when the latest tier was earned.
function G.State(def, s)
    local v = G.Metric(s, def.metric)
    local earned = ns.db.kpi.ach[def.id] or {}
    local tier, last = 0, nil
    for i = 1, #def.tiers do
        if earned[i] then
            tier = i
            if not last or earned[i] > last then last = earned[i] end
        end
    end
    local nextTh = def.tiers[tier + 1]
    local frac
    if not nextTh then
        frac = 1
    elseif type(v) ~= "number" or v <= 0 then
        frac = 0
    elseif def.lower then
        frac = math.min(1, nextTh / v)
    else
        frac = math.min(1, v / nextTh)
    end
    return { def = def, value = v, tier = tier, next = nextTh, frac = frac, last = last, earned = earned }
end

-- Achievement points earned and possible (visible achievements only).
function G.Points()
    local tiers, allTiers = 0, 0
    for _, def in ipairs(G.ACH) do
        if G.Visible(def) then
            local earned = ns.db.kpi.ach[def.id] or {}
            for i = 1, #def.tiers do
                allTiers = allTiers + 1
                if earned[i] then tiers = tiers + 1 end
            end
        end
    end
    return tiers * G.POINTS, allTiers * G.POINTS, tiers, allTiers
end

local function Announce(text, sound)
    if not ns.db.settings.kpiAnnounce then return end
    ns.Print(text)
    if sound and PlaySound then pcall(PlaySound, sound) end
end

-- Saves every tier reached and not yet earned; returns them as { def, tier }.
local function Award(s)
    local kpi = ns.db.kpi
    local now = ns.time()
    local got = {}
    for _, def in ipairs(G.ACH) do
        if G.Visible(def) then
            local reached = Reached(def, G.Metric(s, def.metric))
            for i = 1, reached do
                local earned = kpi.ach[def.id]
                if not (earned and earned[i]) then
                    if not earned then
                        earned = {}
                        kpi.ach[def.id] = earned
                    end
                    earned[i] = now
                    got[#got + 1] = { def = def, tier = i }
                end
            end
        end
    end
    return got
end

-- ---------------------------------------------------------------- weekly challenges

-- Kills and attempts a day needs to count for the "busy" challenge.
local BUSY_DAY = 100

-- Days of a week that pass a test.
local function DaysInWeek(week, test)
    local first = week * 7 - 3
    local n = 0
    for day = first, first + 6 do
        if test(day) then n = n + 1 end
    end
    return n
end

-- Three challenges a week (from Monday 00:00 UTC), one from each group: playing, discovering, people
-- and quests. Every group moves on by one challenge a week, so none comes twice in a row, and a
-- challenge that returns has its next target. metric = a stat whose growth during the week counts;
-- inWeek(week) = the week's value itself. Recipes and spells come by the hundred from one window, so no
-- challenge counts them.
G.WEEKLY = {
    {
        { id = "obs", metric = "obs", targets = { 600, 800, 1000 }, text = L["Count %d kills or gathering attempts"] },
        {
            id = "busy",
            inWeek = function(week)
                return DaysInWeek(week, function(day) return (ns.db.kpi.act[day] or 0) >= BUSY_DAY end)
            end,
            targets = { 3, 4, 5 },
            text = L["Count 100 kills or gathering attempts a day on %d days"],
        },
        {
            id = "drops",
            metric = "drops",
            targets = { 500, 750, 1000 },
            text = L["Collect %d drops, known ones count too"],
        },
        {
            id = "gathers",
            metric = "gathers",
            targets = { 100, 150, 200 },
            text = L["Gather, skin, fish or open containers %d times"],
        },
        {
            id = "days",
            inWeek = function(week)
                return DaysInWeek(week, function(day) return ns.db.kpi.days[day] end)
            end,
            targets = { 5, 6 },
            text = L["Record data on %d different days"],
        },
        { id = "goals", metric = "goals", targets = { 3, 4, 5 }, farming = true, text = L["Reach %d farming goals"] },
    },
    {
        { id = "items", metric = "items", targets = { 40, 50, 60 }, text = L["Loot %d new items"] },
        {
            id = "finds",
            metric = "finds",
            targets = { 25, 35, 50 },
            community = true,
            text = L["Record %d entries the community data does not know yet (without recipes and spells)"],
        },
        {
            id = "creatures",
            metric = "creatures",
            targets = { 30, 40, 50 },
            text = L["Record the loot of %d new creatures"],
        },
        {
            id = "gathering",
            metric = "gathering",
            targets = { 10, 12, 15 },
            text = L["Record %d new gathering spots, chests or containers"],
        },
        {
            id = "found",
            metric = "found",
            targets = { 5, 6, 8 },
            community = true, -- the known sources are switched off with it
            text = L["Record %d sources that are still to discover (zone pages, /wcx here)"],
        },
    },
    {
        {
            id = "vendors",
            metric = "vendors",
            targets = { 15, 20, 25 },
            text = L["Record the wares of %d new vendors"],
        },
        { id = "npcs", metric = "npcs", targets = { 30, 40, 50 }, text = L["Talk to %d new NPCs"] },
        { id = "quests", metric = "quests", targets = { 15, 20, 25 }, text = L["Record the rewards of %d new quests"] },
    },
}
local WEEKLY = {}
for _, group in ipairs(G.WEEKLY) do
    for _, def in ipairs(group) do
        WEEKLY[def.id] = def
    end
end

local function WeekOf(t) return math.floor((t / DAY + 3) / 7) end
G.WeekOf = WeekOf
function G.WeekStart(week) return (week * 7 - 3) * DAY end

-- The week's challenges as { def, target }: one of each group's challenges that apply to the player.
function G.WeekPicks(week)
    local out = {}
    for _, group in ipairs(G.WEEKLY) do
        local pool = {}
        for _, def in ipairs(group) do
            if (not def.farming or ns.FarmingOn()) and (not def.community or CommunityOn()) then
                pool[#pool + 1] = def
            end
        end
        local def = pool[week % #pool + 1]
        local round = math.floor(week / #pool)
        out[#out + 1] = { def = def, target = def.targets[round % #def.targets + 1] }
    end
    return out
end

local function WeekValue(s, def, week)
    if def.inWeek then return def.inWeek(week) end
    return tonumber(G.Metric(s, def.metric)) or 0
end

-- Starts a new week when one began (the challenges, their targets and the values they count from are
-- kept for the week; a saved week without targets is from before they varied and starts over), counts
-- the progress and completes challenges. Fills s.week = { {def, target, progress, done} } and s.weekEnds.
local function Weekly(s)
    local kpi = ns.db.kpi
    local w = WeekOf(ns.time())
    local week = kpi.week
    if type(week) ~= "table" or week.id ~= w or type(week.target) ~= "table" then
        week = { id = w, ids = {}, target = {}, base = {}, done = {} }
        for _, pick in ipairs(G.WeekPicks(w)) do
            local def = pick.def
            week.ids[#week.ids + 1] = def.id
            week.target[def.id] = pick.target
            week.base[def.id] = def.inWeek and 0 or WeekValue(s, def, w)
        end
        kpi.week = week
    end
    local list = {}
    for _, id in ipairs(week.ids) do
        local def, target = WEEKLY[id], week.target[id]
        if def and target then
            local progress = math.max(0, WeekValue(s, def, w) - (week.base[id] or 0))
            if progress >= target and not week.done[id] then
                week.done[id] = ns.time()
                kpi.weekly = (kpi.weekly or 0) + 1
                Announce(
                    string.format(L["Weekly challenge complete: %s"], string.format(def.text, target)),
                    SOUND_ACHIEVEMENT
                )
            end
            -- a completed challenge stays full, also when the counted value falls again
            list[#list + 1] = {
                def = def,
                target = target,
                progress = week.done[id] and target or progress,
                done = week.done[id],
            }
        end
    end
    s.week = list
    s.weekEnds = G.WeekStart(w + 1)
    s.weekly = kpi.weekly
end

-- First finds the website confirmed (merge.py --firsts): { it, cr, np } or nil.
function G.Firsts()
    local c = CommunityOn() and Store.Community()
    local e = c and type(c.firsts) == "table" and c.firsts[ns.db.meta.uid]
    return type(e) == "table" and e or nil
end

function G.ChallengeText(e) return string.format(e.def.text, e.target) end

-- ---------------------------------------------------------------- the check

-- Reminds in chat to upload once enough drops are not in the community data yet (settings.uploadReminder):
-- at most once a day, and again only after another REMIND_DROPS; an upload (the count falls) starts over.
local function RemindUpload(s)
    if inviteDue or not ns.db.settings.uploadReminder or not ns.UPLOAD_URL then return end
    local kpi = ns.db.kpi
    local last = kpi.remind
    if last and s.unshared < (tonumber(last.d) or 0) then
        kpi.remind = nil
        last = nil
    end
    if s.unshared < G.REMIND_DROPS then return end
    if last then
        if s.unshared < (tonumber(last.d) or 0) + G.REMIND_DROPS then return end
        if ns.time() - (tonumber(last.t) or 0) < G.REMIND_EVERY then return end
    end
    kpi.remind = { t = ns.time(), d = s.unshared }
    ns.Print(
        string.format(
            L["You have recorded %d drops that are not in the community data yet. Type /wcx upload and upload the text at %s to share them."],
            s.unshared,
            ns.UPLOAD_URL
        )
    )
end

-- At login, at most once a day (account-wide): tells a player who never contributed how many drop pairs
-- they could add (settings.uploadReminder). Quiet once they are in the community file or confirmed an
-- upload; from then on RemindUpload speaks up about new drops. Without a community file nobody can tell.
function G.Invite()
    inviteDue = false
    local db = ns.db
    if not db or not db.settings.uploadReminder or not ns.UPLOAD_URL then return end
    local kpi = db.kpi
    if kpi.sharedAt or not Store.Community() or Store.IsContributor(db.meta.uid) then return end
    local now = ns.time()
    local today = math.floor(now / DAY)
    if kpi.invited == today then return end
    local count = G.OwnPairs()
    if count == 0 then return end
    kpi.invited = today
    -- stands in for today's upload reminder
    kpi.remind = { t = now, d = G.OwnDrops() }
    ns.Print(
        "|cffffd100"
            .. string.format(
                L["You have not contributed to the community data yet. Drop pairs you could add: %d!"],
                count
            )
            .. "|r"
    )
    ns.Print(
        string.format(
            L["Every upload helps: type /wcx upload, copy your share string and paste it at %s. No account needed, and your character's name is not in it."],
            ns.UPLOAD_URL
        )
    )
end

ns.RegisterEvent("PLAYER_LOGIN", function()
    inviteDue = true
    ns.After(INVITE_DELAY, G.Invite)
end)

function G.Check()
    dirty = false
    local kpi = ns.db.kpi
    local s = G.Scan()
    Weekly(s)
    local got = Award(s)
    local first = not kpi.achInit
    if first then
        -- the first check finds what was recorded before this feature: one line instead of many
        kpi.achInit = true
        if #got > 0 then
            Announce(
                string.format(
                    L["%d achievements unlocked from the data you recorded so far: see the KPIs tab of /wcx."],
                    #got
                )
            )
        end
    else
        for _, e in ipairs(got) do
            Announce(
                string.format(
                    L["Achievement earned: %s (%s, +%d points)"],
                    G.TierName(e.def, e.tier),
                    G.TierText(e.def, e.tier),
                    G.POINTS
                ),
                SOUND_ACHIEVEMENT
            )
        end
    end
    if first or not kpi.level then
        kpi.level = math.max(kpi.level or 0, s.level)
    elseif s.level > kpi.level then
        kpi.level = s.level
        Announce(string.format(L["Codex level %d reached: %s"], s.level, G.Title(s.level).name), SOUND_LEVEL)
    end
    RemindUpload(s)
    s.points, s.maxPoints, s.tiers, s.allTiers = G.Points()
    G.last = s
    return s
end

local function MarkDirty() dirty = true end
for _, ev in ipairs({
    "DATA_CHANGED",
    "KILL",
    "ATTEMPT",
    "GOALS_CHANGED",
    "GOAL_REACHED",
    "SESSION_END",
    "PRICES_UPDATED",
    "SETTINGS_CHANGED",
}) do
    ns.On(ev, MarkDirty)
end

-- ---------------------------------------------------------------- records

local function Records() return ns.db.kpi.rec end

-- A looted item: the most valuable loot (auction value, else vendor price, times the stack) and the
-- rarest find (lowest combined drop chance with enough observations; quest rewards are no finds).
local function NoteFind(key, rec, itemId, qty, t)
    local R = Records()
    local value = (ns.Prices.UnitValue(itemId) or 0) * qty
    if value > 0 and value > (R.loot and R.loot.v or 0) then
        R.loot = { v = value, item = itemId, q = qty, key = key, t = t }
    end
    if rec.kind == "quest" then return end
    local d, n = Store.Combined(key, itemId)
    if n >= RARE_MIN_N and d > 0 then
        local p = d / n
        if not R.rare or p < R.rare.p then R.rare = { p = p, item = itemId, key = key, n = n, t = t } end
    end
end

-- Something from a zone page's "To discover" tab: a known source (Known.lua) nobody had recorded, or a
-- known item nobody had seen drop from it. kpi.found = own sources already counted, foundN = how many
-- discoveries there were (the weekly challenge).
local function NoteDiscovery(key, items)
    local kpi = ns.db.kpi
    local known = ns.Known.ItemsOf(key)
    local new = not kpi.found[key]
    kpi.found[key] = true
    if not known then return end
    local what
    for _, id in ipairs(known) do
        if items[id] and Store.Combined(key, id) == 1 then what = what or ns.ItemName(id, true) end
    end
    if not what then
        if not new then return end
        local shared = false
        Store.EachShared(key, function() shared = true end)
        if shared then return end
    end
    kpi.foundN = (kpi.foundN or 0) + 1
    local name = tostring(ns.Lookup.Name(key))
    Announce(string.format(L["New for the codex: %s"], what and (what .. " · " .. name) or name))
end

ns.On("LOOT", function(key, rec, items)
    if type(items) ~= "table" or type(rec) ~= "table" then return end
    NoteDiscovery(key, items)
    local now = ns.time()
    for id, e in pairs(items) do
        NoteFind(key, rec, id, type(e) == "table" and tonumber(e.q) or 1, now)
    end
end)

-- Kills and gathering attempts per day, and the busiest day.
local function Activity()
    local kpi = ns.db.kpi
    local day = math.floor(ns.time() / DAY)
    local n = (kpi.act[day] or 0) + 1
    kpi.act[day] = n
    local R = kpi.rec
    if n > (R.day and R.day.v or 0) then R.day = { v = n, day = day } end
end
ns.On("KILL", Activity)
ns.On("ATTEMPT", function(_, rec)
    if type(rec) == "table" and rec.kind ~= "mob" then Activity() end
end)

-- A finished farming session: best gold per hour (sessions of SESSION_MIN or longer), most valuable,
-- most kills, longest.
local function NoteSession(s)
    local R = Records()
    local secs = (s.last or 0) - (s.start or 0)
    local t = s.last or ns.time()
    local function Keep(field, v, extra)
        if v > 0 and v > (R[field] and R[field].v or 0) then
            local r = { v = v, t = t, start = s.start, secs = secs }
            for k, x in pairs(extra or {}) do
                r[k] = x
            end
            R[field] = r
        end
    end
    if secs >= G.SESSION_MIN then Keep("gph", ns.Farm.GoldPerHour(s)) end
    Keep("sval", (s.value or 0) + (s.money or 0))
    Keep("skills", s.kills or 0)
    Keep("slen", secs)
end
ns.On("SESSION_END", NoteSession)

-- A farming goal reached: counted, and the fastest one (from setting it to reaching it) kept.
local function NoteGoal(itemId, g)
    local kpi = ns.db.kpi
    kpi.goals.done = kpi.goals.done + 1
    if g.t and g.done and g.done >= g.t then
        local secs = g.done - g.t
        local R = kpi.rec
        if not R.goal or secs < R.goal.v then R.goal = { v = secs, item = itemId, target = g.target, t = g.done } end
    end
end
ns.On("GOAL_REACHED", NoteGoal)

-- Once: records from the data recorded before they were kept (finished sessions, reached goals, the
-- best finds among the own drops: the largest stack seen at today's prices, the lowest combined drop
-- chance). The finds walk every own drop with its combined rate, so they run as a background job; its
-- flag is only set when it finished (a logout during it repeats it, which changes nothing).
local function Backfill()
    local db = ns.db
    local kpi = db.kpi
    if (kpi.init or 0) < BACKFILL then
        kpi.init = BACKFILL
        for _, s in ipairs(db.farm.hist) do
            NoteSession(s)
        end
        for itemId, g in pairs(db.farm.goals) do
            if type(g) == "table" and g.done then NoteGoal(itemId, g) end
        end
    end
    if (kpi.initFinds or 0) >= BACKFILL then return end
    local keys = {}
    for key in pairs(db.sources) do
        keys[#keys + 1] = key
    end
    ns.RunJob("progressBackfill", function()
        for _, key in ipairs(keys) do
            local rec = db.sources[key]
            if rec then
                local finds = {}
                for id, l in pairs(rec.loot) do
                    if (l.d or 0) > 0 then
                        local stack = 1
                        for size in pairs(type(l.h) == "table" and l.h or {}) do
                            if size > stack then stack = size end
                        end
                        finds[#finds + 1] = { id = id, q = stack }
                    end
                end
                for _, e in ipairs(finds) do
                    NoteFind(key, rec, e.id, e.q, rec.last or ns.time())
                end
            end
            ns.Yield()
        end
    end, function(ok)
        if ok then kpi.initFinds = BACKFILL end
    end)
end

G.Records = Records

ns.On("DB_READY", function(db)
    local kpi = db.kpi
    local n = 0
    for _, set in pairs(kpi.pio) do
        for _ in pairs(type(set) == "table" and set or {}) do
            n = n + 1
        end
    end
    kpi.pioN = n
    if type(kpi.found) ~= "table" then
        -- sources recorded before discoveries were counted are none
        kpi.found = {}
        for key in pairs(db.sources) do
            kpi.found[key] = true
        end
    end
    Backfill()
    ns.Every(CHECK_EVERY, function()
        if not dirty or ns.InCombat() then return end
        -- the first look through the community file takes several frames
        ns.RunJob("progress", function()
            local c = CommunityOn()
            if c then CommunityIndex(c) end
        end, function(ok)
            if ok then G.Check() end
        end)
    end)
end)

return G
