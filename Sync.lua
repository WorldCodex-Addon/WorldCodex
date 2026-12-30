local _, ns = ...

-- Guild / group data sharing. Every player only ever sends their own personal counts, and peers
-- are stored per sender (replaced on update), so data is never counted twice.
--   V:<uid>:<rev>        advertise (GUILD / PARTY / RAID)
--   Q:<uid>              request a snapshot from the player who advertised <uid>
--   D:<xfer>:<i>:<n>:..  snapshot chunk
--   G:<generated>        date of the shipped community data (with data sharing on)
--   A:<a.b.c>            addon version (settings.updateNotice, also with data sharing off)
local S = {}
ns.Sync = S

local L = ns.L
local PREFIX = "WorldCodex"
local CHUNK = 200
local MAX_CHUNKS = 2000
local MAX_TRANSFERS = 3 -- unfinished snapshots of one sender at a time
local SEND_INTERVAL = 1.0
local ADVERTISE_EVERY = 600
local ANSWER_COOLDOWN = 600
local REQUEST_COOLDOWN = 900
local REMEMBER_NEWER = 3 * 86400 -- a newer version heard is announced again at login for this long
local RETRY_DELAY = 2 -- extra wait after the client refused a message for now (throttle, lockdown)

local outbox = {}
local incoming = {}
local requests = {}
local answered = {}
local asked = {}
local wanted = {} -- senders asked for data this session: only their whispered snapshots are read
local guildSeen = {} -- senders heard on GUILD this session: a guild broadcast reaches them
local lastSend = 0
local xferSeq = 0
S.stats = { sent = 0, received = 0, imported = 0, failed = 0, retried = 0 }

local function Enabled() return ns.db and ns.db.settings.sync end
local function NoticeOn() return ns.db and ns.db.settings.updateNotice end

local function Me()
    local name = UnitName and UnitName("player") or "?"
    local realm = GetNormalizedRealmName and GetNormalizedRealmName()
    if realm and realm ~= "" then return name .. "-" .. realm end
    return name
end

local function SameName(a, b)
    if not a or not b then return false end
    if a == b then return true end
    if a:find("-", 1, true) and b:find("-", 1, true) then return false end
    return a:match("^[^%-]+") == b:match("^[^%-]+")
end

