local _, ns = ...

-- The player's luck: own drops of an item from a source against the chance everyone else measured
-- (Store.Compare `others`, so nobody is measured against themselves). Quest rewards are no luck and left out;
-- quest items keep their own attempt count (Store.OwnCounts). Nothing here predicts the next drop: every text
-- says how many players would have the item by now.
local Lu = {}
ns.Luck = Lu

local L = ns.L
local Store, Stats = ns.Store, ns.Stats

-- samples needed before a number means something
Lu.MIN_OTHERS, Lu.MIN_OTHERS_DROPS, Lu.MIN_OWN = 30, 3, 10
-- what a tooltip mentions: a dry spell most players would not have, or a drop few players would have
Lu.DRY, Lu.LUCKY = 0.75, 0.95
local MIN_QUALITY = 2 -- uncommon: common drops would hide everything else in lists and sums
local NAME_MAX = 40 -- bytes of a source name in a chat message (at most 255 in all)
local CHAT_SIGNATURE = " - WorldCodex"

-- { key, itemId, kind, d, n = own drops and attempts, p = everyone else's chance, expected = drops expected in
-- n attempts, pct = share of players with fewer drops (nil at 100 %), streak = attempts since the last drop,
-- chance = share of players with at least one drop in n attempts, dry = the same for the streak }; nil without
-- enough data on either side.
function Lu.For(key, itemId)
    local rec = ns.db.sources[key]
    if not rec or rec.kind == "quest" or Store.Base(rec) < Lu.MIN_OWN then return nil end
    local c = Store.Compare(key, itemId)
    local mine, others = c.mine, c.others
    if mine.n < Lu.MIN_OWN or others.n < Lu.MIN_OTHERS or others.d < Lu.MIN_OTHERS_DROPS then return nil end
    local p = others.d / others.n
    -- rec.streak only knows items that dropped before
    local streak = mine.d > 0 and (rec.streak[itemId] or 0) or mine.n
    return {
        key = key,
        itemId = itemId,
        kind = rec.kind,
        d = mine.d,
        n = mine.n,
        p = p,
        expected = mine.n * p,
        pct = Stats.LuckPercentile(mine.d, mine.n, p),
        streak = streak,
        chance = Stats.CumChance(p, mine.n),
        dry = Stats.CumChance(p, streak),
    }
end

-- "84%"; never 100%: there is always someone unluckier.
local function Whole(share) return string.format("%d%%", math.min(99, math.floor(share * 100 + 0.5))) end
Lu.Whole = Whole

-- How far beyond the threshold for a tooltip a result is, nil when it is nothing special.
local function Score(l)
    if l.d == 0 then return l.chance >= Lu.DRY and l.chance or nil end
    return l.pct and l.pct >= Lu.LUCKY and l.pct or nil
end

local function MostSpecial(best, l)
    if l and Score(l) and (not best or Score(l) > Score(best)) then return l end
    return best
end

-- The most remarkable result of an item over the player's sources, nil when there is none.
function Lu.ForItem(itemId)
    local best
    for key in pairs(Store.SourcesForItem(itemId)) do
        best = MostSpecial(best, Lu.For(key, itemId))
    end
    return best
end

local function Notable(itemId) return (ns.ItemQuality(itemId) or 0) >= MIN_QUALITY end

-- The most remarkable result among the uncommon or better items of a source.
function Lu.ForSource(key)
    local rec = ns.db.sources[key]
    if not rec or Store.Base(rec) < Lu.MIN_OWN then return nil end
    local best
    for id in pairs(Store.SourceItems(key)) do
        if Notable(id) then best = MostSpecial(best, Lu.For(key, id)) end
    end
    return best
end

