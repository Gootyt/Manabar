-- Manabar: one bar per player. The mana (secret-safe), its color, the state
-- texts (offline, dead) and the drinking indicator.

local _, ns = ...
local S = ns.state
local Plain, Call, Debug = ns.Plain, ns.Call, ns.Debug
local wipe, issecretvalue = ns.wipe, ns.issecretvalue
local curves = ns.curves
local GradientRGB = ns.GradientRGB
local FONT, PT_MANA, PCT_EPSILON = ns.FONT, ns.PT_MANA, ns.PCT_EPSILON

local STATE_COLOR = { 0.4, 0.4, 0.4 } -- offline / dead / unknown
local MANA_COLOR  = { 0.3, 0.55, 1 }  -- when no color can be worked out
local MAX_AURAS   = 40

local BAR_TEXTURE       = "Interface\\TargetingFrame\\UI-StatusBar"
local DRINK_ICON        = "Interface\\Icons\\INV_Drink_07"
local UNKNOWN_SPEC_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
ns.BAR_TEXTURE, ns.UNKNOWN_SPEC_ICON = BAR_TEXTURE, UNKNOWN_SPEC_ICON

-- The drinking buff is recognised by name. The localized name comes from these
-- spell IDs ("Drink"); the English names are a fallback.
local DRINK_SPELL_IDS = { 430, 431, 432, 1133, 1135, 1137, 22734 }
local DRINK_NAMES     = { "Drink", "Food & Drink", "Refreshment" }

-- Sample players for /manabar test, in display order (role groups).
ns.FAKE_PLAYERS = {
    { name = "Aelinor", role = "HEALER",  specID = 257, value = 0.97, rate = -0.03 },
    { name = "Borak",   role = "HEALER",  specID = 264, value = 0.40, rate = 0.08, drinking = true },
    { name = "Celeste", role = "HEALER",  specID = 65,  value = 0.63, rate = -0.05 },
    { name = "Elyra",   role = "HEALER",  specID = 256, state = "offline" },
    { name = "Dorn",    role = "DAMAGER", specID = 64,  value = 0.18, rate = -0.02 },
    { name = "Faelan",  role = "DAMAGER", specID = 258, value = 0.72, rate = -0.04 },
    { name = "Brom",    role = "TANK",    specID = 66,  value = 0.55, rate = -0.01 },
}

-------------------------------------------------------------------------------
-- Drinking detection
-------------------------------------------------------------------------------

local drinkNames, drinkNameList = {}, {}
local drinkScanners = {}

