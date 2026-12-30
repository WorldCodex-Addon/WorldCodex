local _, ns = ...

-- Small charts drawn with plain textures and Line widgets: rate bars with confidence bands, column
-- charts, line charts, stacked shares and a sortable virtual table. They live on the
-- book pages of the WorldCodex window, so they use the page fonts and colours of UI/Widgets.lua
-- (W.Font, W.PAPER: set for the page style the client can show).
local C = {}
ns.Charts = C

local W = ns.Widgets

local function Tex(parent, layer)
    local t = parent:CreateTexture(nil, layer or "ARTWORK")
    return t
end

local function RGB(c) return c[1] / 255, c[2] / 255, c[3] / 255 end
local function Paint(tex, c) W.Color(tex, c[1], c[2], c[3], c[4]) end

-- Colours for the "you vs everyone else" marker: above, below, no significant difference.
C.DIFF_COLOR = { [1] = { 70, 220, 90 }, [-1] = { 235, 80, 70 }, [0] = { 120, 170, 255 } }
C.LAYER_COLOR = { me = { 80, 150, 255 }, guild = { 80, 200, 110 }, community = { 230, 190, 70 } }
-- Default column colour (brown ink on paper), so the personal overlay (blue) stands out.
local function Ink() return W.PAPER.ink end

-- ---------------------------------------------------------------- rate bar

-- Horizontal rate bar on the rate bar scale (Stats.RatePos: left half rare drops below 10 %, right
-- half common ones) with grid lines at 1 %, 10 % (stronger) and 50 %, the 95 % interval as a band and
-- the rate as a marker. bar:Set(lo, p, hi, conf, mine) where the optional `mine` = { lo, p, hi, diff }
-- draws the player's own rate in a second, thinner row.
function C.RateBar(parent, width, height)
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(width, height)
    f.w, f.h = width, height
    f.track = Tex(f, "BACKGROUND")
    f.track:SetAllPoints()
    Paint(f.track, W.PAPER.track)
    f.ticks = {}
    for i, p in ipairs(ns.Stats.RATE_GRID) do
        local t = Tex(f, "BORDER")
        t:SetSize(1, height)
        t:SetPoint("LEFT", f, "LEFT", math.floor(ns.Stats.RatePos(p) * width), 0)
        local c = W.PAPER.tick
        W.Color(t, c[1], c[2], c[3], i == 2 and math.min(1, c[4] * 1.6) or c[4] * 0.7)
        f.ticks[i] = t
    end
    local function Pair()
        local band, mark = Tex(f, "ARTWORK"), Tex(f, "OVERLAY")
        return { band = band, mark = mark }
    end
    f.main, f.mine = Pair(), Pair()

    local function Place(pair, lo, p, hi, top, h, color, bandAlpha)
        local pos = ns.Stats.RatePos
        local w = f.w
        local x = math.min(w - 2, math.max(0, math.floor(pos(p) * w + 0.5)))
        local a = math.min(x, math.max(0, math.floor(pos(lo) * w + 0.5)))
        local b = math.min(w, math.max(x + 2, math.floor(pos(hi) * w + 0.5)))
        local r, g, bb = RGB(color)
        pair.band:ClearAllPoints()
        pair.band:SetPoint("TOPLEFT", f, "TOPLEFT", a, -top)
        pair.band:SetSize(math.max(1, b - a), h)
        W.Color(pair.band, r, g, bb, bandAlpha)
        pair.mark:ClearAllPoints()
        pair.mark:SetPoint("TOPLEFT", f, "TOPLEFT", x, -top)
        pair.mark:SetSize(2, h)
        W.Color(pair.mark, r, g, bb, 1)
        pair.band:Show()
        pair.mark:Show()
    end

    function f:Set(lo, p, hi, conf, mine)
        if not p or p <= 0 then
            self.main.band:Hide()
            self.main.mark:Hide()
            self.mine.band:Hide()
            self.mine.mark:Hide()
            return
        end
        local color = ns.Report.CONF_COLOR[conf or "high"] or ns.Report.CONF_COLOR.high
        local h = self.h
        if mine and mine.p then
            local top = math.max(2, math.floor(h * 0.6))
            Place(self.main, lo, p, hi, 0, top, color, 0.4)
            Place(self.mine, mine.lo, mine.p, mine.hi, top + 1, h - top - 1, C.DIFF_COLOR[mine.diff or 0], 0.35)
        else
            Place(self.main, lo, p, hi, 0, h, color, 0.4)
            self.mine.band:Hide()
            self.mine.mark:Hide()
        end
    end
    return f
end

-- ---------------------------------------------------------------- columns

