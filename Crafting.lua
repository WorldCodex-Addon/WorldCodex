local _, ns = ...

-- Recipes of the professions the player opens: what an item is made from, and what it is used for.
-- db.recipes[productKey] = { pf = profession key, mn = min made, mx = max made, r = { [reagentId] = n },
--                           sid = recipe spell id, t }
-- productKey is the created item id, or "enchant:<spellId>" for recipes that create no item.
-- Read through C_TradeSkillUI (WoW Forever has no GetTradeSkill*/GetCraft* functions, see the in-game
-- API dump in .claude/skills/wow-forever-api): all recipes of the open profession window, including
-- ones the player has not learned, read in the background. The window itself is never changed.
local Cr = {}
ns.Crafting = Cr

local Store = ns.Store

-- Locale-neutral profession keys from the profession spell names of this client.
Cr.PROFESSION_SPELLS = {
    alchemy = 2259,
    blacksmithing = 2018,
    enchanting = 7411,
    engineering = 4036,
    leatherworking = 2108,
    tailoring = 3908,
    cooking = 2550,
    firstaid = 3273,
    smelting = 2656,
    jewelcrafting = 25229,
    inscription = 45357,
    poisons = 2842,
}

local profByName
function Cr.ProfessionKey(name)
    if type(name) ~= "string" or name == "" then return "other" end
    if not profByName then
        profByName = {}
        for key, spell in pairs(Cr.PROFESSION_SPELLS) do
            local n = ns.SpellName(spell)
            if n then profByName[n:lower()] = key end
        end
    end
    return profByName[name:lower()] or name:lower():gsub("[^%w]", "")
end

-- Localized profession name for a key (falls back to the key).
function Cr.ProfessionName(key)
    local spell = Cr.PROFESSION_SPELLS[key]
    return spell and ns.SpellName(spell) or tostring(key)
end

local function Db() return ns.db.recipes end

-- Same recipe facts (profession, amount made, reagents)?
local function SameRecipe(a, b)
    if a.pf ~= b.pf or a.mn ~= b.mn or a.mx ~= b.mx or a.sid ~= b.sid or type(a.r) ~= "table" then return false end
    for id, n in pairs(b.r) do
        if a.r[id] ~= n then return false end
    end
    for id in pairs(a.r) do
        if b.r[id] == nil then return false end
    end
    return true
end

-- Enum.Profession names -> profession keys (the same in every client language). Mining's crafting
-- window is smelting.
local PROFESSION_ENUM = {
    FirstAid = "firstaid",
    Blacksmithing = "blacksmithing",
    Leatherworking = "leatherworking",
    Alchemy = "alchemy",
    Cooking = "cooking",
    Mining = "smelting",
    Tailoring = "tailoring",
    Engineering = "engineering",
    Enchanting = "enchanting",
    Jewelcrafting = "jewelcrafting",
    Inscription = "inscription",
}

-- Profession key of a ProfessionInfo (C_TradeSkillUI.GetBaseProfessionInfo / GetProfessionInfoByRecipeID).
function Cr.ProfessionKeyOf(info)
    if type(info) ~= "table" then return nil end
    local profession = info.profession
    if profession ~= nil and Enum and Enum.Profession then
        for name, value in pairs(Enum.Profession) do
            if value == profession and PROFESSION_ENUM[name] then return PROFESSION_ENUM[name] end
        end
    end
    local name = info.parentProfessionName or info.professionName
    if type(name) == "string" and name ~= "" then return Cr.ProfessionKey(name) end
    return nil
end

local function EnumValue(enum, name, default)
    local e = Enum and Enum[enum]
    return e and e[name] or default
end

-- The required basic reagents of a recipe schematic, { [itemId] = n }; nil when there are none or one
-- cannot be read (a currency). Optional and finishing reagents change the result, not the recipe.
local function Reagents(schematic)
    if type(schematic) ~= "table" then return nil end
    local basic = EnumValue("CraftingReagentType", "Basic", 1)
    local reagents = {}
    local slots = type(schematic.reagentSlotSchematics) == "table" and schematic.reagentSlotSchematics or {}
    for _, slot in ipairs(slots) do
        if type(slot) == "table" and slot.reagentType == basic then
            local first = type(slot.reagents) == "table" and slot.reagents[1]
            local id = type(first) == "table" and first.itemID
            local n = tonumber(slot.quantityRequired)
            if not id or not n or n <= 0 then return nil end
            reagents[id] = (reagents[id] or 0) + n
        end
    end
    return next(reagents) and reagents or nil
