local _, ns = ...

-- Facts laid out on a book page: the overview of an entry, the panel of pages that use the whole
-- book. An optional heading with icon and
-- a muted subtitle, then sections: a small heading over a rule, label/value rows (value right-aligned),
-- entries (name and value on one line, a muted line below) and notes. Clicking an entry opens its page;
-- item entries show the item tooltip. Rows and entries can carry a progress bar, and a row can be a
-- stacked share bar or a column chart (UI/Charts.lua).
local D = {}
ns.Details = D

local W = ns.Widgets
local P = ns.Page
local frames = {} -- every facts frame, for portraits that arrive late

local SCROLLBAR = W.SCROLLBAR
local LABEL_W = 150
local RATE_W = 72
local SECTION_GAP = 16
local ROW_GAP = 4
local ENTRY_GAP = 8
local BAR_H = 6
local STACK_H = 10
local TERM_W = 76
local PICTURE, HEAD_PICTURE = 30, 36 -- framed pictures of entries and of the heading
local HEAD_TOP = 8 -- room above the heading's picture: the scroll frame cut the elite dragon off
local AXIS_LABELS = 16 -- the column chart's axis labels hang below it

-- Makes `child` (its texts and pictures are `width` wide) the page D.Render draws on for fr.
local function Prepare(fr, child, width)
    fr.child, fr.width = child, width
    child:SetSize(width, 10)
    fr.pools = { fs = {}, line = {}, button = {}, picture = {}, head = {}, gauge = {}, stack = {}, columns = {} }
    fr.used = { fs = 0, line = 0, button = 0, picture = 0, head = 0, gauge = 0, stack = 0, columns = 0 }
    frames[#frames + 1] = fr
    return fr
end

-- A facts frame without a scroll bar: D.Render makes it as high as its facts (fr.height).
function D.Block(parent, width)
    local fr = CreateFrame("Frame", nil, parent)
    fr.scroll = false
    return Prepare(fr, fr, width)
end

-- A scrolling facts frame over all of `parent`, `width` wide (scroll bar included); filled by D.Render.
function D.Frame(parent, width)
    local fr = CreateFrame("Frame", nil, parent)
    fr:SetAllPoints(parent)
    local scroll = CreateFrame("ScrollFrame", nil, fr, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 0, 0)
    scroll:SetPoint("BOTTOMRIGHT", -SCROLLBAR, 0)
    local child = CreateFrame("Frame", nil, scroll)
    scroll:SetScrollChild(child)
    fr.scroll = scroll
    return Prepare(fr, child, width - SCROLLBAR - 6)
end

local CHARTS = {
    gauge = function(fr) return ns.Charts.Gauge(fr.child, fr.width, BAR_H) end,
    stack = function(fr) return ns.Charts.Stack(fr.child, fr.width, STACK_H) end,
    columns = function(fr) return ns.Charts.Columns(fr.child, fr.width, 40) end,
}

-- A chart of the pool `kind` placed at (0, -y), full width.
local function Chart(fr, kind, y)
    fr.used[kind] = fr.used[kind] + 1
    local c = fr.pools[kind][fr.used[kind]]
    if not c then
        c = CHARTS[kind](fr)
        fr.pools[kind][fr.used[kind]] = c
    end
    c:ClearAllPoints()
    c:SetPoint("TOPLEFT", fr.child, "TOPLEFT", 0, -y)
    c:Show()
    return c
end

-- Progress bar under a row: bar = { value, max, target, color = {r, g, b} }. Returns the new y.
local function Bar(fr, y, bar)
    if not bar then return y end
    Chart(fr, "gauge", y + 2):Set(bar[1], bar[2], bar[3], bar.color)
    return y + 2 + BAR_H
end

local function Text(fr, role, wrap, justify)
    fr.used.fs = fr.used.fs + 1
    local fs = fr.pools.fs[fr.used.fs]
    if not fs then
        fs = fr.child:CreateFontString(nil, "OVERLAY")
        fr.pools.fs[fr.used.fs] = fs
    end
    fs:SetFontObject(W.Font(role))
    fs:ClearAllPoints()
    fs:SetJustifyH(justify or "LEFT")
    fs:SetJustifyV("TOP")
    fs:SetWordWrap(wrap and true or false)
    fs:Show()
    return fs
end

local function Rule(fr, y, width)
    fr.used.line = fr.used.line + 1
    local t = fr.pools.line[fr.used.line]
    if not t then
        t = fr.child:CreateTexture(nil, "ARTWORK")
        local c = W.PAPER.tick
        W.Color(t, c[1], c[2], c[3], 0.35)
        fr.pools.line[fr.used.line] = t
    end
    t:ClearAllPoints()
    t:SetPoint("TOPLEFT", fr.child, "TOPLEFT", 0, -y)
    t:SetSize(width, 1)
    t:Show()
end

-- What an entry stands for as page type and id (W.ChatLink); an item before the page the entry opens.
local function EntryTarget(row)
    if row.itemId then return "item", row.itemId end
    if row.open then return row.open.type, row.open.id end
    return "source", row.key
end

local function OpenEntry(row)
    if row.open then return P.Show(row.open) end
    if row.key ~= nil then return P.Show({ type = "source", id = row.key }) end
    if row.itemId then return P.Show({ type = "item", id = row.itemId }) end
end

-- Invisible button over an entry: highlight on hover, opens the page on click.
local function EntryButton(fr, y, height, width, row)
    fr.used.button = fr.used.button + 1
    local b = fr.pools.button[fr.used.button]
    if not b then
        b = CreateFrame("Button", nil, fr.child)
        local hl = b:CreateTexture(nil, "BACKGROUND")
        hl:SetAllPoints(b)
        local c = W.PAPER.hover
        W.Color(hl, c[1], c[2], c[3], c[4])
        hl:Hide()
        b.hl = hl
        b:SetScript("OnEnter", function(self)
            self.hl:Show()
            if self.row and self.row.itemId and GameTooltip and GameTooltip.SetItemByID then
                GameTooltip:SetOwner(self, "ANCHOR_LEFT")
                GameTooltip:SetItemByID(self.row.itemId)
                GameTooltip:Show()
            end
        end)
        b:SetScript("OnLeave", function(self)
            self.hl:Hide()
            if GameTooltip then GameTooltip:Hide() end
        end)
        b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        b:SetScript("OnClick", function(self, button)
            local row = self.row
            if not row then return end
            local kind, id = EntryTarget(row)
            if button == "RightButton" then
                return ns.RowMenu.Show(kind, id, function() OpenEntry(row) end)
            end
            if W.TryOn(row.itemId) or W.LinkInChat(kind, id) or P.Clicked() then return end
            OpenEntry(row)
        end)
        fr.pools.button[fr.used.button] = b
    end
    b.row = row
    b:ClearAllPoints()
    b:SetPoint("TOPLEFT", fr.child, "TOPLEFT", -2, -(y - 1))
    b:SetSize(width + 4, height + 2)
    b:Show()
end

-- Sets the text, places it at (x, -y) and returns its height.
local function Place(fr, fs, x, y, width, text)
    fs:SetWidth(width)
    fs:SetText(W.Ink(text or ""))
    fs:SetPoint("TOPLEFT", fr.child, "TOPLEFT", x, -y)
    return fs:GetStringHeight() or 12
end

local function DrawPicture(p)
    if p.portrait then
        ns.Charts.SetIcon(p.tex, P.SourceIcon(p.portrait.key, p.portrait.kind))
    else
        ns.Charts.SetIcon(p.tex, p.texture or "Interface\\Icons\\INV_Misc_QuestionMark")
    end
end

-- Quality and classification of a picture (t = a row or the facts of a heading): explicit quality / cls,
-- else items (itemId, an item page to open, a source opened from an item) get their quality and
-- creatures (portrait) their classification.
local function PictureStyle(t)
    if t.quality or t.cls then return t.quality, t.cls end
    local key = t.portrait and t.portrait.key
    if key ~= nil then return P.SourceStyle(key) end
    local item = t.itemId
    if t.open then item = t.open.type == "item" and t.open.id or nil end
    return ns.ItemQuality(item), nil
end

-- A framed picture of the pool `kind` at y for t (a row or the facts of a heading): t.picture / t.icon =
-- a texture, or t.portrait = { key =, kind = } (the source's portrait, else the icon of its kind); framed
-- by PictureStyle. Returns the x of the text beside it.
local function Picture(fr, kind, y, t)
    local size = kind == "head" and HEAD_PICTURE or PICTURE
    fr.used[kind] = fr.used[kind] + 1
    local p = fr.pools[kind][fr.used[kind]]
    if not p then
        p = W.Picture(fr.child, size)
        fr.pools[kind][fr.used[kind]] = p
    end
    p.texture, p.portrait = t.picture or t.icon or false, t.portrait or false
    DrawPicture(p)
    p:SetStyle(PictureStyle(t))
    p:ClearAllPoints()
    p:SetPoint("TOPLEFT", fr.child, "TOPLEFT", W.PICTURE_X, -y)
    p:Show()
    return W.PICTURE_X + size + W.PICTURE_GAP
end

-- Title and subtitle, beside the picture when there is one. Returns the new y.
local function Heading(fr, width, facts)
    local x, y, bottom = 0, 0, 0
    if facts.title and (facts.icon or facts.portrait) then
        x = Picture(fr, "head", HEAD_TOP, facts)
        y, bottom = HEAD_TOP, HEAD_TOP + HEAD_PICTURE + 6
    end
    if facts.title then y = y + Place(fr, Text(fr, "heading", true), x, y, width - x, tostring(facts.title)) + 2 end
    if facts.subtitle and facts.subtitle ~= "" then
        y = y + Place(fr, Text(fr, "muted", true), x, y, width - x, facts.subtitle)
    end
    return math.max(y, bottom)
end

-- An entry with a picture: name and value on one line beside it, the muted line below. Returns the new y.
local function PictureEntry(fr, y, width, row)
    local x = Picture(fr, "picture", y, row)
    local role = row.weak and "muted" or "body"
    local hasSub = row.sub and row.sub ~= ""
    local hasValue = row.value and row.value ~= ""
    local nameY = y + (hasSub and 1 or 9)
    local name = row.name .. (row.tag and ("  |cff888888" .. row.tag .. "|r") or "")
    local bottom = nameY + Place(fr, Text(fr, role, false), x, nameY, width - x - (hasValue and RATE_W + 4 or 0), name)
    if hasValue then Place(fr, Text(fr, role, false, "RIGHT"), width - RATE_W, nameY, RATE_W, row.value) end
    if hasSub then bottom = bottom + 2 + Place(fr, Text(fr, "muted", true), x, bottom + 2, width - x, row.sub) end
    local height = math.max(PICTURE, bottom - y)
    if row.key ~= nil or row.itemId or row.open then EntryButton(fr, y, height, width, row) end
    return y + height + ENTRY_GAP + 2
end

-- A term in its own column and its text wrapped beside it. Returns the new y.
local function TermRow(fr, y, width, row)
    local th = Place(fr, Text(fr, "headingSmall", false), 0, y, TERM_W, row.term)
    local h = Place(fr, Text(fr, "body", true), TERM_W + 4, y, width - TERM_W - 4, row.text)
    return y + math.max(th, h) + ROW_GAP + 2
end

-- Lays out facts = { title =, icon = texture | portrait = {key =, kind =}, subtitle =, sections = { {title =,
-- rows = {...}} } } in fr (from D.Frame); title, subtitle and intro (text above the sections) are optional. Rows: { label =, value = } |
-- { entry = true, name =, value =, sub =, tag =, weak =, icon =, key = | itemId = | open = {type, id} } |
-- { note = } | { stack = { {v =, color =} } } | { columns = values, opts =, height = } (Charts.Columns) |
-- { term =, text = } (text wrapped beside the term). An entry with picture = texture or portrait = {key =,
-- kind =} shows a large framed picture with name and sub beside it. Label rows and entries without a
-- picture take bar = { value, max, target, color } for a progress bar below them. Shift-click links
-- an item, spell or quest entry in chat, Ctrl-click shows an item in the dressing room.
function D.Render(fr, facts)
    for _, pool in pairs(fr.pools) do
        for _, x in ipairs(pool) do
            x:Hide()
            x.row = nil
        end
    end
    for kind in pairs(fr.used) do
        fr.used[kind] = 0
    end
    local width = fr.width
    local y = Heading(fr, width, facts)
    if facts.intro and facts.intro ~= "" then y = y + Place(fr, Text(fr, "body", true), 0, y, width, facts.intro) end
    for _, section in ipairs(facts.sections) do
        if y > 0 then y = y + SECTION_GAP end
        y = y + Place(fr, Text(fr, "headingSmall", false), 0, y, width, section.title) + 2
        Rule(fr, y, width)
        y = y + 5
        for _, row in ipairs(section.rows) do
            if row.picture or row.portrait then
                y = PictureEntry(fr, y, width, row)
            elseif row.term then
                y = TermRow(fr, y, width, row)
            elseif row.entry then
                local top = y
                local role = row.weak and "muted" or "body"
                local icon = row.icon and ("|T" .. row.icon .. ":16:16:0:0|t ") or ""
                local name = icon .. row.name .. (row.tag and ("  |cff888888" .. row.tag .. "|r") or "")
                local nh = Place(fr, Text(fr, role, false), 0, y, width - RATE_W - 4, name)
                local vh = Place(fr, Text(fr, role, false, "RIGHT"), width - RATE_W, y, RATE_W, row.value)
                y = y + math.max(nh, vh)
                if row.sub and row.sub ~= "" then
                    y = y + 1 + Place(fr, Text(fr, "muted", true), 8, y + 1, width - 8, row.sub)
                end
                y = Bar(fr, y, row.bar)
                if row.key ~= nil or row.itemId or row.open then EntryButton(fr, top, y - top, width, row) end
                y = y + ENTRY_GAP
            elseif row.note then
                y = y + Place(fr, Text(fr, "muted", true), 0, y, width, row.note) + ROW_GAP
            elseif row.stack then
                Chart(fr, "stack", y + 2):Set(row.stack)
                y = y + 2 + STACK_H + ROW_GAP + 2
            elseif row.columns then
                local h = row.height or 40
                local c = Chart(fr, "columns", y + 2)
                c.h = h
                c:SetHeight(h)
                c:Set(row.columns, row.opts)
                y = y + 2 + h + AXIS_LABELS + ROW_GAP
            else
                local lh = Place(fr, Text(fr, "muted", false), 0, y, LABEL_W, row.label)
                local vh = Place(fr, Text(fr, "body", true, "RIGHT"), LABEL_W + 4, y, width - LABEL_W - 4, row.value)
                y = Bar(fr, y + math.max(lh, vh), row.bar) + ROW_GAP
            end
        end
    end
    fr.height = math.max(10, y + 4)
    fr.child:SetHeight(fr.height)
    if fr.scroll then fr.scroll:SetVerticalScroll(0) end
    return fr
end

-- A page tab (renderer Custom[name]) showing facts on the left page: build(id, layer) -> facts.
function D.Tab(build)
    return function(parent)
        local fr = CreateFrame("Frame", nil, parent)
        fr:SetAllPoints(parent)
        fr.facts = D.Frame(fr, P.CONTENT_W)
        function fr:Update(id, layer) D.Render(self.facts, build(id, layer)) end
        return fr
    end
end

-- Facts in the side panel (pages that use the whole book).
function D.Show(facts)
    local fr = P.ShowPanel("details", function(parent) return D.Frame(parent, P.PANEL_W) end)
    D.Render(fr, facts)
    P.details = facts
    return fr
end

local function RedrawPortraits(fr, kind)
    for i = 1, fr.used[kind] do
        local p = fr.pools[kind][i]
        if p.portrait then DrawPicture(p) end
    end
end

-- New NPC portraits (UI/Portraits.lua) replace the kind icons of the pictures on screen.
ns.On("PORTRAITS", function()
    for _, fr in ipairs(frames) do
        if fr:IsVisible() then
            RedrawPortraits(fr, "head")
            RedrawPortraits(fr, "picture")
        end
    end
end)

return D
