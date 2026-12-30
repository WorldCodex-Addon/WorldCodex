local _, ns = ...

-- KPI page of the WorldCodex window: the player's progress, measured by Progress.lua. The heading shows
-- the Codex level and title with an XP bar; page tabs:
--   Overview      Codex rank, this week's challenges, what is new for the community, recent
--                 achievements; the right page shows what is almost reached, the activity and records
--   Codex         per category: yours, the community's, new for the community, your share and rank
--   Achievements  every achievement with its tiers and the progress towards the next one
--   Records       personal bests (rarest find, most valuable loot, busiest day, streak, farming sessions)
--   Developer     the developer KPIs of KPI.lua (value, target, gauge, status, chart), built when the
--                 tab is first shown
-- Measuring walks the own data, so the page refreshes only on open and with the Refresh button.
local L = ns.L
local W, C, P, D = ns.Widgets, ns.Charts, ns.Page, ns.Details
local G = ns.Progress
local K = ns.KPI

local R = { live = false, noLayers = true, sticky = true, Custom = {} }
local stats
local codexRows, achRows, recRows = {}, {}, {}

local CHECK_ICON = "Interface\\RaidFrame\\ReadyCheck-Ready"
local WEEK_ICON = "Interface\\Icons\\Spell_Nature_TimeStop"
local BOTH = { 150, 100, 35 }

local function Swatch(c)
    return string.format("|TInterface\\Buttons\\WHITE8X8:10:10:0:0:8:8:0:8:0:8:%d:%d:%d|t", c[1], c[2], c[3])
end

local function Date(t) return t and ns.date("%Y-%m-%d", t) or "" end

local function Muted(text) return "|cff888888" .. text .. "|r" end

local function ItemIconPath(id) return id and ns.ItemIcon(id) or nil end

-- ---------------------------------------------------------------- rows

local function CodexRows(s)
    local rows = {}
    for _, cat in ipairs(G.CATS) do
        local own, new, all = s.own[cat.id], s.new[cat.id], s.total[cat.id]
        local comm = s.comm and s.comm[cat.id]
        local others
        if comm then
            if cat.total then
                -- kills: the community sums include the player's upload
                others = math.max(0, comm - s.uploaded)
            else
                others = math.max(0, comm - (own - new))
            end
        end
        local rank, players, top = G.Rank(own, cat.id)
        rows[#rows + 1] = {
            kind = "codex",
            id = cat.id,
            cat = cat,
            name = cat.label,
            icon = cat.icon,
            own = own,
            new = new,
            comm = comm,
            all = all,
            others = others,
            share = all > 0 and own / all or nil,
            rank = rank,
            players = players,
            top = top,
        }
    end
    return rows
end

local function AchRows(s)
    local rows = {}
    for _, def in ipairs(G.ACH) do
        if G.Visible(def) then
            local st = G.State(def, s)
            rows[#rows + 1] = {
                kind = "ach",
                id = def.id,
                def = def,
                st = st,
                name = G.TierName(def, st.tier),
                icon = def.icon,
            }
        end
    end
    return rows
end

local function SessionLabel(r) return ns.date("%Y-%m-%d %H:%M", r.start or r.t) end

