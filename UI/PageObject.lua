local _, ns = ...

-- Object page ("go:<objectId>": chests, herbs, ore veins, quest objects such as wanted posters): what it
-- contains, which quests it starts or ends, where it stands. Built on the source page (UI/PageSource.lua),
-- whose columns, row handling and map tab it shares; P.Show opens "go:" keys here.
local L = ns.L
local P = ns.Page
local Lk = ns.Lookup
local S = ns.PageSource

local R = setmetatable({}, { __index = S })

R.Groups = { { id = "loot", label = L["Contains"], tabs = { "drops", "known", "diffs" } } }

local OBJECT_KIND = {
    herb = L["Herb"],
    mine = L["Ore vein"],
    lockpick = L["Locked chest"],
    object = L["Chest or object"],
    fish = L["Fishing pool"],
}

function R.Header(key, layer)
    local m = Lk.SourceModel(key, layer)
    local kind = OBJECT_KIND[m.kind] or L["Object"]
    local roles = m.roles and next(m.roles) and L["Quest object"] or nil
    local sub = { roles or kind, string.format(L["Object #%s"], tostring(key):match("^go:(%d+)$") or tostring(key)) }
    if m.zones[1] then sub[#sub + 1] = S.ZoneLine(m.zones) end
    local s = m.summary
    local info
    if s.n > 0 then
        info = string.format("%d %s", s.n, L["times opened or gathered"])
        local pers = m.personal
        if pers then
            info = info
                .. "\n"
                .. string.format(
                    L["You: %s attempts, %s failed"],
                    tostring(pers.attempts or 0),
                    tostring(pers.fails or 0)
                )
        end
    else
        info = L["no data yet"]
    end
    return {
        icon = P.KIND_ICON[m.kind] or P.KIND_ICON.object,
        title = tostring(m.name),
        sub = table.concat(sub, " · "),
        info = info,
    }
end

function R.Tabs(key, layer)
    local m = Lk.SourceModel(key, layer)
    local tabs = {}
    if ns.Store.HasSource(key) then
        tabs[1] = {
            id = "drops",
            label = L["Contains"],
            count = #m.items,
            table = "items",
            rows = m.items,
            empty = layer == "mine" and L["You have no loot from this source yet."] or L["No loot recorded yet."],
        }
    end
    R.AddKnownTab(tabs, m)
    for _, t in ipairs(ns.SourceTabs and ns.SourceTabs(key, layer) or {}) do
        tabs[#tabs + 1] = t
    end
    if #m.diffs > 0 then
        tabs[#tabs + 1] = { id = "diffs", label = L["Differences"], count = #m.diffs, table = "diffs", rows = m.diffs }
    end
    if next(ns.Store.Spawns(key)) then tabs[#tabs + 1] = { id = "map", label = L["Map"], custom = "map" } end
    if #tabs == 0 then
        tabs[1] = {
            id = "drops",
            label = L["Contains"],
            count = 0,
            table = "items",
            rows = {},
            empty = L["No loot recorded yet."],
        }
    end
    return tabs
end

P.Register("object", R)
ns.PageObject = R

return R
