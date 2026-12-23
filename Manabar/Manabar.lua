-- Manabar: the main frame. Layout of the bars, rebuilding the list when the
-- group changes, the refresh loop, position / scale / lock, events and
-- initialization. (Overview of the addon and its files: Core.lua.)

local _, ns = ...
local S = ns.state
local Plain, Call, Print = ns.Plain, ns.Call, ns.Print
local wipe = ns.wipe
local bars, unitToBar, groups, headers = ns.bars, ns.unitToBar, ns.groups, ns.headers
local CreateBar, StyleBar, RefreshBar = ns.CreateBar, ns.StyleBar, ns.RefreshBar
local GetHeader, PlaceTicks, UpdateAverages = ns.EnsureHeader, ns.PlaceTicks, ns.UpdateAverages

local PAD              = 4
local HEADER_HEIGHT    = 16
local BAR_GAP          = 2
local SUMMARY_GAP      = 4
local GROUP_GAP        = 4   -- between the role groups
local DIRTY_INTERVAL   = 0.1  -- seconds between event driven bar updates
local AVERAGE_INTERVAL = 0.25 -- at most 4 average updates a second
local REFRESH_INTERVAL = 0.5  -- seconds between full refreshes (state, roster check)
local AURA_INTERVAL    = 2    -- full refreshes also look for the drinking buff this often
local REBUILD_DELAY    = 0.2  -- debounce for roster rebuilds

local GEAR_ICON = "Interface\\Icons\\INV_Misc_Gear_01"

local frame, titleText, emptyText, gearButton
local dirtyPending = false
local dirtyTimer, refreshTimer, auraTimer = 0, 0, 0
local averagesPending, sinceAverages = false, 0
local rebuildPending = false

-------------------------------------------------------------------------------
-- Layout and the list of bars
-------------------------------------------------------------------------------

local function Layout()
    local db = S.db
    local w, h = db.width, db.height
    local fontSize = math.max(8, math.floor(h * 0.6 + 0.5))
    local y = HEADER_HEIGHT
    for _, header in pairs(headers) do header.used = false end
    for gi, g in ipairs(groups) do
        if gi > 1 then y = y + GROUP_GAP end
        if ns.GroupHasHeader(g) then
            local header = GetHeader(g.role)
            header.used = true
            header:ClearAllPoints()
            header:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
            StyleBar(header, w, h, fontSize)
            PlaceTicks(header, w, h)
            header:Show()
            y = y + h + BAR_GAP
        end
        for i = g.first, g.last do
            local bar = bars[i]
            bar:ClearAllPoints()
            bar:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
            StyleBar(bar, w, h, fontSize)
            bar:Show()
            y = y + h + BAR_GAP
        end
    end
    for _, header in pairs(headers) do
        if not header.used then header:Hide() end
    end
    for i = S.activeBars + 1, #bars do bars[i]:Hide() end
    if S.activeBars == 0 then y = y + h + BAR_GAP end -- room for the placeholder text
    local height = y - BAR_GAP + PAD
    local summaryBar = S.summaryBar
    if ns.SummaryVisible() then
        summaryBar:ClearAllPoints()
        summaryBar:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -(height - PAD + SUMMARY_GAP))
        StyleBar(summaryBar, w, h, fontSize)
        PlaceTicks(summaryBar, w, h)
        height = height + SUMMARY_GAP + h
    end
    frame:SetSize(w + PAD * 2, height)
end
ns.Layout = Layout

local function UpdateVisibility()
    if not frame then return end
    local empty = S.activeBars == 0
    emptyText:SetShown(empty)
    if (S.db.hideInCombat and S.inCombat) or (empty and S.db.locked) then
        frame:Hide()
    else
        frame:Show()
    end
end

-- One bar's error must not stop the others: reported, then the next bar.
local function SafeRefreshBar(bar, scanAura)
    local ok, err = pcall(RefreshBar, bar, scanAura)
    if not ok then ns.ReportError(err) end
end

