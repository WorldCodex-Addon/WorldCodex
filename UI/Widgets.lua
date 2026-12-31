local _, ns = ...

local W = {}
ns.Widgets = W

local BACKDROP = {
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true,
    tileSize = 32,
    edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
}

local BACKDROP_TEMPLATE = BackdropTemplateMixin and "BackdropTemplate" or nil
W.BACKDROP_TEMPLATE = BACKDROP_TEMPLATE

function W.ApplyBackdrop(f, alpha)
    if f.SetBackdrop then
        f:SetBackdrop(BACKDROP)
        f:SetBackdropColor(0, 0, 0, alpha or 0.92)
    end
end

function W.Button(parent, text, width, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width or 110, 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

-- Scrollable multi-line edit box. readOnly keeps text from being changed by typing; font is a font
-- object or its name (default ChatFontNormal).
function W.ScrollText(parent, readOnly, font)
    local scroll = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
    local eb = CreateFrame("EditBox", nil, scroll)
    eb:SetMultiLine(true)
    eb:SetAutoFocus(false)
    eb:SetFontObject(font or ChatFontNormal)
    eb:SetMaxLetters(0)
    eb:SetWidth(400)
    eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    if readOnly then
        eb:SetScript("OnTextChanged", function(self, user)
            if user and self.fixed then self:SetText(self.fixed) end
        end)
        eb:SetScript("OnEditFocusGained", function(self) self:HighlightText(0, 0) end)
    end
    eb:SetHyperlinksEnabled(true)
    eb:SetScript("OnHyperlinkClick", function(_, link, text, button)
        if SetItemRef then SetItemRef(link, text, button) end
    end)
    scroll:SetScrollChild(eb)
    scroll:SetScript("OnSizeChanged", function(self, w) eb:SetWidth(math.max(50, (w or 400) - 4)) end)
    scroll.edit = eb
    function scroll:SetText(text)
        eb.fixed = text
        eb:SetText(text or "")
        eb:SetCursorPosition(0)
        self:SetVerticalScroll(0)
    end
    function scroll:GetText() return eb:GetText() end
    return scroll
end

function W.Check(parent, label, get, set, font)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    local fs = cb:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
    fs:SetPoint("LEFT", cb, "RIGHT", 4, 0)
    fs:SetText(label)
    cb.label = fs
    local function Sync(self) self:SetChecked(get() and true or false) end
    cb:SetScript("OnShow", Sync)
    cb:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
    -- OnShow does not fire for a box created on an already visible parent: set the state now too
    -- (pcall: some getters read ns.db, which may not exist yet when a panel is built early)
    pcall(Sync, cb)
    return cb
end

function W.Input(parent, width)
    local eb = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    eb:SetSize(width or 160, 20)
    eb:SetAutoFocus(false)
    eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    eb:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    return eb
end

-- Simple vertical slider used as a scroll bar for list views.
function W.Slider(parent)
    local s = CreateFrame("Slider", nil, parent, BACKDROP_TEMPLATE)
    s:SetOrientation("VERTICAL")
    s:SetWidth(14)
    if s.SetBackdrop then
        s:SetBackdrop({
            bgFile = "Interface\\Buttons\\UI-SliderBar-Background",
            edgeFile = "Interface\\Buttons\\UI-SliderBar-Border",
            tile = true,
            tileSize = 8,
            edgeSize = 8,
            insets = { left = 3, right = 3, top = 6, bottom = 6 },
        })
    end
    s:SetThumbTexture("Interface\\Buttons\\UI-ScrollBar-Knob")
    s:SetMinMaxValues(0, 0)
    s:SetValueStep(1)
    s:SetValue(0)
    return s
end

-- Item / NPC icon with an optional border.
function W.Icon(parent, size)
    local f = CreateFrame("Button", nil, parent)
    f:SetSize(size, size)
    f.tex = f:CreateTexture(nil, "ARTWORK")
    f.tex:SetAllPoints()
    f.tex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    function f:SetIcon(texture) self.tex:SetTexture(texture or "Interface\\Icons\\INV_Misc_QuestionMark") end
    return f
end

-- Stand-alone frames (goal tracker, arrow) are created after the client restores its layout cache, so
-- they keep the place the player dragged them to in settings.framePos[key] ({point, relPoint, x, y},
-- relative to UIParent). def = the default anchor {point, relPoint, x, y}. f:StartMoving()/StopMoving
-- through W.Moving / W.Moved; W.ResetPositions puts every frame back to its default.
local placed = {}

local function Place(f)
    local key, def = f.posKey, f.posDefault
    local pos = ns.db and ns.db.settings.framePos and ns.db.settings.framePos[key]
    if type(pos) ~= "table" or type(pos[3]) ~= "number" or type(pos[4]) ~= "number" then pos = def end
    f:ClearAllPoints()
    f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
end

function W.KeepPosition(f, key, def)
    f.posKey, f.posDefault = key, def
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    placed[#placed + 1] = f
    Place(f)
end

function W.Moving(f)
    if f:IsMovable() then f:StartMoving() end
end

function W.Moved(f)
    f:StopMovingOrSizing()
    local point, _, relPoint, x, y = f:GetPoint(1)
    if not (point and ns.db and type(x) == "number" and type(y) == "number") then return end
    ns.db.settings.framePos[f.posKey] = { point, relPoint or point, math.floor(x + 0.5), math.floor(y + 0.5) }
    -- the client would otherwise also save it in its own layout cache, which loads before the frame exists
    if f.SetUserPlaced then pcall(f.SetUserPlaced, f, false) end
end

function W.ResetPositions()
    if ns.db then ns.db.settings.framePos = {} end
    for _, f in ipairs(placed) do
        Place(f)
    end
end

function W.Color(tex, r, g, b, a)
    if tex.SetColorTexture then
        tex:SetColorTexture(r, g, b, a)
    else
        tex:SetTexture(r, g, b, a)
    end
end

-- ---------------------------------------------------------------- spellbook look

-- The WorldCodex window looks like Blizzard's spellbook on this client: the standard window frame with
-- its dark top bar, below it an open book (W.Book). Text on the pages uses Blizzard's system fonts in the
-- spellbook's ink (SPELLBOOK_FONT_COLOR), as the spellbook itself does; text on the window frame uses
-- Blizzard's light standard fonts ("frame..." roles). Colour codes in page text are darkened by W.Ink
-- (white, gold and the quality colours are made for dark backgrounds).

-- Colours drawn on the pages (charts, table rows, rules): W.PAPER, set for the page style by W.Book.
-- ink (0-255) is the default chart colour, so the personal overlay (blue) stands out.
W.PAGE_COLORS = {
    paper = {
        hover = { 0.45, 0.30, 0.10, 0.16 },
        select = { 0.20, 0.42, 0.80, 0.24 },
        well = { 0.35, 0.24, 0.10, 0.2 }, -- chart backgrounds
        track = { 0.30, 0.20, 0.08, 0.3 }, -- rate bar background
        tick = { 0.25, 0.16, 0.06, 0.6 },
        ink = { 150, 100, 35 },
        -- line chart series (0-255): main line, a lower and a higher one (price median, lowest, highest)
        lines = { main = { 25, 55, 150 }, low = { 25, 115, 40 }, high = { 170, 35, 25 } },
    },
    inset = { -- the dark inset frame of clients without any book art
        hover = { 1, 1, 1, 0.08 },
        select = { 0.25, 0.50, 1, 0.25 },
        well = { 0, 0, 0, 0.35 },
        track = { 1, 1, 1, 0.12 },
        tick = { 1, 1, 1, 0.45 },
        ink = { 205, 175, 125 },
        lines = { main = { 120, 170, 255 }, low = { 110, 210, 110 }, high = { 240, 110, 90 } },
    },
}
W.PAPER = W.PAGE_COLORS.paper

-- The spellbook's ink (SPELLBOOK_FONT_COLOR when the client has it and it is dark), a lighter ink for
-- secondary text and a red-brown one for small headings. Each is { r, g, b }.
local INK_FALLBACK = { 0.24, 0.16, 0.08 }
W.INK = { muted = { 0.36, 0.27, 0.17 }, accent = { 0.42, 0.14, 0.04 } }
function W.InkColor()
    if W.INK.ink then return W.INK.ink end
    local ink = INK_FALLBACK
    local c = SPELLBOOK_FONT_COLOR
    if type(c) == "table" and c.GetRGB then
        local ok, r, g, b = pcall(c.GetRGB, c)
        if ok and type(r) == "number" and type(g) == "number" and type(b) == "number" then
            if 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.35 then ink = { r, g, b } end
        end
    end
    W.INK.ink = ink
    return ink
end

-- role = { Blizzard font, ink } on paper; sizes in pixels as comments.
local PAGE_FONTS = {
    pageTitle = { "SystemFont_Huge1", "ink" }, -- 20, the page heading
    title = { "SystemFont_Large", "ink" }, -- 16
    heading = { "SystemFont_Large", "ink" }, -- 16
    headingSmall = { "SystemFont_Med2", "accent" }, -- 13
    body = { "SystemFont_Med1", "ink" }, -- 12
    bodyLarge = { "SystemFont_Med3", "ink" }, -- 14
    muted = { "SystemFont_Med1", "muted" }, -- 12
    mutedLarge = { "SystemFont_Med3", "muted" }, -- 14
}
-- light fonts: the window frame, and the pages when they are the dark inset
local FRAME_FONTS = {
    pageTitle = "GameFontNormalHuge",
    title = "GameFontNormalLarge",
    heading = "GameFontNormalLarge",
    headingSmall = "GameFontNormal",
    body = "GameFontHighlight",
    bodyLarge = "GameFontHighlightLarge",
    muted = "GameFontDisable",
    mutedLarge = "GameFontDisableLarge",
}
local SMALL_FRAME_FONTS = { body = "GameFontHighlightSmall", muted = "GameFontDisableSmall" }

-- A Blizzard font in one of the inks (created once as WorldCodexPage_<role>); the Blizzard font itself
-- when fonts cannot be made.
local function InkFont(role, spec)
    local name = "WorldCodexPage_" .. role
    if _G[name] then return name end
    local base = _G[spec[1]] ~= nil and spec[1] or "GameFontHighlight"
    if not CreateFont or _G[base] == nil then return base end
    local ok, fo = pcall(CreateFont, name)
    if not ok or not fo then return base end
    if fo.CopyFontObject then
        pcall(fo.CopyFontObject, fo, _G[base])
    elseif fo.SetFontObject then
        pcall(fo.SetFontObject, fo, _G[base])
    end
    local c = spec[2] == "ink" and W.InkColor() or W.INK[spec[2]]
    fo:SetTextColor(c[1], c[2], c[3], 1)
    if fo.SetShadowColor then fo:SetShadowColor(0, 0, 0, 0) end
    return name
end

-- Font object name for a role: "pageTitle", "title", "heading", "headingSmall", "body", "bodyLarge",
-- "muted", "mutedLarge" on the pages; "frameTitle", "frameBody", "frameMuted", ... on the window frame
-- ("frameBody"/"frameMuted" are the small ones).
function W.Font(role)
    local frameRole = type(role) == "string" and role:match("^frame(%u.*)$")
    local name
    if frameRole then
        frameRole = frameRole:sub(1, 1):lower() .. frameRole:sub(2)
        name = SMALL_FRAME_FONTS[frameRole] or FRAME_FONTS[frameRole]
    elseif W.pageStyle == "inset" then
        name = FRAME_FONTS[role]
    elseif PAGE_FONTS[role] then
        return InkFont(role, PAGE_FONTS[role])
    end
    name = name or "GameFontHighlight"
    if _G[name] == nil and _G.GameFontHighlight ~= nil then return "GameFontHighlight" end
    return name
end

function W.Text(parent, role, layer)
    local fs = parent:CreateFontString(nil, layer or "OVERLAY", W.Font(role))
    fs:SetJustifyH("LEFT")
    return fs
end

local function Byte(v) return math.max(0, math.min(255, math.floor(v * 255 + 0.5))) end

local function HslToRgb(h, s, l)
    local c = (1 - math.abs(2 * l - 1)) * s
    local x = c * (1 - math.abs((h / 60) % 2 - 1))
    local m = l - c / 2
    local r, g, b
    if h < 60 then
        r, g, b = c, x, 0
    elseif h < 120 then
        r, g, b = x, c, 0
    elseif h < 180 then
        r, g, b = 0, c, x
    elseif h < 240 then
        r, g, b = 0, x, c
    elseif h < 300 then
        r, g, b = x, 0, c
    else
        r, g, b = c, 0, x
    end
    return r + m, g + m, b + m
end

-- A colour made for dark backgrounds, as a colour for the paper pages: dark colours stay, white becomes
-- the ink and greys the secondary ink, coloured text keeps its hue at a readable darkness (gold turns
-- brown).
function W.InkHex(hex)
    local r = tonumber(hex:sub(1, 2), 16) / 255
    local g = tonumber(hex:sub(3, 4), 16) / 255
    local b = tonumber(hex:sub(5, 6), 16) / 255
    local mx, mn = math.max(r, g, b), math.min(r, g, b)
    local l, d = (mx + mn) / 2, mx - mn
    if l <= 0.36 then return hex end
    local s = d == 0 and 0 or d / (1 - math.abs(2 * l - 1))
    if s < 0.25 then
        -- white becomes the ink, greys the lighter secondary ink (both well readable on paper)
        local ink, muted = W.InkColor(), W.INK.muted
        local t = math.max(0, math.min(1, (1 - l) / 0.5))
        return string.format(
            "%02x%02x%02x",
            Byte(ink[1] + (muted[1] - ink[1]) * t),
            Byte(ink[2] + (muted[2] - ink[2]) * t),
            Byte(ink[3] + (muted[3] - ink[3]) * t)
        )
    end
    local h
    if mx == r then
        h = ((g - b) / d) % 6
    elseif mx == g then
        h = (b - r) / d + 2
    else
        h = (r - g) / d + 4
    end
    h = h * 60
    if h >= 35 and h <= 75 then h = 30 end
    local nr, ng, nb = HslToRgb(h, math.max(s, 0.7), 0.3)
    local lum = 0.2126 * nr + 0.7152 * ng + 0.0722 * nb
    if lum > 0.18 then
        local k = 0.18 / lum
        nr, ng, nb = nr * k, ng * k, nb * k
    end
    return string.format("%02x%02x%02x", Byte(nr), Byte(ng), Byte(nb))
end

local inkCache, inkSize = {}, 0

-- Text with every |cAARRGGBB colour code made readable on the paper pages (W.InkHex); cached.
function W.Ink(text)
    if W.pageStyle == "inset" or type(text) ~= "string" or not text:find("|c", 1, true) then return text end
    local hit = inkCache[text]
    if hit then return hit end
    local out = (text:gsub("|c(%x%x)(%x%x%x%x%x%x)", function(a, hex) return "|c" .. a .. W.InkHex(hex) end))
    if inkSize >= 4000 then
        inkCache, inkSize = {}, 0
    end
    inkCache[text], inkSize = out, inkSize + 1
    return out
end

local function IsObject(x) return type(x) == "table" and type(x.GetObjectType) == "function" end

-- false only when the client says the template does not exist; CreateFrame runs in pcall anyway.
local function TemplateKnown(name)
    if C_XMLUtil and C_XMLUtil.GetTemplateInfo then
        local ok, info = pcall(C_XMLUtil.GetTemplateInfo, name)
        if ok then return info ~= nil end
    end
    return true
end

-- The client's own window frame (title bar, portrait ring, close button), or nil.
local function BlizzardFrame(globalName)
    if not TemplateKnown("PortraitFrameTemplate") then return nil end
    local ok, f = pcall(CreateFrame, "Frame", globalName, UIParent, "PortraitFrameTemplate")
    if not ok or not f then return nil end
    if not IsObject(f.CloseButton) then
        f:Hide()
        return nil
    end
    return f
end

local function SetBlizzardTitle(f, text)
    if f.SetTitle and pcall(f.SetTitle, f, text) then return end
    local fs = f.TitleText or (f.TitleContainer and f.TitleContainer.TitleText)
    if IsObject(fs) then fs:SetText(text) end
end

local function SetBlizzardPortrait(f, icon)
    if f.SetPortraitToAsset and pcall(f.SetPortraitToAsset, f, icon) then return true end
    local p = f.portrait or f.Portrait or (f.PortraitContainer and f.PortraitContainer.portrait)
    if not IsObject(p) then return false end
    if not (SetPortraitToTexture and pcall(SetPortraitToTexture, p, icon)) then p:SetTexture(icon) end
    return true
end

-- Movable dialog-strata window, closed with Escape (UISpecialFrames).
local function Movable(f, globalName, width, height)
    f:SetSize(width, height)
    f:ClearAllPoints()
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    f:Hide()
    if globalName and UISpecialFrames then table.insert(UISpecialFrames, globalName) end
    return f
end

-- Classic dialog border with a header and close button: clients without PortraitFrameTemplate.
local function DialogFrame(globalName, title, alpha)
    local f = CreateFrame("Frame", globalName, UIParent, BACKDROP_TEMPLATE)
    f.chrome = "dialog"
    W.ApplyBackdrop(f, alpha)
    local header = f:CreateTexture(nil, "ARTWORK")
    header:SetTexture("Interface\\DialogFrame\\UI-DialogBox-Header")
    header:SetSize(300, 64)
    header:SetPoint("TOP", 0, 12)
    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.title:SetPoint("TOP", header, "TOP", 0, -14)
    f.title:SetText(title)
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -4, -4)
    return f
end

-- The WorldCodex window: the client's standard frame (PortraitFrameTemplate: title bar, portrait ring,
-- close button, its own background), as Blizzard's Adventure Guide uses it; clients without that
-- template get the classic dialog border and header. f.chrome is "blizzard" or "dialog"; the top left
-- 60 x 56 pixels hold the portrait (or the icon in its place).
function W.JournalWindow(globalName, title, width, height, icon)
    local f = BlizzardFrame(globalName)
    if f then
        f.chrome = "blizzard"
        SetBlizzardTitle(f, title)
        SetBlizzardPortrait(f, icon)
    else
        f = DialogFrame(globalName, title, 0.95)
        f.emblem = W.Icon(f, 40)
        f.emblem:SetPoint("TOPLEFT", 14, -14)
        f.emblem:SetIcon(icon)
    end
    return Movable(f, globalName, width, height)
