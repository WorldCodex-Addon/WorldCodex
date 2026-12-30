local _, ns = ...

local L = ns.L
local W = ns.Widgets
local UI = ns.UI or {}
ns.UI = UI

local function TextWindow(globalName, title, readOnly)
    local f = W.Window(globalName, title, 680, 480)
    f.text = W.ScrollText(f, readOnly)
    f.text:SetPoint("TOPLEFT", 16, -40)
    f.text:SetPoint("BOTTOMRIGHT", -34, 44)
    return f
end

-- ---------------------------------------------------------------- report

local report
function UI.ShowReport()
    if not report then
        report = TextWindow("WorldCodexReportFrame", "WorldCodex - " .. L["Report"], true)
        local refresh = W.Button(report, L["Refresh"], 110, function() report.text:SetText(ns.Report.ReportText()) end)
        refresh:SetPoint("BOTTOMLEFT", 14, 12)
        local exp = W.Button(report, L["Export"] .. "...", 110, function() UI.ShowExport("json") end)
        exp:SetPoint("LEFT", refresh, "RIGHT", 8, 0)
    end
    report.text:SetText(ns.Report.ReportText())
    report:Show()
end

-- ---------------------------------------------------------------- KPIs

-- The KPIs are a page of the WorldCodex window (UI/PageKPI.lua).
-- tab: "overview" (default), "codex", "achievements", "records" or "dev"
function UI.ShowKPI(tab) return ns.Page.Show({ type = "kpi", id = "all", tab = tab }) end

-- ---------------------------------------------------------------- export

local export

-- What the export window shows: the share string (upload / guild import) or the full export as JSON with
-- a choice of sections. The share string is built in the background (Report.ExportStringAsync), the JSON
-- at once.

local SHARE_HINT =
    L["Compact text with everything that can be shared: drops, quests, vendors, recipes, NPCs, items and auction prices of the last 14 days. Paste it into /worldcodex import or upload it to the website."]

local function ShareHint(info)
    if not info then return SHARE_HINT end
    local counts = string.format(L["%d sources, %d items, %d prices"], info.sources, info.items, info.prices)
    if info.base then
        return string.format(
            L["Only what changed since your upload in the community data (%s). Upload it like a full string; it is added to your earlier upload."],
            counts
        )
    end
    return SHARE_HINT .. " (" .. counts .. ")"
end