-- onlyChanged: just the role groups whose bars changed since the last update.
local function SafeUpdateAverages(onlyChanged)
    averagesPending, sinceAverages = false, 0
    local ok, err = pcall(UpdateAverages, onlyChanged)
    if not ok then ns.ReportError(err) end
end

-- Marks the role group of bars[index] for the next average update.
local function MarkChanged(index)
    for _, g in ipairs(groups) do
        if index >= g.first and index <= g.last then
            g.changed = true
            averagesPending = true
            return
        end
    end
end

local function RebuildList()
    S.rosterKey = ns.RosterKey()
    local testMode = S.testMode
    local list = testMode and ns.FAKE_PLAYERS or ns.CollectUnits()
    wipe(unitToBar)
    local activeBars = #list
    S.activeBars = activeBars
    for i = 1, activeBars do
        local info = list[i]
        local bar = bars[i]
        if not bar then
            bar = CreateBar(frame)
            bars[i] = bar
        end
        if testMode then
            local spec = ns.specInfoByID[info.specID]
            bar.unit, bar.fake, bar.guid = nil, info, nil
            bar.classFile = spec and spec.classFile
            bar.name:SetText(info.name)
            ns.SetSpecIcon(bar, spec, false)
        else
            bar.unit, bar.fake, bar.guid = info.unit, nil, info.guid
            bar.classFile = info.classFile
            bar.name:SetText(info.name or Call(UnitName, info.unit) or "?")
            ns.SetSpecIcon(bar, info.spec, info.specUnknown)
            unitToBar[info.unit] = bar
            if info.isSelf then unitToBar.player = bar end
        end
        ns.SetNameColor(bar)
        bar.dirty, bar.dirtyAura = nil, nil
        SafeRefreshBar(bar, true)
    end
    for i = activeBars + 1, #bars do
        local bar = bars[i]
        bar.unit, bar.fake, bar.guid, bar.state, bar.frac, bar.classFile = nil, nil, nil, nil, nil, nil
    end
    wipe(groups)
    for i = 1, activeBars do
        local role = list[i].role or "UNKNOWN"
        local g = groups[#groups]
        if not g or g.role ~= role then
            g = { role = role, first = i }
            groups[#groups + 1] = g
        end
        g.last = i
    end
    ns.UpdateHeaderTexts()
    Layout()
    SafeUpdateAverages()
    UpdateVisibility()
end

-- Builds the list of bars anew (an error is reported, not raised).
local function Rebuild()
    if not frame then return end
    ns.Protect(RebuildList)
end
ns.Rebuild = Rebuild

-- force: also in combat (the settings changed). Otherwise a fight only rebuilds
-- the list when the group itself changed; the rest waits until it ends.
local function ScheduleRebuild(force)
    if not force and S.inCombat and S.rosterKey == ns.RosterKey() then return end
    if rebuildPending then return end
    if C_Timer and C_Timer.After then
        rebuildPending = true
        C_Timer.After(REBUILD_DELAY, function()
            rebuildPending = false
            Rebuild()
        end)
    else
        Rebuild()
    end
end
ns.ScheduleRebuild = ScheduleRebuild

-- Bars are refreshed by events (mana, auras, connection) at most every
-- DIRTY_INTERVAL; the averages follow at most every AVERAGE_INTERVAL, only for
-- the role groups that changed. A full refresh every REFRESH_INTERVAL catches
-- what has no event (dead / alive) and checks the roster.
local function OnUpdate(_, elapsed)
    local activeBars = S.activeBars
    if S.testMode then
        ns.AnimateFakes(elapsed)
        for i = 1, activeBars do SafeRefreshBar(bars[i], true) end
        SafeUpdateAverages()
        return
    end

    sinceAverages = sinceAverages + elapsed
    refreshTimer = refreshTimer + elapsed
    auraTimer = auraTimer + elapsed
    if refreshTimer >= REFRESH_INTERVAL then
        refreshTimer, dirtyTimer, dirtyPending = 0, 0, false
        if ns.RosterChanged() then
            Rebuild()
            return
        end
        local scanAuras = auraTimer >= AURA_INTERVAL
        if scanAuras then auraTimer = 0 end
        for i = 1, activeBars do
            local bar = bars[i]
            local scanAura = scanAuras or bar.dirtyAura
            bar.dirty, bar.dirtyAura = nil, nil
            SafeRefreshBar(bar, scanAura)
        end
        SafeUpdateAverages()
        return
    end

    if dirtyPending then
        dirtyTimer = dirtyTimer + elapsed
        if dirtyTimer >= DIRTY_INTERVAL then
            dirtyTimer, dirtyPending = 0, false
            for i = 1, activeBars do
                local bar = bars[i]
                if bar.dirty then
                    local scanAura = bar.dirtyAura
                    bar.dirty, bar.dirtyAura = nil, nil
                    SafeRefreshBar(bar, scanAura)
                    MarkChanged(i)
                end
            end
        end
    end
    if averagesPending and sinceAverages >= AVERAGE_INTERVAL then
        SafeUpdateAverages(true)
    end
end

-- While the main frame is hidden (locked with nothing to show, "only out of
-- combat" in a fight, or the whole interface hidden) its OnUpdate does not
-- run. The roster check goes on here, so a group change that came without a
-- roster event is still noticed.
local hiddenTimer = 0

local function Watchdog(_, elapsed)
    if not frame or frame:IsVisible() then
        hiddenTimer = 0
        return
    end
    hiddenTimer = hiddenTimer + elapsed
    if hiddenTimer < REFRESH_INTERVAL then return end
    hiddenTimer = 0
    if ns.RosterChanged() then Rebuild() end
end

-------------------------------------------------------------------------------
-- Position, scale, lock
-------------------------------------------------------------------------------

-- The window position is kept per character (ManabarCharDB) or shared by all
-- characters (ManabarDB), as set in the options. It is saved as the top left
-- corner in UIParent units, so it does not depend on the window's scale, and
-- the window grows downwards when players join.
local function PositionStore()
    if S.db.perCharacter and S.charDb then return S.charDb end
    return S.db
end

local function SavedPosition()
    local pos = PositionStore().pos
    if type(pos) == "table" and type(pos.x) == "number" and type(pos.y) == "number" then return pos end
end

local function ApplyPosition()
    frame:ClearAllPoints()
    local pos = SavedPosition()
    if pos then
        local scale = frame:GetScale() -- offsets are in the frame's own scale
        frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos.x / scale, pos.y / scale)
    else
        frame:SetPoint("TOPLEFT", UIParent, "CENTER", -(S.db.width / 2 + PAD), 250)
    end
end

-- Remembers where the window is now (in the active store).
local function SavePosition()
    local left, top = Plain(frame:GetLeft()), Plain(frame:GetTop())
    if left and top then
        local scale = frame:GetScale()
        PositionStore().pos = { x = left * scale, y = top * scale, ui = true }
    end
    ApplyPosition()
end

-- Versions before 1.9 saved the position in the frame's own scale.
local function MigratePosition(db)
    local pos = db.pos
    if type(pos) == "table" and not pos.ui and type(pos.x) == "number" and type(pos.y) == "number" then
        local scale = tonumber(db.scale) or 1
        db.pos = { x = pos.x * scale, y = pos.y * scale, ui = true }
    end
end

local function StopMoving()
    if frame.isMoving then
        frame:StopMovingOrSizing()
        frame.isMoving = nil
        if frame.SetUserPlaced then frame:SetUserPlaced(false) end
        SavePosition()
    end
end

-- The saved position is scale independent: the top left corner stays put.
local function SetScaleKeepPosition(scale)
    if not SavedPosition() then SavePosition() end -- from the default place
    S.db.scale = scale
    frame:SetScale(scale)
    ApplyPosition()
end

-- Window size from the settings window or /manabar scale / width / height.
-- Returns the value applied.
function ns.SetSize(key, value)
    if key == "scale" then
        SetScaleKeepPosition(value)
    else
        S.db[key] = value
        Layout()
    end
    return value
end

function ns.ResetPositionAndSize()
    local db, defaults = S.db, ns.DEFAULTS
    PositionStore().pos = nil
    db.scale, db.width, db.height = defaults.scale, defaults.width, defaults.height
    frame:SetScale(db.scale)
    ApplyPosition()
    Layout()
    ns.RefreshOptionsWindow()
end

local function ApplyLock()
    local locked = S.db.locked
    if locked then StopMoving() end
    frame:EnableMouse(not locked)
    if frame.SetBackdropBorderColor then
        if locked then
            frame:SetBackdropBorderColor(0, 0, 0, 0.8)
        else
            frame:SetBackdropBorderColor(1, 0.82, 0, 1)
        end
    end
    if locked then ns.HideTooltip(frame) end
    UpdateVisibility()
end

local function SetLocked(locked)
    S.db.locked = locked and true or false
    ApplyLock()
    ns.RefreshOptionsWindow()
    Print(S.db.locked and S.L.locked or S.L.unlocked)
end
ns.SetLocked = SetLocked

function ns.ToggleLock()
    SetLocked(not S.db.locked)
end

function ns.SetTestMode(on)
    S.testMode = on and true or false
    Print(S.testMode and S.L.testOn or S.L.testOff)
    Rebuild()
    ns.RefreshOptionsWindow()
end

local function ApplyTexts()
    local L = S.L
    titleText:SetText(L.title)
    emptyText:SetText(L.empty)
    S.summaryBar.name:SetText(L.average)
    S.summaryBar.drinkText:SetText(L.drinking)
    for i = 1, #bars do bars[i].drinkText:SetText(L.drinking) end
    ns.UpdateHeaderTexts()
    if ns.ApplyOptionsTexts then ns.ApplyOptionsTexts() end
end

-- code: a key of ns.STRINGS (Locales.lua). Returns false if there is none.
function ns.SetLanguage(code)
    local texts = ns.STRINGS and ns.STRINGS[code]
    if not texts then return false end
    S.db.lang, S.L = code, texts
    ApplyTexts()
    Rebuild()
    return true
end

local function CreateMainFrame()
    frame = CreateFrame("Frame", "ManabarFrame", UIParent, ns.BACKDROP_TEMPLATE)
    S.frame = frame
    frame:SetFrameStrata("MEDIUM")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:RegisterForDrag("LeftButton")
    if frame.SetBackdrop then
        frame:SetBackdrop({ bgFile = ns.WHITE_TEXTURE, edgeFile = ns.WHITE_TEXTURE, edgeSize = 1 })
        frame:SetBackdropColor(0, 0, 0, 0.35)
    end

    titleText = frame:CreateFontString(nil, "OVERLAY")
    titleText:SetFont(ns.FONT, 10, "OUTLINE")
    titleText:SetTextColor(1, 0.82, 0)
    titleText:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + 1, -3)

    emptyText = frame:CreateFontString(nil, "OVERLAY")
    emptyText:SetFont(ns.FONT, 10, "OUTLINE")
    emptyText:SetTextColor(0.7, 0.7, 0.7)
    emptyText:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + 2, -(HEADER_HEIGHT + 3))

    -- Gear icon: opens the settings window. It stays clickable when the frame
    -- is locked (the frame itself is click-through then).
    gearButton = CreateFrame("Button", nil, frame)
    gearButton:SetSize(13, 13)
    gearButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -3, -2)
    local gearIcon = gearButton:CreateTexture(nil, "ARTWORK")
    gearIcon:SetAllPoints(gearButton)
    gearIcon:SetTexture(GEAR_ICON)
    gearIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    gearButton:SetAlpha(0.75)
    gearButton:SetScript("OnClick", ns.ToggleOptionsWindow)
    gearButton:SetScript("OnEnter", function(self)
        self:SetAlpha(1)
        ns.ShowTooltip(self, "ANCHOR_TOP", S.L.gearTip, "/manabar")
    end)
    gearButton:SetScript("OnLeave", function(self)
        self:SetAlpha(0.75)
        ns.HideTooltip(self)
    end)

    S.summaryBar = ns.CreateAverageBar(frame)

    frame:SetScript("OnDragStart", function(self)
        if S.db.locked then return end
        self:StartMoving()
        self.isMoving = true
    end)
    frame:SetScript("OnDragStop", StopMoving)
    frame:SetScript("OnHide", StopMoving)
    frame:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" and not S.db.locked then SetLocked(true) end
    end)
    frame:SetScript("OnEnter", function(self)
        if not S.db.locked then
            ns.ShowTooltip(self, "ANCHOR_TOP", "Manabar", S.L.tipDrag, { S.L.tipLock, 0.7, 0.7, 0.7 })
        end
    end)
    frame:SetScript("OnLeave", ns.HideTooltip)
    frame:SetScript("OnUpdate", function(self, elapsed) ns.Protect(OnUpdate, self, elapsed) end)
