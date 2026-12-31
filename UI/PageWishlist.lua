local _, ns = ...

-- The wishlist section (Wishlist.lua): gear per slot on the left page, everything else per item class on the right
-- one. Items are dragged to another place in their group; a click opens the item on the right page, over the lists
-- there, until "Close". Also the star in an item page's heading (PW.Star).
local L = ns.L
local W, P, C = ns.Widgets, ns.Page, ns.Charts
local WL = ns.Wishlist
local PW = {}
ns.PageWishlist = PW

local ROW_H, PICTURE = 36, 28
local HEAD_H, GROUP_GAP = 24, 12
local TEXT_X = W.PICTURE_X + PICTURE + W.PICTURE_GAP
local MARKER_H = 3

local dragging = false -- the list an item is dragged in
local ghost -- the picture at the mouse while dragging

-- ---------------------------------------------------------------- dragging

-- The cursor in the units of `frame`, from the bottom left of the screen.
local function Cursor(frame)
    local x, y = GetCursorPosition()
    local scale = frame:GetEffectiveScale()
    return x / scale, y / scale
end

-- The row of the dragged item's group it would be put before at the mouse (nil = behind the last one).
local function DropTarget(list)
    local top = list.child:GetTop()
    if not top then return list.drag end
    local _, y = Cursor(list.child)
    local depth = top - y
    for _, row in ipairs(list.drag.group) do
        if row ~= list.drag and depth < row.y + ROW_H / 2 then return row end
    end
    return nil
end

