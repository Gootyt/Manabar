-- Manabar settings window: opened by the gear icon on the bars, the minimap
-- button or /manabar. Whose mana is shown (by group role); display options on
-- the left; window size, test mode, reset and the low mana warning on the
-- right.

local _, ns = ...
local T = ns.T

local WIDTH      = 620
local PAD        = 14
local COL_GAP    = 20
local COL_W      = (WIDTH - PAD * 2 - COL_GAP) / 2
local ROW_H      = 22
local CHECK_SIZE = 20
local ROLE_COL   = 112  -- width of one role checkbox
local ICON_SIZE  = 16
local SLIDER_H   = 36   -- value label + slider
local BUTTON_H   = 22
local HINT_H     = 56

local CHECK_TEXTURES = {
    normal    = "Interface\\Buttons\\UI-CheckBox-Up",
    pushed    = "Interface\\Buttons\\UI-CheckBox-Down",
    highlight = "Interface\\Buttons\\UI-CheckBox-Highlight",
    checked   = "Interface\\Buttons\\UI-CheckBox-Check",
}
local SLIDER_BACKDROP = {
    bgFile = "Interface\\Buttons\\UI-SliderBar-Background",
    edgeFile = "Interface\\Buttons\\UI-SliderBar-Border",
    tile = true, tileSize = 8, edgeSize = 8,
    insets = { left = 3, right = 3, top = 6, bottom = 6 },
}
local SLIDER_THUMB = "Interface\\Buttons\\UI-SliderBar-Button-Horizontal"

-- Blizzard's role icons (the same as in the group finder), from Average.lua.
local ROLES = {
    { role = "HEALER",  text = "roleHealer" },
    { role = "DAMAGER", text = "roleDamager" },
    { role = "TANK",    text = "roleTank" },
}

-- Left column: display options (SavedVariables key + text key).
local DISPLAY_OPTIONS = {
    { key = "healersInCombat", text = "optHealersInCombat" },
    { key = "hideInCombat",    text = "optHideInCombat" },
    { key = "roleHeaders",     text = "optRoleHeaders" },
    { key = "singleHeaders",   text = "optSingleHeaders" },
    { key = "summary",         text = "optSummary" },
    { key = "showSelf",        text = "optShowSelf" },
    { key = "showUnknown",     text = "optShowUnknown" },
    { key = "specIcons",       text = "optSpecIcons" },
    { key = "classColors",     text = "optClassColors" },
    { key = "locked",          text = "optLocked" },
    { key = "minimapIcon",     text = "optMinimap" },
}

-- Right column: the window size (same limits as /manabar scale / width /
-- height) and the low mana limit. text is a format for the current value.
local SIZE_SLIDERS = {
    { key = "scale",  text = "optScale",  min = 0.5, max = 3,   step = 0.05 },
    { key = "width",  text = "optWidth",  min = 100, max = 400, step = 5 },
    { key = "height", text = "optHeight", min = 12,  max = 40,  step = 1 },
}
local WARN_SLIDER = { key = "lowManaThreshold", text = "warnThreshold", min = 5, max = 50, step = 5 }

local win, testButton
local labels = {}       -- { fontString, text key } for re-translation
local optionChecks = {} -- { checkButton, SavedVariables key }
local roleChecks = {}   -- { checkButton, role }
local sliders = {}      -- SavedVariables key -> slider

local function NewText(parent, size, r, g, b)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont(ns.FONT, size, "")
    fs:SetTextColor(r, g, b)
    fs:SetJustifyH("LEFT")
    return fs
end