end

-------------------------------------------------------------------------------
-- Settings API (Options.lua, Commands.lua)
-------------------------------------------------------------------------------

-- Refreshes every bar and average now (after a display setting changed).
local function RefreshAll()
    for i = 1, S.activeBars do SafeRefreshBar(bars[i], false) end
    SafeUpdateAverages()
end

function ns.SetOption(key, value)
    S.db[key] = value
    if key == "locked" then
        ApplyLock()
    elseif key == "hideInCombat" then
        UpdateVisibility()
    elseif key == "summary" or key == "roleHeaders" or key == "singleHeaders" then
        Layout()
        SafeUpdateAverages()
    elseif key == "showSelf" or key == "showUnknown" or key == "specIcons" or key == "healersInCombat" then
        ScheduleRebuild(true)
    elseif key == "classColors" then
        for i = 1, S.activeBars do ns.SetNameColor(bars[i]) end
    elseif key == "lowManaWarning" then
        RefreshAll()
    elseif key == "perCharacter" then
        -- the window stays where it is: its place goes to the new store
        if not S.charDb then S.db.perCharacter = false end
        SavePosition()
    elseif key == "minimapIcon" then
        if ns.UpdateMinimapButton then ns.UpdateMinimapButton() end
    end
end

-- Low mana warning threshold in percent (settings window, /manabar warn).
function ns.SetWarnThreshold(percent)
    S.db.lowManaThreshold = percent
    ns.BuildWarnCurve()
    RefreshAll()
