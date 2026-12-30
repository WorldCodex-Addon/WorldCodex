local _, ns = ...

local L = ns.L
local W = ns.Widgets
local O = {}
ns.Options = O

local PAGE_W = 560 -- text width of a page; longer labels wrap
local main -- the first page, everything else hangs below it
local category

-- The pages in the client's options: the first is "WorldCodex" itself (`main`), the others are its
-- subcategories. A page has sections of options; an entry with `input` is the number field for the tooltip source
-- count, one with `choice` a dropdown (`default` = value and label of its first entry). `extra` adds controls
-- below the sections.
local WebSection
local PAGES = {
    {
        main = true,
        sections = {
            {
                L["Interface"],
                {
                    {
                        choice = "selfFound",
                        label = L["Self-Found view (no auction prices)"],
                        default = { "auto", L["Automatic"] },
                        options = { { "on", L["On"] }, { "off", L["Off"] } },
                    },
                    { "minimap", L["Show minimap button"] },
                    { "mapIcons", L["Show WorldCodex icons on the map"] },
                    { "mapButton", L["Show the WorldCodex button on the world map"] },
                    { "altClickPage", L["Alt-click item links opens the item page"] },
                },
            },
            {
                L["Chat messages"],
                {
                    { "kpiAnnounce", L["Announce achievements and Codex levels in chat"] },
                    { "uploadReminder", L["Remind me in chat to upload new data"] },
                    { "updateNotice", L["Tell me when guild or group members have a newer WorldCodex"] },
                },
            },
        },
    },
    {
        title = L["Tooltips"],
        sections = {
            {
                L["Items"],
                {
                    { "tooltip", L["Show item tooltip info"] },
                    { "tooltipBars", L["Rate bars in item tooltips"] },
                    { "tooltipUses", L["Say what an item is good for"] },
                    { "tooltipKnown", L["Show known sources nobody has recorded a drop from yet"] },
                    { "tooltipLuck", L["Mention unusual luck with a drop"] },
                    { "tooltipPageHint", L["Show the page key in tooltips"] },
                    { input = "tooltipSources", label = L["Sources shown in tooltip"] },
                },
            },
            {
                L["Mobs and objects"],
                {
                    { "tooltipUnit", L["Show mob tooltip info"] },
                    { "tooltipObject", L["Show info on chests, herbs and veins"] },
                },
            },
        },
    },
    {
        title = L["Data and sharing"],
        sections = {
            {
                L["Auction house"],
                {
                    {
                        choice = "priceAddon",
                        label = L["Auction prices from"],
                        default = { "auto", L["Automatic"] },
                        options = {
                            { "own", "WorldCodex" },
                            { "auctionator", "Auctionator" },
                            { "tsm", "TradeSkillMaster" },
                            { "auctioneer", "Auctioneer" },
                        },
                    },
                    { "autoScanAH", L["Scan AH automatically when opened"] },
                },
                note = L["Automatic uses Auctionator, TradeSkillMaster or Auctioneer when one is loaded, and WorldCodex's own prices for everything they do not know. WorldCodex does not run its own full scan while the other addon already fetches the full list of auctions, unless you choose WorldCodex here."],
            },
            {
                L["Data collection"],
                {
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
        },
        extra = function(...) WebSection(...) end,
    },
    {
        title = L["Farming"],
        sections = {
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
        },
    },
    {
        title = L["Advanced"],
        sections = {
            {
                L["Advanced"],
                {
                    {
                        "tooltipObjectHook",
                        L["Chest info on clients without object tooltips (/reload, may cause UI errors)"],
                    },
                    { "useCombatLog", L["Use combat log for kills (/reload; not allowed on every client)"] },
                    { "debug", L["Debug output"] },
                },
            },
        },
    },
}
O.PAGES = PAGES

local function Set(key, v)
    ns.db.settings[key] = v
    -- an explicit choice is kept, also when a farming addon is installed or removed later
    if key == "farming" then ns.db.settings.farmingAuto = false end
    ns.Store.indexDirty = true
    ns.Fire("SETTINGS_CHANGED", key, v)
end

local LEFT, TOP = 16, -16

-- Text at (x, y) of a panel, wrapped to the page; returns the font string and its height.
local function Text(panel, font, x, y, text)
    local fs = panel:CreateFontString(nil, "OVERLAY", font)
    fs:SetPoint("TOPLEFT", x, y)
    fs:SetWidth(PAGE_W)
    fs:SetJustifyH("LEFT")
    fs:SetText(text)
    return fs, math.max(14, tonumber(fs:GetStringHeight()) or 0)
end

-- Website-only data (Web.lua): how much is saved, and a button that drops what is uploaded.
function WebSection(panel, y)
    Text(panel, "GameFontNormal", LEFT, y, L["Website data"])
    local _, h = Text(
        panel,
        "GameFontHighlightSmall",
        LEFT + 4,
        y - 22,
        L["Quest texts and objectives and item details are collected only for the website. Once uploaded they can be dropped from your saved data."]
    )
    local status
    local drop = W.Button(panel, L["Drop uploaded website data"], 220, function()
        ns.Print(ns.Web.DropUploaded())
        status:SetText(ns.Web.Status())
    end)
    drop:SetPoint("TOPLEFT", LEFT, y - 30 - h)
    status = Text(panel, "GameFontHighlightSmall", LEFT + 4, y - 60 - h, "")
    panel:HookScript("OnShow", function() status:SetText(ns.Web.Status()) end)
end

local function Label(panel, y, text)
    local label = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    label:SetPoint("TOPLEFT", LEFT + 4, y - 6)
    label:SetText(text)
    return label
end

-- The kinds of entries; each returns the y below it.
local function Input(panel, o, y)
    local input = W.Input(panel, 40)
    input:SetPoint("LEFT", Label(panel, y, o.label), "RIGHT", 12, 0)
    input:SetNumeric(true)
    input:SetScript("OnShow", function(self) self:SetText(tostring(ns.db.settings[o.input] or 3)) end)
    input:SetScript("OnTextChanged", function(self)
        local n = tonumber(self:GetText())
        if n and n >= 0 and n <= 10 then ns.db.settings[o.input] = n end
    end)
    return y - 30
end

local function Choice(panel, o, y)
    local value, text = o.default[1], o.default[2]
    local dd = W.Dropdown(panel, 130, o.options, text, function(v) Set(o.choice, v ~= "" and v or value) end)
    dd:SetPoint("LEFT", Label(panel, y, o.label), "RIGHT", 12, 0)
    local function Sync()
        local v = ns.db.settings[o.choice]
        dd:SetValue(v ~= value and v or "")
    end
    panel:HookScript("OnShow", Sync)
    Sync()
    return y - 32
end

local function Check(panel, o, y)
    local key = o[1]
    local cb = W.Check(panel, o[2], function()
        if key == "farming" then return ns.FarmingOn() end
        return ns.db.settings[key]
    end, function(v) Set(key, v) end)
    cb:SetPoint("TOPLEFT", LEFT, y)
    return y - 26
end

local function Section(panel, section, y)
    Text(panel, "GameFontNormal", LEFT, y, section[1])
    y = y - 22
    for _, o in ipairs(section[2]) do
        if o.input then
            y = Input(panel, o, y)
        elseif o.choice then
            y = Choice(panel, o, y)
        else
            y = Check(panel, o, y)
        end
    end
    if section.note then
        local _, h = Text(panel, "GameFontHighlightSmall", LEFT + 4, y - 4, section.note)
        y = y - h - 8
    end
    return y - 16
end

-- The first page's head: what the addon is, the guide and the upload. Returns the y below it.
local function Intro(panel, y)
    local _, h = Text(
        panel,
        "GameFontHighlightSmall",
        LEFT,
        y,
        L["Drop rates, sources and prices of every item, learned from play. /worldcodex help"]
    )
    y = y - h - 10
    local guide = W.Button(panel, L["How to use WorldCodex"], 190, function() ns.Tutorial.Open() end)
    guide:SetPoint("TOPLEFT", LEFT, y)
    if ns.UPLOAD_URL then
        local upload = W.Button(panel, L["Upload data"], 130, function() ns.Slash("upload") end)
        upload:SetPoint("LEFT", guide, "RIGHT", 8, 0)
    end
    return y - 40
end

local function CreatePage(page)
    local panel = CreateFrame("Frame", page.main and "WorldCodexOptionsPanel" or nil, UIParent)
    panel:Hide() -- the options window shows the page that is open
    panel.name = page.title or "WorldCodex"
    Text(panel, "GameFontNormalLarge", LEFT, TOP, page.main and "WorldCodex " .. ns.VERSION or page.title)
    local y = TOP - 28
    if page.main then y = Intro(panel, y) end
    for _, section in ipairs(page.sections) do
        y = Section(panel, section, y)
    end
    if page.extra then page.extra(panel, y) end
    return panel
end

local function Register(page, panel)
    if Settings and Settings.RegisterCanvasLayoutCategory then
        if page.main then
            category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
            Settings.RegisterAddOnCategory(category)
        else
            Settings.RegisterCanvasLayoutSubcategory(category, panel, panel.name)
        end
    elseif InterfaceOptions_AddCategory then
        if not page.main then panel.parent = main.name end
        InterfaceOptions_AddCategory(panel)
    end
end

local function Create()
    for _, page in ipairs(PAGES) do
        local panel = CreatePage(page)
        if page.main then main = panel end
        Register(page, panel)
    end
end

function O.Open()
    ns.context = "options open"
    if ns.InCombat() then
        ns.Print(L["options can't be opened in combat"])
        return
    end
    if not main then Create() end
    if Settings and Settings.OpenToCategory and category then
        Settings.OpenToCategory(category.GetID and category:GetID() or category.ID)
    elseif InterfaceOptionsFrame_OpenToCategory then
        InterfaceOptionsFrame_OpenToCategory(main)
        InterfaceOptionsFrame_OpenToCategory(main)
    end
end

ns.On("DB_READY", function()
    if not main then Create() end
end)

return O
