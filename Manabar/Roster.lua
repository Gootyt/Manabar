-- Manabar: who is shown. Group roles, specializations (yours, or of others
-- from a short inspection) and the list of players, sorted by role group.

local _, ns = ...
local S = ns.state
local Plain, Call, Now = ns.Plain, ns.Call, ns.Now
local wipe = ns.wipe

local INSPECT_INTERVAL = 2   -- seconds between our inspect requests
local INSPECT_TIMEOUT  = 5
local INSPECT_RETRY    = 30  -- seconds before trying a unit again

-- The mana users of WoW Forever: only these classes get a bar.
local SPEC_CLASSES = { "PRIEST", "PALADIN", "SHAMAN", "DRUID", "MAGE", "WARLOCK", "HUNTER" }
local CLASS_IDS = { PALADIN = 2, HUNTER = 3, PRIEST = 5, SHAMAN = 7, MAGE = 8, WARLOCK = 9, DRUID = 11 }
-- Only used if the game does not report the specializations of a class.
local FALLBACK_SPECS = {
    PRIEST  = { { 256, "Discipline", "HEALER" }, { 257, "Holy", "HEALER" }, { 258, "Shadow", "DAMAGER" } },
    PALADIN = { { 65, "Holy", "HEALER" }, { 66, "Protection", "TANK" }, { 70, "Retribution", "DAMAGER" } },
    SHAMAN  = { { 262, "Elemental", "DAMAGER" }, { 263, "Enhancement", "DAMAGER" }, { 264, "Restoration", "HEALER" } },
    DRUID   = { { 102, "Balance", "DAMAGER" }, { 103, "Feral", "DAMAGER" }, { 105, "Restoration", "HEALER" } },
    MAGE    = { { 62, "Arcane", "DAMAGER" }, { 63, "Fire", "DAMAGER" }, { 64, "Frost", "DAMAGER" } },
    WARLOCK = { { 265, "Affliction", "DAMAGER" }, { 266, "Demonology", "DAMAGER" }, { 267, "Destruction", "DAMAGER" } },
    HUNTER  = { { 253, "Beast Mastery", "DAMAGER" }, { 254, "Marksmanship", "DAMAGER" }, { 255, "Survival", "DAMAGER" } },
}

-- Group roles in display order.
local ROLE_RANK = { HEALER = 1, DAMAGER = 2, TANK = 3, UNKNOWN = 4 }

local specsByClass = {}       -- classFile -> specs
local specInfoByID = {}       -- specID -> spec
ns.specInfoByID = specInfoByID

local specCache = {}          -- guid -> specID of other players (from inspection)
ns.specCache = specCache
local guidToUnit = {}         -- guid -> unit token in the current roster
local inspectQueue, inspectQueued, inspectFailedAt = {}, {}, {}
local inspectPending, inspectPendingAt
local inspectScheduled, retryScheduled = false, false
local identityByGuid, identityByToken = {}, {} -- class / name / "me", remembered
local scratchUnits = {}

-------------------------------------------------------------------------------
-- Classes and specializations
-------------------------------------------------------------------------------