-- Bottom-aligned columns. chart:Set(values, opts): values = { {v=, v2=, lo=, hi=} }, v in 0..max;
-- v2 is an overlay (e.g. personal share) drawn as a narrow bar; lo/hi a whisker.
-- opts = { max =, color = {r,g,b}, color2 =, left = "text", right = "text", marks = { [i] = true } }
function C.Columns(parent, width, height)
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(width, height)
    f.w, f.h = width, height
    f.bg = Tex(f, "BACKGROUND")
    f.bg:SetAllPoints()
    Paint(f.bg, W.PAPER.well)
    f.pool = {}
    f.leftText = W.Text(f, "muted")
    f.leftText:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 0, -2)
    f.rightText = W.Text(f, "muted")
    f.rightText:SetPoint("TOPRIGHT", f, "BOTTOMRIGHT", 0, -2)

    local function Bar(i)
        local b = f.pool[i]
        if not b then
            b = { main = Tex(f, "ARTWORK"), over = Tex(f, "OVERLAY"), whisker = Tex(f, "BORDER") }
            f.pool[i] = b
        end
        return b
    end

    function f:Set(values, opts)
        opts = opts or {}
        local n = #values
        local maxv = opts.max or 0
        if not opts.max then
            for _, e in ipairs(values) do
                maxv = math.max(maxv, e.v or 0, e.v2 or 0, e.hi or 0)
            end
        end
        local slot = n > 0 and self.w / n or self.w
        local bw = math.max(1, math.floor(slot * 0.8))
        local c1, c2 = opts.color or Ink(), opts.color2 or C.LAYER_COLOR.me
        local function H(v) return maxv > 0 and math.max(0, math.floor((v or 0) / maxv * (self.h - 2) + 0.5)) or 0 end
        for i, e in ipairs(values) do
            local b = Bar(i)
            local x = math.floor((i - 1) * slot)
            local h = H(e.v)
            local r, g, bb = RGB(e.color or c1)
            b.main:ClearAllPoints()
            b.main:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x, 0)
            b.main:SetSize(bw, math.max(1, h))
            W.Color(b.main, r, g, bb, (opts.marks and opts.marks[i]) and 1 or 0.7)
            b.main:Show()
            if e.v2 then
                local r2, g2, b2 = RGB(c2)
                b.over:ClearAllPoints()
                b.over:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x + math.floor(bw / 3), 0)
                b.over:SetSize(math.max(1, math.floor(bw / 3)), math.max(1, H(e.v2)))
                W.Color(b.over, r2, g2, b2, 0.95)
                b.over:Show()
            else
                b.over:Hide()
            end
            if e.lo and e.hi then
                b.whisker:ClearAllPoints()
                b.whisker:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x + math.floor(bw / 2), H(e.lo))
                b.whisker:SetSize(1, math.max(1, H(e.hi) - H(e.lo)))
                W.Color(b.whisker, 0.25, 0.16, 0.06, 0.8)
                b.whisker:Show()
            else
                b.whisker:Hide()
            end
        end
        for i = n + 1, #self.pool do
            local b = self.pool[i]
            b.main:Hide()
            b.over:Hide()
            b.whisker:Hide()
        end
        self.leftText:SetText(opts.left or "")
        self.rightText:SetText(opts.right or "")
        self.count = n
    end
    return f
end

-- ---------------------------------------------------------------- lines

local DASH, GAP = 5, 4

-- Pieces of a dashed line from (x1, y1) to (x2, y2): { {ax, ay, bx, by}, ... }, DASH pixels drawn and GAP
-- left out, along the line whatever its angle. `phase` = how far into the pattern the line starts (so a
-- curve made of short pieces keeps one even pattern); returns the pieces and the phase at the end.
function C.Dashes(x1, y1, x2, y2, phase)
    phase = phase or 0
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    local out = {}
    if len <= 0 then return out, phase end
    local s = -phase
    while s < len do
        local a, e = math.max(0, s), math.min(len, s + DASH)
        if e > a then out[#out + 1] = { x1 + dx * a / len, y1 + dy * a / len, x1 + dx * e / len, y1 + dy * e / len } end
        s = s + DASH + GAP
    end
    return out, (phase + len) % (DASH + GAP)
end

-- A round step for about `count` grid lines over `span`: 1, 2 or 5 times a power of ten.
function C.NiceStep(span, count)
    local raw = span / (count or 4)
    if raw <= 0 then return 1 end
    local e = 10 ^ math.floor(math.log10(raw))
    local m = raw / e
    for _, n in ipairs({ { 1.5, 1 }, { 3, 2 }, { 7, 5 } }) do
        if m < n[1] then return n[2] * e end
    end
    return 10 * e
end

-- Slopes of a monotone cubic through the points (Fritsch-Carlson): the curve never overshoots, so it
-- shows no price above the day's highest or below its lowest.
local function Slopes(xs, ys)
    local n, d, m = #xs, {}, {}
    for i = 1, n - 1 do
        d[i] = (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i])
    end
    m[1], m[n] = d[1], d[n - 1]
    for i = 2, n - 1 do
        m[i] = d[i - 1] * d[i] > 0 and (d[i - 1] + d[i]) / 2 or 0
    end
    for i = 1, n - 1 do
        if d[i] == 0 then
            m[i], m[i + 1] = 0, 0
        else
            local a, b = m[i] / d[i], m[i + 1] / d[i]
            local s = a * a + b * b
            if s > 9 then
                local t = 3 / math.sqrt(s)
                m[i], m[i + 1] = t * a * d[i], t * b * d[i]
            end
        end
    end
    return m
end