end
function ns.SetRoleEnabled(role, enabled)
    S.db.roles[role] = enabled and true or false
    ScheduleRebuild(true)
end

-------------------------------------------------------------------------------
-- Events and initialization
-------------------------------------------------------------------------------

local EVENT_KIND = {
    UNIT_POWER_FREQUENT = "unit",
    UNIT_POWER_UPDATE = "unit",
    UNIT_MAXPOWER = "unit",
    UNIT_DISPLAYPOWER = "unit",
    UNIT_CONNECTION = "unit",
    UNIT_AURA = "aura",
    GROUP_ROSTER_UPDATE = "roster",
    GROUP_LEFT = "roster",
    GROUP_JOINED = "roster",
    GROUP_FORMED = "roster",
    PLAYER_ENTERING_WORLD = "roster",
    PLAYER_ROLES_ASSIGNED = "roster",
    ROLE_CHANGED_INFORM = "roster",
    ACTIVE_PLAYER_SPECIALIZATION_CHANGED = "roster",
    PLAYER_TALENT_UPDATE = "roster",
    UNIT_NAME_UPDATE = "roster",
    PLAYER_SPECIALIZATION_CHANGED = "spec",
    INSPECT_READY = "inspect",
    PLAYER_REGEN_DISABLED = "combat",
    PLAYER_REGEN_ENABLED = "combat",
}

