local _, ns = ...

-- Browse lists of the WorldCodex window: items, sources, auction house, zones, what the search box found and (with the
-- farming features) farming. They are pages of type "list" on the left page (UI/Page.lua): a click on a row opens its
-- entry on the right page. The window's search box finds everything everywhere; each list has its own filter box (top
-- right of the left page) that narrows only that list.
local L = ns.L
local W, C = ns.Widgets, ns.Charts
local P = ns.Page
local B = {}
ns.Browser = B

-- tab = list shown last; data = its rows (default order); query[list] = filter text per list;
-- reset[list] = scroll back to the top on the next build (new search or filter); bagsOnly = the
-- "In my bags" tab of the item lists. bagsOnly is not saved: it is on again after every login
-- and /reload (user decision). view = the tab of the item lists on screen: "bags", "all" or "recent".
-- sourceTab = the page tab of the sources list shown last (mobs, professions, ...), groups = the rows of
-- each of them; zone = the map of the zones section
-- (UI/ZoneMap.lua): the map shown, the player's zone when it was chosen, the pin opened last, the pin groups hidden.
local state = {
    tab = "items",
    data = {},
    view = "bags",
    query = {},
    reset = {},
    bagsOnly = true,
    sourceTab = "mobs",
    zone = { map = false, here = false, picked = false, hidden = {} },
    groups = {},
}

local function Price(v) return v and v > 0 and ns.CoinShort(v) or "-" end

local ItemIcon = P.ItemRowIcon
local function ItemMarks(r) return ns.ItemQuality(r.id) end
-- The name of an item, and under it its type and the text of the column `second`, whose header stands next to the
-- name's for sorting (as in the sources list).
local function ItemNameCol(second)
    return {
        key = "name",
        title = L["Item"],
        w = 120,
        span = 2,
        text = function(r) return r.label end,
        sub = function(r) return P.Joined(P.ItemType(r, r.id), second.text(r)) end,
        icon = ItemIcon,
        marks = ItemMarks,
    }
end
local function BestCol(title)
    return { key = "best", title = title, w = 214, headOnly = true, text = function(r) return r.best end }
end
local AGE_COL = {
    key = "age",
    title = L["Age"],
    w = 110,
    headOnly = true,
    -- 0: an addon that does not say how old its price is
    text = function(r) return r.age == 0 and (r.addon or "?") or ns.Age(ns.time() + r.age) end,
}
local function ZoneOf(r) return P.ZoneText(r, r.id) end

-- Level and classification of a source row (mobs, quests), worked out only for rows on screen.
local function LevelOf(r)
    if r.lmin == nil then
        local lmin, lmax, cls = ns.Store.SourceLevel(r.id)
        local info = not lmin and type(r.id) == "number" and ns.Npcs and ns.Npcs.Info(r.id)
        if info and info.lv then
            lmin, lmax = info.lv[1], info.lv[2]
        end
        r.lmin, r.lmax = lmin or false, lmax or false
        r.cls = cls or ns.Lookup.Classification(r.id) or false
    end
    return P.LevelText(r)
end

-- Picture of a source row: the NPC's portrait (framed by its classification), the processed item's icon
-- (framed by its quality), else the icon of its kind.
local function SourceIcon(r) return P.SourceIcon(r.id, r.kindKey) end
local function SourceMarks(r) return P.SourceMarks(r, r.id) end

local SOURCE_KIND = { key = "kind", title = L["Kind"], w = 54, headOnly = true, text = function(r) return r.kind end }
local SOURCE_LEVEL = {
    key = "level",
    title = L["Level"],
    w = 54,
    headOnly = true,
    text = LevelOf,
    sort = function(r)
        LevelOf(r)
        return r.lmin or 0
    end,
}