-- The smooth curve through the pixel points xs/ys as pieces { {x1, y1, x2, y2, i} } of about 5 px; i = the
-- interval (from point i to i + 1) a piece belongs to. Two points give one straight piece.
function C.Curve(xs, ys)
    local out, n = {}, #xs
    if n < 2 then return out end
    local m = n > 2 and Slopes(xs, ys)
    for i = 1, n - 1 do
        local x0, y0, x1, y1 = xs[i], ys[i], xs[i + 1], ys[i + 1]
        local h = x1 - x0
        local k = m and math.max(1, math.ceil(h / 5)) or 1
        local px, py = x0, y0
        for j = 1, k do
            local t = j / k
            local x, y = x0 + t * h, y1
            if j < k and m then
                local t2, t3 = t * t, t * t * t
                y = (2 * t3 - 3 * t2 + 1) * y0
                    + (t3 - 2 * t2 + t) * h * m[i]
                    + (3 * t2 - 2 * t3) * y1
                    + (t3 - t2) * h * m[i + 1]
            end
            out[#out + 1] = { px, py, x, y, i }
            px, py = x, y
        end
    end
    return out
end

-- Days between two date labels: the smallest of 1, 2, 7, 14, 28 that leaves at most 8 labels.
local function LabelEvery(span)
    for _, n in ipairs({ 1, 2, 7, 14, 28 }) do
        if span / n <= 8 then return n end
    end
    return 28
end

-- Line chart over x = whole numbers (days). chart:Set(series, opts):
--   series = { {name =, points = { {x =, y =} } (sorted by x; a missing x is left out and the line runs on
--   to the next point, drawn fainter across the missing ones), color = {r,g,b}, width =, dashed = true,
--   scale = false (left out of the y range: higher points are drawn at the top edge with a mark)} },
--   the first series is drawn on top and named first in the legend;
--   opts = { xLabel = fn(x) -> text, yLabel = fn(y) -> text, hover = fn(x, tooltip) adds lines to the
--   tooltip for the data point nearest to the cursor, top = y above which points do not set the y range
--   (cut off like those of a series with scale = false) }.
-- A faint vertical line marks every x, a stronger one with xLabel's text every few; horizontal lines at
-- round values with yLabel's text in a margin on the left; a legend with line samples above the chart.
-- The y axis spans the values (not from 0), so small changes show. Lines are smooth curves (monotone, no
-- overshoot) with a soft edge (a wider, faint copy under each piece: the client draws Line widgets without
-- anti-aliasing); every point gets a dot. Line widgets are CreateLine (confirmed on Forever); without them
-- only the dots.
local PAD, PAD_TOP, MARGIN = 6, 12, 50
local SOFT = 0.3 -- alpha of the soft edge
local GAP_ALPHA = 0.35 -- pieces across days without a point

function C.Line(parent, width, height)
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(width, height)
    f.w, f.h = width, height
    f.bg = Tex(f, "BACKGROUND")
    f.bg:SetAllPoints()
    Paint(f.bg, W.PAPER.well)
    f.lines, f.dots, f.grid, f.labels, f.keys = {}, {}, {}, {}, {} -- keys: legend labels (own colours)
    f.cursor = Tex(f, "BORDER")
    f.cursor:Hide()
    f.points = {} -- every x with its pixel position, for hovering
    f.hovered, f.tipShown = false, false

    -- Pooled regions: Take(pool, make) gives the next unused one of this Set, Release hides the rest.
    local used = {}
    local function Take(pool, make)
        used[pool] = (used[pool] or 0) + 1
        local r = pool[used[pool]]
        if not r then
            r = make()
            pool[used[pool]] = r
        end
        r:Show()
        return r
    end
    local function Release(pool)
        for i = (used[pool] or 0) + 1, #pool do
            pool[i]:Hide()
        end
    end
    local function NewLine() return f:CreateLine(nil, "ARTWORK") end
    local function NewDot() return Tex(f, "OVERLAY") end
    local function NewGrid() return Tex(f, "BORDER") end
    local function NewLabel() return W.Text(f, "muted") end

    -- st = { r, g, b, a, thick, dashed, phase } of the series being drawn (a = alpha of the next pieces).
    local function Segment(x1, y1, x2, y2, st)
        if not f.CreateLine then return end
        for pass = 1, 2 do
            local l = Take(f.lines, NewLine)
            l:SetThickness(pass == 1 and st.thick + 1.5 or st.thick)
            l:SetColorTexture(st.r, st.g, st.b, pass == 1 and st.a * SOFT or st.a)
            l:SetStartPoint("BOTTOMLEFT", f, x1, y1)
            l:SetEndPoint("BOTTOMLEFT", f, x2, y2)
        end
    end
    local function Join(x1, y1, x2, y2, st)
        if not st.dashed then return Segment(x1, y1, x2, y2, st) end
        local pieces
        pieces, st.phase = C.Dashes(x1, y1, x2, y2, st.phase)
        for _, d in ipairs(pieces) do
            Segment(d[1], d[2], d[3], d[4], st)
        end
    end
    local function Dot(x, y, st, size)
        local t = Take(f.dots, NewDot)
        t:ClearAllPoints()
        t:SetPoint("CENTER", f, "BOTTOMLEFT", x, y)
        t:SetSize(size, size)
        W.Color(t, st.r, st.g, st.b, st.a)
    end
    local function Style(s)
        local r, g, b = RGB(s.color or Ink())
        return { r = r, g = g, b = b, a = 1, thick = s.width or 2, dashed = s.dashed, phase = 0 }
    end
    -- X, Y: value -> pixel; top = highest pixel a point may have (higher ones are cut off and marked).
    local function Draw(s, X, Y, top)
        local st, xs, ys, cut = Style(s), {}, {}, {}
        for i, p in ipairs(s.points) do
            xs[i], ys[i] = X(p.x), math.min(top, Y(p.y))
            cut[i] = Y(p.y) > top + 0.5
        end
        for _, c in ipairs(C.Curve(xs, ys)) do
            local i = c[5]
            st.a = s.points[i + 1].x - s.points[i].x > 1 and GAP_ALPHA or 1
            Join(c[1], c[2], c[3], c[4], st)
        end
        st.a = 1
        for i = 1, #xs do
            Dot(xs[i], ys[i], st, st.thick + 2)
            if cut[i] then
                f.cutCount = f.cutCount + 1
                -- a caret above the point: the value is higher than the chart shows
                Segment(xs[i] - 4, ys[i] + 3, xs[i], ys[i] + 7, st)
                Segment(xs[i], ys[i] + 7, xs[i] + 4, ys[i] + 3, st)
            end
        end
    end
    local function Label(text, point, x, y, pool)
        local t = Take(pool or f.labels, NewLabel)
        t:ClearAllPoints()
        t:SetPoint(point, f, "BOTTOMLEFT", x, y)
        t:SetText(text)
        return t
    end
    local function GridLine(x, y, w, h, alpha)
        local t = Take(f.grid, NewGrid)
        t:ClearAllPoints()
        t:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", x, y)
        t:SetSize(w, h)
        local c = W.PAPER.tick
        W.Color(t, c[1], c[2], c[3], alpha)
    end
    -- Vertical line per x, labelled every few (labels kept inside the chart's width); X: value -> pixel.
    local function XGrid(xmin, xmax, X, label)
        local every = LabelEvery(xmax - xmin)
        for x = xmin, xmax do
            local major = (xmax - x) % every == 0
            GridLine(math.floor(X(x)), 0, 1, f.h, major and 0.3 or 0.1)
            if major and label then
                local t = Label(label(x), "TOPLEFT", 0, -2)
                local w = t:GetStringWidth() or 0
                t:SetPoint("TOPLEFT", f, "BOTTOMLEFT", math.max(0, math.min(f.w - w, X(x) - w / 2)), -2)
            end
        end
    end
    -- Horizontal lines at multiples of step from lo to hi; Y: value -> pixel.
    local function YGrid(lo, hi, step, Y, label)
        for i = 0, math.floor((hi - lo) / step + 0.5) do
            local v = lo + i * step
            GridLine(MARGIN, math.floor(Y(v)), f.w - MARGIN, 1, 0.3)
            if label then Label(label(v), "RIGHT", MARGIN - 4, Y(v)) end
        end
    end
    -- Above the chart: per named series a 16 px sample of its line and its name.
    local function Legend(series)
        local x, y = 0, f.h + 9
        for _, s in ipairs(series) do
            if s.name then
                local st = Style(s)
                Join(x, y, x + 16, y, st)
                local t = Label(s.name, "LEFT", x + 20, y, f.keys)
                t:SetTextColor(st.r, st.g, st.b)
                x = x + 20 + (t:GetStringWidth() or 0) + 16
            end
        end
    end
    -- The y range: lo, hi of the points up to top in the series that set the scale (of all points when
    -- there are none).
    local function Range(series, top)
        local lo, hi
        for pass = 1, 2 do
            for _, s in ipairs(series) do
                local limit = math.huge
                if pass == 1 then limit = s.scale == false and -math.huge or top or limit end
                for _, p in ipairs(s.points) do
                    if p.y <= limit then
                        lo, hi = math.min(lo or p.y, p.y), math.max(hi or p.y, p.y)
                    end
                end
            end
            if lo then return lo, hi end
        end
    end

    function f:Set(series, opts)
        opts = opts or {}
        used = {}
        self.points, self.hover, self.cutCount = {}, opts.hover, 0
        local xmin, xmax
        for _, s in ipairs(series) do
            for _, p in ipairs(s.points) do
                xmin, xmax = math.min(xmin or p.x, p.x), math.max(xmax or p.x, p.x)
            end
        end
        if xmin then
            local ymin, ymax = Range(series, opts.top)
            local lo, hi = ymin, ymax
            if hi <= lo then
                -- One value only: put it in the middle.
                lo, hi = lo - math.max(1, lo * 0.1), hi + math.max(1, hi * 0.1)
            end
            local step = C.NiceStep(hi - lo)
            lo, hi = math.floor(lo / step) * step, math.ceil(hi / step) * step
            if lo < 0 and ymin >= 0 then lo = 0 end
            local left, ih = MARGIN + PAD, self.h - PAD - PAD_TOP
            local function X(x)
                if xmax == xmin then return (left + self.w - PAD) / 2 end
                return left + (x - xmin) / (xmax - xmin) * (self.w - PAD - left)
            end
            local function Y(y) return PAD + (y - lo) / (hi - lo) * ih end
            XGrid(xmin, xmax, X, opts.xLabel)
            YGrid(lo, hi, step, Y, opts.yLabel)
            for i = #series, 1, -1 do
                Draw(series[i], X, Y, self.h - PAD_TOP / 2)
            end
            for x = xmin, xmax do
                self.points[#self.points + 1] = { x = x, px = X(x) }
            end
        end
        self.count = used[self.lines] or 0 -- the data's lines (soft edges included), for tests
        self.dotCount = used[self.dots] or 0
        self.gridCount = used[self.grid] or 0
        Legend(series)
        for _, pool in ipairs({ self.lines, self.dots, self.grid, self.labels, self.keys }) do
            Release(pool)
        end
        self:HoverAt(nil)
    end

    -- Hover: the x nearest to pixel px gets a vertical line and the tooltip opts.hover fills; nil hides them.
    function f:HoverAt(px)
        local best
        for _, p in ipairs(px and self.hover and self.points or {}) do
            if not best or math.abs(p.px - px) < math.abs(best.px - px) then best = p end
        end
        if not best then
            self.cursor:Hide()
            self.hovered = false
            if GameTooltip and self.tipShown then GameTooltip:Hide() end
            self.tipShown = false
            return
        end
        if best.x == self.hovered then return end
        self.hovered = best.x
        self.cursor:ClearAllPoints()
        self.cursor:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", math.floor(best.px), 0)
        self.cursor:SetSize(1, self.h)
        local c = W.PAPER.tick
        W.Color(self.cursor, c[1], c[2], c[3], 0.8)
        self.cursor:Show()
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
        self.hover(best.x, GameTooltip)
        GameTooltip:Show()
        self.tipShown = true
    end
    local function CursorX()
        local cx = GetCursorPosition()
        return cx / f:GetEffectiveScale() - (f:GetLeft() or 0)
    end
    local function Follow(self) self:HoverAt(CursorX()) end
    f:EnableMouse(true)
    f:SetScript("OnEnter", function(self) self:SetScript("OnUpdate", Follow) end)
    f:SetScript("OnLeave", function(self)
        self:SetScript("OnUpdate", nil)
        self:HoverAt(nil)
    end)
    f:SetScript("OnHide", function(self) self:HoverAt(nil) end)
    return f
end

-- ---------------------------------------------------------------- stacked shares

-- One horizontal bar split into coloured segments: chart:Set({ {v=, color={r,g,b}} }).
function C.Stack(parent, width, height)
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(width, height)
    f.w = width
    f.bg = Tex(f, "BACKGROUND")
    f.bg:SetAllPoints()
    Paint(f.bg, W.PAPER.track)
    f.segs = {}
    function f:Set(parts)
        local total = 0
        for _, p in ipairs(parts) do
            total = total + (p.v or 0)
        end
        local x = 0
        for i, p in ipairs(parts) do
            local t = self.segs[i] or Tex(self, "ARTWORK")
            self.segs[i] = t
            local w = total > 0 and math.floor((p.v or 0) / total * self.w + 0.5) or 0
            -- rounded up parts can add up to more than the width
            w = i == #parts and math.max(0, self.w - x) or math.min(w, self.w - x)
            if w >= 1 and total > 0 then
                t:ClearAllPoints()
                t:SetPoint("TOPLEFT", self, "TOPLEFT", x, 0)
                t:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x, 0)
                t:SetWidth(w)
                local r, g, b = RGB(p.color)
                W.Color(t, r, g, b, 0.9)
                t:Show()
                x = x + w
            else
                t:Hide()
            end
        end
        for i = #parts + 1, #self.segs do
            self.segs[i]:Hide()
        end
    end
    return f
end

-- ---------------------------------------------------------------- gauge

-- Bullet gauge: the value as a filled bar on a 0..max scale and the target as a tick.
-- g:Set(value, max, target, color) with color = {r, g, b} (0-255); nil value or max hides the bar.
function C.Gauge(parent, width, height)
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(width, height)
    f.w, f.h = width, height
    f.track = Tex(f, "BACKGROUND")
    f.track:SetAllPoints()
    Paint(f.track, W.PAPER.track)
    f.fill = Tex(f, "ARTWORK")
    f.tick = Tex(f, "OVERLAY")
    function f:Set(value, max, target, color)
        if value and max and max > 0 and value > 0 then
            local w = math.max(1, math.min(self.w, math.floor(value / max * self.w + 0.5)))
            local r, g, b = RGB(color or Ink())
            self.fill:ClearAllPoints()
            self.fill:SetPoint("TOPLEFT", self, "TOPLEFT", 0, 0)
            self.fill:SetSize(w, self.h)
            W.Color(self.fill, r, g, b, 0.85)
            self.fill:Show()
        else
            self.fill:Hide()
        end
        if target and max and max > 0 then
            local x = math.min(self.w - 2, math.floor(math.min(1, target / max) * self.w + 0.5))
            self.tick:ClearAllPoints()
            self.tick:SetPoint("TOPLEFT", self, "TOPLEFT", x, 2)
            self.tick:SetSize(2, self.h + 4)
            W.Color(self.tick, 0.18, 0.11, 0.04, 0.9)
            self.tick:Show()
        else
            self.tick:Hide()
        end
        self.value = value or false
    end
    return f
end

-- ---------------------------------------------------------------- table

-- Shows an icon (texture) or, with kind "display", the portrait of a creature display id (a still
-- image of its 3D model, as the client draws unit portraits).
function C.SetIcon(tex, value, kind)
    if kind == "display" and SetPortraitTextureFromCreatureDisplayID then
        tex:SetTexCoord(0, 1, 0, 1)
        -- Rows are reused while scrolling: clear the old portrait so it never stays on the next NPC.
        tex:SetTexture(nil)
        if pcall(SetPortraitTextureFromCreatureDisplayID, tex, value) then return end
    end
    tex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    tex:SetTexture(kind ~= "display" and value or "Interface\\Icons\\INV_Misc_QuestionMark")
end

-- Largest icon in a table row (px), and the height of a creature's portrait with the elite dragon around it
-- per portrait size (W.CLASS_ART): portraits are smaller, so the dragon stays within its row.
local ICON_MAX, PORTRAIT_H = 28, 1.5 -- rows of two lines: large enough for the bag look (SLOT_MIN in Widgets.lua)

-- Frame of a row's icon: an item's quality border, or a creature's round portrait with its ring and elite /
-- rare art, as in the page headings.
local function StyleIcon(icon, quality, cls)
    local size, dy = icon.size, 0
    if cls and not quality then
        size, dy = math.min(size, math.floor(icon.rowH / PORTRAIT_H)), 1 -- the dragon reaches further down than up
    end
    icon:SetSize(size, size)
    icon:SetPoint("CENTER", icon.row, "LEFT", icon.x, dy)
    W.SetIconStyle(icon, quality, cls)
end

-- One cell of a table row: the column's own widget, else its text and icon (with the icon's marks).
local function DrawCell(row, c, col, r)
    local cell = row.cells[c]
    if not cell then return end -- a column with only a header
    if col.render then
        col.render(cell, r)
    else
        cell:SetText(W.Ink(col.text(r) or ""))
        if col.icon then
            C.SetIcon(row.icons[c].tex, col.icon(r))
            if col.marks then StyleIcon(row.icons[c], col.marks(r)) end
        end
        if col.sub then
            local second = col.sub(r) or ""
            row.subs[c]:SetText(W.Ink(second))
            if col.subRare then cell:SetPoint("LEFT", row, "LEFT", col.x + 2, second ~= "" and 7 or 0) end
        end
    end
    cell:Show()
end

-- What a column sorts by: its `sort`, else the row's field, else (no field of that name, or one that has no
-- order) the text it shows. Always a number or a string.
local function SortValue(col)
    return function(r)
        local v
        if col.sort then
            v = col.sort(r)
        else
            v = r[col.key]
        end
        if type(v) == "number" or type(v) == "string" then return v end
        return col.text and col.text(r) or ""
    end
