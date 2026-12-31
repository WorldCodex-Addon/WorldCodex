local _, ns = ...

-- The wishlist section (Wishlist.lua). The left page is laid out like the client's character panel: a button per
-- equipment slot around the player's character (UI/Dresser.lua), which wears the first item of each slot. The right page
-- lists the items of the selected slot, and below them everything that is not worn per item class. Items are dragged to
-- another place in their group; a click opens the item over the lists, until "Close" or a click on a slot. Also the star
-- in an item page's heading (PW.Star).
local L = ns.L
local W, P, C = ns.Widgets, ns.Page, ns.Charts
local WL = ns.Wishlist
local PW = {}
ns.PageWishlist = PW

local ROW_H, PICTURE = 36, 28
local HEAD_H, NOTE_H, GROUP_GAP = 24, 36, 12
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
    row.hover = Background(row, W.PAPER.hover)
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
    head.hint = W.Text(head, "muted")
    head.hint:SetPoint("TOPRIGHT", 0, -5)
    local rule, c = head:CreateTexture(nil, "ARTWORK"), W.PAPER.tick
    W.Color(rule, c[1], c[2], c[3], 0.35)
    rule:SetPoint("BOTTOMLEFT", 0, 3)
    rule:SetSize(list.width, 1)
    return head
end

local function NewNote(list)
    local note = CreateFrame("Frame", nil, list.child)
    note:SetSize(list.width, NOTE_H)
    note.text = W.Text(note, "muted")
    note.text:SetPoint("TOPLEFT", 0, -2)
    note.text:SetWidth(list.width)
    return note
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