-- Columns of a sources tab. A row has two lines: the name, and under it the kind (for mobs and quests
-- the level: second) and the zone, whose headers stand next to the name's for sorting. So the numbers
-- on the right have room for whole amounts and translated headers.
local function SourceCols(second, farming)
    local cols = {
        {
            key = "name",
            title = L["Source"],
            w = 84,
            span = 3,
            text = function(r) return r.label end,
            sub = function(r) return P.Joined(second.text(r), ZoneOf(r)) end,
            icon = SourceIcon,
            marks = SourceMarks,
            portraits = true,
        },
        second,
        { key = "zone", title = L["Zone"], w = 90, headOnly = true, text = ZoneOf, sort = ZoneOf },
        { key = "n", title = "n", w = 46, align = "RIGHT", text = function(r) return tostring(r.n) end },
        {
            key = "perKill",
            title = L["Items/kill"],
            w = 90,
            align = "RIGHT",
            text = function(r) return string.format("%.2f", r.perKill) end,
        },
        { key = "coin", title = L["Coin/kill"], w = 94, align = "RIGHT", text = function(r) return Price(r.coin) end },
    }
    if farming then
        cols[#cols + 1] =
            { key = "value", title = L["Value"], w = 80, align = "RIGHT", text = function(r) return Price(r.value) end }
    end
    return cols
end

local function ItemCols(best)
    return {
        ItemNameCol(best),
        best,
        {
            key = "rate",
            title = L["Rate"],
            w = 52,
            align = "RIGHT",
            -- a rate from a handful of kills says little: the counts instead of "100.0%"
            text = function(r)
                if r.rate <= 0 then return "-" end
                if r.n < ns.Lookup.FEW then return "|cff888888" .. string.format("%d/%d", r.d, r.n) .. "|r" end
                return ns.Pct(r.rate)
            end,
        },
        {
            key = "n",
            title = "n",
            w = 44,
            align = "RIGHT",
            text = function(r) return r.n > 0 and tostring(r.n) or "-" end,
        },
        { key = "price", title = L["Price"], w = 80, align = "RIGHT", text = function(r) return Price(r.price) end },
    }
end

local MIXED_ICON = {
    zone = "Interface\\Icons\\INV_Misc_Map_01",
    faction = "Interface\\Icons\\INV_Misc_Note_02",
    spell = "Interface\\Icons\\INV_Misc_Book_09",
}

-- Column sets; the farming variants (fastest source, value per kill) are separate tables.
local COLUMNS = {
    ["list:items"] = ItemCols(BestCol(L["Top source"])),
    ["list:items:farm"] = ItemCols(BestCol(L["Best farm"])),
    ["list:sources"] = SourceCols(SOURCE_KIND),
    ["list:sources:farm"] = SourceCols(SOURCE_KIND, true),
    ["list:sources:level"] = SourceCols(SOURCE_LEVEL),
    ["list:sources:level:farm"] = SourceCols(SOURCE_LEVEL, true),
    ["list:zones"] = {
        {
            key = "name",
            title = L["Zone"],
            w = 300,
            text = function(r) return r.label end,
            icon = function() return "Interface\\Icons\\INV_Misc_Map_01" end,
        },
        { key = "kind", title = L["Kind"], w = 100, text = function(r) return r.kind end },
        { key = "n", title = L["Entries"], w = 80, align = "RIGHT", text = function(r) return ns.Num(r.n) end },
    },
    -- pages of every kind: opened last, found by the search box
    ["list:mixed"] = {
        {
            key = "name",
            title = L["Name"],
            w = 240,
            span = 2,
            text = function(r) return r.label end,
            sub = function(r) return r.kind end,
            icon = function(r)
                if r.type == "item" then return ItemIcon(r) end
                if r.type == "source" or r.type == "object" then return P.SourceIcon(r.id, r.kindKey) end
                return MIXED_ICON[r.type]
            end,
            marks = function(r)
                if r.type == "item" then return ItemMarks(r) end
                if r.type == "source" or r.type == "object" then return P.SourceMarks(r, r.id) end
            end,
            portraits = true,
        },
        { key = "kind", title = L["Kind"], w = 240, headOnly = true, text = function(r) return r.kind end },
    },
    ["list:ah"] = {
        ItemNameCol(AGE_COL),
        AGE_COL,
        { key = "min", title = L["min"], w = 70, align = "RIGHT", text = function(r) return Price(r.min) end },
        { key = "avg", title = L["avg"], w = 70, align = "RIGHT", text = function(r) return Price(r.avg) end },
        { key = "max", title = L["max"], w = 70, align = "RIGHT", text = function(r) return Price(r.max) end },
        { key = "price", title = L["market"], w = 76, align = "RIGHT", text = function(r) return Price(r.price) end },
    },
}

-- Page tabs of the sources list: rows by kind; "other" takes every kind no tab names and is left out
-- while empty. level = the level column instead of the kind.
local SOURCE_TABS = {
    { id = "mobs", label = L["Mobs"], level = true, kinds = { "mob" } },
    {
        id = "professions",
        label = L["Professions"],
        kinds = { "herb", "mine", "skin", "fish", "pickpocket", "disenchant", "mill", "prospect", "salvage" },
    },
    { id = "quests", label = L["Quests"], level = true, kinds = { "quest" } },
    { id = "objects", label = L["Chests & objects"], kinds = { "object", "container", "lockpick" } },
    { id = "other", label = L["Other"], kinds = {} },
}
local TAB_OF_KIND = {}
for _, t in ipairs(SOURCE_TABS) do
    for _, kind in ipairs(t.kinds) do
        TAB_OF_KIND[kind] = t.id
    end
end

-- The rows of state.data split by sources tab: { [tab id] = rows }, in the list's order.
local function GroupSources(rows)
    local groups = {}
    for _, t in ipairs(SOURCE_TABS) do
        groups[t.id] = {}
    end
    for _, r in ipairs(rows) do
        local g = groups[TAB_OF_KIND[r.kindKey] or "other"]
        g[#g + 1] = r
    end
    return groups
end

local DEFAULT_SORT = {
    items = { key = "price", desc = true },
    sources = { key = "n", desc = true },
    ah = { key = "price", desc = true },
    zones = { key = "name", desc = false },
}

local SECTION = {
    items = { label = L["Items"], icon = "Interface\\Icons\\INV_Misc_Bag_08" },
    zones = { label = L["Zones"], icon = "Interface\\Icons\\INV_Misc_Map_01" },
    sources = { label = L["Creatures & sources"], icon = "Interface\\Icons\\INV_Misc_Map_01" },
    ah = { label = L["Auction house"], icon = "Interface\\Icons\\INV_Misc_Coin_01" },
    found = { label = L["Search results"], icon = "Interface\\Icons\\INV_Misc_Spyglass_03" },
    farming = { label = L["Farming"], icon = "Interface\\Icons\\INV_Misc_PocketWatch_01" },
}

-- ---------------------------------------------------------------- data

-- Seconds without a keystroke before the filter box filters (shorter fired between keystrokes).
local FILTER_DELAY = 0.6

-- Row caches: building a row (ranking + price summary) is the expensive part, so rows are kept
-- until their item's data changes. full[tab] is the whole list (no filter) in its default order:
-- typing in the filter box only scans it, it never builds or sorts rows (that froze the game).
local nameCache, itemRows, ahRows, full = {}, {}, {}, {}
-- The lists of every item have thousands of rows: they are built as a background job. An outdated list stays on
-- screen until the new one is there.
local IN_BACKGROUND = { items = true, ah = true, sources = true }
local outdated, building = {}, {}

local function Outdate(...)
    for i = 1, select("#", ...) do
        local tab = select(i, ...)
        if IN_BACKGROUND[tab] then
            outdated[tab] = true
        else
            full[tab] = nil
        end
    end
end

local function LowerName(id)
    local n = nameCache[id]
    if not n then
        n = ns.ItemName(id):lower()
        nameCache[id] = n
    end
    return n
end

-- The client knows the item's name (or we stored it); otherwise the row shows "item:<id>" until the
-- name arrives (GET_ITEM_INFO_RECEIVED).
local function Known(id)
    if ns.ItemInfo(id) then return true end
    return ns.Store.ItemFact(id, "n") ~= nil
end

-- With "bags only" ticked, item lists show only what is in the bags (not the equipped gear), also
-- while filter text narrows them.
local function IsItemList(tab) return tab == "items" or tab == "ah" end
local function BagFilter(tab) return IsItemList(tab) and state.view == "bags" end

-- Rows without a name ("item:<id>") match only digits of their id, not every "e" or "t" typed.
local function RowMatches(r, q)
    if q == "" then return true end
    if r.unnamed then return q:find("^%d+$") ~= nil and tostring(r.id):find(q, 1, true) ~= nil end
    return r.name:find(q, 1, true) ~= nil
end

local function ItemRow(id)
    local r = itemRows[id]
    if r then return r end
    local fastest, highest = ns.Nav.Best(id)
    local price = ns.Prices.Get(id)
    local best = fastest and ns.Nav.Label(fastest) or ""
    if not ns.FarmingOn() then
        local top = ns.Lookup.BestSource(id)
        best = top and string.format("%s (%s)", ns.Nav.Label(top), ns.Pct(top.rate)) or ""
    end
    r = {
        type = "item",
        id = id,
        name = LowerName(id),
        label = ns.ItemName(id, true),
        unnamed = not Known(id),
        rate = highest and highest.rate or 0,
        n = highest and highest.n or 0,
        d = highest and highest.d or 0,
        best = best,
        price = price and price.market or 0,
    }
    itemRows[id] = r
    return r
end

local function AhRow(id)
    local r = ahRows[id]
    if r ~= nil then return r or nil end
    local p = ns.Prices.Get(id)
    if not p then
        ahRows[id] = false
        return nil
    end
    r = {
        type = "item",
        id = id,
        name = LowerName(id),
        label = ns.ItemName(id, true),
        unnamed = not Known(id),
        min = p.min or 0,
        avg = p.avg or 0,
        max = p.max or 0,
        price = p.market or 0,
        age = -(p.t or 0),
        addon = p.addon,
    }
    ahRows[id] = r
    return r
end

-- Builders of the whole lists (unfiltered); bags = set of item ids to limit the item lists to.
local Build = {}

function Build.items(bags)
    local out = {}
    local ids = bags
    if not ids then
        -- every item: what WorldCodex knows, plus what the bags hold (also items nothing was recorded
        -- for, so "All items" never hides one of them)
        ids = ns.Store.AllItemIds()
        for id in pairs(ns.BagContents()) do
            ids[id] = true
        end
    end
    for id in pairs(ids) do
        out[#out + 1] = ItemRow(id)
        ns.Yield(16)
    end
    return out
end

function Build.sources()
    local out, values = {}, {}
    for key in pairs(ns.Store.AllSourceKeys()) do
        ns.Yield(32)
        local name, kind = ns.Store.SourceMeta(key)
        local value, _, n = ns.Report.SourceValue(key, values)
        local sum = ns.Store.SourceSummary(key)
        out[#out + 1] = {
            type = "source",
            id = key,
            name = tostring(name):lower(),
            label = tostring(name),
            kind = ns.KIND_LABEL[kind] or kind,
            kindKey = kind,
            n = n or 0,
            perKill = sum.items,
            coin = sum.coin,
            value = value,
        }
    end
    return out
end

function Build.zones()
    local out = {}
    for map in pairs(ns.Lookup.AllZones()) do
        local name = tostring(ns.MapName(map))
        out[#out + 1] = {
            type = "zone",
            id = map,
            name = name:lower(),
            label = name,
            kind = map < 0 and L["Instance"] or L["Zone"],
            n = ns.Lookup.ZoneSize(map),
        }
    end
    return out
end

function Build.ah(bags)
    local out = {}
    -- own scans, guild members' and the community file's prices of this realm (rows without a price
    -- are left out by AhRow)
    for id in pairs(bags or ns.Prices.Ids()) do
        local r = AhRow(id)
        if r then out[#out + 1] = r end
        ns.Yield(16)
    end
    return out
end

-- A row for a page of any kind. hit = what the search found (Lookup.Search), its name and kind.
local KIND_TEXT = { item = L["Item"], zone = L["Zone"], faction = L["Faction"], spell = L["Spell"] }
local function MixedRow(page, hit)
    local r = { type = page.type, id = page.id, kind = KIND_TEXT[page.type] }
    if page.type == "item" then
        r.label, r.unnamed = ns.ItemName(page.id, true), not Known(page.id)
    else
        r.label = hit and tostring(hit.name) or P.EntryName(page)
    end
    if not r.kind then
        r.kindKey = hit and hit.kind or select(2, ns.Store.SourceMeta(page.id))
        r.kind = ns.KIND_LABEL[r.kindKey] or tostring(r.kindKey)
    elseif page.type == "spell" and hit then
        if hit.rank then r.label = r.label .. " (" .. hit.rank .. ")" end
        if hit.recipe then r.kind = L["Recipe"] end
        if hit.level then r.kind = r.kind .. " · " .. L["Level"] .. " " .. hit.level end
    end
    r.name = page.type == "item" and LowerName(page.id) or r.label:lower()
    return r
end

-- The pages opened last, newest first.
function B.Recent()
    local out = {}
    for i, page in ipairs(ns.db.recent) do
        out[i] = MixedRow(page)
    end
    return out
end

function Build.found()
    local out = {}
    for i, hit in ipairs(P.found.hits) do
        out[i] = MixedRow({ type = hit.type, id = hit.id or hit.key }, hit)
    end
    return out
end

local function RowOrder(tab)
    local key, desc = DEFAULT_SORT[tab].key, DEFAULT_SORT[tab].desc
    return function(a, b)
        local va, vb = a[key], b[key]
        if va == vb then return a.name < b.name end
        if type(va) ~= type(vb) then
            va, vb = tostring(va), tostring(vb)
        end
        if desc then return va > vb end
        return va < vb
    end
end

local function SortRows(list, tab)
    if DEFAULT_SORT[tab] then table.sort(list, RowOrder(tab)) end
end

local Showing -- below

local function BuildInBackground(tab)
    if building[tab] then return end
    building[tab], outdated[tab] = true, nil
    local starting = true
    ns.RunQuietJob("list:" .. tab, function() return ns.Sorted(Build[tab](), RowOrder(tab)) end, function(ok, rows)
        building[tab] = nil
        if not ok then return end
        full[tab] = rows
        if starting or not Showing(tab) or (IsItemList(tab) and state.view ~= "all") then return end
        -- data that changed meanwhile waits until the list is opened again
        building[tab] = true
        P.RefreshList()
        building[tab] = nil
    end)
    starting = false
end

-- The rows of the items in the bags. Rows not built yet come from a job; until it is done the rows shown last
-- stay (a few items are done at once).
local bagRows = {} -- list -> its rows shown last
local function BagRows(tab)
    local function Missing()
        local cached = tab == "ah" and ahRows or itemRows
        for id in pairs(ns.BagContents()) do
            if cached[id] == nil then return true end
        end
        return false
    end
    if Missing() and not building.bags then
        building.bags = true
        local starting = true
        ns.RunQuietJob("list:bags", function() Build[tab](ns.BagContents()) end, function(ok)
            building.bags = nil
            if ok and not starting and Showing(tab) and BagFilter(tab) then P.RefreshList() end
        end)
        starting = false
    end
    if building.bags then return bagRows[tab] or {} end
    local rows = Build[tab](ns.BagContents())
    SortRows(rows, tab)
    bagRows[tab] = rows
    return rows
end

-- The rows of a list for filter text q: the cached whole list, filtered in order.
local function Rows(tab, q)
    local all
    if BagFilter(tab) then
        all = BagRows(tab)
    elseif IsItemList(tab) and state.view == "recent" then
        all = B.Recent()
    elseif tab == "found" then
        all = ns.Quietly(Build.found)
    elseif IN_BACKGROUND[tab] then
        if not full[tab] or outdated[tab] then BuildInBackground(tab) end
        all = full[tab] or {}
    else
        all = full[tab]
        if not all then
            all = Build[tab]()
            SortRows(all, tab)
            full[tab] = all
        end
    end
    if q == "" then return all end
    local out = {}
    for _, r in ipairs(all) do
        if RowMatches(r, q) then out[#out + 1] = r end
    end
    return out
end

local function Query(tab) return ns.Trim(state.query[tab] or ""):lower() end

local function IsList(id) return Build[id] ~= nil end

-- ---------------------------------------------------------------- actions

local filterBox

-- Opens the entry of a list row on the right page.
function B.OpenPage(r)
    if not r then return false end
    return P.Show({ type = r.type, id = r.id }, "list")
end

-- "In my bags" or "All items" (the item list on screen follows).
function B.SetBagsOnly(on)
    state.bagsOnly = on and true or false
    local list = P.List()
    if not (list and IsItemList(list.id)) then return end
    ns.context = "browser bags only " .. tostring(state.bagsOnly)
    P.PickTab(P.Sides.left, on and "bags" or "all")
end

function B.BagsOnly() return state.bagsOnly end

-- Controls of the lists, made the first time a list is shown.
local function EnsureWidgets()
    if filterBox then return end
    local layer = P.Frame().pageLayer
    -- filter box of the lists, at the right end of the heading; filters once typing pauses
    local function Apply()
        local tab = state.tab
        if not IsList(tab) then return end
        local text = filterBox:GetText() or ""
        if text == (state.query[tab] or "") then return end
        state.query[tab] = text
        state.reset[tab] = true
        P.RefreshList()
    end
    filterBox = W.SearchBox(layer, 180, Apply, L["Filter list"])
    local token = 0
    W.OnEdit(filterBox, "OnTextChanged", function(_, user)
        if not user then return end
        token = token + 1
        local mine = token
        ns.After(FILTER_DELAY, function()
            if mine == token then Apply() end
        end)
    end)
    filterBox:SetScript("OnEnterPressed", function(self)
        token = token + 1
        self:ClearFocus()
        Apply()
    end)
    W.OnEdit(filterBox, "OnEditFocusGained", function() ns.Lookup.WarmNames() end)
    P.AddWidget(filterBox, function(entry) return entry.type == "list" and IsList(entry.id) and entry.id ~= "found" end)
end

-- Puts the filter box where it belongs: into the panel on the zones' map while that shows a zone, else at the
-- right end of the heading. The list of dungeons has none.
local function PlaceFilter(map)
    filterBox:SetParent(map and map.side or P.Frame().pageLayer)
    filterBox:ClearAllPoints()
    if map then
        filterBox:SetPoint("TOPLEFT", map.side, "TOPLEFT", map.filterX, -map.filterY)
        filterBox:SetShown(map.filterY > 0)
    else
        filterBox:SetPoint("TOPRIGHT", P.Frame(), "TOPLEFT", P.LEFT_R, -(P.PAGE_TOP + 2))
        filterBox:SetShown(not (state.tab == "zones" and state.zone.map))
    end
end

-- ---------------------------------------------------------------- list page renderer

local R = { live = false, sticky = true, noLayers = true, auto = true, Columns = COLUMNS, Custom = {} }
function R.index(id) return IsList(id) end -- the farming page is no list

function R.KeyOf(r) return r.type .. ":" .. tostring(r.id) end

-- The zones start with the player's zone, and again once the player is in another one than when the map
-- was chosen. No map when the client has no art.
local function FollowPlayer()
    local z = state.zone
    local here = ns.PlayerLocation() or false
    if z.map and here == z.here then return end
    z.map, z.here, z.picked = ns.ZoneMap.Home() or false, here, false
end

function R.Prepare(id, _, tab)
    EnsureWidgets()
    if id ~= "found" then state.tab = id end
    if not IsList(id) then return end
    if IsItemList(id) then
        if tab == "bags" or tab == "all" then state.bagsOnly = tab == "bags" end
        local view = state.bagsOnly and "bags" or "all"
        if tab == "recent" and id == "items" then view = tab end
        if view ~= state.view then state.reset[id] = true end
        state.view = view
    end
    local text = state.query[id] or ""
    if filterBox:GetText() ~= text then filterBox:SetText(text) end
    if id == "zones" then FollowPlayer() end
    PlaceFilter()
    -- on the map the filter is for the pins, not for the list of dungeons
    local q = id == "zones" and state.zone.map and "" or Query(id)
    state.data = ns.Profile("browser", Rows, id, q)
    state.groups = id == "sources" and GroupSources(state.data) or {}
    -- ask the client for missing names, a few at a time; rows update as they arrive
    for _, r in ipairs(state.data) do
        if r.unnamed then
            ns.Lookup.WarmNames()
            break
        end
    end
end

function R.Header(id)
    local s = SECTION[id] or SECTION.items
    local sub = ""
    if IsList(id) then
        sub = string.format(L["%d entries"], #state.data)
        if BagFilter(id) then sub = string.format(L["%d items in your bags"], #state.data) end
        if id == "found" then
            if P.found.running then sub = L["Searching..."] end
            return { icon = s.icon, title = string.format(L["Results for %s"], P.found.query), sub = sub }
        end
    end
    return { icon = s.icon, title = s.label, sub = sub }
end

-- The buttons of the list: which columns, more filters, the way back from search results.
function R.Actions(id)
    local list = {}
    local function add(label, on, fn, gap) list[#list + 1] = { label = label, width = 70, on = on, fn = fn, gap = gap } end
    if id == "found" then add(L["Back to the list"], false, P.EndSearch) end
    if IsItemList(id) and not ns.SelfFound() then
        add(L["Drops"], id == "items", function() P.Show({ type = "list", id = "items" }) end)
        add(L["Prices"], id == "ah", function() P.Show({ type = "list", id = "ah" }) end, 0)
    end
    local kind = IsItemList(id) and "items" or id == "sources" and "npcs"
    if kind then add(L["More filters"], false, function() ns.SearchPage.Show(kind) end, 16) end
    if id == "farming" then add(L["Refresh"], false, function() P.Refresh() end) end
    return list
end

-- The sources list's page tabs; the one shown last is chosen again (also after visiting a page). Every
-- tab of the list uses one of two shared tables, so a tab keeps its scroll position only on a refresh.
local function SourceTabs(keep)
    local farm = ns.FarmingOn() and ":farm" or ""
    local tabs = {}
    for _, t in ipairs(SOURCE_TABS) do
        local rows = state.groups[t.id] or {}
        if t.id ~= "other" or #rows > 0 then
            tabs[#tabs + 1] = {
                id = t.id,
                label = t.label,
                count = #rows,
                table = (t.level and "list:sources:level" or "list:sources") .. farm,
                rows = rows,
                empty = not full.sources and L["Loading..."] or nil,
                sourceTab = true,
                default = t.id == state.sourceTab,
                keepOffset = keep and t.id == state.sourceTab,
            }
        end
    end
    return tabs
end

-- The zones: the map, and the dungeons (no positions there) with whatever else no continent holds as a list.
local function ZoneTabs(keep)
    local rows = {}
    for _, r in ipairs(state.data) do
        if r.id < 0 or not ns.Continent(r.id) then rows[#rows + 1] = r end
    end
    return {
        { id = "map", label = L["Map"], custom = "zones", wide = true },
        {
            id = "dungeons",
            label = L["Dungeons"],
            count = #rows,
            table = "list:zones",
            rows = rows,
            keepOffset = keep,
        },
    }
end

-- The items in the bags, every item, the pages opened last; the rows are those of the tab shown (R.Prepare).
local function ItemTabs(id, keep)
    local colset = "list:" .. id
    if ns.FarmingOn() and COLUMNS[colset .. ":farm"] then colset = colset .. ":farm" end
    local tabs = { { id = "bags", label = L["In my bags"] }, { id = "all", label = L["All items"] } }
    if id == "items" then
        local empty = L["Nothing opened yet."]
        tabs[3] = { id = "recent", label = L["Recent"], table = "list:mixed", empty = empty }
    end
    for _, tab in ipairs(tabs) do
        tab.table = tab.table or colset
        tab.rows, tab.keepOffset, tab.default = state.data, keep, tab.id == state.view
        if tab.id == "all" and not full[id] then tab.empty = L["Loading..."] end
        if tab.id == "bags" and building.bags then tab.empty = L["Loading..."] end
    end
    return tabs
end

function R.Tabs(id)
    if id == "farming" then return { { id = "farming", label = L["Farming"], custom = "farming", solo = true } } end
    local keep = not state.reset[id]
    state.reset[id] = nil
    if id == "sources" then return SourceTabs(keep) end
    if id == "zones" and state.zone.map then return ZoneTabs(keep) end
    if IsItemList(id) then return ItemTabs(id, keep) end
    local colset = id == "found" and "list:mixed" or "list:" .. id
    return {
        {
            id = "list",
            label = SECTION[id].label,
            table = colset,
            rows = state.data,
            solo = true,
            keepOffset = keep,
            empty = id == "found" and P.found.running and L["Searching..."] or nil,
        },
    }
end

-- Runs whenever a tab of a list is shown; the right page says what to do while it has no entry.
function R.Select(_, tab)
    if tab and tab.sourceTab then state.sourceTab = tab.id end
    -- the filter box of the map is for the pins (R.Custom.zones)
    if state.tab == "zones" and state.zone.map and tab then PlaceFilter(tab.wide and ns.ZoneMap.last) end
    if tab and tab.custom ~= "farming" then P.Preview(L["Select an entry on the left."]) end
end

R.Open = B.OpenPage

function R.RowTooltip(tt, r)
    if r.type == "item" then return tt:SetHyperlink("item:" .. r.id) end
    if r.type ~= "source" and r.type ~= "object" then
        tt:AddLine(r.label, 1, 1, 1)
        return
    end
    local input = ns.Lookup.InputItem(r.id)
    if input then
        tt:SetHyperlink("item:" .. input)
        tt:AddLine(" ")
    else
        tt:AddLine(r.label, 1, 1, 1)
    end
    tt:AddLine(r.kind, 0.6, 0.6, 0.6)
end

-- Filter text of a list (not the farming report).
function R.Query(id)
    if not IsList(id) then return nil end
    return state.query[id] or ""
end

function R.Filter(id, text)
    if not IsList(id) then return false end
    state.query[id] = text or ""
    state.reset[id] = true
    return true
end

-- Recent sessions on the right page of the farming tab.
local HISTORY_COLS = {
    {
        key = "start",
        title = L["Started"],
        w = 96,
        text = function(h) return ns.date("%m-%d %H:%M", h.start) end,
    },
    {
        key = "duration",
        title = L["Duration"],
        w = 70,
        text = function(h) return ns.Duration((h.last - h.start) / 60) end,
        sort = function(h) return h.last - h.start end,
    },
    {
        key = "kills",
        title = L["Kills"],
        w = 84,
        align = "RIGHT",
        text = function(h) return string.format("%d  (%.0f/h)", h.kills, h.kills / ns.Farm.Hours(h)) end,
    },
    { key = "drops", title = L["Drops"], w = 50, align = "RIGHT", text = function(h) return tostring(h.drops) end },
    {
        key = "perHour",
        title = L["Per hour"],
        w = 96,
        align = "RIGHT",
        text = function(h) return Price(ns.Farm.GoldPerHour(h)) end,
        sort = function(h) return ns.Farm.GoldPerHour(h) end,
    },
}

local function SessionTooltip(tt, h)
    tt:AddLine(ns.date("%Y-%m-%d %H:%M", h.start) .. "  ·  " .. ns.Duration((h.last - h.start) / 60), 1, 1, 1)
    tt:AddDoubleLine(L["Item value"], ns.Coin(h.value), 0.8, 0.8, 0.8, 1, 1, 1)
    tt:AddDoubleLine(L["Coin"], ns.Coin(h.money), 0.8, 0.8, 0.8, 1, 1, 1)
    tt:AddDoubleLine(L["Per hour"], ns.Coin(ns.Farm.GoldPerHour(h)), 0.8, 0.8, 0.8, 1, 1, 1)
    if h.nav then tt:AddLine(L["Farmed with the waypoint arrow"], 0.6, 0.6, 0.6) end
end

local function BuildHistory(parent)
    local fr = CreateFrame("Frame", nil, parent)
    fr:SetAllPoints(parent)
    fr.title = W.Text(fr, "heading")
    fr.title:SetPoint("TOPLEFT", 0, 0)
    fr.title:SetText(L["Recent sessions"])
    fr.table = C.Table(fr, HISTORY_COLS, {
        rows = P.PANEL_ROWS,
        rowH = P.ROW_H,
        width = P.PANEL_W,
        keyOf = function(h) return h.start end,
        onEnter = function(row, h)
            if not GameTooltip then return end
            GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
            SessionTooltip(GameTooltip, h)
            GameTooltip:Show()
        end,
        onLeave = function()
            if GameTooltip then GameTooltip:Hide() end
        end,
    })
    fr.table:SetPoint("TOPLEFT", 0, -30)
    return fr
end

-- Hides every kind of pin but one; shows all of them when it was the only one already.
local function ShowOnly(id)
    local hidden, alone = {}, not state.zone.hidden[id]
    for _, group in ipairs(ns.ZoneMap.GROUPS) do
        if group.id ~= id then
            hidden[group.id] = true
            alone = alone and state.zone.hidden[group.id] or false
        end
    end
    state.zone.hidden = alone and {} or hidden
end

-- The map of the zones section, over the whole book.
function R.Custom.zones(parent)
    local z = state.zone
    local fr
    -- another map, or the same one again after a change
    local function GoTo(map)
        if not map then return end
        if map ~= z.map then
            -- the filter was for the pins of the other zone
            state.query.zones, z.picked = "", false
        end
        z.map, z.here = map, ns.PlayerLocation() or false
        P.RefreshList()
    end
    fr = ns.ZoneMap.New(parent, {
        onGo = GoTo,
        onOut = function() GoTo(ns.ZoneMap.Out(z.map)) end,
        onPin = function(key)
            z.picked = key -- stands out on the map
            P.Show({ type = "source", id = key }, "list")
        end,
        onGroup = function(id, only)
            if only then
                ShowOnly(id)
            else
                z.hidden[id] = not z.hidden[id] or nil
            end
            GoTo(z.map)
        end,
        -- its filter box, also when a job drew the panel later
        onPanel = function()
            if fr:IsShown() and Showing("zones") then PlaceFilter(fr) end
        end,
    })
    function fr:Update()
        local half = P.EntryShown() ~= nil
        self:Draw({ map = z.map, hidden = z.hidden, text = Query("zones"), picked = z.picked, half = half })
    end
    return fr
end

-- The farming tab: the current session and the goals on the left page, the recent sessions on the right.
function R.Custom.farming(parent)
    local fr = CreateFrame("Frame", nil, parent)
    fr:SetAllPoints(parent)
    fr.facts = ns.Details.Frame(fr, P.CONTENT_W)
    function fr:Update()
        ns.Details.Render(self.facts, ns.Farm.Facts())
        local history = P.ShowPanel("farmHistory", BuildHistory)
        history.table:SetData(ns.Farm.History(), L["No finished sessions yet."])
    end
    return fr
end

P.Register("list", R)

-- ---------------------------------------------------------------- entry points

function Showing(...)
    local cur = P.List()
    if not cur or cur.type ~= "list" then return false end
    if select("#", ...) == 0 then return true end
    for i = 1, select("#", ...) do
        if cur.id == select(i, ...) then return true end
    end
    return false
end

-- Filters the list on screen (its filter box, not the window's search).
function B.SetFilter(text)
    if not Showing() or not IsList(state.tab) then return end
    R.Filter(state.tab, text or "")
    P.RefreshList()
end
B.SetSearch = B.SetFilter

function B._State() return state end

-- Opens a list (items, sources, ah, farming); without one, closes the window or opens it again where it was.
function B.Toggle(tab)
    ns.context = "browser open" .. (tab and (" " .. tab) or "")
    if tab == "farming" and not ns.FarmingOn() then tab = "items" end
    if not tab then return P.Toggle() end
    state.tab = tab
    return P.Show({ type = "list", id = tab })
end

function B.Refresh()
    if Showing() then P.RefreshList() end
end

function B.ShowItem(itemId) return P.Open({ type = "item", id = itemId }) end

-- Keep cached rows in sync with the data they were built from.
ns.On("PRICES_UPDATED", function(itemId)
    if itemId then
        itemRows[itemId], ahRows[itemId] = nil, nil
    else
        itemRows, ahRows = {}, {}
    end
    Outdate("items", "ah", "sources", "zones") -- order (price) and source values change
end)
-- A loot window changes the rates of that source's items only: those rows are rebuilt, the others kept
-- (wiping every row per loot made the next keystroke in the filter box rebuild thousands of them).
ns.On("LOOT", function(key)
    if key == nil then return end
    for id in pairs(ns.Store.SourceItems(key)) do
        itemRows[id] = nil
    end
    Outdate("items")
end)
ns.On("DATA_CHANGED", function(what)
    Outdate("sources", "zones")
    if what == "loot" then return end -- rows: see LOOT
    itemRows, ahRows = {}, {}
    Outdate("items", "ah")
end)
-- Names of dungeon mobs arrive a moment after they were recorded (Store.ResolveNames): lists are not
-- live, so the one on screen is rebuilt once.
local namesPending = false
ns.On("DATA_CHANGED", function(what)
    if what ~= "names" or namesPending or not Showing() then return end
    namesPending = true
    ns.After(1, function()
        namesPending = false
        if Showing() then P.RefreshList() end
    end)
end)
ns.On("SETTINGS_CHANGED", function()
    itemRows, ahRows = {}, {}
    Outdate("items", "ah", "sources", "zones")
end)
-- Names of items the client had not cached arrive one by one: cached rows get the name in place (no
-- rebuild), rows on screen are redrawn in batches.
local function Rename(r, id)
    if not r or not r.unnamed then return false end
    r.label, r.name, r.unnamed = ns.ItemName(id, true), LowerName(id), not Known(id)
    if r.icon == false then r.icon = nil end -- look again once the item is known
    return true
end
local redrawPending = false
local function RedrawNames()
    redrawPending = false
    if Showing("items", "ah") then P.RenderRows() end
end
ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function(itemId)
    if not itemId then return end
    nameCache[itemId] = nil
    local renamed = Rename(itemRows[itemId], itemId)
    renamed = Rename(ahRows[itemId] or nil, itemId) or renamed
    if renamed and not redrawPending and Showing("items", "ah") then
        redrawPending = true
        ns.After(0.5, RedrawNames)
    end
end)

local bagRefreshPending = false
ns.On("BAGS_CHANGED", function()
    Outdate("items") -- the whole item list includes what the bags hold
    if bagRefreshPending or not Showing("items", "ah") or state.view ~= "bags" then return end
    bagRefreshPending = true
    ns.After(1, function()
        bagRefreshPending = false
        if Showing("items", "ah") then P.RefreshList() end
    end)
end)

ns.On("GOALS_CHANGED", function()
    if Showing("farming") then P.Refresh() end
end)

local refreshPending = false
ns.On("PRICES_UPDATED", function()
    if refreshPending or not Showing("ah") then return end
    refreshPending = true
    ns.After(2, function()
        refreshPending = false
        if Showing("ah") then P.RefreshList() end
    end)
end)

return B
