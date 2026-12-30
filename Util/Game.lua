local _, ns = ...

local L = ns.L

-- ---------------------------------------------------------------- creatures, items, maps and units

-- Creature name from an npc id without the unit being around: the client's creature cache through a
-- unit hyperlink (as map pin addons do). Needed where unit names are secret (instances). nil while
-- the client has not cached the creature; the lookup asks the server, so a later call succeeds.
-- Found names are kept for the session; a miss is not asked again for a few seconds, so readers
-- that run often (lists, Store.SourceMeta) cost one table lookup.
local creatureNames, creatureMiss = {}, {}
local CREATURE_RETRY = 3

function ns.CreatureName(npcId)
    local get = C_TooltipInfo and C_TooltipInfo.GetHyperlink
    if type(npcId) ~= "number" or npcId <= 0 or not get then return nil end
    local known = creatureNames[npcId]
    if known then return known end
    local now = GetTime()
    local miss = creatureMiss[npcId] -- { t, hidden }
    if miss and now - miss[1] < CREATURE_RETRY then return nil, miss[2] and "secret" or nil end
    local ok, data = pcall(get, "unit:Creature-0-0-0-0-" .. npcId)
    if not ok then data = nil end
    -- inside instances the client hides this too (confirmed): "secret" tells callers to wait
    local hidden = ns.IsSecret(data)
    data = ns.Plain(data, "creature cache")
    local lines = type(data) == "table" and data.lines
    hidden = hidden or ns.IsSecret(lines)
    lines = ns.Plain(lines, "creature cache")
    local line = type(lines) == "table" and lines[1]
    local text = type(line) == "table" and line.leftText
    hidden = hidden or ns.IsSecret(text)
    local name = ns.Plain(text, "creature cache")
    if type(name) ~= "string" or name == "" or name == UNKNOWNOBJECT or name == UNKNOWN then
        creatureMiss[npcId] = { now, hidden }
        return nil, hidden and "secret" or nil
    end
    creatureNames[npcId], creatureMiss[npcId] = name, nil
    return name
end

function ns.GuidType(guid)
    guid = ns.Plain(guid)
    if type(guid) ~= "string" or guid == "" then return nil end
    if guid:sub(1, 2) == "0x" then
        local h = guid:sub(3, 6):upper()
        if h == "F130" or h == "F140" then return "Creature" end
        if h == "F150" then return "Vehicle" end
        if h == "F110" then return "GameObject" end
        return nil
    end
    return guid:match("^([^%-]+)")
end

function ns.GuidId(guid)
    guid = ns.Plain(guid)
    if type(guid) ~= "string" or guid == "" then return nil end
    if guid:sub(1, 2) == "0x" then return tonumber(guid:sub(7, 12), 16) end
    -- the 6th dash-separated field (Creature-0-1465-0-2105-448-000043F59F -> 448), without a table
    local id = guid:match("^[^-]*%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-([^-]*)")
    return id and tonumber(id)
end

function ns.ItemIdFromLink(link)
    link = ns.Plain(link)
    if type(link) ~= "string" then return nil end
    return tonumber(link:match("item:(%d+)"))
end

local GetItemInfoFn = (C_Item and C_Item.GetItemInfo) or GetItemInfo
-- Whether to leave an item alone, as asking would load it (ns.quiet, Core.lua).
local function LeaveAlone(itemId)
    local cached = ns.quiet and C_Item and C_Item.IsItemDataCachedByID
    return cached and ns.Call(cached, itemId) ~= true
end

function ns.ItemInfo(itemId)
    if not GetItemInfoFn or not itemId or LeaveAlone(itemId) then return nil end
    local ok, name, link, quality, _, _, _, _, _, _, texture, sellPrice = pcall(GetItemInfoFn, itemId)
    if not ok or type(name) ~= "string" then return nil end
    return name, quality, sellPrice, texture, link
end

