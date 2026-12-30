local _, ns = ...

-- Auction house adapter for C_AuctionHouse (item keys, commodities, ReplicateItems).
local M = { name = "modern" }
ns.AH.adapters.modern = M

local MAX_ROWS = 500
-- REPLICATE_ITEM_LIST_UPDATE can come more than once: reading starts after a quiet second, but at the
-- latest REPLICATE_MAX_WAIT seconds after the first one (rows that arrive later are read too, M.Tick).
local REPLICATE_QUIET = 1
local REPLICATE_MAX_WAIT = 3
local REPLICATE_PER_FRAME = 5000 -- at most, and only while within the frame budget
-- the player stands at the auction house: reading gets more of the frame than other background work
local READ_BUDGET_MS = 10
-- less while another addon works through the same rows
local FOREIGN_READ_BUDGET_MS = 4
-- The server answers ReplicateItems once per 15 minutes: an event sooner after a list was read is a late
-- one for the same list, which must not count as a second scan.
local REPLICATE_SAME_LIST = 600

local state
local listReadAt -- GetTime() when a full scan's rows were last read to the end

local function API() return C_AuctionHouse end

function M.Available()
    local ah = API()
    return ah ~= nil and ah.SendSearchQuery ~= nil and ah.MakeItemKey ~= nil
end

function M.Reset() state = nil end
function M.Busy() return state ~= nil end

function M.CanQuery()
    local ah = API()
    if ah.IsThrottledMessageSystemReady then return ah.IsThrottledMessageSystemReady() and true or false end
    return true
end

local function Sorts()
    local order = (Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price) or 0
    return { { sortOrder = order, reverseSort = false } }
end

function M.SearchItem(itemId)
    local ah = API()
    local okKey, key = pcall(ah.MakeItemKey, itemId)
    if not okKey or not key then return false, "no item key for " .. tostring(itemId) end
    state = { mode = "item", id = itemId, key = key }
    local ok, err = pcall(ah.SendSearchQuery, key, Sorts(), true)
    if not ok then
        state = nil
        return false, tostring(err)
    end
    return true
end

-- On timeout: hand back whatever arrived so far instead of discarding it.
function M.Partial()
    if not state or state.mode ~= "item" then return nil end
    local id, list = state.id, state.list
    state = nil
    return id, list
end

