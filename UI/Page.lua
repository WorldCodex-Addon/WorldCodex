local _, ns = ...

-- The WorldCodex window, in the look of Blizzard's spellbook: one window (W.JournalWindow) with an open book (W.Book).
-- Its two pages are independent. The left page is the index: a list (UI/Browser.lua) or the results of the advanced
-- search. The right page is the entry: everything about one item, source, object, zone, spell or faction. A click on
-- a row of the list opens its entry, a link in an entry opens another one; the list stays where it is and marks the
-- entry, or outlines the one the path started with. A few pages use the whole book instead (My Codex,
-- farming, compare): their content is on the left page and their side panel on the right one.
-- Top bar: search box above the list; history, path, layer switch and menu above the entry; below them the page tabs
-- of both pages. Section tabs sit under the window.
--
-- Page types register a renderer with P.Register(type, R). Fields (Header and Tabs are required):
--   entry = true        a page about one thing, on the right page; needs Overview(id, layer) -> facts, its first tab
--   index = fn(id)      -> true for a list whose rows open entries on the right page
--   (neither: the page uses the whole book)
--   Prepare(id, layer, tab)  runs first on every refresh
--   Header(id, layer)   -> { icon, npc, link, open, quality, cls, title, sub, info } (link: the picture's
--                          tooltip; open: page a click on it opens; quality / cls: its frame, W.SetIconStyle)
--   Actions(id)         -> { {label, width, fn, on} | {widget = frame, gap} } (buttons under the heading)
--   Tabs(id, layer)     -> { {id, label, count, table = colset, rows, empty, keepOffset} | {id, label, custom}
--                          ; solo = true hides the tab buttons; default = true: the tab shown when
--                          the page opens without one; rows may be a function that builds them
--                          when the tab is first shown (expensive tabs nobody looks at stay unbuilt) }
--   Columns[colset] (Charts.Table; rows are P.ROW2_H high with a second line, P.PORTRAIT_ROW_H with a column of
--   creatures: portraits = true, else P.ROW_H)
--   Custom[name](parent) -> frame with :Update(id, layer, tab); on lists also :Mark(entry on the right page | false)
--   Open(row), RowTooltip(tooltip, row), KeyOf(row), EmptyText(id)
--   Select(row, tab)    not on entries: fills the side panel. Lists get no row (theirs are entries): they show what
--                       the right page says while no entry is open
--   Query(id) -> the page's own filter text (lists), for P._State
--   live = false: no refresh on data changes; sticky = true: the selected row survives navigation;
--   noLayers = true: no layer switch; auto = true: a list that opens its first row
--   closeLabel          lists without auto: the button that closes the entry over their right page ("Filters")
--   Groups              { {id, label, tabs = {tab ids}} }: page tabs that hold several tabs, which become a
--                       row of buttons on the page ("rel" stands for every "rel:..." tab); tabs in no group
--                       keep a page tab of their own (entries only)
--   Tabs entries with go = entry open that page instead; a custom tab with wide = true covers the book (its left
--   half while an entry is open)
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
-- a page: heading (picture, title, subtitle), rule, info lines, row of action buttons, content
local DIVIDER_Y, INFO_Y = PAGE_TOP + 52, PAGE_TOP + 66
local ACTIONS_Y = PAGE_TOP + 104
local ACTION_ROW, CONTENT_GAP = 28, 10
-- lists and entries have no info lines: the buttons move up
local COMPACT_Y = PAGE_TOP + 62
P.PANEL_W = RIGHT_R - RIGHT_X
-- Room for the content of a page (a table includes its scroll bar), table rows and row height.
P.CONTENT_W = LEFT_R - LEFT_X
P.ROW_H = 22
-- Room for a wide tab: the whole book, or its left page.
local BOOK_SIDE = 3
P.WIDE_W, P.WIDE_H = WIDTH - 2 * BOOK_SIDE, HEIGHT - BOOK_TOP - BOOK_BOTTOM
P.HALF_W = SPLIT - BOOK_SIDE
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

local MAX_HISTORY, MAX_TRAIL, MAX_RECENT = 50, 6, 30
local MAX_FOUND = 200 -- results of the search box
local SEARCH_DELAY = 0.5 -- seconds without a keystroke before it searches
-- A second click this soon after one that opened an entry belongs to a double-click: it must not hit what the
-- first one put under the mouse.
local DOUBLE_CLICK = 0.35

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
    { id = "wishlist", label = L["Wishlist"], page = { type = "wishlist", id = "all" } },
    { id = "kpi", label = L["My Codex"], page = { type = "kpi", id = "all" } },
    { id = "search", label = L["Advanced search"], page = { type = "search", id = "all" } },
}

local f
local hist = { list = {}, pos = 0 } -- places: see Place()
local pageWidgets = {}
local panelFrames = {}
local trail = {} -- the entries that led to the one shown, oldest first
local focus -- the side opened last (P._State, P.Current)
local clicked = 0 -- when a click opened an entry

-- One side of the window. page = { type =, id = } or false; tab = the tab asked for, group = its page tab; shown = the
-- tab on screen (from R.Tabs); tables and customs are its own, so both sides can use the same columns.
local function NewSide(x, right)
    return {
        x = x,
        right = right,
        page = false,
        tab = false,
        group = false,
        shown = false,
        rows = {}, -- the page's tabs
        groups = false, -- their page tabs: { {id, label, tabs = {tabs}, sub = has buttons} }
        tables = {},
        customs = {},
        unfolded = false, -- key of the row whose statistics are open
        restore = false, -- scroll position to go back to
        opening = false, -- P.Show opens it: its table starts at the top (a refresh keeps the scroll position)
        header = false,
        picture = "icon",
        contentTop = PAGE_TOP,
        wide = false,
        drawn = false,
        auto = false, -- the entry is the first of its list, nobody asked for it
    }
end
local left, right = NewSide(LEFT_X, LEFT_R), NewSide(RIGHT_X, RIGHT_R)

P.Sides = { left = left, right = right }

function P.Register(kind, renderer) P.types[kind] = renderer end

local function Renderer(side) return side.page and P.types[side.page.type] end

local function IsIndex(page)
    local r = page and P.types[page.type]
    return r and r.index and r.index(page.id) or false
end

-- Objects (chests, herbs, veins, quest objects) are sources with a page type of their own.
local function Kind(page) return page.type == "object" and "source" or page.type end
local function Same(a, b) return a and b and Kind(a) == Kind(b) and a.id == b.id end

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
-- Second line of a table row: what is known of a and b.
function P.Joined(a, b) return a .. (a ~= "" and b ~= "" and " · " or "") .. b end

-- "Cloth" of item `id`, looked up only for rows on screen and kept in the row; "" when unknown.
function P.ItemType(r, id)
    if r.subclass == nil then
        local fact = ns.Store.ItemFact
        r.subclass = ns.Search.SubclassName(fact(id, "cl"), fact(id, "sc")) or false
    end
    return r.subclass or ""
end

function P.RateText(r)
    if r.kind == "quest" then return r.choice and L["choice"] or L["always"] end
    return ns.Pct(r.rate)
end

-- Rate column; below the rate the estimated chance while hardly anything is recorded (Known.lua).
function P.RateColumn(w)
    return {
        key = "rate",
        title = "%",
        w = w,
        align = "RIGHT",
        text = P.RateText,
        sub = function(r) return ns.Known.EstimateText(r) end,
        subRare = true,
    }
end

