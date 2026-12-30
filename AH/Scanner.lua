local _, ns = ...

-- Scan queue on top of the auction house adapter. The adapter calls A.ItemDone(itemId, listings)
-- and A.FullDone(map, info, timing) (itemId -> price levels { [unit price] = quantity }) when results are complete.
local A = { adapters = {}, queue = {}, queued = {}, open = false }
ns.AH = A

local L = ns.L
local MAX_QUEUE = 600
local ITEM_TIMEOUT = 10
local STALE_SECONDS = 3600
local AUTO_FULL_SCAN_AFTER = 3600
local COMMIT_PER_FRAME = 400 -- at most, and only while within the frame budget
local COMMIT_BUDGET_MS = 5
local MAX_FAILS = 5
local PASSIVE_COOLDOWN = 60
-- An own full scan starts once the browse results have been quiet this long: until then another addon may
-- be going through them page by page.
local BROWSE_QUIET = 5

local commitQueue
local passiveAt = {}
local seen = {} -- items recorded this session (A.SeeItem)

A.stats = { searches = 0, done = 0, partial = 0, timeouts = 0, errors = 0, passive = 0, fails = 0, lastError = nil }

function A.Pick()
    local m = A.adapters.modern
    if m and m.Available() then return m end
    return nil
end

-- Another addon scans the auction house (AH/Addons.lua): WorldCodex searches for no single items then. Results
-- of searches the player runs are still recorded. Says so when the player asked for a search.
function A.LeftToAddon(tell)
    local addon = ns.PriceAddons.Scanner()
    if addon and tell then
        ns.Print(
            string.format(
                L["%s is loaded, so WorldCodex does not search for single items. You can change that in the options (Auction prices from)."],
                addon
            )
        )
    end
    return addon ~= nil
end

-- The same for full scans: only while the other addon fetches the full list itself, which is recorded too.
local function FullScanLeftToAddon(tell)
    local addon = ns.PriceAddons.FullScanner()
    if addon and tell then
        ns.Print(
            string.format(
                L["%s scans the auction house, so WorldCodex does not. You can change that in the options (Auction prices from)."],
                addon
            )
        )
    end
    return addon ~= nil
end

-- Whether a full scan of another addon can be read now.
function A.Listening() return A.open and A.adapter ~= nil and not commitQueue end

