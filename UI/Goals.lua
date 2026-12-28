local _, ns = ...

-- Farming goals from the item list and the item page: one button that reads "Create goal", or "Remove
-- goal" while the item has one (G.Button), and the dialog that creates a goal (G.Open): the item, the
-- amount wanted and what reaching it takes (best place, drop chance, estimated time), updated while the
-- amount is typed. Any number of items can have a goal at the same time (db.farm.goals).
local L = ns.L
local W = ns.Widgets
local G = {}
ns.GoalDialog = G

local DEFAULT_TARGET = 20
local WIDTH, HEIGHT = 400, 290
local LABEL_W = 120
local FACTS = { "have", "needed", "place", "chance", "time" }
local FACT_LABEL = {
    have = L["You have"],
    needed = L["Still needed"],
    place = L["Best farm"],
    chance = L["Drop chance"],
    time = L["Estimated time"],
}

local buttons = {}
local dlg

-- ---------------------------------------------------------------- button

local function Measure(b, text)
    b:SetText(text)
    local fs = b:GetFontString()
    local w = fs and tonumber(fs:GetStringWidth()) or 0
    return math.ceil(w) + 24
end

local function UpdateButton(b)
    -- as wide as the longer label, so the row of actions does not move when the label changes
    -- (the font may not have loaded when the button was made)
    b.flowWidth = math.max(b.flowWidth, Measure(b, L["Create goal"]), Measure(b, L["Remove goal"]))
    b:SetWidth(b.flowWidth)
    b:SetText(ns.Farm.HasGoal(b.itemOf()) and L["Remove goal"] or L["Create goal"])
end

function G.Remove(itemId)
    ns.Farm.ClearGoal(itemId)
    ns.Print(string.format(L["goal removed: %s"], ns.ItemName(itemId, true)))
end