-- Everything GetItemInfo knows about an item (nil fields when the client has not cached it yet).
function ns.ItemDetails(itemId)
    local d = { id = itemId }
    if GetItemInfoFn and itemId and not LeaveAlone(itemId) then
        local ok, name, link, quality, ilvl, minLevel, class, subclass, stack, equipLoc, texture, sellPrice, classId, subclassId, bind, _, setId =
            pcall(GetItemInfoFn, itemId)
        if ok and type(name) == "string" then
            d.name, d.link, d.quality, d.ilvl, d.minLevel = name, link, quality, ilvl, minLevel
            d.class, d.subclass, d.stack, d.texture, d.sellPrice = class, subclass, stack, texture, sellPrice
            d.classId, d.subclassId, d.bind = classId, subclassId, bind
            if type(setId) == "number" and setId > 0 then d.setId = setId end
            if type(equipLoc) == "string" and equipLoc ~= "" then
                d.equipLoc = equipLoc
                -- reagents have a slot type whose label is empty (INVTYPE_NON_EQUIP_IGNORE)
                local label = _G[equipLoc]
                if type(label) == "string" and label ~= "" then d.slot = label end
            end
        end
    end
    d.texture = d.texture or ns.ItemIcon(itemId)
    return d
end

-- Icon of an item (file id or path); also for items the client has not cached (from its item data).
function ns.ItemIcon(itemId)
    if not itemId then return nil end
    local getIcon = (C_Item and C_Item.GetItemIconByID) or GetItemIcon
    if getIcon then
        local ok, tex = pcall(getIcon, itemId)
        if ok and tex ~= nil and tex ~= 0 and tex ~= "" then return tex end
    end
    local _, _, _, texture = ns.ItemInfo(itemId)
    if texture ~= 0 and texture ~= "" then return texture end
    return nil
end

function ns.QualityColor(quality)
    if ITEM_QUALITY_COLORS and quality and ITEM_QUALITY_COLORS[quality] then
        local c = ITEM_QUALITY_COLORS[quality]
        if c.hex then return c.hex end
        return string.format("|cff%02x%02x%02x", (c.r or 1) * 255, (c.g or 1) * 255, (c.b or 1) * 255)
    end
    return "|cffffffff"
end

-- The quality colour as r, g, b (white when unknown).
function ns.QualityRGB(quality)
    local c = ITEM_QUALITY_COLORS and quality and ITEM_QUALITY_COLORS[quality]
    if type(c) == "table" then return c.r or 1, c.g or 1, c.b or 1 end
    return 1, 1, 1
end

-- An item's quality: the client's (also for uncached items), else ours or the community file's; nil
-- when nobody knows it.
function ns.ItemQuality(itemId)
    if type(itemId) ~= "number" then return nil end
    if C_Item and C_Item.GetItemQualityByID then
        local ok, q = pcall(C_Item.GetItemQualityByID, itemId)
        if ok and type(q) == "number" then return q end
    end
    local _, quality = ns.ItemInfo(itemId)
    if quality then return quality end
    local q = ns.db and ns.Store and ns.Store.ItemFact(itemId, "ql")
    return type(q) == "number" and q or nil
end

function ns.ItemName(itemId, colored)
    local name, quality = ns.ItemInfo(itemId)
    if not name and ns.db and ns.Store then
        -- recorded by us, else known from the community file
        name, quality = ns.Store.ItemFact(itemId, "n"), ns.Store.ItemFact(itemId, "ql")
    end
    name = name or ("item:" .. tostring(itemId))
    if colored then return ns.QualityColor(quality) .. name .. "|r" end
    return name
end

function ns.ItemLink(itemId)
    local _, _, _, _, link = ns.ItemInfo(itemId)
    return link or ("|cffffffff|Hitem:" .. itemId .. "::::::::::::|h[" .. ns.ItemName(itemId) .. "]|h|r")
end

