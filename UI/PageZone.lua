local _, ns = ...

-- Zone page (id = map id; negative = instance, ns.InstanceZone): everything recorded in a zone, by tab:
-- creatures, rare creatures, NPCs with a role (vendors, trainers, quest givers, flight masters), quests,
-- gathering (herbs, veins, fishing) and objects (chests, quest objects). Read model: Lookup.ZoneModel.
local L = ns.L
local P = ns.Page
local Lk = ns.Lookup

local R = { noLayers = true, split = true }

R.Groups = {
    { id = "living", label = L["Living here"], tabs = { "creatures", "rares", "npcs" } },
    { id = "doing", label = L["To do here"], tabs = { "quests", "gathering", "objects" } },
}

local SECTION_LABEL = {
    creatures = L["Creatures"],
    rares = L["Rare creatures"],
    npcs = L["NPCs"],
    quests = L["Quests"],
    gathering = L["Gathering"],
    objects = L["Objects"],
}

local ROLE_NAMES = ns.PageSource.ROLE_NAMES

-- Roles of an NPC; "Gossip" only when it has no other.
local function Roles(r)
    local out = {}
    for role in pairs(r.roles or {}) do
        if role ~= "gossip" then out[#out + 1] = ROLE_NAMES[role] or role end
    end
    if not out[1] and r.roles and r.roles.gossip then out[1] = ROLE_NAMES.gossip end
    table.sort(out)
    return table.concat(out, ", ")
end

-- What a row is, per tab: creature type, roles, or the kind of source.
local WHAT = {
    creatures = function(r) return ns.Npcs and ns.Npcs.TypeName(r.ct) or "" end,
    rares = function(r) return L[r.cls] or r.cls or "" end,
    npcs = Roles,
    quests = function() return "" end,
    gathering = function(r) return ns.KIND_LABEL[r.kind] or tostring(r.kind) end,
    objects = function(r) return ns.KIND_LABEL[r.kind] or tostring(r.kind) end,
}

-- What is missing about an entry of the "To discover" tab.
local function GapText(r)
    if r.gap == "source" then return L["nobody has recorded it"] end
    if r.gap == "drops" then return string.format(L["%d known drops not confirmed"], r.missing) end
    return L["too few looted"]
end

local NAME = {
    key = "name",
    title = L["Name"],
    w = 210,
    text = function(r) return tostring(r.name) end,
    sort = function(r) return tostring(r.name):lower() end,
    icon = function(r) return P.SourceIcon(r.key, r.kind) end,
    marks = function(r) return P.SourceMarks(r, r.key) end,
    portraits = true,
}

R.Columns = {
    gaps = {
        NAME,
        { key = "lmin", title = L["Level"], w = 60, text = P.LevelText, sort = function(r) return r.lmin or 0 end },
        { key = "gap", title = L["Missing"], w = 190, text = GapText, sort = GapText },
        { key = "n", title = "n", w = 40, align = "RIGHT", text = function(r) return tostring(r.n) end },
    },
    zone = {
        NAME,
        { key = "lmin", title = L["Level"], w = 60, text = P.LevelText, sort = function(r) return r.lmin or 0 end },
        { key = "what", title = L["Type"], w = 140, text = function(r) return r.what end },
        {
            key = "n",
            title = "n",
            w = 60,
            align = "RIGHT",
            text = function(r) return r.n > 0 and tostring(r.n) or "" end,
            sort = function(r) return r.n end,
        },
    },
}

R.SECTION_LABEL = SECTION_LABEL

function R.Header(map)
    local m = Lk.ZoneModel(map)
    return {
        icon = "Interface\\Icons\\INV_Misc_Map_01",
        title = m.name,
        sub = (map < 0 and L["Instance"] or L["Zone"]) .. " · #" .. tostring(math.abs(map)),
    }
end

-- Every entry of the zone, for the world map.
local function ZoneKeys(map)
    local keys, seen = {}, {}
    for _, list in pairs(Lk.ZoneModel(map).sections) do
        for _, r in ipairs(list) do
            if not seen[r.key] then
                seen[r.key] = true
                keys[#keys + 1] = r.key
            end
        end
    end
    return keys
end

-- The tab on screen is "To discover" (its spots come from the known sources too).
local discovering = false

local function GapKeys(map)
    local keys = {}
    for i, r in ipairs(Lk.ZoneGaps(map)) do
        keys[i] = r.key
    end
    return keys
end

function R.Actions(map)
    if map < 0 or not ns.MapPins then return {} end
    return {
        {
            label = L["Show on world map"],
            width = 150,
            fn = function() ns.MapPins.ShowZone(map, discovering and GapKeys(map) or ZoneKeys(map), true, discovering) end,
        },
    }
end

function R.Tabs(map)
    local m = Lk.ZoneModel(map)
    local tabs = {}
    for _, s in ipairs(Lk.ZONE_ORDER) do
        local list = m.sections[s]
        if #list > 0 then
            tabs[#tabs + 1] = {
                id = s,
                label = SECTION_LABEL[s],
                count = #list,
                table = "zone",
                -- the same entry can be in several tabs (a rare vendor): copies with that tab's description
                rows = function()
                    local rows = {}
                    for i, r in ipairs(list) do
                        local c = {}
                        for k, v in pairs(r) do
                            c[k] = v
                        end
                        c.what = WHAT[s](r)
                        rows[i] = c
                    end
                    return rows
                end,
            }
        end
    end
    local gaps = Lk.ZoneGaps(map)
    if #gaps > 0 then
        tabs[#tabs + 1] = { id = "gaps", label = L["To discover"], count = #gaps, table = "gaps", rows = gaps }
    end
    if #tabs == 0 then
        tabs[1] = { id = "creatures", label = SECTION_LABEL.creatures, count = 0, table = "zone", rows = {} }
    end
    return tabs
end

-- The zone in numbers (the zones list shows it too).
function R.Facts(map)
    local m = Lk.ZoneModel(map)
    local rows = {}
    for _, s in ipairs(Lk.ZONE_ORDER) do
        if #m.sections[s] > 0 then rows[#rows + 1] = { label = SECTION_LABEL[s], value = ns.Num(#m.sections[s]) } end
    end
    if #rows == 0 then rows[1] = { note = L["Nothing recorded in this zone yet."] } end
    local sections = { { title = L["Zone"], rows = rows } }
    local gaps = #Lk.ZoneGaps(map)
    if gaps > 0 then
        sections[2] = {
            title = L["To discover"],
            rows = {
                { note = L["Creatures and objects nobody has recorded well enough yet."] },
                {
                    entry = true,
                    name = L["Show what is missing"],
                    value = ns.Num(gaps),
                    open = { type = "zone", id = map, tab = "gaps" },
                },
            },
        }
    end
    return { sections = sections }
end

R.Overview = R.Facts

function R.Select(r, tab)
    discovering = tab ~= nil and tab.id == "gaps"
    if not r then return P.Overview() end
    local rows = {}
    local function row(label, value)
        if value and value ~= "" then rows[#rows + 1] = { label = label, value = value } end
    end
    row(L["Type"], ns.KIND_LABEL[r.kind] or tostring(r.kind))
    row(L["Level"], P.LevelText(r))
    if r.n > 0 then row(L["Observations"], tostring(r.n)) end
    row(L["Roles"], Roles(r))
    if r.gap then row(L["Missing"], GapText(r)) end
    if r.sightings then row(L["Seen here"], string.format(L["%d times"], r.sightings)) end
    rows[#rows + 1] = { entry = true, name = L["Open page"], value = "", open = { type = "source", id = r.key } }
    -- the selected entry's spots on the world map (shown when the map is open)
    if ns.MapPins and r.map > 0 then ns.MapPins.ShowZone(r.map, { r.key }, false, r.gap ~= nil) end
    ns.Details.Show({
        title = tostring(r.name),
        subtitle = ns.MapName(r.map),
        sections = { { title = L["Zone"], rows = rows } },
    })
end

-- The page of the zone the player is in (/wcx here), at what is left to discover there.
function R.ShowHere()
    local map = ns.PlayerZone()
    if not map then return false end
    return P.Show({ type = "zone", id = map, tab = #Lk.ZoneGaps(map) > 0 and "gaps" or nil })
end

function R.Open(r) P.Show({ type = "source", id = r.key }) end

function R.KeyOf(r) return tostring(r.key) end

function R.RowTooltip(tt, r)
    tt:AddLine(tostring(r.name), 1, 1, 1)
    local what = r.gap and GapText(r) or r.what
    if what and what ~= "" then tt:AddLine(what, 0.7, 0.7, 0.7) end
    local lvl = P.LevelText(r)
    if lvl ~= "" then tt:AddLine(L["Level"] .. " " .. lvl, 0.7, 0.7, 0.7) end
    tt:AddLine(L["Double-click to open."], 0.5, 0.5, 0.5)
end

P.Register("zone", R)
ns.PageZone = R

return R
