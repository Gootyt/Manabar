--[[
Manabar - mana bars for WoW Forever
(Interface 16001, runs on the Midnight-based Mainline client)

One bar per player of the selected group roles (healer / dps / tank) in your
party or raid, grouped by role with the healers first. By default every mana
user is shown out of combat and only the healers in combat. Each bar shows the
player's name, the mana percentage and a "drinking" indicator.
The bar color follows the mana: 100% green -> 50% yellow -> 0% red. Role
headers and an optional summary bar at the bottom show averages. The frame can
be dragged while unlocked; the gear icon (or /manabar) opens the settings.

Secret values: WoW Forever ships with Midnight's addon restrictions. In combat
the game may hand addons the mana of other players as "secret" values, which
addon code must not do math on or compare. Mana therefore only flows through
UnitPowerPercent() + curve objects straight into widget methods that accept
secrets (StatusBar:SetValue, FontString:SetFormattedText,
Texture:SetVertexColor). Plain Lua math (like the average) is only done on
values that are known not to be secret.

The files share the addon namespace and load in this order (Manabar.toc):
  Locales.lua   texts (Hungarian, English)
  Core.lua      settings, shared state, helpers, curve objects
  Roster.lua    who is shown: group roles, specs, inspection
  Bars.lua      one bar per player: mana, color, drinking
  Average.lua   role headers and the overall average (also with secret mana)
  Manabar.lua   main frame, layout, refresh loop, position, events
  Commands.lua  /manabar commands
  Options.lua   settings window
  Minimap.lua   minimap button and addon compartment entry
]]

local ADDON_NAME, ns = ...
ns.ADDON_NAME = ADDON_NAME or "Manabar"

-------------------------------------------------------------------------------
-- Settings and constants
-------------------------------------------------------------------------------

ns.DEFAULTS = {
    locked       = false,
    scale        = 1,
    width        = 180,
    height       = 18,
    showSelf     = true,  -- your own bar too (if your role is selected)
    healersInCombat = true, -- narrow the list to the healers while in combat
    hideInCombat = false, -- only show the frame out of combat
    roleHeaders  = true,  -- a header per role, with the role's average mana
    singleHeaders = false, -- ... also for a role group of a single player
    summary      = true,  -- overall average at the bottom (when it adds something)
    showUnknown  = false, -- show players whose spec is not known yet (when it matters)
    specIcons    = true,  -- spec icon at the start of each bar
    classColors  = true,  -- player names in their class color
    lowManaWarning = true, -- pulsing red border at low mana
    lowManaThreshold = 20, -- ... at or below this many percent
    perCharacter = false, -- every character keeps its own window position
    minimapIcon  = true,  -- button on the minimap (Minimap.lua)
    minimapAngle = 225,   -- its position around the minimap, in degrees
    lang         = "hu",
    debug        = false,
}

-- The group roles whose mana is shown (settings window: Healer / DPS / Tank).
-- By default every mana user out of combat; healersInCombat narrows it down.
ns.DEFAULT_ROLES = { HEALER = true, DAMAGER = true, TANK = true }

-- Bar color by mana: { fraction, r, g, b }. 0% red -> 50% yellow -> 100% green.
local GRADIENT = {
    { 0.0, 1, 0, 0 },
    { 0.5, 1, 1, 0 },
    { 1.0, 0, 1, 0 },
}

-- Added to the percentage so float rounding (0.29 * 100 = 28.9999...) never
-- makes "%d" show one percent too little.
ns.PCT_EPSILON = 0.0005

ns.WHITE_TEXTURE     = "Interface\\Buttons\\WHITE8x8"
ns.FONT              = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
ns.PT_MANA           = (Enum and Enum.PowerType and Enum.PowerType.Mana) or 0
ns.BACKDROP_TEMPLATE = BackdropTemplateMixin and "BackdropTemplate" or nil

-------------------------------------------------------------------------------
-- Shared state
-------------------------------------------------------------------------------

local S = {
    db = nil,          -- ManabarDB (SavedVariables), set on ADDON_LOADED
    charDb = nil,      -- ManabarCharDB (per character: the window position)
    L = (ns.STRINGS and ns.STRINGS.hu) or {}, -- active texts
    inCombat = false,
    testMode = false,
    activeBars = 0,    -- ns.bars[1..activeBars] are in use
    useCurves = false, -- the secret-safe curve path works
    frame = nil,       -- the main frame (Manabar.lua)
    summaryBar = nil,  -- the overall average at the bottom (Average.lua)
    rosterKey = nil,   -- group type + size at the last rebuild
    lastError = nil,   -- the last unexpected error (/manabar debug)
}
ns.state = S

ns.bars = {}      -- bar pool (Bars.lua)
ns.unitToBar = {} -- unit token -> bar
ns.groups = {}    -- { { role, first, last } }: the bars of each role group
ns.headers = {}   -- role -> header bar (Average.lua)
ns.curves = {}    -- curve objects (below)

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

local issecretvalue = issecretvalue or function() return false end
ns.issecretvalue = issecretvalue

local wipe = wipe or function(t)
    for k in pairs(t) do t[k] = nil end
    return t
end
ns.wipe = wipe

-- Returns v, or nil when v is a secret value. Only the result may be compared,
-- tested or used as a table key.
local function Plain(v)
    if issecretvalue(v) then return nil end
    return v
end
ns.Plain = Plain

-- Calls fn when it exists; nil instead of an error when it fails.
local function Call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d, e = pcall(fn, ...)
    if ok then return a, b, c, d, e end
end
ns.Call = Call

function ns.Now()
    return Plain(Call(GetTime)) or 0
end

local PREFIX = "|cff33ff99Manabar|r: "
ns.PREFIX = PREFIX