end

-- Column header; a click sorts by it, a second one turns the order round.
local function HeaderCell(t, c, col, x, height)
    local h = CreateFrame("Button", nil, t)
    h:SetSize(col.cw, height)
    h:SetPoint("TOPLEFT", x, 0)
    h.text = W.Text(h, "headingSmall")
    -- over its column: numbers are right-aligned (the cells keep the same distance)
    if col.align == "RIGHT" then
        h.text:SetPoint("RIGHT", -6, 0)
    else
        h.text:SetPoint("LEFT", 2, 0)
    end
    h.text:SetText(col.title or "")
    h:SetScript("OnClick", function()
        if t.sortCol == c then
            t.sortDesc = not t.sortDesc
        else
            t.sortCol, t.sortDesc = c, col.key ~= "name"
        end
        t:Sort()
        t:Render()
    end)
    t.headers[c] = h
end

-- The widget of one cell (nil for a column that is only a header), with its icon and second line.
local function TableCell(row, c, cols, height)
    local col = cols[c]
    local cell
    if col.create then
        cell = col.create(row, col.cw - 6, height)
        cell:SetPoint("LEFT", row, "LEFT", col.x + 2, 0)
    elseif not col.headOnly then
        local indent = 0
        if col.icon then
            local size = math.min(height - 3, ICON_MAX)
            indent = size + (col.sub and 8 or 3)
            local icon = W.PlainPicture(row, size)
            icon.row, icon.rowH, icon.size, icon.x = row, height, size, col.x + 2 + size / 2
            icon:SetPoint("CENTER", row, "LEFT", icon.x, 0)
            row.icons[c] = icon
        end
        local cw = col.cw
        for covered = c + 1, c + (col.span or 1) - 1 do
            cw = cw + cols[covered].cw
        end
        local function Line(role, dy)
            local text = W.Text(row, role)
            text:SetPoint("LEFT", row, "LEFT", col.x + 2 + indent, dy)
            -- right-aligned numbers keep clear of the next column (or the scroll bar)
            text:SetWidth(cw - indent - (col.align == "RIGHT" and 8 or 4))
            text:SetJustifyH(col.align or "LEFT")
            text:SetWordWrap(false)
            return text
        end
        cell = Line("body", col.sub and 7 or 0)
        if col.sub then row.subs[c] = Line("muted", -7) end
    end
    return cell
