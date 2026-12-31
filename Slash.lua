local _, ns = ...

local L = ns.L

-- { what to type after /worldcodex, what it does }
local HELP = {
    { "", L["open the WorldCodex window (items, creatures, zones, farming, My Codex)"] },
    { "tutorial", L["how to use WorldCodex"] },
    { "item <name|id|link>", L["open the item page (sources, rates, prices)"] },
    { "print <item>", L["the same in chat"] },
    { "mob <name|id>", L["open the page of a mob or other source"] },
    { "target", L["open the page of your target"] },
    { "here", L["page of the zone you are in, with what is left to discover there"] },
    { "compare", L["where your drop rates differ from everyone else's"] },
    { "goto <item|source> | goto stop", L["navigate to the best farming spot, or stop"] },
    { "goal <item> [count] | goal clear [item]", L["set a farming goal (no count: dialog), or remove it"] },
    { "tracker [show|hide]", L["show or hide the goal tracker"] },
    { "frames reset", L["put the goal tracker and the arrow back to their places"] },
    { "session [end]", L["current farming session"] },
    { "ah [all|scan|stop|auto on|auto off|<item>]", L["auction house scanning"] },
    { "sync [on|off|now]", L["guild and group sharing"] },
    { "upload", L["share string and the address to upload it to the community data"] },
    { "export [string|json] | import", L["export or import data"] },
    { "web [drop|drop all]", L["website-only data: status, drop what is uploaded (or everything)"] },
    { "report | top [n] | kinds | status | kpi [codex|achievements|records|dev]", L["statistics"] },
    { "options | prune | clear confirm", L["options, remove small old sources, delete all data"] },
    {
        "diag [clear|loot|perf|item <id>|recipe <id>|gear|trainer|quests|ah|map]",
        L["technical details for bug reports (English)"],
    },
}

-- "Linen Cloth 20" -> item id, 20; a number alone is an item id.
local function ItemAndCount(rest)
    if rest:match("^%d+$") then return tonumber(rest), nil end
    local count = tonumber(rest:match("(%d+)%s*$"))
    local query = count and rest:gsub("%s*%d+%s*$", "") or rest
    return ns.Nav.FindItem(ns.Trim(query)), count
end

local function AH(rest)
    local db = ns.db
    local low = rest:lower()
    if low == "all" then
        if ns.AH.LeftToAddon(true) then return end
        local n = ns.AH.QueueStale(true)
        ns.Print(
            string.format(L["queued %d items for AH scan"], n)
                .. (ns.AH.open and "" or (" - " .. L["open the auction house"]))
        )
    elseif low == "scan" or low == "full" then
        ns.AH.FullScan()
    elseif low == "stop" then
        ns.AH.Stop()
        ns.Print(L["AH scan stopped"])
    elseif low == "auto on" or low == "auto off" then
        db.settings.autoScanAH = low == "auto on"
        ns.Print(L["auto scan on AH open"] .. ": " .. (db.settings.autoScanAH and L["on"] or L["off"]))
    elseif rest ~= "" then
        if ns.AH.LeftToAddon(true) then return end
        local id = ns.Nav.FindItem(rest)
        if id then
            ns.AH.Queue(id, true)
            ns.Print(string.format(L["queued %s for AH scan"], ns.ItemName(id, true)))
        else
            ns.Print(string.format(L["nothing found for '%s'"], rest))
        end
    else
        ns.Print(ns.AH.Status())
    end
end

-- Last loot windows: where they were, how many slots, which sources got the items.
local function DiagLoot()
    local log = ns.Collector.LootLog()
    if #log == 0 then
        ns.Print("no loot windows recorded since login")
        return
    end
    for _, e in ipairs(log) do
        local where = " map=" .. tostring(e.map) .. (e.pos and "" or " (no position)")
        if e.zone then where = where .. " zone=" .. e.zone end
        ns.Print(
            string.format(
                "%s slots=%d%s%s%s%s%s -> %s%s",
                ns.date("%H:%M:%S", e.t),
                e.slots,
                e.instance and (" instance=" .. tostring(e.instance)) or "",
                where,
                e.grouped and " group" or "",
                e.combat and " combat" or "",
                e.noSource and " no-source-guid" or "",
                #e.keys > 0 and table.concat(e.keys, ", ") or ("nothing recorded (dupes=" .. e.dupes .. ")"),
                e.needed
                        and string.format(
                            " | quest needs: %s; quest items: %s",
                            table.concat(e.needed, ", "),
                            e.quest or "-"
                        )
                    or ""
            )
        )
    end
