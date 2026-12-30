local _, ns = ...

-- Recipe items ("Pattern: Tuxedo Pants") and the recipe spells they teach: where a recipe itself comes from.
-- The client does not say which recipe an item teaches: every recipe item has the same use spell (402265). The
-- link comes from the community file (`recipeItems`, found by merge.py in every uploaded language), else from
-- the names: a recipe item is called "<kind>: <recipe or product>" in every client language.
local Ri = {}
ns.RecipeItems = Ri

local Store = ns.Store

local RECIPE_CLASS = 9
-- Item subclass of recipe items (Enum.ItemRecipeSubclass) -> profession key: "Plans: Radiant Gloves" and
-- "Pattern: Radiant Gloves" are different recipes.
local SUBCLASS_PROFESSION = {
    [1] = "leatherworking",
    [2] = "tailoring",
    [3] = "engineering",
    [4] = "blacksmithing",
    [5] = "cooking",
    [6] = "alchemy",
    [7] = "firstaid",
    [8] = "enchanting",
    [10] = "jewelcrafting",
    [11] = "inscription",
}

-- The index: names = comparable name -> { [spellId] = profession key }, spells = itemId -> { spellId },
-- items = spellId -> { itemId }. Building it goes through every known item, far too slow for the tooltip that
-- asks for it, so an outdated one stays in use until a new one was built in the background (Refresh).
local index
local NONE = {}
local NO_INDEX = { names = NONE, spells = NONE, items = NONE }

-- Letters and digits only: "Recipe: Transmute Iron to Gold" teaches "Transmute: Iron to Gold".
local function Comparable(name) return (name:lower():gsub("\194\160", ""):gsub("[%p%s]", "")) end

local function AddName(names, name, sid, pf)
    if type(name) ~= "string" or name == "" then return end
    local key = Comparable(name)
    names[key] = names[key] or {}
    names[key][sid] = pf
end

-- The names an item is recorded under (the client's language and the community's); never asks the client,
-- which would load thousands of items.
local function RecordedNames(itemId)
    local own, shared = ns.db.items[itemId], Store.CommunityItem(itemId)
    return { own and own.n or false, shared and rawget(shared, "n") or false, Store.CommunityItemName(itemId) or false }
end

local function IndexNames()
    local names = {}
    for _, l in ipairs(ns.Crafting.Layers()) do
        -- a list of the keys: the table can change while a job waits for the next frame
        for _, product in ipairs(ns.Keys(l.t)) do
            local r = l.t[product]
            ns.Yield(4)
            local sid = type(r) == "table" and ns.Crafting.SpellId(product, r)
            if sid then
                AddName(names, ns.Crafting.RecipeName(sid), sid, r.pf)
                for _, name in ipairs(type(product) == "number" and RecordedNames(product) or NONE) do
                    AddName(names, name, sid, r.pf)
                end
            end
        end
    end
    return names
end

local function IsRecipeItem(itemId) return Store.ItemFact(itemId, "cl") == RECIPE_CLASS end

