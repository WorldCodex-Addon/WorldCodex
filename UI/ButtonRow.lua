-- A row of action buttons that wraps, or keeps what has no room in a "..." menu.
-- W.ButtonRow(parent, step) -> row; row:Set(list, area) shows the actions, row:Hide() hides them.
--   list   { { label, width = smallest width, fn, on = marked, gap = to the button before } or
--            { widget = a control made elsewhere (its flowWidth or width), gap } }
--   area   { x, y (down from the parent's top), right, single = one row, the rest goes into the menu }
-- row:Set returns the number of rows. row.buttons, row.rest (the menu's entries) and row.more are read by tests.
local _, ns = ...
local W = ns.Widgets

local GAP, MORE_W, HEIGHT = 4, 30, 22

local Row = {}

local function Width(b, act)
    if act.widget then return type(b.flowWidth) == "number" and b.flowWidth or b:GetWidth() or 100 end
    -- translations are often longer than the English label
    local fs = b:GetFontString()
    return math.max(act.width or 100, math.ceil(fs and fs:GetStringWidth() or 0) + 24)
end

function Row:Hide()
    for _, b in ipairs(self.buttons) do
        b:Hide()
    end
    for w in pairs(self.widgets) do
        w:Hide()
    end
    if self.more then self.more:Hide() end
end

function Row:Button(i, act)
    local b = self.buttons[i]
    if not b then
        b = W.Button(self.parent, "", 100)
        b:SetHeight(HEIGHT)
        self.buttons[i] = b
    end
    b:SetText(act.label)
    b:SetScript("OnClick", act.fn)
    if act.on then
        b:LockHighlight()
    else
        b:UnlockHighlight()
    end
    b:SetWidth(Width(b, act))
    return b
end

-- The controls of the list with their widths, and the width of all of them in one row.
function Row:Controls(list)
    local out, total, used = {}, -GAP, 0
    for _, act in ipairs(list) do
        local b = act.widget
        if b then
            self.widgets[b] = true
        else
            used = used + 1
            b = self:Button(used, act)
        end
        local w = Width(b, act)
        out[#out + 1] = { b = b, w = w, act = act }
        total = total + w + (act.gap or GAP)
    end
    return out, total
end

function Row:Put(b, x, y)
    b:SetParent(self.parent)
    b:ClearAllPoints()
    b:SetPoint("TOPLEFT", self.parent, "TOPLEFT", x, -y)
    b:Show()
end

function Row:ShowMore(x, y)
    if not self.more then
        self.more = W.Button(self.parent, "...", MORE_W, function(b) W.Menu(b, self.rest) end)
        self.more:SetHeight(HEIGHT)
    end
    self:Put(self.more, x, y)
end

function Row:Set(list, area)
    self:Hide()
    self.rest = {}
    local controls, total = self:Controls(list)
    local limit = area.right
    if area.single and area.x + total > limit then limit = limit - MORE_W - GAP end
    local rows, x = 0, area.x
    for _, c in ipairs(controls) do
        local gap = rows == 0 and 0 or c.act.gap or GAP
        local fits = rows == 0 or x + gap + c.w <= limit
        if area.single and not fits and not c.act.widget then
            self.rest[#self.rest + 1] = { label = c.act.label, fn = c.act.fn }
        else
            if rows == 0 or not fits then
                rows, x, gap = rows + 1, area.x, 0
            end
            self:Put(c.b, x + gap, area.y + (rows - 1) * self.step)
            x = x + gap + c.w
        end
    end
    if #self.rest > 0 then self:ShowMore(x + GAP, area.y) end
    return rows
end

function W.ButtonRow(parent, step)
    local row = { parent = parent, step = step, buttons = {}, widgets = {}, rest = {} }
    return setmetatable(row, { __index = Row })
end