end

-- Other windows (report, export, import, web link): the same standard frame without the portrait, or the
-- classic dialog border. Content starts about 40 pixels below the top edge.
function W.Window(globalName, title, width, height)
    local f = BlizzardFrame(globalName)
    if f then
        f.chrome = "blizzard"
        SetBlizzardTitle(f, title)
        local hidden = f.SetBorder and pcall(f.SetBorder, f, "ButtonFrameTemplateNoPortrait")
        if hidden and f.SetPortraitShown then pcall(f.SetPortraitShown, f, false) end
        if not hidden then SetBlizzardPortrait(f, ns.LOGO) end
    else
        f = DialogFrame(globalName, title)
    end
    return Movable(f, globalName, width, height)
end

-- An open book (anchored by the caller): the spellbook's two page atlases, else the Adventure Guide's
-- journal pages, else the quest frame's parchment (each page), else the client's dark inset frame. What
-- the client has is checked once (W.pageStyle: "spellbook", "journal", "quest" or "inset"); the page fonts
-- and colours follow it. book:SetSplit(x) puts the spine x pixels from the left edge.
local SPELLBOOK_LEFT, SPELLBOOK_RIGHT = "spellbook-Page-Left-C60", "spellbook-Page-Right-C60"
local JOURNAL = "Interface\\EncounterJournal\\UI-EJ-JournalBG"
local QUEST_PAPER = "Interface\\QuestFrame\\QuestBG"
local SPINE, PAGES_RIGHT, PAGES_BOTTOM = 0.3833, 0.7666, 0.8301
-- The spellbook's pages carry a dark band at their top (the spellbook's own tabs sit on it; about 8 % of
-- the height, measured in game); it is cut off so the paper starts at the top of the book.
W.SPELLBOOK_CROP_TOP = 0.078
W.pageStyle = false

