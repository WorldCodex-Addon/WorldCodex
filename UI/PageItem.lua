local _, ns = ...

-- Item page: every source of an item grouped into tabs (Dropped by, Gathered from, Contained in,
-- Quests, Processing), rate bars with confidence, the player's own rate against everyone else's,
-- and the price history.
local L = ns.L
local W, P, C = ns.Widgets, ns.Page, ns.Charts
local Lk = ns.Lookup

local R = { split = true }

-- Page tabs by question (P.Register: Groups)
R.Groups = {
    {
        id = "get",
        label = L["Where to get it"],
        tabs = { "drop", "gather", "contained", "quest", "process", "known", "vendors", "crafting", "taught", "learn" },
    },
    {
        id = "use",
        label = L["What it is for"],
        tabs = { "reagent", "currency", "teaches", "objective", "starts", "item", "de", "mill", "prospect" },
    },
}

-- Second line of a source row, so the numbers on the right have room for whole amounts.
local function LevelAndZone(r)
    local level, zone = P.LevelText(r) or "", P.ZoneText(r)
    return level .. (level ~= "" and zone ~= "" and " · " or "") .. zone
end

R.RowH = { sources = P.ROW2_H }

R.Columns = {
    sources = {
        {
            key = "name",
            title = L["Source"],
            w = 110,
            span = 3,
            text = function(r) return ns.Nav.Label(r) end,
            sub = LevelAndZone,
            sort = function(r) return tostring(r.name):lower() end,
            icon = function(r) return P.SourceIcon(r.key, r.kind) end,
            marks = function(r) return P.SourceMarks(r, r.key) end,
        },
        {
            key = "lmin",
            title = L["Level"],
            w = 54,
            headOnly = true,
            text = P.LevelText,
            sort = function(r) return r.lmin or 0 end,
        },
        { key = "zone", title = L["Zone"], w = 80, headOnly = true, text = P.ZoneText, sort = P.ZoneText },
        P.BarColumn(90),
        { key = "rate", title = "%", w = 60, align = "RIGHT", text = P.RateText },
        { key = "n", title = "n", w = 40, align = "RIGHT", text = function(r) return tostring(r.n) end },
        { key = "avgQty", title = L["Qty"], w = 46, align = "RIGHT", text = P.QtyText },
    },
    -- known sources (Known.lua): no counts; names are read on screen, the creature cache fills in late
    known = {
        {
            key = "name",
            title = L["Source"],
            w = 220,
            text = function(r) return ns.Known.Name(r.key) end,
            sort = function(r) return ns.Known.Name(r.key):lower() end,
            icon = function(r)
                if r.kind == "trash" then return P.KIND_ICON.mob end
                return P.SourceIcon(r.key, r.kind)
            end,
            marks = function(r)
                if r.kind ~= "trash" then return P.SourceMarks(r, r.key) end
            end,
        },
        {
            key = "kind",
            title = L["Kind"],
            w = 110,
            text = function(r) return ns.Known.KindLabel(r.kind) end,
            sort = function(r) return ns.Known.KindLabel(r.kind) end,
        },
        {
            key = "zone",
            title = L["Zone"],
            w = 150,
            text = function(r) return ns.Known.ZoneText(r.key) end,
            sort = function(r) return ns.Known.ZoneText(r.key) end,
        },
    },
}

local function FarmingOn() return not ns.FarmingOn or ns.FarmingOn() end

