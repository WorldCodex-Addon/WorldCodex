local _, ns = ...

-- The WorldCodex window ("Wowhead in game"), in the look of Blizzard's spellbook: one window
-- (W.JournalWindow) with an open book (W.Book) for the browse lists (UI/Browser.lua) and the item,
-- source and compare pages. The top bar holds the back/forward history, the data status, the layer
-- switch (All / Mine / Community), the search box (finds items and sources everywhere and jumps to their
-- page; the lists have their own filter box, UI/Browser.lua), the page tabs and the tools; the left page
-- the page heading, its actions and the content (a table or a custom frame); the right page the side panel
-- (analysis of the selected row, facts, or a preview text). Section tabs sit under the window.
--
-- Page types register a renderer with P.Register(type, R). Fields (Header and Tabs are required):
--   Prepare(id, layer)  runs first on every refresh
--   Header(id, layer)   -> { icon, npc, link, open, quality, cls, title, sub, info } (link: the picture's
--                          tooltip; open: page a click on it opens; quality / cls: its frame, W.SetIconStyle)
--   Actions(id)         -> { {label, width, fn} | {widget = frame, gap} } (buttons under the header)
--   Tabs(id, layer)     -> { {id, label, count, table = colset, rows, empty, keepOffset} | {id, label, custom}
--                          ; solo = true hides the tab buttons; default = true: the tab shown when
--                          the page opens without one; rows may be a function that builds them
--                          when the tab is first shown (expensive tabs nobody looks at stay unbuilt) }
--   Columns[colset]; RowH[colset] (row height of that table when it is not P.ROW_H, or P.PORTRAIT_ROW_H
--   with a column of creatures: portraits = true)
--   Custom[name](parent) -> frame with :Update(id, layer, tab)
--   Select(row, tab), Click(row, button), Open(row), RowTooltip(tooltip, row), KeyOf(row), EmptyText(id)
--   Query(id) -> the page's own filter text (lists), for P._State
--   live = false: no refresh on data changes; sticky = true: the selected row survives navigation;
--   noLayers = true: no layer switch
--   split = true        facts on the left page, lists on the right; needs Overview(id, layer) -> facts
--   Groups              { {id, label, tabs = {tab ids}} }: page tabs that hold several tabs, which become a
--                       row of buttons on the page ("rel" stands for every "rel:..." tab); tabs in no group
--                       keep a page tab of their own (split pages only)
--   Toolbar(id)         -> actions of the whole list, on the left page; Actions(id) then act on the
--                          selected row and sit under its heading on the right page (UI/Details.lua)
--   Tabs entries with go = entry open that page instead; a custom tab with wide = true covers the book
local P = {}
ns.Page = P

local L = ns.L
local W, C = ns.Widgets, ns.Charts

-- Window and book (about the size of the client's spellbook). The book starts under the top bar; SPLIT
-- is the spine. Text on the pages keeps clear of the book's edges and of the spine.
local WIDTH, HEIGHT = 1180, 720
local BOOK_TOP, BOOK_BOTTOM = 80, 4
local SPLIT = 592
local PAGE_TOP, PAGE_BOTTOM = 112, 40 -- text area of both pages, from the window's top / bottom edge
local LEFT_X, LEFT_R = 56, SPLIT - 36
P.PAGE_TOP, P.LEFT_X, P.LEFT_R = PAGE_TOP, LEFT_X, LEFT_R
local RIGHT_X, RIGHT_R = SPLIT + 36, WIDTH - 52 -- both pages are equally wide
-- left page: heading (picture, title, subtitle), rule, info lines, rows of action buttons, content
local DIVIDER_Y, INFO_Y = PAGE_TOP + 52, PAGE_TOP + 66
local ACTIONS_Y = PAGE_TOP + 104
local ACTION_ROW, CONTENT_GAP = 28, 10
local OVERVIEW_W = 96
-- pages without info lines (lists, split pages): the buttons move up
local COMPACT_Y = PAGE_TOP + 62
local PANEL_W = RIGHT_R - RIGHT_X
P.PANEL_W = PANEL_W
local MAX_HISTORY = 50
-- Room for the content on the left page (a table includes its scroll bar), table rows and row height.
P.CONTENT_W = LEFT_R - LEFT_X
P.ROW_H = 22
-- Room for a wide tab: the whole book.
local BOOK_SIDE = 3
P.WIDE_W, P.WIDE_H = WIDTH - 2 * BOOK_SIDE, HEIGHT - BOOK_TOP - BOOK_BOTTOM
P.ROW2_H = 34 -- rows with a second line
P.PORTRAIT_ROW_H = 28 -- rows of one line with a creature's portrait: room for the elite dragon around it
-- Table rows of height rowH that fit between top and the page's bottom, under a header of P.ROW_H.
local function RowsThatFit(top, rowH) return math.floor((HEIGHT - top - PAGE_BOTTOM - P.ROW_H) / rowH) end
-- table rows on the right page under a heading (e.g. the farming sessions)
P.PANEL_ROWS = math.floor((HEIGHT - PAGE_TOP - 30 - PAGE_BOTTOM) / P.ROW_H) - 1
-- The panels were laid out for 10-12 px fonts; positions are scaled for the larger page fonts.
P.SCALE = 1.3
local function Y(v) return math.floor(v * P.SCALE + 0.5) end
P.Y = Y

P.types = {}
P.layer = "all"
P.LAYER_LABEL = { all = L["All"], mine = L["Mine"], others = L["Community"] }

-- Section tabs under the window: a list (UI/Browser.lua) or a page. The auction house list belongs to
-- Items (its "Prices" view), the differences to My Codex.
P.SECTIONS = {
    { id = "items", label = L["Items"] },
    { id = "sources", label = L["Creatures & sources"] },
    { id = "zones", label = L["Zones"] },
    { id = "farming", label = L["Farming"], farming = true },
    { id = "kpi", label = L["My Codex"], page = { type = "kpi", id = "all" } },
    { id = "search", label = L["Advanced search"], page = { type = "search", id = "all" } },
}

local f
local hist = { list = {}, pos = 0 }
local current
local section = "items"
local tables, customs = {}, {}
local pageWidgets = {}
local tabRows = {}
local tabGroups = false -- the page tabs of a split page: { {id, label, tabs = {tabs}, sub = has buttons} }
local selectedTab
local shownTab -- the tab on screen (its table from R.Tabs)
local panelFrames = {}
-- Set while P.Show opens a page: its tables start at the top (a refresh keeps the scroll position).
local navigating = false

function P.Register(kind, renderer) P.types[kind] = renderer end

local function Cur() return current and P.types[current.type] end

-- ---------------------------------------------------------------- shared formatting

local KIND_ICON = {
    mob = "Interface\\Icons\\INV_Misc_Head_Orc_01",
    herb = "Interface\\Icons\\INV_Misc_Flower_02",
    mine = "Interface\\Icons\\INV_Ore_Copper_01",
    skin = "Interface\\Icons\\INV_Misc_LeatherScrap_03",
    fish = "Interface\\Icons\\INV_Misc_Fish_02",
    pickpocket = "Interface\\Icons\\INV_Misc_Bag_11",
    lockpick = "Interface\\Icons\\INV_Box_01",
    object = "Interface\\Icons\\INV_Box_01",
    container = "Interface\\Icons\\INV_Misc_Bag_10",
    -- a square item icon like the others: the "!" of the gossip window is 16 px and has no background
    quest = "Interface\\Icons\\INV_Misc_Note_01",
    disenchant = "Interface\\Icons\\INV_Enchant_DustStrange",
    salvage = "Interface\\Icons\\INV_Misc_Gear_01",
}
P.KIND_ICON = KIND_ICON

-- Picture of a source for table rows: the NPC's still portrait (display id, kind "display") when known,
-- the icon of the item it is opened or processed from ("de:<id>", ...), else the icon of its kind (raw
-- kind key: "mob", "herb", ...).
function P.SourceIcon(key, kind)
    local input = ns.Lookup.InputItem(key)
    local icon = input and ns.ItemIcon(input)
    if icon then return icon end
    local npc = ns.Lookup.NpcId(key)
    local display = npc and ns.Portraits and ns.Portraits.DisplayId(npc)
    if display then return display, "display" end
    return KIND_ICON[kind] or KIND_ICON.mob
end

-- Frame style of a source's picture (W.SetIconStyle): the quality of the item it is processed from, else
-- the creature's classification ("normal" when unknown; nil for objects, quests, ...).
function P.SourceStyle(key)
    local input = ns.Lookup.InputItem(key)
    if input then return ns.ItemQuality(input), nil end
    return nil, ns.Lookup.CreatureClass(key)
end

-- Marks of a source's icon in a table (Charts.Table col.marks): P.SourceStyle, kept on the row r (rows
-- are drawn again while scrolling).
function P.SourceMarks(r, key)
    if r._cls == nil then
        local quality, cls = P.SourceStyle(key)
        r._quality, r._cls = quality or false, cls or false
    end
    return r._quality or nil, r._cls or nil
