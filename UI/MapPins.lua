local _, ns = ...

-- Marks on the world map where things were recorded: the source, item or zone shown with "Show on map", and
-- the source currently navigated to (with the target point). Both work without each other. One icon per
-- spot (neighbouring spawn cells grouped, Nav.Hotspots): the creature's portrait, the item's icon or the
-- kind's icon, larger where more was recorded; hovering names it, a click opens its page.
local P = {}
ns.MapPins = P

local L = ns.L
local W = ns.Widgets
local pool = {} -- marker buttons, reused
local shownMap, shownKey, shownFocus, shownScale
local CanvasScale
local overlay

-- At most this many cells for an item (union of its sources) so huge datasets stay cheap.
P.MAX_PINS = 600
P.ITEM_SOURCES = 20
-- At most this many icons on the map, the heaviest spots first.
P.MAX_MARKERS = 150
-- Icon size on screen (pixels at map scale 1), whatever the map's zoom.
P.ICON_PX = 24
-- Round mask for icons and portraits (portraits come square on black on this client), as a MaskTexture
-- like ForeverDungeonJournal, Leatrix Maps and Details use it here; Texture:SetMask did nothing.
local ROUND_MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local QUESTION = "Interface\\Icons\\INV_Misc_QuestionMark"
-- Gold ring around an icon: a file or an atlas of the client (ForeverDungeonJournal uses both on Forever).
local RING_FILE, RING_ATLAS = "Interface\\Common\\GoldRing", "UI-Character-Info-Honor-RewardRing"
local ringArt -- { file = } | { atlas = } | false, found once

-- { key = sourceKey } or { itemId = id }; nil when nothing is focused.
P.focus = nil
P.pool = pool

local function Canvas()
    if WorldMapFrame and WorldMapFrame.ScrollContainer and WorldMapFrame.ScrollContainer.Child then
        return WorldMapFrame.ScrollContainer.Child
    end
    return WorldMapButton or WorldMapDetailFrame
end

local function CurrentMap()
    if WorldMapFrame and WorldMapFrame.GetMapID then return WorldMapFrame:GetMapID() end
    if GetCurrentMapAreaID then return GetCurrentMapAreaID() end
    return nil
end

