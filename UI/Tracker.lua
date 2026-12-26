local _, ns = ...

-- Small frame with active goals (one clickable row each) and the current session's gold per hour.
-- Left-click a goal: show its page. Right-click a goal: remove it. Drag anywhere (rows included) to move
-- it; the place is kept (Widgets.KeepPosition, /wcx frames reset). By default it stands left of the
-- client's quest tracker, which fills the right edge of the screen. The close button switches it off
-- (settings.tracker, the same as the option); the options or /wcx tracker show bring it back.
local L = ns.L
local W = ns.Widgets
local T = {}
ns.Tracker = T

local ROW_H = 16
local TITLE_H = 16
local DEFAULT_POS = { "TOPRIGHT", "TOPRIGHT", -300, -230 }
local f
local rows = {}
local draggedAt = 0 -- GetTime() of the last drag: the click that ends a drag is no click

local function DragStart() W.Moving(f) end
local function DragStop()
    W.Moved(f)
    draggedAt = GetTime()
end

-- Shows or hides the tracker for good (settings.tracker), as the option does.
function T.SetShown(on)
    ns.db.settings.tracker = on and true or false
    ns.Fire("SETTINGS_CHANGED", "tracker", ns.db.settings.tracker)
    if on then
        ns.Print(L["goal tracker shown"])
    else
        ns.Print(L["goal tracker hidden - show it again in the options or with /worldcodex tracker show"])
    end
end

local function Row(i)
    local r = rows[i]
    if r then return r end
    r = CreateFrame("Button", nil, f)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 8, -6 - TITLE_H - (i - 1) * ROW_H)
    r:SetPoint("RIGHT", f, "RIGHT", -8, 0)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local hl = r:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    W.Color(hl, 1, 1, 1, 0.08)
    r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.text:SetPoint("LEFT", 2, 0)
    r.text:SetPoint("RIGHT", -2, 0)
    r.text:SetJustifyH("LEFT")
    r.text:SetWordWrap(false)
    r:RegisterForDrag("LeftButton")
    r:SetScript("OnDragStart", DragStart)
    r:SetScript("OnDragStop", DragStop)
    r:SetScript("OnClick", function(self, button)
        if GetTime() - draggedAt < 0.3 then return end
        if not self.itemId then
            if button == "RightButton" then ns.Browser.Toggle("farming") end
            return
        end
        if button == "RightButton" then
            ns.Farm.ClearGoal(self.itemId)
            ns.Print(string.format(L["goal removed: %s"], ns.ItemName(self.itemId, true)))
        elseif not W.LinkInChat("item", self.itemId) then
            if ns.Page then
                ns.Page.Show({ type = "item", id = self.itemId })
            else
                ns.Browser.ShowItem(self.itemId)
            end
        end
    end)
    r:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        if self.itemId then
            GameTooltip:SetHyperlink("item:" .. self.itemId)
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine(L["Left-click: details, right-click: remove goal"], 0.6, 0.8, 1)
        else
            GameTooltip:AddLine(L["Right-click: farming overview"], 0.6, 0.8, 1)
        end
        GameTooltip:AddLine(L["Drag to move"], 0.6, 0.8, 1)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    rows[i] = r
    return r
end

local function Create()
    f = CreateFrame("Frame", "WorldCodexTrackerFrame", UIParent, W.BACKDROP_TEMPLATE)
    f:SetSize(240, 40)
    W.ApplyBackdrop(f, 0.6)
    W.KeepPosition(f, "tracker", DEFAULT_POS)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", DragStart)
    f:SetScript("OnDragStop", DragStop)
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    title:SetPoint("TOPLEFT", 10, -6)
    title:SetText("WorldCodex - " .. L["Goals"])
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetSize(20, 20)
    close:SetPoint("TOPRIGHT", 1, 1)
    close:SetScript("OnClick", function() T.SetShown(false) end)
    close:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine(L["Hide goal tracker"])
        GameTooltip:AddLine(L["Show it again in the options or with /worldcodex tracker show"], 0.6, 0.8, 1, true)
        GameTooltip:Show()
    end)
    close:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

function T.Update()
    local s = ns.db and ns.db.settings
    if not s then return end
    local lines = {}
    local ids = {}
    for itemId in pairs(ns.db.farm.goals) do
        ids[#ids + 1] = itemId
    end
    table.sort(ids)
    for _, itemId in ipairs(ids) do
        local have, target, minutes = ns.Farm.GoalProgress(itemId)
        local color = have >= target and "|cff00ff00" or "|cffffffff"
        lines[#lines + 1] = {
            itemId = itemId,
            text = string.format(
                "%s %s%d/%d|r  %s",
                ns.ItemName(itemId, true),
                color,
                have,
                target,
                have >= target and "" or string.format(L["ETA %s"], minutes and ns.Duration(minutes) or "?")
            ),
        }
    end
    local session = ns.Farm.Current()
    if session and session.last - session.start >= 60 then
        lines[#lines + 1] = {
            text = string.format(
                "|cffaaaaaa%s %s/h · %d %s|r",
                L["Session"],
                ns.Coin(ns.Farm.GoldPerHour(session)),
                session.kills,
                L["kills"]
            ),
        }
    end
    if not s.tracker or not ns.FarmingOn() or #lines == 0 then
        if f then f:Hide() end
        return
    end
    if not f then Create() end
    for i, line in ipairs(lines) do
        local r = Row(i)
        r.itemId = line.itemId
        r.text:SetText(line.text)
        r:Show()
    end
    for i = #lines + 1, #rows do
        rows[i]:Hide()
    end
    f:SetHeight(#lines * ROW_H + TITLE_H + 12)
    f:Show()
end

ns.On("DB_READY", function()
    ns.Every(5, T.Update)
    ns.On("GOALS_CHANGED", T.Update)
end)

return T
