local _, ns = ...

local L = ns.L
local W = ns.Widgets
local O = {}
ns.Options = O

local panel, category

-- Sections: the left column holds what the player sees (tooltips, interface) and the risky
-- switches, the right column where the data comes from and goes to, and the optional farming features.
-- An entry with `input` is the number field for the tooltip source count.
local LEFT = {
    {
        L["Tooltips"],
        {
            { "tooltip", L["Show item tooltip info"] },
            { "tooltipBars", L["Rate bars in item tooltips"] },
            { "tooltipPageHint", L["Show the page key in tooltips"] },
            { "tooltipUnit", L["Show mob tooltip info"] },
            { "tooltipObject", L["Show info on chests, herbs and veins"] },
            { input = "tooltipSources", label = L["Sources shown in tooltip"] },
        },
    },
    {
        L["Interface and chat"],
        {
            { "altClickPage", L["Alt-click item links opens the item page"] },
            { "minimap", L["Show minimap button"] },
            { "mapIcons", L["Show WorldCodex icons on the map"] },
            { "mapButton", L["Show the WorldCodex button on the world map"] },
            { "kpiAnnounce", L["Announce achievements and Codex levels in chat"] },
            { "uploadReminder", L["Remind me in chat to upload new data"] },
            { "updateNotice", L["Tell me when guild or group members have a newer WorldCodex"] },
        },
    },
    {
        L["Advanced"],
        {
            { "tooltipObjectHook", L["Chest info on clients without object tooltips (/reload, may cause UI errors)"] },
            { "useCombatLog", L["Use combat log for kills (/reload; not allowed on every client)"] },
            { "debug", L["Debug output"] },
        },
    },
}
local RIGHT = {
    {
        L["Data collection"],
        {
            { "autoScanAH", L["Scan AH automatically when opened"] },
            { "countGroupKills", L["Count kills in groups"] },
        },
    },
    {
        L["Sharing"],
        {
            { "sync", L["Share data with guild and group"] },
            { "useGuild", L["Use guild data"] },
            { "useCommunity", L["Use community data"] },
        },
    },
    {
        L["Farming (optional)"],
        {
            { "farming", L["Farming features (goals, tracker, arrow, sessions, best farm)"] },
            { "tracker", L["Show goal tracker"] },
            { "arrow", L["Show navigation arrow"] },
            { "streakAlerts", L["Dry-streak alerts"] },
        },
        note = L["Off by default when Blackthornes Farmer is installed. Drop rates, pages and tooltips work the same either way."],
    },
}
local COLUMN_W = 300 -- label width; long labels wrap

local function Set(key, v)
    ns.db.settings[key] = v
    -- an explicit choice is kept, also when a farming addon is installed or removed later
    if key == "farming" then ns.db.settings.farmingAuto = false end
    ns.Store.indexDirty = true
    ns.Fire("SETTINGS_CHANGED", key, v)
end

-- Website-only data (Web.lua): how much is saved, and a button that drops what is uploaded.
local function WebSection(y, x)
    local head = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    head:SetPoint("TOPLEFT", x, y)
    head:SetText(L["Website data"])
    local note = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    note:SetPoint("TOPLEFT", x + 4, y - 22)
    note:SetWidth(COLUMN_W + 24)
    note:SetJustifyH("LEFT")
    note:SetText(
        L["Quest texts and objectives and item details are collected only for the website. Once uploaded they can be dropped from your saved data."]
    )
    local status = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    local noteH = tonumber(note.GetStringHeight and note:GetStringHeight()) or 36
    local drop = W.Button(panel, L["Drop uploaded website data"], 220, function()
        ns.Print(ns.Web.DropUploaded())
        status:SetText(ns.Web.Status())
    end)
    drop:SetPoint("TOPLEFT", x, y - 30 - noteH)
    status:SetPoint("TOPLEFT", drop, "BOTTOMLEFT", 4, -6)
    panel:HookScript("OnShow", function() status:SetText(ns.Web.Status()) end)