local eventFrame = CreateFrame("Frame")

local function Initialize()
    if type(ManabarDB) ~= "table" then ManabarDB = {} end
    local db = ManabarDB
    S.db = db
    for k, v in pairs(ns.DEFAULTS) do
        if db[k] == nil then db[k] = v end
    end
    for _, key in ipairs({ "include", "exclude" }) do
        if type(db[key]) ~= "table" then db[key] = {} end
    end
    if type(db.roles) ~= "table" then db.roles = {} end
    for role, on in pairs(ns.DEFAULT_ROLES) do
        if db.roles[role] == nil then db.roles[role] = on end
    end
    db.specs = nil -- the class / spec filter of versions 1.1 - 1.4
    MigratePosition(db)
    if type(ManabarCharDB) ~= "table" then ManabarCharDB = {} end
    S.charDb = ManabarCharDB
    S.L = (ns.STRINGS and (ns.STRINGS[db.lang] or ns.STRINGS.hu)) or S.L
    S.inCombat = (Plain(Call(UnitAffectingCombat, "player")) or Plain(Call(InCombatLockdown))) and true or false

    ns.BuildCurves()
    ns.BuildWarnCurve()
    ns.BuildDrinkNames()
    ns.BuildDrinkScanners()
    ns.BuildSpecData()
    CreateMainFrame()
    frame:SetScale(db.scale)
    ApplyPosition()
    ApplyTexts()
    ApplyLock()

    for event in pairs(EVENT_KIND) do
        -- Unknown events raise an error on modern clients; skip those quietly.
        pcall(eventFrame.RegisterEvent, eventFrame, event)
    end

    Rebuild()
    if ns.CreateMinimapButton then ns.CreateMinimapButton() end

    if not db.welcomed then
        db.welcomed = true
        Print(S.L.welcome)
    end