end

-- "5", "5-7", "5-7 elite"
function P.LevelText(r)
    if not r.lmin then return "" end
    local s = r.lmin == r.lmax and tostring(r.lmin) or (r.lmin .. "-" .. r.lmax)
    if r.cls then s = s .. " " .. (L[r.cls] or r.cls) end
    return s
end

-- Rate column text: quests show the quantity instead of a chance.
function P.RateText(r)
    if r.kind == "quest" then return r.choice and L["choice"] or L["always"] end
    return ns.Pct(r.rate)
end

function P.QtyText(r)
    if r.avgQty <= 0 then return "" end
    if math.abs(r.avgQty - math.floor(r.avgQty + 0.5)) < 0.05 then return "x" .. math.floor(r.avgQty + 0.5) end
    return string.format("x%.1f", r.avgQty)
end

-- Main zone of a source row (in instances the dungeon), computed once per row object and only for rows on
-- screen. key = the source, r.key when not given (list rows have it in `id`).
function P.ZoneText(r, key)
    if r._zone == nil then
        local z = ns.Lookup.Zones(key or r.key, 1)[1]
        r._zone = z and z.name or ""
    end
    return r._zone
end

-- Navigates to the item or source of a list row.
function P.GotoRow(r)
    if not r then return end
    if r.type == "zone" then
        P.Show({ type = "zone", id = r.id })
    elseif r.type == "item" then
        ns.Nav.Goto(tostring(r.id))
    else
        ns.Nav.GotoSource(r.id)
    end
end

local CONF_LABEL = { none = L["no data"], low = L["unsure"], medium = L["fairly sure"], high = L["sure"] }
P.CONF_LABEL = CONF_LABEL

-- Bar cell for tables: the rate bar plus the personal rate when there is one.
function P.BarColumn(w)
    return {
        key = "lo",
        title = L["Chance"],
        w = w,
        create = function(row, width, height) return C.RateBar(row, width, math.max(6, height - 8)) end,
        render = function(bar, r)
            if r.kind == "quest" then
                bar:Set(nil)
                return
            end
            local m = r.mine
            local mine
            if m and m.n > 0 and r.layer ~= "mine" and m.n < r.n then
                local lo, hi = ns.Stats.Wilson(m.d, m.n)
                mine = { lo = lo, p = m.d / m.n, hi = hi, diff = r.diff }
            end
            bar:Set(r.lo, r.rate, r.hi, r.conf, mine)
        end,
    }
end

-- ---------------------------------------------------------------- analysis panel

local function Set(fs, text) fs:SetText(W.Ink(text or "")) end -- page text

local HEAD_PICTURE = 34
local LABELS_BELOW = 20 -- the charts' axis labels hang below them

-- Detailed view of one (source, item) row: big rate bar, you vs everyone else, chance after N
-- attempts, stack sizes, layer shares and the dry streak. Shared by item and source pages.
local function BuildAnalysis(parent)
    local a = CreateFrame("Frame", nil, parent)
    a:SetAllPoints(parent)
    a.row, a.openType, a.openId, a.shownFor = false, false, false, false
    -- the parts scroll (the left page of a split page has less room), the buttons stay at the bottom
    a.scroll = CreateFrame("ScrollFrame", nil, a, "UIPanelScrollFrameTemplate")
    a.scroll:SetPoint("TOPLEFT", 0, 0)
    a.scroll:SetPoint("BOTTOMRIGHT", -W.SCROLLBAR, 30)
    local body = CreateFrame("Frame", nil, a.scroll)
    a.scroll:SetScrollChild(body)
    a.body = body
    local x, w = 0, PANEL_W - W.SCROLLBAR - 6
    body:SetSize(w, 10)
    local function Text(role, y, h)
        local fs = W.Text(body, role)
        fs:SetPoint("TOPLEFT", x, Y(y))
        fs:SetWidth(w)
        if h then fs:SetHeight(Y(h)) end
        fs:SetJustifyV("TOP")
        return fs
    end
    -- heading: the picture of the item or source the row stands for, name and kind beside it
    a.picture = W.Picture(body, HEAD_PICTURE)
    a.picture:SetPoint("TOPLEFT", W.PICTURE_X, Y(-6))
    local textX = W.PICTURE_X + HEAD_PICTURE + W.PICTURE_GAP
    a.title = Text("heading", -8, 16)
    a.kind = Text("muted", -24, 12)
    for fs, y in pairs({ [a.title] = -8, [a.kind] = -24 }) do
        fs:ClearAllPoints()
        fs:SetPoint("TOPLEFT", textX, Y(y))
        fs:SetWidth(w - textX)
        fs:SetWordWrap(false)
    end
    a.bar = C.RateBar(body, w, Y(16))
    a.bar:SetPoint("TOPLEFT", x, Y(-42))
    -- scale under the rate bar: 0.1 %, 1 %, 10 %, 50 %, 100 % at their places on the rate bar scale
    a.scale = {}
    local labels = ns.Stats.RATE_LABELS
    for i, p in ipairs(labels) do
        local fs = W.Text(body, "muted")
        fs:SetText(string.format("%g%%", p * 100)) -- 0.1%, 1%, 10%, ...
        local px = x + math.floor(ns.Stats.RatePos(p) * w)
        if i == 1 then
            fs:SetPoint("TOPLEFT", body, "TOPLEFT", px, Y(-60))
        elseif i == #labels then
            fs:SetPoint("TOPRIGHT", body, "TOPLEFT", px, Y(-60))
        else
            fs:SetPoint("TOP", body, "TOPLEFT", px, Y(-60))
        end
        a.scale[i] = fs
    end
    -- from here on each part sits under the one before (texts take the lines they need)
    local function Below(role, anchor, gap)
        local fs = W.Text(body, role)
        fs:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -gap)
        fs:SetWidth(w)
        fs:SetJustifyV("TOP")
        fs:SetSpacing(2)
        return fs
    end
    a.rate = Text("body", -74)
    a.rate:SetSpacing(2)
    a.curveLabel = Below("headingSmall", a.rate, Y(12))
    a.curve = C.Columns(body, w, Y(44))
    a.curve:SetPoint("TOPLEFT", a.curveLabel, "BOTTOMLEFT", 0, -4)
    a.curveText = Below("body", a.curve, LABELS_BELOW)
    a.stackLabel = Below("headingSmall", a.curveText, Y(10))
    a.stack = C.Columns(body, w, Y(36))
    a.stack:SetPoint("TOPLEFT", a.stackLabel, "BOTTOMLEFT", 0, -4)
    a.streak = Below("body", a.stack, LABELS_BELOW)
    -- at the bottom, where the numbers come from: share bar, one line per layer with its rate, the verdict
    a.layersLabel = Below("headingSmall", a.streak, Y(12))
    a.layers = C.Stack(body, w, Y(8))
    a.layers:SetPoint("TOPLEFT", a.layersLabel, "BOTTOMLEFT", 0, -5)
    a.layersText = Below("body", a.layers, 6)
    a.open = W.Button(a, L["Open source"], 124, function()
        if a.row then P.Show({ type = a.openType or "source", id = a.openId }) end
    end)
    a.open:SetPoint("BOTTOMLEFT", x, 0)
    a.map = W.Button(a, L["Show on map"], 124, function()
        if a.row and ns.MapPins and ns.MapPins.ShowSource then ns.MapPins.ShowSource(a.row.key, true) end
    end)
    a.map:SetPoint("LEFT", a.open, "RIGHT", 6, 0)
    a.empty = Text("body", -42, 120)
    return a
