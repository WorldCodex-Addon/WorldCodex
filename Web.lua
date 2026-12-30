local _, ns = ...

-- Website-only data: facts the addon itself does not show, collected for the website and shared only in
-- export strings (snapshot sections wq, wi; docs/interface.md §3.5.12). They live apart from the
-- addon's own data in db.web, so they can be dropped from the saved file once they are uploaded
-- (Web.Drop; the website keeps every earlier upload and merge.py carries dropped records over).
--   db.web.q[questId] = { lc, nm, hd, tx = { d, o, p, c }, ob = { { t, n, tx } }, xp = { xp, playerLevel },
--                         lg = { lv dl sg fq tg el ty ta rm mo xp rw ch cu rs qg qt si rq sp } }
--   (nm, hd, lg: quests in the log, also those never turned in; see "quests in the log" below)
--   db.web.i[itemId]  = { lc, ur = { line }, sx = { [suffixId] = drops }, sn = { [suffixId] = name } }
-- Mob facts (type, family, abilities) and which mob advanced a quest's kill objective are shown by the
-- addon itself: they live in the NPC records (Npcs.lua, snapshot np); this file only links the kills.
-- Every record carries rv (Store.Mark): deltas send what changed, the drop keeps what was not uploaded.
-- lc = language of a record's texts (always set on records with texts; snapshots send it when it differs).
local Web = {}
ns.Web = Web

local L = ns.L
local Store = ns.Store

local MAX_TEXT = 2000 -- quest texts
local MAX_LINE = 250 -- objective and requirement lines
local MAX_NAME = 80
local MAX_OBJECTIVES = 10
local MAX_LINES = 8 -- requirement lines per item
local MAX_SUFFIXES = 40
local MAX_COUNT = 1e7
-- a monster objective that advanced is linked to the mob that died this many seconds before / after it
local LINK_BEFORE, LINK_AFTER = 5, 3
local SECTIONS = { q = "wq", i = "wi" } -- db.web section -> snapshot section
Web.SECTIONS = SECTIONS
local FIELDS = { q = { "nm", "hd", "tx", "ob", "xp", "lg" }, i = { "ur", "sx", "sn" } }
local TEXTS = { q = { "nm", "hd", "tx", "ob" }, i = { "ur", "sn" } } -- fields in the record's language

local function Db() return ns.db and ns.db.web end

local function Locale()
    local lc = GetLocale and GetLocale()
    return type(lc) == "string" and lc or nil
end

local function Rec(section, key)
    local t = Db()[section]
    local r = t[key]
    if not r then
        r = {}
        t[key] = r
    end
    return r
end

-- Texts of a record saved in another client language are dropped before texts of this one are added.
local function Localize(r, section)
    local lc = Locale()
    if r.lc == lc then return end
    for _, f in ipairs(TEXTS[section]) do
        r[f] = nil
    end
    r.lc = lc
end

-- r[f] = v when it differs; true when it changed.
local function Put(r, f, v)
    local Ser = ns.Codec.Serialize
    if Ser(r[f] == nil and false or r[f]) == Ser(v == nil and false or v) then return false end
    r[f] = v
    return true
end

local function Bump(t, key, limit) return ns.Bump(t, key, limit, MAX_COUNT) end

local function Int(v, max)
    v = tonumber(v)
    if v and v == math.floor(v) and v >= 1 and v <= max then return v end
    return nil
end

-- The first `max` bytes of a text, not ending inside a UTF-8 character.
local function Cut(text, max)
    if #text <= max then return text end
    while max > 0 and text:byte(max + 1) >= 128 and text:byte(max + 1) < 192 do
        max = max - 1
    end
    return text:sub(1, max)
end

local function Escape(s) return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")) end

