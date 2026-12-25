local _, ns = ...

-- Which weapons and armour the character can equip. C_PlayerInfo.CanUseItem does not say (confirmed: true for
-- mail on a druid, class requirements are ignored, false for every item not loaded), so this asks for the armour and weapon types the
-- character has learned, and reads the requirement lines of the item's tooltip.
local Ge = {}
ns.Gear = Ge

local WEAPON, ARMOR = 2, 4

-- "<class id>:<subclass id>" -> { name, proficiency spell, skill line }: known by either one.
local TYPES = {
    ["4:1"] = { "Cloth", 9078, 415 },
    ["4:2"] = { "Leather", 9077, 414 },
    ["4:3"] = { "Mail", 8737, 413 },
    ["4:4"] = { "Plate", 750, 293 },
    ["4:6"] = { "Shield", 9116, 433 },
    ["2:0"] = { "One-handed axes", 196, 44 },
    ["2:1"] = { "Two-handed axes", 197, 172 },
    ["2:2"] = { "Bows", 264, 45 },
    ["2:3"] = { "Guns", 266, 46 },
    ["2:4"] = { "One-handed maces", 198, 54 },
    ["2:5"] = { "Two-handed maces", 199, 160 },
    ["2:6"] = { "Polearms", 200, 229 },
    ["2:7"] = { "One-handed swords", 201, 43 },
    ["2:8"] = { "Two-handed swords", 202, 55 },
    ["2:10"] = { "Staves", 227, 136 },
    ["2:13"] = { "Fist weapons", 15590, 473 },
    ["2:15"] = { "Daggers", 1180, 173 },
    ["2:16"] = { "Thrown", 2567, 176 },
    ["2:18"] = { "Crossbows", 5011, 226 },
    ["2:19"] = { "Wands", 5009, 228 },
}
local CLOTH = "4:1"
-- relics belong to one class
local RELICS = { ["4:7"] = "PALADIN", ["4:8"] = "DRUID", ["4:9"] = "SHAMAN" }

-- What each class can learn at all, for when the client does not tell what was learned.
local ANY_WEAPON = "2:0 2:1 2:2 2:3 2:4 2:5 2:6 2:7 2:8 2:10 2:13 2:15 2:16 2:18"
local CLASS_TYPES = {
    WARRIOR = "4:1 4:2 4:3 4:4 4:6 " .. ANY_WEAPON,
    PALADIN = "4:1 4:2 4:3 4:4 4:6 2:0 2:1 2:4 2:5 2:6 2:7 2:8",
    HUNTER = "4:1 4:2 4:3 2:0 2:1 2:2 2:3 2:6 2:7 2:8 2:10 2:13 2:15 2:16 2:18",
    ROGUE = "4:1 4:2 2:2 2:3 2:4 2:7 2:13 2:15 2:16 2:18",
    PRIEST = "4:1 2:4 2:10 2:15 2:19",
    SHAMAN = "4:1 4:2 4:3 4:6 2:0 2:1 2:4 2:5 2:10 2:13 2:15",
    MAGE = "4:1 2:7 2:10 2:15 2:19",
    WARLOCK = "4:1 2:7 2:10 2:15 2:19",
    DRUID = "4:1 4:2 2:4 2:5 2:10 2:13 2:15",
}
-- armour some classes learn at a level
local LATE = { HUNTER = "4:3", SHAMAN = "4:3", WARRIOR = "4:4", PALADIN = "4:4" }
local LATE_LEVEL = 40

local function PlayerClass()
    if not UnitClass then return nil end
    local ok, _, file = pcall(UnitClass, "player")
    file = ok and ns.Plain(file)
    return type(file) == "string" and file or nil
end

local function KnowsSpell(spell)
    if ns.Call(IsPlayerSpell, spell) == true then return true end
    return ns.Call(C_SpellBook and C_SpellBook.IsSpellKnown, spell) == true
end

local function HasSkill(line)
    local info = ns.Call(C_SkillInfo and C_SkillInfo.GetSkillLineInfoByID, line)
    local rank = type(info) == "table" and ns.Plain(info.rank)
    return type(rank) == "number" and rank > 0
end

local function FromClass()
    local cls = PlayerClass()
    local list = cls and CLASS_TYPES[cls]
    if not list then return nil end
    local out = {}
    for key in list:gmatch("%S+") do
        out[key] = true
    end
    local level = ns.Call(UnitLevel, "player")
    if type(level) == "number" and level > 0 and level < LATE_LEVEL and LATE[cls] then out[LATE[cls]] = nil end
    return out
end

-- The learned types { [key] = true } and whether the client told them. Every class wears cloth: when the client
-- does not know that, it does not tell, and the class decides (nil for an unknown class).
function Ge.Learned()
    local out = {}
    for key, t in pairs(TYPES) do
        if KnowsSpell(t[2]) or HasSkill(t[3]) then out[key] = true end
    end
    if out[CLOTH] then return out, true end
    return FromClass(), false
end

-- Whether a weapon or armour type is among the learned ones (Ge.Learned). Types nobody has to learn (rings,
-- cloaks, off-hand items) are.
function Ge.CanWear(learned, classId, subclassId, equipLoc)
    if classId ~= WEAPON and classId ~= ARMOR then return false end
    local key = classId .. ":" .. tostring(subclassId)
    if RELICS[key] then return RELICS[key] == PlayerClass() end
    if not learned or not TYPES[key] or equipLoc == "INVTYPE_CLOAK" then return true end
    return learned[key] == true
