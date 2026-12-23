-- Manabar: average bars. A header per role group (role icon, role name with
-- the number of players and their average mana) and the overall average at
-- the bottom. While the game keeps the mana secret, the game itself draws the
-- average (see LayoutSegments); the addon never learns it.

local _, ns = ...
local S = ns.state
local curves = ns.curves
local wipe, Debug = ns.wipe, ns.Debug
local bars, headers, groups = ns.bars, ns.headers, ns.groups
local CreateBar, AnchorName = ns.CreateBar, ns.AnchorName
local SetGray, SetPlainValue = ns.SetGray, ns.SetPlainValue
local PowerPercent, ApplyCurveColor = ns.PowerPercent, ns.ApplyCurveColor
local BAR_TEXTURE, UNKNOWN_SPEC_ICON = ns.BAR_TEXTURE, ns.UNKNOWN_SPEC_ICON

-- Group roles with Blizzard's role icons (group finder).
local ROLE_TEXT = { HEALER = "roleHealer", DAMAGER = "roleDamager", TANK = "roleTank", UNKNOWN = "roleUnknown" }
local ROLE_ICONS = "Interface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES"
local ROLE_COORDS = {
    HEALER  = { 20 / 64, 39 / 64, 1 / 64, 20 / 64 },
    DAMAGER = { 20 / 64, 39 / 64, 22 / 64, 41 / 64 },
    TANK    = { 0, 19 / 64, 22 / 64, 41 / 64 },
}
ns.ROLE_ICONS, ns.ROLE_COORDS = ROLE_ICONS, ROLE_COORDS

local okBars = {} -- scratch: the bars that count for an average

