local _, ns = ...

-- ---------------------------------------------------------------- secret values

-- Midnight-era clients (WoW Forever included) return "secret" values from unit, loot, chat and
-- tooltip APIs in combat and instances. Addon code may hold them, but comparing, indexing,
-- concatenating, testing or using one as a table key raises an error - in handlers that run on
-- every UNIT_HEALTH or tooltip that means a stream of errors. Values from those APIs go through
-- ns.Plain, which turns a secret into nil (unknown).

-- Counters for diagnosis (saved as diagCounts, /worldcodex diag perf): which code paths ran how often.
ns.counts = {}
function ns.Count(what, value)
    if value ~= nil then
        ns.counts[what] = value
    else
        ns.counts[what] = (tonumber(ns.counts[what]) or 0) + 1
    end
end

-- what = a short label: secret values seen are counted per label (ns.secrets, saved as secretLog,
-- /worldcodex diag perf), so a test session shows which values the client hides where.
ns.secrets = {}

function ns.Plain(v, what)
    local f = issecretvalue
    if f and f(v) then
        if what then ns.secrets[what] = (ns.secrets[what] or 0) + 1 end
        return nil
    end
    return v
end

-- Whether the client hides a unit's identity (GUID, name) right now: instances and restricted combat.
-- C_Secrets.ShouldUnitIdentityBeSecret exists on Midnight-era clients (DBM and Details use it).
function ns.UnitHidden(unit)
    local f = C_Secrets and C_Secrets.ShouldUnitIdentityBeSecret
    if not f then return false end
    local ok, hidden = pcall(f, unit)
    return ok and ns.Plain(hidden) == true
end

-- Restriction state of one kind ("Combat", "Encounter", "ChallengeMode", "PvPMatch", "Map"): true,
-- false, or nil when the client has no such API.
function ns.Restricted(kind)
    local get = C_RestrictedActions and C_RestrictedActions.GetAddOnRestrictionState
    local types = Enum and Enum.AddOnRestrictionType
    if not (get and types and types[kind] ~= nil) then return nil end
    local ok, state = pcall(get, types[kind])
    state = ok and ns.Plain(state) or nil
    if type(state) ~= "number" then return nil end
    return state > 0
end

function ns.IsSecret(v)
    local f = issecretvalue
    return f ~= nil and f(v) and true or false
end

-- pcall(fn, ...) -> first result, or nil when the call fails, is missing or returns a secret.
function ns.Call(fn, ...)
    if not fn then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return ns.Plain(v)
end

-- ns.Call that counts a secret result under `what` (ns.secrets).
function ns.CallAs(what, fn, ...)
    if not fn then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return ns.Plain(v, what)
end
