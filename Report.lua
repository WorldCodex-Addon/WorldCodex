local _, ns = ...

-- Text views (chat, report window, detail pane) and the share string.
local R = {}
ns.Report = R

local L = ns.L
local Store = ns.Store

local function SortedKeys(t, cmp)
    local keys = {}
    for k in pairs(t) do
        keys[#keys + 1] = k
    end
    table.sort(keys, cmp or function(a, b) return tostring(a) < tostring(b) end)
    return keys
end
R.SortedKeys = SortedKeys

function R.FindSource(query)
    query = ns.Trim(query)
    if query == "" then return nil end
    local num = tonumber(query)
    if num and Store.HasSource(num) then return num end
    if Store.HasSource(query) then return query end
    local q = query:lower()
    local best, bestRank, bestText
    for key in pairs(Store.AllSourceKeys()) do
        local name, kind = Store.SourceMeta(key)
        local ln = tostring(name or ""):lower()
        -- the whole name before a part of it, mobs before others, then by name and key: always the same one
        local rank
        if ln == q then
            rank = kind == "mob" and 1 or 2
        elseif ln:find(q, 1, true) then
            rank = kind == "mob" and 3 or 4
        end
        local text = rank and ln .. "\0" .. tostring(key)
        if rank and (not best or rank < bestRank or (rank == bestRank and text < bestText)) then
            best, bestRank, bestText = key, rank, text
        end
    end
    return best
end

-- Expected value of one attempt at a source: items at market/vendor value plus coin. values = an empty table
-- that keeps the items' prices when many sources are valued in one go (most share their items).
function R.SourceValue(key, values)
    local n, money = Store.SourceBaseCombined(key)
    if n <= 0 then return 0, 0, 0 end
    -- Quest choice rewards: the player takes one of them, so only the most valuable one counts
    -- (every turn-in records all offered choices as drops).
    local quest = type(key) == "string" and key:match("^quest:") and ns.Quests
    local ev, evVendor, bestChoice, bestChoiceVendor = 0, 0, 0, 0
    for id in pairs(Store.SourceItems(key)) do
        local d, nn, q = Store.Combined(key, id)
        if nn > 0 and d > 0 then
            local per = q / math.max(n, nn) -- quest items: only some attempts could give them
            local price = values and values[id]
            if not price then
                price = { ns.Prices.UnitValue(id), ns.Prices.Vendor(id) }
                if values then values[id] = price end
            end
            local v, vv = per * price[1], per * price[2]
            if quest and quest.IsChoice(key, id) then
                if v > bestChoice then bestChoice = v end
                if vv > bestChoiceVendor then bestChoiceVendor = vv end
            else
                ev, evVendor = ev + v, evVendor + vv
            end
        end
    end
    local coin = money / n
    return ev + bestChoice + coin, evVendor + bestChoiceVendor + coin, n
end

-- "1 kill" / "5 kills" ("attempts" for gathering and containers, "turn-ins" for quests).
local function CountWord(n, kind)
    local one, many = L["attempt"], L["attempts"]
    if kind == "mob" then
        one, many = L["kill"], L["kills"]
    elseif kind == "quest" then
        one, many = L["turn-in"], L["turn-ins"]
    end
    return string.format("%d %s", n, n == 1 and one or many)
end
R.CountWord = CountWord

-- Who the numbers are from: the player, guild members, the other players in the community file, or
-- (when only one side is shown) everyone else.
R.LAYER_NAME = {
    me = L["Your data"],
    guild = L["Guild members"],
    community = L["Other players"],
    others = L["Everyone else"],
}

-- Short form for tooltips: "Your data: 0 of 1 kill · Other players: 1 of 5 kills".
local function PartsText(parts, kind)
    local out = {}
    for _, p in ipairs(parts or {}) do
        out[#out + 1] = string.format(
            "%s: %s",
            R.LAYER_NAME[p.layer] or p.layer,
            string.format(L["%d of %s"], p.d, CountWord(p.n, kind))
        )
    end
    return table.concat(out, " · ")
end
R.PartsText = PartsText

-- Long form for the analysis panel, one entry per layer: { layer =, label =, text = } with text like
-- "5 kills, 1 of them with Wool Cloth (20.0%)".
function R.PartsLines(parts, kind, itemName)
    local out = {}
    for _, p in ipairs(parts or {}) do
        out[#out + 1] = {
            layer = p.layer,
            label = R.LAYER_NAME[p.layer] or p.layer,
            text = string.format(
                L["%s, %d of them with %s (%s)"],
                CountWord(p.n, kind),
                p.d,
                itemName,
                ns.Pct(p.n > 0 and p.d / p.n or 0)
            ),
        }
    end
    return out
end

-- Whether a price has one value only: the cheapest listing, no market value beside it.
local function OneValue(p) return p.single and p.market == p.min end

function R.PriceLabel(p) return OneValue(p) and L["Price"] or L["Market value"] end

function R.PriceLine(itemId)
    local p = ns.Prices.Get(itemId)
    if not p then return nil end
    if not p.priced then
        return string.format("%s: %s (%s %s)", L["Auction house"], L["none listed"], L["seen"], ns.Age(p.age))
    end
    if OneValue(p) then return string.format("%s %s (%s)", L["Price"], ns.Coin(p.market), R.PriceNote(p)) end
    local parts = {}
    for _, e in ipairs({ { L["min"], p.min }, { L["avg"], p.avg }, { L["max"], p.max }, { L["market"], p.market } }) do
        if e[2] then parts[#parts + 1] = e[1] .. " " .. ns.Coin(e[2]) end
    end
    return string.format("%s (%s)", table.concat(parts, " · "), R.PriceNote(p))
end

-- Where a price that is not the player's own scan comes from: "Guild", "Community", an addon's name, else nil.
function R.PriceOrigin(p)
    if p.origin == "guild" then return L["Guild"] end
    if p.origin == "community" then return L["Community"] end
    return p.addon
end

-- Age and origin of a price: "3 h", "3 h, Guild", or only the addon's name when it does not say how old it is.
function R.PriceNote(p)
    local origin = R.PriceOrigin(p)
    if not p.age then return origin or "?" end
    return ns.Age(p.age) .. (origin and ", " .. origin or "")
end

-- Stack sizes of an item at a source: min, max, average per drop / per attempt and the distribution.
function R.Qty(key, itemId)
    local d, n, q = Store.Combined(key, itemId)
    local h, total = Store.QtyHist(key, itemId)
    local info = { avg = d > 0 and q / d or 0, perAttempt = n > 0 and q / n or 0, total = total, dist = {} }
    for size, cnt in pairs(h) do
        info.min = math.min(info.min or size, size)
        info.max = math.max(info.max or size, size)
        info.dist[#info.dist + 1] = { size = size, share = cnt / total, count = cnt }
    end
    table.sort(info.dist, function(a, b) return a.size < b.size end)
    return info
end

-- "1-3 (Ø 1.6)", "always 2", or "x1.6" when no stack sizes were recorded yet.
function R.QtyRange(info)
    if not info.min then return string.format("x%.1f", info.avg) end
    if info.min == info.max then return string.format("%s %d", L["always"], info.min) end
    return string.format("%d-%d (%s %.1f)", info.min, info.max, L["Avg"], info.avg)
end

-- "1× 55% · 2× 35% · 3× 10%" (at most `limit` sizes, the rest summed up)
function R.QtyDist(info, limit)
    limit = limit or 6
    local parts, rest = {}, 0
    for i, e in ipairs(info.dist) do
        if i <= limit then
            parts[#parts + 1] = string.format("%d× %s", e.size, ns.Pct(e.share):gsub("%.0%%", "%%"))
        else
            rest = rest + e.share
        end
    end
    if rest > 0 then parts[#parts + 1] = string.format("%s %s", L["more"], ns.Pct(rest)) end
    return table.concat(parts, " · ")
end

-- Colours (0-255) for rates by how sure they are, shared by tooltips and charts.
R.CONF_COLOR = {
    none = { 120, 120, 120 },
    low = { 150, 150, 150 },
    medium = { 230, 160, 40 },
    high = { 70, 200, 90 },
}
local TRACK = { 55, 55, 55 }
local TICK, TICK_MID = { 95, 95, 95 }, { 140, 140, 140 }
local BAR = "|TInterface\\Buttons\\WHITE8X8:%d:%d:0:0:8:8:0:8:0:8:%d:%d:%d|t"

-- Rate bar made of inline textures for tooltips and chat-like text, on the rate bar scale of
-- Stats.RatePos (left half rare drops, right half common ones) with its grid lines on the track,
-- the 95 % interval as a band and the rate as a bright marker. Segments narrower than 1 px are
-- left out (a 0 width would render at text size).
function R.RateBarText(lo, p, hi, width, height, conf)
    width, height = math.floor(width or 60), math.floor(height or 8)
    local S = ns.Stats
    local pos = S.RatePos
    local m = math.min(width - 2, math.max(0, math.floor(pos(p) * width + 0.5)))
    local a = math.min(m, math.max(0, math.floor(pos(lo) * width + 0.5)))
    local b = math.min(width, math.max(m + 2, math.floor(pos(hi) * width + 0.5)))
    local c = R.CONF_COLOR[conf or "high"] or R.CONF_COLOR.high
    local band = { math.floor(c[1] * 0.55), math.floor(c[2] * 0.55), math.floor(c[3] * 0.55) }
    local out, total = {}, 0
    local function seg(w, col)
        if w < 1 then return end
        total = total + w
        out[#out + 1] = string.format(BAR, height, w, col[1], col[2], col[3])
    end
    -- track from x0 to x1 with the grid lines that fall on it (not under the band)
    local function track(x0, x1)
        for i, g in ipairs(S.RATE_GRID) do
            local x = math.floor(pos(g) * width)
            if x >= x0 and x < x1 then
                seg(x - x0, TRACK)
                seg(1, i == 2 and TICK_MID or TICK)
                x0 = x + 1
            end
        end
        seg(x1 - x0, TRACK)
    end
    track(0, a)
    seg(m - a, band)
    seg(2, c)
    seg(b - m - 2, band)
    track(b, width)
    return table.concat(out), total
end

-- "Ø 2.3 items (1.8 stacks, max 5) · coin 12s 3c in 80% (5s-30s)"
function R.PerKillText(key, kind)
    local s = Store.SourceSummary(key)
    if s.n <= 0 then return nil end
    local per = (kind == "mob") and L["per kill"] or L["per attempt"]
    local parts = {
        string.format(
            "%s %s: %.2f %s (%.2f %s%s)",
            L["Avg"],
            per,
            s.items,
            L["items"],
            s.stacks,
            L["stacks"],
            s.imax and string.format(", %s %d", L["max"], s.imax) or ""
        ),
    }
    if s.coin > 0 or s.coinChance then
        local coin = string.format("%s %s", L["coin"], ns.Coin(s.coin))
        if s.coinChance then
            coin = coin .. string.format(" (%s %s", L["drops in"], ns.Pct(s.coinChance))
            if s.coinMin then coin = coin .. string.format(", %s-%s", ns.Coin(s.coinMin), ns.Coin(s.coinMax)) end
            coin = coin .. ")"
        end
        parts[#parts + 1] = coin
    end
    return table.concat(parts, " · ")
end

-- ---------------------------------------------------------------- item and source facts

-- What the panel next to the lists and the chat / report texts show about an item or a source, as
-- data: UI/Details.lua lays it out on the book page, R.FactsText turns it into lines.
--   { title, icon, id | key, subtitle, sections = { { title, rows = { row, ... } } } }
--   row: { label, value } | { entry = true, name, tag, value, sub, weak, key | itemId } | { note }
local SHOW_SOURCES, SHOW_DROPS = 6, 12
local SHOW_KNOWN = 3 -- known sources next to recorded ones

local function AttemptsWord(kind)
    if kind == "mob" then return L["kills"] end
    if kind == "quest" then return L["turn-ins"] end
    return L["attempts"]
end

-- "1-3 per drop (avg 1.6)", "2 per drop", "avg 1.6 per drop"; nil when it is always one.
function R.StackText(info)
    if not info.min then
        if info.avg >= 1.05 then return string.format(L["avg %.1f per drop"], info.avg) end
        return nil
    end
    if info.min == info.max then
        if info.min > 1 then return string.format(L["%d per drop"], info.min) end
        return nil
    end
    return string.format(L["%d-%d per drop (avg %.1f)"], info.min, info.max, info.avg)
end

local function Spot(s) return string.format("%s (%.0f, %.0f)", ns.MapName(s.map), s.x * 100, s.y * 100) end

local CLASSIFICATION = {
    elite = L["elite"],
    rare = L["rare"],
    rareelite = L["rare elite"],
    worldboss = L["world boss"],
}
R.CLASSIFICATION = CLASSIFICATION

local function PriceRows(itemId)
    local rows = {}
    local p = ns.Prices.Get(itemId)
    if ns.SelfFound() then
        if ns.Prices.Vendor(itemId) <= 0 then rows[1] = { note = L["vendors do not buy it"] } end
    elseif not p then
        rows[#rows + 1] = { note = L["no auction data yet"] }
    elseif p.priced then
        rows[#rows + 1] = { label = R.PriceLabel(p), value = ns.Coin(p.market) }
        if p.min and not OneValue(p) then
            local range = ns.Coin(p.min)
            if p.max and p.max > p.min then range = range .. " – " .. ns.Coin(p.max) end
            rows[#rows + 1] = { label = L["Auction house"], value = range }
        end
        if p.qty and p.qty > 0 then
            rows[#rows + 1] = { label = L["On offer"], value = string.format(L["%s pcs."], ns.Num(p.qty)) }
        end
        if p.min14 and p.min and p.min14 < p.min then
            rows[#rows + 1] = { label = L["14d low"], value = ns.Coin(p.min14) }
        end
        local hist = ns.Prices.History(itemId)
        if #hist > 1 then
            rows[#rows + 1] = {
                label = string.format(L["Trend (%d days)"], #hist),
                -- no arrow: the game's fonts have no glyph for it
                value = string.format(L["from %s to %s"], ns.CoinShort(hist[1].d.md), ns.CoinShort(hist[#hist].d.md)),
            }
        end
    else
        rows[#rows + 1] = { label = L["Auction house"], value = L["none listed"] }
    end
    if p and p.age then
        local when, origin = string.format(L["%s ago"], ns.Age(p.age)), R.PriceOrigin(p)
        rows[#rows + 1] = { label = L["Last scan"], value = origin and when .. " · " .. origin or when }
    elseif p then
        rows[#rows + 1] = { label = L["Price source"], value = p.addon }
    end
    local vendor = ns.Prices.Vendor(itemId)
    if vendor > 0 then rows[#rows + 1] = { label = L["Vendor price"], value = ns.Coin(vendor) } end
    return rows
end

local function SourceEntry(r, itemId)
    local name = tostring(r.name)
    if r.kind == "quest" then name = L["Quest"] .. ": " .. name end
    local parts = { string.format(L["%d of %d %s"], r.d, r.n, AttemptsWord(r.kind)) }
    local zone = ns.Lookup.Zones(r.key, 1)[1]
    if zone then parts[#parts + 1] = zone.name end
    parts[#parts + 1] = R.StackText(R.Qty(r.key, itemId))
    if r.choice then parts[#parts + 1] = L["choice"] end
    if r.done then parts[#parts + 1] = L["done"] end
    local weak = r.n < ns.Lookup.FEW
    if weak then parts[#parts + 1] = L["few data"] end
    parts[#parts + 1] = ns.Known.EstimateText(r)
    return {
        entry = true,
        name = name,
        tag = r.kind ~= "mob" and r.kind ~= "quest" and ns.KIND_LABEL[r.kind] or nil,
        value = ns.Pct(r.rate),
        sub = table.concat(parts, " · "),
        weak = weak,
        key = r.key,
        portrait = { key = r.key, kind = r.kind },
    }
end

-- Label of a stat key from C_Item.GetItemStats: the client's own global string ("Ausdauer" for
-- ITEM_MOD_STAMINA_SHORT on a German client), else the key.
local function StatLabel(key)
    local label = _G[key]
    if type(label) == "string" and label ~= "" and not ns.IsSecret(label) then return label end
    return key
end

R.StatLabel = StatLabel

local SHOWN_APART = { RESISTANCE0_NAME = true, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = true }

-- Stats, weapon damage, durability and effects recorded by Items.lua (queued when nothing is known yet).
function R.ItemDetailRows(itemId)
    local it = ns.db.items[itemId]
    local rows = {}
    if not (it and it.dv == (ns.Items and ns.Items.VERSION)) and ns.Items then
        -- not read yet: now, unless in combat (then queued); nothing recorded for trade goods
        if ns.InCombat() then
            ns.Items.Queue(itemId)
        else
            ns.Items.Read(itemId)
        end
        it = ns.db.items[itemId]
    end
    -- the client cannot tell (not cached yet, or the item is not on this client): what others recorded
    if not (it and it.dv) then it = Store.CommunityItemDetails(itemId) end
    if not (it and it.dv) then return rows end
    local st = type(it.st) == "table" and it.st or {}
    if type(it.wd) == "table" and it.wd[1] then
        rows[#rows + 1] = { label = L["Damage"], value = string.format("%d - %d", it.wd[1], it.wd[2]) }
        local speed = it.wd[3]
        if speed and speed > 0 then
            rows[#rows + 1] = { label = L["Speed"], value = string.format("%.2f", speed / 1000) }
            local dps = st.ITEM_MOD_DAMAGE_PER_SECOND_SHORT or (it.wd[1] + it.wd[2]) / 2 / (speed / 1000)
            rows[#rows + 1] = { label = L["Damage per second"], value = string.format("%.1f", dps) }
        end
    end
    if st.RESISTANCE0_NAME then rows[#rows + 1] = { label = L["Armor"], value = tostring(st.RESISTANCE0_NAME) } end
    local keys = {}
    for key, v in pairs(st) do
        if not SHOWN_APART[key] and type(v) == "number" then keys[#keys + 1] = key end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local v = st[key]
        rows[#rows + 1] = { label = StatLabel(key), value = (v > 0 and "+" or "") .. tostring(v) }
    end
    if it.du then rows[#rows + 1] = { label = L["Durability"], value = tostring(it.du) } end
    if it.un then rows[#rows + 1] = { label = L["Unique"], value = tostring(it.un) } end
    for _, x in ipairs(type(it.fx) == "table" and it.fx or {}) do
        rows[#rows + 1] = { note = x[2] }
    end
    return rows
end

-- The client's own texts for Enum.ItemBind ("Binds when picked up").
local BIND_TEXT = { "ITEM_BIND_ON_PICKUP", "ITEM_BIND_ON_EQUIP", "ITEM_BIND_ON_USE", "ITEM_BIND_QUEST" }

-- What every item has, also one without stats: quality, type, slot, levels, stack size, binding, id.
local function GeneralRows(itemId)
    local d = ns.ItemDetails(itemId)
    local rows = {}
    local function add(label, value)
        if value and value ~= "" then rows[#rows + 1] = { label = label, value = tostring(value) } end
    end
    local function above(n, min) return n and n > min and n or nil end
    local quality = d.quality or Store.ItemFact(itemId, "ql")
    for _, q in ipairs(ns.Search.QUALITIES) do
        if q[1] == quality then add(L["Quality"], ns.QualityColor(quality) .. q[2] .. "|r") end
    end
    local class = d.class
    local subclass = d.subclass or ns.Search.SubclassName(Store.ItemFact(itemId, "cl"), Store.ItemFact(itemId, "sc"))
    if class and subclass and subclass ~= "" and subclass ~= class then class = class .. " / " .. subclass end
    add(L["Type"], class or subclass)
    add(L["Slot"], d.slot)
    add(L["Item level"], above(d.ilvl or Store.ItemFact(itemId, "il"), 0))
    add(L["Required level"], above(d.minLevel or Store.ItemFact(itemId, "rq"), 1))
    add(L["Stack"], above(d.stack, 1))
    local bind = BIND_TEXT[d.bind or 0]
    add(L["Binding"], bind and _G[bind])
    add(L["Item ID"], itemId)
    return rows
end

-- The item itself: stats and effects when it has some, then what every item has.
function R.ItemSections(itemId)
    local sections = { { title = L["General"], rows = GeneralRows(itemId) } }
    local stats = R.ItemDetailRows(itemId)
    if #stats > 0 then sections[2] = { title = L["Item"], rows = stats } end
    return sections
end

local function SetBonusRows(s)
    local rows = {}
    for _, b in ipairs(s.bonuses) do
        rows[#rows + 1] = {
            term = b.p and string.format(L["%d pieces"], b.p) or L["Item set"],
            text = b.text or (b.s and ns.Spells and ns.Spells.Name(b.s)) or "?",
        }
    end
    return rows
end

-- The known pieces from head to feet (Search.SLOTS), each with its slot; a click opens the piece's "Item set" tab.
local function SetPieceRows(s, itemId)
    local order = {}
    for i, loc in ipairs(ns.Search.SLOTS) do
        order[loc] = i
    end
    local rows = {}
    for _, id in ipairs(s.pieces) do
        local loc = Store.ItemFact(id, "eq")
        local sub = {}
        if order[loc] then sub[1] = ns.Search.SlotLabel(loc) end
        if id == itemId then sub[#sub + 1] = L["this item"] end
        rows[#rows + 1] = {
            entry = true,
            name = ns.ItemName(id, true),
            picture = ns.ItemIcon(id) or "Interface\\Icons\\INV_Misc_QuestionMark",
            sub = table.concat(sub, " · "),
            itemId = id,
            open = { type = "item", id = id, tab = "set" },
            order = order[loc] or math.huge,
        }
    end
    table.sort(rows, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.itemId < b.itemId
    end)
    return rows
end

-- The item's set (Sets.lua) as facts of their own: name, item level, bonuses and known pieces. nil when the
-- item belongs to no set.
function R.ItemSetFacts(itemId)
    local setId = ns.Sets and ns.Sets.ForItem(itemId)
    if not setId then return nil end
    local s = ns.Sets.Info(setId)
    local sub = { L["Item set"] }
    if s.il then sub[2] = string.format(L["item level %d"], s.il) end
    local facts = { title = s.name, subtitle = table.concat(sub, " · "), sections = {} }
    local bonuses, pieces = SetBonusRows(s), SetPieceRows(s, itemId)
    if #bonuses > 0 then facts.sections[1] = { title = L["Set bonuses"], rows = bonuses } end
    if #pieces > 0 then
        local title = string.format("%s (%d)", L["Known pieces"], #pieces)
        facts.sections[#facts.sections + 1] = { title = title, rows = pieces }
    end
    return facts
end

-- Known sources (Known.lua) without a recorded drop: entries that open their page; only a few when there
-- are recorded ones.
local function KnownEntries(rows, known, limit, more)
    if not known then return end
    rows[#rows + 1] = { note = L["Known sources (no drop recorded yet):"] }
    for i = 1, math.min(limit, #known) do
        local r = known[i]
        local sub, zone = ns.Known.KindLabel(r.kind), ns.Known.ZoneText(r.key)
        if zone and zone ~= "" then sub = sub .. " · " .. zone end
        rows[#rows + 1] = {
            entry = true,
            name = ns.Known.Name(r.key),
            value = ns.Known.EstimateText(r),
            sub = sub,
            -- "trash" stands for a whole dungeon: its key is no npc
            portrait = { key = r.kind ~= "trash" and r.key or nil, kind = r.kind },
            open = ns.Known.Open(r.key),
        }
    end
    if #known > limit then rows[#rows + 1] = { note = string.format(more, #known - limit) } end
end

local function PriceSection(itemId) return { title = L["Price"], rows = PriceRows(itemId) } end

-- "Westfall · level 12 · 4.2%", for a vendor with the price.
function R.WayFacts(w)
    local text = ns.Ways.Facts(w)
    if w.offer then text = (text ~= "" and text .. " · " or "") .. ns.PageExtra.PriceText(w.offer) end
    return text
end

-- One way to an item (Ways.lua) as an entry, a crafted one with a row per reagent and its easiest way unless
-- `brief`.
local function AddWay(rows, w, brief)
    local kind = w.kind == "quest" and "quest" or "mob"
    if ns.Known.ObjectId(w.key) then kind = "object" end
    rows[#rows + 1] = {
        entry = true,
        name = w.name,
        sub = R.WayFacts(w),
        weak = w.closed,
        key = w.kind ~= "known" and w.key or nil,
        open = w.kind == "known" and ns.Known.Open(w.key) or nil,
        portrait = w.key and { key = w.key, kind = kind } or nil,
        picture = w.kind == "craft" and "Interface\\Icons\\INV_Scroll_03" or nil,
    }
    if brief then return end
    for _, e in ipairs(w.reagents or {}) do
        rows[#rows + 1] = {
            label = string.format("%dx %s", e.n, ns.ItemName(e.itemId, true)),
            value = e.way and e.way.name or L["no way known"],
        }
    end
    if w.kind == "craft" and not w.learned then
        local teacher = w.sid and ns.RecipeItems.Teacher(w.sid)
        rows[#rows + 1] = { label = L["Learn the recipe"], value = teacher or L["no way known"] }
    end
end

-- The easiest ways to an item as rows, `limit` at most, and how many ways there are. brief: without the
-- reagents and teacher of a recipe (for a page that lists them itself).
function R.WayRows(itemId, limit, brief)
    local ways, rows = ns.Ways.For(itemId), {}
    for i = 1, math.min(limit, #ways) do
        AddWay(rows, ways[i], brief)
    end
    return rows, #ways
end

local SHOW_WAYS, SHOW_WAYS_SELF_FOUND = 3, 8

-- "Get it yourself" (Ways.lua); nil when no way is known, except for Self-Found characters.
function R.WaysSection(itemId, brief)
    local selfFound = ns.SelfFound()
    local limit = selfFound and SHOW_WAYS_SELF_FOUND or SHOW_WAYS
    local rows, count = R.WayRows(itemId, limit, brief)
    if count == 0 and not selfFound then return nil end
    if count > limit then rows[#rows + 1] = { note = string.format(L["%d more in the lists"], count - limit) } end
    if count == 0 then rows[1] = { note = L["Nobody has recorded a way to this item yet."] } end
    return { title = L["Get it yourself"], rows = rows }
end

-- "What is this for?" (Uses.lua); nil when nothing is known.
function R.UsesSection(itemId)
    local rows = {}
    for i, use in ipairs(ns.Uses.For(itemId)) do
        rows[i] = { note = ns.Uses.Text(use) }
    end
    return rows[1] and { title = L["What is this for?"], rows = rows } or nil
end

-- layer: whose counts ("all", "mine", "others"); more: text for the sources left out ("%d more ...")
local function SourcesSection(itemId, layer, more)
    local m = ns.Lookup.ItemModel(itemId, layer)
    local all = {}
    for _, section in ipairs(m.order) do
        for _, r in ipairs(m.sections[section]) do
            all[#all + 1] = r
        end
    end
    table.sort(all, ns.Lookup.RowOrder)
    local rows = {}
    for i = 1, math.min(SHOW_SOURCES, #all) do
        rows[#rows + 1] = SourceEntry(all[i], itemId)
    end
    if #all > SHOW_SOURCES then rows[#rows + 1] = { note = string.format(more, #all - SHOW_SOURCES) } end
    if #all == 0 then rows[1] = { note = L["no drops recorded yet"] } end
    KnownEntries(rows, m.known, #all > 0 and SHOW_KNOWN or SHOW_SOURCES, more)
    return { title = L["Sources"], rows = rows }
end

-- nil without the farming features or anything to say.
local function FarmingSection(itemId)
    if not ns.FarmingOn() then return nil end
    local farm = {}
    local fastest = ns.Nav.Best(itemId)
    if fastest then
        farm[#farm + 1] = { label = L["Fastest"], value = ns.Nav.Label(fastest) }
        farm[#farm + 1] = { label = L["Time per drop"], value = "≈ " .. ns.Duration(fastest.minutes) }
        local spot = ns.Nav.PickHotspot(fastest.key)
        if spot then farm[#farm + 1] = { label = L["Best spot"], value = Spot(spot) } end
    end
    local have, target, minutes = ns.Farm.GoalProgress(itemId)
    if have then
        local goal = string.format("%d / %d", have, target)
        if minutes then goal = goal .. " · " .. string.format(L["ready in %s"], ns.Duration(minutes)) end
        farm[#farm + 1] = { label = L["Goal"], value = goal }
    end
    return #farm > 0 and { title = L["Farming"], rows = farm } or nil
end

-- Sections of the item page's overview: price, ways to get it (with Self-Found they come first, see
-- UI/PageItem.lua) and farming. Its sources have their own tabs beside it, the reagents of its recipe their
-- own section (PageExtra.MadeSections).
function R.ItemOverview(itemId)
    local sections = {}
    local function add(section) sections[#sections + 1] = section end
    add(PriceSection(itemId))
    if not ns.SelfFound() then add(R.WaysSection(itemId, true)) end
    add(FarmingSection(itemId))
    return sections
end

function R.ItemFacts(itemId)
    local d = ns.ItemDetails(itemId)
    local facts = { id = itemId, icon = d.texture, quality = ns.ItemQuality(itemId), title = ns.ItemName(itemId, true) }
    local sub = {}
    if d.subclass and d.subclass ~= "" then
        sub[#sub + 1] = d.subclass
    elseif d.class and d.class ~= "" then
        sub[#sub + 1] = d.class
    end
    if d.ilvl and d.ilvl > 1 then sub[#sub + 1] = string.format(L["item level %d"], d.ilvl) end
    if #sub > 0 then facts.subtitle = table.concat(sub, " · ") end
    facts.sections = { PriceSection(itemId), SourcesSection(itemId, "all", L["%d more on the item page"]) }
    if ns.SelfFound() then table.insert(facts.sections, 1, R.WaysSection(itemId)) end
    local item = R.ItemDetailRows(itemId)
    if #item > 0 then facts.sections[#facts.sections + 1] = { title = L["Item"], rows = item } end
    local set = R.ItemSetFacts(itemId)
    if set then
        facts.sections[#facts.sections + 1] =
            { title = L["Item set"], rows = { { label = L["Name"], value = set.title } } }
        for _, section in ipairs(set.sections) do
            facts.sections[#facts.sections + 1] = section
        end
    end
    facts.sections[#facts.sections + 1] = FarmingSection(itemId)
    return facts
end

-- The most frequent drops of a source as entries (m = its Lookup.SourceModel).
local function DropsSection(key, m)
    local drops = {}
    for i = 1, math.min(SHOW_DROPS, #m.items) do
        local r = m.items[i]
        local parts = { string.format(L["%d of %d %s"], r.d, r.n, AttemptsWord(m.kind)) }
        parts[#parts + 1] = R.StackText(R.Qty(key, r.itemId))
        local value = ns.Prices.UnitValue(r.itemId)
        if value > 0 then parts[#parts + 1] = ns.Coin(value) end
        local weak = r.n < ns.Lookup.FEW
        if weak then parts[#parts + 1] = L["few data"] end
        parts[#parts + 1] = ns.Known.EstimateText(r)
        drops[#drops + 1] = {
            entry = true,
            name = ns.ItemName(r.itemId, true),
            value = ns.Pct(r.rate),
            sub = table.concat(parts, " · "),
            weak = weak,
            itemId = r.itemId,
            picture = ns.ItemIcon(r.itemId) or "Interface\\Icons\\INV_Misc_QuestionMark",
        }
    end
    if #m.items > SHOW_DROPS then
        drops[#drops + 1] = { note = string.format(L["%d more on the source page"], #m.items - SHOW_DROPS) }
    end
    if #m.items == 0 then drops[1] = { note = L["no drops recorded yet"] } end
    return { title = L["Drops"], rows = drops }
end

-- Facts of a source: its overview, map pins, chat.
function R.SourceFacts(key)
    local m = ns.Lookup.SourceModel(key, "all")
    local kind = m.kind
    local facts = { key = key, title = tostring(m.name), portrait = { key = key, kind = kind }, sections = {} }
    local sub = { ns.KIND_LABEL[kind] or kind }
    if m.lmin and m.lmax and m.lmax ~= m.lmin then
        sub[#sub + 1] = string.format(L["level %d-%d"], m.lmin, m.lmax)
    elseif m.lmin then
        sub[#sub + 1] = string.format(L["level %d"], m.lmin)
    end
    if m.cls and CLASSIFICATION[m.cls] then sub[#sub + 1] = CLASSIFICATION[m.cls] end
    if m.zones[1] then sub[#sub + 1] = m.zones[1].name end
    facts.subtitle = table.concat(sub, " · ")
    -- disenchanted, milled, prospected or opened item: an entry that shows its tooltip and opens its page
    local input = ns.Lookup.InputItem(key)
    if input then
        facts.sections[1] = {
            title = L["Item"],
            rows = {
                {
                    entry = true,
                    name = ns.ItemName(input, true),
                    sub = ns.KIND_LABEL[kind] or kind,
                    itemId = input,
                    picture = ns.ItemIcon(input) or "Interface\\Icons\\INV_Misc_QuestionMark",
                },
            },
        }
    end

    local s, mob = m.summary, kind == "mob"
    local overview = {}
    if s.n > 0 then
        overview[#overview + 1] = { label = L["Recorded"], value = ns.Num(s.n) .. " " .. AttemptsWord(kind) }
        local ev, evVendor = R.SourceValue(key)
        overview[#overview + 1] = { label = mob and L["Value per kill"] or L["Value per attempt"], value = ns.Coin(ev) }
        if math.floor(evVendor + 0.5) ~= math.floor(ev + 0.5) then
            overview[#overview + 1] = { label = L["at vendor prices"], value = ns.Coin(evVendor) }
        end
        local items = string.format("%.1f", s.items)
        if s.imax then items = items .. string.format(" (%s %d)", L["max"], s.imax) end
        overview[#overview + 1] = { label = mob and L["Items per kill"] or L["Items per attempt"], value = items }
        if s.coin > 0 then
            local label = mob and L["Coin per kill"] or L["Coin per attempt"]
            overview[#overview + 1] = { label = label, value = ns.Coin(s.coin) }
        end
        if s.coinChance then
            local coin = ns.Pct(s.coinChance)
            if s.coinMin and s.coinMax and s.coinMax > s.coinMin then
                coin = coin .. " · " .. ns.Coin(s.coinMin) .. " – " .. ns.Coin(s.coinMax)
            end
            overview[#overview + 1] = { label = L["Coin chance"], value = coin }
        end
    end
    local spots = ns.Nav.Hotspots(key)
    if spots[1] then
        overview[#overview + 1] = { label = L["Location"], value = Spot(spots[1]) }
    elseif m.zones[1] then
        overview[#overview + 1] = { label = L["Location"], value = m.zones[1].name } -- instance: no position
    end
    local trainer = ns.Trainers and ns.Trainers.Get(key)
    if trainer then
        local n = 0
        for _ in pairs(trainer.s) do
            n = n + 1
        end
        overview[#overview + 1] = { label = ns.Trainers.Label(trainer), value = string.format(L["teaches %d"], n) }
    end
    if #overview > 0 then facts.sections[#facts.sections + 1] = { title = L["Overview"], rows = overview } end

    facts.sections[#facts.sections + 1] = DropsSection(key, m)

    local rec = ns.db.sources[key]
    if rec then
        local own = {}
        local function add(label, n, note)
            if n and n > 0 then
                own[#own + 1] = { label = label, value = ns.Num(n) .. (note and (" (" .. note .. ")") or "") }
            end
        end
        if mob then
            add(L["Kills"], rec.kills)
            add(L["Looted"], rec.attempts)
            add(L["Empty corpses"], rec.ek)
            add(L["Not looted"], rec.ul, L["not counted"])
            add(L["In group"], rec.gk)
        else
            add(L["Attempts"], rec.attempts)
            add(L["Failed or interrupted"], rec.fails, L["not counted"])
        end
        if #own > 0 then facts.sections[#facts.sections + 1] = { title = L["Your data"], rows = own } end
    end
    return facts
end

-- The facts as text lines (chat, report window).
function R.FactsText(facts)
    local lines = {}
    local function add(s) lines[#lines + 1] = s end
    add(facts.title .. (facts.id and ("  |cff888888#" .. facts.id .. "|r") or ""))
    if facts.subtitle and facts.subtitle ~= "" then add("|cff888888" .. facts.subtitle .. "|r") end
    for _, section in ipairs(facts.sections) do
        add("")
        add("|cffffd100" .. section.title .. "|r")
        for _, row in ipairs(section.rows) do
            if row.entry then
                local tag = row.tag and (" |cff888888(" .. row.tag .. ")|r") or ""
                add(string.format("  %s%s  %s", row.name, tag, row.value or ""))
                if row.sub and row.sub ~= "" then add("      |cff888888" .. row.sub .. "|r") end
            elseif row.note then
                add("  |cff888888" .. row.note .. "|r")
            elseif row.term then
                add(string.format("  %s: %s", row.term, row.text))
            else
                add(string.format("  %s: %s", row.label, row.value))
            end
        end
    end
    return table.concat(lines, "\n")
end

function R.ItemDetail(itemId) return R.FactsText(R.ItemFacts(itemId)) end

function R.SourceDetail(key) return R.FactsText(R.SourceFacts(key)) end

local function StripColors(s)
    return (s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h(.-)|h", "%1"):gsub("|T.-|t", ""))
end
R.StripColors = StripColors

function R.ReportText()
    local db = ns.db
    local lines = {}
    local count = 0
    for _ in pairs(db.sources) do
        count = count + 1
    end
    lines[#lines + 1] = string.format(
        "WorldCodex report | sources: %d | kills: %d | loot attempts: %d | items recorded: %d",
        count,
        db.totals.kills,
        db.totals.attempts,
        db.totals.items
    )
    lines[#lines + 1] =
        "rate = drops / (kills for mobs, attempts otherwise) | CI = 95% Wilson interval | value = expected value per attempt"
    local byKind = {}
    for key, rec in pairs(db.sources) do
        local kind = rec.kind or "other"
        byKind[kind] = byKind[kind] or {}
        table.insert(byKind[kind], key)
    end
    for _, kind in ipairs(ns.KIND_ORDER) do
        local keys = byKind[kind]
        if keys then
            table.sort(keys, function(a, b) return Store.Base(db.sources[a]) > Store.Base(db.sources[b]) end)
            lines[#lines + 1] = ""
            lines[#lines + 1] = "== " .. (ns.KIND_LABEL[kind] or kind) .. " =="
            for _, key in ipairs(keys) do
                lines[#lines + 1] = R.SourceDetail(key)
                lines[#lines + 1] = ""
            end
        end
    end
    return table.concat(lines, "\n")
end

-- ---------------------------------------------------------------- share string

-- When the shipped community file already contains this installation's upload (contributors[uid]),
-- the share string only carries what changed since then (a delta, v = 2): after years of play that
-- is a small part of everything. merge.py adds it on top of the earlier upload. `full` forces
-- everything, e.g. when the website no longer has the earlier upload.
local shareCache = {} -- [full] = { key, text, info }

local function ShareKey(base) return table.concat({ ns.db.meta.rev, Store.gen, base or "full" }, ":") end

local function Count(t)
    local n = 0
    for _ in pairs(t or {}) do
        n = n + 1
    end
    return n
end

-- Revision of our upload in the community file the share string builds on, or nil (full string).
function R.ShareBase(full)
    if full then return nil end
    return Store.DeltaBase()
end

-- Days of daily price history a share string carries (the community price is a 14-day median).
R.AH_HISTORY_DAYS = 14

-- Returns text, info { base, rev, sources, items, prices, bytes }. Yields inside jobs (ns.RunJob).
function R.ExportString(full)
    local base = R.ShareBase(full)
    local key = ShareKey(base)
    local cached = shareCache[full and true or false]
    if cached and cached.key == key then return cached.text, cached.info end
    -- a delta's price history starts at the day its base was published (that day's rollup kept growing);
    -- Store.Snapshot ignores ahSince when the market was switched after the base
    -- published from here on: a record changed while the string is built (over several frames) opens the next
    -- revision and travels again with the next string, whether this one still got the change or not
    Store.Seal(ns.db.meta.rev)
    local drops = ns.Progress.OwnDrops() -- what the export window's upload confirmation counts as shared
    local sealed = base and Store.SealedAt(base)
    local snap = Store.Snapshot({
        minN = 1,
        cells = 16,
        ah = true,
        ahMaxAge = 30 * 86400,
        ahHistory = R.AH_HISTORY_DAYS,
        ahSince = sealed and ns.Prices.Day(sealed) or nil,
        vendors = true,
        recipes = true,
        npcs = true,
        trainers = true,
        spells = true,
        sets = true,
        items = true,
        web = true,
        questBases = true,
        since = base,
    })
    local text = ns.Codec.Encode(snap)
    local info = {
        base = base,
        rev = snap.rev,
        sources = Count(snap.src),
        items = Count(snap.it),
        prices = Count(snap.ah),
        vendors = Count(snap.vd),
        npcs = Count(snap.np),
        trainers = Count(snap.tr),
        web = Count(snap.wq) + Count(snap.wi),
        bytes = #text,
        drops = drops,
    }
    shareCache[full and true or false] = { key = key, text = text, info = info }
    return text, info
end

-- Builds the share string over several frames; done(text, info) or done(nil, nil, err). A cached
-- string (nothing changed since) is handed over at once.
function R.ExportStringAsync(full, done)
    local cached = shareCache[full and true or false]
    if cached and cached.key == ShareKey(R.ShareBase(full)) then return done(cached.text, cached.info) end
    ns.RunJob("share", function()
        local text, info = R.ExportString(full)
        return { text = text, info = info }
    end, function(ok, res)
        if ok and res then
            done(res.text, res.info)
        else
            done(nil, nil, res)
        end
    end)
end

function R.Import(str)
    local snap, err = ns.Codec.Decode(str)
    if not snap then return false, err end
    local id = "import:" .. tostring(snap.uid or "?")
    local ok, why = Store.ImportPeer(id, snap, L["Imported"] .. " " .. ns.date("%Y-%m-%d"))
    if not ok then return false, why end
    local n = 0
    for _ in pairs(ns.db.peers[id].src) do
        n = n + 1
    end
    return true, n
end

-- ---------------------------------------------------------------- chat output

function R.PrintItem(query)
    local id = ns.Nav.FindItem(ns.Trim(query))
    if not id then
        ns.Print(string.format(L["nothing found for '%s'"], query))
        return
    end
    for line in R.ItemDetail(id):gmatch("[^\n]+") do
        ns.Print(line)
    end
end

function R.PrintSource(query)
    local key = R.FindSource(query)
    if not key then
        ns.Print(string.format(L["nothing found for '%s'"], query))
        return
    end
    local i = 0
    for line in R.SourceDetail(key):gmatch("[^\n]+") do
        i = i + 1
        if i > 30 then
            ns.Print("... /worldcodex")
            break
        end
        ns.Print(line)
    end
end

-- Chat list of (source, item) pairs where the player's rate differs from everyone else's.
function R.PrintDifferences(limit)
    local list = ns.Lookup.Differences(limit or 15)
    if #list == 0 then
        ns.Print(L["no significant differences between your data and everyone else's"])
        return
    end
    for _, r in ipairs(list) do
        ns.Print(
            string.format(
                "%s @ %s: %s %d/%d (%s) · %s %d/%d (%s)",
                ns.ItemName(r.itemId, true),
                tostring(r.name),
                L["You"],
                r.mine.d,
                r.mine.n,
                ns.Pct(r.mine.d / r.mine.n),
                L["Community"],
                r.others.d,
                r.others.n,
                ns.Pct(r.others.d / r.others.n)
            )
        )
    end
end

function R.PrintTop(n)
    local db = ns.db
    local keys = SortedKeys(db.sources, function(a, b) return Store.Base(db.sources[a]) > Store.Base(db.sources[b]) end)
    for i = 1, math.min(n, #keys) do
        local rec = db.sources[keys[i]]
        ns.Print(
            string.format(
                "%d. %s (%s) n=%d, value %s",
                i,
                tostring(rec.name),
                ns.KIND_LABEL[rec.kind] or rec.kind,
                Store.Base(rec),
                ns.Coin((R.SourceValue(keys[i])))
            )
        )
    end
    if #keys == 0 then ns.Print(L["nothing recorded yet"]) end
end

function R.PrintKinds()
    local counts = {}
    for _, rec in pairs(ns.db.sources) do
        counts[rec.kind] = (counts[rec.kind] or 0) + 1
    end
    for _, kind in ipairs(ns.KIND_ORDER) do
        if counts[kind] then ns.Print(string.format("%s: %d", ns.KIND_LABEL[kind] or kind, counts[kind])) end
    end
end

function R.PrintStatus()
    local db = ns.db
    local count = 0
    for _ in pairs(db.sources) do
        count = count + 1
    end
    ns.Print(
        string.format(
            "v%s | sources: %d | kills: %d | loot attempts: %d | items: %d",
            ns.VERSION,
            count,
            db.totals.kills,
            db.totals.attempts,
            db.totals.items
        )
    )
    local gen, contributors = ns.CommunityInfo()
    if gen then
        ns.Print(string.format(L["Community data from %s, %d contributors"], ns.date("%Y-%m-%d", gen), contributors))
    else
        ns.Print(L["No community data in this version."])
    end
    ns.Print(ns.AH.Status())
    ns.Print(ns.Sync.Status())
end

return R