function ns.SpellName(spellId)
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, info = pcall(C_Spell.GetSpellInfo, spellId)
        if ok and type(info) == "table" and info.name then return info.name end
    end
    if GetSpellInfo then
        local ok, name = pcall(GetSpellInfo, spellId)
        if ok and type(name) == "string" then return name end
    end
    return nil
end

-- Sets of item ids: BagContents = what the bags hold (backpack, bags and reagent bag; the "Bags only"
-- lists), BagItems = everything the player carries, the bags plus equipped gear (item details). Cached
-- until bags or equipment change; callers must not change them.
local bagCache, carriedCache
function ns.BagContents()
    if bagCache then return bagCache end
    local numSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local itemId = (C_Container and C_Container.GetContainerItemID) or GetContainerItemID
    local set = {}
    if numSlots and itemId then
        for bag = 0, 5 do
            local ok, n = pcall(numSlots, bag)
            for slot = 1, (ok and n or 0) do
                local id = itemId(bag, slot)
                if id then set[id] = true end
            end
        end
    end
    bagCache = set
    return set
end

function ns.BagItems()
    if carriedCache then return carriedCache end
    local set = {}
    for id in pairs(ns.BagContents()) do
        set[id] = true
    end
    if GetInventoryItemID then
        for slot = 1, 19 do
            local id = ns.Call(GetInventoryItemID, "player", slot)
            if type(id) == "number" then set[id] = true end
        end
    end
    carriedCache = set
    return set
end

local function BagsChanged()
    bagCache, carriedCache = nil, nil
    ns.Fire("BAGS_CHANGED")
end
ns.RegisterEvent("BAG_UPDATE_DELAYED", BagsChanged)
ns.RegisterEvent("PLAYER_EQUIPMENT_CHANGED", BagsChanged)

function ns.InGroup()
    if IsInGroup then return IsInGroup() and true or false end
    if GetNumPartyMembers then
        return (GetNumPartyMembers() or 0) > 0 or (GetNumRaidMembers and GetNumRaidMembers() or 0) > 0
    end
    return false
end

function ns.InRaid()
    if IsInRaid then return IsInRaid() and true or false end
    return GetNumRaidMembers and (GetNumRaidMembers() or 0) > 0 or false
end

local MAP_TYPE = Enum and Enum.UIMapType or {}
local COSMIC, WORLD, CONTINENT, ZONE =
    MAP_TYPE.Cosmic or 0, MAP_TYPE.World or 1, MAP_TYPE.Continent or 2, MAP_TYPE.Zone or 3

local function MapInfo(map)
    if not (C_Map and C_Map.GetMapInfo) then return nil end
    local ok, info = pcall(C_Map.GetMapInfo, map)
    return ok and type(info) == "table" and info or nil
end

-- The map of type `kind` a map lies in, itself included; nil when there is none.
local function ClimbTo(info, kind)
    for _ = 1, 6 do
        if not info or info.mapType == kind then break end
        info = info.parentMapID and info.parentMapID > 0 and MapInfo(info.parentMapID) or nil
    end
    return info and info.mapType == kind and info or nil
end

-- "world", "continent" or "zone" (also caves, cities and maps the client says nothing about).
function ns.MapLevel(map)
    local info = MapInfo(map)
    local kind = info and info.mapType
    if kind == CONTINENT then return "continent" end
    if kind == WORLD or kind == COSMIC then return "world" end
    return "zone"
end

function ns.MapParent(map)
    local info = MapInfo(map)
    local parent = info and info.parentMapID
    return parent and parent > 0 and parent or nil
end

-- The zone a cave or other small map lies in (itself for a zone), nil when the client does not say.
function ns.ZoneOfMap(map)
    local info = ClimbTo(MapInfo(map), ZONE)
    return info and info.mapID
end

