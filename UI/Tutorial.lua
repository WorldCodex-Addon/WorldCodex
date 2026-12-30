local _, ns = ...

-- Tutorial badges, as the client's own windows have them: a round "i" button at a window's top left corner puts an
-- "i" badge on each of its parts, pointing at a badge shows what the part is for. The main window's badges appear by
-- themselves the first time a new player opens it, the export window's (how to upload) likewise; a hint at the
-- minimap button after the first login leads to the window. /worldcodex tutorial shows the main window's again.
-- Everything here is made of own frames with the client's art: HelpTip and HelpPlate keep shared frames which
-- an addon would taint.
local L = ns.L
local W = ns.Widgets
local T = {}
ns.Tutorial = T

local DELAY = 4 -- seconds after login, when the loading screen is gone
local SETTLE = 0.5 -- seconds after a window opened
local RETRY = 5 -- in combat: asked again
local MAIN_SIZE, BADGE_SIZE = 46, 40
local TEXT_W, TEXT_PAD = 250, 16
local BOX_PAD = 4
local GOLD = { 1, 0.82, 0 }
-- above the window's border and title, which lie on high levels of their own
local MAIN_LEVEL = 600
local BOX_BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
}

-- The "i" in its ring, with the proportions of the client's help button (64 px: "i" 46, ring 64 at 12/-13).
local function Badge(parent, size)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(size, size)
    local full = size * 64 / 46
    local art = W.Art("Interface\\Common\\help-i")
    if art then
        local icon = b:CreateTexture(nil, "ARTWORK")
        icon:SetAllPoints()
        W.SetArt(icon, art)
    else
        local text = b:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
        text:SetPoint("CENTER")
        text:SetText("i")
    end
    local ring = b:CreateTexture(nil, "OVERLAY")
    ring:SetSize(full, full)
    ring:SetPoint("CENTER", full * 12 / 64, -full * 13 / 64)
    ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    return b
end

local function Bubble(parent)
    local bubble = W.GlowBox(parent)
    bubble.text = bubble:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    bubble.text:SetPoint("TOPLEFT", TEXT_PAD, -TEXT_PAD)
    bubble.text:SetWidth(TEXT_W)
    bubble.text:SetJustifyH("LEFT")
    bubble.text:SetSpacing(2)
    return bubble
end

local PLACES = {
    right = { "LEFT", "RIGHT", 10, 0 },
    left = { "RIGHT", "LEFT", -10, 0 },
    below = { "TOP", "BOTTOM", 0, -8 },
    above = { "BOTTOM", "TOP", 0, 8 },
}

local function Say(bubble, text, anchor, side)
    local place = PLACES[side]
    bubble:ClearAllPoints()
    bubble:SetPoint(place[1], anchor, place[2], place[3], place[4])
    bubble:Show() -- hidden text has no height on some clients
    bubble.text:SetText(text)
    bubble:SetSize(TEXT_W + 2 * TEXT_PAD, bubble.text:GetStringHeight() + 2 * TEXT_PAD)
end

-- ---------------------------------------------------------------- what the badges say

-- { { id, text, target = frame, to = frame at the other end (default target), side = where the text goes } }
local STEPS = {}