-- Estimated chance of known sources and known drops, which have no counts.
function P.EstimateColumn(w)
    return {
        key = "chance",
        title = L["Est. chance"],
        w = w,
        align = "RIGHT",
        text = function(r) return r.chance and ns.Known.ChanceText(r.chance) or "-" end,
        sort = function(r) return r.chance or 0 end,
    }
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
                local lo, hi = ns.Stats.Range(m.d, m.n)
                mine = { lo = lo, p = m.d / m.n, hi = hi, diff = r.diff }
            end
            local lo, hi = ns.Stats.Range(r.d, r.n)
            bar:Set(lo, r.rate, hi, r.conf, mine)
        end,
    }
end

-- ---------------------------------------------------------------- side panel

local function Set(fs, text) fs:SetText(W.Ink(text or "")) end -- page text

local HEAD_PICTURE = 34

-- The side panel's view of one (source, item) row (compare page): heading, statistics (UI/RateBlock.lua), buttons.
local function BuildAnalysis(parent)
    local a = CreateFrame("Frame", nil, parent)
    a:SetAllPoints(parent)
    a.row, a.itemId = false, false
    a.scroll = CreateFrame("ScrollFrame", nil, a, "UIPanelScrollFrameTemplate")
    a.scroll:SetPoint("TOPLEFT", 0, 0)
    a.scroll:SetPoint("BOTTOMRIGHT", -W.SCROLLBAR, 30)
    a.body = CreateFrame("Frame", nil, a.scroll)
    a.scroll:SetScrollChild(a.body)
    local w = P.PANEL_W - W.SCROLLBAR - 6
    a.body:SetSize(w, 10)
    a.picture = W.Picture(a.body, HEAD_PICTURE)
    a.picture:SetPoint("TOPLEFT", W.PICTURE_X, Y(-6))
    local textX = W.PICTURE_X + HEAD_PICTURE + W.PICTURE_GAP
    for name, spec in pairs({ title = { "heading", -8 }, kind = { "muted", -24 } }) do
        local fs = W.Text(a.body, spec[1])
        fs:SetPoint("TOPLEFT", textX, Y(spec[2]))
        fs:SetWidth(w - textX)
        fs:SetWordWrap(false)
        a[name] = fs
    end
    a.block = ns.RateBlock(a.body, w)
    a.block:SetPoint("TOPLEFT", 0, Y(-44))
    a.open = W.Button(a, L["Open item"], 124, function() P.Show({ type = "item", id = a.itemId }) end)
    a.open:SetPoint("BOTTOMLEFT", 0, 0)
    a.map = W.Button(a, L["Show on map"], 124, function() ns.MapPins.ShowSource(a.row.key, true) end)
    a.map:SetPoint("LEFT", a.open, "RIGHT", 6, 0)
    return a
end

-- The panel shows one thing: the frame `key` of panelFrames, "analysis" or "preview".
local function ShowInPanel(key)
    for k, fr in pairs(panelFrames) do
        if k ~= key then fr:Hide() end
    end
    f.analysis:SetShown(key == "analysis")
    f.preview:SetShown(key == "preview")
    if key ~= "analysis" then f.analysis.row = false end
    f.previewText = false
    f.panelKey = panelFrames[key] and key or false
end

-- r: row from Lookup.Row, shown under its item.
function P.Analysis(r)
    local a = f.analysis
    -- another row starts at the top, a refresh of the same one stays where it was
    local again = a.row and a.row.key == r.key and a.row.itemId == r.itemId
    ShowInPanel("analysis")
    if not again then a.scroll:SetVerticalScroll(0) end
    a.row, a.itemId = r, r.itemId
    C.SetIcon(a.picture.tex, ns.ItemIcon(r.itemId) or "Interface\\Icons\\INV_Misc_QuestionMark")
    a.picture:SetStyle(ns.ItemQuality(r.itemId), nil)
    Set(a.title, ns.ItemName(r.itemId, true))
    Set(a.kind, tostring(r.name))
    a.body:SetHeight(Y(44) + a.block:Fill(r) + 8)
end

-- The panel as a text (what to do, while nothing is selected).
function P.Preview(text)
    if not f then return end
    ShowInPanel("preview")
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
    ShowInPanel(key)
    fr:Show()
    return fr
end

-- ---------------------------------------------------------------- rows

-- Pages whose rows stand for items (r.itemId); elsewhere r.itemId is the page's item or only a row identity.
local ITEM_ROWS = { source = true, object = true, compare = true, kpi = true }

-- The item a table row stands for, or nil (sources, spells, quests, ...). page = the page the row is on (default: the
-- one opened last).
function P.RowItem(r, page)
    if r.type then return r.type == "item" and r.id or nil end
    if type(r.product) == "number" then return r.product end
    if r.openType then return r.openType == "item" and r.openId or nil end
    page = page or focus.page
    if r.extra or not ITEM_ROWS[page.type] then return nil end
    return type(r.itemId) == "number" and r.itemId or nil
end

-- What a table row stands for as page type and id (W.ChatLink), items before what the row opens.
function P.RowTarget(r, page)
    if r.type then return r.type, r.id end
    local item = P.RowItem(r, page)
    if item then return "item", item end
    if r.openType then return r.openType, r.openId end
    if r.extra then return nil end
    return "source", r.key
end

local function RowHeight(owner, colset)
    for _, col in ipairs(owner.Columns[colset]) do
        if col.sub then return P.ROW2_H end
        if col.portraits then return P.PORTRAIT_ROW_H end
    end
    return P.ROW_H
end

-- True for the second click of a double-click whose first one opened an entry.
function P.Clicked()
    local now = GetTime()
    if now - clicked < DOUBLE_CLICK then return true end
    clicked = now
    return false
end

-- What unfolds under a row of an entry's table: "rates" (the statistics of a drop), "facts" (what an extra row such as a
-- recipe or a price knows) or nil.
local function FoldKind(r)
    if r.extra then return (r.facts or (r.detail or "") ~= "") and "facts" or nil end
    return r.lo and r.mine and "rates" or nil
end

local FOLD_X, FOLD_Y = 12, 10

-- Facts of an extra row (ns.Details): its own, else its detail text beside the picture of what the row opens.
local function RowFacts(r)
    if r.facts then return r.facts() end
    local title, text = r.detail:match("^([^\n]*)\n?(.*)$")
    local facts = { title = title, subtitle = text, icon = r.icon, sections = {} }
    if r.openType == "item" then
        facts.itemId, facts.icon = r.openId, ns.ItemIcon(r.openId) or facts.icon
    elseif r.openType == "source" then
        facts.portrait = { key = r.openId, kind = tostring(r.openId):match("^(%a+):") or "mob" }
    end
    return facts
end

-- Fills the room under row r of table t. Returns its height.
local function FillFold(t, r)
    local rates = FoldKind(r) == "rates"
    local width = P.CONTENT_W - 64
    local kind = rates and "foldRates" or "foldFacts"
    local part = right[kind]
    if not part then
        if rates then
            part = ns.RateBlock(t.foldBody, width)
        else
            part = ns.Details.Block(t.foldBody, width)
        end
        right[kind] = part
    end
    for _, other in ipairs({ right.foldRates or part, right.foldFacts or part }) do
        other:SetShown(other == part)
    end
    part:SetParent(t.foldBody)
    part:ClearAllPoints()
    part:SetPoint("TOPLEFT", t.foldBody, "TOPLEFT", FOLD_X, -FOLD_Y)
    if rates then return part:Fill(r) + 2 * FOLD_Y end
    return ns.Details.Render(part, RowFacts(r)).height + 2 * FOLD_Y
