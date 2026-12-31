local _, ns = ...

-- The right-click menu of everything that stands for an item, source, zone, spell or faction: table rows, entries in
-- facts, the picture of a page. It is the same everywhere: open the page, show on the map, go there, goal,
-- wishlist, link.
local L = ns.L
local W = ns.Widgets
local P = ns.Page
local M = {}
ns.RowMenu = M

local anchor -- an invisible point at the mouse the menu hangs on

local function PostLink(link)
    if not (ChatEdit_InsertLink and ChatEdit_InsertLink(link)) then ns.Luck.Post(link) end
end

local function Goal(id)
    if ns.Farm.HasGoal(id) then
        return L["Remove goal"], function() ns.GoalDialog.Remove(id) end
    end
    return L["Create goal"], function() ns.GoalDialog.Open(id) end
end

-- What a kind of thing offers besides its page and its link; add(label, fn).
local EXTRA = {}

function EXTRA.item(add, id)
    add(L["Show on map"], function() ns.MapPins.ShowItem(id, true) end)
    add(L["Take me there"], function() ns.Nav.Goto(tostring(id)) end)
    if ns.FarmingOn() then add(Goal(id)) end
    add(ns.PageWishlist.ToggleLabel(id), function() ns.Wishlist.Toggle(id) end)
    if not ns.SelfFound() and not ns.AH.LeftToAddon() then add(L["Scan AH"], function() ns.AH.SearchNow(id) end) end
end

function EXTRA.source(add, key)
    add(L["Show on map"], function() ns.MapPins.ShowSource(key, true) end)
    add(L["Take me there"], function() ns.Nav.GotoSource(key) end)
end
EXTRA.object = EXTRA.source

-- The menu's entries for kind ("item", "source", ...) and id; open = what "Open page" does (default: the page of the
-- target), rate = { itemId, key } of a drop that can be posted to chat.
function M.Entries(kind, id, open, rate)
    local list = {}
    local function add(label, fn) list[#list + 1] = { label = label, fn = fn } end
    add(L["Open page"], open or function() P.Show({ type = kind, id = id }) end)
    if EXTRA[kind] then EXTRA[kind](add, id) end
    if rate then add(L["Post drop rate to chat"], function() ns.Luck.Post(ns.Luck.ChatRate(rate[1], rate[2])) end) end
    local link = W.ChatLink(kind, id)
    if link then add(L["Link in chat"], function() PostLink(link) end) end
    return list
end

function M.Show(kind, id, open, rate)
    if kind == nil or id == nil then return end
    if not anchor then
        anchor = CreateFrame("Frame", nil, P.Frame())
        anchor:SetSize(1, 1)
    end
    W.ClosePopup()
    local x, y = 0, 0
    if GetCursorPosition then
        local scale = anchor:GetEffectiveScale()
        x, y = GetCursorPosition()
        x, y = x / scale, y / scale
    end
    anchor:ClearAllPoints()
    anchor:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x, y)
    if GameTooltip then GameTooltip:Hide() end
    W.Menu(anchor, M.Entries(kind, id, open, rate))
end

-- The menu of table row r on `page`: what the row stands for, its page as the renderer opens it.
function M.ForRow(r, page, renderer)
    local kind, id = P.RowTarget(r, page)
    local rate = r.lo and r.mine and type(r.itemId) == "number" and { r.itemId, r.key } or nil
    M.Show(kind, id, renderer.Open and function() renderer.Open(r) end, rate)
end

return M