-- With role headers on, a role group gets one if it has two or more players
-- (a single player's header would only repeat the bar), or if headers for a
-- single player are on too.
function ns.GroupHasHeader(g)
    return S.db.roleHeaders and (S.db.singleHeaders or g.last > g.first)
end

-- The overall average at the bottom: only when it adds something (with role
-- headers: when more than one role is shown).
function ns.SummaryVisible()
    if not S.db.summary or S.activeBars < 2 then return false end
    return not S.db.roleHeaders or #groups >= 2
end

-- Visual average for secret mana. Addon code may not add secret values up, but
-- the game can draw them: n segment bars, each 1/n of the width, are chained so
-- that every segment starts where the previous one's fill ends. The filled
-- length is then exactly the average. The segments' own fills are invisible;
-- the visible fill is painted by n additive layers (red -> green, alpha 2/n)
-- that add up, clamped, to the GRADIENT color of the average. The addon never
-- learns the average itself.
local function LayoutSegments(sb, n)
    local w, h = S.db.width - 2, S.db.height - 2
    if sb.segN == n and sb.segW == w and sb.segH == h then return end
    sb.segN, sb.segW, sb.segH = n, w, h
    local segments, paints = sb.segments, sb.paints
    for i = 1, n do
        local seg = segments[i]
        if not seg then
            seg = CreateFrame("StatusBar", nil, sb.stack)
            seg:SetStatusBarTexture(BAR_TEXTURE)
            seg:SetStatusBarColor(0, 0, 0, 0) -- only its geometry is used
            seg:SetMinMaxValues(0, 1)
            seg:SetValue(0)
            segments[i] = seg
        end
        seg:ClearAllPoints()
        if i == 1 then
            seg:SetPoint("TOPLEFT", sb.stack, "TOPLEFT", 0, 0)
        else
            seg:SetPoint("TOPLEFT", segments[i - 1]:GetStatusBarTexture(), "TOPRIGHT", 0, 0)
        end
        seg:SetSize(w / n, h)
        seg:Show()
    end
    for i = n + 1, #segments do segments[i]:Hide() end

    local fillEnd = segments[n]:GetStatusBarTexture()
    sb.paintBase:ClearAllPoints()
    sb.paintBase:SetPoint("TOPLEFT", sb.stack, "TOPLEFT", 0, 0)
    sb.paintBase:SetPoint("BOTTOMRIGHT", fillEnd, "BOTTOMRIGHT", 0, 0)
    for i = 1, n do
        local paint = paints[i]
        if not paint then
            paint = sb.stack:CreateTexture(nil, "ARTWORK")
            paint:SetTexture(BAR_TEXTURE)
            paint:SetBlendMode("ADD")
            paints[i] = paint
        end
        paint:ClearAllPoints()
        paint:SetPoint("TOPLEFT", sb.stack, "TOPLEFT", 0, 0)
        paint:SetPoint("BOTTOMRIGHT", fillEnd, "BOTTOMRIGHT", 0, 0)
        paint:SetAlpha(n == 1 and 1 or 2 / n)
        paint:Show()
    end
    for i = n + 1, #paints do paints[i]:Hide() end
end

local function ShowVisualAverage(sb, n)
    LayoutSegments(sb, n)
    for i = 1, n do
        local unit = okBars[i].unit
        local frac = PowerPercent(unit, curves.frac, curves.constFrac)
        sb.segments[i]:SetValue(frac or 0)
        ApplyCurveColor(sb.paints[i], unit, frac, n == 1 and curves.color or curves.rg)
    end
end

-- Average of bars[from..to] (offline / dead ones do not count) on an average
-- bar: an exact percentage while the mana values are readable, the visual
-- average while the game keeps them secret.
local function UpdateAverageBar(sb, from, to)
    local sum, secret = 0, false
    wipe(okBars)
    for i = from, to do
        local bar = bars[i]
        if bar.state == "ok" then
            okBars[#okBars + 1] = bar
            if bar.frac then
                sum = sum + bar.frac
            elseif bar.unit then
                secret = true
            end
        end
    end
    local n = #okBars
    local visual = false
    if n == 0 then
        SetGray(sb, "--")
    elseif not secret then
        SetPlainValue(sb, sum / n)
    elseif S.useCurves then
        local ok, err = pcall(ShowVisualAverage, sb, n)
        if ok then
            visual = true
            sb.status:SetMinMaxValues(0, 1)
            sb.status:SetValue(0)
            sb.perc:SetText("")
        else
            Debug(err)
            SetGray(sb, "?")
        end
    else
        SetGray(sb, "?")
    end
    sb.stack:SetShown(visual)
end

-------------------------------------------------------------------------------
-- Widgets
-------------------------------------------------------------------------------

-- A bar that shows the average mana of other bars: the role headers and the
-- overall summary at the bottom. The visual average (see LayoutSegments) is
-- drawn under its own bar, whose texts and marks stay on top.
function ns.CreateAverageBar(parent)
    local ab = CreateBar(parent)
    ab.name:SetTextColor(1, 0.82, 0)
    local stack = CreateFrame("Frame", nil, ab)
    stack:SetPoint("TOPLEFT", ab, "TOPLEFT", 1, -1)
    stack:SetPoint("BOTTOMRIGHT", ab, "BOTTOMRIGHT", -1, 1)
    stack:SetFrameLevel(ab:GetFrameLevel() + 1)
    ab.status:SetFrameLevel(ab:GetFrameLevel() + 2)
    stack:Hide()
    local paintBase = stack:CreateTexture(nil, "BACKGROUND")
    paintBase:SetColorTexture(0, 0, 0, 1) -- the additive paints start from black
    ab.stack, ab.paintBase = stack, paintBase
    ab.segments, ab.paints = {}, {}
    -- 25 / 50 / 75 % marks, to read the average without a number
    ab.ticks = {}
    for i, f in ipairs({ 0.25, 0.5, 0.75 }) do
        local tick = ab.status:CreateTexture(nil, "ARTWORK", nil, 7)
        tick:SetColorTexture(1, 1, 1, 0.3)
        tick.frac = f
        ab.ticks[i] = tick
    end
    ab:Hide()
    return ab
end

function ns.PlaceTicks(ab, w, h)
    for _, tick in ipairs(ab.ticks) do
        tick:ClearAllPoints()
        tick:SetSize(1, h - 4)
        tick:SetPoint("LEFT", ab.status, "LEFT", (w - 2) * tick.frac, 0)
    end
end

-- The header of a role group: role icon, role name with the number of
-- players, and the role's average mana.
local function GetHeader(role)
    local header = headers[role]
    if header then return header end
    header = ns.CreateAverageBar(S.frame)
    header.role = role
    local icon, coords = header.specIcon, ROLE_COORDS[role]
    if coords then
        icon:SetTexture(ROLE_ICONS)
        icon:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
    else
        icon:SetTexture(UNKNOWN_SPEC_ICON)
    end
    header.iconShown = true
    icon:Show()
    AnchorName(header)
    if header.SetBackdropBorderColor then header:SetBackdropBorderColor(1, 0.82, 0, 0.5) end
    headers[role] = header
    return header
end
ns.EnsureHeader = GetHeader
-- The header of a role if it was ever needed (nil otherwise).
ns.GetHeader = function(role) return headers[role] end

function ns.UpdateHeaderTexts()
    for _, g in ipairs(groups) do
        GetHeader(g.role).name:SetFormattedText("%s (%d)", S.L[ROLE_TEXT[g.role]] or g.role, g.last - g.first + 1)
    end
end

-- Updates the role headers and the overall average. onlyChanged: only the
-- groups marked as changed (g.changed) and, if any, the overall average.
function ns.UpdateAverages(onlyChanged)
    local summaryBar = S.summaryBar
    if not summaryBar then return end
    local anyChanged = false
    for _, g in ipairs(groups) do
        if g.changed then anyChanged = true end
        if ns.GroupHasHeader(g) and (not onlyChanged or g.changed) then
            UpdateAverageBar(GetHeader(g.role), g.first, g.last)
        end
        g.changed = nil
    end
    if ns.SummaryVisible() then
        if not onlyChanged or anyChanged then UpdateAverageBar(summaryBar, 1, S.activeBars) end
        summaryBar:Show()
    else
        summaryBar:Hide()
    end
end