end

-- The button at the end of a row that unfolds more about it: the client's plus and minus (as in the quest log).
local FOLD_W = 20
local FOLD_OPEN, FOLD_CLOSE = "Interface\\Buttons\\UI-PlusButton-Up", "Interface\\Buttons\\UI-MinusButton-Up"

local function FoldButton(row, height, onFold)
    local b = CreateFrame("Button", nil, row)
    b:SetSize(16, math.min(16, height))
    b:SetPoint("RIGHT", row, "RIGHT", -2, 0)
    b:SetHighlightTexture("Interface\\Buttons\\UI-PlusButton-Hilight")
    b:SetScript("OnClick", function()
        if row.data then onFold(row.data) end
    end)
    b:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(ns.L["Show or hide the statistics"], 1, 1, 1)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
    return b
end

-- The room under an unfolded row. It lies in a frame that cuts off what scrolls out of the table.
local function FoldBody(t, width, top)
    local clip = CreateFrame("Frame", nil, t)
    clip:SetPoint("TOPLEFT", 0, -top)
    clip:SetPoint("BOTTOMRIGHT", t, "BOTTOMLEFT", width, 0)
    if clip.SetClipsChildren then clip:SetClipsChildren(true) end
    local body = CreateFrame("Frame", nil, clip)
    body:SetWidth(width)
    body:EnableMouse(true) -- no clicks through to what is behind
    local bg = body:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    Paint(bg, W.PAPER.well)
    body:Hide()
    return body
