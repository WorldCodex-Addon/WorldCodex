local ADDON, ns = ...

ns.ADDON = ADDON
ns.VERSION = "1.4.0"
-- The addon's logo (minimap button, the windows' portrait, addon list): 64 x 64, as SetPortraitToTexture wants it.
ns.LOGO = "Interface\\AddOns\\" .. ADDON .. "\\Media\\Logo"

-- Public WorldCodex website (the online database): item and source pages get "Web link" buttons;
-- nil hides them.
ns.WEB_BASE = "https://worldcodex.net"
-- Where share strings are uploaded into the community data (export window, welcome guide,
-- /worldcodex upload, options). Independent of WEB_BASE.
ns.UPLOAD_URL = "https://worldcodex.net/upload"

-- Copyable web address of an item or source page ("item", 2589 / "source", 1234).
function ns.WebUrl(kind, id)
    if not ns.WEB_BASE then return nil end
    local path = kind == "item" and "item/" or "source/"
    return ns.WEB_BASE .. "/" .. path .. tostring(id):gsub("[^%w:_-]", "")
end
ns.API = type(WorldCodexAPI) == "table" and WorldCodexAPI or {}
WorldCodexAPI = ns.API

ns.time = time or os.time
ns.date = date or os.date
ns.perf = {}

local frame = CreateFrame("Frame")
ns.frame = frame

local handlers, callbacks, timers, updaters = {}, {}, {}, {}

-- Errors by message: { n = count, first = time, last = reported, where = context }. The client's error
-- handler collects a stack (and locals) for every error even when error display is off; a handler
-- that fails on every UNIT_HEALTH in combat would cost frames, so a repeated error is passed on at
-- most once a minute. /worldcodex diag shows the counts.
ns.errors = {}
local ERROR_REPORT_EVERY = 60

local function ReportError(err)
    local msg = tostring(err)
    local e = ns.errors[msg]
    local now = GetTime and GetTime() or 0
    if e then
        e.n = e.n + 1
        if now - e.last < ERROR_REPORT_EVERY then return end
        e.last = now
    else
        local count = 0
        for _ in pairs(ns.errors) do
            count = count + 1
        end
        if count >= 50 then return end -- a flood of different messages: keep the first ones
        ns.errors[msg] = { n = 1, first = now, last = now, where = ns.context }
    end
    local h = geterrorhandler and geterrorhandler()
    if h then
        h(err)
    else
        print(err)
    end
end
ns.ReportError = ReportError

