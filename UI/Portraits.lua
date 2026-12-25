local _, ns = ...

-- Still portraits of NPCs for lists and page headings: the client's unit-portrait picture of the
-- creature's 3D model (SetPortraitTextureFromCreatureDisplayID). That needs the creature's display id,
-- which no API gives for an npc id, so a hidden model is set to the creature (PlayerModel:SetCreature,
-- one at a time) and asked for its display id; creatures under the mouse or targeted are read at once
-- (SetUnit). The ids are kept in db.displays[npcId] (personal cache, never shared). New ids fire
-- "PORTRAITS" (batched), which redraws what is on screen.
local Pt = {}
ns.Portraits = Pt

local LOAD_WAIT = 0.5 -- seconds a model gets to load before the next creature has its turn
-- Seconds until a creature that did not load is tried again: the first try only makes the client ask
-- the server for it, and a loaded answer does not reach a model set before.
local RETRY_DELAYS = { 1.5, 3, 6, 15, 30 }
local GIVE_UP = 300 -- after the last try: seconds until a list showing the creature may ask again

local queue = {}
local pending = {} -- [npc] = true from the first request until it is found or given up
local tries, gaveUp = {}, {}
local models = {}
local busy = false -- the lookup in the hidden model (a table per try)
local scheduled = false
local firePending = false

local function Db() return ns.db and ns.db.displays end

local function Save(npc, display)
    display = ns.Plain(display, "display id")
    local db = Db()
    if not db or type(display) ~= "number" or display <= 0 or db[npc] == display then return false end
    db[npc] = display
    if not firePending then
        firePending = true
        ns.After(0.3, function()
            firePending = false
            ns.Fire("PORTRAITS")
        end)
    end
    return true
end

-- An invisible model frame (off screen), made once per purpose; nil when the client has none.
local function Model(kind)
    if models[kind] ~= nil then return models[kind] or nil end
    local ok, m = pcall(CreateFrame, "PlayerModel", nil, UIParent)
    if not ok or not m or not m.GetDisplayInfo then
        models[kind] = false
        return nil
    end
    m:SetSize(8, 8)
    m:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", -100, -100)
    m.onLoaded = false
    m.lastDisplay = false -- display id read last (a model not loaded yet still reports it)
    if m.HasScript and m:HasScript("OnModelLoaded") then
        m:SetScript("OnModelLoaded", function(self)
            if self.onLoaded then self.onLoaded() end
        end)
    end
    m:Show()
    models[kind] = m
    return m
end

local function HasModel(m)
    if not m.GetModelFileID then return false end
    local ok, file = pcall(m.GetModelFileID, m)
    file = ok and ns.Plain(file)
    return type(file) == "number" and file > 0
end

local function DisplayOf(m)
    local ok, display = pcall(m.GetDisplayInfo, m)
    display = ok and ns.Plain(display) or nil
    return type(display) == "number" and display > 0 and display or nil
end

local Next
local function Schedule(delay)
    if scheduled then return end
    scheduled = true
    ns.After(delay, function()
        scheduled = false
        Next()
    end)
end