local function AddDrinkName(name)
    if type(name) == "string" and name ~= "" and not drinkNames[name] then
        drinkNames[name] = true
        drinkNameList[#drinkNameList + 1] = name
    end
end

function ns.BuildDrinkNames()
    for i = 1, #DRINK_NAMES do AddDrinkName(DRINK_NAMES[i]) end
    local getName = (C_Spell and C_Spell.GetSpellName) or GetSpellInfo
    for i = 1, #DRINK_SPELL_IDS do
        AddDrinkName(Plain((Call(getName, DRINK_SPELL_IDS[i]))))
    end
end

local function DrinkByName(unit)
    local get = C_UnitAuras.GetAuraDataBySpellName
    for i = 1, #drinkNameList do
        if get(unit, drinkNameList[i], "HELPFUL") then return true end
    end
    return false
end

local function DrinkByIndex(unit)
    local get = C_UnitAuras.GetAuraDataByIndex
    for i = 1, MAX_AURAS do
        local aura = get(unit, i, "HELPFUL")
        if not aura then break end
        local name = Plain(aura.name)
        if name and drinkNames[name] then return true end
    end
    return false
end

function ns.BuildDrinkScanners()
    wipe(drinkScanners)
    if C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName then
        drinkScanners[#drinkScanners + 1] = DrinkByName
    end
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        drinkScanners[#drinkScanners + 1] = DrinkByIndex
    end
end

-- Aura data of other players can be restricted in combat; then the scan finds
-- nothing (or errors) and the unit counts as not drinking. Nobody can drink in
-- combat anyway.
local function IsUnitDrinking(unit)
    for i = 1, #drinkScanners do
        local ok, result = pcall(drinkScanners[i], unit)
        if ok then return result == true end
        Debug(result)
    end
    return false
end

-------------------------------------------------------------------------------
-- Bar updates
-------------------------------------------------------------------------------

local function AnchorName(bar)
    local name = bar.name
    name:ClearAllPoints()
    if bar.iconShown then
        name:SetPoint("LEFT", bar.specIcon, "RIGHT", 3, 0)
    else
        name:SetPoint("LEFT", bar.status, "LEFT", 4, 0)
    end
    if bar.drinking then
        name:SetPoint("RIGHT", bar.drinkIcon, "LEFT", -3, 0)
    else
        name:SetPoint("RIGHT", bar.perc, "LEFT", -4, 0)
    end
end
ns.AnchorName = AnchorName

local function SetDrinking(bar, drinking)
    drinking = drinking and true or false
    if bar.drinking == drinking then return end
    bar.drinking = drinking
    bar.drinkIcon:SetShown(drinking)
    bar.drinkText:SetShown(drinking)
    AnchorName(bar)
end

-- Spec icon at the start of the bar: the spec's icon, or a question mark while
-- the spec is not known yet.
function ns.SetSpecIcon(bar, spec, unknown)
    local texture
    if S.db.specIcons then
        if spec and spec.icon then
            texture = spec.icon
        elseif unknown then
            texture = UNKNOWN_SPEC_ICON
        end
    end
    if texture then bar.specIcon:SetTexture(texture) end
    local shown = texture ~= nil
    if bar.iconShown ~= shown then
        bar.iconShown = shown
        bar.specIcon:SetShown(shown)
        AnchorName(bar)
    end
end

local function SetGray(bar, text)
    local sb = bar.status
    sb:SetMinMaxValues(0, 1)
    sb:SetValue(1)
    sb:GetStatusBarTexture():SetVertexColor(STATE_COLOR[1], STATE_COLOR[2], STATE_COLOR[3])
    bar.perc:SetText(text)
end
ns.SetGray = SetGray

-- state: "offline", "dead" or "nomana" (no mana data, e.g. max mana is 0)
local function ShowState(bar, state)
    if state == "dead" then
        SetGray(bar, S.L.dead)
    elseif state == "offline" then
        SetGray(bar, S.L.offline)
    else
        SetGray(bar, "--")
    end
end

local function SetPlainValue(bar, frac)
    local sb = bar.status
    sb:SetMinMaxValues(0, 1)
    sb:SetValue(frac)
    bar.perc:SetFormattedText("%d%%", math.floor(frac * 100 + PCT_EPSILON))
    sb:GetStatusBarTexture():SetVertexColor(GradientRGB(frac))
end
ns.SetPlainValue = SetPlainValue

local function ApplyColorFromUnit(tex, unit, curve)
    local color = UnitPowerPercent(unit, PT_MANA, false, curve)
    tex:SetVertexColor(color:GetRGB())
end

local function ApplyColorFromFraction(tex, frac, curve)
    tex:SetVertexColor(curve:EvaluateUnpacked(frac))
end

-- Colors a texture by a unit's (possibly secret) mana through a color curve.
local function ApplyCurveColor(tex, unit, frac, curve)
    local ok, err = pcall(ApplyColorFromUnit, tex, unit, curve)
    if ok then return end
    Debug(err)
    ok, err = pcall(ApplyColorFromFraction, tex, frac, curve)
    if ok then return end
    Debug(err)
    tex:SetVertexColor(MANA_COLOR[1], MANA_COLOR[2], MANA_COLOR[3])
end
ns.ApplyCurveColor = ApplyCurveColor

-- UnitPowerPercent through our curve, or through Blizzard's equivalent if the
-- game refuses ours. Returns the value (maybe secret) and whether it came from
-- the fallback.
local function PowerPercent(unit, curve, fallback)
    local ok, v = pcall(UnitPowerPercent, unit, PT_MANA, false, curve)
    if ok and v then return v, false end
    if not ok then Debug(v) end
    if fallback then
        ok, v = pcall(UnitPowerPercent, unit, PT_MANA, false, fallback)
        if ok and v then return v, true end
        if not ok then Debug(v) end
    end
    return nil
end
ns.PowerPercent = PowerPercent

-- Secret-safe path: the values may be secret, they only go into widgets.
-- Returns handled, and the mana fraction when it is not secret.
local function UpdateManaCurve(bar, unit)
    local frac = PowerPercent(unit, curves.frac, curves.constFrac)
    if not frac then return false end
    local sb = bar.status
    sb:SetMinMaxValues(0, 1)
    sb:SetValue(frac)
    local pct, blizzard = PowerPercent(unit, curves.pct, curves.constPct)
    if pct then
        -- Blizzard's ScaleTo100 has no rounding guard (0.29 -> 28.99...): round it
        bar.perc:SetFormattedText(blizzard and "%.0f%%" or "%d%%", pct)
    end
    ApplyCurveColor(sb:GetStatusBarTexture(), unit, frac, curves.color)
    return true, Plain(frac)
end

-- Fallback without curves; does math only on non-secret values. With secret
-- values the bar is still filled by the game and the mana shown as a number.
local function UpdateManaPlain(bar, unit)
    local cur, max = UnitPower(unit, PT_MANA), UnitPowerMax(unit, PT_MANA)
    if issecretvalue(cur) or issecretvalue(max) then
        local sb = bar.status
        sb:SetMinMaxValues(0, max)
        sb:SetValue(cur)
        bar.perc:SetFormattedText("%d", cur)
        sb:GetStatusBarTexture():SetVertexColor(MANA_COLOR[1], MANA_COLOR[2], MANA_COLOR[3])
        return nil
    end
    cur, max = cur or 0, max or 0
    local frac = 0
    if max > 0 then frac = math.min(math.max(cur / max, 0), 1) end
    SetPlainValue(bar, frac)
    return frac
end

local function UpdateMana(bar, unit)
    if S.useCurves then
        local ok, handled, frac = pcall(UpdateManaCurve, bar, unit)
        if ok and handled then return frac end
        if not ok then Debug(handled) end
    end
    local ok, frac = pcall(UpdateManaPlain, bar, unit)
    if ok then return frac end
    Debug(frac)
end

-------------------------------------------------------------------------------
-- Low mana warning: a pulsing red border while the mana is at or below the
-- threshold (not while drinking). With secret mana its alpha comes straight
-- from the game (UnitPowerPercent through the warn curve).
-------------------------------------------------------------------------------

local function SetWarning(bar, alpha)
    if alpha ~= nil then
        local ok, err = pcall(bar.warn.SetAlpha, bar.warn, alpha) -- alpha may be secret
        if not ok then
            Debug(err)
            alpha = nil
        end
    end
    local on = alpha ~= nil
    if bar.warnOn == on then return end
    bar.warnOn = on
    bar.warnPulse:SetShown(on)
    if on then bar.warnAnim:Play() else bar.warnAnim:Stop() end
end

local function UpdateWarning(bar, unit)
    local db = S.db
    if not db.lowManaWarning or bar.drinking or bar.state ~= "ok" then
        SetWarning(bar, nil)
        return
    end
    local alpha -- readable mana: 1 or nil (hidden); secret mana: from the game
    if bar.frac then
        if bar.frac <= db.lowManaThreshold / 100 + 1e-9 then alpha = 1 end
    elseif unit and curves.warn then
        alpha = PowerPercent(unit, curves.warn)
    end
    SetWarning(bar, alpha)
end

local function GetUnitState(unit)
    if Plain(Call(UnitIsConnected, unit)) == false then return "offline" end
    if Plain(Call(UnitIsDeadOrGhost, unit)) then return "dead" end
    if Plain(Call(UnitPowerMax, unit, PT_MANA)) == 0 then return "nomana" end
    return "ok"
end

-- Updates a bar from its unit (or its sample player in test mode). scanAura:
-- also check the drinking buff.
function ns.RefreshBar(bar, scanAura)
    local fake = bar.fake
    if fake then
        bar.state = fake.state or "ok"
        if fake.state then
            bar.frac = nil
            ShowState(bar, fake.state)
            SetDrinking(bar, false)
        else
            bar.frac = fake.value
            SetPlainValue(bar, fake.value)
            SetDrinking(bar, fake.drinking)
        end
        UpdateWarning(bar, nil)
        return
    end

    local unit = bar.unit
    if not unit then return end
    local state = GetUnitState(unit)
    bar.state = state
    if state ~= "ok" then
        bar.frac = nil
        ShowState(bar, state)
        SetDrinking(bar, false)
        UpdateWarning(bar, unit)
        return
    end
    bar.frac = UpdateMana(bar, unit)
    if scanAura then SetDrinking(bar, IsUnitDrinking(unit)) end
    UpdateWarning(bar, unit)
end

-- Player names in their class color (or white).
local function ClassColor(classFile)
    if not classFile then return nil end
    local c = (CUSTOM_CLASS_COLORS and CUSTOM_CLASS_COLORS[classFile])
        or (RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile])
    if type(c) == "table" and type(c.r) == "number" then return c.r, c.g, c.b end
    if C_ClassColor and C_ClassColor.GetClassColor then
        c = Plain(Call(C_ClassColor.GetClassColor, classFile))
        if type(c) == "table" and type(c.r) == "number" then return c.r, c.g, c.b end
    end
end

function ns.SetNameColor(bar)
    local r, g, b
    if S.db.classColors then r, g, b = ClassColor(bar.classFile) end
    bar.name:SetTextColor(r or 1, g or 1, b or 1)
end

function ns.AnimateFakes(elapsed)
    local fakes = ns.FAKE_PLAYERS
    for i = 1, #fakes do
        local f = fakes[i]
        if f.rate then
            local v = f.value + f.rate * elapsed
            if v < 0 then v = 1 elseif v > 1 then v = 0.1 end
            f.value = v
        end
    end
end

-------------------------------------------------------------------------------
-- Widgets
-------------------------------------------------------------------------------

function ns.CreateBar(parent)
    local bar = CreateFrame("Frame", nil, parent, ns.BACKDROP_TEMPLATE)
    if bar.SetBackdrop then
        bar:SetBackdrop({ bgFile = ns.WHITE_TEXTURE, edgeFile = ns.WHITE_TEXTURE, edgeSize = 1 })
        bar:SetBackdropColor(0.05, 0.05, 0.05, 0.75)
        bar:SetBackdropBorderColor(0, 0, 0, 1)
    end

    local sb = CreateFrame("StatusBar", nil, bar)
    sb:SetPoint("TOPLEFT", bar, "TOPLEFT", 1, -1)
    sb:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", -1, 1)
    sb:SetStatusBarTexture(BAR_TEXTURE)
    sb:SetMinMaxValues(0, 1)
    sb:SetValue(0)
    bar.status = sb

    local perc = sb:CreateFontString(nil, "OVERLAY")
    perc:SetFont(FONT, 11, "OUTLINE")
    perc:SetPoint("RIGHT", sb, "RIGHT", -3, 0)
    perc:SetJustifyH("RIGHT")
    bar.perc = perc

    local drinkText = sb:CreateFontString(nil, "OVERLAY")
    drinkText:SetFont(FONT, 10, "OUTLINE")
    drinkText:SetTextColor(0.45, 0.8, 1)
    drinkText:SetPoint("RIGHT", perc, "LEFT", -4, 0)
    drinkText:SetText(S.L.drinking)
    drinkText:Hide()
    bar.drinkText = drinkText

    local drinkIcon = sb:CreateTexture(nil, "OVERLAY")
    drinkIcon:SetTexture(DRINK_ICON)
    drinkIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    drinkIcon:SetSize(14, 14)
    drinkIcon:SetPoint("RIGHT", drinkText, "LEFT", -2, 0)
    drinkIcon:Hide()
    bar.drinkIcon = drinkIcon

    local specIcon = sb:CreateTexture(nil, "OVERLAY")
    specIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    specIcon:SetSize(14, 14)
    specIcon:SetPoint("LEFT", sb, "LEFT", 2, 0)
    specIcon:Hide()
    bar.specIcon = specIcon

    local name = sb:CreateFontString(nil, "OVERLAY")
    name:SetFont(FONT, 11, "OUTLINE")
    name:SetJustifyH("LEFT")
    name:SetWordWrap(false)
    bar.name = name

    -- Low mana warning: red edges in a frame that pulses (the animation) and
    -- whose inner frame gets its alpha from the mana (SetWarning).
    local pulse = CreateFrame("Frame", nil, bar)
    pulse:SetAllPoints(bar)
    pulse:SetFrameLevel(sb:GetFrameLevel() + 2)
    local warn = CreateFrame("Frame", nil, pulse)
    warn:SetAllPoints(pulse)
    for _, e in ipairs({ { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" },
                         { "TOPLEFT", "BOTTOMLEFT" }, { "TOPRIGHT", "BOTTOMRIGHT" } }) do
        local edge = warn:CreateTexture(nil, "OVERLAY")
        edge:SetColorTexture(1, 0.15, 0.1, 1)
        edge:SetPoint(e[1], warn, e[1], 0, 0)
        edge:SetPoint(e[2], warn, e[2], 0, 0)
        if e[1]:sub(1, 3) == e[2]:sub(1, 3) then edge:SetHeight(2) else edge:SetWidth(2) end
    end
    local anim = pulse:CreateAnimationGroup()
    anim:SetLooping("BOUNCE")
    local fade = anim:CreateAnimation("Alpha")
    fade:SetFromAlpha(1)
    fade:SetToAlpha(0.2)
    fade:SetDuration(0.5)
    pulse:Hide()
    bar.warnPulse, bar.warn, bar.warnAnim, bar.warnOn = pulse, warn, anim, false

    bar.drinking, bar.iconShown = false, false
    AnchorName(bar)
    return bar
end

function ns.StyleBar(bar, w, h, fontSize)
    bar:SetSize(w, h)
    bar.name:SetFont(FONT, fontSize, "OUTLINE")
    bar.perc:SetFont(FONT, fontSize, "OUTLINE")
    bar.drinkText:SetFont(FONT, math.max(7, fontSize - 1), "OUTLINE")
    bar.drinkIcon:SetSize(h - 4, h - 4)
    bar.specIcon:SetSize(h - 4, h - 4)
end
