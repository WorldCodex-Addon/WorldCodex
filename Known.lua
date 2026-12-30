local _, ns = ...

-- Known drop sources: Data/KnownSources.lua (ns.KnownSources, no counts). They are a fallback for display
-- only: an item gets its known sources (Lookup.ItemModel `known`) only when no layer has a drop of it, and a source
-- page its known items only when nobody looted anything from it. They never count as observations, sources, finds,
-- KPIs or ranks. The file is shipped, but readers cope with it missing; `settings.useCommunity` switches them off
-- with the community data.
-- Many come with an estimated drop chance. It has no sample size and nobody counted it here, so it is always labelled as
-- an estimate, never mixed into a recorded rate, and shown only where players have (almost) nothing recorded.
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

-- Item ids a key is known to drop, and their estimated chances as saved (a string, see Field); nil = none.
function K.ItemsOf(key)
    local d = Data()
    if not d then return nil end
    local list, chances
    local obj = ObjectId(key)
    if obj then
        list, chances = d.objects and d.objects[obj], d.objectChances and d.objectChances[obj]
    elseif type(key) == "number" then
        list = key < 0 and d.dungeons and d.dungeons[key] or (d.npcs and d.npcs[key])
        chances = d.npcChances and d.npcChances[key]
    end
    if type(list) ~= "table" or #list == 0 then return nil end
    return list, chances
end

-- The nth number of "12.5,,0.19"; nil for an empty field.
local function Field(text, n)
    local from = 1
    for _ = 2, n do
        local comma = text:find(",", from, true)
        if not comma then return nil end
        from = comma + 1
    end
    return tonumber(text:match("^[%d.]+", from))
end

-- Estimated chance (0..1) that a key drops an item; nil when there is none.
function K.Chance(key, itemId)
    local list, chances = K.ItemsOf(key)
    if not chances then return nil end
    for i, id in ipairs(list) do
        if id == itemId then
            local percent = Field(chances, i)
            return percent and percent / 100
        end
    end
end

-- With fewer observations than this a recorded rate is shown together with the estimate.
K.FEW = 10

-- The estimate to show for a row (Lookup.Row, Nav.Rank or a known source): always for a known source, for a recorded one
-- only while all players together have fewer than K.FEW observations. nil = none, or not needed.
function K.Estimate(r, itemId)
    if not r.known then
        local n = r.mine and r.others and r.mine.n + r.others.n or r.n
        if not n or n >= K.FEW then return nil end
    end
    return K.Chance(r.key, itemId or r.itemId)
end

-- "12.5%", with two decimals below 1 % (many are far rarer than 0.1 %).
function K.ChanceText(p) return p < 0.01 and string.format("%.2f%%", p * 100) or ns.Pct(p) end

-- "est. 12.5%" for a row, nil without an estimate to show.
function K.EstimateText(r, itemId)
    local p = K.Estimate(r, itemId)
    return p and string.format(L["est. %s"], K.ChanceText(p)) or nil
end

-- Adds the estimate of a row to a tooltip and says what it is.
function K.AddEstimate(tt, r)
    local p = K.Estimate(r)
    if not p then return end
    tt:AddDoubleLine(L["Estimated drop chance"], K.ChanceText(p), 0.8, 0.8, 0.8, 1, 1, 1)
    tt:AddLine(L["An estimate, not the actual drop chance: players have not counted it."], 0.6, 0.6, 0.6, true)
end

-- Sorts known rows by estimated chance, the best first; those without one keep their order behind them.
function K.SortByChance(rows)
    for i, r in ipairs(rows) do
        r.chance, r.index = K.Chance(r.key, r.itemId), i
    end
    table.sort(rows, function(a, b)
        local ca, cb = a.chance or -1, b.chance or -1
        if ca ~= cb then return ca > cb end
        return a.index < b.index
    end)
    return rows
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