-- One sentence about a result.
function Lu.Text(l)
    if l.d == 0 then
        local text = l.kind == "mob" and L["%d looted, none yet. %s of players would have it by now."]
            or L["%d attempts, none yet. %s of players would have it by now."]
        return string.format(text, l.n, Whole(l.chance))
    end
    if l.pct then return string.format(L["%d in %d: luckier than %s of players."], l.d, l.n, Whole(l.pct)) end
    return string.format("%d/%d", l.d, l.n)
end

-- All uncommon or better items together: { d, expected, pairs, luckiest, driest } (luckiest = the result with
-- the highest pct among items that dropped, driest = the longest streak for its chance).
function Lu.Overall()
    local out = { d = 0, expected = 0, pairs = 0 }
    local function Count(l)
        out.d, out.expected, out.pairs = out.d + l.d, out.expected + l.expected, out.pairs + 1
        local top = out.luckiest
        if l.d > 0 and l.pct and (not top or l.pct > top.pct) then out.luckiest = l end
        if l.dry > (out.driest and out.driest.dry or 0) then out.driest = l end
    end
    for key, rec in pairs(ns.db.sources) do
        for id in pairs(Store.Base(rec) >= Lu.MIN_OWN and Store.SourceItems(key) or {}) do
            local l = Notable(id) and Lu.For(key, id)
            if l then Count(l) end
        end
    end
    return out
end

-- ---------------------------------------------------------------- post to chat

local function ShortName(name)
    name = tostring(name)
    if #name <= NAME_MAX then return name end
    -- a character cut in half is left out
    return (name:sub(1, NAME_MAX):gsub("[\192-\255][\128-\191]*$", "")) .. "..."
end

-- What everybody's data together says about an item from a source; nil when it never dropped there.
local function RateBody(key, itemId)
    local d, n = Store.Combined(key, itemId)
    if d == 0 then return nil end
    -- a number is an npc id: corpses are looted, everything else is only recorded
    local text = type(key) == "number" and L["%s from %s (%d looted)"] or L["%s from %s (%d recorded)"]
    return string.format(text, ns.Pct(d / n), ShortName(ns.Lookup.Name(key)), n)
end

-- What the player's own data says: the luck, else the own drops; nil without either.
local function LuckBody(key, itemId)
    local name = ShortName(ns.Lookup.Name(key))
    local l = Lu.For(key, itemId)
    if l and l.d == 0 then return string.format(L["%dx %s, no drop (%s would have it)"], l.n, name, Whole(l.chance)) end
    local mine = Store.Compare(key, itemId).mine
    if mine.d == 0 then return nil end
    local text = string.format(L["%d drops in %dx %s"], mine.d, mine.n, name)
    if l and l.pct then text = text .. string.format(L[" (luckier than %s of players)"], Whole(l.pct)) end
    return text
end

local function ChatText(itemId, body) return ns.ItemLink(itemId) .. (body and ": " .. body or "") .. CHAT_SIGNATURE end

local function BestKey(itemId)
    local best = ns.Lookup.ItemModel(itemId).best
    return best and best.key
end

-- The chat message with the drop rate of an item from the source `key` or, without one, from its best source:
-- "[Item]: 3.1% from Rock Elemental (412 looted) - WorldCodex".
function Lu.ChatRate(itemId, key)
    if key == nil then key = BestKey(itemId) end
    return ChatText(itemId, key ~= nil and RateBody(key, itemId) or nil)
end

-- The chat message about the player's own record with an item (source as above, the most remarkable one first).
function Lu.ChatRecord(itemId, key)
    if key == nil then
        local l = Lu.ForItem(itemId)
        key = l and l.key or BestKey(itemId)
    end
    return ChatText(itemId, key ~= nil and (LuckBody(key, itemId) or RateBody(key, itemId)) or nil)
end

-- Opens the chat box with the text filled in: the player picks the channel and sends it. (Sending is
-- restricted for addons on this client.)
function Lu.Post(text)
    if not ChatFrame_OpenChat or not pcall(ChatFrame_OpenChat, text) then
        ns.Print(L["the chat box could not be opened"])
    end
end

return Lu