-- Plain text of a client string: colour codes and pipes removed, trimmed, the player's own name replaced by
-- the client's placeholder $N (quest texts greet the player by name; no character name leaves the game).
local function Clean(text, max)
    text = ns.Plain(text)
    if type(text) ~= "string" then return nil end
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|", "")
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then return nil end
    local me = ns.Call(UnitName, "player")
    if type(me) == "string" and #me > 1 then
        -- as a word of its own (also with a genitive s): a player named "Al" must not turn "Also" into "$Nso"
        for _, s in ipairs({ "s", "" }) do
            text = text:gsub("%f[%w\128-\255]" .. Escape(me) .. s .. "%f[^%w\128-\255]", "$N" .. s)
        end
    end
    return Cut(text, max)
end
Web.Clean = Clean

-- ---------------------------------------------------------------- quests

local function NoteTexts(questId, texts)
    questId = ns.Plain(questId)
    if type(questId) ~= "number" or questId <= 0 or not Db() or not next(texts) then return end
    local r = Rec("q", questId)
    Localize(r, "q")
    local tx = r.tx or {}
    local changed = false
    for f, v in pairs(texts) do
        if tx[f] ~= v then
            tx[f] = v
            changed = true
        end
    end
    if changed then
        r.tx = tx
        Store.Mark(r)
    end
end

local function Read(fn) return fn and Clean(ns.Call(fn), MAX_TEXT) or nil end

-- accept dialog: description and objective text
function Web.OnDetail() NoteTexts(GetQuestID and GetQuestID(), { d = Read(GetQuestText), o = Read(GetObjectiveText) }) end

-- lg facts of a quest: the fields of `facts` that are set replace the saved ones (a later read that misses
-- one keeps the earlier value).
local function NoteFacts(questId, facts)
    if type(questId) ~= "number" or questId <= 0 or not Db() or not next(facts) then return end
    local r = Rec("q", questId)
    local lg = r.lg or {}
    local changed = false
    for f, v in pairs(facts) do
        if Put(lg, f, v) then changed = true end
    end
    if changed then
        r.lg = lg
        Store.Mark(r)
    end
end

-- hand-in dialog: what the quest giver says while the quest is not done, who takes it, what it asks for
function Web.OnProgress()
    local questId = ns.Plain(GetQuestID and GetQuestID())
    NoteTexts(questId, { p = Read(GetProgressText) })
    local req = ns.Quests.RequiredItems()
    NoteFacts(questId, { qt = ns.Quests.NpcKey(), rq = next(req) and req or nil })
end

-- reward window: completion text
function Web.OnComplete() NoteTexts(GetQuestID and GetQuestID(), { c = Read(GetRewardText) }) end

-- QUEST_TURNED_IN(questID, xpReward, moneyReward): the largest XP reward seen (it shrinks at higher player
-- levels), with the player's level then. Coin is counted with the quest's source record.
function Web.OnTurnedIn(questId, xp)
    questId, xp = ns.Plain(questId), tonumber(ns.Plain(xp))
    if type(questId) ~= "number" or questId <= 0 or not xp or xp <= 0 or not Db() then return end
    local r = Rec("q", questId)
    if r.xp and r.xp[1] >= xp then return end
    r.xp = { math.floor(xp), ns.Call(UnitLevel, "player") }
    Store.Mark(r)
end

-- ---------------------------------------------------------------- quests in the log

-- Everything the client tells about a quest while it is in the log, so the website knows quests nobody turned
-- in yet: title (nm) and log header (hd, the zone or category) in the record's language, and in lg the
-- language-neutral facts: level, difficulty level, suggested group, frequency, tag, quest type, time limit,
-- required and reward money, reward XP with the player's level, reward and choice items, currencies, spells,
-- and from the accept window giver, start item and position (Quests.Start). Rewards are read once per quest
-- and session (again after REWARD_RETRY while an item was not loaded yet, at most REWARD_TRIES times).
-- The log is read at login and /reload (PLAYER_ENTERING_WORLD), on every log change, and again after
-- RETRY_READ while rewards are still to be read: quests that just sit in the log change nothing.
local REWARD_RETRY, REWARD_TRIES, RETRY_READ = 30, 5, 15
local rewardsRead = {} -- questId -> true (done) or { t = GetTime() of the last incomplete read, n = reads }