function R.Header(id, layer)
    local d = ns.ItemDetails(id)
    -- one line each: the overview and the "Prices" tab have the rest
    local sub = {}
    if d.ilvl and d.ilvl > 0 then sub[#sub + 1] = string.format(L["item level %d"], d.ilvl) end
    if d.minLevel and d.minLevel > 1 then sub[#sub + 1] = string.format(L["requires level %d"], d.minLevel) end
    if d.subclass and d.subclass ~= "" then
        sub[#sub + 1] = d.subclass
    elseif d.class and d.class ~= "" then
        sub[#sub + 1] = d.class
    end
    if d.slot then sub[#sub + 1] = d.slot end
    sub[#sub + 1] = "#" .. id
    local info = {}
    local line = {}
    local p = ns.Prices.Get(id)
    if p and p.min then
        line[1] =
            string.format("%s %s (%s%s)", L["Market value"], ns.Coin(p.market), ns.Age(p.age), ns.Report.PriceOrigin(p))
    elseif not ns.SelfFound() then
        line[1] = p and ns.Report.PriceLine(id) or L["no auction data"]
    end
    local vendor = ns.Prices.Vendor(id)
    if vendor and vendor > 0 then line[#line + 1] = L["Vendor"] .. " " .. ns.Coin(vendor) end
    info[1] = table.concat(line, "  ·  ")
    local m = Lk.ItemModel(id, layer)
    if m.total > 0 then
        local best = m.best
        if best then
            info[2] = string.format(
                L["%d sources · surest: %s %s (at least %s)"],
                m.total,
                ns.Nav.Label(best),
                P.RateText(best),
                ns.Pct(best.lo)
            )
        else
            info[2] = string.format(L["%d sources, all with few observations"], m.total)
        end
    elseif m.known then
        info[2] = string.format(L["No drop recorded yet · %d known sources"], #m.known)
    end
    return {
        icon = d.texture,
        link = d.link or ("item:" .. id),
        quality = ns.ItemQuality(id),
        title = ns.ItemName(id, true),
        sub = table.concat(sub, " · "),
        info = table.concat(info, "\n"),
    }
end

-- "Create goal" / "Remove goal" (UI/Goals.lua) for the item on screen
local goalButton
local goalItem = false

function R.Actions(id)
    local list = {
        {
            label = L["Show on map"],
            width = 104,
            fn = function()
                if ns.MapPins and ns.MapPins.ShowItem then ns.MapPins.ShowItem(id, true) end
            end,
        },
    }
    if FarmingOn() and ns.GoalDialog then
        goalItem = id
        goalButton = goalButton or ns.GoalDialog.Button(P.Frame().pageLayer, function() return goalItem end)
        goalButton:Update()
        list[#list + 1] = { widget = goalButton }
    end
    list[#list + 1] = {
        label = L["Link"],
        width = 60,
        fn = function()
            if ChatEdit_InsertLink then ChatEdit_InsertLink(ns.ItemLink(id)) end
        end,
    }
    if ns.AH and ns.AH.SearchNow and not ns.SelfFound() then
        list[#list + 1] = { label = L["Scan AH"], width = 80, fn = function() ns.AH.SearchNow(id) end }
    end
    list[#list + 1] = {
        label = L["Post to chat"],
        width = 100,
        -- about the source picked in the table, else the item's most remarkable one
        fn = function()
            local r = P.SelectedRow()
            local source = r and not r.extra and not r.known and r.itemId == id
            ns.Luck.Post(ns.Luck.ChatText(id, source and r.key or nil))
        end,
    }
    if ns.WEB_BASE and ns.WebLink then
        list[#list + 1] = { label = L["Web link"], width = 80, fn = function() ns.WebLink("item", id) end }
    end
    return list
end

function R.Tabs(id, layer)
    local m = Lk.ItemModel(id, layer)
    local tabs = {}
    for _, s in ipairs(m.order) do
        tabs[#tabs + 1] = {
            id = s,
            label = Lk.SECTION_LABEL[s],
            count = m.counts[s],
            table = "sources",
            rows = m.sections[s],
        }
    end
    -- known sources without a recorded drop (Known.lua): after the real ones, or alone instead of "nobody looted it"
    if m.known then
        tabs[#tabs + 1] =
            { id = "known", label = L["Known sources"], count = #m.known, table = "known", rows = m.known }
    elseif #tabs == 0 then
        tabs[1] = {
            id = "drop",
            label = Lk.SECTION_LABEL.drop,
            count = 0,
            table = "sources",
            rows = {},
            empty = layer == "mine" and L["You have not looted this item yet."]
                or L["Nobody has looted this item yet."],
        }
    end
    if ns.ItemTabs then
        for _, t in ipairs(ns.ItemTabs(id, layer)) do
            tabs[#tabs + 1] = t
        end
    end
    if ns.Prices.Get(id) or #ns.Prices.History(id) > 0 then
        tabs[#tabs + 1] = { id = "prices", label = L["Prices"], custom = "prices" }
    end
    if ns.Report.ItemSetFacts(id) then tabs[#tabs + 1] = { id = "set", label = L["Item set"], custom = "set" } end
    return tabs
end

-- Left page while no row is selected: what the item is worth and good for, then the item itself.
function R.Overview(id)
    local sections = {}
    local function add(section) sections[#sections + 1] = section end
    if ns.SelfFound() then add(ns.Report.WaysSection(id)) end
    -- stats and effects (gear) first, the general facts last
    local own = ns.Report.ItemSections(id)
    if #own > 1 then add(own[1]) end
    add(ns.Report.UsesSection(id))
    for _, section in ipairs(ns.Report.ItemOverview(id)) do
        add(section)
    end
    for _, section in ipairs(ns.PageExtra.UseSections(id)) do
        add(section)
    end
    add(own[#own])
    return { id = id, sections = sections }
end

function R.Select(r)
    if not r then return P.Overview() end
    if r.extra then
        if ns.PageExtra and ns.PageExtra.Select then return ns.PageExtra.Select(r) end
    end
    if r.known then return ns.Details.Show(ns.Report.KnownFacts(r.key)) end
    if r.asItem then
        return P.Analysis(r, {
            title = ns.ItemName(r.itemId, true),
            kind = tostring(r.name),
            openType = "item",
            openId = r.itemId,
            openLabel = L["Open item"],
        })
    end
    P.Analysis(r, {
        title = ns.Nav.Label(r),
        kind = (ns.KIND_LABEL[r.kind] or r.kind) .. (P.ZoneText(r) ~= "" and (" · " .. P.ZoneText(r)) or ""),
        openType = "source",
        openId = r.key,
        openLabel = L["Open source"],
    })
end

function R.Open(r)
    if r.openType then return P.Show({ type = r.openType, id = r.openId }) end
    -- extra rows (vendors, trainers, quests, ...) open only what they name; their itemId is no item
    if r.extra then return false end
    if r.known then return P.Show(ns.Known.Open(r.key)) end
    P.Show({ type = "source", id = r.key })
end

function R.RowTooltip(tt, r)
    if r.extra then return ns.PageExtra.Tooltip(tt, r) end
    if r.asItem then return tt:SetHyperlink("item:" .. r.itemId) end
    if r.known then
        tt:AddLine(ns.Known.Name(r.key), 1, 1, 1)
        tt:AddLine(ns.Known.KindLabel(r.kind), 0.6, 0.6, 0.6)
        tt:AddLine(L["Known source: nobody has recorded a drop from it yet."], 0.8, 0.8, 0.8, true)
        tt:AddLine(L["Double-click to open this source."], 0.5, 0.5, 0.5)
        return
    end
    tt:AddLine(ns.Nav.Label(r), 1, 1, 1)
    tt:AddLine(ns.KIND_LABEL[r.kind] or r.kind, 0.6, 0.6, 0.6)
    if r.kind ~= "quest" then
        tt:AddDoubleLine(
            L["Chance"],
            string.format("%s (95%%: %s - %s)", ns.Pct(r.rate), ns.Pct(r.lo), ns.Pct(r.hi)),
            0.8,
            0.8,
            0.8,
            1,
            1,
            1
        )
    end
    tt:AddDoubleLine(L["Observations"], tostring(r.n), 0.8, 0.8, 0.8, 1, 1, 1)
    if r.mine and r.mine.n > 0 then
        tt:AddDoubleLine(
            L["You"],
            string.format("%d/%d = %s", r.mine.d, r.mine.n, ns.Pct(r.mine.d / r.mine.n)),
            0.31,
            0.59,
            1,
            1,
            1,
            1
        )
    end
    tt:AddLine(L["Double-click to open this source."], 0.5, 0.5, 0.5)
end

R.Custom = {}

-- The "Item set" tab: its bonuses and known pieces.
R.Custom.set = ns.Details.Tab(function(id) return ns.Report.ItemSetFacts(id) or { sections = {} } end)

-- Days are counted in UTC ("!"): in local time they would show as the day before in America.
local function PriceDate(day) return ns.date("!%m-%d", day * 86400) end

-- Grid values are round amounts: whole gold without "00s", and 0 without a coin.
local function PriceLabel(copper)
    if copper == 0 then return "0" end
    if copper >= 10000 and copper % 10000 == 0 then return string.format("%dg", copper / 10000) end
    return ns.ShortCoin(copper)
end

-- Tooltip of one day of the price chart; d = that day's rollup or nil (no scan).
local function PriceTip(tip, day, d)
    tip:AddLine(ns.date("!%Y-%m-%d", day * 86400), 1, 1, 1)
    if not d then
        tip:AddLine(L["No scan on this day"], 0.7, 0.7, 0.7)
        return
    end
    -- the light line colours: the tooltip is dark whatever the page style
    local colors = W.PAGE_COLORS.inset.lines
    local function Row(label, value, c)
        if value then tip:AddDoubleLine(label, ns.Coin(value), c[1] / 255, c[2] / 255, c[3] / 255, 1, 1, 1) end
    end
    Row(L["Median"], d.md or d.mn, colors.main)
    Row(L["Lowest price"], d.mi, colors.low)
    Row(L["Highest price"], d.mx, colors.high)
    if d.q then tip:AddLine(string.format(L["%d listed"], d.q), 0.8, 0.8, 0.8) end
    if (d.c or 1) > 1 then tip:AddLine(string.format(L["%d scans, averaged"], d.c), 0.7, 0.7, 0.7) end
end

-- Price history over the last 60 days: the daily median as a solid line, the lowest and highest price as
-- dashed lines (the highest does not set the scale: one overpriced listing would squash the rest). Days
-- without a scan are left out, so the lines run on to the next day that has one; hovering shows a day.
function R.Custom.prices(parent)
    local fr = CreateFrame("Frame", nil, parent)
    fr:SetAllPoints(parent)
    fr.text = W.Text(fr, "bodyLarge")
    fr.text:SetPoint("TOPLEFT", 4, -4)
    fr.text:SetWidth(P.CONTENT_W)
    fr.text:SetHeight(70)
    fr.text:SetJustifyV("TOP")
    fr.chart = C.Line(fr, P.CONTENT_W, 160)
    fr.chart:SetPoint("TOPLEFT", 4, -100)
    function fr:Update(id)
        local p = ns.Prices.Get(id)
        local lines = {}
        if p then
            lines[#lines + 1] = ns.Report.PriceLine(id)
            if p.min14 then lines[#lines + 1] = L["lowest in 14 days"] .. ": " .. ns.Coin(p.min14) end
            if p.qty then lines[#lines + 1] = string.format(L["%d listed"], p.qty) end
            lines[#lines + 1] = string.format(L["%d days of history"], p.days or 0)
        else
            lines[#lines + 1] = L["no auction data"]
        end
        self.text:SetText(W.Ink(table.concat(lines, "\n")))
        local hist = ns.Prices.History(id)
        local median, low, high, byDay = {}, {}, {}, {}
        for i = math.max(1, #hist - 59), #hist do
            local day, d = hist[i].day, hist[i].d
            byDay[day] = d
            local md = d.md or d.mn
            if md then median[#median + 1] = { x = day, y = md } end
            if d.mi then low[#low + 1] = { x = day, y = d.mi } end
            if d.mx then high[#high + 1] = { x = day, y = d.mx } end
        end
        local colors = W.PAPER.lines
        self.chart:Set({
            { name = L["Median"], points = median, color = colors.main, width = 2.5 },
            { name = L["Lowest price"], points = low, color = colors.low, width = 1.5, dashed = true },
            {
                name = L["Highest price"],
                points = high,
                color = colors.high,
                width = 1.5,
                dashed = true,
                scale = false,
            },
        }, {
            top = ns.Prices.Ceiling(id),
            xLabel = PriceDate,
            yLabel = PriceLabel,
            hover = function(day, tip) PriceTip(tip, day, byDay[day]) end,
        })
    end
    return fr
end

P.Register("item", R)
ns.PageItem = R

return R
