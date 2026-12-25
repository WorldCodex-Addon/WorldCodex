local _, ns = ...

-- Message of the day: printed in chat once a day (account-wide, UTC day in db.meta.motdDay) while one is
-- active (UTC dates, inclusive), late after login so it comes after the other addons' login lines.
-- Add new messages to the list; the first active one is shown.
local L = ns.L
local M = {}
ns.Motd = M

local DELAY = 15 -- seconds after login: the other addons have printed their lines by then

M.MESSAGES = {
    {
        from = "2026-12-20",
        to = "2027-01-06",
        lines = {
            L["Merry Christmas from WorldCodex! We wish you great days and lots of presents."],
            L["Thank you for all your contributions: together we have nearly 5,500 confirmed drop pairs."],
        },
    },
    {
        -- around the opening of Hardcore and Self-Found (2027-02-04)
        from = "2027-01-28",
        to = "2027-02-10",
        lines = {
            L["WorldCodex is ready for Hardcore and Self-Found: item pages and tooltips show how to get an item yourself, and Hardcore auction prices are kept apart."],
        },
    },
}

local function Today(now) return ns.date("!%Y-%m-%d", now or ns.time()) end

-- Lines of the message active at `now` (epoch seconds), or nil.
function M.Active(now)
    local today = Today(now)
    for _, m in ipairs(M.MESSAGES) do
        if today >= m.from and today <= m.to then return m.lines end
    end
end

function M.Show()
    local lines = M.Active()
    if not lines or not ns.db then return end
    local today = Today()
    if ns.db.meta.motdDay == today then return end
    ns.db.meta.motdDay = today
    for _, line in ipairs(lines) do
        ns.Print("|cffffd100" .. line .. "|r")
    end
end

ns.RegisterEvent("PLAYER_LOGIN", function() ns.After(DELAY, M.Show) end)

return M