end

local function OnEvent(event, arg1, arg2)
    local kind = EVENT_KIND[event]
    if kind == "unit" or kind == "aura" then
        -- power events name the power type: energy or rage do not matter here
        if (event == "UNIT_POWER_FREQUENT" or event == "UNIT_POWER_UPDATE")
                and type(Plain(arg2)) == "string" and arg2 ~= "MANA" then
            return
        end
        local bar = unitToBar[arg1]
        if bar then
            bar.dirty = true
            if kind == "aura" then bar.dirtyAura = true end
            dirtyPending = true
        end
    elseif kind == "roster" then
        if event == "UNIT_NAME_UPDATE" and not ns.IsGroupToken(arg1) then return end
        if event == "PLAYER_ENTERING_WORLD" then ns.BuildDrinkNames() end
        ScheduleRebuild()
    elseif kind == "spec" then
        ns.OnSpecChanged(arg1)
    elseif kind == "inspect" then
        ns.OnInspectReady(arg1)
    elseif kind == "combat" then
        -- Rebuild at once: "healers in combat" changes the list (remembered
        -- identities keep it working while the game hides names in a fight).
        S.inCombat = (event == "PLAYER_REGEN_DISABLED")
        Rebuild()
        if not S.inCombat then ns.ScheduleInspect() end
    end
end

eventFrame:SetScript("OnEvent", function(self, event, arg1, arg2)
    if event == "ADDON_LOADED" then
        if arg1 == ns.ADDON_NAME then
            self:UnregisterEvent("ADDON_LOADED")
            Initialize()
        end
        return
    end
    if S.db then ns.Protect(OnEvent, event, arg1, arg2) end
end)
eventFrame:SetScript("OnUpdate", function(self, elapsed) ns.Protect(Watchdog, self, elapsed) end)
eventFrame:RegisterEvent("ADDON_LOADED")

-------------------------------------------------------------------------------
-- Shared with the other files (and the offline tests in tests/)
-------------------------------------------------------------------------------

ns.GetDB = function() return S.db end
ns.GetL = function() return S.L end
ns.GetActiveBars = function() return S.activeBars end
ns.GetSummaryBar = function() return S.summaryBar end
ns.GetGroups = function() return groups end
ns.GetGearButton = function() return gearButton end
ns.IsTestMode = function() return S.testMode end