-- Addon messages are blocked inside instances on Midnight-era clients (and whenever the client's
-- "Chat" restriction is on: Enum.AddOnRestrictionType.Chat, "addon chat communications are
-- restricted"): nothing is sent then, queued messages wait in the outbox.
local function CanSend()
    if ns.Call(IsInInstance) then return false end
    return ns.Restricted("Chat") ~= true and ns.Restricted("Map") ~= true
end
S.CanSend = CanSend

-- Enum.SendAddonMessageResult (C_ChatInfo.SendAddonMessage): refusals that pass with time are
-- retried, every other one (target offline, not in group/guild, ...) drops the message.
local function SendResult(name, fallback)
    local e = Enum and Enum.SendAddonMessageResult
    return e and e[name] or fallback
end
local SEND_OK = SendResult("Success", 0)
local SEND_RETRY = {
    [SendResult("AddonMessageThrottle", 3)] = true,
    [SendResult("ChannelThrottle", 8)] = true,
    [SendResult("AddOnMessageLockdown", 11)] = true,
}

-- false = the client refused the message for now: send it again later
local function RawSend(msg, channel, target)
    local result
    if ChatThrottleLib and ChatThrottleLib.SendAddonMessage then
        ChatThrottleLib:SendAddonMessage("BULK", PREFIX, msg, channel, target)
    elseif C_ChatInfo and C_ChatInfo.SendAddonMessage then
        result = ns.Plain(C_ChatInfo.SendAddonMessage(PREFIX, msg, channel, target))
    elseif SendAddonMessage then
        SendAddonMessage(PREFIX, msg, channel, target)
    end
    if result == nil or result == true or result == SEND_OK then
        S.stats.sent = S.stats.sent + 1
        return true
    end
    if SEND_RETRY[result] then
        S.stats.retried = S.stats.retried + 1
        return false
    end
    S.stats.failed = S.stats.failed + 1
    ns.Debug("sync: send failed", tostring(result), channel, target or "")
    return true
end

local function Queue(msg, channel, target, urgent)
    if ChatThrottleLib and CanSend() then return RawSend(msg, channel, target) end
    if urgent then
        table.insert(outbox, 1, { msg, channel, target })
    else
        outbox[#outbox + 1] = { msg, channel, target }
    end
end

local function Channels()
    local list = {}
    if IsInGuild and IsInGuild() then list[#list + 1] = "GUILD" end
    if ns.InRaid() then
        list[#list + 1] = "RAID"
    elseif ns.InGroup() then
        list[#list + 1] = "PARTY"
    end
    return list
end

function S.Advertise()
    if not CanSend() or not (Enabled() or NoticeOn()) then return end
    -- the data advertisement and the community data date go out only with data sharing on, the
    -- addon version also without it (older versions ignore message types they do not know)
    local msg = Enabled() and ("V:" .. ns.db.meta.uid .. ":" .. ns.db.meta.rev)
    local gen = Enabled() and ns.CommunityInfo()
    for _, ch in ipairs(Channels()) do
        if msg then Queue(msg, ch, nil, true) end
        if gen then Queue("G:" .. gen, ch, nil, true) end
        if NoticeOn() then Queue("A:" .. ns.VERSION, ch, nil, true) end
    end
end

-- "1.2.3" -> { 1, 2, 3 }; anything else (also from older or foreign senders) -> nil
local function ParseVersion(text)
    if type(text) ~= "string" or #text > 16 then return nil end
    local a, b, c = text:match("^(%d+)%.(%d+)%.(%d+)$")
    a, b, c = tonumber(a), tonumber(b), tonumber(c)
    if not a or a > 999 or b > 999 or c > 999 then return nil end
    return { a, b, c }
end

local function IsNewer(x, y)
    for i = 1, 3 do
        if x[i] ~= y[i] then return x[i] > y[i] end
    end
    return false
end

-- One update notice per session: a newer addon version or, from older senders, newer community data.
local newerNoted = false
local function NoteNewerVersion(text)
    if newerNoted then return end
    newerNoted = true
    ns.Print(
        string.format(L["WorldCodex %s is available (you have %s). Update it on CurseForge or Wago."], text, ns.VERSION)
    )
end

-- A guild member has community data at least a day newer than ours.
function S.OnCommunityDate(gen)
    local own = ns.CommunityInfo() or 0
    if newerNoted or not gen or gen < own + 86400 then return end
    newerNoted = true
    ns.Print(
        string.format(
            L["A guild member has newer community data (%s). Update WorldCodex to get it."],
            ns.date("%Y-%m-%d", gen)
        )
    )
end

-- Group members with an older version hear ours: one of us answers after a random 1-5 s, the others
-- drop their answer when they hear a version at least as new as theirs first (guild members hear it
-- from the regular advertisement instead).
local replyDue = {}
local function ScheduleReply(channel)
    if replyDue[channel] then return end
    replyDue[channel] = true
    ns.After(1 + math.random() * 4, function()
        if not replyDue[channel] then return end
        replyDue[channel] = nil
        if NoticeOn() and CanSend() then Queue("A:" .. ns.VERSION, channel, nil, true) end
    end)
end

function S.OnVersion(text, channel)
    local theirs, mine = ParseVersion(text), ParseVersion(ns.VERSION)
    if not theirs or not mine then return end
    if IsNewer(mine, theirs) then
        if channel == "PARTY" or channel == "RAID" or channel == "INSTANCE_CHAT" then ScheduleReply(channel) end
        return
    end
    replyDue[channel] = nil
    if not IsNewer(theirs, mine) then return end
    local meta = ns.db.meta
    local known = ParseVersion(meta.newerVersion)
    if not known or not IsNewer(known, theirs) then
        meta.newerVersion, meta.newerVersionAt = text, ns.time()
    end
    NoteNewerVersion(meta.newerVersion)
end

-- At login: a newer version heard in the last days is announced again, an outdated note removed.
function S.LoginNotice()
    local meta = ns.db.meta
    local known, mine = ParseVersion(meta.newerVersion), ParseVersion(ns.VERSION)
    local recent = tonumber(meta.newerVersionAt) and ns.time() - meta.newerVersionAt < REMEMBER_NEWER
    if known and mine and recent and IsNewer(known, mine) then
        if NoticeOn() then NoteNewerVersion(meta.newerVersion) end
    else
        meta.newerVersion, meta.newerVersionAt = nil, nil
    end
end

local function QueueSnapshot(payload, channel, target)
    payload = payload:sub(6) -- drop "WCX1:" prefix, the receiver re-adds it
    xferSeq = xferSeq + 1
    local id = string.format("%x%x", math.floor(GetTime()) % 4096, xferSeq % 256)
    local n = math.ceil(#payload / CHUNK)
    if n > MAX_CHUNKS then -- receivers refuse it
        ns.Debug("sync: snapshot too large", n, "chunks")
        return
    end
    for i = 1, n do
        Queue("D:" .. id .. ":" .. i .. ":" .. n .. ":" .. payload:sub((i - 1) * CHUNK + 1, i * CHUNK), channel, target)
    end
    ns.Debug("sync: sending", n, "chunks via", channel, target or "")
end

function S.SendSnapshot(channel, target)
    -- prices only for items WorldCodex tracks: after a full auction house scan, thousands of prices
    -- made every answer a large string that froze sender and receiver
    ns.RunJob(
        "sync:" .. channel .. ":" .. (target or ""),
        function() return ns.Codec.Encode(ns.Store.Snapshot({ minN = 3, ah = true, ahRelevant = true, cells = 8 })) end,
        function(ok, payload)
            if ok then QueueSnapshot(payload, channel, target) end
        end
    )
end

local function HandleData(sender, id, i, n, data)
    local key = sender .. "|" .. id
    local x = incoming[key]
    if not (i >= 1 and i <= n and n <= MAX_CHUNKS) then return end
    if not x then
        local open = 0
        for _, other in pairs(incoming) do
            if other.sender == sender then open = open + 1 end
        end
        if open >= MAX_TRANSFERS then return end
        x = { sender = sender, parts = {}, got = 0, n = n, t = GetTime() }
        incoming[key] = x
    end
    if x.n ~= n or x.parts[i] then return end
    x.parts[i] = data
    x.got = x.got + 1
    x.t = GetTime()
    if x.got < x.n then return end
    incoming[key] = nil
    local snap, err = ns.Codec.Decode("WCX1:" .. table.concat(x.parts))
    if not snap then
        ns.Debug("sync: bad data from", sender, err)
        return
    end
    local ok, why = ns.Store.ImportPeer(sender, snap, sender)
    if ok then
        S.stats.imported = S.stats.imported + 1
        ns.Debug("sync: imported data from", sender)
    else
        ns.Debug("sync: rejected data from", sender, why)
    end
end

function S.OnMessage(prefix, msg, channel, sender)
    prefix, msg, channel, sender = ns.Plain(prefix), ns.Plain(msg), ns.Plain(channel), ns.Plain(sender)
    if prefix ~= PREFIX or type(msg) ~= "string" or type(sender) ~= "string" then return end
    if SameName(sender, Me()) then return end
    if channel == "GUILD" then guildSeen[sender] = true end
    local kind = msg:sub(1, 1)
    if kind == "A" or kind == "G" then
        if not NoticeOn() then return end
        S.stats.received = S.stats.received + 1
        if kind == "A" then
            S.OnVersion(msg:match("^A:(.+)$"), channel)
        else
            S.OnCommunityDate(tonumber(msg:match("^G:(%d+)$")))
        end
        return
    end
    if not Enabled() then return end
    S.stats.received = S.stats.received + 1
    if kind == "V" then
        local uid, rev = msg:match("^V:([%w]+):(%d+)$")
        rev = tonumber(rev)
        -- a whispered advertisement comes from a stranger: addons advertise to the guild and the group only
        if not uid or not rev or channel == "WHISPER" then return end
        local peer = ns.Store.PeerOf(uid)
        local now = GetTime()
        if (not peer or (peer.rev or -1) < rev) and (not asked[sender] or now - asked[sender] > REQUEST_COOLDOWN) then
            asked[sender] = now
            wanted[sender] = true
            Queue("Q:" .. uid, "WHISPER", sender, true)
        end
    elseif kind == "Q" then
        local uid = msg:match("^Q:([%w]+)$")
        if uid ~= ns.db.meta.uid then return end
        local now = GetTime()
        if answered[sender] and now - answered[sender] < ANSWER_COOLDOWN then return end
        answered[sender] = now
        requests[#requests + 1] = { sender = sender, channel = channel, t = now }
    elseif kind == "D" then
        local id, i, n, data = msg:match("^D:(%w+):(%d+):(%d+):(.*)$")
        if id and (channel == "GUILD" or wanted[sender]) then HandleData(sender, id, tonumber(i), tonumber(n), data) end
    end
end

-- Several requests of guild members within a few seconds are answered with one guild broadcast
-- instead of many whispers; group members outside the guild always get a whisper.
local function FlushRequests()
    if not Enabled() then requests = {} end
    if #requests == 0 or not CanSend() then return end
    if GetTime() - requests[1].t < 5 then return end
    local list = requests
    requests = {}
    local inGuild = IsInGuild and IsInGuild()
    local guild, whisper = {}, {}
    for _, r in ipairs(list) do
        local into = (inGuild and guildSeen[r.sender]) and guild or whisper
        into[#into + 1] = r.sender
    end
    if #guild >= 2 then
        S.SendSnapshot("GUILD")
    else
        for _, name in ipairs(guild) do
            whisper[#whisper + 1] = name
        end
    end
    for _, name in ipairs(whisper) do
        S.SendSnapshot("WHISPER", name)
    end
end

ns.OnUpdate(function(_, now)
    if #outbox > 0 and now - lastSend >= SEND_INTERVAL and CanSend() then
        local m = table.remove(outbox, 1)
        -- sharing switched off meanwhile: only the version notice still goes out
        if not Enabled() and m[1]:sub(1, 2) ~= "A:" then return end
        lastSend = now
        if not RawSend(m[1], m[2], m[3]) then
            table.insert(outbox, 1, m)
            lastSend = now + RETRY_DELAY
        end
    end
end)

function S.Status()
    local peers = 0
    for _ in pairs(ns.db.peers) do
        peers = peers + 1
    end
    return string.format(
        L["sync %s | peers: %d | sent %d, received %d messages, imported %d snapshots | outbox %d | send errors %d, retried %d"],
        Enabled() and L["on"] or L["off"],
        peers,
        S.stats.sent,
        S.stats.received,
        S.stats.imported,
        #outbox,
        S.stats.failed,
        S.stats.retried
    )
end

function S.Now()
    asked = {}
    S.Advertise()
end

ns.On("DB_READY", function()
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
    elseif RegisterAddonMessagePrefix then
        RegisterAddonMessagePrefix(PREFIX)
    end
    ns.RegisterEvent("CHAT_MSG_ADDON", S.OnMessage)
    ns.RegisterEvent("PLAYER_ENTERING_WORLD", function() ns.After(20, S.Advertise) end)
    ns.RegisterEvent("PLAYER_LOGIN", function() ns.After(10, S.LoginNotice) end)
    local pending = false
    ns.RegisterEvent("GROUP_ROSTER_UPDATE", function()
        if pending then return end
        pending = true
        ns.After(5, function()
            pending = false
            S.Advertise()
        end)
    end)
    ns.Every(ADVERTISE_EVERY, S.Advertise)
    ns.Every(1, FlushRequests)
    ns.Every(60, function()
        local now = GetTime()
        for k, x in pairs(incoming) do
            if now - x.t > 300 then incoming[k] = nil end
        end
    end)
end)

return S