local function ShowText(e, text)
    e.text:SetText(text)
    local lines = select(2, text:gsub("\n", "")) + 1
    e.status:SetText(string.format(L["%.1f KB, %d lines"], #text / 1024, lines))
    e.shownText = text
    e.text.edit:SetFocus()
    e.text.edit:HighlightText()
end

local FORMATS = {
    { id = "string", label = L["Share string"] },
    { id = "json", label = "JSON" },
}

local function Render()
    local e = export
    for _, b in ipairs(e.formatButtons) do
        if b.id == e.fmt then
            b:LockHighlight()
        else
            b:UnlockHighlight()
        end
    end
    if e.help then e.help:SetShown(e.fmt == "string") end
    ns.Tutorial.Stop()
    e.sectionFrame:SetShown(e.fmt == "json")
    e.hint:SetShown(e.fmt == "string")
    e.onlyNew:SetShown(e.fmt == "string" and ns.Store.DeltaBase() ~= nil)
    if e.upload then e.upload:SetShown(e.fmt == "string") end
    e.confirm:Hide()
    e.drop:Hide()
    e.shownInfo = nil
    if e.fmt == "string" then
        -- years of data take a moment: built over several frames, the game keeps running
        local token = {}
        e.token, e.shownText = token, nil
        e.text:SetText(L["Building the share string..."])
        e.status:SetText("")
        e.hint:SetText(SHARE_HINT)
        ns.Report.ExportStringAsync(e.fullShare, function(text, info, err)
            if e.token ~= token then return end -- another format or option was chosen meanwhile
            if not text then
                e.text:SetText(tostring(err))
                return
            end
            e.hint:SetText(ShareHint(info))
            ShowText(e, text)
            e.shownInfo = info
            e.confirm:SetShown(e.upload and true or false)
            e.confirm:Enable()
        end)
        return
    end
    local token = {}
    e.token, e.shownText = token, nil
    e.text:SetText(L["Building the JSON export..."])
    e.status:SetText("")
    ns.Export.JsonAsync(e.sections, function(text, err)
        if e.token ~= token then return end
        if text then
            ShowText(e, text)
        else
            e.text:SetText(tostring(err))
        end
    end)
end

local function CreateExport()
    export = W.Window("WorldCodexExportFrame", "WorldCodex - " .. L["Export"], 780, 540)
    export.fmt = "string"
    export.sections = {}
    for _, sec in ipairs(ns.Export.SECTIONS) do
        export.sections[sec.id] = true
    end
    export.formatButtons = {}
    local x = 16
    for _, f in ipairs(FORMATS) do
        local b = W.Button(export, f.label, 110, function()
            export.fmt = f.id
            Render()
        end)
        b.id = f.id
        b:SetPoint("TOPLEFT", x, -38)
        x = x + 114
        export.formatButtons[#export.formatButtons + 1] = b
    end

    export.hint = export:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    export.hint:SetPoint("TOPLEFT", 18, -68)
    export.hint:SetWidth(740)
    export.hint:SetJustifyH("LEFT")
    export.hint:SetText(SHARE_HINT)
    -- share string: only what changed since the upload in the community file, or everything
    export.fullShare = false
    export.onlyNew = W.Check(
        export,
        L["Only what is new since your upload in the community data"],
        function() return not export.fullShare end,
        function(v)
            export.fullShare = not v
            Render()
        end,
        "GameFontHighlightSmall"
    )
    export.onlyNew:SetPoint("TOPLEFT", 14, -94)

    -- share string: where to upload it. Addon text cannot be clicked open, so the address is a
    -- copyable field (selected on click) instead of a comment inside the share string.
    if ns.UPLOAD_URL then
        local up = CreateFrame("Frame", nil, export)
        up:SetPoint("TOPRIGHT", -34, -94)
        up:SetSize(360, 22)
        up.input = W.Input(up, 250)
        up.input:SetPoint("RIGHT", 0, 0)
        up.input:SetText(ns.UPLOAD_URL)
        up.input:SetCursorPosition(0)
        -- read-only: typing puts the address back
        up.input:SetScript("OnTextChanged", function(self, user)
            if user then self:SetText(ns.UPLOAD_URL) end
        end)
        up.input:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
        up.input:SetScript("OnEditFocusLost", function(self) self:HighlightText(0, 0) end)
        up.label = up:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        up.label:SetPoint("RIGHT", up.input, "LEFT", -10, 0)
        up.label:SetText(L["Upload at:"])
        export.upload = up
    else
        export.upload = false
    end

    -- full export: which sections
    export.sectionFrame = CreateFrame("Frame", nil, export)
    export.sectionFrame:SetPoint("TOPLEFT", 14, -64)
    export.sectionFrame:SetSize(750, 52)
    for i, sec in ipairs(ns.Export.SECTIONS) do
        local cb = W.Check(export.sectionFrame, sec.label, function() return export.sections[sec.id] end, function(v)
            export.sections[sec.id] = v or nil
            Render()
        end)
        local col, row = (i - 1) % 6, math.floor((i - 1) / 6)
        cb:SetPoint("TOPLEFT", col * 125, -row * 24)
    end

    export.text = W.ScrollText(export, false)
    export.text:SetPoint("TOPLEFT", 16, -120)
    export.text:SetPoint("BOTTOMRIGHT", -34, 44)
    local all = W.Button(export, L["Select all"], 110, function()
        export.text.edit:SetFocus()
        export.text.edit:HighlightText()
    end)
    all:SetPoint("BOTTOMLEFT", 14, 12)
    export.status = export:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    export.status:SetPoint("LEFT", all, "RIGHT", 12, 0)
    local copy = export:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    copy:SetPoint("BOTTOMRIGHT", -36, 18)
    copy:SetText(L["select all, Ctrl+C"])
    -- share string: the player confirms the upload, so the upload reminder waits for new drops
    -- (the addon cannot see the website)
    export.confirm = W.Button(export, L["I uploaded it"], 130, function() UI.ConfirmUpload() end)
    export.confirm:SetPoint("LEFT", all, "RIGHT", 8, 0)
    export.confirm:Hide()
    -- after the upload: website-only data (Web.lua) can leave the saved file
    export.drop = W.Button(export, L["Drop website data"], 150, function() UI.DropWebData() end)
    export.drop:SetPoint("LEFT", export.confirm, "RIGHT", 8, 0)
    export.drop:Hide()
    export.status:ClearAllPoints()
    export.status:SetPoint("LEFT", export.confirm, "RIGHT", 12, 0)
    -- the tutorial explains the upload
    export.help = export.upload and ns.Tutorial.Attach("export", export, -14, 14)
end

function UI.ExportFrame() return export end

-- fmt: "string" (default) or "json"
function UI.ShowExport(fmt)
    if not export then CreateExport() end
    export.fmt = fmt == "json" and "json" or "string"
    export:Show()
    Render()
end

-- The shown share string was uploaded (export window button).
function UI.ConfirmUpload()
    if not (export and export.fmt == "string" and export.shownInfo) then return false end
    ns.Progress.NoteShared(export.shownInfo.drops)
    -- everything up to this revision is on the website now (Web.UploadedRev)
    local meta = ns.db.meta
    meta.uploaded = math.max(tonumber(meta.uploaded) or 0, export.shownInfo.rev or 0)
    export.confirm:Disable()
    local _, uploaded = ns.Web.Counts()
    export.drop:SetShown(uploaded > 0)
    export.drop:Enable()
    export.status:ClearAllPoints()
    export.status:SetPoint("LEFT", uploaded > 0 and export.drop or export.confirm, "RIGHT", 12, 0)
    export.status:SetText(L["Thank you! The upload reminder now waits for new drops."])
    return true
end

-- Export window button after the upload: drops the uploaded website-only data.
function UI.DropWebData()
    if not export then return end
    export.drop:Disable()
    export.status:SetText(ns.Web.DropUploaded())
end

-- For tests: what the export window shows.
function UI.ExportState()
    if not export then return nil end
    return {
        fmt = export.fmt,
        text = export.shownText,
        sections = export.sections,
        hint = export.hint:GetText(),
        onlyNew = export.onlyNew:IsShown() and not export.fullShare,
        upload = export.upload and export.upload:IsShown() and export.upload.input:GetText() or nil,
        confirm = export.confirm:IsShown(),
        drop = export.drop:IsShown(),
    }
end

-- ---------------------------------------------------------------- web link

local web
function UI.ShowWebLink(url)
    if not url then return end
    if not web then
        web = W.Window("WorldCodexWebLinkFrame", "WorldCodex - " .. L["Web link"], 460, 110)
        web.input = W.Input(web, 420)
        web.input:SetPoint("TOP", 0, -46)
        web.hint = web:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        web.hint:SetPoint("TOP", web.input, "BOTTOM", 0, -8)
        web.hint:SetText(L["select all, Ctrl+C"])
    end
    web.input:SetText(url)
    web:Show()
    web.input:SetFocus()
    web.input:HighlightText()
end
ns.WebLink = function(kind, id) UI.ShowWebLink(ns.WebUrl(kind, id)) end

-- ---------------------------------------------------------------- import

local import
function UI.ShowImport()
    if not import then
        import = TextWindow(
            "WorldCodexImportFrame",
            "WorldCodex - " .. L["Import"] .. " (" .. L["paste a share string"] .. ")",
            false
        )
        import.status = import:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        import.status:SetPoint("BOTTOMLEFT", 250, 18)
        local b = W.Button(import, L["Import"], 110, function()
            local ok, res = ns.Report.Import(import.text:GetText())
            if ok then
                import.status:SetText(string.format("|cff00ff00" .. L["imported %d sources"] .. "|r", res))
                ns.Print(string.format(L["imported %d sources"], res))
            else
                import.status:SetText("|cffff4040" .. tostring(res) .. "|r")
            end
        end)
        b:SetPoint("BOTTOMLEFT", 14, 12)
        local clear = W.Button(import, L["Clear"], 110, function()
            import.text:SetText("")
            import.status:SetText("")
        end)
        clear:SetPoint("LEFT", b, "RIGHT", 8, 0)
    end
    import.text:SetText("")
    import.status:SetText("")
    import:Show()
    import.text.edit:SetFocus()
end

return UI