local function Print(fmt, ...)
    local msg = fmt
    if select("#", ...) > 0 then msg = string.format(fmt, ...) end
    print(PREFIX .. msg)
end
ns.Print = Print

local seenErrors = {}

-- Error details for /manabar debug, each one once.
function ns.Debug(err)
    if not (S.db and S.db.debug) then return end
    err = tostring(err)
    if seenErrors[err] then return end
    seenErrors[err] = true
    Print("|cffff6060debug:|r %s", err)
end

function ns.ClearDebugHistory()
    wipe(seenErrors)
end

local errorReported = false

-- An unexpected error (for example a game patch that hides another value):
-- told once per session, the details go to /manabar debug, and the rest of the
-- addon keeps working.
function ns.ReportError(err)
    err = tostring(err)
    S.lastError = err
    ns.Debug(err)
    if not errorReported then
        errorReported = true
        Print(ns.T("errorOnce"))
    end
end

-- Calls fn(...) and reports an error instead of raising it. Returns ok.
function ns.Protect(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then ns.ReportError(err) end
    return ok
end

function ns.GradientRGB(p)
    if p ~= p or p <= GRADIENT[1][1] then -- NaN or below the first point
        local g = GRADIENT[1]
        return g[2], g[3], g[4]
    end
    for i = 2, #GRADIENT do
        local b = GRADIENT[i]
        if p <= b[1] then
            local a = GRADIENT[i - 1]
            local t = (p - a[1]) / (b[1] - a[1])
            return a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, a[4] + (b[4] - a[4]) * t
        end
    end
    local g = GRADIENT[#GRADIENT]
    return g[2], g[3], g[4]
end

function ns.IsGroupToken(unit)
    return type(unit) == "string"
        and (unit == "player" or unit:find("^party%d") ~= nil or unit:find("^raid%d") ~= nil)
end

-- The active text for a key (Locales.lua).
function ns.T(key)
    local texts = S.L
    return texts and texts[key] or key
end

-- Tooltip with a title and lines; a line is a text (white) or { text, r, g, b }.
function ns.ShowTooltip(owner, anchor, title, ...)
    if not GameTooltip or not owner then return end
    GameTooltip:SetOwner(owner, anchor or "ANCHOR_TOP")
    GameTooltip:SetText(title)
    for i = 1, select("#", ...) do
        local line = select(i, ...)
        if type(line) == "table" then
            GameTooltip:AddLine(line[1], line[2], line[3], line[4])
        elseif line then
            GameTooltip:AddLine(line, 1, 1, 1)
        end
    end
    GameTooltip:Show()
end

function ns.HideTooltip(owner)
    if GameTooltip and GameTooltip:IsOwned(owner) then GameTooltip:Hide() end
end

-- The settings window and its refresh live in Options.lua (loaded later).
function ns.RefreshOptionsWindow()
    if ns.RefreshOptions then ns.RefreshOptions() end
end

function ns.ToggleOptionsWindow()
    if ns.ToggleOptions then ns.ToggleOptions() end
end

-------------------------------------------------------------------------------
-- Curves (secret-safe percentage and color)
-------------------------------------------------------------------------------

local curves = ns.curves

local function CreateCurves()
    local linear = Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear
    local frac = C_CurveUtil.CreateCurve()
    local pct = C_CurveUtil.CreateCurve()
    local color = C_CurveUtil.CreateColorCurve()
    if linear then
        frac:SetType(linear)
        pct:SetType(linear)
        color:SetType(linear)
    end
    frac:AddPoint(0, 0)
    frac:AddPoint(1, 1)
    pct:AddPoint(0, ns.PCT_EPSILON)
    pct:AddPoint(1, 100 + ns.PCT_EPSILON)
    for i = 1, #GRADIENT do
        local g = GRADIENT[i]
        color:AddPoint(g[1], CreateColor(g[2], g[3], g[4], 1))
    end
    -- Straight red -> green, for the average bars: N of these, added up with
    -- alpha 2/N and clamped, give exactly the GRADIENT color of the average.
    local rg = C_CurveUtil.CreateColorCurve()
    if linear then rg:SetType(linear) end
    rg:AddPoint(0, CreateColor(1, 0, 0, 1))
    rg:AddPoint(1, CreateColor(0, 1, 0, 1))
    curves.frac, curves.pct, curves.color, curves.rg = frac, pct, color, rg
end

-- Low mana warning: 1 at or below the threshold, 0 above it. Used as the
-- alpha of the warning, so it also works while the mana is secret.
function ns.BuildWarnCurve()
    curves.warn = nil
    if not (S.useCurves and S.db) then return end
    local t = math.min(math.max((tonumber(S.db.lowManaThreshold) or 20) / 100, 0.01), 0.99)
    local ok, err = pcall(function()
        local warn = C_CurveUtil.CreateCurve()
        local linear = Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear
        if linear then warn:SetType(linear) end
        warn:AddPoint(0, 1)
        warn:AddPoint(t, 1)
        warn:AddPoint(t + 0.001, 0)
        warn:AddPoint(1, 0)
        curves.warn = warn
    end)
    if not ok then ns.Debug(err) end
end

function ns.BuildCurves()
    S.useCurves = false
    if not (UnitPowerPercent and C_CurveUtil and C_CurveUtil.CreateCurve
            and C_CurveUtil.CreateColorCurve and CreateColor) then
        return
    end
    local ok, err = pcall(CreateCurves)
    if ok then
        S.useCurves = true
    else
        ns.Debug(err)
    end
    if type(CurveConstants) == "table" then
        -- Blizzard's own curves, for when the game refuses ours
        curves.constFrac, curves.constPct = CurveConstants.ZeroToOne, CurveConstants.ScaleTo100
    end
end