end

-- One recipe (spell id) from the client's recipe data: productKey, record; nil for recipes that are no
-- crafting recipe (salvage, gathering, recraft) or whose reagents cannot all be read.
function Cr.ReadRecipe(recipeID, pf)
    local T = C_TradeSkillUI
    if not (T and T.GetRecipeSchematic) or type(recipeID) ~= "number" then return nil end
    local info = ns.Call(T.GetRecipeInfo, recipeID)
    if type(info) == "table" then
        if info.isSalvageRecipe or info.isGatheringRecipe or info.isRecraft or info.isDummyRecipe then return nil end
    end
    local schematic = ns.Call(T.GetRecipeSchematic, recipeID, false)
    if type(schematic) ~= "table" then return nil end
    local product
    if schematic.recipeType == EnumValue("TradeskillRecipeType", "Enchant", 3) then
        product = "enchant:" .. recipeID
    elseif schematic.recipeType == nil or schematic.recipeType == EnumValue("TradeskillRecipeType", "Item", 1) then
        product = schematic.outputItemID
        if not product then
            local out = ns.Call(T.GetRecipeOutputItemData, recipeID)
            product = type(out) == "table" and (out.itemID or ns.ItemIdFromLink(out.hyperlink)) or nil
        end
    end
    if not product then return nil end
    local reagents = Reagents(schematic)
    if not reagents then return nil end
    local mn = math.max(1, tonumber(schematic.quantityMin) or 1)
    local mx = math.max(mn, tonumber(schematic.quantityMax) or mn)
    return product, { pf = pf or "other", mn = mn, mx = mx, r = reagents, sid = recipeID }
end

-- Stores a recipe; true when its facts changed (then it is news for the next share string).
local function Save(product, rec)
    if rec.sid and ns.Spells then ns.Spells.Record(rec.sid) end
    local old = Db()[product]
    rec.t, rec.rv = ns.time(), old and old.rv
    Db()[product] = rec
    if old and SameRecipe(old, rec) then return false end
    if ns.Items then
        if type(product) == "number" then ns.Items.Queue(product) end
        for id in pairs(rec.r) do
            ns.Items.Queue(id)
        end
    end
    Store.Mark(rec)
    return true
end

local function Changed(count)
    if count > 0 then
        Cr.indexDirty = true
        ns.Fire("DATA_CHANGED", "recipes")
    end
end

local RESCAN_AFTER = 600
local reading = {} -- the same keys while their read is running
local scanned = {} -- "professionID:recipe count" -> time of the last full read