end

-- A thin frame around a row (the entry a path started with), made when first needed.
local function SetOutline(row, on)
    if on and not row.outline then
        row.outline = {}
        for i, edge in ipairs({ { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" } }) do
            local line = row:CreateTexture(nil, "OVERLAY")
            Paint(line, W.PAPER.tick)
            line:SetHeight(1)
            line:SetPoint(edge[1])
            line:SetPoint(edge[2])
            row.outline[i] = line
        end
    end
    for _, line in ipairs(row.outline or {}) do
        line:SetShown(on)
    end
end

local function TableRow(t, width, height, opts)
    local row = CreateFrame("Button", nil, t)
    row:SetSize(width, height)
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    Paint(hl, W.PAPER.hover)
    row.sel = row:CreateTexture(nil, "BACKGROUND")
    row.sel:SetAllPoints()
    Paint(row.sel, W.PAPER.select)
    row.sel:Hide()
    row.cells, row.icons, row.subs = {}, {}, {}
    row.outline, row.SetOutline = false, SetOutline
    row.fold = opts.canFold and FoldButton(row, height, opts.onFold) or false
    for c in ipairs(t.cols) do
        row.cells[c] = TableCell(row, c, t.cols, height)
    end
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetScript("OnClick", function(self, button)
        if not self.data then return end
        t.selected = self.data
        t:Render()
        if opts.onClick then opts.onClick(self.data, button) end
    end)
    row:SetScript("OnDoubleClick", function(self)
        if self.data and opts.onDoubleClick then opts.onDoubleClick(self.data) end
    end)
    row:SetScript("OnEnter", function(self)
        if self.data and opts.onEnter then opts.onEnter(self, self.data) end
    end)
    row:SetScript("OnLeave", function()
        if opts.onLeave then opts.onLeave() end
    end)
    return row
end

-- Sortable virtual list. cols = { {key=, title=, w=, align=, text=fn(r) | create=fn(cell, w) + render=fn(widget, r),
-- sort=fn(r) -> value} }. opts = { rows =, rowH =, width =, onClick = fn(r, button), onDoubleClick = fn(r),
-- onEnter = fn(rowFrame, r), onLeave = fn() }. With opts.width the column widths are scaled to fill it
-- (scroll bar included). t:SetData(list) keeps the given order until a header is clicked; t.selected is
-- the selected record; t:SetVisibleRows(n) shows at most opts.rows rows. Cell text is passed through
-- W.Ink (readable on paper). A column with icon = fn(r) -> texture[, "display"] shows that icon before
-- its text ("display": a creature display id, drawn as the creature's portrait); with marks = fn(r) ->
-- quality, classification the icon gets an item's quality border or a creature's round portrait with ring
-- and elite / rare art (W.SetIconStyle); portraits = true says the column shows creatures (UI/Page.lua makes
-- the rows higher). Rows of two lines: sub = fn(r) -> a muted second line under the column's text, span = n
-- lets the cell take the width of n columns, and headOnly = true marks the columns it covers (their
-- header still sorts, their values stand in the second line); subRare = true (columns without an icon): rows
-- without a second line have the text in the middle. opts.headH = height of the header
-- (default: the row height). With opts.canFold = fn(r) the rows it is true for get a [+] button at their end that calls
-- opts.onFold(r); t:Unfold(r, height) opens room for t.foldBody (the caller fills it) under the row, one row at a time,
-- t:Unfold(nil) closes it. t.origin = a record whose row is outlined.
function C.Table(parent, cols, opts)
    opts = opts or {}
    local ROWS, ROW_H = opts.rows or 14, opts.rowH or 18
    local HEAD_H = opts.headH or ROW_H
    local width = 0
    for _, col in ipairs(cols) do
        width = width + col.w
    end
    local foldW = opts.canFold and FOLD_W or 0
    local scale = opts.width and (opts.width - 18 - foldW) / width or 1
    width = 0
    for _, col in ipairs(cols) do
        col.cw = math.floor(col.w * scale)
        width = width + col.cw
    end
    local t = CreateFrame("Frame", nil, parent)
    width = width + foldW
    t:SetSize(width + 16, HEAD_H + ROWS * ROW_H)
    -- Fields are always set (false instead of nil) so reads never fall through to frame methods.
    t.cols, t.data, t.offset, t.rowFrames, t.headers = cols, {}, 0, {}, {}
    t.selected, t.sortCol, t.sortDesc, t.keepOffset, t.emptyText, t.rendered = false, false, false, false, false, 0
    t.shownFor = false -- page and tab the rows were set for (UI/Page.lua keeps the scroll position for it)
    t.visible = ROWS
    t.origin, t.foldBody = false, false
    t.foldAt, t.foldRows = 0, 0 -- the unfolded row's place in t.data (0 = none), the rows its room takes
    -- Selection survives a refresh with new row objects when opts.keyOf identifies rows.
    local function Key(r)
        if not r then return nil end
        return opts.keyOf and opts.keyOf(r) or r
    end
    t:EnableMouseWheel(true)

    local x = 0
    for c, col in ipairs(cols) do
        HeaderCell(t, c, col, x, HEAD_H)
        col.x = x
        x = x + col.cw
    end
    local rule = t:CreateTexture(nil, "ARTWORK")
    Paint(rule, W.PAPER.tick)
    rule:SetHeight(1)
    rule:SetPoint("TOPLEFT", t, "TOPLEFT", 0, -HEAD_H + 1)
    rule:SetPoint("TOPRIGHT", t, "TOPLEFT", width, -HEAD_H + 1)

    for i = 1, ROWS do
        local row = TableRow(t, width, ROW_H, opts)
        row:SetPoint("TOPLEFT", 0, -HEAD_H - (i - 1) * ROW_H)
        t.rowFrames[i] = row
    end

    if opts.canFold then t.foldBody = FoldBody(t, width, HEAD_H) end

    t.slider = W.Slider(t)
    t.slider:SetPoint("TOPLEFT", t, "TOPLEFT", width + 2, -HEAD_H)
    t.slider:SetPoint("BOTTOMLEFT", t, "BOTTOMLEFT", width + 2, 0)
    t.slider:SetScript("OnValueChanged", function(_, value)
        local v = math.floor(value + 0.5)
        if v ~= t.offset then
            t.offset = v
            t:Render()
        end
    end)
    t:SetScript("OnMouseWheel", function(_, delta) t:ScrollTo(t.offset - delta * 3) end)

    -- Rows including the room of the unfolded one.
    local function Lines() return #t.data + t.foldRows end

    -- The record on line i of the table; nil for the lines of the unfolded room.
    local function RecordAt(i)
        if t.foldRows == 0 or i <= t.foldAt then return t.data[i] end
        return i > t.foldAt + t.foldRows and t.data[i - t.foldRows] or nil
    end

    local function PlaceFold()
        if not t.foldBody then return end
        local top = t.foldAt - t.offset -- lines above it on screen
        local shown = t.foldRows > 0 and top < t.visible and top + t.foldRows > 0
        t.foldBody:SetShown(shown)
        if shown then t.foldBody:SetPoint("TOPLEFT", 0, -top * ROW_H) end
    end

    function t:ScrollTo(offset)
        self.offset = math.max(0, math.min(math.max(0, Lines() - self.visible), offset))
        self.slider:SetValue(self.offset)
        self:Render()
    end

    -- Opens `height` pixels under the row of record r (nil: closes them) and scrolls so that they are seen.
    function t:Unfold(r, height)
        self.foldAt, self.foldRows = 0, 0
        for i, record in ipairs(self.data) do
            if r and Key(record) == Key(r) then self.foldAt = i end
        end
        if self.foldAt > 0 then
            self.foldRows = math.ceil(height / ROW_H)
            self.foldBody:SetHeight(self.foldRows * ROW_H)
            local last = self.foldAt + self.foldRows
            if last - self.offset > self.visible then self.offset = math.min(self.foldAt - 1, last - self.visible) end
        end
        self:ScrollTo(self.offset)
    end

    -- The record whose room is open, or nil.
    function t:Unfolded() return self.foldRows > 0 and self.data[self.foldAt] or nil end

    t.empty = W.Text(t, "mutedLarge")
    t.empty:SetJustifyH("CENTER")
    t.empty:SetWidth(width - 20)
    t.empty:SetPoint("TOP", t, "TOP", -8, -3 * ROW_H)

    -- Fewer rows when the page has less room (rows beyond n stay hidden).
    function t:SetVisibleRows(n)
        n = math.max(1, math.min(ROWS, n))
        if n == self.visible then return end
        self.visible = n
        self:SetHeight(HEAD_H + n * ROW_H)
        self:Render()
    end

    function t:Sort()
        local col = self.cols[self.sortCol or 0]
        if not col then return end
        local get = SortValue(col)
        local unfolded = self:Unfolded()
        local desc = self.sortDesc
        table.sort(self.data, function(a, b)
            local va, vb = get(a), get(b)
            if va == vb then return tostring(a.name) < tostring(b.name) end
            -- numbers before texts: compared as texts, 9 < 10 and "10" < "9" would contradict each other
            if type(va) ~= type(vb) then
                va, vb = type(va) == "string" and 1 or 0, type(vb) == "string" and 1 or 0
            end
            if desc then return va > vb end
            return va < vb
        end)
        for i, r in ipairs(self.data) do
            if r == unfolded then self.foldAt = i end
        end
    end

    function t:SetData(list, emptyText)
        self.data = {}
        self.foldAt, self.foldRows = 0, 0
        for i, r in ipairs(list or {}) do
            self.data[i] = r
        end
        local keep = Key(self.selected)
        self.selected = false
        if keep ~= nil then
            for _, r in ipairs(self.data) do
                if Key(r) == keep then self.selected = r end
            end
        end
        if not self.keepOffset then
            self.offset = 0
            self.slider:SetValue(0)
        end
        self.emptyText = emptyText
        if self.sortCol then self:Sort() end
        self:Render()
    end

    function t:Render()
        local total = #self.data
        local maxOffset = math.max(0, Lines() - self.visible)
        if self.offset > maxOffset then self.offset = maxOffset end
        self.slider:SetMinMaxValues(0, maxOffset)
        for i = 1, ROWS do
            local row = self.rowFrames[i]
            local r = i <= self.visible and RecordAt(self.offset + i) or nil
            row.data = r
            if r then
                for c, col in ipairs(self.cols) do
                    DrawCell(row, c, col, r)
                end
                row.sel:SetShown(self.selected and Key(self.selected) == Key(r) or false)
                row:SetOutline(self.origin and Key(self.origin) == Key(r) or false)
                if row.fold then
                    row.fold:SetShown(opts.canFold(r) and true or false)
                    row.fold:SetNormalTexture(self:Unfolded() == r and FOLD_CLOSE or FOLD_OPEN)
                end
                row:Show()
            else
                row:Hide()
            end
        end
        PlaceFold()
        self.empty:SetText(total == 0 and (self.emptyText or "") or "")
        self.rendered = total
    end

    return t
end

return C