-- The area a map leads to at a position, as on the world map: the world to a continent, a continent to a
-- zone, a zone to a neighbour or city. nil where there is none.
function ns.MapAt(map, x, y)
    if not (C_Map and C_Map.GetMapInfoAtPosition) then return nil end
    local ok, at = pcall(C_Map.GetMapInfoAtPosition, map, x, y)
    if not ok or type(at) ~= "table" then return nil end
    at = ClimbTo(at, ns.MapLevel(map) == "world" and CONTINENT or ZONE)
    return at and at.mapID ~= map and at.mapID or nil
end

-- The zone a position on a continent lies in, and the position there. In some caves outside instances
-- the client gives the continent (Eastern Kingdoms in the Westfall mines and at the Deadmines entrance,
-- Kalimdor at Maraudon and Timbermaw Hold, seen in uploads) with a position on it. nil when the map is
-- no continent or no zone covers the position.
function ns.ZoneAt(map, x, y)
    local info = MapInfo(map)
    if not (info and (info.mapType == CONTINENT or info.mapType == WORLD)) then return nil end
    if not (C_Map.GetMapInfoAtPosition and ns.Nav and ns.Nav.Convert) then return nil end
    local ok, at = pcall(C_Map.GetMapInfoAtPosition, map, x, y)
    -- a micro or dungeon map inside a zone: the zone it belongs to
    at = ok and type(at) == "table" and ClimbTo(at, ZONE)
    if not (at and at.mapID) then return nil end
    local zx, zy = ns.Nav.Convert(map, x, y, at.mapID)
    if not (zx and zx >= 0 and zx <= 1 and zy >= 0 and zy <= 1) then return nil end
    return at.mapID, zx, zy
end

-- The continent a map lies on (itself for a continent), nil when the client does not say.
function ns.Continent(map)
    local info = MapInfo(map)
    if info and info.mapType == CONTINENT then return map end
    info = ClimbTo(info, CONTINENT)
    return info and info.mapID
end

local function MapPosition(map)
    local pos = C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, "player")
    if not pos then return nil end
    local x, y = pos:GetXY()
    x, y = ns.Plain(x), ns.Plain(y)
    if x and y and (x > 0 or y > 0) then return x, y end
    return nil
end

function ns.PlayerLocation()
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    if map then
        local x, y = MapPosition(map)
        if not x then return map end
        local zone, zx, zy = ns.ZoneAt(map, x, y)
        if zone then return zone, zx, zy end
        return map, x, y
    end
    if GetPlayerMapPosition then
        local map = GetCurrentMapAreaID and GetCurrentMapAreaID()
        local x, y = GetPlayerMapPosition("player")
        if map and x and (x > 0 or y > 0) then return map, x, y end
        return map
    end
    return nil
end

-- Name shown in the mouseover tooltip when it is not a unit or an item: a chest, herb, vein or other
-- object. nil otherwise.
function ns.HoveredObjectName()
    if not (GameTooltip and GameTooltip.IsShown and GameTooltip:IsShown() and GameTooltipTextLeft1) then return nil end
    -- unit and link can be secret (instances, combat), and testing a secret raises an error; a
    -- secret one still means the tooltip shows a unit or an item
    local unit = GameTooltip.GetUnit and select(2, GameTooltip:GetUnit())
    if ns.IsSecret(unit) or unit then return nil end
    local link = GameTooltip.GetItem and select(2, GameTooltip:GetItem())
    if ns.IsSecret(link) or link then return nil end
    local name = ns.Plain(GameTooltipTextLeft1:GetText())
    return type(name) == "string" and name ~= "" and name or nil
end

-- In instances the client gives addons neither a position nor a map id (confirmed on WoW Forever):
-- the zone is the instance itself, keyed by its negative instance id so it never collides with a map
-- id. Its name (client language) is kept in db.maps. Returns key, name or nil outside instances.
function ns.InstanceZone()
    if not (IsInInstance and GetInstanceInfo) then return nil end
    if not ns.Call(IsInInstance) then return nil end
    local ok, name, _, _, _, _, _, _, id = pcall(GetInstanceInfo)
    if not ok then return nil end
    id, name = ns.Plain(id), ns.Plain(name)
    if type(id) ~= "number" or id <= 0 then return nil end
    if type(name) == "string" and name ~= "" and ns.db then ns.db.maps[-id] = name end
    return -id, name