local function Enqueue(npc)
    ns.CreatureName(npc) -- makes the client ask the server for the creature before its turn comes
    queue[#queue + 1] = npc
    Schedule(0)
end

local function Retry(npc)
    local delay = RETRY_DELAYS[tries[npc]]
    if delay then
        return ns.After(delay, function() Enqueue(npc) end)
    end
    pending[npc], tries[npc], gaveUp[npc] = nil, nil, GetTime()
end

-- Loads the next queued creature into the hidden model and reads its display id (when the model has
-- loaded, or after LOAD_WAIT seconds). Waits outside instances: there the creature data is hidden.
function Next()
    if busy or #queue == 0 then return end
    if IsInInstance and ns.Call(IsInInstance) then return Schedule(10) end
    local npc = table.remove(queue, 1)
    local db = Db()
    local m = Model("creature")
    if not db or db[npc] or not (m and m.SetCreature) then
        pending[npc] = nil
        return Schedule(0)
    end
    local request = {}
    busy = request
    tries[npc] = (tries[npc] or 0) + 1
    if m.ClearModel then pcall(m.ClearModel, m) end
    local cleared = not HasModel(m) -- then any model file seen later is this creature's
    local before = DisplayOf(m)
    local function Finish()
        if busy ~= request then return end
        busy = false
        m.onLoaded = false
        local display = DisplayOf(m)
        -- A model that has not loaded the new creature yet still answers with the previous one (that
        -- put one mob's portrait on its neighbours in the lists). The same display id again is only
        -- believed when this creature's model has loaded: many mobs do share one.
        local stale = display == before or display == m.lastDisplay
        local found = display and (not stale or (cleared and HasModel(m)))
        m.lastDisplay = display or m.lastDisplay
        if found then
            pending[npc], tries[npc] = nil, nil
            Save(npc, display)
        else
            Retry(npc)
        end
        Schedule(0.05)
    end
    -- Set before SetCreature: a cached model can report its load during the call.
    m.onLoaded = Finish
    pcall(m.SetCreature, m, npc)
    ns.After(LOAD_WAIT, Finish)
end

-- Display id of an npc, or nil (then it is looked up in the background and "PORTRAITS" fires).
function Pt.DisplayId(npc)
    if type(npc) ~= "number" then return nil end
    local db = Db()
    if not db then return nil end
    if db[npc] then return db[npc] end
    if pending[npc] or (gaveUp[npc] and GetTime() - gaveUp[npc] < GIVE_UP) then return nil end
    pending[npc] = true
    Enqueue(npc)
    return nil
end

local MODEL_RETRY, MODEL_TRIES = 1.5, 8

-- Shows a creature in the model frame `m`. A model of a creature the client has not loaded yet keeps
-- drawing the creature before, so it is cleared and invisible until the new one has loaded; the client
-- asks the server for the creature meanwhile, so it is set again every MODEL_RETRY seconds.
-- onState(state) is called with "loading", then "loaded" or (after MODEL_TRIES) "unknown". Calling it
-- again for the same creature keeps a model that is loading or loaded.
function Pt.ShowCreature(m, npc, onState)
    m.onState = onState
    if m.npc == npc and (m.state == "loading" or (m.state == "loaded" and HasModel(m))) then return onState(m.state) end
    local request = {}
    m.npc, m.request, m.state = npc, request, "clearing"
    local function State(state)
        m.state = state
        m:SetAlpha(state == "loaded" and 1 or 0)
        m.onState(state)
    end
    local events = m.HasScript and m:HasScript("OnModelLoaded")
    if events then
        m:SetScript("OnModelLoaded", function()
            if m.request == request and m.state == "loading" then State("loaded") end
        end)
    end
    if m.ClearModel then pcall(m.ClearModel, m) end
    local cleared = not HasModel(m) -- then any model file seen later is the new creature's
    State("loading")
    local function Try(n)
        if m.request ~= request or m.state ~= "loading" then return end
        if n > 1 and cleared and HasModel(m) then return State("loaded") end
        if n > MODEL_TRIES then return State("unknown") end
        local db = Db()
        local display = n > 1 and db and db[npc]
        if display and m.SetDisplayInfo then
            pcall(m.SetDisplayInfo, m, display)
        else
            pcall(m.SetCreature, m, npc)
        end
        ns.After(MODEL_RETRY, function() Try(n + 1) end)
    end
    Try(1)
end

-- A creature under the mouse or targeted: its display id straight from the unit.
function Pt.FromUnit(unit)
    local db = Db()
    if not db or ns.UnitHidden(unit) then return end
    local guid = ns.Call(UnitGUID, unit)
    if ns.GuidType(guid) ~= "Creature" then return end
    local npc = ns.GuidId(guid)
    if not npc or db[npc] then return end
    local m = Model("unit")
    if not (m and m.SetUnit) then return end
    if m.ClearModel then pcall(m.ClearModel, m) end
    if not pcall(m.SetUnit, m, unit) then return end
    -- Read at once unless the model still reports the unit before (then wait for the load).
    local display = DisplayOf(m)
    if display and display ~= m.lastDisplay then
        m.lastDisplay = display
        Save(npc, display)
        return
    end
    m.onLoaded = function()
        m.onLoaded = false
        local d = DisplayOf(m)
        if d then
            m.lastDisplay = d
            Save(npc, d)
        end
    end
end

ns.On("DB_READY", function()
    -- Display ids read without the stale-model check put wrong portraits on many NPCs: read again.
    local meta = ns.db and ns.db.meta
    if meta and not meta.displaysChecked then
        ns.db.displays = {}
        meta.displaysChecked = true
    end
    ns.RegisterEvent("PLAYER_TARGET_CHANGED", function() Pt.FromUnit("target") end)
    ns.RegisterEvent("UPDATE_MOUSEOVER_UNIT", function() Pt.FromUnit("mouseover") end)
end)

return Pt