end

local function Create()
    panel = CreateFrame("Frame", "WorldCodexOptionsPanel", UIParent)
    panel.name = "WorldCodex"
    local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("WorldCodex " .. ns.VERSION)
    local sub = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
    sub:SetText(L["Drop rates, sources and prices of every item, learned from play. /worldcodex help"])
    local guide = W.Button(panel, L["How to use WorldCodex"], 190, function() ns.Welcome.Show() end)
    guide:SetPoint("TOPRIGHT", -16, -16)
    if ns.UPLOAD_URL then
        local upload = W.Button(panel, L["Upload data"], 130, function() ns.Slash("upload") end)
        upload:SetPoint("RIGHT", guide, "LEFT", -8, 0)
    end
    local function Input(o, x, y)
        local label = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        label:SetPoint("TOPLEFT", x + 4, y - 4)
        label:SetText(o.label)
        local input = W.Input(panel, 40)
        input:SetPoint("LEFT", label, "RIGHT", 10, 0)
        input:SetNumeric(true)
        input:SetScript("OnShow", function(self) self:SetText(tostring(ns.db.settings[o.input] or 3)) end)
        input:SetScript("OnTextChanged", function(self)
            local n = tonumber(self:GetText())
            if n and n >= 0 and n <= 10 then ns.db.settings[o.input] = n end
        end)
        return y - 28
    end
    local function Option(o, x, y)
        local key = o[1]
        local cb = W.Check(panel, o[2], function()
            if key == "farming" then return ns.FarmingOn() end
            return ns.db.settings[key]
        end, function(v) Set(key, v) end)
        cb:SetPoint("TOPLEFT", x, y)
        local fs = cb.label
        fs:SetWidth(COLUMN_W)
        fs:SetJustifyH("LEFT")
        local h = tonumber(fs.GetStringHeight and fs:GetStringHeight()) or 0
        -- a wrapped label: keep its first line next to the box
        if h > 18 then
            fs:ClearAllPoints()
            fs:SetPoint("TOPLEFT", cb, "TOPRIGHT", 4, -5)
        end
        return y - math.max(26, h + 12)
    end
    local function Column(sections, x)
        local y = -64
        for _, section in ipairs(sections) do
            local head = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            head:SetPoint("TOPLEFT", x, y)
            head:SetText(section[1])
            y = y - 22
            for _, o in ipairs(section[2]) do
                if o.input then
                    y = Input(o, x, y)
                else
                    y = Option(o, x, y)
                end
            end
            if section.note then
                local note = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
                note:SetPoint("TOPLEFT", x + 4, y - 2)
                note:SetWidth(COLUMN_W + 24)
                note:SetJustifyH("LEFT")
                note:SetText(section.note)
                y = y - (tonumber(note.GetStringHeight and note:GetStringHeight()) or 24) - 8
            end
            y = y - 14
        end
        return y
    end
    Column(LEFT, 16)
    WebSection(Column(RIGHT, 360), 360)

    if Settings and Settings.RegisterCanvasLayoutCategory then
        category = Settings.RegisterCanvasLayoutCategory(panel, "WorldCodex")
        Settings.RegisterAddOnCategory(category)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end
end

function O.Open()
    ns.context = "options open"
    if ns.InCombat() then
        ns.Print(L["options can't be opened in combat"])
        return
    end
    if not panel then Create() end
    if Settings and Settings.OpenToCategory and category then
        Settings.OpenToCategory(category.GetID and category:GetID() or category.ID)
    elseif InterfaceOptionsFrame_OpenToCategory then
        InterfaceOptionsFrame_OpenToCategory(panel)
        InterfaceOptionsFrame_OpenToCategory(panel)
    end
end

ns.On("DB_READY", function()
    if not panel then Create() end
end)

return O