-- Whether the client has this atlas / texture file.
function W.HasAtlas(name)
    if not (C_Texture and C_Texture.GetAtlasInfo) then return false end
    local ok, info = pcall(C_Texture.GetAtlasInfo, name)
    return ok and type(info) == "table"
end

local function HasTexture(tex, file)
    local ok, loaded = pcall(tex.SetTexture, tex, file)
    if not ok or loaded == false then return false end
    if not tex.GetTextureFileID then return true end
    local okId, id = pcall(tex.GetTextureFileID, tex)
    return okId and type(id) == "number" and id > 0
end

-- The atlas without its top band (its file and texture coordinates); the whole atlas when the client
-- gives no file for it.
local function SetCroppedAtlas(tex, atlas, crop)
    local ok, info = pcall(C_Texture.GetAtlasInfo, atlas)
    local file = ok and type(info) == "table" and (info.file or info.filename) or nil
    if file and info.topTexCoord and info.bottomTexCoord and info.leftTexCoord and info.rightTexCoord then
        local t, b = info.topTexCoord, info.bottomTexCoord
        tex:SetTexture(file)
        tex:SetTexCoord(info.leftTexCoord, info.rightTexCoord, t + (b - t) * crop, b)
        return true
    end
    tex:SetAtlas(atlas, false, nil, true)
    return false
end