-- Shows groups: { {label, items, note = text shown when it has no items} }.
local function Render(list, groups)
    EndDrag(list)
    for _, pool in ipairs({ list.rows, list.heads, list.notes }) do
        for _, fr in ipairs(pool) do
            fr:Hide()
        end
        pool.used = 0
    end
    local y = 0
    for _, g in ipairs(groups) do
        local head = Take(list, list.heads, NewHeading, y)
        head.text:SetText(W.Ink(g.label))
        head.hint:SetText(#g.items > 1 and L["drag to change the order"] or "")
        y = y + HEAD_H
        if #g.items == 0 then
            Take(list, list.notes, NewNote, y).text:SetText(W.Ink(g.note or ""))
            y = y + NOTE_H
        end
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
    list.rows, list.heads, list.notes = { used = 0 }, { used = 0 }, { used = 0 }
    list.drag = false
    list:SetScript("OnHide", EndDrag)
    return list
end

-- ---------------------------------------------------------------- character panel

local SLOT, STEP, SIDE = 48, 62, 8 -- a slot's icon, the way to the next one, the columns' distance from the edge
local MARGIN = 12 -- around the model
local WEAPON_GAP = 16
local RIM = 4 -- of the selected slot
local BOTTOM = 7 * STEP -- top of the last row: eight slots at each side, the weapons between them
local EMPTY_SLOT = "Interface\\PaperDoll\\UI-Backpack-EmptySlot"

-- The buttons as in the client's character panel: slot (WL.Slots key), the client's name of it, and which of the slot's
-- items it shows (the second finger and trinket show the second choice).
local LEFT = {
    { "INVTYPE_HEAD", "HEADSLOT" },
    { "INVTYPE_NECK", "NECKSLOT" },
    { "INVTYPE_SHOULDER", "SHOULDERSLOT" },
    { "INVTYPE_CLOAK", "BACKSLOT" },
    { "INVTYPE_CHEST", "CHESTSLOT" },
    { "INVTYPE_BODY", "SHIRTSLOT" },
    { "INVTYPE_TABARD", "TABARDSLOT" },
    { "INVTYPE_WRIST", "WRISTSLOT" },
}
local RIGHT = {
    { "INVTYPE_HAND", "HANDSSLOT" },
    { "INVTYPE_WAIST", "WAISTSLOT" },
    { "INVTYPE_LEGS", "LEGSSLOT" },
    { "INVTYPE_FEET", "FEETSLOT" },
    { "INVTYPE_FINGER", "FINGER0SLOT" },
    { "INVTYPE_FINGER", "FINGER1SLOT", 2 },
    { "INVTYPE_TRINKET", "TRINKET0SLOT" },
    { "INVTYPE_TRINKET", "TRINKET1SLOT", 2 },
}
local WEAPONS = {
    { "INVTYPE_WEAPONMAINHAND", "MAINHANDSLOT" },
    { "INVTYPE_WEAPONOFFHAND", "SECONDARYHANDSLOT" },
    { "INVTYPE_RANGED", "RANGEDSLOT" },
}

local chosen = false -- key of the slot the player clicked last in this session

-- The slot whose items are listed: the one clicked, else the first with items.
local function Selected(slots)
    local first
    for _, slot in ipairs(slots) do
        if slot.key == chosen then return slot end
        if not first and #slot.items > 0 then first = slot end
    end
    return first or slots[1]
end

-- The client's picture of an empty slot.
local function EmptyArt(name)
    local read = C_PaperDollInfo and C_PaperDollInfo.GetInventorySlotInfo or GetInventorySlotInfo
    if not read then return EMPTY_SLOT end
    local ok, _, texture = pcall(read, name)
    return ok and texture or EMPTY_SLOT
end

local function OnSlotClick(button, mouse)
    local id = button.itemId
    if id then
        if mouse == "RightButton" then return ns.RowMenu.Show("item", id) end
        if W.TryOn(id) or W.LinkInChat("item", id) then return end
    end
    chosen = button.key
    if P.EntryShown() then return P.CloseEntry() end
    P.RefreshList()
end

local function OnSlotEnter(button)
    if button.itemId then return OnEnter(button) end
    button.hover:Show()
    if not GameTooltip then return end
    GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
    GameTooltip:AddLine(ns.Search.SlotLabel(button.key), 1, 1, 1)
    GameTooltip:Show()
end

local function Rim(button, alpha)
    local tex, c = button:CreateTexture(nil, "BACKGROUND"), W.PAPER.select
    tex:SetPoint("TOPLEFT", -RIM, RIM)
    tex:SetPoint("BOTTOMRIGHT", RIM, -RIM)
    W.Color(tex, c[1], c[2], c[3], alpha)
    tex:Hide()
    return tex
end

local function NewSlot(panel, def, point, x, y)
    local button = CreateFrame("Button", nil, panel)
    button:SetSize(SLOT, SLOT)
    button:SetPoint(point, x, y)
    button.key, button.choice, button.itemId = def[1], def[3] or 1, false
    button.emptyArt = EmptyArt(def[2])
    button.hover, button.mark = Rim(button, 0.4), Rim(button, 0.9)
    button.picture = W.Picture(button, SLOT)
    button.picture:SetPoint("CENTER")
    button.count = button.picture:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    button.count:SetDrawLayer("OVERLAY", 7)
    button.count:SetPoint("BOTTOMRIGHT", -3, 3)
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:SetScript("OnClick", OnSlotClick)
    button:SetScript("OnEnter", OnSlotEnter)
    button:SetScript("OnLeave", OnLeave)
    panel.slots[#panel.slots + 1] = button
end

local function FillSlot(button, slot, selected)
    local id = slot.items[button.choice] or false
    button.itemId = id
    C.SetIcon(button.picture.tex, id and ns.ItemIcon(id) or button.emptyArt)
    -- Empty slots get the grey item border: the square slot art stuck out of the spellbook frame's round corners.
    button.picture:SetStyle(id and ns.ItemQuality(id) or 0)
    button.count:SetText(button.choice == 1 and #slot.items > 1 and #slot.items or "")
    button.mark:SetShown(selected)
end

local function NewPanel(parent)
    local panel = CreateFrame("Frame", nil, parent)
    panel:SetAllPoints(parent)
    panel.slots = {}
    for i, def in ipairs(LEFT) do
        NewSlot(panel, def, "TOPLEFT", SIDE, -(i - 1) * STEP)
    end
    for i, def in ipairs(RIGHT) do
        NewSlot(panel, def, "TOPRIGHT", -SIDE, -(i - 1) * STEP)
    end
    for i, def in ipairs(WEAPONS) do
        NewSlot(panel, def, "TOP", (i - 2) * (SLOT + WEAPON_GAP), -BOTTOM)
    end
    panel.dresser = ns.Dresser.New(panel) or false
    if panel.dresser then
        panel.dresser:SetPoint("TOPLEFT", SIDE + SLOT + MARGIN, 0)
        panel.dresser:SetPoint("TOPRIGHT", -(SIDE + SLOT + MARGIN), 0)
        panel.dresser:SetHeight(BOTTOM - MARGIN)
        panel.dresser:Show()
    end
    return panel
end

-- ---------------------------------------------------------------- page

local R = { noLayers = true, live = false, closeLabel = L["Close"], Custom = {}, Columns = {} }

function R.index() return true end

function R.Header()
    return {
        icon = "Interface\\Icons\\INV_Misc_Note_02",
        title = L["Wishlist"],
        sub = string.format(L["%d items · your character wears the first of each slot"], WL.Count()),
    }
end

function R.Tabs() return { { id = "wishlist", label = L["Wishlist"], custom = "wishlist", solo = true } } end

function R.Custom.wishlist(parent)
    local panel = NewPanel(parent)
    function panel:Update()
        local slots, byKey = WL.Slots(), {}
        for _, slot in ipairs(slots) do
            byKey[slot.key] = slot
        end
        local selected = Selected(slots)
        for _, button in ipairs(self.slots) do
            FillSlot(button, byKey[button.key], button.key == selected.key)
        end
        if self.dresser then self.dresser:Wear(WL.Outfit(slots)) end
    end
    PW.panel = panel
    return panel
end

function R.Select()
    PW.list = P.ShowPanel("wishlist", function(parent) return NewList(parent, P.PANEL_W) end)
    local slot, groups = Selected(WL.Slots()), WL.Others()
    if #groups == 0 then
        local note = L["Trade goods, recipes and everything else you do not wear is listed here."]
        groups[1] = { label = L["Other"], items = {}, note = note }
    end
    slot.note = L["Nothing for this slot yet. Click the star on an item's page to add it."]
    table.insert(groups, 1, slot)
    Render(PW.list, groups)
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