-- Plain returns of a call, or an empty table when it failed.
local function Returns(fn, ...)
    if not fn then return {} end
    local r = { pcall(fn, ...) }
    if not r[1] then return {} end
    local out = {}
    for i = 2, table.maxn(r) do
        out[i - 1] = ns.Plain(r[i])
    end
    return out
end

-- { [itemId] = count } of the selected quest's reward ("reward") or choice ("choice") items; complete = false
-- while an item is not loaded yet.
local function LogItems(kind, count, info)
    local out, complete = nil, true
    for i = 1, tonumber(count) or 0 do
        local r = Returns(info, i)
        local id = ns.ItemIdFromLink(ns.Call(GetQuestLogItemLink, kind, i)) or Int(r[6], 1e8)
        if id then
            out = out or {}
            out[id] = Int(r[3], 1e4) or 1
        else
            complete = false
        end
    end
    return out, complete
end

-- Whether a quest frame shows the selected quest now (reading rewards selects other quests for a moment).
local function LogShown()
    for _, name in ipairs({ "WorldMapFrame", "QuestLogFrame", "QuestMapFrame", "QuestLogPopupDetailFrame" }) do
        local f = _G[name]
        if type(f) == "table" and f.IsShown and f:IsShown() then return true end
    end
    return false
end