-- Recipe spells whose name one of the item's names ends with, sorted; nil when there are none.
local function Match(ix, itemId, names)
    local found, list = {}, {}
    for _, name in ipairs(names) do
        local taught = name and name:match("^.-:%s*(.+)$")
        for sid, pf in pairs(taught and ix.names[Comparable(taught)] or NONE) do
            found[sid] = pf
        end
    end
    if not next(found) or not IsRecipeItem(itemId) then return nil end
    local profession = SUBCLASS_PROFESSION[Store.ItemFact(itemId, "sc")]
    for sid, pf in pairs(found) do
        if not profession or pf == profession then list[#list + 1] = sid end
    end
    table.sort(list)
    return list[1] and list or nil
end

local function Link(ix, itemId, sids)
    if not sids or ix.spells[itemId] then return end
    ix.spells[itemId] = sids
    for _, sid in ipairs(sids) do
        ix.items[sid] = ix.items[sid] or {}
        table.insert(ix.items[sid], itemId)
    end
end

local function Build()
    local ix = { names = IndexNames(), spells = {}, items = {} }
    local c = ns.db.settings.useCommunity and Store.Community()
    for itemId, sids in pairs(c and c.recipeItems or NONE) do
        Link(ix, itemId, sids)
    end
    for itemId in pairs(Store.AllItemIds()) do
        if not ix.spells[itemId] then Link(ix, itemId, Match(ix, itemId, RecordedNames(itemId))) end
        ns.Yield(4)
    end
    for _, items in pairs(ix.items) do
        table.sort(items)
    end
    return ix
end

local function Index()
    if ns.MustBuild(index) then index = Build() end
    return index or NO_INDEX
end

-- Recipe spells an item teaches, { spellId }; empty for everything but recipe items. Several when the game has
-- more than one recipe of that name and profession. Cheap for other items (tooltips ask). Read-only.
function Ri.SpellsOf(itemId)
    if not IsRecipeItem(itemId) then return NONE end
    local ix = Index()
    -- an item recorded under no name yet, or looted since the index was built
    if ix ~= NO_INDEX and not ix.spells[itemId] then Link(ix, itemId, Match(ix, itemId, { ns.ItemName(itemId) })) end
    return ix.spells[itemId] or NONE
end

-- Items that teach a recipe spell, { itemId }. Read-only.
function Ri.ForSpell(spellId) return Index().items[spellId] or NONE end

-- Where to learn a recipe, in short: a trainer's name, else the easiest way to one of its recipe items; nil
-- when nothing is known.
function Ri.Teacher(spellId)
    local npc = next(ns.Trainers.ForSpell(spellId))
    if npc then return ns.Npcs.Name(npc) end
    for _, itemId in ipairs(Ri.ForSpell(spellId)) do
        local way = ns.Ways.For(itemId)[1]
        if way then return way.name end
    end
    return nil
end

local REFRESH_DELAY = 3 -- several changes in a row count as one
local pending = false

-- Builds the indexes item tooltips read in the background, before a tooltip needs them.
local function Refresh()
    if ns.InCombat() then return ns.After(REFRESH_DELAY, Refresh) end
    pending = false
    ns.RunJob("recipeItems", function()
        ns.Vendors.ForItem(0)
        ns.Yield(64)
        ns.Crafting.Prepare()
        ns.Yield(64)
        ns.Trainers.ForItem(0)
        ns.Yield(64)
        ns.Quests.Index()
        ns.Yield(64)
        return Build()
    end, function(ok, ix)
        ns.indexesDue = pending -- something changed meanwhile: the next job is due already
        if not ok then return end
        index = ix
        ns.Fire("INDEXES_READY")
    end)
end

local function Outdated(delay)
    if pending then return end
    pending, ns.indexesDue = true, true
    ns.After(delay or REFRESH_DELAY, Refresh)
end
-- loot links no recipe (SpellsOf finds a new recipe item by itself)
ns.On("DATA_CHANGED", function(what)
    if what ~= "loot" then Outdated() end
end)
ns.On("SETTINGS_CHANGED", function() Outdated() end)
-- a full auction house scan names many items at once (single searches: SpellsOf finds them)
ns.On("PRICES_UPDATED", function(itemId, from)
    if not itemId and from ~= "addon" then Outdated() end
end)
for _, event in ipairs({ "SKILL_LINES_CHANGED", "NEW_RECIPE_LEARNED", "TRADE_SKILL_LIST_UPDATE" }) do
    ns.RegisterEvent(event, function() Outdated() end)
end
-- soon: the first tooltip would otherwise build them all
ns.RegisterEvent("PLAYER_LOGIN", function() Outdated(0.5) end)

-- /worldcodex diag recipe <item id, link or recipe spell id>: what the client says about where a recipe comes
-- from, and what it is linked with.
function Ri.Diagnose(id)
    if type(id) ~= "number" then return { "/worldcodex diag recipe <item id, item link or recipe spell id>" } end
    local out, spells = {}, { id }
    if IsRecipeItem(id) then
        spells = Ri.SpellsOf(id)
        out[1] = string.format("item %d %s teaches: %s", id, ns.ItemName(id), table.concat(spells, ", "))
        local data = ns.Call(C_TooltipInfo and C_TooltipInfo.GetItemByID, id)
        for i, line in ipairs(type(data) == "table" and data.lines or NONE) do
            local parts = {}
            for k, v in pairs(line) do
                v = ns.Plain(v)
                if type(v) ~= "table" then parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
            end
            table.sort(parts)
            out[#out + 1] = string.format("  line %d: %s", i, table.concat(parts, " "))
        end
    end
    for _, sid in ipairs(spells) do
        local T = C_TradeSkillUI or NONE
        out[#out + 1] = string.format(
            "recipe %d %s: product %s, items %s, teacher %s",
            sid,
            tostring(ns.Crafting.RecipeName(sid)),
            tostring(ns.Crafting.ForSpell(sid)),
            table.concat(Ri.ForSpell(sid), ", "),
            tostring(Ri.Teacher(sid))
        )
        out[#out + 1] = "  source text: " .. tostring(ns.Call(T.GetRecipeSourceText, sid))
        out[#out + 1] = "  item link: " .. tostring(ns.Call(T.GetRecipeItemLink, sid))
    end
    return out
end

return Ri