function W.Book(parent)
    local book = CreateFrame("Frame", nil, parent)
    local left = book:CreateTexture(nil, "BACKGROUND", nil, 1)
    local right = book:CreateTexture(nil, "BACKGROUND", nil, 1)
    book.pages = { left, right }
    if not W.pageStyle then
        if W.HasAtlas(SPELLBOOK_LEFT) and W.HasAtlas(SPELLBOOK_RIGHT) then
            W.pageStyle = "spellbook"
        elseif HasTexture(left, JOURNAL) then
            W.pageStyle = "journal"
        elseif HasTexture(left, QUEST_PAPER) then
            W.pageStyle = "quest"
        else
            W.pageStyle = "inset"
        end
        W.PAPER = W.PAGE_COLORS[W.pageStyle == "inset" and "inset" or "paper"]
    end
    local style = W.pageStyle
    if style == "spellbook" then
        SetCroppedAtlas(left, SPELLBOOK_LEFT, W.SPELLBOOK_CROP_TOP)
        SetCroppedAtlas(right, SPELLBOOK_RIGHT, W.SPELLBOOK_CROP_TOP)
    elseif style == "journal" then
        left:SetTexture(JOURNAL)
        left:SetTexCoord(0, SPINE, 0, PAGES_BOTTOM)
        right:SetTexture(JOURNAL)
        right:SetTexCoord(SPINE, PAGES_RIGHT, 0, PAGES_BOTTOM)
    elseif style == "quest" then
        left:SetTexture(QUEST_PAPER)
        right:SetTexture(QUEST_PAPER)
    else
        for i, tex in ipairs(book.pages) do
            tex:Hide()
            local ok, inset = pcall(CreateFrame, "Frame", nil, book, "InsetFrameTemplate")
            if ok and inset then
                -- on the book's own level, under the content of the pages
                inset:SetFrameLevel(book:GetFrameLevel())
                book.pages[i] = inset
            end
        end
    end
    function book:SetSplit(x)
        local l, r = self.pages[1], self.pages[2]
        l:ClearAllPoints()
        l:SetPoint("TOPLEFT", self, "TOPLEFT", 0, 0)
        l:SetPoint("BOTTOMRIGHT", self, "BOTTOMLEFT", x, 0)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", self, "TOPLEFT", x, 0)
        r:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", 0, 0)
    end
    book:SetSplit(300)
    return book
end

-- The spellbook's ornamental rule under a heading (a thin line on other page styles), from x1 to x2 at
-- y (offsets in parent).
function W.Divider(parent, x1, x2, y)
    local t = parent:CreateTexture(nil, "ARTWORK")
    if W.pageStyle == "spellbook" and W.HasAtlas("spellbook-divider") then
        t:SetAtlas("spellbook-divider", false)
        t:SetHeight(11)
    else
        local c = W.PAPER.tick
        W.Color(t, c[1], c[2], c[3], 0.5)
        t:SetHeight(1)
    end
    t:SetPoint("TOPLEFT", parent, "TOPLEFT", x1, y)
    t:SetPoint("TOPRIGHT", parent, "TOPLEFT", x2, y)
    return t
end

-- Art the client may lack, checked once per name: { file = path } when it knows the file, else
-- { atlas = name } when it knows the atlas, else false.
local artCache = {}
function W.Art(file, atlas)
    local key = tostring(file) .. "|" .. tostring(atlas)
    if artCache[key] ~= nil then return artCache[key] end
    local art = false
    local okFile, id = pcall(GetFileIDFromPath or function() end, file)
    if file and okFile and id then
        art = { file = file }
    elseif atlas and W.HasAtlas(atlas) then
        art = { atlas = atlas }
    end
    artCache[key] = art
    return art
end

-- Puts art from W.Art on a texture; false when there is none.
function W.SetArt(tex, art)
    if not art then return false end
    if art.atlas then
        tex:SetAtlas(art.atlas, false, nil, true)
    else
        tex:SetTexture(art.file)
        tex:SetTexCoord(0, 1, 0, 1)
    end
    return true
end

-- ---------------------------------------------------------------- icon marks

-- Item quality as the bags show it (Bagnon here): the white border of the client's item buttons tinted in
-- the quality colour, and above common a glow in that colour (additive, GLOW_SIZE times the icon, alpha
-- GLOW_ALPHA, Bagnon's defaults). Only icons of SLOT_MIN px and more get the slot frame and the glow: in
-- one-line table rows they would spill over the next rows.
local QUALITY_FILE, QUALITY_ATLAS = "Interface\\Common\\WhiteIconFrame", "loottab-set-itemborder-white"
local GLOW_FILE, GLOW_SIZE, GLOW_ALPHA = "Interface\\Buttons\\UI-ActionButton-Border", 67 / 37, 0.5
-- Under the border, the dark slot frame of the client's item buttons (their NormalTexture: 64 px for a 37
-- px icon, 1 px lower): it covers the icon's corners, which showed black on the paper without it.
local SLOT_FILE, SLOT_SIZE, SLOT_DY = "Interface\\Buttons\\UI-Quickslot2", 64 / 37, -1 / 37
function W.QualityArt() return W.Art(QUALITY_FILE, QUALITY_ATLAS) end
-- Creature classification. ring = the target frame's dragon / star around the portrait, sized for its
-- 58 px portrait: dx/dy = how far the art's outer top corner lies beyond the portrait's (in pixels at 58
-- px). The target frame's own offsets (34/11, star 15/11) sat wrong around our ring; these were found in
-- game with /wcx diag frame (2026-12-13: dx -8, dy +10 on top of them, scale 1, ring 1.3).
-- Drawn mirrored (it reaches out to the left, away from the text beside the picture) with coordinates
-- set explicitly: SetAtlas keeps the old coordinates unless resetTexCoords (its 4th argument) is given,
-- so mirroring its result flipped the art on every refresh (seen in game).
-- What is drawn of the dragon reaches beyond the portrait by 0.38 of its size on the left, 0.16 right, 0.19
-- above and 0.29 below (measured on a screenshot): room it needs in table rows and scroll frames.
-- badge = the nameplate icon, when the client has no ring.
local RING_PORTRAIT = 58
-- Adjustments of the classification art for this session (/wcx diag frame): added to every art's dx/dy
-- (at 58 px), scale multiplies its size; for finding the right placement in game.
W.ringTune = { dx = 0, dy = 0, scale = 1 }
local CLASS_ART = {
    elite = {
        ring = "ui-hud-unitframe-target-portraiton-boss-gold",
        dx = 26,
        dy = 21,
        badge = "nameplates-icon-elite-gold",
    },
    rareelite = {
        ring = "ui-hud-unitframe-target-portraiton-boss-rare-silver",
        dx = 26,
        dy = 21,
        badge = "nameplates-icon-elite-silver",
    },
    rare = {
        ring = "ui-hud-unitframe-target-portraiton-boss-rare-star",
        dx = 7,
        dy = 21,
        badge = "nameplates-icon-elite-silver",
    },
}
CLASS_ART.worldboss = CLASS_ART.elite
W.CLASS_ART = CLASS_ART
-- Icons at least this large get the bag layers of an item picture (slot frame, glow): those of two-line rows (28 px)
-- and up. Below their size, because the client gives scaled sizes back a little smaller (27.999).
local SLOT_MIN = 27
local BADGE = 12
local marks = setmetatable({}, { __mode = "k" }) -- icon texture -> its mark textures

local function AtlasInfo(atlas)
    if not (C_Texture and C_Texture.GetAtlasInfo) then return nil end
    local ok, info = pcall(C_Texture.GetAtlasInfo, atlas)
    if ok and type(info) == "table" and info.width and info.width > 0 then return info end
    return nil
end

-- The atlas mirrored left to right, from its file and coordinates; false (the atlas as it is) when the
-- client gives no file for it.
local function SetMirrored(tex, atlas, info)
    local file = info.file or info.filename
    if file and info.leftTexCoord and info.rightTexCoord and info.topTexCoord and info.bottomTexCoord then
        tex:SetTexture(file)
        tex:SetTexCoord(info.rightTexCoord, info.leftTexCoord, info.topTexCoord, info.bottomTexCoord)
        return true
    end
    tex:SetAtlas(atlas, false)
    return false
end

