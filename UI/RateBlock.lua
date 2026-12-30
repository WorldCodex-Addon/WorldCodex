local _, ns = ...

-- The statistics of one drop (a row from Lookup.Row): big rate bar with its scale, the rate in words, chance after
-- N attempts beside the stack sizes, the dry streak and where the numbers come from. It unfolds under a row of an
-- item's or source's table and stands in the side panel of the compare page (UI/Page.lua).
-- ns.RateBlock(parent, width) -> block; block:Fill(r) shows row r and returns the height it needs.
local L = ns.L
local W, C = ns.Widgets, ns.Charts

local GAP, COLUMN_GAP, LINE = 10, 20, 2
local BAR_H, CURVE_H, LAYERS_H = 20, 44, 9
local AXIS = 18 -- the charts' axis labels hang below them
local CURVE_BARS, MAX_STACKS = 24, 20

local function Set(fs, text) fs:SetText(W.Ink(text or "")) end

local function AttemptsWord(kind) return kind == "mob" and L["kills"] or L["attempts"] end

local function LayerColor(layer) return C.LAYER_COLOR[layer] or C.LAYER_COLOR.community end

-- Colour code of a data layer, as in the share bar.
local function LayerHex(layer)
    local c = LayerColor(layer)
    return string.format("|cff%02x%02x%02x", c[1], c[2], c[3])
end

-- The player's own rate for the bar, when others recorded the drop too.
local function OwnRate(r)
    local m = r.mine
    if m.n == 0 or r.layer == "mine" or m.n >= r.n then return nil end
    local lo, hi = ns.Stats.Range(m.d, m.n)
    return { lo = lo, p = m.d / m.n, hi = hi, diff = r.diff }
end

-- The range the chance lies in; one drop can have been luck, however rare the item is.
local function RangeText(r)
    local lo, hi = ns.Stats.Range(r.d, r.n)
    if r.d > 1 then return string.format(L["probably between %s and %s (95%% sure)"], ns.Pct(lo), ns.Pct(hi)) end
    if r.n <= 1 then return L["One try says nothing about the chance: it may have been a very lucky drop."] end
    return string.format(L["probably below %s (95%% sure); a single drop may have been luck"], ns.Pct(hi))
end

-- The estimated chance as a line of its own while hardly anything is recorded (Known.lua), else "".
local function EstimateLine(r)
    local p = ns.Known.Estimate(r)
    if not p then return "" end
    return string.format(
        "\n%s: %s. %s",
        L["Estimated drop chance"],
        ns.Known.ChanceText(p),
        L["An estimate, not the actual drop chance: players have not counted it."]
    )
end

-- The rate, what it is made of, and how sure it is.
local function RateText(r, item)
    if r.kind == "quest" then
        return string.format(
            "%s · %s %s (%d %s)",
            r.choice and L["Choice reward"] or L["Always rewarded"],
            L["Avg"],
            ns.Page.QtyText(r),
            r.n,
            L["turn-ins"]
        )
    end
    return string.format("%s · %s · ", ns.Pct(r.rate), ns.Page.CONF_LABEL[r.conf] or r.conf)
        .. string.format(L["%s, %d of them with %s"], ns.Report.CountWord(r.n, r.kind), r.d, item)
        .. "\n"
        .. RangeText(r)
        .. EstimateLine(r)
end