-- The ITEM_SOURCES best sources of an item (Lookup rows: key, lo = lower bound of the rate, ...).
local function ItemRows(itemId)
    local rows = {}
    for _, list in pairs(ns.Lookup.ItemModel(itemId).sections) do
        for _, r in ipairs(list) do
            rows[#rows + 1] = r
        end
    end
    table.sort(rows, ns.Lookup.RowOrder)
    for i = #rows, P.ITEM_SOURCES + 1, -1 do
        rows[i] = nil
    end
    return rows
end

-- The navigation target point.
local function TargetPin()
    if not P.target then P.target = overlay:CreateTexture(nil, "OVERLAY") end
    return P.target
end

local function OnEnter(self)
    local m = self.marker
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(m.name, 1, 1, 1)
    if m.itemId then GameTooltip:AddLine(ns.ItemName(m.itemId) or ("item:" .. m.itemId), 0.8, 0.8, 0.8) end
    if m.what ~= "" then GameTooltip:AddLine(m.what, 0.8, 0.8, 0.8) end
    GameTooltip:AddLine(string.format(L["%d recorded here"], m.weight), 0.8, 0.8, 0.8)
    GameTooltip:AddLine(L["Click to open its page."], 0.5, 0.5, 0.5)
    GameTooltip:Show()
end

local function RingArt()
    if ringArt ~= nil then return ringArt end
    ringArt = false
    local okFile, id = pcall(GetFileIDFromPath or function() end, RING_FILE)
    if okFile and id then
        ringArt = { file = RING_FILE }
    elseif C_Texture and C_Texture.GetAtlasInfo then
        local okAtlas, info = pcall(C_Texture.GetAtlasInfo, RING_ATLAS)
        if okAtlas and info then ringArt = { atlas = RING_ATLAS } end
    end
    return ringArt
end

-- The icon cut round by a mask texture; false when the client has none (the icon stays square).
local function RoundMask(b)
    if not (b.CreateMaskTexture and b.icon.AddMaskTexture) then return false end
    local ok, mask = pcall(b.CreateMaskTexture, b)
    if not ok or not mask then return false end
    mask:SetTexture(ROUND_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    mask:SetAllPoints(b.icon)
    b.icon:AddMaskTexture(mask)
    return true
end

-- A ring around a round icon (none around a square one: it would not fit).
local function Ring(b)
    local art = b.round and RingArt()
    if not art then return nil end
    local ring = b:CreateTexture(nil, "OVERLAY")
    ring:SetPoint("CENTER")
    if art.file then
        ring:SetTexture(art.file)
    else
        ring:SetAtlas(art.atlas)
    end
    return ring
end

-- A round icon button for a marker (world map, the source page's map tab).
function P.NewMarker(parent)
    local b = CreateFrame("Button", nil, parent)
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetAllPoints()
    b.round = RoundMask(b)
    b.ring = Ring(b) or false
    b:SetScript("OnEnter", OnEnter)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b:SetScript("OnClick", function(self) ns.Page.Show({ type = "source", id = self.marker.key }) end)
    return b
end

local function Marker(i)
    if not pool[i] then pool[i] = P.NewMarker(overlay) end
    return pool[i]
end

-- Picture of a marker: the item's icon (item focus), else the creature's portrait, else its kind's icon.
local function SetMarkerIcon(tex, m)
    local value, kind
    if m.itemId then
        value = ns.ItemIcon(m.itemId)
    else
        value, kind = ns.Page.SourceIcon(m.key, m.kind)
    end
    ns.Charts.SetIcon(tex, value or QUESTION, kind)
end
-- Adds a spot to a source's markers, or merges it into one closer than `near` (map width fractions):
-- icons of one source that would overlap become one (the heavier spot's position, the weights summed).
local function Place(list, m, near)
    for _, o in ipairs(list) do
        if math.abs(o.x - m.x) < near and math.abs(o.y - m.y) < near * (o.aspect or 1) then
            o.weight = o.weight + m.weight
            return
        end
    end
    list[#list + 1] = m
end

-- 0.8 to 1.2 times the base size by how much was recorded at the spot (maxW = the heaviest spot shown).
function P.MarkerSize(base, weight, maxW) return base * (0.8 + 0.4 * math.sqrt(weight / math.max(maxW, 1))) end

-- Shows marker m on `button` with the given size, centred at (x, y) from the top left of its parent (the
-- frame it was made for).
function P.ShowMarker(b, m, size, x, y)
    b.marker = m
    b:SetSize(size, size)
    if b.ring then b.ring:SetSize(size * 1.3, size * 1.3) end
    b:ClearAllPoints()
    b:SetPoint("CENTER", b:GetParent(), "TOPLEFT", x, -y)
    SetMarkerIcon(b.icon, m)
    b:Show()
end

-- The smallest power of two (at least 16) that holds n pixels: the size of the file of a cut tile.
local function FileSize(n)
    local size = 16
    while size < n do
        size = size * 2
    end
    return size
end

-- One explored area (C_MapExplorationInfo): files of tileWidth x tileHeight pixels, row by row; the last
-- ones in a row or column hold only the rest, in a smaller file (the next power of two), as the client's
-- own map draws them (MapExplorationPinMixin). Dividing by the full tile size stretched them.
local function ExploredOverlay(o, layer, sx, sy, Tile)
    local tw, th = layer.tileWidth, layer.tileHeight
    local across = math.ceil(o.textureWidth / tw)
    for i, file in ipairs(o.fileDataIDs or {}) do
        local col, row = (i - 1) % across, math.floor((i - 1) / across)
        local pw = math.min(tw, o.textureWidth - col * tw)
        local ph = math.min(th, o.textureHeight - row * th)
        if pw > 0 and ph > 0 then
            local fw = pw < tw and FileSize(pw) or tw
            local fh = ph < th and FileSize(ph) or th
            Tile(file, { (o.offsetX + col * tw) * sx, (o.offsetY + row * th) * sy, pw * sx, ph * sy, pw / fw, ph / fh })
        end
    end
end

-- Draws the art of map `map` (its tiles and the overlays of the areas the player explored, as the world
-- map does) into `frame`, `w` x `h`; textures are kept in frame.art. False when the client gives no art.
function P.DrawMapArt(frame, map, w, h)
    if type(frame.art) ~= "table" then frame.art = {} end
    local used = 0
    -- rect = { x, y, width, height, u, v } (u, v: the part of the file shown, for cut tiles)
    local function Tile(file, rect)
        used = used + 1
        local t = frame.art[used] or frame:CreateTexture(nil, "BACKGROUND", nil, 1)
        frame.art[used] = t
        t:SetTexture(file)
        t:SetTexCoord(0, rect[5] or 1, 0, rect[6] or 1)
        t:ClearAllPoints()
        t:SetSize(rect[3], rect[4])
        t:SetPoint("TOPLEFT", frame, "TOPLEFT", rect[1], -rect[2])
        t:Show()
    end
    local layers = C_Map and C_Map.GetMapArtLayers and ns.Call(C_Map.GetMapArtLayers, map)
    local layer = type(layers) == "table" and layers[1]
    local files = layer and ns.Call(C_Map.GetMapArtLayerTextures, map, 1)
    if type(files) == "table" and layer.layerWidth > 0 and layer.tileWidth > 0 then
        local sx, sy = w / layer.layerWidth, h / layer.layerHeight
        local cols = math.ceil(layer.layerWidth / layer.tileWidth)
        for i, file in ipairs(files) do
            local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
            Tile(
                file,
                { col * layer.tileWidth * sx, row * layer.tileHeight * sy, layer.tileWidth * sx, layer.tileHeight * sy }
            )
        end
        local explored = C_MapExplorationInfo
            and C_MapExplorationInfo.GetExploredMapTextures
            and ns.Call(C_MapExplorationInfo.GetExploredMapTextures, map)
        for _, o in ipairs(type(explored) == "table" and explored or {}) do
            ExploredOverlay(o, layer, sx, sy, Tile)
        end
    end
    for i = used + 1, #frame.art do
        frame.art[i]:Hide()
    end
    return used > 0
end

-- The size of a map's art (width / height), nil when unknown.
function P.MapAspect(map)
    local layers = C_Map and C_Map.GetMapArtLayers and ns.Call(C_Map.GetMapArtLayers, map)
    local layer = type(layers) == "table" and layers[1]
    if layer and layer.layerWidth > 0 and layer.layerHeight > 0 then return layer.layerWidth / layer.layerHeight end
    return nil
end

-- Spots of the sources in `keys` that lie on `map` (positions converted from their own map), as markers;
-- `onlyMap` keeps the spots recorded on that map only (zone pages), `near` merges a source's close spots.
local function AddMarkers(out, keys, map, opts)
    for _, key in ipairs(keys) do
        local own = {}
        local name, kind = ns.Store.SourceMeta(key)
        for _, spot in ipairs(ns.Nav.Hotspots(key)) do
            if not opts.onlyMap or spot.map == opts.onlyMap then
                local x, y = spot.x, spot.y
                if spot.map ~= map then
                    x, y = ns.Nav.Convert(spot.map, x, y, map)
                end
                if x and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
                    Place(own, {
                        key = key,
                        name = tostring(name or key),
                        kind = kind,
                        what = ns.KIND_LABEL[kind] or "",
                        x = x,
                        y = y,
                        weight = spot.weight,
                        itemId = opts.itemId,
                        aspect = opts.aspect,
                    }, opts.near or 0)
                end
            end
        end
        for _, m in ipairs(own) do
            out[#out + 1] = m
        end
    end
end

-- Markers of the focus and the navigation target's source on `map`, the MAX_MARKERS heaviest. `near` =
-- an icon's width as a fraction of the map's width (a source's spots closer than that become one icon),
-- `aspect` = the map's width / height.
function P.Markers(map, focus, navKey, near, aspect)
    local out = {}
    focus = focus or {}
    local opts = { near = near, aspect = aspect }
    if focus.key ~= nil then
        AddMarkers(out, { focus.key }, map, opts)
    elseif focus.zone then
        opts.onlyMap = focus.zone
        AddMarkers(out, focus.keys or {}, map, opts)
    elseif focus.itemId then
        local keys = {}
        for _, r in ipairs(ItemRows(focus.itemId)) do
            keys[#keys + 1] = r.key
        end
        opts.itemId = focus.itemId
        AddMarkers(out, keys, map, opts)
    end
    if navKey ~= nil and navKey ~= focus.key then AddMarkers(out, { navKey }, map, { near = near, aspect = aspect }) end
    table.sort(out, function(a, b) return a.weight > b.weight end)
    for i = #out, P.MAX_MARKERS + 1, -1 do
        out[i] = nil
    end
    return out
end

-- Keeps the MAX_PINS heaviest cells of { [map] = { [cell] = weight } }.
local function Heaviest(merged)
    local all = {}
    for map, cells in pairs(merged) do
        for cell, w in pairs(cells) do
            all[#all + 1] = { map, cell, w }
        end
    end
    if #all <= P.MAX_PINS then return merged end
    table.sort(all, function(a, b) return a[3] > b[3] end)
    local out = {}
    for i = 1, P.MAX_PINS do
        local e = all[i]
        out[e[1]] = out[e[1]] or {}
        out[e[1]][e[2]] = e[3]
    end
    return out
end

-- Adds weight × the spawn cells of a source to merged (only those on `onlyMap` when given).
local function AddCells(merged, key, weight, onlyMap)
    for map, cells in pairs(ns.Store.Spawns(key)) do
        if not onlyMap or map == onlyMap then
            local mm = merged[map] or {}
            merged[map] = mm
            for cell, cnt in pairs(cells) do
                mm[cell] = (mm[cell] or 0) + cnt * weight
            end
        end
    end
end

-- Spawn cells of the focus: { [map] = { [cell] = weight } }, capped at MAX_PINS cells overall.
-- focus = { key = sourceKey } | { itemId = id } | { zone = map, keys = { sourceKey, ... } } (a zone page:
-- where its creatures, NPCs and objects were recorded in that zone).
function P.FocusCells(focus)
    focus = focus or P.focus
    if not focus then return {} end
    if focus.key ~= nil then return ns.Store.Spawns(focus.key) end
    local merged = {}
    if focus.zone then
        for _, key in ipairs(focus.keys or {}) do
            AddCells(merged, key, 1, focus.zone)
        end
        return Heaviest(merged)
    end
    for _, r in ipairs(ItemRows(focus.itemId)) do
        AddCells(merged, r.key, math.max(r.lo, 0.001))
    end
    return Heaviest(merged)
end

-- Map with the most weight in a set of cells.
local function BestMap(cells)
    local best, bestW
    for map, list in pairs(cells) do
        local w = 0
        for _, cnt in pairs(list) do
            w = w + cnt
        end
        if not bestW or w > bestW then
            best, bestW = map, w
        end
    end
    return best
end

-- The overlay's frame level: where the map puts its icons (the level of PIN_FRAME_LEVEL_AREA_POI, as the
-- pins of HereBeDragons), at least above every exploration overlay. Those are pins whose level grows with
-- their number; map addons (Leatrix Maps) cover the unexplored areas with them too, which hid a fixed
-- canvas + 20 overlay completely. Taken again at every refresh, as the map re-acquires its pins.
local function OverlayLevel(canvas)
    local level = (canvas:GetFrameLevel() or 1) + 20
    local map = WorldMapFrame
    local manager = map.GetPinFrameLevelsManager and ns.Call(map.GetPinFrameLevelsManager, map)
    if type(manager) == "table" and manager.GetValidFrameLevel then
        local ok, poi = pcall(manager.GetValidFrameLevel, manager, "PIN_FRAME_LEVEL_AREA_POI")
        if ok and type(poi) == "number" and poi > level then level = poi end
    end
    if map.EnumeratePinsByTemplate then
        local ok, iter, state, start = pcall(map.EnumeratePinsByTemplate, map, "MapExplorationPinTemplate")
        if ok and iter then
            for pin in iter, state, start do
                local l = pin.GetFrameLevel and pin:GetFrameLevel()
                if type(l) == "number" and l >= level then level = l + 1 end
            end
        end
    end
    return math.min(level, 9000)
end

-- The map canvas's zoom (MapCanvasScrollControllerMixin), nil when unknown.
function CanvasScale()
    local sc = WorldMapFrame and WorldMapFrame.ScrollContainer
    local ok, scale = pcall(function() return sc.GetCanvasScale and sc:GetCanvasScale() end)
    return ok and type(scale) == "number" and scale > 0 and scale or nil
end

function P.Refresh()
    local canvas = Canvas()
    if not canvas or not WorldMapFrame or not WorldMapFrame:IsShown() then return end
    if not overlay then
        overlay = CreateFrame("Frame", nil, canvas)
        overlay:SetAllPoints(canvas)
    end
    local level = OverlayLevel(canvas)
    if overlay:GetFrameLevel() ~= level then overlay:SetFrameLevel(level) end
    local active = ns.Nav.active
    local map = CurrentMap()
    local key = active and active.key
    shownMap, shownKey, shownFocus = map, key, P.focus
    local w, h = canvas:GetWidth(), canvas:GetHeight()
    shownScale = CanvasScale()
    -- ICON_PX on screen at any zoom (the overlay is scaled with the map's canvas), else 2.5 % of the map
    local base = shownScale and P.ICON_PX / shownScale or math.max(12, w / 40)
    local show = map and ns.db.settings.mapIcons ~= false
    local markers = show and P.Markers(map, P.focus, key, base / w, w / h) or {}
    local maxW = markers[1] and markers[1].weight or 1
    for i, m in ipairs(markers) do
        P.ShowMarker(Marker(i), m, P.MarkerSize(base, m.weight, maxW), m.x * w, m.y * h)
    end
    P.used = #markers
    for i = #markers + 1, #pool do
        pool[i]:Hide()
    end
    local tx, ty
    if key and show then
        tx, ty = ns.Nav.Convert(active.map, active.x, active.y, map)
    end
    if tx then
        local t = TargetPin()
        t:ClearAllPoints()
        t:SetSize(base * 0.6, base * 0.6)
        t:SetPoint("CENTER", overlay, "TOPLEFT", tx * w, -ty * h)
        W.Color(t, 1, 0.82, 0, 1)
        t:Show()
        P.used = P.used + 1
    elseif P.target then
        P.target:Hide()
    end
end

-- Opens the world map on `map` (never in combat: the map frame is protected there).
local function OpenMap(map)
    if not WorldMapFrame or ns.InCombat() then return false end
    if not WorldMapFrame:IsShown() then
        if OpenWorldMap then
            pcall(OpenWorldMap, map)
        elseif ToggleWorldMap then
            pcall(ToggleWorldMap)
        end
    end
    if map and WorldMapFrame.SetMapID then pcall(WorldMapFrame.SetMapID, WorldMapFrame, map) end
    return true
end

-- open = true: a button asked for it (says when nothing is recorded, opens the map); else quiet, and a
-- focus without spots leaves the current one.
local function Focus(focus, open)
    local cells = P.FocusCells(focus)
    local map = BestMap(cells)
    if not map then
        if open then ns.Print(L["no location recorded yet"]) end
        return false
    end
    P.focus = focus
    if open then OpenMap(map) end
    P.Refresh()
    return true
end

function P.ShowSource(key, open) return Focus({ key = key }, open) end
function P.ShowItem(itemId, open) return Focus({ itemId = itemId }, open) end
-- Everything of a zone page (`keys`) that was recorded on `map`, on that map.
function P.ShowZone(map, keys, open) return Focus({ zone = map, keys = keys }, open) end
function P.ClearFocus()
    P.focus = nil
    P.Refresh()
end

-- ---------------------------------------------------------------- button on the world map

-- A round button at the top left of the world map with a menu (as RareScanner's): show or hide the
-- WorldCodex icons, remove the marked spots. With the Krowi_WorldMapButtons library loaded (RareScanner
-- and others bring it), the button joins its column below their buttons; else it sits below the map pin
-- button, where that library puts the first addon button on Forever.
local mapButton
local BUTTON_GAP = 32

local function MenuEntries()
    local s = ns.db.settings
    return {
        {
            label = L["Show WorldCodex icons on the map"],
            checked = s.mapIcons ~= false,
            fn = function()
                s.mapIcons = s.mapIcons == false
                ns.Fire("SETTINGS_CHANGED", "mapIcons", s.mapIcons)
            end,
        },
        { label = L["Remove the marked spots"], disabled = not P.focus, fn = P.ClearFocus },
    }
end

local function Krowi()
    local lib = LibStub and LibStub("Krowi_WorldMapButtons-1.4", true)
    if lib and type(lib.Buttons) == "table" and type(lib.SetPoints) == "function" then return lib end
    return nil
end

local function PlaceButton()
    local container = WorldMapFrame.GetCanvasContainer and WorldMapFrame:GetCanvasContainer()
        or WorldMapFrame.ScrollContainer
    mapButton.relativeFrame = container
    local lib = Krowi()
    if lib then
        local listed = false
        for _, b in ipairs(lib.Buttons) do
            listed = listed or b == mapButton
        end
        if not listed then table.insert(lib.Buttons, mapButton) end
        if pcall(lib.SetPoints) then return end
    end
    mapButton:ClearAllPoints()
    mapButton:SetPoint("TOPLEFT", container, "TOPLEFT", 3, -BUTTON_GAP)
end

local function CreateMapButton()
    local b = CreateFrame("Button", "WorldCodexWorldMapButton", WorldMapFrame)
    b:SetSize(32, 32)
    b:SetFrameStrata("HIGH") -- the strata of Blizzard's map buttons
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(25, 25)
    bg:SetPoint("TOPLEFT", 2, -4)
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("TOPLEFT", 7, -6)
    icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_10")
    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetSize(54, 54)
    border:SetPoint("TOPLEFT")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    b.wcxMenu = false
    b.Refresh = function() end -- Krowi_WorldMapButtons calls it on every button when the map changes
    b:SetScript("OnClick", function(self) W.Menu(self, MenuEntries()) end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("WorldCodex")
        GameTooltip:AddLine(L["Click: map options"], 1, 1, 1)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b:SetScript("OnHide", function(self)
        if self.wcxMenu then self.wcxMenu:Hide() end
    end)
    return b
end

-- Shows or hides the button (settings.mapButton). Made the first time the map opens, when every addon
-- that brings the button library has loaded.
function P.UpdateButton()
    if not WorldMapFrame then return end
    local want = ns.db.settings.mapButton ~= false
    if not mapButton then
        if not want then return end
        mapButton = CreateMapButton()
        P.mapButton = mapButton
    end
    mapButton:SetShown(want)
    PlaceButton()
end

ns.On("SETTINGS_CHANGED", function(key)
    if key == "mapButton" then P.UpdateButton() end
    if key == "mapIcons" then P.Refresh() end
end)

ns.On("DB_READY", function()
    if not WorldMapFrame then return end
    WorldMapFrame:HookScript("OnShow", P.Refresh)
    WorldMapFrame:HookScript("OnShow", P.UpdateButton)
    local ticker = CreateFrame("Frame", nil, WorldMapFrame)
    ticker.t = 0
    ticker:SetScript("OnUpdate", function(self, elapsed)
        self.t = self.t + elapsed
        if self.t < 0.5 then return end
        self.t = 0
        local key = ns.Nav.active and ns.Nav.active.key
        local zoomed = CanvasScale() ~= shownScale
        if CurrentMap() ~= shownMap or key ~= shownKey or P.focus ~= shownFocus or zoomed then P.Refresh() end
    end)
end)

ns.On("WAYPOINT", function() P.Refresh() end)
-- creature portraits looked up in the background
ns.On("PORTRAITS", function() P.Refresh() end)

return P