local function Mark(holder, m, field, layer, sublevel)
    if not m[field] then m[field] = holder:CreateTexture(nil, layer, nil, sublevel) end
    return m[field]
end

-- Scales thin frames evenly: snapped to whole pixels, one edge of a small frame came out thicker than the others.
-- The icon and all its frames need it together, or the icon sticks out of its border by a pixel (seen in game).
local function Smooth(tex)
    if not (tex.SetSnapToPixelGrid and tex.SetTexelSnappingBias) then return end
    tex:SetSnapToPixelGrid(false)
    tex:SetTexelSnappingBias(0)
end

-- The classification art at icon (size px): the ring when the client has it, else the badge. Returns
-- whether something is shown.
local function ClassMark(holder, icon, m, cls, size)
    local art = cls and CLASS_ART[cls]
    if m.class then m.class:Hide() end
    if not art then return false end
    local tex = Mark(holder, m, "class", "OVERLAY", 3)
    tex:ClearAllPoints()
    local info = AtlasInfo(art.ring)
    if info then
        local tune = W.ringTune
        local k = size / RING_PORTRAIT
        local dx, dy = (art.dx + tune.dx) * k, (art.dy + tune.dy) * k
        tex:SetSize(info.width * k * tune.scale, (info.height or info.width) * k * tune.scale)
        if SetMirrored(tex, art.ring, info) then
            tex:SetPoint("TOPLEFT", icon, "TOPLEFT", -dx, dy)
        else
            tex:SetPoint("TOPRIGHT", icon, "TOPRIGHT", dx, dy)
        end
    elseif W.HasAtlas(art.badge) then
        tex:SetAtlas(art.badge, false, nil, true) -- resetTexCoords: the ring's mirrored ones must not stay
        tex:SetSize(BADGE, BADGE)
        tex:SetPoint("CENTER", icon, "TOPLEFT", 1, -1)
    else
        return false
    end
    tex:Show()
    return true
end

-- The bag layers of an item picture: field = its texture in the marks, scale = its size per icon size,
-- dy = how far lower per icon size.
local SLOT = { field = "slot", sublevel = 0, scale = SLOT_SIZE, dy = SLOT_DY }
local GLOW = { field = "glow", sublevel = 1, scale = GLOW_SIZE, dy = 0 }

-- The layer (SLOT, GLOW) of art (from W.Art) on an icon of size px; art false hides it. Returns the
-- texture when shown.
local function Overlay(holder, icon, layer, art, size)
    local m, field = marks[icon], layer.field
    if not art then
        if m[field] then m[field]:Hide() end
        return nil
    end
    local t = Mark(holder, m, field, "OVERLAY", layer.sublevel)
    if not m[field .. "Art"] then
        W.SetArt(t, art)
        Smooth(t)
        m[field .. "Art"] = true
    end
    t:ClearAllPoints()
    t:SetPoint("CENTER", icon, "CENTER", 0, layer.dy * size)
    t:SetSize(size * layer.scale, size * layer.scale)
    t:Show()
    return t
end

-- The bag look of a picture of size px with quality (false = none): the slot frame, and the glow above
-- common.
local function ItemSlot(holder, icon, quality, size)
    Overlay(holder, icon, SLOT, quality and W.Art(SLOT_FILE), size)
    local glow = Overlay(holder, icon, GLOW, quality and quality > 1 and W.Art(GLOW_FILE), size)
    if not glow then return end
    glow:SetBlendMode("ADD")
    local r, g, b = ns.QualityRGB(quality)
    glow:SetVertexColor(r, g, b, GLOW_ALPHA)
end

-- Marks on an icon texture (holder = the frame that owns it): quality = an item's quality (its border in
-- that colour), cls = a creature's classification (elite / rare art). Returns whether the quality border
-- is shown (pictures then hide their spellbook frame) and whether a classification mark is. size = the
-- icon's size in px, else its width: an icon placed by anchors (SetAllPoints) has no width of its own
-- before the client's first layout pass, which drew the marks at the wrong size on a page's first show.
function W.IconMarks(holder, icon, quality, cls, size)
    local m = marks[icon]
    if not m then
        m = {}
        marks[icon] = m
    end
    local art = type(quality) == "number" and W.QualityArt()
    local bordered = false
    if art then
        local b = Mark(holder, m, "border", "OVERLAY", 2)
        if not m.borderArt then
            W.SetArt(b, art)
            Smooth(b)
            Smooth(icon)
            b:SetAllPoints(icon)
            m.borderArt = true
        end
        b:SetVertexColor(ns.QualityRGB(quality))
        b:Show()
        bordered = true
    elseif m.border then
        m.border:Hide()
    end
    size = size or icon:GetWidth() or 0
    ItemSlot(holder, icon, bordered and size >= SLOT_MIN and quality, size)
    return bordered, ClassMark(holder, icon, m, cls, size)
end

-- Round portraits as the client cuts them (portraits come square on black on this client): a MaskTexture,
-- as ForeverDungeonJournal, Leatrix Maps and Details use it here (Texture:SetMask did nothing), and the
-- gold ring around them (a file or an atlas; ForeverDungeonJournal uses both on Forever). RING_SCALE =
-- the ring's size for an icon of size 1.
local ROUND_MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local RING_FILE, RING_ATLAS = "Interface\\Common\\GoldRing", "UI-Character-Info-Honor-RewardRing"
W.RING_SCALE = 1.3
function W.RingArt() return W.Art(RING_FILE, RING_ATLAS) end

