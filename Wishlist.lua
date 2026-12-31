local _, ns = ...

-- The wishlist: items the player marked with the star on their page (db.wishlist, one list of item ids in the
-- player's order; personal, never shared). Shown in groups: gear by equipment slot, everything else by item class.
-- A group has no order of its own, it shows its items in the order of the whole list.
local L = ns.L
local WL = {}
ns.Wishlist = WL

-- Slots of the character with the inventory types worn there; the first one names the slot.
local SLOTS = {
    { "INVTYPE_HEAD" },
    { "INVTYPE_NECK" },
    { "INVTYPE_SHOULDER" },
    { "INVTYPE_CLOAK" },
    { "INVTYPE_CHEST", "INVTYPE_ROBE" },
    { "INVTYPE_BODY" },
    { "INVTYPE_TABARD" },
    { "INVTYPE_WRIST" },
    { "INVTYPE_HAND" },
    { "INVTYPE_WAIST" },
    { "INVTYPE_LEGS" },
    { "INVTYPE_FEET" },
    { "INVTYPE_FINGER" },
    { "INVTYPE_TRINKET" },
    { "INVTYPE_WEAPONMAINHAND", "INVTYPE_WEAPON", "INVTYPE_2HWEAPON" },
    { "INVTYPE_WEAPONOFFHAND", "INVTYPE_SHIELD", "INVTYPE_HOLDABLE" },
    { "INVTYPE_RANGED", "INVTYPE_RANGEDRIGHT", "INVTYPE_THROWN", "INVTYPE_RELIC", "INVTYPE_AMMO" },
}
local SLOT_OF = {}
for i, types in ipairs(SLOTS) do
    for _, loc in ipairs(types) do
        SLOT_OF[loc] = i
    end
end

-- Item classes (Enum.ItemClass) of the other lists, in their order; classes not named here are "Other".
local CLASSES = { 7, 9, 0, 3, 1, 12 }
local CLASS_ALIAS = { [5] = 7 } -- reagents are trade goods
local OTHER = "other"

local function IndexOf(id)
    for i, other in ipairs(ns.db.wishlist) do
        if other == id then return i end
    end
    return nil
end

function WL.Has(id) return IndexOf(id) ~= nil end

function WL.Count() return #ns.db.wishlist end

-- Puts an item at the end of the list, or takes it off.
function WL.Toggle(id)
    if type(id) ~= "number" then return end
    local at = IndexOf(id)
    if at then
        table.remove(ns.db.wishlist, at)
    else
        table.insert(ns.db.wishlist, id)
    end
    ns.Fire("WISHLIST_CHANGED")
end

-- Moves an item to the place before the item `before`; nil = behind all others.
function WL.Move(id, before)
    local at = IndexOf(id)
    if not at or id == before then return end
    table.remove(ns.db.wishlist, at)
    table.insert(ns.db.wishlist, before and IndexOf(before) or #ns.db.wishlist + 1, id)
    ns.Fire("WISHLIST_CHANGED")
end

-- The items by group key: keyOf(id) -> key, or nil for items that belong elsewhere.
local function Collect(keyOf)
    local items = {}
    for _, id in ipairs(ns.db.wishlist) do
        local key = keyOf(id)
        if key ~= nil then
            items[key] = items[key] or {}
            table.insert(items[key], id)
        end
    end
    return items
end

local function SlotOf(id) return SLOT_OF[ns.Store.ItemFact(id, "eq") or ""] end

-- Gear: { {label, items = {ids}} } per slot from head to feet, then jewellery and weapons; only slots with items.
function WL.Gear()
    local items, out = Collect(SlotOf), {}
    for i, types in ipairs(SLOTS) do
        if items[i] then out[#out + 1] = { label = ns.Search.SlotLabel(types[1]), items = items[i] } end
    end
    return out
end

-- Everything that is not worn, by item class; same shape as WL.Gear().
function WL.Others()
    local labels = { [OTHER] = L["Other"] }
    for _, class in ipairs(ns.Search.Classes()) do
        labels[class[1]] = class[2]
    end
    local listed = {}
    for _, class in ipairs(CLASSES) do
        listed[class] = true
    end
    local items = Collect(function(id)
        if SlotOf(id) then return nil end
        local class = ns.Store.ItemFact(id, "cl")
        class = CLASS_ALIAS[class] or class
        return listed[class] and class or OTHER
    end)
    local out = {}
    local function Add(key)
        if items[key] then out[#out + 1] = { label = labels[key], items = items[key] } end
    end
    for _, class in ipairs(CLASSES) do
        Add(class)
    end
    Add(OTHER)
    return out
end

return WL
