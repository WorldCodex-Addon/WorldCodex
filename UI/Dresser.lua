local _, ns = ...

-- The player's character as a model wearing given items (the client's DressUpModel, as in its dressing room), on a dark
-- background, with the client's round buttons to zoom and turn it. Only what is given is worn: slots without an item
-- stay bare. The native form is asked for, so a shapeshifted druid is shown as the character.
local W = ns.Widgets
local D = {}
ns.Dresser = D

local LOAD_WAIT = 1 -- seconds after which the model is dressed even when the client reported no load
-- A model dressed right after its load came out bare in game (only a later change of an item showed), so it is dressed
-- SETTLE times after a load, RETRY seconds apart, and up to TRIES times while the client is still loading something.
local RETRY, SETTLE, TRIES = 0.5, 4, 20
local PENDING = Enum and Enum.ItemTryOnReason and Enum.ItemTryOnReason.DataPending or 3
local TURN, ZOOM = 0.4, 0.15 -- per click on a button or step of the wheel
local NEAR, FAR = 0.4, 1.3 -- camera distance (1 = the whole character)
local BUTTON, GAP, EDGE = 24, 4, 4

local last = false -- the dresser made last, for D.Diagnose

local function Camera(fr)
    local m = fr.model
    if m.SetCamDistanceScale then m:SetCamDistanceScale(fr.distance) end
    if m.SetFacing then m:SetFacing(m.facing) end
end

local function Dress(fr)
    local m, run = fr.model, {}
    fr.run, fr.loading, fr.results = run, false, {}
    fr.tries = fr.tries + 1
    m:Undress()
    local pending = false
    for i, piece in ipairs(fr.outfit) do
        local ok, result = pcall(m.TryOn, m, "item:" .. piece.id, piece.hand)
        fr.results[i] = result
        pending = pending or (ok and result == PENDING)
    end
    Camera(fr)
    fr.geoReady = ns.Call(m.IsGeoReady, m)
    local unfinished = pending or fr.geoReady == false
    if fr.tries >= (unfinished and TRIES or SETTLE) then return end
    ns.After(RETRY, function()
        if fr.run == run then Dress(fr) end
    end)
end

local function Load(fr)
    local m, run = fr.model, {}
    -- set before SetUnit: a cached model can report its load during the call
    fr.run, fr.loading, fr.tries = run, true, 0
    if m.SetAutoDress then m:SetAutoDress(false) end
    fr.unitSet = pcall(m.SetUnit, m, "player", false, true)
    ns.After(LOAD_WAIT, function()
        if fr.run == run then Dress(fr) end
    end)
end

local function Key(outfit)
    local ids = {}
    for i, piece in ipairs(outfit) do
        ids[i] = piece.id .. (piece.hand or "")
    end
    return table.concat(ids, ",")
end

local function Zoom(fr, by)
    fr.distance = math.max(NEAR, math.min(FAR, fr.distance - by))
    Camera(fr)
end

local function Turn(fr, by)
    fr.model.facing = fr.model.facing + by
    Camera(fr)
end

-- The client's icon, the global string that names the button, and what a click does.
local CONTROLS = {
    { "common-icon-zoomin", "ZOOM_IN", function(fr) Zoom(fr, ZOOM) end },
    { "common-icon-zoomout", "ZOOM_OUT", function(fr) Zoom(fr, -ZOOM) end },
    { "common-icon-rotateleft", "ROTATE_LEFT", function(fr) Turn(fr, -TURN) end },
    { "common-icon-rotateright", "ROTATE_RIGHT", function(fr) Turn(fr, TURN) end },
    {
        "common-icon-undo",
        "RESET_POSITION",
        function(fr)
            fr.distance, fr.model.facing = 1, 0
            Camera(fr)
        end,
    },
}
local BUTTON_ART = "common-button-square-gray-up"