local function TrackDrag(list)
    local group, target = list.drag.group, DropTarget(list)
    local y = target and target.y or group[#group].y + ROW_H
    list.marker:ClearAllPoints()
    list.marker:SetPoint("TOPLEFT", list.child, "TOPLEFT", 0, -(y - 2))
    list.marker:Show()
    ghost:ClearAllPoints()
    ghost:SetPoint("CENTER", UIParent, "BOTTOMLEFT", Cursor(UIParent))
end

local function EndDrag(list)
    if not list.drag then return end
    list.drag:SetAlpha(1)
    list.drag, dragging = false, false
    list:SetScript("OnUpdate", nil)
    list.marker:Hide()
    ghost:Hide()
end

local function StartDrag(row)
    if not GetCursorPosition then return end
    local list = row.list
    if not ghost then
        ghost = W.PlainPicture(UIParent, PICTURE)
        ghost:SetFrameStrata("TOOLTIP")
    end
    C.SetIcon(ghost.tex, ns.ItemIcon(row.itemId))
    list.drag, dragging = row, list
    row:SetAlpha(0.35)
    if GameTooltip then GameTooltip:Hide() end
    TrackDrag(list)
    ghost:Show()
    list:SetScript("OnUpdate", TrackDrag)
end

local function StopDrag(row)
    local list = row.list
    if list.drag ~= row then return end
    local target = DropTarget(list)
    EndDrag(list)
    WL.Move(row.itemId, target and target.itemId)
end

-- ---------------------------------------------------------------- rows

local function OnClick(row, button)
    local id = row.itemId
    if button == "RightButton" then return ns.RowMenu.Show("item", id) end
    if W.TryOn(id) or W.LinkInChat("item", id) or P.Clicked() then return end
    P.Show({ type = "item", id = id }, "list")
end

local function OnEnter(row)
    row.hover:Show()
    if dragging or not GameTooltip then return end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetHyperlink("item:" .. row.itemId)
    GameTooltip:Show()
end

local function OnLeave(row)
    row.hover:Hide()
    if GameTooltip then GameTooltip:Hide() end
end

local function Background(row, color)
    local tex = row:CreateTexture(nil, "BACKGROUND")
    tex:SetAllPoints(row)
    W.Color(tex, color[1], color[2], color[3], color[4])
    tex:Hide()
    return tex
end

local function NewRow(list)
    local row = CreateFrame("Button", nil, list.child)
    row:SetSize(list.width, ROW_H)
    row.list, row.itemId, row.group, row.y = list, false, false, 0
    row.hover, row.mark = Background(row, W.PAPER.hover), Background(row, W.PAPER.select)
    row.picture = W.Picture(row, PICTURE)
    row.picture:SetPoint("LEFT", W.PICTURE_X, 0)
    row.name, row.sub = W.Text(row, "body"), W.Text(row, "muted")
    row.name:SetPoint("TOPLEFT", TEXT_X, -4)
    row.sub:SetPoint("TOPLEFT", TEXT_X, -20)
    for _, fs in ipairs({ row.name, row.sub }) do
        fs:SetWidth(list.width - TEXT_X)
        fs:SetWordWrap(false)
    end
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:RegisterForDrag("LeftButton")
    row:SetScript("OnClick", OnClick)
    row:SetScript("OnEnter", OnEnter)
    row:SetScript("OnLeave", OnLeave)
    row:SetScript("OnDragStart", StartDrag)
    row:SetScript("OnDragStop", StopDrag)
    return row
end

local function NewHeading(list)
    local head = CreateFrame("Frame", nil, list.child)
    head:SetSize(list.width, HEAD_H)
    head.text = W.Text(head, "headingSmall")
    head.text:SetPoint("TOPLEFT", 0, -2)
    local rule, c = head:CreateTexture(nil, "ARTWORK"), W.PAPER.tick
    W.Color(rule, c[1], c[2], c[3], 0.35)
    rule:SetPoint("BOTTOMLEFT", 0, 3)
    rule:SetSize(list.width, 1)
    return head
end

-- "Cloth · item level 20 · Hogger (12%)": what is known of the item and its surest source.
local function SubText(id)
    local level = ns.Store.ItemFact(id, "il")
    local text = P.ItemType({}, id)
    if level and level > 1 then text = P.Joined(text, string.format(L["item level %d"], level)) end
    local best = ns.Lookup.ItemModel(id, "all").best
    return P.Joined(text, best and string.format("%s (%s)", ns.Nav.Label(best), P.RateText(best)) or "")
end

local function FillRow(row, id)
    row.itemId = id
    C.SetIcon(row.picture.tex, ns.ItemIcon(id))
    row.picture:SetStyle(ns.ItemQuality(id))
    row.name:SetText(W.Ink(ns.ItemName(id, true)))
    row.sub:SetText(W.Ink(SubText(id)))
end

-- ---------------------------------------------------------------- list

-- The next frame of a pool, placed `y` below the list's top.
local function Take(list, pool, make, y)
    pool.used = pool.used + 1
    local fr = pool[pool.used]
    if not fr then
        fr = make(list)
        pool[pool.used] = fr
    end
    fr:ClearAllPoints()
    fr:SetPoint("TOPLEFT", list.child, "TOPLEFT", 0, -y)
    fr:Show()
    return fr
end

-- Shows groups (WL.Gear / WL.Others), or the text `empty` when there are none.
local function Render(list, groups, empty)
    EndDrag(list)
    for _, pool in ipairs({ list.rows, list.heads }) do
        for _, fr in ipairs(pool) do
            fr:Hide()
        end
        pool.used = 0
    end
    local y = 0
    for _, g in ipairs(groups) do
        Take(list, list.heads, NewHeading, y).text:SetText(W.Ink(g.label))
        y = y + HEAD_H
        local rows = {}
        for i, id in ipairs(g.items) do
            local row = Take(list, list.rows, NewRow, y)
            row.group, row.y = rows, y
            rows[i] = row
            FillRow(row, id)
            y = y + ROW_H
        end
        y = y + GROUP_GAP
    end
    list.child:SetHeight(math.max(10, y))
    list.empty:SetText(W.Ink(empty))
    list.empty:SetShown(#groups == 0)
end

-- Marks the item on the right page.
local function Mark(list, page)
    for _, row in ipairs(list.rows) do
        row.mark:SetShown(page and page.type == "item" and page.id == row.itemId or false)
    end
end

local function NewList(parent, width)
    local list = CreateFrame("Frame", nil, parent)
    list:SetAllPoints(parent)
    list.width = width - W.SCROLLBAR - 6
    list.scroll = CreateFrame("ScrollFrame", nil, list, "UIPanelScrollFrameTemplate")
    list.scroll:SetPoint("TOPLEFT", 0, 0)
    list.scroll:SetPoint("BOTTOMRIGHT", -W.SCROLLBAR, 0)
    list.child = CreateFrame("Frame", nil, list.scroll)
    list.child:SetSize(list.width, 10)
    list.scroll:SetScrollChild(list.child)
    -- above the rows, which are frames of their own
    local over = CreateFrame("Frame", nil, list.child)
    over:SetAllPoints(list.child)
    over:SetFrameLevel(list.child:GetFrameLevel() + 10)
    list.marker = over:CreateTexture(nil, "OVERLAY")
    list.marker:SetSize(list.width, MARKER_H)
    local c = W.PAPER.select
    W.Color(list.marker, c[1], c[2], c[3], 0.9)
    list.marker:Hide()
    list.empty = W.Text(list, "bodyLarge")
    list.empty:SetPoint("TOPLEFT", 0, -4)
    list.empty:SetWidth(list.width)
    list.rows, list.heads = { used = 0 }, { used = 0 }
    list.drag = false
    list:SetScript("OnHide", EndDrag)
    return list
end

-- ---------------------------------------------------------------- page

local R = { noLayers = true, live = false, closeLabel = L["Close"], Custom = {}, Columns = {} }

function R.index() return true end

function R.Header()
    return {
        icon = "Interface\\Icons\\INV_Misc_Note_02",
        title = L["Wishlist"],
        sub = string.format(L["%d items · drag an item to change its place"], WL.Count()),
    }
end

function R.Tabs() return { { id = "wishlist", label = L["Wishlist"], custom = "wishlist", solo = true } } end

function R.Custom.wishlist(parent)
    local list = NewList(parent, P.CONTENT_W)
    list.facts = list -- UI/Page.lua keeps the position of facts.scroll
    list.Mark = Mark
    function list:Update()
        Render(self, WL.Gear(), L["No gear on your wishlist yet. Click the star on an item's page to add it."])
    end
    PW.gear = list
    return list
end

function R.Select()
    PW.others = P.ShowPanel("wishlist", function(parent) return NewList(parent, P.PANEL_W) end)
    Render(PW.others, WL.Others(), L["Trade goods, recipes and everything else you do not wear is listed here."])
end

P.Register("wishlist", R)

local function Shown()
    local page = P.List()
    return page and page.type == "wishlist"
end

ns.On("WISHLIST_CHANGED", function()
    if Shown() then P.RefreshList() end
end)

-- Names of items the client loads while they are listed.
local waiting = false
local function RefreshSoon()
    waiting = true
    ns.After(0.5, function()
        waiting = false
        if dragging then return RefreshSoon() end
        if Shown() then P.RefreshList() end
    end)
end
ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function(itemId, success)
    if success ~= false and not waiting and Shown() and WL.Has(itemId) then RefreshSoon() end
end)

-- ---------------------------------------------------------------- star

local STAR_ON, STAR_OFF = "auctionhouse-icon-favorite", "auctionhouse-icon-favorite-off"
-- the raid target star, greyed out while off, for clients without the auction house's stars
local STAR_FILE = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_1"

local function StarTooltip(star)
    if not GameTooltip then return end
    GameTooltip:SetOwner(star, "ANCHOR_RIGHT")
    GameTooltip:AddLine(PW.ToggleLabel(star.itemId), 1, 1, 1)
    GameTooltip:Show()
end

local function DrawStar(star)
    local on = star.itemId and WL.Has(star.itemId) or false
    star.on = on
    if W.HasAtlas(STAR_ON) and W.HasAtlas(STAR_OFF) then
        star.tex:SetAtlas(on and STAR_ON or STAR_OFF, false)
    else
        star.tex:SetTexture(STAR_FILE)
        star.tex:SetDesaturated(not on)
        star.tex:SetAlpha(on and 1 or 0.45)
    end
end

function PW.ToggleLabel(id) return WL.Has(id) and L["Remove from wishlist"] or L["Add to wishlist"] end

-- The star that puts an item on the wishlist or takes it off; star:SetItem(id | false) shows or hides it.
function PW.Star(parent, size)
    local star = CreateFrame("Button", nil, parent)
    star:SetSize(size, size)
    star.itemId, star.on = false, false
    star.tex = star:CreateTexture(nil, "ARTWORK")
    star.tex:SetAllPoints(star)
    function star:SetItem(id)
        self.itemId = id
        self:SetShown(id and true or false)
        DrawStar(self)
    end
    star:SetScript("OnClick", function(self)
        WL.Toggle(self.itemId)
        StarTooltip(self)
    end)
    star:SetScript("OnEnter", StarTooltip)
    star:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
    ns.On("WISHLIST_CHANGED", function() DrawStar(star) end)
    return star
end

return PW