end

-- The zone to count where the client gives no position: the instance first. Classic dungeons give
-- no map, but Forever's own dungeons Krol'dok (3039) and City of Dalaran (2959) give the map they lie in (Eastern
-- Kingdoms 1415, Alterac Mountains 1416), which put their mobs there.
function ns.PlayerZone()
    local map, x, y = ns.PlayerLocation()
    if x then return map, x, y end
    return ns.InstanceZone() or map
end

local mapNames = {} -- [map] = name in this client's language, asked once per session

function ns.MapName(map)
    if not map then return "?" end
    if mapNames[map] then return mapNames[map] end
    local db = ns.db
    if map < 0 then
        if db and db.maps[map] then return db.maps[map] end
        -- an instance this client has not been in: its name by instance id where the client knows it
        local name = GetRealZoneText and ns.Call(GetRealZoneText, -map)
        if type(name) == "string" and name ~= "" and name ~= ns.Call(GetRealZoneText) then return name end
        return string.format(L["Instance %d"], -map)
    end
    local info = MapInfo(map)
    local name = info and info.name
    if not name and GetMapNameByID then name = GetMapNameByID(map) end
    -- the saved name can be from a client in another language: only when the client has none
    if not name then return db and db.maps[map] or ("map " .. map) end
    mapNames[map] = name
    if db then db.maps[map] = name end
    return name
end

function ns.UnitForGuid(guid)
    if not guid then return nil end
    for _, unit in ipairs({ "target", "mouseover", "focus", "softenemy", "softinteract" }) do
        local g = ns.Call(UnitGUID, unit)
        if g and g == guid then return unit end
    end
    return nil
end

function ns.IsTapDenied(unit)
    if not unit then return false end
    if UnitIsTapDenied then return ns.Call(UnitIsTapDenied, unit) and true or false end
    if UnitIsTapped and UnitIsTappedByPlayer then
        return (ns.Call(UnitIsTapped, unit) and not ns.Call(UnitIsTappedByPlayer, unit)) and true or false
    end
    return false
end

-- Date and contributor count of the community data shipped with this version (nil without data).
function ns.CommunityInfo()
    local c = WorldCodex_CommunityData
    if type(c) ~= "table" or (tonumber(c.generated) or 0) <= 0 then return nil end
    local n = 0
    for _ in pairs(type(c.contributors) == "table" and c.contributors or {}) do
        n = n + 1
    end
    return c.generated, n
end

ns.KIND_ORDER = {
    "mob",
    "herb",
    "mine",
    "skin",
    "fish",
    "pickpocket",
    "lockpick",
    "object",
    "container",
    "quest",
    "disenchant",
    "mill",
    "prospect",
    "salvage",
    "other",
}
ns.KIND_LABEL = {
    mob = L["Mobs"],
    herb = L["Herbalism"],
    mine = L["Mining"],
    skin = L["Skinning"],
    fish = L["Fishing"],
    pickpocket = L["Pickpocketing"],
    lockpick = L["Lockpicking"],
    object = L["Chests & objects"],
    container = L["Containers"],
    quest = L["Quests"],
    disenchant = L["Disenchanting"],
    mill = L["Milling"],
    prospect = L["Prospecting"],
    salvage = L["Salvage"],
    other = L["Other"],
    vendor = L["Vendor"],
    npc = L["NPC"],
}

-- Key bound to "open page of hovered item / NPC", if any.
function ns.PageKey()
    local key = GetBindingKey and ns.Call(GetBindingKey, "WORLDCODEX_HOVER")
    return type(key) == "string" and key ~= "" and key or nil
end
