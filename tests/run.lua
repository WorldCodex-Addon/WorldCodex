-- Test runner: `luajit tests/run.lua [name filter]` (or lua5.1) from the repository root.
package.path = "./tests/?.lua;" .. package.path
local Stub = require("wowstub")
local ROOT = "."

local tests, failures = {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

local function eq(a, b, msg)
    if a ~= b then error((msg or "values differ") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
end
local function ok(v, msg)
    if not v then error(msg or "assertion failed", 2) end
end
local function near(a, b, eps, msg)
    if math.abs(a - b) > (eps or 1e-6) then
        error((msg or "not close") .. ": " .. tostring(a) .. " vs " .. tostring(b), 2)
    end
end

-- Clicks row i of the table on screen.
local function PickRow(ns, i)
    local t = ns.Page._State().table
    for _, row in ipairs(t.rowFrames) do
        if row.data == t.data[i] then return row:GetScript("OnClick")(row, "LeftButton") end
    end
    error("row " .. i .. " is not on screen", 2)
end

-- The buttons shown at a place of the window (UI/Page.lua: "page" = the page opened last, "tabs" = the tabs of its
-- group, "list" = the left page) as label -> button.
local function Buttons(ns, place)
    local out, pool = {}, ns.Page._State().buttons[place]
    for _, b in ipairs(pool and pool.buttons or {}) do
        if b:IsShown() then out[b:GetText()] = b end
    end
    return out, pool
end

local function Press(ns, place, label)
    local b = Buttons(ns, place)[label]
    if not b then error("no button " .. label, 2) end
    b:GetScript("OnClick")(b, "LeftButton")
end

-- Labels of the page tabs of one side ("left" | "right") of the window.
local function TabLabels(ns, side)
    local out = {}
    for i, t in ipairs(ns.Page._State()[side].tabs.list) do
        out[i] = t.label
    end
    return table.concat(out, ",")
end

-- The menu a right click on row i opens, as label -> function.
local function RowMenu(ns, i)
    local list, show = nil, ns.RowMenu.Show
    ns.RowMenu.Show = function(...) list = ns.RowMenu.Entries(...) end
    local t = ns.Page._State().table
    for _, row in ipairs(t.rowFrames) do
        if row.data == t.data[i] then row:GetScript("OnClick")(row, "RightButton") end
    end
    ns.RowMenu.Show = show
    local out = {}
    for _, e in ipairs(list) do
        out[e.label] = e.fn
    end
    return out
end

-- Opens or closes the statistics under row i.
local function Unfold(ns, i)
    local t = ns.Page._State().table
    for _, row in ipairs(t.rowFrames) do
        if row.data == t.data[i] then return row.fold:GetScript("OnClick")(row.fold) end
    end
    error("row " .. i .. " is not on screen", 2)
end

local CORE_ONLY = function(path) return not path:match("^UI/") and path ~= "Slash.lua" end

local MOB = "Creature-0-1-0-1-1234-0000AAAA01"
local MOB2 = "Creature-0-1-0-1-1234-0000AAAA02"
local OTHER = "Creature-0-1-0-1-5678-0000BBBB01"
local NODE = "GameObject-0-1-0-1-1617-0000CCCC01"

local function Env(extra)
    local env = {
        saved = { settings = { useCombatLog = true } },
        items = {
            [100] = { name = "Linen Cloth", sell = 13 },
            [200] = { name = "Rare Ring", sell = 500 },
            [765] = { name = "Silverleaf", sell = 5 },
        },
        units = {},
        money = 0,
    }
    for k, v in pairs(extra or {}) do
        env[k] = v
    end
    return env
end

local function Damage(env, ns, guid, name)
    env.cleu = { 0, "SWING_DAMAGE", false, "Player-1-1", "Tester", 0x511, 0, guid, name or "Kobold", 0xa48, 0 }
    ns.Dispatch("COMBAT_LOG_EVENT_UNFILTERED")
end

local function Die(env, ns, guid, name)
    env.cleu = { 0, "UNIT_DIED", false, "", "", 0, 0, guid, name or "Kobold", 0xa48, 0 }
    ns.Dispatch("COMBAT_LOG_EVENT_UNFILTERED")
end

local function Loot(env, ns, slots)
    env.loot = slots
    ns.Dispatch("LOOT_READY")
    ns.Dispatch("LOOT_OPENED")
    ns.Dispatch("LOOT_CLOSED")
    env.loot = {}
end

local function Advance(ns, seconds)
    local step = 0.1
    local t = 0
    while t < seconds do
        Stub.T.now = Stub.T.now + step
        ns.Tick(step)
        t = t + step
    end
end

-- ---------------------------------------------------------------- statistics

test("wilson interval", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local lo, hi = ns.Stats.Wilson(0, 0)
    eq(lo, 0)
    eq(hi, 0)
    lo, hi = ns.Stats.Wilson(5, 100)
    ok(lo > 0.015 and lo < 0.05 and hi > 0.05 and hi < 0.12, "5/100 interval " .. lo .. " " .. hi)
    lo, hi = ns.Stats.Wilson(100, 100)
    ok(hi == 1 and lo > 0.95)
end)

test("the range of a drop chance: one drop proves nothing, many are as sure as before", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local Range = ns.Stats.Range
    local function check(d, n, wantLo, wantHi)
        local lo, hi = Range(d, n)
        near(lo, wantLo, 0.0006, "lower " .. d .. "/" .. n)
        near(hi, wantHi, 0.0006, "upper " .. d .. "/" .. n)
    end
    check(0, 0, 0, 0)
    check(1, 1, 0, 1) -- could be a 0.1% drop
    check(1, 2, 0, 0.9873) -- 2q / (1 + q) = 0.025
    check(2, 2, 0.0488, 1) -- p / (2 - p) = 0.025
    check(0, 100, 0, 0.0362)
    for _, c in ipairs({ { 21, 1000 }, { 30, 100000 }, { 979, 1000 }, { 500, 1000 } }) do
        local lo, hi = Range(c[1], c[2])
        local wlo, whi = ns.Stats.Wilson(c[1], c[2])
        local p = c[1] / c[2]
        ok(lo < p and p < hi and math.abs(lo - wlo) < 0.1 * p and math.abs(hi - whi) < 0.1 * p, c[1] .. "/" .. c[2])
    end
    local lo, hi = Range(20, 100000)
    near(lo, 0.000122, 0.000003)
    near(hi, 0.000309, 0.000003)
    lo, hi = Range(99995, 100000)
    ok(lo > 0.9998 and hi < 1 and lo < hi, "nearly certain")
end)

test("summarize trims outliers but keeps min", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local s = ns.Stats.Summarize({ { p = 100, q = 10 }, { p = 110, q = 10 }, { p = 100000, q = 1 }, { p = 90, q = 1 } })
    eq(s.mi, 90)
    eq(s.mx, 110, "troll listing excluded from max")
    ok(s.mn >= 100 and s.mn <= 110, "trimmed mean")
    eq(s.q, 22)
    eq(ns.Stats.Summarize({}), nil)
end)

test("attempts and probabilities", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    eq(ns.Stats.AttemptsFor(0.1, 0.95), 29)
    near(ns.Stats.PNoDrop(0.5, 2), 0.25)
    near(ns.Stats.EWMA({ { x = 1, v = 10 }, { x = 2, v = 20 } }, 1), (10 * 0.5 + 20) / 1.5)
end)

-- ---------------------------------------------------------------- codec

test("codec roundtrip and rejection", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local C = ns.Codec
    local data = {
        v = 1,
        src = { [1234] = { nm = "A:{b}s3:", l = { [5] = { 1, 2 } } }, ["go:9"] = { n = 3.5 } },
        t = true,
        f = false,
    }
    local back = C.Deserialize(C.Serialize(data))
    eq(back.src[1234].nm, "A:{b}s3:")
    eq(back.src[1234].l[5][2], 2)
    eq(back.src["go:9"].n, 3.5)
    eq(back.t, true)
    eq(back.f, false)
    for len = 0, 7 do
        local s = string.rep("x\0\255", len):sub(1, len)
        eq(C.Base64Decode(C.Base64Encode(s)), s, "base64 len " .. len)
    end
    local enc = C.Encode(data)
    ok(enc:sub(1, 7) == "WCX1:R:")
    eq(C.Decode(enc).src[1234].l[5][1], 1)
    ok(not C.Decode("hello"))
    ok(not C.Deserialize("n1;n2;"), "trailing data rejected")
    ok(not C.Deserialize("{n1;"), "unterminated rejected")
    ok(not C.Deserialize(string.rep("{n1;", 30) .. string.rep("}", 30)), "depth limit")
end)

-- ---------------------------------------------------------------- store / migration

test("v2 data from MobLootDB is migrated", function()
    local legacy = {
        version = 2,
        sources = {
            [1234] = {
                name = "Kobold",
                kind = "mob",
                kills = 10,
                attempts = 9,
                loot = { [100] = { d = 4, q = 6 } },
                streak = {},
            },
        },
        itemNames = { [100] = "Linen Cloth" },
        prices = { [100] = 13 },
        ah = { [100] = { t = 1700000000, listings = { [50] = 3, [60] = 1 } } },
        totals = { kills = 10, attempts = 9, items = 6 },
    }
    local ns = Stub.Boot(ROOT, Env({ legacy = legacy }), { filter = CORE_ONLY })
    local db = ns.db
    eq(db.version, 3)
    eq(_G.MobLootDB, nil)
    eq(db.items[100].n, "Linen Cloth")
    eq(db.items[100].v, 13)
    ok(db.items[100].src[1234])
    eq(db.ah[100].last.mi, 50)
    eq(db.itemNames, nil)
    eq(db.sources[1234].kills, 10)
    ok(db.meta.uid and #db.meta.uid == 16)
end)

test("v1 data is migrated", function()
    local legacy = {
        kills = { [77] = 5 },
        corpses = { [77] = 4 },
        names = { [77] = "Wolf" },
        loot = { [77] = { [100] = { d = 2, q = 2 } } },
    }
    local ns = Stub.Boot(ROOT, Env({ saved = legacy }), { filter = CORE_ONLY })
    eq(ns.db.sources[77].name, "Wolf")
    eq(ns.db.sources[77].loot[100].d, 2)
    eq(ns.db.kills, nil)
end)

-- ---------------------------------------------------------------- collection

test("data saved under the old name ItemsDB is taken over once", function()
    local old = {
        version = 3,
        meta = { uid = "olduid0000000001", rev = 7 },
        sources = {
            [1234] = { name = "Kobold", kind = "mob", kills = 12, lb = 12, loot = { [100] = { d = 3, q = 3 } } },
        },
    }
    local ns = Stub.Boot(ROOT, Env({ saved = false, oldSaved = old }), { filter = CORE_ONLY })
    eq(ns.db.meta.uid, "olduid0000000001", "same installation id, so uploads keep replacing each other")
    eq(ns.db.sources[1234].kills, 12)
    eq(_G.WorldCodexDB, ns.db, "saved under the new name from now on")
    eq(_G.ItemsDB, nil, "the old variable is not saved again")
    local fresh = Stub.Boot(ROOT, Env({ oldSaved = old }), { filter = CORE_ONLY })
    eq(fresh.db.sources[1234], nil, "existing WorldCodex data wins over the old file")
end)

test("share strings from before the rename (IDB1:) are still accepted", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local rec = ns.Store.EnsureSource(1234, "Kobold", "mob")
    rec.kills, rec.attempts, rec.lb, rec.loot[100] = 30, 30, 30, { d = 3, q = 3 }
    local str = ns.Report.ExportString()
    eq(str:sub(1, 5), "WCX1:")
    local snap = ns.Codec.Decode("IDB1:" .. str:sub(6))
    ok(snap and snap.src[1234], "old prefix decodes")
end)

test("solo kill counted once, corpse loot deduplicated", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    Die(env, ns, MOB)
    local rec = ns.db.sources[1234]
    eq(rec.kills, 1)
    eq(rec.name, "Kobold")
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 2, src = { { MOB, 2 } } } })
    eq(rec.kills, 1, "loot does not count the kill twice")
    eq(rec.attempts, 1)
    eq(rec.loot[100].d, 1)
    eq(rec.loot[100].q, 2)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 2, src = { { MOB, 2 } } } })
    eq(rec.attempts, 1, "reopened corpse not counted")
    eq(rec.loot[100].d, 1)
    eq(ns.Collector.stats.dupes, 1)
    ok(next(rec.spawns[1429]), "spawn recorded")
end)

test("kill by others (no damage from us) is not counted", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Die(env, ns, MOB)
    eq(ns.db.sources[1234], nil)
end)

test("tap-denied mob is not counted", function()
    local env = Env({ units = { target = { guid = MOB, name = "Kobold", denied = true } } })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    eq(ns.db.sources[1234], nil)
end)

test("group kills are counted when looted", function()
    local env = Env({ grouped = true })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    eq(ns.db.sources[1234], nil, "not counted at death in a group")
    Loot(env, ns, { { id = 200, name = "Rare Ring", q = 1, src = { { MOB, 1 } } } })
    local rec = ns.db.sources[1234]
    eq(rec.kills, 1)
    eq(rec.gk, 1)
    eq(rec.loot[200].g, 1)
end)

test("dungeon: corpse looted while targeting the next mob, client without loot source guids", function()
    local env = Env({ grouped = true })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local sourceInfo = _G.GetLootSourceInfo
    _G.GetLootSourceInfo = nil
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    env.units.target = { guid = OTHER, name = "Defias Pillager" } -- already on the next pull
    Loot(env, ns, { { id = 200, name = "Rare Ring", q = 1 } })
    _G.GetLootSourceInfo = sourceInfo
    eq(ns.db.sources[5678], nil, "not credited to the living target")
    local rec = ns.db.sources[1234]
    ok(rec, "credited to the mob that died")
    eq(rec.loot[200].d, 1)
    eq(rec.lb, 1)
    local log = ns.Collector.LootLog()
    eq(log[1].keys[1], "1234(1)", "loot log names the source")
    ok(log[1].noSource, "loot log flags the missing source guid")
end)

test("dungeon: the corpse under the cursor wins over the last death", function()
    local env = Env({ grouped = true })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local sourceInfo = _G.GetLootSourceInfo
    _G.GetLootSourceInfo = nil
    for _, g in ipairs({ MOB, OTHER }) do
        Damage(env, ns, g)
        Die(env, ns, g)
    end
    env.units.mouseover = { guid = MOB, name = "Kobold", dead = true }
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 2 } })
    _G.GetLootSourceInfo = sourceInfo
    eq(ns.db.sources[1234].loot[100].q, 2)
    eq(ns.db.sources[5678], nil)
end)

test("slots unreadable at LOOT_READY are read at LOOT_OPENED", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    _G.GetLootSlotType = function() return 1 end -- an item slot, not coin
    env.loot = { { name = "Rare Ring", q = 1, src = { { MOB, 1 } } } } -- no link yet
    ns.Dispatch("LOOT_READY")
    env.loot[1].id = 200
    ns.Dispatch("LOOT_OPENED")
    ns.Dispatch("LOOT_CLOSED")
    env.loot = {}
    _G.GetLootSlotType = nil
    eq(ns.db.sources[1234].loot[200].d, 1)
end)

test("AoE loot splits items by source", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    for _, g in ipairs({ MOB, MOB2, OTHER }) do
        Damage(env, ns, g)
        Die(env, ns, g)
    end
    Loot(env, ns, {
        { id = 100, name = "Linen Cloth", q = 3, src = { { MOB, 1 }, { MOB2, 2 } } },
        { id = 200, name = "Rare Ring", q = 1, src = { { OTHER, 1 } } },
    })
    local kob, other = ns.db.sources[1234], ns.db.sources[5678]
    eq(kob.kills, 2)
    eq(kob.attempts, 2)
    eq(kob.loot[100].d, 2)
    eq(kob.loot[100].q, 3)
    eq(other.loot[200].d, 1)
    eq(other.loot[100], nil)
end)

test("gathering cast attributes node loot", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Dispatch("UNIT_SPELLCAST_SENT", "player", "Silverleaf", "Cast-3-1", 2366)
    ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-1", 2366)
    Loot(env, ns, { { id = 765, name = "Silverleaf", q = 2, src = { { NODE, 2 } } } })
    local rec = ns.db.sources["go:1617"]
    ok(rec, "node source exists")
    eq(rec.kind, "herb")
    eq(rec.name, "Silverleaf")
    eq(rec.attempts, 1)
    eq(rec.loot[765].q, 2)
end)

test("fishing is tracked per zone", function()
    local env = Env({ map = 1411 })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-2", 7620)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { "GameObject-0-1-0-1-35591-01", 1 } } } })
    ok(ns.db.sources["fish:1411"], "fish source keyed by map")
    eq(ns.db.sources["fish:1411"].kind, "fish")
end)

test("only own loot messages count as received", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local got = {}
    ns.On("RECEIVED", function(id, q) got[#got + 1] = { id, q } end)
    ns.Dispatch("CHAT_MSG_LOOT", "Bob receives loot: |cffffffff|Hitem:100::|h[Linen Cloth]|h|r.")
    eq(#got, 0)
    ns.Dispatch("CHAT_MSG_LOOT", "You receive loot: |cffffffff|Hitem:100::|h[Linen Cloth]|h|rx3.")
    ns.Dispatch("CHAT_MSG_LOOT", "You receive loot: |cffffffff|Hitem:200::|h[Rare Ring]|h|r.")
    eq(#got, 2)
    eq(got[1][1], 100)
    eq(got[1][2], 3)
    eq(got[2][1], 200)
    eq(got[2][2], 1)
end)

test("coin looted is attributed to the source", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    env.loot = { { name = "12 Copper", q = 0, src = { { MOB, 0 } } } }
    ns.Dispatch("LOOT_OPENED")
    env.money = 12
    ns.Dispatch("PLAYER_MONEY")
    ns.Dispatch("LOOT_CLOSED")
    eq(ns.db.sources[1234].money, 12)
end)

test("a rare drop after a long wait is no dry streak", function()
    local env = Env()
    env.saved.settings.streakAlerts = true
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local said = {}
    ns.Print = function(text) said[#said + 1] = text end
    local function Kill(i, drop)
        local g = string.format("Creature-0-1-0-1-1234-%010d", i)
        Damage(env, ns, g)
        Die(env, ns, g)
        Loot(
            env,
            ns,
            { { id = drop and 200 or 100, name = drop and "Rare Ring" or "Linen Cloth", q = 1, src = { { g, 1 } } } }
        )
        Stub.T.now = Stub.T.now + 20
    end
    -- alerted at the attempt whose dry chance drops below 5 %: find it, then let the item drop right there
    for i = 1, 10 do
        Kill(i, i % 2 == 0)
    end
    local at
    for i = 11, 40 do
        Kill(i, false)
        if #said > 0 then
            at = i
            break
        end
    end
    ok(at, "alerted without a drop")
    said = {}
    ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Print = function(text) said[#said + 1] = text end
    ns.db.sources = {}
    for i = 1, 10 do
        Kill(i, i % 2 == 0)
    end
    for i = 11, at do
        Kill(i, i == at)
    end
    local rec = ns.db.sources[1234]
    eq(rec.loot[200].d, 6)
    eq(rec.streak[200], 0)
    eq(#said, 0, said[1])
end)

test("group kills switched off: a corpse looted in a group is not counted at all", function()
    local env = Env()
    env.saved.settings.countGroupKills = false
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    _G.IsInGroup = function() return true end
    _G.GetNumGroupMembers = function() return 3 end
    local seen = 0
    ns.On("LOOT", function() seen = seen + 1 end)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    _G.IsInGroup, _G.GetNumGroupMembers = nil, nil
    local rec = ns.db.sources[1234]
    eq(ns.Store.Base(rec), 0)
    eq(rec.loot[100], nil, "no drop without its kill")
    eq(seen, 1, "goals and sessions still see the loot")
end)

test("coin that arrives after the window is shared by its corpses and counts as one coin drop each", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Loot(env, ns, {
        { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } },
        { id = 100, name = "Linen Cloth", q = 1, src = { { OTHER, 1 } } },
    })
    env.money = 60
    ns.Dispatch("PLAYER_MONEY")
    env.money = 80
    ns.Dispatch("PLAYER_MONEY")
    for _, key in ipairs({ 1234, 5678 }) do
        eq(ns.db.sources[key].money, 40)
        eq(ns.db.sources[key].mc, 1)
    end
end)

test("item queue: everything queued is read, also while more is queued", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local It, read, queued = ns.Items, {}, 0
    It.Read = function(id)
        read[id] = true
        return "skip"
    end
    for round = 1, 300 do
        for _ = 1, round % 7 * 13 do
            queued = queued + 1
            It.Queue(100000 + queued)
        end
        It.Step()
    end
    while It.Pending() > 0 do
        It.Step()
    end
    for i = 1, queued do
        ok(read[100000 + i], "item " .. i .. " of " .. queued .. " never read")
    end
end)

test("prune keeps quests and objects and tells the readers", function()
    local env = Env()
    local function Old(kind) return { kind = kind, name = "x", attempts = 1, kills = 1, lb = 1, last = 1, loot = {} } end
    env.saved.sources = { [1] = Old("mob"), ["quest:5"] = Old("quest"), ["go:7"] = Old("object") }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.db.sources[1], nil)
    ok(ns.db.sources["quest:5"] and ns.db.sources["go:7"])
    ns.db.sources[1] = Old("mob")
    ns.db.sources[1].loot, ns.db.sources[1].streak = {}, {}
    local gen, told = ns.Store.gen, false
    ns.On("DATA_CHANGED", function() told = true end)
    eq(ns.Store.Prune(), 1)
    ok(told and ns.Store.gen > gen)
end)

test("wiping leaves a database every module can work with", function()
    local ns = Stub.Boot(ROOT, Env(), {})
    local before = {}
    for k, v in pairs(ns.db) do
        -- the logs for /wcx diag are tied to the session, which ends with the reload
        if type(v) == "table" and not k:find("Log$") and k ~= "diagCounts" then before[k] = true end
    end
    local reloaded = false
    _G.ReloadUI = function() reloaded = true end
    ns.Slash("clear confirm")
    _G.ReloadUI = nil
    ok(reloaded, "the session's state goes too")
    for k in pairs(before) do
        eq(type(ns.db[k]), "table", k)
    end
end)

test("a change made while the share string is built is in the next delta", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local rec = ns.Store.EnsureSource(1234, "Kobold", "mob")
    rec.kills, rec.lb = 50, 50
    ns.Store.Mark(rec)
    local encode = ns.Codec.Encode
    ns.Codec.Encode = function(snap)
        ns.Store.Mark(rec) -- a loot window between two frames of the job
        return encode(snap)
    end
    local _, info = ns.Report.ExportString(true)
    ok(rec.rv > info.rev, "rv " .. rec.rv .. ", uploaded " .. info.rev)
end)

test("vendor offers are found in the layer that has them", function()
    local env = Env()
    env.saved.vendors = { [7] = { nm = "Own", sp = {}, i = { [100] = { p = 5, st = 1 }, [300] = { p = 0, st = 1 } } } }
    env.community = {
        version = 1,
        generated = 1,
        sources = {},
        vendors = {
            [7] = {
                nm = "Own",
                sp = {},
                i = { [200] = { p = 9, st = 1 }, [300] = { p = 0, st = 1, x = { [765] = 3 } } },
            },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.Vendors.Offer(7, 100).p, 5)
    eq(ns.Vendors.Offer(7, 200).p, 9)
    eq(ns.Vendors.Offer(7, 300, 765).x[765], 3)
    eq(ns.Ways.For(200)[1].key, 7, "a way for every vendor of the index")
end)

test("format strings of the client become patterns, also with positional placeholders", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    eq(("Ihr erhaltet: [Ring]x12."):match(ns.Collector.FormatToPattern("Ihr erhaltet: %1$sx%2$d.")), "[Ring]")
    eq(select(2, ("Got (100%) Ring x12"):match(ns.Collector.FormatToPattern("Got (100%) %s x%d"))), "12")
    eq(("3 Gold"):match(ns.FormatPattern("%1$d Gold", "(.+)", "(%d+)")), "3")
    eq(("+1,5 bonus"):match(ns.FormatPattern("+%.1f bonus", "(.+)", "(%d+)")), "+1,5 bonus")
end)

test("the quest index survives a loot window", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local idx = ns.Quests.Index()
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    eq(ns.Quests.Index(), idx)
    ns.Fire("DATA_CHANGED", "quest")
    ok(ns.Quests.Index() ~= idx)
end)

test("reputation: a change reported in two batches counts once", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local F, added = ns.Factions, {}
    F.Add = function(_, fid, v)
        added[#added + 1] = fid .. ":" .. v
        return true
    end
    F.IdByName = function() return 72 end
    local function Chat() F.OnChat("Reputation with Stormwind increased by 25.") end
    F.OnStandingChanged(72, 100)
    F.OnStandingChanged(72, 125)
    Advance(ns, 0.5)
    Chat()
    Advance(ns, 5)
    eq(table.concat(added, " "), "72:25", "event first")
    added = {}
    Chat()
    Advance(ns, 0.5)
    F.OnStandingChanged(72, 150)
    Advance(ns, 5)
    eq(table.concat(added, " "), "72:25", "chat first")
    added = {}
    F.OnStandingChanged(72, 175)
    Advance(ns, 5)
    eq(table.concat(added, " "), "72:25", "event alone")
end)

test("dry streak and calibration recorded", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    for i = 1, 40 do
        local g = string.format("Creature-0-1-0-1-1234-%010d", i)
        Damage(env, ns, g)
        Die(env, ns, g)
        local slots = { { id = 100, name = "Linen Cloth", q = 1, src = { { g, 1 } } } }
        if i % 4 == 0 then slots[2] = { id = 200, name = "Rare Ring", q = 1, src = { { g, 1 } } } end
        Loot(env, ns, slots)
        Stub.T.now = Stub.T.now + 20
    end
    local rec = ns.db.sources[1234]
    eq(rec.kills, 40)
    eq(rec.loot[200].d, 10)
    eq(rec.streak[200], 0)
    ok(ns.db.kpi.cal[10] and ns.db.kpi.cal[10].c == 10, "100% bin calibrated for linen")
    ok(rec.pk >= 30, "pace measured")
    local pace = ns.Nav.Pace(1234)
    near(pace, 180, 1, "one kill every 20s = 180/h")
end)

-- ---------------------------------------------------------------- prices / AH

test("older saved files: day tables become one history string, empty source sets go", function()
    local env = Env()
    local today = math.floor((1700000000 + 1000) / 86400)
    env.saved = {
        version = 3,
        items = {
            [100] = { n = "Linen Cloth", src = {} },
            [200] = { n = "Wool Cloth", src = { [1234] = true } },
        },
        ah = {
            [100] = {
                last = { t = 1700000000, mi = 80, md = 100, mn = 101, mx = 140, q = 10 },
                days = {
                    [today - 1] = { mi = 80, md = 100, mn = 101, mx = 140, q = 10, c = 2 },
                    [today - 3] = { mi = 70, md = 90.5, mn = 95, mx = 120, q = 4 },
                },
            },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local rec = ns.db.ah[100]
    eq(rec.days, nil, "the old field is gone (older versions then see no history, not a string)")
    eq(rec.hd, (today - 3) .. ":70,90.5,95,120,4,1;" .. (today - 1) .. ":80,100,101,140,10,2")
    local days = ns.Prices.Days(rec)
    eq(days[today - 3].md, 90.5, "values survive")
    eq(days[today - 1].c, 2)
    eq(#ns.Prices.History(100), 2)
    eq(ns.Prices.Get(100).days, 2)
    eq(ns.db.items[100].src, nil, "empty source set removed")
    ok(ns.db.items[200].src[1234], "real ones kept")
    ns.Prices.Commit(100, { { p = 110, q = 3 } })
    eq(ns.Prices.Days(rec)[today].md, 110, "new scans go into the string")
    eq(#ns.Prices.History(100), 3)
    -- and an item seen at the auction house has no source set until it drops
    ns.Store.NoteItem(300, { n = "Silk Cloth", ql = 1 })
    eq(ns.db.items[300].src, nil)
    eq(ns.Prices.EncodeDays({}), "")
    eq(next(ns.Prices.DecodeDays("")), nil)
end)

test("price history rollup", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local P = ns.Prices
    P.Commit(100, { { p = 100, q = 5 }, { p = 120, q = 5 } })
    P.Commit(100, { { p = 80, q = 5 }, { p = 140, q = 5 } })
    local day = P.Day()
    local d = ns.Prices.Days(ns.db.ah[100])[day]
    eq(d.c, 2)
    eq(d.mi, 80)
    eq(d.mx, 140)
    local g = P.Get(100)
    eq(g.min, 80)
    eq(g.max, 140)
    ok(g.market > 0 and g.avg > 0)
    Stub.T.now = Stub.T.now + 86400
    P.Commit(100, { { p = 200, q = 1 } })
    eq(#P.History(100), 2)
    ok(P.Get(100).market > 150, "market leans to latest day")
    P.Commit(100, {})
    eq(P.Get(100).min, nil, "empty scan = nothing listed now")
    eq(P.Get(100).max, 200, "history kept")
end)

test("one absurd listing does not move the market value", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local P = ns.Prices
    local function Later(days) Stub.T.now = Stub.T.now + days * 86400 end
    P.Commit(100, { { p = 9800, q = 8 } })
    Later(8)
    P.Commit(100, { { p = 450000000, q = 2 } })
    local g = P.Get(100)
    eq(g.market, 9800, "the newest scan is the absurd one")
    eq(g.max, 9800)
    eq(g.avg, 9800)
    eq(P.OwnMarket(ns.db.ah[100]), 9800, "the export too")
    Later(8)
    P.Commit(100, { { p = 6600, q = 6 } })
    g = P.Get(100)
    eq(g.market, 6600, "the absurd day is left out")
    eq(g.max, 6600)
    eq(P.Ceiling(100), 6600 * 5)
    eq(#P.History(100), 3, "the history keeps every day")
    for _ = 1, 3 do
        Later(1)
        P.Commit(100, { { p = 60000, q = 6 } })
    end
    ok(P.Get(100).market > 45000, "a price that stays high is followed")
end)

test("the community's median exposes a single absurd own scan", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    ns.Store.CommunityPrice = function() return { t = 1, md = 8911, n = 13 } end
    ns.Prices.Commit(100, { { p = 450000000, q = 2 } })
    eq(ns.Prices.Get(100).market, 8911)
    ns.Prices.Commit(100, {})
    eq(ns.Prices.Get(100).min, nil, "nothing listed now")
    ns.Prices.Commit(200, { { p = 20000, q = 2 } })
    eq(ns.Prices.Get(200).market, 20000, "a higher but plausible own price stays")
end)

-- Fake C_AuctionHouse: results[itemId] = { rows = {...}, batches = { n1, n2, ... } } (rows visible per answer)
local function FakeAH(results, opts)
    opts = opts or {}
    local ah = { sent = {}, more = 0, replicated = 0, shown = {} }
    _G.Enum = { AuctionHouseSortOrder = { Price = 0 } }
    _G.C_AuctionHouse = {
        MakeItemKey = function(id) return { itemID = id } end,
        SendSearchQuery = function(key, sorts)
            if opts.fail then error(opts.fail) end
            -- the client checks the sort table's fields (AuctionHouseSortType)
            for _, sort in ipairs(sorts) do
                for field in pairs(sort) do
                    if field ~= "sortOrder" and field ~= "reverseSort" then
                        error("bad argument #5 to '?' (Current Field: [" .. field .. "])")
                    end
                end
                if type(sort.reverseSort) ~= "boolean" then
                    error("bad argument #5 to '?' (Current Field: [reverseSort])")
                end
            end
            ah.sent[#ah.sent + 1] = key.itemID
            ah.shown[key.itemID] = 1
        end,
        IsThrottledMessageSystemReady = function() return true end,
        GetNumCommoditySearchResults = function(id)
            local r = results[id]
            return r and r.batches[ah.shown[id] or 1] or 0
        end,
        HasFullCommoditySearchResults = function(id)
            local r = results[id]
            return not r or (ah.shown[id] or 1) >= #r.batches
        end,
        RequestMoreCommoditySearchResults = function(id)
            ah.more = ah.more + 1
            ah.shown[id] = (ah.shown[id] or 1) + 1
        end,
        GetCommoditySearchResultInfo = function(id, i) return results[id].rows[i] end,
        ReplicateItems = function() ah.replicated = ah.replicated + 1 end,
        -- opts.replicate: full scan rows { itemId, count, buyout }
        GetNumReplicateItems = function() return opts.replicate and #opts.replicate or 0 end,
        GetReplicateItemInfo = function(i)
            -- r[4]: the row's item name (default "x", false = not in the item cache), r[5] icon, r[6] quality
            local r = opts.replicate[i + 1]
            local name = r[4]
            if name == nil then
                name = "x"
            elseif name == false then
                name = nil
            end
            return name, r[5], r[2], r[6] or 1, true, 0, nil, 0, 0, r[3], 0, false, 0, 0, nil, true, r[1], true
        end,
    }
    local info = _G.C_AuctionHouse.GetCommoditySearchResultInfo
    _G.C_AuctionHouse.GetCommoditySearchResultInfo = function(id, i)
        ah.rowReads = (ah.rowReads or 0) + 1
        return info(id, i)
    end
    return ah
end

local function Rows(n, price)
    local rows = {}
    for i = 1, n do
        rows[i] = { unitPrice = price + i, quantity = 2 }
    end
    return rows
end

local function OpenAH(ns, lastFullScan)
    ns.db.meta.lastFullScan = lastFullScan
    ns.Dispatch("AUCTION_HOUSE_SHOW")
    Advance(ns, 2)
end

test("modern adapter follows up with *_ADDED results", function()
    local env = Env()
    local fake = FakeAH({ [100] = { rows = Rows(6, 50), batches = { 3, 6 } } })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    OpenAH(ns, Stub.T.epoch + Stub.T.now)
    eq(ns.AH.adapter.name, "modern")
    ns.AH.Stop()
    ns.AH.Queue(100)
    Advance(ns, 0.2)
    eq(#fake.sent, 1)
    ns.Dispatch("COMMODITY_SEARCH_RESULTS_UPDATED", 100)
    eq(fake.more, 1, "asked for more rows")
    eq(ns.db.ah[100], nil, "not committed while incomplete")
    ns.Dispatch("COMMODITY_SEARCH_RESULTS_ADDED", 100)
    eq(ns.db.ah[100].last.q, 12, "all 6 rows committed")
    eq(ns.db.ah[100].last.mi, 51)
    eq(ns.AH.stats.done, 1)
end)

test("timed-out search keeps partial results", function()
    local env = Env()
    FakeAH({ [100] = { rows = Rows(6, 50), batches = { 3, 6 } } })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    OpenAH(ns, Stub.T.epoch + Stub.T.now)
    ns.AH.Stop()
    ns.AH.Queue(100)
    Advance(ns, 0.2)
    ns.Dispatch("COMMODITY_SEARCH_RESULTS_UPDATED", 100)
    Advance(ns, 11)
    eq(ns.db.ah[100].last.q, 6, "first 3 rows kept")
    eq(ns.AH.stats.partial, 1)
end)

test("failing searches are reported and stop the queue", function()
    local env = Env()
    FakeAH({}, { fail = "search not allowed" })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    OpenAH(ns, Stub.T.epoch + Stub.T.now)
    ns.AH.Stop()
    for id = 1, 10 do
        ns.AH.Queue(id)
    end
    Advance(ns, 1)
    eq(ns.AH.stats.errors, 5)
    eq(#ns.AH.queue, 0, "queue stopped")
    ok(ns.AH.Status():find("search not allowed"), "error shown in status")
    local found
    for _, m in ipairs(Stub.chat) do
        if m:find("not answered") then found = true end
    end
    ok(found, "player told")
end)

test("auto scan runs full scan when old; items it did not list and bound items are not searched", function()
    local env = Env()
    local fake = FakeAH({})
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Store.ItemSources(100)[1234] = true
    ns.Store.ItemSources(200)[1234] = true
    ns.db.items[200].bd = 1 -- soulbound: never listed
    OpenAH(ns, nil)
    eq(fake.replicated, 1, "full scan on first open")
    ns.Dispatch("AUCTION_HOUSE_CLOSED")
    local now = Stub.T.epoch + Stub.T.now
    ns.Prices.Commit(100, { { p = 10, q = 1 } }, now - 7200)
    OpenAH(ns, now - 60)
    eq(fake.replicated, 1, "no second full scan within the hour")
    eq(#fake.sent, 0, "an item missing from the recent full scan is not searched")
    eq(ns.AH.QueueStale(true), 1, "forced: searched again, the bound item still not")
    eq(ns.AH.queue[1], 100)
end)

test("price history: scans of the newest day or later change the end of the string like a full rewrite", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local P = ns.Prices
    local DAY = 86400
    local t0 = 1000 * DAY
    local function Scan(id, p, t) P.Commit(id, { { p = p, q = 1 } }, t) end
    Scan(100, 10, t0)
    eq(ns.db.ah[100].hd, "1000:10,10,10,10,1,1", "first day")
    Scan(100, 20, t0 + 60)
    eq(ns.db.ah[100].hd, "1000:10,15,15,20,1,2", "same day averaged into the last entry")
    Scan(100, 30, t0 + 2 * DAY)
    eq(ns.db.ah[100].hd, "1000:10,15,15,20,1,2;1002:30,30,30,30,1,1", "a later day appended")
    Scan(100, 40, t0 + DAY)
    eq(ns.db.ah[100].hd, "1000:10,15,15,20,1,2;1001:40,40,40,40,1,1;1002:30,30,30,30,1,1", "an earlier day sorted in")
    Scan(100, 50, t0 + 61 * DAY)
    eq(
        ns.db.ah[100].hd,
        "1001:40,40,40,40,1,1;1002:30,30,30,30,1,1;1061:50,50,50,50,1,1",
        "days past KEEP_DAYS dropped"
    )
    Scan(100, 60, t0 + 200 * DAY)
    eq(ns.db.ah[100].hd, "1200:60,60,60,60,1,1", "all old days dropped")
end)

test("full scan: rows that arrive after reading started are read too", function()
    local rows = {}
    for i = 1, 40 do
        rows[i] = { i <= 20 and 100 or 200, 1, 10 }
    end
    local fake = FakeAH({}, { replicate = rows })
    local calls = 0
    _G.C_AuctionHouse.GetNumReplicateItems = function()
        calls = calls + 1
        return calls == 1 and 20 or 40
    end
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    OpenAH(ns, nil)
    eq(fake.replicated, 1)
    ns.Dispatch("REPLICATE_ITEM_LIST_UPDATE")
    for _ = 1, 20 do
        Advance(ns, 0.5)
    end
    eq(ns.db.ah[100].last.q, 20)
    eq(ns.db.ah[200].last.q, 20, "the late rows")
    local tm = ns.db.meta.fullScanTiming
    eq(tm.rows, 40)
    eq(tm.items, 2)
    ok(tm.wait >= 0 and tm.read >= 0 and tm.save >= 0, "phase timings")
end)

test("full scan: waits for the AH throttle and sends a dropped request again", function()
    local fake = FakeAH({}, { replicate = { { 100, 1, 10 } } })
    local ready = false
    _G.C_AuctionHouse.IsThrottledMessageSystemReady = function() return ready end
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    _G.C_AuctionHouse.ReplicateItems = function()
        fake.replicated = fake.replicated + 1
        -- the first request is dropped by the client
        if fake.replicated == 1 then ns.Dispatch("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED") end
    end
    OpenAH(ns, nil)
    eq(fake.replicated, 0, "not sent while the throttle is busy")
    ready = true
    Advance(ns, 0.5)
    eq(fake.replicated, 2, "the dropped request is sent again")
    Advance(ns, 5)
    eq(fake.replicated, 2, "an accepted request is not repeated")
    ns.Dispatch("REPLICATE_ITEM_LIST_UPDATE")
    for _ = 1, 10 do
        Advance(ns, 0.5)
    end
    eq(ns.db.ah[100].last.q, 1)
end)

test("full scan: rows that came without the event are read after the wait", function()
    local fake = FakeAH({}, { replicate = { { 100, 1, 10 } } })
    local n = 0
    _G.C_AuctionHouse.GetNumReplicateItems = function() return n end
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    OpenAH(ns, nil)
    eq(fake.replicated, 1)
    n = 1
    for _ = 1, 130 do
        Advance(ns, 1)
    end
    eq(ns.db.ah[100].last.q, 1)
end)

test("full scan: rows left from an earlier scan are not read as an answer", function()
    FakeAH({}, { replicate = { { 100, 1, 10 } } })
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    OpenAH(ns, nil)
    for _ = 1, 130 do
        Advance(ns, 1)
    end
    eq(ns.db.ah[100], nil)
    eq(ns.AH.adapter.Busy(), false, "gave up")
end)

test("full scan: rows are read and saved a few milliseconds per frame, as price levels", function()
    local rows = {}
    for i = 1, 3000 do
        -- item 100: 2000 auctions at 10 different unit prices; item 200: 1000 auctions of 5 at 50 each
        if i <= 2000 then
            rows[i] = { 100, 2, 2 * (100 + i % 10) }
        else
            rows[i] = { 200, 5, 250 }
        end
    end
    local fake = FakeAH({}, { replicate = rows })
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local clock = 0
    _G.debugprofilestop = function()
        clock = clock + 0.05 -- 20 clock reads per millisecond
        return clock
    end
    OpenAH(ns, nil)
    eq(fake.replicated, 1)
    ns.Dispatch("REPLICATE_ITEM_LIST_UPDATE")
    local frames = 0
    while not ns.db.ah[200] and frames < 2000 do
        frames = frames + 1
        ns.Tick(0.016)
        Stub.T.now = Stub.T.now + 0.016
    end
    ok(frames > 3, "spread over frames: " .. frames)
    local a, b = ns.db.ah[100].last, ns.db.ah[200].last
    eq(a.q, 4000)
    eq(a.mi, 100)
    eq(a.mx, 109)
    eq(b.q, 5000)
    eq(b.md, 50)
    local listings = {}
    for i = 1, 2000 do
        listings[i] = { p = rows[i][3] / rows[i][2], q = rows[i][2] }
    end
    local s = ns.Stats.Summarize(listings)
    eq(a.md, s.md, "same median as from single listings")
    eq(a.mn, s.mn, "same trimmed mean")
end)

test("price summary from levels equals the one from listings", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local listings, levels = {}, {}
    for i = 1, 400 do
        local p, q = 100 + (i * 37) % 50, 1 + i % 4
        listings[i] = { p = p, q = q }
        levels[p] = (levels[p] or 0) + q
    end
    listings[401], levels[99999] = { p = 99999, q = 1 }, 1
    local a, b = ns.Stats.Summarize(listings), ns.Stats.SummarizeLevels(levels)
    for _, f in ipairs({ "mi", "md", "mn", "mx", "q" }) do
        eq(a[f], b[f], f)
    end
    eq(a.l, 401, "listings counted")
    eq(ns.Stats.SummarizeLevels({}), nil)
end)

test("the AH window's own results are only read when they will be recorded", function()
    local fake = FakeAH({ [200] = { rows = Rows(400, 90), batches = { 400 } } })
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    OpenAH(ns, Stub.T.epoch + Stub.T.now)
    ns.AH.Stop()
    fake.shown[200] = 1
    ns.Dispatch("COMMODITY_SEARCH_RESULTS_UPDATED", 200)
    eq(ns.AH.stats.passive, 1)
    local reads = fake.rowReads
    for _ = 1, 10 do
        ns.Dispatch("COMMODITY_SEARCH_RESULTS_ADDED", 200) -- scrolling in the AH window
    end
    eq(fake.rowReads, reads, "no rows read during the cooldown")
end)

test("guild sync only shares prices of items WorldCodex tracks", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local rec = ns.Store.EnsureSource(1234, "Kobold", "mob")
    rec.kills, rec.lb, rec.attempts = 30, 30, 30
    ns.Store.AddDrop(1234, rec, 100, 1, "Linen Cloth") -- item 100 drops from the kobold
    for id = 5000, 5100 do
        ns.Prices.Commit(id, { { p = 10, q = 1 } })
    end
    ns.Prices.Commit(100, { { p = 12, q = 1 } })
    ns.db.farm.goals[765] = { count = 20 }
    ns.Prices.Commit(765, { { p = 7, q = 1 } })
    local snap = ns.Store.Snapshot({ minN = 3, ah = true, ahRelevant = true })
    ok(snap.ah[100] and snap.ah[765], "drops and farming goals")
    eq(snap.ah[5000], nil, "not every item of a full scan")
    ok(ns.Store.Snapshot({ ah = true }).ah[5000], "share strings keep all prices")
end)

test("watchdog records slow WorldCodex calls and long frames with WorldCodex's share", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local clock = 0
    _G.debugprofilestop = function() return clock end
    ns.RegisterEvent("BAG_UPDATE", function() clock = clock + 120 end)
    ns.Dispatch("BAG_UPDATE")
    local call = ns.slow.calls[1]
    ok(call and call.ms == 120 and call.what:find("event BAG_UPDATE", 1, true), call and call.what)
    Stub.T.now = Stub.T.now + 10 -- well after the loading screen
    ns.Tick(0.8)
    local fr = ns.slow.frames[1]
    ok(fr, "long frame kept")
    eq(fr.ms, 800)
    eq(fr.mine, 120, "WorldCodex's part of it")
    ok(fr.top:find("BAG_UPDATE", 1, true))
    ns.Tick(0.016)
    eq(#ns.slow.frames, 1, "short frames are not kept")
    eq(ns.db.perfLog, ns.slow, "kept in the saved file")
end)

test("watchdog labels slow timers and keeps the slowest call of a frame", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local clock = 0
    _G.debugprofilestop = function() return clock end
    ns.context = "event LOOT_CLOSED"
    ns.After(1, function() clock = clock + 70 end)
    ns.context = "idle"
    ns.Every(30, function() clock = clock + 60 end)
    ns.RegisterEvent("BAG_UPDATE", function() clock = clock + 5 end)
    ns.Dispatch("BAG_UPDATE")
    Stub.T.now = Stub.T.now + 40 -- both timers due, well after the loading screen
    ns.Tick(0.016)
    local labels = {}
    for _, c in ipairs(ns.slow.calls) do
        labels[#labels + 1] = c.what
    end
    local text = table.concat(labels, " | ")
    ok(text:find("timer from event LOOT_CLOSED", 1, true), text)
    ok(text:find("timer every 30s", 1, true), "recurring timer: " .. text)
    ns.Tick(0.4)
    local fr = ns.slow.frames[1]
    ok(fr, "long frame kept")
    eq(fr.mine, 130, "both timers")
    ok(fr.top and fr.top:find("timer from event LOOT_CLOSED", 1, true), "the slower timer: " .. tostring(fr.top))
    eq(fr.topMs, 70)
    ns.Tick(0.4)
    eq(ns.slow.frames[1].top, nil, "a frame without WorldCodex work names nothing")
end)

test("GuidId reads the npc id of modern and old GUIDs", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    eq(ns.GuidId("Creature-0-1465-0-2105-448-000043F59F"), 448)
    eq(ns.GuidId("GameObject-0-1-0-2-1617-00AB"), 1617)
    eq(ns.GuidId("Player-1234-0ABCDEF"), nil, "player GUIDs have no 6th field")
    eq(ns.GuidId("Creature-0-0-0-0-x12-0"), nil, "not a number")
    eq(ns.GuidId(""), nil)
    eq(ns.GuidId(nil), nil)
    eq(ns.GuidId("0xF13000007D000ABC"), 0x7D, "old hex GUID")
end)

test("Coin and ShortCoin fall back to letters without coin icons", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    _G.C_CurrencyInfo = _G.C_CurrencyInfo or {}
    local saved = _G.C_CurrencyInfo.GetCoinTextureString
    _G.C_CurrencyInfo.GetCoinTextureString = nil
    eq(ns.Coin(1234567.4), "123g 45s 67c")
    eq(ns.Coin(4567), "45s 67c")
    eq(ns.Coin(7), "7c")
    eq(ns.Coin(nil), "0c")
    eq(ns.ShortCoin(1234567), "123g")
    eq(ns.ShortCoin(14436), "1g44s")
    eq(ns.ShortCoin(4567), "45s67c")
    eq(ns.ShortCoin(7.6), "8c", "rounded")
    _G.C_CurrencyInfo.GetCoinTextureString = function() return "" end
    eq(ns.Coin(7), "7c", "an empty icon text falls back too")
    _G.C_CurrencyInfo.GetCoinTextureString = function(c) return "coins:" .. c end
    eq(ns.Coin(4567.5), "coins:4568", "icons get the rounded amount")
    _G.C_CurrencyInfo.GetCoinTextureString = saved
end)

test("HoveredObjectName skips units and items, also secret ones", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local tip, unit, link = _G.GameTooltip, nil, nil
    local savedShown, savedUnit, savedItem = tip.IsShown, tip.GetUnit, tip.GetItem
    tip.IsShown = function() return true end
    tip.GetUnit = function() return "name", unit end
    tip.GetItem = function() return "name", link end
    _G.GameTooltipTextLeft1 = { GetText = function() return "Copper Vein" end }
    eq(ns.HoveredObjectName(), "Copper Vein")
    unit = "mouseover"
    eq(ns.HoveredObjectName(), nil, "a unit")
    unit, link = nil, "|Hitem:2589|h"
    eq(ns.HoveredObjectName(), nil, "an item")
    local SECRET = {}
    _G.issecretvalue = function(v) return v == SECRET end
    unit, link = SECRET, nil
    eq(ns.HoveredObjectName(), nil, "a secret unit is still a unit")
    unit, link = nil, SECRET
    eq(ns.HoveredObjectName(), nil, "a secret link is still an item")
    _G.issecretvalue = nil
    tip.IsShown, tip.GetUnit, tip.GetItem = savedShown, savedUnit, savedItem
    _G.GameTooltipTextLeft1 = nil
end)

test("OtherFarmingAddon finds a loaded farming addon by its folder name", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local savedAddOns = _G.C_AddOns
    local addons = {
        { "Details", "Details!", true },
        { "Blackthornes_Farmer", "Blackthorne's Farmer", false },
    }
    _G.C_AddOns = {
        GetNumAddOns = function() return #addons end,
        GetAddOnInfo = function(i) return addons[i][1], addons[i][2] end,
        IsAddOnLoaded = function(name)
            for _, a in ipairs(addons) do
                if a[1] == name then return a[3] end
            end
        end,
    }
    eq(ns.OtherFarmingAddon(), nil, "installed but not loaded")
    addons[2][3] = true
    eq(ns.OtherFarmingAddon(), "Blackthorne's Farmer", "its title")
    addons[2][2] = ""
    eq(ns.OtherFarmingAddon(), "Blackthornes_Farmer", "the folder name without a title")
    _G.C_AddOns = savedAddOns
end)

test("an empty realm name from the client falls back to GetRealmName", function()
    local env = Env({ saved = { settings = {}, meta = { uid = "abcd00001111", rev = 1, realm = "" } } })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    _G.GetNormalizedRealmName = function() return "" end
    _G.GetRealmName = function() return "Die Aldor" end
    ns.Dispatch("PLAYER_LOGIN")
    eq(ns.db.meta.realm, "DieAldor")
    -- WoW Forever has no realms: both names empty, one market for everybody
    _G.GetRealmName = function() return "" end
    ns.db.meta.realm = nil
    ns.Dispatch("PLAYER_LOGIN")
    eq(ns.db.meta.realm, "Forever")
    _G.GetRealmName = nil
end)

test("a handler that fails over and over reaches the error handler once a minute", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local reported = 0
    _G.geterrorhandler = function()
        return function() reported = reported + 1 end
    end
    ns.RegisterEvent("UNIT_AURA", function() error("boom") end)
    for _ = 1, 200 do
        ns.Dispatch("UNIT_AURA", "nameplate1")
    end
    eq(reported, 1, "passed on once")
    local msg, e = next(ns.errors)
    ok(msg:find("boom", 1, true))
    eq(e.n, 200, "but counted")
    Advance(ns, 61)
    ns.Dispatch("UNIT_AURA", "nameplate1")
    eq(reported, 2, "again after a minute")
end)

test("secret values from unit, loot and tooltip APIs are ignored without errors", function()
    local env = Env()
    local calls = {}
    _G.TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) calls[kind] = fn end }
    _G.Enum = { TooltipDataType = { Item = 0, Unit = 2, Object = 4 } }
    local ns = Stub.Boot(ROOT, env)
    _G.issecretvalue = function(v) return v == MOB end -- the client hides this GUID (combat, instance)
    env.units.target = { guid = MOB, name = "Kobold" }
    ns.Dispatch("PLAYER_TARGET_CHANGED")
    ns.Dispatch("UNIT_HEALTH", "target")
    eq(ns.Collector._State().tagged[MOB], nil, "secret unit not tracked")
    eq(ns.GuidType(MOB), nil)
    -- loot whose source GUID is secret is not credited to that mob
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    eq(ns.db.sources[1234], nil)
    -- tooltip of a unit with a secret GUID: no lines, no error
    local lines = {}
    _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = tostring(text) end
    _G.GameTooltip.AddDoubleLine = function(_, a) lines[#lines + 1] = tostring(a) end
    calls[2](_G.GameTooltip, { guid = MOB })
    eq(#lines, 0)
    eq(next(ns.errors), nil, "no errors")
    _G.issecretvalue = nil
    _G.TooltipDataProcessor, _G.Enum = nil, nil
end)

test("mobs recorded without a name (secret unit names in instances) get it from the npc id", function()
    local env = Env({
        saved = {
            settings = {},
            -- recorded in a dungeon before: npc id only
            sources = {
                [11321] = { kind = "mob", kills = 3, lb = 3, attempts = 3, loot = { [100] = { d = 1, q = 1 } } },
            },
        },
    })
    local cached, asked = {}, 0
    _G.C_TooltipInfo = {
        GetHyperlink = function(link)
            asked = asked + 1
            if not cached[link] then
                cached[link] = true -- not in the creature cache yet: the client asks the server
                return { lines = {} }
            end
            local id = tonumber(link:match("(%d+)$"))
            local names = { [11321] = "Molten Elemental", [11320] = "Earthborer" }
            return names[id] and { lines = { { leftText = names[id] } } } or nil
        end,
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.db.sources[11321].name, nil, "not cached yet at login")
    local skin = ns.Store.EnsureSource("skin:11321", nil, "skin")
    ns.Store.EnsureSource("go:1617", nil, "herb") -- objects are not creatures
    Advance(ns, 4) -- a retry after a few seconds, also in combat
    eq(ns.db.sources[11321].name, "Molten Elemental")
    eq(skin.name, "Molten Elemental", "corpse gathering sources too")
    -- a creature the client already knows is named when it is recorded
    cached["unit:Creature-0-0-0-0-11320"] = true
    eq(ns.Store.EnsureSource(11320, nil, "mob").name, "Earthborer", "named right away")
    local before = asked
    Advance(ns, 30)
    eq(asked, before, "nothing left to look up")
    _G.C_TooltipInfo = nil
end)

test("displays never show a bare npc id when the creature cache knows the name", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local rec = ns.Store.EnsureSource(11320, nil, "mob")
    rec.kills, rec.lb, rec.attempts = 2, 2, 2
    eq((ns.Store.SourceMeta(11320)), "11320", "no name anywhere yet")
    _G.C_TooltipInfo = {
        GetHyperlink = function() return { lines = { { leftText = "Erdbohrer" } } } end,
    }
    Advance(ns, 4)
    eq((ns.Store.SourceMeta(11320)), "Erdbohrer")
    _G.C_TooltipInfo = nil
end)

test("dungeon mob tooltip: hidden GUID, the mob is found by its name", function()
    local calls = {}
    _G.TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) calls[kind] = fn end }
    _G.Enum = { TooltipDataType = { Item = 0, Unit = 2, Object = 4 } }
    local ns = Stub.Boot(ROOT, Env())
    local rec = ns.Store.EnsureSource(11320, "Erdbohrer", "mob")
    rec.kills, rec.lb, rec.attempts = 2, 2, 2
    ns.Store.AddDrop(11320, rec, 100, 2, "Linen Cloth")
    local hidden = "Creature-0-1-0-1-11320-0000ABCD01"
    _G.issecretvalue = function(v) return v == hidden end
    local lines = {}
    _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = tostring(text) end
    _G.GameTooltip.AddDoubleLine = function(_, a, b) lines[#lines + 1] = tostring(a) .. " | " .. tostring(b) end
    calls[2](_G.GameTooltip, { guid = hidden, lines = { { leftText = "Erdbohrer" } } })
    local text = table.concat(lines, "\n")
    ok(text:find("Linen Cloth", 1, true), "drops shown: " .. text)
    eq(ns.secrets["tooltip guid"], 1, "hidden GUID counted for the diagnostics")
    _G.issecretvalue, _G.TooltipDataProcessor, _G.Enum = nil, nil, nil
end)

test("in instances (no position) the zone is recorded and shown as the location", function()
    local env = Env({ map = 213 }) -- e.g. Ragefire Chasm
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    _G.C_Map.GetPlayerMapPosition = function() return nil end -- instances: no coordinates for addons
    _G.C_Map.GetMapInfo = function(id) return { name = id == 213 and "Flammenschlund" or ("Map" .. id) } end
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    local rec = ns.db.sources[1234]
    eq(rec.zn[213], 1, "zone counted")
    eq(next(rec.spawns), nil, "no position invented")
    eq(ns.Lookup.Zones(1234)[1].name, "Flammenschlund")
    local facts = ns.Report.SourceFacts(1234)
    ok(ns.Report.FactsText(facts):find("Location: Flammenschlund", 1, true), "location in the details")
    ok(ns.Report.ItemDetail(100):find("Flammenschlund", 1, true), "zone next to the item's source")
    local snap = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Report.ExportString()))
    eq(snap.src[1234].zn[213], 1, "shared")
    ns.db.meta.uid = "someoneelse00000"
    ns.db.sources[1234] = nil
    ns.Store.indexDirty = true
    ok(ns.Store.ImportPeer("p1", snap))
    eq(ns.Store.ZoneCounts(1234)[213], 1, "zone from a peer")
end)

test("names keep the language they were saved in after the client language changes", function()
    local env = Env({ locale = "enUS" })
    env.saved = {
        version = 3,
        meta = { locale = "deDE", uid = "own0000000000001", rev = 5, sealed = 5, rvInit = true },
        sources = {
            [1234] = {
                name = "Kobold-Tunnelratte",
                kind = "mob",
                kills = 10,
                lb = 10,
                attempts = 0,
                rv = 5,
                loot = { [100] = { d = 2, q = 2 } },
            },
            [4321] = { name = "Hogger", kind = "mob", kills = 5, lb = 5, attempts = 0, lc = "enUS", loot = {}, rv = 5 },
        },
        items = { [100] = { n = "Leinenstoff", ql = 1, fx = { { "use", "Benutzen: x" } }, dv = 1, rv = 5 } },
        vendors = { [77] = { nm = "Händlerin", i = {}, sp = {}, rv = 5 } },
        npcs = { [78] = { nm = "Wache", sp = {}, f = { gossip = true }, rv = 5 } },
        spells = { [133] = { n = "Feuerball", rv = 5 } },
        trainers = { [79] = { nm = "Lehrer", tt = "general", s = { ["n:Kochen"] = { nm = "Kochen" } }, rv = 5 } },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local db = ns.db
    eq(db.meta.locale, "enUS")
    eq(db.sources[1234].lc, "deDE", "saved before the switch")
    eq(db.sources[4321].lc, nil, "saved in the language that is current again")
    eq(db.items[100].lc, "deDE")
    eq(db.vendors[77].lc, "deDE")
    eq(db.npcs[78].lc, "deDE")
    eq(db.spells[133].lc, "deDE")
    eq(db.trainers[79].lc, "deDE")
    eq(db.trainers[79].s["n:Kochen"].lc, "deDE", "named trainer services too")

    -- the share string says which names are German although the client is English now
    local snap = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Report.ExportString()))
    eq(snap.lc, "enUS")
    eq(snap.src[1234].lc, "deDE")
    eq(snap.src[4321].lc, nil, "a record in the snapshot's language carries no lc")
    eq(snap.vd and snap.vd[77].lc, "deDE")
    eq(snap.it and snap.it[100].lc, "deDE")

    -- an own name in another language comes after a name in this one
    db.peers.p9 = {
        uid = "peer000000000009",
        rev = 1,
        lc = "enUS",
        src = { [1234] = { nm = "Kobold Tunnel Rat", k = "mob", n = 3 } },
    }
    eq((ns.Store.SourceMeta(1234)), "Kobold Tunnel Rat")
    db.peers.p9 = nil
    eq((ns.Store.SourceMeta(1234)), "Kobold-Tunnelratte", "still shown when nothing better is known")

    -- read again in the current language: the record is English and news for the next share string
    local rev = db.sources[1234].rv
    ns.Store.EnsureSource(1234, "Kobold Tunnel Rat", "mob")
    eq(db.sources[1234].lc, nil)
    ok(db.sources[1234].rv > rev, "marked")
    ns.Store.RefreshItemInfo(100)
    eq(db.items[100].n, "Linen Cloth")
    eq(db.items[100].lc, nil)
    eq(db.items[100].fx, nil, "German effect texts dropped, read again")
    eq(db.items[100].dv, nil)
end)

test("peer deltas of another language keep the language of the earlier records", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local function Mob(nm) return { nm = nm, k = "mob", n = 10, m = 0, l = { [100] = { 1, 1 } }, sp = {} } end
    ok(
        ns.Store.ImportPeer(
            "p1",
            { v = 1, uid = "peer000000000001", rev = 3, lc = "deDE", src = { [1] = Mob("Wolf-DE"), [2] = Mob("Bär") } }
        )
    )
    ok(ns.Store.ImportPeer("p1", {
        v = 2,
        base = 3,
        uid = "peer000000000001",
        rev = 4,
        lc = "enUS",
        src = {
            [2] = Mob("Bear"),
            [3] = { nm = "Eber", lc = "deDE", k = "mob", n = 5, m = 0, l = {}, sp = {} },
        },
    }))
    local peer = ns.db.peers.p1
    eq(peer.lc, "enUS")
    eq(peer.src[1].lc, "deDE", "kept from the German import")
    eq(peer.src[2].lc, nil, "replaced by the English delta")
    eq(peer.src[3].lc, "deDE", "a record's own language")
end)

test("instances without even a map id: the instance is the zone", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    _G.C_Map.GetBestMapForUnit = function() return nil end -- confirmed on WoW Forever in dungeons
    _G.IsInInstance = function() return true, "party" end
    _G.GetInstanceInfo = function() return "Flammenschlund", "party", 1, "Normal", 5, 0, false, 389 end
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    eq(ns.db.sources[1234].zn[-389], 1, "keyed by the negative instance id")
    eq(ns.Lookup.Zones(1234)[1].name, "Flammenschlund")
    ok(ns.Report.ItemDetail(100):find("Flammenschlund", 1, true), "where the item drops")
    eq(ns.Collector.LootLog()[1].zone, -389, "loot log says which instance")
    local snap = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Report.ExportString()))
    eq(snap.src[1234].zn[-389], 1, "negative instance ids survive validation")
    ns.db.maps[-389] = nil
    eq(ns.MapName(-389), "Instance 389", "an instance this client has no name for")
    _G.IsInInstance, _G.GetInstanceInfo = nil, nil
end)

test("instances that give the outside map but no position: the instance is the zone", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    -- seen in Krol'dok on WoW Forever: Eastern Kingdoms (1415), no position
    _G.C_Map.GetBestMapForUnit = function() return 1415 end
    _G.C_Map.GetPlayerMapPosition = function() return nil end
    _G.IsInInstance = function() return true, "party" end
    _G.GetInstanceInfo = function() return "Krol'dok", "party", 1, "Normal", 5, 0, false, 2998 end
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    local zn = ns.db.sources[1234].zn
    eq(zn[-2998], 1, "keyed by the negative instance id")
    eq(zn[1415], nil, "not on the continent")
    eq(ns.Collector.LootLog()[1].zone, -2998, "loot log says which instance")
    _G.IsInInstance = function() return false end
    eq(ns.PlayerZone(), 1415, "outside an instance a map without a position stays the zone")
    _G.IsInInstance, _G.GetInstanceInfo = nil, nil
end)

test("older saved files: zone counts on the maps outside Krol'dok and City of Dalaran move to the instances", function()
    local env = Env()
    env.saved = {
        version = 3,
        sources = {
            [258042] = {
                kind = "mob",
                name = "Twilight Grunt",
                kills = 13,
                lb = 13,
                loot = {},
                zn = { [1415] = 13, [-3039] = 2 },
            },
            [246664] = { kind = "mob", name = "Fragmented Sentry", kills = 9, lb = 9, loot = {}, zn = { [1416] = 9 } },
            [3119] = { kind = "mob", name = "Kolkar Drudge", kills = 1, lb = 1, loot = {}, zn = { [-389] = 1 } },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local src = ns.db.sources
    eq(src[258042].zn[-3039], 15, "Krol'dok")
    eq(src[258042].zn[1415], nil)
    eq(src[246664].zn[-2959], 9, "City of Dalaran")
    eq(src[3119].zn[-389], 1, "other instances stay")
    ok(src[258042].rv > src[3119].rv, "moved records are part of the next upload")
    ok(ns.db.meta.dungeonZones, "once")
end)

-- Continent 1415 spans world x/y 0..1000; its zone 1436 lies at continent x 0.35-0.45, y 0.70-0.90.
local function ContinentMaps(env)
    local zone = { x0 = 0.35, x1 = 0.45, y0 = 0.70, y1 = 0.90 }
    local function Vec(x, y)
        return { GetXY = function() return x, y end }
    end
    local INFO = {
        [1415] = { mapID = 1415, name = "Eastern Kingdoms", mapType = 2 },
        [1436] = { mapID = 1436, name = "Westfall", mapType = 3, parentMapID = 1415 },
        [9001] = { mapID = 9001, name = "Jangolode Mine", mapType = 5, parentMapID = 1436 },
    }
    env.cMap = {
        GetMapInfo = function(id) return INFO[id] or { mapID = id, name = "Map" .. id, mapType = 3 } end,
        GetMapInfoAtPosition = function(map, x, y)
            -- a micro map inside the zone
            if map == 1415 and x >= zone.x0 and x <= zone.x1 and y >= zone.y0 and y <= zone.y1 then
                return INFO[9001]
            end
        end,
        GetWorldPosFromMapPos = function(map, pos)
            local x, y = pos:GetXY()
            if map == 1436 then
                x, y = zone.x0 + x * (zone.x1 - zone.x0), zone.y0 + y * (zone.y1 - zone.y0)
            end
            return 0, Vec(x * 1000, y * 1000)
        end,
        GetMapPosFromWorldPos = function(_, world, toMap)
            local x, y = world:GetXY()
            x, y = x / 1000, y / 1000
            if toMap == 1436 then
                x, y = (x - zone.x0) / (zone.x1 - zone.x0), (y - zone.y0) / (zone.y1 - zone.y0)
            end
            return 0, Vec(x, y)
        end,
    }
    env.map = 1415
end

test("caves where the client gives the continent: the position goes into the zone", function()
    local env = Env()
    ContinentMaps(env)
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    env.pos = { 0.405, 0.795 } -- Westfall on the Eastern Kingdoms map
    local map, x, y = ns.PlayerLocation()
    eq(map, 1436, "Westfall, not the micro map and not the continent")
    ok(math.abs(x - 0.55) < 1e-9 and math.abs(y - 0.475) < 1e-9, "position on the zone map")
    env.pos = { 0.9, 0.1 } -- no zone there
    map, x = ns.PlayerLocation()
    eq(map, 1415, "stays on the continent")
    eq(x, 0.9)
    env.map, env.pos = 1436, { 0.2, 0.3 }
    map, x = ns.PlayerLocation()
    eq(map, 1436, "zone maps are kept")
    eq(x, 0.2)
end)

test("older saved files: spawn cells on a continent move into the zone", function()
    local env = Env()
    env.saved = {
        version = 3,
        sources = {
            [594] = {
                kind = "mob",
                name = "Defias Henchman",
                kills = 7,
                lb = 7,
                loot = {},
                spawns = { [1415] = { [4079] = 3, [9010] = 1 }, [1436] = { [5547] = 2 } },
            },
        },
    }
    ContinentMaps(env)
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local sp = ns.db.sources[594].spawns
    -- cell 4079 = continent (0.405, 0.795) -> Westfall (0.55, 0.475) = cell 5547
    eq(sp[1436][5547], 5, "joined with the zone's own cell")
    eq(sp[1415][4079], nil, "moved")
    eq(sp[1415][9010], 1, "no zone covers it: stays")
    ok(ns.db.meta.continentSpawns, "once")
end)

test("names hidden inside the dungeon are looked up after leaving it", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local inside = true
    _G.issecretvalue = function(v) return v == "HIDDEN" end
    _G.C_TooltipInfo = {
        GetHyperlink = function()
            if inside then return { lines = { { leftText = "HIDDEN" } } } end
            return { lines = { { leftText = "Ragefire Trogg" } } }
        end,
    }
    local rec = ns.Store.EnsureSource(11318, nil, "mob")
    rec.kills, rec.lb, rec.attempts = 2, 2, 2
    Advance(ns, 300) -- a long dungeon run: far more than the tries a normal miss gets
    eq(rec.name, nil, "hidden in the dungeon")
    inside = false
    Advance(ns, 5)
    eq(rec.name, "Ragefire Trogg", "hidden lookups were not counted as failures")
    _G.C_TooltipInfo.GetHyperlink = function() return nil end
    local other = ns.Store.EnsureSource(11319, nil, "mob")
    Advance(ns, 300)
    _G.C_TooltipInfo.GetHyperlink = function() return { lines = { { leftText = "Ragefire Shaman" } } } end
    Advance(ns, 10)
    eq(other.name, nil, "a real miss gives up after a while")
    ns.Dispatch("PLAYER_ENTERING_WORLD")
    Advance(ns, 5)
    eq(other.name, "Ragefire Shaman", "and is asked again in the next zone")
    _G.issecretvalue, _G.C_TooltipInfo = nil, nil
end)

test("an empty loot window without any source records nothing", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Loot(env, ns, {})
    eq(ns.db.sources["kind:other"], nil)
    ok(ns.Collector.LootLog()[1].empty, "but it is in the loot log")
end)

test("the sources list has a zone column (instances: the dungeon)", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env)
    _G.C_Map.GetBestMapForUnit = function() return nil end
    _G.IsInInstance = function() return true, "party" end
    _G.GetInstanceInfo = function() return "Flammenschlund", "party", 1, "Normal", 5, 0, false, 389 end
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    ns.Browser.Toggle("sources")
    local row
    for _, r in ipairs(ns.Page._State().rows) do
        if r.id == 1234 then row = r end
    end
    ok(row, "kobold listed")
    local zone
    for _, col in ipairs(ns.Page.types.list.Columns["list:sources"]) do
        if col.key == "zone" then zone = col.text(row) end
    end
    eq(zone, "Flammenschlund")
    _G.IsInInstance, _G.GetInstanceInfo = nil, nil
end)

test("the sources list has a page tab per kind and opens the one shown last", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env)
    local mob = ns.Store.EnsureSource(1234, "Kobold", "mob")
    mob.kills, mob.lb, mob.lmin, mob.lmax, mob.cls = 3, 3, 5, 6, "elite"
    ns.Store.EnsureSource("skin:1234", "Kobold", "skin").attempts = 2
    ns.Store.EnsureSource("de:300", "Battered Sword", "disenchant").attempts = 1
    ns.Store.EnsureSource("quest:77", "Kobold Candles", "quest").attempts = 1
    ns.Store.EnsureSource("go:1617", "Battered Chest", "object").attempts = 1
    ns.Browser.Toggle("sources")
    local st = ns.Page._State()
    eq(table.concat(st.tabs, ","), "mobs,professions,quests,objects", "no empty 'other' tab")
    eq(st.tab, "mobs")
    eq(#st.rows, 1, "only mobs")
    local level
    for _, col in ipairs(ns.Page.types.list.Columns["list:sources:level"]) do
        if col.key == "level" then level = col.text(st.rows[1]) end
    end
    ok(level and level:find("5%-6"), "the mobs tab shows the level: " .. tostring(level))
    eq(select(2, ns.Page.SourceMarks(st.rows[1], 1234)), "elite", "its icon is marked elite")
    -- two lines per row: the name's cell covers exactly the columns that are only headers, and its
    -- second line shows their values
    for colset, cols in pairs(ns.Page.types.list.Columns) do
        if colset:find("^list:sources") then
            for i, col in ipairs(cols) do
                eq(col.headOnly or false, i > 1 and i <= cols[1].span, colset .. " column " .. i)
            end
        end
    end
    local r = { id = 1234, lmin = 5, lmax = 6, cls = false, _zone = "Elwynn Forest" }
    local name = ns.Page.types.list.Columns["list:sources:level"][1]
    eq(name.sub(r), "5-6 · Elwynn Forest")
    r._zone = ""
    eq(name.sub(r), "5-6", "no separator without a zone")

    ns.Page.Show({ type = "list", id = "sources", tab = "professions" })
    local keys = {}
    for _, r in ipairs(ns.Page._State().rows) do
        keys[#keys + 1] = tostring(r.id)
    end
    table.sort(keys)
    eq(table.concat(keys, ","), "de:300,skin:1234", "gathering and processing")
    ns.Page.Show({ type = "source", id = 1234 })
    ns.Browser.Toggle("sources")
    eq(ns.Page._State().tab, "professions", "back on the tab shown last")
end)

test("a disenchanted item's source links the item: icon, tooltip, page and quality frame", function()
    local env = Env()
    env.items[300] = { name = "Battered Sword", quality = 2, texture = "Interface\\Icons\\INV_Sword_04" }
    local ns = Stub.Boot(ROOT, env)
    local rec = ns.Store.EnsureSource("de:300", "Battered Sword", "disenchant")
    rec.attempts = 1
    eq(ns.Lookup.InputItem("de:300"), 300)
    eq(ns.Lookup.InputItem("skin:300"), nil, "corpse gathering is no item")
    eq(ns.Lookup.InputItem(300), nil)
    eq(ns.Page.SourceIcon("de:300", "disenchant"), "Interface\\Icons\\INV_Sword_04", "the item's icon")
    eq(ns.Page.SourceMarks({}, "de:300"), 2, "framed in the item's quality")
    local facts = ns.Report.SourceFacts("de:300")
    local entry = facts.sections[1].rows[1]
    eq(entry.itemId, 300, "an entry that opens the item")
    ns.Page.Show({ type = "source", id = "de:300" })
    local icon = ns.Page._State().right.icon
    eq(icon.link, "item:300", "the heading's picture shows the item's tooltip")
    eq(icon.open.id, 300, "and opens its page")
end)

test("icon marks: quality border instead of the spellbook frame, elite and rare art", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env)
    local W = ns.Widgets
    _G.GetFileIDFromPath = function(path) return path == "Interface\\Common\\WhiteIconFrame" and 1 or nil end
    _G.C_Texture = {
        GetAtlasInfo = function(name)
            if name:find("portraiton") or name:find("nameplates") or name:find("^spellbook%-item%-iconframe") then
                return { width = 80, height = 60 }
            end
        end,
    }
    local p = W.Picture(UIParent, 36)
    ok(p.frameBorder and p.frameShadow, "the spellbook frame and its shadow")
    local shown, masks = {}, 0
    p.frameBorder.Hide = function() shown.frame = false end
    p.frameBorder.Show = function() shown.frame = true end
    p.frameShadow.Hide = function() shown.shadow = false end
    p.frameShadow.Show = function() shown.shadow = true end
    p.CreateMaskTexture = function() return CreateFrame("Frame") end
    p.tex.AddMaskTexture = function() masks = masks + 1 end
    p.tex.RemoveMaskTexture = function() masks = masks - 1 end
    local bordered, classed = W.IconMarks(p, p.tex, 4, nil)
    ok(bordered and not classed, "a quality border")
    p:SetStyle(4, nil)
    eq(shown.frame, false, "items: the quality border replaces the spellbook frame")
    eq(shown.shadow, false, "and its shadow")
    eq(masks, 0, "square")
    p:SetStyle(nil, "normal")
    eq(masks, 1, "creatures: a round portrait")
    eq(shown.frame, false, "in the gold ring instead of the spellbook frame")
    p:SetStyle(nil, nil)
    eq(masks, 0, "square again for anything else")
    eq(shown.frame, true, "with the spellbook frame")
    eq(shown.shadow, true)
    eq(ns.Lookup.CreatureClass(1234), "normal", "a creature of unknown classification")
    eq(ns.Lookup.CreatureClass("go:1617"), nil, "objects are no creatures")
    bordered, classed = W.IconMarks(p, p.tex, nil, "rareelite")
    ok(not bordered and classed, "with the elite art")
    bordered, classed = W.IconMarks(p, p.tex, nil, "normal")
    ok(not bordered and not classed, "normal creatures: nothing")
    _G.GetFileIDFromPath, _G.C_Texture = nil, nil
end)

test("icon marks: the elite art stays mirrored on every refresh, items above common glow", function()
    local ns = Stub.Boot(ROOT, Env())
    local W = ns.Widgets
    _G.GetFileIDFromPath = function() return 1 end
    _G.C_Texture = {
        GetAtlasInfo = function()
            return {
                width = 99,
                height = 81,
                file = 4567,
                leftTexCoord = 0.1,
                rightTexCoord = 0.5,
                topTexCoord = 0,
                bottomTexCoord = 0.4,
            }
        end,
    }
    local made = {}
    local holder = CreateFrame("Frame")
    holder.CreateTexture = function()
        local t = CreateFrame("Frame")
        t.SetTexCoord = function(_, ...) t.coords = table.concat({ ... }, ",") end
        t.SetBlendMode = function(_, mode) t.blend = mode end
        made[#made + 1] = t
        return t
    end
    local icon = CreateFrame("Frame")
    icon.GetWidth = function() return 40 end
    for _ = 1, 3 do
        W.IconMarks(holder, icon, nil, "elite")
        eq(made[1].coords, "0.5,0.1,0,0.4", "mirrored the same way each time")
    end
    W.IconMarks(holder, icon, 3, nil)
    local glow
    for _, t in ipairs(made) do
        if t.blend == "ADD" then glow = t end
    end
    ok(glow, "a rare item glows like in the bags")
    _G.SlashCmdList.WORLDCODEX("diag frame 4 -2 1.1 1.2")
    eq(W.ringTune.dx, 4)
    eq(W.ringTune.dy, -2)
    eq(W.ringTune.scale, 1.1)
    eq(W.RING_SCALE, 1.2, "the art can be moved in game")
    _G.SlashCmdList.WORLDCODEX("diag frame")
    eq(W.ringTune.dx, 4, "no values: only printed")
    _G.GetFileIDFromPath, _G.C_Texture = nil, nil
end)

test("list icons get the slot frame although the client gives their size back slightly smaller", function()
    local ns = Stub.Boot(ROOT, Env())
    _G.GetFileIDFromPath = function() return 1 end
    local W = ns.Widgets
    local function Frames(size)
        local holder, files, snapped = CreateFrame("Frame"), {}, 0
        holder.CreateTexture = function()
            local t = CreateFrame("Frame")
            t.SetTexture = function(_, file) files[file] = true end
            t.SetSnapToPixelGrid = function() snapped = snapped + 1 end
            return t
        end
        local icon = holder:CreateTexture()
        W.IconMarks(holder, icon, 2, nil, size)
        return files["Interface\\Buttons\\UI-Quickslot2"], snapped
    end
    local slot, snapped = Frames(27.999)
    ok(slot, "slot frame")
    eq(snapped, 4, "icon, border, slot frame and glow scale alike")
    ok(not Frames(19), "not in one-line rows")
    _G.GetFileIDFromPath = nil
end)

test("table rows: creatures get the ring art around a smaller portrait, items keep their size", function()
    local ns = Stub.Boot(ROOT, Env())
    local asked = {}
    _G.C_Texture = {
        GetAtlasInfo = function(name)
            asked[name] = true
            return { width = 99, height = 99 }
        end,
    }
    local cols = {
        {
            key = "name",
            title = "Name",
            w = 100,
            text = function(r) return r.name end,
            icon = function() return 1 end,
            marks = function(r) return r.quality, r.cls end,
        },
    }
    local t = ns.Charts.Table(CreateFrame("Frame"), cols, { rows = 1, rowH = 34 })
    local icon, size = t.rowFrames[1].icons[1], nil
    icon.SetSize = function(_, w) size = w end
    icon.GetWidth = function() return size end
    t:SetData({ { name = "Skeletal Guardian", cls = "elite" } })
    eq(size, 22, "the dragon (1.5 times the portrait) fits into the row")
    ok(asked[ns.Widgets.CLASS_ART.elite.ring], "the dragon around the portrait")
    ok(not asked[ns.Widgets.CLASS_ART.elite.badge], "not the badge in its corner")
    t:SetData({ { name = "Runecloth", quality = 1 } })
    eq(size, 28, "an item in the same row afterwards")
    _G.C_Texture = nil
end)

test("icon marks: a picture sizes them by its own size, not its anchored texture's", function()
    local ns = Stub.Boot(ROOT, Env())
    local W = ns.Widgets
    _G.GetFileIDFromPath = function() return 1 end
    local p = W.Picture(UIParent, 36)
    p.GetWidth = function() return 36 end
    -- before the first layout pass the texture placed by SetAllPoints has no width of its own
    p.tex.GetWidth = function() return 64 end
    local made = {}
    p.CreateTexture = function()
        local t = CreateFrame("Frame")
        t.SetSize = function(_, w) t.w = w end
        t.SetBlendMode = function(_, mode) t.blend = mode end
        made[#made + 1] = t
        return t
    end
    p:SetStyle(3, nil)
    local glow
    for _, t in ipairs(made) do
        if t.blend == "ADD" then glow = t end
    end
    ok(glow, "a rare item glows")
    eq(glow.w, 36 * 67 / 37, "sized for the 36 px picture")
    _G.GetFileIDFromPath = nil
end)

test("dungeon mobs get level and classification from the looted corpse under the mouse", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local hidden = "Creature-0-1-0-1-1234-HIDDEN"
    env.units.mouseover = { guid = hidden, dead = true, level = 15, classification = "elite" }
    _G.issecretvalue = function(v) return v == hidden end
    -- the loot window still names the corpse
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    local rec = ns.db.sources[1234]
    eq(rec.lmin, 15)
    eq(rec.lmax, 15)
    eq(rec.cls, "elite")
    ok(ns.Collector.LootLog()[1].corpse, "noted in the loot log")
    -- several corpses in one window: whose level it is would be a guess
    env.units.mouseover.level = 60
    Loot(env, ns, {
        { id = 100, name = "Linen Cloth", q = 1, src = { { MOB2, 1 } } },
        { id = 200, name = "Rare Ring", q = 1, src = { { OTHER, 1 } } },
    })
    eq(rec.lmax, 15, "not taken")
    _G.issecretvalue = nil
end)

test("mob tooltip through the tooltip data callback (readable GUID)", function()
    local calls = {}
    _G.TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) calls[kind] = fn end }
    _G.Enum = { TooltipDataType = { Item = 0, Unit = 2, Object = 4 } }
    local ns = Stub.Boot(ROOT, Env())
    local rec = ns.Store.EnsureSource(1234, "Kobold", "mob")
    rec.kills, rec.lb, rec.attempts = 10, 10, 10
    ns.Store.AddDrop(1234, rec, 100, 1, "Linen Cloth")
    local lines = {}
    _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = tostring(text) end
    _G.GameTooltip.AddDoubleLine = function(_, a, b) lines[#lines + 1] = tostring(a) .. " | " .. tostring(b) end
    calls[2](_G.GameTooltip, { guid = MOB, lines = { { leftText = "Kobold" } } })
    ok(table.concat(lines, "\n"):find("Linen Cloth", 1, true), "drops shown")
    eq(ns.counts["unit tooltip"], 1)
    eq(ns.counts["unit tooltip: lines added"], 1)
    _G.TooltipDataProcessor, _G.Enum = nil, nil
end)

test("scan button searches immediately and own searches are recorded", function()
    local env = Env()
    local fake =
        FakeAH({ [100] = { rows = Rows(2, 10), batches = { 2 } }, [200] = { rows = Rows(4, 90), batches = { 4 } } })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    OpenAH(ns, Stub.T.epoch + Stub.T.now)
    ns.AH.Stop()
    ok(ns.AH.SearchNow(100), "started without waiting for a frame")
    eq(fake.sent[#fake.sent], 100)
    ns.Dispatch("COMMODITY_SEARCH_RESULTS_UPDATED", 100)
    eq(ns.db.ah[100].last.q, 4)
    fake.shown[200] = 1
    ns.Dispatch("COMMODITY_SEARCH_RESULTS_UPDATED", 200)
    eq(ns.db.ah[200].last.mi, 91, "search made in the AH window recorded")
    eq(ns.AH.stats.passive, 1)
    ns.Dispatch("COMMODITY_SEARCH_RESULTS_UPDATED", 200)
    eq(ns.AH.stats.passive, 1, "repeated events not double recorded")
end)

-- ---------------------------------------------------------------- layers / sync

local function SeedKobold(ns, kills, drops)
    local rec = ns.Store.EnsureSource(1234, "Kobold", "mob")
    rec.kills, rec.attempts, rec.lb = kills, kills, kills
    rec.loot[100] = { d = drops, q = drops }
    ns.Store.ItemSources(100)[1234] = true
    ns.Store.AddSpawn(rec, 1429, 0.40, 0.60)
    ns.Store.indexDirty = true
    return rec
end

test("sync transfers a snapshot and never double counts", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    SeedKobold(ns, 50, 10)
    ns.Sync.SendSnapshot("WHISPER", "Bob")
    Advance(ns, 60)
    local chunks = {}
    for _, m in ipairs(Stub.sent) do
        if m.msg:sub(1, 2) == "D:" then chunks[#chunks + 1] = m.msg end
    end
    ok(#chunks >= 1, "chunks sent")
    for _, m in ipairs(Stub.sent) do
        ok(#m.msg <= 255, "message size")
    end
    local uid = ns.db.meta.uid
    ns.db.meta.uid = "receiveruid00000"
    for _, msg in ipairs(chunks) do
        ns.Sync.OnMessage("WorldCodex", msg, "WHISPER", "Alice-TestRealm")
    end
    eq(next(ns.db.peers), nil, "nobody asked for it")
    ns.Sync.OnMessage("WorldCodex", "V:" .. uid .. ":5", "WHISPER", "Alice-TestRealm")
    ns.Sync.OnMessage("WorldCodex", chunks[1], "WHISPER", "Alice-TestRealm")
    eq(next(ns.db.peers), nil, "a stranger's advertisement is not one")
    ns.Sync.OnMessage("WorldCodex", "V:" .. uid .. ":5", "GUILD", "Alice-TestRealm")
    for _, msg in ipairs(chunks) do
        ns.Sync.OnMessage("WorldCodex", msg, "WHISPER", "Alice-TestRealm")
    end
    ok(ns.db.peers["Alice-TestRealm"], "peer imported")
    local d, n = ns.Store.Combined(1234, 100)
    eq(n, 100)
    eq(d, 20)
    for _, msg in ipairs(chunks) do
        ns.Sync.OnMessage("WorldCodex", msg:gsub("^D:(%w+)", "D:%1x"), "WHISPER", "Alice-TestRealm")
    end
    d, n = ns.Store.Combined(1234, 100)
    eq(n, 100, "re-sent data replaces, not adds")
    eq(d, 20)
end)

test("sync ignores senders it cannot name, wrong chunk numbers, and sends nothing once switched off", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local S = ns.Sync
    for _, msg in ipairs({ "V:abcdef0123456789:5", "D:1:1:1:R:e30=", "Q:x", "A:9.9.9" }) do
        S.OnMessage("WorldCodex", msg, "GUILD", nil)
    end
    for _, at in ipairs({ "0:1", "2:1", "1:2001", "1:0" }) do
        S.OnMessage("WorldCodex", "D:1:" .. at .. ":x", "GUILD", "Bob-TestRealm")
    end
    eq(next(ns.db.peers), nil)
    SeedKobold(ns, 50, 10)
    S.SendSnapshot("GUILD")
    S.OnMessage("WorldCodex", "Q:" .. ns.db.meta.uid, "WHISPER", "Bob-TestRealm")
    ns.db.settings.sync = false
    Stub.sent = {}
    Advance(ns, 60)
    eq(#Stub.sent, 0)
end)

test("imports: one record per installation, never replaced by older data", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local St = ns.Store
    local function Snap(rev, n, more)
        local snap = {
            v = 1,
            uid = "peer000000000001",
            rev = rev,
            src = { [1234] = { k = "mob", n = n, l = { [100] = { n / 5, n / 5 } } } },
        }
        for k, v in pairs(more or {}) do
            snap[k] = v
        end
        return snap
    end
    ok(St.ImportPeer("import:x", Snap(5, 100, { vd = { [7] = { nm = "Vendor", i = { [100] = { p = 5 } } } } })))
    ok(St.ImportPeer("Alice-TestRealm", Snap(6, 100)))
    local d, n = St.Combined(1234, 100)
    eq(d .. "/" .. n, "20/100", "the same player under two names")
    eq(ns.db.peers["import:x"], nil)
    local good, why = St.ImportPeer("Alice-TestRealm", Snap(4, 50))
    ok(not good and why:find("newer", 1, true), "older data")
    ok(not St.ImportPeer("Alice-TestRealm", Snap(5, 50, { v = 2, base = 3 })), "older delta")
    _, n = St.Combined(1234, 100)
    eq(n, 100)
    ok(St.ImportPeer("import:x", Snap(8, 200, { v = 2, base = 6 })), "a delta finds the record under the other name")
    _, n = St.Combined(1234, 100)
    eq(n, 200)
    -- saved by older versions
    local env = Env()
    local function Peer(rev) return { uid = "peer000000000001", rev = rev, t = 4e9, src = {} } end
    env.saved.peers = {
        a = Peer(3),
        b = Peer(9),
        c = Peer(4),
        d = { uid = "?", rev = 1, t = 4e9, src = {} },
        e = { uid = "?", rev = 1, t = 4e9, src = {} },
    }
    local peers = Stub.Boot(ROOT, env, { filter = CORE_ONLY }).db.peers
    ok(peers.b and not peers.a and not peers.c and peers.d and peers.e)
end)

test("a delta without prices does not move a peer's prices to another market", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local St, market = ns.Store, "Forever|Horde"
    St.Market = function() return market end
    local snap = { v = 1, uid = "peer000000000001", rev = 1, src = {}, ah = { [100] = { t = ns.time(), md = 5 } } }
    ok(St.ImportPeer("p", snap))
    market = "Forever|Alliance"
    ok(St.ImportPeer("p", { v = 2, base = 1, uid = snap.uid, rev = 2, src = {} }))
    eq(next(St.PeerPrices(ns.db.peers.p)), nil)
    ok(
        St.ImportPeer(
            "p",
            { v = 2, base = 2, uid = snap.uid, rev = 3, src = {}, ah = { [200] = { t = ns.time(), md = 9 } } }
        )
    )
    eq(St.PeerPrices(ns.db.peers.p)[200].md, 9)
    eq(St.PeerPrices(ns.db.peers.p)[100], nil)
end)

test("snapshots with numbers as text, infinity or tables in odd places are cleaned, never an error", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local St = ns.Store
    local function Snap(v)
        local per = { [1] = v, [100] = v, x = v }
        local rec =
            { nm = "X", k = "mob", n = "10", m = v, l = { [100] = { "2", "3", { [1] = "2" } }, [101] = { v, v, per } } }
        for _, f in ipairs({ "qb", "sp", "zn", "ch", "cm", "lv", "cl", "qg", "qt", "rq", "si", "rg", "rp" }) do
            rec[f] = f == "sp" and { [1429] = per } or f == "rg" and { [72] = { v, v } } or per
        end
        local any = {
            nm = "N",
            n = "N",
            p = v,
            i = { [100] = { p = v, st = v, x = per, cu = per } },
            sp = { [1429] = per },
            f = per,
            s = { [5] = per },
            r = per,
            pf = "x",
            lv = per,
            ab = per,
            ko = { [5] = per },
            rz = per,
            fx = { { "use", v } },
            st = per,
            wd = per,
            b = { { p = v, s = v } },
        }
        any.lg = { xp = per, rw = per, qg = v, sp = { [1429] = per }, rs = per }
        any.xp, any.ob, any.sx, any.sn, any.ur, any.tx = per, { per }, per, per, per, per
        rec.qb = { [101] = v, x = v }
        local snap = {
            v = 1,
            uid = "peer000000000001",
            rev = v,
            t = v,
            src = { [1234] = rec, [v] = rec },
            ah = { [100] = { t = v, md = v } },
        }
        for _, f in ipairs({ "vd", "rc", "np", "tr", "sl", "is", "it", "wq", "wi" }) do
            snap[f] = { [5] = any, [v] = any }
        end
        return snap
    end
    local function NoText(t, path)
        for k, v in pairs(t) do
            if type(v) == "table" then
                NoText(v, path .. "." .. tostring(k))
            else
                ok(v ~= math.huge and v == v, path .. "." .. tostring(k) .. " is infinite")
                ok(
                    type(v) ~= "string"
                        or not v:match("^%d+$")
                        or path:find("nm")
                        or path:find("[ft][x]")
                        or path:find("%.ur")
                        or path:find("%.sn")
                        or path:find("%.ob"),
                    path .. "." .. tostring(k) .. " is text"
                )
            end
        end
    end
    for _, v in ipairs({ "5", math.huge, -1, 0.5, true, { 1 }, "x" }) do
        local clean = St.ValidateSnapshot(Snap(v))
        ok(clean, "accepted")
        eq(clean.src[1234].n, 10)
        eq(clean.src[1234].l[100][3][1], 2)
        NoText(clean, "")
        ok(St.ImportPeer("p", Snap(v)))
        St.Combined(1234, 100)
        St.SourceSummary(1234)
        ns.db.peers = {}
    end
    eq(ns.Codec.Deserialize("n1e999;"), nil)
    eq(ns.Codec.Deserialize("s1.5:abc"), nil)
end)

test("sources the merge rejected are not taken out of the community data", function()
    local env = Env()
    env.saved.meta = { uid = "me00000000000001", rev = 5 }
    env.saved.sources = {
        [1234] = {
            kind = "mob",
            name = "Kobold",
            kills = 100,
            lb = 100,
            rv = 4,
            money = 50,
            loot = { [100] = { d = 95, q = 95 } },
        },
    }
    env.community = {
        version = 1,
        generated = 1,
        contributors = { me00000000000001 = 5 },
        rejected = { me00000000000001 = { 1234 } },
        sources = { [1234] = { nm = "Kobold", k = "mob", n = 1000, m = 500, l = { [100] = { 200, 200 } } } },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.Store.Compare(1234, 100).others.n, 1000)
    env.community.rejected, env.community.generated = nil, 2
    env.saved = ns.db
    ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.Store.Compare(1234, 100).others.n, 900)
    local n, money = ns.Store.SourceBaseCombined(1234)
    eq(n, 1000, "the own upload counts once")
    eq(money, 500)
end)

test("of a source the merge cleaned in part only what it kept is taken out of the community data", function()
    local env = Env()
    env.saved.meta = { uid = "me00000000000001", rev = 5 }
    env.saved.sources = {
        ["skin:38"] = {
            kind = "skin",
            name = "Wolf",
            attempts = 50,
            rv = 4,
            loot = { [100] = { d = 10, q = 10 }, [200] = { d = 40, q = 40 } },
        },
    }
    env.community = {
        version = 1,
        generated = 1,
        contributors = { me00000000000001 = 5 },
        cleaned = { me00000000000001 = { ["skin:38"] = { n = 10, l = { [100] = { 10, 10 } } } } },
        sources = { ["skin:38"] = { nm = "Wolf", k = "skin", n = 110, m = 0, l = { [100] = { 100, 100 } } } },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local c = ns.Store.Compare("skin:38", 100)
    eq(c.others.n, 100)
    eq(c.others.d, 90)
    eq(c.mine.n, 50)
end)

test("quest texts: only the whole name is replaced, texts end with a whole character", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    _G.UnitName = function() return "Al" end
    eq(ns.Web.Clean("Also, Al! Als Mut, Ali, \195\182Al", 100), "Also, $N! $Ns Mut, Ali, \195\182Al")
    eq(ns.Web.Clean("ab\195\182", 3), "ab")
    eq(ns.Web.Clean("ab\195\182", 4), "ab\195\182")
end)

test("advertise triggers a request for newer data", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Sync.OnMessage("WorldCodex", "V:abcdef0123456789:5", "GUILD", "Bob-TestRealm")
    Advance(ns, 2)
    local found
    for _, m in ipairs(Stub.sent) do
        if m.msg == "Q:abcdef0123456789" and m.target == "Bob-TestRealm" then found = true end
    end
    ok(found, "request whispered")
end)

test("guild members get one broadcast, group members outside the guild a whisper", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    SeedKobold(ns, 50, 10)
    local uid = ns.db.meta.uid
    ns.Sync.OnMessage("WorldCodex", "V:abcdef0123456789:5", "GUILD", "Bob-TestRealm")
    ns.Sync.OnMessage("WorldCodex", "V:abcdef0123456780:5", "GUILD", "Carl-TestRealm")
    for _, who in ipairs({ "Bob-TestRealm", "Carl-TestRealm", "Dora-TestRealm" }) do
        ns.Sync.OnMessage("WorldCodex", "Q:" .. uid, "WHISPER", who)
    end
    Stub.sent = {}
    Advance(ns, 600)
    local guild, whispered = 0, {}
    for _, m in ipairs(Stub.sent) do
        if m.msg:sub(1, 2) == "D:" then
            if m.channel == "GUILD" then guild = guild + 1 end
            if m.channel == "WHISPER" then whispered[m.target] = true end
        end
    end
    ok(guild >= 1, "guild broadcast")
    ok(whispered["Dora-TestRealm"], "party member outside the guild gets a whisper")
    eq(whispered["Bob-TestRealm"], nil, "guild member is covered by the broadcast")
end)

test("throttled addon messages are sent again, refused ones dropped", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local results, tries, order = { 3, 0, 12 }, 0, {}
    _G.C_ChatInfo.SendAddonMessage = function(prefix, msg, channel, target)
        tries = tries + 1
        order[#order + 1] = target
        local r = table.remove(results, 1) or 0
        if r == 0 then table.insert(Stub.sent, { msg = msg, channel = channel, target = target }) end
        return r
    end
    ns.Sync.OnMessage("WorldCodex", "V:abcdef0123456789:5", "GUILD", "Bob-TestRealm")
    ns.Sync.OnMessage("WorldCodex", "V:abcdef0123456780:5", "GUILD", "Carl-TestRealm")
    Advance(ns, 30)
    eq(tries, 3, "throttled request tried again")
    eq(#Stub.sent, 1)
    eq(order[1], order[2], "the throttled message keeps its place")
    eq(Stub.sent[1].target, order[1])
    eq(ns.Sync.stats.retried, 1)
    eq(ns.Sync.stats.failed, 1, "target offline: dropped")
    eq(ns.Sync.stats.sent, 1)
end)

test("no addon messages inside instances (the client blocks them): they wait until outside", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local inside = true
    _G.IsInInstance = function() return inside, inside and "party" or "none" end
    ns.Sync.Advertise()
    ns.Sync.OnMessage("WorldCodex", "V:abcdef0123456789:5", "GUILD", "Bob-TestRealm")
    Advance(ns, 30)
    eq(#Stub.sent, 0, "nothing sent in the dungeon")
    inside = false
    Advance(ns, 3)
    local found
    for _, m in ipairs(Stub.sent) do
        if m.msg == "Q:abcdef0123456789" then found = true end
    end
    ok(found, "the request went out after leaving")
    _G.IsInInstance = nil
end)

test("client restriction state and hidden unit identity are read through the client's own API", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.Restricted("Combat"), nil, "unknown without the API")
    _G.Enum = { AddOnRestrictionType = { Combat = 0, Map = 4, Chat = 5 } }
    local active = {}
    _G.C_RestrictedActions = {
        GetAddOnRestrictionState = function(kind) return active[kind] or 0 end,
    }
    eq(ns.Restricted("Combat"), false)
    eq(ns.Sync.CanSend(), true)
    active[5] = 2 -- Enum.AddOnRestrictionState.Active
    eq(ns.Restricted("Chat"), true)
    eq(ns.Sync.CanSend(), false, "addon chat restricted: no addon messages")
    active[5], active[4] = 0, 1 -- Activating counts as restricted
    eq(ns.Sync.CanSend(), false, "restricted map")
    _G.C_Secrets = { ShouldUnitIdentityBeSecret = function(unit) return unit == "nameplate1" end }
    env.units.nameplate1 = { guid = MOB, name = "Kobold" }
    ns.Collector.ObserveUnit("nameplate1")
    eq(ns.Collector._State().tagged[MOB], nil, "hidden unit skipped")
    eq(ns.counts["units hidden"], 1)
    _G.Enum, _G.C_RestrictedActions, _G.C_Secrets = nil, nil, nil
end)

test("farming goals count items through C_Item (no global GetItemCount on WoW Forever)", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local global = _G.GetItemCount
    _G.GetItemCount = nil
    _G.C_Item = _G.C_Item or {}
    local cItem = _G.C_Item.GetItemCount
    _G.C_Item.GetItemCount = function(id) return id == 100 and 7 or 0 end
    ns.Farm.SetGoal(100, 20)
    eq((ns.Farm.GoalProgress(100)), 7)
    _G.GetItemCount, _G.C_Item.GetItemCount = global, cItem
end)

test("snapshot validation rejects bad data", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local clean = ns.Store.ValidateSnapshot({
        v = 1,
        uid = "x",
        src = {
            [1] = { n = 10, l = { [100] = { 20, 20 } } },
            [2] = { n = -5, l = {} },
            [3] = { n = 10, l = { [100] = { 3, 4 } }, nm = "A|cffff0000B" },
        },
    })
    eq(clean.src[1].l[100], nil, "d > n rejected")
    eq(clean.src[2], nil, "negative n rejected")
    eq(clean.src[3].l[100][1], 3)
    eq(clean.src[3].nm, "Acffff0000B", "escape codes stripped")
    ok(not ns.Store.ValidateSnapshot({ v = 2, src = {} }))
end)

test("import string from another player", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    SeedKobold(ns, 30, 3)
    local str = ns.Report.ExportString()
    ns.db.meta.uid = "someoneelse00000"
    local okk, n = ns.Report.Import(str)
    ok(okk, tostring(n))
    eq(n, 1)
    local d, nn = ns.Store.Combined(1234, 100)
    eq(nn, 60)
    eq(d, 6)
end)

test("community layer with own upload uses a baseline", function()
    local env = Env()
    env.saved = {
        version = 3,
        meta = { uid = "me00000000000000", rev = 1 },
        sources = {
            [1234] = {
                name = "Kobold",
                kind = "mob",
                kills = 100,
                attempts = 100,
                loot = { [100] = { d = 20, q = 20 } },
            },
        },
    }
    env.community = {
        version = 1,
        generated = 42,
        contributors = { me00000000000000 = true },
        sources = {
            [1234] = { nm = "Kobold", k = "mob", n = 1100, l = { [100] = { 220, 220 } } },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local d, n = ns.Store.Combined(1234, 100)
    eq(n, 1100, "own data already in community is not added again")
    eq(d, 220)
    ns.db.sources[1234].kills, ns.db.sources[1234].lb = 110, 110
    ns.db.sources[1234].loot[100].d = 21
    d, n = ns.Store.Combined(1234, 100)
    eq(n, 1110, "new data on top of baseline")
    eq(d, 221)
    -- the sources of the numbers: the player's own data stays "me", the upload leaves the community part
    local parts = ns.Store.Parts(1234, 100)
    eq(#parts, 2)
    eq(parts[1].layer, "me")
    eq(parts[1].n, 110, "all own kills, uploaded or not")
    eq(parts[1].d, 21)
    eq(parts[2].layer, "community")
    eq(parts[2].n, 1000, "community without the player's upload")
    eq(parts[2].d, 200)
    local cmp = ns.Store.Compare(1234, 100)
    eq(cmp.mine.n, parts[1].n, "same sides as the you-vs-everyone-else comparison")
    eq(cmp.others.n, parts[2].n)
end)

test("community items and prices: names, facts, details and the latest price of the own realm", function()
    local env = Env()
    env.locale = "deDE"
    env.saved = {
        version = 3,
        meta = { faction = "Alliance" },
        items = { [700] = { n = "Eigenes Schwert", ql = 2 } },
        ah = { [701] = { last = { t = 1700000500, mi = 5, md = 6, mn = 6, mx = 9, q = 3 }, days = {} } },
    }
    env.community = {
        version = 1,
        schema = 2,
        generated = 42,
        packed = 1,
        contributors = {},
        sources = {},
        -- as tools/merge.py write_lua writes them (_lua_items, _lua_prices); 702 as in older files
        statKeys = { "ITEM_MOD_STAMINA_SHORT", "RESISTANCE0_NAME" },
        items = {
            [700] = { n = "Community Sword", ql = 3, il = 20, _ = "{s2:st{n1;n5;n2;n40;}s1:vn150;}" },
            [701] = { n = "Copper Ore", ql = 1, cl = 7 },
            [702] = {
                n = "Iron Sword",
                ql = 2,
                il = 25,
                cl = 2,
                _ = "{s2:dun50;s2:fx{s4:enUS{n1;{n1;s3:usen2;s4:Zap!}}}s2:st{s22:ITEM_MOD_AGILITY_SHORTn3;}s1:vn99;s2:wd{n1;n10;n2;n20;n3;n2600;}}",
            },
        },
        inames = { deDE = { [702] = "Eisenschwert" } },
        prices = {
            ["TestRealm|Alliance"] = {
                [701] = { t = 1700000100, mi = 1, md = 2, mn = 2, mx = 3, q = 10 },
                [702] = { t = 1700000100, mi = 900, md = 1000, mn = 1000, mx = 1200, q = 2 },
            },
            ["TestRealm|Horde"] = { [703] = { t = 1700000100, md = 7 } },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Dispatch("PLAYER_LOGIN")
    eq(ns.db.meta.realm, "TestRealm")
    eq(ns.ItemName(702), "Eisenschwert", "the community name in the client's language")
    eq(ns.ItemName(701), "Copper Ore", "else the default name")
    eq(ns.ItemName(700), "Eigenes Schwert", "the own record first")
    eq(ns.Store.ItemFact(700, "ql"), 2)
    eq(ns.Store.ItemFact(700, "il"), 20, "missing own facts come from the community")
    eq(ns.Store.ItemFact(702, "fx")[1][2], "Zap!", "effects of another language when the own one is missing")
    local details = ns.Store.CommunityItemDetails(702)
    eq(details.du, 50)
    eq(details.wd[3], 2600)
    eq(ns.Store.CommunityItemDetails(701), nil, "no details recorded")
    eq(ns.Store.ItemFact(700, "st").ITEM_MOD_STAMINA_SHORT, 5, "stats by position in statKeys")
    eq(ns.Store.ItemFact(700, "st").RESISTANCE0_NAME, 40)
    eq(ns.Store.ItemFact(702, "st").ITEM_MOD_AGILITY_SHORT, 3, "stats by name, as older files have them")
    local found = ns.Search.Run("items", { stat = "ITEM_MOD_STAMINA_SHORT", statMin = 5 })
    eq(#found, 1, "the advanced search filters by community stats")
    eq(found[1].id, 700)
    eq(found[1].stat, 5)
    eq(ns.Prices.Vendor(702), 99, "vendor price from the community while the client has none")
    eq(ns.db.items[702], nil, "reading never creates own records")

    local p = ns.Prices.Get(702)
    eq(p.median, 1000)
    eq(p.origin, "community")
    p = ns.Prices.Get(701)
    eq(p.median, 6, "the newer own scan wins")
    eq(p.origin, "me")
    eq(ns.Prices.Get(703), nil, "the other faction's market is not used")
    local ids = ns.Prices.Ids()
    ok(ids[701] and ids[702] and not ids[703], "priced items of this realm and faction")
    local all = ns.Store.AllItemIds()
    ok(all[700] and all[701] and all[702], "community items are known items")

    ns.db.settings.useCommunity = false
    eq(ns.Prices.Get(702), nil, "community switched off")
    eq(ns.Store.ItemFact(702, "n"), nil)
    ok(not ns.Store.AllItemIds()[702])
end)

test("packed community records read like plain ones and are found through the shipped item index", function()
    local env = Env()
    env.saved = {
        version = 3,
        sources = { [5678] = { name = "Gnoll", kind = "mob", kills = 4, lb = 4, loot = { [100] = { d = 1, q = 1 } } } },
    }
    local sources = {
        -- as tools/merge.py write_lua packs them: nm, k, n, m plain, the rest Codec-serialized in "_"
        [1234] = {
            nm = "Kobold",
            k = "mob",
            n = 1100,
            m = 50,
            _ = "{s1:l{n100;{n1;n220;n2;n230;n3;{n1;n210;n2;n10;}}n555;{n1;n3;n2;n3;}}"
                .. "s2:qb{n555;n40;}s2:sp{n1429;{n4040;n3;}}s2:lv{n1;n5;n2;n6;}}",
        },
    }
    for i = 1, 1000 do -- more than the decode cache holds
        sources[20000 + i] =
            { nm = "Mob " .. i, k = "mob", n = i, m = 0, _ = "{s1:l{n" .. (30000 + i) .. ";{n1;n1;n2;n1;}}}" }
    end
    env.community = {
        version = 1,
        generated = 42,
        packed = 1,
        pairs = 1002,
        contributors = {},
        sources = sources,
        ix = { [100] = "{n1;n1234;}", [555] = "{n1;n1234;}" },
        qi = { [555] = true },
    }
    for i = 1, 1000 do
        env.community.ix[30000 + i] = "{n1;n" .. (20000 + i) .. ";}"
    end
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local d, n = ns.Store.Combined(1234, 100)
    eq(n, 1100, "plain field")
    eq(d, 220, "loot from the packed body")
    eq(ns.Store.QtyHist(1234, 100)[2], 10, "stack sizes from the packed body")
    local srcs = ns.Store.SourcesForItem(100)
    ok(srcs[1234] and srcs[5678], "community index and own index together")
    ok(ns.Store.IsGated(555), "quest items of the community file")
    d, n = ns.Store.Combined(1234, 555)
    eq(n, 40, "quest item uses its own sample size")
    eq(d, 3)
    eq(ns.Store.Spawns(1234)[1429][4040], 3, "spawns from the packed body")
    ok(ns.Store.AllItemIds()[30500], "item ids of the community index")
    for i = 1, 1000 do
        local dd, nn = ns.Store.Combined(20000 + i, 30000 + i)
        if dd ~= 1 or nn ~= i then
            error("record " .. i .. " after cache eviction: " .. tostring(dd) .. "/" .. tostring(nn))
        end
    end
    eq(ns.Store.Combined(1234, 100), 220, "evicted records decode again")
    eq(ns.KPI.Compute().communityPairs, 1002, "pair count from the file, nothing decoded")
    ns.db.settings.useCommunity = false
    ns.Fire("SETTINGS_CHANGED", "useCommunity")
    ok(not ns.Store.SourcesForItem(100)[1234], "the community index follows the layer switch")
    ok(ns.Store.SourcesForItem(100)[5678])
end)

test("the shipped community file loads packed and matches its item index", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY, realCommunity = true })
    local c = ns.Store.Community()
    ok(c and c.packed, "the shipped file is packed (regenerate it with tools/merge.py)")
    local checked = 0
    for id, packed in pairs(c.ix) do
        local keys = ns.Codec.Deserialize(packed)
        for _, key in ipairs(keys) do
            ok(type(c.sources[key].l) == "table" and c.sources[key].l[id], "item " .. id .. " at " .. tostring(key))
            checked = checked + 1
        end
    end
    eq(checked, c.pairs, "every pair is in the index")
end)

-- C_Item / C_TooltipInfo for item details (Items.lua); removed again by the test.
local function ItemApis(env, opts)
    local requested = {}
    local function Id(link) return tonumber(tostring(link):match("item:(%d+)")) end
    _G.C_Item = {
        GetItemStats = function(link) return opts.stats[Id(link)] end,
        GetItemInventoryTypeByID = function(id) return opts.slots[id] end,
        GetItemUniqueness = function(id) return 0, opts.unique[id] or 0 end,
        GetItemSpell = function(id)
            if opts.spells[id] then return "Spell", opts.spells[id] end
        end,
        GetItemInfoInstant = function(id)
            local it = env.items[id] or opts.instant[id]
            return id, "", "", "", 0, it and it.classId
        end,
        RequestLoadItemDataByID = function(id) requested[id] = true end,
        IsItemDataCachedByID = function(id) return env.items[id] ~= nil end,
    }
    _G.C_TooltipInfo = { GetItemByID = function(id) return opts.tooltips[id] end }
    _G.DAMAGE_TEMPLATE, _G.SPEED, _G.DURABILITY_TEMPLATE = "%s - %s Schaden", "Tempo", "Haltbarkeit %d / %d"
    _G.ITEM_MOD_STRENGTH_SHORT = "Stärke"
    return requested
end

local function NoItemApis()
    _G.C_Item, _G.C_TooltipInfo = nil, nil
    _G.DAMAGE_TEMPLATE, _G.SPEED, _G.DURABILITY_TEMPLATE, _G.ITEM_MOD_STRENGTH_SHORT = nil, nil, nil, nil
end

local function WeaponTooltip(lo, hi, speed, durability, effect)
    local lines = {
        { leftText = "Gnollschwert", type = 22 },
        { leftText = "Einhand", rightText = "Schwert", type = 21 },
        { leftText = lo .. " - " .. hi .. " Schaden", rightText = "Tempo " .. speed },
        { leftText = "(5,8 Schaden pro Sekunde)" },
        { leftText = "+3 Stärke" },
        { leftText = "Haltbarkeit " .. durability .. " / " .. durability },
    }
    if effect then lines[#lines + 1] = { leftText = "|cff00ff00" .. effect .. "|r", type = 45 } end
    return { lines = lines }
end

test("item details are read from chat links, inspected players, received items and the auction house", function()
    local env = Env()
    env.saved = { version = 3, meta = { uid = "me00000000000000", rev = 1 } }
    env.items[3000] = { name = "Gnollschwert", classId = 2 }
    env.items[4000] = { name = "Heiltrank", classId = 0 }
    env.items[3002] = { name = "Lederhelm", classId = 4 }
    env.units.target = { guid = "Player-1-00000001", name = "Someone" }
    local requested = ItemApis(env, {
        stats = {
            [3000] = { ITEM_MOD_STRENGTH_SHORT = 3, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 5.7692, RESISTANCE0_NAME = 0 },
            [3001] = { RESISTANCE0_NAME = 120 },
            [3002] = { RESISTANCE0_NAME = 40 },
        },
        slots = { [3000] = 13, [3001] = 20, [3002] = 1 },
        unique = { [3000] = 1 },
        spells = { [4000] = 439 },
        instant = { [3001] = { classId = 4 } },
        tooltips = {
            [3000] = WeaponTooltip(5, 10, "2,60", 45, "Anlegen: Erhöht Eure Angriffskraft um 10."),
            [3001] = { lines = { { leftText = "Robe" }, { leftText = "Haltbarkeit 70 / 70" } } },
            [4000] = { lines = { { leftText = "Benutzen: Stellt 70 Gesundheit wieder her.", type = 44 } } },
        },
    })
    _G.GetInventoryItemLink = function(unit, slot)
        if unit == "target" and slot == 5 then return "|cff1eff00|Hitem:3001:0:0:0|h[Robe]|h|r" end
    end
    local ok, err = pcall(function()
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        ns.Dispatch("CHAT_MSG_CHANNEL", "WTS |cff1eff00|Hitem:3000::::::::|h[Gnollschwert]|h|r and |Hitem:100|h[x]|h")
        ns.Dispatch("INSPECT_READY", "Player-1-00000001")
        ns.Fire("RECEIVED", 4000, 1)
        Advance(ns, 1)
        local it = ns.db.items[3000]
        ok(it and it.dv == ns.Items.VERSION, "chat link read")
        eq(it.wd[1], 5)
        eq(it.wd[2], 10)
        eq(it.wd[3], 2600, "German speed with a decimal comma")
        eq(it.du, 45)
        eq(it.st.ITEM_MOD_STRENGTH_SHORT, 3)
        eq(it.st.ITEM_MOD_DAMAGE_PER_SECOND_SHORT, 5.8, "rounded")
        eq(it.st.RESISTANCE0_NAME, nil, "zero stats left out")
        eq(it.iv, 13)
        eq(it.un, 1)
        eq(it.fx[1][1], "equip")
        eq(it.fx[1][2], "Anlegen: Erhöht Eure Angriffskraft um 10.", "colour codes removed")
        eq(it.n, "Gnollschwert", "the item facts are recorded too (the export needs the name)")
        eq(ns.db.items[100], nil, "trade goods without a use spell get no record")
        eq(ns.db.items[4000].us, 439, "use spell of a consumable")
        eq(ns.db.items[4000].fx[1][1], "use")
        eq(ns.db.items[4000].st, nil)
        -- the inspected robe was not in the item cache: requested, read once the client has it
        ok(requested[3001], "item data requested")
        eq(ns.db.items[3001], nil)
        env.items[3001] = { name = "Robe", classId = 4 }
        ns.Dispatch("GET_ITEM_INFO_RECEIVED", 3001, true)
        Advance(ns, 1)
        eq(ns.db.items[3001].st.RESISTANCE0_NAME, 120, "inspected item read after the cache answered")
        eq(ns.db.items[3001].du, 70)
        eq(ns.db.items[3001].wd, nil, "no weapon damage on armour")
        -- an auction house full scan queues its gear
        ns.db.ah[3002] = { last = { t = 1 } }
        ns.db.ah[100] = { last = { t = 1 } }
        ns.Fire("PRICES_UPDATED")
        Advance(ns, 1)
        eq(ns.db.items[3002].st.RESISTANCE0_NAME, 40, "gear from a full scan")
        eq(ns.db.items[100], nil)
        -- read once: a second link does not read again
        local rv = it.rv
        ns.Dispatch("CHAT_MSG_GUILD", "|Hitem:3000|h[x]|h")
        Advance(ns, 1)
        eq(it.rv, rv)

        -- shared: snapshot -> validation keeps the details and drops what is malformed
        -- (a copy: the snapshot shares tables with the saved data)
        local snap = ns.Codec.Deserialize(ns.Codec.Serialize(ns.Store.Snapshot({ items = true })))
        eq(snap.it[3000].wd[3], 2600)
        eq(snap.it[3000].fx[1][1], "equip")
        snap.it[3000].st.BAD_KEY_ = "x"
        snap.it[3000].st["lower"] = 1
        snap.it[3000].fx[2] = { "hack", "text" }
        snap.it[3000].wd = { 10, 5 }
        local clean = ns.Store.ValidateSnapshot(snap)
        eq(clean.it[3000].st.ITEM_MOD_STRENGTH_SHORT, 3)
        eq(clean.it[3000].st.BAD_KEY_, nil)
        eq(clean.it[3000].st.lower, nil)
        eq(#clean.it[3000].fx, 1, "unknown trigger dropped")
        eq(clean.it[3000].wd, nil, "max below min dropped")
        eq(clean.it[4000].us, 439)

        -- the item page shows them with the client's own stat names
        local rows = ns.Report.ItemDetailRows(3000)
        local byLabel = {}
        for _, r in ipairs(rows) do
            if r.label then byLabel[r.label] = r.value end
        end
        eq(byLabel["Damage"], "5 - 10")
        eq(byLabel["Speed"], "2.60")
        eq(byLabel["Damage per second"], "5.8")
        eq(byLabel["Stärke"], "+3")
        eq(byLabel["Durability"], "45")

        local x = ns.Export.Collect({ items = true }).items[3000]
        eq(x.iv, 13, "inventory type")
        eq(x.wd[1] .. "-" .. x.wd[2] .. "/" .. x.wd[3], "5-10/2600", "weapon damage and speed in the export")
        eq(x.du, 45)
        eq(x.un, 1)
    end)
    NoItemApis()
    _G.GetInventoryItemLink = nil
    if not ok then error(err, 0) end
end)

test("item sets: name, bonuses with their spells, journal sets, sharing and the item page", function()
    local env = Env()
    env.saved = { version = 3, meta = { uid = "me00000000000000", rev = 1 } }
    env.items[273951] = { name = "Helm des Ruhms", classId = 4, setId = 540 }
    env.items[273952] = { name = "Brustplatte des Ruhms", classId = 4, setId = 540 }
    local function SetTooltip()
        return {
            lines = {
                { leftText = "Helm des Ruhms", type = 22 },
                { leftText = "Schlachtrüstung des Ruhms (0/0)", type = 0 },
                { leftText = "", type = 1 },
                { leftText = "(2) Set: Erhöht Verteidigung um 7.", type = 42 },
                { leftText = "(3) Set: Verringert die Abklingzeit.", type = 42 },
                { leftText = "(4) Set: ", type = 42 },
                { leftText = "|cff00ff00Set: Verringert Last Stand.|r", type = 0 }, -- active: no count
            },
        }
    end
    ItemApis(env, {
        stats = {},
        slots = { [273951] = 1, [273952] = 5 },
        unique = {},
        spells = {},
        instant = {},
        tooltips = { [273951] = SetTooltip(), [273952] = SetTooltip() },
    })
    _G.ITEM_SET_BONUS_GRAY, _G.ITEM_SET_BONUS = "(%d) Set: %s", "Set: %s"
    _G.C_Item.GetItemSetInfo = function(id)
        local names = { [540] = "Schlachtrüstung des Ruhms", [541] = "Gewänder" }
        return names[id]
    end
    local bySpec = { [71] = { 1300970, 1301071, 1301096, 1301722 } }
    _G.C_Item.GetSetBonusesForSpecializationByItemID = function(spec, id)
        if id == 273951 or id == 273952 then return bySpec[spec] end
    end
    _G.C_SpecializationInfo = {
        GetSpecialization = function() return 1 end,
        GetSpecializationInfo = function() return 72 end, -- a spec that gets no spells: other specs are tried
        GetNumSpecializationsForClassID = function(class) return class == 1 and 3 or 0 end,
    }
    _G.GetNumClasses = function() return 2 end
    _G.GetSpecializationInfoForClassID = function(class, i) return class == 1 and (70 + i) or nil end
    local descs = { [1301096] = "Verringert die Chance, dass Nahkampfangriffe pariert werden, um 1,2%." }
    _G.C_Spell = {
        GetSpellInfo = function(id) return { name = "Bonus " .. id, iconID = 1 } end,
        GetSpellDescription = function(id) return descs[id] or ("Text " .. id) end,
    }
    _G.C_LootJournal = {
        GetItemSets = function()
            return {
                { setID = 540, itemLevel = 66, name = "Schlachtrüstung des Ruhms" },
                { setID = 541, itemLevel = 20 },
            }
        end,
        GetItemSetItems = function(id)
            if id == 541 then return { { itemID = 9001, icon = 1, invType = 5 } } end
            return {}
        end,
    }
    local ok, err = pcall(function()
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        eq(ns.Items.SetBonus("(4) Set:")[1], 4, "a line whose empty text lost its space")
        ns.Fire("RECEIVED", 273951, 1)
        Advance(ns, 1)
        local s = ns.db.sets[540]
        ok(s, "set recorded")
        eq(s.n, "Schlachtrüstung des Ruhms")
        eq(#s.b, 4)
        eq(s.b[1].p, 2)
        eq(s.b[1].tx, "Erhöht Verteidigung um 7.")
        eq(s.b[1].s, 1300970, "spells paired with the lines in order")
        eq(s.b[3].p, 4)
        eq(s.b[3].tx, nil, "empty text")
        eq(s.b[3].s, 1301096)
        eq(s.b[4].p, nil, "an active bonus has no count")
        eq(s.b[4].tx, "Verringert Last Stand.", "colour codes removed")
        eq(ns.db.spells[1301096].ds, descs[1301096], "bonus spells recorded with their descriptions")
        eq(ns.db.items[273951].set, 540)
        eq(ns.db.items[273951].fx, nil, "set lines are no item effects")

        -- the journal: every set with its item level, the pieces it lists queued for details
        Advance(ns, 20)
        eq(s.il, 66)
        eq(ns.db.sets[541].n, "Gewänder", "named by the client when the journal gives no name")
        eq(ns.db.sets[541].i[1], 9001)

        -- pieces: own items with the set id; bonus texts: the tooltip's, else the spell's description
        ns.Fire("RECEIVED", 273952, 1)
        Advance(ns, 1)
        local info = ns.Sets.Info(540)
        eq(#info.pieces, 2)
        eq(info.bonuses[3].text, descs[1301096])
        local facts = ns.Report.ItemSetFacts(273951)
        eq(facts.title, "Schlachtrüstung des Ruhms")
        local bonuses, pieces = facts.sections[1].rows, facts.sections[2].rows
        eq(bonuses[1].term, "2 pieces")
        eq(bonuses[1].text, "Erhöht Verteidigung um 7.")
        eq(bonuses[4].term, "Item set", "an active bonus has no count")
        eq(bonuses[4].text, "Verringert Last Stand.")
        eq(#pieces, 2, "both pieces listed")
        -- WoW's string.format raises an error for a nil %s, LuaJIT's does not
        local format = string.format
        string.format = function(fmt, ...)
            for i = 1, select("#", ...) do
                if select(i, ...) == nil then error("nil argument to string.format: " .. fmt, 2) end
            end
            return format(fmt, ...)
        end
        local fine, text = pcall(ns.Report.ItemDetail, 273951)
        string.format = format
        ok(fine, text)
        ok(text:find("2 pieces: Erhöht Verteidigung um 7.", 1, true), "bonuses in the text view")

        -- shared in the share string, cleaned on import
        local snap = ns.Codec.Deserialize(ns.Codec.Serialize(ns.Store.Snapshot({ sets = true })))
        eq(snap.is[540].b[3].s, 1301096)
        snap.is[540].b[5] = { p = 999, s = -3 }
        snap.is[541].i[2] = "x"
        snap.is.bad = { n = "x" }
        local clean = ns.Store.ValidateSnapshot(snap)
        eq(#clean.is[540].b, 4, "invalid bonus dropped")
        eq(#clean.is[541].i, 1)
        eq(clean.is.bad, nil)
        eq(ns.Export.Collect({ sets = true }).sets[540].il, 66, "in the JSON export")

        -- next session: a piece read before sets were recorded is read again for its set
        local env2 = Env()
        env2.items = env.items
        env2.saved = {
            version = 3,
            meta = { uid = "me00000000000000", rev = 1 },
            items = { [273951] = { n = "Helm des Ruhms", set = 540, dv = ns.Items.VERSION, rv = 1 } },
        }
        local ns2 = Stub.Boot(ROOT, env2, { filter = CORE_ONLY })
        Advance(ns2, 17)
        ok(ns2.db.sets[540] and ns2.db.sets[540].b, "bonuses read again")
    end)
    NoItemApis()
    if not ok then error(err, 0) end
end)

test("line chart: dashes keep one pattern along a curve, curves never overshoot", function()
    local ns = Stub.Boot(ROOT, Env())
    local C = ns.Charts
    local d, phase = C.Dashes(0, 0, 30, 40) -- length 50: dashes start every 9 px
    eq(#d, 6)
    near(d[1][3], 3, 1e-9, "first dash ends 5 px along the line")
    near(d[1][4], 4, 1e-9)
    near(d[6][1], 27, 1e-9, "last dash starts at 45 px")
    near(d[6][3], 30, 1e-9, "and is cut at the end of the line")
    near(phase, 5, 1e-9, "50 px = 5 patterns and 5 px into the next")
    d = C.Dashes(0, 0, 10, 0, phase)
    near(d[1][1], 4, 1e-9, "the next piece goes on with the gap: next dash at 4 px")
    eq(#C.Dashes(5, 5, 5, 5), 0, "no dashes for a point")
    eq(C.NiceStep(255000), 50000, "about 4 grid lines at round values")
    eq(C.NiceStep(30), 10)
    eq(C.NiceStep(4), 1)
    local pieces = C.Curve({ 0, 20, 40, 60 }, { 0, 50, 50, 10 })
    ok(#pieces > 3, "smoothed into short pieces")
    for _, c in ipairs(pieces) do
        ok(c[4] <= 50 + 1e-9 and c[4] >= 0 - 1e-9, "no overshoot above the highest or below the lowest point")
    end
    eq(pieces[#pieces][3], 60, "ends at the last point")
    eq(pieces[#pieces][4], 10)
    eq(#C.Curve({ 0, 10 }, { 0, 5 }), 1, "two points: one straight piece")
end)

test(
    "item page: the price chart draws median, lowest and highest price, runs over missing days, shows a day on hover",
    function()
        local ns = Stub.Boot(ROOT, Env())
        -- day:mi,md,mn,mx,q,c; day 1001 has no scan
        ns.db.ah[100] = { hd = "1000:10,15,15,20,4,2;1002:30,30,30,30,1,1;1003:20,25,25,40,1,2" }
        local fr = ns.PageItem.Custom.prices(CreateFrame("Frame"))
        fr:Update(100)
        eq(fr.chart.dotCount, 9, "a dot per day on each of the three lines")
        ok(fr.chart.count > 2, "drawn")
        -- the highest price does not set the scale: 10..30 -> step 5, grid 10..30 = 5 lines, plus 4 day lines
        -- (also the one without a scan)
        eq(fr.chart.gridCount, 9, "a line per day and per round price")
        eq(fr.chart.cutCount, 1, "the 40 above the scale is cut off and marked")
        local said = {}
        GameTooltip.AddLine = function(_, text) said[#said + 1] = text end
        GameTooltip.AddDoubleLine = function(_, a, b) said[#said + 1] = a .. "=" .. b end
        local pts = fr.chart.points
        fr.chart:HoverAt(pts[2].px + 1)
        eq(fr.chart.hovered, 1001, "the nearest day")
        eq(said[2], "No scan on this day")
        said = {}
        fr.chart:HoverAt(pts[1].px)
        eq(said[2], "Median=" .. ns.Coin(15))
        eq(said[5], "4 listed")
        eq(said[6], "2 scans, averaged")
        fr.chart:HoverAt(nil)
        eq(fr.chart.hovered, false)
        ns.db.ah[100] = { hd = "1000:10,15,15,15,1,2" }
        fr:Update(100)
        eq(fr.chart.dotCount, 3, "one day: dots only")
        eq(fr.chart.count, 0, "and no lines")
    end
)

test("item page: the item set tab lists bonuses and pieces from head to feet", function()
    local env = Env()
    env.items[3001] = { name = "Set Boots", classId = 4, equipLoc = "INVTYPE_FEET" }
    env.items[3002] = { name = "Set Helm", classId = 4, equipLoc = "INVTYPE_HEAD" }
    local ns = Stub.Boot(ROOT, env)
    ns.db.items[3001] = { n = "Set Boots", set = 540, eq = "INVTYPE_FEET", dv = ns.Items.VERSION, st = {} }
    ns.db.items[3002] = { n = "Set Helm", set = 540, eq = "INVTYPE_HEAD", dv = ns.Items.VERSION, st = {} }
    ns.db.sets[540] = { n = "Test Set", il = 60, b = { { p = 2, tx = "+20 Stamina." } } }
    ok(ns.Page.Show({ type = "item", id = 3001, tab = "set" }))
    eq(ns.Page._State().tab, "set")
    eq(ns.Page._State().tabs[1], "overview", "the overview is the first tab")
    local facts = ns.Report.ItemSetFacts(3001)
    eq(facts.title, "Test Set")
    local pieces = facts.sections[2].rows
    eq(pieces[1].itemId, 3002, "head before feet")
    ok(pieces[2].sub:find("this item", 1, true), "the page's item is marked")
    ok(ns.Page.Show(pieces[1].open), "a piece opens")
    eq(ns.Page._State().id, 3002)
    eq(ns.Page._State().tab, "set", "on its set tab")
    eq(next(ns.errors or {}), nil, "no errors while rendering")
end)

test("items the auction house shows are recorded, not only priced", function()
    local env = Env()
    local requested = ItemApis(env, {
        stats = {},
        slots = {},
        unique = {},
        spells = {},
        instant = { [5000] = { classId = 7 }, [6000] = { classId = 7 } },
        tooltips = {},
    })
    local fake = FakeAH({ [765] = { rows = Rows(3, 10), batches = { 3 } } }, {
        replicate = {
            { 100, 1, 10 },
            { 5000, 2, 50, "Kupfererz", 123, 2 }, -- not cached: named by the auction house
            { 5000, 4, 100, "Kupfererz", 123, 2 },
            { 6000, 1, 30, false }, -- not cached, no name either
        },
    })
    local ok, err = pcall(function()
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        OpenAH(ns, nil)
        eq(fake.replicated, 1)
        ns.Dispatch("REPLICATE_ITEM_LIST_UPDATE")
        for _ = 1, 50 do
            Advance(ns, 0.5)
        end
        eq(ns.db.ah[5000].last.q, 6, "priced")
        local it = ns.db.items[5000]
        ok(it, "an item that never dropped gets a record")
        eq(it.n, "Kupfererz", "name from the auction row")
        eq(it.ql, 2)
        eq(it.ic, 123)
        eq(it.cl, 7, "class from GetItemInfoInstant (no cache needed)")
        eq(ns.db.items[100].n, "Linen Cloth", "cached items: the full facts")
        eq(ns.db.items[100].v, 13)
        eq(ns.db.items[6000], nil, "nothing known yet")
        eq(requested[5000], nil, "no load requests for a whole full scan")
        eq(requested[6000], nil)
        -- the client loads the item later (e.g. the player looks at it)
        env.items[6000] = { name = "Zinnerz", classId = 7 }
        ns.Dispatch("GET_ITEM_INFO_RECEIVED", 6000, true)
        eq(ns.db.items[6000].n, "Zinnerz", "completed once cached")
        env.items[5000] = { name = "Kupfererz", classId = 7, ilvl = 10 }
        ns.Dispatch("GET_ITEM_INFO_RECEIVED", 5000, true)
        eq(ns.db.items[5000].il, 10, "facts from the auction row completed")
        local snap = ns.Store.Snapshot({ items = true })
        eq(snap.it[5000].n, "Kupfererz", "shared with the website")
        eq(snap.it[6000].n, "Zinnerz")

        -- browse results (categories, name searches): items without prices
        C_AuctionHouse.GetBrowseResults = function()
            return {
                { itemKey = { itemID = 7000 }, minPrice = 10, totalQuantity = 5 },
                { itemKey = { itemID = 82800, battlePetSpeciesID = 55 }, minPrice = 10, totalQuantity = 1 },
            }
        end
        C_AuctionHouse.GetItemKeyInfo = function(key)
            if key.itemID == 7000 then
                return { itemID = 7000, itemName = "Zauberstoff", quality = 1, iconFileID = 55 }
            end
        end
        ns.Dispatch("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        eq(ns.db.items[7000].n, "Zauberstoff", "browsed item recorded")
        eq(ns.db.items[7000].ic, 55)
        eq(ns.db.ah[7000], nil, "no price from the lowest price alone")
        eq(ns.db.items[82800], nil, "pet cages are skipped")
        ns.Dispatch("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { { itemKey = { itemID = 765 } } })
        eq(ns.db.items[765].n, "Silverleaf", "added browse results")

        -- the player's own item search
        ns.AH.Stop()
        fake.shown[765] = 1
        ns.db.items[765] = nil
        ns.Dispatch("COMMODITY_SEARCH_RESULTS_UPDATED", 765)
        eq(ns.db.items[765].n, "Silverleaf", "searched item recorded")
    end)
    NoItemApis()
    if not ok then error(err, 0) end
end)

test("item details: trade goods are passed over cheaply and remembered once they have a record", function()
    local env = Env()
    ItemApis(env, { stats = {}, slots = {}, unique = {}, spells = {}, instant = {}, tooltips = {} })
    local ok, err = pcall(function()
        for id = 8000, 8199 do
            env.items[id] = { name = "Ware " .. id, classId = 7 }
        end
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        for id = 8000, 8199 do
            ns.Store.NoteItem(id)
            ns.Items.Queue(id)
        end
        Advance(ns, 1.1) -- a few steps
        eq(ns.Items.Pending(), 0, "200 trade goods checked within a second")
        eq(ns.db.items[8000].dv, ns.Items.VERSION, "remembered: not queued again")
        ns.Items.Queue(8000)
        eq(ns.Items.Pending(), 0)
        eq(ns.db.items[8000].st, nil)
    end)
    NoItemApis()
    if not ok then error(err, 0) end
end)

test("an item page starts with the item's own details; equipped gear counts as carried", function()
    local env = Env()
    env.items[3000] = { name = "Gnollschwert", classId = 2 }
    ItemApis(env, {
        stats = { [3000] = { ITEM_MOD_STRENGTH_SHORT = 3 } },
        slots = {},
        unique = {},
        spells = {},
        instant = {},
        tooltips = { [3000] = WeaponTooltip(5, 10, "2,60", 45) },
    })
    _G.GetInventoryItemID = function(unit, slot)
        if unit == "player" and slot == 16 then return 3000 end
    end
    local ok, err = pcall(function()
        local ns = Stub.Boot(ROOT, env)
        ok(ns.BagItems()[3000], "equipped weapon is among the carried items (item details)")
        ok(not ns.BagContents()[3000], "but not in the bags (Bags only list)")
        ok(ns.Page.Show({ type = "item", id = 3000 }), "item page")
        local facts = ns.Page._State().details
        ok(facts and facts.sections[1], "the overview comes first")
        local labels = {}
        eq(facts.sections[1].title, "General")
        eq(facts.sections[2].title, "Item", "under the general facts")
        for _, r in ipairs(facts.sections[2].rows) do
            if r.label then labels[r.label] = r.value end
        end
        eq(labels["Damage"], "5 - 10", "read when the page opened, not only from the queue")
        eq(labels["Stärke"], "+3")
        local diag = ns.Items.Diagnose(3000)
        ok(diag[#diag]:find("wd={n1;n5;", 1, true), "diagnosis shows the record: " .. diag[#diag])

        ns.db.sources[1234] = {
            name = "Kobold",
            kind = "mob",
            kills = 3,
            lb = 3,
            attempts = 0,
            loot = { [3000] = { d = 1, q = 1 } },
            streak = {},
        }
        ns.Store.indexDirty = true
        ns.Fire("DATA_CHANGED")
        local tabs = ns.PageItem.Tabs(3000, "all")
        local ids = {}
        for _, tab in ipairs(tabs) do
            ids[#ids + 1] = tab.id
        end
        eq(table.concat(ids, ","), "drop", "the item itself is in the overview")
        ok(ns.Page.Show({ type = "item", id = 3000 }), "item page opens")
        eq(next(ns.errors or {}), nil, "no errors while rendering the tab")
        eq(ns.Page._State().tab, "overview")
    end)
    NoItemApis()
    _G.GetInventoryItemID = nil
    if not ok then error(err, 0) end
end)

test("item details wait for the end of combat", function()
    local env = Env()
    env.items[3000] = { name = "Gnollschwert", classId = 2 }
    ItemApis(env, {
        stats = {},
        slots = {},
        unique = {},
        spells = {},
        instant = {},
        tooltips = { [3000] = WeaponTooltip(5, 10, "2.60", 45) },
    })
    local ok, err = pcall(function()
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        _G.InCombatLockdown = function() return true end
        ns.Dispatch("CHAT_MSG_SAY", "|Hitem:3000|h[x]|h")
        Advance(ns, 1)
        eq(ns.db.items[3000], nil, "nothing read in combat")
        _G.InCombatLockdown = function() return false end
        Advance(ns, 1)
        eq(ns.db.items[3000].wd[3], 2600, "English speed")
    end)
    NoItemApis()
    _G.InCombatLockdown = nil
    if not ok then error(err, 0) end
end)

test("item detail patterns follow the client's format strings", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local p = ns.Items.Pattern("%1$s - %2$s Schaden", "x")
    local lo, hi = ("12 - 23 Schaden"):match(p)
    eq(lo, "12")
    eq(hi, "23")
    eq(("Haltbarkeit 30 / 45"):match(ns.Items.Pattern(nil, "Haltbarkeit %d / %d")), "30")
    ok(not ("(5.8 damage per second)"):match(ns.Items.Pattern(nil, "%s - %s Damage")))
end)

test("analysis explains where the numbers come from in words (German client)", function()
    local env = Env()
    env.locale = "deDE"
    env.items[100] = { name = "Wollstoff" }
    env.saved = {
        version = 3,
        meta = { uid = "me00000000000000", rev = 2 },
        sources = { [1234] = { name = "Pfadfinder", kind = "mob", kills = 1, lb = 1, loot = {} } },
    }
    env.community = {
        version = 1,
        generated = 42,
        contributors = { me00000000000000 = 1 },
        sources = { [1234] = { nm = "Pfadfinder", k = "mob", n = 6, l = { [100] = { 1, 1 } } } },
    }
    local ns = Stub.Boot(ROOT, env)
    ok(ns.Page.Show({ type = "item", id = 100, tab = "drop" }), "item page")
    Unfold(ns, 1)
    local a = ns.Page._State().right.foldRates
    local rate, layers = a.rate:GetText(), a.layersText:GetText()
    ok(rate:find("6 Kills, davon 1 mit Wollstoff", 1, true), "the rate in words: " .. rate)
    ok(rate:find("wahrscheinlich unter 63.4%", 1, true), "the interval in words: " .. rate)
    ok(layers:find("Eigene Daten:|r 1 Kill, davon 0 mit Wollstoff (0.0%)", 1, true), "own data: " .. layers)
    ok(layers:find("Andere Spieler:|r 5 Kills, davon 1 mit Wollstoff (20.0%)", 1, true), "others: " .. layers)
    ok(not layers:find("0/1", 1, true), "no bare fractions")
    eq(
        ns.Report.PartsText(ns.Store.Parts(1234, 100), "mob"),
        "Eigene Daten: 0 von 1 Kill · Andere Spieler: 1 von 5 Kills",
        "short form for tooltips"
    )
end)

test("sources of the numbers leave out a community part that is only the player's upload", function()
    local env = Env()
    env.saved = {
        version = 3,
        meta = { uid = "me00000000000000", rev = 1 },
        sources = {
            [1234] = { name = "Kobold", kind = "mob", kills = 3, lb = 3, loot = { [100] = { d = 1, q = 1 } } },
        },
    }
    env.community = {
        version = 1,
        generated = 42,
        contributors = { me00000000000000 = 1 },
        sources = { [1234] = { nm = "Kobold", k = "mob", n = 3, l = { [100] = { 1, 1 } } } },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local parts = ns.Store.Parts(1234, 100)
    eq(#parts, 1)
    eq(parts[1].layer, "me")
    eq(parts[1].n, 3)
    local d, n = ns.Store.Combined(1234, 100)
    eq(n, 3, "counted once")
    eq(d, 1)
end)

-- ---------------------------------------------------------------- lookup (item and source pages)

-- Personal Kobold data, a guild peer with Kobold data and a community file with Kobold, a Gnoll,
-- skinning of the Kobold and a quest; the player is not a contributor.
local function LayeredEnv()
    local env = Env()
    env.community = {
        version = 1,
        generated = 42,
        contributors = { peer000000000001 = true },
        sources = {
            [1234] = {
                nm = "Kobold",
                k = "mob",
                n = 1000,
                l = { [100] = { 100, 120 } },
                sp = { [1429] = { [4060] = 5 } },
            },
            [5678] = { nm = "Gnoll", k = "mob", n = 4, l = { [100] = { 3, 3 } } },
            ["skin:1234"] = { nm = "Kobold", k = "skin", n = 50, l = { [100] = { 10, 10 } } },
            ["quest:155"] = {
                nm = "The Defias",
                k = "quest",
                n = 10,
                l = { [100] = { 10, 50 } },
                ch = { [100] = true },
            },
        },
    }
    return env
end

local function AddPeer(ns, name, uid, src)
    ns.db.peers[name] = { uid = uid, rev = 1, t = 0, src = src }
    ns.Store.indexDirty = true
end

test("layer switches hide guild and community everywhere, contributor spawns count once", function()
    local ns = Stub.Boot(ROOT, LayeredEnv(), { filter = CORE_ONLY })
    SeedKobold(ns, 40, 8)
    AddPeer(ns, "Alice-TestRealm", "peer000000000001", {
        [1234] = { nm = "Kobold", k = "mob", n = 999, l = { [100] = { 99, 99 } }, sp = { [1429] = { [4060] = 99 } } },
    })
    AddPeer(ns, "Bob-TestRealm", "peer000000000002", {
        [9999] = { nm = "Murloc", k = "mob", n = 30, l = { [100] = { 3, 3 } }, sp = { [12] = { [101] = 2 } } },
    })
    local S = ns.Store
    ok(S.SourcesForItem(100)[5678], "community source indexed")
    ok(S.SourcesForItem(100)[9999], "guild source indexed")
    eq(S.Spawns(1234)[1429][4060], 5 + 1, "contributor peer spawns are not added on top of the community")
    local _, n = S.Combined(1234, 100)
    eq(n, 1040, "contributor peer skipped in counts")

    ns.db.settings.useCommunity = false
    ns.Fire("SETTINGS_CHANGED", "useCommunity", false)
    ok(not S.SourcesForItem(100)[5678], "community source gone from index")
    ok(not S.AllSourceKeys()["skin:1234"], "community keys gone")
    ok(not S.SourceItems(5678)[100], "community items gone")
    eq(next(S.Spawns(5678)), nil, "community spawns gone")
    ok(not S.HasSource(5678))
    ok(S.SourcesForItem(100)[9999], "guild still there")

    ns.db.settings.useGuild = false
    ns.Fire("SETTINGS_CHANGED", "useGuild", false)
    ok(not S.SourcesForItem(100)[9999], "guild source gone")
    eq(S.SourceBaseCombined(9999), 0)
    ok(S.SourcesForItem(100)[1234], "personal stays")
end)

test("item model groups sources into sections and ranks by lower bound", function()
    local ns = Stub.Boot(ROOT, LayeredEnv(), { filter = CORE_ONLY })
    SeedKobold(ns, 40, 8)
    local m = ns.Lookup.ItemModel(100)
    eq(m.order[1], "drop")
    eq(m.order[2], "gather")
    eq(m.order[3], "quest")
    local drops = m.sections.drop
    eq(drops[1].key, 1234, "many observations rank first")
    eq(drops[1].n, 1040)
    eq(drops[2].key, 5678, "few observations last despite 75%")
    near(drops[1].lo, (ns.Stats.Wilson(108, 1040)))
    eq(m.sections.gather[1].key, "skin:1234")
    local q = m.sections.quest[1]
    ok(q.choice, "quest choice flag")
    eq(m.best.key, "quest:155", "best is the surest rate")
    eq(m.counts.drop, 2)
    eq(ns.Lookup.ItemModel(100), m, "cached")
end)

test("item model cache refreshes after new data", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local rec = SeedKobold(ns, 40, 8)
    local m = ns.Lookup.ItemModel(100)
    eq(m.sections.drop[1].n, 40)
    ns.Store.CountLootBase(1234, rec)
    m = ns.Lookup.ItemModel(100)
    eq(m.sections.drop[1].n, 41, "rev change rebuilds the model")
end)

-- Data/KnownSources.lua as tools/known_sources.py writes it
local function KnownData()
    return {
        npcs = { [4211] = { 300 }, [1234] = { 100, 300 } },
        objects = { [2843] = { 300 } },
        dungeons = { [-36] = { 400 } },
        items = { [100] = { 1234 }, [300] = { 1234, 4211, "go:2843" }, [400] = { -36 } },
        zones = { [4211] = { -43 }, ["go:2843"] = { 1429 } },
        spots = { ["go:2843"] = { [1429] = { 4060 } } },
        objectNames = { [2843] = "Battered Chest" },
    }
end

test("known sources are shown only for items and sources without any drop", function()
    local ns = Stub.Boot(ROOT, Env({ known = KnownData() }), { filter = CORE_ONLY })
    SeedKobold(ns, 40, 8) -- item 100 dropped from 1234
    ns.db.maps[-36] = "Deadmines"
    local m = ns.Lookup.ItemModel(100)
    eq(m.total, 1)
    eq(m.known, nil, "a recorded drop replaces the known source")
    m = ns.Lookup.ItemModel(300)
    eq(m.total, 0, "known sources are no sources")
    eq(#m.known, 3)
    eq(next(m.sections), nil)
    eq(#ns.Lookup.ItemModel(300, "mine").known, 3, "every layer without drops shows them")
    eq(ns.Lookup.ItemModel(400).known[1].kind, "trash")
    eq(ns.Known.Name(-36), "Trash: Deadmines")
    eq(ns.Known.Name("go:2843"), "Battered Chest", "object name from the file")
    eq(ns.Known.ZoneText("go:2843"), ns.MapName(1429))
    eq(ns.Known.Open(-36).type, "zone", "dungeon trash opens the dungeon")
    eq(ns.Lookup.ItemModel(555).known, nil, "unknown item")
    -- source pages: the known drops nobody recorded there
    local kobold = ns.Lookup.SourceModel(1234)
    eq(#kobold.known, 1, "the kobold's recorded item 100 is left out")
    eq(kobold.known[1].itemId, 300)
    local sm = ns.Lookup.SourceModel(4211)
    eq(#sm.known, 1)
    eq(sm.known[1].itemId, 300)
    eq(sm.kind, "mob")
    eq(ns.Lookup.SourceModel("go:2843").name, "Battered Chest")
    -- the details panel lists them; no KPI or source counts them
    ok(ns.Report.FactsText(ns.Report.ItemFacts(300)):find("Battered Chest", 1, true), "details list known sources")
    eq(ns.Store.SourcesForItem(300)["go:2843"], nil, "not in the source index")
    -- a drop from one known source: it moves to the real rows, the other known sources stay
    local rec = ns.Store.EnsureSource(4211, "Druid of the Fang", "mob")
    rec.kills, rec.attempts, rec.lb = 10, 10, 10
    rec.loot[300] = { d = 1, q = 1 }
    ns.Store.ItemSources(300)[4211] = true
    ns.Store.indexDirty = true
    ns.Fire("DATA_CHANGED")
    m = ns.Lookup.ItemModel(300)
    eq(m.sections.drop[1].key, 4211)
    eq(#m.known, 2, "the other known sources stay")
    for _, r in ipairs(m.known) do
        ok(r.key ~= 4211, "confirmed source not listed as known")
    end
    eq(#ns.Lookup.ItemModel(300, "mine").known, 2, "also on the own layer")
    eq(ns.Lookup.SourceModel(4211).known, nil, "its only known drop is recorded")
    -- switched off with the community data
    ns.db.settings.useCommunity = false
    ns.Fire("SETTINGS_CHANGED")
    eq(ns.Lookup.ItemModel(300).known, nil, "off with the community data")
end)

test("estimated drop chances: for known sources, and beside rates from fewer than 10 observations", function()
    local calls = {}
    _G.TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) calls[kind] = fn end }
    _G.Enum = { TooltipDataType = { Item = 0, Unit = 2, Object = 4 } }
    local known = KnownData()
    known.npcChances = { [1234] = "12.5,0.19", [4211] = "" }
    known.objectChances = { [2843] = "48.6" }
    local ns = Stub.Boot(ROOT, Env({ known = known }))
    local K = ns.Known
    eq(K.Chance(1234, 100), 0.125)
    eq(K.ChanceText(K.Chance(1234, 300)), "0.19%", "rare ones keep their digits")
    eq(K.Chance(4211, 300), nil, "an empty field is no chance of 0")
    eq(K.Chance(1234, 999), nil)
    eq(K.Chance("skin:1234", 100), nil)
    eq(K.Chance(-36, 400), nil)

    -- known sources: the best estimate first, those without one last
    local rows = ns.Lookup.ItemModel(300).known
    eq(rows[1].key, "go:2843")
    eq(rows[2].key, 1234)
    eq(rows[3].key, 4211)
    eq(K.EstimateText(rows[1]), string.format(ns.L["est. %s"], "48.6%"))
    eq(K.EstimateText(rows[3]), nil)
    ok(ns.Report.FactsText(ns.Report.ItemFacts(300)):find("est. 48.6%", 1, true), "facts name the estimate")

    local function Tip(itemId)
        local lines = {}
        _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = tostring(text) end
        _G.GameTooltip.AddDoubleLine = function(_, a, b) lines[#lines + 1] = tostring(a) .. " | " .. tostring(b) end
        calls[0](_G.GameTooltip, { id = itemId })
        return table.concat(lines, "\n")
    end
    ok(Tip(300):find("est. 48.6%", 1, true), "tooltip of an item without a drop")

    -- a recorded drop with 9 corpses: rate and estimate; with 10 only the rate
    local rec = SeedKobold(ns, 9, 1)
    ns.Fire("DATA_CHANGED")
    local r = ns.Lookup.ItemModel(100).sections.drop[1]
    eq(r.n, 9)
    eq(K.Estimate(r), 0.125)
    ok(ns.Report.FactsText(ns.Report.SourceFacts(1234)):find("est. 12.5%", 1, true), "source facts")
    ok(Tip(100):find("est. 12.5%", 1, true), "tooltip beside the recorded rate")
    ns.db.settings.tooltipKnown = false
    ok(not Tip(100):find("est.", 1, true), "off with the known sources in tooltips")
    ns.db.settings.tooltipKnown = true
    ok(ns.Page.Show({ type = "item", id = 100, tab = "drop" }))
    ok(ns.Page.Show({ type = "source", id = 1234, tab = "drops" }))
    local block = ns.RateBlock(_G.UIParent, 400)
    local text
    block.rate.SetText = function(_, s) text = s end
    block:Fill(r)
    ok(text:find(ns.L["Estimated drop chance"], 1, true) and text:find("12.5%", 1, true), text)
    ns.Store.CountLootBase(1234, rec)
    r = ns.Lookup.ItemModel(100).sections.drop[1]
    eq(r.n, 10)
    eq(K.Estimate(r), nil, "enough observations")
    ok(not Tip(100):find("est.", 1, true))

    -- the own layer has few, but all players together have enough
    eq(K.Estimate({ key = 1234, itemId = 100, n = 2, mine = { n = 2 }, others = { n = 50 } }), nil)
    ns.db.settings.useCommunity = false
    eq(K.Chance(1234, 100), nil, "off with the community data")
    eq(next(ns.errors or {}), nil, "no errors")
    _G.TooltipDataProcessor, _G.Enum = nil, nil
end)

test("known sources without the file: nothing changes", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    eq(ns.Known.Available(), false)
    eq(ns.Lookup.ItemModel(300).known, nil)
    eq(ns.Known.ItemsOf(4211), nil)
end)

test("item page and tooltip show known sources as a fallback", function()
    local calls = {}
    _G.TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) calls[kind] = fn end }
    _G.Enum = { TooltipDataType = { Item = 0, Unit = 2, Object = 4 } }
    local ns = Stub.Boot(ROOT, Env({ known = KnownData() }))
    local tabs = ns.PageItem.Tabs(300, "all")
    eq(tabs[1].id, "known")
    eq(tabs[1].count, 3)
    ok(ns.Page.Show({ type = "item", id = 300, tab = "known" }), "item page opens")
    ok(ns.Page.Show({ type = "source", id = 4211 }), "source page of a known npc opens")
    local stab = ns.PageSource.Tabs(4211, "all")[1]
    eq(stab.id, "known")
    eq(stab.table, "knownItems", "its own table: the item page's known table lists sources")
    eq(ns.PageSource.Columns[stab.table][1].title, ns.L["Item"])
    ok(ns.Page.Show({ type = "item", id = 300, tab = "known" }), "item page again after the source page")
    ok(ns.Page.Show({ type = "source", id = "go:2843" }), "object page opens")
    local lines = {}
    _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = tostring(text) end
    _G.GameTooltip.AddDoubleLine = function(_, a, b) lines[#lines + 1] = tostring(a) .. " | " .. tostring(b) end
    calls[0](_G.GameTooltip, { id = 300 })
    local text = table.concat(lines, "\n")
    ok(text:find("Known sources", 1, true) and text:find("Battered Chest", 1, true), "tooltip: " .. text)
    ns.db.settings.tooltipKnown = false
    for _, selfFound in ipairs({ "off", "on" }) do
        ns.db.settings.selfFound = selfFound
        lines = {}
        calls[0](_G.GameTooltip, { id = 300 })
        text = table.concat(lines, "\n")
        ok(not text:find("Known sources", 1, true), "switched off: " .. text)
        ok(not text:find("Battered Chest", 1, true), "Self-Found " .. selfFound .. ": " .. text)
    end
    eq(ns.PageItem.Tabs(300, "all")[1].id, "known", "the item page still lists them")
    eq(next(ns.errors or {}), nil, "no errors")
    _G.TooltipDataProcessor, _G.Enum = nil, nil
end)

test("item tooltip names the profession that creates the item", function()
    local calls = {}
    _G.TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) calls[kind] = fn end }
    _G.Enum = { TooltipDataType = { Item = 0, Unit = 2, Object = 4 } }
    local ns = Stub.Boot(ROOT, Env())
    ns.db.recipes[2996] = { pf = "tailoring", mn = 1, mx = 1, r = { [2589] = 2 } }
    local lines = {}
    _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = tostring(text) end
    _G.GameTooltip.AddDoubleLine = function(_, a, b) lines[#lines + 1] = tostring(a) .. " | " .. tostring(b) end
    calls[0](_G.GameTooltip, { id = 2996 }) -- no price, no drop: the recipe alone is enough
    local text = table.concat(lines, "\n")
    local expected = ns.L["Created by"] .. " | " .. ns.Crafting.ProfessionName("tailoring")
    ok(text:find(expected, 1, true), "tooltip: " .. text)
    lines = {}
    calls[0](_G.GameTooltip, { id = 2997 })
    ok(not table.concat(lines, "\n"):find(ns.L["Created by"], 1, true), "no recipe, no line")
    eq(next(ns.errors or {}), nil, "no errors")
    _G.TooltipDataProcessor, _G.Enum = nil, nil
end)

test("source model lists drops, coin and related skinning", function()
    local ns = Stub.Boot(ROOT, LayeredEnv(), { filter = CORE_ONLY })
    local rec = SeedKobold(ns, 40, 8)
    rec.money, rec.mc, rec.ca, rec.mmin, rec.mmax = 4000, 20, 40, 50, 300
    rec.lmin, rec.lmax, rec.cls = 5, 7, "elite"
    local m = ns.Lookup.SourceModel(1234)
    eq(m.name, "Kobold")
    eq(m.items[1].itemId, 100)
    eq(m.items[1].n, 1040)
    eq(m.related[1].key, "skin:1234", "skinning listed")
    eq(m.personal.kills, 40)
    eq(m.lmin, 5)
    eq(m.cls, "elite")
    eq(m.coin.mine.m, 4000)
    eq(m.zones[1].map, 1429)
    local skin = ns.Lookup.SourceModel("skin:1234")
    eq(skin.parent, 1234, "skinning knows its mob")
    eq(skin.related[1].key, 1234)
    local mine = ns.Lookup.SourceModel(1234, "mine")
    eq(mine.items[1].n, 40, "mine layer only has personal counts")
    local others = ns.Lookup.SourceModel(1234, "others")
    eq(others.items[1].n, 1000)
end)

test("compare takes the own upload out of the community side", function()
    local env = LayeredEnv()
    env.community.contributors.me00000000000000 = true
    env.saved = {
        version = 3,
        meta = { uid = "me00000000000000", rev = 1 },
        sources = {
            [1234] = {
                name = "Kobold",
                kind = "mob",
                kills = 100,
                lb = 100,
                loot = { [100] = { d = 40, q = 40, h = { [1] = 40 } } },
            },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local c = ns.Store.Compare(1234, 100)
    eq(c.mine.n, 100)
    eq(c.mine.d, 40)
    eq(c.others.n, 900, "own 100 corpses removed from the community 1000")
    eq(c.others.d, 60)
    local _, n = ns.Store.Combined(1234, 100)
    eq(n, c.mine.n + c.others.n, "all = mine + others")
    local r = ns.Lookup.Row(1234, 100)
    eq(r.diff, 1, "40% vs 6.7% flagged as above")
    ok(r.luck > 0.99, "very lucky")
    eq(#ns.Lookup.Differences(), 1)
    local s = ns.Store.CompareSource(1234)
    eq(s.mine.n, 100)
    eq(s.others.n, 900)
end)

test("search finds items and sources by name, id and link", function()
    local ns = Stub.Boot(ROOT, LayeredEnv(), { filter = CORE_ONLY })
    SeedKobold(ns, 40, 8)
    local res = ns.Lookup.Search("kob")
    eq(res[1].type, "source")
    eq(res[1].key, 1234, "more data first among equal matches")
    res = ns.Lookup.Search("linen cloth")
    eq(res[1].type, "item")
    eq(res[1].id, 100)
    res = ns.Lookup.Search("#765")
    eq(res[1].id, 765)
    res = ns.Lookup.Search("|cffffffff|Hitem:200::::|h[Rare Ring]|h|r")
    eq(#res, 1)
    eq(res[1].id, 200)
    eq(#ns.Lookup.Search(""), 0)
end)

test("rate helpers: rate bar scale, cumulative chance, difference test, luck", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local S = ns.Stats
    near(S.RatePos(0.001), 0)
    near(S.RatePos(0.0001), 0)
    near(S.RatePos(1), 1)
    near(S.RatePos(0.01), 0.25, 0.02) -- about a quarter
    near(S.RatePos(0.1), 0.5, 0.01) -- 10 % in the middle: left half rare, right half common
    near(S.RatePos(0.5), 0.75, 0.04) -- about three quarters
    local last = 0
    for i = 1, 1000 do
        local x = S.RatePos(i / 1000)
        ok(x >= last, "monotone")
        last = x
    end
    -- common rates spread out: 30 % -> 60 % -> 90 % take more than a tenth of the width each
    ok(S.RatePos(0.6) - S.RatePos(0.3) > 0.14, "30 % and 60 % apart")
    ok(S.RatePos(0.9) - S.RatePos(0.6) > 0.12, "60 % and 90 % apart")
    near(S.CumChance(0.1, 10), 0.6513, 1e-4)
    eq(S.Confidence(0, 0), "none")
    eq(S.Confidence(1, 5), "low")
    eq(S.Confidence(500, 1000), "high")
    local z, p = S.TwoProportion(30, 100, 10, 100)
    ok(z > 3 and p < 0.001, "clear difference")
    ok(not S.Differs(3, 10, 1, 10), "too few samples")
    near(S.NormalCDF(0), 0.5, 1e-6)
    near(S.NormalCDF(1.96), 0.975, 1e-3)
    near(S.LuckPercentile(5, 10, 0.5), 0.5, 1e-9)
    ok(S.LuckPercentile(0, 50, 0.1) < 0.01, "dry run is unlucky")
    for _, case in ipairs({ { 0.01, 0.02, 0.05 }, { 0, 0.0005, 0.002 }, { 0.5, 0.9, 1 } }) do
        local text, total = ns.Report.RateBarText(case[1], case[2], case[3], 60, 8, "medium")
        eq(total, 60, "segments fill the width")
        ok(not text:find(":8:0:0:0:8:8"), "no zero-width segment")
    end
    -- grid lines sit on the track: 1 %, 10 % and 50 % of a bar with only a high rate
    local text, total = ns.Report.RateBarText(0.95, 0.98, 1, 48, 8, "high")
    eq(total, 48)
    eq(select(2, text:gsub(":8:1:0:0:8:8:0:8:0:8:95:95:95|t", "")), 2, "1 % and 50 % lines")
    eq(select(2, text:gsub(":8:1:0:0:8:8:0:8:0:8:140:140:140|t", "")), 1, "stronger 10 % line")
end)

-- ---------------------------------------------------------------- pages (UI)

local function WithGlobals(globals, fn)
    local before = {}
    for k, v in pairs(globals) do
        before[k] = _G[k] or false
        _G[k] = v
    end
    local okRun, err = pcall(fn)
    for k, v in pairs(before) do
        _G[k] = v or nil
    end
    if not okRun then error(err, 0) end
end

local function PageEnv()
    local env = LayeredEnv()
    local ns = Stub.Boot(ROOT, env)
    local rec = SeedKobold(ns, 40, 8)
    rec.money, rec.mc, rec.ca, rec.mmin, rec.mmax = 4000, 20, 40, 50, 300
    return env, ns, rec
end

test("item page renders a tab per section with rate rows", function()
    local _, ns = PageEnv()
    ok(ns.Page.Show({ type = "item", id = 100 }), "shown")
    local st = ns.Page._State()
    eq(st.type, "item")
    eq(table.concat(st.tabs, ","):match("^overview,drop,gather,quest") ~= nil, true, table.concat(st.tabs, ","))
    eq(st.tab, "overview", "opens with the overview")
    eq(TabLabels(ns, "right"):match("^[^,]+,[^,(]+"), "Overview,Where to get it ")
    ns.Page.Show({ type = "item", id = 100, tab = "drop" })
    st = ns.Page._State()
    eq(st.rows[1].key, 1234, "surest source first")
    eq(st.rows[2].key, 5678)
    ok(st.title:find("Linen Cloth"), "title")
    ok(st.info:find("3 sources") or st.info:find("4 sources"), "summary line: " .. tostring(st.info))
    ns.Page.Show({ type = "item", id = 100, tab = "gather" })
    st = ns.Page._State()
    eq(st.rows[1].key, "skin:1234")
    eq(st.history, 1, "same page is not added to history twice")
end)

test("a refresh of the same page keeps the scroll position", function()
    local _, ns, rec = PageEnv()
    local P = ns.Page
    for id = 2000, 2059 do
        rec.loot[id] = { d = 1, q = 1, h = { [1] = 1 } }
    end
    P.Show({ type = "source", id = 1234, tab = "drops" })
    local tab = P._State().tab
    ok(#P._State().rows > 40, "a long list")
    local t = P._State().table
    t:GetScript("OnMouseWheel")(t, -3)
    eq(P._State().scroll, 9, "scrolled down")
    P.Refresh() -- what loot, kills and arriving item data do on live pages
    eq(P._State().scroll, 9, "kept after a refresh")
    eq(P._State().tab, tab)
    P.Show({ type = "item", id = 100, tab = "drop" })
    P.Show({ type = "source", id = 1234, tab = tab })
    eq(P._State().scroll, 0, "another page opens at the top")
end)

test("shift-click links items, spells and quests in chat", function()
    local _, ns = PageEnv()
    local P, W = ns.Page, ns.Widgets
    local linked, shift = {}, true
    WithGlobals({
        IsShiftKeyDown = function() return shift end,
        ChatEdit_InsertLink = function(link) linked[#linked + 1] = link end,
        GetQuestLink = function(id) return id == 7 and "|cffffff00|Hquest:7:5|h[Seven]|h|r" or "|Hquest:1:1|h[Other]|h" end,
    }, function()
        local function Last(pattern, what)
            ok(tostring(linked[#linked]):find(pattern), what .. ": " .. tostring(linked[#linked]))
        end
        P.Show({ type = "item", id = 100 })
        local icon = P._State().right.icon
        icon:GetScript("OnClick")(icon)
        Last("|Hitem:100[:|]", "the item page's icon")
        P.Show({ type = "spell", id = 5 })
        icon:GetScript("OnClick")(icon)
        Last("|Hspell:5|", "the spell page's icon")
        P.Show({ type = "source", id = "quest:7" })
        icon:GetScript("OnClick")(icon)
        Last("|Hquest:7:5|", "the quest page's icon")
        P.Show({ type = "source", id = 1234, tab = "drops" })
        local count = #linked
        icon:GetScript("OnClick")(icon)
        eq(#linked, count, "an NPC has no link")

        eq(select(2, P.RowTarget(P._State().rows[1])), 100, "a drop")
        W.LinkInChat(P.RowTarget({ type = "source", id = "quest:7" }))
        Last("|Hquest:7:5|", "a quest in a list")
        W.LinkInChat(P.RowTarget({ extra = true, itemId = 5, openType = "source", openId = "quest:7" }))
        Last("|Hquest:7:5|", "a quest row of a page")
        W.LinkInChat(P.RowTarget({ extra = true, itemId = "ability:9", openType = "spell", openId = 9 }))
        Last("|Hspell:9|", "an ability")
        W.LinkInChat("source", "quest:8")
        Last("|Hquest:8:0|h%[Quest 8%]", "another quest's link is not used")
        W.LinkInChat("source", "de:100")
        Last("|Hitem:100[:|]", "a disenchanted item")

        P.Show({ type = "item", id = 100 })
        count = #linked
        eq(W.LinkInChat(P.RowTarget({ key = 1234, itemId = 100 })), false, "an NPC row")
        eq(W.LinkInChat("zone", 1436), false)
        shift = false
        eq(W.LinkInChat("item", 100), false, "a plain click is left alone")
        eq(#linked, count)
    end)
end)

test("ctrl-click shows items in the dressing room", function()
    local _, ns = PageEnv()
    local P, W = ns.Page, ns.Widgets
    local tried, ctrl, combat = {}, true, _G.InCombatLockdown
    _G.IsModifiedClick = function(action) return action == "DRESSUP" and ctrl end
    _G.DressUpItemLink = function(link) tried[#tried + 1] = tonumber(link:match("item:(%d+)")) end
    P.Show({ type = "item", id = 100 })
    local icon = P._State().right.icon
    icon:GetScript("OnClick")(icon)
    eq(tried[1], 100, "the page's icon")
    eq(P.RowItem({ key = 1234, itemId = 100 }), nil, "a source row of an item page is no item")
    eq(P.RowItem({ extra = true, product = 901, openType = "spell", openId = 5 }), 901, "a recipe's product")
    eq(P.RowItem({ type = "source", id = 1234 }), nil)
    eq(P.RowItem({ type = "item", id = 765 }), 765, "list row")
    P.Show({ type = "source", id = 1234, tab = "drops" })
    eq(P.RowItem(P._State().rows[1]), 100, "drop")
    eq(P.RowItem({ extra = true, itemId = 5, openType = "faction", openId = 5 }), nil)
    ctrl = false
    eq(W.TryOn(100), false, "a plain click is left alone")
    ctrl = true
    _G.InCombatLockdown = function() return true end
    eq(W.TryOn(100), true)
    eq(#tried, 1, "not in combat")
    _G.InCombatLockdown = combat
    _G.IsModifiedClick, _G.DressUpItemLink = nil, nil
end)

test("page history goes back and forward", function()
    local _, ns = PageEnv()
    ns.Page.Show({ type = "item", id = 100 })
    ns.Page.Show({ type = "source", id = 1234 })
    eq(ns.Page._State().type, "source")
    ns.Page.Back()
    eq(ns.Page._State().type, "item")
    ns.Page.Forward()
    eq(ns.Page._State().id, 1234)
    ns.Page.Back()
    ns.Page.Show({ type = "item", id = 765 })
    ns.Page.Forward()
    eq(ns.Page._State().id, 765, "new page cuts the forward history")
    eq(ns.Page._State().history, 2)
end)

test("layer switch shows only personal or only others' counts", function()
    local _, ns = PageEnv()
    ns.Page.Show({ type = "item", id = 100 })
    ns.Page.SetLayer("mine")
    ns.Page.Show({ type = "item", id = 100, tab = "drop" })
    local st = ns.Page._State()
    eq(st.layer, "mine")
    eq(#st.rows, 1, "only the personally looted source")
    eq(st.rows[1].n, 40)
    ns.Page.SetLayer("others")
    st = ns.Page._State()
    eq(st.rows[1].n, 1000)
    ns.Page.SetLayer("all")
    eq(ns.Page._State().rows[1].n, 1040)
end)

test("slash item opens the page, print writes to chat", function()
    local _, ns = PageEnv()
    _G.SlashCmdList.WORLDCODEX("item linen")
    eq(ns.Page._State().id, 100)
    local before = #Stub.chat
    _G.SlashCmdList.WORLDCODEX("print linen")
    ok(#Stub.chat > before, "printed")
    _G.SlashCmdList.WORLDCODEX("mob kobold")
    eq(ns.Page._State().type, "source")
    eq(ns.Page._State().id, 1234)
end)

test("hover binding opens the item or npc page", function()
    local env, ns = PageEnv()
    _G.GameTooltip:Show()
    _G.GameTooltip.GetItem = function() return "Linen Cloth", "|cffffffff|Hitem:100::::|h[Linen Cloth]|h|r" end
    ok(_G.WorldCodexAPI.OpenHovered())
    eq(ns.Page._State().id, 100)
    _G.GameTooltip:Hide()
    env.units.mouseover = { guid = MOB, name = "Kobold" }
    ok(_G.WorldCodexAPI.OpenHovered())
    eq(ns.Page._State().type, "source")
    eq(ns.Page._State().id, 1234)
    env.units.mouseover = nil
    env.units.target = { guid = MOB, name = "Kobold" }
    ns.Page.Show({ type = "item", id = 100 })
    _G.SlashCmdList.WORLDCODEX("target")
    eq(ns.Page._State().id, 1234, "/wcx target")
end)

test("item link popup gets a button that opens the page", function()
    local _, ns = PageEnv()
    _G.ItemRefTooltip = CreateFrame("GameTooltip")
    ns.Tooltip.ShowRefButton(765)
    local b = ns.Tooltip.RefButton()
    ok(b:IsShown())
    b:GetScript("OnClick")(b)
    eq(ns.Page._State().id, 765)
end)

test("source page lists drops, related skinning, coin and a map tab", function()
    local _, ns = PageEnv()
    ns.Page.Show({ type = "source", id = 1234, tab = "drops" })
    local st = ns.Page._State()
    eq(st.tabs[1], "overview")
    eq(st.tabs[2], "drops")
    eq(st.tabs[3], "rel:skin:1234")
    eq(st.tabs[#st.tabs - 1], "map")
    eq(st.tabs[#st.tabs], "model", "3D model of the npc")
    eq(st.picture, "model", "npc shown as model when not around")
    eq(st.rows[1].itemId, 100)
    ok(st.info:find("corpses looted"), "counts line: " .. tostring(st.info))
    ok(st.info:find("You: 40 kills"), "personal line")
    ns.Page.Show({ type = "source", id = 1234, tab = "map" })
    eq(#ns.Page._State().rows, 0, "custom tab has no table")
end)

local function FakeWorldMap(map)
    local wm = CreateFrame("Frame")
    wm.ScrollContainer = { Child = CreateFrame("Frame") }
    wm.GetMapID = function() return map end
    -- a canvas as wide as the client's (the stub's frames are 100 wide)
    wm.ScrollContainer.Child.GetWidth = function() return 1000 end
    wm.ScrollContainer.Child.GetHeight = function() return 667 end
    wm:Show()
    _G.WorldMapFrame = wm
    return wm
end

test("map focus draws spawns of a source without a waypoint", function()
    local _, ns = PageEnv()
    FakeWorldMap(1429)
    ok(ns.MapPins.ShowSource(1234), "focused")
    eq(ns.Nav.active, nil, "no waypoint")
    eq(ns.MapPins.used, 1, "own and community spawns share one cell")
    ns.MapPins.ClearFocus()
    eq(ns.MapPins.used, 0)
end)

test("item map merges spawns of its sources and caps the pins", function()
    local _, ns, rec = PageEnv()
    FakeWorldMap(1429)
    for i = 1, 10 do
        ns.Store.AddSpawn(rec, 1429, i / 20, 0.5)
    end
    ns.MapPins.MAX_PINS = 4
    ns.MapPins.ShowItem(100)
    local n = 0
    for _, cells in pairs(ns.MapPins.FocusCells()) do
        for _ in pairs(cells) do
            n = n + 1
        end
    end
    eq(n, 4, "capped")
    eq(ns.MapPins.used, 11, "one icon per spot: ten seeded spots and the kobold's own")
    ns.MapPins.MAX_MARKERS = 3
    ns.MapPins.Refresh()
    eq(ns.MapPins.used, 3, "icons capped too")
end)

test("map icons: one per spot, the source's picture, a tooltip and a click to its page", function()
    local _, ns, rec = PageEnv()
    FakeWorldMap(1429)
    ns.Store.AddSpawn(rec, 1429, 0.41, 0.60) -- next to the seeded cell: the same spot
    ns.Store.AddSpawn(rec, 1429, 0.80, 0.20) -- a second spot
    local markers = ns.MapPins.Markers(1429, { key = 1234 })
    eq(#markers, 2)
    eq(markers[1].weight, 7, "neighbouring cells are one spot (own 2 + community 5), the heavier first")
    ok(markers[1].x > 0.4 and markers[1].x < 0.42, "at the spot's centre")
    eq(markers[1].name, "Kobold")
    local item = ns.MapPins.Markers(1429, { itemId = 100 })
    eq(item[1].itemId, 100, "an item's map shows the item")
    eq(#ns.MapPins.Markers(12, { key = 1234 }), 0, "nothing on other maps")
    eq(#ns.MapPins.Markers(1429, { key = 1234 }, nil, 0.5, 1.5), 1, "spots closer than an icon become one icon")
    eq(ns.MapPins.Markers(1429, { key = 1234 }, nil, 0.5, 1.5)[1].weight, 8, "with both counts")
    ns.MapPins.ShowSource(1234)
    eq(ns.MapPins.used, 2)
    local b = ns.MapPins.pool[1]
    local lines = {}
    _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = text end
    b:GetScript("OnEnter")(b)
    eq(lines[1], "Kobold")
    ok(table.concat(lines, "|"):find("7 recorded here", 1, true), table.concat(lines, "|"))
    b:GetScript("OnClick")(b)
    local st = ns.Page._State()
    eq(st.type, "source")
    eq(st.id, 1234, "a click opens the page")
end)

test("map dots lie above the map's exploration overlays (map addons fill whole zones with them)", function()
    local _, ns = PageEnv()
    local wm = FakeWorldMap(1429)
    local pins = { { GetFrameLevel = function() return 3 end }, { GetFrameLevel = function() return 57 end } }
    wm.EnumeratePinsByTemplate = function(_, template)
        local list = template == "MapExplorationPinTemplate" and pins or {}
        local i = 0
        return function()
            i = i + 1
            return list[i]
        end
    end
    local level
    wm.ScrollContainer.Child.GetFrameLevel = function() return 2 end
    local create = _G.CreateFrame
    _G.CreateFrame = function(...)
        local fr = create(...)
        fr.SetFrameLevel = function(_, l) level = l end
        fr.GetFrameLevel = function() return level end
        return fr
    end
    ns.MapPins.ShowSource(1234)
    _G.CreateFrame = create
    eq(level, 58, "above the highest exploration pin")
    -- the pin frame level manager rebuilds its table when asked: calling it tainted every pin the map
    -- acquired in combat afterwards (ADDON_ACTION_BLOCKED SetPassThroughButtons)
    local asked = false
    wm.GetPinFrameLevelsManager = function()
        asked = true
        return { GetValidFrameLevel = function() return 300 end }
    end
    ns.MapPins.Refresh()
    ok(not asked, "the map's pin frame level manager is never called")
    eq(level, 58)
    wm.GetPinFrameLevelsManager = nil
end)

test("source page map tab: the zone's map art, explored areas and an icon per spot", function()
    local _, ns = PageEnv()
    _G.C_Map.GetMapArtLayers = function()
        return { { layerWidth = 1002, layerHeight = 668, tileWidth = 256, tileHeight = 256 } }
    end
    _G.C_Map.GetMapArtLayerTextures = function()
        local t = {}
        for i = 1, 12 do
            t[i] = 1000 + i
        end
        return t
    end
    _G.C_MapExplorationInfo = {
        GetExploredMapTextures = function()
            return { { textureWidth = 300, textureHeight = 200, offsetX = 100, offsetY = 50, fileDataIDs = { 7, 8 } } }
        end,
    }
    local plot = CreateFrame("Frame")
    local coords, levels = {}, {}
    plot.CreateTexture = function()
        local t = CreateFrame("Frame")
        t.SetDrawLayer = function(_, _, level) levels[#levels + 1] = level end
        t.SetTexCoord = function(_, _, u, _, v) coords[#coords + 1] = { u, v } end
        return t
    end
    ok(ns.MapPins.DrawMapArt(plot, 1429, 501, 334), "drawn")
    eq(#plot.art, 14, "12 tiles (4 across, 3 down) and 2 overlay pieces")
    -- the overlay is 300 x 200: a full 256 wide piece, then the 44 pixels left in a 64 pixel file;
    -- 200 pixels high in a 256 pixel file
    ok(levels[13] > levels[12] and levels[14] > levels[1], "explored areas lie above every tile, whichever loads last")
    eq(coords[13][1], 1)
    eq(coords[14][1], 44 / 64, "the cut piece is not stretched")
    eq(coords[13][2], 200 / 256)
    near(ns.MapPins.MapAspect(1429), 1.5, 0.01)
    ns.Page.Show({ type = "source", id = 1234, tab = "map" })
    eq(ns.Page._State().tab, "map")
    _G.C_Map.GetMapArtLayers, _G.C_Map.GetMapArtLayerTextures, _G.C_MapExplorationInfo = nil, nil, nil
    ok(not ns.MapPins.DrawMapArt(plot, 1429, 501, 334), "no art: the dark background stays")
end)

test("zone page draws what was recorded in the zone on the world map", function()
    local _, ns = PageEnv()
    FakeWorldMap(1429)
    local other = ns.Store.EnsureSource(5678, "Murloc", "mob")
    other.kills, other.attempts, other.lb = 3, 3, 3
    ns.Store.AddSpawn(other, 1429, 0.10, 0.10)
    ns.Store.AddSpawn(other, 12, 0.10, 0.10)
    ns.Lookup.Invalidate()
    ns.Page.Show({ type = "zone", id = 1429 })
    for _, a in ipairs(ns.PageZone.Actions(1429)) do
        a.fn()
    end
    eq(ns.MapPins.focus.zone, 1429)
    local n = 0
    for map, cells in pairs(ns.MapPins.FocusCells()) do
        eq(map, 1429, "only this zone's spots")
        for _ in pairs(cells) do
            n = n + 1
        end
    end
    eq(n, 2, "both mobs, one cell each")
    ok(ns.MapPins.used >= 2, "drawn")
    ns.Page.Show({ type = "zone", id = 1429, tab = "creatures" })
    for i, r in ipairs(ns.Page._State().rows) do
        if r.key == 5678 then RowMenu(ns, i)["Show on map"]() end
    end
    eq(ns.MapPins.focus.key, 5678, "the menu of a row shows only its spots")
end)

test("compare page lists pairs where the player differs", function()
    local env = LayeredEnv()
    env.saved = {
        version = 3,
        meta = { uid = "me00000000000000", rev = 1 },
        sources = {
            [1234] = { name = "Kobold", kind = "mob", kills = 100, lb = 100, loot = { [100] = { d = 40, q = 40 } } },
        },
    }
    local ns = Stub.Boot(ROOT, env)
    _G.SlashCmdList.WORLDCODEX("compare")
    local st = ns.Page._State()
    eq(st.type, "compare")
    eq(#st.rows, 1)
    eq(st.rows[1].diff, 1)
end)

test("lists and pages share one window and one history", function()
    local _, ns = PageEnv()
    ns.Browser.SetBagsOnly(false)
    ns.Browser.Toggle("sources")
    local st = ns.Page._State()
    eq(st.type, "list")
    eq(st.id, "sources")
    eq(st.section, "sources")
    eq(st.chrome, "dialog", "stub client has no Blizzard frame template")
    local kobold
    for _, r in ipairs(st.rows) do
        if r.id == 1234 then kobold = r end
    end
    ok(kobold, "kobold listed")
    eq(st.right.page.id ~= nil, true, "the first row is open on the right page")
    ns.Browser.OpenPage(kobold)
    st = ns.Page._State()
    eq(st.type, "source")
    eq(st.id, 1234)
    eq(st.section, "sources")
    eq(ns.Page.List().id, "sources", "the list stays")

    ns.Browser.Toggle("items")
    ns.Browser.SetFilter("linen")
    eq(#ns.Browser._State().data, 1)
    eq(ns.Page._State().filter, "linen")
    ok((ns.Page._State().search or "") == "", "the window's search box is not the list filter")
    ns.Browser.OpenPage(ns.Browser._State().data[1])
    st = ns.Page._State()
    eq(st.type, "item")
    eq(st.section, "items")
    eq(st.filter, nil, "pages have no list filter")
    eq(#ns.Browser._State().data, 1, "the list keeps its filter")

    ns.Browser.Toggle("ah")
    ns.Page.Show({ type = "item", id = 100 })
    eq(ns.Page._State().section, "items", "the auction house list belongs to the items")
    ns.Browser.Toggle()
    ok(not ns.Page.IsShown(), "toggle closes")
    ns.Browser.Toggle()
    eq(ns.Page._State().id, 100, "toggle reopens the last page")
end)

test("the memory check is neither part of the click on the Developer page nor of its performance", function()
    local _, ns = PageEnv()
    local checks = 0
    _G.UpdateAddOnMemoryUsage = function() checks = checks + 1 end
    _G.GetAddOnMemoryUsage = function() return 2048 end
    _G.SlashCmdList.WORLDCODEX("kpi dev")
    eq(checks, 0, "not in the click")
    Advance(ns, 1)
    eq(checks, 1)
    ns.perf = { ["memory check"] = { n = 1, total = 900, max = 900 }, page = { n = 1, total = 3, max = 3 } }
    local rows = {}
    for _, r in ipairs(ns.KPI.Rows()) do
        rows[r.id] = r
    end
    eq(rows[10].valueText, "2.0 MB")
    eq(rows[9].valueText, "3.00 ms")
    ns.Page.Refresh()
    Advance(ns, 1)
    eq(checks, 1, "at most once a minute")
    _G.UpdateAddOnMemoryUsage, _G.GetAddOnMemoryUsage = nil, nil
end)

test("a misspelt diag topic lists the topics", function()
    local ns = Stub.Boot(ROOT, Env())
    local out, print = {}, ns.Print
    ns.Print = function(line) out[#out + 1] = line end
    _G.SlashCmdList.WORLDCODEX("diag pref")
    ns.Print = print
    eq(#out, 1)
    ok(out[1]:find("unknown topic") and out[1]:find("perf"), out[1])
end)

test("KPI page: game tabs first, developer KPIs as a tab built when shown", function()
    local _, ns = PageEnv()
    ns.db.kpi.cal[3] = { pred = 10, obs = 9, c = 40 } -- 25% predicted, 22.5% observed: inside
    ns.db.kpi.days[math.floor(ns.time() / 86400)] = true
    local built = 0
    local rows = ns.KPI.Rows
    ns.KPI.Rows = function()
        built = built + 1
        return rows()
    end
    _G.SlashCmdList.WORLDCODEX("kpi")
    local st = ns.Page._State()
    eq(st.type, "kpi")
    eq(st.section, "kpi")
    eq(table.concat(st.tabs, ","), "overview,codex,achievements,records,dev,diffs")
    eq(st.tab, "overview")
    eq(st.panel, "details", "overview: almost-there and activity on the right page")
    eq(st.details.sections[1].title, "Almost there")
    ok(st.title:find("^Level %d+ · Apprentice"), st.title)
    eq(built, 0, "developer KPIs not measured until their tab is shown")
    local over = ns.PageKPI.OverviewFacts()
    local titles = {}
    for _, sec in ipairs(over.sections) do
        titles[#titles + 1] = sec.title
    end
    eq(titles[1], "Your Codex rank")
    eq(titles[2], "The Codex in numbers")
    ok(titles[3]:find("^This week"), titles[3])
    eq(titles[4], "New for the community")
    eq(#over.sections[2].rows, #ns.Progress.CATS + 3, "a total per category, known items and two notes")
    eq(over.sections[2].rows[1].label, "Looted items", "the items category counts what dropped")
    eq(over.sections[2].rows[#ns.Progress.CATS + 1].label, "Known items")

    ns.Page.Show({ type = "kpi", id = "all", tab = "codex" })
    st = ns.Page._State()
    eq(st.rows[1].id, "items")
    eq(st.rows[2].id, "creatures")
    eq(st.rows[2].own, 1)
    eq(st.rows[2].comm, 2, "community creatures")
    eq(st.rows[2].all, 2, "the own kobold is one of them")
    eq(st.panel, "details")
    eq(st.details.title, "Looted items")

    _G.SlashCmdList.WORLDCODEX("kpi dev")
    st = ns.Page._State()
    eq(st.tab, "dev")
    eq(built, 1)
    local function Ids()
        local ids = {}
        for _, r in ipairs(ns.Page._State().rows) do
            ids[#ids + 1] = r.id
        end
        return table.concat(ids, ",")
    end
    eq(Ids(), "1,2,3,4,5,6,7,8,9,10,11,12")
    ns.db.settings.farming, ns.db.settings.farmingAuto = false, false
    ns.Page.Refresh()
    eq(Ids(), "1,2,5,6,7,8,9,10,11,12", "farming KPIs only with farming on")
    st = ns.Page._State()
    local cal
    for _, r in ipairs(st.rows) do
        if r.id == 5 then cal = r end
    end
    eq(cal.ok, true, "calibration bin inside the interval")
    eq(cal.chart.kind, "columns")
    eq(cal.chart.values[3].v, 0.225)
    ok(cal.chart.values[3].lo < 0.225 and cal.chart.values[3].hi > 0.25, "predicted interval as whiskers")
    eq(st.panel, "kpi", "first developer KPI shown in its panel")
    local days = st.rows[#st.rows]
    eq(days.id, 12)
    eq(days.chart.values[14].v, 1, "today is active")

    ns.Page.Show({ type = "kpi", id = "all", tab = "achievements" })
    st = ns.Page._State()
    for _, r in ipairs(st.rows) do
        ok(not r.def.farming, "farming achievements hidden with farming off: " .. r.id)
    end
    ns.Page.Show({ type = "kpi", id = "all", tab = "records" })
    st = ns.Page._State()
    eq(st.rows[1].id, "rare")
    for _, r in ipairs(st.rows) do
        ok(r.id ~= "gph", "farming records hidden with farming off")
    end
    ns.Browser.Toggle("items")
    eq(ns.Page._State().panel, false, "lists have the entry there")
end)

-- ---------------------------------------------------------------- progress (game KPIs)

local function ProgressEnv(extra)
    local env = LayeredEnv()
    env.saved.meta = { uid = "me00000000000001", rev = 1 }
    for k, v in pairs(extra or {}) do
        env[k] = v
    end
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    return env, ns
end

local function SeedItems(ns, n, first)
    local rec = ns.Store.EnsureSource(9999, "Murloc", "mob")
    rec.kills, rec.attempts, rec.lb = rec.lb or 0, rec.lb or 0, math.max(rec.lb or 0, 50)
    for id = first or 1000, (first or 1000) + n - 1 do
        rec.loot[id] = { d = 1, q = 1 }
        ns.Store.ItemSources(id)[9999] = true
    end
    return rec
end

test("progress compares each category with the community, totals count every entry once", function()
    local _, ns = ProgressEnv()
    local G = ns.Progress
    SeedKobold(ns, 40, 8) -- known to the community
    local murloc = ns.Store.EnsureSource(9999, "Murloc", "mob")
    murloc.kills, murloc.attempts, murloc.lb = 10, 10, 10
    murloc.loot[200] = { d = 2, q = 2 }
    ns.Store.ItemSources(200)[9999] = true
    ns.db.vendors = ns.db.vendors or {}
    ns.db.vendors[5611] = { nm = "Barkeep", i = { [159] = { p = 25 } } }
    AddPeer(ns, "Bob-TestRealm", "peer000000000002", {
        [4444] = { nm = "Gnoll", k = "mob", n = 30, l = { [100] = { 3, 3 }, [300] = { 1, 1 } } },
        [9999] = { nm = "Murloc", k = "mob", n = 5, l = { [200] = { 1, 1 } } },
    })
    local s = G.Check()
    eq(s.own.creatures, 2)
    eq(s.comm.creatures, 2, "kobold and gnoll in the community")
    eq(s.new.creatures, 1, "the murloc is new")
    eq(s.total.creatures, 4, "community 2 + murloc + the guild's gnoll 4444")
    eq(s.own.items, 2)
    eq(s.comm.items, 1)
    eq(s.new.items, 1)
    eq(s.total.items, 3, "100, 200 and the guild's 300")
    eq(s.own.vendors, 1)
    eq(s.new.vendors, 1)
    eq(s.total.vendors, 1)
    eq(s.own.gathering, 0)
    eq(s.comm.gathering, 1, "skinning the kobold")
    eq(s.total.gathering, 1)
    eq(s.own.obs, 50)
    eq(s.total.obs, 50 + 1064 + 35, "own, the community's sum and the guild's")
    eq(s.pioneer, 3, "murloc, item 200 and the vendor")
    eq(s.xp, 2 * 5 + 2 * 10 + 1 * 10 + 50, "items, creatures, vendor, kills")

    -- the community catches up: no longer new, still a pioneer find
    ns.db.settings.useCommunity = false
    s = G.Check()
    eq(s.comm, nil, "community switched off")
    eq(s.new.creatures, 0)
    eq(s.total.creatures, 3, "own and guild only")
    eq(s.pioneer, 3, "pioneer finds stay")
end)

test("pioneer: sources the community has only from the player's own upload count too", function()
    local env = LayeredEnv()
    env.saved.meta = { uid = "me00000000000001", rev = 5 }
    env.saved.sources = {
        [5678] = { kind = "mob", name = "Gnoll", kills = 4, attempts = 4, lb = 4, loot = { [100] = { d = 3, q = 3 } } },
        [1234] = {
            kind = "mob",
            name = "Kobold",
            kills = 40,
            attempts = 40,
            lb = 40,
            loot = { [100] = { d = 8, q = 8 } },
        },
    }
    env.community.contributors["me00000000000001"] = 5
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local s = ns.Progress.Check()
    eq(s.new.creatures, 0, "both are in the community data")
    ok(ns.db.kpi.pio.creatures[5678], "the gnoll's 4 observations are all the player's")
    ok(not ns.db.kpi.pio.creatures[1234], "others saw the kobold too")
    eq(s.pioneer, 1)
end)

test("achievements: the first check awards silently, later tiers are announced once", function()
    local _, ns = ProgressEnv()
    local G = ns.Progress
    SeedItems(ns, 30)
    local before = #Stub.chat
    G.Check()
    eq(#Stub.chat, before + 1, "one summary line for what was there before")
    ok(Stub.chat[#Stub.chat]:find("achievements unlocked"), Stub.chat[#Stub.chat])
    ok(ns.db.kpi.ach.collector[1], "Collector I")
    ok(not ns.db.kpi.ach.collector[2])
    SeedItems(ns, 80, 2000)
    before = #Stub.chat
    G.Check()
    local line
    for i = before + 1, #Stub.chat do
        if Stub.chat[i]:find("Collector II") then line = Stub.chat[i] end
    end
    ok(line and line:find("Loot 100 different items"), "announced with its tier: " .. tostring(line))
    before = #Stub.chat
    G.Check()
    eq(#Stub.chat, before, "nothing twice")
    local st = G.State(G.ACH_BY_ID.collector, G.last)
    eq(st.tier, 2)
    eq(st.next, 250)
    near(st.frac, 110 / 250)
    local points, maxPoints = G.Points()
    ok(points >= 2 * G.POINTS and maxPoints > points)

    ns.db.settings.kpiAnnounce = false
    SeedItems(ns, 150, 3000)
    before = #Stub.chat
    G.Check()
    eq(#Stub.chat, before, "announcements switched off")
    ok(ns.db.kpi.ach.collector[3], "still earned")
end)

test("upload reminder after 100 unshared drops, once a day, quiet after sharing", function()
    local _, ns = ProgressEnv()
    local G = ns.Progress
    local function Reminders(from)
        local n = 0
        for i = from + 1, #Stub.chat do
            if Stub.chat[i]:find("/wcx upload", 1, true) then n = n + 1 end
        end
        return n
    end
    SeedItems(ns, 60, 1000)
    local before = #Stub.chat
    eq(G.Check().unshared, 60)
    eq(Reminders(before), 0, "not yet")
    SeedItems(ns, 60, 2000)
    eq(G.Check().unshared, 120)
    eq(Reminders(before), 1, "reminded at 100")
    G.Check()
    SeedItems(ns, 150, 3000)
    G.Check()
    eq(Reminders(before), 1, "not twice a day")
    Advance(ns, 86400)
    G.Check()
    eq(Reminders(before), 2, "next day with 100 more")
    G.Check()
    eq(Reminders(before), 2)
    G.NoteShared()
    eq(G.Check().unshared, 0, "a share string counts as shared")
    SeedItems(ns, 100, 5000)
    eq(G.Check().unshared, 100)
    eq(Reminders(before), 3, "after sharing it starts over")
    ns.db.settings.uploadReminder = false
    ns.db.kpi.remind = nil
    G.Check()
    eq(Reminders(before), 3, "switched off")
end)

test("players who never contributed are invited at login with their drop pairs", function()
    local env, ns = ProgressEnv()
    local G = ns.Progress
    local function Login()
        local before = #Stub.chat
        ns.Dispatch("PLAYER_LOGIN")
        Advance(ns, 25)
        local n, text = 0, nil
        for i = before + 1, #Stub.chat do
            if Stub.chat[i]:find("Drop pairs you could add", 1, true) then
                n, text = n + 1, Stub.chat[i]
            end
        end
        return n, text
    end
    eq(Login(), 0, "nothing recorded yet")
    local rec = SeedItems(ns, 120, 1000)
    rec.loot[1000].d = 7 -- one pair, however often it dropped
    rec.loot[5000] = { d = 0, q = 0 }
    local before = #Stub.chat
    local n, text = Login()
    eq(n, 1)
    ok(text:find("add: 120!", 1, true), text)
    ok(Stub.chat[#Stub.chat]:find(ns.UPLOAD_URL, 1, true), "says where to upload")
    G.Check()
    for i = before + 1, #Stub.chat do
        ok(not Stub.chat[i]:find("not in the community data yet", 1, true), "no upload reminder on top")
    end
    eq(Login(), 0, "once a day")
    Advance(ns, 86400)
    eq(Login(), 1, "again the next day")

    Advance(ns, 86400)
    ns.db.settings.uploadReminder = false
    eq(Login(), 0, "switched off")
    ns.db.settings.uploadReminder = true
    env.community.contributors[ns.db.meta.uid] = 1
    eq(Login(), 0, "already a contributor")
    env.community.contributors[ns.db.meta.uid] = nil
    G.NoteShared()
    eq(Login(), 0, "confirmed an upload")
    ns.db.kpi.sharedAt = nil
    eq(Login(), 1, "all conditions back: invited")
end)

test("codex level from XP, level-ups announced", function()
    local _, ns = ProgressEnv()
    local G = ns.Progress
    eq(G.Level(0), 1)
    eq(G.Level(99), 1)
    eq(G.Level(100), 2)
    eq(G.Level(G.XpFor(14)), 14)
    eq(G.Level(G.XpFor(14) - 1), 13)
    eq(G.Title(9).name, "Apprentice")
    eq(G.Title(10).name, "Journeyman")
    eq(G.Title(70).name, "Grand Master")
    G.Check()
    local level = ns.db.kpi.level
    SeedItems(ns, 60) -- 300 XP for items, 10 for the murloc, 50 kills
    local before = #Stub.chat
    local s = G.Check()
    ok(s.level > level, "levelled up")
    local found = false
    for i = before + 1, #Stub.chat do
        if Stub.chat[i]:find("Codex level " .. s.level .. " reached") then found = true end
    end
    ok(found, "level-up announced")
end)

test("records: rarest find, most valuable loot, busiest day, sessions and goals", function()
    local _, ns = ProgressEnv()
    local rec = SeedKobold(ns, 40, 8)
    local R = ns.Progress.Records()
    ns.Fire("LOOT", 1234, rec, { [100] = { q = 3 } })
    local d, n = ns.Store.Combined(1234, 100)
    near(R.rare.p, d / n, 1e-9, "chance when found")
    eq(R.rare.item, 100)
    eq(R.loot.v, 3 * ns.Prices.UnitValue(100))
    eq(R.loot.q, 3)
    ns.Fire("KILL", 1234, rec)
    ns.Fire("KILL", 1234, rec)
    ns.Fire("ATTEMPT", 1234, rec) -- mob attempts are no extra activity
    local today = math.floor(ns.time() / 86400)
    eq(ns.db.kpi.act[today], 2)
    eq(R.day.v, 2)
    local t = ns.time()
    ns.Fire("SESSION_END", { start = t - 600, last = t, value = 50000, money = 0, kills = 80 })
    eq(R.gph, nil, "a 10-minute session sets no gold per hour")
    eq(R.skills.v, 80)
    ns.Fire("SESSION_END", { start = t - 1800, last = t, value = 30000, money = 0, kills = 20 })
    eq(R.gph.v, 60000, "30 minutes, 3 g: 6 g per hour")
    eq(R.sval.v, 50000, "the most valuable stays")
    eq(R.slen.v, 1800)
    ns.Fire("GOAL_REACHED", 100, { target = 10, t = t - 120, done = t })
    eq(ns.db.kpi.goals.done, 1)
    eq(R.goal.v, 120)
    local s = ns.Progress.Check()
    eq(s.goals, 1)
    eq(s.gph, 60000)
end)

test("records are filled once from older data", function()
    local t0 = 1700000000 + 1000
    local env = LayeredEnv()
    env.saved.farm = {
        hist = { { start = t0 - 3600, last = t0, kills = 120, value = 200000, money = 5000, items = {}, srcs = {} } },
        goals = { [100] = { target = 5, t = t0 - 600, done = t0 - 60 } },
    }
    env.saved.sources = {
        [1234] = {
            kind = "mob",
            kills = 40,
            attempts = 40,
            lb = 40,
            loot = { [100] = { d = 8, q = 16, h = { [2] = 8 } } },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Advance(ns, 1)
    local R = ns.Progress.Records()
    eq(R.gph.v, 205000)
    eq(ns.db.kpi.goals.done, 1)
    eq(R.goal.v, 540)
    ok(R.rare and R.rare.item == 100, "finds from the recorded drops")
    eq(R.loot.q, 2, "the largest stack seen")
    eq(ns.db.kpi.initFinds, 1)
    ns.Dispatch("ADDON_LOADED", "WorldCodex")
    eq(ns.db.kpi.goals.done, 1, "not counted again")
end)

test("weekly challenges: three per week, counted from the week's start", function()
    local _, ns = ProgressEnv()
    local G = ns.Progress
    local s = G.Check()
    local week = ns.db.kpi.week
    eq(week.id, G.WeekOf(ns.time()))
    eq(#week.ids, 3)
    ok(week.ids[1] ~= week.ids[2] and week.ids[2] ~= week.ids[3] and week.ids[1] ~= week.ids[3], "distinct")
    eq(#s.week, 3)
    ns.db.kpi.week = { id = week.id, ids = { "items" }, target = { items = 5 }, base = { items = 0 }, done = {} }
    SeedItems(ns, 4)
    s = G.Check()
    eq(s.week[1].progress, 4)
    eq(s.week[1].done, nil)
    local before = #Stub.chat
    SeedItems(ns, 2, 5000)
    s = G.Check()
    eq(s.week[1].progress, 5, "capped at the target")
    ok(s.week[1].done, "complete")
    eq(ns.db.kpi.weekly, 1)
    ok(Stub.chat[before + 1]:find("Weekly challenge complete"), tostring(Stub.chat[before + 1]))
    G.Check()
    eq(ns.db.kpi.weekly, 1, "completed once")
    Stub.T.epoch = Stub.T.epoch + 8 * 86400
    s = G.Check()
    eq(ns.db.kpi.week.id, week.id + 1, "a new week")
    eq(#ns.db.kpi.week.ids, 3)
    for _, e in ipairs(s.week) do
        eq(e.progress, 0, "counted from the new week's start: " .. e.def.id)
    end
end)

test("weekly challenges: none twice in a row, returning ones have another target", function()
    local _, ns = ProgressEnv()
    local G = ns.Progress
    local first = G.WeekOf(ns.time())
    for _, farming in ipairs({ true, false }) do
        ns.db.settings.farming = farming
        local before, target, seen = {}, {}, {}
        for week = first, first + 29 do
            local now = {}
            for _, pick in ipairs(G.WeekPicks(week)) do
                local id = pick.def.id
                ok(not before[id], id .. " two weeks in a row")
                ok(target[id] ~= pick.target, id .. " returns with the same target")
                now[id], target[id], seen[id] = true, pick.target, true
            end
            before = now
        end
        for _, group in ipairs(G.WEEKLY) do
            for _, def in ipairs(group) do
                eq(seen[def.id] or false, farming or not def.farming, def.id .. " has its turn")
            end
        end
    end
end)

test("weekly challenges: a week saved without targets starts over, busy days and finds", function()
    local _, ns = ProgressEnv()
    local G = ns.Progress
    local w = G.WeekOf(ns.time())
    ns.db.kpi.week = { id = w, ids = { "vendors" }, base = { vendors = 0 }, done = { vendors = 1 } }
    G.Check()
    local week = ns.db.kpi.week
    eq(#week.ids, 3)
    for _, id in ipairs(week.ids) do
        ok(week.target[id] > 0, id)
    end
    local monday = w * 7 - 3
    ns.db.kpi.act = { [monday - 1] = 500, [monday] = 100, [monday + 1] = 99, [monday + 2] = 250 }
    week.ids, week.target, week.base = { "busy", "finds" }, { busy = 3, finds = 25 }, { busy = 0, finds = 0 }
    ns.db.spells = { [71] = { n = "Defensive Stance" }, [72] = { n = "Shield Bash" } }
    ns.db.vendors = { [5611] = { nm = "Barkeep", i = { [159] = { p = 25 } } } }
    local s = G.Check()
    eq(s.week[1].progress, 2, "days of this week with 100 or more")
    eq(s.pioneer, 3)
    eq(s.week[2].progress, 1, "the vendor, not the spells")
end)

test("rank among the community's contributors, own upload left out", function()
    local env = LayeredEnv()
    env.saved.meta = { uid = "me00000000000001", rev = 1 }
    env.community.board = {
        aaaa0001 = { o = 5000, cr = 50, it = 200 },
        bbbb0002 = { o = 10, cr = 1 },
        me00000000000001 = { o = 999999 },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local G = ns.Progress
    SeedKobold(ns, 40, 8)
    local s = G.Check()
    local rank, players, top = G.Rank(s.xp)
    eq(players, 3, "two others and the player")
    eq(rank, 2)
    eq(top, 5000 + 50 * 10 + 200 * 5)
    rank = G.Rank(s.own.creatures, "creatures")
    eq(rank, 2, "one creature: behind 50, level with 1")
    ns.db.settings.useCommunity = false
    eq(G.Rank(s.xp), nil, "no ranking without community data")
end)

test("list rows get their names when the client loads them", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env)
    ns.Browser.SetBagsOnly(false)
    ns.Prices.Commit(4242, { { p = 100, q = 1 } })
    ns.Browser.Toggle("ah")
    local row = ns.Browser._State().data[1]
    eq(row.id, 4242)
    ok(row.unnamed, "not cached yet")
    eq(row.label:match("item:4242") ~= nil, true)
    env.items[4242] = { name = "Elementium Ore", quality = 2 }
    ns.Dispatch("GET_ITEM_INFO_RECEIVED", 4242, true)
    Advance(ns, 1)
    ok(row.label:find("Elementium Ore"), "label updated in place: " .. row.label)
    eq(row.unnamed, false)
    eq(ns.Page._State().rows[1].label, row.label, "the table shows the same row")
end)

test("list filter scans cached rows; unnamed rows match only their id", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env)
    ns.Browser.SetBagsOnly(false)
    ns.Prices.Commit(100, { { p = 100, q = 1 } })
    ns.Prices.Commit(4242, { { p = 100, q = 1 } })
    ns.Browser.Toggle("items")
    ns.Browser.SetFilter("lin")
    local linen = ns.Browser._State().data[1]
    eq(linen.id, 100)
    ns.Browser.SetFilter("e")
    eq(#ns.Browser._State().data, 1, "item:4242 does not match a letter")
    ns.Browser.SetFilter("424")
    eq(ns.Browser._State().data[1].id, 4242, "but its id")
    ns.Fire("DATA_CHANGED", "loot")
    ns.Browser.SetFilter("lin")
    ok(ns.Browser._State().data[1] == linen, "an unrelated loot keeps the cached row")
end)

test("item lists show the item icon, looked up for rows on screen", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env)
    _G.C_Item = _G.C_Item or {}
    local saved = _G.C_Item.GetItemIconByID
    local asked = {}
    _G.C_Item.GetItemIconByID = function(id)
        asked[#asked + 1] = id
        return id == 4242 and 134400 or nil
    end
    ns.Browser.SetBagsOnly(false)
    ns.Prices.Commit(4242, { { p = 100, q = 1 } })
    ns.Prices.Commit(4343, { { p = 100, q = 1 } })
    ns.Browser.Toggle("ah")
    local rows = {}
    for _, r in ipairs(ns.Browser._State().data) do
        rows[r.id] = r
    end
    eq(rows[4242].icon, 134400, "icon from the client's item data, without the item cache")
    eq(rows[4343].icon, false, "no icon known yet")
    local n = #asked
    ns.Page.RenderRows()
    eq(#asked, n, "looked up once per row")
    env.items[4343] = { name = "Iron Ore", quality = 1, texture = 135232 }
    ns.Dispatch("GET_ITEM_INFO_RECEIVED", 4343, true)
    Advance(ns, 1)
    eq(rows[4343].icon, 135232, "looked up again once the item is known")
    _G.C_Item.GetItemIconByID = saved
end)

test("the book uses the spellbook art, else the journal, the quest paper or the dark inset", function()
    local ns = Stub.Boot(ROOT, Env())
    local W = ns.Widgets
    local origCreate, origTexture = _G.CreateFrame, _G.C_Texture
    local known, atlases = {}, {}
    _G.C_Texture = { GetAtlasInfo = function(name) return atlases[name] and { width = 1 } or nil end }
    _G.CreateFrame = function(...)
        local f = origCreate(...)
        f.CreateTexture = function()
            local t = origCreate("Texture")
            t.SetTexture = function(self, file)
                self.file = file
                return true
            end
            t.SetAtlas = function(self, atlas) self.atlas = atlas end
            t.GetTextureFileID = function(self) return known[self.file] and 4711 or nil end
            t.SetTexCoord = function(self, ...) self.coords = { ... } end
            return t
        end
        return f
    end
    local fonts = { "SystemFont_Med1", "SystemFont_Huge1", "GameFontHighlight", "GameFontHighlightSmall" }
    for _, name in ipairs(fonts) do
        _G[name] = _G[name] or origCreate("Font")
    end
    local white = "|cffffffffLinen Cloth|r"

    atlases = { ["spellbook-Page-Left-C60"] = true, ["spellbook-Page-Right-C60"] = true }
    W.pageStyle = false
    local book = W.Book(origCreate("Frame"))
    eq(W.pageStyle, "spellbook")
    eq(book.pages[1].atlas, "spellbook-Page-Left-C60", "no file known: the whole atlas")
    eq(book.pages[2].atlas, "spellbook-Page-Right-C60")
    -- with the atlas's file and coordinates its dark top band is cut off
    _G.C_Texture.GetAtlasInfo = function(name)
        if not atlases[name] then return nil end
        return { file = 777, leftTexCoord = 0.5, rightTexCoord = 1, topTexCoord = 0, bottomTexCoord = 0.5 }
    end
    book = W.Book(origCreate("Frame"))
    eq(book.pages[1].file, 777)
    eq(book.pages[1].coords[1], 0.5)
    ok(math.abs(book.pages[1].coords[3] - 0.5 * W.SPELLBOOK_CROP_TOP) < 1e-9, "top band cut off")
    eq(book.pages[1].coords[4], 0.5)
    eq(W.Font("body"), "WorldCodexPage_body", "Blizzard's font in the spellbook ink")
    eq(W.Font("pageTitle"), "WorldCodexPage_pageTitle")
    eq(W.Font("frameBody"), "GameFontHighlightSmall", "light font on the window frame")
    ok(W.Ink(white) ~= white, "light colour codes darkened on paper")
    eq(W.PAPER, W.PAGE_COLORS.paper)

    atlases = {}
    known["Interface\\EncounterJournal\\UI-EJ-JournalBG"] = true
    W.pageStyle = false
    book = W.Book(origCreate("Frame"))
    eq(W.pageStyle, "journal")
    eq(book.pages[1].file, "Interface\\EncounterJournal\\UI-EJ-JournalBG")
    ok(book.pages[1].coords[2] > 0.38 and book.pages[1].coords[2] < 0.39, "left page ends at the spine")
    ok(book.pages[2].coords[1] > 0.38 and book.pages[2].coords[2] > 0.76, "right page")

    known = { ["Interface\\QuestFrame\\QuestBG"] = true }
    W.pageStyle = false
    book = W.Book(origCreate("Frame"))
    eq(W.pageStyle, "quest")
    eq(book.pages[2].file, "Interface\\QuestFrame\\QuestBG")

    known = {}
    W.pageStyle = false
    W.Book(origCreate("Frame"))
    eq(W.pageStyle, "inset", "no book art: the client's inset frame")
    eq(W.Font("body"), "GameFontHighlight", "light text on the dark inset")
    eq(W.Ink(white), white, "colour codes unchanged on the dark inset")
    eq(W.PAPER, W.PAGE_COLORS.inset)

    _G.CreateFrame, _G.C_Texture = origCreate, origTexture
    for _, name in ipairs(fonts) do
        _G[name] = nil
    end
end)

test("price columns show coin icons", function()
    local ns = Stub.Boot(ROOT, Env())
    _G.C_CurrencyInfo = _G.C_CurrencyInfo or {}
    local saved = _G.C_CurrencyInfo.GetCoinTextureString
    local asked = {}
    _G.C_CurrencyInfo.GetCoinTextureString = function(c)
        asked[#asked + 1] = c
        return "coins:" .. c
    end
    eq(ns.CoinShort(2000), "coins:2000", "20 silver")
    eq(ns.CoinShort(14436), "coins:14400", "1 gold 44 silver: copper dropped")
    eq(ns.CoinShort(1234567), "coins:1230000", "123 gold: whole gold")
    _G.C_CurrencyInfo.GetCoinTextureString = nil
    eq(ns.CoinShort(2000), "20s00c", "without the client function: letters")
    _G.C_CurrencyInfo.GetCoinTextureString = saved
end)

test("NPC portraits: display ids from a hidden model, cached, redrawn once", function()
    local ns = Stub.Boot(ROOT, Env())
    local origCreate = _G.CreateFrame
    local display = { [1234] = 5555 }
    local fired = 0
    ns.On("PORTRAITS", function() fired = fired + 1 end)
    _G.CreateFrame = function(kind, ...)
        local f = origCreate(kind, ...)
        if kind == "PlayerModel" then
            f.SetCreature = function(self, npc) self.npc = npc end
            f.GetDisplayInfo = function(self) return display[self.npc] or 0 end
        end
        return f
    end
    eq(ns.Portraits.DisplayId(1234), nil, "not known yet: looked up in the background")
    eq(ns.Portraits.DisplayId(1234), nil, "asked again while queued")
    eq(ns.Portraits.DisplayId(9999), nil)
    Advance(ns, 6)
    eq(ns.db.displays[1234], 5555, "display id kept")
    eq(ns.Portraits.DisplayId(1234), 5555)
    eq(ns.db.displays[9999], nil, "a creature without a model gets none")
    eq(fired, 1, "one redraw for the batch")
    eq(ns.Portraits.DisplayId("go:12"), nil, "objects have no portrait")
    _G.CreateFrame = origCreate
end)

test("NPC portraits: a model still showing the creature before is not believed", function()
    local ns = Stub.Boot(ROOT, Env())
    local origCreate = _G.CreateFrame
    local display = { [1] = 100, [2] = 200, [3] = 300 }
    local slow = { [2] = true } -- never loads in time: keeps reporting the creature before
    _G.CreateFrame = function(kind, ...)
        local f = origCreate(kind, ...)
        if kind == "PlayerModel" then
            f.shown = 0
            f.SetCreature = function(self, npc)
                if not slow[npc] then self.shown = display[npc] end
            end
            f.GetDisplayInfo = function(self) return self.shown end
        end
        return f
    end
    ns.db.displays = {}
    ns.Portraits.DisplayId(1)
    ns.Portraits.DisplayId(2)
    ns.Portraits.DisplayId(3)
    Advance(ns, 10)
    eq(ns.db.displays[1], 100)
    eq(ns.db.displays[2], nil, "not the portrait of npc 1")
    eq(ns.db.displays[3], 300)
    _G.CreateFrame = origCreate
end)

test("NPC portraits: creatures the client loads late and shared displays are found without a redraw", function()
    local ns = Stub.Boot(ROOT, Env())
    local origCreate = _G.CreateFrame
    local display = { [1] = 100, [2] = 100, [3] = 300 }
    local cached = { [1] = true, [2] = true }
    local asked = {}
    _G.CreateFrame = function(kind, ...)
        local f = origCreate(kind, ...)
        if kind == "PlayerModel" then
            f.shown, f.file = 0, 0
            f.ClearModel = function(self) self.file = 0 end -- the display id stays readable
            f.GetModelFileID = function(self) return self.file end
            f.SetCreature = function(self, npc)
                asked[npc] = (asked[npc] or 0) + 1
                if cached[npc] then
                    self.shown, self.file = display[npc], display[npc]
                end
            end
            f.GetDisplayInfo = function(self) return self.shown end
        end
        return f
    end
    ns.db.displays = {}
    for npc = 1, 4 do
        ns.Portraits.DisplayId(npc)
    end
    Advance(ns, 3)
    eq(ns.db.displays[1], 100)
    eq(ns.db.displays[2], 100, "the same look as the creature before")
    eq(ns.db.displays[3], nil, "not loaded yet")
    cached[3] = true
    Advance(ns, 10)
    eq(ns.db.displays[3], 300, "tried again by itself")
    Advance(ns, 120)
    eq(ns.db.displays[4], nil)
    local n = asked[4]
    ns.Portraits.DisplayId(4)
    Advance(ns, 60)
    eq(asked[4], n, "an unknown creature is given up for a while")
    Advance(ns, 300)
    ns.Portraits.DisplayId(4)
    Advance(ns, 2)
    ok(asked[4] > n, "and may be asked for again later")
    _G.CreateFrame = origCreate
end)

test("NPC portraits: wrong display ids of older versions are read again once", function()
    local ns = Stub.Boot(ROOT, Env({ saved = { meta = {}, displays = { [3921] = 1999 } } }))
    eq(ns.db.displays[3921], nil, "old cache dropped")
    eq(ns.db.meta.displaysChecked, true)
end)

-- A PlayerModel that loads only the creatures in `known` and keeps its model until cleared.
local function FakeModel(known)
    local m = { alpha = 1, file = 0, scripts = {} }
    function m.HasScript() return true end
    function m:SetScript(name, fn) self.scripts[name] = fn end
    function m:SetAlpha(a) self.alpha = a end
    function m:ClearModel() self.file = 0 end
    function m:GetModelFileID() return self.file end
    function m:SetCreature(npc)
        self.asked = (self.asked or 0) + 1
        if not known[npc] then return end
        self.file = known[npc]
        self.scripts.OnModelLoaded(self)
    end
    return m
end

test("NPC model: loading until the creature arrives, never the creature before", function()
    local ns = Stub.Boot(ROOT, Env())
    local known = { [1] = 100 }
    local m = FakeModel(known)
    local state
    local function Note(s) state = s end
    ns.Portraits.ShowCreature(m, 1, Note)
    eq(state, "loaded", "a cached creature shows at once")
    eq(m.alpha, 1)
    ns.Portraits.ShowCreature(m, 2, Note)
    eq(state, "loading")
    eq(m.alpha, 0, "the creature before is not shown")
    eq(m.file, 0, "and cleared")
    known[2] = 200
    Advance(ns, 2)
    eq(state, "loaded", "asked again and shown once the client knows it")
    eq(m.file, 200)
    eq(m.alpha, 1)
    local asked = m.asked
    ns.Portraits.ShowCreature(m, 2, Note)
    eq(m.asked, asked, "a page refresh keeps the loaded model")
    ns.Portraits.ShowCreature(m, 3, Note)
    Advance(ns, 30)
    eq(state, "unknown", "gives up")
    eq(m.alpha, 0)
    -- leaving a creature that is still loading: its retries end
    ns.Portraits.ShowCreature(m, 4, Note)
    ns.Portraits.ShowCreature(m, 1, Note)
    known[4] = 400
    Advance(ns, 30)
    eq(m.file, 100)
    eq(state, "loaded")
end)

test("item overview: a plain item shows its general facts, uses and price", function()
    local env, ns = PageEnv()
    env.items[901] = { name = "Linen Bandage", classId = 0 }
    ns.db.recipes[901] = { pf = "firstaid", mn = 1, mx = 1, r = { [100] = 1 } }
    ns.Crafting.indexDirty = true
    ns.Fire("DATA_CHANGED")
    Advance(ns, 4) -- the indexes are rebuilt by a job
    ok(ns.Page.Show({ type = "item", id = 100 }))
    local seen, sections = {}, ns.Page._State().details.sections
    for _, section in ipairs(sections) do
        seen[section.title] = true
    end
    ok(seen["Price"], "price")
    ok(not seen["Sources"], "the sources are beside it, not repeated")
    eq(sections[1].title, "General", "general facts first")
    ok(ns.Page.Show({ type = "item", id = 100, tab = "reagent" }))
    eq(ns.Page._State().rows[1].product, 901, "what it is used for has its tab")
    ok(ns.PageItem.Columns.recipe[1].icon({ product = 901 }), "recipe lists have icons")
    ok(ns.PageItem.Columns.recipe[1].icon({ product = "enchant:7418" }), "also for enchants")
    ok(ns.PageSource.Columns.items[1].icon, "drop lists too")
    eq(next(ns.errors or {}), nil, "no errors while rendering")
end)

test("ink makes light colour codes readable on paper", function()
    local _, ns = PageEnv()
    local W = ns.Widgets
    W.pageStyle = "journal"
    local function rgb(s)
        local h = s:match("|cff(%x%x%x%x%x%x)")
        return tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255, tonumber(h:sub(5, 6), 16) / 255
    end
    local function lum(r, g, b) return 0.2126 * r + 0.7152 * g + 0.0722 * b end
    local r, g, b = rgb(W.Ink("|cffffffffLinen Cloth|r"))
    ok(lum(r, g, b) < 0.2, "white becomes dark ink")
    r, g, b = rgb(W.Ink("|cff1eff00Green|r"))
    ok(g > r and g > b and lum(r, g, b) <= 0.21, "uncommon stays green but dark")
    r, g, b = rgb(W.Ink("|cffffd100Prices|r"))
    ok(r > g and g > b and lum(r, g, b) <= 0.21, "gold becomes brown")
    local gr = lum(rgb(W.Ink("|cff888888#123|r")))
    ok(gr > lum(rgb(W.Ink("|cffffffffx|r"))), "grey stays lighter than former white")
    eq(W.Ink("|cff331100dark|r"), "|cff331100dark|r", "dark colours unchanged")
    eq(W.Ink("plain"), "plain")
end)

-- ---------------------------------------------------------------- vendors, quests, recipes

local VENDOR = "Creature-0-1-0-1-777-0000DDDD01"

local function ItemLinkOf(id, name) return "|cffffffff|Hitem:" .. id .. "::::|h[" .. (name or "x") .. "]|h|r" end

local function MerchantUI(env, list)
    env.units.npc = { guid = VENDOR, name = "Innkeeper Farley" }
    _G.GetMerchantNumItems = function() return #list end
    _G.GetMerchantItemLink = function(i) return list[i].id and ItemLinkOf(list[i].id) or nil end
    _G.GetMerchantItemInfo = function(i) return "x", nil, list[i].p, list[i].st or 1, list[i].avail or -1 end
    _G.GetMerchantItemCostInfo = function(i) return (list[i].token and 1 or 0) + (list[i].currency and 1 or 0) end
    -- list[i].token = { itemId, count }, list[i].currency = { currencyId, amount, name } (link false = still loading)
    _G.GetMerchantItemCostItem = function(i, j)
        local t, c = list[i].token, list[i].currency
        if t and j == 1 then return nil, t[2], ItemLinkOf(t[1]) end
        if c.link == false then return 136000, c[2], nil, nil end
        return 136000, c[2], "|cffffffff|Hcurrency:" .. c[1] .. ":0|h[" .. c[3] .. "]|h|r", c[3]
    end
end

local function ClearMerchantUI()
    for _, k in ipairs({
        "GetMerchantNumItems",
        "GetMerchantItemLink",
        "GetMerchantItemInfo",
        "GetMerchantItemCostInfo",
        "GetMerchantItemCostItem",
    }) do
        _G[k] = nil
    end
end

test("merchant items are recorded per vendor and replaced on revisit, never by a partial list", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    MerchantUI(env, { { id = 100, p = 5, st = 1 }, { id = 765, p = 40, st = 5, avail = 3, token = { 200, 2 } } })
    ns.Dispatch("MERCHANT_SHOW")
    Advance(ns, 1)
    local v = ns.db.vendors[777]
    ok(v, "vendor stored")
    eq(v.nm, "Innkeeper Farley")
    eq(v.v, 1)
    eq(v.i[100].p, 5)
    eq(v.i[765].st, 5)
    ok(v.i[765].lim, "limited stock")
    eq(v.i[765].x[200], 2, "item cost")
    ok(next(v.sp[1429]), "location")
    ok(ns.Vendors.ForItem(765)[777], "reverse index")
    ns.Dispatch("MERCHANT_CLOSED")

    MerchantUI(env, { { id = 100, p = 6 }, { id = nil, p = 1 } })
    ns.Dispatch("MERCHANT_SHOW")
    Advance(ns, 3)
    eq(v.i[100].p, 5, "a list with missing links does not replace the stored one")
    eq(v.v, 1)
    ns.Dispatch("MERCHANT_CLOSED")

    MerchantUI(env, { { id = 100, p = 6 } })
    ns.Dispatch("MERCHANT_SHOW")
    Advance(ns, 1)
    ns.Dispatch("MERCHANT_UPDATE")
    Advance(ns, 1)
    eq(v.i[100].p, 6, "replaced")
    eq(v.i[765], nil, "items no longer sold are gone")
    eq(v.v, 2, "one visit, even with updates")
    ClearMerchantUI()
end)

test("currency costs (honor, marks) are recorded with their names and shown with their icons", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local currency = { 1901, 1500, "Honor", link = false }
    MerchantUI(env, { { id = 250978, p = 0, currency = currency }, { id = 765, p = 40, token = { 200, 2 } } })
    ns.Dispatch("MERCHANT_SHOW")
    Advance(ns, 0.3)
    eq(ns.db.vendors[777], nil, "a cost whose link is still loading waits for a retry")
    currency.link = nil
    Advance(ns, 1)
    local e = ns.db.vendors[777].i[250978]
    eq(e.cu[1901], 1500, "currency cost")
    eq(e.x, nil)
    eq(ns.db.vendors[777].i[765].x[200], 2, "item costs as before")
    eq(ns.db.currencies[1901].n, "Honor")
    eq(ns.db.currencies[1901].ic, 136000)
    eq(ns.Vendors.Currency(1901), "Honor", "remembered name when the client does not know it")
    eq(ns.Vendors.Currency(42), "Currency 42")
    local snap = ns.Codec.Decode(ns.Report.ExportString())
    eq(snap.vd[777].i[250978].cu[1901], 1500)
    eq(snap.vd[777].cy[1901].n, "Honor", "names for the website")
    local clean = ns.Store.ValidateSnapshot(snap)
    eq(clean.vd[777].i[250978].cu[1901], 1500)
    eq(clean.vd[777].cy, nil, "names are not kept for peers")
    ns.Dispatch("MERCHANT_CLOSED")
    ClearMerchantUI()
end)

test("prices show currency and item costs with their icons", function()
    local ns = Stub.Boot(ROOT, Env())
    ns.db.currencies[1901] = { n = "Honor", ic = 136000 }
    local X = ns.PageExtra
    eq(X.PriceText({ p = 0, cu = { [1901] = 1500 } }), "1500 |T136000:0|t")
    eq(X.PriceText({ p = 0, cu = { [1901] = 1500 } }, true), "1500 |T136000:0|t Honor")
    eq(X.PriceText({ p = 0 }), "-")
    ok(X.PriceText({ p = 100, cu = { [1901] = 1 } }):find(" + 1 |T136000:0|t", 1, true), "coin and currency")
end)

-- Fake C_TradeSkillUI (WoW Forever has no GetTradeSkill*/GetCraft* functions): an open tailoring window.
local function ProfessionUI(opts)
    opts = opts or {}
    _G.Enum = {
        Profession = { Tailoring = 7, Enchanting = 9 },
        TradeskillRecipeType = { Item = 1, Salvage = 2, Enchant = 3 },
        CraftingReagentType = { Modifying = 0, Basic = 1, Finishing = 2 },
    }
    local function slot(id, n, kind)
        return { reagentType = kind or 1, quantityRequired = n, reagents = { { itemID = id } } }
    end
    local recipes = {
        [2963] = { recipeType = 1, outputItemID = 2996, quantityMin = 1, quantityMax = 1, slots = { slot(100, 2) } },
        [3755] = { -- Linen Bag, with an optional reagent that is not part of the recipe
            recipeType = 1,
            outputItemID = 4238,
            quantityMin = 1,
            quantityMax = 1,
            slots = { slot(2996, 3), slot(2320, 3), slot(9999, 1, 0) },
        },
        [7418] = { recipeType = 3, quantityMin = 1, quantityMax = 1, slots = { slot(10940, 1) } }, -- an enchant
        [8000] = { recipeType = 2, outputItemID = 555, slots = { slot(100, 1) }, salvage = true },
        [8001] = { -- a currency reagent: not representable, the recipe is left out
            recipeType = 1,
            outputItemID = 556,
            slots = { { reagentType = 1, quantityRequired = 1, reagents = { { currencyID = 3 } } } },
        },
    }
    local fake = { schematics = 0, changing = opts.changing or false }
    local ids = { 2963, 3755, 7418, 8000, 8001 }
    _G.C_TradeSkillUI = {
        IsTradeSkillReady = function() return true end,
        IsDataSourceChanging = function() return fake.changing end,
        IsNPCCrafting = function() return false end,
        IsRuneforging = function() return false end,
        GetAllRecipeIDs = function() return ids end,
        GetBaseProfessionInfo = function()
            return { profession = 7, professionID = 197, professionName = "Schneiderei" }
        end,
        GetProfessionInfoByRecipeID = function(id) return { profession = id == 7418 and 9 or 7 } end,
        GetRecipeInfo = function(id) return { recipeID = id, isSalvageRecipe = recipes[id].salvage } end,
        GetRecipeSchematic = function(id)
            fake.schematics = fake.schematics + 1
            local r = recipes[id]
            return {
                recipeID = id,
                recipeType = r.recipeType,
                outputItemID = r.outputItemID,
                quantityMin = r.quantityMin or 1,
                quantityMax = r.quantityMax or 1,
                reagentSlotSchematics = r.slots,
            }
        end,
    }
    fake.ids, fake.recipes = ids, recipes
    return fake
end

local function ClearProfessionUI()
    _G.C_TradeSkillUI, _G.Enum = nil, nil
end

test("profession recipes are read through C_TradeSkillUI with reagents and a reverse index", function()
    local fake = ProfessionUI()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    ns.Dispatch("TRADE_SKILL_SHOW")
    ns.Dispatch("TRADE_SKILL_LIST_UPDATE")
    Advance(ns, 1)
    local r = ns.db.recipes[2996]
    ok(r, "bolt recorded")
    eq(r.pf, "tailoring", "locale-neutral profession key from Enum.Profession")
    eq(r.r[100], 2)
    eq(ns.db.recipes[4238].r[2996], 3)
    eq(ns.db.recipes[4238].r[9999], nil, "optional reagents are not part of the recipe")
    eq(ns.db.recipes["enchant:7418"].r[10940], 1, "enchants keyed by spell")
    eq(ns.db.recipes[555], nil, "salvage skipped")
    eq(ns.db.recipes[556], nil, "currency reagents: left out instead of stored incomplete")
    ok(ns.Crafting.Using(100)[2996])
    ok(ns.Crafting.Using(2996)[4238])
    eq(ns.Crafting.lastScan.stored, 3)
    local reads = fake.schematics
    ns.Dispatch("TRADE_SKILL_LIST_UPDATE") -- filters, crafting: the same list again
    Advance(ns, 1)
    eq(fake.schematics, reads, "an unchanged profession is not read again")
    local all = ns.Store.AllItemIds()
    ok(all[4238] and all[2996] and all[2320] and all[10940], "recipe products and reagents are items")
    eq(all[9999], nil, "optional reagents are not")
    ns.db.vendors[77] = { nm = "Vendor", i = { [159] = { p = 25 } } }
    ok(ns.Store.AllItemIds()[159], "vendor items are items")
    ok(ns.Search.AllItems()[4238], "advanced search sees the same items")
    ClearProfessionUI()
end)

test("recipes wait while the profession data is changing; a learned recipe is read at once", function()
    local fake = ProfessionUI({ changing = true })
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    ns.Dispatch("TRADE_SKILL_SHOW")
    Advance(ns, 1)
    eq(ns.db.recipes[2996], nil, "nothing while the data source changes")
    fake.changing = false
    ns.Dispatch("TRADE_SKILL_LIST_UPDATE")
    Advance(ns, 1)
    ok(ns.db.recipes[2996], "read with the next list update")
    fake.recipes[9100] = {
        recipeType = 1,
        outputItemID = 777,
        slots = { { reagentType = 1, quantityRequired = 4, reagents = { { itemID = 100 } } } },
    }
    ns.Dispatch("NEW_RECIPE_LEARNED", 9100)
    eq(ns.db.recipes[777].r[100], 4, "learned recipe stored right away")
    eq(ns.db.recipes[777].pf, "tailoring")
    ClearProfessionUI()
end)

test("item and npc pages show sold by, crafting, objectives, sells and quests", function()
    local _, ns = PageEnv()
    ns.db.vendors[777] =
        { nm = "Innkeeper Farley", sp = { [1429] = { [4040] = 1 } }, i = { [100] = { p = 5, st = 1 } } }
    ns.db.recipes[2996] = { pf = "tailoring", mn = 1, mx = 1, r = { [100] = 2 } }
    local q = ns.Store.EnsureSource("quest:155", "The Defias Brotherhood", "quest")
    q.attempts, q.gid, q.req = 1, 777, { [100] = 5 }
    ns.Vendors.indexDirty, ns.Crafting.indexDirty = true, true
    ns.Fire("DATA_CHANGED", "test")
    Advance(ns, 4) -- the indexes are rebuilt by a job
    ns.Page.Show({ type = "item", id = 100 })
    local tabs = table.concat(ns.Page._State().tabs, ",")
    ok(tabs:find("vendors"), tabs)
    ok(tabs:find("reagent"), "a reagent: Reagent for " .. tabs)
    ok(not tabs:find("crafting"), "not made by a recipe")
    ok(tabs:find("objective"), tabs)
    ns.Page.Show({ type = "item", id = 100, tab = "vendors" })
    eq(ns.Page._State().rows[1].key, 777)
    ns.Page.Show({ type = "source", id = 777 })
    local st = ns.Page._State()
    eq(st.title, "Innkeeper Farley", "vendor-only npc named")
    tabs = table.concat(st.tabs, ",")
    ok(tabs:find("sells"), tabs)
    ok(tabs:find("quests"), tabs)
end)

-- ---------------------------------------------------------------- sharing the new facts

local function SeedFacts(ns)
    local rec = SeedKobold(ns, 40, 8)
    rec.lmin, rec.lmax, rec.cls = 5, 7, "elite"
    local q = ns.Store.EnsureSource("quest:155", "The Defias Brotherhood", "quest")
    q.attempts, q.gid, q.tid, q.req = 1, 4000, "go:4001", { [765] = 10 }
    q.loot[100] = { d = 1, q = 3 }
    ns.db.vendors[777] =
        { nm = "Innkeeper Farley", sp = { [1429] = { [4040] = 1 } }, i = { [100] = { p = 5, st = 1 } } }
    ns.db.recipes[2996] = { pf = "tailoring", mn = 1, mx = 1, r = { [100] = 2 } }
    return rec
end

test("export string carries vendors, recipes, levels and quest npcs; they validate and import", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    SeedFacts(ns)
    local str = ns.Report.ExportString()
    local snap = ns.Codec.Decode(str)
    local clean = ns.Store.ValidateSnapshot(snap)
    eq(clean.lc, "enUS")
    eq(clean.src[1234].lv[1], 5)
    eq(clean.src[1234].cl, "elite")
    eq(clean.src["quest:155"].qg, 4000)
    eq(clean.src["quest:155"].qt, "go:4001")
    eq(clean.src["quest:155"].rq[765], 10)
    eq(clean.vd[777].i[100].p, 5)
    eq(clean.rc[2996].r[100], 2)
    -- someone else imports it
    ns.db.meta.uid = "someoneelse00000"
    ns.db.vendors, ns.db.recipes = {}, {}
    ns.db.sources = {}
    ok(ns.Report.Import(str))
    ns.Vendors.indexDirty, ns.Crafting.indexDirty = true, true
    local v, layer = ns.Vendors.Get(777)
    eq(layer, "guild")
    eq(v.i[100].p, 5)
    eq(ns.Crafting.Get(2996).pf, "tailoring")
    local lmin, lmax, cls = ns.Store.SourceLevel(1234)
    eq(lmin, 5)
    eq(lmax, 7)
    eq(cls, "elite")
    local gid, tid, req = ns.Quests.Fields("quest:155")
    eq(gid, 4000)
    eq(tid, "go:4001")
    eq(req[765], 10)
end)

test("bad new fields are dropped, old snapshots still import", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local clean = ns.Store.ValidateSnapshot({
        v = 1,
        uid = "x1",
        lc = "<script>",
        src = { [1] = { n = 10, l = {}, lv = { 9, 2 }, cl = "boss", qg = "evil", rq = { [5] = -1 } } },
        vd = { ["x"] = { i = {} }, [5] = { nm = "A|cffB", i = { [100] = { p = -3 }, [101] = { p = 7, st = 99999 } } } },
        rc = { [10] = { pf = "bad pf!", r = { [1] = 1 } }, ["enchant:5"] = { pf = "enchanting", r = { [1] = 2 } } },
    })
    eq(clean.lc, nil)
    eq(clean.src[1].lv, nil)
    eq(clean.src[1].cl, nil)
    eq(clean.src[1].qg, nil)
    eq(clean.src[1].rq, nil)
    eq(clean.vd.x, nil)
    eq(clean.vd[5].i[100], nil, "negative price")
    eq(clean.vd[5].i[101].st, 1, "absurd stack size reset")
    eq(clean.vd[5].nm, "AcffB")
    eq(clean.rc[10], nil, "bad profession key")
    eq(clean.rc["enchant:5"].r[1], 2)
    local old = ns.Store.ValidateSnapshot({ v = 1, uid = "x2", src = { [1] = { n = 5, l = { [100] = { 1, 1 } } } } })
    ok(old and old.src[1], "old format accepted")
    eq(old.vd, nil)
end)

test("guild sync snapshot leaves vendors and recipes out", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    SeedFacts(ns)
    local snap = ns.Store.Snapshot({ minN = 3, ah = true, cells = 8 })
    eq(snap.vd, nil)
    eq(snap.rc, nil)
    ok(snap.src[1234].lv, "levels are small enough to sync")
end)

test("a German client shows German community names", function()
    local env = LayeredEnv()
    env.community.names = { deDE = { [5678] = "Gnollspäher", ["vendor:777"] = "Gastwirt Farley" } }
    env.community.vendors = { [777] = { nm = "Innkeeper Farley", sp = {}, i = { [100] = { p = 5, st = 1 } } } }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq((ns.Store.SourceMeta(5678)), "Gnoll")
    _G.GetLocale = function() return "deDE" end
    eq((ns.Store.SourceMeta(5678)), "Gnollspäher")
    eq(ns.Vendors.Name(777), "Gastwirt Farley")
end)

test("details panel on a German client: clear sections, no English leftovers", function()
    local env = LayeredEnv()
    env.locale = "deDE"
    env.items[100] = { name = "Leinenstoff", sell = 13 }
    local ns = Stub.Boot(ROOT, env)
    SeedKobold(ns, 40, 8)
    ns.Prices.Commit(100, { { p = 200, q = 5 }, { p = 250, q = 3 } })
    ns.Browser.SetBagsOnly(false)
    local function Select(list, id)
        ns.Browser.Toggle(list)
        for _, r in ipairs(ns.Page._State().rows) do
            if r.id == id then ns.Page.types.list.Open(r) end
        end
        local st = ns.Page._State()
        st.details.title = st.title
        return ns.Report.FactsText(st.details), st.details
    end
    local english = { "pace", "estimated", "/drop", "n=", " more", " ago", "per drop", "attempts", "Avg", "dry " }
    local function German(text, words)
        for _, w in ipairs(words) do
            ok(text:find(w, 1, true), w .. " missing in:\n" .. text)
        end
        for _, w in ipairs(english) do
            ok(not text:find(w, 1, true), "English '" .. w .. "' in:\n" .. text)
        end
    end
    local text, facts = Select("items", 100)
    German(text, { "Preis", "Marktwert", "Angebot", "Selbst besorgen", "Zeit pro Drop" })
    eq(facts.sections[1].title, "Allgemein")
    text = Select("sources", 1234)
    German(text, { "Überblick", "Wert pro Kill", "Drops", "Eigene Daten", "Leinenstoff" })
    _G.GetLocale = function() return "enUS" end
end)

test("community vendors and recipes follow the community switch", function()
    local env = LayeredEnv()
    env.community.vendors = { [777] = { nm = "Innkeeper Farley", sp = {}, i = { [100] = { p = 5, st = 1 } } } }
    env.community.recipes = { [2996] = { pf = "tailoring", mn = 1, mx = 1, r = { [100] = 2 } } }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ok(ns.Vendors.ForItem(100)[777])
    ok(ns.Crafting.Using(100)[2996])
    ns.db.settings.useCommunity = false
    ns.Fire("SETTINGS_CHANGED", "useCommunity", false)
    eq(ns.Vendors.Get(777), nil)
    eq(next(ns.Vendors.ForItem(100)), nil)
    eq(ns.Crafting.Get(2996), nil)
    eq(next(ns.Crafting.Using(100)), nil)
end)

test("a guild member with newer community data is announced once", function()
    local env = LayeredEnv()
    env.community.generated = 1700000000
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local function Count()
        local n = 0
        for _, line in ipairs(Stub.chat) do
            if line:find("newer community data", 1, true) then n = n + 1 end
        end
        return n
    end
    ns.Sync.OnMessage("WorldCodex", "G:" .. (1700000000 + 3600), "GUILD", "Bob-TestRealm")
    eq(Count(), 0, "same day is not newer")
    ns.Sync.OnMessage("WorldCodex", "G:" .. (1700000000 + 3 * 86400), "GUILD", "Bob-TestRealm")
    ns.Sync.OnMessage("WorldCodex", "G:" .. (1700000000 + 4 * 86400), "GUILD", "Carl-TestRealm")
    eq(Count(), 1)
    ns.Sync.Advertise()
    Advance(ns, 30)
    local sent
    for _, m in ipairs(Stub.sent) do
        if m.msg == "G:1700000000" then sent = true end
    end
    ok(sent, "own data date advertised")
    ns.Report.PrintStatus()
    local found
    for _, line in ipairs(Stub.chat) do
        if line:find("Community data from", 1, true) then found = true end
    end
    ok(found, "status shows the community data date")
end)

test("a newer addon version from guild or group is announced, remembered and answered", function()
    local env = Env()
    env.grouped = true
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.VERSION = "1.2.3"
    local function Count()
        local n = 0
        for _, line in ipairs(Stub.chat) do
            if line:find("is available (you have", 1, true) then n = n + 1 end
        end
        return n
    end
    local function Sent(msg, channel)
        local n = 0
        for _, m in ipairs(Stub.sent) do
            if m.msg == msg and (not channel or m.channel == channel) then n = n + 1 end
        end
        return n
    end
    ns.db.settings.sync = false
    ns.Sync.Advertise()
    Advance(ns, 3)
    eq(Sent("A:1.2.3", "GUILD"), 1, "version advertised with data sharing off")
    eq(Sent("A:1.2.3", "PARTY"), 1)
    for _, m in ipairs(Stub.sent) do
        ok(m.msg:sub(1, 1) == "A", "only the version without data sharing: " .. m.msg)
    end

    for _, bad in ipairs({ "A:1.2", "A:x.y.z", "A:1.2.3.4", "A:1.2.3999", "A:" }) do
        ns.Sync.OnMessage("WorldCodex", bad, "GUILD", "Bob-TestRealm")
    end
    ns.Sync.OnMessage("WorldCodex", "A:1.2.3", "GUILD", "Bob-TestRealm")
    eq(Count(), 0, "same and malformed versions are no news")

    -- an older group member gets one answer after a short delay; another answer first cancels it
    Stub.sent = {}
    ns.Sync.OnMessage("WorldCodex", "A:1.1.9", "PARTY", "Old-TestRealm")
    Advance(ns, 10)
    eq(Sent("A:1.2.3", "PARTY"), 1, "answered the older version")
    Stub.sent = {}
    ns.Sync.OnMessage("WorldCodex", "A:1.1.9", "GUILD", "Old-TestRealm")
    ns.Sync.OnMessage("WorldCodex", "A:1.1.9", "PARTY", "Old-TestRealm")
    ns.Sync.OnMessage("WorldCodex", "A:1.2.3", "PARTY", "Carl-TestRealm")
    Advance(ns, 10)
    eq(#Stub.sent, 0, "no guild answer, party answer dropped after Carl answered")

    ns.Sync.OnMessage("WorldCodex", "A:1.10.0", "GUILD", "Bob-TestRealm")
    ns.Sync.OnMessage("WorldCodex", "A:1.3.0", "GUILD", "Carl-TestRealm")
    ns.Sync.OnMessage("WorldCodex", "G:" .. (ns.time() + 9 * 86400), "GUILD", "Carl-TestRealm")
    eq(Count(), 1, "one notice per session")
    ok(Stub.chat[#Stub.chat]:find("1.10.0", 1, true), "numeric comparison: 1.10.0 > 1.3.0")
    eq(ns.db.meta.newerVersion, "1.10.0", "the newest version heard is kept")

    -- next login: announced again within three days, forgotten after
    local saved = ns.db
    env.saved = saved
    ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.VERSION = "1.2.3"
    ns.Dispatch("PLAYER_LOGIN")
    Advance(ns, 12)
    eq(Count(), 1, "remembered at login")
    saved.meta.newerVersionAt = ns.time() - 4 * 86400
    ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.VERSION = "1.2.3"
    ns.Sync.LoginNotice()
    eq(Count(), 0, "too old to repeat")
    eq(saved.meta.newerVersion, nil)

    ns.db.settings.updateNotice = false
    ns.Sync.OnMessage("WorldCodex", "A:9.0.0", "GUILD", "Bob-TestRealm")
    ns.Sync.Advertise()
    Advance(ns, 3)
    eq(Count(), 0, "notice switched off")
    eq(#Stub.sent, 0, "nothing advertised with both switched off")
end)

test("web links appear only with a website address", function()
    local _, ns = PageEnv()
    local function Labels()
        local out = {}
        for _, a in ipairs(ns.PageItem.Actions(100)) do
            out[#out + 1] = a.label
        end
        return table.concat(out, ",")
    end
    eq(ns.WebUrl("item", 100), "https://worldcodex.net/item/100", "the shipped address")
    ns.WEB_BASE = nil
    ok(not Labels():find("Web link"), "hidden without a site")
    eq(ns.WebUrl("item", 100), nil)
    ns.WEB_BASE = "https://worldcodex.example"
    ok(Labels():find("Web link"), "shown with a site")
    eq(ns.WebUrl("item", 100), "https://worldcodex.example/item/100")
    eq(ns.WebUrl("source", "skin:1234"), "https://worldcodex.example/source/skin:1234")
    ns.WebLink("item", 100)
    eq(_G.WorldCodexWebLinkFrame.input:GetText(), "https://worldcodex.example/item/100")
end)

test("shipped community data loads, indexes quickly and fits the memory budget", function()
    collectgarbage("collect")
    local before = collectgarbage("count")
    local t0 = os.clock()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY, realCommunity = true })
    local c = ns.Store.Community()
    ok(c, "community table present")
    ns.Store.indexDirty = true
    ns.Store.RebuildIndex()
    local seconds = os.clock() - t0
    collectgarbage("collect")
    local mb = (collectgarbage("count") - before) / 1024
    local n = 0
    for _ in pairs(c.sources) do
        n = n + 1
    end
    print(string.format("      shipped data: %d sources, boot + index %.2f s, %.1f MB", n, seconds, mb))
    ok(seconds < 5, "boot and index in under 5 s")
    ok(mb < 200, "under 200 MB")
end)

-- ---------------------------------------------------------------- chests and npc locations

local CHEST = "GameObject-0-1-0-1-2843-0000FFFF01"

local function HoverText(text)
    _G.GameTooltipTextLeft1 = { GetText = function() return text end }
    _G.GameTooltip:Show()
end

local function SeedChest(ns, key, n, d)
    local rec = ns.Store.EnsureSource(key, "Battered Chest", "object")
    rec.attempts = n
    rec.loot[100] = { d = d, q = d * 2 }
    ns.Store.indexDirty = true
    ns.Lookup.Invalidate()
    return rec
end

local function CaptureTooltip()
    local lines = {}
    _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = tostring(text) end
    _G.GameTooltip.AddDoubleLine = function(_, a, b) lines[#lines + 1] = tostring(a) .. " | " .. tostring(b) end
    return lines
end

test("a chest opened without a cast is its own source, named from the tooltip, counted once", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    HoverText("Battered Chest")
    env.loot = {
        { name = "15 Copper", q = 0, src = { { CHEST, 0 } } },
        { id = 100, name = "Linen Cloth", q = 3, src = { { CHEST, 3 } } },
    }
    ns.Dispatch("LOOT_READY")
    ns.Dispatch("LOOT_OPENED")
    env.money = 15
    ns.Dispatch("PLAYER_MONEY")
    ns.Dispatch("LOOT_CLOSED")
    env.loot = {}
    _G.GameTooltip:Hide()
    local rec = ns.db.sources["go:2843"]
    ok(rec, "chest source")
    eq(rec.kind, "object")
    eq(rec.name, "Battered Chest")
    eq(rec.attempts, 1)
    eq(rec.loot[100].q, 3)
    eq(rec.money, 15)
    ok(next(rec.spawns[1429]), "where it was opened")
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 3, src = { { CHEST, 3 } } } })
    eq(rec.attempts, 1, "reopening the same chest does not count again")
    eq(rec.loot[100].d, 1)
    eq(ns.Lookup.ItemModel(100).sections.contained[1].key, "go:2843", "listed under Contained in")
end)

test("hovering a chest: the key opens its page and the tooltip shows its drops", function()
    local _, ns = PageEnv()
    SeedChest(ns, "go:2843", 20, 10)
    SeedChest(ns, "go:2844", 5, 1)
    eq(ns.Tooltip.objectRoute, "show", "old client route: lines added when the tooltip shows")
    local lines = CaptureTooltip()
    HoverText("Battered Chest")
    for _, fn in ipairs(_G.GameTooltip.__hooks.OnShow or {}) do
        fn(_G.GameTooltip)
    end
    local text = table.concat(lines, "\n")
    ok(text:find("n=20", 1, true), "the chest type with most data: " .. text)
    ok(text:find("Linen Cloth", 1, true), "its drops")
    ok(text:find("1 more object types", 1, true), "other chests with the same name")
    ok(_G.WorldCodexAPI.OpenHovered())
    eq(ns.Page._State().type, "object", "objects open their own page")
    eq(ns.Page._State().id, "go:2843")
    HoverText("Some Rock")
    _G.GameTooltip.GetUnit = function() return nil end
    ok(not ns.Lookup.ObjectsByName("Some Rock")[1], "unknown objects are ignored")
end)

test("object tooltips use the client's object tooltip data when it exists", function()
    local calls = {}
    _G.TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) calls[kind] = fn end }
    _G.Enum = { TooltipDataType = { Item = 0, Unit = 2, Object = 4 } }
    local _, ns = PageEnv()
    SeedChest(ns, "go:2843", 20, 10)
    eq(ns.Tooltip.objectRoute, "data")
    eq(_G.GameTooltip.__hooks.OnShow, nil, "no OnShow hook on modern clients")
    local lines = CaptureTooltip()
    calls[4](_G.GameTooltip, { lines = { { leftText = "Battered Chest" } } })
    ok(table.concat(lines, "\n"):find("Linen Cloth", 1, true))
end)

local INNKEEPER = "Creature-0-1-0-1-6740-0000AAAA11"

local function NpcEnv(extra)
    local env = Env(extra)
    _G.UnitReaction = function(unit) return env.units[unit] and env.units[unit].reaction or 5 end
    _G.CheckInteractDistance = function(unit) return env.units[unit] and env.units[unit].near or false end
    return env
end

test("talking to an NPC records where it stands and what it does", function()
    local env = NpcEnv()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    env.units.npc = { guid = INNKEEPER, name = "Innkeeper Allison", level = 30 }
    ns.Dispatch("GOSSIP_SHOW")
    local rec = ns.db.npcs[6740]
    ok(rec, "npc recorded")
    eq(rec.nm, "Innkeeper Allison")
    eq(rec.lv[1], 30)
    eq(rec.r, "friendly")
    ok(rec.f.gossip)
    eq(rec.sp[1429][5050], 1)
    ns.Dispatch("GOSSIP_SHOW")
    eq(rec.sp[1429][5050], 1, "same spot within two minutes counts once")
    ns.Dispatch("MERCHANT_SHOW")
    ok(rec.f.vendor, "merchant role")
    env.units.npc = { guid = "Creature-0-1-0-1-4000-0000EEEE01", name = "Gryan Stoutmantle", level = 20 }
    ns.Dispatch("QUEST_DETAIL")
    ok(ns.db.npcs[4000].f.quest, "quest giver")
    ok(ns.db.npcs[4000].sp[1429], "quest giver location")
    eq(ns.Store.Spawns(4000)[1429][5050], 1, "locations reach maps and pages")
    env.units.npc = { guid = "GameObject-0-1-0-1-4001-0000EEEE02", name = "Wanted Poster" }
    ns.Dispatch("QUEST_DETAIL")
    ok(ns.db.npcs["go:4001"], "quest objects too")
end)

test("NPCs nearby are recorded out of combat only, without a location; pets and far units are not", function()
    local env = NpcEnv()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    env.units.mouseover = { guid = INNKEEPER, name = "Innkeeper Allison", near = false, friendly = true }
    ns.Dispatch("UPDATE_MOUSEOVER_UNIT")
    eq(ns.db.npcs[6740], nil, "too far away")
    env.units.mouseover.near = true
    _G.InCombatLockdown = function() return true end
    ns.Dispatch("UPDATE_MOUSEOVER_UNIT")
    eq(ns.db.npcs[6740], nil, "not in combat")
    _G.InCombatLockdown = function() return false end
    ns.Dispatch("UPDATE_MOUSEOVER_UNIT")
    ok(ns.db.npcs[6740], "near and out of combat")
    eq(ns.db.npcs[6740].f, nil, "a sighting gives no role")
    eq(next(ns.db.npcs[6740].sp), nil, "a sighting gives no location")
    eq(ns.db.npcs[6740].nm, "Innkeeper Allison", "but name, level and reaction")
    env.units.npc = env.units.mouseover
    ns.Dispatch("GOSSIP_SHOW")
    eq(ns.db.npcs[6740].sp[1429][5050], 1, "talking to it records where it stands")
    env.units.nameplate1 = { guid = "Creature-0-1-0-1-416-0000CCCC01", name = "Imp", near = true }
    _G.UnitPlayerControlled = function(unit) return unit == "nameplate1" end
    ns.Dispatch("NAME_PLATE_UNIT_ADDED", "nameplate1")
    eq(ns.db.npcs[416], nil, "pets and totems are not NPCs")
    _G.CheckInteractDistance = nil
    env.units.target = { guid = "Creature-0-1-0-1-9999-0000CCCC02", name = "Guard", near = true }
    ns.Dispatch("PLAYER_TARGET_CHANGED")
    eq(ns.db.npcs[9999], nil, "without a distance check only interactions count")
end)

test("NPC pages: name, zones, map and model for NPCs known only from sightings or vendors", function()
    local _, ns = PageEnv()
    _G.SetPortraitTexture = function() end
    ns.db.npcs[6740] = {
        nm = "Innkeeper Allison",
        sp = { [1429] = { [5050] = 3 } },
        lv = { 30, 30 },
        r = "friendly",
        f = { vendor = true },
    }
    ns.Page.Show({ type = "source", id = 6740 })
    local st = ns.Page._State()
    eq(st.title, "Innkeeper Allison")
    local tabs = table.concat(st.tabs, ",")
    ok(tabs:find("map"), tabs)
    ok(tabs:find("model"), tabs)
    eq(st.picture, "model")
    ok(st.info ~= nil)
    eq(ns.Lookup.Search("allison")[1].key, 6740, "search finds NPCs that drop nothing")
    -- the npc right in front of the player: a real portrait
    _G.UnitGUID = function(unit) return unit == "target" and INNKEEPER or nil end
    ns.Page.Refresh()
    eq(ns.Page._State().picture, "portrait")
    _G.UnitGUID = function() return nil end
    -- vendor known only from the merchant window: its location shows on the page (was missing)
    ns.db.vendors[777] =
        { nm = "Innkeeper Farley", sp = { [1429] = { [4040] = 1 } }, i = { [100] = { p = 5, st = 1 } } }
    ns.Vendors.indexDirty = true
    ns.Lookup.Invalidate()
    ns.Page.Show({ type = "source", id = 777 })
    ok(table.concat(ns.Page._State().tabs, ","):find("map"), "vendor map tab")
    eq(ns.Lookup.Zones(777)[1].map, 1429)
end)

test("NPC locations are shared through export strings and the community data", function()
    local env = NpcEnv()
    env.community = {
        version = 1,
        generated = 1,
        contributors = {},
        sources = {},
        npcs = {
            [9999] = { nm = "Stormwind Guard", sp = { [1453] = { [1111] = 3 } }, r = "friendly", f = { gossip = true } },
            [9998] = { nm = "Stormwind Patrol", sp = { [1453] = { [2222] = 9 } }, r = "friendly" },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.Store.Spawns(9999)[1453][1111], 3, "community npc location")
    eq(next(ns.Store.Spawns(9998)), nil, "sighting locations of older versions are not shown")
    eq(ns.Lookup.Name(9999), "Stormwind Guard")
    env.units.npc = { guid = INNKEEPER, name = "Innkeeper Allison", level = 30 }
    ns.Dispatch("TRAINER_SHOW")
    local snap = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Report.ExportString()))
    eq(snap.np[6740].nm, "Innkeeper Allison")
    ok(snap.np[6740].f.trainer)
    eq(snap.np[6740].sp[1429][5050], 1)
    eq(ns.Store.Snapshot({ minN = 3, ah = true }).np, nil, "not in guild sync")
    ns.db.meta.uid = "someoneelse00000"
    ns.db.npcs = {}
    ok(ns.Report.Import(ns.Codec.Encode(snap)))
    eq(ns.Store.Spawns(6740)[1429][5050], 1, "imported npc location")
    eq(ns.Npcs.Info(6740).f.trainer, true)
end)

test("sighting-only NPC locations from older versions are dropped once", function()
    local env = NpcEnv()
    env.saved.npcs = {
        [6740] = { nm = "Innkeeper Allison", sp = { [1429] = { [5050] = 3 } }, f = { gossip = true } },
        [9998] = { nm = "Stormwind Patrol", sp = { [1453] = { [2222] = 9 } } },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.db.npcs[6740].sp[1429][5050], 3, "interaction locations kept")
    eq(next(ns.db.npcs[9998].sp), nil, "sighting locations dropped")
    eq(ns.db.npcs[9998].nm, "Stormwind Patrol", "the rest of the record stays")
    ok(ns.db.meta.npcInteractOnly)
end)

-- ---------------------------------------------------------------- export

-- ---------------------------------------------------------------- trainers

local TRAINER = "Creature-0-1-0-1-914-0000BBBB22"

-- Trainer window APIs that are tables in the client (the stub's globals stay plain functions);
-- restored afterwards so other tests keep their own C_TooltipInfo.
local function WithTrainerApi(fn)
    local oldTip, oldEnum = _G.C_TooltipInfo, _G.Enum
    local tip = {}
    for k, v in pairs(oldTip or {}) do
        tip[k] = v
    end
    tip.GetTrainerService = function(i)
        local list = {}
        for _, sv in ipairs(_G.__trainerEnv.trainer.services) do
            if _G.__trainerEnv.trainerFilters[sv.type or "available"] then list[#list + 1] = sv end
        end
        local sv = list[i]
        return sv and sv.spell and { type = 1, id = sv.spell } or nil
    end
    tip.GetUnit = function(unit)
        local env = _G.__trainerEnv
        if unit ~= "npc" or not env.trainer then return nil end
        local lines = { { leftText = "Trainer" } }
        if env.trainer.title then lines[2] = { leftText = env.trainer.title } end
        lines[#lines + 1] = { leftText = "Level 40" }
        return { lines = lines }
    end
    local enum = {}
    for k, v in pairs(oldEnum or {}) do
        enum[k] = v
    end
    enum.TrainerType = { General = 0, TalentsObsolete = 1, Tradeskills = 2, Pet = 3 }
    enum.TooltipDataType = { Item = 0, Spell = 1, Unit = 2 }
    _G.C_TooltipInfo, _G.Enum = tip, enum
    local okRun, err = pcall(fn)
    _G.C_TooltipInfo, _G.Enum, _G.__trainerEnv = oldTip, oldEnum, nil
    if not okRun then error(err, 0) end
end

local function OpenTrainer(ns, env, trainer)
    env.trainer = trainer
    _G.__trainerEnv = env
    env.units.npc = { guid = TRAINER, name = trainer.npcName or "Frang", level = 40 }
    ns.Dispatch("TRAINER_SHOW")
    Advance(ns, 0.3)
    ns.Dispatch("TRAINER_CLOSED")
end

test("class trainers: every service is read with all filters on, and the filters are put back", function()
    WithTrainerApi(function()
        local env = NpcEnv()
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        OpenTrainer(ns, env, {
            kind = "general",
            title = "Warrior Trainer",
            services = {
                { name = "Battle Shout", type = "available", level = 6, spell = 6673, cost = 100 },
                { name = "Rend", type = "used", level = 4, spell = 772, cost = 10 },
                { name = "Cleave", type = "unavailable", level = 20, spell = 845, cost = 2000 },
            },
        })
        local rec = ns.db.trainers[914]
        ok(rec, "trainer recorded")
        eq(rec.tt, "class")
        eq(rec.cls, "WARRIOR")
        eq(rec.s[6673].c, 100)
        eq(rec.s[6673].lv, 6)
        eq(rec.s[845].c, 2000)
        ok(rec.s[772], "known spells are read too (filter opened)")
        eq(env.trainerFilters.used, false, "player's filter put back")
        eq(env.trainerFilters.available, true)
        eq(ns.Trainers.Label(ns.Trainers.Get(914)), "Warrior trainer")
        ok(ns.db.npcs[914].f.trainer, "the npc has the trainer role")
        -- a riding trainer's title does not name the class
        OpenTrainer(ns, env, {
            kind = "general",
            title = "Riding Trainer",
            services = { { name = "Apprentice Riding", spell = 33388, cost = 40000, level = 20 } },
        })
        eq(ns.db.trainers[914].tt, "general")
        eq(ns.db.trainers[914].cls, nil)
    end)
end)

test("spell ranks and levels: recorded from the trainer and found by the search", function()
    WithTrainerApi(function()
        local env = NpcEnv()
        env.spells = { [772] = "Rend", [6546] = "Rend", [6673] = "Battle Shout" }
        local ns = Stub.Boot(ROOT, env)
        OpenTrainer(ns, env, {
            kind = "general",
            title = "Warrior Trainer",
            services = {
                { name = "Rend", sub = "Rank 1", level = 4, spell = 772, cost = 10 },
                { name = "Rend", sub = "Rank 2", level = 10, spell = 6546, cost = 100 },
                { name = "Battle Shout", level = 6, spell = 6673, cost = 100 },
            },
        })
        eq(ns.db.spells[6546].rk, "Rank 2", "rank from the trainer window")
        eq(ns.Spells.Level(6546), 10)
        local function Find(q)
            local ids = {}
            for _, e in ipairs(ns.Lookup.Search(q)) do
                if e.type == "spell" then ids[#ids + 1] = e.id end
            end
            return ids
        end
        local both = Find("rend")
        eq(#both, 2)
        eq(both[1], 772, "lower level first")
        eq(table.concat(Find("rend rank 2"), ","), "6546")
        eq(table.concat(Find("rend (rank 1)"), ","), "772")
        eq(table.concat(Find("rend level 10"), ","), "6546")
        eq(#Find("rend rank 3"), 0)
        ns.Page.Search("rend rank 2")
        ns.Page.Show({ type = "spell", id = 6546 })
        local sub = ns.Page._State().sub
        ok(sub:find("Rank 2", 1, true) and sub:find("Level 10", 1, true), sub)
    end)
end)

test("profession trainers: profession, skill requirement, recipe product and the pages", function()
    WithTrainerApi(function()
        local env = NpcEnv()
        env.spells = { [3908] = "Tailoring", [7623] = "Brown Linen Robe" }
        local ns = Stub.Boot(ROOT, env)
        OpenTrainer(ns, env, {
            kind = "profession",
            title = "Tailoring Trainer",
            services = {
                { name = "Apprentice Tailoring", spell = 3908, cost = 10, level = 5, line = "Tailoring" },
                {
                    name = "Brown Linen Robe",
                    spell = 7623,
                    cost = 50,
                    skill = { "Tailoring", 30 },
                    item = 2996,
                    line = "Tailoring",
                },
                -- no spell id from the tooltip: kept by name
                { name = "Linen Belt", sub = "Rank 1", cost = 75, line = "Tailoring" },
            },
        })
        local rec = ns.db.trainers[914]
        eq(rec.tt, "profession")
        eq(rec.pf, "tailoring")
        eq(rec.s[7623].sk, 30)
        eq(rec.s[7623].it, 2996)
        eq(rec.s[3908].sk, nil)
        eq(rec.s["n:Linen Belt (Rank 1)"].nm, "Linen Belt")
        eq(ns.Trainers.ForItem(2996)[914], 7623)
        local before = rec.rv
        OpenTrainer(ns, env, env.trainer)
        eq(rec.rv, before, "the same window again is no news")
        ns.Page.Show({ type = "item", id = 2996 })
        local tabs = table.concat(ns.Page._State().tabs, ",")
        ok(tabs:find("taught"), tabs)
        ns.Page.Show({ type = "item", id = 2996, tab = "taught" })
        eq(ns.Page._State().rows[1].key, 914)
        ns.Page.Show({ type = "source", id = 914 })
        tabs = table.concat(ns.Page._State().tabs, ",")
        ok(tabs:find("teaches"), tabs)
        ns.Page.Show({ type = "source", id = 914, tab = "teaches" })
        local rows = ns.Page._State().rows
        eq(#rows, 3)
        local byName = {}
        for _, r in ipairs(rows) do
            byName[r.name] = r
        end
        -- the profession itself is a spell, never an item (spell 3908 is no item 3908)
        local prof = byName["Tailoring"]
        ok(prof, "spell name from the client")
        eq(prof.openType, "spell")
        eq(prof.openId, 3908)
        ns.PageSource.Open(prof)
        eq(ns.Page._State().type, "spell")
        eq(ns.Page._State().id, 3908)
        eq(ns.Page._State().title, "Tailoring")
        ok(table.concat(ns.Page._State().tabs, ","):find("taught"))
        -- a service without spell id opens nothing
        ns.Page.Show({ type = "source", id = 914, tab = "teaches" })
        for _, r in ipairs(ns.Page._State().rows) do
            if r.name == "Linen Belt" then
                eq(r.openType, nil)
                eq(ns.PageSource.Open(r), false)
            end
        end
        eq(ns.Page._State().type, "source", "still on the trainer page")
        -- a recipe spell: taught by, and the item it creates
        ns.Page.Show({ type = "spell", id = 7623, tab = "recipe" })
        local st = ns.Page._State()
        ok(table.concat(st.tabs, ","):find("recipe"), table.concat(st.tabs, ","))
        eq(st.rows[1].openType, "item")
        eq(st.rows[1].openId, 2996)
        eq(ns.db.spells[7623].n, "Brown Linen Robe", "spells taught are recorded")
        -- search finds spells
        local found
        for _, e in ipairs(ns.Lookup.Search("brown linen")) do
            if e.type == "spell" and e.id == 7623 then found = true end
        end
        ok(found, "spell in search results")
    end)
end)

test("spells: recorded with rank and description, loaded later when the client has not cached them", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local old = _G.C_Spell
    local cached = { [6673] = true }
    local requested = {}
    _G.C_Spell = {
        GetSpellInfo = function(id)
            if id == 6673 or id == 772 then
                return { name = id == 6673 and "Battle Shout" or "Rend", iconID = 132333 }
            end
            return nil
        end,
        GetSpellSubtext = function(id) return id == 772 and "Rank 2" or nil end,
        GetSpellDescription = function(id) return cached[id] and ("Desc " .. id) or "" end,
        IsSpellDataCached = function(id) return cached[id] == true end,
        RequestLoadSpellData = function(id) requested[id] = true end,
    }
    local okRun, err = pcall(function()
        ok(ns.Spells.Record(6673))
        eq(ns.db.spells[6673].n, "Battle Shout")
        eq(ns.db.spells[6673].ds, "Desc 6673")
        eq(ns.db.spells[6673].ic, 132333)
        eq(ns.Spells.Record(6673), false, "nothing new")
        eq(ns.Spells.Record(772), false, "not cached: asked the client first")
        ok(requested[772])
        eq(ns.db.spells[772], nil)
        cached[772] = true
        ns.Dispatch("SPELL_DATA_LOAD_RESULT", 772, true)
        eq(ns.db.spells[772].rk, "Rank 2")
        eq(ns.Spells.Title(772), "Rend (Rank 2)")
        -- shared through the export string, recipes keep their spell id
        ns.db.recipes[2996] = { pf = "tailoring", mn = 1, mx = 1, r = { [100] = 2 }, sid = 7623 }
        local clean = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Report.ExportString()))
        eq(clean.sl[772].rk, "Rank 2")
        eq(clean.sl[6673].ds, "Desc 6673")
        eq(clean.rc[2996].sid, 7623)
        ns.Crafting.indexDirty = true
        eq(ns.Crafting.ForSpell(7623), 2996)
        eq(ns.Crafting.SpellOf(2996), 7623)
        local bad = ns.Store.ValidateSnapshot({
            v = 1,
            uid = "x1",
            src = {},
            sl = { x = { n = "a" }, [5] = { n = "A|r", ds = "x|cffy", ic = -1 }, [6] = { rk = "r" } },
        })
        eq(bad.sl.x, nil)
        eq(bad.sl[6], nil, "no name")
        eq(bad.sl[5].n, "Ar")
        eq(bad.sl[5].ds, "xcffy")
        eq(bad.sl[5].ic, nil)
    end)
    _G.C_Spell = old
    if not okRun then error(err, 0) end
end)

test("trainers are shared through the export string, validated and imported", function()
    WithTrainerApi(function()
        local env = NpcEnv()
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        OpenTrainer(ns, env, {
            kind = "general",
            title = "Warrior Trainer",
            services = { { name = "Battle Shout", level = 6, spell = 6673, cost = 100 } },
        })
        local str = ns.Report.ExportString()
        local clean = ns.Store.ValidateSnapshot(ns.Codec.Decode(str))
        eq(clean.tr[914].tt, "class")
        eq(clean.tr[914].cls, "WARRIOR")
        eq(clean.tr[914].s[6673].c, 100)
        eq(ns.Store.Snapshot({ minN = 3, ah = true }).tr, nil, "not in guild sync")
        ns.db.meta.uid = "someoneelse00000"
        ns.db.trainers = {}
        ok(ns.Report.Import(str))
        ns.Trainers.indexDirty = true
        local info = ns.Trainers.Get(914)
        eq(info.cls, "WARRIOR")
        eq(info.s[6673].lv, 6)
        local bad = ns.Store.ValidateSnapshot({
            v = 1,
            uid = "x1",
            src = {},
            tr = {
                x = { s = { [1] = { c = 1 } } },
                [5] = {
                    tt = "bogus",
                    cls = "WARRIOR",
                    s = { [-1] = { c = 1 }, ["n:Foo|r"] = { c = -5, lv = 3, nm = "Foo|cff" }, [77] = { c = 9, it = 0 } },
                },
                [6] = { tt = "class", s = {} },
            },
        })
        eq(bad.tr.x, nil)
        eq(bad.tr[6], nil, "no services")
        eq(bad.tr[5].tt, "general")
        eq(bad.tr[5].cls, nil)
        eq(bad.tr[5].s[-1], nil)
        eq(bad.tr[5].s["n:Foor"].c, nil, "negative cost")
        eq(bad.tr[5].s["n:Foor"].nm, "Foocff")
        eq(bad.tr[5].s[77].it, nil)
    end)
end)

test("community trainers are shown and indexed by recipe item", function()
    local env = Env()
    env.community = {
        generated = 1,
        contributors = {},
        sources = {},
        trainers = {
            [3004] = { nm = "Tailor", tt = "profession", pf = "tailoring", s = { [7623] = { c = 50, it = 2996 } } },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.Trainers.ForItem(2996)[3004], 7623)
    eq(ns.Trainers.Get(3004).pf, "tailoring")
    ns.db.settings.useCommunity = false
    ns.Fire("SETTINGS_CHANGED")
    eq(ns.Trainers.Get(3004), nil, "community switched off")
    eq(next(ns.Trainers.ForItem(2996)), nil)
end)

local function SeedEverything(ns)
    local rec = SeedKobold(ns, 40, 8)
    rec.loot[100].h = { [1] = 6, [2] = 2 }
    local q = ns.Store.EnsureSource("quest:155", "The Defias Brotherhood", "quest")
    q.attempts, q.gid, q.tid, q.req, q.giver, q.money = 2, 4000, "go:4001", { [765] = 10 }, "Gryan", 500
    q.lmin, q.lmax, q.spawns = 14, 14, { [1429] = { [4040] = 1, [4141] = 3 } }
    q.loot[300] = { d = 2, q = 2 }
    q.choice = { [300] = true }
    ns.db.questStarts[156] = { t = 1, map = 1429, x = 0.4, y = 0.5, title = "Red Linen Goods", giver = "Sara" }
    ns.db.vendors[777] = {
        nm = "Innkeeper Farley",
        sp = { [1429] = { [4040] = 1 } },
        i = { [765] = { p = 40, st = 5, x = { [200] = 2 } } },
    }
    ns.db.recipes[2996] = { pf = "tailoring", mn = 1, mx = 1, r = { [100] = 2 } }
    ns.db.spells[6673] = { n = "Battle Shout", rk = "Rank 1", ic = 132333, ds = "Shout." }
    ns.db.trainers[914] = { nm = "Frang", tt = "class", cls = "WARRIOR", s = { [6673] = { c = 100, lv = 6 } } }
    ns.db.npcs[6740] = { nm = "Innkeeper Allison", sp = { [1429] = { [5050] = 3 } }, lv = { 30, 30 }, r = "friendly" }
    ns.Prices.Commit(100, { { p = 10, q = 5 }, { p = 12, q = 5 } }, ns.time() - 86400)
    ns.Prices.Commit(100, { { p = 11, q = 4 } }, ns.time())
    ns.Store.RefreshItemInfo(100)
    ns.Farm.SetGoal(100, 20)
    ns.MapName(1429)
    return rec
end

test("full export contains every kind of collected data", function()
    local env = Env()
    env.items[300] = { name = "Defias Boots", sell = 200 }
    local ns = Stub.Boot(ROOT, env)
    SeedEverything(ns)
    local x = ns.Export.Collect()
    eq(x.format, 1)
    eq(x.realm, "TestRealm")
    eq(x.sources[1234].n, 40, "rate denominator included")
    eq(x.sources[1234].loot[100].h[2], 2, "stack sizes")
    eq(x.sources["quest:155"], nil, "quests have their own section")
    eq(x.quests[155].required[765], 10)
    eq(x.quests[155].giverKey, 4000)
    ok(x.quests[155].rewards[300].choice)
    eq(x.quests[155].rewards[300].perTurnIn, 1)
    ok(x.quests[156].inProgress, "accepted, not turned in")
    eq(x.quests[155].lmin, 14, "quest level")
    eq(x.quests[155].accepted.x, 41.5, "the busiest cell")
    eq(x.quests[156].accepted.x, 40)
    eq(x.items[100].n, "Linen Cloth")
    eq(x.items[100].v, 13)
    eq(x.items[200].n, "Rare Ring", "items known only from a vendor cost are described too")
    eq(x.prices[100].md, 11)
    ok(x.prices[100].market, "own market value")
    ns.db.peers.Bob = { uid = "bob0000000000000", ah = { [100] = { t = ns.time() + 60, md = 999 } }, src = {} }
    ok(ns.Export.Collect({ prices = true }).prices[100].market < 999, "a guild scan is not the player's own")
    local days = 0
    for _ in pairs(x.history[100]) do
        days = days + 1
    end
    eq(days, 2, "two days of price history")
    eq(x.vendors[777].i[765].x[200], 2)
    eq(x.recipes[2996].r[100], 2)
    eq(x.npcs[6740].nm, "Innkeeper Allison")
    eq(x.maps[1429], "Map1429")
    eq(x.personal.goals[100].target, 20)
    -- sections can be chosen
    local only = ns.Export.Collect({ prices = true })
    ok(only.prices and not only.sources and not only.history)
    -- the JSON carries the same
    local json = ns.Export.Json()
    ok(json:find('"required":{"765":10}', 1, true), "quest requirements")
    ok(json:find('"sp":{"1429":{"5050":3}}', 1, true), "npc spots")
    -- bookkeeping stays out
    ns.db.sources[1234].ver = { [1] = { f = 1 } }
    eq(ns.Export.Collect({ sources = true }).sources[1234].ver, nil)
    eq(ns.Export.Collect({ sources = true }).sources[1234].rv, nil)
end)

test("slash: help and every alias answer, diag ah prints raw rows of stacks", function()
    local ns = Stub.Boot(ROOT, Env(), {})
    local out = {}
    ns.Print = function(text) out[#out + 1] = tostring(text) end
    ns.Slash("help")
    ok(#out > 15 and out[1]:find("^/worldcodex %- "), out[1])
    out = {}
    ns.Slash("diag ah")
    ok(out[1]:find("no item listing", 1, true), out[1])
    ns.AH.adapters.modern.stacks[1] = { id = 100, q = 5, buyout = 500, t = 0 }
    out = {}
    ns.Slash("DIAG ah")
    ok(out[2]:find("quantity 5, buyoutAmount 500", 1, true), out[2])
    out = {}
    ns.Slash("nonsense")
    ok(out[1]:find("nonsense", 1, true))
    for _, cmd in ipairs({ "nav stop", "guide", "farm", "status", "diag", "source kobold" }) do
        ns.Slash(cmd)
    end
    for _, line in ipairs(out) do
        ok(not line:find("unknown command '[^n]"), line)
    end
end)

test("JSON export: ids that happen to be 1, 2, 3 stay keys", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local rec = SeedKobold(ns, 10, 2)
    rec.loot[100].h = { [1] = 5, [2] = 3 }
    rec.lmin = 1
    ns.db.vendors[1] = { nm = "V", sp = {}, i = { [1] = { p = 5, st = 1 } } }
    ns.db.sets[1] = { n = "Set", i = { 10, 20 }, b = { { p = 2, s = 5 } } }
    ns.db.farm.hist = { { kills = 1 }, { kills = 2 } }
    ns.db.maps = { [1] = "Zone" }
    local json = ns.Export.Json()
    for _, part in ipairs({
        '"h":{"1":5,"2":3}',
        '"vendors":{"1":{',
        '"i":{"1":{"p":5,"st":1}}',
        '"i":[10,20]',
        '"b":[{"p":2,"s":5}]',
        '"sessions":[{"kills":1},{"kills":2}]',
        '"maps":{"1":"Zone"}',
    }) do
        ok(json:find(part, 1, true), part .. " missing in " .. json)
    end
end)

test("item panels keep their sections when there is no way or use to show", function()
    local ns = Stub.Boot(ROOT, Env(), {})
    local list = { "a", "b" }
    ns.Prepend(list, nil)
    eq(#list .. list[1], "2a")
    ns.Prepend(list, "x")
    eq(table.concat(list), "xab")
    ns.Report.UsesSection = function() return nil end
    local shown
    local render = ns.Details.Render
    ns.Details.Render = function(fr, facts)
        shown = facts.sections and #facts.sections > 0 and facts.sections[1] ~= nil
        return render(fr, facts)
    end
    ns.Page.Show({ type = "item", id = 100 })
    ok(shown, "first section there")
end)

test("differences include items that never dropped for the player, and every caller gets its limit", function()
    local env = Env()
    env.community = { version = 1, generated = 1, sources = {} }
    env.saved.sources = {}
    for key = 1, 5 do
        env.community.sources[key] = { nm = "Mob" .. key, k = "mob", n = 1000, l = { [100] = { 400, 400 } } }
        env.saved.sources[key] = { kind = "mob", name = "Mob" .. key, kills = 300, lb = 300, loot = {} }
    end
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(#ns.Lookup.Differences(2), 2)
    eq(#ns.Lookup.Differences(4), 4)
    eq(#ns.Lookup.Differences(), 5)
end)

test("tables sort by any column, also those without a sortable field", function()
    local ns = Stub.Boot(ROOT, Env(), {})
    local cols = {
        { key = "facts", title = "", w = 10, text = function(r) return r.where end },
        { key = "mixed", title = "", w = 10, text = function(r) return tostring(r.mixed) end },
    }
    local t = ns.Charts.Table(CreateFrame("Frame"), cols, { rows = 5 })
    local rows = {}
    for i, v in ipairs({ 10, "9", 9, "10", 2 }) do
        rows[i] = { name = "r" .. i, where = tostring(6 - i), mixed = v, facts = function() end }
    end
    t.sortCol, t.sortDesc = 1, false
    t:SetData(rows)
    eq(t.data[1].where, "1")
    t.sortCol = 2
    t:Sort()
    local order = {}
    for i, r in ipairs(t.data) do
        order[i] = tostring(r.mixed)
    end
    eq(table.concat(order, " "), "2 9 10 10 9", "numbers, then texts")
end)

test("slash input: item ids, whole names, and only the word clear clears", function()
    local env = Env()
    env.community = {
        version = 1,
        generated = 1,
        sources = {
            [77] = { nm = "Kobold Miner", k = "mob", n = 9, l = {} },
            [78] = { nm = "Kobold Digger", k = "mob", n = 9, l = {} },
            [79] = { nm = "Kobold", k = "mob", n = 9, l = {} },
        },
        items = { [4242] = { n = "Clearly Visible Ring" } },
    }
    local ns = Stub.Boot(ROOT, env, {})
    eq(ns.Report.FindSource("77"), 77, "a source only the community has")
    eq(ns.Report.FindSource("kobold"), 79)
    eq(ns.Report.FindSource("kobold "), 79)
    eq(ns.Report.FindSource("kobold d"), 78)
    eq(ns.Report.FindSource("obold"), 79, "always the same one")
    eq(ns.Report.FindSource(""), nil)
    eq(ns.Nav.FindItem("clearly visible"), 4242)
    local opened
    ns.GoalDialog.Open = function(id) opened = id end
    ns.Farm.SetGoal(200, 5)
    ns.Slash("goal 100")
    eq(opened, 100, "a number alone is the item")
    ns.Slash("goal clearly visible ring 3")
    eq(ns.db.farm.goals[4242].target, 3)
    ok(ns.db.farm.goals[200], "nothing cleared")
    ns.Slash("goal 100 0")
    eq(ns.db.farm.goals[100], nil, "no goal of nothing")
    ns.Slash("goal clear")
    eq(next(ns.db.farm.goals), nil)
end)

test("the map pin leaves with the navigation, unless the player moved it", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local point
    local map = _G.C_Map
    _G.C_Map = setmetatable({
        SetUserWaypoint = function(p)
            point = p
            return true
        end,
        GetUserWaypoint = function() return point end,
        ClearUserWaypoint = function() point = nil end,
    }, { __index = map })
    _G.UiMapPoint =
        { CreateFromCoordinates = function(m, x, y) return { uiMapID = m, position = { x = x, y = y } } end }
    eq(ns.Nav.SetWaypoint(1429, 0.4, 0.6, "x"), "map pin")
    ns.Nav.ClearWaypoint(true)
    eq(point, nil)
    ns.Nav.SetWaypoint(1429, 0.4, 0.6, "x")
    point = { uiMapID = 1429, position = { x = 0.1, y = 0.1 } }
    ns.Nav.ClearWaypoint(true)
    ok(point, "the player's own pin stays")
    _G.C_Map.SetUserWaypoint = function() return false end
    eq(ns.Nav.SetWaypoint(1429, 0.4, 0.6, "x"), "arrow", "the client refused the pin")
    _G.C_Map, _G.UiMapPoint = map, nil
end)

test("a navigation target that belongs to the marked item gets one icon", function()
    local ns = Stub.Boot(ROOT, Env(), {})
    SeedKobold(ns, 50, 10)
    eq(#ns.MapPins.Markers(1429, { itemId = 100 }, 1234), 1)
    eq(#ns.MapPins.Markers(1429, nil, 1234), 1)
end)

test("JSON export encodes arrays, objects and special values correctly", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local J = ns.Export.JsonEncode
    eq(J({ 1, 2, 3 }), "[1,2,3]")
    eq(J({ [1] = "a", [3] = "c" }), '{"1":"a","3":"c"}', "sparse arrays become objects")
    eq(J({ b = 1, a = { x = true } }), '{"a":{"x":true},"b":1}')
    eq(J('say "hi"\n\tbye\\'), '"say \\"hi\\"\\n\\tbye\\\\"')
    eq(J("\1"), '"\\u0001"')
    eq(J(0 / 0), "null")
    eq(J(1.5), "1.5")
    eq(J({ [1234] = { lv = { 5, 7 } }, ["go:1"] = {} }), '{"1234":{"lv":[5,7]},"go:1":{}}')
    SeedKobold(ns, 10, 2)
    local json = ns.Export.Json({ sources = true })
    ok(json:sub(1, 1) == "{" and json:sub(-1) == "}")
    ok(json:find('"sources":{"1234":{', 1, true), json:sub(1, 200))
end)

test("export window: share string and JSON, slash options", function()
    local _, ns = PageEnv()
    _G.SlashCmdList.WORLDCODEX("export json")
    local st = ns.UI.ExportState()
    eq(st.fmt, "json")
    ok(st.text:find('"format":1', 1, true))
    _G.SlashCmdList.WORLDCODEX("export")
    ok(ns.UI.ExportState().text:find("^WCX1:"), "share string by default")
    _G.SlashCmdList.WORLDCODEX("export csv npcs")
    eq(ns.UI.ExportState().fmt, "string", "no CSV or Lua export any more")
    eq(ns.Export.Csv, nil)
    eq(ns.Export.Lua, nil)
end)

test("upload address: export window, /wcx upload and the tutorial", function()
    local _, ns = PageEnv()
    _G.SlashCmdList.WORLDCODEX("export")
    local st = ns.UI.ExportState()
    eq(st.upload, ns.UPLOAD_URL, "copyable address next to the share string")
    ok(st.text:find("^WCX1:%S+$"), "share string stays clean (no appended comment)")
    _G.SlashCmdList.WORLDCODEX("export json")
    eq(ns.UI.ExportState().upload, nil, "only with the share string")
    _G.SlashCmdList.WORLDCODEX("upload")
    st = ns.UI.ExportState()
    eq(st.fmt, "string")
    eq(st.upload, "https://worldcodex.net/upload")
    ns.Tutorial.Open()
    local found
    for _, s in ipairs(ns.Tutorial._State().steps) do
        if s.text:find(ns.UPLOAD_URL, 1, true) then found = s.id end
    end
    eq(found, "share", "a badge names the upload page")
end)

test("export window: confirming the upload quiets the upload reminder", function()
    local _, ns = PageEnv()
    local G = ns.Progress
    local own = G.OwnDrops()
    SeedItems(ns, 120, 1000)
    eq(G.Check().unshared, own + 120)
    ns.UI.ShowExport("string")
    ok(ns.UI.ExportState().confirm, "button next to the share string")
    eq(G.Check().unshared, own + 120, "building the string alone shares nothing")
    SeedItems(ns, 30, 2000) -- recorded after the string was built: not in it
    ok(ns.UI.ConfirmUpload())
    eq(ns.db.kpi.shared, own + 120, "the drops the shown string carried")
    eq(G.Check().unshared, 30)
    ns.UI.ShowExport("json")
    ok(not ns.UI.ExportState().confirm, "only with the share string")
    eq(ns.UI.ConfirmUpload(), false)
end)

-- ---------------------------------------------------------------- share strings: deltas, speed

local ME = "me00000000000001"

-- An installation whose upload with revision `rev` is in the shipped community file.
local function UploadedEnv(rev)
    return Env({
        saved = {
            settings = { useCombatLog = true },
            meta = { uid = ME, rev = rev },
            sources = {
                [1234] = {
                    name = "Kobold",
                    kind = "mob",
                    kills = 30,
                    lb = 30,
                    attempts = 30,
                    loot = { [100] = { d = 3, q = 3 } },
                },
                [5678] = {
                    name = "Murloc",
                    kind = "mob",
                    kills = 10,
                    lb = 10,
                    attempts = 10,
                    loot = { [200] = { d = 1, q = 1 } },
                },
            },
        },
        community = { version = 1, generated = 1, contributors = { [ME] = rev }, sources = {} },
    })
end

local function KillMurloc(env, ns)
    Damage(env, ns, OTHER, "Murloc")
    Die(env, ns, OTHER, "Murloc")
    Loot(env, ns, { { id = 200, name = "Rare Ring", q = 1, src = { { OTHER, 1 } } } })
end

test("once the upload is in the community file, share strings only carry what changed since", function()
    local env = UploadedEnv(40)
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.Store.DeltaBase(), 40)
    local _, info = ns.Report.ExportString()
    eq(info.base, 40)
    eq(info.sources, 0, "nothing new yet")
    KillMurloc(env, ns)
    ns.Prices.Commit(100, { { p = 10, q = 1 } })
    local text
    text, info = ns.Report.ExportString()
    local snap = ns.Store.ValidateSnapshot(ns.Codec.Decode(text))
    eq(snap.v, 2)
    eq(snap.base, 40)
    ok(snap.src[5678] and not snap.src[1234], "only the mob that changed")
    eq(snap.src[5678].n, 11, "whole record with lifetime totals, not just the new kill")
    ok(snap.ah[100], "new price")
    eq(info.sources, 1)
    local full = ns.Codec.Decode((ns.Report.ExportString(true)))
    eq(full.v, 1)
    ok(full.src[1234] and full.src[5678], "everything on request")
    -- a built string seals its revision: a price scanned right after is news for the next string
    ns.Prices.Commit(765, { { p = 5, q = 1 } })
    ok(ns.db.ah[765].rv > info.rev, "new revision after the export")
    _G.WorldCodex_CommunityData.contributors[ME] = info.rev -- the next release has that upload
    snap = ns.Codec.Decode((ns.Report.ExportString()))
    eq(snap.base, info.rev)
    eq(next(snap.src), nil, "the murloc is in the community file now")
    ok(snap.ah[765] and not snap.ah[100], "only the price scanned after that upload")
end)

test("share strings are cached until something changes", function()
    local env = UploadedEnv(40)
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local a = ns.Report.ExportString(true)
    local calls, snapshot = 0, ns.Store.Snapshot
    ns.Store.Snapshot = function(...)
        calls = calls + 1
        return snapshot(...)
    end
    eq(ns.Report.ExportString(true), a, "same string")
    eq(calls, 0, "not built again")
    KillMurloc(env, ns)
    ok(ns.Report.ExportString(true) ~= a, "rebuilt after a kill")
    eq(calls, 1)
    ns.Store.Snapshot = snapshot
end)

test("a delta string is imported on top of the full string it builds on", function()
    local env = UploadedEnv(40)
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local full = ns.Report.ExportString(true)
    KillMurloc(env, ns)
    local delta = ns.Report.ExportString()
    ns.db.meta.uid = "someoneelse00000"
    local okD, why = ns.Report.Import(delta)
    ok(not okD and tostring(why):find("only holds changes", 1, true), tostring(why))
    ok(ns.Report.Import(full))
    ok(ns.Report.Import(delta))
    local peer = ns.db.peers["import:" .. ME]
    eq(peer.src[5678].n, 11, "changed record replaced")
    eq(peer.src[1234].n, 30, "the rest kept")
    eq(peer.rev, ns.Codec.Decode(delta).rev)
end)

-- Days of a decoded day string, and the oldest one.
local function DayCount(ns, hd)
    local n, oldest = 0, nil
    for day in pairs(ns.Prices.DecodeDays(hd)) do
        n = n + 1
        oldest = math.min(oldest or day, day)
    end
    return n, oldest
end

test("share strings carry the daily price history, a delta only what its base does not have", function()
    local env = UploadedEnv(40)
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local P = ns.Prices
    local today = P.Day()
    for back = 20, 0, -1 do
        P.Commit(100, { { p = 10 + back, q = 1 } }, (today - back) * 86400 + 3600)
    end
    eq(P.DaysSince(ns.db.ah[100], today - 1), string.format("%d:11,11,11,11,1,1;%d:10,10,10,10,1,1", today - 1, today))
    eq(P.DaysSince(ns.db.ah[100], today + 1), nil)
    local full = ns.Codec.Decode((ns.Report.ExportString(true)))
    local n, oldest = DayCount(ns, full.ahd[100])
    eq(n, 14, "the last 14 days")
    eq(oldest, today - 13)
    eq(ns.Store.ValidateSnapshot(full).ahd, nil, "imports keep no history")
    -- the base was published two days ago: a delta carries the days from then on
    ns.db.meta.sealedAt[40] = (today - 2) * 86400 + 100
    P.Commit(100, { { p = 50, q = 1 } })
    local delta = ns.Codec.Decode((ns.Report.ExportString()))
    eq(delta.base, 40)
    n, oldest = DayCount(ns, delta.ahd[100])
    eq(n, 3)
    eq(oldest, today - 2)
    eq(ns.Codec.Decode((ns.Report.ExportString())).ahd[100], delta.ahd[100], "cached")
    -- guild sync carries no history
    eq(ns.Store.Snapshot({ ah = true }).ahd, nil)
end)

test("the own upload is subtracted with the counts it had, not with what was collected since", function()
    local env = UploadedEnv(40)
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    KillMurloc(env, ns)
    local _, info = ns.Report.ExportString() -- uploaded: murloc 11 corpses, 2 rings
    local murloc = ns.db.sources[5678]
    local function LootMurloc() -- another corpse with a ring (the writers the collector uses)
        ns.Store.CountKill(5678, murloc)
        ns.Store.CountLootBase(5678, murloc)
        ns.Store.AddDrop(5678, murloc, 200, 1, "Rare Ring")
    end
    LootMurloc() -- played on: 12 corpses, 3 rings
    local fresh = ns.Store.EnsureSource(9999, "Young Wolf", "mob")
    ns.Store.CountLootBase(9999, fresh)
    eq(ns.db.sources[5678].lb, 12)
    -- the next release has the upload with that revision plus 20 corpses and 1 ring of other players
    _G.WorldCodex_CommunityData = {
        version = 1,
        generated = 2,
        contributors = { [ME] = info.rev },
        sources = {
            [5678] = { nm = "Murloc", k = "mob", n = 31, l = { [200] = { 3, 3 } } },
            [9999] = { nm = "Young Wolf", k = "mob", n = 5, l = {} },
        },
    }
    ns.Store.UpdateBaseline()
    eq(ns.db.baseline.src[5678].n, 11, "the counts of the uploaded revision")
    eq(ns.db.baseline.src[9999], nil, "a source recorded after the upload was not in it")
    local parts = ns.Store.Parts(5678, 200)
    eq(parts[1].layer, "me")
    eq(parts[1].n, 12)
    eq(parts[2].layer, "community")
    eq(parts[2].n, 20, "other players' corpses")
    eq(parts[2].d, 1, "and their ring")
    eq(ns.Store.Parts(9999, 200)[2].n, 5)
    -- the next file: versions older than its revision are no longer needed
    LootMurloc()
    local _, info2 = ns.Report.ExportString()
    _G.WorldCodex_CommunityData = {
        version = 1,
        generated = 3,
        contributors = { [ME] = info2.rev },
        sources = { [5678] = { nm = "Murloc", k = "mob", n = 33, l = { [200] = { 4, 4 } } } },
    }
    ns.Store.UpdateBaseline()
    eq(ns.db.baseline.src[5678].n, 13)
    for seal in pairs(ns.db.sources[5678].ver or {}) do
        ok(seal >= info2.rev, "old version dropped: " .. seal)
    end
end)

test("auction prices: own scan first, then guild, then the community median of every realm and faction", function()
    local env = Env()
    env.community = {
        version = 1,
        generated = 1,
        contributors = {},
        sources = {},
        prices = { ["*"] = { [100] = { t = 1000, md = 70, n = 5 } } },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local g = ns.Prices.Get(100)
    eq(g.origin, "community")
    eq(g.median, 70)
    eq(g.days, 5)
    ok(ns.Prices.Ids()[100], "listed")
    ns.db.peers.Bob = { uid = "bob0000000000000", src = {}, ah = { [100] = { t = 500, md = 60 } } }
    g = ns.Prices.Get(100)
    eq(g.origin, "guild", "an older guild scan beats the community median")
    eq(g.median, 60)
    ns.Prices.Commit(100, { { p = 50, q = 1 } }, 100)
    g = ns.Prices.Get(100)
    eq(g.origin, "me", "the own scan wins, however old")
    eq(g.median, 50)
    -- files before the pooled prices: the player's market
    ns.db.peers.Bob, ns.db.ah[100] = nil, nil
    ns.db.meta.faction = "Horde"
    _G.WorldCodex_CommunityData.prices = { ["TestRealm|Horde"] = { [100] = { t = 1, md = 80, n = 2 } } }
    eq(ns.Prices.Get(100).median, 80)
    ns.db.settings.useCommunity = false
    eq(ns.Prices.Get(100), nil, "community data switched off")
end)

test("community data switched off: no community names, own stack sizes stay whole", function()
    local env = Env()
    env.saved = {
        version = 3,
        meta = { uid = "me00000000000000", rev = 1 },
        sources = {
            [1234] = {
                name = "Kobold",
                kind = "mob",
                kills = 2,
                lb = 2,
                loot = { [100] = { d = 2, q = 3, h = { [1] = 1, [2] = 1 } } },
            },
        },
    }
    env.community = {
        version = 1,
        generated = 42,
        contributors = { me00000000000000 = 1 },
        sources = {
            [1234] = { nm = "Kobold", k = "mob", n = 2, l = { [100] = { 2, 3, { [1] = 1, [2] = 1 } } } },
            [5555] = { nm = "Gnoll", k = "mob", n = 9, l = {} },
        },
        names = { enUS = { [5555] = "Gnoll Brute", [6740] = "Innkeeper", ["vendor:777"] = "Farley" } },
        vendors = { [777] = { nm = "Farley", i = { [765] = { p = 40, st = 1, c = 1 } } } },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local _, total = ns.Store.QtyHist(1234, 100)
    eq(total, 2, "own upload counted once")
    eq((ns.Store.SourceMeta(5555)), "Gnoll Brute")
    eq(ns.Npcs.Name(6740), "Innkeeper")
    eq(ns.Vendors.Name(777), "Farley")
    ns.db.settings.useCommunity = false
    ns.Fire("SETTINGS_CHANGED", "useCommunity")
    local hist
    hist, total = ns.Store.QtyHist(1234, 100)
    eq(total, 2, "the own histogram is not reduced by the upload")
    eq(hist[2], 1)
    ok(ns.Store.SourceMeta(5555) ~= "Gnoll Brute" and ns.Store.SourceMeta(5555) ~= "Gnoll", "no community name")
    ok(ns.Npcs.Name(6740) ~= "Innkeeper")
    eq(ns.Vendors.Name(777), "NPC 777")
end)

test("an imported snapshot drops record languages equal to its own in every section", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local clean = ns.Store.ValidateSnapshot({
        v = 1,
        uid = "x",
        rev = 1,
        t = 1,
        lc = "deDE",
        src = { [1] = { nm = "A", lc = "deDE", n = 1 } },
        vd = { [777] = { nm = "B", lc = "deDE", i = { [1] = { p = 1 } } } },
        np = { [6740] = { nm = "C", lc = "enUS" } },
        tr = { [914] = { nm = "D", lc = "deDE", s = { ["n:X"] = { nm = "X", lc = "deDE" } } } },
    })
    eq(clean.src[1].lc, nil)
    eq(clean.vd[777].lc, nil)
    eq(clean.np[6740].lc, "enUS", "another language stays")
    eq(clean.tr[914].lc, nil)
    eq(clean.tr[914].s["n:X"].lc, nil)
end)

test("revisiting a merchant or an NPC without news does not mark them as changed", function()
    local env = NpcEnv()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    MerchantUI(env, { { id = 100, p = 5, st = 1 } })
    ns.Dispatch("MERCHANT_SHOW")
    Advance(ns, 1)
    local gen = ns.Store.gen
    ns.Dispatch("MERCHANT_UPDATE")
    Advance(ns, 1)
    eq(ns.Store.gen, gen, "same list in the same visit")
    MerchantUI(env, { { id = 100, p = 6, st = 1 } })
    ns.Dispatch("MERCHANT_UPDATE")
    Advance(ns, 1)
    ok(ns.Store.gen > gen, "price changed")
    ns.Dispatch("MERCHANT_CLOSED")
    ClearMerchantUI()
    env.units.npc = { guid = INNKEEPER, name = "Innkeeper Allison", level = 30 }
    ns.Dispatch("GOSSIP_SHOW")
    gen = ns.Store.gen
    ns.Dispatch("GOSSIP_SHOW")
    eq(ns.Store.gen, gen, "same NPC, same spot, same role")
    ns.Dispatch("MERCHANT_SHOW")
    ok(ns.Store.gen > gen, "new role")
end)

-- Raw DEFLATE made of stored blocks: valid for every inflater (zlib -15, LibDeflate).
local function StoredDeflate(s)
    local out, i, n = {}, 1, #s
    repeat
        local chunk = s:sub(i, i + 65534)
        i = i + #chunk
        local len = #chunk
        out[#out + 1] = string.char(
            i > n and 1 or 0,
            len % 256,
            math.floor(len / 256),
            255 - len % 256,
            255 - math.floor(len / 256)
        ) .. chunk
    until i > n
    return table.concat(out)
end

local function StoredInflate(b)
    local out, i = {}, 1
    while b:byte(i) do
        local final = b:byte(i) % 2 == 1
        local len = b:byte(i + 1) + b:byte(i + 2) * 256
        out[#out + 1] = b:sub(i + 5, i + 4 + len)
        i = i + 5 + len
        if final then return table.concat(out) end
    end
    return nil
end

local function FakeEncodingUtil(ns, wrap)
    local calls = { compress = 0, base64 = 0 }
    _G.Enum = _G.Enum or {}
    _G.Enum.CompressionMethod = { Deflate = 0 }
    _G.C_EncodingUtil = {
        CompressString = function(s)
            calls.compress = calls.compress + 1
            return wrap and ("\120\156" .. StoredDeflate(s) .. "adlr") or StoredDeflate(s)
        end,
        DecompressString = function(b) return StoredInflate(wrap and b:sub(3, -5) or b) end,
        EncodeBase64 = function(s)
            calls.base64 = calls.base64 + 1
            return ns.Codec.Base64Encode(s)
        end,
        DecodeBase64 = function(s) return ns.Codec.Base64Decode(s) end,
    }
    return calls
end

test("share strings use the client's native DEFLATE and base64 when they fit", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    SeedKobold(ns, 30, 3)
    local calls = FakeEncodingUtil(ns, false)
    local str = ns.Report.ExportString()
    eq(str:sub(1, 7), "WCX1:Z:", "compressed without LibDeflate")
    ok(calls.compress >= 2 and calls.base64 >= 2, "self-check, then the string")
    eq(ns.Codec.Decode(str).src[1234].n, 30)
    _G.C_EncodingUtil = nil
end)

test("a native compressor that is not raw DEFLATE (zlib header) is not used", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    SeedKobold(ns, 30, 3)
    FakeEncodingUtil(ns, true)
    local str = ns.Report.ExportString()
    eq(str:sub(1, 7), "WCX1:R:", "falls back: uncompressed without LibDeflate")
    eq(ns.Codec.Decode(str).src[1234].n, 30)
    _G.C_EncodingUtil = nil
end)

test("the share string is built over several frames while the game goes on", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    for i = 1, 400 do
        local rec = ns.Store.EnsureSource(10000 + i, "Mob " .. i, "mob")
        rec.kills, rec.lb, rec.attempts = 5, 5, 5
        rec.loot[100] = { d = 1, q = 1 }
    end
    local clock = 0
    _G.debugprofilestop = function()
        clock = clock + 4
        return clock
    end
    local got, info
    ns.Report.ExportStringAsync(true, function(text, i)
        got, info = text, i
    end)
    eq(got, nil, "not finished in the first frame")
    ns.Store.EnsureSource(99999, "Late", "mob") -- new sources while the job waits for a frame
    local frames = 0
    while not got and frames < 200 do
        frames = frames + 1
        ns.Tick(0.016)
    end
    ok(got, "finished")
    ok(frames > 1, "spread over frames: " .. frames)
    eq(info.sources, 400)
    local n = 0
    for _ in pairs(ns.Codec.Decode(got).src) do
        n = n + 1
    end
    eq(n, 400)
end)

test("export window: only new data when the upload is in the community file", function()
    local env = UploadedEnv(40)
    local ns = Stub.Boot(ROOT, env)
    KillMurloc(env, ns)
    _G.SlashCmdList.WORLDCODEX("export")
    local st = ns.UI.ExportState()
    ok(st.onlyNew, "option shown and on")
    ok(st.hint:find("1 sources", 1, true), st.hint)
    eq(ns.Codec.Decode(st.text:match("^(%S+)")).v, 2)
end)

test("share string carries items, prices and realm; prices from another realm are not imported", function()
    local env = Env()
    env.items[300] = { name = "Defias Boots", sell = 200 }
    _G.UnitFactionGroup = function() return "Alliance" end
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Dispatch("PLAYER_LOGIN")
    SeedEverything(ns)
    local snap = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Report.ExportString()))
    eq(snap.it[100].n, "Linen Cloth")
    eq(snap.it[100].v, 13)
    eq(snap.ah[100].md, 11)
    eq(snap.rl, "TestRealm")
    eq(snap.fc, "Alliance")
    ns.db.meta.uid = "someoneelse00000"
    ok(ns.Store.ImportPeer("p1", snap))
    ok(ns.db.peers.p1.ah[100], "same realm and faction: prices kept")
    snap.rl = "OtherRealm"
    ok(ns.Store.ImportPeer("p2", snap))
    eq(next(ns.db.peers.p2.ah), nil, "other realm: prices dropped")
    snap.rl, snap.fc = "TestRealm", "Horde"
    ok(ns.Store.ImportPeer("p3", snap))
    eq(next(ns.db.peers.p3.ah), nil, "other faction: prices dropped")
end)

-- ---------------------------------------------------------------- repositioning (farming optional)

local function FakeAddOns(list)
    _G.C_AddOns = {
        GetNumAddOns = function() return #list end,
        GetAddOnInfo = function(i) return list[i].name, list[i].title end,
        IsAddOnLoaded = function(name)
            for _, a in ipairs(list) do
                if a.name == name then return a.loaded end
            end
            return false
        end,
    }
end

local BLACKTHORNES = {
    { name = "BlackthornesTradeskills", title = "Blackthornes Tradeskills", loaded = true },
    { name = "BlackthornesFarmer", title = "Blackthornes Farmer", loaded = true },
}

test("farming defaults off when Blackthornes Farmer is loaded and says so once", function()
    local ns = Stub.Boot(ROOT, Env())
    FakeAddOns(BLACKTHORNES)
    ns.Dispatch("PLAYER_LOGIN")
    eq(ns.db.settings.farming, false)
    ok(not ns.FarmingOn())
    local notes = 0
    for _, line in ipairs(Stub.chat) do
        if line:find("Blackthornes Farmer", 1, true) then notes = notes + 1 end
    end
    eq(notes, 1)
    ns.Dispatch("PLAYER_LOGIN")
    local again = 0
    for _, line in ipairs(Stub.chat) do
        if line:find("Blackthornes Farmer", 1, true) then again = again + 1 end
    end
    eq(again, 1, "note shown only once")
end)

test("farming stays on without a farming addon and follows it while not chosen", function()
    local ns = Stub.Boot(ROOT, Env())
    FakeAddOns({ { name = "BlackthornesTradeskills", title = "Blackthornes Tradeskills", loaded = true } })
    ns.Dispatch("PLAYER_LOGIN")
    eq(ns.db.settings.farming, true, "tradeskills alone does not count")
    FakeAddOns(BLACKTHORNES)
    ns.Dispatch("PLAYER_LOGIN")
    eq(ns.db.settings.farming, false, "installed later: switched off while the player never chose")
end)

test("an explicit farming choice survives login", function()
    local env = Env()
    env.saved.settings.farming = true
    env.saved.settings.farmingAuto = false
    local ns = Stub.Boot(ROOT, env)
    FakeAddOns(BLACKTHORNES)
    ns.Dispatch("PLAYER_LOGIN")
    eq(ns.db.settings.farming, true)
end)

test("farming off hides tracker, best farm and farming tab but keeps pace data", function()
    local env = Env()
    env.saved.settings.farming = false
    env.saved.settings.farmingAuto = false
    local ns = Stub.Boot(ROOT, env)
    local rec = SeedKobold(ns, 40, 8)
    ns.Farm.SetGoal(100, 10)
    ns.Tracker.Update()
    ok(not (_G.WorldCodexTrackerFrame and _G.WorldCodexTrackerFrame:IsShown()), "tracker hidden")
    local lines = {}
    _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = text end
    _G.GameTooltip.AddDoubleLine = function(_, a, b) lines[#lines + 1] = tostring(a) .. " | " .. tostring(b) end
    _G.GameTooltip.GetItem = function() return "Linen Cloth", "|cffffffff|Hitem:100::::|h[Linen Cloth]|h|r" end
    for _, fn in ipairs(_G.GameTooltip.__hooks.OnTooltipSetItem or {}) do
        fn(_G.GameTooltip)
    end
    local text = table.concat(lines, "\n")
    ok(text:find("Kobold"), "sources listed: " .. text)
    ok(not text:find("Best farm"), "no best farm line")
    ok(not text:find("Goal"), "no goal line")
    ns.Browser.Toggle("farming")
    eq(ns.Browser._State().tab, "items", "farming tab not reachable")
    Stub.T.now = Stub.T.now + 10
    ns.Store.CountKill(1234, rec)
    Stub.T.now = Stub.T.now + 10
    ns.Store.CountKill(1234, rec)
    ok((rec.pk or 0) >= 1, "pace still recorded")
end)

test("farming page: session facts on the left page, recent sessions as a table on the right", function()
    local env = Env()
    env.saved.settings.farming = true
    env.saved.settings.farmingAuto = false
    local ns = Stub.Boot(ROOT, env)
    SeedKobold(ns, 40, 8)
    local now = ns.time()
    ns.db.farm.cur = {
        start = now - 1800,
        last = now - 10,
        kills = 30,
        attempts = 30,
        drops = 12,
        value = 5000,
        vendor = 0,
        money = 2500,
        items = { [100] = 12 },
    }
    ns.db.farm.hist = {
        {
            start = now - 90000,
            last = now - 86400,
            kills = 80,
            attempts = 80,
            drops = 70,
            value = 3000,
            money = 600,
            items = {},
        },
    }
    ns.Farm.SetGoal(100, 40)
    local facts = ns.Farm.Facts()
    local titles = {}
    for i, sec in ipairs(facts.sections) do
        titles[i] = sec.title
    end
    eq(table.concat(titles, ","), "Current session,Most valuable loot,Goals")
    local session = facts.sections[1].rows
    eq(session[2].label, "Duration")
    eq(session[2].value, ns.Duration(29.8333))
    ok(session[3].value:find("^30"), "kills with the pace: " .. session[3].value)
    eq(facts.sections[2].rows[1].itemId, 100, "loot entries open the item page")
    eq(facts.sections[3].rows[1].itemId, 100, "goal entry")
    eq(facts.sections[3].rows[1].value, "0/40")

    ns.Browser.Toggle("farming")
    local st = ns.Page._State()
    eq(st.id, "farming")
    eq(st.panel, "farmHistory", "recent sessions on the right page")
end)

-- ---------------------------------------------------------------- 1.4.0: the game and you

-- Sets globals for the duration of `fn` (the client's functions a test needs).
test("auction prices are kept apart per realm and ruleset", function()
    local hardcore = false
    WithGlobals({
        C_GameRules = { IsHardcoreActive = function() return hardcore end },
        UnitFactionGroup = function() return "Horde" end,
    }, function()
        local env = Env()
        env.community = {
            version = 1,
            generated = 42,
            contributors = {},
            sources = {},
            prices = { ["*"] = { [765] = { t = 1, n = 3, md = 10 } }, hc = { [765] = { t = 1, n = 3, md = 99 } } },
        }
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        ns.Dispatch("PLAYER_LOGIN")
        local normal = ns.Store.Market()
        ok(not normal:find("Hardcore"), normal)
        ns.db.ah[100] = { last = { t = ns.time(), mi = 7, md = 7, mn = 7, mx = 7, q = 1, c = 1 } }
        ns.db.meta.lastFullScan = 123
        eq(ns.Store.CommunityPrice(765).md, 10)
        hardcore = true
        ns.Dispatch("PLAYER_ENTERING_WORLD")
        ok(ns.Store.Market():find("%-Hardcore|"), ns.Store.Market())
        eq(ns.db.ah[100], nil, "the normal market's price is not shown on a Hardcore character")
        eq(ns.db.meta.lastFullScan or 0, 0, "that market was never scanned")
        eq(ns.Store.CommunityPrice(765).md, 99)
        ns.db.ah[100] = { last = { t = ns.time(), mi = 900, md = 900, mn = 900, mx = 900, q = 1, c = 1 } }
        hardcore = false
        ns.Dispatch("PLAYER_ENTERING_WORLD")
        eq(ns.db.ah[100].last.md, 7, "and comes back with the normal character")
        eq(ns.db.meta.lastFullScan, 123)
    end)
end)

-- UploadedEnv (upload with revision 40) on a normal character whose market is known; fn(ns, SetHardcore).
local function WithMarkets(fn)
    local hardcore = false
    WithGlobals({
        C_GameRules = { IsHardcoreActive = function() return hardcore end },
        UnitFactionGroup = function() return "Horde" end,
    }, function()
        local ns = Stub.Boot(ROOT, UploadedEnv(40), { filter = CORE_ONLY })
        ns.Dispatch("PLAYER_LOGIN")
        fn(ns, function(on)
            hardcore = on
            ns.Dispatch("PLAYER_ENTERING_WORLD")
        end)
    end)
end

-- The next community file holds this installation's upload with revision rev.
local function Released(ns, rev)
    _G.WorldCodex_CommunityData = { version = 1, generated = rev, contributors = { [ME] = rev }, sources = {} }
    eq(ns.Store.DeltaBase(), rev)
end

test("a delta after a market switch carries every price of the market", function()
    WithMarkets(function(ns, SetHardcore)
        local P = ns.Prices
        local today = P.Day()
        eq(ns.db.meta.marketRev, nil, "the first market is no switch")
        for back = 20, 0, -1 do
            P.Commit(100, { { p = 10 + back, q = 1 } }, (today - back) * 86400)
        end
        P.Commit(300, { { p = 5, q = 1 } }, (today - 40) * 86400)
        SetHardcore(true)
        P.Commit(100, { { p = 900, q = 1 } })
        local text, info = ns.Report.ExportString()
        local snap = ns.Codec.Decode(text)
        eq(snap.rl, "TestRealm-Hardcore")
        eq(snap.ah[100].md, 900)
        Released(ns, info.rev)
        SetHardcore(false)
        text, info = ns.Report.ExportString()
        snap = ns.Codec.Decode(text)
        eq(snap.v, 2)
        ok(snap.rev > snap.base, "a switch alone gives a new revision")
        eq(snap.rl, "TestRealm")
        eq(snap.ah[100].md, 10, "a price from before the base")
        eq(snap.ah[300], nil, "older than 30 days")
        local n, oldest = DayCount(ns, snap.ahd[100])
        eq(n, 14, "all shared days, not only those since the base")
        eq(oldest, today - 13)
        eq(info.sources, 0, "other sections hold only changes")
        -- that upload is the new base, at the very revision the switch opened: only changes again
        eq(info.rev, ns.db.meta.marketRev)
        Released(ns, info.rev)
        P.Commit(200, { { p = 3, q = 1 } })
        snap = ns.Codec.Decode((ns.Report.ExportString()))
        eq(snap.ah[100], nil, "already sent")
        eq(snap.ah[200].md, 3)
    end)
end)

test("a delta without a market switch carries only changed prices", function()
    WithMarkets(function(ns)
        ns.Prices.Commit(100, { { p = 10, q = 1 } })
        local _, info = ns.Report.ExportString()
        Released(ns, info.rev)
        ns.Dispatch("PLAYER_ENTERING_WORLD") -- the same market again
        eq(ns.db.meta.marketRev, nil)
        eq(ns.db.meta.rev, info.rev, "no new revision")
        ns.Prices.Commit(200, { { p = 3, q = 1 } })
        local snap = ns.Codec.Decode((ns.Report.ExportString()))
        eq(snap.ah[100], nil)
        eq(snap.ah[200].md, 3)
    end)
end)

test("Self-Found: no auction prices or auction tab, the ways to an item instead", function()
    local env, ns = PageEnv()
    ns.db.ah[100] = { last = { t = ns.time(), mi = 7, md = 7, mn = 7, mx = 7, q = 1, c = 1 } }
    ns.db.vendors[77] = { nm = "Trader", i = { [100] = { p = 50, st = 1 } } }
    ns.Fire("DATA_CHANGED")
    ok(ns.Prices.Get(100), "a normal character sees the price")
    ns.db.settings.selfFound = "on"
    ns.Fire("SETTINGS_CHANGED", "selfFound")
    ok(ns.SelfFound())
    eq(ns.Prices.Get(100), nil)
    eq(ns.Prices.Vendor(100), env.items[100].sell, "vendor prices stay")
    ok(ns.db.ah[100], "nothing recorded is thrown away")
    ok(ns.Page.Show({ type = "item", id = 100 }))
    eq(ns.Report.ItemFacts(100).sections[1].title, "Get it yourself")
    local ways = ns.Ways.For(100)
    eq(ways[1].kind, "vendor", "the easiest first")
    eq(ways[1].name, "Trader")
    ok(#ways > 2)
    ok(not ns.Progress.Visible({ auction = true }), "no auction achievements")
    eq(next(ns.errors or {}), nil, "no errors while rendering")
    ns.db.settings.selfFound = "off"
    ok(ns.Prices.Get(100), "off for every character")
end)

-- ---------------------------------------------------------------- auction house data of other addons

local SCAN_DAY_0 = 1577836800 -- Auctionator's day 0 (2020-01-01, here in UTC)

-- Auctionator as its version 361 builds it: entries = { ["<item id>"] = database entry }.
local function FakeAuctionator(entries, config)
    local fake = { config = config or {} }
    fake.Constants = { SCAN_DAY_0 = SCAN_DAY_0 }
    fake.Database = { db = entries }
    fake.SavedState = {}
    fake.Config = {
        Options = { AUCTION_TOOLTIPS = "auction_tooltips", REPLICATE_SCAN = "replicate_scan_3" },
        Get = function(name) return fake.config[name] end,
    }
    fake.API = {
        v1 = {
            GetAuctionPriceByItemID = function(caller, id)
                assert(type(caller) == "string" and type(id) == "number")
                local e = entries[tostring(id)]
                return e and e.m
            end,
            RegisterForDBUpdate = function(_, fn) fake.updated = fn end,
        },
    }
    return fake
end

local function AuctionatorDay(back) return math.floor((Stub.T.epoch + Stub.T.now - SCAN_DAY_0) / 86400) - (back or 0) end

test("Auctionator: its prices and history come first, WorldCodex's own fill the gaps", function()
    local today, before = tostring(AuctionatorDay()), tostring(AuctionatorDay(1))
    local entries = {
        ["100"] = { m = 120, h = { [today] = 140, [before] = 100 }, l = { [today] = 120 }, a = { [today] = 30 } },
        ["300"] = { m = 9, h = {}, l = {}, a = {} }, -- last seen longer ago than its history
        ["gr:200:1"] = { m = 5, h = { [today] = 5 }, l = {} },
        version = 2,
    }
    WithGlobals({ Auctionator = FakeAuctionator(entries) }, function()
        local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
        ns.Prices.Commit(100, { { p = 999, q = 1 } })
        ns.Prices.Commit(200, { { p = 50, q = 1 } })
        local p = ns.Prices.Get(100)
        eq(p.origin, "addon")
        eq(p.addon, "Auctionator")
        eq(p.min, 120)
        eq(p.qty, 30)
        eq(p.days, 2)
        eq(p.market, 120, "its one price, no trend worked out")
        ok(p.single and not p.avg and not p.max and not p.min14, "nothing it does not know")
        ok(p.age >= 0 and p.age < 86400, "seen today")
        local hist, addon = ns.Prices.History(100)
        eq(addon, "Auctionator")
        eq(#hist, 2)
        eq(hist[2].day, ns.Prices.Day(), "its day numbers are converted")
        eq(hist[2].d.md, 120, "the newest day ends with the price shown")
        eq(hist[1].d.md, 100)
        eq(ns.Prices.Get(200).origin, "me", "an item it does not know")
        eq(ns.Prices.Get(300), nil, "a price without a date is too old")
        ok(ns.Prices.Ids()[100] and ns.Prices.Ids()[200], "listed")
        ok(ns.Report.PriceLine(100):find("Auctionator", 1, true), ns.Report.PriceLine(100))
        eq(ns.db.ah[100].last.mi, 999, "own data is not touched")
        eq(ns.Store.Snapshot({ ah = true }).ah[100].mi, 999, "only own prices are shared")
        ns.db.settings.priceAddon = "own"
        ns.Fire("SETTINGS_CHANGED", "priceAddon")
        eq(ns.Prices.Get(100).min, 999)
        eq(select(2, ns.Prices.History(100)), nil)
    end)
end)

test("Auctionator's fast scan: WorldCodex runs its own full scan once that is over", function()
    WithGlobals({ Auctionator = FakeAuctionator({}) }, function()
        local fake = FakeAH({}, { replicate = { { 100, 2, 100 } } })
        local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
        ns.Dispatch("PLAYER_LOGIN")
        eq(ns.PriceAddons.Scanner(), "Auctionator")
        eq(ns.PriceAddons.FullScanner(), nil)
        OpenAH(ns, nil)
        for _ = 1, 10 do
            ns.Dispatch("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", {})
            Advance(ns, 1)
        end
        eq(fake.replicated, 0, "Auctionator is still going through the pages")
        for _ = 1, 6 do
            Advance(ns, 1)
        end
        eq(fake.replicated, 1)
        ns.Dispatch("REPLICATE_ITEM_LIST_UPDATE")
        for _ = 1, 4 do
            Advance(ns, 1)
        end
        eq(ns.db.ah[100].last.mi, 50, "saved")
        eq(#fake.sent, 0, "no searches for single items")
        ns.Dispatch("AUCTION_HOUSE_CLOSED")
        ns.Dispatch("AUCTION_HOUSE_SHOW")
        for _ = 1, 12 do
            Advance(ns, 1)
        end
        eq(fake.replicated, 1, "scanned less than an hour ago")
    end)
end)

test("Auctionator fetching the full list: WorldCodex does not scan; new prices are taken over", function()
    local fakeAuctionator = FakeAuctionator({}, { replicate_scan_3 = true })
    WithGlobals({ Auctionator = fakeAuctionator }, function()
        local fake = FakeAH({ [200] = { rows = Rows(2, 90), batches = { 2 } } })
        local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
        ns.Dispatch("PLAYER_LOGIN")
        ns.Store.ItemSources(100)[1234] = true
        OpenAH(ns, nil)
        eq(ns.AH.Queue(100), false)
        eq(ns.AH.QueueStale(true), 0)
        eq(ns.AH.SearchNow(100), false)
        eq(ns.AH.FullScan(), false)
        Advance(ns, 5)
        eq(fake.replicated, 0, "no full scan")
        eq(#fake.sent, 0, "no searches")
        fake.shown[200] = 1
        ns.Dispatch("COMMODITY_SEARCH_RESULTS_UPDATED", 200)
        eq(ns.AH.stats.passive, 1, "the player's own searches are still recorded")
        eq(ns.Prices.Get(100), nil)
        fakeAuctionator.Database.db["100"] = { m = 7, h = { [tostring(AuctionatorDay())] = 7 }, l = {} }
        fakeAuctionator.updated()
        Advance(ns, 5)
        eq(ns.Prices.Get(100).min, 7)
        ns.db.settings.priceAddon = "own"
        ns.Fire("SETTINGS_CHANGED", "priceAddon")
        eq(ns.AH.FullScan(), true, "chosen in the options")
        eq(fake.replicated, 1)
    end)
end)

test("clicks and tooltips are measured with what they were about", function()
    local _, ns = PageEnv()
    local realClock, clock = os.clock, 0
    os.clock = function() return clock / 1000 end -- the stub's debugprofilestop reads it
    local okRun, err = pcall(function()
        ns.Profile("page", function() clock = clock + 80 end, { type = "list", id = "zones" }, "outside")
        near(ns.perf.page.max, 80, 0.001)
        eq(ns.perf.page.worst, "list zones outside")
        eq(#ns.slow.calls, 1, "the watchdog knows it")
        ns.Profile("page", function()
            ns.Profile("tooltip", function() clock = clock + 60 end, 100)
        end)
        eq(ns.perf.tooltip.worst, "100")
        eq(#ns.slow.calls, 2, "a measured call inside another one counts once")
    end)
    os.clock = realClock
    if not okRun then error(err, 0) end
end)

test("clicks and tooltips never build an index: they take the old one, and the page is drawn again", function()
    local _, ns = PageEnv()
    ns.db.vendors[777] = { nm = "Trader", i = { [100] = { p = 5, st = 1 } } }
    ns.Fire("DATA_CHANGED", "test")
    local function Tabs() return table.concat(ns.Page._State().tabs, ",") end
    local uses = ns.Impatient(ns.Uses.For, 100)
    ns.Page.Show({ type = "item", id = 100 })
    ok(not Tabs():find("vendors", 1, true), "not known yet: " .. Tabs())
    Advance(ns, 4)
    ok(Tabs():find("vendors", 1, true), "drawn again: " .. Tabs())
    ok(ns.Impatient(ns.Uses.For, 100) ~= uses, "an answer from old indexes is not kept")
    eq(ns.Uses.For(100), ns.Uses.For(100), "one from new indexes is")
    ns.db.vendors[778] = { nm = "Smith", i = { [200] = { p = 5, st = 1 } } }
    ns.Fire("DATA_CHANGED", "test")
    ok(ns.Impatient(ns.Vendors.ForItem, 100)[777], "the old index is still used")
    ok(ns.Vendors.ForItem(200)[778], "others get a new one at once")
end)

test("the bag list is built by a job, the rows shown last stay meanwhile", function()
    local bag, realClock, clock = { 100, 200 }, os.clock, 0
    WithGlobals({
        C_Container = {
            GetContainerNumSlots = function(b) return b == 0 and 3 or 0 end,
            GetContainerItemID = function(_, slot) return bag[slot] end,
        },
    }, function()
        local _, ns = PageEnv()
        local get = ns.Nav.Best
        ns.Nav.Best = function(...)
            clock = clock + 100 -- slow items: each takes more than a frame's budget
            ns.Yield(64)
            return get(...)
        end
        os.clock = function() return clock / 1000 end
        local okRun, err = pcall(function()
            ns.Page.Show({ type = "list", id = "items", tab = "bags" })
            eq(#ns.Browser._State().data, 0, "still loading")
            Advance(ns, 1)
            eq(#ns.Browser._State().data, 2)
            bag[3] = 765
            ns.Dispatch("BAG_UPDATE_DELAYED")
            ns.Page.Refresh()
            eq(#ns.Browser._State().data, 2, "the old rows stay")
            Advance(ns, 1)
            eq(#ns.Browser._State().data, 3)
        end)
        os.clock = realClock
        if not okRun then error(err, 0) end
    end)
end)

test("background jobs share one budget per frame and take turns", function()
    local _, ns = PageEnv()
    local realClock, clock = os.clock, 0
    os.clock = function() return clock / 1000 end
    local okRun, err = pcall(function()
        local steps = { a = 0, b = 0 }
        for _, name in ipairs({ "a", "b" }) do
            ns.RunJob(name, function()
                for _ = 1, 20 do
                    clock, steps[name] = clock + 1, steps[name] + 1
                    ns.Yield(64)
                end
            end)
        end
        eq(steps.a + steps.b, 8, "both started in one frame: 8 ms together")
        for _ = 1, 5 do
            local before = clock
            ns.Tick(0.016)
            ok(clock - before <= 8, "slice " .. clock - before)
        end
        eq(steps.a, 20)
        eq(steps.b, 20)
    end)
    os.clock = realClock
    if not okRun then error(err, 0) end
end)

test("recipes are read ahead after login, not by the first tooltip", function()
    local reads = 0
    local _, ns = PageEnv()
    WithGlobals({
        C_TradeSkillUI = {
            GetRecipeInfo = function()
                reads = reads + 1
                return { learned = true }
            end,
        },
    }, function()
        ns.db.recipes[100] = { pf = "tailoring", sid = 900, r = { [200] = 1 } }
        ns.Fire("DATA_CHANGED")
        ns.Dispatch("PLAYER_LOGIN")
        Advance(ns, 5)
        eq(reads, 1, "read by the job")
        ok(ns.Crafting.Learned(100))
        eq(reads, 1, "the tooltip asks nothing")
    end)
end)

test("full scan of another addon: its rows are saved like an own scan's, once", function()
    local fakeAuctionator = FakeAuctionator({}, { replicate_scan_3 = true })
    WithGlobals({ Auctionator = fakeAuctionator }, function()
        local rows = {}
        local fake = FakeAH({}, { replicate = rows })
        local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
        ns.Dispatch("PLAYER_LOGIN")
        local function Update()
            ns.Dispatch("REPLICATE_ITEM_LIST_UPDATE")
            Advance(ns, 5)
            Advance(ns, 1)
            Advance(ns, 1)
        end
        rows[1] = { 100, 2, 100 }
        Update()
        eq(ns.db.ah[100], nil, "the auction house is closed")
        rows[1] = nil
        OpenAH(ns, nil)
        Update()
        eq(ns.db.meta.lastFullScan, nil, "no rows, no scan")
        rows[1], rows[2], rows[3] = { 100, 2, 100 }, { 100, 1, 80 }, { 200, 1, 0 }
        Update()
        eq(fake.replicated, 0, "no query of its own")
        local rec = ns.db.ah[100]
        eq(rec.last.mi, 50)
        eq(rec.last.md, 50)
        eq(rec.last.q, 3)
        eq(ns.db.ah[200], nil, "a bid is no price")
        ok(ns.db.meta.lastFullScan, "counts as a full scan")
        eq(ns.Store.Snapshot({ ah = true }).ah[100].md, 50, "shared like an own scan")
        rows[1] = { 100, 2, 1000 }
        Update()
        eq(rec.last.mi, 50, "a late event for the same list is no second scan")
        Advance(ns, 900)
        ns.Dispatch("REPLICATE_ITEM_LIST_UPDATE")
        ns.Dispatch("AUCTION_HOUSE_CLOSED")
        Advance(ns, 5)
        eq(rec.last.mi, 50, "closed before the rows were read")
        ns.Dispatch("AUCTION_HOUSE_SHOW")
        Update()
        eq(rec.last.mi, 80, "the next scan")
    end)
end)

-- What WorldCodex adds to an item tooltip.
local function ItemTip(ns, itemId)
    local lines = {}
    local tip = {
        AddLine = function(_, text) lines[#lines + 1] = text end,
        AddDoubleLine = function(_, left, right) lines[#lines + 1] = left .. " | " .. right end,
    }
    WithGlobals({ GameTooltip = tip }, function() ns.Tooltip.AddItemLines(tip, itemId) end)
    return table.concat(lines, "\n")
end

test("item tooltip: no auction price when the other addon's lines have it", function()
    local fake = FakeAuctionator({ ["100"] = { m = 12345, h = { [tostring(AuctionatorDay())] = 12345 }, l = {} } })
    WithGlobals({ Auctionator = fake }, function()
        local _, ns = PageEnv()
        local coin = ns.Coin(12345)
        local text = ItemTip(ns, 100)
        ok(text:find("Kobold", 1, true), "the rest stays: " .. text)
        ok(not text:find(coin, 1, true), "no price: " .. text)
        ok(not text:find("market", 1, true), text)
        fake.config.auction_tooltips = false
        text = ItemTip(ns, 100)
        ok(text:find(coin, 1, true) and text:find("Auctionator", 1, true), "its tooltip price is off: " .. text)
        fake.config.auction_tooltips = true
        ns.db.settings.priceAddon = "own"
        ns.Fire("SETTINGS_CHANGED", "priceAddon")
        ns.Prices.Commit(100, { { p = 777, q = 1 } })
        ok(ItemTip(ns, 100):find(ns.Coin(777), 1, true), "WorldCodex's prices chosen")
    end)
end)

test("item page: prices of another addon, no scan button, chart without a median", function()
    local fake = FakeAuctionator({ ["100"] = { m = 50, h = { [tostring(AuctionatorDay())] = 50 }, l = {} } })
    WithGlobals({ Auctionator = fake }, function()
        local _, ns = PageEnv()
        ok(ns.Page.Show({ type = "item", id = 100, tab = "prices" }))
        ok(ns.Page._State().info:find("Price " .. ns.Coin(50), 1, true), ns.Page._State().info)
        ok(ns.Page._State().info:find("Auctionator", 1, true), ns.Page._State().info)
        eq(ns.Report.PriceLine(100), "Price " .. ns.Coin(50) .. " (" .. ns.Report.PriceNote(ns.Prices.Get(100)) .. ")")
        local detail = ns.Report.ItemDetail(100)
        for _, word in ipairs({ "Market value", "Auction house", "14d low" }) do
            ok(not detail:find(word, 1, true), word .. ": " .. detail)
        end
        local charts, drawn = ns.Charts.Line, nil
        ns.Charts.Line = function(...)
            local chart = charts(...)
            local set = chart.Set
            chart.Set = function(self, series, opts)
                drawn = series
                return set(self, series, opts)
            end
            return chart
        end
        local tab = ns.PageItem.Custom.prices(UIParent)
        ns.Charts.Line = charts
        tab:Update(100)
        eq(#drawn, 1, "one line")
        eq(drawn[1].name, "Price")
        ns.db.settings.priceAddon = "own"
        ns.Fire("SETTINGS_CHANGED", "priceAddon")
        ns.Prices.Commit(100, { { p = 40, q = 1 }, { p = 60, q = 1 } })
        tab:Update(100)
        eq(#drawn, 3, "own scans: median, lowest and highest")
        ns.db.settings.priceAddon = "auto"
        ns.Fire("SETTINGS_CHANGED", "priceAddon")
        for _, action in ipairs(ns.PageItem.Actions(100)) do
            ok(action.label ~= "Scan AH")
        end
        ok(ns.Page.Show({ type = "list", id = "ah" }))
        eq(next(ns.errors or {}), nil, "no errors while rendering")
    end)
end)

test("TradeSkillMaster: market value without an age, own scans go on", function()
    local values = { DBMarket = 300, DBHistorical = 280 }
    local api = {
        GetCustomPriceValue = function(key, item)
            assert(item:find("^i:%d+$"))
            return item == "i:100" and values[key] or nil, "no value"
        end,
    }
    local db = { ["g@ @tooltipOptions@enabled"] = true }
    WithGlobals({ TSM_API = api, TradeSkillMasterDB = db }, function()
        local fake = FakeAH({})
        local _, ns = PageEnv()
        local p = ns.Prices.Get(100)
        eq(p.addon, "TradeSkillMaster")
        eq(p.market, 300)
        eq(p.min, nil)
        eq(p.age, nil)
        ok(p.priced)
        eq(p.avg, nil, "its historical price is no average of the listings")
        eq(ns.Report.PriceNote(p), "TradeSkillMaster")
        values.DBMarket, values.DBMinBuyout = nil, 70
        ns.PriceAddons.Forget()
        eq(ns.Report.PriceLine(100), "Price " .. ns.Coin(70) .. " (TradeSkillMaster)", "only the cheapest listing")
        values.DBMarket, values.DBMinBuyout = 300, nil
        ns.PriceAddons.Forget()
        ns.Report.PriceLine(100)
        ok(ns.Report.ItemDetail(100))
        ns.KPI.Compute()
        ok(ns.Page.Show({ type = "item", id = 100, tab = "prices" }))
        ok(ns.Page.Show({ type = "list", id = "ah" }))
        eq(next(ns.errors or {}), nil, "no errors while rendering")
        ok(not ItemTip(ns, 100):find("market", 1, true), "its tooltip has the price")
        db["g@ @tooltipOptions@enabled"] = false
        ok(ItemTip(ns, 100):find("Market value (TradeSkillMaster)", 1, true), ItemTip(ns, 100))
        OpenAH(ns, nil)
        eq(fake.replicated, 1, "it does not scan, so WorldCodex does")
    end)
end)

test("Auctioneer 12.x: hourly points become days", function()
    local hour = (Stub.T.epoch + Stub.T.now) / 3600
    local points = {
        { price = 10, count = 5, timeslice = hour - 30 },
        { price = 12, count = 7, timeslice = hour - 1 },
        { price = 90, count = 1, timeslice = hour - 31 },
    }
    local asked = {}
    local auctioneer = {
        Statistics = function(_, key)
            asked[#asked + 1] = key
            return key == "100" and { { name = "Over time", points = points, Best = function() return 11 end } } or {}
        end,
    }
    WithGlobals({ Auctioneer = auctioneer, AuctioneerData = { itemHasLevel = { [100] = 0 } } }, function()
        local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
        local p = ns.Prices.Get(100)
        eq(p.addon, "Auctioneer")
        eq(p.min, 12, "the newest point")
        eq(p.market, 11, "the value its tooltip shows")
        ok(p.single and not p.avg and not p.max and not p.min14, "it saves the cheapest price only")
        local line = ns.Report.PriceLine(100)
        ok(line:find("min " .. ns.Coin(12), 1, true) and line:find("market " .. ns.Coin(11), 1, true), line)
        local hist = ns.Prices.History(100)
        eq(hist[#hist].d.md, 12, "the newest day ends with the price shown")
        eq(p.qty, 7)
        ok(math.abs(p.age - 3600) < 60, p.age)
        ok(#ns.Prices.History(100) >= 2)
        eq(type(asked[1]), "string")
        ok(ns.Prices.Ids()[100])
        eq(ns.PriceAddons.Scanner(), "Auctioneer")
    end)
end)

test("Auctioneer (Forever) suite: market values and its last scan, both read in the background", function()
    local C = { LINK = 1, TIME = 8, COUNT = 11, BUYOUT = 17, FLAG = 21, ITEMID = 23, SUFFIX = 24, FLAG_UNSEEN = 2 }
    local function Listing(id, count, buyout, flag)
        local row = { [C.LINK] = "|Hitem:" .. id .. "|h[x]|h", [C.TIME] = Stub.T.epoch + 50 }
        row[C.COUNT], row[C.BUYOUT], row[C.FLAG], row[C.ITEMID], row[C.SUFFIX] = count, buyout, flag, id, 0
        return row
    end
    local rows = { Listing(100, 5, 500), Listing(100, 1, 120), Listing(100, 1, 1, 2), Listing(200, 1, 0) }
    local asked, loaded, stamp, settings = {}, false, 1, { ModTTShow = "always" }
    local suite = {
        Const = C,
        API = {
            GetMarketValue = function(item)
                asked[#asked + 1] = item
                return (item == 100 or item == rows[1][C.LINK]) and 444.4 or nil
            end,
        },
        Scan = {
            GetScanStats = function() return { ImageUpdated = stamp } end,
            GetImageSize = function()
                assert(loaded, "asking would load the scan data")
                return #rows
            end,
            GetImageItem = function(i) return rows[i] end,
        },
        Settings = { GetSetting = function(key) return settings[key] end },
    }
    local addons = { IsAddOnLoaded = function(name) return name == "Auc-ScanData" and loaded end }
    local alt = false
    WithGlobals({ AucAdvanced = suite, C_AddOns = addons, IsAltKeyDown = function() return alt end }, function()
        local env = Env()
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        ns.Dispatch("PLAYER_LOGIN")
        eq(ns.PriceAddons.Scanner(), "Auctioneer")
        eq(ns.Prices.Get(100), nil, "asked for")
        eq(#asked, 0, "not while the price is read")
        Advance(ns, 5)
        Advance(ns, 5)
        local p = ns.Prices.Get(100)
        eq(p.market, 444)
        eq(p.min, nil, "its scan is not loaded yet")
        eq(p.age, nil)
        ok(p.priced)
        loaded = true
        ns.Dispatch("AUCTION_HOUSE_CLOSED")
        for _ = 1, 8 do
            Advance(ns, 5)
        end
        p = ns.Prices.Get(100)
        eq(p.min, 100, "unit price; a listing the scan did not find again is left out")
        eq(p.qty, 6)
        eq(p.market, 444, "its own market value")
        eq(p.t, Stub.T.epoch + 50)
        eq(ns.Prices.Get(200), nil, "bids only")
        ok(ns.Prices.Ids()[100])
        local shown = ns.PriceAddons.InTooltip
        ok(shown(100))
        ok(not shown(200), "it has no price")
        settings.ModTTShow = "alt"
        ok(not shown(100), "only with Alt")
        alt = true
        ok(shown(100))
        settings.ModTTShow = "noalt"
        ok(not shown(100))
        settings.ModTTShow, alt = "never", false
        ok(not shown(100))
        settings.ModTTShow, settings["tooltip.marketprice.show"] = "always", false
        ok(not shown(100))
    end)
end)

test("another addon that raises errors or answers nonsense gives no price", function()
    local broken = { API = { v1 = { GetAuctionPriceByItemID = function() error("boom") end } } }
    local tsm = { GetCustomPriceValue = function() return 0 / 0 end }
    WithGlobals({ Auctionator = broken, TSM_API = tsm, AucAdvanced = { API = { GetMarketValue = error } } }, function()
        local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
        eq(ns.Prices.Get(100), nil)
        ns.Prices.Commit(100, { { p = 5, q = 1 } })
        ns.Fire("PRICES_UPDATED", 100)
        eq(ns.Prices.Get(100).min, 5)
        ok(#ns.PriceAddons.Diagnose(100) == 5)
    end)
end)

test("Self-Found is read from the character and never saved", function()
    local active = false
    WithGlobals({ C_PlayerInfo = { IsSelfFoundActive = function() return active end } }, function()
        local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
        ns.Dispatch("PLAYER_LOGIN")
        eq(ns.SelfFound(), false)
        active = true
        ns.Dispatch("PLAYER_ENTERING_WORLD")
        eq(ns.SelfFound(), true)
        eq(ns.db.settings.selfFound, "auto")
    end)
end)

test("ways: recipes that need each other end, strong creatures come last", function()
    WithGlobals({
        GetProfessions = function() return 6 end,
        GetProfessionInfo = function() return "Leatherworking", 1, 165, 225, 1, 114, 165 end,
    }, function()
        local env, ns = PageEnv()
        env.units.player = { level = 10 }
        ns.db.recipes[901] = { pf = "leatherworking", r = { [902] = 1 } }
        ns.db.recipes[902] = { pf = "leatherworking", r = { [901] = 1 } }
        local ogre = ns.Store.EnsureSource(8888, "Ogre", "mob")
        ogre.kills, ogre.attempts, ogre.lb, ogre.lmin, ogre.lmax = 50, 50, 50, 40, 40
        ogre.loot[100] = { d = 50, q = 50 }
        ns.Store.indexDirty, ns.Crafting.indexDirty = true, true
        ns.Fire("DATA_CHANGED")
        local ways = ns.Ways.For(901)
        eq(#ways, 1)
        eq(ways[1].kind, "craft")
        eq(ways[1].reagents[1].itemId, 902)
        eq(ways[1].reagents[1].way, nil, "902 needs 901 again: no way")
        eq(ns.PageExtra.MadeSections(901)[1].rows[1].sub, "no way known", "nor in the list of reagents")
        -- the overview lists the reagents once, with or without Self-Found
        for _, mode in ipairs({ "off", "on" }) do
            ns.db.settings.selfFound = mode
            ns.Fire("SETTINGS_CHANGED", "selfFound")
            local titles, reagents = {}, 0
            for _, section in ipairs(ns.PageItem.Overview(901).sections) do
                titles[section.title] = (titles[section.title] or 0) + 1
                for _, row in ipairs(section.rows) do
                    if row.itemId == 902 or tostring(row.label):find("^1x ") then reagents = reagents + 1 end
                end
            end
            eq(titles["Get it yourself"], 1, mode)
            eq(titles["Reagents"], 1, mode)
            eq(reagents, 1, mode)
        end
        local linen = ns.Ways.For(100)
        local at
        for i, w in ipairs(linen) do
            if w.key == 8888 then at = i end
        end
        ok(at and linen[at].danger, "30 levels above the character")
        for i = 1, at - 1 do
            ok(not linen[i].danger, "safe ways before it")
        end
    end)
end)

test("luck compares own drops with everyone else's rate, dry spells included", function()
    local env, ns, rec = PageEnv()
    env.items[200].quality = 3
    env.items[100].quality = 1
    local lucky = ns.Luck.For(1234, 100) -- 8 of 40, others 10 %
    eq(lucky.d, 8)
    near(lucky.expected, 4)
    ok(lucky.pct > 0.9 and lucky.pct < 1)
    ns.db.settings.useCommunity = false
    eq(ns.Luck.For(1234, 100), nil, "nobody to compare with")
    ns.db.settings.useCommunity = true
    WorldCodex_CommunityData.sources[1234].l[200] = { 50, 50 } -- 5 %
    ns.Store.indexDirty = true
    ns.Fire("DATA_CHANGED")
    local dry = ns.Luck.For(1234, 200)
    eq(dry.d, 0)
    eq(dry.streak, 40)
    near(dry.chance, 1 - 0.95 ^ 40, 1e-6)
    ok(ns.Luck.Text(dry):find("40 looted, none yet"), ns.Luck.Text(dry))
    eq(ns.Luck.ForSource(1234).itemId, 200, "only uncommon or better items")
    eq(ns.Luck.ForItem(200).key, 1234)
    local all = ns.Luck.Overall()
    eq(all.pairs, 1)
    eq(all.driest.itemId, 200)
    eq(all.luckiest, nil)
    local text = ns.Luck.ChatRecord(200, 1234)
    ok(text:find("40x Kobold") and #text <= 255, text)
    ok(text:find(" - WorldCodex", 1, true) and not text:find("worldcodex.net", 1, true), text)
    local d, n = ns.Store.Combined(1234, 200)
    local rate = string.format(": %s from Kobold (%d looted) - WorldCodex", ns.Pct(d / n), n)
    eq(ns.Luck.ChatRate(200, 1234), ns.ItemLink(200) .. rate)
    eq(ns.Luck.ChatRate(200), ns.ItemLink(200) .. rate, "without a source: the best one")
    eq(ns.Luck.ChatRate(999999), ns.ItemLink(999999) .. " - WorldCodex", "no source known")
    rec.lb = 5
    eq(ns.Luck.For(1234, 200), nil, "too few attempts say nothing")
end)

test("tooltips mention a dry spell, uses, and the ways for Self-Found characters", function()
    local calls = {}
    WithGlobals({
        TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) calls[kind] = fn end },
        Enum = { TooltipDataType = { Item = 0, Unit = 2, Object = 4 } },
    }, function()
        local env, ns = PageEnv()
        env.items[200].quality = 3
        WorldCodex_CommunityData.sources[1234].l[200] = { 50, 50 }
        ns.db.vendors[77] = { nm = "Trader", i = { [200] = { p = 50, st = 1 } } }
        ns.Store.indexDirty = true
        ns.Fire("DATA_CHANGED")
        local lines
        _G.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = tostring(text) end
        _G.GameTooltip.AddDoubleLine = function(_, a, b) lines[#lines + 1] = tostring(a) .. " | " .. tostring(b) end
        local function Text(kind, data)
            lines = {}
            calls[kind](_G.GameTooltip, data)
            return table.concat(lines, "\n")
        end
        ns.db.farm.goals[200] = { target = 3, t = 1 }
        ns.db.settings.farming = true
        ns.Fire("GOALS_CHANGED")
        local item = Text(0, { id = 200 })
        ok(item:find("40 looted, none yet", 1, true), item)
        ok(item:find("Keep: your goal is 3", 1, true), item)
        ok(not item:find("Get it yourself", 1, true), item)
        local mob = Text(2, { guid = MOB, lines = { { leftText = "Kobold" } } })
        ok(mob:find("Rare Ring[^\n]*: 40 looted, none yet"), mob)
        ns.db.settings.selfFound = "on"
        ns.db.settings.tooltipLuck, ns.db.settings.tooltipUses = false, false
        ns.Fire("SETTINGS_CHANGED", "selfFound")
        Advance(ns, 4) -- the indexes are rebuilt by a job
        item = Text(0, { id = 200 })
        ok(item:find("Get it yourself", 1, true) and item:find("Trader", 1, true), item)
        ok(not item:find("none yet", 1, true) and not item:find("Keep:", 1, true), "both can be switched off")
        eq(next(ns.errors or {}), nil, "no errors")
    end)
end)

test("post to chat opens the chat box with the text, or says that it cannot", function()
    local got
    WithGlobals({ ChatFrame_OpenChat = function(text) got = text end }, function()
        local _, ns = PageEnv()
        ns.Luck.Post("hello")
        eq(got, "hello")
    end)
    local _, ns = PageEnv()
    ns.Luck.Post("hello")
    eq(next(ns.errors or {}), nil)
end)

test("uses: goals and quests are reasons to keep an item, else the better way to sell it", function()
    local env, ns = PageEnv()
    ns.db.settings.farming = true
    local function First(id)
        ns.Fire("DATA_CHANGED")
        return ns.Uses.For(id)[1]
    end
    eq(First(100).id, "vendor")
    ns.db.ah[100] = { last = { t = ns.time(), mi = 500, md = 500, mn = 500, mx = 500, q = 5, c = 5 } }
    eq(First(100).id, "auction")
    env.items[100].bind = 1
    ns.db.farm.goals[100] = { target = 20, t = 1 }
    local use = First(100)
    eq(use.id, "goal")
    ok(use.keep and ns.Uses.Text(use):find("^Keep: "), ns.Uses.Text(use))
    ok(ns.Report.UsesSection(100), "section on the item page")
end)

test("advanced search: for my character, and better than what is worn", function()
    local asked = {}
    WithGlobals({
        C_TooltipInfo = {
            GetItemByID = function(id)
                return { lines = { { type = 43, leftText = id == 301 and "Classes: Mage" or "x" } } }
            end,
        },
        GetInventoryItemID = function(_, slot) return slot == 8 and 300 or nil end,
    }, function()
        local env = Env()
        env.units.player = { level = 25 }
        local function Boots(ilvl, level)
            return {
                name = "Boots " .. ilvl,
                quality = 2,
                ilvl = ilvl,
                req = level,
                classId = 4,
                equipLoc = "INVTYPE_FEET",
            }
        end
        env.items[300], env.items[301] = Boots(20, 20), Boots(30, 25)
        env.items[302], env.items[303] = Boots(40, 24), Boots(50, 60)
        local ns = Stub.Boot(ROOT, env)
        C_Item = { RequestLoadItemDataByID = function(id) asked[id] = (asked[id] or 0) + 1 end }
        local mob = ns.Store.EnsureSource(116, "Bandit", "mob")
        mob.kills, mob.attempts, mob.lb = 10, 10, 10
        for _, id in ipairs({ 100, 300, 301, 302, 303 }) do
            mob.loot[id] = { d = 1, q = 1 }
        end
        ns.Store.indexDirty = true
        local function Ids(filter)
            ns.SearchPage.Show("items", filter)
            Advance(ns, 1)
            local ids = {}
            for i, r in ipairs(ns.Page._State().rows) do
                ids[i] = r.id
            end
            table.sort(ids)
            return table.concat(ids, ",")
        end
        eq(Ids({ quality = 2 }), "300,301,302,303", "without the new filters nothing changes")
        eq(Ids({ quality = 2, me = true }), "300,302", "301 cannot be used, 303 needs level 60")
        eq(Ids({ quality = 2, better = true }), "301,302,303", "300 is worn")
        eq(Ids({ quality = 2, me = true, better = true }), "302")
        -- items the client has not loaded are asked for once, and join the list when they arrived
        for id = 304, 306 do
            ns.db.items[id] = { n = "Late " .. id, ql = 2, il = 45, rq = 20, cl = 4, sc = 0, eq = "INVTYPE_FEET" }
            mob.loot[id] = { d = 1, q = 1 }
        end
        ns.db.items[306].dv = ns.Items.VERSION -- read before, without requirements: nothing to load
        ns.Store.indexDirty = true
        ns.Fire("DATA_CHANGED")
        eq(Ids({ quality = 2, me = true, better = true }), "302,306")
        ok(ns.Page._State().sub:find("2 not loaded yet", 1, true), ns.Page._State().sub)
        env.items[304] = Boots(45, 20)
        ns.Dispatch("ITEM_DATA_LOAD_RESULT", 304, true)
        ns.Dispatch("ITEM_DATA_LOAD_RESULT", 305, false)
        Advance(ns, 4)
        eq(#ns.Page._State().rows, 3, "added, nothing taken away")
        eq(ns.Page._State().rows[1].ilvl, 45)
        ok(not ns.Page._State().sub:find("not loaded", 1, true), ns.Page._State().sub)
        Advance(ns, 20) -- the recording of item details asks once, 15 s after login (Items.lua)
        local before = asked[305]
        Advance(ns, 40)
        eq(asked[305], before, "never asked again")
        eq(asked[306], nil)
        C_Item = nil
        eq(next(ns.errors or {}), nil, "no errors while rendering")
    end)
end)

test("advanced search: items without a known item level are looked up for 'better', not dropped", function()
    WithGlobals({
        C_TooltipInfo = { GetItemByID = function() return { lines = {} } end },
        GetInventoryItemID = function(_, slot) return slot == 8 and 300 or nil end,
        C_Item = { RequestLoadItemDataByID = function() end },
    }, function()
        local env = Env()
        env.units.player = { level = 25 }
        env.items[300] = { name = "Worn", quality = 2, ilvl = 20, req = 1, classId = 4, equipLoc = "INVTYPE_FEET" }
        local ns = Stub.Boot(ROOT, env)
        local mob = ns.Store.EnsureSource(116, "Bandit", "mob")
        mob.kills, mob.attempts, mob.lb = 10, 10, 10
        for id = 301, 303 do
            mob.loot[id] = { d = 1, q = 1 }
            ns.db.items[id] = { n = "Late " .. id, ql = 2, cl = 4, sc = 0, eq = "INVTYPE_FEET" }
        end
        ns.db.items[303].eq = "INVTYPE_BAG"
        ns.Store.indexDirty = true
        ns.SearchPage.Show("items", { name = "late", better = true })
        Advance(ns, 1)
        ok(ns.Page._State().sub:find("2 not loaded yet", 1, true), ns.Page._State().sub)
        env.items[301] = { name = "Late 301", quality = 2, ilvl = 30, req = 1, classId = 4, equipLoc = "INVTYPE_FEET" }
        ns.Dispatch("ITEM_DATA_LOAD_RESULT", 301, true)
        Advance(ns, 3)
        eq(#ns.Page._State().rows, 1)
        eq(ns.Page._State().rows[1].id, 301)
        ok(ns.Page._State().sub:find("1 not loaded yet", 1, true), ns.Page._State().sub)
        Advance(ns, 30)
        ok(not ns.Page._State().sub:find("not loaded", 1, true), "an item without an answer is given up")
    end)
end)

test("advanced search: a search on one tab does not end the one on another", function()
    local clock = 0
    WithGlobals({ debugprofilestop = false }, function()
        local ns = Stub.Boot(ROOT, Env())
        _G.debugprofilestop = function() -- every look at the clock is a millisecond later
            clock = clock + 1
            return clock
        end
        local done = {}
        local rec = SeedKobold(ns, 10, 2)
        for id = 1000, 3000 do
            rec.loot[id] = { d = 1, q = 1 }
        end
        ns.Store.indexDirty = true
        for _, kind in ipairs({ "items", "npcs" }) do
            ns.Search.Start(kind, { name = "k" }, function() done[kind] = true end)
        end
        ok(not done.items, "takes several frames")
        for _ = 1, 5000 do
            ns.Tick(0.01)
        end
        ok(done.items and done.npcs)
    end)
end)

test("for my character: without tooltip data nothing is known, and reputation changes the answer", function()
    local data
    WithGlobals({ C_TooltipInfo = { GetItemByID = function() return data end } }, function()
        local env = Env()
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        eq(ns.Gear.MeetsRequirements(100), nil)
        local red = { r = 1, g = 0.1, b = 0.1 }
        data = { lines = { { type = 43, leftText = "Requires Stormwind - Honored", leftColor = red } } }
        eq(ns.Gear.MeetsRequirements(100), false)
        data = { lines = {} }
        eq(ns.Gear.MeetsRequirements(100), false, "kept")
        ns.Dispatch("FACTION_STANDING_CHANGED", 72, 9000)
        eq(ns.Gear.MeetsRequirements(100), true)
    end)
end)

test("for my character: armour type, learned weapons and class requirements", function()
    local DRUID = { [9078] = true, [9077] = true, [227] = true } -- cloth, leather, staves
    local known, skills, level = DRUID, {}, 43
    local red, white = { r = 1, g = 0.125, b = 0.125 }, { r = 1, g = 1, b = 1 }
    local tips = {
        [302] = { { type = 43, leftText = "Classes: Rogue, Hunter", leftColor = white } },
        [303] = { { type = 43, leftText = "Classes: Druid", leftColor = white } },
        [304] = { { type = 43, leftText = "Requires Engineering (200)", leftColor = red } },
        -- colours written into the text
        [313] = { { type = 43, leftText = "|cffffffffClasses: Priest|r", leftColor = white } },
        [314] = { { type = 43, leftText = "|cffff2020Requires Exalted|r", leftColor = white } },
    }
    WithGlobals({
        UnitClass = _G.UnitClass,
        LOCALIZED_CLASS_NAMES_MALE = _G.LOCALIZED_CLASS_NAMES_MALE,
        IsPlayerSpell = function(id) return known[id] == true end,
        C_SkillInfo = { GetSkillLineInfoByID = function(id) return skills[id] and { rank = skills[id] } end },
        C_TooltipInfo = { GetItemByID = function(id) return { lines = tips[id] or {} } end },
    }, function()
        local env = Env()
        env.units.player = { level = level }
        local function Item(id, class, sub, loc)
            env.items[id] = { name = "Gear " .. id, quality = 2, ilvl = 30, req = 20 }
            env.items[id].classId, env.items[id].subclassId, env.items[id].equipLoc = class, sub, loc
        end
        Item(300, 4, 1, "INVTYPE_CHEST")
        for _, id in ipairs({ 301, 302, 303, 304, 313, 314, 315 }) do
            Item(id, 4, 2, "INVTYPE_CHEST")
        end
        Item(305, 4, 3, "INVTYPE_CHEST")
        Item(306, 4, 4, "INVTYPE_CHEST")
        Item(307, 4, 0, "INVTYPE_FINGER")
        Item(308, 2, 10, "INVTYPE_2HWEAPON") -- staff, learned
        Item(309, 2, 15, "INVTYPE_WEAPON") -- dagger, not learned
        Item(310, 2, 7, "INVTYPE_WEAPON") -- sword
        Item(311, 4, 8, "INVTYPE_RELIC") -- idol
        Item(312, 4, 7, "INVTYPE_RELIC") -- libram
        local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
        -- the stub sets its own class at boot
        _G.UnitClass = function() return "Druid", "DRUID", 11 end
        _G.LOCALIZED_CLASS_NAMES_MALE = { DRUID = "Druid", ROGUE = "Rogue", HUNTER = "Hunter" }
        local mob = ns.Store.EnsureSource(116, "Bandit", "mob")
        mob.kills, mob.attempts, mob.lb = 10, 10, 10
        ns.db.web.i[315] = { ur = { "Classes: Priest" } } -- recorded earlier, no tooltip now
        for id = 300, 315 do
            mob.loot[id] = { d = 1, q = 1 }
        end
        ns.Store.indexDirty = true
        local function Ids()
            local ids = {}
            for i, r in ipairs(ns.Search.Run("items", { me = true })) do
                ids[i] = r.id
            end
            table.sort(ids)
            return table.concat(ids, ",")
        end
        eq(Ids(), "300,301,303,307,308,311")
        skills[173] = 5 -- learned daggers from a weapon master, told by the skill list only
        eq(Ids(), "300,301,303,307,308,309,311")
        known, skills = {}, {} -- the client tells nothing: what a druid can learn
        eq(Ids(), "300,301,303,307,308,309,311")
        ok(ns.Gear.Diagnose()[1]:find("class table"))
    end)
end)

test("options: one page per topic below the main page", function()
    local pages = {}
    WithGlobals({
        Settings = {
            RegisterCanvasLayoutCategory = function(_, name)
                pages[#pages + 1] = name
                return { GetID = function() return 7 end }
            end,
            RegisterCanvasLayoutSubcategory = function(parent, _, name)
                eq(parent:GetID(), 7)
                pages[#pages + 1] = name
            end,
            RegisterAddOnCategory = function() end,
            OpenToCategory = function(id) pages.opened = id end,
        },
    }, function()
        local ns = Stub.Boot(ROOT, Env())
        ns.Options.Open()
        eq(table.concat(pages, ","), "WorldCodex,Tooltips,Data and sharing,Farming,Advanced")
        eq(pages.opened, 7)
        local seen = {}
        for _, page in ipairs(ns.Options.PAGES) do
            for _, section in ipairs(page.sections) do
                for _, o in ipairs(section[2]) do
                    local key = o[1] or o.choice or o.input
                    ok(not seen[key], key .. " is listed once")
                    seen[key] = true
                end
            end
        end
        ok(seen.sync and seen.selfFound and seen.tooltipSources and seen.debug)
        eq(next(ns.errors or {}), nil)
    end)
end)

test("zone page: what is left to discover, /wcx here, and the first drop is announced", function()
    local env = LayeredEnv()
    env.known = {
        npcs = { [1234] = { 100, 200 }, [4321] = { 200 } },
        objects = {},
        dungeons = {},
        items = { [100] = { 1234 }, [200] = { 1234, 4321 } },
        zones = { [1234] = { 1429 }, [4321] = { 1429 } },
        spots = { [4321] = { [1429] = { 4060 } } },
        objectNames = {},
    }
    local ns = Stub.Boot(ROOT, env)
    local gaps = ns.Lookup.ZoneGaps(1429)
    eq(gaps[1].key, 4321)
    eq(gaps[1].gap, "source", "nobody has recorded it")
    eq(gaps[2].key, 1234)
    eq(gaps[2].gap, "drops")
    eq(gaps[2].missing, 1, "only item 200 has never dropped")
    ok(ns.Page.Show({ type = "zone", id = 1429, tab = "gaps" }))
    eq(ns.Page._State().tab, "gaps")
    eq(#ns.MapPins.Markers(1429, { zone = 1429, keys = { 4321 } }, nil, 0, 1), 0, "recorded spots only")
    eq(#ns.MapPins.Markers(1429, { zone = 1429, keys = { 4321 }, known = true }, nil, 0, 1), 1)
    ns.PlayerZone = function() return 1429 end
    ns.Page.Show({ type = "item", id = 100 })
    SlashCmdList.WORLDCODEX("here")
    eq(ns.Page._State().type, "zone")
    eq(ns.Page._State().tab, "gaps")

    local said = {}
    ns.Print = function(text) said[#said + 1] = text end
    local rec = ns.Store.EnsureSource(4321, "Digger", "mob")
    rec.kills, rec.attempts, rec.lb = 1, 1, 1
    rec.loot[200] = { d = 1, q = 1 }
    ns.Fire("LOOT", 4321, rec, { [200] = 1 })
    ok(table.concat(said, "\n"):find("New for the codex: .*Digger"), table.concat(said, "\n"))
    eq(ns.db.kpi.foundN, 1)
    rec.lb, rec.loot[200].d = 2, 2
    ns.Fire("LOOT", 4321, rec, { [200] = 1 })
    eq(ns.db.kpi.foundN, 1, "only once")
    eq(next(ns.errors or {}), nil, "no errors")
end)

test("first finds confirmed by the website show on the KPI page", function()
    local env = LayeredEnv()
    env.saved.meta = { uid = "me00000000000001", rev = 1 }
    env.community.firsts = { me00000000000001 = { it = 3, np = 2 } }
    local ns = Stub.Boot(ROOT, env)
    eq(ns.Progress.Firsts().it, 3)
    ok(ns.Page.Show({ type = "kpi", id = "all", tab = "records" }))
    ok(ns.Page.Show({ type = "kpi", id = "all", tab = "overview" }))
    eq(next(ns.errors or {}), nil)
    ns.db.settings.useCommunity = false
    eq(ns.Progress.Firsts(), nil)
end)

for _, loc in ipairs({ "deDE", "frFR", "esES", "ptBR" }) do
    test("every localized string has a " .. loc .. " translation with the same placeholders", function()
        local used = {}
        for path in io.popen("ls *.lua AH/*.lua UI/*.lua Util/*.lua"):lines() do
            local src = io.open(path):read("*a")
            for k in src:gmatch('L%["(.-)"%]') do
                used[k] = path
            end
        end
        local text = io.open("Locales/" .. loc .. ".lua"):read("*a")
        local have = {}
        -- key and value may be split over two lines by the formatter
        for k, v in text:gmatch('L%["(.-)"%]%s*=%s*"(.-)"\n') do
            have[k] = v
        end
        local missing, bad = {}, {}
        local function specs(s)
            local out = {}
            for spec in s:gmatch("%%[%-%.%d]*[dsfx%%]") do
                out[#out + 1] = spec
            end
            return table.concat(out, " ")
        end
        for k, path in pairs(used) do
            if not have[k] then
                missing[#missing + 1] = path .. ": " .. k
            elseif specs(k) ~= specs(have[k]) then
                bad[#bad + 1] = k
            end
        end
        table.sort(missing)
        eq(#missing, 0, "untranslated:\n" .. table.concat(missing, "\n"))
        eq(#bad, 0, "placeholders differ:\n" .. table.concat(bad, "\n"))
    end)
end

-- ---------------------------------------------------------------- navigation / farming

test("ranking prefers fastest source and finds hotspot", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local a = SeedKobold(ns, 200, 20)
    local b = ns.Store.EnsureSource(5678, "Gnoll", "mob")
    b.kills, b.attempts, b.lb, b.loot[100] = 20, 20, 20, { d = 4, q = 4 }
    ns.Store.ItemSources(100)[5678] = true
    ns.Store.indexDirty = true
    a.pk, a.ps = 100, 1800 -- 200/h
    b.pk, b.ps = 10, 3600 -- 10/h
    local fastest, highest = ns.Nav.Best(100)
    eq(fastest.key, 1234)
    eq(highest.key, 5678)
    for i = 1, 5 do
        ns.Store.AddSpawn(a, 1429, 0.41, 0.61)
    end
    ns.Store.AddSpawn(a, 1429, 0.90, 0.10)
    local spots = ns.Nav.Hotspots(1234)
    eq(#spots, 2)
    ok(math.abs(spots[1].x - 0.41) < 0.02, "hotspot x")
    local used = ns.Nav.SetWaypoint(1429, spots[1].x, spots[1].y, "Kobold", 1234)
    eq(used, "arrow")
    local _, bearing = ns.Nav.Relative(ns.Nav.active)
    ok(bearing, "bearing computed")
end)

test("goal ETA and session gold per hour", function()
    local env = Env({ bags = { [100] = 5 } })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local rec = SeedKobold(ns, 100, 50)
    rec.pk, rec.ps = 60, 3600
    ns.Farm.SetGoal(100, 15)
    local have, target, minutes = ns.Farm.GoalProgress(100)
    eq(have, 5)
    eq(target, 15)
    near(minutes, 20, 0.01, "10 needed at 0.5/kill and 60 kills/h")
    ns.Fire("RECEIVED", 100, 10)
    ns.Fire("MONEY", 1000)
    local s = ns.Farm.Current()
    eq(s.money, 1000)
    eq(s.value, 130)
    env.bags[100] = 15
    ns.Farm.CheckGoals()
    ok(ns.db.farm.goals[100].done, "goal completed")
end)

test("combat log is not registered unless enabled", function()
    local env = Env()
    env.saved = nil
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.db.settings.useCombatLog, false)
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    eq(ns.db.sources[1234], nil, "no combat-log handler active")
end)

test("unit tracking counts own solo kill without combat log", function()
    local env = Env()
    env.saved = nil
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    env.units.target = { guid = MOB, name = "Kobold", threat = 3 }
    ns.Dispatch("PLAYER_TARGET_CHANGED")
    ns.Dispatch("UNIT_HEALTH", "target")
    env.units.target.dead, env.units.target.threat = true, nil
    ns.Dispatch("UNIT_HEALTH", "target")
    ns.Dispatch("UNIT_HEALTH", "target")
    Advance(ns, 1)
    local rec = ns.db.sources[1234]
    ok(rec, "kill recorded")
    eq(rec.kills, 1)
    eq(rec.name, "Kobold")
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    eq(rec.kills, 1, "looting does not count it again")
    eq(rec.attempts, 1)
end)

test("unit tracking ignores mobs tapped by others or never fought", function()
    local env = Env()
    env.saved = nil
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    env.units.target = { guid = MOB, name = "Kobold", threat = 1, denied = true }
    ns.Dispatch("UNIT_HEALTH", "target")
    env.units.target.dead = true
    ns.Dispatch("UNIT_HEALTH", "target")
    env.units.nameplate1 = { guid = OTHER, name = "Gnoll" }
    ns.Dispatch("NAME_PLATE_UNIT_ADDED", "nameplate1")
    env.units.nameplate1.dead = true
    Advance(ns, 1)
    env.units.mouseover = { guid = MOB2, name = "Kobold", dead = true }
    ns.Dispatch("UPDATE_MOUSEOVER_UNIT")
    eq(ns.db.sources[1234], nil, "tap-denied and already-dead corpses not counted")
    eq(ns.db.sources[5678], nil, "mob we never fought not counted")
end)

test("blocked action is reported with context", function()
    local ns = Stub.Boot(ROOT, Env())
    _G.debugstack = function()
        return "Interface/AddOns/WorldCodex/UI/Browser.lua:10: in function Create\nInterface/FrameXML/Foo.lua:1"
    end
    ns.context = "browser open"
    ns.Dispatch("ADDON_ACTION_FORBIDDEN", "OtherAddon", "Foo")
    eq(#ns.blocked, 0, "other addons ignored")
    ns.Dispatch("ADDON_ACTION_FORBIDDEN", "WorldCodex", "UNKNOWN")
    eq(#ns.blocked, 1)
    eq(ns.blocked[1].func, "UNKNOWN")
    eq(ns.blocked[1].context, "browser open", "context of the blocked call recorded")
    ok(ns.blocked[1].stack:find("Browser.lua"), "our stack lines kept")
    ok(not ns.blocked[1].stack:find("FrameXML"), "foreign lines dropped")
    eq(ns.db.diag[1].func, "UNKNOWN")
    ns.Slash("diag clear")
    eq(ns.db.diag, nil, "diag cleared")
    eq(#ns.blocked, 0)
    _G.debugstack = nil
end)

test("opened container is detected without hooking Blizzard functions", function()
    local env = Env()
    _G.C_Container = { GetContainerItemID = function(bag, slot) return bag == 0 and slot == 3 and 5523 or nil end }
    env.items[5523] = { name = "Small Barnacled Clam" }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Dispatch("ITEM_LOCK_CHANGED", 0, 3)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { "Item-1-0-ABCDEF", 1 } } } })
    local rec = ns.db.sources["item:5523"]
    ok(rec, "container source")
    eq(rec.kind, "container")
    eq(rec.name, "Small Barnacled Clam")
    _G.C_Container = nil
end)

test("disenchanting records the input item, pooled when it is unknown", function()
    local env = Env()
    _G.C_Container = { GetContainerItemID = function() return 2589 end }
    env.items[2589] = { name = "Green Gloves" }
    env.items[10940] = { name = "Strange Dust" }
    local ns = Stub.Boot(ROOT, env)
    local function Disenchant(lock)
        ns.Dispatch("UNIT_SPELLCAST_SENT", "player", "", "Cast-3-9", 13262)
        if lock then ns.Dispatch("ITEM_LOCK_CHANGED", 0, 1) end
        Advance(ns, 3)
        ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-9", 13262)
        Advance(ns, 1)
        Loot(env, ns, { { id = 10940, name = "Strange Dust", q = 2, src = { { "Item-1-0-ABCDEF", 2 } } } })
    end
    Disenchant(true)
    local rec = ns.db.sources["de:2589"]
    ok(rec, "keyed by the disenchanted item")
    eq(rec.kind, "disenchant")
    eq(rec.name, "Green Gloves")
    eq(rec.attempts, 1)
    eq(rec.loot[10940].q, 2)
    Advance(ns, 30)
    Disenchant(false)
    ok(ns.db.sources["kind:disenchant"], "unknown input: pooled as before")
    eq(ns.db.sources["de:2589"].attempts, 1)
    ns.Page.Show({ type = "item", id = 2589 })
    local st = ns.Page._State()
    ok(table.concat(st.tabs, ","):find("de"), "input item page shows what it disenchants into")
    ns.Page.Show({ type = "item", id = 2589, tab = "de" })
    eq(ns.Page._State().rows[1].itemId, 10940)
    ns.Page.Show({ type = "item", id = 10940 })
    ok(table.concat(ns.Page._State().tabs, ","):find("process"), "dust page lists where it comes from")
    _G.C_Container = nil
end)

test("goals can be removed from slash, browser and tracker", function()
    local env = Env({ bags = { [100] = 1 } })
    local ns = Stub.Boot(ROOT, env)
    ns.Farm.SetGoal(100, 5)
    ns.Farm.SetGoal(200, 2)
    ns.Slash("goal clear nonsense")
    ok(ns.db.farm.goals[100] and ns.db.farm.goals[200], "unknown name removes nothing")
    ns.Slash("goal clear linen")
    eq(ns.db.farm.goals[100], nil, "slash removes one goal")
    ok(ns.db.farm.goals[200], "other goal kept")
    ns.Tracker.Update()
    local row = _G.WorldCodexTrackerFrame and true
    ok(row, "tracker shown")
    ns.Slash("goal clear")
    eq(next(ns.db.farm.goals), nil, "all goals removed")
end)

test("goal dialog: one button creates a goal through the dialog or removes it, several goals at once", function()
    local env = Env({ bags = { [100] = 3 } })
    local ns = Stub.Boot(ROOT, env)
    ns.db.settings.farming = true
    local selected = 100
    local b = ns.GoalDialog.Button(UIParent, function() return selected end)
    b:Update()
    eq(b:GetText(), "Create goal")
    b:GetScript("OnClick")(b)
    eq(ns.GoalDialog.Shown(), 100, "the button opens the dialog")
    eq(ns.db.farm.goals[100], nil, "no goal before it is confirmed")
    local dlg = _G.WorldCodexGoalFrame
    eq(dlg.amount:GetText(), "20", "default amount")
    dlg.amount:SetText("35")
    dlg.amount:GetScript("OnTextChanged")(dlg.amount)
    eq(dlg.values.have:GetText(), "3")
    eq(dlg.values.needed:GetText(), "32")
    dlg.amount:GetScript("OnEnterPressed")(dlg.amount)
    eq(ns.db.farm.goals[100].target, 35, "Enter creates the goal")
    eq(ns.GoalDialog.Shown(), nil, "and closes the dialog")
    b:Show()
    ns.Fire("GOALS_CHANGED")
    eq(b:GetText(), "Remove goal", "the button follows the goal")
    selected = 200
    b:Update()
    eq(b:GetText(), "Create goal", "another item has no goal")
    ns.GoalDialog.Open(200)
    dlg.amount:SetText("4")
    dlg.confirm:GetScript("OnClick")(dlg.confirm)
    ok(ns.db.farm.goals[100] and ns.db.farm.goals[200], "two goals at the same time")
    selected = 100
    b:GetScript("OnClick")(b)
    eq(ns.db.farm.goals[100], nil, "the button removes the goal")
    ok(ns.db.farm.goals[200], "the other goal stays")
    ns.Slash("goal |cffffffff|Hitem:100::|h[Linen Cloth]|h|r")
    eq(ns.GoalDialog.Shown(), 100, "/wcx goal <item> without a count opens the dialog")
end)

test("goal tracker and arrow keep the place they were dragged to", function()
    local ns = Stub.Boot(ROOT, Env({ bags = { [100] = 1 } }))
    ns.db.settings.farming = true
    ns.Farm.SetGoal(100, 5)
    ns.Tracker.Update()
    local f = _G.WorldCodexTrackerFrame
    ok(f and f:IsShown(), "tracker shown")
    rawset(f, "GetPoint", function() return "CENTER", UIParent, "CENTER", 120.4, -80.6 end)
    f:GetScript("OnDragStop")(f)
    local pos = ns.db.settings.framePos.tracker
    eq(table.concat(pos, ","), "CENTER,CENTER,120,-81", "position saved")
    ns.Slash("frames reset")
    eq(ns.db.settings.framePos.tracker, nil, "reset forgets it")
end)

test("goal tracker can be hidden and shown again", function()
    local ns = Stub.Boot(ROOT, Env({ bags = { [100] = 1 } }))
    ns.db.settings.farming = true
    ns.Farm.SetGoal(100, 5)
    ns.Tracker.Update()
    local f = _G.WorldCodexTrackerFrame
    ok(f and f:IsShown(), "tracker shown")
    ns.Tracker.SetShown(false)
    eq(ns.db.settings.tracker, false, "hiding switches the option off")
    ok(not f:IsShown(), "tracker hidden")
    ns.Slash("tracker show")
    eq(ns.db.settings.tracker, true, "/wcx tracker show switches it on")
    ok(f:IsShown(), "tracker shown again")
    ns.Slash("tracker")
    ok(not f:IsShown(), "/wcx tracker toggles")
    _G.IsShiftKeyDown = function() return true end
    _G.WorldCodexMinimapButton:GetScript("OnClick")(_G.WorldCodexMinimapButton, "LeftButton")
    _G.IsShiftKeyDown = function() return false end
    ok(f:IsShown(), "Shift-click on the minimap button shows it again")
end)

test("browser shows bag items by default, the filter stays in the bags, all items when unticked", function()
    local env = Env()
    _G.C_Container = {
        GetContainerNumSlots = function(bag) return bag == 0 and 2 or 0 end,
        GetContainerItemID = function(_, slot) return ({ 100, 765 })[slot] end,
    }
    for id = 1, 15000 do
        env.items[100000 + id] = { name = "Auction Thing " .. id }
    end
    local ns = Stub.Boot(ROOT, env)
    for id = 1, 15000 do
        ns.Prices.Commit(100000 + id, { { p = id, q = 1 } })
    end
    ns.Prices.Commit(100, { { p = 50, q = 3 } })
    ns.Prices.Commit(200, { { p = 900, q = 1 } })
    eq(ns.Browser.BagsOnly(), true, "bags only is the default")
    ns.Browser.Toggle("items")
    local st = ns.Browser._State()
    eq(#st.data, 2, "only the two bag items")
    ns.Browser.Toggle("ah")
    eq(#st.data, 1, "AH tab: bag items with prices")
    ns.Browser.SetFilter("ring")
    eq(#st.data, 0, "the filter does not reach items outside the bags")
    ns.Browser.SetFilter("linen")
    eq(#st.data, 1)
    eq(st.data[1].id, 100, "the filter narrows the bag items")
    ns.Browser.Toggle("items")
    ns.Browser.SetFilter("silver")
    eq(#st.data, 1)
    eq(st.data[1].id, 765, "item list: filtered bag items, also unpriced ones")
    ns.Browser.SetFilter("")
    ns.Browser.Toggle("ah")
    -- the whole lists are built in the background, a few milliseconds per frame
    local function Built()
        local frames = 0
        repeat
            Advance(ns, 0.02)
            frames = frames + 1
        until #st.data > 1000 or frames > 2000
        return frames
    end
    ns.Browser.SetBagsOnly(false)
    ok(Built() > 1, "not in one go")
    ns.Browser.SetFilter("ring")
    eq(#st.data, 1)
    eq(st.data[1].id, 200, "unticked, the filter covers items outside the bags")
    ns.Browser.SetFilter("")
    local t0 = os.clock()
    ns.Browser.Toggle("items")
    Built()
    local first = os.clock() - t0
    eq(#st.data, 15003, "all known items (15000 AH items + 100 + 200) and what the bags hold (765)")
    t0 = os.clock()
    ns.Browser.Refresh()
    local second = os.clock() - t0
    ok(second < first / 2, string.format("cached rebuild faster (%.3fs vs %.3fs)", second, first))
    for i = 2, #st.data do
        ok(st.data[i - 1].price >= st.data[i].price, "sorted by price")
    end
    ns.Fire("PRICES_UPDATED")
    ns.Browser.Refresh()
    eq(#st.data, 15003, "the old list stays until the new one is there")
    for _ = 1, 200 do
        Advance(ns, 0.02)
    end
    eq(#st.data, 15003)
    ok(ns.perf.background.max < 60, "slices: " .. ns.perf.background.max)
    ns.Browser.SetFilter("thing 1499")
    ok(#st.data >= 1 and #st.data <= 20, "search narrows the list")
    print(string.format("      15k items: first build %.0f ms, cached %.0f ms", first * 1000, second * 1000))
    _G.C_Container = nil
end)

test("the item lists show the bags after every login; the tabs switch between bags and all items", function()
    local env = Env()
    env.saved.settings.browserBagsOnly = false -- saved by earlier versions
    _G.C_Container = {
        GetContainerNumSlots = function(bag) return bag == 0 and 2 or 0 end,
        GetContainerItemID = function(_, slot) return ({ 100, 765 })[slot] end,
    }
    _G.GetInventoryItemID = function(unit, slot)
        if unit == "player" and slot == 16 then return 200 end
    end
    local ns = Stub.Boot(ROOT, env)
    ns.Prices.Commit(100, { { p = 50, q = 3 } })
    ns.Prices.Commit(200, { { p = 900, q = 1 } })
    ns.Prices.Commit(300, { { p = 70, q = 1 } })
    local st = ns.Browser._State()
    local function Ids()
        local ids = {}
        for _, r in ipairs(st.data) do
            ids[#ids + 1] = r.id
        end
        table.sort(ids)
        return table.concat(ids, ",")
    end
    eq(ns.db.settings.browserBagsOnly, nil, "no longer saved")
    eq(ns.Browser.BagsOnly(), true, "bags after login, whatever was saved")
    ns.Browser.Toggle("items")
    eq(Ids(), "100,765", "only what the bags hold, not the equipped item 200")
    ns.Page.PickTab(ns.Page.Sides.left, "all")
    eq(ns.Browser.BagsOnly(), false)
    eq(Ids(), "100,200,300,765", "every item, also bag items nothing was recorded for")
    ns.Page.PickTab(ns.Page.Sides.left, "bags")
    eq(Ids(), "100,765", "bag items again")
    ns.Page.PickTab(ns.Page.Sides.left, "all")
    ns.Browser.Toggle("sources")
    ok(not TabLabels(ns, "left"):find("In my bags", 1, true), "the sources have no bags")
    ns.Browser.Toggle("items")
    eq(TabLabels(ns, "left"), "In my bags,All items,Recent")
    Press(ns, "list", "Prices")
    eq(ns.Page.List().id, "ah")
    eq(ns.Page._State().section, "items", "prices are a view of the items")
    eq(Ids(), "100,200,300", "all priced items")
    ns.Page.PickTab(ns.Page.Sides.left, "bags")
    eq(Ids(), "100", "priced bag items")
    ok(ns.Page._State().left.sub:GetText():find("bags", 1, true), "the heading says it shows the bags")
    -- next login: bags again
    ns.Browser.SetBagsOnly(false)
    local again = Stub.Boot(ROOT, Env({ saved = ns.db }))
    eq(again.Browser.BagsOnly(), true, "bags again after /reload")
    eq(again.db.settings.browserBagsOnly, nil)
end)

test("list and entry: one click opens, links keep the list, back restores tab, scroll and statistics", function()
    local _, ns = PageEnv()
    local P = ns.Page
    ns.Browser.SetBagsOnly(false)
    ns.Browser.Toggle("sources")
    local list = P._State().left
    local function ListTable()
        for _, t in pairs(list.tables) do
            if t:IsShown() then return t end
        end
    end
    for i, r in ipairs(ListTable().data) do
        if r.id == 1234 then
            for _, row in ipairs(ListTable().rowFrames) do
                if row.data == ListTable().data[i] then row:GetScript("OnClick")(row, "LeftButton") end
            end
        end
    end
    local st = P._State()
    eq(st.type, "source")
    eq(st.id, 1234, "one click opened it")
    eq(ListTable().selected.id, 1234, "marked in the list")
    P.PickTab(st.right, "drops")
    Unfold(ns, 1)
    local open = P.UnfoldedRow()
    ok(open and open.itemId, "the statistics are under the row")
    Unfold(ns, 1)
    eq(P.UnfoldedRow(), nil, "and closed again")
    Unfold(ns, 1)
    P.Show({ type = "item", id = open.itemId })
    st = P._State()
    eq(st.type, "item")
    eq(P.List().id, "sources", "a link keeps the list")
    eq(#st.trail, 1)
    eq(st.trail[1].id, 1234)
    eq(ListTable().origin.id, 1234, "where the path began is outlined")
    P.Back()
    st = P._State()
    eq(st.id, 1234)
    eq(st.tab, "drops", "the tab")
    eq(P.UnfoldedRow().itemId, open.itemId, "the statistics")
    P.Forward()
    eq(P._State().type, "item")
    eq(next(ns.errors or {}), nil, "no errors")
end)

test("a right click has the same menu for rows, with the drop rate where there is one", function()
    local _, ns = PageEnv()
    ns.db.settings.farming = true
    ns.Page.Show({ type = "source", id = 1234, tab = "drops" })
    local menu = RowMenu(ns, 1)
    for _, label in ipairs({ "Open page", "Show on map", "Take me there", "Create goal", "Scan AH", "Link in chat" }) do
        ok(menu[label], label)
    end
    local posted
    ns.Luck.Post = function(text) posted = text end
    menu["Post drop rate to chat"]()
    ok(posted and posted:find("Kobold", 1, true), tostring(posted))
    local id = ns.Page._State().rows[1].itemId
    menu["Open page"]()
    eq(ns.Page._State().id, id)
    ns.db.settings.farming = false
    ns.db.settings.selfFound = "on"
    local labels = {}
    for _, e in ipairs(ns.RowMenu.Entries("item", id)) do
        labels[e.label] = true
    end
    ok(not labels["Create goal"] and not labels["Scan AH"], "nothing about farming and the auction house")
end)

test("the search box shows its results in the list; back to the list", function()
    local _, ns = PageEnv()
    local P = ns.Page
    ns.Browser.SetBagsOnly(false)
    ns.Browser.Toggle("sources")
    ok(#P.Search("kobold") > 0)
    eq(P.List().id, "found")
    local st = P._State()
    eq(st.left.titleText:GetText(), "Results for kobold")
    eq(st.left.tables["list:mixed"].data[1].id, 1234)
    Press(ns, "list", "Back to the list")
    eq(P.List().id, "sources")
    eq(P._State().search, "")
    -- the advanced search keeps its form
    ns.SearchPage.Show("npcs")
    ok(P._State().panel:find("search:", 1, true), "the form")
    P.Show({ type = "source", id = 1234 }, "list")
    eq(P.List().type, "search", "the results stay")
    eq(P.Frame().panel:IsShown(), false)
    eq(P.Frame().close:GetText(), "Filters")
    P.CloseEntry()
    eq(P._State().panel, "search:npcs", "the form is back")
    eq(next(ns.errors or {}), nil, "no errors")
end)

-- A client that has loaded nothing but item 100: `asked` = what it is made to load.
local function UnloadedItems(fn)
    local asked, env = {}, false
    local function Ask(id) asked[id] = true end
    local function Loaded(id) return env and env.items[id] ~= nil end
    local info = function(id)
        local it = env and env.items[id]
        if it then return it.name, "|Hitem:" .. id .. "|h", it.quality or 1, it.ilvl or 1, 1, "", "", 1, it.equipLoc end
        Ask(id)
    end
    WithGlobals({
        C_Item = {
            IsItemDataCachedByID = Loaded,
            GetItemInfo = info,
            RequestLoadItemDataByID = Ask,
        },
    }, function()
        env = Env()
        local ns = Stub.Boot(ROOT, env)
        env.items = { [100] = env.items[100] }
        local mob = ns.Store.EnsureSource(116, "Bandit", "mob")
        mob.kills, mob.attempts, mob.lb = 10, 10, 10
        for id = 1001, 1500 do
            mob.loot[id] = { d = 1, q = 1 }
            ns.db.items[id] = { n = "Sword " .. id, ql = 2, il = 20, dv = ns.Items.VERSION, bd = 1 }
        end
        ns.Store.indexDirty = true
        fn(ns, asked, env)
        eq(next(ns.errors or {}), nil, "no errors")
    end)
end

test("searches do not make the client load every item, only the rows on screen", function()
    UnloadedItems(function(ns, asked)
        local function Search(what, fn)
            for id in pairs(asked) do
                asked[id] = nil
            end
            fn()
            Advance(ns, 3)
            ok(#ns.Page.Sides.left.shown.rows >= 200, what .. ": found")
            ok(#ns.Keys(asked) < 40, what .. ": " .. #ns.Keys(asked) .. " items loaded")
        end
        Search("quick search", function() ns.Page.Search("sword") end)
        Search("by name", function() ns.SearchPage.Show("items", { name = "sword" }) end)
        Search("by quality", function() ns.SearchPage.Show("items", { quality = 2 }) end)
        Search("by level", function() ns.SearchPage.Show("items", { ilvlMin = 10, ilvlMax = 30 }) end)
        ns.Browser.SetBagsOnly(false)
        Search("the item list", function() ns.Browser.Toggle("items") end)
        eq(ns.quiet, false)
    end)
end)

test("a search loads the items nobody has facts for, and they join the results", function()
    UnloadedItems(function(ns, asked, env)
        ns.db.items[1500].ql = nil
        ns.db.items[1499].ql, ns.db.items[1499].il = nil, 90
        ns.SearchPage.Show("items", { quality = 2, ilvlMax = 30 })
        Advance(ns, 1)
        eq(ns.SearchPage._State().total.items, 498)
        ok(
            ns.Page._State().sub:find("1 not loaded yet", 1, true),
            ns.Page._State().sub .. ": the other is no match anyway"
        )
        env.items[1500] = { name = "Sword 1500", quality = 3, ilvl = 20 }
        ns.Dispatch("ITEM_DATA_LOAD_RESULT", 1500, true)
        Advance(ns, 4)
        eq(ns.SearchPage._State().total.items, 499)
        ok(#ns.Keys(asked) < 40)
    end)
end)

test("a row on screen gets the client's name once the item is loaded", function()
    UnloadedItems(function(ns, _, env)
        local r = { type = "item", id = 1001, label = "Sword 1001", name = "sword 1001" }
        ns.Page.ItemRowIcon(r)
        env.items[1001] = { name = "Schwert" }
        ns.Dispatch("GET_ITEM_INFO_RECEIVED", 1001, true)
        eq(r.name, "schwert")
        ok(r.label:find("Schwert"))
    end)
end)

test("the search box searches in the background; Enter opens the first hit when it is done", function()
    local _, ns = PageEnv()
    local P = ns.Page
    P.Show({ type = "list", id = "sources" })
    local clock, now = _G.debugprofilestop, 0
    _G.debugprofilestop = function() -- a client so slow that every look at the clock ends the frame's share
        now = now + 5
        return now
    end
    local search = ns.Lookup.Search
    ns.Lookup.Search = function(...)
        for _ = 1, 5 do
            ns.Yield(64)
        end
        return search(...)
    end
    P.Frame().search:SetText("kobold")
    P.Frame().search:GetScript("OnEnterPressed")(P.Frame().search)
    eq(P.List().id, "found")
    eq(P._State().left.header.sub, "Searching...")
    eq(P.EntryShown(), nil)
    Advance(ns, 2)
    eq(P.EntryShown().id, 1234, "opened when found")
    ok(P._State().left.header.sub ~= "Searching...")
    -- left before it was done: nothing opens
    P.Search("linen", function() error("must not be called") end)
    P.Show({ type = "list", id = "sources" })
    Advance(ns, 2)
    eq(P.List().id, "sources")
    _G.debugprofilestop = clock
    eq(next(ns.errors or {}), nil, "no errors")
end)

test("the window opens with the items; the pages opened last are a tab of the list", function()
    local _, ns = PageEnv()
    local P = ns.Page
    P.Toggle()
    eq(P.List().id, "items")
    P.Hide()
    P.Open({ type = "item", id = 100 })
    eq(P._State().left.shown.id, "recent", "opened from outside: the pages opened last")
    P.Show({ type = "source", id = 1234 })
    P.Show({ type = "item", id = 100 })
    eq(#ns.db.recent, 2, "each page once")
    eq(ns.db.recent[1].id, 100, "newest first")
    local again = Stub.Boot(ROOT, Env({ saved = ns.db }))
    eq(#again.db.recent, 2, "kept")
    eq(next(ns.errors or {}), nil, "no errors")
end)

test("popup menus lie above the window; a click elsewhere closes them", function()
    local _, ns = PageEnv()
    local W = ns.Widgets
    local anchor = CreateFrame("Button")
    local over = false
    anchor.IsMouseOver = function() return over end
    local menu = W.Menu(anchor, { { label = "One" }, { label = "Two", checked = true } }, true)
    menu.IsMouseOver = function() return false end
    ok(menu:IsShown())
    over = true
    ns.Dispatch("GLOBAL_MOUSE_DOWN", "LeftButton")
    ok(menu:IsShown(), "its button closes it with its own click")
    over = false
    ns.Dispatch("GLOBAL_MOUSE_DOWN", "LeftButton")
    ok(not menu:IsShown())
end)

test("the item list has two lines: the name, then type and best source", function()
    local _, ns = PageEnv()
    local cols = ns.Page.types.list.Columns["list:items"]
    ok(cols[1].sub and cols[2].headOnly, "the source is under the name")
    eq(cols[1].sub({ id = 100, subclass = "Cloth", best = "Kobold (20.0%)" }), "Cloth · Kobold (20.0%)")
    eq(cols[1].sub({ id = 100, subclass = false, best = "" }), "")
    ns.Browser.Toggle("items")
    local tables = ns.Page._State().left.tables
    eq((tables["list:items"] or tables["list:items:farm"]).rowH, ns.Page.ROW2_H)
end)

-- Items of the wishlist's lists as "label:id,id label:id".
local function WishText(groups)
    local out = {}
    for _, g in ipairs(groups) do
        if #g.items > 0 then out[#out + 1] = g.label .. ":" .. table.concat(g.items, ",") end
    end
    return table.concat(out, " ")
end

local function WishlistEnv()
    local env = Env()
    -- id = { equip location, class }
    local instant = {
        [1] = { "INVTYPE_HEAD", 4 },
        [2] = { "INVTYPE_HEAD", 4 },
        [3] = { "INVTYPE_2HWEAPON", 2 },
        [4] = { "INVTYPE_ROBE", 4 },
        [5] = { "INVTYPE_HEAD", 4 },
        [11] = { "INVTYPE_NON_EQUIP_IGNORE", 7 },
        [12] = { "", 9 },
        [13] = { "", 5 },
        [14] = { "", 15 },
        [15] = { "INVTYPE_BAG", 1 },
    }
    for id in pairs(instant) do
        env.items[id] = { name = "Item " .. id }
    end
    _G.C_Item = {
        GetItemInfoInstant = function(id)
            local i = instant[id]
            if i then return id, "", "", i[1], 1, i[2], 0 end
        end,
    }
    return env
end

test("wishlist: groups by slot and item class in the player's order", function()
    local ns = Stub.Boot(ROOT, WishlistEnv())
    local WL = ns.Wishlist
    for _, id in ipairs({ 3, 1, 14, 2, 11, 4, 12, 13, 5, 15, 999 }) do
        WL.Toggle(id)
    end
    eq(WishText(WL.Slots()), "head:1,2,5 chest:4 weaponmainhand:3")
    eq(WishText(WL.Others()), "Trade goods:11,13 Recipe:12 Container:15 Other:14,999", "unknown items are listed too")
    WL.Move(5, 1)
    eq(WishText(WL.Slots()), "head:5,1,2 chest:4 weaponmainhand:3")
    WL.Move(5)
    eq(WishText(WL.Slots()), "head:1,2,5 chest:4 weaponmainhand:3", "without a target: behind the others")
    WL.Move(2, 2)
    WL.Move(777, 1)
    eq(WL.Count(), 11, "nothing lost or added")
    WL.Toggle(1)
    eq(WL.Has(1), false)
    eq(WishText(WL.Slots()), "head:2,5 chest:4 weaponmainhand:3")
end)

test("wishlist: the star on the item page, the section's lists and dragging", function()
    local ns = Stub.Boot(ROOT, WishlistEnv())
    local P, WL, PW = ns.Page, ns.Wishlist, ns.PageWishlist
    local function Click(fr) fr:GetScript("OnClick")(fr, "LeftButton") end
    P.Open({ type = "item", id = 1 })
    local star = P.Frame().star
    ok(star:IsShown())
    eq(star.on, false)
    Click(star)
    eq(star.on, true)
    ok(WL.Has(1))
    Click(star)
    eq(WL.Has(1), false, "a second click takes it off")
    P.Open({ type = "zone", id = 1429 })
    eq(star:IsShown(), false, "items only")

    for _, id in ipairs({ 1, 2, 5, 4, 11, 12 }) do
        WL.Toggle(id)
    end
    P.Show({ type = "wishlist", id = "all" })
    eq(P._State().section, "wishlist")
    local function Rows()
        local out = {}
        for _, row in ipairs(PW.list.rows) do
            if row:IsShown() then out[#out + 1] = row.itemId end
        end
        return table.concat(out, ",")
    end
    local function Slot(key, choice)
        for _, button in ipairs(PW.panel.slots) do
            if button.key == key and button.choice == (choice or 1) then return button end
        end
    end
    eq(#PW.panel.slots, 19, "the slots of the character panel")
    eq(Rows(), "1,2,5,11,12", "the first slot with items, then what is not worn")
    eq(Slot("INVTYPE_HEAD").itemId, 1)
    eq(Slot("INVTYPE_HEAD").count:GetText(), 3)
    ok(Slot("INVTYPE_HEAD").mark:IsShown())
    eq(Slot("INVTYPE_NECK").itemId, false)

    -- dragging: the list's top is at 1000
    local y = 0
    _G.GetCursorPosition = function() return 0, y end
    _G.UIParent.GetEffectiveScale = function() return 1 end
    PW.list.child.GetTop = function() return 1000 end
    PW.list.child.GetEffectiveScale = function() return 1 end
    local function Drag(i, depth)
        local row = PW.list.rows[i]
        y = 1000 - depth
        row:GetScript("OnDragStart")(row)
        PW.list:GetScript("OnUpdate")(PW.list)
        ok(PW.list.marker:IsShown())
        row:GetScript("OnDragStop")(row)
        eq(PW.list.marker:IsShown(), false)
    end
    Drag(3, PW.list.rows[1].y + 1)
    eq(Rows(), "5,1,2,11,12", "to the top")
    eq(Slot("INVTYPE_HEAD").itemId, 5, "the panel shows the new first choice")
    Drag(1, PW.list.rows[2].y + 30)
    eq(Rows(), "1,5,2,11,12", "between the others")
    Drag(1, 5000)
    eq(Rows(), "5,2,1,11,12", "below the list: the last of its slot")
    Drag(4, 0)
    eq(Rows(), "5,2,1,11,12", "an item stays in its group")

    -- a click opens the item over the lists; a slot brings them back
    Click(PW.list.rows[2])
    eq(P.EntryShown().id, 2)
    eq(P.List().type, "wishlist")
    eq(P.Frame().close:GetText(), "Close")
    Click(star)
    eq(Slot("INVTYPE_HEAD").count:GetText(), 2, "the star updates the panel beside it")
    Click(Slot("INVTYPE_CHEST"))
    eq(P.EntryShown(), nil)
    ok(P.Frame().panel:IsShown())
    eq(Rows(), "4,11,12")
    ok(Slot("INVTYPE_CHEST").mark:IsShown())
    eq(Slot("INVTYPE_HEAD").mark:IsShown(), false)
    Click(Slot("INVTYPE_NECK"))
    eq(Rows(), "11,12", "an empty slot can be selected")
    ok(PW.list.notes[1]:IsShown())
    local menu = {}
    for _, e in ipairs(ns.RowMenu.Entries("item", 5)) do
        menu[e.label] = e.fn
    end
    menu["Remove from wishlist"]()
    eq(Slot("INVTYPE_HEAD").itemId, 1)
    eq(next(ns.errors or {}), nil, "no errors")
end)

test("wishlist: the character wears the first item of each slot", function()
    local ns = Stub.Boot(ROOT, WishlistEnv())
    local WL = ns.Wishlist
    for _, id in ipairs({ 1, 2, 4, 3, 11 }) do
        WL.Toggle(id)
    end
    ns.Page.Show({ type = "wishlist", id = "all" })
    local dresser = ns.PageWishlist.panel.dresser
    local model, worn, answer = dresser.model, {}, 0
    model.Undress = function() worn = {} end
    model.TryOn = function(_, link, hand)
        worn[#worn + 1] = link .. (hand or "")
        return answer
    end
    local function Worn() return table.concat(worn, " ") end
    eq(Worn(), "", "nothing before the model has loaded")
    model:GetScript("OnModelLoaded")(model)
    eq(Worn(), "item:1 item:4 item:3MAINHANDSLOT")
    worn = {}
    model:GetScript("OnModelLoaded")(model)
    eq(Worn(), "", "a load nobody asked for dresses nobody")
    Advance(ns, 1)
    eq(Worn(), "item:1 item:4 item:3MAINHANDSLOT", "dressed again until the model has settled")
    answer = 3
    WL.Move(2, 1)
    eq(Worn(), "item:2 item:4 item:3MAINHANDSLOT", "the new first choice at once")
    worn, answer = {}, 0
    Advance(ns, 2)
    eq(Worn(), "item:2 item:4 item:3MAINHANDSLOT", "put on again while the client was loading it")
    worn = {}
    Advance(ns, 3)
    eq(Worn(), "", "and only then")
    dresser:GetScript("OnHide")(dresser)
    dresser:GetScript("OnShow")(dresser)
    Advance(ns, 4)
    eq(Worn(), "item:2 item:4 item:3MAINHANDSLOT", "shown again, also without a report of the load")
    ok(#ns.Dresser.Diagnose() == 6)
end)

test("wishlist: a slot takes any number of items", function()
    local ns = Stub.Boot(ROOT, WishlistEnv())
    ns.Store.ItemFact = function(_, field) return field == "eq" and "INVTYPE_HEAD" or nil end
    for id = 101, 112 do
        ns.Wishlist.Toggle(id)
    end
    ns.Page.Show({ type = "wishlist", id = "all" })
    local PW, shown = ns.PageWishlist, 0
    for _, row in ipairs(PW.list.rows) do
        if row:IsShown() then shown = shown + 1 end
    end
    eq(shown, 12, "all of them are listed")
    eq(PW.panel.slots[1].count:GetText(), 12)
end)

test("wishlist: what the hands hold", function()
    local env = WishlistEnv()
    local ns = Stub.Boot(ROOT, env)
    local eqs = { [21] = "INVTYPE_WEAPON", [22] = "INVTYPE_SHIELD", [23] = "INVTYPE_RANGED", [24] = "INVTYPE_2HWEAPON" }
    ns.Store.ItemFact = function(id, field) return field == "eq" and eqs[id] or nil end
    local function Held(...)
        ns.db.wishlist = { ... }
        local out = {}
        for i, piece in ipairs(ns.Wishlist.Outfit(ns.Wishlist.Slots())) do
            out[i] = piece.id
        end
        return table.concat(out, ",")
    end
    eq(Held(23, 22, 21), "21,22", "no bow beside weapon and shield")
    eq(Held(24, 22, 23), "24", "a two-handed weapon takes both hands")
    eq(Held(23), "23")
end)

test("the results of the advanced search have two lines", function()
    local ns = Stub.Boot(ROOT, Env())
    for _, colset in ipairs({ "search:items", "search:items:me", "search:npcs", "search:quests" }) do
        local cols = ns.Page.types.search.Columns[colset]
        ok(cols[1].sub, colset)
        for i = 2, #cols do
            eq(cols[i].headOnly or false, i <= cols[1].span, colset .. " column " .. i)
        end
    end
    local name = ns.Page.types.search.Columns["search:items"][1]
    eq(name.sub({ kindText = "Head", subText = "Cloth" }), "Head · Cloth")
    eq(name.marks({ quality = 3 }), 3)
end)

test("the lists of 'What it is for' and 'Where to get it' have two lines", function()
    local _, ns = PageEnv()
    local cols = ns.PageItem.Columns
    for _, colset in ipairs({ "recipe", "items", "currency", "quest", "sources", "known", "vendor", "taught", "learn" }) do
        ok(cols[colset][1].sub, colset)
        for i = 2, cols[colset][1].span do
            ok(cols[colset][i].headOnly, colset .. ": the name's line covers only columns without cells")
        end
    end
    eq(cols.recipe[1].sub({ pfName = "Tailoring", reagents = "2x Linen Cloth" }), "Tailoring · 2x Linen Cloth")
    eq(cols.quest[1].sub({ roleText = "Required" }), "Required")
    ns.db.recipes[2996] = { pf = "tailoring", mn = 1, mx = 1, r = { [100] = 2 } }
    ns.Crafting.indexDirty = true
    ns.Fire("DATA_CHANGED")
    Advance(ns, 4) -- the indexes are rebuilt by a job
    ns.Page.Show({ type = "item", id = 100, tab = "reagent" })
    eq(ns.Page._State().table.rowH, ns.Page.ROW2_H)
    Unfold(ns, 1)
    local block = ns.Page._State().right.foldFacts
    eq(block.used.head, 1, "the unfolded recipe shows the product's icon")
    eq(block.used.picture, 1, "and one per reagent")
    eq(block.pools.button[1].row.itemId, 100, "a reagent is a link")
    ns.Page.Show({ type = "source", id = 1234, tab = "drops" })
    eq(ns.Page._State().table.rowH, ns.Page.ROW2_H)
    eq(next(ns.errors or {}), nil, "no errors")
end)

test("the logo ships with the addon and is its icon in the client's lists", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    local file = io.open((ns.LOGO:gsub("^Interface\\AddOns\\[^\\]+\\", ""):gsub("\\", "/")) .. ".tga", "rb")
    ok(file, ns.LOGO)
    file:close()
    ok(
        io.open("WorldCodex.toc")
            :read("*a")
            :find("## IconTexture: " .. ns.LOGO:gsub("AddOns\\[^\\]+", "AddOns\\WorldCodex"), 1, true)
    )
end)

test("page tabs are grouped by question, the tabs of a group are buttons on the page", function()
    local _, ns = PageEnv()
    ns.Page.Show({ type = "item", id = 100, tab = "drop" })
    local st = ns.Page._State()
    eq(st.groups[1].id, "tab:overview")
    eq(st.groups[2].id, "get")
    ok(#st.groups[2].tabs >= 3, "drops, gathering and quests in one group")
    eq(st.tab, "drop")
    local gather
    for label in pairs(Buttons(ns, "tabs")) do
        if label:find("^Gather") then gather = label end
    end
    ok(gather, "a button for the gathering tab")
    Press(ns, "tabs", gather)
    eq(ns.Page._State().tab, "gather")
    ns.Browser.Toggle("items")
    eq(next(ns.Page._State().left.groups or {}), nil, "lists have none")
    eq(next(ns.errors or {}), nil, "no errors")
end)

test("a row of buttons keeps what does not fit in a menu; every button of the page before is hidden", function()
    local _, ns = PageEnv()
    ns.db.settings.farming = true
    ns.Page.Show({ type = "item", id = 100 })
    local before = Buttons(ns, "page")
    ok(before["Show on map"], "a button before the goal button")
    ns.Page.Show({ type = "faction", id = 72 })
    ok(not Buttons(ns, "page")["Show on map"], "gone with its page")
    local long = {}
    for i = 1, 8 do
        long[i] = { label = "Action " .. i, width = 100, fn = function() end }
    end
    local get = ns.Page.types.faction.Actions
    ns.Page.types.faction.Actions = function() return long end
    ns.Page.Refresh()
    ns.Page.types.faction.Actions = get
    local shown, pool = Buttons(ns, "page")
    ok(shown["Action 1"] and not shown["Action 8"])
    eq(pool.rest[#pool.rest].label, "Action 8")
    ok(pool.more:IsShown(), "the menu button")
end)

-- Westfall and Elwynn in the Eastern Kingdoms, Durotar in Kalimdor, both on the world map; areas are
-- found by their x. world = false: a client without a world map.
local function WorldMaps(env, world)
    local INFO = {
        [947] = { mapID = 947, name = "Azeroth", mapType = 1, parentMapID = 946 },
        [946] = { mapID = 946, name = "Cosmic", mapType = 0, parentMapID = 0 },
        [1414] = { mapID = 1414, name = "Kalimdor", mapType = 2, parentMapID = 947 },
        [1415] = { mapID = 1415, name = "Eastern Kingdoms", mapType = 2, parentMapID = 947 },
        [1411] = { mapID = 1411, name = "Durotar", mapType = 3, parentMapID = 1414 },
        [1429] = { mapID = 1429, name = "Elwynn Forest", mapType = 3, parentMapID = 1415 },
        [1436] = { mapID = 1436, name = "Westfall", mapType = 3, parentMapID = 1415 },
        [9001] = { mapID = 9001, name = "Jangolode Mine", mapType = 5, parentMapID = 1436 },
    }
    local art = { [1414] = true, [1415] = true, [1411] = true, [1429] = true, [1436] = true, [947] = world ~= false }
    local under = { [947] = { 1414, 1415 }, [1415] = { 9001, 1429 }, [1414] = { 1411, 1411 } }
    env.cMap = {
        GetMapInfo = function(id) return INFO[id] end,
        GetMapInfoAtPosition = function(map, x)
            local list = under[map]
            return list and x > 0.2 and INFO[x < 0.5 and list[1] or list[2]] or INFO[map]
        end,
        GetMapArtLayers = function(map)
            if not art[map] then return nil end
            return { { layerWidth = 1000, layerHeight = 500, tileWidth = 500, tileHeight = 500 } }
        end,
        GetMapArtLayerTextures = function() return { 1, 2 } end,
        GetMapHighlightInfoAtPosition = function()
            env.highlights = (env.highlights or 0) + 1
            return 77, nil, 1, 1, 0.1, 0.2, 0.35, 0.7
        end,
    }
    env.map, env.pos = 1436, { 0.5, 0.5 }
    local ns = Stub.Boot(ROOT, env)
    local function Seed(key, name, kind, map, cell)
        local rec = ns.Store.EnsureSource(key, name, kind)
        rec.lb, rec.attempts, rec.spawns = 5, 5, { [map] = { [cell] = 5 } }
    end
    Seed(1234, "Kobold Miner", "mob", 1436, 2020)
    Seed(5678, "Defias Bandit", "mob", 1436, 7070)
    Seed("quest:155", "The Defias Brotherhood", "quest", 1436, 5050)
    Seed(4321, "Scorpid", "mob", 1411, 3030)
    ns.Store.EnsureSource(99, "Miner Johnson", "mob").zn = { [-36] = 5 }
    ns.db.maps[-36] = "Deadmines"
    ns.Store.indexDirty = true
    ns.Fire("DATA_CHANGED")
    ns.Browser.Toggle("zones")
    local plot = ns.ZoneMap.last.plot
    plot.GetLeft, plot.GetTop = function() return 0 end, function() return 0 end
    plot.GetEffectiveScale = function() return 1 end
    local T = {}
    function T.Mouse(x)
        _G.GetCursorPosition = function() return x * plot.w, -0.5 * plot.h end
    end
    function T.Click(x, button)
        T.Mouse(x)
        plot:GetScript("OnClick")(plot, button or "LeftButton")
    end
    function T.Button(label)
        for _, row in ipairs({ ns.ZoneMap.last.page, ns.ZoneMap.last.groups, ns.ZoneMap.last.ways }) do
            for _, b in ipairs(row.buttons) do
                if b:IsShown() and b:GetText() == label then return b end
            end
        end
    end
    -- names of the pins shown, and the pin of a name
    function T.Pins()
        local names, byName = {}, {}
        for _, b in ipairs(plot.pins) do
            if b:IsShown() then
                names[#names + 1] = b.marker.name
                byName[b.marker.name] = b
            end
        end
        table.sort(names)
        return table.concat(names, ","), byName
    end
    return ns, plot, T
end

local ALL_PINS = "Defias Bandit,Kobold Miner,The Defias Brotherhood"

test("the zones are one map: the player's zone with its pins, zooming out to the world and in again", function()
    local env = Env()
    local ns, plot, T = WorldMaps(env)
    local st = ns.Page._State()
    eq(table.concat(st.tabs, ","), "map,dungeons")
    eq(plot.map, 1436, "starts where the player is")
    eq(T.Pins(), ALL_PINS)
    eq(st.wide, true, "over both pages")
    ok(not st.left.heading:IsShown() and not ns.Page.Frame().panel:IsShown())
    ok(T.Button("Open page") and T.Button("Eastern Kingdoms") and T.Button("Azeroth"), "zone page and the way out")

    T.Click(0.4, "RightButton")
    eq(plot.map, 1415, "its continent")
    eq(T.Pins(), "", "no pins there")
    T.Click(0.4, "RightButton")
    eq(plot.map, 947, "both continents")
    T.Click(0.4, "RightButton")
    eq(plot.map, 947, "the end")
    T.Click(0.3)
    eq(plot.map, 1414, "into Kalimdor")
    T.Click(0.1)
    eq(plot.map, 1414, "the sea")
    T.Click(0.3)
    eq(plot.map, 1411)
    eq(T.Pins(), "Scorpid")
    T.Button("My zone"):GetScript("OnClick")()
    eq(plot.map, 1436)
    ns.Page.Show({ type = "list", id = "zones", tab = "dungeons" })
    eq(ns.Page._State().rows[1].id, -36)
    eq(#ns.Page._State().rows, 1)
    eq(ns.Page._State().wide, false, "the list has its two pages")
    ok(ns.Page._State().left.heading:IsShown())
    eq(ns.Page.EntryShown().id, -36, "the first dungeon is open")
    eq(next(ns.errors or {}), nil, "no errors")

    -- the player walks on: the map follows the next time it is shown
    env.map = 1411
    ns.Browser.Toggle("items")
    ns.Browser.Toggle("zones")
    eq(plot.map, 1411)
    _G.GetCursorPosition = nil
end)

test("the zone map: a job draws the pins, which appear together; a filter needs no new ones", function()
    local ns, plot, T = WorldMaps(Env())
    Advance(ns, 1)
    eq(T.Pins(), ALL_PINS)
    local drawn, show = 0, ns.MapPins.ShowMarker
    ns.MapPins.ShowMarker = function(...)
        drawn = drawn + 1
        return show(...)
    end
    ns.Browser.SetFilter("defias")
    eq(T.Pins(), "Defias Bandit,The Defias Brotherhood")
    ns.Browser.SetFilter("")
    eq(T.Pins(), ALL_PINS)
    eq(drawn, 0, "the pins are still there")

    -- a client so slow that every pin takes a whole frame
    local clock = _G.debugprofilestop
    local now = 0
    _G.debugprofilestop = function()
        now = now + 5
        return now
    end
    ns.Fire("DATA_CHANGED")
    T.Click(0.4, "RightButton")
    eq(T.Pins(), "")
    T.Button("My zone"):GetScript("OnClick")()
    ok(plot.loading:IsShown(), "says that it is loading")
    local seen = {}
    for _ = 1, 40 do
        Advance(ns, 0.1)
        seen[T.Pins()] = true
    end
    _G.debugprofilestop = clock
    seen[""] = nil
    eq(next(seen), ALL_PINS, "all at once")
    eq(next(seen, ALL_PINS), nil, "never a part of them")
    ok(drawn >= 3)
    ok(not plot.loading:IsShown())
    _G.GetCursorPosition = nil
end)

test("the zone map highlights what a click opens, once per area", function()
    local env = Env()
    local _, plot, T = WorldMaps(env)
    T.Click(0.4, "RightButton")
    local before = env.highlights or 0
    plot:GetScript("OnEnter")(plot)
    plot:GetScript("OnUpdate")(plot, 0.1)
    plot:GetScript("OnUpdate")(plot, 0.1)
    eq(plot.over, 1436, "the zone, not the cave in it")
    eq(env.highlights, before + 1)
    ok(plot.hoverArt:IsShown())
    plot:GetScript("OnLeave")(plot)
    plot:GetScript("OnUpdate")(plot, 0.1)
    ok(not plot.hoverArt:IsShown(), "over a pin or outside")
    _G.GetCursorPosition = nil
end)

test("pins of the zone map: tooltip, open, filter, hide a kind", function()
    local ns, plot, T = WorldMaps(Env())
    ns.db.sources[1234].loot[100] = { d = 2, q = 2 }
    ns.Fire("DATA_CHANGED")
    local _, pins = T.Pins()
    local lines = {}
    _G.GameTooltip.AddDoubleLine = function(_, a, b) lines[#lines + 1] = tostring(a) .. " " .. tostring(b) end
    pins["Kobold Miner"]:GetScript("OnEnter")(pins["Kobold Miner"])
    _G.GameTooltip.AddDoubleLine = nil
    ok(table.concat(lines, "\n"):find("Linen Cloth.* 40.0%%"), "drops in the tooltip: " .. table.concat(lines, "\n"))
    pins["Kobold Miner"]:GetScript("OnClick")(pins["Kobold Miner"], "LeftButton")
    eq(ns.Page._State().type, "source", "a click opens the page")
    eq(ns.Page._State().wide, true, "the map stays, on the left page")
    eq(plot.half, true)
    ok(ns.Page.Frame().close:IsShown(), "Close gives the map its page back")
    eq(plot.map, 1436)
    ns.Page.Back()
    eq(plot.half, false)
    eq(ns.Page._State().wide, true)
    eq(plot.map, 1436, "back on the same map")
    eq(plot.picked, 1234, "where the pin opened stands out")
    ns.Browser.SetFilter("defias")
    eq(T.Pins(), "Defias Bandit,The Defias Brotherhood")
    ns.Browser.SetFilter("")
    T.Button("Quests (1)"):GetScript("OnClick")()
    eq(T.Pins(), "Defias Bandit,Kobold Miner")
    T.Button("Quests (1)"):GetScript("OnClick")()
    eq(T.Pins(), ALL_PINS)
    T.Button("Open page"):GetScript("OnClick")()
    eq(ns.Page._State().type, "zone", "the zone's own page")
    eq(ns.Page._State().id, 1436)
    ns.Page.Back()
    _, pins = T.Pins()
    pins["Kobold Miner"]:GetScript("OnClick")(pins["Kobold Miner"], "RightButton")
    eq(plot.map, 1415, "a right click on a pin zooms out too")
    eq(plot.picked, false)
    ok(not T.Button("Open page"), "a continent has no page")
    eq(next(ns.errors or {}), nil, "no errors")
    _G.GetCursorPosition = nil
end)

test("the zone map filters elite and rare creatures", function()
    local ns, _, T = WorldMaps(Env())
    for id, cls in pairs({ [11] = "elite", [12] = "rare", [13] = "rareelite" }) do
        local rec = ns.Store.EnsureSource(id, cls .. " mob", "mob")
        rec.lb, rec.lmin, rec.cls, rec.spawns = 5, 20, cls, { [1436] = { [id * 100 + 50] = 5 } }
    end
    ns.Store.indexDirty = true
    ns.Fire("DATA_CHANGED")
    ns.Page.Refresh()
    ok(T.Button("Creatures (2)") and T.Button("Elite creatures (1)") and T.Button("Rare creatures (2)"))
    T.Button("Rare creatures (2)"):GetScript("OnClick")(nil, "RightButton")
    eq(T.Pins(), "rare mob,rareelite mob", "only the rares")
    T.Button("Elite creatures (1)"):GetScript("OnClick")(nil, "LeftButton")
    eq(T.Pins(), "elite mob,rare mob,rareelite mob", "and the elites")
    T.Button("Elite creatures (1)"):GetScript("OnClick")(nil, "RightButton")
    eq(T.Pins(), "elite mob")
    T.Button("Elite creatures (1)"):GetScript("OnClick")(nil, "RightButton")
    eq(T.Pins(), ALL_PINS .. ",elite mob,rare mob,rareelite mob", "again: everything")
    T.Button("Elite creatures (1)"):GetScript("OnClick")(nil, "LeftButton")
    eq(T.Pins(), ALL_PINS .. ",rare mob,rareelite mob")
    eq(next(ns.errors or {}), nil, "no errors")
end)

test("the zone map covers the book, can be dragged and enlarged at the mouse", function()
    local ns, plot, T = WorldMaps(Env())
    local P, fr = ns.Page, ns.ZoneMap.last
    ok(plot.w >= P.WIDE_W and plot.h >= P.WIDE_H, "covers the book")
    for _, b in ipairs(plot.pins) do
        local x, y = plot.x + b.marker.x * plot.w, plot.y + b.marker.y * plot.h
        local seen = x > 0 and x < P.WIDE_W - fr.side:GetWidth() and y > 0 and y < P.WIDE_H
        ok(seen or not b:IsShown(), "starts with every pin in view")
    end
    local start = plot.zoom
    -- the plot's place on the screen, whose top left corner is the book's
    plot.GetLeft, plot.GetTop = function() return plot.x end, function() return -plot.y end
    local function At(x, y)
        _G.GetCursorPosition = function() return x, -y end
    end
    At(400, 300)
    local fx = (400 - plot.x) / plot.w
    plot:GetScript("OnMouseWheel")(plot, 1)
    near(plot.zoom, start * 1.25)
    near((400 - plot.x) / plot.w, fx, 1e-6, "the point under the mouse stays")
    local x, y = plot.x, plot.y
    plot:GetScript("OnMouseDown")(plot)
    plot:GetScript("OnDragStart")(plot)
    At(390, 320)
    plot:GetScript("OnUpdate")(plot, 0.1)
    near(plot.x, x - 10)
    near(plot.y, math.min(0, y + 20))
    At(9000, -9000)
    plot:GetScript("OnUpdate")(plot, 0.1)
    eq(plot.x, 0, "no gap at the left edge")
    plot:GetScript("OnDragStop")(plot)
    plot:GetScript("OnClick")(plot, "RightButton")
    eq(plot.map, 1436, "letting go is no click")
    ns.Browser.SetFilter("defias")
    near(plot.zoom, start * 1.25, 1e-6, "the filter keeps the view")
    ns.Browser.SetFilter("")
    At(400, 300)
    for _ = 1, 10 do
        plot:GetScript("OnMouseWheel")(plot, -1)
    end
    ok(plot.w <= P.WIDE_W and plot.h <= P.WIDE_H + 1e-6, "down to the whole map")
    ok(plot.x + plot.w <= P.WIDE_W - fr.side:GetWidth(), "beside the panel")
    plot:GetScript("OnMouseDown")(plot)
    T.Click(0.4, "RightButton")
    eq(plot.map, 1415)
    eq(plot.zoom, 1, "another map starts at full size")
    eq(next(ns.errors or {}), nil, "no errors")
    _G.GetCursorPosition = nil
end)

test("without a world map zooming out of a continent leads to the other one", function()
    local _, plot, T = WorldMaps(Env(), false)
    T.Click(0.4, "RightButton")
    T.Click(0.4, "RightButton")
    eq(plot.map, 1414)
    T.Click(0.4, "RightButton")
    eq(plot.map, 1415)
    _G.GetCursorPosition = nil
end)

test("the best rate of an item is not one from a single kill", function()
    local ns = Stub.Boot(ROOT, Env())
    for key, c in pairs({ [1] = { 1, 1 }, [2] = { 4, 5 }, [3] = { 10, 50 } }) do
        local rec = ns.Store.EnsureSource(key, "Mob " .. key, "mob")
        rec.lb, rec.loot[100] = c[2], { d = c[1], q = c[1] }
    end
    ns.Store.indexDirty = true
    ns.Fire("DATA_CHANGED")
    local _, highest = ns.Nav.Best(100)
    eq(highest.key, 2, "4 of 5, not 1 of 1")
end)

test("zones have their own list; the differences are a tab of My Codex", function()
    local _, ns = PageEnv()
    ns.db.sources[1234].sp = { [1429] = { [5050] = 3 } }
    ns.Store.indexDirty = true
    ns.Fire("DATA_CHANGED")
    ns.Browser.Toggle("zones")
    local st = ns.Page._State()
    eq(st.section, "zones")
    eq(st.rows[1].id, 1429)
    ns.Page.types.list.Open(st.rows[1])
    st = ns.Page._State()
    eq(st.type, "zone")
    eq(st.section, "zones")
    ns.Page.Show({ type = "kpi", id = "all", tab = "diffs" })
    st = ns.Page._State()
    eq(st.type, "compare")
    eq(st.section, "kpi")
    eq(st.tab, "diffs")
    ns.Page.Show({ type = "compare", id = "all", tab = "records" })
    eq(ns.Page._State().type, "kpi")
    eq(ns.Page._State().tab, "records")
    ns.Page.Back()
    ok(ns.Page.IsShown())
    eq(next(ns.errors or {}), nil, "no errors")
end)

-- Quest log with item objectives: quests[id] = { { "Sunscale Feather", have, need }, ... }
local function QuestLog(env, ns, quests)
    local ids = {}
    for id in pairs(quests) do
        ids[#ids + 1] = id
    end
    _G.C_QuestLog = {
        GetNumQuestLogEntries = function() return #ids, #ids end,
        GetQuestIDForLogIndex = function(i) return ids[i] end,
        GetQuestObjectives = function(id)
            local out = {}
            for i, o in ipairs(quests[id] or {}) do
                out[i] = {
                    text = string.format(env.questFormat or "%s: %d/%d", o[1], o[2], o[3]),
                    type = "item",
                    finished = o[2] >= o[3],
                    numFulfilled = o[2],
                    numRequired = o[3],
                }
            end
            return out
        end,
    }
    ns.Dispatch("QUEST_LOG_UPDATE")
end

test(
    "mob tooltip lists needed quest items first (others only with their quest), then by rarity and item level",
    function()
        local env = Env()
        env.items[300] = { name = "Kobold Ear", quality = 1, classId = 12 }
        env.items[400] = { name = "Old Sword", quality = 2, ilvl = 10 }
        env.items[401] = { name = "Shiny Sword", quality = 2, ilvl = 18 }
        env.items[402] = { name = "Epic Axe", quality = 4, ilvl = 5 }
        local ns = Stub.Boot(ROOT, env)
        local rec = ns.Store.EnsureSource(1234, "Kobold", "mob")
        rec.kills, rec.lb = 100, 100
        rec.loot[100] = { d = 90, q = 90 }
        rec.loot[300] = { d = 20, q = 20 }
        rec.loot[400] = { d = 5, q = 5 }
        rec.loot[401] = { d = 3, q = 3 }
        rec.loot[402] = { d = 1, q = 1 }
        ns.Store.indexDirty = true
        local function Tooltip()
            local lines = CaptureTooltip()
            ns.Tooltip.AddUnitLines(_G.GameTooltip, "Creature-0-1-0-1-1234-0000BBBB22")
            return table.concat(lines, "\n")
        end
        ok(not Tooltip():find("Kobold Ear", 1, true), "no quest item without its quest")
        QuestLog(env, ns, { [77] = { { "Kobold Ear", 2, 8 } } })
        local text = Tooltip()
        local function at(name) return text:find(name, 1, true) or math.huge end
        ok(at("Kobold Ear") < at("Epic Axe"), "quest item first while the quest needs it: " .. text)
        ok(at("Epic Axe") < at("Shiny Sword"), "then the highest rarity")
        ok(at("Shiny Sword") < math.huge, "then the highest item level among equal rarity")
        ok(not text:find("Linen Cloth", 1, true) and text:find("... +2", 1, true), "rest summarised")
    end
)

local FEATHER, SHARD = 5165, 5075
local function QuestEnv(extra)
    local env = Env(extra)
    env.items[FEATHER] = { name = "Sunscale Feather", classId = 12 }
    env.items[SHARD] = { name = "Blood Shard", classId = 12 }
    return env
end

local corpse = 0
local function KillAndLoot(env, ns, drops)
    corpse = corpse + 1
    local guid = string.format("Creature-0-1-0-1-3255-0000DD%04d", corpse)
    Damage(env, ns, guid, "Screecher")
    Die(env, ns, guid, "Screecher")
    local slots = {}
    for i, id in ipairs(drops) do
        slots[i] = { id = id, name = env.items[id].name, q = 1, src = { { guid, 1 } } }
    end
    if #slots == 0 then slots[1] = { id = 100, name = "Linen Cloth", q = 1, src = { { guid, 1 } } } end
    Loot(env, ns, slots)
    return guid
end

test("quest items only count attempts made while their quest is active", function()
    local env = QuestEnv()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    QuestLog(env, ns, {})
    for _ = 1, 10 do
        KillAndLoot(env, ns, {}) -- no quest
    end
    -- objective names without an item id: attempts before the first drop count too
    QuestLog(env, ns, { [880] = { { "Sunscale Feather", 0, 3 } } })
    KillAndLoot(env, ns, {})
    KillAndLoot(env, ns, {})
    eq(ns.db.sources[3255].qp["Sunscale Feather"], 2)
    KillAndLoot(env, ns, { FEATHER })
    QuestLog(env, ns, { [880] = { { "Sunscale Feather", 1, 3 } } })
    KillAndLoot(env, ns, {})
    eq(ns.db.sources[3255].qp, nil, "known now")
    eq(ns.Store.QuestState(FEATHER), "gated")
    -- all collected, then turned in: no drops possible
    QuestLog(env, ns, { [880] = { { "Sunscale Feather", 3, 3 } } })
    for _ = 1, 5 do
        KillAndLoot(env, ns, {})
    end
    QuestLog(env, ns, {})
    for _ = 1, 5 do
        KillAndLoot(env, ns, {})
    end
    local rec = ns.db.sources[3255]
    eq(rec.lb, 24)
    local d, n = ns.Store.Combined(3255, FEATHER)
    eq(d, 1)
    eq(n, 4)
    local _, linen = ns.Store.Combined(3255, 100)
    eq(linen, 24, "ordinary items count every corpse")
    local cmp = ns.Store.Compare(3255, FEATHER)
    eq(cmp.mine.n, 4)
    eq(rec.streak[FEATHER], 1, "no dry streak without the quest")
    ok(ns.Lookup.Row(3255, FEATHER).gated)
    local snap = ns.Store.ValidateSnapshot(ns.Store.Snapshot({}))
    eq(snap.src[3255].n, 24)
    eq(snap.src[3255].qb[FEATHER], 4)
    eq(snap.src[3255].l[FEATHER][1], 1)
    eq(snap.src[3255].qb[100], nil)
    local e = ns.Export.Collect({ sources = true }).sources[3255].loot[FEATHER]
    eq(e.n, 4)
    _G.C_QuestLog = nil
end)

test("quest items: newer objective format, plural names, empty and unloaded objectives", function()
    local env = QuestEnv()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local Q = ns.Quests
    eq(Q.Needed(), nil, "nothing is known without a quest log")
    eq(Q.ObjectiveName("Sunscale Feather: 3/10"), "Sunscale Feather")
    eq(Q.ObjectiveName("3/10 Sunscale Feather"), "Sunscale Feather")
    eq(Q.ObjectiveName(" : 0/10"), nil)
    eq(Q.ObjectiveName("0/10"), nil)
    eq(Q.ObjectiveName("0/10 "), nil)
    eq(Q.Match({ ["Sunscale Feathers"] = true }, "Sunscale Feather"), "Sunscale Feathers")
    local m, ambiguous = Q.Match({ ["Feathers A"] = true, ["Feathers B"] = true }, "Feather")
    eq(m, nil)
    eq(ambiguous, true)
    env.questFormat = "%s collected: %d/%d"
    QuestLog(env, ns, { [880] = { { "Sunscale Feathers", 0, 3 } } })
    KillAndLoot(env, ns, {})
    KillAndLoot(env, ns, { FEATHER })
    local d, n = ns.Store.Combined(3255, FEATHER)
    eq(d, 1)
    eq(n, 2)
    _G.C_QuestLog = nil
end)

test("quest items: a drop from before the last objective item is no drop without a quest", function()
    local env = QuestEnv()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    QuestLog(env, ns, { [880] = { { "Sunscale Feather", 2, 3 } } })
    KillAndLoot(env, ns, { FEATHER })
    QuestLog(env, ns, { [880] = { { "Sunscale Feather", 3, 3 } } })
    KillAndLoot(env, ns, { FEATHER })
    KillAndLoot(env, ns, { FEATHER })
    eq(ns.Store.QuestState(FEATHER), "gated")
    local d, n = ns.Store.Combined(3255, FEATHER)
    eq(d, 1)
    eq(n, 1)
    _G.C_QuestLog = nil
end)

test("quest class items that drop without a quest keep the full sample", function()
    local env = QuestEnv()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    QuestLog(env, ns, { [5052] = { { "Blood Shard", 0, 1 } } })
    KillAndLoot(env, ns, { SHARD })
    eq(ns.Store.QuestState(SHARD), "gated", "not known yet")
    QuestLog(env, ns, {})
    Advance(ns, 1000)
    KillAndLoot(env, ns, { SHARD })
    KillAndLoot(env, ns, {})
    KillAndLoot(env, ns, { SHARD })
    eq(ns.Store.QuestState(SHARD), "free")
    local d, n = ns.Store.Combined(3255, SHARD)
    eq(d, 3)
    eq(n, 4)
    local s = ns.Store.Snapshot({}).src[3255]
    eq(s.qb[SHARD], 4, "explicit, so the merge knows it from old uploads")
    -- ordinary materials a quest asks for are never quest items
    QuestLog(env, ns, { [1] = { { "Linen Cloth", 0, 10 } } })
    KillAndLoot(env, ns, { 100 })
    KillAndLoot(env, ns, { 100 })
    eq(ns.Store.QuestState(100), nil)
    eq(ns.db.sources[3255].qp, nil)
    _G.C_QuestLog = nil
end)

test("quest items in shared layers: records without their own count are left out", function()
    local env = QuestEnv()
    env.community = {
        version = 1,
        generated = 5,
        contributors = { xyz = 1 },
        sources = {
            [3255] = {
                nm = "Screecher",
                k = "mob",
                n = 1000,
                m = 0,
                l = { [FEATHER] = { 30, 30 } },
                qb = { [FEATHER] = 60 },
                sp = {},
            },
        },
    }
    env.saved.version = 3
    env.saved.sources = { -- recorded before quest items were counted separately
        [3255] = {
            kind = "mob",
            name = "Screecher",
            kills = 50,
            lb = 50,
            attempts = 50,
            loot = { [FEATHER] = { d = 4, q = 4 } },
        },
    }
    env.saved.items = { [FEATHER] = { n = "Sunscale Feather", src = {} } }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local d, n = ns.Store.Combined(3255, FEATHER)
    eq(d, 30)
    eq(n, 60)
    eq(ns.Store.Compare(3255, FEATHER).mine.n, 0, "the old own numbers say nothing")
    ns.db.settings.useCommunity = false
    ns.Fire("SETTINGS_CHANGED", "useCommunity")
    d, n = ns.Store.Combined(3255, FEATHER)
    eq(d, 4)
    eq(n, 50, "nobody knows it as a quest item")
    local bad = ns.Store.ValidateSnapshot({
        v = 1,
        uid = "x",
        src = { [1] = { n = 10, l = { [7] = { 5, 5 } }, qb = { [7] = 3, [8] = 99, x = 1 } } },
    })
    eq(bad.src[1].l[7], nil, "more drops than attempts")
    eq(bad.src[1].qb[7], 3)
    eq(bad.src[1].qb[8], nil, "more than the source's attempts")
end)

local function QuestUI(env, q)
    _G.GetQuestID = function() return q.id end
    _G.GetTitleText = function() return q.title end
    _G.GetNumQuestRewards = function() return #q.rewards end
    _G.GetNumQuestChoices = function() return #q.choices end
    local function list(kind) return kind == "reward" and q.rewards or q.choices end
    _G.GetQuestItemLink = function(kind, i)
        local r = list(kind)[i]
        return "|cffffffff|Hitem:" .. r.id .. "::|h[" .. r.name .. "]|h|r"
    end
    _G.GetQuestItemInfo = function(kind, i)
        local r = list(kind)[i]
        return r.name, 0, r.q
    end
    _G.QuestIsDaily = function() return q.daily or false end
    _G.C_QuestLog = { IsQuestFlaggedCompleted = function(id) return env.completed and env.completed[id] or false end }
    env.units.npc = { name = q.giver }
end

local function ClearQuestUI()
    for _, k in ipairs({
        "GetQuestID",
        "GetTitleText",
        "GetNumQuestRewards",
        "GetNumQuestChoices",
        "GetQuestItemLink",
        "GetQuestItemInfo",
        "QuestIsDaily",
        "C_QuestLog",
    }) do
        _G[k] = nil
    end
end

test("quest rewards are recorded as a source with giver location", function()
    local env = Env({ completed = {} })
    env.items[300] = { name = "Defias Boots", sell = 200 }
    env.items[301] = { name = "Militia Gloves", sell = 150 }
    QuestUI(env, {
        id = 155,
        title = "The Defias Brotherhood",
        giver = "Gryan Stoutmantle",
        rewards = { { id = 100, name = "Linen Cloth", q = 3 } },
        choices = { { id = 300, name = "Defias Boots", q = 1 }, { id = 301, name = "Militia Gloves", q = 1 } },
    })
    local ns = Stub.Boot(ROOT, env)
    local got, money = {}, 0
    ns.On("RECEIVED", function(id, q) got[id] = q end)
    ns.On("MONEY", function(c) money = money + c end)
    env.pos = { 0.56, 0.47 }
    ns.Dispatch("QUEST_DETAIL")
    ns.Dispatch("QUEST_ACCEPTED", 155)
    env.pos = { 0.10, 0.10 }
    ns.Dispatch("QUEST_COMPLETE")
    ns.Dispatch("QUEST_TURNED_IN", 155, 1000, 2500)
    ns.Dispatch("CHAT_MSG_LOOT", "You receive item: |cffffffff|Hitem:300::|h[Defias Boots]|h|r.")
    ns.Dispatch("CHAT_MSG_LOOT", "You receive item: |cffffffff|Hitem:100::|h[Linen Cloth]|h|rx3.")
    local rec = ns.db.sources["quest:155"]
    ok(rec, "quest source")
    eq(rec.kind, "quest")
    eq(rec.name, "The Defias Brotherhood")
    eq(rec.giver, "Gryan Stoutmantle")
    eq(rec.attempts, 1)
    eq(rec.loot[100].q, 3)
    ok(rec.choice[300] and rec.choice[301], "choice rewards flagged")
    eq(rec.choice[100], nil, "fixed reward not a choice")
    eq(rec.money, 2500)
    eq(money, 2500, "quest gold counted as income")
    eq(got[300], 1)
    eq(got[100], 3)
    local _, vendorValue = ns.Report.SourceValue("quest:155")
    eq(vendorValue, 3 * ns.Prices.Vendor(100) + 200 + 2500, "only the best choice reward counts")
    local spot = ns.Nav.Hotspots("quest:155")[1]
    ok(math.abs(spot.x - 0.565) < 0.01 and math.abs(spot.y - 0.475) < 0.01, "accept location used, not turn-in")
    local fastest = ns.Nav.Best(300)
    eq(fastest.key, "quest:155")
    ok(ns.Nav.Label(fastest):find("choice"), "labelled as choice")
    ok(ns.Tooltip, "tooltip module loaded")
    env.completed[155] = true
    local after, _, list = ns.Nav.Best(300)
    eq(after, nil, "finished one-time quest not suggested")
    eq(#list, 1, "but still listed")
    ok(ns.Nav.Label(list[1]):find("done"))
    ok(ns.Report.ItemDetail(300):find("Quest: The Defias Brotherhood"), "shown in item details")
    ClearQuestUI()
end)

test("quest level from the quest log is recorded and shared like a mob level", function()
    local env = Env({ completed = {} })
    QuestUI(env, { id = 155, title = "The Defias Brotherhood", giver = "Gryan", rewards = {}, choices = {} })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    _G.C_QuestLog.GetLogIndexForQuestID = function(id) return id == 155 and 3 or nil end
    _G.C_QuestLog.GetInfo = function(i) return i == 3 and { questID = 155, level = 18 } or nil end
    ns.Dispatch("QUEST_DETAIL")
    ns.Dispatch("QUEST_ACCEPTED", 155)
    _G.C_QuestLog.GetInfo = function() return nil end -- gone from the log at the turn-in
    ns.Dispatch("QUEST_COMPLETE")
    ns.Dispatch("QUEST_TURNED_IN", 155, 0, 0)
    local rec = ns.db.sources["quest:155"]
    eq(rec.lmin, 18)
    eq(rec.lmax, 18)
    eq(ns.Store.Snapshot().src["quest:155"].lv[1], 18, "shared as lv")
    ClearQuestUI()
end)

local function SearchData(env)
    env.items[300] = {
        name = "Defias Boots",
        quality = 2,
        ilvl = 22,
        req = 17,
        classId = 4,
        subclassId = 2,
        equipLoc = "INVTYPE_FEET",
    }
    env.items[301] =
        { name = "Militia Dagger", quality = 1, ilvl = 8, req = 3, classId = 2, equipLoc = "INVTYPE_WEAPON" }
    env.items[302] = { name = "Smite's Mighty Hammer", quality = 3, ilvl = 24, req = 18, classId = 2 }
    env.items[302].equipLoc = "INVTYPE_2HWEAPON"
    env.cMap = { GetMapInfo = function(id) return { name = id == 1436 and "Westfall" or ("Map" .. id) } end }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local kobold = SeedKobold(ns, 40, 8)
    kobold.lmin, kobold.lmax = 5, 7
    local defias = ns.Store.EnsureSource(116, "Defias Bandit", "mob")
    defias.kills, defias.attempts, defias.lb = 10, 10, 10
    defias.lmin, defias.lmax, defias.cls = 15, 16, "elite"
    defias.loot[300] = { d = 1, q = 1 }
    ns.Store.AddSpawn(defias, 1436, 0.4, 0.5)
    -- the name the client gives, not the one saved in another language
    ns.db.maps[1436] = "Westfall (alt)"
    ns.db.vendors[777] = { nm = "Innkeeper Farley", i = { [301] = { p = 5 } } }
    ns.db.npcs[777] = { nm = "Innkeeper Farley", lv = { 30, 30 }, r = "friendly", f = { vendor = true, gossip = true } }
    ns.db.items[302] = { st = { ITEM_MOD_STRENGTH_SHORT = 11, ITEM_MOD_STAMINA_SHORT = 4 }, dv = 1 }
    ns.db.items[300] = { st = { ITEM_MOD_STAMINA_SHORT = 3 }, dv = 1 }
    local q = ns.Store.EnsureSource("quest:155", "The Defias Brotherhood", "quest")
    q.attempts, q.gid, q.lmin, q.lmax, q.rep = 1, 777, 18, 18, nil
    q.loot[302] = { d = 1, q = 1 }
    local d = ns.Store.EnsureSource("quest:200", "Kobold Candles", "quest")
    d.attempts, d.lmin, d.lmax, d.rep = 1, 6, 6, "daily"
    ns.Store.indexDirty, ns.Vendors.indexDirty = true, true
    ns.Fire("DATA_CHANGED", "test")
    return ns
end

local function Ids(rows)
    local out = {}
    for _, r in ipairs(rows) do
        out[#out + 1] = tostring(r.id)
    end
    return table.concat(out, ",")
end

test("advanced search finds items by quality, level, slot, stat, item set and origin", function()
    local env = Env()
    local ns = SearchData(env)
    local S = ns.Search
    eq(Ids(S.Run("items", { quality = 2 })), "302,300", "uncommon or better, highest item level first")
    eq(Ids(S.Run("items", { ilvlMin = "20", ilvlMax = "23" })), "300")
    eq(Ids(S.Run("items", { reqMax = "5", class = 2 })), "301")
    eq(Ids(S.Run("items", { slot = "INVTYPE_FEET" })), "300")
    local names = { [4] = { [1] = "Cloth", [2] = "Leather" }, [2] = { [15] = "Daggers" } }
    _G.C_Item = { GetItemSubClassInfo = function(c, sub) return names[c] and names[c][sub] end }
    eq(Ids(S.Run("items", { subclass = "4:2" })), "300", "leather armour")
    eq(#S.Run("items", { subclass = "4:1" }), 0, "no cloth")
    eq(#S.Run("items", { subclass = "2:2" }), 0, "subtype includes the class")
    eq(S.Run("items", { subclass = "4:2" })[1].subText, "Leather", "armour type for the column")
    local opts = S.Subclasses({ class = 4 })
    eq(opts[2][1], "4:2")
    eq(opts[2][2], "Leather", "names of the chosen class only")
    ok(#S.Subclasses({}) > #opts, "armour and weapon types without a class")
    _G.C_Item = nil
    eq(Ids(S.Run("items", { stat = "ITEM_MOD_STAMINA_SHORT" })), "302,300")
    eq(Ids(S.Run("items", { stat = "ITEM_MOD_STAMINA_SHORT", statMin = "4" })), "302")
    eq(Ids(S.Run("items", { origin = "mob" })), "300,100", "dropped by mobs")
    eq(Ids(S.Run("items", { origin = "vendor" })), "301")
    eq(Ids(S.Run("items", { origin = "quest" })), "302")
    eq(Ids(S.Run("items", { name = "defias", origin = "mob" })), "300")
    eq(#S.Run("items", { slot = "INVTYPE_HEAD" }), 0)
    ns.db.sets[81] = { n = "Defias Leather" }
    ns.db.items[300].set = 81
    ns.db.meta.rev = ns.db.meta.rev + 1
    eq(Ids(S.Run("items", { set = "defias le" })), "300", "item set by name, own pieces")
    eq(#S.Run("items", { set = "wolfmaster" }), 0, "no set of that name")
    env.items[301].setId = 81
    eq(Ids(S.Run("items", { set = "defias", class = 2 })), "301", "set id from the client's item info")
    local rows = S.Run("items", { stat = "ITEM_MOD_STRENGTH_SHORT" })
    eq(rows[1].stat, 11, "stat value for the column")
    ok(#S.Stats() == 2, "stat options from the recorded items")
end)

test("advanced search: class, subclass and slot of uncached community items come from the client", function()
    local env = Env()
    -- as merge.py writes them now: no cl/sc/eq/ic in the file
    env.community = {
        version = 1,
        schema = 2,
        generated = 42,
        packed = 1,
        contributors = {},
        sources = {},
        items = {
            [17694] = { n = "Band of the Fist", ql = 2, il = 20 },
            [17695] = { n = "Maroon Cloak", ql = 2, il = 20 },
        },
    }
    local instant = { [17694] = { "INVTYPE_FINGER", 133344, 4, 0 }, [17695] = { "INVTYPE_CLOAK", 133762, 4, 1 } }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    _G.C_Item = {
        GetItemInfoInstant = function(id)
            local i = instant[id]
            if i then return id, "Armor", "", i[1], i[2], i[3], i[4] end
        end,
        GetItemSubClassInfo = function(c, sub) return c == 4 and sub == 1 and "Cloth" or nil end,
    }
    eq(ns.Store.ItemFact(17694, "cl"), 4, "class from GetItemInfoInstant")
    eq(ns.Store.ItemFact(17694, "eq"), "INVTYPE_FINGER")
    eq(ns.Store.ItemFact(17695, "ic"), 133762)
    local S = ns.Search
    eq(Ids(S.Run("items", { slot = "INVTYPE_FINGER" })), "17694")
    eq(Ids(S.Run("items", { subclass = "4:1" })), "17695")
    eq(S.Run("items", { subclass = "4:1" })[1].subText, "Cloth", "subtype column from the client")
    eq(#S.Run("items", { class = 4 }), 2)
    eq(ns.db.items[17694], nil, "reading never creates own records")
end)

test("advanced search finds NPCs and sources by kind, level, classification, role, zone and drops", function()
    local ns = SearchData(Env())
    local S = ns.Search
    eq(Ids(S.Run("npcs", { levelMin = "10", levelMax = "20" })), "116")
    eq(Ids(S.Run("npcs", { classification = "elite" })), "116")
    eq(Ids(S.Run("npcs", { classification = "normal", kind = "mob" })), "1234")
    eq(Ids(S.Run("npcs", { role = "vendor" })), "777", "NPCs that drop nothing are found too")
    eq(Ids(S.Run("npcs", { reaction = "friendly" })), "777")
    eq(Ids(S.Run("npcs", { kind = "npc" })), "777")
    eq(Ids(S.Run("npcs", { zone = "westf" })), "116")
    eq(Ids(S.Run("npcs", { drops = "boots" })), "116")
    eq(Ids(S.Run("npcs", { name = "kob" })), "1234")
    local all = S.Run("npcs", {})
    for _, r in ipairs(all) do
        ok(not tostring(r.id):find("^quest:"), "quests have their own tab")
    end
end)

test("advanced search finds quests by level, giver, reward, repeat and status", function()
    local env = Env({ completed = { [155] = true } })
    _G.C_QuestLog = { IsQuestFlaggedCompleted = function(id) return env.completed[id] or false end }
    local ns = SearchData(env)
    local S = ns.Search
    eq(Ids(S.Run("quests", {})), "quest:200,quest:155", "lowest level first")
    eq(Ids(S.Run("quests", { levelMin = "10" })), "quest:155")
    eq(Ids(S.Run("quests", { giver = "farley" })), "quest:155")
    eq(Ids(S.Run("quests", { reward = "hammer" })), "quest:155")
    eq(Ids(S.Run("quests", { ["repeat"] = "daily" })), "quest:200")
    eq(Ids(S.Run("quests", { ["repeat"] = "once" })), "quest:155")
    eq(Ids(S.Run("quests", { status = "open" })), "quest:200")
    eq(Ids(S.Run("quests", { status = "done" })), "quest:155")
    _G.C_QuestLog = nil
end)

test("advanced search page: form on the right, results on the left, one tab per kind", function()
    local env = Env()
    env.items[300] = { name = "Defias Boots", quality = 2, ilvl = 22, classId = 4, equipLoc = "INVTYPE_FEET" }
    local ns = Stub.Boot(ROOT, env)
    local defias = ns.Store.EnsureSource(116, "Defias Bandit", "mob")
    defias.kills, defias.attempts, defias.lb = 10, 10, 10
    defias.loot[300] = { d = 1, q = 1 }
    ns.Store.indexDirty = true
    ok(ns.Page.Show({ type = "search", id = "all" }), "shown")
    local st = ns.Page._State()
    eq(st.section, "search")
    eq(st.tabs[1], "items")
    eq(st.tabs[3], "quests")
    eq(st.panel, "search:items", "the form on the right page")
    eq(#st.rows, 0, "nothing until searched")
    ns.SearchPage.Show("items", { quality = 2 })
    Advance(ns, 1)
    st = ns.Page._State()
    eq(st.tab, "items")
    eq(Ids(st.rows), "300")
    ok(st.sub:find("1"), st.sub)
    ns.Page.types.search.Open(st.rows[1])
    eq(ns.Page._State().type, "item", "double-click opens the page")
    ns.Page.Back()
    eq(Ids(ns.Page._State().rows), "300", "results survive the way back")
    ns.SearchPage.Show("npcs", { drops = "boots" })
    Advance(ns, 1)
    st = ns.Page._State()
    eq(st.tab, "npcs")
    eq(st.panel, "search:npcs")
    eq(Ids(st.rows), "116")
end)

test("quest giver, turn-in npc and required items are recorded", function()
    local env = Env({ completed = {} })
    QuestUI(env, {
        id = 155,
        title = "The Defias Brotherhood",
        giver = "Gryan Stoutmantle",
        rewards = { { id = 100, name = "Linen Cloth", q = 3 } },
        choices = {},
    })
    _G.GetNumQuestItems = function() return 1 end
    local rewardLink = _G.GetQuestItemLink
    _G.GetQuestItemLink = function(kind, i)
        if kind == "required" then return ItemLinkOf(765, "Silverleaf") end
        return rewardLink(kind, i)
    end
    local rewardInfo = _G.GetQuestItemInfo
    _G.GetQuestItemInfo = function(kind, i)
        if kind == "required" then return "Silverleaf", 0, 10 end
        return rewardInfo(kind, i)
    end
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    env.units.npc.guid = "Creature-0-1-0-1-4000-0000EEEE01"
    ns.Dispatch("QUEST_DETAIL")
    ns.Dispatch("QUEST_ACCEPTED", 155)
    env.units.npc.guid = "GameObject-0-1-0-1-4001-0000EEEE02"
    ns.Dispatch("QUEST_PROGRESS")
    ns.Dispatch("QUEST_COMPLETE")
    ns.Dispatch("QUEST_TURNED_IN", 155, 0, 0)
    local rec = ns.db.sources["quest:155"]
    eq(rec.gid, 4000, "giver npc id")
    eq(rec.tid, "go:4001", "turned in at an object")
    eq(rec.req[765], 10)
    local idx = ns.Quests.Index()
    eq(idx.starts[4000][1], "quest:155")
    eq(idx.ends["go:4001"][1], "quest:155")
    eq(idx.requires[765][1].count, 10)
    _G.GetNumQuestItems = nil
    ClearQuestUI()
end)

test("item pushes outside a turn-in are not income", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local got = 0
    ns.On("RECEIVED", function() got = got + 1 end)
    ns.Dispatch("CHAT_MSG_LOOT", "You receive item: |cffffffff|Hitem:100::|h[Linen Cloth]|h|r.")
    eq(got, 0, "vendor purchase / crafting ignored")
end)

test("daily quest stays suggested and survives sharing", function()
    local env = Env({ completed = { [500] = true } })
    QuestUI(env, {
        id = 500,
        title = "Daily Delivery",
        giver = "Bob",
        daily = true,
        rewards = {},
        choices = { { id = 200, name = "Rare Ring", q = 1 } },
    })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Dispatch("QUEST_COMPLETE")
    ns.Dispatch("QUEST_TURNED_IN", 500, 0, 0)
    eq(ns.db.sources["quest:500"].rep, "daily")
    local fastest = ns.Nav.Best(200)
    eq(fastest.key, "quest:500", "repeatable quest still suggested")
    local snap = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Report.ExportString()))
    eq(snap.src["quest:500"].rp, "daily")
    eq(snap.src["quest:500"].ch[200], true)
    ClearQuestUI()
end)

test("coin text is parsed in English and German", function()
    local ns = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    eq(ns.Collector.ParseCoin("1 Gold\n23 Silver\n4 Copper"), 12304)
    eq(ns.Collector.ParseCoin("17 Copper"), 17)
    eq(ns.Collector.ParseCoin("nothing"), nil)
    _G.GOLD_AMOUNT, _G.SILVER_AMOUNT, _G.COPPER_AMOUNT = "%d Gold", "%d Silber", "%d Kupfer"
    local de = Stub.Boot(ROOT, Env(), { filter = CORE_ONLY })
    eq(de.Collector.ParseCoin("2 Silber 5 Kupfer"), 205)
    _G.GOLD_AMOUNT, _G.SILVER_AMOUNT, _G.COPPER_AMOUNT = nil, nil, nil
end)

test("full corpse coin is recorded even when split in a group", function()
    local env = Env({ grouped = true })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local received = 0
    ns.On("MONEY", function(c) received = received + c end)
    env.loot = { { name = "1 Silver\n20 Copper", q = 0, src = { { MOB, 0 } } } }
    ns.Dispatch("LOOT_OPENED")
    env.money = 30 -- our share of the 120 copper
    ns.Dispatch("PLAYER_MONEY")
    ns.Dispatch("LOOT_CLOSED")
    env.money = 31
    ns.Dispatch("PLAYER_MONEY")
    local rec = ns.db.sources[1234]
    eq(rec.money, 120, "corpse total from the loot slot")
    eq(rec.mc, 1)
    eq(rec.mmin, 120)
    eq(rec.mmax, 120)
    eq(received, 31, "session counts what we actually got")
end)

test("area loot coin is split by source", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Loot(env, ns, { { name = "50 Copper", q = 0, src = { { MOB, 20 }, { OTHER, 30 } } } })
    eq(ns.db.sources[1234].money, 20)
    eq(ns.db.sources[5678].money, 30)
end)

test("items and coin per kill summary", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    for i = 1, 4 do
        local g = string.format("Creature-0-1-0-1-1234-%010d", i)
        Damage(env, ns, g)
        Die(env, ns, g)
        local slots = { { id = 100, name = "Linen Cloth", q = i, src = { { g, i } } } }
        if i % 2 == 0 then slots[2] = { name = (i * 10) .. " Copper", q = 0, src = { { g, 0 } } } end
        if i == 4 then slots = { slots[2] } end
        Loot(env, ns, slots)
    end
    local sum = ns.Store.SourceSummary(1234)
    eq(sum.n, 4)
    near(sum.items, (1 + 2 + 3) / 4, 1e-9, "items per kill")
    near(sum.stacks, 3 / 4, 1e-9, "stacks per kill")
    near(sum.coin, (20 + 40) / 4, 1e-9, "coin per kill")
    near(sum.coinChance, 0.5, 1e-9)
    eq(sum.coinMin, 20)
    eq(sum.coinMax, 40)
    eq(sum.imax, 3)
    eq(ns.db.sources[1234].empty, 1, "coin-only loot has no items")
    local _, kind = ns.Store.SourceMeta(1234)
    eq(kind, "mob", "kind kept even without a name")
    local text = ns.Report.PerKillText(1234, "mob")
    ok(text:find("1.50 items", 1, true) and text:find("0.75 stacks", 1, true), "per kill text: " .. text)
    local snap = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Report.ExportString()))
    eq(snap.src[1234].cm[1], 2)
    eq(snap.src[1234].cm[2], 4)
    ns.db.meta.uid = "peer000000000000"
    ns.Store.ImportPeer("Bob", snap)
    eq(ns.Store.SourceSummary(1234).coinChance, 0.5, "guild data combined")
    eq(ns.Store.SourceSummary(1234).n, 8)
end)

test("stack sizes per drop: ore per node, cloth per kill", function()
    local env = Env()
    env.items[2770] = { name = "Copper Ore", sell = 5 }
    local ns = Stub.Boot(ROOT, env)
    -- 10 mining attempts on copper veins: 1,2,2,3,1,2,4,2,1,2 ore
    local amounts = { 1, 2, 2, 3, 1, 2, 4, 2, 1, 2 }
    for i, q in ipairs(amounts) do
        ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-" .. i, 2575)
        Loot(
            env,
            ns,
            { { id = 2770, name = "Copper Ore", q = q, src = { { "GameObject-0-1-0-1-1731-0000" .. i, q } } } }
        )
        Stub.T.now = Stub.T.now + 30
    end
    local rec = ns.db.sources["go:1731"]
    eq(rec.kind, "mine")
    eq(rec.loot[2770].h[2], 5)
    eq(rec.loot[2770].h[4], 1)
    local qty = ns.Report.Qty("go:1731", 2770)
    eq(qty.min, 1)
    eq(qty.max, 4)
    near(qty.avg, 2.0, 1e-9)
    eq(ns.Report.QtyRange(qty), "1-4 (Avg 2.0)")
    eq(ns.Report.QtyDist(qty), "1× 30% · 2× 50% · 3× 10% · 4× 10%")
    ok(ns.Report.SourceDetail("go:1731"):find("1-4 per drop (avg 2.0)", 1, true), "stack sizes in source details")
    ok(ns.Report.ItemDetail(2770):find("1-4 per drop (avg 2.0)", 1, true), "stack sizes in item details")
    -- guild data adds to the histogram
    local snap = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Report.ExportString()))
    eq(snap.src["go:1731"].l[2770][3][2], 5, "histogram shared")
    ns.db.meta.uid = "peer000000000000"
    ns.Store.ImportPeer("Bob", snap)
    local h, total = ns.Store.QtyHist("go:1731", 2770)
    eq(total, 20)
    eq(h[2], 10)
end)

test("stack histogram respects the community baseline", function()
    local env = Env()
    env.saved = {
        version = 3,
        meta = { uid = "me00000000000000", rev = 1 },
        sources = {
            [1234] = {
                name = "Kobold",
                kind = "mob",
                kills = 10,
                attempts = 10,
                loot = { [100] = { d = 4, q = 6, h = { [1] = 2, [2] = 2 } } },
            },
        },
    }
    env.community = {
        version = 1,
        generated = 7,
        contributors = { me00000000000000 = true },
        sources = {
            [1234] = { nm = "Kobold", k = "mob", n = 100, l = { [100] = { 40, 60, { [1] = 20, [2] = 20 } } } },
        },
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local _, total = ns.Store.QtyHist(1234, 100)
    eq(total, 40, "own data already in the community file is not counted twice")
    ns.db.sources[1234].loot[100].h[3] = 1
    local h, total2 = ns.Store.QtyHist(1234, 100)
    eq(total2, 41)
    eq(h[3], 1)
end)

local function Kill(env, ns, guid)
    Damage(env, ns, guid)
    Die(env, ns, guid)
end

test("unlooted kills are left out of drop rates, empty corpses count", function()
    local env = Env()
    local lootable = {}
    _G.CanLootUnit = function(guid) return lootable[guid] end
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local A, B, C = MOB, MOB2, "Creature-0-1-0-1-1234-0000AAAA03"
    lootable[A], lootable[B], lootable[C] = true, false, true
    Kill(env, ns, A) -- has loot, looted below
    Kill(env, ns, B) -- empty corpse
    Kill(env, ns, C) -- has loot, never looted
    Loot(env, ns, { { id = 200, name = "Rare Ring", q = 1, src = { { A, 1 } } } })
    Advance(ns, 4)
    local rec = ns.db.sources[1234]
    eq(rec.kills, 3)
    eq(rec.lb, 2, "looted + empty")
    eq(rec.ek, 1)
    local d, n = ns.Store.Combined(1234, 200)
    eq(d, 1)
    eq(n, 2, "rate 1/2, not 1/3")
    eq(rec.streak[200], 1, "empty corpse is a real miss, the unlooted one is not")
    Advance(ns, 1000)
    eq(rec.ul, 1, "never-looted corpse counted as not looted")
    ok(ns.Report.SourceDetail(1234):find("Not looted: 1 (not counted)", 1, true), "shown in details")
    _G.CanLootUnit = nil
end)

test("without CanLootUnit every kill still counts", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Kill(env, ns, MOB)
    Advance(ns, 2)
    eq(ns.db.sources[1234].lb, 1)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    eq(ns.db.sources[1234].lb, 1, "not counted twice")
end)

-- One loot window with one item from the given source guid.
local function LootFrom(env, ns, guid, id, q)
    Loot(env, ns, { { id = id, name = env.items[id].name, q = q or 1, src = { { guid, q or 1 } } } })
end

local function CastEnv()
    local env = Env({ map = 1411 })
    env.items[2318] = { name = "Light Leather" }
    env.items[10940] = { name = "Strange Dust" }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local n = 0
    return env,
        ns,
        function(spell)
            n = n + 1
            ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-w" .. n, spell)
        end
end

test("a skinning cast claims one loot window, the next corpse is mob loot", function()
    local env, ns, Cast = CastEnv()
    Kill(env, ns, MOB)
    LootFrom(env, ns, MOB, 100)
    Cast(8613)
    LootFrom(env, ns, MOB, 2318)
    LootFrom(env, ns, MOB, 2318) -- the window closed and opened again
    Kill(env, ns, OTHER)
    LootFrom(env, ns, OTHER, 100, 2)
    eq(ns.db.sources["skin:1234"].attempts, 1)
    eq(ns.db.sources["skin:5678"], nil, "looted right after skinning another corpse")
    eq(ns.db.sources[5678].loot[100].q, 2)
end)

test("a corpse with its own loot still on it cannot be the skinned one", function()
    local env, ns, Cast = CastEnv()
    _G.CanLootUnit = function() return true end
    Kill(env, ns, OTHER)
    Advance(ns, 2)
    Cast(8613) -- its loot window never came
    LootFrom(env, ns, OTHER, 100)
    _G.CanLootUnit = nil
    eq(ns.db.sources["skin:5678"], nil)
    eq(ns.db.sources[5678].loot[100].d, 1)
end)

test("a picked pocket does not claim the mob's own loot", function()
    local env, ns, Cast = CastEnv()
    Cast(921)
    LootFrom(env, ns, MOB, 100)
    LootFrom(env, ns, MOB, 100) -- opened again
    Kill(env, ns, MOB)
    LootFrom(env, ns, MOB, 200)
    eq(ns.db.sources["pickpocket:1234"].attempts, 1)
    eq(ns.db.sources["pickpocket:1234"].loot[200], nil)
    eq(ns.db.sources[1234].loot[200].d, 1)
end)

test("loot of mobs, objects and opened items is not disenchanted", function()
    local env, ns, Cast = CastEnv()
    env.items[5523] = { name = "Clam" }
    _G.C_Container = { GetContainerItemID = function() return 5523 end }
    Cast(13262)
    Kill(env, ns, MOB)
    LootFrom(env, ns, MOB, 100)
    LootFrom(env, ns, "GameObject-0-1-0-1-2843-0000EEEE01", 100)
    Advance(ns, 1)
    ns.Dispatch("ITEM_LOCK_CHANGED", 0, 1)
    LootFrom(env, ns, "Item-1-0-CLAM", 100)
    eq(ns.db.sources["kind:disenchant"], nil)
    eq(ns.db.sources[1234].loot[100].d, 1)
    ok(ns.db.sources["go:2843"], "chest")
    ok(ns.db.sources["item:5523"], "clam")
    Advance(ns, 10)
    Cast(13262)
    Advance(ns, 1)
    LootFrom(env, ns, "Item-1-0-GLOVES", 10940)
    LootFrom(env, ns, "Item-1-0-GLOVES", 10940) -- opened again
    eq(ns.db.sources["kind:disenchant"].attempts, 1, "real disenchanting")
end)

test("fishing claims the bobber, not mobs, chests or trunks", function()
    local env, ns, Cast = CastEnv()
    Cast(7620)
    Advance(ns, 5)
    Kill(env, ns, MOB)
    LootFrom(env, ns, MOB, 100)
    LootFrom(env, ns, "Item-1-0-TRUNK", 100)
    ns.Dispatch("UNIT_SPELLCAST_SENT", "player", "Chest", "Cast-3-open", 6478)
    LootFrom(env, ns, "GameObject-0-1-0-1-2843-0000EEEE01", 100)
    eq(ns.db.sources["fish:1411"], nil)
    ok(ns.db.sources["go:2843"], "chest")
    LootFrom(env, ns, "GameObject-0-1-0-1-35591-01", 200)
    LootFrom(env, ns, "GameObject-0-1-0-1-35591-01", 200) -- opened again
    eq(ns.db.sources["fish:1411"].attempts, 1)
    eq(ns.db.sources["go:35591"], nil)
end)

test("skinning a looted corpse is its own source, kill without skinning changes nothing", function()
    local env = Env()
    env.items[2318] = { name = "Light Leather" }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    Kill(env, ns, MOB)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB, 1 } } } })
    Kill(env, ns, MOB2) -- killed and looted, not skinned
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { MOB2, 1 } } } })
    env.units.target = nil -- skinning without targeting the corpse
    ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-skin1", 8613)
    Loot(env, ns, { { id = 2318, name = "Light Leather", q = 2, src = { { MOB, 2 } } } })
    local skin = ns.db.sources["skin:1234"]
    ok(skin, "skinning source")
    eq(skin.attempts, 1, "only the skinned corpse is a skinning attempt")
    eq(skin.loot[2318].q, 2)
    eq(ns.Collector.stats.dupes, 0, "not mistaken for re-looting the corpse")
    eq(ns.db.sources[1234].attempts, 2)
    eq(ns.db.sources[1234].loot[2318], nil, "leather not counted as a mob drop")
    Advance(ns, 10)
    Loot(env, ns, { { id = 2318, name = "Light Leather", q = 2, src = { { MOB, 2 } } } })
    eq(skin.attempts, 1, "reopened skinning loot not counted again")
end)

test("veins: every harvest is an attempt, failed casts are not", function()
    local env = Env()
    env.items[2770] = { name = "Copper Ore" }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local vein = "GameObject-0-1-0-1-1731-0000DDDD01"
    for i = 1, 2 do
        ns.Dispatch("UNIT_SPELLCAST_SENT", "player", "Copper Vein", "Cast-3-m" .. i, 2575)
        ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-m" .. i, 2575)
        Loot(env, ns, { { id = 2770, name = "Copper Ore", q = i, src = { { vein, i } } } })
        Advance(ns, 3)
    end
    local rec = ns.db.sources["go:1731"]
    eq(rec.attempts, 2, "second harvest of the same vein counted")
    eq(rec.loot[2770].q, 3)
    Advance(ns, 10)
    Loot(env, ns, { { id = 2770, name = "Copper Ore", q = 2, src = { { vein, 2 } } } })
    eq(rec.attempts, 2, "reopening without a new cast is not a new attempt")
    -- attacked while mining: the cast is interrupted, no loot
    ns.Dispatch("UNIT_SPELLCAST_SENT", "player", "Copper Vein", "Cast-3-m9", 2575)
    ns.Dispatch("UNIT_SPELLCAST_INTERRUPTED", "player", "Cast-3-m9", 2575)
    ns.Dispatch("UNIT_SPELLCAST_FAILED", "player", "Cast-3-m9", 2575)
    eq(rec.fails, 1, "counted once")
    eq(rec.attempts, 2, "failed cast is not an attempt")
    eq(ns.db.totals.fails.mine, 1)
    ok(ns.Report.SourceDetail("go:1731"):find("Failed or interrupted: 1 (not counted)", 1, true))
end)

test("fishing loot arrives long after the cast", function()
    local env = Env({ map = 1411 })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-f1", 7620)
    Advance(ns, 15)
    Loot(env, ns, { { id = 100, name = "Linen Cloth", q = 1, src = { { "GameObject-0-1-0-1-35591-01", 1 } } } })
    ok(ns.db.sources["fish:1411"], "attributed to fishing, not to the bobber")
    eq(ns.db.sources["go:35591"], nil)
end)

-- ---------------------------------------------------------------- full load

-- What the client does when a hidden frame is shown.
local function FireShow(frame)
    for _, fn in ipairs(frame.__hooks.OnShow or {}) do
        fn(frame)
    end
end

test("tutorial: hint after the first login, badges once per window for new players", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env)
    local T = ns.Tutorial
    local combat = true
    local old = _G.InCombatLockdown
    _G.InCombatLockdown = function() return combat end
    ns.Dispatch("PLAYER_LOGIN")
    Advance(ns, 10)
    eq(T._State().hint, false, "waits for the end of combat")
    combat = false
    Advance(ns, 6)
    eq(T._State().hint, true, "hint at the minimap button")
    eq(T._State().active, false, "no window opens by itself")
    local greeted = 0
    for _, msg in ipairs(Stub.chat) do
        if msg:find("Welcome to WorldCodex", 1, true) then greeted = greeted + 1 end
    end
    eq(greeted, 1)
    -- the main window
    ns.Browser.Toggle()
    FireShow(ns.Page.Frame())
    eq(T._State().hint, false, "the window is found")
    Advance(ns, 1)
    eq(T._State().active, "book")
    eq(T._State().step, "search", "starts with the first badge")
    T.Stop()
    FireShow(ns.Page.Frame())
    Advance(ns, 1)
    eq(T._State().active, false, "only once")
    -- the export window explains the upload
    _G.SlashCmdList.WORLDCODEX("upload")
    FireShow(ns.UI.ExportFrame())
    Advance(ns, 1)
    eq(T._State().active, "export")
    eq(#T._State().steps, 3)
    _G.SlashCmdList.WORLDCODEX("export json")
    eq(T._State().active, false, "the JSON export is not uploaded")
    eq(T._State().tours.export.main:IsShown(), false)
    -- next login
    env.saved = ns.db
    ns = Stub.Boot(ROOT, env)
    ns.Dispatch("PLAYER_LOGIN")
    Advance(ns, 10)
    eq(ns.Tutorial._State().hint, false, "only once")
    -- a player from before the badges
    env.saved = nil
    ns = Stub.Boot(ROOT, env)
    ns.db.meta.welcomed = true
    ns.Dispatch("PLAYER_LOGIN")
    Advance(ns, 10)
    ns.Browser.Toggle()
    FireShow(ns.Page.Frame())
    Advance(ns, 1)
    eq(ns.Tutorial._State().active, false, "not shown unasked")
    _G.InCombatLockdown = old
end)

test("tutorial: badges follow the page, the key and the pointer", function()
    local _, ns = PageEnv()
    local T = ns.Tutorial
    local function Ids()
        local ids = {}
        for i, s in ipairs(T._State().steps) do
            ids[i] = s.id
        end
        return table.concat(ids, ",")
    end
    _G.GetBindingKey = function() return "F7" end
    _G.SlashCmdList.WORLDCODEX("tutorial")
    _G.GetBindingKey = nil
    eq(T._State().active, "book")
    ok(T._State().steps[3].text:find("F7", 1, true), "shows the bound key")
    ns.Page.Show({ type = "item", id = 100 })
    T.Start("book")
    eq(Ids(), "search,list,entry,layer,share,sections")
    T._State().boxes[5].badge.__scripts.OnEnter()
    eq(T._State().step, "share")
    ok(T._State().text:find(ns.UPLOAD_URL, 1, true))
    local main = T._State().tours.book.main
    main.__scripts.OnClick()
    eq(T._State().active, false, "a second click ends it")
    ns.UI.ShowKPI()
    main.__scripts.OnClick()
    eq(Ids(), "search,share,sections", "no list on My Codex")
    T._State().tours.book.veil.__scripts.OnMouseDown()
    eq(T._State().active, false, "so does a click on the window")
    ns.Page.Hide()
    eq(T.Start("book"), false, "not without the window")
end)

test("message of the day: printed at login while it is active", function()
    local env = Env()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local function day(s)
        local y, m, d = s:match("(%d+)-(%d+)-(%d+)")
        return os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })
    end
    ok(ns.Motd.Active(day("2026-12-25")), "active at Christmas")
    eq(ns.Motd.Active(day("2027-01-20")), nil, "over")
    ok(ns.Motd.Active(day("2027-02-04")), "active when Hardcore opens")
    local old = ns.Motd.Active
    ns.Motd.Active = function() return old(day("2026-12-25")) end
    local before = #Stub.chat
    ns.Dispatch("PLAYER_LOGIN")
    Advance(ns, 10)
    for i = before + 1, #Stub.chat do
        ok(not Stub.chat[i]:find("Merry Christmas", 1, true), "not right after login")
    end
    Advance(ns, 10)
    local found = false
    for i = before + 1, #Stub.chat do
        if Stub.chat[i]:find("Merry Christmas", 1, true) then found = true end
    end
    ok(found, "printed in chat")
    -- once a day: the next login the same day prints nothing
    env.saved = ns.db
    ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Motd.Active = function() return old(day("2026-12-25")) end
    before = #Stub.chat
    ns.Dispatch("PLAYER_LOGIN")
    Advance(ns, 20)
    for i = before + 1, #Stub.chat do
        ok(not Stub.chat[i]:find("Merry Christmas", 1, true), "only once a day")
    end
    ns.db.meta.motdDay = "2026-12-24"
    ns.Motd.Show()
    ok(
        Stub.chat[#Stub.chat]:find("presents", 1, true) or Stub.chat[#Stub.chat]:find("drop pairs", 1, true),
        "again the next day"
    )
end)

test("all files load and UI entry points run", function()
    local env = Env()
    FakeAH({})
    local ns = Stub.Boot(ROOT, env)
    SeedKobold(ns, 40, 8)
    ns.Prices.Commit(100, { { p = 100, q = 1 } })
    ns.Dispatch("PLAYER_LOGIN")
    ns.Dispatch("PLAYER_ENTERING_WORLD")
    for _, cmd in ipairs({
        "help",
        "item linen",
        "mob kobold",
        "top 3",
        "kinds",
        "status",
        "ah",
        "sync",
        "goal linen 10",
        "goto linen",
        "goto stop",
        "diag",
        "options",
        "welcome",
        "report",
        "export csv",
        "export json",
        "export",
        "import",
        "kpi",
        "session",
        "",
        "clear",
    }) do
        _G.SlashCmdList.WORLDCODEX(cmd)
    end
    ok(#ns.KPI.Rows() >= 10, "kpi rows")
    local function Limit(id)
        for _, r in ipairs(ns.KPI.Rows()) do
            if r.id == id then return r end
        end
    end
    ns.perf = { page = { n = 1, total = 49, max = 49 } }
    ok(Limit(9).ok == true, "49 ms is within the performance limit")
    ns.perf.page.max = 50
    ok(Limit(9).ok == false, "50 ms is not")
    ok(Limit(9).targetText:find("50 ms", 1, true), "performance limit shown")
    ok(Limit(10).targetText:find("160 MB", 1, true), "memory limit shown")
    ok(ns.Export.Json():find('"format":1', 1, true), "json export")
    ns.Browser.Toggle("items")
    ns.Browser.Toggle("sources")
    ns.Browser.Toggle("ah")
    ns.Browser.ShowItem(100)
    Advance(ns, 6)
    _G.SlashCmdList.WORLDCODEX("clear confirm")
    eq(next(ns.db.sources), nil, "wiped")
end)

-- ---------------------------------------------------------------- run

-- ---------------------------------------------------------------- website-only data (Web.lua)

local function QuestLogApis(objectives)
    _G.C_QuestLog = {
        GetNumQuestLogEntries = function() return 1, 1 end,
        GetQuestIDForLogIndex = function() return 200 end,
        GetQuestObjectives = function() return objectives end,
        IsFailed = function() return false end,
        IsQuestFlaggedCompleted = function() return false end,
    }
end

test("creature facts and website data: type, abilities, quest texts, XP, objective kills and suffixes", function()
    local env = Env()
    env.units.player = { level = 12 }
    env.units.target = { guid = MOB, name = "Kobold", level = 5, threat = 1 }
    env.units.nameplate1 = { guid = MOB, name = "Kobold", level = 5 }
    env.units.npc = { name = "Marshal" }
    env.items[300] = { name = "Robe of the Bear", sell = 100 }
    _G.UnitCreatureType = function() return "Humanoid", 7 end
    _G.UnitCreatureFamily = function() return nil end
    _G.GetQuestID = function() return 155 end
    _G.GetQuestText = function() return "Greetings, Tester. |cffffffffKobolds|r are everywhere." end
    _G.GetObjectiveText = function() return "Kill 10 Kobold Vermin." end
    _G.GetRewardText = function() return "Well done, Tester!" end
    local objectives = {
        { text = "Kobold Vermin slain: 0/10", type = "monster", numFulfilled = 0, numRequired = 10, finished = false },
        { text = "Candle: 0/4", type = "item", numFulfilled = 0, numRequired = 4, finished = false },
    }
    QuestLogApis(objectives)
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local web, npcs = ns.db.web, ns.db.npcs

    ns.Dispatch("PLAYER_TARGET_CHANGED")
    eq(npcs[1234].ct, 7, "creature type id, in the NPC record")
    eq(npcs[1234].cf, nil)
    ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "target", "Cast-3-1-1-1-9053-AAAA", 9053)
    ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "nameplate1", "Cast-3-1-1-1-9053-AAAA", 9053)
    ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-1-1-1-133-BBBB", 133)
    eq(npcs[1234].ab[9053], 1, "one cast seen through two unit tokens counts once")
    eq(npcs[1234].ab[133], nil, "the player's own casts are not mob abilities")
    eq(web.m, nil, "nothing about mobs in the website data")

    ns.Dispatch("QUEST_DETAIL")
    ns.Dispatch("QUEST_COMPLETE")
    ns.Dispatch("QUEST_TURNED_IN", 155, 1200, 0)
    ns.Dispatch("QUEST_TURNED_IN", 155, 300, 0)
    local q = web.q[155]
    eq(q.tx.d, "Greetings, $N. Kobolds are everywhere.", "player name replaced, colour codes removed")
    eq(q.tx.o, "Kill 10 Kobold Vermin.")
    eq(q.tx.c, "Well done, $N!")
    eq(q.lc, "enUS")
    eq(q.xp[1], 1200, "the largest XP reward is kept")
    eq(q.xp[2], 12, "with the player's level")

    -- objectives of the quest in the log, and which mob advanced the kill objective
    ns.Dispatch("QUEST_LOG_UPDATE")
    Advance(ns, 1)
    local ob = web.q[200].ob
    eq(#ob, 2)
    eq(ob[1].t, "monster")
    eq(ob[1].n, 10)
    eq(ob[1].tx, "Kobold Vermin slain")
    eq(ob[2].tx, "Candle")
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    objectives[1].numFulfilled = 1
    Advance(ns, 5)
    eq(npcs[1234].ko[200][1], 1, "the kill objective is linked to the mob that died")
    eq(web.q[200].km, nil)
    -- two kinds of mobs died at once: no link
    Damage(env, ns, MOB2)
    Damage(env, ns, OTHER, "Gnoll")
    Die(env, ns, MOB2)
    Die(env, ns, OTHER, "Gnoll")
    objectives[1].numFulfilled = 2
    Advance(ns, 5)
    eq(npcs[1234].ko[200][1], 1, "ambiguous progress is not linked")
    -- several kills between two reads, while a later read is already waiting
    Advance(ns, 20)
    ns.Web.ScheduleRead(15)
    for i = 1, 3 do
        local g = "Creature-0-1-0-1-1234-0000AAAB0" .. i
        Damage(env, ns, g)
        Die(env, ns, g)
    end
    objectives[1].numFulfilled = 5
    Advance(ns, 6)
    eq(npcs[1234].ko[200][1], 4, "every kill counts")
    objectives[1].numFulfilled = 2
    eq(npcs[5678] and npcs[5678].ko, nil)

    -- random suffix of a looted item
    _G.GetLootSlotLink = function() return "|cff1eff00|Hitem:300:0:0:0:0:0:-12:0|h[Robe of the Bear]|h|r" end
    Loot(env, ns, { { id = 300, name = "Robe of the Bear", q = 1, src = { { OTHER, 1 } } } })
    eq(web.i[300].sx[-12], 1)
    eq(web.i[300].sn[-12], "Robe of the Bear")
    eq(ns.Web.SuffixOf("|Hitem:300:0:0:0:0:0:0:0|h[Robe]|h"), nil, "no suffix")

    -- shared only in export strings, and the receiver keeps what is valid
    eq(ns.Store.Snapshot({}).wq, nil, "guild sync leaves website data out")
    local snap = ns.Store.Snapshot({ web = true })
    eq(snap.wq[155].tx.d, "Greetings, $N. Kobolds are everywhere.")
    eq(snap.wq[155].lc, nil, "texts in the snapshot's language carry no lc")
    eq(snap.wm, nil)
    eq(snap.wi[300].sx[-12], 1)
    eq(ns.Store.Snapshot({}).np, nil, "guild sync leaves NPCs out")
    snap = ns.Store.Snapshot({ web = true, npcs = true })
    eq(snap.np[1234].ab[9053], 1, "abilities are official NPC data")
    local clean = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Codec.Encode(snap)))
    eq(clean.np[1234].ko[200][1], 4)
    eq(clean.wq[200].ob[1].t, "monster")
    eq(clean.np[1234].ct, 7)
    eq(clean.wi[300].sn[-12], "Robe of the Bear")
    snap.np[1234].ab = { [9053] = -1, [0] = 3 }
    snap.np[1234].ko = { [200] = { [1] = "x" } }
    snap.wq[155].tx = { d = 5 }
    clean = ns.Store.ValidateSnapshot(snap)
    eq(clean.np[1234].ab, nil, "bad counts dropped")
    eq(clean.np[1234].ko, nil)
    eq(clean.wq[155].tx, nil, "texts must be strings")
end)

test("website data: quests in the log that were never turned in", function()
    local env = Env()
    env.units.player = { level = 20 }
    env.units.npc = { guid = "Creature-0-1-0-1-4000-0000EEEE01", name = "Gryan Stoutmantle" }
    env.pos = { 0.425, 0.633 }
    env.items[2000] = { name = "Westfall Boots" }
    _G.GetQuestID = function() return 200 end
    _G.GetQuestText = function() return nil end
    _G.GetObjectiveText = function() return nil end
    _G.GetProgressText = function() return "Have you got them, Tester?" end
    QuestLogApis({ { text = "Candle: 0/4", type = "item", numFulfilled = 0, numRequired = 4, finished = false } })
    local api, selected = _G.C_QuestLog, 7
    api.GetNumQuestLogEntries = function() return 2, 1 end
    api.GetInfo = function(i)
        if i == 1 then return { title = "Westfall", isHeader = true } end
        return { title = "The Candles", questID = 200, level = 18, suggestedGroup = 0, frequency = 0, isHeader = false }
    end
    api.GetQuestIDForLogIndex = function(i) return i == 2 and 200 or nil end
    api.GetLogIndexForQuestID = function() return 2 end
    api.GetTitleForQuestID = function() return "The Candles" end
    api.GetQuestDifficultyLevel = function() return 18 end
    api.GetSuggestedGroupSize = function() return 3 end
    api.GetQuestTagInfo = function() return { tagID = 1, tagName = "Group", isElite = true } end
    api.GetRequiredMoney = function() return 0 end
    api.GetQuestRewardCurrencies = function() return {} end
    api.GetSelectedQuest = function() return selected end
    local selections = {}
    api.SetSelectedQuest = function(id)
        selected = id
        selections[#selections + 1] = id
    end
    _G.GetNumQuestLogRewards = function() return 1 end
    _G.GetQuestLogRewardInfo = function() return "Westfall Boots", 1, 1, 2, true, 2000 end
    _G.GetNumQuestLogChoices = function() return 0 end
    _G.GetQuestLogItemLink = function() return nil end
    _G.GetQuestLogRewardMoney = function() return 250 end
    _G.GetQuestLogRewardXP = function() return 1450 end
    _G.GetQuestLogQuestText = function() return "Bring me candles, Tester.", "Bring 4 Candles." end
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })

    ns.Dispatch("QUEST_DETAIL")
    ns.Dispatch("QUEST_ACCEPTED", 200)
    ns.Dispatch("QUEST_LOG_UPDATE")
    Advance(ns, 1)
    local q = ns.db.web.q[200]
    eq(q.nm, "The Candles", "title")
    eq(q.hd, "Westfall", "log header")
    eq(q.tx.d, "Bring me candles, $N.", "description from the log")
    eq(q.tx.o, "Bring 4 Candles.")
    local lg = q.lg
    eq(lg.lv, 18)
    eq(lg.sg, 3)
    eq(lg.tg, 1)
    eq(lg.el, 1)
    eq(lg.fq, nil, "a normal quest has no frequency")
    eq(lg.rw[2000], 1, "reward item from the log")
    eq(lg.mo, 250)
    eq(lg.xp[1], 1450)
    eq(lg.xp[2], 20)
    eq(lg.qg, 4000, "giver from the accept window")
    eq(lg.sp[1429][4263], 1, "where it was accepted")
    eq(selected, 7, "the player's selected quest is put back")
    eq(selections[1], 200)
    eq(ns.db.sources["quest:200"], nil, "no source record before the turn-in")

    -- hand-in window while the quest is not done: turn-in NPC and required items
    _G.GetNumQuestItems = function() return 1 end
    _G.GetQuestItemLink = function() return "|Hitem:2001::|h[Candle]|h" end
    _G.GetQuestItemInfo = function() return "Candle", 1, 4 end
    ns.Dispatch("QUEST_PROGRESS")
    eq(lg.qt, 4000)
    eq(lg.rq[2001], 4)
    eq(q.tx.p, "Have you got them, $N?")

    -- shared in export strings and validated
    local snap = ns.Store.Snapshot({ web = true })
    eq(snap.wq[200].nm, "The Candles")
    eq(snap.wq[200].lg.rw[2000], 1)
    local clean = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Codec.Encode(snap)))
    eq(clean.wq[200].hd, "Westfall")
    eq(clean.wq[200].lg.sp[1429][4263], 1)
    eq(clean.wq[200].lg.qg, 4000)
    snap.wq[200].lg = { lv = 500, rw = { [2000] = -1 }, qg = "npc:5", el = true }
    eq(ns.Store.ValidateSnapshot(snap).wq[200].lg, nil, "invalid facts dropped")
end)

test("website data: quests already in the log are read at login, rewards retried until loaded", function()
    local env = Env()
    QuestLogApis({})
    local api = _G.C_QuestLog
    api.GetTitleForQuestID = function() return "Old Quest" end
    api.GetLogIndexForQuestID = function() return 1 end
    local loaded = false
    _G.GetNumQuestLogRewards = function() return 1 end
    _G.GetQuestLogRewardInfo = function() return nil, nil, 1, 1, true, loaded and 2000 or nil end
    _G.GetNumQuestLogChoices = function() return 0 end
    _G.GetQuestLogItemLink = function() return nil end
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Dispatch("PLAYER_ENTERING_WORLD") -- no QUEST_LOG_UPDATE: nothing in the log changes
    Advance(ns, 5)
    eq(ns.db.web.q[200].nm, "Old Quest", "read at login")
    eq(ns.db.web.q[200].lg, nil, "the reward item is not loaded yet")
    loaded = true
    Advance(ns, 40)
    eq(ns.db.web.q[200].lg.rw[2000], 1, "read again without a log change")
    local lines = ns.Web.Diagnose()
    ok(lines[2]:find("Old Quest", 1, true) and lines[2]:find("reward read read", 1, true), lines[2])
end)

test("website data is dropped once uploaded, records changed later are kept", function()
    local _, ns = PageEnv()
    local Web = ns.Web
    Web.NoteRequirements(300, { "Classes: Mage" })
    Web.OnTurnedIn(155, 500)
    eq(select(2, Web.Counts()), 0, "nothing uploaded yet")
    ns.UI.ShowExport("string")
    ok(ns.UI.ExportState().confirm)
    eq(ns.UI.ExportState().drop, false, "the drop button waits for the upload")
    Web.NoteRequirements(301, { "Requires Tailoring (150)" }) -- after the string was built: not in it
    ok(ns.UI.ConfirmUpload())
    eq(ns.db.meta.uploaded, ns.db.meta.sealed, "the uploaded revision is remembered")
    ok(ns.UI.ExportState().drop, "drop button after the upload")
    local total, uploaded = Web.Counts()
    eq(total, 3)
    eq(uploaded, 2)
    ns.UI.DropWebData()
    eq(ns.db.web.i[300], nil)
    eq(ns.db.web.q[155], nil)
    ok(ns.db.web.i[301], "not uploaded yet: kept")
    _G.SlashCmdList.WORLDCODEX("web drop all")
    eq(ns.db.web.i[301], nil, "drop all")
    -- a dropped record collected again is a new change for the next upload
    Web.OnTurnedIn(155, 500)
    ok(ns.db.web.q[155].rv > ns.db.meta.uploaded)
end)

-- ---------------------------------------------------------------- reputation, rare creatures, zones, objects

local function ReputationApis(factions)
    _G.C_Reputation = {
        GetNumFactions = function() return #factions end,
        GetFactionDataByIndex = function(i) return factions[i] end,
        GetFactionDataByID = function(id)
            for _, f in ipairs(factions) do
                if f.factionID == id then return f end
            end
            return nil
        end,
    }
end

test("reputation changes belong to the mob killed or the quest turned in, chat and event count once", function()
    local env = Env()
    ReputationApis({ { factionID = 72, name = "Stormwind", currentStanding = 100, reaction = 5 } })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    ns.Dispatch("PLAYER_ENTERING_WORLD")
    Damage(env, ns, MOB)
    Die(env, ns, MOB)
    ns.Dispatch("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Stormwind increased by 25.")
    ns.Dispatch("FACTION_STANDING_CHANGED", 72, 125)
    Advance(ns, 2)
    local rg = ns.db.sources[1234].rg[72]
    eq(rg[1], 1, "one change, reported twice")
    eq(rg[2], 25)
    -- only the event (no chat line): the difference to the known standing
    Damage(env, ns, MOB2)
    Die(env, ns, MOB2)
    ns.Dispatch("FACTION_STANDING_CHANGED", 72, 150)
    Advance(ns, 2)
    eq(ns.db.sources[1234].rg[72][2], 50)
    eq(ns.db.sources[1234].rg[72][1], 2)
    -- long after any kill: nobody gets it
    Advance(ns, 10)
    ns.Dispatch("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Stormwind increased by 5.")
    Advance(ns, 2)
    eq(ns.db.sources[1234].rg[72][1], 2, "a change without a cause is not counted")
    eq(select(1, ns.Factions.ParseLine("Reputation with Stormwind decreased by 10.")), "Stormwind")
    eq(select(2, ns.Factions.ParseLine("Reputation with Stormwind decreased by 10.")), -10)
    -- shared like counts, validated by the receiver
    local snap = ns.Store.Snapshot({})
    eq(snap.src[1234].rg[72][2], 50)
    local clean = ns.Store.ValidateSnapshot(ns.Codec.Decode(ns.Codec.Encode(snap)))
    eq(clean.src[1234].rg[72][1], 2)
    snap.src[1234].rg = { [72] = { 0, 5 }, [-1] = { 1, 1 }, [73] = { 1, 2.5 } }
    eq(ns.Store.ValidateSnapshot(snap).src[1234].rg, nil, "bad entries dropped")
    eq(ns.Factions.Name(72), "Stormwind")
    eq(ns.Factions.Sources(72)[1234], true)
end)

test("reputation of a quest turn-in, and the community layer without the own upload", function()
    local env = UploadedEnv(40)
    env.community.sources["quest:155"] =
        { nm = "The Defias", k = "quest", n = 12, l = {}, rg = { [72] = { 12, 3000 } } }
    env.community.rx = { [72] = "{n1;s9:quest:155}" }
    env.community.packed = 1
    ReputationApis({ { factionID = 72, name = "Stormwind", currentStanding = 100, reaction = 5 } })
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local q = ns.Store.EnsureSource("quest:155", "The Defias", "quest")
    q.attempts, q.rg = 2, { [72] = { 2, 500 } }
    ns.db.baseline = { gen = 1, src = { ["quest:155"] = { n = 2, l = {}, rg = { [72] = { 2, 500 } } } } }
    local rg = ns.Factions.ForSource("quest:155")[72]
    eq(rg[1], 12, "own 2 + community 12 - own upload 2")
    eq(rg[2], 3000)
    eq(ns.Factions.Sources(72)["quest:155"], true, "community index")
    ok(ns.Factions.AllIds()[72])
    QuestUI(env, { id = 156, title = "Report to Goldshire", giver = "Marshal", rewards = {}, choices = {} })
    ns.Dispatch("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Stormwind increased by 250.")
    ns.Dispatch("QUEST_COMPLETE")
    ns.Dispatch("QUEST_TURNED_IN", 156, 0, 0)
    Advance(ns, 2)
    eq(ns.db.sources["quest:156"].rg[72][2], 250, "the turn-in right after the chat line gets it")
    ClearQuestUI()
end)

test("rare creatures: when and where they were last seen, at any distance", function()
    local env = NpcEnv()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    env.units.nameplate1 = { guid = MOB, name = "Mor'Ladim", classification = "rareelite", level = 35, near = false }
    ns.Dispatch("NAME_PLATE_UNIT_ADDED", "nameplate1")
    local rec = ns.db.npcs[1234]
    ok(rec, "a rare is recorded even far away")
    eq(rec.cl, "rareelite")
    ok(rec.ls)
    eq(rec.rz[1429], 1)
    eq(next(rec.sp), nil, "but no location")
    ns.Dispatch("NAME_PLATE_UNIT_ADDED", "nameplate1")
    eq(rec.rz[1429], 1, "seen again soon: the same sighting")
    Advance(ns, 601)
    ns.Dispatch("NAME_PLATE_UNIT_ADDED", "nameplate1")
    eq(rec.rz[1429], 2)
    local snap = ns.Store.Snapshot({ npcs = true })
    eq(snap.np[1234].rz[1429], 2)
    ok(ns.Store.ValidateSnapshot(snap).np[1234].ls)
    env.units.nameplate2 = { guid = OTHER, name = "Kobold", near = false }
    ns.Dispatch("NAME_PLATE_UNIT_ADDED", "nameplate2")
    eq(ns.db.npcs[5678], nil, "ordinary mobs far away are not")
end)

test("world map button: its menu hides the icons and removes the marked spots", function()
    local env = NpcEnv()
    local ns = Stub.Boot(ROOT, env)
    FakeWorldMap(1429)
    ns.MapPins.UpdateButton()
    local b = ns.MapPins.mapButton
    ok(b, "button made")
    ns.MapPins.focus = { key = 1234 }
    local menu = ns.Widgets.Menu(b, {
        { label = "x", checked = true, fn = function() end },
    })
    ok(menu and menu.rows[1], "menu rows")
    menu:Hide()
    -- the real entries: icons off, then remove the focus
    ns.db.settings.mapIcons = true
    b:GetScript("OnClick")(b)
    b.wcxMenu.rows[1]:GetScript("OnClick")(b.wcxMenu.rows[1])
    eq(ns.db.settings.mapIcons, false, "icons switched off")
    b:GetScript("OnClick")(b)
    b.wcxMenu.rows[2]:GetScript("OnClick")(b.wcxMenu.rows[2])
    eq(ns.MapPins.focus, nil, "marked spots removed")
    ns.db.settings.mapButton = false
    ns.Fire("SETTINGS_CHANGED", "mapButton", false)
    ok(not b:IsShown(), "button hidden by the option")
end)

test("mob casts: hidden spell ids are counted, readable ones recorded as abilities", function()
    local env = NpcEnv()
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    env.units.target = { guid = MOB, name = "Kobold Geomancer" }
    local SECRET = {}
    _G.issecretvalue = function(v) return v == SECRET end
    ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "target", SECRET, SECRET)
    eq(ns.counts["mob casts: seen"], 1)
    eq(ns.counts["mob casts: no spell id"], 1)
    eq(ns.secrets["mob cast: spell id"], 1)
    eq(ns.db.npcs[1234], nil, "nothing recorded")
    ns.Dispatch("UNIT_SPELLCAST_SUCCEEDED", "target", "Cast-3-1-1-1-133-0001", 133)
    eq(ns.counts["mob casts: recorded"], 1)
    eq(ns.db.npcs[1234].ab[133], 1)
    _G.issecretvalue = nil
end)

test("website data of older versions moves into the NPC records", function()
    local env = Env()
    env.saved.web = {
        m = { [1234] = { ct = 7, ab = { [9053] = 4 } } },
        q = { [200] = { km = { [1] = { [1234] = 3 } } }, [201] = { km = { [1] = { [5678] = 1 } }, xp = { 100, 5 } } },
        i = {},
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.db.npcs[1234].ct, 7)
    eq(ns.db.npcs[1234].ab[9053], 4)
    eq(ns.db.npcs[1234].ko[200][1], 3)
    eq(ns.db.npcs[5678].ko[201][1], 1)
    eq(ns.db.web.m, nil)
    eq(ns.db.web.q[200], nil, "a record with nothing left is dropped")
    eq(ns.db.web.q[201].km, nil)
    eq(ns.db.web.q[201].xp[1], 100, "website data stays")
    ok(ns.db.npcs[1234].rv, "news for the next share string")
end)

test("npc page: facts and rare spawn in the overview; abilities, objective of and reputation tabs", function()
    local _, ns = PageEnv()
    _G.C_CreatureInfo =
        { GetCreatureTypeInfo = function(id) return id == 7 and { id = 7, name = "Humanoid" } or nil end }
    ReputationApis({ { factionID = 72, name = "Stormwind" } })
    ns.db.npcs[1234] = {
        nm = "Kobold",
        sp = {},
        ct = 7,
        cl = "rare",
        ls = ns.time() - 7200,
        rz = { [1429] = 2 },
        ab = { [9053] = 5 },
        ko = { [200] = { [1] = 3 } },
    }
    ns.db.sources[1234].cls = "rare"
    ns.db.sources[1234].rg = { [72] = { 4, 100 } }
    ns.Lookup.Invalidate()
    ns.Page.Show({ type = "source", id = 1234 })
    local st = ns.Page._State()
    ok(st.sub:find("Humanoid", 1, true), "creature type in the header: " .. st.sub)
    local tabs = table.concat(st.tabs, ",")
    for _, t in ipairs({ "abilities", "objective", "reputation" }) do
        ok(tabs:find(t, 1, true), t .. " in " .. tabs)
    end
    local seen = {}
    for _, section in ipairs(st.details.sections) do
        seen[section.title] = true
    end
    ok(seen["NPC"] and seen["Rare spawn"], "what it is and where the rare was seen are in the overview")
    ns.Page.Show({ type = "source", id = 1234, tab = "abilities" })
    st = ns.Page._State()
    eq(st.rows[1].spellId, 9053)
    eq(st.rows[1].n, 5)
    ns.Page.Show({ type = "source", id = 1234, tab = "objective" })
    eq(ns.Page._State().rows[1].openId, "quest:200")
    ns.Page.Show({ type = "source", id = 1234, tab = "reputation" })
    st = ns.Page._State()
    eq(st.rows[1].gain, "+25")
    eq(st.rows[1].openType, "faction")
    ns.Page.Show({ type = "faction", id = 72 })
    st = ns.Page._State()
    ns.Page.PickTab(st.right, st.tabs[2])
    st = ns.Page._State()
    eq(st.title, "Stormwind")
    eq(st.rows[1].key, 1234)
    local facts = ns.PageSource.RareFacts(1234)
    eq(facts.sections[1].rows[2].label, "Last seen")
    ok(facts.sections[1].rows[2].value:find("2 h ago", 1, true), facts.sections[1].rows[2].value)
    eq(ns.PageSource.NpcFacts(1234).sections[1].rows[1].value, "Humanoid")
    -- the spell page lists who casts it
    ns.Page.Show({ type = "spell", id = 9053 })
    ok(table.concat(ns.Page._State().tabs, ","):find("casters", 1, true))
    _G.C_CreatureInfo = nil
end)

test("item page: reagent for, currency for, starts a quest and contains", function()
    local _, ns = PageEnv()
    ns.db.vendors[777] = { nm = "Quartermaster", sp = {}, i = { [200] = { p = 0, st = 1, x = { [100] = 30 } } } }
    ns.db.recipes[2996] = { pf = "tailoring", mn = 1, mx = 1, r = { [100] = 2 } }
    local q = ns.Store.EnsureSource("quest:300", "A Strange Cloth", "quest")
    q.attempts, q.si = 1, 100
    local bag = ns.Store.EnsureSource("item:100", "Linen Cloth", "container")
    bag.attempts, bag.loot[765] = 5, { d = 5, q = 10 }
    ns.Vendors.indexDirty, ns.Crafting.indexDirty = true, true
    ns.Fire("DATA_CHANGED", "test")
    Advance(ns, 4) -- the indexes are rebuilt by a job
    ns.Page.Show({ type = "item", id = 100 })
    local tabs = table.concat(ns.Page._State().tabs, ",")
    for _, t in ipairs({ "reagent", "currency", "starts", "item" }) do
        ok(tabs:find(t, 1, true), t .. " in " .. tabs)
    end
    ns.Page.Show({ type = "item", id = 100, tab = "currency" })
    local st = ns.Page._State()
    eq(st.rows[1].openId, 200)
    eq(st.rows[1].vendor, "Quartermaster")
    ns.Page.Show({ type = "item", id = 100, tab = "item" })
    eq(ns.Page._State().rows[1].itemId, 765, "what the container holds")
    ns.Page.Show({ type = "item", id = 100, tab = "starts" })
    eq(ns.Page._State().rows[1].openId, "quest:300")
end)

test("object and zone pages, found by the search box", function()
    local _, ns = PageEnv()
    SeedChest(ns, "go:2843", 20, 10)
    ns.Store.AddSpawn(ns.db.sources["go:2843"], 1429, 0.3, 0.3)
    ns.db.npcs[6740] = { nm = "Innkeeper Farley", sp = { [1429] = { [5050] = 2 } }, f = { vendor = true } }
    ns.Lookup.Invalidate()
    ok(ns.Page.Show({ type = "source", id = "go:2843" }))
    local st = ns.Page._State()
    eq(st.type, "object")
    eq(st.tabs[2], "drops")
    ok(st.sub:find("Chest or object", 1, true), st.sub)
    local m = ns.Lookup.ZoneModel(1429)
    eq(m.name, "Map1429")
    eq(m.sections.creatures[1].key, 1234)
    eq(m.sections.objects[1].key, "go:2843")
    eq(m.sections.npcs[1].key, 6740)
    ns.Page.Show({ type = "zone", id = 1429, tab = "creatures" })
    st = ns.Page._State()
    eq(st.type, "zone")
    eq(st.title, "Map1429")
    eq(st.rows[1].what ~= nil, true)
    local found
    for _, e in ipairs(ns.Page.Search("map14")) do
        if e.type == "zone" and e.id == 1429 then found = true end
    end
    ok(found, "zones are found by name")
end)

test("community zone index: a zone's community sources without decoding every record", function()
    local env = LayeredEnv()
    env.community.packed = 1
    env.community.sources[4444] = { nm = "Defias Pillager", k = "mob", n = 30, _ = "{s1:ln30;}" }
    env.community.zx = { [40] = "{n1;n4444;}" }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    eq(ns.Lookup.ZoneKeys(40)[4444], true)
    ok(ns.Lookup.AllZones()[40])
    ns.db.settings.useCommunity = false
    ns.Fire("SETTINGS_CHANGED", "useCommunity")
    eq(ns.Lookup.ZoneKeys(40)[4444], nil, "community switched off")
end)

test("community recipes without reagents read them from the client's recipe data", function()
    local env = LayeredEnv()
    env.community.recipes = {
        [2996] = { pf = "tailoring", mn = 1, mx = 1, sid = 7623 }, -- as merge.py writes them now
        [2997] = { pf = "tailoring", mn = 1, mx = 1, sid = 9999 }, -- the client cannot read it
        [2998] = { pf = "tailoring", mn = 1, mx = 1, r = { [102] = 1 } }, -- no spell id: shipped with reagents
    }
    local calls = 0
    _G.C_TradeSkillUI = {
        GetRecipeSchematic = function(id)
            calls = calls + 1
            if id ~= 7623 then return nil end
            return {
                recipeID = id,
                outputItemID = 2996,
                reagentSlotSchematics = {
                    { reagentType = 1, quantityRequired = 3, reagents = { { itemID = 2589 } } },
                    { reagentType = 1, quantityRequired = 1, reagents = { { itemID = 2320 } } },
                    { reagentType = 0, quantityRequired = 1, reagents = { { itemID = 5000 } } }, -- optional
                },
            }
        end,
    }
    local ns = Stub.Boot(ROOT, env, { filter = CORE_ONLY })
    local r, layer = ns.Crafting.Get(2996)
    eq(layer, "community")
    eq(r.r[2589], 3)
    eq(r.r[2320], 1)
    eq(r.r[5000], nil, "basic reagents only")
    eq(ns.Crafting.Get(2997), nil, "unreadable recipes are skipped")
    eq(ns.Crafting.Get(2998).r[102], 1)
    ok(ns.Crafting.Using(2589)[2996], "reagent for")
    local all = ns.Store.AllItemIds()
    ok(all[2589] and all[2320] and all[102], "reagents are known items (advanced search)")
    local before = calls
    ns.Crafting.Layers()
    eq(calls, before, "read once per loaded file")
    _G.C_TradeSkillUI = nil
end)

test("recipe items are linked with the recipes they teach, and lead to where the recipe comes from", function()
    local names = { [12089] = "Tuxedo Pants", [11479] = "Transmute: Iron to Gold", [18560] = "Radiant Gloves" }
    names[23632] = "Radiant Gloves"
    WithGlobals({
        C_TradeSkillUI = {
            GetRecipeSchematic = function(sid)
                return {
                    name = names[sid],
                    reagentSlotSchematics = {
                        { reagentType = 1, quantityRequired = 1, reagents = { { itemID = 100 } } },
                    },
                }
            end,
        },
        GetProfessions = function() return 6 end,
        GetProfessionInfo = function() return "Tailoring", 1, 165, 225, 1, 114, 197 end,
    }, function()
        local env, ns = PageEnv()
        WorldCodex_CommunityData.recipes = {
            [10035] = { pf = "tailoring", mn = 1, mx = 1, sid = 12089 },
            [3577] = { pf = "alchemy", mn = 1, mx = 1, sid = 11479 },
            [14146] = { pf = "tailoring", mn = 1, mx = 1, sid = 18560 },
            [12695] = { pf = "blacksmithing", mn = 1, mx = 1, sid = 23632 },
            ["enchant:7418"] = { pf = "enchanting", mn = 1, mx = 1, sid = 7418 },
        }
        WorldCodex_CommunityData.recipeItems = { [6342] = { 7418 } }
        local items = ns.db.items
        items[10323] = { n = "Pattern: Tuxedo Pants", cl = 9, sc = 2 }
        items[9304] = { n = "Recipe: Transmute Iron to Gold", cl = 9, sc = 6 }
        items[254106] = { n = "Pattern: Radiant Gloves", cl = 9, sc = 2 }
        items[6342] = { n = "Formel: Brust", cl = 9, sc = 8 }
        items[555] = { n = "Note: Tuxedo Pants", cl = 12 }
        env.items[10035] = { name = "Tuxedo Pants" }
        ns.db.vendors[777] = { nm = "Millie Gregorian", i = { [10323] = { p = 1000 } } }
        ns.Vendors.indexDirty, ns.Crafting.indexDirty = true, true
        ns.Fire("DATA_CHANGED")
        local Ri = ns.RecipeItems
        eq(table.concat(Ri.ForSpell(12089), ","), "10323", "only recipe items")
        eq(Ri.SpellsOf(9304)[1], 11479, "punctuation does not matter")
        eq(table.concat(Ri.SpellsOf(254106), ","), "18560", "the tailoring recipe, not the plans")
        eq(Ri.SpellsOf(6342)[1], 7418, "linked by the community file")
        eq(#Ri.SpellsOf(555), 0)
        eq(Ri.Teacher(12089), "Millie Gregorian")
        eq(Ri.Teacher(18560), nil)
        -- a recipe item looted later is linked when its page asks, without a rebuild
        items[10324] = { n = "Pattern: Tuxedo Pants", cl = 9, sc = 2 }
        ns.Fire("DATA_CHANGED", "loot")
        eq(Ri.SpellsOf(10324)[1], 12089)
        items[10324] = nil
        ns.Fire("DATA_CHANGED")
        local use = ns.Uses.For(10323)[1]
        eq(use.id, "learn")
        ok(use.text:find("Tuxedo Pants"), use.text)
        -- the product's page, the recipe's page and the recipe item's page lead to each other
        local function Learn(sections)
            for _, section in ipairs(sections) do
                if section.title == "Learn the recipe" then return section.rows end
            end
        end
        local rows = Learn(ns.PageExtra.MadeSections(10035))
        eq(rows[1].itemId, 10323)
        eq(rows[2].name, "Millie Gregorian")
        ns.Page.Show({ type = "item", id = 10035, tab = "learn" })
        eq(ns.Page._State().rows[1].openId, 10323)
        eq(ns.Page._State().rows[1].way, "Millie Gregorian")
        ns.Page.Show({ type = "spell", id = 12089, tab = "learn" })
        eq(ns.Page._State().rows[1].openId, 10323)
        PickRow(ns, 1)
        local ways = false
        eq(ns.Page._State().id, 10323, "a click opens the recipe item")
        ns.Page.Show({ type = "item", id = 10323, tab = "overview" })
        for _, section in ipairs(ns.Page._State().details.sections) do
            ways = ways or section.title == "Get it yourself"
        end
        ok(ways, "overview of the recipe item")
        ns.Page.Show({ type = "spell", id = 12089, tab = "overview" })
        ok(Learn(ns.Page._State().details.sections), "overview of the recipe")
        ns.Page.Show({ type = "item", id = 10323, tab = "teaches" })
        eq(ns.Page._State().rows[1].openId, 10035)
        ns.Page.Show({ type = "item", id = 6342, tab = "teaches" })
        eq(ns.Page._State().rows[1].openType, "spell", "an enchant has no product: its recipe page")
        rows = Learn(ns.PageExtra.MadeSections(14146))
        eq(rows[#rows].note, "Nobody has recorded a way to this item yet.")
        rows = Learn(ns.PageExtra.MadeSections(12695))
        eq(rows[1].note, "Nobody has recorded where to learn this recipe yet.")
        ns.db.settings.useCommunity = false
        ns.Fire("SETTINGS_CHANGED", "useCommunity")
        Advance(ns, 4)
        eq(#Ri.SpellsOf(6342), 0, "community switched off")
        ok(#Ri.Diagnose(10323) >= 1)
        eq(next(ns.errors or {}), nil, "no errors while rendering")
    end)
end)

local savedG = {}
for k, v in pairs(_G) do
    savedG[k] = v
end

-- Optional filter: `luajit tests/run.lua <substring of test name>`
local filter = arg and arg[1]
local selected = {}
for _, t in ipairs(tests) do
    if not filter or t.name:find(filter, 1, true) then selected[#selected + 1] = t end
end
tests = selected

for _, t in ipairs(tests) do
    local okRun, err = xpcall(t.fn, debug.traceback)
    for k in pairs(_G) do
        if savedG[k] == nil then _G[k] = nil end
    end
    for k, v in pairs(savedG) do
        _G[k] = v
    end
    if okRun then
        print("ok    " .. t.name)
    else
        failures = failures + 1
        print("FAIL  " .. t.name .. "\n" .. tostring(err))
    end
end
print(string.format("\n%d tests, %d failures", #tests, failures))
os.exit(failures == 0 and 0 or 1)
