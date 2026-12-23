-- Manabar: the /manabar commands, and /manabar diag (which values the game
-- lets the addon read right now).

local _, ns = ...
local S = ns.state
local Plain, Call, Print = ns.Plain, ns.Call, ns.Print
local issecretvalue, PT_MANA = ns.issecretvalue, ns.PT_MANA

local function ParseNumber(text)
    if type(text) ~= "string" then return nil end
    return tonumber((text:gsub(",", ".")))
end

-- A number in [minV, maxV] from the command, or nil (and a message).
local function ParseRange(text, minV, maxV, integer)
    local v = ParseNumber(text)
    if not v or v < minV or v > maxV then
        Print(S.L.invalid, (text and text ~= "") and text or "?", minV, maxV)
        return nil
    end
    if integer then v = math.floor(v + 0.5) end
    return v
end

local function SetNumber(key, text, minV, maxV, integer)
    local v = ParseRange(text, minV, maxV, integer)
    if not v then return nil end
    ns.SetSize(key, v)
    ns.RefreshOptionsWindow()
    return v
end

local function ToggleOption(key, label)
    ns.SetOption(key, not S.db[key])
    ns.RefreshOptionsWindow()
    Print(S.L.toggle, label, S.db[key] and S.L.on or S.L.off)
end

local function SortedValues(t)
    local out = {}
    for _, v in pairs(t) do out[#out + 1] = tostring(v) end
    table.sort(out)
    return out
end

local function ManualList(cmd, rest)
    local db, L = S.db, S.L
    local name = rest
    if name == "" then name = Plain((Call(UnitName, "target"))) end
    if type(name) ~= "string" or name == "" then
        Print(L.noName)
        return
    end
    name = name:match("^([^%-]+)") or name -- "Name-Realm" -> "Name"
    local key = name:lower()
    if cmd == "add" then
        db.include[key], db.exclude[key] = name, nil
        Print(L.added, name)
    elseif cmd == "ignore" then
        db.exclude[key], db.include[key] = name, nil
        Print(L.ignored, name)
    else
        db.include[key], db.exclude[key] = nil, nil
        Print(L.removed, name)
    end
    ns.ScheduleRebuild(true)
end

local function PrintLists()
    local L = S.L
    local inc, exc = SortedValues(S.db.include), SortedValues(S.db.exclude)
    Print(L.listAdd, #inc > 0 and table.concat(inc, ", ") or L.none)
    Print(L.listIgn, #exc > 0 and table.concat(exc, ", ") or L.none)
end

local function ShowHelp()
    local help = S.L.help
    for i = 1, #help do
        print(i == 1 and (ns.PREFIX .. help[i]) or help[i])
    end
end

-------------------------------------------------------------------------------
-- /manabar diag
-------------------------------------------------------------------------------

local function DiagValue(fn, ...)
    if type(fn) ~= "function" then return "n/a" end
    local ok, v = pcall(fn, ...)
    if not ok then return "error" end
    if issecretvalue(v) then return "secret" end
    if v == nil then return "nil" end
    if type(v) == "number" then return string.format("%.4g", v) end
    return tostring(v)
end

local function DiagClass(unit)
    local _, classFile = UnitClass(unit)
    return classFile
end

local function DiagGuid(unit)
    local guid = UnitGUID(unit)
    if issecretvalue(guid) or guid == nil then return guid end
    return "ok"
end

local function DiagPercent(unit)
    return UnitPowerPercent(unit, PT_MANA, false, ns.curves.pct)
end

local function Diagnose()
    local bars, activeBars = ns.bars, S.activeBars
    Print("diag: %s, frame %s, bars %d, curves %s, only out of combat %s",
        S.inCombat and "IN COMBAT" or "out of combat", S.frame:IsShown() and "shown" or "hidden",
        activeBars, S.useCurves and "on" or "off", S.db.hideInCombat and "ON" or "off")
    local units = { "player" }
    for i = 1, math.min(activeBars, 8) do
        local unit = bars[i].unit
        if unit and unit ~= "player" then units[#units + 1] = unit end
    end
    for _, unit in ipairs(units) do
        print(string.format("  %s: name=%s class=%s guid=%s role=%s mana=%s max=%s pct=%s",
            unit, DiagValue(UnitName, unit), DiagValue(DiagClass, unit), DiagValue(DiagGuid, unit),
            DiagValue(UnitGroupRolesAssigned, unit), DiagValue(UnitPower, unit, PT_MANA),
            DiagValue(UnitPowerMax, unit, PT_MANA), DiagValue(DiagPercent, unit)))
    end
end

-------------------------------------------------------------------------------
-- /manabar
-------------------------------------------------------------------------------

local function HandleSlash(msg)
    if not S.db then return end
    local L = S.L
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd, rest = (cmd or ""):lower(), rest or ""

    if cmd == "" or cmd == "config" or cmd == "options" then
        ns.ToggleOptionsWindow()
    elseif cmd == "help" or cmd == "?" then
        ShowHelp()
    elseif cmd == "lock" or cmd == "unlock" then
        ns.SetLocked(cmd == "lock")
    elseif cmd == "reset" then
        ns.ResetPositionAndSize()
        Print(L.reset)
    elseif cmd == "scale" then
        local v = SetNumber("scale", rest, 0.5, 3, false)
        if v then Print(L.scale, v) end
    elseif cmd == "width" then
        local v = SetNumber("width", rest, 100, 400, true)
        if v then Print(L.width, v) end
    elseif cmd == "height" then
        local v = SetNumber("height", rest, 12, 40, true)
        if v then Print(L.height, v) end
    elseif cmd == "healers" then
        ToggleOption("healersInCombat", L.optHealersInCombat)
    elseif cmd == "combat" then
        ToggleOption("hideInCombat", L.optHideInCombat)
    elseif cmd == "summary" then
        ToggleOption("summary", L.optSummary)
    elseif cmd == "minimap" then
        ToggleOption("minimapIcon", L.optMinimap)
    elseif cmd == "headers" then
        ToggleOption("roleHeaders", L.optRoleHeaders)
    elseif cmd == "self" then
        ToggleOption("showSelf", L.optShowSelf)
    elseif cmd == "colors" then
        ToggleOption("classColors", L.optClassColors)
    elseif cmd == "warn" then
        if rest == "" then
            ToggleOption("lowManaWarning", L.optLowMana)
        else
            local v = ParseRange(rest, 5, 50, true)
            if v then
                ns.SetWarnThreshold(v)
                ns.RefreshOptionsWindow()
                Print(L.warnThreshold, v)
            end
        end
    elseif cmd == "add" or cmd == "ignore" or cmd == "remove" then
        ManualList(cmd, rest)
    elseif cmd == "list" then
        PrintLists()
    elseif cmd == "test" then
        ns.SetTestMode(not S.testMode)
    elseif cmd == "lang" then
        if ns.SetLanguage(rest:lower()) then
            Print(S.L.lang)
        else
            Print(L.langHelp)
        end
    elseif cmd == "diag" then
        Diagnose()
    elseif cmd == "debug" then
        S.db.debug = not S.db.debug
        ns.ClearDebugHistory()
        Print(S.db.debug and L.debugOn or L.debugOff)
        if S.db.debug and S.lastError then Print(L.lastError, S.lastError) end
    else
        Print(L.unknown, cmd)
    end
end

SLASH_MANABAR1 = "/manabar"
SlashCmdList.MANABAR = HandleSlash
