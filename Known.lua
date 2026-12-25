local _, ns = ...

-- Known drop sources: Data/KnownSources.lua (ns.KnownSources, ids only, no counts). They are a fallback for display
-- only: an item gets its known sources (Lookup.ItemModel `known`) only when no layer has a drop of it, and a source
-- page its known items only when nobody looted anything from it. They never count as observations, sources, finds,
-- KPIs or ranks. The file is shipped, but readers cope with it missing; `settings.useCommunity` switches them off
-- with the community data.
local L = ns.L
local K = {}
ns.Known = K

local function Data()
    local d = ns.KnownSources
    if type(d) ~= "table" or type(d.items) ~= "table" then return nil end
    if not (ns.db and ns.db.settings.useCommunity) then return nil end
    return d
end

-- "go:<objectId>" -> objectId, nil for other keys
local function ObjectId(key) return type(key) == "string" and tonumber(key:match("^go:(%d+)$")) or nil end

K.ObjectId = ObjectId

function K.Available() return Data() ~= nil end

-- Source keys of an item: npc id, "go:<objectId>", negative instance id (trash of that dungeon); nil = none.
function K.ForItem(itemId)
    local d = Data()
    local list = d and d.items[itemId]
    return type(list) == "table" and #list > 0 and list or nil
end

-- Item ids a key is known to drop; nil = none.
function K.ItemsOf(key)
    local d = Data()
    if not d then return nil end
    local list
    local obj = ObjectId(key)
    if obj then
        list = d.objects and d.objects[obj]
    elseif type(key) == "number" then
        list = key < 0 and d.dungeons and d.dungeons[key] or (d.npcs and d.npcs[key])
    end
    return type(list) == "table" and #list > 0 and list or nil
end

-- "mob", "object" or "trash" (every trash mob of a dungeon, key = -instanceId).
function K.Kind(key)
    if ObjectId(key) then return "object" end
    return type(key) == "number" and key < 0 and "trash" or "mob"
end

-- Display name: the creature cache for npcs (asks the server the first time; Store.SourceMeta), the English name
-- of the file for objects (no API names game objects by id), "Trash: <dungeon>" for dungeon trash.
function K.Name(key)
    if type(key) == "number" and key < 0 then return string.format(L["Trash: %s"], ns.MapName(key)) end
    local name = ns.Store.SourceMeta(key)
    if name ~= tostring(key) then return name end
    local obj, d = ObjectId(key), Data()
    return obj and d and d.objectNames and d.objectNames[obj] or name
end

-- Zones of a key: map ids and negative instance ids; a dungeon's trash is in the dungeon itself.
function K.Zones(key)
    if type(key) == "number" and key < 0 then return { key } end
    local d = Data()
    local list = d and d.zones and d.zones[key]
    return type(list) == "table" and list or {}
end

-- Name of the first zone, "" without one.
function K.ZoneText(key)
    local map = K.Zones(key)[1]
    return map and ns.MapName(map) or ""
end

-- { [mapId] = { cell } } (Store.CellKey cells), empty without positions.
function K.Spots(key)
    local d = Data()
    local spots = d and d.spots and d.spots[key]
    return type(spots) == "table" and spots or {}
end

local byZone -- map -> { keys }, built once from the file
-- Keys of every known source in a zone (dungeon trash left out: it stands for no creature of its own).
function K.InZone(map)
    local d = Data()
    if not d then return {} end
    if not byZone then
        byZone = {}
        for key, maps in pairs(d.zones or {}) do
            for _, m in ipairs(maps) do
                byZone[m] = byZone[m] or {}
                table.insert(byZone[m], key)
            end
        end
    end
    return byZone[map] or {}
end

-- What a page opens for a key: dungeon trash -> the dungeon's zone page, else the source/object page.
function K.Open(key)
    if type(key) == "number" and key < 0 then return { type = "zone", id = key } end
    return { type = "source", id = key }
end

function K.KindLabel(kind)
    if kind == "trash" then return L["Dungeon trash"] end
    return ns.KIND_LABEL[kind] or kind
end
