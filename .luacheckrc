-- luacheck configuration (https://github.com/lunarmodules/luacheck)
-- Run from the repository root:  luacheck Manabar tests

std = "lua51"
max_line_length = 130

-- The addon may only write these globals.
globals = {
    "ManabarDB", "ManabarCharDB",             -- SavedVariables
    "SLASH_MANABAR1", "SlashCmdList",         -- /manabar
    "Manabar_OnAddonCompartmentClick",        -- addon compartment (Manabar.toc)
    "Manabar_OnAddonCompartmentEnter",
    "Manabar_OnAddonCompartmentLeave",
}

-- The game API the addon reads.
read_globals = {
    "BackdropTemplateMixin", "C_ClassColor", "C_CurveUtil", "C_SpecializationInfo", "C_Spell", "C_Timer",
    "C_UnitAuras", "CanInspect", "ClearInspectPlayer", "CreateColor", "CreateFrame", "CurveConstants",
    "CUSTOM_CLASS_COLORS", "Enum", "GameTooltip", "GetCursorPosition", "GetInspectSpecialization",
    "GetMinimapShape", "GetNumGroupMembers", "GetNumSpecializationsForClassID", "GetNumSubgroupMembers",
    "GetSpecialization", "GetSpecializationInfo", "GetSpecializationInfoByID",
    "GetSpecializationInfoForClassID", "GetSpellInfo", "GetTime", "InCombatLockdown", "InspectFrame",
    "IsInGroup", "IsInRaid", "Minimap", "NotifyInspect", "RAID_CLASS_COLORS", "STANDARD_TEXT_FONT",
    "UIParent", "UISpecialFrames", "UnitAffectingCombat", "UnitClass", "UnitExists", "UnitGUID",
    "UnitGroupRolesAssigned", "UnitIsConnected", "UnitIsDeadOrGhost", "UnitIsUnit", "UnitName",
    "UnitPower", "UnitPowerMax", "UnitPowerPercent", "issecretvalue", "wipe",
}

-- The offline tests install a stand-in for the whole game API as globals.
files["tests/"] = {
    allow_defined_top = true,
    ignore = { "111", "112", "113", "121", "122", "142", "143", "212", "213" },
}