end

local function RowKey(side, r)
    local renderer = Renderer(side)
    if renderer and renderer.KeyOf then return renderer.KeyOf(r) end
    return tostring(r.key) .. "|" .. tostring(r.itemId)
end

-- Opens the statistics under row r of an entry's table, or closes them when they are open.
local function ToggleFold(t, r)
    local key = RowKey(right, r)
    local open = right.unfolded ~= key
    right.unfolded = open and key or false
    if open then
        t:Unfold(r, FillFold(t, r))
    else
        t:Unfold(nil)
    end
end

-- A click on a row: the left button opens what it stands for (a row that opens nothing unfolds), the right one the
-- menu; on pages that use the whole book it selects the row for the side panel.
local function OnRowClick(side, t, r, button)
    local renderer, page = Renderer(side), side.page
    if button == "RightButton" then return ns.RowMenu.ForRow(r, page, renderer) end
    if W.LinkInChat(P.RowTarget(r, page)) or W.TryOn(P.RowItem(r, page)) then return end
    if not (renderer.entry or IsIndex(page)) then return renderer.Select(r, side.shown) end
    if P.Clicked() then return end
    if renderer.Open(r) == false and FoldKind(r) then ToggleFold(t, r) end
end

-- One table per column set and side, shared by the pages that use it; callbacks go to the page shown.
local function TableFor(side, colset)
    local t = side.tables[colset]
    if t then return t end
    local owner = Renderer(side)
    local rowH = RowHeight(owner, colset)
    t = C.Table(side.content, owner.Columns[colset], {
        rows = RowsThatFit(PAGE_TOP, rowH),
        rowH = rowH,
        headH = P.ROW_H,
        width = P.CONTENT_W,
        keyOf = function(r) return RowKey(side, r) end,
        canFold = side == right and FoldKind or nil,
        onFold = function(r) ToggleFold(side.tables[colset], r) end,
        onClick = function(r, button) OnRowClick(side, side.tables[colset], r, button) end,
        onDoubleClick = function(r)
            local renderer, page = Renderer(side), side.page
            if renderer.entry or IsIndex(page) or not renderer.Open then return end -- one click opened it
            if W.DressUpClick() and P.RowItem(r, page) then return end -- two quick Ctrl-clicks
            if W.ChatLinkClick() and W.ChatLink(P.RowTarget(r, page)) then return end -- or Shift-clicks
            renderer.Open(r)
        end,
        onEnter = function(row, r)
            local renderer = Renderer(side)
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
    side.tables[colset] = t
    return t
end

local function ShownTable(side)
    for _, t in pairs(side.tables) do
        if t:IsShown() then return t end
    end
    return nil
end

-- Marks the entry on the right page in the list, and outlines the one its path started with.
local function MarkRows()
    local custom = left.shown and left.customs[left.shown.custom or ""]
    local mark = custom and rawget(custom, "Mark")
    if mark then mark(custom, right.page) end
    local t = ShownTable(left)
    if not t or not IsIndex(left.page) then return end
    local function RowOf(page)
        for _, r in ipairs(page and t.data or {}) do
            if Same(r, page) then return r end
        end
        return false
    end
    t.selected = RowOf(right.page)
    t.origin = trail[1] and not Same(trail[1], right.page) and RowOf(trail[1]) or false
    t:Render()
end

-- The row selected on a page that uses the whole book, or nil.
function P.SelectedRow()
    local t = ShownTable(left)
    return t and t.selected or nil
end

-- The row of the entry whose statistics are open, or nil.
function P.UnfoldedRow()
    local t = ShownTable(right)
    return t and t:Unfolded() or nil
end

-- ---------------------------------------------------------------- tabs

-- Height of n rows of buttons with the gap to what follows them.
local function RowsHeight(n) return n > 0 and n * ACTION_ROW - (ACTION_ROW - 22) + CONTENT_GAP or 0 end

-- Puts a side's content on its page, `top` from the window's top.
local function PlaceContent(side, top)
    side.contentTop = top
    side.content:ClearAllPoints()
    side.content:SetPoint("TOPLEFT", f, "TOPLEFT", side.x, -top)
    side.content:SetPoint("BOTTOMRIGHT", f, "BOTTOMLEFT", side.right, PAGE_BOTTOM)
end

-- A wide tab covers the book, or its left page while an entry is open; no heading.
local function SetWide(on)
    left.wide = on
    left.heading:SetShown(not on)
    if not on then return end
    left.actions:Hide()
    left.content:ClearAllPoints()
    left.content:SetPoint("TOPLEFT", f.book, "TOPLEFT", 0, 0)
    left.content:SetPoint("BOTTOMRIGHT", f.book, "BOTTOMLEFT", right.page and P.HALF_W or P.WIDE_W, 0)
end

local function GroupKey(id) return id:match("^(rel):") or id end

-- The page tabs of an entry from its tabs and the renderer's Groups, in the order of the groups; the overview first.
local function BuildGroups(side, renderer)
    if not renderer.entry then return false end
    local groups, groupOf = {}, {}
    local function Single(t) return { id = "tab:" .. t.id, label = t.label, tabs = {}, sub = false } end
    groups[1] = Single(side.rows[1])
    groupOf[side.rows[1].id] = groups[1]
    for _, g in ipairs(renderer.Groups or {}) do
        local group = { id = g.id, label = g.label, tabs = {}, sub = true }
        for _, id in ipairs(g.tabs) do
            groupOf[id] = group
        end
        groups[#groups + 1] = group
    end
    for _, t in ipairs(side.rows) do
        local group = groupOf[GroupKey(t.id)]
        if not group then
            group = Single(t)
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

local function GroupOfTab(side, id)
    for _, g in ipairs(side.groups or {}) do
        for _, t in ipairs(g.tabs) do
            if t.id == id then return g end
        end
    end
    return nil
end

local function CountLabel(t) return t.count and string.format("%s (%d)", t.label, t.count) or t.label end

local SelectTab

-- The tabs of the selected group as buttons above the content; a group with one tab needs none.
local function ShowGroup(side, id)
    local group = GroupOfTab(side, id)
    if group then side.tabs:Select(group.id, true) end
    local rows = 0
    if group and group.sub and #group.tabs > 1 then
        local list = {}
        for i, t in ipairs(group.tabs) do
            list[i] = { label = CountLabel(t), width = 70, on = t.id == id, fn = function() P.PickTab(side, t.id) end }
        end
        rows = side.subtabs:Set(list, { x = side.x, y = side.top, right = side.right })
    else
        side.subtabs:Hide()
    end
    PlaceContent(side, side.top + RowsHeight(rows))
end

-- Opens the statistics again that were open before the rows were set.
local function RestoreFold(side, t, offset)
    if not (t.foldBody and side.unfolded) then return end
    for _, r in ipairs(t.data) do
        if RowKey(side, r) == side.unfolded then
            t:Unfold(r, FillFold(t, r))
            return t:ScrollTo(offset)
        end
    end
    side.unfolded = false
end

local function ShowTable(side, tab, renderer)
    if type(tab.rows) == "function" then tab.rows = tab.rows() end
    local t = TableFor(side, tab.table)
    t:SetVisibleRows(RowsThatFit(side.contentTop, t.rowH))
    t:Show()
    -- Tables are shared by column set: the scroll position is kept only when the same page and tab is
    -- drawn again (live pages refresh after loot and when item data arrives), unless the tab decides.
    local shown = table.concat({ side.page.type, tostring(side.page.id), tostring(tab.id), tostring(P.layer) }, "\0")
    local keep = tab.keepOffset
    if keep == nil then keep = not side.opening and t.shownFor == shown end
    local offset = side.restore or keep and t.offset or 0
    side.restore = false
    if renderer.entry then
        t.selected = false
        if not keep and side.opening ~= "restore" then side.unfolded = false end
    end
    t.shownFor = shown
    t.keepOffset = true
    t:SetData(tab.rows, tab.empty)
    t.keepOffset = false
    RestoreFold(side, t, offset)
    t:ScrollTo(offset)
    -- pages that use the whole book start with their first row
    if not t.selected and t.data[1] and not renderer.entry and not IsIndex(side.page) then
        t.selected = t.data[1]
        t:Render()
    end
    return t
end

-- The overview, an entry's first tab: its facts under the heading's info text.
local function OverviewFrame(parent)
    local fr = CreateFrame("Frame", nil, parent)
    fr:SetAllPoints(parent)
    fr.facts = ns.Details.Frame(fr, P.CONTENT_W)
    fr.data = false
    function fr:Update(id, layer)
        local facts = Renderer(right).Overview(id, layer)
        facts.intro = right.header and right.header.info
        self.data = facts
        ns.Details.Render(self.facts, facts)
    end
    return fr
end

local function ShowCustom(side, tab, renderer)
    local c = side.customs[tab.custom]
    if not c then
        c = tab.custom == "facts" and OverviewFrame(side.content) or renderer.Custom[tab.custom](side.content)
        c.shownFor = false
        c.facts = rawget(c, "facts") or false
        side.customs[tab.custom] = c
    end
    c:Show()
    -- facts stay where they were scrolled to while the same page is drawn again
    local scroll = c.facts and c.facts.scroll
    local shown = side.page.type .. "\0" .. tostring(side.page.id)
    local keep = scroll and not side.opening and c.shownFor == shown
    local offset = side.restore or keep and scroll:GetVerticalScroll() or 0
    side.restore, c.shownFor = false, shown
    c:Update(side.page.id, P.layer, tab)
    if scroll then scroll:SetVerticalScroll(offset) end
end

local function HideContent(side)
    for _, list in ipairs({ side.tables, side.customs }) do
        for _, fr in pairs(list) do
            fr:Hide()
        end
    end
end

function SelectTab(side, id)
    local renderer = Renderer(side)
    local tab = false
    for _, t in ipairs(side.rows) do
        if t.id == id then tab = t end
    end
    if tab and tab.go then
        side.tab = false -- going back must not lead there again
        return P.Show(tab.go)
    end
    side.shown = tab
    HideContent(side)
    if side == left then SetWide(tab and tab.wide or false) end
    if renderer.entry then ShowGroup(side, id) end
    if tab and tab.custom then
        ShowCustom(side, tab, renderer)
    elseif tab then
        ShowTable(side, tab, renderer)
    end
    if renderer.Select then renderer.Select(not IsIndex(side.page) and P.SelectedRow() or nil, tab or nil) end
end

-- ---------------------------------------------------------------- refresh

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
local function SetPicture(side)
    local h = side.header
    side.model:Hide()
    side.icon:Show()
    side.icon.tex:SetAlpha(1)
    side.picture = "icon"
    if h.npc then
        local display = ns.Portraits and ns.Portraits.DisplayId(h.npc)
        if display then
            C.SetIcon(side.icon.tex, display, "display")
            side.picture = "portrait"
            return
        end
        local unit = UnitFor(h.npc)
        if unit and SetPortraitTexture then
            SetPortraitTexture(side.icon.tex, unit)
            side.icon.tex:SetTexCoord(0, 1, 0, 1)
            side.picture = "portrait"
            return
        end
        if side.model.SetCreature and ns.Portraits then
            C.SetIcon(side.icon.tex, h.icon)
            side.model:Show()
            side.picture = "model"
            -- the kind icon stays until the model has loaded
            ns.Portraits.ShowCreature(side.model, h.npc, function(state)
                if side.picture ~= "model" or side.header.npc ~= h.npc then return end
                side.icon.tex:SetAlpha(state == "loaded" and 0 or 1)
                if state ~= "loaded" then return end
                -- a still picture: the first frame of the standing animation
                pcall(side.model.SetPortraitZoom, side.model, 1)
                if side.model.FreezeAnimation then pcall(side.model.FreezeAnimation, side.model, 0, 0, 0) end
            end)
            return
        end
    end
    C.SetIcon(side.icon.tex, h.icon)
end

local function ShowHeading(side, renderer)
    local h = renderer.Header(side.page.id, P.layer)
    side.header = h
    SetPicture(side)
    -- a 3D model (portrait not known yet) is square: it keeps the spellbook frame
    W.SetIconStyle(side.icon, h.quality, side.picture ~= "model" and h.cls or nil)
    side.icon.link, side.icon.open = h.link or false, h.open or false
    Set(side.titleText, h.title or "?")
    Set(side.sub, h.sub)
    Set(side.info, h.info)
end

-- The buttons under the heading, and where the content starts below them. Only pages that use the whole book show
-- the info text; an entry has it in its overview.
local function SetActions(side, renderer)
    local compact = renderer.entry or IsIndex(side.page)
    local y = compact and COMPACT_Y or ACTIONS_Y
    local list = renderer.Actions and renderer.Actions(side.page.id) or {}
    local rows = side.actions:Set(list, { x = side.x, y = y, right = side.right, single = compact })
    side.info:SetShown(not compact)
    side.top = y + RowsHeight(rows)
    PlaceContent(side, side.top)
end

-- Extra controls owned by a page type (e.g. the filter box of the lists): shown while
-- visible(page) is true for the left page.
function P.AddWidget(frame, visible) pageWidgets[#pageWidgets + 1] = { frame = frame, visible = visible } end

local function ShowTabs(side, renderer)
    side.rows = renderer.Tabs(side.page.id, P.layer)
    if renderer.entry then table.insert(side.rows, 1, { id = "overview", label = L["Overview"], custom = "facts" }) end
    side.groups = BuildGroups(side, renderer)
    local list = {}
    if not (#side.rows == 1 and side.rows[1].solo) then
        for i, t in ipairs(side.groups or side.rows) do
            list[i] = { id = t.id, label = CountLabel(t) }
        end
    end
    side.tabs:Set(list)
end

-- The tab asked for while the page has it, else another one of its group, else the page's default or first.
local function TabToShow(side)
    local first = side.rows[1]
    local default = first and first.id
    for _, t in ipairs(side.rows) do
        if t.id == side.tab then
            local group = GroupOfTab(side, t.id)
            side.group = group and group.id or false
            return t.id
        end
        if t.default then default = t.id end
    end
    for _, g in ipairs(side.groups or {}) do
        if g.id == side.group then return g.tabs[1].id end
    end
    return default
end

local function DrawSide(side)
    local renderer, page = Renderer(side), side.page
    local prev = ns.context
    ns.context = "page " .. page.type .. " " .. tostring(page.id)
    side.drawn = true
    if renderer.Prepare then renderer.Prepare(page.id, P.layer, side.tab) end
    ShowHeading(side, renderer)
    SetActions(side, renderer)
    if side == left then
        for _, pw in ipairs(pageWidgets) do
            pw.frame:SetShown(pw.visible(page) and true or false)
        end
    end
    ShowTabs(side, renderer)
    if renderer.live ~= false then f.shownRev = ns.db.meta.rev end
    local tab = TabToShow(side)
    side.tabs:Select(tab, true)
    SelectTab(side, tab) -- last: a tab can lead to another page
    side.opening = false
    ns.context = prev
end

-- Shows a tab of the page: from the page tabs and the buttons of their group. The tab of a list decides which rows it
-- has and what its heading says, so the list is drawn again.
function P.PickTab(side, id)
    side.tab = id
    local group = GroupOfTab(side, id)
    side.group = group and group.id or false
    if IsIndex(side.page) then return P.RefreshList() end
    SelectTab(side, id)
end

-- ---------------------------------------------------------------- the top bar

local sectionsShown
local section = "items"

local SECTION_OF = { compare = "kpi" }
-- The section tab of the left page; nil for lists that belong to none (search results).
local function SectionOf(page)
    if page.type ~= "list" then return SECTION_OF[page.type] or page.type end
    if page.id == "found" then return nil end
    return page.id == "ah" and "items" or page.id
end

local function SetSections()
    local farming = ns.FarmingOn()
    if sectionsShown ~= farming then
        sectionsShown = farming
        local list = {}
        for _, s in ipairs(P.SECTIONS) do
            if farming or not s.farming then list[#list + 1] = s end
        end
        f.sections:Set(list)
    end
    section = SectionOf(left.page) or section
    f.sections:Select(section)
end

-- What the community data is and what is still loading, one line each.
local function Status()
    local c = ns.Store.Community()
    local lines = {}
    if c and (c.generated or 0) > 0 then
        local n = 0
        for _ in pairs(c.contributors or {}) do
            n = n + 1
        end
        lines[1] = string.format(L["Community data from %s, %d contributors"], ns.date("%Y-%m-%d", c.generated), n)
    else
        lines[1] = L["No community data in this version."]
    end
    if not ns.db.settings.useCommunity then lines[#lines + 1] = L["community data switched off"] end
    local done, total = ns.Lookup.WarmProgress()
    if done then lines[#lines + 1] = string.format(L["loading item names %d/%d"], done, total) end
    return lines
end

local ENTRY_NAME = {
    item = function(id) return ns.ItemName(id) end,
    zone = function(id) return ns.MapName(id) end,
    spell = function(id) return ns.Spells.Name(id) end,
    faction = function(id) return ns.Factions.Name(id) end,
}
-- Name of a page about one thing.
function P.EntryName(page)
    local get = ENTRY_NAME[page.type] or ns.Lookup.Name
    return tostring(get(page.id) or page.id)
end

local CRUMBS, CRUMB_W = 2, 84
local STAR = 24 -- the wishlist star in an item's heading

-- The path to the entry shown: the last entries that led to it (a click goes back to one), then its name.
local function ShowPath()
    local first = math.max(1, #trail - CRUMBS + 1)
    for i, b in ipairs(f.crumbs) do
        local n = first + i - 1
        local page = right.page and (trail[n] or (n == #trail + 1 and n > 1 and right.page)) or nil
        b:SetShown(page ~= nil)
        b.index = page and trail[n] and n or false
        if page then
            b.text:SetText((i > 1 and "|cff888888›|r " or "") .. P.EntryName(page))
            b.text:SetTextColor(1, b.index and 0.82 or 1, b.index and 0 or 1)
        end
    end
end

local function DrawBar()
    SetSections()
    ShowPath()
    f.back:SetEnabled(hist.pos > 1)
    f.forward:SetEnabled(hist.pos < #hist.list)
    f.layer:SetShown(right.page and not Renderer(right).noLayers or not Renderer(left).noLayers)
    f.layer:SetText(P.LAYER_LABEL[P.layer])
    -- in the way of the map or the filters: the entry can be closed
    local over = right.page
        and (left.wide and L["Close"] or not Renderer(left).auto and (Renderer(left).closeLabel or L["Filters"]))
    f.close:SetShown(over and left.page.id ~= "found" or false)
    if over then f.close:SetText(over) end
    -- the title ends before what stands at the right edge: the star of an item, the button that closes the entry
    local used = f.close:IsShown() and f.close:GetWidth() + 8 or 0
    f.star:SetPoint("TOPRIGHT", f, "TOPLEFT", RIGHT_R - used, -(PAGE_TOP + 1))
    f.star:SetItem(right.page and right.page.type == "item" and right.page.id)
    if f.star:IsShown() then used = used + STAR + 8 end
    right.titleText:SetWidth(P.CONTENT_W - 64 - used)
    f.status:SetShown(not right.page)
    f.status:SetText(table.concat(Status(), " · "))
end

-- ---------------------------------------------------------------- drawing

local function ShowSide(side, on)
    side.heading:SetShown(on)
    side.content:SetShown(on)
    if on then return end
    side.tabs:Set({})
    side.actions:Hide()
    side.subtabs:Hide()
end

-- A list shown without an entry opens one: the row selected last, else its first.
local function OpenFirst()
    if right.page or left.wide or not Renderer(left).auto then return end
    local t = ShownTable(left)
    local r = t and (t.selected or t.data[1])
    if not r then return end
    right.page = P.Entry({ type = r.type, id = r.id })
    right.opening, right.unfolded, right.auto = true, false, true
end

local function Draw()
    if not left.drawn or left.wide then DrawSide(left) end
    OpenFirst()
    if right.page then
        ShowSide(right, true)
        DrawSide(right)
    else
        ShowSide(right, false)
    end
    f.panel:SetShown(not right.page and not left.wide)
    MarkRows()
end

-- Both pages.
function P.Refresh()
    if not f or not left.page then return end
    left.drawn = false
    Draw()
    DrawBar()
end

-- The list only: its filter, its rows or its tab changed.
function P.RefreshList()
    if not f or not left.page then return end
    if not right.page then return P.Refresh() end
    DrawSide(left)
    MarkRows()
    DrawBar()
end

local function Live(side) return side.page and Renderer(side).live ~= false end

-- New data: the entry and pages that use the whole book; lists wait until they are opened again.
local function RefreshLive()
    if not (f and f:IsShown()) then return end
    if Live(right) then
        DrawSide(right)
    elseif not right.page and Live(left) then
        DrawSide(left)
    end
    DrawBar()
end

local pending
local function Schedule()
    if pending or not (f and f:IsShown()) or not (Live(left) or Live(right)) then return end
    pending = true
    ns.After(2, function()
        pending = false
        RefreshLive()
    end)
end
for _, ev in ipairs({ "DATA_CHANGED", "PRICES_UPDATED", "SETTINGS_CHANGED", "GOALS_CHANGED" }) do
    ns.On(ev, Schedule)
end
ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function() Schedule() end)
-- Empty corpses and kills change counts without a DATA_CHANGED event.
ns.Every(5, function()
    if f and f:IsShown() and f.shownRev ~= ns.db.meta.rev then RefreshLive() end
end)

-- ---------------------------------------------------------------- navigation

-- How far the entry is scrolled down (rows of its table, pixels of its facts).
local function EntryScroll()
    local t = ShownTable(right)
    if t then return t.offset end
    local c = right.shown and right.customs[right.shown.custom or ""]
    return c and c.facts and c.facts.scroll:GetVerticalScroll() or 0
end

-- What the window shows, for going back: both pages, the tab, scroll position and open statistics of the entry, and
-- the path to it.
local function Place()
    return {
        left = left.page,
        leftTab = left.shown and left.shown.id or false,
        right = right.page,
        tab = right.tab,
        group = right.group,
        scroll = right.page and EntryScroll() or 0,
        unfolded = right.unfolded,
        trail = trail,
        focus = focus,
    }
end

local function KeepPlace()
    if hist.pos > 0 then hist.list[hist.pos] = Place() end
end

-- Adds what is shown now to the history (a page opened again is no new step).
local function AddPlace()
    local place, last = Place(), hist.list[hist.pos]
    local same = last and Same(last.left, place.left) and (Same(last.right, place.right) or last.right == place.right)
    if not same then
        for i = #hist.list, hist.pos + 1, -1 do
            hist.list[i] = nil
        end
        if #hist.list >= MAX_HISTORY then table.remove(hist.list, 1) end
        hist.pos = #hist.list + 1
    end
    hist.list[hist.pos] = place
end

local function GoTo(pos)
    if not hist.list[pos] then return end
    KeepPlace()
    hist.pos = pos
    local place = hist.list[pos]
    if not Same(left.page, place.left) or (left.shown and left.shown.id) ~= place.leftTab or left.wide then
        left.page, left.tab, left.drawn = place.left, place.leftTab, false
    end
    right.page, right.tab, right.group, right.unfolded = place.right, place.tab, place.group, place.unfolded
    right.restore, right.opening, right.auto = place.scroll, "restore", false
    trail, focus = place.trail, place.focus
    f.search:SetText(left.page.id == "found" and P.found.query or "")
    f:Show()
    Draw()
    DrawBar()
end

function P.Back() GoTo(hist.pos - 1) end
function P.Forward() GoTo(hist.pos + 1) end

-- { type =, id = } with the type its page is registered as: "go:" keys have the object page.
function P.Entry(entry)
    local object = entry.type == "source" and type(entry.id) == "string" and entry.id:match("^go:")
    return { type = object and "object" or entry.type, id = entry.id }
end

-- The entries opened last, newest first ("Recent" list); saved, never shared.
local function NoteVisit(page)
    local list = ns.db.recent
    for i = #list, 1, -1 do
        if Same(list[i], page) then table.remove(list, i) end
    end
    table.insert(list, 1, { type = page.type, id = page.id })
    list[MAX_RECENT + 1] = nil
end

-- The path to `page` when it is opened from the entry shown.
local function TrailTo(page)
    local out = {}
    for _, e in ipairs(trail) do
        if Same(e, page) then return out end
        out[#out + 1] = e
    end
    out[#out + 1] = right.page or nil
    if #out > MAX_TRAIL then table.remove(out, 1) end
    return out
end

local function OpenEntry(page, tab, from)
    if not IsIndex(left.page) or (from == "outside" and not f:IsShown()) then
        left.page, left.tab, left.opening = { type = "list", id = "items" }, "recent", true
    end
    -- a list of the entries opened last changes with every new one, but not under the mouse
    if from ~= "list" then left.drawn = left.drawn and left.tab ~= "recent" end
    local same = Same(right.page, page)
    if not same then
        trail = from and {} or TrailTo(page)
        right.unfolded = false
        -- stepping through a list keeps the tab (to compare prices, say)
        if from ~= "list" then
            right.tab, right.group = false, false
        end
    end
    if tab then right.tab = tab end
    right.page, right.opening, right.auto, focus = page, true, false, right
    NoteVisit(page)
end

local function OpenLeft(page, tab)
    if tab or not Same(left.page, page) or IsIndex(page) then left.tab = tab or false end
    left.page, left.opening, left.drawn, focus = page, true, false, left
    right.page, trail = false, {}
    for _, t in pairs(left.tables) do
        if not t.sticky then t.selected = false end
    end
    f.search:SetText("")
end

-- entry = { type = "item" | "source" | "object" | "spell" | "zone" | "faction" (entries, on the right page) |
--           "list" | "search" | "kpi" | "compare",
--           id = itemId | sourceKey | "go:<id>" | spellId | map id | faction id | list id, tab = }
-- from = nil: a link of the entry shown; "list": a row of the list; "outside": anything else (key, slash command,
-- tooltip button, search): a new path starts.
function P.Show(entry, from)
    if not entry or entry.id == nil or not ns.db then return false end
    local page = P.Entry(entry)
    local renderer = P.types[page.type]
    if not renderer then return false end
    P.Create()
    KeepPlace()
    if renderer.entry then
        OpenEntry(page, entry.tab, from)
    else
        OpenLeft(page, entry.tab)
    end
    f:Show()
    Draw()
    AddPlace()
    DrawBar()
    return true
end

-- An entry looked up from outside the window's pages.
function P.Open(entry) return P.Show(entry, "outside") end

-- Closes the entry: the map or the filters have their page back.
function P.CloseEntry()
    KeepPlace()
    right.page, trail, focus = false, {}, left
    left.drawn = false
    Draw()
    AddPlace()
    DrawBar()
end

function P.SetLayer(layer)
    P.layer = layer
    if f and f:IsShown() then P.Refresh() end
end

function P.Hide()
    if f then f:Hide() end
end

function P.IsShown() return f and f:IsShown() or false end

-- The page opened last ({ type =, id = }), the left page, the entry; nil when not on screen.
function P.Current() return P.IsShown() and focus and focus.page or nil end
function P.List() return P.IsShown() and left.page or nil end
function P.EntryShown() return P.IsShown() and right.page or nil end

-- Whether the left page is a list whose rows open on the right one (not a map over the book).
function P.ListShown() return P.IsShown() and not left.wide and IsIndex(left.page) end

-- The tab of the entry on screen.
function P.EntryTab() return right.page and right.shown and right.shown.id or nil end

-- What the window opens with.
local HOME = { type = "list", id = "items" }

-- Closes the window, or opens it again where it was (the first time with the items).
function P.Toggle()
    if f and f:IsShown() then
        f:Hide()
        return false
    end
    if not left.page then return P.Show(HOME) end
    f:Show()
    P.Refresh()
    return true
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
    if id then return P.Open({ type = "item", id = id }) end
    local object = ns.HoveredObjectName()
    local objects = object and ns.Lookup.ObjectsByName(object) or {}
    if objects[1] then return P.Open({ type = "source", id = objects[1] }) end
    for _, unit in ipairs({ "mouseover", "target" }) do
        local guid = ns.Call(UnitGUID, unit)
        local gt = ns.GuidType(guid)
        if gt == "Creature" or gt == "Vehicle" then
            local key = ns.GuidId(guid)
            if key then return P.Open({ type = "source", id = key }) end
        end
    end
    ns.Print(L["Hover over an item or NPC first."])
    return false
end

-- ---------------------------------------------------------------- search

-- What the search box found last (the list "found", UI/Browser.lua), and the left page it took the place of.
P.found = { query = "", hits = {} }
local before = false

-- Leaves the search results: the left page is what it was before.
function P.EndSearch()
    f.search:SetText("")
    if not (left.page and left.page.id == "found") then return end
    local back = before or { page = HOME, tab = false }
    if not IsIndex(back.page) then
        return P.Show({ type = back.page.type, id = back.page.id, tab = back.tab or nil })
    end
    KeepPlace()
    left.page, left.tab, left.drawn = back.page, back.tab, false
    if right.auto then right.page = false end
    if not right.page then focus = left end
    Draw()
    AddPlace()
    DrawBar()
end

-- The list of what was found takes the place of the left page.
local function ShowFound()
    if left.page and left.page.id ~= "found" then
        before = { page = left.page, tab = left.shown and left.shown.id or false }
    end
    KeepPlace()
    if right.auto then right.page = false end
    left.page, left.tab, left.drawn, left.opening = { type = "list", id = "found" }, false, false, true
    f:Show()
    Draw()
    AddPlace()
    DrawBar()
end

-- Finds items, sources, NPCs, zones, spells and factions everywhere; they take the place of the list, the entry
-- stays. A job searches (Lookup.Search); until it is done the list says so and keeps what was found before.
-- done(hits) afterwards, unless something else was searched or opened meanwhile. Returns the hits known so far.
function P.Search(text, done)
    P.Create()
    text = text or ""
    if f.search:GetText() ~= text then f.search:SetText(text) end
    local query = ns.Trim(text)
    if query == "" then
        P.EndSearch()
        return {}
    end
    local function OnScreen() return f:IsShown() and left.page and left.page.id == "found" end
    local found = { query = query, hits = OnScreen() and P.found.hits or {}, running = true }
    P.found = found
    local shown = false
    local function Finish()
        if done then done(found.hits) end
    end
    ns.RunQuietJob("search", function() return ns.Lookup.Search(query, MAX_FOUND) end, function(ok, hits)
        found.hits, found.running = ok and hits or {}, false
        if not shown or P.found ~= found or not OnScreen() then return end
        P.RefreshList()
        Finish()
    end)
    ShowFound()
    shown = true
    if not found.running then Finish() end
    ns.Lookup.WarmNames()
    return found.hits
end

-- ---------------------------------------------------------------- construction

-- Top bar, first row: above the left page the search box (right of the portrait), above the right one the
-- history and the path, at its end the layer switch and the menu. The second row has the page tabs of both
-- pages, or the data status where the right page has none.
local function CreateHistory()
    f.back = W.Button(f, "<", 26, P.Back)
    f.back:SetPoint("TOPLEFT", RIGHT_X, -28)
    f.forward = W.Button(f, ">", 26, P.Forward)
    f.forward:SetPoint("LEFT", f.back, "RIGHT", 2, 0)
    f.crumbs = {}
    for i = 1, CRUMBS + 1 do
        local b = CreateFrame("Button", nil, f)
        b:SetSize(CRUMB_W, 20)
        b:SetPoint("LEFT", f.forward, "RIGHT", 8 + (i - 1) * (CRUMB_W + 4), 0)
        b.text = W.Text(b, "frameMuted")
        b.text:SetAllPoints()
        b.text:SetJustifyH("LEFT")
        b.text:SetWordWrap(false)
        b.index = false
        b:SetScript("OnClick", function(self)
            if self.index then P.Show(trail[self.index]) end
        end)
        b:Hide()
        f.crumbs[i] = b
    end
    f.status = W.Text(f, "frameMuted")
    f.status:SetPoint("TOPLEFT", f, "TOPLEFT", RIGHT_X, -(BOOK_TOP - 18))
    f.status:SetWidth(P.CONTENT_W)
    f.status:SetWordWrap(false)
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

-- The picture in a page's heading: tooltip, link in chat, dressing room, or the page it leads to.
local function HeadingIcon(side, parent)
    local icon = W.Icon(parent, 40)
    icon:SetPoint("TOPLEFT", f, "TOPLEFT", side.x + 8, -PAGE_TOP)
    W.IconFrame(icon)
    icon.link, icon.open = false, false
    icon:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    icon:SetScript("OnEnter", function(self)
        local linkable = side.page and W.ChatLink(side.page.type, side.page.id)
        if not GameTooltip or not (self.link or linkable) then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if self.link then GameTooltip:SetHyperlink(self.link) end
        if linkable then GameTooltip:AddLine(L["Shift-click: link in chat"], 0.5, 0.5, 0.5) end
        GameTooltip:Show()
    end)
    icon:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
    icon:SetScript("OnClick", function(self, button)
        local page = side.page
        if not page then return end
        if button == "RightButton" then
            if side == right then ns.RowMenu.Show(page.type, page.id) end
        elseif W.LinkInChat(page.type, page.id) then
            return
        elseif page.type == "item" then
            W.TryOn(page.id)
        elseif self.open then
            P.Show(self.open)
        end
    end)
    return icon
end

-- One side's page: heading (picture, title, subtitle, rule, info line), content, buttons and page tabs.
local function CreateSide(side)
    local pl = CreateFrame("Frame", nil, f.pageLayer) -- one frame: wide tabs hide the heading
    pl:SetAllPoints(f.pageLayer)
    side.heading = pl
    side.icon = HeadingIcon(side, pl)
    side.model = CreateFrame("PlayerModel", nil, pl)
    side.model:SetSize(40, 40)
    side.model:SetPoint("TOPLEFT", side.icon, "TOPLEFT", 0, 0)
    side.model:Hide()
    side.titleText = W.Text(pl, "pageTitle")
    side.titleText:SetPoint("TOPLEFT", side.icon, "TOPRIGHT", 16, -1)
    side.sub = W.Text(pl, "muted")
    side.sub:SetPoint("TOPLEFT", side.titleText, "BOTTOMLEFT", 0, -5)
    for _, fs in ipairs({ side.titleText, side.sub }) do
        fs:SetWidth(P.CONTENT_W - 64)
        fs:SetWordWrap(false)
    end
    W.Divider(pl, side.x - 24, side.right + 4, -DIVIDER_Y)
    side.info = W.Text(pl, "body")
    side.info:SetPoint("TOPLEFT", f, "TOPLEFT", side.x, -INFO_Y)
    side.info:SetWidth(P.CONTENT_W)
    side.info:SetHeight(ACTIONS_Y - INFO_Y - 6)
    side.info:SetSpacing(2)
    side.info:SetJustifyV("TOP")

    side.content = CreateFrame("Frame", nil, f.pageLayer)
    side.top = COMPACT_Y
    PlaceContent(side, COMPACT_Y)
    side.actions = W.ButtonRow(f.pageLayer, ACTION_ROW)
    side.subtabs = W.ButtonRow(f.pageLayer, ACTION_ROW)
    side.tabs = W.Tabs(f, function(id)
        local tab = id
        for _, g in ipairs(side.groups or {}) do
            if g.id == id then tab = g.tabs[1].id end
        end
        P.PickTab(side, tab)
    end)
    local anchor = CreateFrame("Frame", nil, f)
    anchor:SetSize(10, 22)
    anchor:SetPoint("TOPLEFT", f, "TOPLEFT", side.x + 4, -(BOOK_TOP - 22))
    side.tabs.anchor, side.tabs.room = anchor, SPLIT - LEFT_X - 12
end

local function CreateSearch()
    f.search = W.SearchBox(f, 340, P.EndSearch, L["Search items and sources"])
    f.search:SetPoint("TOPLEFT", 72, -30)
    if not f.search.blizzard then
        local hint = W.Text(f, "frameMuted")
        hint:SetPoint("LEFT", f.search, "RIGHT", 8, 0)
        hint:SetText(L["Search"])
    end
    local token = 0
    local function Later() -- once typing pauses
        token = token + 1
        local mine = token
        ns.After(SEARCH_DELAY, function()
            if mine == token then P.Search(f.search:GetText()) end
        end)
    end
    W.OnEdit(f.search, "OnTextChanged", function(_, user)
        if user then Later() end
    end)
    f.search:SetScript("OnEnterPressed", function(self)
        token = token + 1
        self:ClearFocus()
        P.Search(self:GetText(), function(hits)
            local hit = hits[1]
            if hit then P.Open({ type = hit.type, id = hit.id or hit.key }) end
        end)
    end)
    W.OnEdit(f.search, "OnEditFocusGained", function() ns.Lookup.WarmNames() end)
end

local function MenuEntries()
    local list = {
        { label = L["Export"], fn = function() ns.UI.ShowExport("string") end },
        { label = L["Import"], fn = function() ns.UI.ShowImport() end },
        { label = L["Refresh"], fn = P.Refresh },
        { label = L["Options"], fn = function() ns.Options.Open() end },
    }
    for _, line in ipairs(Status()) do
        list[#list + 1] = { label = line, disabled = true }
    end
    return list
end

local function LayerEntries()
    local list = {}
    for i, layer in ipairs(ns.Lookup.LAYERS) do
        list[i] = { label = P.LAYER_LABEL[layer], checked = P.layer == layer, fn = function() P.SetLayer(layer) end }
    end
    return list
end

local function CreateMenu()
    f.menu = W.Button(f, L["Menu"], 84, function(self) W.Menu(self, MenuEntries(), true) end)
    f.menu:SetHeight(20)
    f.menu:SetPoint("TOPRIGHT", f, "TOPRIGHT", -34, -29)
    f.layer = W.Button(f, "", 96, function(self) W.Menu(self, LayerEntries(), true) end)
    f.layer:SetHeight(20)
    f.layer:SetPoint("RIGHT", f.menu, "LEFT", -6, 0)
    f.layer:HookScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(L["Whose data the entry shows: everyone's, only yours or only the others'."], 1, 1, 1, true)
        GameTooltip:Show()
    end)
    f.layer:HookScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
end

-- The side panel: the right page of pages that use the whole book, and of a list without an entry.
local function CreatePanel()
    f.panel = CreateFrame("Frame", nil, f.pageLayer)
    f.panel:SetPoint("TOPLEFT", f, "TOPLEFT", RIGHT_X, -PAGE_TOP)
    f.panel:SetPoint("BOTTOMRIGHT", f, "BOTTOMLEFT", RIGHT_R, PAGE_BOTTOM)
    f.analysis = BuildAnalysis(f.panel)
    f.preview = W.ScrollText(f.panel, true, W.Font("bodyLarge"))
    f.preview:SetPoint("TOPLEFT", 0, 0)
    f.preview:SetPoint("BOTTOMRIGHT", -26, 0)
    f.close = W.Button(right.heading, L["Close"], 96, P.CloseEntry)
    f.close:SetHeight(22)
    f.close:SetPoint("TOPRIGHT", f, "TOPLEFT", RIGHT_R, -(PAGE_TOP + 2))
    f.star = ns.PageWishlist.Star(right.heading, STAR)
end

function P.Create()
    if f then return f end
    f = W.JournalWindow("WorldCodexFrame", "WorldCodex", WIDTH, HEIGHT, ns.LOGO)
    f.shownRev = -1
    f.previewText = false
    f.panelKey = false
    focus = left

    CreateHistory()
    CreateBook()
    CreateSide(left)
    CreateSide(right)
    CreateSearch()
    CreateMenu()
    CreatePanel()

    -- section tabs under the window
    f.sections = W.BottomTabs(f, function(id)
        for _, s in ipairs(P.SECTIONS) do
            if s.id == id then return P.Show(s.page or { type = "list", id = id }) end
        end
    end)
    f:SetScript("OnHide", W.ClosePopup)
    ns.Tutorial.Attach("book", f, 44, 14) -- between the portrait and the title, above the search box
    return f
end

function P.Frame() return P.Create() end

-- Redraws the table rows on screen (e.g. after item names arrived) without rebuilding the pages.
function P.RenderRows()
    if not f or not f:IsShown() then return end
    for _, side in ipairs({ left, right }) do
        local t = ShownTable(side)
        if t then t:Render() end
    end
    f.status:SetText(table.concat(Status(), " · "))
end

-- Icon of an item row, looked up only for rows on screen. Lists and searches never make the client load items
-- (ns.quiet), so the rows on screen are loaded here: their names then are the client's, in its language.
local nameless = {} -- itemId -> rows waiting for the item
function P.ItemRowIcon(r)
    if r.icon == nil then
        r.icon = ns.ItemIcon(r.id) or false
        if not ns.Gear.Loaded(r.id) then
            nameless[r.id] = nameless[r.id] or {}
            table.insert(nameless[r.id], r)
            ns.ItemInfo(r.id)
        end
    end
    return r.icon or nil
end

local renaming = false
ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function(itemId, success)
    local rows = itemId and nameless[itemId]
    if not rows then return end
    nameless[itemId] = nil
    if success == false then return end
    for _, r in ipairs(rows) do
        r.label, r.name, r.unnamed = ns.ItemName(itemId, true), ns.ItemName(itemId):lower(), false
        if r.icon == false then r.icon = ns.ItemIcon(itemId) or false end
    end
    if renaming then return end
    renaming = true
    ns.After(0.5, function()
        renaming = false
        P.RenderRows()
    end)
end)

-- New NPC portraits (UI/Portraits.lua): redraw the rows and the heading picture.
ns.On("PORTRAITS", function()
    if not f or not f:IsShown() then return end
    P.RenderRows()
    if right.page and right.header.npc and right.picture ~= "portrait" then SetPicture(right) end
end)

-- For tests and debugging: what the page opened last shows, `left` and `right` = the window's two sides.
function P._State()
    if not f or not left.page then return {} end
    local side = focus
    local tabIds = {}
    for i, t in ipairs(side.rows) do
        tabIds[i] = t.id
    end
    local shown = ShownTable(side)
    local panel = f.panel:IsShown() and f.panelKey or false
    return {
        type = side.page.type,
        id = side.page.id,
        layer = P.layer,
        tab = side.shown and side.shown.id,
        tabs = tabIds,
        groups = side.groups,
        wide = left.wide,
        buttons = { page = side.actions, tabs = side.subtabs, list = left.actions },
        rows = shown and shown.data or {},
        table = shown,
        scroll = shown and shown.offset,
        unfolded = P.UnfoldedRow(),
        pos = hist.pos,
        history = #hist.list,
        trail = trail,
        title = side.titleText:GetText(),
        sub = side.sub:GetText(),
        info = side.info:GetText(),
        shown = f:IsShown(),
        analysis = f.panel:IsShown() and f.analysis.row or false,
        preview = f.panel:IsShown() and f.previewText or false,
        picture = side.picture,
        section = section,
        search = f.search:GetText(),
        filter = Renderer(side).Query and Renderer(side).Query(side.page.id) or nil,
        chrome = f.chrome,
        panel = panel,
        details = panel == "details" and ns.Page.details
            or right.page and right.shown and right.shown.custom == "facts" and right.customs.facts.data
            or nil,
        left = left,
        right = right,
    }
end

-- Key binding labels (Bindings.xml).
BINDING_HEADER_WORLDCODEX = "WorldCodex"
BINDING_NAME_WORLDCODEX_HOVER = L["Open the WorldCodex page of the item or NPC under the mouse"]

-- What clicks do, measured (/worldcodex diag perf). They take the indexes as they are (ns.Impatient).
local incomplete = false
for _, name in ipairs({ "Show", "Refresh", "RefreshList", "PickTab" }) do
    local fn = P[name]
    P[name] = function(...)
        ns.waited = false
        local result = ns.Profile("page", ns.Impatient, fn, ...)
        incomplete = incomplete or ns.waited
        return result
    end
end
-- a page drawn with outdated indexes is drawn again once they are up to date
ns.On("INDEXES_READY", function()
    if incomplete and f and f:IsShown() then P.Refresh() end
    incomplete = false
end)

return P