-- A button for a page's row of actions (Page `widget` action); itemOf() gives the item it acts on (nil
-- while nothing is selected). b:Update() sets its label; done for every button on GOALS_CHANGED.
function G.Button(parent, itemOf)
    local b = W.Button(parent, L["Create goal"], 100)
    b.itemOf = itemOf
    b.flowWidth = 100
    b.Update = UpdateButton
    b:SetScript("OnClick", function(self)
        local id = self.itemOf()
        if not id then
            ns.Print(L["select an item first"])
        elseif ns.Farm.HasGoal(id) then
            G.Remove(id)
        else
            G.Open(id)
        end
    end)
    buttons[#buttons + 1] = b
    return b
end

-- ---------------------------------------------------------------- dialog

local function Target()
    local n = tonumber(dlg.amount:GetText())
    return n and n >= 1 and math.floor(n) or nil
end

local function TimeText(minutes)
    if minutes == 0 then return "|cff00ff00" .. L["reached"] .. "|r" end
    return ns.Duration(minutes)
end

local function UpdateFacts()
    local id, target = dlg.itemId, Target()
    local have, minutes, best = ns.Farm.Estimate(id, target or 0, dlg.best)
    local v = dlg.values
    v.have:SetText(tostring(have))
    v.needed:SetText(target and tostring(math.max(0, target - have)) or "-")
    if best then
        v.place:SetText(ns.Nav.Label(best))
        v.chance:SetText(string.format("%s  |cff888888(%d / %d)|r", ns.Pct(best.rate), best.d, best.n))
    else
        v.place:SetText("|cff888888" .. L["no drops recorded yet"] .. "|r")
        v.chance:SetText("-")
    end
    v.time:SetText(target and TimeText(minutes) or "-")
    dlg.confirm:SetEnabled(target ~= nil)
end

local function Confirm()
    local target = Target()
    if not (target and dlg.itemId) then return end
    ns.Farm.SetGoal(dlg.itemId, target)
    dlg:Hide()
end

local function FactRow(key, y)
    local label = dlg:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", 24, y)
    label:SetWidth(LABEL_W)
    label:SetJustifyH("LEFT")
    label:SetText(FACT_LABEL[key])
    local value = dlg:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    value:SetPoint("TOPLEFT", 24 + LABEL_W, y)
    value:SetPoint("RIGHT", dlg, "RIGHT", -24, 0)
    value:SetJustifyH("LEFT")
    value:SetWordWrap(false)
    dlg.values[key] = value
end

local function Create()
    dlg = W.Window("WorldCodexGoalFrame", "WorldCodex - " .. L["Create goal"], WIDTH, HEIGHT)
    dlg.itemId = false
    dlg.best = false
    dlg.icon = W.Picture(dlg, 36)
    dlg.icon:SetPoint("TOPLEFT", 24, -42)
    dlg.icon:EnableMouse(true)
    dlg.icon:SetScript("OnEnter", function(self)
        if not dlg.itemId then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetHyperlink("item:" .. dlg.itemId)
        GameTooltip:Show()
    end)
    dlg.icon:SetScript("OnLeave", function() GameTooltip:Hide() end)
    dlg.icon:SetScript("OnMouseUp", function()
        if dlg.itemId then W.LinkInChat("item", dlg.itemId) end
    end)
    dlg.name = dlg:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    dlg.name:SetPoint("LEFT", dlg.icon, "RIGHT", W.PICTURE_GAP, 0)
    dlg.name:SetPoint("RIGHT", dlg, "RIGHT", -24, 0)
    dlg.name:SetJustifyH("LEFT")
    dlg.name:SetWordWrap(false)

    local label = dlg:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("TOPLEFT", 24, -96)
    label:SetText(L["Amount you want"])
    dlg.amount = W.Input(dlg, 70)
    dlg.amount:SetPoint("LEFT", label, "RIGHT", 14, 0)
    dlg.amount:SetNumeric(true)
    dlg.amount:SetMaxLetters(5)
    dlg.amount:SetScript("OnTextChanged", UpdateFacts)
    dlg.amount:SetScript("OnEnterPressed", Confirm)

    dlg.values = {}
    for i, key in ipairs(FACTS) do
        FactRow(key, -126 - (i - 1) * 20)
    end

    dlg.confirm = W.Button(dlg, L["Create goal"], 130, Confirm)
    dlg.confirm:SetPoint("BOTTOMRIGHT", dlg, "BOTTOM", -4, 16)
    local cancel = W.Button(dlg, L["Cancel"], 130, function() dlg:Hide() end)
    cancel:SetPoint("BOTTOMLEFT", dlg, "BOTTOM", 4, 16)
end

-- Opens the dialog for an item (an item that has a goal opens with its target).
function G.Open(itemId)
    if type(itemId) ~= "number" then return end
    if not dlg then Create() end
    dlg.itemId = itemId
    -- the best source does not depend on the amount: ranked once, not on every key press
    dlg.best = ns.Nav.Best(itemId) or false
    ns.Charts.SetIcon(dlg.icon.tex, ns.ItemIcon(itemId))
    dlg.icon:SetStyle(ns.ItemQuality(itemId))
    dlg.name:SetText(ns.ItemName(itemId, true))
    local goal = ns.db.farm.goals[itemId]
    local target = DEFAULT_TARGET
    if goal then
        target = goal.target
    elseif ns.Farm.Count(itemId) >= DEFAULT_TARGET then
        -- already has that many: suggest that many more
        target = ns.Farm.Count(itemId) + DEFAULT_TARGET
    end
    dlg:Show()
    dlg.amount:SetText(tostring(target))
    UpdateFacts()
    dlg.amount:SetFocus()
    dlg.amount:HighlightText()
end

function G.Shown() return dlg ~= nil and dlg:IsShown() and dlg.itemId or nil end

ns.On("GOALS_CHANGED", function()
    for _, b in ipairs(buttons) do
        if b:IsShown() then b:Update() end
    end
end)

return G