-- The buttons above the model; those the client has no icon for are left out (dragging and the wheel do the same).
local function AddControls(fr)
    local shown = {}
    for _, control in ipairs(CONTROLS) do
        if W.HasAtlas(control[1]) then shown[#shown + 1] = control end
    end
    local width = #shown * (BUTTON + GAP) - GAP
    for i, control in ipairs(shown) do
        local b = CreateFrame("Button", nil, fr.model)
        b:SetSize(BUTTON, BUTTON)
        b:SetPoint("TOPLEFT", fr.model, "TOP", (i - 1) * (BUTTON + GAP) - width / 2, -EDGE)
        if W.HasAtlas(BUTTON_ART) then
            local back = b:CreateTexture(nil, "BACKGROUND")
            back:SetAllPoints(b)
            back:SetAtlas(BUTTON_ART, false)
        end
        local icon = b:CreateTexture(nil, "ARTWORK")
        icon:SetSize(BUTTON * 0.6, BUTTON * 0.6)
        icon:SetPoint("CENTER")
        icon:SetAtlas(control[1], false)
        b:SetScript("OnClick", function() control[3](fr) end)
        b:SetScript("OnEnter", function(self)
            local text = _G[control[2]]
            if not (GameTooltip and type(text) == "string") then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(text, 1, 1, 1)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
    end
end

-- The dressing room's picture of the player's class, darkened; plain dark without it.
local function Background(fr)
    local tex = fr:CreateTexture(nil, "BACKGROUND", nil, 1)
    tex:SetPoint("TOPLEFT", EDGE, -EDGE)
    tex:SetPoint("BOTTOMRIGHT", -EDGE, EDGE)
    local ok, _, class = pcall(UnitClass, "player")
    local atlas = ok and type(class) == "string" and "dressingroom-background-" .. class:lower()
    if atlas and W.HasAtlas(atlas) then
        tex:SetAtlas(atlas, false)
        tex:SetVertexColor(0.45, 0.45, 0.45)
    else
        W.Color(tex, 0.05, 0.045, 0.04, 1)
    end
end

-- A frame with the model; place and size it, then fr:Wear(outfit), outfit = { {id = itemId, hand = slot name | nil} }.
-- nil when the client cannot dress a model.
function D.New(parent)
    local made, model = pcall(CreateFrame, "DressUpModel", nil, parent)
    if not made or not (model and model.TryOn and model.Undress and model.SetUnit) then return nil end
    local ok, fr = pcall(CreateFrame, "Frame", nil, parent, "InsetFrameTemplate")
    if not ok then fr = CreateFrame("Frame", nil, parent) end
    Background(fr)
    fr.model, fr.distance = model, 1
    fr.outfit, fr.key, fr.results = false, false, {}
    fr.run, fr.loading, fr.unitSet = false, false, false
    fr.tries, fr.loads, fr.geoReady = 0, 0, false
    model:SetParent(fr)
    model:SetFrameLevel(fr:GetFrameLevel() + 2)
    model:SetPoint("TOPLEFT", EDGE, -EDGE)
    model:SetPoint("BOTTOMRIGHT", -EDGE, EDGE)
    W.DragToTurn(model)
    model:EnableMouseWheel(true)
    model:SetScript("OnMouseWheel", function(_, delta) Zoom(fr, delta * ZOOM) end)
    -- only the load asked for: putting items on can report a load as well
    model:SetScript("OnModelLoaded", function()
        fr.loads = fr.loads + 1
        if fr.loading then Dress(fr) end
    end)
    AddControls(fr)

    function fr:Wear(outfit)
        local key = Key(outfit)
        if key == self.key and self.run then return end
        self.outfit, self.key = outfit, key
        if not self.run then
            Load(self)
        elseif not self.loading then
            self.tries = math.min(self.tries, SETTLE - 1)
            Dress(self)
        end
    end
    -- A hidden model is dropped by the client, and one set while hidden is not relied on: loaded anew when shown.
    fr:SetScript("OnHide", function(self)
        self.run, self.loading = false, false
    end)
    fr:SetScript("OnShow", function(self)
        if self.outfit then Load(self) end
    end)
    last = fr
    return fr
end

-- Lines for /wcx diag dresser: what the client answered (results: 0 worn, 1 wrong race, 2 cannot be shown, 3 loading).
function D.Diagnose()
    if not last then return { "no dresser: open the wishlist first, or the client has no DressUpModel" } end
    local out = {
        string.format("SetUnit %s, waiting for the model %s", tostring(last.unitSet), tostring(last.loading)),
        string.format("dressed %d times, loads reported %d, ready %s", last.tries, last.loads, tostring(last.geoReady)),
        string.format("model file %s", tostring(last.model.GetModelFileID and last.model:GetModelFileID())),
    }
    for i, piece in ipairs(last.outfit or {}) do
        out[#out + 1] = string.format("item:%d %s -> %s", piece.id, piece.hand or "", tostring(last.results[i]))
    end
    return out
end

return D
