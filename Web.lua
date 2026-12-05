local _, ns = ...

-- Website-only data: facts the addon itself does not show, collected for the website and shared only in
-- export strings (snapshot sections wq, wi; docs/interface.md §3.5.12). They live apart from the
-- addon's own data in db.web, so they can be dropped from the saved file once they are uploaded
-- (Web.Drop; the website keeps every earlier upload and merge.py carries dropped records over).
--   db.web.q[questId] = { lc, tx = { d, o, p, c }, ob = { { t, n, tx } }, xp = { xp, playerLevel } }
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
local FIELDS = { q = { "tx", "ob", "xp" }, i = { "ur", "sx", "sn" } }
local TEXTS = { q = { "tx", "ob" }, i = { "ur", "sn" } } -- fields in the record's language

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

-- One more for t[key]; a new key only while t has fewer than `limit`. False when not counted.
local function Bump(t, key, limit)
    local n = t[key]
    if n == nil then
        local c = 0
        for _ in pairs(t) do
            c = c + 1
        end
        if c >= limit then return false end
    end
    t[key] = math.min((n or 0) + 1, MAX_COUNT)
    return true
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
    if type(me) == "string" and #me > 1 then text = text:gsub(Escape(me), "$N") end
    return text:sub(1, max)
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

-- hand-in dialog: what the quest giver says while the quest is not done
function Web.OnProgress() NoteTexts(GetQuestID and GetQuestID(), { p = Read(GetProgressText) }) end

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
local readPending, resolvePending = false, false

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

-- Remembers the counts of a quest's monster objectives and notes those that rose since the last read.
local function TrackProgress(questId, list, now)
    local before, after = progress[questId] or {}, {}
    for i, o in ipairs(list) do
        o = ns.Plain(o)
        local n = type(o) == "table" and ns.Plain(o.type) == "monster" and tonumber(ns.Plain(o.numFulfilled))
        if n then
            after[i] = n
            if before[i] and n > before[i] then advanced[#advanced + 1] = { t = now, q = questId, i = i } end
        end
    end
    progress[questId] = after
end

-- Objectives of every quest in the log, and which monster objectives advanced since the last read.
function Web.ReadLog()
    readPending = false
    local api = C_QuestLog
    if not (Db() and api and api.GetQuestObjectives and ns.Quests) then return end
    local now = GetTime()
    for _, questId in ipairs(ns.Quests.LogQuestIds() or {}) do
        local list = ns.Call(api.GetQuestObjectives, questId)
        if type(list) == "table" then
            NoteObjectives(questId, list)
            TrackProgress(questId, list, now)
        end
    end
    if advanced[1] and not resolvePending then
        resolvePending = true
        ns.After(LINK_AFTER, ResolveLinks)
    end
end

function Web.ScheduleRead(delay)
    if readPending then return end
    readPending = true
    ns.After(delay or 0.5, Web.ReadLog)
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

-- Records in total and how many of them are uploaded.
function Web.Counts()
    local rev, total, uploaded = Web.UploadedRev(), 0, 0
    for section in pairs(SECTIONS) do
        for _, r in pairs(Db()[section]) do
            total = total + 1
            if (r.rv or 0) <= rev then uploaded = uploaded + 1 end
        end
    end
    return total, uploaded
end

-- Drops the uploaded records (all = every record, also those not uploaded yet). Returns dropped, kept.
function Web.Drop(all)
    local rev = all and math.huge or Web.UploadedRev()
    local dropped, kept = 0, 0
    for section in pairs(SECTIONS) do
        local records = Db()[section]
        for _, key in ipairs(Keys(records)) do
            if (records[key].rv or 0) <= rev then
                records[key] = nil
                dropped = dropped + 1
            else
                kept = kept + 1
            end
        end
    end
    if dropped > 0 then Store.gen = Store.gen + 1 end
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

local function Int(v, max)
    v = tonumber(v)
    if v and v == math.floor(v) and v >= 1 and v <= max then return v end
    return nil
end

local function Text(v, max)
    if type(v) ~= "string" or v == "" then return nil end
    return (v:sub(1, max):gsub("|", ""))
end

local function Counts(t, limit, maxKey)
    if type(t) ~= "table" then return nil end
    local out, c = nil, 0
    for k, n in pairs(t) do
        c = c + 1
        if c > limit then break end
        local key = tonumber(k) and k == math.floor(k) and k ~= 0 and math.abs(k) <= maxKey and k or nil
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
        if type(e.xp) == "table" and Int(e.xp[1], 1e7) then xp = { e.xp[1], Int(e.xp[2], 100) } end
        return { tx = tx, ob = ob, xp = xp }
    end,
    i = function(e)
        local sn
        if type(e.sn) == "table" then
            for k, v in pairs(e.sn) do
                local s = Text(v, MAX_NAME)
                if s and tonumber(k) and k == math.floor(k) and k ~= 0 and math.abs(k) <= 1e6 then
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
end)

return Web