end

-- Slow WorldCodex calls and long frames with WorldCodex's share of them (Core.lua watchdog).
local function DiagPerf()
    local slow = ns.slow
    if #slow.calls == 0 and #slow.frames == 0 and not next(ns.errors) then
        ns.Print("no slow calls, long frames or errors recorded since login")
    end
    if #slow.frames > 0 then
        ns.Print("long frames (game frozen for >= 250 ms) and how much of it was WorldCodex:")
        for _, e in ipairs(slow.frames) do
            ns.Print(
                string.format(
                    "  %s  frame %d ms, WorldCodex %d ms%s",
                    ns.date("%H:%M:%S", e.t),
                    e.ms,
                    e.mine,
                    e.top and string.format(" (largest: %s, %d ms)", e.top, e.topMs) or ""
                )
            )
        end
    end
    if #slow.calls > 0 then
        ns.Print("WorldCodex calls of 50 ms or more:")
        for _, e in ipairs(slow.calls) do
            ns.Print(string.format("  %s  %d ms  %s", ns.date("%H:%M:%S", e.t), e.ms, e.what))
        end
    end
    for name, p in pairs(ns.perf) do
        ns.Print(
            string.format(
                "%s: %d calls, average %.1f ms, slowest %.1f ms%s",
                name,
                p.n,
                p.total / p.n,
                p.max,
                (p.worst or "") ~= "" and " (" .. p.worst .. ")" or ""
            )
        )
    end
    local states = {}
    for _, kind in ipairs({ "Combat", "Encounter", "ChallengeMode", "PvPMatch", "Map", "Chat" }) do
        local r = ns.Restricted(kind)
        if r ~= nil then states[#states + 1] = kind .. "=" .. (r and "on" or "off") end
    end
    if #states > 0 then ns.Print("client restrictions: " .. table.concat(states, ", ")) end
    local counts = {}
    for what, n in pairs(ns.counts) do
        counts[#counts + 1] = string.format("%s: %s", what, tostring(n))
    end
    if #counts > 0 then
        table.sort(counts)
        ns.Print("counters: " .. table.concat(counts, " | "))
    end
    local hidden = {}
    for what, n in pairs(ns.secrets) do
        hidden[#hidden + 1] = string.format("%s %dx", what, n)
    end
    if #hidden > 0 then
        table.sort(hidden)
        ns.Print("values the client hid (secret): " .. table.concat(hidden, ", "))
    end
    local errs = {}
    for msg, e in pairs(ns.errors) do
        errs[#errs + 1] = { msg = msg, n = e.n, where = e.where }
    end
    if #errs > 0 then
        table.sort(errs, function(a, b) return a.n > b.n end)
        ns.Print("WorldCodex Lua errors (passed to the error handler at most once a minute each):")
        for i = 1, math.min(10, #errs) do
            local e = errs[i]
            ns.Print(string.format("  %dx  %s  (while: %s)", e.n, e.msg:sub(1, 160), tostring(e.where)))
        end
    end
    local update = (C_AddOns and C_AddOns.UpdateAddOnMemoryUsage) or UpdateAddOnMemoryUsage
    local get = (C_AddOns and C_AddOns.GetAddOnMemoryUsage) or GetAddOnMemoryUsage
    if update and get then
        pcall(update)
        local ok, kb = pcall(get, "WorldCodex")
        if ok and kb then ns.Print(string.format("WorldCodex memory: %.1f MB", kb / 1024)) end
    end
    -- which Blizzard art the window could use (journal / quest / inset), once the window was opened
    local W = ns.Widgets
    if W then
        local chrome = ns.Page and ns.Page._State().chrome
        ns.Print(string.format("UI: window %s, pages %s", tostring(chrome or "-"), tostring(W.pageStyle or "-")))
    end
end

-- Art of the icon frames (W.CLASS_ART, quality border) and whether the client has it; with text, the
-- client's atlases whose names contain it (at most 40).
local function DiagAtlas(text)
    local W = ns.Widgets
    if text == "" then
        for cls, art in pairs(W.CLASS_ART) do
            ns.Print(
                string.format(
                    "%s: ring %s %s, badge %s %s",
                    cls,
                    art.ring,
                    tostring(W.HasAtlas(art.ring)),
                    art.badge,
                    tostring(W.HasAtlas(art.badge))
                )
            )
        end
        local border = W.QualityArt()
        ns.Print("quality border: " .. (border and (border.file or border.atlas) or "none"))
        return
    end
    local found, listed = W.FindAtlases(text)
    if not listed then return ns.Print("this client cannot list its atlases") end
    ns.Print(string.format('%d atlases contain "%s"', #found, text))
    for i = 1, math.min(40, #found) do
        ns.Print(found[i])
    end
end

-- Moves the elite / rare art of the pictures on screen for this session: /wcx diag frame [dx dy scale
-- ring] (dx/dy in pixels of the 58 px target portrait, added to the built-in placement; scale = the art's
-- size, ring = the gold ring's size per icon size). Prints the values in use.
local function DiagFrame(text)
    local W, tune = ns.Widgets, ns.Widgets.ringTune
    local dx, dy, scale, ring = text:match("^(%S+)%s*(%S*)%s*(%S*)%s*(%S*)$")
    tune.dx = tonumber(dx) or tune.dx
    tune.dy = tonumber(dy) or tune.dy
    tune.scale = tonumber(scale) or tune.scale
    W.RING_SCALE = tonumber(ring) or W.RING_SCALE
    if ns.Page.IsShown() then ns.Page.Refresh() end
    ns.Print(string.format("frame: dx %s, dy %s, scale %s, ring %s", tune.dx, tune.dy, tune.scale, W.RING_SCALE))
end

local function PrintLines(lines)
    for _, line in ipairs(lines) do
        ns.Print(line)
    end
end

local function DiagBlocked()
    local list = ns.db.diag or ns.blocked
    if not list or #list == 0 then
        ns.Print("no blocked actions recorded")
        return
    end
    ns.Print("blocked actions saved so far, newest first (/wcx diag clear empties the list):")
    for _, e in ipairs(list) do
        ns.Print(
            string.format(
                "%s %s %s() while: %s%s",
                ns.date("%Y-%m-%d %H:%M:%S", e.t),
                e.event,
                e.func,
                e.context or "?",
                e.combat and " (in combat)" or ""
            )
        )
        if e.stack and e.stack ~= "" then ns.Print(e.stack) end
    end
end

local function DiagClear()
    ns.db.diag = nil
    for i = #ns.blocked, 1, -1 do
        ns.blocked[i] = nil
    end
    ns.Print("blocked-action log cleared")
end

local function ItemArg(text) return ns.ItemIdFromLink(text) or tonumber(text) end

-- /wcx diag <topic> [argument]; without a topic it prints the blocked actions.
local DIAG = {
    ah = function() PrintLines(ns.AH.adapters.modern.Diagnose()) end,
    atlas = DiagAtlas,
    clear = DiagClear,
    frame = DiagFrame,
    dresser = function() PrintLines(ns.Dresser.Diagnose()) end,
    gear = function() PrintLines(ns.Gear.Diagnose()) end,
    item = function(text) PrintLines(ns.Items.Diagnose(ItemArg(text))) end,
    loot = DiagLoot,
    map = function() PrintLines(ns.MapPins.Diagnose()) end,
    perf = DiagPerf,
    prices = function(text) PrintLines(ns.PriceAddons.Diagnose(ItemArg(text))) end,
    quests = function() PrintLines(ns.Web.Diagnose()) end,
    recipe = function(text) PrintLines(ns.RecipeItems.Diagnose(ItemArg(text))) end,
    trainer = function() PrintLines(ns.Trainers.Diagnose()) end,
}
DIAG.quest = DIAG.quests

local function Diag(arg)
    local topic, text = arg:match("^(%a*)%s*(.-)$")
    local fn = DIAG[topic]
    if fn then return fn(text) end
    if arg == "" then return DiagBlocked() end
    local topics = ns.Keys(DIAG)
    table.sort(topics)
    ns.Print(
        string.format('unknown topic "%s"; there are: %s', topic ~= "" and topic or arg, table.concat(topics, ", "))
    )
end

-- Item / source pages need the UI files; without them the commands print to chat instead.
local function OpenItem(query)
    if not ns.Page or query == "" then return false end
    local id = ns.Nav.FindItem(query)
    if not id then
        local hit = ns.Lookup.Search(query, 1)[1]
        id = hit and hit.type == "item" and hit.id or nil
    end
    if not id then return false end
    return ns.Page.Open({ type = "item", id = id })
end

local function OpenSource(query)
    if not ns.Page or query == "" then return false end
    local key = ns.Report.FindSource(query)
    if key == nil then return false end
    return ns.Page.Open({ type = "source", id = key })
end

-- /wcx goal <item> [count] | clear [item]: without a count the goal dialog asks for it (UI/Goals.lua).
local function Goal(rest)
    if rest:lower():match("^clear%f[%s%z]") then
        local q = ns.Trim(rest:sub(6))
        if q == "" then
            ns.Farm.ClearGoal(nil)
            ns.Print(L["all goals removed"])
        else
            local id = ns.Nav.FindItem(q)
            if not id or not ns.db.farm.goals[id] then
                ns.Print(string.format(L["no goal found for '%s'"], q))
            else
                ns.Farm.ClearGoal(id)
                ns.Print(string.format(L["goal removed: %s"], ns.ItemName(id, true)))
            end
        end
    else
        local id, count = ItemAndCount(rest)
        if not id then
            ns.Print(string.format(L["usage: %s"], "/worldcodex goal <item> <count>"))
            return
        end
        if count or not ns.GoalDialog then
            ns.Farm.SetGoal(id, count or 20)
        else
            ns.GoalDialog.Open(id)
        end
    end
end

-- What the commands do, each with the rest of the line; aliases below.
local COMMANDS = {}

function COMMANDS.show() ns.Browser.Toggle() end

function COMMANDS.item(rest)
    if not OpenItem(rest) then ns.Report.PrintItem(rest) end
end

function COMMANDS.print(rest) ns.Report.PrintItem(rest) end

function COMMANDS.mob(rest)
    if not OpenSource(rest) then ns.Report.PrintSource(rest) end
end

function COMMANDS.target()
    if ns.Page then ns.Page.OpenHovered() end
end

function COMMANDS.here()
    if not (ns.PageZone and ns.PageZone.ShowHere()) then ns.Print(L["the current zone is not known"]) end
end

function COMMANDS.compare()
    if ns.Page then
        ns.Page.Show({ type = "compare", id = "all" })
    else
        ns.Report.PrintDifferences()
    end
end

COMMANDS["goto"] = function(rest) ns.Nav.Goto(rest) end

function COMMANDS.goal(rest) Goal(rest) end

function COMMANDS.tracker(rest)
    local low = rest:lower()
    if low == "show" or low == "on" then
        ns.Tracker.SetShown(true)
    elseif low == "hide" or low == "off" then
        ns.Tracker.SetShown(false)
    else
        ns.Tracker.SetShown(not ns.db.settings.tracker)
    end
end

function COMMANDS.frames(rest)
    if rest == "reset" and ns.Widgets then
        ns.Widgets.ResetPositions()
        ns.Print(L["frame positions reset"])
    else
        ns.Print(string.format(L["usage: %s"], "/worldcodex frames reset"))
    end
end

function COMMANDS.session(rest)
    if rest == "end" then ns.Farm.End() end
    ns.Browser.Toggle("farming")
end

function COMMANDS.ah(rest) AH(rest) end

function COMMANDS.sync(rest)
    local low = rest:lower()
    if low == "on" or low == "off" then ns.db.settings.sync = low == "on" end
    if low == "now" then ns.Sync.Now() end
    ns.Print(ns.Sync.Status())
end

function COMMANDS.export(rest) ns.UI.ShowExport(ns.Trim(rest):lower()) end

function COMMANDS.upload()
    ns.UI.ShowExport("string")
    if ns.UPLOAD_URL then
        ns.Print(string.format(L["Upload this text at %s to add your data to the community data."], ns.UPLOAD_URL))
    end
end

function COMMANDS.web(rest)
    local low = rest:lower()
    if low == "drop" then
        ns.Print(ns.Web.DropUploaded())
    elseif low == "drop all" then
        ns.Print(string.format(L["Dropped %d website records."], (ns.Web.Drop(true))))
    else
        ns.Print(ns.Web.Status())
    end
end

function COMMANDS.import() ns.UI.ShowImport() end

function COMMANDS.report() ns.UI.ShowReport() end

function COMMANDS.top(rest) ns.Report.PrintTop(tonumber(rest) or 20) end

function COMMANDS.kinds() ns.Report.PrintKinds() end

function COMMANDS.status() ns.Report.PrintStatus() end

function COMMANDS.kpi(rest)
    local tabs = { dev = "dev", developer = "dev", codex = "codex", achievements = "achievements", records = "records" }
    ns.UI.ShowKPI(tabs[rest:lower()])
end

function COMMANDS.tutorial() ns.Tutorial.Open() end

function COMMANDS.options() ns.Options.Open() end

function COMMANDS.prune() ns.Print(string.format(L["removed %d small, old sources"], ns.Store.Prune())) end

function COMMANDS.clear(rest)
    if rest == "confirm" then
        ns.Store.Wipe()
        ns.Print(L["all recorded data wiped"])
        -- the modules still hold what they had read this session
        if ReloadUI then ReloadUI() end
    else
        ns.Print(L["this deletes all recorded data - type /worldcodex clear confirm"])
    end
end

function COMMANDS.diag(rest) Diag(rest:lower()) end

function COMMANDS.help()
    for _, line in ipairs(HELP) do
        ns.Print("/worldcodex" .. (line[1] ~= "" and " " or "") .. line[1] .. " - " .. line[2])
    end
end

local ALIASES = {
    i = "item",
    source = "mob",
    diff = "compare",
    nav = "goto",
    farm = "session",
    guide = "tutorial",
    welcome = "tutorial",
    config = "options",
}

local function Slash(msg)
    if not ns.db then return end
    ns.context = "slash /worldcodex " .. tostring(msg)
    local cmd, rest = (msg or ""):match("^(%S*)%s*(.-)$")
    cmd = cmd == "" and "show" or cmd:lower()
    local run = COMMANDS[ALIASES[cmd] or cmd]
    if run then
        run(ns.Trim(rest))
    else
        ns.Print(string.format(L["unknown command '%s' - try /worldcodex help"], cmd))
    end
end
ns.Slash = Slash

SLASH_WORLDCODEX1 = "/worldcodex"
SLASH_WORLDCODEX2 = "/wcx"
SlashCmdList["WORLDCODEX"] = Slash

-- Public API for other addons and macros.
local API = ns.API
API.GetPrice = function(itemId) return ns.Prices.Get(itemId) end
API.RankSources = function(itemId) return ns.Nav.Rank(itemId) end
API.GetDropRate = function(sourceKey, itemId)
    local d, n = ns.Store.Combined(sourceKey, itemId)
    return n > 0 and d / n or nil, d, n
end
API.Goto = function(query) return ns.Nav.Goto(query) end

-- Copies, so callers can keep or change the result without touching the addon's data.
local function Copy(v, seen)
    if type(v) ~= "table" then return v end
    seen = seen or {}
    if seen[v] then return seen[v] end
    local c = {}
    seen[v] = c
    for k, x in pairs(v) do
        c[k] = Copy(x, seen)
    end
    return c
end

-- All sources of an item grouped into sections ("drop", "gather", "contained", "quest", "process").
-- layer: "all" (default), "mine" or "others".
API.GetItemSources = function(itemId, layer) return Copy(ns.Lookup.ItemModel(itemId, layer)) end
-- Drop table, coin and related sources of a mob / node / container / quest key.
API.GetSourceDrops = function(sourceKey, layer) return Copy(ns.Lookup.SourceModel(sourceKey, layer)) end
-- Personal numbers against everyone else's for (source, item).
API.Compare = function(sourceKey, itemId) return Copy(ns.Store.Compare(sourceKey, itemId)) end
-- Open pages (needs the UI; returns false without it).
API.OpenItem = function(itemId) return ns.Page and ns.Page.Open({ type = "item", id = itemId }) or false end
API.OpenSource = function(sourceKey) return ns.Page and ns.Page.Open({ type = "source", id = sourceKey }) or false end
API.OpenHovered = function() return ns.Page and ns.Page.OpenHovered() or false end
API.Print = ns.Print