local function ReadCommodities(itemId)
    local ah = API()
    local n = ah.GetNumCommoditySearchResults(itemId) or 0
    local list = {}
    for i = 1, math.min(n, MAX_ROWS) do
        local r = ah.GetCommoditySearchResultInfo(itemId, i)
        if r and r.unitPrice and r.quantity then list[#list + 1] = { p = r.unitPrice, q = r.quantity } end
    end
    local full = not ah.HasFullCommoditySearchResults or ah.HasFullCommoditySearchResults(itemId)
    return list, n, full
end

-- The client's raw rows of item listings with more than one piece, the last few of the session, for
-- /wcx diag ah: is buyoutAmount the price of the stack or of one piece? Until somebody has compared it with the
-- auction house, prices are read as they are.
local STACKS = 10
M.stacks = {}
local function NoteStack(itemKey, r)
    table.insert(M.stacks, 1, {
        id = itemKey.itemID,
        q = r.quantity,
        buyout = r.buyoutAmount,
        bid = r.bidAmount,
        minBid = r.minBid,
        t = ns.time(),
    })
    M.stacks[STACKS + 1] = nil
end

function M.Diagnose()
    if #M.stacks == 0 then
        return { "auction house: no item listing with more than one piece seen this session (search for one)" }
    end
    local out = { "auction house: raw rows with more than one piece (compare the buyout with the window)" }
    for _, s in ipairs(M.stacks) do
        out[#out + 1] = string.format(
            "  %s item %s: quantity %s, buyoutAmount %s (%s), bidAmount %s, minBid %s",
            ns.date("%H:%M:%S", s.t),
            tostring(s.id),
            tostring(s.q),
            tostring(s.buyout),
            ns.Coin(s.buyout),
            tostring(s.bid),
            tostring(s.minBid)
        )
    end
    return out
end

local function ReadItems(itemKey)
    local ah = API()
    local n = ah.GetNumItemSearchResults(itemKey) or 0
    local list = {}
    for i = 1, math.min(n, MAX_ROWS) do
        local r = ah.GetItemSearchResultInfo(itemKey, i)
        local price = r and r.buyoutAmount -- a bid is no asking price
        if price and price > 0 then
            list[#list + 1] = { p = price, q = r.quantity or 1 }
            if (r.quantity or 1) > 1 then NoteStack(itemKey, r) end
        end
    end
    local full = not ah.HasFullItemSearchResults or ah.HasFullItemSearchResults(itemKey)
    return list, n, full
end

local function Finish()
    local id, list = state.id, state.list or {}
    state = nil
    ns.AH.ItemDone(id, list)
end

-- Handles both *_UPDATED and *_ADDED events; also records searches the player runs in the AH UI.
local function OnCommodityResults(itemId)
    if type(itemId) ~= "number" then return end
    local mine = state and state.mode == "item" and state.id == itemId
    -- the AH window sends these events for every search and scroll: read rows only when they are used
    if not mine and (state or not ns.AH.PassiveWanted(itemId)) then return end
    local list, n, full = ReadCommodities(itemId)
    if mine then
        state.list = list
        if not full and n < MAX_ROWS and API().RequestMoreCommoditySearchResults then
            if pcall(API().RequestMoreCommoditySearchResults, itemId) then return end
        end
        Finish()
    elseif not state and (full or n >= MAX_ROWS) then
        ns.AH.Passive(itemId, list)
    end
end

local function OnItemResults(itemKey)
    if type(itemKey) ~= "table" or not itemKey.itemID then return end
    local mine = state and state.mode == "item" and itemKey.itemID == state.id
    if not mine and (state or not ns.AH.PassiveWanted(itemKey.itemID)) then return end
    local list, n, full = ReadItems(itemKey)
    if mine then
        state.list = list
        if not full and n < MAX_ROWS and API().RequestMoreItemSearchResults then
            if pcall(API().RequestMoreItemSearchResults, itemKey) then return end
        end
        Finish()
    elseif not state and (full or n >= MAX_ROWS) then
        ns.AH.Passive(itemKey.itemID, list)
    end
end

-- ReplicateItems is a throttled auction house message: sent while the throttle is busy (the AH window
-- sends its own queries right after opening) the client can drop it, and the server never answers.
-- So it waits for the throttle, and a request dropped while being sent is sent again.
local REPLICATE_READY_WAIT = 30 -- seconds to wait for the throttle before giving up
local REPLICATE_TRIES = 3

local function SendReplicate(st)
    local ah = API()
    st.tries, st.dropped, st.sending = st.tries + 1, nil, true
    local ok, err = pcall(ah.ReplicateItems)
    st.sending = nil
    if not ok then
        state = nil
        ns.Print(string.format(ns.L["AH full scan failed: %s"], tostring(err)))
        return
    end
    -- AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED is synchronous: it fired inside the call
    if st.dropped and st.tries < REPLICATE_TRIES then
        st.sent = nil
        return
    end
    st.sent = GetTime()
end

function M.FullScan()
    local ah = API()
    if not ah.ReplicateItems then
        ns.Print(ns.L["full scan is not supported on this client"])
        return false
    end
    -- rows the client still holds from an earlier scan of this session (never read as a new one)
    local before = ah.GetNumReplicateItems and ah.GetNumReplicateItems() or 0
    state = { mode = "replicate", asked = GetTime(), tries = 0, before = before, map = {}, info = {} }
    if M.CanQuery() then SendReplicate(state) end
    ns.Print(ns.L["AH full scan started - allowed once every 15 minutes"])
    return true
end

-- Waiting for the server: the request is sent once the throttle allows it; no answer after 2 minutes
-- means the server ignored it (cooldown), unless rows came although the event did not.
local function WaitForAnswer(st, now)
    if not st.sent then
        if M.CanQuery() then
            SendReplicate(st)
        elseif now - st.asked > REPLICATE_READY_WAIT then
            state = nil
            ns.Print(ns.L["AH full scan: the auction house did not accept the request (busy) - try again"])
        end
        return
    end
    if now - st.sent <= 120 then return end
    if st.before == 0 and (API().GetNumReplicateItems() or 0) > 0 then
        st.dirty, st.first = now, now
        return
    end
    state = nil
    ns.Print(
        string.format(
            ns.L["AH full scan: no answer from the server (requests sent: %d, dropped: %d; still on the 15 minute cooldown?)"],
            st.tries,
            st.drops or 0
        )
    )
end

-- Reads the full scan a few milliseconds per frame. Listings are collected per item as price levels
-- ({ [unit price] = quantity }): a table per auction meant tens of MB of garbage on a busy realm.
function M.Tick(now)
    local st = state
    if not st or st.mode ~= "replicate" then return end
    local ah = API()
    if st.rows then
        local r = st.rows
        local clock = debugprofilestop
        local deadline = clock and clock() + (st.foreign and FOREIGN_READ_BUDGET_MS or READ_BUDGET_MS)
        local levels, info, last, i, stop = st.map, st.info, r.n - 1, r.i, r.i + REPLICATE_PER_FRAME
        while i <= last and i < stop do
            local name, texture, count, quality, _, _, _, _, _, buyout, _, _, _, _, _, _, itemId =
                ah.GetReplicateItemInfo(i)
            count, buyout = tonumber(count) or 0, tonumber(buyout) or 0
            -- the item as the auction house names it (nil name: not in the client's item cache yet)
            -- (false: facts complete already; a table only per item, never per auction)
            local hint = itemId and info[itemId]
            if itemId and hint == nil then
                local it = ns.db.items[itemId]
                info[itemId] = not (it and it.n and it.bd ~= nil) and { n = name, ql = quality, ic = texture }
            elseif hint and name and not hint.n then
                hint.n, hint.ql, hint.ic = name, quality, texture
            end
            if itemId and count > 0 and buyout > 0 then
                local lv = levels[itemId]
                if not lv then
                    lv = {}
                    levels[itemId] = lv
                end
                local unit = buyout / count
                lv[unit] = (lv[unit] or 0) + count
            end
            i = i + 1
            if deadline and i % 32 == 0 and clock() >= deadline then break end
        end
        r.i = i
        if r.i > last then
            r.n = math.max(r.n, ah.GetNumReplicateItems() or 0)
            if r.i < r.n then return end
            state, listReadAt = nil, GetTime()
            local tm = st.timing
            tm.read, tm.rows, tm.foreign = GetTime() - tm.read, r.n, st.foreign
            ns.AH.FullDone(st.map, st.info, tm)
        end
        return
    end
    if st.dirty and (now - st.dirty >= REPLICATE_QUIET or now - st.first >= REPLICATE_MAX_WAIT) then
        st.rows = { i = 0, n = ah.GetNumReplicateItems() or 0 }
        -- seconds: server = request to first answer, wait = until reading started, read = reading the rows
        st.timing =
            { server = math.max(0, st.first - (st.sent or st.first)), wait = GetTime() - st.first, read = GetTime() }
    elseif not st.dirty then
        WaitForAnswer(st, now)
    end
end

ns.RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED", OnCommodityResults)
ns.RegisterEvent("COMMODITY_SEARCH_RESULTS_ADDED", OnCommodityResults)
ns.RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED", OnItemResults)
ns.RegisterEvent("ITEM_SEARCH_RESULTS_ADDED", OnItemResults)
-- Browse results (the AH window's category lists and name searches): no prices (only the lowest one per
-- item), but every listed item is recorded.
local function KeyHint(itemKey)
    local get = API().GetItemKeyInfo
    local ok, ki = false, nil
    if get then
        ok, ki = pcall(get, itemKey)
    end
    if not ok or type(ki) ~= "table" then return {} end
    return { n = ki.itemName, ql = ki.quality, ic = ki.iconFileID }
end

local function OnBrowse(results)
    if type(results) ~= "table" then
        local get = API().GetBrowseResults
        local ok
        ok, results = pcall(get or error)
        if not ok or type(results) ~= "table" then return end
    end
    for _, r in ipairs(results) do
        local key = type(r) == "table" and r.itemKey
        local id = type(key) == "table" and key.itemID
        -- battle pets all share the pet cage item
        if type(id) == "number" and (key.battlePetSpeciesID or 0) <= 0 and not ns.AH.Seen(id) then
            ns.AH.SeeItem(id, KeyHint(key))
        end
    end
end
M.OnBrowse = OnBrowse

ns.RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", function() OnBrowse(nil) end)
ns.RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", OnBrowse)
-- an item the browse list showed before the client had it cached
ns.RegisterEvent("ITEM_KEY_ITEM_INFO_RECEIVED", function(itemId)
    if ns.AH.Seen(itemId) then ns.Store.NoteItem(itemId) end
end)
-- A full scan another addon asked for (Auctioneer, Auctionator with its replicate option): the client holds
-- the rows for everybody, so they are read like an own scan's, without a query.
local function StartForeign()
    if state or not ns.AH.Listening() then return end
    if listReadAt and GetTime() - listReadAt < REPLICATE_SAME_LIST then return end
    if (API().GetNumReplicateItems() or 0) == 0 then return end
    state = { mode = "replicate", foreign = true, sent = GetTime(), tries = 0, before = 0, map = {}, info = {} }
end

ns.RegisterEvent("REPLICATE_ITEM_LIST_UPDATE", function()
    StartForeign()
    -- before the request was sent (the throttle is busy) it is no answer to it
    if state and state.mode == "replicate" and not state.rows and (state.sent or state.sending) then
        state.dirty = GetTime()
        state.first = state.first or state.dirty
    end
end)

ns.RegisterEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", function()
    if state and state.mode == "replicate" and state.sending then
        state.dropped = true
        state.drops = (state.drops or 0) + 1
    end
end)

return M