-- Reads every recipe of the open profession window, a few milliseconds per frame (ns.RunJob). The same
-- profession with the same number of recipes is read again only after RESCAN_AFTER seconds.
function Cr.ScanOpenProfession()
    local T = C_TradeSkillUI
    if not (T and T.GetRecipeSchematic) then return false end
    if T.IsTradeSkillReady and not ns.Call(T.IsTradeSkillReady) then return false end
    -- while the data source changes the list is incomplete; TRADE_SKILL_LIST_UPDATE follows
    if ns.Call(T.IsDataSourceChanging) or ns.Call(T.IsNPCCrafting) or ns.Call(T.IsRuneforging) then return false end
    local ids = ns.Call(T.GetAllRecipeIDs) or ns.Call(T.GetFilteredRecipeIDs)
    if type(ids) ~= "table" or #ids == 0 then return false end
    local base = ns.Call(T.GetBaseProfessionInfo)
    local pf = Cr.ProfessionKeyOf(base)
    local key = tostring(type(base) == "table" and base.professionID or "?") .. ":" .. #ids
    if reading[key] or (scanned[key] and GetTime() - scanned[key] < RESCAN_AFTER) then return false end
    reading[key] = true
    local list = {}
    for i, id in ipairs(ids) do
        list[i] = id
    end
    -- a job per profession: opening the next window does not end the read of the one before
    ns.RunJob("recipes:" .. key, function()
        local stored, changed = 0, 0
        for _, id in ipairs(list) do
            local product, rec = Cr.ReadRecipe(id, pf or Cr.ProfessionKeyOf(ns.Call(T.GetProfessionInfoByRecipeID, id)))
            if product then
                stored = stored + 1
                if Save(product, rec) then changed = changed + 1 end
            end
            ns.Yield()
        end
        return { recipes = #list, stored = stored, changed = changed, profession = pf }
    end, function(ok, result)
        reading[key] = nil
        if not ok or type(result) ~= "table" then return end
        scanned[key] = GetTime()
        Cr.lastScan = result
        Changed(result.changed)
    end)
    return true
end

-- A recipe just learned: read at once.
function Cr.ReadLearned(recipeID)
    local T = C_TradeSkillUI
    if not T then return end
    local pf = Cr.ProfessionKeyOf(ns.Call(T.GetProfessionInfoByRecipeID, recipeID))
    local product, rec = Cr.ReadRecipe(recipeID, pf)
    if product and Save(product, rec) then Changed(1) end
end

-- ---------------------------------------------------------------- layers and readers

-- The community file ships recipes with a spell id without reagents (merge.py _lua_recipes): they are
-- read from the client once per loaded file, on the first read of the community layer
-- (GetRecipeSchematic answers for any recipe spell, also of professions the player does not have;
-- about 35 ms for 2,500 recipes, confirmed in game). A recipe the client cannot read stays without `r`
-- and is skipped like any record without reagents.
local filled
local recipeNames = {} -- recipe spell id -> name in the client's language, false = the client has none
local function FillRecipe(r)
    local get = C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic
    local sid = get and type(r) == "table" and r.r == nil and tonumber(r.sid)
    if not sid then return end
    local schematic = ns.Call(get, sid, false)
    r.r = Reagents(schematic)
    recipeNames[sid] = type(schematic) == "table" and schematic.name or nil
end

local function FillReagents(recipes, yield)
    if filled == recipes then return end
    for _, r in pairs(recipes) do
        if yield then ns.Yield(4) end
        FillRecipe(r)
    end
    filled = recipes
end

-- Name of a recipe spell in the client's language ("Enchant Boots - Speed"), nil when it has none.
function Cr.RecipeName(sid)
    if recipeNames[sid] == nil then
        local schematic = ns.Call(C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic, sid, false)
        recipeNames[sid] = type(schematic) == "table" and schematic.name or ns.SpellName(sid) or false
    end
    return recipeNames[sid] or nil
end

-- Recipe spell id of a recipe record (nil for records without one).
function Cr.SpellId(product, r) return tonumber(r.sid) or tonumber(tostring(product):match("^enchant:(%d+)$")) end

function Cr.Layers()
    local layers = Store.Layers(Db(), "rc", "recipes")
    local last = layers[#layers]
    if last.layer == "community" then FillReagents(last.t) end
    return layers
end

function Cr.Get(product)
    for _, l in ipairs(Store.Layers(Db(), "rc", "recipes")) do
        local r = l.t[product]
        if l.layer == "community" and filled ~= l.t then FillRecipe(r) end -- only this one
        if type(r) == "table" and type(r.r) == "table" then return r, l.layer end
    end
    return nil
end

local using, bySpell -- reagentId -> { [productKey] = true }; recipe spell id -> productKey
Cr.indexDirty = true

local function Rebuild()
    local byReagent, products = {}, {}
    Cr.indexDirty = false -- before: what changes while a job builds this makes it outdated again
    for _, l in ipairs(Cr.Layers()) do
        for _, product in ipairs(ns.Keys(l.t)) do
            ns.Yield(2)
            local r = l.t[product]
            if type(r) == "table" and type(r.r) == "table" then
                for id in pairs(r.r) do
                    byReagent[id] = byReagent[id] or {}
                    byReagent[id][product] = true
                end
                local sid = Cr.SpellId(product, r)
                if sid and products[sid] == nil then products[sid] = product end
            end
        end
    end
    using, bySpell = byReagent, products
end

function Cr.Using(reagentId)
    if ns.MustBuild(using, Cr.indexDirty) then Rebuild() end
    return using and using[reagentId] or {}
end

-- Product key of a recipe spell (nil when unknown).
function Cr.ForSpell(spellId)
    if ns.MustBuild(bySpell, Cr.indexDirty) then Rebuild() end
    return bySpell and bySpell[spellId] or nil
end

-- Recipe spell id of a product key (nil when unknown).
function Cr.SpellOf(product) return Cr.SpellId(product, Cr.Get(product) or {}) end

-- ---------------------------------------------------------------- what the character can craft

local professions -- { [profession key] = true }
local learned = {} -- product key -> learned; both read again when skills or recipes change
local learnedBefore = {} -- what `learned` was before that, for tooltips until Prepare has asked again

local function ReadProfessions()
    local out = {}
    -- up to six skill indices with nil in between
    local list = GetProfessions and { pcall(GetProfessions) } or {}
    for i = 2, table.maxn(list) do
        local ok, name, _, _, _, _, _, line = pcall(GetProfessionInfo, list[i])
        if ok and list[i] then
            for key, id in pairs(ns.Trainers.SKILL_LINES) do
                if id == line then out[key] = true end
            end
            local key = type(name) == "string" and ns.Trainers.ProfessionKey(name)
            if key then out[key] = true end
        end
    end
    return out
end

-- Whether the character has the profession (key as in recipe records' `pf`).
function Cr.HasProfession(pf)
    professions = professions or ReadProfessions()
    return professions[pf] == true
end

-- Whether the character knows the recipe of a product key.
function Cr.Learned(product)
    if learned[product] == nil then
        if not ns.MustBuild(nil) then return learnedBefore[product] == true end
        local sid = Cr.SpellOf(product)
        local info = sid and C_TradeSkillUI and ns.Call(C_TradeSkillUI.GetRecipeInfo, sid)
        learned[product] = sid ~= nil
            and ((type(info) == "table" and info.learned == true) or ns.Call(IsPlayerSpell, sid) == true)
    end
    return learned[product]
end

-- Reads ahead, in a job, what the first item tooltips would have to ask the client for: the reagents of the
-- community's recipes and which recipes the character knows (a common reagent is in hundreds of them).
function Cr.Prepare()
    local c = ns.db.settings.useCommunity and Store.Community()
    if c and type(c.recipes) == "table" then FillReagents(c.recipes, true) end
    Cr.ForSpell(0)
    local products = bySpell -- a rebuild makes a new table
    for _, sid in ipairs(ns.Keys(products)) do
        Cr.Learned(products[sid])
        ns.Yield(8)
    end
end

local function ForgetLearned()
    for product, known in pairs(learned) do
        learnedBefore[product] = known
    end
    learned = {}
end

local function ForgetSkills()
    professions = nil
    ForgetLearned()
end
for _, event in ipairs({ "SKILL_LINES_CHANGED", "NEW_RECIPE_LEARNED", "TRADE_SKILL_LIST_UPDATE" }) do
    ns.RegisterEvent(event, ForgetSkills)
end

-- loot changes no recipe: the item tooltip reads these indexes, a rebuild per loot window would be felt
ns.On("DATA_CHANGED", function(what)
    if what ~= "recipes" and what ~= "loot" then Cr.indexDirty = true end
    if what == "recipes" or what == "peer" then ForgetLearned() end
end)
ns.On("SETTINGS_CHANGED", function()
    Cr.indexDirty = true
    ForgetLearned() -- a product can have another recipe in another layer
end)

ns.On("DB_READY", function(db)
    -- the window sends these often (filters, crafting); one read shortly after the last of them
    local token = 0
    local function Soon()
        token = token + 1
        local mine = token
        ns.After(0.5, function()
            if mine == token then Cr.ScanOpenProfession() end
        end)
    end
    for _, event in ipairs({ "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGED" }) do
        ns.RegisterEvent(event, Soon)
    end
    ns.RegisterEvent("NEW_RECIPE_LEARNED", function(recipeID) Cr.ReadLearned(recipeID) end)
end)

return Cr