-- The layers the numbers come from: { { layer =, n =, d = }, ... }; with one side shown (Mine / Community) the
-- player against everyone else.
local function LayerParts(r)
    if r.parts then return r.parts end
    local parts, m, o = {}, r.mine, r.others
    if m.n > 0 then parts[#parts + 1] = { layer = "me", n = m.n, d = m.d } end
    if o.n > 0 then parts[#parts + 1] = { layer = "others", n = o.n, d = o.d } end
    return parts
end

local function LayerLines(r, parts, item)
    local m, o = r.mine, r.others
    local lines = {}
    for _, e in ipairs(ns.Report.PartsLines(parts, r.kind, item)) do
        lines[#lines + 1] = LayerHex(e.layer) .. e.label .. ":|r " .. e.text
    end
    if m.n == 0 and r.kind ~= "quest" and r.layer ~= "others" then
        table.insert(lines, 1, LayerHex("me") .. L["Your data"] .. ":|r " .. L["no own data yet"])
    end
    if m.n > 0 and o.n > 0 and r.kind ~= "quest" then
        if r.diff > 0 then
            lines[#lines + 1] = "|cff46dc5a" .. L["Your rate is clearly higher than everyone else's."] .. "|r"
        elseif r.diff < 0 then
            lines[#lines + 1] = "|cffeb5046" .. L["Your rate is clearly lower than everyone else's."] .. "|r"
        end
    end
    local luck = r.key ~= nil and ns.Luck.For(r.key, r.itemId)
    if luck then
        lines[#lines + 1] = string.format(L["Your luck: %d dropped, %.1f expected."], luck.d, luck.expected)
            .. " "
            .. ns.Luck.Text(luck)
    end
    if r.gated then lines[#lines + 1] = L["Quest item: only counted while its quest was active."] end
    return lines
end

local function StreakText(r)
    if not r.streak or r.streak <= 0 or r.rate <= 0 or r.kind == "quest" then return nil end
    return string.format(
        L["Dry streak: %d %s (chance of a streak this long: %s)"],
        r.streak,
        AttemptsWord(r.kind),
        ns.Pct(ns.Stats.PNoDrop(r.rate, r.streak))
    )
end

local Block = {}

-- Puts a part (text or chart) at (x, y down); returns its height.
function Block:Put(part, x, y)
    part:ClearAllPoints()
    part:SetPoint("TOPLEFT", self, "TOPLEFT", x, -y)
    part:Show()
    return part.GetStringHeight and part:GetStringHeight() or part:GetHeight()
end

function Block:PutText(fs, x, y, text)
    Set(fs, text)
    return self:Put(fs, x, y)
end

function Block:PutBar(r)
    if r.kind == "quest" then return 0 end
    local lo, hi = ns.Stats.Range(r.d, r.n)
    self.bar:Set(lo, r.rate, hi, r.conf, OwnRate(r))
    self.bar:Show()
    for _, fs in ipairs(self.scale) do
        fs:Show()
    end
    return BAR_H + AXIS
end

-- Chance after N attempts, at (x, y). Returns its height; 0 for quests and certain drops.
function Block:PutChance(r, x, y)
    local p, word = r.rate, AttemptsWord(r.kind)
    if r.kind == "quest" or p <= 0 or p >= 1 then return 0 end
    local k50, k90, k99 = ns.Stats.AttemptsFor(p, 0.5), ns.Stats.AttemptsFor(p, 0.9), ns.Stats.AttemptsFor(p, 0.99)
    local bars, marks, step = {}, {}, math.max(1, math.ceil(k99 / CURVE_BARS))
    for i = 1, CURVE_BARS do
        local k = i * step
        bars[i] = { v = ns.Stats.CumChance(p, k) }
        if (k >= k50 and k - step < k50) or (k >= k90 and k - step < k90) then marks[i] = true end
    end
    local h = self:PutText(self.curveLabel, x, y, string.format(L["Chance after N %s"], word)) + 4
    self.curve:Set(bars, { max = 1, left = "1", right = tostring(CURVE_BARS * step), marks = marks })
    h = h + self:Put(self.curve, x, y + h) + AXIS
    return h + self:PutText(self.curveText, x, y + h, string.format("50%%: %d · 90%%: %d · 99%%: %d", k50, k90, k99))
end

-- Stack sizes, the personal share overlaid. Returns its height; 0 when the item always comes alone.
function Block:PutStacks(r, x, y)
    local qty = ns.Report.Qty(r.key, r.itemId)
    if not (qty.max and qty.max > 1) then return 0 end
    local own, total = r.mine.h or {}, 0
    for _, count in pairs(own) do
        total = total + count
    end
    local bars, last = {}, math.min(MAX_STACKS, #qty.dist)
    for i = 1, last do
        local e = qty.dist[i]
        bars[i] = { v = e.share, v2 = total > 0 and (own[e.size] or 0) / total or nil }
    end
    local h = self:PutText(self.stackLabel, x, y, L["Stack sizes"] .. "  " .. ns.Report.QtyRange(qty)) + 4
    self.stack:Set(bars, { left = tostring(qty.dist[1].size), right = tostring(qty.dist[last].size) })
    return h + self:Put(self.stack, x, y + h) + AXIS
end

function Block:PutLayers(r, y, item)
    local parts = LayerParts(r)
    if #parts == 0 then return 0 end
    local segs = {}
    for i, part in ipairs(parts) do
        segs[i] = { v = part.n, color = LayerColor(part.layer) }
    end
    local h = self:PutText(self.layersLabel, 0, y, L["Where the numbers come from"]) + 4
    self.layers:Set(segs)
    h = h + self:Put(self.layers, 0, y + h) + 5
    return h + self:PutText(self.layersText, 0, y + h, table.concat(LayerLines(r, parts, item), "\n"))
end

function Block:Fill(r)
    for _, part in ipairs(self.parts) do
        part:Hide()
    end
    self.row = r
    local item = ns.ItemName(r.itemId)
    local y = self:PutBar(r)
    y = y + self:PutText(self.rate, 0, y, RateText(r, item)) + GAP
    -- side by side; one alone stands on the left
    local chance = self:PutChance(r, 0, y)
    local stacks = self:PutStacks(r, chance > 0 and self.half + COLUMN_GAP or 0, y)
    if chance > 0 or stacks > 0 then y = y + math.max(chance, stacks) + GAP end
    local streak = StreakText(r)
    if streak then y = y + self:PutText(self.streak, 0, y, streak) + GAP end
    y = y + self:PutLayers(r, y, item)
    self:SetHeight(y)
    return y
end

function ns.RateBlock(parent, width)
    local b = CreateFrame("Frame", nil, parent)
    for name, fn in pairs(Block) do
        b[name] = fn
    end
    b:SetSize(width, 10)
    b.row, b.parts, b.scale = false, {}, {}
    b.half = math.floor((width - COLUMN_GAP) / 2)
    local function Part(part)
        b.parts[#b.parts + 1] = part
        return part
    end
    local function Text(role, w)
        local fs = W.Text(b, role)
        fs:SetWidth(w)
        fs:SetJustifyV("TOP")
        fs:SetSpacing(LINE)
        return Part(fs)
    end
    b.bar = Part(C.RateBar(b, width, BAR_H))
    b.bar:SetPoint("TOPLEFT", 0, 0)
    -- scale under the rate bar: 0.1 %, 1 %, 10 %, 50 %, 100 % at their places on the rate bar scale
    local labels = ns.Stats.RATE_LABELS
    for i, p in ipairs(labels) do
        local fs = Part(W.Text(b, "muted"))
        fs:SetText(string.format("%g%%", p * 100))
        local anchor = i == 1 and "TOPLEFT" or i == #labels and "TOPRIGHT" or "TOP"
        fs:SetPoint(anchor, b, "TOPLEFT", math.floor(ns.Stats.RatePos(p) * width), -(BAR_H + 2))
        b.scale[i] = fs
    end
    b.rate = Text("body", width)
    b.curveLabel, b.curveText = Text("headingSmall", b.half), Text("body", b.half)
    b.curve = Part(C.Columns(b, b.half, CURVE_H))
    b.stackLabel = Text("headingSmall", b.half)
    b.stack = Part(C.Columns(b, b.half, CURVE_H))
    b.streak = Text("body", width)
    b.layersLabel, b.layersText = Text("headingSmall", width), Text("body", width)
    b.layers = Part(C.Stack(b, width, LAYERS_H))
    return b
end