-- Reward facts of one quest. The classic reward functions read the selected quest: it is selected for the
-- read and the player's selection put back.
local function ReadRewards(questId)
    local api = C_QuestLog
    local select, selected = api.SetSelectedQuest, ns.Call(api.GetSelectedQuest)
    if select and selected ~= questId then ns.Call(select, questId) end
    local rw, rwDone = LogItems(
        "reward",
        ns.Call(GetNumQuestLogRewards, questId),
        function(i) return GetQuestLogRewardInfo(i, questId) end
    )
    local ch, chDone = LogItems("choice", ns.Call(GetNumQuestLogChoices, questId, false), GetQuestLogChoiceInfo)
    local facts = {
        rw = rw,
        ch = ch,
        mo = Int(ns.Call(GetQuestLogRewardMoney, questId), 1e10),
        rm = Int(ns.Call(api.GetRequiredMoney, questId), 1e10),
    }
    local xp = Int(ns.Call(GetQuestLogRewardXP, questId), 1e7)
    if xp then facts.xp = { xp, Int(ns.Call(UnitLevel, "player"), 100) } end
    local index = ns.Call(api.GetLogIndexForQuestID, questId)
    local text = index and Returns(GetQuestLogQuestText, index) or {}
    if select and selected ~= questId and type(selected) == "number" then ns.Call(select, selected) end
    local currencies = ns.Call(api.GetQuestRewardCurrencies, questId)
    for _, c in ipairs(type(currencies) == "table" and currencies or {}) do
        local id, n = Int(ns.Plain(c.currencyID), 1e6), Int(ns.Plain(c.totalRewardAmount), 1e7)
        if id and n then
            facts.cu = facts.cu or {}
            facts.cu[id] = n
        end
    end
    local spells = ns.Call(C_QuestInfoSystem and C_QuestInfoSystem.GetQuestRewardSpells, questId)
    for _, id in ipairs(type(spells) == "table" and spells or {}) do
        id = Int(ns.Plain(id), 1e8)
        if id then
            facts.rs = facts.rs or {}
            facts.rs[#facts.rs + 1] = id
        end
    end
    return facts, rwDone and chDone, { d = Clean(text[1], MAX_TEXT), o = Clean(text[2], MAX_TEXT) }
end

-- Facts of a quest the log lists at `info` (C_QuestLog.GetInfo; nil for quests under a collapsed header).
local function LogFacts(questId, info)
    local api = C_QuestLog
    info = type(info) == "table" and info or {}
    local tag = ns.Call(api.GetQuestTagInfo, questId)
    tag = type(tag) == "table" and tag or {}
    local facts = {
        lv = ns.Quests.Level(questId),
        dl = Int(ns.Call(api.GetQuestDifficultyLevel, questId), 100),
        sg = Int(ns.Call(api.GetSuggestedGroupSize, questId), 40) or Int(ns.Plain(info.suggestedGroup), 40),
        fq = Int(ns.Plain(info.frequency), 10),
        tg = Int(ns.Plain(tag.tagID), 1e6),
        el = ns.Plain(tag.isElite) == true and 1 or nil,
        ty = Int(ns.Call(api.GetQuestType, questId), 1e6),
        ta = Int(ns.Call(api.GetTimeAllowed, questId), 1e6),
    }
    local start = ns.Quests.Start(questId)
    if start then
        facts.qg, facts.si = start.gid, start.si
        if start.map and start.x then facts.sp = { [start.map] = { [Store.CellKey(start.x, start.y)] = 1 } } end
    end
    return facts
end

-- Whether the rewards of a quest may be read now: not done yet, not too soon after an incomplete read, and
-- nothing that a changed selection would disturb (combat, an open quest frame or world map).
local function RewardsDue(questId, now)
    local last = rewardsRead[questId]
    if last == true or (last and now - last.t < REWARD_RETRY) then return false end
    return not LogShown() and not ns.InCombat()
end

-- Returns true while the quest's rewards still have to be read (a later read is needed).
local function NoteLogQuest(questId, info, header, now)
    local r = Rec("q", questId)
    local title = Clean(ns.Call(C_QuestLog.GetTitleForQuestID, questId) or (info and ns.Plain(info.title)), MAX_NAME)
    if not title then ns.Call(C_QuestLog.RequestLoadQuestByID, questId) end
    if title or header then
        Localize(r, "q")
        local changed = Put(r, "nm", title or r.nm)
        if Put(r, "hd", header or r.hd) then changed = true end
        if changed then Store.Mark(r) end
    end
    local facts = LogFacts(questId, info)
    if RewardsDue(questId, now) then
        local rewards, complete, texts = ReadRewards(questId)
        for f, v in pairs(rewards) do
            facts[f] = v
        end
        local tries = (type(rewardsRead[questId]) == "table" and rewardsRead[questId].n or 0) + 1
        rewardsRead[questId] = (complete or tries >= REWARD_TRIES) or { t = now, n = tries }
        -- the log's description and objective text, for quests accepted before the addon saw the accept window
        local tx = r.tx or {}
        NoteTexts(questId, { d = not tx.d and texts.d or nil, o = not tx.o and texts.o or nil })
    end
    NoteFacts(questId, facts)
    return rewardsRead[questId] ~= true
end

-- Headers of the listed log entries: { [questId] = { info, header } }.
local function LogEntries()
    local api = C_QuestLog
    local out, header = {}, nil
    local shown = tonumber(ns.Call(api.GetNumQuestLogEntries)) or 0
    for i = 1, shown do
        local info = ns.Call(api.GetInfo, i)
        if type(info) == "table" then
            if ns.Plain(info.isHeader) then
                header = Clean(ns.Plain(info.title), MAX_NAME)
            else
                local questId = ns.Plain(info.questID)
                if type(questId) == "number" then out[questId] = { info = info, header = header } end
            end
        end
    end
    return out
end

-- Objectives of a quest in the log: { t = type, n = required, tx = text without the count }. Nothing is
-- saved while a text is not loaded yet.
local function NoteObjectives(questId, list)
    local ob = {}
    for i, o in ipairs(list) do
        if i > MAX_OBJECTIVES then break end
        o = ns.Plain(o)
        if type(o) ~= "table" then return end
        local text = Clean(ns.Quests.ObjectiveName(ns.Plain(o.text)), MAX_LINE)
        if not text then return end
        local t, n = ns.Plain(o.type), tonumber(ns.Plain(o.numRequired))
        ob[i] = {
            t = type(t) == "string" and t:sub(1, 20) or nil,
            n = n and n >= 1 and n <= MAX_COUNT and math.floor(n) or nil,
            tx = text,
        }
    end
    if not ob[1] then return end
    local r = Rec("q", questId)
    Localize(r, "q")
    if Put(r, "ob", ob) then Store.Mark(r) end
end

local progress = {} -- questId -> { [objective] = fulfilled } of its monster objectives at the last read
local advanced = {} -- { t, q, i }: monster objectives that advanced, waiting to be linked to a death
local readDue, resolvePending = nil, false -- GetTime() of the next log read

local function LinkKill(questId, index, npcId)
    if ns.Npcs then ns.Npcs.NoteObjectiveKill(npcId, questId, index) end
end

-- The mob that died around moment t, if only one kind of mob did.
local function KillerAt(t) return ns.Collector.OnlyKillBetween(t - LINK_BEFORE, t + LINK_AFTER) end

-- Objectives that advanced at least LINK_AFTER ago are linked to their mob; younger ones wait.
local function ResolveLinks()
    resolvePending = false
    local now, waiting = GetTime(), {}
    for _, a in ipairs(advanced) do
        if now - a.t < LINK_AFTER - 0.05 then
            waiting[#waiting + 1] = a
        else
            local npc = KillerAt(a.t)
            if npc then LinkKill(a.q, a.i, npc) end
        end
    end
    advanced = waiting
    if advanced[1] then
        resolvePending = true
        ns.After(LINK_AFTER, ResolveLinks)
    end
end

local MAX_STEP = 20 -- kills one read can add to an objective

-- Remembers the counts of a quest's monster objectives and notes those that rose since the last read.
local function TrackProgress(questId, list, now)
    local before, after = progress[questId] or {}, {}
    for i, o in ipairs(list) do
        o = ns.Plain(o)
        local n = type(o) == "table" and ns.Plain(o.type) == "monster" and tonumber(ns.Plain(o.numFulfilled))
        if n then
            after[i] = n
            for _ = 1, before[i] and math.min(n - before[i], MAX_STEP) or 0 do
                advanced[#advanced + 1] = { t = now, q = questId, i = i }
            end
        end
    end
    progress[questId] = after
end

-- Objectives of every quest in the log, and which monster objectives advanced since the last read.
function Web.ReadLog()
    readDue = nil
    local api = C_QuestLog
    if not (Db() and api and api.GetQuestObjectives and ns.Quests) then return end
    local now = GetTime()
    local entries = api.GetInfo and LogEntries() or {}
    local pending = false
    for _, questId in ipairs(ns.Quests.LogQuestIds() or {}) do
        local list = ns.Call(api.GetQuestObjectives, questId)
        if type(list) == "table" then
            NoteObjectives(questId, list)
            TrackProgress(questId, list, now)
        end
        local e = entries[questId]
        if NoteLogQuest(questId, e and e.info, e and e.header, now) then pending = true end
        ns.Yield(32)
    end
    if advanced[1] and not resolvePending then
        resolvePending = true
        ns.After(LINK_AFTER, ResolveLinks)
    end
    if pending then Web.ScheduleRead(RETRY_READ) end
end

-- /worldcodex diag quests: every quest in the log, what the client returns for it and what was recorded.
function Web.Diagnose()
    local api = C_QuestLog
    if not (api and Db() and ns.Quests) then return { "quest log: no C_QuestLog" } end
    local ids, all = ns.Quests.LogQuestIds()
    local counts = Returns(api.GetNumQuestLogEntries)
    local shown, total = counts[1], counts[2]
    local out = {
        string.format(
            "quest log: %s entries, %s quests, %d ids read%s",
            tostring(shown),
            tostring(total),
            #(ids or {}),
            all and "" or " (not all listed)"
        ),
    }
    for _, questId in ipairs(ids or {}) do
        local r = Db().q[questId] or {}
        local lg, done = r.lg or {}, rewardsRead[questId]
        local fields = {}
        for f in pairs(lg) do
            fields[#fields + 1] = f
        end
        table.sort(fields)
        out[#out + 1] = string.format(
            "%d %s (log index %s): rewards %s, choices %s, reward read %s; recorded nm=%s hd=%s lg={%s}",
            questId,
            tostring(ns.Call(api.GetTitleForQuestID, questId)),
            tostring(ns.Call(api.GetLogIndexForQuestID, questId)),
            tostring(ns.Call(GetNumQuestLogRewards, questId)),
            tostring(ns.Call(GetNumQuestLogChoices, questId, false)),
            done == true and "read" or (done and ("tried " .. done.n)) or "not yet",
            tostring(r.nm),
            tostring(r.hd),
            table.concat(fields, " ")
        )
    end
    return out
end

function Web.ScheduleRead(delay)
    local due = GetTime() + (delay or 0.5)
    if readDue and readDue <= due then return end
    -- an earlier read replaces a later one: kills are linked by the time the objective advanced
    readDue = due
    ns.After(delay or 0.5, function()
        if readDue == due then ns.RunJob("questLog", Web.ReadLog) end
    end)
end

-- A mob the player killed died (Collector): its quest objectives may have advanced.
function Web.NoteDeath() Web.ScheduleRead(1) end

-- ---------------------------------------------------------------- items

-- Requirement lines of an item's tooltip ("Classes: ...", "Requires Tailoring (150)", ...; Items.lua).
function Web.NoteRequirements(itemId, lines)
    local db = Db()
    if type(itemId) ~= "number" or not db then return end
    local r = db.i[itemId]
    if not (lines or (r and r.ur)) then return end
    r = r or Rec("i", itemId)
    Localize(r, "i")
    if Put(r, "ur", lines) then Store.Mark(r) end
end

-- Random suffix of an item link ("item:id:enchant:gem1:gem2:gem3:gem4:suffix:..."): item id, suffix id.
function Web.SuffixOf(link)
    link = ns.Plain(link)
    if type(link) ~= "string" then return nil end
    local id, suffix = link:match("item:(%d+):[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:(%-?%d+)")
    suffix = tonumber(suffix)
    if not suffix or suffix == 0 then return nil end
    return tonumber(id), suffix
end

-- A looted item: its random suffix ("... of the Bear") is counted, with the item's name with that suffix.
function Web.NoteLink(link, name)
    local id, suffix = Web.SuffixOf(link)
    if not id or not Db() then return end
    local r = Rec("i", id)
    Localize(r, "i")
    r.sx = r.sx or {}
    if not Bump(r.sx, suffix, MAX_SUFFIXES) then return end
    name = Clean(name or ns.Plain(link):match("%[(.-)%]"), MAX_NAME)
    if name then
        r.sn = r.sn or {}
        r.sn[suffix] = name
    end
    Store.Mark(r)
end

-- ---------------------------------------------------------------- sharing and dropping

local function Keys(t)
    local out = {}
    for k in pairs(t) do
        out[#out + 1] = k
    end
    return out
end

-- Snapshot sections wq, wi of the records Changed(r) accepts (Store.Snapshot opts.web).
function Web.Snapshot(Changed, Yield, lc)
    local out = {}
    local db = Db()
    if not db then return out end
    for section, name in pairs(SECTIONS) do
        local t, records = nil, db[section]
        for _, key in ipairs(Keys(records)) do
            local r = records[key]
            if r and Changed(r) then
                local e = { lc = r.lc ~= lc and r.lc or nil }
                for _, f in ipairs(FIELDS[section]) do
                    e[f] = r[f]
                end
                if next(e) then
                    t = t or {}
                    t[key] = e
                end
            end
            Yield()
        end
        out[name] = t
    end
    return out
end

-- Revision up to which this installation's data is on the website: its upload in the community file, or the
-- last share string the player confirmed as uploaded (export window).
function Web.UploadedRev() return math.max(Store.DeltaBase() or 0, tonumber(ns.db.meta.uploaded) or 0) end

-- A record without a revision was never part of an upload.
local function Uploaded(r, rev) return r.rv ~= nil and r.rv <= rev end

-- Records in total and how many of them are uploaded.
function Web.Counts()
    local rev, total, uploaded = Web.UploadedRev(), 0, 0
    for section in pairs(SECTIONS) do
        for _, r in pairs(Db()[section]) do
            total = total + 1
            if Uploaded(r, rev) then uploaded = uploaded + 1 end
        end
    end
    return total, uploaded
end

-- Drops the uploaded records (all = every record, also those not uploaded yet). Returns dropped, kept.
function Web.Drop(all)
    local rev = Web.UploadedRev()
    local dropped, kept = 0, 0
    for section in pairs(SECTIONS) do
        local records = Db()[section]
        for _, key in ipairs(Keys(records)) do
            if all or Uploaded(records[key], rev) then
                records[key] = nil
                dropped = dropped + 1
            else
                kept = kept + 1
            end
        end
    end
    if dropped > 0 then
        Store.gen = Store.gen + 1
        ns.db.meta.webDropped = true -- an item without requirement lines may have had some (Gear.lua)
    end
    return dropped, kept
end

-- Drops the uploaded records and says so (options, export window, /wcx web drop).
function Web.DropUploaded()
    local dropped, kept = Web.Drop(false)
    return string.format(L["Dropped %d uploaded website records; %d not uploaded yet are kept."], dropped, kept)
end

-- One line about the website data (options, /wcx web).
function Web.Status()
    local total, uploaded = Web.Counts()
    return string.format(L["Website data: %d records, %d of them uploaded."], total, uploaded)
end

-- ---------------------------------------------------------------- validation (Store.ValidateSnapshot)

local function Text(v, max)
    if type(v) ~= "string" or v == "" then return nil end
    return (Cut(v, max):gsub("|", ""))
end

local function Counts(t, limit, maxKey)
    if type(t) ~= "table" then return nil end
    local out, c = nil, 0
    for k, n in pairs(t) do
        c = c + 1
        if c > limit then break end
        local key = type(k) == "number" and k == math.floor(k) and k ~= 0 and math.abs(k) <= maxKey and k or nil
        n = Int(n, MAX_COUNT)
        if key and n then
            out = out or {}
            out[key] = n
        end
    end
    return out
end

local function Lines(t, limit, max)
    if type(t) ~= "table" then return nil end
    local out
    for i = 1, limit do
        local s = Text(t[i], max)
        if not s then break end
        out = out or {}
        out[i] = s
    end
    return out
end

-- { [id] = n } with ids 1..1e8 and counts 1..maxCount.
local function IdCounts(t, limit, maxCount)
    if type(t) ~= "table" then return nil end
    local out, c = nil, 0
    for id, n in pairs(t) do
        c = c + 1
        if c > limit then break end
        n = Int(n, maxCount)
        if type(id) == "number" and Int(id, 1e8) and n then
            out = out or {}
            out[id] = n
        end
    end
    return out
end

-- npc id, or "go:<objectId>" for quests given or taken by objects
local function NpcKey(v)
    if Int(v, 1e8) then return Int(v, 1e8) end
    if type(v) == "string" and #v <= 20 and v:match("^go:%d+$") then return v end
    return nil
end

-- { [mapId] = { [cell] = n } }, at most 4 maps and 4 cells each
local function Spots(t)
    if type(t) ~= "table" then return nil end
    local out, c = nil, 0
    for map, cells in pairs(t) do
        c = c + 1
        if c > 4 then break end
        local m, k = nil, 0
        for cell, n in pairs(type(map) == "number" and Int(map, 1e7) and type(cells) == "table" and cells or {}) do
            k = k + 1
            if k > 4 then break end
            n = Int(n, MAX_COUNT)
            if type(cell) == "number" and cell == math.floor(cell) and cell >= 0 and cell <= 9999 and n then
                m = m or {}
                m[cell] = n
            end
        end
        if m then
            out = out or {}
            out[map] = m
        end
    end
    return out
end

local function IdList(t, limit)
    if type(t) ~= "table" then return nil end
    local out
    for i = 1, limit do
        local id = Int(t[i], 1e8)
        if not id then break end
        out = out or {}
        out[i] = id
    end
    return out
end

local function CleanFacts(lg)
    if type(lg) ~= "table" then return nil end
    local xp = type(lg.xp) == "table" and Int(lg.xp[1], 1e7) and { Int(lg.xp[1], 1e7), Int(lg.xp[2], 100) } or nil
    local out = {
        lv = Int(lg.lv, 100),
        dl = Int(lg.dl, 100),
        sg = Int(lg.sg, 40),
        fq = Int(lg.fq, 10),
        tg = Int(lg.tg, 1e6),
        el = lg.el == 1 and 1 or nil,
        ty = Int(lg.ty, 1e6),
        ta = Int(lg.ta, 1e6),
        rm = Int(lg.rm, 1e10),
        mo = Int(lg.mo, 1e10),
        xp = xp,
        rw = IdCounts(lg.rw, 10, 1e4),
        ch = IdCounts(lg.ch, 10, 1e4),
        cu = IdCounts(lg.cu, 10, 1e7),
        rs = IdList(lg.rs, 10),
        qg = NpcKey(lg.qg),
        qt = NpcKey(lg.qt),
        si = Int(lg.si, 1e8),
        rq = IdCounts(lg.rq, 20, 1000),
        sp = Spots(lg.sp),
    }
    return next(out) and out or nil
end

local function Locale5(v) return type(v) == "string" and v:match("^%a%a%a%a$") and v or nil end

local CLEAN = {
    q = function(e)
        local tx
        if type(e.tx) == "table" then
            for _, f in ipairs({ "d", "o", "p", "c" }) do
                local s = Text(e.tx[f], MAX_TEXT)
                if s then
                    tx = tx or {}
                    tx[f] = s
                end
            end
        end
        local ob
        if type(e.ob) == "table" then
            for i = 1, MAX_OBJECTIVES do
                local o = e.ob[i]
                if type(o) ~= "table" then break end
                ob = ob or {}
                ob[i] = {
                    t = type(o.t) == "string" and o.t:match("^%a+$") and o.t:sub(1, 20) or nil,
                    n = Int(o.n, MAX_COUNT),
                    tx = Text(o.tx, MAX_LINE),
                }
            end
        end
        local xp
        if type(e.xp) == "table" and Int(e.xp[1], 1e7) then xp = { Int(e.xp[1], 1e7), Int(e.xp[2], 100) } end
        return { nm = Text(e.nm, MAX_NAME), hd = Text(e.hd, MAX_NAME), tx = tx, ob = ob, xp = xp, lg = CleanFacts(e.lg) }
    end,
    i = function(e)
        local sn
        if type(e.sn) == "table" then
            for k, v in pairs(e.sn) do
                local s = Text(v, MAX_NAME)
                if s and type(k) == "number" and k == math.floor(k) and k ~= 0 and math.abs(k) <= 1e6 then
                    sn = sn or {}
                    sn[k] = s
                end
            end
        end
        return { ur = Lines(e.ur, MAX_LINES, MAX_LINE), sx = Counts(e.sx, MAX_SUFFIXES, 1e6), sn = sn }
    end,
}

-- Sanitized copies of the snapshot sections wq, wi (untrusted input): { wq = ..., wi = ... }.
function Web.Validate(s)
    local out = {}
    for section, name in pairs(SECTIONS) do
        local t, c = nil, 0
        for key, e in pairs(type(s[name]) == "table" and s[name] or {}) do
            c = c + 1
            if c > 50000 then break end
            if Int(key, 1e8) and type(e) == "table" then
                local r = CLEAN[section](e)
                if next(r) then
                    r.lc = Locale5(e.lc)
                    t = t or {}
                    t[key] = r
                end
            end
        end
        out[name] = t
    end
    return out
end

ns.On("DB_READY", function()
    ns.RegisterEvent("QUEST_DETAIL", Web.OnDetail)
    ns.RegisterEvent("QUEST_PROGRESS", Web.OnProgress)
    ns.RegisterEvent("QUEST_COMPLETE", Web.OnComplete)
    ns.RegisterEvent("QUEST_TURNED_IN", Web.OnTurnedIn)
    ns.RegisterEvent("QUEST_LOG_UPDATE", function() Web.ScheduleRead(0.5) end)
    ns.RegisterEvent("PLAYER_ENTERING_WORLD", function() Web.ScheduleRead(3) end)
    ns.RegisterEvent("QUEST_DATA_LOAD_RESULT", function() Web.ScheduleRead(1) end)
end)

return Web