end

-- ---------------------------------------------------------------- requirement lines

local REQUIREMENT = Enum and Enum.TooltipDataLineType and Enum.TooltipDataLineType.UsageRequirement or 43

-- The client writes what the character does not meet in red.
local function IsRed(color)
    color = ns.Plain(color)
    if type(color) ~= "table" then return false end
    local r, g, b = ns.Plain(color.r), ns.Plain(color.g), ns.Plain(color.b)
    return type(r) == "number" and type(g) == "number" and type(b) == "number" and r > 0.9 and g < 0.3 and b < 0.3
end

-- The same for a colour written into the text ("|cffff2020...").
local function IsRedText(text)
    local r, g, b = text:match("|c%x%x(%x%x)(%x%x)(%x%x)")
    return r ~= nil and IsRed({ r = tonumber(r, 16) / 255, g = tonumber(g, 16) / 255, b = tonumber(b, 16) / 255 })
end

local classesPattern
-- "Classes: Priest, Mage" (with or without colour codes) without the character's class.
local function NamesOtherClass(text)
    text = ns.Items.Clean(text)
    classesPattern = classesPattern or ns.Items.Pattern(ITEM_CLASSES_ALLOWED, "Classes: %s")
    local classes = text:match(classesPattern)
    local names = classes and ns.Trainers.ClassNames(PlayerClass())
    if not names or #names == 0 then return false end
    classes = classes:lower()
    for _, name in ipairs(names) do
        if classes:find(name, 1, true) then return false end
    end
    return true
end

local levelPattern
-- What the requirement lines recorded earlier (Items.lua reads them, Web.lua keeps them) say, for items the
-- client has not loaded: false = another class, true = nothing but the own class and a level, nil = cannot tell.
local function FromRecord(itemId)
    local db = ns.db
    local rec = db.web and db.web.i[itemId]
    local lines = rec and rec.ur
    if not lines then
        -- read, and it had none (unless they were dropped after an upload)
        local it = db.items[itemId]
        if it and it.dv == ns.Items.VERSION and not db.meta.webDropped then return true end
        return nil
    end
    levelPattern = levelPattern or ns.Items.Pattern(ITEM_MIN_LEVEL, "Requires Level %d")
    local classes = ns.Items.Pattern(ITEM_CLASSES_ALLOWED, "Classes: %s")
    local clear = true
    for _, text in ipairs(lines) do
        if NamesOtherClass(text) then return false end
        if not text:match(classes) and not text:match(levelPattern) then clear = nil end
    end
    return clear
end

-- False when the item's tooltip asks for another class, or shows a requirement (level, race, skill, reputation)
-- or the item's type in red. nil when the client gives no tooltip. Only for loaded items.
local function FromTooltip(itemId)
    local data = ns.Call(C_TooltipInfo and C_TooltipInfo.GetItemByID, itemId)
    local lines = type(data) == "table" and ns.Plain(data.lines)
    if type(lines) ~= "table" then return nil end
    for _, line in ipairs(lines) do
        line = ns.Plain(line)
        if type(line) == "table" then
            local left, right = ns.Plain(line.leftText), ns.Plain(line.rightText)
            if type(left) == "string" then
                if NamesOtherClass(left) then return false end
                local red = IsRed(line.leftColor) or IsRedText(left)
                if red and ns.Plain(line.type) == REQUIREMENT then return false end
            end
            if type(right) == "string" and right ~= "" and (IsRed(line.rightColor) or IsRedText(right)) then
                return false
            end
        end
    end
    return true
end

-- Whether the client has the item's data. Never asks the server for it.
function Ge.Loaded(itemId)
    local cached = C_Item and C_Item.IsItemDataCachedByID
    if cached then return ns.Call(cached, itemId) == true end
    return ns.ItemInfo(itemId) ~= nil
end

-- Answers read from tooltips, kept because the client may forget an item again.
local answers = {}
local function Forget() answers = {} end
for _, event in ipairs({ "PLAYER_LEVEL_UP", "SKILL_LINES_CHANGED", "FACTION_STANDING_CHANGED", "UPDATE_FACTION" }) do
    ns.RegisterEvent(event, Forget)
end

-- Whether the character meets the item's requirements: true, false, or nil when only the loaded item can tell.
function Ge.MeetsRequirements(itemId)
    if answers[itemId] ~= nil then return answers[itemId] end
    local recorded = FromRecord(itemId)
    if recorded == false or not Ge.Loaded(itemId) then return recorded end
    answers[itemId] = FromTooltip(itemId)
    if answers[itemId] == nil then return recorded end
    return answers[itemId]
end

-- What the client says about every type (/wcx diag gear).
function Ge.Diagnose()
    local learned, told = Ge.Learned()
    local out = {
        string.format("gear: class %s, %s", tostring(PlayerClass()), told and "read from the client" or "class table"),
    }
    local keys = {}
    for key in pairs(TYPES) do
        keys[#keys + 1] = key
    end
    table.sort(keys, function(a, b) return TYPES[a][1] < TYPES[b][1] end)
    for _, key in ipairs(keys) do
        local t = TYPES[key]
        out[#out + 1] = string.format(
            "  %s: %s (spell %s, skill %s)",
            t[1],
            learned and learned[key] and "yes" or "no",
            tostring(KnowsSpell(t[2])),
            tostring(HasSkill(t[3]))
        )
    end
    return out
end

return Ge