local function SafeCall(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then ReportError(err) end
    return ok
end
ns.SafeCall = SafeCall

-- ---------------------------------------------------------------- freeze watchdog

-- How long WorldCodex's own Lua runs per event handler, timer and frame update. Calls of SLOW_MS
-- or more and frames of LONG_FRAME_MS or more are kept (newest first; /worldcodex diag perf, and in
-- the saved file as perfLog) together with WorldCodex's share of that frame, so a freeze can be told
-- apart from the client, the server or another addon.
local SLOW_MS, LONG_FRAME_MS, KEEP = 50, 250, 15
ns.slow = { calls = {}, frames = {} }
local where = setmetatable({}, { __mode = "k" }) -- handler -> "File.lua:line" that registered it
-- the frame's slowest call is kept as its parts; the label is built only when the frame is kept
local frameWork, frameTopMs, frameTopKind, frameTopName, frameTopFn = 0, 0, nil, nil, nil
local loadingUntil = 0

-- "UI/Page.lua:698" of the first caller outside Core.lua.
local function Where()
    if not debugstack then return nil end
    local ok, stack = pcall(debugstack, 2, 4, 0)
    if not ok or type(stack) ~= "string" then return nil end
    for file in stack:gmatch("WorldCodex[/\\](.-%.lua:%d+)") do
        if not file:match("^Core%.lua:") then return file end
    end
    return nil
end

local function Keep(list, entry)
    table.insert(list, 1, entry)
    if #list > KEEP then table.remove(list) end
end

-- "event LOOT_CLOSED (Collector.lua:953)". name is a timer entry for timers.
local function Label(kind, name, fn)
    if type(name) == "table" then
        name = name.every and ("every " .. name.every .. "s") or ("from " .. tostring(name.from))
    end
    return kind .. " " .. tostring(name) .. (where[fn] and (" (" .. where[fn] .. ")") or "")
end

-- SafeCall that measures: kind and name describe the call ("event", "LOOT_CLOSED").
local function Timed(kind, name, fn, ...)
    local clock = debugprofilestop
    if not clock then return SafeCall(fn, ...) end
    local t0 = clock()
    local ok = SafeCall(fn, ...)
    local ms = clock() - t0
    frameWork = frameWork + ms
    if ms > frameTopMs then
        frameTopMs, frameTopKind, frameTopName, frameTopFn = ms, kind, name, fn
    end
    if ms >= SLOW_MS then Keep(ns.slow.calls, { t = ns.time(), what = Label(kind, name, fn), ms = math.floor(ms) }) end
    return ok
end

function ns.RegisterEvent(event, fn)
    where[fn] = where[fn] or Where()
    local list = handlers[event]
    if not list then
        if not pcall(frame.RegisterEvent, frame, event) then return false end
        list = {}
        handlers[event] = list
    end
    list[#list + 1] = fn
    return true
end

-- Breadcrumb of what WorldCodex is doing right now, reported if the game blocks one of our calls.
ns.context = "load"

function ns.Dispatch(event, ...)
    local list = handlers[event]
    if not list then return end
    if event == "ADDON_ACTION_FORBIDDEN" or event == "ADDON_ACTION_BLOCKED" then
        for i = 1, #list do
            SafeCall(list[i], ...)
        end
        return
    end
    local prev = ns.context
    ns.context = "event " .. event
    for i = 1, #list do
        Timed("event", event, list[i], ...)
    end
    ns.context = prev
end

frame:SetScript("OnEvent", function(_, event, ...) ns.Dispatch(event, ...) end)

function ns.On(name, fn)
    local list = callbacks[name]
    if not list then
        list = {}
        callbacks[name] = list
    end
    list[#list + 1] = fn
end

function ns.Fire(name, ...)
    local list = callbacks[name]
    if not list then return end
    local prev = ns.context
    ns.context = (prev or "?") .. " > " .. name
    for i = 1, #list do
        SafeCall(list[i], ...)
    end
    ns.context = prev
end

-- One-shot timers remember what scheduled them (ns.context), for the watchdog.
function ns.After(delay, fn) timers[#timers + 1] = { at = GetTime() + delay, fn = fn, from = ns.context } end

function ns.Every(interval, fn)
    where[fn] = where[fn] or Where()
    timers[#timers + 1] = { at = GetTime() + interval, fn = fn, every = interval }
end

function ns.OnUpdate(fn)
    where[fn] = where[fn] or Where()
    updaters[#updaters + 1] = fn
end

-- ---------------------------------------------------------------- background jobs

-- Long work (a share string built from years of data) runs in a coroutine that is resumed every frame
-- for JOB_BUDGET milliseconds, so the game keeps drawing. Code that can run inside a job calls
-- ns.Yield() in its loops; outside a job (guild sync, tests) ns.Yield does nothing. Lua 5.1 cannot
-- yield across pcall, table.sort comparators or other C calls: never call ns.Yield from inside them.
local JOB_BUDGET = 12
local jobs = {} -- name -> { co, done }
local jobCo, jobDeadline, jobTicks = nil, nil, 0

function ns.Yield()
    if not jobDeadline then return end
    jobTicks = jobTicks + 1
    if jobTicks < 64 then return end
    jobTicks = 0
    if debugprofilestop() >= jobDeadline and coroutine.running() == jobCo then coroutine.yield() end
end

local function StepJob(name, job)
    jobCo, jobDeadline, jobTicks = job.co, debugprofilestop() + JOB_BUDGET, 0
    local ok, res = coroutine.resume(job.co)
    jobCo, jobDeadline = nil, nil
    if jobs[name] ~= job then return end
    if not ok then
        jobs[name] = nil
        ReportError(res)
        SafeCall(job.done, false, res)
    elseif coroutine.status(job.co) == "dead" then
        jobs[name] = nil
        SafeCall(job.done, true, res)
    end
end

-- Runs fn() as job `name`; a new job with the same name replaces a running one. done(ok, result)
-- is called when it has finished. Without a frame clock the job runs at once.
function ns.RunJob(name, fn, done)
    if not debugprofilestop then
        local ok, res = pcall(fn)
        if not ok then ReportError(res) end
        SafeCall(done, ok, res)
        return
    end
    local job = { co = coroutine.create(fn), done = done }
    jobs[name] = job
    StepJob(name, job)
end

updaters[#updaters + 1] = function()
    if not next(jobs) then return end
    local names = {}
    for name in pairs(jobs) do
        names[#names + 1] = name
    end
    for _, name in ipairs(names) do
        local job = jobs[name]
        if job then StepJob(name, job) end
    end
end

function ns.Tick(elapsed)
    local now = GetTime()
    -- elapsed covers the previous frame, including the events handled during it
    local frameMs = (elapsed or 0) * 1000
    if frameMs >= LONG_FRAME_MS and now > loadingUntil then
        Keep(ns.slow.frames, {
            t = ns.time(),
            ms = math.floor(frameMs),
            mine = math.floor(frameWork),
            top = frameTopKind and Label(frameTopKind, frameTopName, frameTopFn),
            topMs = math.floor(frameTopMs),
        })
    end
    frameWork, frameTopMs, frameTopKind, frameTopName, frameTopFn = 0, 0, nil, nil, nil
    for i = #timers, 1, -1 do
        local t = timers[i]
        if t and now >= t.at then
            if t.every then
                t.at = now + t.every
            else
                table.remove(timers, i)
            end
            ns.context = "timer"
            Timed("timer", t, t.fn)
        end
    end
    ns.context = "update"
    for i = 1, #updaters do
        Timed("update", i, updaters[i], elapsed, now)
    end
    ns.context = "idle"
end

-- Loading screens are long frames of the client's own; they are not counted.
ns.RegisterEvent("LOADING_SCREEN_ENABLED", function() loadingUntil = math.huge end)
ns.RegisterEvent("LOADING_SCREEN_DISABLED", function() loadingUntil = GetTime() + 5 end)
ns.RegisterEvent("PLAYER_ENTERING_WORLD", function() loadingUntil = math.max(loadingUntil, GetTime() + 5) end)
-- kept in the saved file, so the last session's slow spots can be read after logging out
ns.On("DB_READY", function(db)
    db.perfLog = ns.slow
    db.errorLog = ns.errors
    db.secretLog = ns.secrets
    db.diagCounts = ns.counts
end)

frame:SetScript("OnUpdate", function(_, elapsed) ns.Tick(elapsed) end)

-- ---------------------------------------------------------------- blocked-action diagnostics

ns.blocked = {}

local function OnBlocked(event, addon, func)
    if addon ~= ADDON then return end
    local stack = debugstack and debugstack(2, 30, 0) or ""
    local ours = {}
    for line in stack:gmatch("[^\n]+") do
        if line:find(ADDON, 1, true) and not line:find("Core.lua", 1, true) then ours[#ours + 1] = line end
    end
    local entry = {
        event = event,
        func = tostring(func),
        context = ns.context,
        combat = InCombatLockdown and InCombatLockdown() or false,
        stack = table.concat(ours, "\n"),
        t = ns.time(),
    }
    table.insert(ns.blocked, 1, entry)
    while #ns.blocked > 10 do
        table.remove(ns.blocked)
    end
    if ns.db then ns.db.diag = ns.blocked end
    ns.Print(
        string.format(
            "|cffff4040%s|r %s() while: %s%s",
            event,
            entry.func,
            entry.context or "?",
            entry.combat and " (in combat)" or ""
        )
    )
    if entry.stack ~= "" then ns.Print(entry.stack) end
    ns.Print("please report this line - /worldcodex diag shows it again")
end

frame:RegisterEvent("ADDON_ACTION_FORBIDDEN")
frame:RegisterEvent("ADDON_ACTION_BLOCKED")
handlers.ADDON_ACTION_FORBIDDEN = { function(...) OnBlocked("ADDON_ACTION_FORBIDDEN", ...) end }
handlers.ADDON_ACTION_BLOCKED = { function(...) OnBlocked("ADDON_ACTION_BLOCKED", ...) end }

function ns.InCombat() return InCombatLockdown and InCombatLockdown() or false end

local profileClock = debugprofilestop
function ns.Profile(name, fn, ...)
    if not profileClock then return fn(...) end
    local t0 = profileClock()
    local a, b, c = fn(...)
    local dt = profileClock() - t0
    local p = ns.perf[name]
    if not p then
        p = { n = 0, total = 0, max = 0 }
        ns.perf[name] = p
    end
    p.n = p.n + 1
    p.total = p.total + dt
    if dt > p.max then p.max = dt end
    return a, b, c
end

function ns.Print(...)
    local parts = {}
    for i = 1, select("#", ...) do
        parts[#parts + 1] = tostring((select(i, ...)))
    end
    local msg = "|cff33ff99[WorldCodex]|r " .. table.concat(parts, " ")
    if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
        DEFAULT_CHAT_FRAME:AddMessage(msg)
    else
        print(msg)
    end
end

function ns.Debug(...)
    if ns.db and ns.db.settings and ns.db.settings.debug then ns.Print("|cff888888debug|r", ...) end
end
