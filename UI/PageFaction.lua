local _, ns = ...

-- Faction page (id = faction id): the player's standing, the faction's description, and every mob and
-- quest whose kill or turn-in changed the standing with it, with the average change (Factions.lua).
local L = ns.L
local P = ns.Page
local X = ns.PageExtra

local R = { noLayers = true, split = true }

R.Columns = {
    faction = {
        {
            key = "name",
            title = L["Source"],
            w = 200,
            text = function(r) return tostring(r.name) end,
            sort = function(r) return tostring(r.name):lower() end,
            icon = function(r) return P.SourceIcon(r.key, r.kind) end,
            marks = function(r) return P.SourceMarks(r, r.key) end,
            portraits = true,
        },
        {
            key = "kind",
            title = L["Type"],
            w = 80,
            text = function(r) return ns.KIND_LABEL[r.kind] or tostring(r.kind) end,
        },
        { key = "zone", title = L["Zone"], w = 110, text = P.ZoneText, sort = P.ZoneText },
        {
            key = "gain",
            title = L["Reputation"],
            w = 70,
            align = "RIGHT",
            text = function(r) return X.GainText(r.n, r.v) end,
            sort = function(r) return r.v / r.n end,
        },
        { key = "n", title = "n", w = 50, align = "RIGHT", text = function(r) return tostring(r.n) end },
    },
}

-- Sources that changed the standing, best average gain first.
local function Rows(fid)
    local rows = {}
    for key in pairs(ns.Factions.Sources(fid)) do
        local e = ns.Factions.ForSource(key)[fid]
        if e then
            local name, kind = ns.Store.SourceMeta(key)
            rows[#rows + 1] = { key = key, name = name, kind = kind, n = e[1], v = e[2] }
        end
    end
    table.sort(rows, function(a, b)
        local ga, gb = a.v / a.n, b.v / b.n
        if ga ~= gb then return ga > gb end
        return tostring(a.name) < tostring(b.name)
    end)
    return rows
end

function R.Header(fid)
    local sub = { L["Faction"], "#" .. tostring(fid) }
    local st = ns.Factions.Standing(fid)
    local info = {}
    if st and st.label then
        local line = L["Your standing"] .. ": " .. st.label
        if st.value and st.max then line = line .. string.format(" (%d / %d)", st.value, st.max) end
        info[#info + 1] = line
    end
    local desc = ns.Factions.Description(fid)
    if desc then info[#info + 1] = desc end
    return {
        icon = "Interface\\Icons\\INV_Misc_Note_02",
        title = ns.Factions.Name(fid),
        sub = table.concat(sub, " · "),
        info = table.concat(info, "\n"),
    }
end

function R.Tabs(fid)
    local rows = Rows(fid)
    return {
        {
            id = "sources",
            label = L["Reputation from"],
            count = #rows,
            table = "faction",
            rows = rows,
            empty = L["No reputation changes recorded for this faction yet."],
        },
    }
end

-- Left page: standing and description are the heading's info text.
function R.Overview()
    local note = { note = L["Kill mobs or turn in quests to record reputation."] }
    return { sections = { { title = L["Reputation"], rows = { note } } } }
end

function R.Select(r)
    if not r then return P.Overview() end
    ns.Details.Show({
        title = tostring(r.name),
        subtitle = ns.KIND_LABEL[r.kind] or tostring(r.kind),
        sections = {
            {
                title = L["Reputation"],
                rows = {
                    { label = L["Average change"], value = X.GainText(r.n, r.v) },
                    { label = L["Observations"], value = tostring(r.n) },
                    { entry = true, name = L["Open page"], value = "", open = { type = "source", id = r.key } },
                },
            },
        },
    })
end

function R.Open(r) P.Show({ type = "source", id = r.key }) end

function R.KeyOf(r) return tostring(r.key) end

function R.RowTooltip(tt, r)
    tt:AddLine(tostring(r.name), 1, 1, 1)
    tt:AddDoubleLine(L["Reputation"], X.GainText(r.n, r.v), 0.8, 0.8, 0.8, 1, 1, 1)
    tt:AddDoubleLine(L["Observations"], tostring(r.n), 0.8, 0.8, 0.8, 1, 1, 1)
    tt:AddLine(L["Double-click to open."], 0.5, 0.5, 0.5)
end

P.Register("faction", R)
ns.PageFaction = R

return R