-- A round mask on the texture tex (made by owner); nil when the client has no mask textures.
function W.RoundMask(owner, tex)
    if not (owner.CreateMaskTexture and tex.AddMaskTexture) then return nil end
    local ok, mask = pcall(owner.CreateMaskTexture, owner)
    if not ok or not mask then return nil end
    mask:SetTexture(ROUND_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    mask:SetAllPoints(tex)
    tex:AddMaskTexture(mask)
    return mask
end

-- The gold ring around a round icon of size px made by owner; nil without ring art.
function W.Ring(owner, size)
    local art = W.RingArt()
    if not art then return nil end
    local ring = owner:CreateTexture(nil, "OVERLAY", nil, 1)
    ring:SetPoint("CENTER")
    W.SetArt(ring, art)
    if size then ring:SetSize(size * W.RING_SCALE, size * W.RING_SCALE) end
    return ring
end

-- Cuts a framed icon's picture round with the gold ring when the client has it (creatures), or square
-- again. Returns whether it is round (false when the client cannot cut it).
local function SetRound(button, round)
    if round and not button.roundMask then
        local mask = W.RoundMask(button, button.tex)
        if not mask then return false end
        button.roundMask, button.masked = mask, true
        button.ring = W.Ring(button, button:GetWidth() or 40) or false
        return true
    end
    if not button.roundMask then return false end
    if round ~= button.masked then
        if round then
            button.tex:AddMaskTexture(button.roundMask)
        else
            button.tex:RemoveMaskTexture(button.roundMask)
        end
        button.masked = round
    end
    if button.ring then
        if round then
            local size = (button:GetWidth() or 40) * W.RING_SCALE
            button.ring:SetSize(size, size)
            button.ring:Show()
        else
            button.ring:Hide()
        end
    end
    return round
end

-- Colour of the spellbook frame: gold (elite) or silver (rare) when the client has no art for the
-- classification, else untinted.
local function FrameTint(cls, classed)
    if classed or not CLASS_ART[cls] then return 1, 1, 1 end
    if cls == "elite" or cls == "worldboss" then return 1, 0.82, 0.3 end
    return 0.8, 0.85, 0.95
end

local function ShowFrame(button, shown, cls, classed)
    for _, t in ipairs({ button.frameBorder, button.frameShadow }) do
        if t then
            if shown then
                t:Show()
            else
                t:Hide()
            end
        end
    end
    if shown and button.frameBorder then button.frameBorder:SetVertexColor(FrameTint(cls, classed)) end
end

-- The look of a framed icon (W.IconFrame / W.Picture / W.PlainPicture). quality = an item's: its quality border instead of
-- the spellbook frame. cls = a creature's classification ("normal" or any other when unknown): a round
-- portrait in the gold ring like the client's unit frames, with the elite / rare art around it. Neither
-- = the spellbook frame.
function W.SetIconStyle(button, quality, cls)
    local round = SetRound(button, cls ~= nil and quality == nil)
    local bordered, classed = W.IconMarks(button, button.tex, quality, cls, button:GetWidth())
    ShowFrame(button, not (bordered or round), cls, classed)
end

-- Atlas names the client knows that contain text (case ignored), sorted; for /wcx diag atlas.
function W.FindAtlases(text)
    local out = {}
    if not (C_Texture and C_Texture.GetAtlasElements) then return out, false end
    local ok, list = pcall(C_Texture.GetAtlasElements)
    if not ok or type(list) ~= "table" then return out, false end
    local q = text:lower()
    for _, name in ipairs(list) do
        if type(name) == "string" and name:lower():find(q, 1, true) then out[#out + 1] = name end
    end
    table.sort(out)
    return out, true
end

-- The spellbook's frame around an icon button (made for 40 px icons; scaled to the button).
function W.IconFrame(button)
    button.frameBorder, button.frameShadow = false, false
    button.roundMask, button.ring, button.masked = false, false, false
    if not (W.HasAtlas("spellbook-item-iconframe") and button.CreateTexture) then return nil end
    local k = (button:GetWidth() or 40) / 40
    if W.HasAtlas("spellbook-item-iconframe-shadow") then
        local shadow = button:CreateTexture(nil, "BACKGROUND")
        shadow:SetAtlas("spellbook-item-iconframe-shadow", false)
        shadow:SetPoint("TOPLEFT", -12 * k, 3 * k)
        shadow:SetPoint("BOTTOMRIGHT", 2 * k, -8 * k)
        button.frameShadow = shadow
    end
    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetAtlas("spellbook-item-iconframe", false)
    border:SetPoint("TOPLEFT", -11 * k, 1 * k)
    border:SetPoint("BOTTOMRIGHT", 1 * k, -7 * k)
    button.frameBorder = border
    return border
end

-- Dragging turns a model; model.facing = where it looks (radians), kept by the caller across loads.
function W.DragToTurn(model)
    model.facing, model.dragX = 0, false
    model:EnableMouse(true)
    model:SetScript("OnMouseDown", function(self) self.dragX = GetCursorPosition and GetCursorPosition() or false end)
    model:SetScript("OnMouseUp", function(self) self.dragX = false end)
    model:SetScript("OnUpdate", function(self)
        if not self.dragX then return end
        local x = GetCursorPosition()
        self.facing = self.facing + (x - self.dragX) * 0.02
        self.dragX = x
        if self.SetFacing then self:SetFacing(self.facing) end
    end)
end

-- The dressing room opens behind the WorldCodex window (dialog strata): lifted until it closes.
local lifted = {}
local function Lift(frame)
    if not (frame and frame:IsShown()) then return end
    if lifted[frame] == nil then
        frame:HookScript("OnHide", function(self)
            if lifted[self] then self:SetFrameStrata(lifted[self]) end
            lifted[self] = false
        end)
    end
    if not lifted[frame] then lifted[frame] = frame:GetFrameStrata() end
    frame:SetFrameStrata("DIALOG")
    frame:Raise()
end

-- True while the player holds the client's "try on" click modifier (Ctrl unless rebound).
function W.DressUpClick()
    if IsModifiedClick then return IsModifiedClick("DRESSUP") and true or false end
    return IsControlKeyDown and IsControlKeyDown() or false
end

-- Ctrl-click on an item: shows it in the client's dressing room (which ignores items nobody can wear).
-- Returns true when the click was meant for that, so callers do nothing else with it.
function W.TryOn(itemId)
    if type(itemId) ~= "number" or not DressUpItemLink or not W.DressUpClick() then return false end
    if ns.InCombat() then
        ns.Print(ns.L["the dressing room can't be opened in combat"])
        return true
    end
    DressUpItemLink(ns.ItemLink(itemId))
    Lift(DressUpFrame)
    Lift(SideDressUpFrame)
    return true
end

-- True while the player holds the client's "link in chat" click modifier (Shift unless rebound).
function W.ChatLinkClick()
    if IsModifiedClick then return IsModifiedClick("CHATLINK") and true or false end
    return IsShiftKeyDown and IsShiftKeyDown() or false
end

-- Chat link of what a page, row or entry stands for: an item, a spell, or by source key a quest or the
-- item that was opened or processed. nil for everything else (NPCs, zones, ...).
function W.ChatLink(kind, id)
    if id == nil then return nil end
    if kind == "item" then return ns.ItemLink(id) end
    if kind == "spell" then return ns.Spells.Link(id) end
    local questId = ns.Quests.IdFromKey(id)
    if questId then return ns.Quests.Link(questId) end
    local input = ns.Lookup.InputItem(id)
    return input and ns.ItemLink(input) or nil
end

-- Shift-click on something with a chat link: puts the link into the open chat box (nothing happens without
-- one, as everywhere in the client). Returns true when the click was meant for that, so callers do nothing
-- else with it.
function W.LinkInChat(kind, id)
    if not ChatEdit_InsertLink or not W.ChatLinkClick() then return false end
    local link = W.ChatLink(kind, id)
    if not link then return false end
    ChatEdit_InsertLink(link)
    return true
end

-- A picture without the spellbook frame, for table rows: W.SetIconStyle gives it the quality border or the
-- round portrait with its ring and elite / rare art, nothing else.
function W.PlainPicture(parent, size)
    local p = CreateFrame("Frame", nil, parent)
    p:SetSize(size, size)
    p.tex = p:CreateTexture(nil, "ARTWORK")
    p.tex:SetAllPoints(p)
    p.frameBorder, p.frameShadow = false, false
    p.roundMask, p.ring, p.masked = false, false, false
    return p
end

W.SCROLLBAR = 26 -- room for the scroll bar right of a UIPanelScrollFrameTemplate
-- A framed picture (no mouse): p.tex is its texture, filled with Charts.SetIcon. The frame reaches out to
-- the left (the elite dragon 0.38 of the size, cut off by a scroll frame's edge), so it stands W.PICTURE_X
-- from the edge, with text W.PICTURE_GAP beside it.
W.PICTURE_X, W.PICTURE_GAP = 14, 12
function W.Picture(parent, size)
    local p = W.PlainPicture(parent, size)
    W.IconFrame(p)
    p.SetStyle = W.SetIconStyle
    return p
end

-- Section tabs under a window in the client's style (PanelTabButtonTemplate), else plain buttons.
-- tabs:Set({ {id=, label=} }) rebuilds them, tabs:Select(id) marks one; clicks call onClick(id).
function W.BottomTabs(f, onClick)
    local t = { buttons = {}, selected = false }
    local template = TemplateKnown("PanelTabButtonTemplate") and "PanelTabButtonTemplate" or nil
    local prefix = f:GetName()
    f.maxTabWidth = 160 -- read by the tab template when it sizes itself
    local function Make(i)
        local b
        local name = prefix and (prefix .. "Tab" .. i) or nil
        if template then
            local ok, made = pcall(CreateFrame, "Button", name, f, template)
            if ok and made then
                local text = made.Text or (name and _G[name .. "Text"])
                if IsObject(text) and IsObject(made.Left or (name and _G[name .. "Left"])) then
                    b = made
                    b.blizzard = true
                    -- the newer tab art sits side by side, the older one overlaps by design
                    b.gap = IsObject(made.LeftActive) and 3 or -15
                else
                    made:Hide()
                end
            end
        end
        if not b then
            b = W.Button(f, "", 100)
            b:SetHeight(22)
            b.gap = 2
        end
        b:SetScript("OnClick", function(self)
            if onClick then onClick(self.id) end
        end)
        return b
    end
    function t:Set(list)
        local prev
        for i, tab in ipairs(list) do
            local b = self.buttons[i] or Make(i)
            self.buttons[i] = b
            b.id = tab.id
            b:SetText(tab.label)
            if b.blizzard then
                if not (PanelTemplates_TabResize and pcall(PanelTemplates_TabResize, b, 0)) then b:SetWidth(110) end
            else
                b:SetWidth(math.max(80, math.min(140, #tostring(tab.label) * 7 + 20)))
            end
            b:ClearAllPoints()
            if prev then
                b:SetPoint("LEFT", prev, "RIGHT", b.gap, 0)
            else
                b:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 12, b.blizzard and 2 or 0)
            end
            b:Show()
            prev = b
        end
        for i = #list + 1, #self.buttons do
            self.buttons[i]:Hide()
            self.buttons[i].id = false
        end
        self:Select(self.selected)
    end
    -- the tabs on screen, from left to right
    function t:Shown()
        local out = {}
        for _, b in ipairs(self.buttons) do
            if b.id then out[#out + 1] = b end
        end
        return out
    end
    function t:Select(id)
        self.selected = id or false
        for _, b in ipairs(self.buttons) do
            local on = b.id and b.id == id
            if b.blizzard and PanelTemplates_SelectTab then
                pcall(on and PanelTemplates_SelectTab or PanelTemplates_DeselectTab, b)
            elseif on then
                b:LockHighlight()
            else
                b:UnlockHighlight()
            end
        end
    end
    return t
end

-- Page tabs above the book in the client's style (PanelTopTabButtonTemplate), else plain buttons.
-- tabs:Set({ {id=, label=, width=} }) rebuilds them from tabs.anchor (its bottom left is the bottom left
-- of the first tab, which stands on the page below), tabs:Select(id[, silent]) marks one and calls
-- onSelect(id). The tabs live in their own frame: the template adds every tab to its parent's Tabs list.
function W.Tabs(parent, onSelect)
    local t = { buttons = {}, list = {}, selected = nil }
    local template = TemplateKnown("PanelTopTabButtonTemplate") and "PanelTopTabButtonTemplate" or nil
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetAllPoints(parent)
    holder.maxTabWidth = 160 -- read by the tab template when it sizes itself
    local function Make()
        local b
        if template then
            local ok, made = pcall(CreateFrame, "Button", nil, holder, template)
            if ok and made then
                if IsObject(made.Text) and IsObject(made.Left) then
                    b = made
                    b.blizzard = true
                    b.gap = IsObject(made.LeftActive) and 3 or -15 -- as W.BottomTabs
                else
                    made:Hide()
                end
            end
        end
        if not b then
            b = W.Button(holder, "", 100)
            b:SetHeight(20)
            b.gap = 2
        end
        b:SetScript("OnClick", function(self) t:Select(self.id) end)
        return b
    end
    function t:Select(id, silent)
        self.selected = id
        for _, b in ipairs(self.buttons) do
            local on = b.id == id
            if b.blizzard and PanelTemplates_SelectTab then
                pcall(on and PanelTemplates_SelectTab or PanelTemplates_DeselectTab, b)
            elseif on then
                b:LockHighlight()
            else
                b:UnlockHighlight()
            end
        end
        if not silent and onSelect then onSelect(id) end
    end
    function t:Set(list)
        self.list = list
        local prev
        for i, tab in ipairs(list) do
            local b = self.buttons[i] or Make()
            self.buttons[i] = b
            b.id = tab.id
            b:SetText(tab.label)
            if b.blizzard then
                if not (PanelTemplates_TabResize and pcall(PanelTemplates_TabResize, b, 10)) then b:SetWidth(110) end
            else
                b:SetWidth(tab.width or math.max(70, math.min(140, #tostring(tab.label) * 7 + 16)))
            end
            b:ClearAllPoints()
            if prev then
                b:SetPoint("LEFT", prev, "RIGHT", b.gap, 0)
            else
                b:SetPoint("BOTTOMLEFT", self.anchor or parent, "BOTTOMLEFT", 0, 0)
            end
            b:Show()
            prev = b
        end
        for i = #list + 1, #self.buttons do
            self.buttons[i]:Hide()
        end
        self:Fit(#list)
    end
    -- Long labels (translations) share the room of the page: every tab gets narrower.
    function t:Fit(n)
        local total = 0
        for i = 1, n do
            total = total + self.buttons[i]:GetWidth() + (i > 1 and self.buttons[i].gap or 0)
        end
        if not self.room or total <= self.room then return end
        for i = 1, n do
            local b = self.buttons[i]
            local width = b:GetWidth() * self.room / total
            if not (b.blizzard and PanelTemplates_TabResize and pcall(PanelTemplates_TabResize, b, 0, width)) then
                b:SetWidth(width)
            end
        end
    end
    function t:Has(id)
        for _, tab in ipairs(self.list) do
            if tab.id == id then return true end
        end
        return false
    end
    return t
end

-- Search field in the client's style (SearchBoxTemplate: magnifier, "Search" placeholder, clear
-- button), else a plain input box. Its own scripts must be hooked, not replaced (W.OnEdit); onClear runs
-- after the clear button emptied it.
-- hint: grey text shown while the box is empty (the client's template only).
function W.SearchBox(parent, width, onClear, hint)
    local eb
    if TemplateKnown("SearchBoxTemplate") then
        local ok, made = pcall(CreateFrame, "EditBox", nil, parent, "SearchBoxTemplate")
        if ok and made then eb = made end
    end
    if eb then
        eb.blizzard = true
        eb:SetSize(width or 160, 20)
        eb:SetAutoFocus(false)
        if IsObject(eb.clearButton) and onClear then eb.clearButton:HookScript("OnClick", onClear) end
        if hint and IsObject(eb.Instructions) and eb.Instructions.SetText then eb.Instructions:SetText(hint) end
    else
        eb = W.Input(parent, width)
    end
    return eb
end

-- A small popup menu next to `anchor` (the client's own menus are not used, see W.Dropdown). entries =
-- { { label, checked = true|false|nil (a tick box), disabled = bool, fn = function() } }, read when it
-- opens. A click runs fn and closes the menu; a second W.Menu call on an open menu closes it. below: the
-- menu hangs under the anchor instead of beside it.
local MENU_ROW_H, MENU_PAD, TICK_W = 20, 10, 20

-- Popups (menus, choice lists) are opaque and lie above everything of the window they belong to, whose frames share
-- one strata. One is open at a time; a click anywhere else closes it.
local POPUP = {
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true,
    tileSize = 16,
    edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
}
local openPopup, openOwner

local function NewPopup(owner)
    local popup = CreateFrame("Frame", nil, owner, BACKDROP_TEMPLATE)
    if popup.SetBackdrop then
        popup:SetBackdrop(POPUP)
        popup:SetBackdropColor(0.06, 0.05, 0.04, 1)
        popup:SetBackdropBorderColor(0.7, 0.6, 0.4, 1)
    end
    popup:SetFrameStrata("FULLSCREEN_DIALOG")
    popup:SetClampedToScreen(true)
    popup:EnableMouse(true)
    popup:SetScript("OnHide", function(self) self:Hide() end) -- not open again with its window
    popup:Hide()
    return popup
end

-- The client's glowing help box (its own tutorials use it), else a popup's border. The caller sizes and places it.
function W.GlowBox(parent)
    if TemplateKnown("GlowBoxTemplate") then
        local ok, made = pcall(CreateFrame, "Frame", nil, parent, "GlowBoxTemplate")
        if ok and made then
            made:SetClampedToScreen(true)
            return made
        end
    end
    local box = NewPopup(parent)
    box:EnableMouse(false)
    return box
end

function W.ClosePopup()
    if openPopup then openPopup:Hide() end
    openPopup, openOwner = nil, nil
end

local function ShowPopup(popup, owner)
    W.ClosePopup()
    openPopup, openOwner = popup, owner
    popup:Show()
end

ns.RegisterEvent("GLOBAL_MOUSE_DOWN", function()
    -- the owner's own click closes it
    if openPopup and not (openPopup:IsMouseOver() or openOwner:IsMouseOver()) then W.ClosePopup() end
end)

function W.Menu(anchor, entries, below)
    local menu = type(anchor.wcxMenu) == "table" and anchor.wcxMenu or nil
    if menu and menu:IsShown() then return menu:Hide() end
    if not menu then
        menu = NewPopup(anchor)
        if below then
            menu:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -2)
        else
            menu:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 2, 0)
        end
        menu.rows = {}
        anchor.wcxMenu = menu
    end
    local width, indent = 120, 0
    for _, e in ipairs(entries) do
        if e.checked ~= nil then indent = TICK_W end
    end
    for i, e in ipairs(entries) do
        local b = menu.rows[i]
        if not b then
            b = CreateFrame("Button", nil, menu)
            b:SetHeight(MENU_ROW_H)
            b:SetPoint("TOPLEFT", MENU_PAD, -MENU_PAD - (i - 1) * MENU_ROW_H)
            local hl = b:CreateTexture(nil, "HIGHLIGHT")
            hl:SetAllPoints()
            W.Color(hl, 1, 1, 1, 0.1)
            b.check = b:CreateTexture(nil, "ARTWORK")
            b.check:SetSize(16, 16)
            b.check:SetPoint("LEFT", 0, 0)
            b.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
            b.box = b:CreateTexture(nil, "BACKGROUND")
            b.box:SetSize(16, 16)
            b.box:SetPoint("LEFT", 0, 0)
            b.box:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
            b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            b.text:SetJustifyH("LEFT")
            b:SetScript("OnClick", function(self)
                menu:Hide()
                if self.entry.fn then self.entry.fn() end
            end)
            menu.rows[i] = b
        end
        b.entry = e
        b.text:SetPoint("LEFT", indent, 0)
        b.text:SetText(e.label)
        b.text:SetTextColor(e.disabled and 0.5 or 1, e.disabled and 0.5 or 1, e.disabled and 0.5 or 1)
        b.box:SetShown(e.checked ~= nil)
        b.check:SetShown(e.checked == true)
        b:SetEnabled(not e.disabled)
        width = math.max(width, (b.text:GetStringWidth() or 0) + indent + 4)
        b:Show()
    end
    for i = #entries + 1, #menu.rows do
        menu.rows[i]:Hide()
    end
    for i = 1, #entries do
        menu.rows[i]:SetWidth(width)
    end
    menu:SetSize(width + 2 * MENU_PAD, #entries * MENU_ROW_H + 2 * MENU_PAD)
    ShowPopup(menu, anchor)
    return menu
end

-- Choice button with a popup list (the client's own dropdown menus are not used: MenuUtil is not
-- confirmed on WoW Forever). options = { {value, label} } or a function returning them, read when the
-- list opens; the first entry is always `anyLabel` with the value "" (= no choice). onChange(value).
-- :SetValue(v) / :GetValue(). The list scrolls with the mouse wheel.
local DROPDOWN_ROWS, DROPDOWN_ROW_H = 14, 18
function W.Dropdown(parent, width, options, anyLabel, onChange)
    local dd = W.Button(parent, anyLabel, width)
    dd.value = ""
    dd.options = options
    local popup, offset, list = nil, 0, {}

    local function Options()
        local out = { { "", anyLabel } }
        local o = type(dd.options) == "function" and dd.options() or dd.options or {}
        for _, e in ipairs(o) do
            out[#out + 1] = e
        end
        return out
    end

    function dd:SetValue(v)
        self.value = v == nil and "" or v
        local label = anyLabel
        for _, e in ipairs(Options()) do
            if e[1] == self.value then label = e[2] end
        end
        self:SetText(tostring(label))
    end
    function dd:GetValue() return self.value end

    local function Render()
        for i, b in ipairs(popup.rows) do
            local e = list[offset + i]
            b.entry = e
            if e then
                b.text:SetText((e[1] == dd.value and "|cffffd100" or "") .. tostring(e[2]))
                b:Show()
            else
                b:Hide()
            end
        end
    end

    local function Build()
        popup = NewPopup(dd)
        popup:SetPoint("TOPLEFT", dd, "BOTTOMLEFT", 0, -2)
        popup.rows = {}
        local w = math.max(width, 160)
        for i = 1, DROPDOWN_ROWS do
            local b = CreateFrame("Button", nil, popup)
            b:SetSize(w - 12, DROPDOWN_ROW_H)
            b:SetPoint("TOPLEFT", 6, -6 - (i - 1) * DROPDOWN_ROW_H)
            local hl = b:CreateTexture(nil, "HIGHLIGHT")
            hl:SetAllPoints()
            W.Color(hl, 1, 1, 1, 0.1)
            b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            b.text:SetPoint("LEFT", 2, 0)
            b.text:SetWidth(w - 16)
            b.text:SetJustifyH("LEFT")
            b:SetScript("OnClick", function(self)
                popup:Hide()
                if not self.entry then return end
                dd:SetValue(self.entry[1])
                if onChange then onChange(dd.value) end
            end)
            popup.rows[i] = b
        end
        popup:EnableMouseWheel(true)
        popup:SetScript("OnMouseWheel", function(_, delta)
            offset = math.max(0, math.min(#list - DROPDOWN_ROWS, offset - delta * 3))
            Render()
        end)
        popup.width = w
    end

    dd:SetScript("OnClick", function()
        if popup and popup:IsShown() then return popup:Hide() end
        if not popup then Build() end
        list, offset = Options(), 0
        popup:SetSize(popup.width, math.min(#list, DROPDOWN_ROWS) * DROPDOWN_ROW_H + 12)
        Render()
        ShowPopup(popup, dd)
    end)
    dd:HookScript("OnHide", function()
        if popup then popup:Hide() end
    end)
    return dd
end

-- Sets a script of an edit box made by W.SearchBox (hooked on the client's template, which needs its own).
function W.OnEdit(eb, event, fn)
    if eb.blizzard and eb.HookScript then
        eb:HookScript(event, fn)
    else
        eb:SetScript(event, fn)
    end
end

return W