function A.Queue(itemId, front)
    if A.LeftToAddon() then return false end
    if type(itemId) ~= "number" or A.queued[itemId] or #A.queue >= MAX_QUEUE then return false end
    A.queued[itemId] = true
    if front then
        table.insert(A.queue, 1, itemId)
    else
        A.queue[#A.queue + 1] = itemId
    end
    return true
end

function A.QueueStale(force)
    if A.LeftToAddon() then return 0 end
    local db = ns.db
    local now = ns.time()
    local list = {}
    local wanted = {}
    for id, it in pairs(db.items) do
        if it.src and next(it.src) then wanted[id] = true end
    end
    for id in pairs(db.farm.goals) do
        wanted[id] = true
    end
    -- an item a full scan did not list was not on sale then: checked as recently as that scan
    local fullAt = db.meta.lastFullScan or 0
    for id in pairs(wanted) do
        local r, it = db.ah[id], db.items[id]
        local t = math.max(r and r.last and r.last.t or 0, fullAt)
        -- soulbound and quest items are never listed, and the server does not answer a search for them
        local bound = it and (it.bd == 1 or it.bd == 4)
        if not bound and (force or now - t > STALE_SECONDS) then list[#list + 1] = { id = id, t = t } end
    end
    table.sort(list, function(a, b) return a.t < b.t end)
    local n = 0
    for _, e in ipairs(list) do
        if A.Queue(e.id) then n = n + 1 end
    end
    return n
end

function A.Stop()
    A.queue, A.queued = {}, {}
    A.busy = nil
    commitQueue = nil
    if A.adapter and A.adapter.Reset then A.adapter.Reset() end
end

-- Every item the auction house shows is recorded as an item (Store.NoteItem) and queued for its
-- details (Items.lua), not only priced: the auction house lists far more items than the player loots.
function A.Seen(itemId) return seen[itemId] == true end

function A.SeeItem(itemId, hint)
    if type(itemId) ~= "number" then return end
    seen[itemId] = true
    ns.Store.NoteItem(itemId, hint)
    if ns.Items then ns.Items.Queue(itemId) end
end

function A.ItemDone(itemId, listings)
    A.SeeItem(itemId)
    ns.Prices.Commit(itemId, listings or {})
    A.stats.done = A.stats.done + 1
    A.stats.fails = 0
    if A.busy and A.busy.id == itemId then A.busy = nil end
    ns.Fire("PRICES_UPDATED", itemId)
end

-- Results of searches the player runs in the auction house window are recorded at most once a minute.
function A.PassiveWanted(itemId)
    local at = passiveAt[itemId]
    return not (at and GetTime() - at < PASSIVE_COOLDOWN)
end

function A.Passive(itemId, listings)
    if not A.PassiveWanted(itemId) then return end
    passiveAt[itemId] = GetTime()
    A.SeeItem(itemId)
    ns.Prices.Commit(itemId, listings or {})
    A.stats.passive = A.stats.passive + 1
    ns.Fire("PRICES_UPDATED", itemId)
end

-- map: itemId -> price levels, info: itemId -> { n, ql, ic } (false: already known), timing: seconds per
-- phase { server, wait, read, rows } (adapter). Committed a few milliseconds per frame to avoid hitches.
function A.FullDone(map, info, timing)
    commitQueue = { ids = {}, map = map, info = info or {}, i = 1, timing = timing, started = GetTime() }
    for id in pairs(map) do
        commitQueue.ids[#commitQueue.ids + 1] = id
    end
    if timing.foreign then return end
    ns.Print(string.format(L["AH full scan: %d items received, saving..."], #commitQueue.ids))
end

local function TellSaved(tm)
    if tm.foreign then
        ns.Print(string.format(L["Full scan of another addon: WorldCodex saved the prices of %d items too."], tm.items))
        return
    end
    ns.Print(
        string.format(
            L["AH full scan saved: %d items from %d auctions (seconds: server %.1f, waiting %.1f, reading %.1f, saving %.1f)"],
            tm.items,
            tm.rows,
            tm.server,
            tm.wait,
            tm.read,
            tm.save
        )
    )
end

function A.FullScan()
    if FullScanLeftToAddon(true) then return false end
    if not A.open then
        ns.Print(L["open the auction house first"])
        return false
    end
    if not A.adapter or not A.adapter.FullScan then
        ns.Print(L["full scan is not supported on this client"])
        return false
    end
    if A.adapter.Busy() or commitQueue then
        ns.Print(L["a scan is already running"])
        return false
    end
    A.busy = nil
    return A.adapter.FullScan()
end

local function StartSearch(id, now)
    A.stats.searches = A.stats.searches + 1
    local ok, why = A.adapter.SearchItem(id)
    if ok then
        A.busy = { id = id, t = now }
        return true
    end
    A.stats.errors = A.stats.errors + 1
    A.stats.fails = A.stats.fails + 1
    A.stats.lastError = why
    ns.Debug("AH search failed for", id, why)
    return false
end

-- Searches right away when possible (e.g. from a button click), otherwise puts the item first in line.
function A.SearchNow(itemId)
    if A.LeftToAddon(true) then return false end
    if not A.open or not A.adapter then
        A.Queue(itemId, true)
        ns.Print(L["queued - open the auction house to scan"])
        return false
    end
    if not A.adapter.Busy() and A.adapter.CanQuery() then
        A.queued[itemId] = nil
        for i = #A.queue, 1, -1 do
            if A.queue[i] == itemId then table.remove(A.queue, i) end
        end
        if StartSearch(itemId, GetTime()) then
            ns.Print(string.format(L["searching the auction house for %s..."], ns.ItemName(itemId, true)))
            return true
        end
        ns.Print(string.format(L["AH search failed: %s"], tostring(A.stats.lastError)))
        return false
    end
    A.Queue(itemId, true)
    ns.Print(string.format(L["%s queued - the auction house is busy"], ns.ItemName(itemId, true)))
    return false
end

function A.Status()
    local count, lastT = 0, 0
    for _, r in pairs(ns.db.ah) do
        count = count + 1
        if r.last and r.last.t and r.last.t > lastT then lastT = r.last.t end
    end
    local s = A.stats
    local full = ns.db.meta.lastFullScan
    return string.format(
        L["AH prices for %d items | last price: %s | last full scan: %s | queue: %d | adapter: %s"],
        count,
        lastT > 0 and ns.date("%Y-%m-%d %H:%M", lastT) or L["never"],
        full and ns.date("%Y-%m-%d %H:%M", full) or L["never"],
        #A.queue,
        A.adapter and A.adapter.name or (A.Pick() and A.Pick().name or L["none"])
    ) .. "\n" .. string.format(
        L["searches %d, answered %d (partial %d), timeouts %d, errors %d, from your own searches %d%s"],
        s.searches,
        s.done,
        s.partial,
        s.timeouts,
        s.errors,
        s.passive,
        s.lastError and (L[" | last error: "] .. tostring(s.lastError)) or ""
    )
end

local quietSince = 0 -- when the auction house opened or last showed browse results
local visit = 0 -- counts openings of the auction house

local function AutoScan(started)
    if started ~= visit or not A.open or not A.adapter or commitQueue then return end
    local last = ns.db.meta.lastFullScan or 0
    local due = A.adapter.FullScan and ns.time() - last >= AUTO_FULL_SCAN_AFTER and not A.adapter.Busy()
    if due and not FullScanLeftToAddon() then
        if A.LeftToAddon() and GetTime() - quietSince < BROWSE_QUIET then
            ns.After(1, function() AutoScan(started) end)
            return
        end
        A.FullScan()
    else
        local n = A.QueueStale(false)
        if n > 0 then ns.Print(string.format(L["queued %d items with old prices for AH scan"], n)) end
    end
end

ns.RegisterEvent("AUCTION_HOUSE_SHOW", function()
    A.open = true
    visit, quietSince = visit + 1, GetTime()
    A.adapter = A.Pick()
    A.stats.fails = 0
    if not A.adapter then
        ns.Print(L["no supported auction house API found on this client"])
        return
    end
    if A.adapter.Reset then A.adapter.Reset() end
    if ns.db and ns.db.settings.autoScanAH then
        -- give the Blizzard auction UI a moment to send its own first query
        local started = visit
        ns.After(1.5, function() AutoScan(started) end)
    end
end)

for _, event in ipairs({ "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" }) do
    ns.RegisterEvent(event, function() quietSince = GetTime() end)
end

ns.On("SETTINGS_CHANGED", function(key)
    if key == "priceAddon" and A.LeftToAddon() then A.Stop() end
end)

ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function()
    A.open = false
    A.busy = nil
    if A.adapter and A.adapter.Reset then A.adapter.Reset() end
end)

local function OnTimeout()
    local id, list
    if A.adapter.Partial then
        id, list = A.adapter.Partial()
    end
    if A.adapter.Reset then A.adapter.Reset() end
    A.busy = nil
    if id and list and #list > 0 then
        A.stats.partial = A.stats.partial + 1
        A.ItemDone(id, list)
        return
    end
    A.stats.timeouts = A.stats.timeouts + 1
    A.stats.fails = A.stats.fails + 1
    A.stats.lastError = "no answer for item " .. tostring(id)
    ns.Debug("AH search timed out for", id)
end

ns.OnUpdate(function(_, now)
    if commitQueue then
        local q = commitQueue
        local clock = debugprofilestop
        local deadline = clock and clock() + COMMIT_BUDGET_MS
        local done = 0
        while q.i <= #q.ids do
            local id = q.ids[q.i]
            q.i = q.i + 1
            ns.Prices.Commit(id, nil, nil, nil, q.map[id])
            local hint = q.info[id]
            if hint ~= false then
                seen[id] = true
                ns.Store.NoteItem(id, hint or {})
            end
            q.map[id], q.info[id] = nil, nil -- freed as we go
            done = done + 1
            if done >= COMMIT_PER_FRAME or (deadline and clock() >= deadline) then break end
        end
        if q.i > #q.ids then
            commitQueue = nil
            local tm = q.timing
            tm.save, tm.items = GetTime() - q.started, #q.ids
            ns.db.meta.fullScanTiming = tm
            ns.db.meta.lastFullScan = ns.time()
            TellSaved(tm)
            ns.Fire("PRICES_UPDATED")
        end
        return
    end
    if not A.open or not A.adapter then return end
    if A.adapter.Tick then A.adapter.Tick(now) end
    if A.adapter.Busy() then
        if A.busy and now - A.busy.t > ITEM_TIMEOUT then OnTimeout() end
        return
    end
    A.busy = nil
    if #A.queue == 0 or not A.adapter.CanQuery() then return end
    if A.stats.fails >= MAX_FAILS and A.stats.done == 0 then
        ns.Print(
            string.format(
                L["AH item searches are not answered (%s) - stopped the queue. Use /worldcodex ah scan for a full scan."],
                tostring(A.stats.lastError)
            )
        )
        A.queue, A.queued = {}, {}
        return
    end
    local id = table.remove(A.queue, 1)
    A.queued[id] = nil
    StartSearch(id, now)
end)

return A
