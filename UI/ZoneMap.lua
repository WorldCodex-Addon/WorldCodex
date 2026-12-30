-- The map of the Zones section (UI/Browser.lua): one map in three levels. A zone with a pin for everything
-- recorded there, its continent, and the world with both continents. A left click goes into the zone or
-- continent under the mouse (the client's own highlight shows it), a right click zooms out; a click on a
-- pin opens its page, its tooltip shows the facts. It covers the book and can be dragged and enlarged with
-- the mouse wheel; a panel on it says where it is and has the filter box and the buttons that show and hide
-- kinds of pins. While an entry is open on the right page the map has the left one, without the panel.
local _, ns = ...

local L = ns.L
local W = ns.Widgets
local Lk = ns.Lookup
local P = ns.Page
local Z = {}
ns.ZoneMap = Z

local DEFAULT_ASPECT = 1.5 -- width / height of the client's map art
local ARROW_PX, PIN_PX = 28, 22
local PICKED = 1.5 -- the pin opened last is larger
local COLUMN, PAD, MARGIN = 190, 12, 10 -- the panel on the map: its contents' width, padding, distance to the edge
local PANEL_ROOM = COLUMN + 2 * PAD + 2 * MARGIN -- the map can be dragged out from under it
local ZOOM_STEP, MAX_ZOOM = 1.25, 4 -- 1 = the map covers the book
local START_ZOOM = 2 -- the most a zone starts with
local ROW, GAP = 26, 14
local FILTER_H = 24
local TIP_DROPS = 6
Z.MAX_PINS = 300
-- the "!" of the client's quest givers: easier to find between portraits than the quest icon of the lists
local QUEST_ICON = "Interface\\GossipFrame\\AvailableQuestIcon"

-- What the buttons on the panel show and hide: a section of Lookup.ZoneModel, or its rows that pass `test`.
-- Creatures are normal, elite or rare (rare elites and world bosses are rare).
local LABEL = ns.PageZone.SECTION_LABEL
Z.GROUPS = {
    {
        id = "creatures",
        label = LABEL.creatures,
        section = "creatures",
        test = function(r) return r.cls ~= "elite" and not Lk.RARE[r.cls] end,
    },
    {
        id = "elites",
        label = L["Elite creatures"],
        section = "creatures",
        test = function(r) return r.cls == "elite" end,
    },
    { id = "rares", label = LABEL.rares, section = "rares" },
    { id = "npcs", label = LABEL.npcs, section = "npcs" },
    { id = "quests", label = LABEL.quests, section = "quests" },
    { id = "gathering", label = LABEL.gathering, section = "gathering" },
    { id = "objects", label = LABEL.objects, section = "objects" },
}

local function GroupRows(map, group)
    local rows = {}
    for _, r in ipairs(Lk.ZoneModel(map).sections[group.section]) do
        if not group.test or group.test(r) then rows[#rows + 1] = r end
    end
    return rows
end

-- ---------------------------------------------------------------- levels

local function HasArt(map) return map and ns.MapPins.MapAspect(map) ~= nil end

-- The continents with a recorded zone whose art the client has, by map id.
function Z.Continents()
    local seen, out = {}, {}
    for map in pairs(Lk.AllZones()) do
        local continent = map > 0 and ns.Continent(map)
        if continent and not seen[continent] then
            seen[continent] = true
            if HasArt(continent) then out[#out + 1] = continent end
        end
    end
    table.sort(out)
    return out
end

-- How many zones of a continent have something recorded.
local function CountZones(continent)
    local n = 0
    for map in pairs(Lk.AllZones()) do
        if map > 0 and map ~= continent and ns.Continent(map) == continent then n = n + 1 end
    end
    return n
end

-- One level out: a zone's continent, a continent's world map; without a world map the next continent,
-- so every one can still be reached. nil on the world map.
function Z.Out(map)
    local level = ns.MapLevel(map)
    if level == "world" then return nil end
    local continents = Z.Continents()
    if level == "zone" then return ns.Continent(map) or continents[1] end
    local world = ns.MapParent(map)
    if HasArt(world) then return world end
    for i, continent in ipairs(continents) do
        if continent == map then return continents[i % #continents + 1] end
    end
    return continents[1]
end

-- The levels from the outermost to `map` itself.
function Z.Path(map)
    local path = { map }
    local level = ns.MapLevel(map)
    if level == "zone" then
        local continent = ns.Continent(map)
        if not continent then return path end
        table.insert(path, 1, continent)
    end
    local world = level ~= "world" and ns.MapParent(path[1])
    if HasArt(world) then table.insert(path, 1, world) end
    return path
end

-- The map to start with: the player's zone, else a continent.
function Z.Home()
    local here = ns.PlayerLocation()
    here = here and (ns.ZoneOfMap(here) or here)
    return HasArt(here) and here or Z.Continents()[1]
end

-- ---------------------------------------------------------------- pins

local pins = { map = false, list = {} } -- of the zone drawn last, until data changes
local changes = 0
local function Forget()
    pins.map = false
    changes = changes + 1
end
for _, event in ipairs({ "DATA_CHANGED", "SETTINGS_CHANGED" }) do
    ns.On(event, Forget)
end

-- Every spot recorded in a zone, each source's main spot before any second one (so a full map leaves out
-- no source), with the groups its source belongs to. Part of a job: a big zone has hundreds.
local function ZonePins(map, near, aspect)
    if pins.map == map then return pins.list end
    local before = changes
    local groups, keys = {}, {}
    for _, group in ipairs(Z.GROUPS) do
        for _, r in ipairs(GroupRows(map, group)) do
            if not groups[r.key] then
                groups[r.key] = {}
                keys[#keys + 1] = r.key
            end
            groups[r.key][group.id] = true
        end
    end
    local first, more, seen = {}, {}, {}
    for _, m in ipairs(ns.MapPins.Markers(map, { zone = map, keys = keys, all = true }, nil, near, aspect)) do
        m.groups, m.search = groups[m.key], m.name:lower()
        local list = seen[m.key] and more or first
        seen[m.key] = true
        list[#list + 1] = m
    end
    for _, m in ipairs(more) do
        first[#first + 1] = m
    end
    if changes == before then
        pins.map, pins.list = map, first
    end
    return first
end

local function Wanted(m, hidden, text)
    if text ~= "" and not m.search:find(text, 1, true) then return false end
    for id in pairs(m.groups) do
        if not hidden[id] then return true end
    end
    return false
end

-- What a pin stands for: name, kind and level, and its drops (a quest's rewards) with their rates.
local function PinTooltip(b)
    if not GameTooltip then return end
    local facts = ns.Report.SourceFacts(b.marker.key)
    GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
    GameTooltip:AddLine(facts.title, 1, 1, 1)
    GameTooltip:AddLine(facts.subtitle, 0.7, 0.7, 0.7)
    local shown = 0
    for _, section in ipairs(facts.sections) do
        for _, row in ipairs(section.rows) do
            if row.itemId and row.value and shown < TIP_DROPS then
                shown = shown + 1
                GameTooltip:AddDoubleLine(row.name, row.value, 1, 1, 1, 0.8, 0.8, 0.8)
            end
        end
    end
    GameTooltip:AddLine(L["Click to open its page."], 0.5, 0.5, 0.5)
    GameTooltip:Show()
end

local StartDrag, StopDrag

local function Pin(plot, i)
    local b = plot.pins[i]
    if b then return b end
    b = ns.MapPins.NewMarker(plot.top)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:SetScript("OnEnter", PinTooltip)
    b:RegisterForDrag("LeftButton")
    b:SetScript("OnMouseDown", function() plot.dragged = false end)
    b:SetScript("OnDragStart", function() StartDrag(plot) end)
    b:SetScript("OnDragStop", function() StopDrag(plot) end)
    b:SetScript("OnClick", function(self, button)
        if plot.dragged then return end
        if button == "RightButton" then return plot.opts.onOut() end
        if not W.LinkInChat("source", self.marker.key) then plot.opts.onPin(self.marker.key) end
    end)
    plot.pins[i] = b
    return b
end

-- Size and place of marker m's pin on the map as large as it is now.
local function PinPlace(plot, m)
    local size = m.kind == "quest" and PIN_PX or ns.MapPins.MarkerSize(PIN_PX, m.weight, plot.maxW)
    return m.key == plot.picked and size * PICKED or size, m.x * plot.w, m.y * plot.h
end

-- Draws marker m on a pin.
local function DrawPin(plot, b, m)
    ns.MapPins.ShowMarker(b, m, PinPlace(plot, m))
    if m.kind == "quest" then b.icon:SetTexture(QUEST_ICON) end
    if b.ring then b.ring:SetShown(m.kind ~= "quest") end
end

-- Chooses the markers of `list` that get a pin (plot.shown).
local function ChoosePins(plot, view, list)
    plot.shown, plot.maxW = {}, 1
    for _, m in ipairs(list) do
        plot.maxW = math.max(plot.maxW, m.weight)
        if #plot.shown < Z.MAX_PINS and Wanted(m, view.hidden, view.text) then plot.shown[#plot.shown + 1] = m end
    end
end

local function HidePins(plot)
    for _, b in ipairs(plot.pins) do
        b:Hide()
    end
end

-- Shows the pins of the chosen markers, all of them at once. A marker that has no pin yet gets one before that,
-- out of sight: part of a job, as the client needs a while for hundreds of portraits.
local function ShowPins(plot)
    local shown, pinOf, free = plot.shown, {}, {}
    for _, m in ipairs(shown) do
        pinOf[m] = false
    end
    for _, b in ipairs(plot.pins) do
        if pinOf[b.marker] == false then
            pinOf[b.marker] = b
        else
            free[#free + 1] = b
        end
    end
    for _, m in ipairs(shown) do
        if not pinOf[m] then
            local b = table.remove(free) or Pin(plot, #plot.pins + 1)
            DrawPin(plot, b, m)
            b:Hide()
            pinOf[m] = b
            ns.Yield(64)
            if plot.shown ~= shown then return end -- others were chosen meanwhile
        end
    end
    HidePins(plot)
    for m, b in pairs(pinOf) do
        ns.MapPins.PlaceMarker(b, PinPlace(plot, m))
        b:SetFrameLevel(plot.top:GetFrameLevel() + (m.key == plot.picked and 3 or 1))
        b:Show()
    end
    plot.loading:Hide()
end

-- Portraits that arrived late, on the pins that are shown.
local function RedrawPins(plot)
    for _, b in ipairs(plot.pins) do
        if b:IsShown() then DrawPin(plot, b, b.marker) end
        ns.Yield(64)
    end
end

-- Moves the pins to their places after the map changed its size.
local function MovePins(plot)
    for _, b in ipairs(plot.pins) do
        if b:IsShown() then ns.MapPins.PlaceMarker(b, PinPlace(plot, b.marker)) end
    end
end

local function ShowPlayer(plot)
    plot.player:Hide()
    if ns.MapLevel(plot.map) == "world" then return end -- positions do not convert to it
    local zone, zx, zy = ns.PlayerLocation()
    if not (zone and zx) then return end
    -- a position of the other continent converts to nothing useful
    if zone ~= plot.map and ns.Continent(zone) ~= (ns.Continent(plot.map) or false) then return end
    local x, y = ns.Nav.Convert(zone, zx, zy, plot.map)
    if not (x and x >= 0 and x <= 1 and y >= 0 and y <= 1) then return end
    plot.player:ClearAllPoints()
    plot.player:SetPoint("CENTER", plot, "TOPLEFT", x * plot.w, -y * plot.h)
    plot.player:SetRotation(GetPlayerFacing and ns.Call(GetPlayerFacing) or 0)
    plot.player:Show()
end

-- ---------------------------------------------------------------- moving and enlarging

-- Offset of the map along one axis: no gap at the edges while it is larger than the room, else centred.
local function Keep(offset, size, room)
    if size <= room then return (room - size) / 2 end
    return math.max(room - size, math.min(0, offset))
end

-- The width of the book the map can be seen in: its left page while an entry is open, else what the panel leaves.
local function Room(plot) return plot.half and P.HALF_W or P.WIDE_W - PANEL_ROOM end

-- Puts the map's top left corner at (x, y) of the book, y downwards.
local function MoveTo(plot, x, y)
    plot.x = Keep(x, plot.w, Room(plot))
    plot.y = Keep(y, plot.h, P.WIDE_H)
    plot:ClearAllPoints()
    plot:SetPoint("TOPLEFT", plot.window, "TOPLEFT", plot.x, -plot.y)
end

-- The view a map starts with: all pins of a zone, as large as they fit beside the panel; else the middle of
-- the map. Returns the zoom and the point (shares of the map) for the middle of `room`.
local function StartView(plot)
    local x1, x2, y1, y2 = 1, 0, 1, 0
    for _, m in ipairs(plot.shown) do
        x1, x2 = math.min(x1, m.x), math.max(x2, m.x)
        y1, y2 = math.min(y1, m.y), math.max(y2, m.y)
    end
    local room, edge = Room(plot), 2 * PIN_PX
    if x1 > x2 then return 1, 0.5, 0.5, plot.half and room or P.WIDE_W end
    local fit = math.min(
        (room - 2 * edge) / math.max(0.01, (x2 - x1) * plot.w),
        (P.WIDE_H - 2 * edge) / math.max(0.01, (y2 - y1) * plot.h)
    )
    return math.max(1, math.min(START_ZOOM, fit)), (x1 + x2) / 2, (y1 + y2) / 2, room
end

-- Moves the map so that the pin opened last is on the page.
local function ShowPicked(plot)
    for _, m in ipairs(plot.shown) do
        if m.key == plot.picked then
            local x, y = m.x * plot.w, m.y * plot.h
            local seenX = plot.x + x > PIN_PX and plot.x + x < Room(plot) - PIN_PX
            local seenY = plot.y + y > PIN_PX and plot.y + y < P.WIDE_H - PIN_PX
            if seenX and seenY then return end
            return MoveTo(plot, Room(plot) / 2 - x, P.WIDE_H / 2 - y)
        end
    end
end

-- The cursor in the map's own units, from the bottom left of the screen.
local function Cursor(plot)
    if not GetCursorPosition then return nil end
    local x, y = GetCursorPosition()
    local scale = plot:GetEffectiveScale()
    return x / scale, y / scale
end

function StartDrag(plot)
    local x, y = Cursor(plot)
    if not x then return end
    plot.dragged = true -- the button's release is no click
    plot.drag = { cx = x, cy = y, x = plot.x, y = plot.y }
    plot.hoverArt:Hide()
    plot.over = false
    if GameTooltip then GameTooltip:Hide() end
end

function StopDrag(plot) plot.drag = false end

local function Drag(plot)
    local d = plot.drag
    local x, y = Cursor(plot)
    MoveTo(plot, d.x + x - d.cx, d.y - (y - d.cy))
end

-- ---------------------------------------------------------------- mouse

-- The zone or continent under the mouse and the position on the map; nil where there is none.
local function UnderMouse(plot)
    local left, top = plot:GetLeft(), plot:GetTop()
    local cx, cy = Cursor(plot)
    if not (left and top and cx) then return nil end
    local x, y = (cx - left) / plot.w, (top - cy) / plot.h
    if x < 0 or x > 1 or y < 0 or y > 1 then return nil end
    return ns.MapAt(plot.map, x, y), x, y
end

-- Lays the client's highlight of the area at (x, y) over the map; hides it where there is none.
local function ShowHighlight(plot, x, y)
    local tex = plot.hoverArt
    tex:Hide()
    local get = C_Map and C_Map.GetMapHighlightInfoAtPosition
    if not get then return end
    -- file, atlas, part of the file used (u, v), size and top left corner as shares of the map
    local ok, file, atlas, u, v, tw, th, left, top = pcall(get, plot.map, x, y)
    if not (ok and tw and th and left and top and tw > 0 and th > 0) then return end
    if atlas and atlas ~= "" then
        tex:SetAtlas(atlas)
    elseif file and file ~= 0 then
        tex:SetTexture(file)
        tex:SetTexCoord(0, u, 0, v)
    else
        return
    end
    tex:ClearAllPoints()
    tex:SetSize(tw * plot.w, th * plot.h)
    tex:SetPoint("TOPLEFT", plot, "TOPLEFT", left * plot.w, -top * plot.h)
    tex:Show()
end

local function ShowTooltip(plot, map)
    if not GameTooltip then return end
    GameTooltip:SetOwner(plot, "ANCHOR_CURSOR_RIGHT", 12, 0)
    GameTooltip:AddLine(ns.MapName(map), 1, 0.82, 0)
    if ns.MapLevel(map) == "zone" then
        for _, row in ipairs(ns.PageZone.Facts(map).sections[1].rows) do
            if row.label then
                GameTooltip:AddDoubleLine(row.label, row.value, 0.8, 0.8, 0.8, 1, 1, 1)
            else
                GameTooltip:AddLine(row.note, 0.6, 0.6, 0.6)
            end
        end
    else
        GameTooltip:AddDoubleLine(L["Zones"], ns.Num(CountZones(map)), 0.8, 0.8, 0.8, 1, 1, 1)
    end
    GameTooltip:Show()
end

local function Unhover(plot)
    plot.over = false
    plot.hoverArt:Hide()
    if GameTooltip and GameTooltip:IsOwned(plot) then GameTooltip:Hide() end
end

-- Redraws only when the mouse reaches another area.
local function Hover(plot)
    local map, x, y = UnderMouse(plot)
    if (map or false) == plot.over then return end
    if not map then return Unhover(plot) end
    plot.over = map
    ShowHighlight(plot, x, y)
    ShowTooltip(plot, map)
end

local function Click(plot, button)
    if plot.dragged then return end
    if button == "RightButton" then return plot.opts.onOut() end
    local map = UnderMouse(plot)
    if map then plot.opts.onGo(map) end
end

-- ---------------------------------------------------------------- the frame

-- The map itself. `window` = the frame over the book it is moved in.
local function CreatePlot(window, opts)
    local plot = CreateFrame("Button", nil, window)
    plot.window, plot.x, plot.y, plot.zoom = window, 0, 0, 1
    plot.drag, plot.dragged = false, false
    plot.opts, plot.pins, plot.shown, plot.maxW = opts, {}, {}, 1
    plot.half = false
    plot.map, plot.over, plot.inside, plot.picked, plot.w, plot.h = false, false, false, false, 1, 1
    if plot.SetClipsChildren then plot:SetClipsChildren(true) end
    plot.hoverArt = plot:CreateTexture(nil, "ARTWORK")
    plot.hoverArt:SetBlendMode("ADD")
    plot.hoverArt:Hide()
    plot.top = CreateFrame("Frame", nil, plot) -- pins and player above the highlight
    plot.top:SetAllPoints()
    plot.player = plot.top:CreateTexture(nil, "OVERLAY")
    plot.player:SetTexture("Interface\\Minimap\\MinimapArrow")
    plot.player:SetSize(ARROW_PX, ARROW_PX)
    plot:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    -- not IsMouseOver: that is also true over a pin, which has its own tooltip
    plot:SetScript("OnEnter", function(self) self.inside = true end)
    plot:SetScript("OnLeave", function(self)
        self.inside = false
        Unhover(self)
    end)
    plot:SetScript("OnHide", function(self)
        self.inside = false
        StopDrag(self)
        Unhover(self)
    end)
    plot:SetScript("OnUpdate", function(self)
        if self.drag then return Drag(self) end
        if self.inside then Hover(self) end
    end)
    plot:RegisterForDrag("LeftButton")
    plot:SetScript("OnMouseDown", function(self) self.dragged = false end)
    plot:SetScript("OnDragStart", StartDrag)
    plot:SetScript("OnDragStop", StopDrag)
    plot:SetScript("OnClick", Click)
    return plot
end

-- The buttons that show and hide the pins of a group; a right click shows only that group.
local function GroupButtons(plot, view)
    local list = {}
    for _, group in ipairs(Z.GROUPS) do
        local n = #GroupRows(view.map, group)
        if n > 0 then
            list[#list + 1] = {
                label = string.format("%s (%d)", group.label, n),
                width = COLUMN,
                on = not view.hidden[group.id],
                fn = function(_, button) plot.opts.onGroup(group.id, button == "RightButton") end,
            }
        end
    end
    return list
end

-- The buttons that lead to other maps: the levels above, the player's zone.
local function WayButtons(plot, view)
    local list = {}
    local function add(label, fn) list[#list + 1] = { label = label, width = COLUMN, fn = fn } end
    local path = Z.Path(view.map)
    for i = #path - 1, 1, -1 do
        add(ns.MapName(path[i]), function() plot.opts.onGo(path[i]) end)
    end
    local home = Z.Home()
    if home and home ~= view.map then add(L["My zone"], function() plot.opts.onGo(home) end) end
    return list
end

local HINT = {
    zone = L["Click a pin to open its page, right-click to zoom out."],
    continent = L["Click a zone to see it, right-click to zoom out."],
    world = L["Click a continent to see it."],
}

-- The panel on the map, from top to bottom: name, button for the zone's page, filter box (put there by UI/Browser.lua at filterX,
-- filterY; 0 = none), kinds of pins, ways to other maps, a hint.
local function ShowPanel(fr, view)
    local level = ns.MapLevel(view.map)
    local right = PAD + COLUMN
    fr.title:SetText(ns.MapName(view.map))
    local y = PAD + fr.title:GetStringHeight() + GAP
    fr.filterX, fr.filterY = PAD + 4, 0 -- the search box's border reaches out to the left
    local groups = {}
    fr.page:Hide()
    if level == "zone" then
        local function OpenPage() P.Show({ type = "zone", id = view.map }, "list") end
        fr.page:Set({ { label = L["Open page"], width = COLUMN, fn = OpenPage } }, { x = PAD, y = y, right = right })
        y = y + ROW + GAP
        fr.filterY = y
        y = y + FILTER_H + GAP
        groups = GroupButtons(fr.plot, view)
    end
    local rows = fr.groups:Set(groups, { x = PAD, y = y, right = right })
    for _, b in ipairs(fr.groups.buttons) do
        b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    end
    if rows > 0 then y = y + rows * ROW + GAP end
    y = y + fr.ways:Set(WayButtons(fr.plot, view), { x = PAD, y = y, right = right }) * ROW + GAP
    fr.hint:SetPoint("TOPLEFT", PAD, -y)
    local hint = HINT[level] .. "\n" .. L["Drag the map to move it, turn the mouse wheel to enlarge it."]
    if rows > 0 then hint = hint .. "\n" .. L["Right-click a kind to show only that one."] end
    fr.hint:SetText(hint)
    fr.side:SetHeight(y + fr.hint:GetStringHeight() + PAD)
end

local function ColumnText(fr, role)
    local fs = W.Text(fr, role)
    fs:SetWidth(COLUMN)
    fs:SetJustifyH("LEFT")
    return fs
end

local function CreatePanel(fr)
    local side = CreateFrame("Frame", nil, fr, W.BACKDROP_TEMPLATE)
    W.ApplyBackdrop(side, 0.8)
    side:SetPoint("TOPRIGHT", -MARGIN, -MARGIN)
    side:SetWidth(COLUMN + 2 * PAD)
    side:SetFrameLevel(fr.plot.top:GetFrameLevel() + 20) -- above every pin
    side:EnableMouse(true) -- no clicks through to the map
    fr.side = side
    fr.page, fr.groups, fr.ways = W.ButtonRow(side, ROW), W.ButtonRow(side, ROW), W.ButtonRow(side, ROW)
    fr.title, fr.hint = ColumnText(side, "frameTitle"), ColumnText(side, "frameMuted")
    fr.title:SetPoint("TOPLEFT", PAD, -PAD)
end

-- The map on a wide page tab (UI/Page.lua). opts = { onGo = fn(map), onOut = fn(), onPin = fn(key),
-- onGroup = fn(group id, only), onPanel = fn() after the panel was laid out }. frame:Draw(view): view = { map, hidden = { [group id] = true }, text = only pins
-- whose name contains it (lower case), picked = the key opened last,
-- half = only the left page is free }.
function Z.New(parent, opts)
    local fr = CreateFrame("Frame", nil, parent)
    fr:SetAllPoints(parent)
    local back = fr:CreateTexture(nil, "BACKGROUND")
    back:SetAllPoints()
    W.Color(back, 0.05, 0.05, 0.06, 1)
    -- a scroll frame, because it cuts off what is outside for the mouse too
    local scroll = CreateFrame("ScrollFrame", nil, fr)
    scroll:SetAllPoints()
    local window = CreateFrame("Frame", nil, scroll)
    window:SetSize(P.WIDE_W, P.WIDE_H)
    scroll:SetScrollChild(window)
    fr.plot = CreatePlot(window, opts)
    fr.view, fr.filterX, fr.filterY = false, 0, 0
    CreatePanel(fr)
    -- above the pins, in the middle of what the map is seen in
    local note = CreateFrame("Frame", nil, fr)
    note:SetAllPoints()
    note:SetFrameLevel(fr.side:GetFrameLevel())
    fr.plot.loading = W.Text(note, "frameTitle")
    fr.plot.loading:SetPoint("CENTER", note, "LEFT", P.HALF_W / 2, 0)
    fr.plot.loading:SetText(L["Loading..."])
    fr.plot.loading:Hide()

    -- the size of a map at zoom 1 (it covers the book) and its width / height
    local function Cover(map)
        local aspect = ns.MapPins.MapAspect(map) or DEFAULT_ASPECT
        return math.max(P.WIDE_W, P.WIDE_H * aspect), aspect
    end

    local function Resize(plot, zoom)
        local cover, aspect = Cover(plot.map)
        plot.zoom, plot.w, plot.h = zoom, cover * zoom, cover * zoom / aspect
        plot:SetSize(plot.w, plot.h)
    end

    -- the art of the map in its size, and the player on it
    local function DrawMap(plot)
        Unhover(plot)
        ns.MapPins.DrawMapArt(plot, plot.map, plot.w, plot.h)
        ShowPlayer(plot)
    end

    -- Everything but the pins; `list` = the zone's markers.
    local function Show(view, list)
        local plot = fr.plot
        local another = plot.map ~= view.map
        plot.map, plot.picked, plot.half = view.map, view.picked, view.half or false
        fr.side:SetShown(not plot.half)
        ChoosePins(plot, view, list)
        if another then
            HidePins(plot)
            Resize(plot, 1)
            local zoom, x, y, room = StartView(plot)
            Resize(plot, zoom)
            MoveTo(plot, room / 2 - x * plot.w, P.WIDE_H / 2 - y * plot.h)
        elseif plot.half then
            ShowPicked(plot)
        end
        DrawMap(plot)
        ShowPanel(fr, view)
        opts.onPanel()
    end

    -- A zone whose markers are not known yet appears when a job has collected them, its pins when all are drawn.
    function fr:Draw(view)
        self.view = view
        local list = pins.map == view.map and pins.list
        if ns.MapLevel(view.map) ~= "zone" then list = {} end
        if list then Show(view, list) end
        self.plot.loading:Show()
        ns.RunJob("zoneMap", function()
            if not list then
                local cover, aspect = Cover(view.map)
                Show(view, ZonePins(view.map, PIN_PX / cover, aspect))
                ns.Yield(64)
            end
            ShowPins(self.plot)
        end)
    end

    -- One step closer (delta 1) or further away (-1), down to the whole map; the point under the mouse stays there.
    function fr:Zoom(delta)
        local plot = self.plot
        local whole = math.min(Room(plot) / plot.w, P.WIDE_H / plot.h) * plot.zoom
        local zoom = math.max(whole, math.min(MAX_ZOOM, plot.zoom * ZOOM_STEP ^ delta))
        if zoom == plot.zoom then return end
        local left, top = plot:GetLeft(), plot:GetTop()
        local cx, cy = Cursor(plot)
        if not (left and top and cx) then return end
        local x, y, grown = cx - left, top - cy, zoom / plot.zoom
        Resize(plot, zoom)
        DrawMap(plot)
        MovePins(plot)
        MoveTo(plot, plot.x + x - x * grown, plot.y + y - y * grown)
    end
    fr.plot:EnableMouseWheel(true)
    fr.plot:SetScript("OnMouseWheel", function(_, delta) fr:Zoom(delta) end)

    -- portraits that arrive late, all of a batch at once
    local waiting = false
    ns.On("PORTRAITS", function()
        if waiting or not fr:IsVisible() then return end
        waiting = true
        ns.After(1, function()
            waiting = false
            if fr:IsVisible() then ns.RunJob("zonePins", function() RedrawPins(fr.plot) end) end
        end)
    end)
    Z.last = fr -- the one map (UI/Browser.lua puts its filter box on it)
    return fr
end