end

-- Parts without data (stack sizes, dry streak, ...) take no room: each part goes under the last one shown.
-- Then the scrolled height is known.
local function FlowAnalysis(a)
    local last, gap = a.rate, Y(12)
    local height = Y(74) + a.rate:GetStringHeight()
    local function Under(fs)
        fs:ClearAllPoints()
        fs:SetPoint("TOPLEFT", last, "BOTTOMLEFT", 0, -gap)
        height = height + gap + fs:GetStringHeight()
    end
    if a.curve:IsShown() then
        height = height + gap + a.curveLabel:GetStringHeight() + 4 + a.curve:GetHeight()
        height = height + LABELS_BELOW + a.curveText:GetStringHeight()
        last, gap = a.curveText, Y(10)
    end
    if a.stack:IsShown() then
        Under(a.stackLabel)
        height = height + 4 + a.stack:GetHeight()
        last, gap = a.stack, LABELS_BELOW
    end
    if (a.streak:GetText() or "") ~= "" then
        Under(a.streak)
        last, gap = a.streak, Y(12)
    end
    Under(a.layersLabel)
    height = height + 5 + a.layers:GetHeight() + 6 + a.layersText:GetStringHeight()
    a.body:SetHeight(height + 8)
end

local function AnalysisPicture(a)
    if a.openType == "item" then
        C.SetIcon(a.picture.tex, ns.ItemIcon(a.openId) or "Interface\\Icons\\INV_Misc_QuestionMark")
        a.picture:SetStyle(ns.ItemQuality(a.openId), nil)
    else
        C.SetIcon(a.picture.tex, P.SourceIcon(a.row.key, a.row.kind))
        a.picture:SetStyle(P.SourceStyle(a.row.key))
    end
end

local function AttemptsWord(kind) return kind == "mob" and L["kills"] or L["attempts"] end

-- Colour code of a data layer, as in the share bar.
local function LayerHex(layer)
    local c = C.LAYER_COLOR[layer] or C.LAYER_COLOR.community
    return string.format("|cff%02x%02x%02x", c[1], c[2], c[3])
end

local function HidePanelFrames(except)
    for key, fr in pairs(panelFrames) do
        if key ~= except then fr:Hide() end
    end
    f.panelKey = except or false
end

local function EmptyAnalysis(a, text)
    for _, k in ipairs({ "picture", "bar", "curve", "stack", "layers", "open", "map" }) do
        a[k]:Hide()
    end
    a.layersLabel:SetText("")
    a.layersText:SetText("")
    a.streak:SetText("")
    Set(a.empty, text or L["Select a row to see the details."])
end

-- The rate, what it is made of, and how sure it is.
local function AnalysisRate(a, r, item)
    local m = r.mine
    if r.kind == "quest" then
        a.bar:Hide()
        Set(
            a.rate,
            string.format(
                "%s · %s %s (%d %s)",
                r.choice and L["Choice reward"] or L["Always rewarded"],
                L["Avg"],
                P.QtyText(r),
                r.n,
                L["turn-ins"]
            )
        )
    else
        a.bar:Show()
        local mine
        if m.n > 0 and r.layer ~= "mine" and m.n < r.n then
            local lo, hi = ns.Stats.Wilson(m.d, m.n)
            mine = { lo = lo, p = m.d / m.n, hi = hi, diff = r.diff }
        end
        a.bar:Set(r.lo, r.rate, r.hi, r.conf, mine)
        for _, fs in ipairs(a.scale) do
            fs:Show()
        end
        Set(
            a.rate,
            string.format("%s · %s", ns.Pct(r.rate), CONF_LABEL[r.conf] or r.conf)
                .. "\n"
                .. string.format(L["%s, %d of them with %s"], ns.Report.CountWord(r.n, r.kind), r.d, item)
                .. "\n"
                .. string.format(L["probably between %s and %s (95%% sure)"], ns.Pct(r.lo), ns.Pct(r.hi))
        )
    end
end

