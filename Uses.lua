local _, ns = ...

-- "What is this for?": what an item is good for on this character, the most important use first. Quests, goals,
-- known recipes, quest starters and vendor currencies are reasons to keep it; else the best way to sell it.
local U = {}
ns.Uses = U

local L = ns.L
local Store = ns.Store

local AH_CUT = 0.05 -- the auction house keeps this share of the price
local AH_MAX_AGE = 7 * 86400 -- no advice from older prices
local AH_MARGIN = 1.2 -- what is left of an auction must beat the vendor by this much
local DE_MIN_N = 10 -- disenchants needed before their value is shown
local DE_LEVELS = 10 -- items of the same quality and slot group are pooled per this many item levels

local cache = {}
local dePool
local function Forget() cache = {} end
for _, callback in ipairs({ "DATA_CHANGED", "PRICES_UPDATED", "SETTINGS_CHANGED" }) do
    ns.On(callback, function()
        Forget()
        dePool = nil
    end)
end
for _, callback in ipairs({ "GOALS_CHANGED", "BAGS_CHANGED" }) do
    ns.On(callback, Forget)
end
for _, event in ipairs({ "QUEST_LOG_UPDATE", "SKILL_LINES_CHANGED", "NEW_RECIPE_LEARNED" }) do
    ns.RegisterEvent(event, Forget)
end

-- ---------------------------------------------------------------- disenchanting

-- Pool of an item: quality, armour or weapon, item level band; nil for what cannot be disenchanted.
local function DePoolKey(itemId)
    local d = ns.ItemDetails(itemId)
    local quality = d.quality or Store.ItemFact(itemId, "ql")
    local class = d.classId or Store.ItemFact(itemId, "cl")
    local ilvl = d.ilvl or Store.ItemFact(itemId, "il")
    if not (quality and quality >= 2 and quality <= 4 and (class == 2 or class == 4) and ilvl) then return nil end
    return quality .. ":" .. class .. ":" .. math.floor(ilvl / DE_LEVELS)
end

-- Every recorded disenchant with a known input item, pooled: { [pool] = { n, v = summed value } }.
local function DePool()
    local pools = {}
    for key in pairs(Store.AllSourceKeys()) do
        local input = type(key) == "string" and key:find("^de:") and ns.Lookup.InputItem(key)
        local pool = input and DePoolKey(input)
        if pool then
            local p = pools[pool] or { n = 0, v = 0 }
            pools[pool] = p
            p.n = p.n + Store.SourceBaseCombined(key)
            for id in pairs(Store.SourceItems(key)) do
                local _, _, q = Store.Combined(key, id)
                p.v = p.v + q * ns.Prices.UnitValue(id)
            end
        end
    end
    return pools
end

-- Average value of what disenchanting the item gives, nil without the profession or enough data.
function U.DisenchantValue(itemId)
    if not ns.Crafting.HasProfession("enchanting") then return nil end
    local pool = DePoolKey(itemId)
    if not pool then return nil end
    dePool = dePool or DePool()
    local p = dePool[pool]
    return p and p.n >= DE_MIN_N and p.v > 0 and p.v / p.n or nil
end

-- ---------------------------------------------------------------- the uses

-- Equipped (and not also in the bags): no advice to sell it.
local function Worn(itemId) return ns.BagItems()[itemId] and not ns.BagContents()[itemId] end

local BIND_ON_PICKUP, BIND_QUEST = 1, 4

local function SellUse(itemId)
    if Worn(itemId) then return nil end
    local vendor = ns.Prices.Vendor(itemId) or 0
    local best = vendor > 0 and { id = "vendor", v = vendor, text = L["Sell to a vendor: %s"] } or nil
    local bind = ns.ItemDetails(itemId).bind or Store.ItemFact(itemId, "bd")
    local p = bind ~= BIND_ON_PICKUP and bind ~= BIND_QUEST and ns.Prices.Get(itemId)
    -- no age: an addon that does not say it (TradeSkillMaster keeps its prices up to date itself)
    if p and p.priced and (p.age or 0) <= AH_MAX_AGE then
        local left = p.market * (1 - AH_CUT)
        if left >= vendor * AH_MARGIN then
            best = { id = "auction", v = p.market, text = L["Sell at the auction house: %s"] }
        end
    end
    local de = U.DisenchantValue(itemId)
    if de and de > (best and best.v or 0) then
        best = { id = "disenchant", v = de, text = L["Disenchant it: about %s"] }
    end
    if not best then return nil end
    best.text = string.format(best.text, ns.Coin(best.v))
    if best.id ~= "vendor" and vendor > 0 then
        best.text = best.text .. string.format(L[" (vendor %s)"], ns.Coin(vendor))
    end
    return best
end

local function Build(itemId)
    local out = {}
    local function keep(id, text) out[#out + 1] = { id = id, keep = true, text = text } end
    if ns.Quests.NeedsItem(itemId) then keep("quest", L["a quest in your log needs it"]) end
    local goal = ns.FarmingOn() and ns.db.farm.goals[itemId]
    if goal then keep("goal", string.format(L["your goal is %d"], goal.target)) end
    local taught = ns.RecipeItems.SpellsOf(itemId)[1]
    local product = taught and ns.Crafting.ForSpell(taught)
    local recipe = product and ns.Crafting.Get(product)
    if recipe and ns.Crafting.HasProfession(recipe.pf) and not ns.Crafting.Learned(product) then
        keep("learn", string.format(L["teaches %s, which you do not know yet"], ns.Crafting.RecipeName(taught) or "?"))
    end
    local recipes, known = 0, 0
    for product in pairs(ns.Crafting.Using(itemId)) do
        recipes = recipes + 1
        if ns.Crafting.Learned(product) then known = known + 1 end
    end
    if known > 0 then keep("recipe", string.format(L["reagent in %d recipes, you know %d"], recipes, known)) end
    for _, key in ipairs(ns.Quests.Index().startedBy[itemId] or {}) do
        if not ns.Quests.IsCompleted(ns.Quests.IdFromKey(key)) then
            keep("starts", string.format(L["starts the quest %s"], tostring((Store.SourceMeta(key)))))
        end
    end
    local npc = next(ns.Vendors.ForCurrency(itemId))
    if npc then keep("currency", string.format(L["%s takes it as payment"], ns.Vendors.Name(npc))) end
    out[#out + 1] = SellUse(itemId)
    if recipes > 0 and known == 0 then
        out[#out + 1] = { id = "reagent", text = string.format(L["Reagent in %d recipes"], recipes) }
    end
    return out
end

-- The uses of an item, most important first: { { id = "quest"|"goal"|"learn"|"recipe"|"starts"|"currency"|"auction"|
-- "disenchant"|"vendor"|"reagent", keep = a reason not to sell it, text } }. Read-only.
function U.For(itemId) return ns.Remember(cache, itemId, Build) end

-- "Keep: starts the quest The Collector" / "Sell at the auction house: 1g 20s (vendor 12s)"
function U.Text(use) return use.keep and string.format(L["Keep: %s"], use.text) or use.text end

return U