local function RecordRows(s)
    local R0 = G.Records()
    local rows = {}
    local function add(r)
        r.kind = "rec"
        r.valueText = r.valueText or "-"
        r.detail = r.detail or ""
        rows[#rows + 1] = r
    end
    local rare = R0.rare
    add({
        id = "rare",
        name = L["Rarest find"],
        icon = rare and ItemIconPath(rare.item) or "Interface\\Icons\\INV_Misc_Gift_01",
        desc = L["The item with the lowest drop chance you looted (the chance when you found it, from at least 30 observations)."],
        valueText = rare and G.Format({ fmt = "pct" }, rare.p),
        sortValue = rare and -rare.p,
        detail = rare and ns.ItemName(rare.item, true),
        when = rare and rare.t,
        itemId = rare and rare.item,
        key = rare and rare.key,
    })
    local loot = R0.loot
    add({
        id = "loot",
        name = L["Most valuable loot"],
        icon = loot and ItemIconPath(loot.item) or "Interface\\Icons\\INV_Misc_Coin_01",
        desc = L["The most valuable single loot: auction value (else vendor price) times the stack, when you looted it."],
        valueText = loot and ns.CoinShort(loot.v),
        sortValue = loot and loot.v,
        detail = loot and (loot.q > 1 and (loot.q .. "x ") or "") .. ns.ItemName(loot.item, true),
        when = loot and loot.t,
        itemId = loot and loot.item,
        key = loot and loot.key,
    })
    local day = R0.day
    add({
        id = "day",
        name = L["Busiest day"],
        icon = "Interface\\Icons\\INV_Misc_Note_01",
        desc = L["The day with the most kills and gathering attempts."],
        valueText = day and G.Num(day.v),
        sortValue = day and day.v,
        detail = day and L["kills and attempts"],
        when = day and day.day * 86400 + 43200, -- noon UTC: the same date almost everywhere
        activity = true,
    })
    add({
        id = "streak",
        name = L["Longest streak"],
        icon = "Interface\\Icons\\INV_Misc_PocketWatch_01",
        desc = L["Most days in a row with recorded data."],
        valueText = s.longest > 0 and string.format(L["%d days"], s.longest),
        sortValue = s.longest,
        detail = string.format(L["now: %d days"], s.streak),
        activity = true,
    })
    add({
        id = "coin",
        name = L["Coin looted"],
        icon = "Interface\\Icons\\Racial_Dwarf_FindTreasure",
        desc = L["All the coin you looted from corpses, chests and containers."],
        valueText = s.coin > 0 and ns.CoinShort(s.coin),
        sortValue = s.coin,
    })
    -- the own luck with uncommon or better items (Luck.lua)
    local luck = ns.Luck.Overall()
    local function Luck(row, l, share)
        if l then
            row.icon = ItemIconPath(l.itemId) or row.icon
            row.valueText, row.sortValue = ns.Luck.Whole(share), share
            row.detail = string.format("%s (%d/%d)", ns.ItemName(l.itemId, true), l.d, l.n)
            row.itemId, row.key = l.itemId, l.key
        end
        add(row)
    end
    local top, dry = luck.luckiest, luck.driest
    Luck({
        id = "lucky",
        name = L["Luckiest find"],
        icon = "Interface\\Icons\\INV_Misc_Coin_16",
        desc = L["The uncommon or better item where you beat the most players: the share of players with fewer drops after as many attempts."],
    }, top, top and top.pct)
    Luck({
        id = "dry",
        name = L["Unluckiest streak"],
        icon = "Interface\\Icons\\INV_Misc_Bone_HumanSkull_01",
        desc = L["The uncommon or better item that keeps you waiting: the share of players who would have it by now."],
    }, dry, dry and dry.dry)
    add({
        id = "luck",
        name = L["Your luck"],
        icon = "Interface\\Icons\\INV_Misc_Dice_01",
        desc = L["Your drops of uncommon or better items against what everyone else's rates would give for as many attempts."],
        valueText = luck.pairs > 0 and string.format("%d / %.1f", luck.d, luck.expected),
        sortValue = luck.expected > 0 and luck.d / luck.expected or nil,
        detail = luck.pairs > 0 and L["drops / expected"],
    })
    if ns.FarmingOn() then
        local function Session(id, name, icon, desc, rec, text)
            add({
                id = id,
                name = name,
                icon = icon,
                desc = desc,
                valueText = rec and text(rec.v),
                sortValue = rec and rec.v,
                detail = rec and rec.secs and ns.Duration(rec.secs / 60),
                when = rec and (rec.start or rec.t),
                session = id,
            })
        end
        Session(
            "gph",
            L["Best gold per hour"],
            "Interface\\Icons\\INV_Misc_Coin_04",
            L["The farming session with the most item value and coin per hour (sessions of 15 minutes or more)."],
            R0.gph,
            function(v) return ns.CoinShort(v) end
        )
        Session(
            "sval",
            L["Most valuable session"],
            "Interface\\Icons\\INV_Misc_Coin_02",
            L["The farming session with the most item value and coin."],
            R0.sval,
            function(v) return ns.CoinShort(v) end
        )
        Session(
            "skills",
            L["Most kills in a session"],
            "Interface\\Icons\\Ability_Tracking",
            L["The farming session with the most kills."],
            R0.skills,
            function(v) return G.Num(v) end
        )
        Session(
            "slen",
            L["Longest session"],
            "Interface\\Icons\\INV_Misc_PocketWatch_01",
            L["The longest farming session."],
            R0.slen,
            function(v) return ns.Duration(v / 60) end
        )
        local goal = R0.goal
        add({
            id = "goals",
            name = L["Goals reached"],
            icon = "Interface\\Icons\\Ability_Hunter_SniperShot",
            desc = L["Farming goals you reached, and the fastest one from setting it to reaching it."],
            valueText = G.Num(s.goals),
            sortValue = s.goals,
            detail = goal and string.format(L["fastest: %s"], ns.Duration(goal.v / 60)),
            when = goal and goal.t,
            itemId = goal and goal.item,
        })
    end
    return rows
end

local function DevRows()
    local rows = K.Rows()
    for _, r in ipairs(rows) do
        r.kind = "dev"
    end
    return rows
end

-- ---------------------------------------------------------------- columns

local function StatusColor(ok)
    if ok == nil then return K.INK end
    return ok and K.GOOD or K.BAD
end

local function StatusText(ok)
    if ok == nil then return "|cff8c7d64-|r" end
    return ok and ("|cff2a7a2e" .. L["met"] .. "|r") or ("|cffa8321e" .. L["missed"] .. "|r")
end

local function GaugeColumn(key, w, get)
    return {
        key = key,
        title = "",
        w = w,
        create = function(row, width, height) return C.Gauge(row, width, math.max(6, height - 12)) end,
        render = function(g, r)
            local v, max, color = get(r)
            g:Set(v, max, nil, color)
        end,
        sort = function(r)
            local v, max = get(r)
            return (v and max and max > 0) and v / max or -1
        end,
    }
end

local function AchProgressText(r)
    local st = r.st
    if not st.next then return L["complete"] end
    return G.Format(r.def, st.value) .. " / " .. G.Format(r.def, st.next)
end

R.Columns = {
    codex = {
        {
            key = "name",
            title = L["Category"],
            w = 140,
            icon = function(r) return r.icon end,
            text = function(r) return r.name end,
            sort = function(r) return r.name:lower() end,
        },
        { key = "own", title = L["Yours"], w = 60, align = "RIGHT", text = function(r) return G.Num(r.own) end },
        {
            key = "comm",
            title = L["Community"],
            w = 76,
            align = "RIGHT",
            text = function(r) return r.comm and G.Num(r.comm) or "-" end,
            sort = function(r) return r.comm or -1 end,
        },
        { key = "all", title = L["Total"], w = 70, align = "RIGHT", text = function(r) return G.Num(r.all) end },
        {
            key = "new",
            title = L["New"],
            w = 56,
            align = "RIGHT",
            text = function(r)
                if not r.comm then return "-" end
                if r.new > 0 then return "|cff46dc5a+" .. G.Num(r.new) .. "|r" end
                return "0"
            end,
        },
        {
            key = "share",
            title = L["Share"],
            w = 52,
            align = "RIGHT",
            text = function(r) return r.share and ns.Pct(r.share) or "-" end,
            sort = function(r) return r.share or -1 end,
        },
        GaugeColumn("shareBar", 60, function(r) return r.share, 1, C.LAYER_COLOR.me end),
        {
            key = "rank",
            title = L["Rank"],
            w = 50,
            align = "RIGHT",
            text = function(r) return r.rank and string.format("%d/%d", r.rank, r.players) or "-" end,
            sort = function(r) return r.rank and -r.rank or -1e9 end,
        },
    },
    ach = {
        {
            key = "name",
            title = L["Achievement"],
            w = 170,
            icon = function(r) return r.icon end,
            text = function(r) return r.st.tier > 0 and r.name or Muted(r.name) end,
            sort = function(r) return r.name:lower() end,
        },
        GaugeColumn("progress", 96, function(r) return r.st.frac, 1, r.st.next and K.INK or K.GOOD end),
        {
            key = "value",
            title = L["Progress"],
            w = 110,
            align = "RIGHT",
            text = AchProgressText,
            sort = function(r) return r.st.frac end,
        },
        {
            key = "tier",
            title = L["Tier"],
            w = 46,
            align = "RIGHT",
            text = function(r) return string.format("%d/%d", r.st.tier, #r.def.tiers) end,
            sort = function(r) return r.st.tier / #r.def.tiers end,
        },
        {
            key = "last",
            title = L["Earned"],
            w = 84,
            align = "RIGHT",
            text = function(r) return Date(r.st.last) end,
            sort = function(r) return r.st.last or 0 end,
        },
    },
    records = {
        {
            key = "name",
            title = L["Record"],
            w = 170,
            icon = function(r) return r.icon end,
            text = function(r) return r.name end,
            sort = function(r) return r.name:lower() end,
        },
        {
            key = "valueText",
            title = L["Value"],
            w = 96,
            align = "RIGHT",
            text = function(r) return r.valueText end,
            sort = function(r) return r.sortValue or -1 end,
        },
        { key = "detail", title = "", w = 170, text = function(r) return r.detail end },
        {
            key = "when",
            title = L["When"],
            w = 84,
            align = "RIGHT",
            text = function(r) return Date(r.when) end,
            sort = function(r) return r.when or 0 end,
        },
    },
    kpi = {
        { key = "id", title = "#", w = 22, align = "RIGHT", text = function(r) return tostring(r.id) end },
        {
            key = "name",
            title = L["KPI"],
            w = 150,
            text = function(r) return r.name end,
            sort = function(r) return r.name:lower() end,
        },
        {
            key = "valueText",
            title = L["Value"],
            w = 80,
            align = "RIGHT",
            text = function(r) return r.valueText end,
            sort = function(r) return r.gauge and r.gauge[1] or -1 end,
        },
        { key = "targetText", title = L["Target"], w = 90, text = function(r) return r.targetText end },
        {
            key = "gauge",
            title = "",
            w = 110,
            create = function(row, width, height) return C.Gauge(row, width, math.max(6, height - 8)) end,
            render = function(g, r)
                g:Set(r.gauge and r.gauge[1], r.gauge and r.gauge[2], r.gauge and r.gauge[3], StatusColor(r.ok))
            end,
            sort = function(r) return r.gauge and r.gauge[1] and r.gauge[2] and r.gauge[1] / r.gauge[2] or -1 end,
        },
        {
            key = "ok",
            title = L["Status"],
            w = 56,
            text = function(r) return StatusText(r.ok) end,
            sort = function(r)
                if r.ok == nil then return 1 end
                return r.ok and 2 or 0
            end,
        },
    },
}

ns.On("KPI_MEASURED", function()
    local list = P.List()
    if P.IsShown() and list and list.type == "kpi" and P.Sides.left.tab == "dev" then P.RefreshList() end
end)

function R.KeyOf(r) return tostring(r.kind or "dev") .. ":" .. tostring(r.id) end

-- ---------------------------------------------------------------- heading, XP bar, tabs

local XP_W, XP_TEXT_W = 230, 190
local xpBar

local function XpTooltip(self)
    if not GameTooltip or not stats then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    GameTooltip:AddLine(L["Where your XP comes from"], 1, 1, 1)
    for _, cat in ipairs(G.CATS) do
        local n = stats.own[cat.id]
        if n > 0 then
            GameTooltip:AddDoubleLine(
                string.format("%s (%s x %d)", cat.label, G.Num(n), cat.xp),
                G.Num(n * cat.xp),
                0.8,
                0.8,
                0.8,
                1,
                1,
                1
            )
        end
    end
    GameTooltip:Show()
end

local function XpBar()
    if xpBar then return xpBar end
    local f = CreateFrame("Frame", nil, P.Frame().pageLayer)
    f:SetSize(XP_W + 8 + XP_TEXT_W, 22)
    f.flowWidth = XP_W + 8 + XP_TEXT_W
    f.gauge = C.Gauge(f, XP_W, 10)
    f.gauge:SetPoint("LEFT", f, "LEFT", 0, 0)
    f.text = W.Text(f, "muted")
    f.text:SetPoint("LEFT", f.gauge, "RIGHT", 8, 0)
    f.text:SetWidth(XP_TEXT_W)
    f.text:SetWordWrap(false)
    f:EnableMouse(true)
    f:SetScript("OnEnter", XpTooltip)
    f:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
    xpBar = f
    return f
end

local function LevelProgress(s)
    local from, to = G.XpFor(s.level), G.XpFor(s.level + 1)
    return s.xp - from, to - from, to - s.xp
end

function R.Prepare()
    stats = G.Check()
    codexRows = CodexRows(stats)
    achRows = AchRows(stats)
    recRows = RecordRows(stats)
end

function R.Header()
    local s = stats
    local title = G.Title(s.level)
    local sub = string.format(L["%s XP · %s achievement points"], G.Num(s.xp), G.Num(s.points))
    local rank, total = G.Rank(s.xp)
    if rank then sub = sub .. " · " .. string.format(L["rank %d of %d contributors"], rank, total) end
    return {
        icon = title.icon,
        title = string.format(L["Level %d · %s"], s.level, title.name),
        sub = sub,
        info = L["Everything you record gives experience: items, creatures, quests, vendors, trainers, recipes, NPCs and every kill. Compare yourself with the community, collect achievements and beat your records."],
    }
end

function R.Actions()
    local bar = XpBar()
    local into, need, left = LevelProgress(stats)
    bar.gauge:Set(into, need, nil, K.GOOD)
    bar.text:SetText(W.Ink(string.format(L["%s XP to level %d"], G.Num(left), stats.level + 1)))
    return {
        { widget = bar },
        { label = L["Refresh"], width = 90, fn = function() P.Refresh() end, gap = 12 },
        {
            label = L["Post to chat"],
            width = 100,
            -- the record picked on the Records tab
            fn = function()
                local r = P.SelectedRow()
                if not (r and r.kind == "rec" and r.itemId) then
                    return ns.Print(L["select a record with an item first"])
                end
                ns.Luck.Post(ns.Luck.ChatRecord(r.itemId, r.key))
            end,
        },
    }
end

function R.Tabs()
    return {
        { id = "overview", label = L["Overview"], custom = "overview" },
        { id = "codex", label = L["Codex"], table = "codex", rows = codexRows, keepOffset = true },
        {
            id = "achievements",
            label = L["Achievements"],
            count = stats.tiers,
            table = "ach",
            rows = achRows,
            keepOffset = true,
        },
        { id = "records", label = L["Records"], table = "records", rows = recRows, keepOffset = true },
        { id = "dev", label = L["Developer"], table = "kpi", rows = DevRows, keepOffset = true },
        { id = "diffs", label = L["Differences"], go = { type = "compare", id = "all" } },
    }
end

-- The page tabs of My Codex on the differences page (UI/PageSource.lua): each leads back here.
function R.LinkTabs()
    local tabs = {}
    for _, t in ipairs({
        { "overview", L["Overview"] },
        { "codex", L["Codex"] },
        { "achievements", L["Achievements"] },
        { "records", L["Records"] },
        { "dev", L["Developer"] },
    }) do
        tabs[#tabs + 1] = { id = t[1], label = t[2], go = { type = "kpi", id = "all", tab = t[1] } }
    end
    return tabs
end

-- ---------------------------------------------------------------- overview (left page)

local function NextTitle(level)
    for _, t in ipairs(G.TITLES) do
        if t.level > level then return t end
    end
    return nil
end

local function NewTotal(s)
    local n = 0
    for _, cat in ipairs(G.CATS) do
        if not cat.total then n = n + s.new[cat.id] end
    end
    return n
end

function R.OverviewFacts()
    local s = stats
    local sections = {}
    -- level, title, experience and rank are in the heading and the bar under it
    local rows = {}
    local nextTitle = NextTitle(s.level)
    if nextTitle then
        rows[#rows + 1] = {
            label = L["Next title"],
            value = string.format(L["%s at level %d"], nextTitle.name, nextTitle.level),
        }
    end
    rows[#rows + 1] = {
        label = L["Achievement points"],
        value = string.format("%s / %s", G.Num(s.points), G.Num(s.maxPoints)),
        bar = { s.points, s.maxPoints, color = K.INK },
    }
    sections[#sections + 1] = { title = L["Your Codex rank"], rows = rows }

    local totals = {}
    for _, cat in ipairs(G.CATS) do
        totals[#totals + 1] = {
            label = cat.label,
            value = string.format(L["%s (yours: %s)"], G.Num(s.total[cat.id]), G.Num(s.own[cat.id])),
        }
    end
    local known = 0
    for _ in pairs(ns.Store.AllItemIds()) do
        known = known + 1
    end
    totals[#totals + 1] = { label = L["Known items"], value = G.Num(known) }
    totals[#totals + 1] = {
        note = L["Total: yours, what guild members shared and the community data together, each counted once."],
    }
    totals[#totals + 1] = {
        note = L["Known items: every item with a record, also those only seen at the auction house, at a vendor or in a recipe."],
    }
    sections[#sections + 1] = { title = L["The Codex in numbers"], rows = totals }

    local week = {}
    for _, e in ipairs(s.week or {}) do
        week[#week + 1] = {
            entry = true,
            icon = e.done and CHECK_ICON or WEEK_ICON,
            name = G.ChallengeText(e),
            value = e.done and L["done"] or string.format("%d/%d", e.progress, e.target),
            weak = e.done ~= nil,
            bar = { e.progress, e.target, color = e.done and K.GOOD or K.INK },
        }
    end
    if #week == 0 then week[1] = { note = L["No challenges this week."] } end
    sections[#sections + 1] = {
        title = string.format(L["This week (%s left)"], ns.Age((s.weekEnds or ns.time()) - ns.time())),
        rows = week,
    }

    local new = {}
    if s.community then
        new[#new + 1] = { label = L["Entries"], value = G.Num(NewTotal(s)) }
        new[#new + 1] = { label = L["Kills & attempts"], value = G.Num(s.new.obs) }
        new[#new + 1] = { label = L["Pioneer finds"], value = G.Num(s.pioneer) }
        local firsts = G.Firsts()
        if firsts then
            new[#new + 1] = {
                label = L["First finds confirmed by the website"],
                value = G.Num((firsts.it or 0) + (firsts.cr or 0) + (firsts.np or 0)),
            }
        end
        new[#new + 1] = {
            note = L["What you recorded that the community data does not have yet. Pioneer finds count everything you recorded first; they stay counted when the community catches up."],
        }
    else
        new[#new + 1] = { note = L["No community data to compare with: switched off, or none in this version."] }
    end
    if ns.UPLOAD_URL then
        new[#new + 1] = {
            note = string.format(
                L["Upload your share string from /wcx upload at %s: it goes into the community data that comes with every update of the addon."],
                ns.UPLOAD_URL
            ),
        }
    end
    sections[#sections + 1] = { title = L["New for the community"], rows = new }

    local recent = {}
    for _, def in ipairs(G.ACH) do
        if G.Visible(def) then
            for tier, t in pairs(ns.db.kpi.ach[def.id] or {}) do
                recent[#recent + 1] = { def = def, tier = tier, t = t }
            end
        end
    end
    table.sort(recent, function(a, b)
        if a.t ~= b.t then return a.t > b.t end
        if a.def.id ~= b.def.id then return a.def.id < b.def.id end
        return a.tier > b.tier
    end)
    local earned = {}
    for i = 1, math.min(4, #recent) do
        local e = recent[i]
        earned[i] = {
            entry = true,
            icon = e.def.icon,
            name = G.TierName(e.def, e.tier),
            value = Date(e.t),
            sub = G.TierText(e.def, e.tier),
        }
    end
    if #earned == 0 then
        earned[1] = { note = L["Nothing yet: play a little, the first achievements come quickly."] }
    end
    sections[#sections + 1] = { title = L["Recently earned"], rows = earned }
    return { sections = sections }
end

R.Custom.overview = function(parent)
    local fr = D.Frame(parent, P.CONTENT_W)
    function fr:Update() D.Render(self, R.OverviewFacts()) end
    return fr
end

-- ---------------------------------------------------------------- right page

local function AchEntry(st)
    local def = st.def
    local tier = st.next and st.tier + 1 or st.tier
    return {
        entry = true,
        icon = def.icon,
        name = G.TierName(def, tier),
        value = st.next and (G.Format(def, st.value) .. " / " .. G.Format(def, st.next)) or L["complete"],
        sub = G.TierText(def, tier),
        bar = { st.frac, 1, color = st.next and K.INK or K.GOOD },
    }
end

-- Kills and attempts per day for the last `days` days, today last.
local function ActivityRow(days)
    local today = math.floor(ns.time() / 86400)
    local values = {}
    local act = ns.db.kpi.act
    for i = days - 1, 0, -1 do
        local n = act[today - i] or 0
        values[#values + 1] = { v = n, color = n > 0 and K.GOOD or K.NONE }
    end
    return {
        columns = values,
        height = 44,
        opts = { left = string.format(L["%d days ago"], days - 1), right = L["today"] },
    }
end

function R.SideFacts()
    local s = stats
    local list = {}
    for _, row in ipairs(achRows) do
        if row.st.next and row.st.frac > 0 then list[#list + 1] = row.st end
    end
    table.sort(list, function(a, b)
        if a.frac ~= b.frac then return a.frac > b.frac end
        return a.def.id < b.def.id
    end)
    local almost = {}
    for i = 1, math.min(5, #list) do
        almost[i] = AchEntry(list[i])
    end
    if #almost == 0 then almost[1] = { note = L["Record something to make progress."] } end
    local sections = {
        { title = L["Almost there"], rows = almost },
        { title = L["Kills and attempts per day"], rows = { ActivityRow(14) } },
    }
    local recs = {}
    for _, r in ipairs(recRows) do
        if r.valueText ~= "-" and (r.id == "rare" or r.id == "loot" or r.id == "gph") then
            recs[#recs + 1] = { label = r.name, value = r.valueText }
        end
    end
    recs[#recs + 1] = { label = L["Streak"], value = string.format(L["%d days"], s.streak) }
    sections[#sections + 1] = { title = L["Records"], rows = recs }
    return { sections = sections }
end

local function CodexFacts(r)
    local cat = r.cat
    local sections = {}
    local rows = {
        { label = L["Total in the Codex"], value = G.Num(r.all) },
        { label = L["Yours"], value = G.Num(r.own) },
        { label = L["Community"], value = r.comm and G.Num(r.comm) or "-" },
        {
            label = L["Your share"],
            value = r.share and ns.Pct(r.share) or "-",
            bar = { r.share, 1, color = C.LAYER_COLOR.me },
        },
    }
    if r.comm then
        local me, community = C.LAYER_COLOR.me, C.LAYER_COLOR.community
        if cat.total then
            rows[#rows + 1] = { label = Swatch(me) .. " " .. L["Not uploaded yet"], value = G.Num(r.new) }
            rows[#rows + 1] = { label = Swatch(BOTH) .. " " .. L["Uploaded"], value = G.Num(r.own - r.new) }
            rows[#rows + 1] = { label = Swatch(community) .. " " .. L["Everyone else"], value = G.Num(r.others) }
            rows[#rows + 1] = {
                stack = {
                    { v = r.own - r.new, color = BOTH },
                    { v = r.new, color = me },
                    { v = r.others, color = community },
                },
            }
        else
            rows[#rows + 1] = { label = Swatch(BOTH) .. " " .. L["Known to both"], value = G.Num(r.own - r.new) }
            rows[#rows + 1] = { label = Swatch(me) .. " " .. L["Only you"], value = G.Num(r.new) }
            rows[#rows + 1] = { label = Swatch(community) .. " " .. L["Only the community"], value = G.Num(r.others) }
            rows[#rows + 1] = {
                stack = {
                    { v = r.own - r.new, color = BOTH },
                    { v = r.new, color = me },
                    { v = r.others, color = community },
                },
            }
        end
    else
        rows[#rows + 1] = { note = L["No community data to compare with: switched off, or none in this version."] }
    end
    rows[#rows + 1] = {
        note = L["Total: yours, what guild members shared and the community data together, each counted once."],
    }
    sections[#sections + 1] = { title = L["You and the community"], rows = rows }
    if r.rank then
        sections[#sections + 1] = {
            title = L["Among the contributors"],
            rows = {
                { label = L["Your place"], value = string.format(L["%d of %d"], r.rank, r.players) },
                { label = L["Most of anyone else"], value = G.Num(r.top) },
            },
        }
    end
    local def = G.ACH_BY_ID[G.CAT_ACH[cat.id]]
    if def then
        sections[#sections + 1] = { title = L["Next achievement"], rows = { AchEntry(G.State(def, stats)) } }
    end
    sections[#sections + 1] = {
        title = L["Experience"],
        rows = {
            { label = L["XP per entry"], value = tostring(cat.xp) },
            { label = L["XP from this"], value = G.Num(r.own * cat.xp) },
        },
    }
    return { title = r.name, icon = r.icon, subtitle = cat.tip, sections = sections }
end

local function AchFacts(r)
    local def, st = r.def, r.st
    local tiers = {}
    for i = 1, #def.tiers do
        local t = st.earned[i]
        tiers[#tiers + 1] = {
            entry = true,
            icon = t and CHECK_ICON or nil,
            name = G.TierName(def, i),
            value = t and Date(t) or "-",
            sub = G.TierText(def, i),
            weak = not t,
        }
    end
    local sections = {
        {
            title = L["Progress"],
            rows = {
                { label = L["Now"], value = G.Format(def, st.value) },
                {
                    label = L["Next tier"],
                    value = st.next and G.Format(def, st.next) or L["complete"],
                    bar = { st.frac, 1, color = st.next and K.INK or K.GOOD },
                },
                {
                    label = L["Points"],
                    value = string.format("%d / %d", st.tier * G.POINTS, #def.tiers * G.POINTS),
                },
            },
        },
        { title = L["Tiers"], rows = tiers },
    }
    if def.note then sections[#sections + 1] = { title = L["Note"], rows = { { note = def.note } } } end
    return {
        title = r.name,
        icon = def.icon,
        subtitle = st.next and G.TierText(def, st.tier + 1) or L["All tiers earned."],
        sections = sections,
    }
end

-- Finished farming sessions, best first by one record's measure.
local function TopSessions(measure, n)
    local list = {}
    for _, s in ipairs(ns.db.farm.hist) do
        local secs = (s.last or 0) - (s.start or 0)
        local v
        if measure == "gph" then
            v = secs >= G.SESSION_MIN and ns.Farm.GoldPerHour(s) or nil
        elseif measure == "sval" then
            v = (s.value or 0) + (s.money or 0)
        elseif measure == "skills" then
            v = s.kills or 0
        else
            v = secs
        end
        if v and v > 0 then list[#list + 1] = { s = s, v = v, secs = secs } end
    end
    table.sort(list, function(a, b) return a.v > b.v end)
    local out = {}
    for i = 1, math.min(n, #list) do
        local e = list[i]
        local value
        if measure == "gph" or measure == "sval" then
            value = ns.CoinShort(e.v)
        elseif measure == "skills" then
            value = G.Num(e.v)
        else
            value = ns.Duration(e.v / 60)
        end
        out[i] = {
            entry = true,
            name = SessionLabel(e.s),
            value = value,
            sub = string.format(L["%s, %d kills"], ns.Duration(e.secs / 60), e.s.kills or 0),
        }
    end
    return out
end

local function RecordFacts(r)
    local rows = {
        { label = L["Record"], value = r.valueText },
    }
    if r.when then rows[#rows + 1] = { label = L["When"], value = Date(r.when) } end
    if r.detail ~= "" and not r.itemId then rows[#rows + 1] = { label = "", value = r.detail } end
    local sections = { { title = r.name, rows = rows } }
    if r.itemId then
        local found = {}
        found[#found + 1] = {
            entry = true,
            icon = ItemIconPath(r.itemId),
            name = ns.ItemName(r.itemId, true),
            value = r.valueText,
            itemId = r.itemId,
            sub = r.detail ~= "" and r.detail or nil,
        }
        if r.key ~= nil then
            local name, kind = ns.Store.SourceMeta(r.key)
            found[#found + 1] = {
                entry = true,
                name = tostring(name),
                value = ns.KIND_LABEL[kind] or "",
                key = r.key,
            }
        end
        sections[#sections + 1] = { title = L["Where"], rows = found }
    end
    if r.session then
        local top = TopSessions(r.session, 5)
        if #top > 0 then sections[#sections + 1] = { title = L["Best sessions"], rows = top } end
    end
    if r.activity then
        sections[#sections + 1] = { title = L["Kills and attempts per day"], rows = { ActivityRow(30) } }
    end
    return { title = r.name, icon = r.icon, subtitle = r.desc, sections = sections }
end

-- Developer KPI panel: value, status, target, gauge, description, chart and note.
local function BuildPanel(parent)
    local a = CreateFrame("Frame", nil, parent)
    a:SetAllPoints(parent)
    local x, w = 0, P.PANEL_W - 8
    local Y = P.Y
    local function Text(role, y, h)
        local fs = W.Text(a, role)
        fs:SetPoint("TOPLEFT", x, Y(y))
        fs:SetWidth(w)
        if h then fs:SetHeight(Y(h)) end
        fs:SetJustifyV("TOP")
        return fs
    end
    a.title = Text("heading", -8, 16)
    a.group = Text("muted", -24, 12)
    a.value = Text("title", -42, 20)
    a.status = Text("bodyLarge", -46, 14)
    a.status:SetJustifyH("RIGHT")
    a.target = Text("body", -66, 12)
    a.gauge = C.Gauge(a, w, Y(12))
    a.gauge:SetPoint("TOPLEFT", x, Y(-84))
    a.desc = Text("body", -104, 58)
    a.chartLabel = Text("headingSmall", -168, 12)
    a.columns = C.Columns(a, w, Y(84))
    a.columns:SetPoint("TOPLEFT", x, Y(-184))
    a.stack = C.Stack(a, w, Y(12))
    a.stack:SetPoint("TOPLEFT", x, Y(-184))
    a.note = Text("body", -290, 96)
    return a
end

local function ShowKpi(r)
    local a = P.ShowPanel("kpi", BuildPanel)
    a.row = r
    a.title:SetText(string.format("%d · %s", r.id, r.name))
    a.group:SetText(r.group)
    a.value:SetText(r.valueText)
    a.status:SetText(W.Ink(StatusText(r.ok)))
    a.target:SetText(r.targetText ~= "-" and (L["Target"] .. ": " .. r.targetText) or "")
    if r.gauge and r.gauge[2] then
        a.gauge:Set(r.gauge[1], r.gauge[2], r.gauge[3], StatusColor(r.ok))
        a.gauge:Show()
    else
        a.gauge:Hide()
    end
    a.desc:SetText(r.desc or "")
    local chart = r.chart
    a.columns:Hide()
    a.stack:Hide()
    local noteY = -184
    if chart then
        a.chartLabel:SetText(chart.label or "")
        if chart.kind == "stack" then
            a.stack:Set(chart.parts)
            a.stack:Show()
            noteY = -204
        else
            a.columns:Set(chart.values, chart.opts)
            a.columns:Show()
            noteY = -290
        end
    else
        a.chartLabel:SetText("")
    end
    a.note:ClearAllPoints()
    a.note:SetPoint("TOPLEFT", 0, P.Y(noteY))
    a.note:SetText(W.Ink(r.note or ""))
end

function R.Select(r, tab)
    if not r then
        if not tab or tab.id == "overview" then return D.Show(R.SideFacts()) end
        return P.Preview(L["Select a row to see the details."])
    end
    if r.kind == "codex" then return D.Show(CodexFacts(r)) end
    if r.kind == "ach" then return D.Show(AchFacts(r)) end
    if r.kind == "rec" then return D.Show(RecordFacts(r)) end
    ShowKpi(r)
end

-- Double-click or the menu: a record's item or source page.
function R.Open(r)
    if r.kind ~= "rec" then return end
    if r.itemId then return P.Show({ type = "item", id = r.itemId }) end
    if r.key ~= nil then return P.Show({ type = "source", id = r.key }) end
end

function R.RowTooltip(tt, r)
    tt:AddLine(r.name, 1, 1, 1)
    local text
    if r.kind == "codex" then
        text = r.cat.tip
    elseif r.kind == "ach" then
        text = r.st.next and G.TierText(r.def, r.st.tier + 1) or L["All tiers earned."]
    else
        text = r.desc
    end
    if text then tt:AddLine(text, 0.8, 0.8, 0.8, true) end
    if r.kind == "rec" and (r.itemId or r.key ~= nil) then
        tt:AddLine(L["Double-click to open its page."], 0.6, 0.6, 0.6, true)
    end
end

P.Register("kpi", R)
ns.PageKPI = R

return R