local function Localize(fs, key)
    labels[#labels + 1] = { fs, key }
    fs:SetText(T(key))
end

local function NewTitle(text, x, y)
    local title = NewText(win, 12, 1, 0.82, 0)
    title:SetPoint("TOPLEFT", win, "TOPLEFT", x, y)
    Localize(title, text)
end

local function NewCheck(parent, labelWidth, onClick)
    local cb = CreateFrame("CheckButton", nil, parent)
    cb:SetSize(CHECK_SIZE, CHECK_SIZE)
    cb:SetNormalTexture(CHECK_TEXTURES.normal)
    cb:SetPushedTexture(CHECK_TEXTURES.pushed)
    cb:SetHighlightTexture(CHECK_TEXTURES.highlight, "ADD")
    cb:SetCheckedTexture(CHECK_TEXTURES.checked)
    cb:SetHitRectInsets(0, -labelWidth, 0, 0) -- the label is clickable too
    local label = NewText(cb, 11, 1, 1, 1)
    label:SetPoint("LEFT", cb, "RIGHT", 2, 0)
    label:SetWidth(labelWidth - 2)
    label:SetWordWrap(false)
    cb.label = label
    cb:SetScript("OnClick", onClick)
    return cb
end

-- A checkbox for a SavedVariables option at x, y; returns the next row's y.
local function OptionCheck(opt, x, y)
    local key = opt.key
    local cb = NewCheck(win, COL_W - CHECK_SIZE - 4, function(self)
        ns.SetOption(key, self:GetChecked() and true or false)
    end)
    cb:SetPoint("TOPLEFT", win, "TOPLEFT", x, y)
    Localize(cb.label, opt.text)
    optionChecks[#optionChecks + 1] = { cb, key }
    return y - ROW_H
end

local function SetBorder(button, r, g, b)
    if button.SetBackdropBorderColor then button:SetBackdropBorderColor(r, g, b, 1) end
end

-- tooltip: optional text key, shown on mouse-over.
local function NewButton(parent, width, height, onClick, tooltip)
    local b = CreateFrame("Button", nil, parent, ns.BACKDROP_TEMPLATE)
    b:SetSize(width, height)
    if b.SetBackdrop then
        b:SetBackdrop({ bgFile = ns.WHITE_TEXTURE, edgeFile = ns.WHITE_TEXTURE, edgeSize = 1 })
        b:SetBackdropColor(0.15, 0.15, 0.15, 0.95)
    end
    SetBorder(b, 0.45, 0.45, 0.45)
    local label = NewText(b, 11, 1, 0.82, 0)
    label:SetPoint("CENTER", b, "CENTER", 0, 0)
    label:SetJustifyH("CENTER")
    b.label = label
    b:SetScript("OnEnter", function(self)
        SetBorder(self, 1, 0.82, 0)
        if tooltip then ns.ShowTooltip(self, "ANCHOR_TOP", T(tooltip)) end
    end)
    b:SetScript("OnLeave", function(self)
        SetBorder(self, 0.45, 0.45, 0.45)
        ns.HideTooltip(self)
    end)
    b:SetScript("OnClick", onClick)
    return b
end

local function SliderValue(def, value)
    value = def.min + math.floor((value - def.min) / def.step + 0.5) * def.step
    if def.step < 1 then return tonumber(string.format("%.2f", value)) end
    return math.floor(value + 0.5)
end

local function SetSliderLabel(slider, value)
    slider.label:SetFormattedText(T(slider.def.text), value)
end

-- A slider for a setting at x, y (its value label above it); returns the next
-- row's y. apply(value) is called when the user moves it.
local function NewSlider(def, x, y, apply)
    local s = CreateFrame("Slider", nil, win, ns.BACKDROP_TEMPLATE)
    s:SetOrientation("HORIZONTAL")
    s:SetSize(COL_W - 8, 16)
    s:SetMinMaxValues(def.min, def.max)
    s:SetValueStep(def.step)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
    s:SetThumbTexture(SLIDER_THUMB)
    if s.SetBackdrop then s:SetBackdrop(SLIDER_BACKDROP) end
    s:SetPoint("TOPLEFT", win, "TOPLEFT", x + 4, y - 15)
    local label = NewText(win, 11, 1, 1, 1)
    label:SetPoint("BOTTOMLEFT", s, "TOPLEFT", -2, 2)
    s.label, s.def = label, def
    s:SetScript("OnValueChanged", function(self, value)
        if self.refreshing then return end -- set from the settings, not by the user
        value = SliderValue(def, value)
        SetSliderLabel(self, value)
        apply(value)
    end)
    sliders[def.key] = s
    return y - SLIDER_H
end

local function TestButtonText()
    return string.format(T("toggle"), T("testButton"), ns.IsTestMode() and T("on") or T("off"))
end

local function Create()
    win = CreateFrame("Frame", "ManabarOptionsFrame", UIParent, ns.BACKDROP_TEMPLATE)
    win:Hide()
    win:SetFrameStrata("DIALOG")
    win:SetClampedToScreen(true)
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", function(self) self:StartMoving() end)
    win:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if self.SetUserPlaced then self:SetUserPlaced(false) end
    end)
    win:SetScript("OnShow", function() ns.RefreshOptions() end)
    win:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
    if win.SetBackdrop then
        win:SetBackdrop({ bgFile = ns.WHITE_TEXTURE, edgeFile = ns.WHITE_TEXTURE, edgeSize = 1 })
        win:SetBackdropColor(0.05, 0.05, 0.07, 0.95)
        win:SetBackdropBorderColor(1, 0.82, 0, 0.9)
    end

    local title = NewText(win, 14, 1, 0.82, 0)
    title:SetPoint("TOPLEFT", win, "TOPLEFT", PAD, -12)
    Localize(title, "optTitle")

    local close = NewButton(win, 20, 20, function() win:Hide() end)
    close:SetPoint("TOPRIGHT", win, "TOPRIGHT", -8, -8)
    close.label:SetText("X")

    -- Roles (across the top)
    local y = -40
    NewTitle("optRoles", PAD, y)
    y = y - 20
    for i, entry in ipairs(ROLES) do
        local role = entry.role
        local cb = NewCheck(win, ROLE_COL - CHECK_SIZE - 4, function(self)
            ns.SetRoleEnabled(role, self:GetChecked() and true or false)
        end)
        cb:SetPoint("TOPLEFT", win, "TOPLEFT", PAD + (i - 1) * ROLE_COL, y)
        local icon = cb:CreateTexture(nil, "ARTWORK")
        icon:SetSize(ICON_SIZE, ICON_SIZE)
        icon:SetPoint("LEFT", cb, "RIGHT", 1, 0)
        local coords = ns.ROLE_COORDS[role]
        icon:SetTexture(ns.ROLE_ICONS)
        icon:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
        cb.icon = icon
        cb.label:ClearAllPoints()
        cb.label:SetPoint("LEFT", icon, "RIGHT", 3, 0)
        cb.label:SetWidth(ROLE_COL - CHECK_SIZE - ICON_SIZE - 10)
        Localize(cb.label, entry.text)
        roleChecks[#roleChecks + 1] = { cb, role }
    end
    y = y - ROW_H - 10

    -- Left column: display
    local left, right = PAD, PAD + COL_W + COL_GAP
    local yLeft = y
    NewTitle("optDisplay", left, yLeft)
    yLeft = yLeft - 18
    for _, opt in ipairs(DISPLAY_OPTIONS) do
        yLeft = OptionCheck(opt, left, yLeft)
    end

    -- Right column: the window, then the low mana warning
    local yRight = y
    NewTitle("optWindow", right, yRight)
    yRight = yRight - 18
    for _, def in ipairs(SIZE_SLIDERS) do
        local key = def.key
        yRight = NewSlider(def, right, yRight, function(value) ns.SetSize(key, value) end)
    end
    local buttonW = (COL_W - 12) / 2
    testButton = NewButton(win, buttonW, BUTTON_H, function()
        ns.SetTestMode(not ns.IsTestMode())
        ns.RefreshOptions()
    end, "testTip")
    testButton:SetPoint("TOPLEFT", win, "TOPLEFT", right + 2, yRight - 2)
    local reset = NewButton(win, buttonW, BUTTON_H, function()
        ns.ResetPositionAndSize()
        ns.Print(T("reset"))
        ns.RefreshOptions()
    end, "resetTip")
    reset:SetPoint("LEFT", testButton, "RIGHT", 8, 0)
    Localize(reset.label, "resetButton")
    yRight = yRight - BUTTON_H - 8
    yRight = OptionCheck({ key = "perCharacter", text = "optPerCharacter" }, right, yRight)

    yRight = yRight - 8
    NewTitle("optWarning", right, yRight)
    yRight = yRight - 18
    yRight = OptionCheck({ key = "lowManaWarning", text = "optLowMana" }, right, yRight)
    yRight = NewSlider(WARN_SLIDER, right, yRight, function(value) ns.SetWarnThreshold(value) end)

    y = math.min(yLeft, yRight) - 8
    local hint = NewText(win, 10, 0.65, 0.65, 0.65)
    hint:SetPoint("TOPLEFT", win, "TOPLEFT", PAD, y)
    hint:SetWidth(WIDTH - PAD * 2)
    hint:SetWordWrap(true)
    Localize(hint, "optHint")
    y = y - HINT_H

    win:SetSize(WIDTH, -y)

    -- Escape closes the window.
    if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, "ManabarOptionsFrame") end
end

function ns.RefreshOptions()
    if not win or not win:IsShown() then return end
    local db = ns.GetDB()
    if not db then return end
    for _, entry in ipairs(optionChecks) do
        entry[1]:SetChecked(db[entry[2]] and true or false)
    end
    for _, entry in ipairs(roleChecks) do
        entry[1]:SetChecked(ns.IsRoleEnabled(entry[2]) and true or false)
    end
    for key, s in pairs(sliders) do
        local value = tonumber(db[key]) or s.def.min
        s.refreshing = true
        s:SetValue(value)
        s.refreshing = false
        SetSliderLabel(s, value)
    end
    testButton.label:SetText(TestButtonText())
end

function ns.ApplyOptionsTexts()
    for _, entry in ipairs(labels) do
        entry[1]:SetText(T(entry[2]))
    end
    ns.RefreshOptions() -- texts with values (sliders, test mode)
end

function ns.ToggleOptions()
    if not ns.GetDB() then return end
    if not win then Create() end
    if win:IsShown() then
        win:Hide()
    else
        win:Show()
    end
end

-- For the offline tests.
function ns.GetOptionsFrame()
    return win, optionChecks, roleChecks, sliders
end