function STEPS.book()
    local P = ns.Page
    local f, left = P.Frame(), P.Sides.left
    local out = {
        {
            id = "search",
            target = f.search,
            side = "below",
            text = L["Finds any item, mob, NPC, object, zone or faction."],
        },
    }
    if P.ListShown() then
        out[#out + 1] = {
            id = "list",
            target = left.content,
            side = "right",
            text = L["The list. Click a row to open it, right-click it for a menu. The items start with your bags; the tab All items shows every item."],
        }
        local key = ns.PageKey()
        out[#out + 1] = {
            id = "entry",
            target = f.panel,
            side = "right",
            text = L["Everything about the row you clicked. The band on a rate bar shows how sure the rate is: the narrower, the surer. A + opens the statistics."]
                .. "\n\n"
                .. (
                    key
                        and string.format(
                            L["Press %s to open the page of the item, NPC or object under your mouse."],
                            key
                        )
                    or L["Set a key under Key Bindings > AddOns > WorldCodex: it opens the page of the item, NPC or object under your mouse."]
                ),
        }
    end
    if f.layer:IsShown() then
        out[#out + 1] = {
            id = "layer",
            target = f.layer,
            side = "below",
            text = L["Whose data the entry shows: everyone's, only yours or only the others'."],
        }
    end
    local share = L["Export makes a text of everything you recorded, Import reads the one of a friend."]
    if ns.UPLOAD_URL then
        share = string.format(
            L["Share your finds: open Export here and upload the text at %s. It goes into the community data that comes with every update of the addon."],
            ns.UPLOAD_URL
        )
    end
    out[#out + 1] = { id = "share", target = f.menu, side = "below", text = share }
    local tabs = f.sections:Shown()
    out[#out + 1] = {
        id = "sections",
        target = tabs[1],
        to = tabs[#tabs],
        side = "above",
        text = L["Switch between the lists here. My Codex shows your level, achievements and weekly challenges."],
    }
    return out
end

function STEPS.export()
    local e = ns.UI.ExportFrame()
    return {
        {
            id = "copy",
            target = e.text,
            side = "right",
            text = L["1. This text holds everything you can share. Click Select all and press Ctrl+C to copy it."],
        },
        {
            id = "address",
            target = e.upload,
            side = "below",
            text = L["2. Open this address in your browser and paste the text there. You don't need an account."],
        },
        {
            id = "confirm",
            target = e.confirm,
            side = "above",
            text = L["3. When it is uploaded, click I uploaded it: WorldCodex then reminds you only after new finds."],
        },
    }
end

-- ---------------------------------------------------------------- the badges of a window

local tours = {} -- id -> { frame, main = badge, veil, boxes, bubble, steps }
local active = false -- id of the tour on screen

local function Point(tour, box)
    for _, other in ipairs(tour.boxes) do
        if other.SetBackdropColor then other:SetBackdropColor(GOLD[1], GOLD[2], GOLD[3], other == box and 0.15 or 0) end
    end
    tour.step = box.step.id
    Say(tour.bubble, box.step.text, box.badge, box.step.side)
end

local function Box(tour, i)
    local box = tour.boxes[i]
    if box then return box end
    box = CreateFrame("Frame", nil, tour.veil, W.BACKDROP_TEMPLATE)
    if box.SetBackdrop then
        box:SetBackdrop(BOX_BACKDROP)
        box:SetBackdropBorderColor(GOLD[1], GOLD[2], GOLD[3], 1)
    end
    box.badge = Badge(box, BADGE_SIZE)
    box.badge:SetPoint("CENTER")
    box.badge:SetScript("OnEnter", function() Point(tour, box) end)
    box.badge:SetScript("OnClick", function() Point(tour, box) end)
    tour.boxes[i] = box
    return box
end

function T.Stop()
    local tour = tours[active]
    if not tour then return end
    active = false
    tour.veil:Hide()
    tour.main:SetFrameStrata(tour.frame:GetFrameStrata() or "DIALOG")
end

-- Puts the badges on the window; the first one's text is shown at once.
function T.Start(id)
    local tour = tours[id]
    if not tour or not tour.frame:IsShown() then return false end
    T.Stop()
    W.ClosePopup()
    active = id
    if ns.db.meta.tutorial then ns.db.meta.tutorial[id] = nil end
    tour.steps = STEPS[id]()
    for i, step in ipairs(tour.steps) do
        local box = Box(tour, i)
        box.step = step
        box:ClearAllPoints()
        box:SetPoint("TOPLEFT", step.target, "TOPLEFT", -BOX_PAD, BOX_PAD)
        box:SetPoint("BOTTOMRIGHT", step.to or step.target, "BOTTOMRIGHT", BOX_PAD, -BOX_PAD)
        box:Show()
    end
    for i = #tour.steps + 1, #tour.boxes do
        tour.boxes[i]:Hide()
    end
    tour.main:SetFrameStrata("FULLSCREEN") -- stays above the veil: a second click ends it
    tour.veil:Show()
    Point(tour, tour.boxes[1])
    return true
end

-- The first time a new player sees the window, once its list had time to open its first entry.
local function AutoStart(id)
    ns.After(SETTLE, function()
        local pending = ns.db.meta.tutorial
        if pending and pending[id] and tours[id].main:IsShown() and not ns.InCombat() then T.Start(id) end
    end)
end

-- Gives a window its "i" button, x / y from its top left corner.
function T.Attach(id, frame, x, y)
    local main = Badge(frame, MAIN_SIZE)
    main:SetPoint("TOPLEFT", x, y)
    main:SetFrameLevel(frame:GetFrameLevel() + MAIN_LEVEL)
    main:SetScript("OnClick", function()
        if active == id then
            T.Stop()
        else
            T.Start(id)
        end
    end)
    main:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(L["Click to show or hide the help for this window."], 1, 1, 1, true)
        GameTooltip:Show()
    end)
    main:SetScript("OnLeave", function() GameTooltip:Hide() end)
    main:Show()

    -- darkens the window; a click anywhere on it ends the tutorial
    local veil = CreateFrame("Frame", nil, frame)
    veil:Hide()
    veil:SetAllPoints(frame)
    veil:SetFrameStrata("FULLSCREEN")
    veil:EnableMouse(true)
    local shade = veil:CreateTexture(nil, "BACKGROUND")
    shade:SetAllPoints()
    W.Color(shade, 0, 0, 0, 0.35)
    veil:SetScript("OnMouseDown", T.Stop)
    veil:SetScript("OnHide", T.Stop) -- not on again with its window

    local bubble = Bubble(veil)
    bubble:SetFrameStrata("FULLSCREEN_DIALOG")
    tours[id] = { frame = frame, main = main, veil = veil, bubble = bubble, boxes = {}, steps = {}, step = false }
    frame:HookScript("OnShow", function()
        T.HideHint()
        AutoStart(id)
    end)
    return main
end

-- The main window with its badges.
function T.Open()
    ns.context = "tutorial"
    ns.Page.Show({ type = "list", id = "items" })
    T.Start("book")
end

-- ---------------------------------------------------------------- first login

local hint

function T.HideHint()
    if hint then hint:Hide() end
end

local function ShowHint(button)
    hint = Bubble(UIParent)
    hint:SetFrameStrata("DIALOG")
    hint:EnableMouse(true)
    hint.text:SetWidth(TEXT_W - 16) -- room for the close button
    hint.close = CreateFrame("Button", nil, hint, "UIPanelCloseButton")
    hint.close:SetPoint("TOPRIGHT", 4, 4)
    hint.close:SetScript("OnClick", T.HideHint)
    Say(
        hint,
        L["WorldCodex learns drop rates, vendors and prices while you play and shows them in tooltips. Click here to open it."],
        button,
        "left"
    )
end

-- First login only; the flags are account-wide like all data. meta.tutorial = windows whose badges still have to
-- appear by themselves (players from before the badges have none).
local function FirstLogin()
    if not ns.db or ns.db.meta.welcomed then return end
    if ns.InCombat() then return ns.After(RETRY, FirstLogin) end
    ns.db.meta.welcomed = true
    ns.db.meta.tutorial = { book = true, export = true }
    ns.Print(L["Welcome to WorldCodex! Type /wcx to open it, /wcx help for all commands."])
    if ns.Page.IsShown() then return AutoStart("book") end
    local button = ns.Minimap.Button()
    if button then ShowHint(button) end
end

ns.RegisterEvent("PLAYER_LOGIN", function() ns.After(DELAY, FirstLogin) end)

-- For tests: the tutorial on screen and the hint.
function T._State()
    local tour = tours[active]
    return {
        active = active,
        steps = tour and tour.steps or {},
        step = tour and tour.step,
        text = tour and tour.bubble.text:GetText(),
        boxes = tour and tour.boxes or {},
        tours = tours,
        hint = hint and hint:IsShown() or false,
    }
end

return T