function ns.BuildSpecData()
    wipe(specsByClass)
    wipe(specInfoByID)
    local getNum = (C_SpecializationInfo and C_SpecializationInfo.GetNumSpecializationsForClassID)
        or GetNumSpecializationsForClassID
    for _, classFile in ipairs(SPEC_CLASSES) do
        local classID = CLASS_IDS[classFile]
        local specs = {}
        local count = Plain(Call(getNum, classID))
        if type(count) == "number" then
            for i = 1, count do
                local id, name, _, icon, role = Call(GetSpecializationInfoForClassID, classID, i)
                id, name, icon, role = Plain(id), Plain(name), Plain(icon), Plain(role)
                if type(id) == "number" and id > 0 and type(name) == "string" then
                    specs[#specs + 1] = {
                        id = id, name = name, icon = icon,
                        role = type(role) == "string" and role or "DAMAGER",
                    }
                end
            end
        end
        if #specs == 0 then
            for _, s in ipairs(FALLBACK_SPECS[classFile]) do
                specs[#specs + 1] = { id = s[1], name = s[2], role = s[3] }
            end
        end

        for _, spec in ipairs(specs) do
            spec.classFile = classFile
            specInfoByID[spec.id] = spec
        end
        specsByClass[classFile] = specs
    end
end

local function IsRoleEnabled(role)
    return S.db.roles[role] == true
end
ns.IsRoleEnabled = IsRoleEnabled

-- Shown right now: ticked, and in combat a healer if "healers in combat" is on.
local function IsRoleShown(role)
    if not IsRoleEnabled(role) then return false end
    if S.inCombat and S.db.healersInCombat then return role == "HEALER" end
    return true
end

-- Maps a spec ID from any API to the spec entry of the class. An ID the class
-- list does not know is matched by its name (GetSpecializationInfoByID).
local function SpecEntry(specID, specs)
    if type(specID) ~= "number" or specID <= 0 or not specs or not specs[1] then return nil end
    local spec = specInfoByID[specID]
    if spec then
        if spec.classFile == specs[1].classFile then return spec end
        return nil
    end
    local _, name = Call(GetSpecializationInfoByID, specID)
    name = Plain(name)
    if type(name) == "string" then
        for i = 1, #specs do
            if specs[i].name == name then return specs[i] end
        end
    end
end

-- Your own spec; falls back to the spec index (same order as the class list).
local function PlayerSpec(specs)
    local getSpec = (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization) or GetSpecialization
    local index = Plain(Call(getSpec))
    if type(index) ~= "number" or index <= 0 then return nil end
    local getInfo = (C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo) or GetSpecializationInfo
    return SpecEntry(Plain((Call(getInfo, index))), specs) or (specs and specs[index])
end

-- The spec of a group member if known: yours, or from (cached) inspection.
local function KnownSpec(unit, isSelf, guid, specs)
    if isSelf then return PlayerSpec(specs) end
    local id = Plain(Call(GetInspectSpecialization, unit))
    if type(id) == "number" and id > 0 then
        if guid then specCache[guid] = id end
    elseif guid then
        id = specCache[guid]
    end
    return SpecEntry(id, specs)
end

-------------------------------------------------------------------------------
-- Inspection (only for players whose spec matters and cannot be told from
-- their group role)
-------------------------------------------------------------------------------

local ProcessInspectQueue

-- urgent: the spec decides whether / where the player is shown; otherwise it
-- is only wanted for the spec icon. Urgent requests go first.
local function QueueInspect(guid, urgent)
    if not guid or specCache[guid] or guid == inspectPending then return end
    if inspectQueued[guid] then
        if urgent then inspectQueued[guid] = "urgent" end
        return
    end
    local failedAt = inspectFailedAt[guid]
    if failedAt and Now() - failedAt < INSPECT_RETRY then return end
    inspectQueued[guid] = urgent and "urgent" or "icon"
    inspectQueue[#inspectQueue + 1] = guid
end

local function PopInspect()
    local pick = 1
    for i = 1, #inspectQueue do
        if inspectQueued[inspectQueue[i]] == "urgent" then
            pick = i
            break
        end
    end
    local guid = table.remove(inspectQueue, pick)
    inspectQueued[guid] = nil
    return guid
end

local function ScheduleInspect()
    if inspectScheduled or not NotifyInspect or not (C_Timer and C_Timer.After) then return end
    if #inspectQueue == 0 and not inspectPending then return end
    inspectScheduled = true
    C_Timer.After(INSPECT_INTERVAL, ProcessInspectQueue)
end
ns.ScheduleInspect = ScheduleInspect

local function ScheduleRetry()
    if retryScheduled or not (C_Timer and C_Timer.After) then return end
    retryScheduled = true
    C_Timer.After(INSPECT_RETRY + 1, function()
        retryScheduled = false
        ns.ScheduleRebuild()
    end)
end

local function InspectFrameOpen()
    return InspectFrame ~= nil and InspectFrame.IsShown ~= nil and InspectFrame:IsShown() == true
end

-- No range check on purpose (CheckInteractDistance is restricted on modern
-- clients): an unanswered request simply times out and is retried later.
local function CanInspectNow(unit)
    if Plain(Call(UnitIsConnected, unit)) == false then return false end
    return Plain(Call(CanInspect, unit)) ~= false
end

ProcessInspectQueue = function()
    inspectScheduled = false
    local now = Now()
    if inspectPending then
        if now - inspectPendingAt < INSPECT_TIMEOUT then
            ScheduleInspect()
            return
        end
        inspectFailedAt[inspectPending] = now -- no answer, try again later
        inspectPending = nil
        ScheduleRetry()
    end
    if not S.inCombat and not Plain(Call(InCombatLockdown)) and not InspectFrameOpen() then
        while #inspectQueue > 0 do
            local guid = PopInspect()
            local unit = guidToUnit[guid]
            if unit and not specCache[guid] then
                if CanInspectNow(unit) then
                    inspectPending, inspectPendingAt = guid, now
                    Call(NotifyInspect, unit)
                    break
                end
                inspectFailedAt[guid] = now -- out of range etc.
                ScheduleRetry()
            end
        end
    end
    ScheduleInspect()
end

function ns.OnInspectReady(guid)
    guid = Plain(guid)
    if type(guid) ~= "string" then return end
    local unit = guidToUnit[guid]
    if unit then
        local id = Plain(Call(GetInspectSpecialization, unit))
        if type(id) == "number" and id > 0 then
            specCache[guid] = id
            inspectFailedAt[guid] = nil
        end
    end
    if guid == inspectPending then
        inspectPending = nil
        if not InspectFrameOpen() then Call(ClearInspectPlayer) end
    end
    if unit then ns.ScheduleRebuild() end
end

function ns.OnSpecChanged(unit)
    if unit ~= "player" and ns.IsGroupToken(unit) then
        local guid = Plain(Call(UnitGUID, unit))
        if guid then
            specCache[guid] = nil
            inspectFailedAt[guid] = nil
            if identityByGuid[guid] then identityByGuid[guid].knownSpec = nil end
        end
        if identityByToken[unit] then identityByToken[unit].knownSpec = nil end
    end
    ns.ScheduleRebuild()
end

-------------------------------------------------------------------------------
-- Who is shown
-------------------------------------------------------------------------------

-- true / false, or nil while the game hides the answer
local function IsSelfUnit(unit, guid)
    if unit == "player" then return true end
    local same = Plain(Call(UnitIsUnit, unit, "player"))
    if same ~= nil then return same and true or false end
    local playerGuid = Plain(Call(UnitGUID, "player"))
    if guid and playerGuid then return guid == playerGuid end
    return nil
end

-- Class, name and "is it me" of a group member. In combat the game may hide
-- them (secret values); then the last readable answer for that player is used
-- (found by GUID, or by unit token if the GUID is hidden too), so the bars do
-- not disappear in a fight.
local function UnitIdentity(unit, guid)
    local known = (guid and identityByGuid[guid]) or (not guid and identityByToken[unit]) or nil
    local _, classFile = Call(UnitClass, unit)
    classFile = Plain(classFile)
    if not classFile then return known end
    local isSelf = IsSelfUnit(unit, guid)
    if isSelf == nil then isSelf = (known and known.isSelf) or false end
    local same = known and known.classFile == classFile
    local identity = {
        classFile = classFile,
        name = Plain((Call(UnitName, unit))) or (same and known.name) or nil,
        isSelf = isSelf,
        knownSpec = same and known.knownSpec or nil,
    }
    if guid then identityByGuid[guid] = identity end
    identityByToken[unit] = identity
    return identity
end

-- The specs of a class that fit a group role (all of them without a role).
local function CandidateSpecs(specs, role)
    if role == "TANK" or role == "HEALER" or role == "DAMAGER" then
        local out = {}
        for i = 1, #specs do
            if specs[i].role == role then out[#out + 1] = specs[i] end
        end
        if #out > 0 then return out end
    end
    return specs
end

-- Decides by group role. Returns: show, spec (for the icon, or nil),
-- specUnknown, inspect ("urgent", "icon" or nil), role.
--   1. manual lists (/manabar add / ignore)
--   2. only classes that use mana (no bars for Warriors and Rogues)
--   3. the role set in the group (tank / healer / dps); without one, the role
--      of the spec (yours, or from a short inspection)
--   4. role still unknown: if every spec of the class gives the same answer,
--      that decides (a Mage is always dps). Otherwise the player is hidden
--      (unless "show unknown" is on) until the inspection tells the spec.
--   In combat only the healers stay when "healers in combat" is on.
local function Evaluate(unit, guid, identity)
    local db = S.db
    local isSelf, name = identity.isSelf, identity.name
    local key = name and name:lower()
    if key and db.exclude[key] then return false, nil, false, nil, nil end
    local forced = (key and db.include[key]) and true or false

    local specs = specsByClass[identity.classFile]
    if not specs then return forced, nil, false, nil, nil end

    local spec = KnownSpec(unit, isSelf, guid, specs)
    if spec then
        identity.knownSpec = spec -- kept for fights, when inspect data may be hidden
    else
        spec = identity.knownSpec
    end

    local role = Plain(Call(UnitGroupRolesAssigned, unit))
    if role ~= "TANK" and role ~= "HEALER" and role ~= "DAMAGER" then
        role = spec and spec.role or nil
    end
    if not role then -- every spec of the class has the same role: a Mage is always dps
        role = specs[1] and specs[1].role
        for i = 2, #specs do
            if specs[i].role ~= role then
                role = nil
                break
            end
        end
    end
    if not spec then -- for the icon: the only spec of the class with that role
        local candidates = CandidateSpecs(specs, role)
        if #candidates == 1 then spec = candidates[1] end
    end
    local wantIcon = not isSelf and db.specIcons and spec == nil

    if role then
        local show = forced or IsRoleShown(role)
        return show, spec, spec == nil, (show and wantIcon) and "icon" or nil, role
    end

    local anyOn, anyOff = false, false
    for i = 1, #specs do
        if IsRoleShown(specs[i].role) then anyOn = true else anyOff = true end
    end
    local show = forced or (anyOn and (not anyOff or db.showUnknown))
    -- The role decides whether and in which group the player is shown: urgent.
    local inspect = (not isSelf and ((anyOn and anyOff) or show)) and "urgent" or nil
    return show, spec, spec == nil, inspect, nil
end

local MAX_RAID, MAX_PARTY = 40, 4

local function GroupKind()
    if Plain(Call(IsInRaid)) then return "raid" end
    if Plain(Call(IsInGroup)) then return "party" end
    return "solo"
end

-- A group size from the game, or the fallback if it cannot be read.
local function GroupSize(fn, fallback)
    local n = Plain(Call(fn))
    if type(n) == "number" then return n end
    return fallback
end

local function GetGroupUnits(out)
    local n = 0
    local kind = GroupKind()
    if kind == "raid" then
        -- size unreadable: every raid slot is tried, UnitExists sorts them out
        for i = 1, math.min(GroupSize(GetNumGroupMembers, MAX_RAID), MAX_RAID) do
            n = n + 1
            out[n] = "raid" .. i
        end
    else
        n = 1
        out[1] = "player" -- alone: your own bar (same rules as in a group)
        if kind == "party" then
            for i = 1, math.min(GroupSize(GetNumSubgroupMembers, MAX_PARTY), MAX_PARTY) do
                n = n + 1
                out[n] = "party" .. i
            end
        end
    end
    for i = #out, n + 1, -1 do out[i] = nil end
    return n
end

local function SortEntries(a, b)
    local ra, rb = ROLE_RANK[a.role or "UNKNOWN"], ROLE_RANK[b.role or "UNKNOWN"]
    if ra ~= rb then return ra < rb end
    if a.isSelf ~= b.isSelf then return a.isSelf end
    local an, bn = a.name, b.name
    if an and bn then
        if an ~= bn then return an < bn end
    elseif an or bn then
        return an ~= nil
    end
    return a.unit < b.unit
end

local function AddUnit(list, unit)
    if Plain(Call(UnitExists, unit)) == false then return end
    local guid = Plain(Call(UnitGUID, unit))
    if guid then guidToUnit[guid] = unit end
    local identity = UnitIdentity(unit, guid)
    if not identity or (identity.isSelf and not S.db.showSelf) then return end
    local show, spec, specUnknown, inspect, role = Evaluate(unit, guid, identity)
    if show then
        list[#list + 1] = {
            unit = unit, guid = guid, name = identity.name, isSelf = identity.isSelf,
            spec = spec, specUnknown = specUnknown, role = role, classFile = identity.classFile,
        }
    end
    if inspect then QueueInspect(guid, inspect == "urgent") end
end

-- The players to show, sorted: healers, dps, tanks, unknown role; you first
-- within your group, then by name. An error in one player's data only leaves
-- that player out.
function ns.CollectUnits()
    local list = {}
    wipe(guidToUnit)
    local n = GetGroupUnits(scratchUnits)
    for i = 1, n do
        ns.Protect(AddUnit, list, scratchUnits[i])
    end
    ns.Protect(table.sort, list, SortEntries)
    ScheduleInspect()
    return list
end

-------------------------------------------------------------------------------
-- Roster changes
-------------------------------------------------------------------------------

function ns.RosterKey()
    return GroupKind() .. tostring(GroupSize(GetNumGroupMembers, "?"))
end

-- The game does not always send a roster event when the group changes (or
-- sends it before the group is updated, e.g. when you leave). So every full
-- refresh checks that the group type and size are the same and every bar's
-- unit is still there and still the same player; otherwise it rebuilds.
function ns.RosterChanged()
    if S.testMode then return false end
    if S.rosterKey ~= ns.RosterKey() then return true end
    local bars = ns.bars
    for i = 1, S.activeBars do
        local bar = bars[i]
        local unit = bar.unit
        if unit then
            if Plain(Call(UnitExists, unit)) == false then return true end
            local guid = Plain(Call(UnitGUID, unit))
            if guid and bar.guid and guid ~= bar.guid then return true end
        end
    end
    return false
end