-- The layers the numbers come from: { { layer =, n =, d = }, ... }; with one side shown (Mine / Community) the
-- player against everyone else.
local function LayerParts(r)
    if r.parts then return r.parts end
    local parts, m, o = {}, r.mine, r.others
    if m.n > 0 then parts[#parts + 1] = { layer = "me", n = m.n, d = m.d } end
    if o.n > 0 then parts[#parts + 1] = { layer = "others", n = o.n, d = o.d } end
    return parts
end

local function LayerLines(r, parts, item)
    local m, o = r.mine, r.others
    local lines = {}
    for _, e in ipairs(ns.Report.PartsLines(parts, r.kind, item)) do
        lines[#lines + 1] = LayerHex(e.layer) .. e.label .. ":|r " .. e.text
    end
    if m.n == 0 and r.kind ~= "quest" and r.layer ~= "others" then
        table.insert(lines, 1, LayerHex("me") .. L["Your data"] .. ":|r " .. L["no own data yet"])
    end
    if m.n > 0 and o.n > 0 and r.kind ~= "quest" then
        if r.diff > 0 then
            lines[#lines + 1] = "|cff46dc5a" .. L["Your rate is clearly higher than everyone else's."] .. "|r"
        elseif r.diff < 0 then
            lines[#lines + 1] = "|cffeb5046" .. L["Your rate is clearly lower than everyone else's."] .. "|r"
        end
    end
    local luck = r.key ~= nil and ns.Luck.For(r.key, r.itemId)
    if luck then
        lines[#lines + 1] = string.format(L["Your luck: %d dropped, %.1f expected."], luck.d, luck.expected)
            .. " "
            .. ns.Luck.Text(luck)
    end
    if r.gated then lines[#lines + 1] = L["Quest item: only counted while its quest was active."] end
    return lines
end

-- Where the numbers come from: who saw how many kills (share bar), how often the item came with them, and how the
-- player's own rate compares with everyone else's.
local function AnalysisLayers(a, r, item)
    local parts = LayerParts(r)
    if #parts > 0 then
        local segs = {}
        for _, part in ipairs(parts) do
            segs[#segs + 1] = { v = part.n, color = C.LAYER_COLOR[part.layer] or C.LAYER_COLOR.community }
        end
        a.layersLabel:SetText(L["Where the numbers come from"])
        a.layers:Set(segs)
        a.layers:Show()
        Set(a.layersText, table.concat(LayerLines(r, parts, item), "\n"))
    else
        a.layersLabel:SetText("")
        a.layers:Hide()
        a.layersText:SetText("")
    end
end

-- Chance after N attempts.
local function AnalysisChance(a, r)
    local p, word = r.rate, AttemptsWord(r.kind)
    if r.kind ~= "quest" and p > 0 and p < 1 then
        local k50, k90, k99 = ns.Stats.AttemptsFor(p, 0.5), ns.Stats.AttemptsFor(p, 0.9), ns.Stats.AttemptsFor(p, 0.99)
        local bars, step = {}, math.max(1, math.ceil(k99 / 24))
        local marks = {}
        for i = 1, 24 do
            local k = i * step
            bars[i] = { v = ns.Stats.CumChance(p, k) }
            if k >= k50 and k - step < k50 then marks[i] = true end
            if k >= k90 and k - step < k90 then marks[i] = true end
        end
        a.curveLabel:SetText(string.format(L["Chance after N %s"], word))
        a.curve:Set(bars, { max = 1, left = "1", right = tostring(24 * step), marks = marks })
        a.curve:Show()
        a.curveText:SetText(string.format("50%%: %d · 90%%: %d · 99%%: %d %s", k50, k90, k99, word))
    else
        a.curve:Hide()
    end
end

-- Stack sizes, personal share overlaid.
local function AnalysisStacks(a, r)
    local m = r.mine
    local qty = ns.Report.Qty(r.key, r.itemId)
    if qty.max and qty.max > 1 then
        local mineTotal = 0
        for _, cnt in pairs(m.h or {}) do
            mineTotal = mineTotal + cnt
        end
        local bars = {}
        for i, e in ipairs(qty.dist) do
            if i > 20 then break end
            bars[i] = { v = e.share, v2 = mineTotal > 0 and (m.h[e.size] or 0) / mineTotal or nil }
        end
        a.stackLabel:SetText(L["Stack sizes"] .. "  " .. ns.Report.QtyRange(qty))
        a.stack:Set(bars, {
            left = tostring(qty.dist[1].size),
            right = tostring(qty.dist[math.min(20, #qty.dist)].size),
        })
        a.stack:Show()
    else
        a.stack:Hide()
    end
end

local function AnalysisStreak(a, r)
    local p, word = r.rate, AttemptsWord(r.kind)
    if r.streak and r.streak > 0 and p > 0 and r.kind ~= "quest" then
        a.streak:SetText(
            string.format(
                L["Dry streak: %d %s (chance of a streak this long: %s)"],
                r.streak,
                word,
                ns.Pct(ns.Stats.PNoDrop(p, r.streak))
            )
        )
    else
        a.streak:SetText("")
    end
end

-- r: row from Lookup.Row; opts = { title =, kind =, openType =, openId = }
function P.Analysis(r, opts)
    local a = f.analysis
    HidePanelFrames()
    f.preview:Hide()
    f.previewText = false
    a:Show()
    opts = opts or {}
    -- another row starts at the top, a refresh of the same one stays where it was
    local key = r and tostring(r.key) .. "\0" .. tostring(r.itemId) or false
    if a.shownFor ~= key then a.scroll:SetVerticalScroll(0) end
    a.shownFor = key
    a.row = r or false
    for _, k in ipairs({ "title", "kind", "rate", "curveLabel", "curveText", "stackLabel" }) do
        a[k]:SetText("")
    end
    for _, fs in ipairs(a.scale) do
        fs:Hide()
    end
    if not r then
        EmptyAnalysis(a, opts.empty)
        return
    end
    a.empty:SetText("")
    a.openType, a.openId = opts.openType or false, opts.openId or false
    AnalysisPicture(a)
    a.picture:Show()
    Set(a.title, opts.title or tostring(r.name))
    Set(a.kind, opts.kind or (ns.KIND_LABEL[r.kind] or r.kind))
    a.open:SetText(opts.openLabel or L["Open source"])
    a.open:Show()
    a.map:Show()
    local item = ns.ItemName(r.itemId)
    AnalysisRate(a, r, item)
    AnalysisLayers(a, r, item)
    AnalysisChance(a, r)
    AnalysisStacks(a, r)
    AnalysisStreak(a, r)
    FlowAnalysis(a)
end

-- The panel as a scrolling text (list previews).
function P.Preview(text)
    if not f then return end
    HidePanelFrames()
    f.analysis:Hide()
    f.analysis.row = false
    f.preview:Show()
    f.preview:SetText(W.Ink(text or ""))
    f.previewText = text or ""
end

-- Side panel content owned by a page type (e.g. the KPI charts): built once by build(panel), shown
-- instead of the analysis and the preview. Returns the frame.
function P.ShowPanel(key, build)
    local fr = panelFrames[key]
    if not fr then
        fr = build(f.panel)
        panelFrames[key] = fr
    end
    f.analysis:Hide()
    f.analysis.row = false
    f.preview:Hide()
    f.previewText = false
    HidePanelFrames(key)
    fr:Show()
    return fr
end

-- ---------------------------------------------------------------- tables and tabs

local function KeyOf(r)
    local renderer = Cur()
    if renderer and renderer.KeyOf then return renderer.KeyOf(r) end
    return tostring(r.key) .. "|" .. tostring(r.itemId)
end

-- Pages whose rows stand for items (r.itemId); elsewhere r.itemId is the page's item or only a row identity.
local ITEM_ROWS = { source = true, object = true, compare = true, kpi = true }

-- The item a table row stands for, or nil (sources, spells, quests, ...).
function P.RowItem(r)
    if r.type then return r.type == "item" and r.id or nil end
    if type(r.product) == "number" then return r.product end
    if r.openType then return r.openType == "item" and r.openId or nil end
    if r.extra or not ITEM_ROWS[current.type] then return nil end
    return type(r.itemId) == "number" and r.itemId or nil
end

-- What a table row stands for as page type and id (W.ChatLink), items before what the row opens.
function P.RowTarget(r)
    if r.type then return r.type, r.id end
    local item = P.RowItem(r)
    if item then return "item", item end
    if r.openType then return r.openType, r.openId end
    if r.extra then return nil end
    return "source", r.key
end

local function RowHeight(owner, colset)
    if owner.RowH and owner.RowH[colset] then return owner.RowH[colset] end
    for _, col in ipairs(owner.Columns[colset]) do
        if col.portraits then return P.PORTRAIT_ROW_H end
    end
    return P.ROW_H
end

-- One table per column set, shared by every page that uses it; callbacks go to the page shown.
local function TableFor(colset)
    local t = tables[colset]
    if t then return t end
    local owner = Cur()
    local rowH = RowHeight(owner, colset)
    t = C.Table(f.content, owner.Columns[colset], {
        rows = RowsThatFit(PAGE_TOP, rowH),
        rowH = rowH,
        headH = P.ROW_H,
        width = P.CONTENT_W,
        keyOf = KeyOf,
        onClick = function(r, button)
            local renderer = Cur()
            if W.LinkInChat(P.RowTarget(r)) then button = "LeftButton" end -- only selects the row besides
            if renderer.Click then
                renderer.Click(r, button)
            elseif button == "RightButton" then
                if renderer.Open then renderer.Open(r) end
            elseif renderer.Select then
                renderer.Select(r, shownTab)
            end
            if button ~= "RightButton" then
                f.overview:SetShown(renderer.split or false)
                W.TryOn(P.RowItem(r)) -- also selects the row
            end
        end,
        onDoubleClick = function(r)
            if W.DressUpClick() and P.RowItem(r) then return end -- two quick Ctrl-clicks
            if W.ChatLinkClick() and W.ChatLink(P.RowTarget(r)) then return end -- or Shift-clicks
            local renderer = Cur()
            if renderer.Open then renderer.Open(r) end
        end,
        onEnter = function(row, r)
            local renderer = Cur()
            if renderer.RowTooltip and GameTooltip then
                GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
                renderer.RowTooltip(GameTooltip, r)
                GameTooltip:Show()
            end
        end,
        onLeave = function()
            if GameTooltip then GameTooltip:Hide() end
        end,
    })
    t:SetPoint("TOPLEFT", 0, 0)
    t.sticky = owner.sticky or false
    t.rowH = rowH
    tables[colset] = t
    return t
end

local function HideContent()
    for _, t in pairs(tables) do
        t:Hide()
    end
    for _, c in pairs(customs) do
        c:Hide()
    end
end

-- Rows of buttons (UI/ButtonRow.lua): "page" under the page heading, "panel" under the heading of the
-- selected row, "tabs" for the tabs of a group.
local buttonRows = {}

local function HideButtons(place)
    if buttonRows[place] then buttonRows[place]:Hide() end
end

-- Shows the actions `list` at `place` of `parent`; area = { x, y, right, single }. Returns the rows used.
local function PlaceButtons(place, parent, list, area)
    buttonRows[place] = buttonRows[place] or W.ButtonRow(parent, ACTION_ROW)
    return buttonRows[place]:Set(list, area)
end

-- Height of n rows of buttons with the gap to what follows them.
local function RowsHeight(n) return n > 0 and n * ACTION_ROW - (ACTION_ROW - 22) + CONTENT_GAP or 0 end

-- The actions on the selected row of a list page, under its heading in the facts (UI/Details.lua): at y of
-- `parent`, `width` wide. Returns the height used; 0 on other pages.
function P.PlaceRowActions(parent, y, width)
    local renderer = Cur()
    if not (renderer and renderer.Toolbar) then return 0 end
    return RowsHeight(PlaceButtons("panel", parent, renderer.Actions(current.id), { x = 0, y = y, right = width }))
end

-- Content and side panel on their pages: the content left, the panel right, or the other way round on a
-- split page. contentTop / panelTop from the window's top.
local function Layout(split, contentTop, panelTop)
    f.contentTop = contentTop
    local function Put(frame, right, top)
        frame:ClearAllPoints()
        frame:SetPoint("TOPLEFT", f, "TOPLEFT", right and RIGHT_X or LEFT_X, -top)
        frame:SetPoint("BOTTOMRIGHT", f, "BOTTOMLEFT", right and RIGHT_R or LEFT_R, PAGE_BOTTOM)
    end
    Put(f.content, split, contentTop)
    Put(f.panel, not split, panelTop)
end

-- A wide tab: its content covers the book, no heading and no side panel; else the page as SetActions laid it out.
local function SetWide(on)
    if on == f.wide then return end
    f.wide = on
    f.heading:SetShown(not on)
    f.panel:SetShown(not on)
    if not on then return Layout(false, f.contentTop, PAGE_TOP) end
    f.content:ClearAllPoints()
    f.content:SetAllPoints(f.book)
end

-- Facts of the page's subject on the left page (split pages), when no row is selected.
function P.Overview()
    local renderer = Cur()
    f.overview:Hide()
    local facts = renderer.Overview(current.id, P.layer)
    facts.intro = f.header and f.header.info
    ns.Details.Show(facts)
end

local function GroupKey(id) return id:match("^(rel):") or id end

-- The page tabs of a split page from its tabs and the renderer's Groups, in the order of the groups.
local function BuildGroups(renderer)
    if not renderer.Groups then return false end
    local groups, groupOf = {}, {}
    for _, g in ipairs(renderer.Groups) do
        local group = { id = g.id, label = g.label, tabs = {}, sub = true }
        for _, id in ipairs(g.tabs) do
            groupOf[id] = group
        end
        groups[#groups + 1] = group
    end
    for _, t in ipairs(tabRows) do
        local group = groupOf[GroupKey(t.id)]
        if not group then
            group = { id = "tab:" .. t.id, label = t.label, tabs = {}, sub = false }
            groups[#groups + 1] = group
        end
        group.tabs[#group.tabs + 1] = t
        if t.count then group.count = (group.count or 0) + t.count end
    end
    local out = {}
    for _, g in ipairs(groups) do
        if #g.tabs > 0 then out[#out + 1] = g end
    end
    return out
end

local function GroupOfTab(id)
    for _, g in ipairs(tabGroups or {}) do
        for _, t in ipairs(g.tabs) do
            if t.id == id then return g end
        end
    end
    return nil
end

local function CountLabel(t) return t.count and string.format("%s (%d)", t.label, t.count) or t.label end

local SelectTab

-- The tabs of the selected group as buttons at the top of the right page; the lists start below them.
local function ShowGroup(id)
    local group = GroupOfTab(id)
    if group then f.tabs:Select(group.id, true) end
    local rows = 0
    if group and group.sub then
        local list = {}
        for i, t in ipairs(group.tabs) do
            list[i] = { label = CountLabel(t), width = 70, on = t.id == id, fn = function() SelectTab(t.id) end }
        end
        rows = PlaceButtons("tabs", f.pageLayer, list, { x = RIGHT_X, y = PAGE_TOP, right = RIGHT_R })
    else
        HideButtons("tabs")
    end
    Layout(true, PAGE_TOP + RowsHeight(rows), f.panelTop)
end

local function ShowTable(tab, renderer)
    if type(tab.rows) == "function" then tab.rows = tab.rows() end
    local t = TableFor(tab.table)
    t:SetVisibleRows(RowsThatFit(f.contentTop, t.rowH))
    t:Show()
    -- Tables are shared by column set: the scroll position is kept only when the same page and tab is
    -- drawn again (live pages refresh after loot and when item data arrives), unless the tab decides.
    local shown = table.concat({ current.type, tostring(current.id), tostring(tab.id), tostring(P.layer) }, "\0")
    local keep = tab.keepOffset
    if keep == nil then keep = not navigating and t.shownFor == shown end
    -- a row selected on another tab with the same columns is not selected here
    if renderer.split and t.shownFor ~= shown then t.selected = false end
    t.shownFor = shown
    t.keepOffset = keep or false
    t:SetData(tab.rows, tab.empty)
    t.keepOffset = false
    -- split pages start with the overview, the others with the first row
    if not t.selected and t.data[1] and not renderer.split then
        t.selected = t.data[1]
        t:Render()
    end
    return t
end

function SelectTab(id)
    selectedTab, shownTab = id, nil
    local renderer = P.types[current.type]
    local tab
    for _, t in ipairs(tabRows) do
        if t.id == id then tab = t end
    end
    if tab and tab.go then return P.Show(tab.go) end
    shownTab = tab
    HideContent()
    SetWide(tab ~= nil and tab.wide == true)
    if renderer.split then ShowGroup(id) end
    if not tab then
        P.Analysis(nil, { empty = renderer.EmptyText and renderer.EmptyText(current.id) })
        return
    end
    if tab.custom then
        local c = customs[tab.custom]
        if not c then
            c = renderer.Custom[tab.custom](f.content)
            customs[tab.custom] = c
        end
        c:Show()
        c:Update(current.id, P.layer, tab)
        f.overview:Hide()
        if renderer.Select then renderer.Select(nil, tab) end
        return
    end
    local t = ShowTable(tab, renderer)
    f.overview:SetShown(renderer.split and t.selected and true or false)
    if renderer.Select then renderer.Select(t.selected or nil, tab) end
end

-- Back from a selected row to the overview (split pages).
function P.ClearSelection()
    for _, t in pairs(tables) do
        if t:IsShown() then
            t.selected = false
            t:Render()
        end
    end
    local renderer = Cur()
    if renderer and renderer.split then renderer.Select(nil, shownTab) end
end

function P.SelectedRow()
    for _, t in pairs(tables) do
        if t:IsShown() then return t.selected end
    end
    return nil
end

-- ---------------------------------------------------------------- refresh

local function SetLayerButtons(show)
    for _, b in ipairs(f.layerButtons) do
        if not show then
            b:Hide()
        else
            b:Show()
            if b.layer == P.layer then
                b:LockHighlight()
            else
                b:UnlockHighlight()
            end
        end
    end
end

local function Footer()
    local c = ns.Store.Community()
    local parts = {}
    if c and (c.generated or 0) > 0 then
        local n = 0
        for _ in pairs(c.contributors or {}) do
            n = n + 1
        end
        parts[#parts + 1] =
            string.format(L["Community data from %s, %d contributors"], ns.date("%Y-%m-%d", c.generated), n)
    else
        parts[#parts + 1] = L["No community data in this version."]
    end
    if not ns.db.settings.useCommunity then parts[#parts + 1] = L["community data switched off"] end
    local done, total = ns.Lookup.WarmProgress()
    if done then parts[#parts + 1] = string.format(L["loading item names %d/%d"], done, total) end
    f.footer:SetText(table.concat(parts, " · "))
end

-- A visible unit token for this npc id (for a real portrait), or nil.
local function UnitFor(npc)
    for _, unit in ipairs({ "npc", "target", "mouseover", "focus" }) do
        local guid = ns.Call(UnitGUID, unit)
        if guid and ns.GuidType(guid) == "Creature" and ns.GuidId(guid) == npc then return unit end
    end
    return nil
end

-- Header picture of an NPC: a still portrait of its 3D model (UI/Portraits.lua resolves the creature's
-- display id), else its portrait when it is around, else its model frozen on the first frame; for
-- everything else the item / kind icon.
local function SetPicture(h)
    f.model:Hide()
    f.icon:Show()
    f.icon.tex:SetAlpha(1)
    f.picture = "icon"
    if h.npc then
        local display = ns.Portraits and ns.Portraits.DisplayId(h.npc)
        if display then
            C.SetIcon(f.icon.tex, display, "display")
            f.picture = "portrait"
            return
        end
        local unit = UnitFor(h.npc)
        if unit and SetPortraitTexture then
            SetPortraitTexture(f.icon.tex, unit)
            f.icon.tex:SetTexCoord(0, 1, 0, 1)
            f.picture = "portrait"
            return
        end
        if f.model.SetCreature and ns.Portraits then
            C.SetIcon(f.icon.tex, h.icon)
            f.model:Show()
            f.picture = "model"
            -- the kind icon stays until the model has loaded
            ns.Portraits.ShowCreature(f.model, h.npc, function(state)
                if f.picture ~= "model" or f.header.npc ~= h.npc then return end
                f.icon.tex:SetAlpha(state == "loaded" and 0 or 1)
                if state ~= "loaded" then return end
                -- a still picture: the first frame of the standing animation
                pcall(f.model.SetPortraitZoom, f.model, 1)
                if f.model.FreezeAnimation then pcall(f.model.FreezeAnimation, f.model, 0, 0, 0) end
            end)
            return
        end
    end
    C.SetIcon(f.icon.tex, h.icon)
end

-- The buttons under the page heading, and where content and panel start below them.
local function SetActions(renderer)
    SetWide(false)
    local compact = renderer.split or renderer.Toolbar
    local get = renderer.Toolbar or renderer.Actions
    local y = compact and COMPACT_Y or ACTIONS_Y
    HideButtons("panel")
    local list = get and get(current.id) or {}
    local area = { x = LEFT_X, y = y, right = LEFT_R, single = renderer.split }
    local rows = PlaceButtons("page", f.pageLayer, list, area)
    local below = y + RowsHeight(rows)
    f.info:SetShown(not compact)
    f.panelTop = renderer.split and below or PAGE_TOP
    if renderer.split then return Layout(true, PAGE_TOP, below) end
    HideButtons("tabs")
    f.overview:Hide()
    Layout(false, below, PAGE_TOP)
end

-- Extra controls owned by a page type (e.g. the filter box of the lists): shown while
-- visible(entry) is true for the page on screen.
function P.AddWidget(frame, visible) pageWidgets[#pageWidgets + 1] = { frame = frame, visible = visible } end

local sectionsShown
local function SetSections()
    local farming, auction = ns.FarmingOn(), not ns.SelfFound()
    local shown = tostring(farming) .. tostring(auction)
    if sectionsShown ~= shown then
        sectionsShown = shown
        local list = {}
        for _, s in ipairs(P.SECTIONS) do
            if (farming or not s.farming) and (auction or not s.auction) then list[#list + 1] = s end
        end
        f.sections:Set(list)
    end
    f.sections:Select(section)
end

local function ShowHeading(renderer)
    local h = renderer.Header(current.id, P.layer)
    f.header = h
    SetPicture(h)
    -- a 3D model (portrait not known yet) is square: it keeps the spellbook frame
    W.SetIconStyle(f.icon, h.quality, f.picture ~= "model" and h.cls or nil)
    f.icon.link, f.icon.open = h.link or false, h.open or false
    Set(f.titleText, h.title or "?")
    Set(f.sub, h.sub)
    Set(f.info, h.info)
    f.titleText:SetWidth(P.CONTENT_W - 64 - (renderer.split and OVERVIEW_W + 8 or 0))
end

-- The page tabs stand on the page their lists are on, the data status beside them.
local function ShowTabs(renderer)
    tabRows = renderer.Tabs(current.id, P.layer)
    tabGroups = BuildGroups(renderer)
    local list = {}
    if not (#tabRows == 1 and tabRows[1].solo) then
        for i, t in ipairs(tabGroups or tabRows) do
            list[i] = { id = t.id, label = CountLabel(t) }
        end
    end
    local tabsX, footerX = LEFT_X, RIGHT_X
    if renderer.split then
        tabsX, footerX = RIGHT_X, LEFT_X + 12
    end
    f.tabAnchor:ClearAllPoints()
    f.tabAnchor:SetPoint("TOPLEFT", f, "TOPLEFT", tabsX + 4, -(BOOK_TOP - 22))
    f.footer:ClearAllPoints()
    f.footer:SetPoint("TOPLEFT", f, "TOPLEFT", footerX, -(BOOK_TOP - 18))
    f.tabs:Set(list)
end

-- The tab shown before while the page still has it, else the page's default, else its first.
local function TabToShow()
    local first = tabGroups and tabGroups[1] and tabGroups[1].tabs[1] or tabRows[1]
    local default = first and first.id
    for _, t in ipairs(tabRows) do
        if t.id == selectedTab then return selectedTab end
        if t.default then default = t.id end
    end
    return default
end

function P.Refresh()
    if not f or not current then return end
    local renderer = P.types[current.type]
    local prev = ns.context
    ns.context = "page " .. current.type .. " " .. tostring(current.id)
    if renderer.Prepare then renderer.Prepare(current.id, P.layer) end
    ShowHeading(renderer)
    SetActions(renderer)
    for _, pw in ipairs(pageWidgets) do
        pw.frame:SetShown(pw.visible(current) and true or false)
    end
    ShowTabs(renderer)
    SetLayerButtons(not renderer.noLayers)
    SetSections()
    f.back:SetEnabled(hist.pos > 1)
    f.forward:SetEnabled(hist.pos < #hist.list)
    Footer()
    f.shownRev = ns.db.meta.rev
    local keep = TabToShow()
    f.tabs:Select(keep, true)
    SelectTab(keep) -- last: a tab can lead to another page
    ns.context = prev
end

local pending
local function Schedule()
    if not f or not f:IsShown() or pending then return end
    local renderer = Cur()
    if renderer and renderer.live == false then return end
    pending = true
    ns.After(2, function()
        pending = false
        local r = Cur()
        if f and f:IsShown() and not (r and r.live == false) then P.Refresh() end
    end)
end
for _, ev in ipairs({ "DATA_CHANGED", "PRICES_UPDATED", "SETTINGS_CHANGED", "GOALS_CHANGED" }) do
    ns.On(ev, Schedule)
end
ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function() Schedule() end)
-- Empty corpses and kills change counts without a DATA_CHANGED event.
ns.Every(5, function()
    local renderer = Cur()
    if f and f:IsShown() and f.shownRev ~= ns.db.meta.rev and not (renderer and renderer.live == false) then
        P.Refresh()
    end
end)

-- ---------------------------------------------------------------- navigation

local function Same(a, b) return a and b and a.type == b.type and a.id == b.id end

local SECTION_OF = {
    item = "items",
    source = "sources",
    object = "sources",
    spell = "sources",
    faction = "sources",
    zone = "zones",
    compare = "kpi",
}
local function SectionOf(entry)
    if entry.type == "list" then return entry.id == "ah" and "items" or entry.id end
    return SECTION_OF[entry.type] or entry.type
end

-- entry = { type = "item" | "source" | "object" | "spell" | "zone" | "faction" | "list" | "compare",
--           id = itemId | sourceKey | "go:<id>" | spellId | map id | faction id | list id, tab = }
-- ("source" pages of "go:" keys open as "object" pages)
function P.Show(entry, noHistory)
    -- objects (chests, herbs, veins, quest objects) have their own page
    if
        entry
        and entry.type == "source"
        and type(entry.id) == "string"
        and entry.id:match("^go:")
        and P.types.object
    then
        entry = { type = "object", id = entry.id, tab = entry.tab }
    end
    if not entry or entry.id == nil or not P.types[entry.type] then return false end
    if not ns.db then return false end
    P.Create()
    if not noHistory then
        for i = #hist.list, hist.pos + 1, -1 do
            hist.list[i] = nil
        end
        if not Same(hist.list[hist.pos], entry) then
            hist.list[#hist.list + 1] = { type = entry.type, id = entry.id }
            if #hist.list > MAX_HISTORY then table.remove(hist.list, 1) end
        end
        hist.pos = #hist.list
    end
    if not Same(current, entry) then selectedTab = entry.tab end
    if entry.tab then selectedTab = entry.tab end
    section = SectionOf(entry)
    current = { type = entry.type, id = entry.id }
    for _, t in pairs(tables) do
        if not t.sticky then t.selected = false end
    end
    f.resultsFrame:Hide()
    f:Show()
    navigating = true
    P.Refresh()
    navigating = false
    return true
end

function P.Back()
    if hist.pos <= 1 then return end
    hist.pos = hist.pos - 1
    P.Show(hist.list[hist.pos], true)
end

function P.Forward()
    if hist.pos >= #hist.list then return end
    hist.pos = hist.pos + 1
    P.Show(hist.list[hist.pos], true)
end

function P.SetLayer(layer)
    P.layer = layer
    if f and f:IsShown() then P.Refresh() end
end

function P.Hide()
    if f then f:Hide() end
end

function P.IsShown() return f and f:IsShown() or false end

-- The page on screen ({ type =, id = }) or nil.
function P.Current() return P.IsShown() and current or nil end

-- Closes the window, or opens it again on the last page (else on `home`).
function P.Toggle(home)
    if f and f:IsShown() then
        f:Hide()
        return false
    end
    if current then
        f:Show()
        P.Refresh()
        return true
    end
    return P.Show(home)
end

-- Item under the mouse (any tooltip showing an item), else a chest / herb / vein under the mouse
-- (by the name in its tooltip), else the NPC under the mouse or targeted.
function P.OpenHovered()
    local id
    if GameTooltip and GameTooltip:IsShown() then
        if TooltipUtil and TooltipUtil.GetDisplayedItem then
            local ok, _, link = pcall(TooltipUtil.GetDisplayedItem, GameTooltip)
            if ok then id = ns.ItemIdFromLink(link) end
        end
        if not id and GameTooltip.GetItem then
            local _, link = GameTooltip:GetItem()
            id = ns.ItemIdFromLink(link)
        end
    end
    if id then return P.Show({ type = "item", id = id }) end
    local object = ns.HoveredObjectName()
    local objects = object and ns.Lookup.ObjectsByName(object) or {}
    if objects[1] then return P.Show({ type = "source", id = objects[1] }) end
    for _, unit in ipairs({ "mouseover", "target" }) do
        local guid = ns.Call(UnitGUID, unit)
        local gt = ns.GuidType(guid)
        if gt == "Creature" or gt == "Vehicle" then
            local key = ns.GuidId(guid)
            if key then return P.Show({ type = "source", id = key }) end
        end
    end
    ns.Print(L["Hover over an item or NPC first."])
    return false
end

-- ---------------------------------------------------------------- search

local function RunSearch()
    local q = f.search:GetText() or ""
    local res = ns.Lookup.Search(q, #f.results)
    for i, b in ipairs(f.results) do
        local e = res[i]
        b.entry = e
        if e then
            local label
            if e.type == "item" then
                label = ns.ItemName(e.id, true)
            elseif e.type == "spell" then
                label = tostring(e.name)
                if e.rank then label = label .. " (" .. e.rank .. ")" end
                if e.level then label = label .. " · " .. L["Level"] .. " " .. e.level end
                label = label .. " |cff888888(" .. (e.recipe and L["Recipe"] or L["Spell"]) .. ")|r"
            elseif e.type == "zone" or e.type == "faction" then
                label = tostring(e.name) .. " |cff888888(" .. (e.type == "zone" and L["Zone"] or L["Faction"]) .. ")|r"
            else
                label = tostring(e.name) .. " |cff888888(" .. (ns.KIND_LABEL[e.kind] or tostring(e.kind)) .. ")|r"
            end
            b.text:SetText(label)
            b:Show()
        else
            b:Hide()
        end
    end
    if res[1] then
        f.resultsFrame:Show()
    else
        f.resultsFrame:Hide()
    end
    return res
end

local function Pick(e)
    if not e then return end
    f.resultsFrame:Hide()
    f.search:SetText("")
    f.search:ClearFocus()
    if e.type == "item" or e.type == "spell" or e.type == "zone" or e.type == "faction" then
        P.Show({ type = e.type, id = e.id })
    else
        P.Show({ type = "source", id = e.key })
    end
end

function P.Search(text)
    P.Create()
    f.search:SetText(text or "")
    return RunSearch()
end

-- ---------------------------------------------------------------- construction

-- Top bar, first row: history and search (right of the portrait), layer switch and menu at the right end;
-- the data status is in the second row
local function CreateHistory()
    f.back = W.Button(f, "<", 26, P.Back)
    f.back:SetPoint("TOPLEFT", 64, -28)
    f.forward = W.Button(f, ">", 26, P.Forward)
    f.forward:SetPoint("LEFT", f.back, "RIGHT", 2, 0)
    f.footer = W.Text(f, "frameMuted")
    f.footer:SetWidth(P.CONTENT_W)
    f.footer:SetWordWrap(false)
end

-- The open book under the top bar; everything on its pages lives on f.pageLayer (above the book)
local function CreateBook()
    f.book = W.Book(f)
    f.book:SetPoint("TOPLEFT", f, "TOPLEFT", BOOK_SIDE, -BOOK_TOP)
    f.book:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -BOOK_SIDE, BOOK_BOTTOM)
    f.book:SetSplit(SPLIT - BOOK_SIDE)
    f.pageLayer = CreateFrame("Frame", nil, f.book)
    f.pageLayer:SetAllPoints(f)
end

-- Left page: the page heading (picture, title, subtitle), a rule and the info line
local function CreateHeading()
    local pl = CreateFrame("Frame", nil, f.pageLayer) -- one frame: wide tabs hide the heading
    pl:SetAllPoints(f.pageLayer)
    f.heading = pl
    f.icon = W.Icon(pl, 40)
    f.icon:SetPoint("TOPLEFT", f, "TOPLEFT", LEFT_X + 8, -PAGE_TOP)
    W.IconFrame(f.icon)
    f.icon:SetScript("OnEnter", function(self)
        local linkable = current and W.ChatLink(current.type, current.id)
        if not GameTooltip or not (self.link or linkable) then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if self.link then GameTooltip:SetHyperlink(self.link) end
        if linkable then GameTooltip:AddLine(L["Shift-click: link in chat"], 0.5, 0.5, 0.5) end
        GameTooltip:Show()
    end)
    f.icon:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
    f.icon:SetScript("OnClick", function(self)
        if current and W.LinkInChat(current.type, current.id) then return end
        if current and current.type == "item" then
            W.TryOn(current.id)
        elseif self.open then
            P.Show(self.open)
        end
    end)
    f.icon.link, f.icon.open = false, false
    f.model = CreateFrame("PlayerModel", nil, pl)
    f.model:SetSize(40, 40)
    f.model:SetPoint("TOPLEFT", f.icon, "TOPLEFT", 0, 0)
    f.model:Hide()
    f.picture = "icon"
    f.header = false
    f.titleText = W.Text(pl, "pageTitle")
    f.titleText:SetPoint("TOPLEFT", f.icon, "TOPRIGHT", 16, -1)
    f.titleText:SetWidth(P.CONTENT_W - 64)
    f.titleText:SetWordWrap(false)
    f.sub = W.Text(pl, "muted")
    f.sub:SetPoint("TOPLEFT", f.titleText, "BOTTOMLEFT", 0, -5)
    f.sub:SetWidth(P.CONTENT_W - 64)
    f.sub:SetWordWrap(false)
    f.divider = W.Divider(pl, LEFT_X - 24, LEFT_R + 4, -DIVIDER_Y)
    f.info = W.Text(pl, "body")
    f.info:SetPoint("TOPLEFT", f, "TOPLEFT", LEFT_X, -INFO_Y)
    f.info:SetWidth(P.CONTENT_W)
    f.info:SetHeight(ACTIONS_Y - INFO_Y - 6)
    f.info:SetSpacing(2)
    f.info:SetJustifyV("TOP")
end

-- Search: the same on every page and list; finds items and sources and jumps to their page through
-- a result dropdown
local function CreateSearch()
    f.search = W.SearchBox(f, 340, RunSearch, L["Search items and sources"])
    f.search:SetPoint("LEFT", f.forward, "RIGHT", 16, 0)
    if not f.search.blizzard then
        f.searchHint = W.Text(f, "frameMuted")
        f.searchHint:SetPoint("LEFT", f.search, "RIGHT", 8, 0)
        f.searchHint:SetText(L["Search"])
    end
    f.resultsFrame = CreateFrame("Frame", nil, f, W.BACKDROP_TEMPLATE)
    W.ApplyBackdrop(f.resultsFrame, 0.97)
    f.resultsFrame:SetPoint("TOPLEFT", f.search, "BOTTOMLEFT", -4, -2)
    f.resultsFrame:SetSize(344, 10 * 18 + 12)
    f.resultsFrame:SetFrameLevel((f:GetFrameLevel() or 1) + 30)
    f.resultsFrame:Hide()
    f.results = {}
    for i = 1, 10 do
        local b = CreateFrame("Button", nil, f.resultsFrame)
        b:SetSize(332, 18)
        b:SetPoint("TOPLEFT", 6, -6 - (i - 1) * 18)
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        W.Color(hl, 1, 1, 1, 0.1)
        b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        b.text:SetPoint("LEFT", 2, 0)
        b.text:SetWidth(328)
        b.text:SetJustifyH("LEFT")
        b:SetScript("OnClick", function(self)
            local e = self.entry
            if e and W.LinkInChat(e.type, e.id or e.key) then return end
            Pick(e)
        end)
        f.results[i] = b
    end
    local token = 0
    W.OnEdit(f.search, "OnTextChanged", function(_, user)
        if not user then return end
        token = token + 1
        local mine = token
        ns.After(0.5, function() -- once typing pauses
            if mine == token then RunSearch() end
        end)
    end)
    f.search:SetScript("OnEnterPressed", function(self)
        token = token + 1
        self:ClearFocus()
        Pick(RunSearch()[1])
    end)
    W.OnEdit(f.search, "OnEditFocusGained", function() ns.Lookup.WarmNames() end)
end

-- Layer switch left of the menu button
local function CreateLayerSwitch()
    f.layerButtons = {}
    local prevLayer
    for i = #ns.Lookup.LAYERS, 1, -1 do
        local layer = ns.Lookup.LAYERS[i]
        local b = W.Button(f, P.LAYER_LABEL[layer], 84, function() P.SetLayer(layer) end)
        b:SetHeight(20)
        b.layer = layer
        if prevLayer then
            b:SetPoint("RIGHT", prevLayer, "LEFT", -2, 0)
        else
            b:SetPoint("RIGHT", f.menu, "LEFT", -16, 0)
        end
        prevLayer = b
        f.layerButtons[#f.layerButtons + 1] = b
    end
end

local function MenuEntries()
    return {
        { label = L["Export"], fn = function() ns.UI.ShowExport("string") end },
        { label = L["Import"], fn = function() ns.UI.ShowImport() end },
        { label = L["Refresh"], fn = P.Refresh },
        {
            label = L["Options"],
            fn = function()
                if ns.Options then ns.Options.Open() end
            end,
        },
    }
end

local function CreateMenu()
    f.menu = W.Button(f, L["Menu"], 84, function(self) W.Menu(self, MenuEntries(), true) end)
    f.menu:SetHeight(20)
    f.menu:SetPoint("TOPRIGHT", f, "TOPRIGHT", -34, -29)
end

-- Top bar, second row: page tabs standing on the book
local function CreateTabs()
    f.tabAnchor = CreateFrame("Frame", nil, f)
    f.tabAnchor:SetSize(10, 22)
    f.tabs = W.Tabs(f, function(id)
        local group = false
        for _, g in ipairs(tabGroups or {}) do
            if g.id == id then group = g end
        end
        SelectTab(group and group.tabs[1].id or id)
    end)
    f.tabs.anchor = f.tabAnchor
end

-- Content and side panel; Layout puts them on their pages
local function CreateContent()
    local pl = f.pageLayer
    f.content = CreateFrame("Frame", nil, pl)
    f.panel = CreateFrame("Frame", nil, pl)
    f.panelTop = PAGE_TOP
    f.analysis = BuildAnalysis(f.panel)
    f.preview = W.ScrollText(f.panel, true, W.Font("bodyLarge"))
    f.preview:SetPoint("TOPLEFT", 0, 0)
    f.preview:SetPoint("BOTTOMRIGHT", -26, 0)
    f.preview:Hide()
    -- leads back from a selected row to the overview (split pages)
    f.overview = W.Button(pl, L["Overview"], OVERVIEW_W, P.ClearSelection)
    f.overview:SetHeight(22)
    f.overview:SetPoint("TOPRIGHT", f, "TOPLEFT", LEFT_R, -(PAGE_TOP + 2))
    f.overview:Hide()
    Layout(false, ACTIONS_Y, PAGE_TOP)
end

function P.Create()
    if f then return f end
    f = W.JournalWindow("WorldCodexFrame", "WorldCodex", WIDTH, HEIGHT, "Interface\\Icons\\INV_Misc_Book_09")
    f.shownRev = -1
    f.previewText = false
    f.panelKey = false
    f.wide = false

    CreateHistory()
    CreateBook()
    CreateHeading()
    CreateSearch()
    CreateMenu()
    CreateLayerSwitch()
    CreateTabs()
    CreateContent()

    -- section tabs under the window
    f.sections = W.BottomTabs(f, function(id)
        for _, s in ipairs(P.SECTIONS) do
            if s.id == id then return P.Show(s.page or { type = "list", id = id }) end
        end
    end)

    f:SetScript("OnHide", function()
        if f.resultsFrame then f.resultsFrame:Hide() end
    end)
    return f
end

function P.Frame() return P.Create() end

-- Redraws the table rows on screen (e.g. after item names arrived) without rebuilding the page.
function P.RenderRows()
    if not f or not f:IsShown() then return end
    for _, t in pairs(tables) do
        if t:IsShown() then t:Render() end
    end
    Footer()
end

-- New NPC portraits (UI/Portraits.lua): redraw the rows and the heading picture.
ns.On("PORTRAITS", function()
    if not f or not f:IsShown() then return end
    P.RenderRows()
    if f.analysis.row then AnalysisPicture(f.analysis) end
    if f.header and f.header.npc and f.picture ~= "portrait" then SetPicture(f.header) end
end)

-- For tests and debugging: what the page currently shows.
function P._State()
    if not f or not current then return {} end
    local tabIds = {}
    for i, t in ipairs(tabRows) do
        tabIds[i] = t.id
    end
    local shown
    for _, t in pairs(tables) do
        if t:IsShown() then shown = t end
    end
    return {
        type = current.type,
        id = current.id,
        layer = P.layer,
        tab = selectedTab,
        tabs = tabIds,
        groups = tabGroups,
        wide = f.wide,
        buttons = buttonRows,
        rows = shown and shown.data or {},
        table = shown,
        scroll = shown and shown.offset,
        pos = hist.pos,
        history = #hist.list,
        title = f.titleText:GetText(),
        sub = f.sub:GetText(),
        info = f.info:GetText(),
        shown = f:IsShown(),
        analysis = f.analysis.row,
        preview = f.previewText,
        picture = f.picture,
        section = section,
        search = f.search:GetText(),
        filter = Cur() and Cur().Query and Cur().Query(current.id) or nil,
        chrome = f.chrome,
        panel = f.panelKey,
        details = f.panelKey == "details" and P.details or nil,
    }
end

-- Key binding labels (Bindings.xml).
BINDING_HEADER_WORLDCODEX = "WorldCodex"
BINDING_NAME_WORLDCODEX_HOVER = L["Open the WorldCodex page of the item or NPC under the mouse"]

return P
