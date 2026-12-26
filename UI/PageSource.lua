local _, ns = ...

-- Source page (NPC, container, quest, fishing zone; objects have their own page, UI/PageObject.lua): the
-- full drop table with rate bars, coin, corpse-gathering sources of the same mob (skinning, pickpocketing,
-- ...), zones with a small spawn map, the NPC's facts (type, family, level, classification) and, for rare
-- mobs, when and where they were seen, and where the player's own numbers differ from everyone else's.
local L = ns.L
local W, P = ns.Widgets, ns.Page
local Lk = ns.Lookup

local R = { split = true }

-- Page tabs by question (P.Register: Groups)
R.Groups = {
    { id = "loot", label = L["Loot"], tabs = { "drops", "known", "rel", "diffs" } },
    {
        id = "services",
        label = L["Services & quests"],
        tabs = { "sells", "teaches", "quests", "objective", "reputation" },
    },
}

local function ItemColumns(extra)
    local cols = {
        {
            key = "name",
            title = L["Item"],
            w = 180,
            text = function(r) return ns.ItemName(r.itemId, true) end,
            sort = function(r) return Lk.LowerName(r.itemId) end,
            icon = function(r) return ns.ItemIcon(r.itemId) end,
            marks = function(r) return ns.ItemQuality(r.itemId) end,
        },
        P.BarColumn(84),
        { key = "rate", title = "%", w = 54, align = "RIGHT", text = P.RateText },
        { key = "n", title = "n", w = 42, align = "RIGHT", text = function(r) return tostring(r.n) end },
        { key = "avgQty", title = L["Qty"], w = 48, align = "RIGHT", text = P.QtyText },
    }
    cols[#cols + 1] = extra
    return cols
end

R.Columns = {
    items = ItemColumns({
        key = "value",
        title = L["Value"],
        w = 80,
        align = "RIGHT",
        text = function(r)
            local v = ns.Prices.UnitValue(r.itemId)
            return v and v > 0 and ns.CoinShort(v) or "-"
        end,
        sort = function(r) return ns.Prices.UnitValue(r.itemId) or 0 end,
    }),
    diffs = ItemColumns({
        key = "diff",
        title = L["You"],
        w = 64,
        align = "RIGHT",
        text = function(r)
            local m = r.mine
            local s = m.n > 0 and ns.Pct(m.d / m.n) or "-"
            if r.diff > 0 then return "|cff46dc5a" .. s .. "|r" end
            if r.diff < 0 then return "|cffeb5046" .. s .. "|r" end
            return s
        end,
        sort = function(r) return r.pv or 1 end,
    }),
    -- known drops (Known.lua): no counts
    -- not "known": page tables are shared by column set name, the item page's "known" lists sources
    knownItems = {
        {
            key = "name",
            title = L["Item"],
            w = 260,
            text = function(r) return ns.ItemName(r.itemId, true) end,
            sort = function(r) return Lk.LowerName(r.itemId) end,
            icon = function(r) return ns.ItemIcon(r.itemId) end,
            marks = function(r) return ns.ItemQuality(r.itemId) end,
        },
        {
            key = "value",
            title = L["Value"],
            w = 80,
            align = "RIGHT",
            text = function(r)
                local v = ns.Prices.UnitValue(r.itemId)
                return v and v > 0 and ns.CoinShort(v) or "-"
            end,
            sort = function(r) return ns.Prices.UnitValue(r.itemId) or 0 end,
        },
    },
}

local function N(n) return n and n > 0 and tostring(n) or "0" end

local ROLE_LABEL = {
    vendor = L["Vendor"],
    trainer = L["Trainer"],
    quest = L["Quest giver"],
    taxi = L["Flight master"],
    banker = L["Banker"],
}
local REACTION = {
    hostile = "|cffff4040" .. L["hostile"] .. "|r",
    neutral = "|cffffff40" .. L["neutral"] .. "|r",
    friendly = "|cff40ff40" .. L["friendly"] .. "|r",
}

-- "Elwynn Forest 80%, Westfall 20%": the three busiest zones of a source.
function R.ZoneLine(zones)
    local z = {}
    for i, zone in ipairs(zones) do
        if i > 3 then break end
        z[#z + 1] = zone.name .. " " .. (ns.Pct(zone.share):gsub("%.%d%%", "%%"))
    end
    return table.concat(z, ", ")
end

function R.Header(key, layer)
    local m = Lk.SourceModel(key, layer)
    local sub = { ns.KIND_LABEL[m.kind] or tostring(m.kind) }
    local roles = {}
    for role in pairs(m.roles or {}) do
        local label = ROLE_LABEL[role]
        if role == "trainer" and ns.Trainers then label = ns.Trainers.Label(ns.Trainers.Get(key)) end
        if label then roles[#roles + 1] = label end
    end
    table.sort(roles)
    if #roles > 0 then sub[1] = table.concat(roles, ", ") end
    local ctype = m.info and ns.Npcs.TypeName(m.info.ct)
    if ctype then sub[#sub + 1] = ctype end
    if m.reaction then sub[#sub + 1] = REACTION[m.reaction] end
    local lvl = P.LevelText(m)
    if lvl ~= "" then sub[#sub + 1] = L["Level"] .. " " .. lvl end
    sub[#sub + 1] = "#" .. tostring(key)
    if m.zones[1] then sub[#sub + 1] = R.ZoneLine(m.zones) end
    local info = {}
    local s = m.summary
    local base = m.kind == "mob" and L["corpses looted"] or L["attempts"]
    if s.n > 0 then
        local line = string.format("%d %s", s.n, base)
        local per = ns.Report.PerKillText(key, m.kind)
        if per then line = line .. "  ·  " .. per end
        info[#info + 1] = line
    else
        info[#info + 1] = L["no data yet"]
    end
    local pers = m.personal
    if pers then
        if m.kind == "mob" then
            info[#info + 1] = string.format(
                L["You: %s kills, %s looted, %s empty, %s not looted"],
                N(pers.kills),
                N(pers.lb),
                N(pers.ek),
                N(pers.ul)
            )
        else
            info[#info + 1] = string.format(L["You: %s attempts, %s failed"], N(pers.attempts), N(pers.fails))
        end
    end
    local coin = m.coin
    if coin.mine.n >= 20 and coin.others.n >= 20 then
        info[#info] = (info[#info] or "")
            .. string.format(
                "  ·  %s %s / %s %s",
                L["coin you"],
                ns.Coin(coin.mine.m / coin.mine.n),
                L["community"],
                ns.Coin(coin.others.m / coin.others.n)
            )
    end
    local h = {
        icon = P.KIND_ICON[m.kind] or "Interface\\Icons\\INV_Misc_QuestionMark",
        npc = m.npcId,
        cls = m.npcId and (m.cls or Lk.CreatureClass(key)),
        title = tostring(m.name),
        sub = table.concat(sub, " · "),
        info = table.concat(info, "\n"),
    }
    -- disenchanted, milled, prospected or opened item: its icon, tooltip and page
    local input = Lk.InputItem(key)
    if input then
        h.icon = ns.ItemIcon(input) or h.icon
        h.link = "item:" .. input
        h.open = { type = "item", id = input }
        h.quality = ns.ItemQuality(input)
    end
    return h
end

function R.Actions(key)
    local list = {
        {
            label = L["Show on map"],
            width = 104,
            fn = function()
                if ns.MapPins and ns.MapPins.ShowSource then ns.MapPins.ShowSource(key, true) end
            end,
        },
        { label = L["Waypoint"], width = 84, fn = function() ns.Nav.GotoSource(key) end },
    }
    local zone = Lk.Zones(key, 1)[1]
    if zone then
        list[#list + 1] = {
            label = L["Zone"],
            width = 70,
            fn = function() P.Show({ type = "zone", id = zone.map }) end,
        }
    end
    list[#list + 1] = {
        label = L["Post to chat"],
        width = 100,
        -- the drop picked in the table
        fn = function()
            local r = P.SelectedRow()
            if r and type(r.itemId) == "number" and not r.extra then
                ns.Luck.Post(ns.Luck.ChatRate(r.itemId, r.key))
            else
                ns.Print(L["select an item first"])
            end
        end,
    }
    if ns.WEB_BASE and ns.WebLink then
        list[#list + 1] = { label = L["Web link"], width = 80, fn = function() ns.WebLink("source", key) end }
    end
    return list
end

-- What the source is known to give and nobody recorded yet (Known.lua), after the drops (tabs[1], when there is
-- a drop tab) or in place of an empty one.
function R.AddKnownTab(tabs, m)
    if not m.known then return end
    local tab = { id = "known", label = L["Known drops"], count = #m.known, table = "knownItems", rows = m.known }
    if #m.items == 0 then
        tabs[1] = tab
    else
        table.insert(tabs, 2, tab)
    end
end

function R.Tabs(key, layer)
    local m = Lk.SourceModel(key, layer)
    local tabs = {
        {
            id = "drops",
            label = L["Drops"],
            count = #m.items,
            table = "items",
            rows = m.items,
            empty = layer == "mine" and L["You have no loot from this source yet."] or L["No loot recorded yet."],
        },
    }
    R.AddKnownTab(tabs, m)
    for _, rel in ipairs(m.related) do
        local rm = Lk.SourceModel(rel.key, layer)
        tabs[#tabs + 1] = {
            id = "rel:" .. tostring(rel.key),
            label = ns.KIND_LABEL[rel.kind] or tostring(rel.kind),
            count = #rm.items,
            table = "items",
            rows = rm.items,
        }
    end
    if ns.SourceTabs then
        for _, t in ipairs(ns.SourceTabs(key, layer)) do
            tabs[#tabs + 1] = t
        end
    end
    if #m.diffs > 0 then
        tabs[#tabs + 1] = { id = "diffs", label = L["Differences"], count = #m.diffs, table = "diffs", rows = m.diffs }
    end
    -- only with positions: instance zones (no coordinates) have nothing to plot
    if next(ns.Store.Spawns(key)) then tabs[#tabs + 1] = { id = "map", label = L["Map"], custom = "map" } end
    if m.npcId then tabs[#tabs + 1] = { id = "model", label = L["Model"], custom = "model" } end
    return tabs
end

local function When(t)
    if not t then return "-" end
    local ago = ns.time() - t
    local text = ns.date("%Y-%m-%d %H:%M", t)
    if ago < 3600 then return text .. " (" .. string.format(L["%d min ago"], math.floor(ago / 60)) .. ")" end
    if ago < 86400 * 2 then return text .. " (" .. string.format(L["%d h ago"], math.floor(ago / 3600)) .. ")" end
    return text .. " (" .. string.format(L["%d days ago"], math.floor(ago / 86400)) .. ")"
end

-- every role, also gossip (NPCs that only talk); zone pages use it too
local ROLE_NAMES = { gossip = L["Gossip"] }
for role, label in pairs(ROLE_LABEL) do
    ROLE_NAMES[role] = label
end
R.ROLE_NAMES = ROLE_NAMES

-- Zones as entries that open the zone page.
local function ZoneEntries(zones, value)
    local rows = {}
    for _, z in ipairs(zones) do
        rows[#rows + 1] = { entry = true, name = z.name, value = value(z), open = { type = "zone", id = z.map } }
    end
    return rows
end

-- What the NPC is: type, family, level, classification, reaction, roles, zones (overview).
function R.NpcFacts(key)
    local m = Lk.SourceModel(key, "all")
    local info = m.info or {}
    local rows = {}
    local function row(label, value)
        if value and value ~= "" then rows[#rows + 1] = { label = label, value = value } end
    end
    row(L["Creature type"], ns.Npcs.TypeName(info.ct))
    row(L["Family"], ns.Npcs.FamilyName(info.cf))
    row(L["Level"], P.LevelText({ lmin = m.lmin, lmax = m.lmax }))
    row(L["Classification"], m.cls and (L[m.cls] or m.cls) or L["normal"])
    row(L["Reaction"], m.reaction and REACTION[m.reaction])
    local roles = {}
    for role in pairs(info.f or {}) do
        roles[#roles + 1] = ROLE_NAMES[role] or role
    end
    table.sort(roles)
    row(L["Roles"], table.concat(roles, ", "))
    local n = 0
    for _ in pairs(info.ab or {}) do
        n = n + 1
    end
    if n > 0 then row(L["Abilities"], tostring(n)) end
    local sections = { { title = L["NPC"], rows = rows } }
    if m.zones[1] then
        local zones = ZoneEntries(m.zones, function(z) return ns.Pct(z.share) end)
        sections[#sections + 1] = { title = L["Zones"], rows = zones }
    end
    return { sections = sections }
end

-- A rare mob: when it was last seen (by the player, by anyone), where, and where it was killed.
function R.RareFacts(key)
    local m = Lk.SourceModel(key, "all")
    local info = m.info or {}
    local rows = {
        { label = L["Last seen by you"], value = When(info.ownSeen) },
        { label = L["Last seen"], value = When(info.ls) },
    }
    local seen = {}
    for map, n in pairs(info.rz or {}) do
        seen[#seen + 1] = { map = map, name = ns.MapName(map), n = n }
    end
    table.sort(seen, function(a, b) return a.n > b.n end)
    local sections = { { title = L["Rare spawn"], rows = rows } }
    if seen[1] then
        sections[#sections + 1] =
            { title = L["Seen in"], rows = ZoneEntries(seen, function(z) return string.format(L["%d times"], z.n) end) }
    end
    if m.zones[1] then
        sections[#sections + 1] =
            { title = L["Spawn spots"], rows = ZoneEntries(m.zones, function(z) return ns.Pct(z.share) end) }
        table.insert(
            sections[#sections].rows,
            { note = L["Spots where it was killed or talked to; the Map tab shows them."] }
        )
    end
    return { sections = sections }
end

-- Left page while no row is selected: worth and counts, what the NPC is, where a rare was seen.
function R.Overview(key)
    local sections = ns.Report.SourceFacts(key, true).sections
    local function add(facts)
        for _, section in ipairs(facts.sections) do
            sections[#sections + 1] = section
        end
    end
    local m = Lk.SourceModel(key, "all")
    if type(key) == "number" and m.info then
        add(R.NpcFacts(key))
        if Lk.RARE[m.cls] then add(R.RareFacts(key)) end
    end
    return { key = key, sections = sections }
end

function R.Select(r)
    if not r then return P.Overview() end
    if r.extra then
        if ns.PageExtra and ns.PageExtra.Select then return ns.PageExtra.Select(r) end
    end
    if r.known then return ns.Details.Show(ns.Report.ItemFacts(r.itemId)) end
    P.Analysis(r, {
        title = ns.ItemName(r.itemId, true),
        kind = tostring(r.name),
        openType = "item",
        openId = r.itemId,
        openLabel = L["Open item"],
    })
end

function R.Open(r)
    if r.openType then return P.Show({ type = r.openType, id = r.openId }) end
    -- extra rows (vendors, trainers, quests, ...) open only what they name; their itemId is no item
    if r.extra then return false end
    P.Show({ type = "item", id = r.itemId })
end

function R.RowTooltip(tt, r)
    if r.extra then return ns.PageExtra.Tooltip(tt, r) end
    if r.itemId then tt:SetHyperlink("item:" .. r.itemId) end
end

R.Custom = {}

-- Zones of the source in one line, below it its busiest map across the page with the map's art and an
-- icon per spot (as on the world map; "Show on map" above opens that).
local MARKER_PX, ZONE_LINE_H = 18, 22
function R.Custom.map(parent)
    local fr = CreateFrame("Frame", nil, parent)
    fr:SetAllPoints(parent)
    fr.zones = W.Text(fr, "bodyLarge")
    fr.zones:SetPoint("TOPLEFT", 4, -4)
    fr.zones:SetWidth(P.CONTENT_W - 8)
    fr.zones:SetJustifyH("LEFT")
    fr.plot = CreateFrame("Frame", nil, fr)
    fr.plot:SetPoint("TOPLEFT", 0, -ZONE_LINE_H)
    if fr.plot.SetClipsChildren then fr.plot:SetClipsChildren(true) end
    fr.plot.bg = fr.plot:CreateTexture(nil, "BACKGROUND")
    fr.plot.bg:SetAllPoints()
    W.Color(fr.plot.bg, 0.08, 0.1, 0.12, 0.95)
    fr.markers = {}
    function fr:Update(key)
        local zones = Lk.Zones(key, 10)
        self.zones:SetText(R.ZoneLine(zones))
        local top = zones[1]
        local Pins = ns.MapPins
        local aspect = top and Pins.MapAspect(top.map) or 1.5
        -- the page's width, unless the map would be taller than the room below the zone line
        local w = P.CONTENT_W
        local room = (parent:GetHeight() or 0) - ZONE_LINE_H
        if room > 100 and w / aspect > room then w = room * aspect end
        local h = w / aspect
        self.plot:SetSize(w, h)
        local art = top and Pins.DrawMapArt(self.plot, top.map, w, h)
        self.plot.bg:SetShown(not art)
        local markers = top and Pins.Markers(top.map, { key = key }, nil, MARKER_PX / w, aspect) or {}
        local maxW = markers[1] and markers[1].weight or 1
        for i, m in ipairs(markers) do
            self.markers[i] = self.markers[i] or Pins.NewMarker(self.plot)
            Pins.ShowMarker(self.markers[i], m, Pins.MarkerSize(MARKER_PX, m.weight, maxW), m.x * w, m.y * h)
        end
        for i = #markers + 1, #self.markers do
            self.markers[i]:Hide()
        end
    end
    return fr
end

-- The NPC's 3D model; drag to turn it. A creature the client does not know yet is asked for and shown
-- once it has loaded ("Loading..." until then).
local MODEL_HINT = {
    loaded = L["Drag to turn."],
    unknown = L["The game has not loaded this creature. Meet it once or try again later."],
}
function R.Custom.model(parent)
    local fr = CreateFrame("Frame", nil, parent)
    fr:SetAllPoints(parent)
    fr.model = CreateFrame("PlayerModel", nil, fr)
    fr.model:SetSize(300, 300)
    fr.model:SetPoint("TOP", 0, -4)
    fr.model:EnableMouse(true)
    fr.facing = 0
    fr.model:SetScript("OnMouseDown", function(self) self.dragX = GetCursorPosition and GetCursorPosition() or nil end)
    fr.model:SetScript("OnMouseUp", function(self) self.dragX = nil end)
    fr.model:SetScript("OnUpdate", function(self)
        if not self.dragX or not GetCursorPosition then return end
        local x = GetCursorPosition()
        fr.facing = fr.facing + (x - self.dragX) * 0.02
        self.dragX = x
        if self.SetFacing then self:SetFacing(fr.facing) end
    end)
    fr.model.dragX = false
    fr.hint = W.Text(fr, "muted")
    fr.hint:SetPoint("TOP", fr.model, "BOTTOM", 0, -4)
    fr.loading = W.Text(fr, "mutedLarge")
    fr.loading:SetPoint("CENTER", fr.model, "CENTER", 0, 0)
    fr.loading:SetText(L["Loading..."])
    fr.npc = false
    function fr:Update(key)
        local npc = Lk.NpcId(key)
        if not (npc and self.model.SetCreature) then return end
        if self.npc ~= npc then self.facing = 0 end
        self.npc = npc
        ns.Portraits.ShowCreature(self.model, npc, function(state)
            self.loading:SetShown(state == "loading")
            self.hint:SetText(MODEL_HINT[state] or "")
            if state == "loaded" and self.model.SetFacing then self.model:SetFacing(self.facing) end
        end)
    end
    return fr
end

P.Register("source", R)
ns.PageSource = R

-- ---------------------------------------------------------------- compare page

-- Every (source, item) pair where the player's own rate differs significantly from everyone else's.
-- It is one of the page tabs of My Codex (UI/PageKPI.lua).
local CMP = {}

local function PctOf(side) return side.n > 0 and ns.Pct(side.d / side.n) or "-" end

CMP.Columns = {
    cmp = {
        {
            key = "name",
            title = L["Item"],
            w = 160,
            text = function(r) return ns.ItemName(r.itemId, true) end,
            sort = function(r) return Lk.LowerName(r.itemId) end,
            icon = function(r) return ns.ItemIcon(r.itemId) end,
            marks = function(r) return ns.ItemQuality(r.itemId) end,
        },
        {
            key = "source",
            title = L["Source"],
            w = 130,
            text = function(r) return tostring(r.name) end,
            sort = function(r) return tostring(r.name):lower() end,
            icon = function(r) return P.SourceIcon(r.key, r.kind) end,
            marks = function(r) return P.SourceMarks(r, r.key) end,
            portraits = true,
        },
        P.BarColumn(70),
        {
            key = "you",
            title = L["You"],
            w = 54,
            align = "RIGHT",
            text = function(r)
                local s = PctOf(r.mine)
                return (r.diff > 0 and "|cff46dc5a" or "|cffeb5046") .. s .. "|r"
            end,
            sort = function(r) return r.mine.n > 0 and r.mine.d / r.mine.n or 0 end,
        },
        {
            key = "others",
            title = L["Others"],
            w = 54,
            align = "RIGHT",
            text = function(r) return PctOf(r.others) end,
            sort = function(r) return r.others.n > 0 and r.others.d / r.others.n or 0 end,
        },
    },
}

function CMP.Header()
    return {
        icon = "Interface\\Icons\\INV_Misc_Spyglass_02",
        title = L["Your data vs everyone else's"],
        sub = string.format(
            L["Pairs with at least %d observations on both sides and a difference that is very unlikely to be chance (p < %s)."],
            ns.Stats.DIFF_MIN_N,
            tostring(ns.Stats.DIFF_P)
        ),
        info = L["Green: you get it more often, red: less often. Large differences can mean a changed loot table on this server or a mistake in how a loot window was attributed."],
    }
end

function CMP.Tabs()
    local list = Lk.Differences(200)
    local tabs = ns.PageKPI.LinkTabs()
    tabs[#tabs + 1] = {
        id = "diffs",
        label = L["Differences"],
        count = #list,
        table = "cmp",
        rows = list,
        empty = L["no significant differences between your data and everyone else's"],
        default = true,
    }
    return tabs
end

function CMP.Select(r)
    if not r then return P.Analysis(nil) end
    P.Analysis(r, {
        title = ns.ItemName(r.itemId, true),
        kind = tostring(r.name),
        openType = "item",
        openId = r.itemId,
        openLabel = L["Open item"],
    })
end

function CMP.Open(r) P.Show({ type = "source", id = r.key }) end
CMP.RowTooltip = function(tt, r) tt:SetHyperlink("item:" .. r.itemId) end

P.Register("compare", CMP)

return R
