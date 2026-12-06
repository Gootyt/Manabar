-- Manabar minimap button: left-click opens the settings, right-click locks /
-- unlocks the bars, dragging moves it around the minimap. Also the entry in
-- the addon compartment (the minimap's addon menu), if the client has one.

local _, ns = ...

local ICON       = "Interface\\Icons\\INV_Drink_07"
local RADIUS_PAD = 5 -- how far outside the minimap's edge the button sits

-- Which quarters of the minimap are round, for the shapes other addons report
-- through GetMinimapShape() (bottom-right, bottom-left, top-right, top-left).
local MINIMAP_SHAPES = {
    ["ROUND"]                 = { true, true, true, true },
    ["SQUARE"]                = { false, false, false, false },
    ["CORNER-TOPLEFT"]        = { false, false, false, true },
    ["CORNER-TOPRIGHT"]       = { false, false, true, false },
    ["CORNER-BOTTOMLEFT"]     = { false, true, false, false },
    ["CORNER-BOTTOMRIGHT"]    = { true, false, false, false },
    ["SIDE-LEFT"]             = { false, true, false, true },
    ["SIDE-RIGHT"]            = { true, false, true, false },
    ["SIDE-TOP"]              = { false, false, true, true },
    ["SIDE-BOTTOM"]           = { true, true, false, false },
    ["TRICORNER-TOPLEFT"]     = { false, true, true, true },
    ["TRICORNER-TOPRIGHT"]    = { true, false, true, true },
    ["TRICORNER-BOTTOMLEFT"]  = { true, true, false, true },
    ["TRICORNER-BOTTOMRIGHT"] = { true, true, true, false },
}

local button

local function T(key)
    local texts = ns.GetL()
    return texts and texts[key] or key
end

local function UpdatePosition()
    local angle = math.rad(ns.GetDB().minimapAngle or 225)
    local x, y = math.cos(angle), math.sin(angle)
    local quarter = 1
    if x < 0 then quarter = quarter + 1 end
    if y > 0 then quarter = quarter + 2 end
    local shape = type(GetMinimapShape) == "function" and GetMinimapShape() or "ROUND"
    local round = (MINIMAP_SHAPES[shape] or MINIMAP_SHAPES.ROUND)[quarter]
    local w = Minimap:GetWidth() / 2 + RADIUS_PAD
    local h = Minimap:GetHeight() / 2 + RADIUS_PAD
    if round then
        x, y = x * w, y * h
    else -- square corner: slide along the edge
        local dw, dh = math.sqrt(2 * w * w) - 10, math.sqrt(2 * h * h) - 10
        x = math.max(-w, math.min(x * dw, w))
        y = math.max(-h, math.min(y * dh, h))
    end
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

-- While dragging: the angle from the minimap's center to the cursor.
local function OnDragUpdate()
    local mx, my = Minimap:GetCenter()
    local px, py = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    if not (mx and my and px and py and scale and scale > 0) then return end
    px, py = px / scale, py / scale
    ns.GetDB().minimapAngle = math.deg(math.atan2(py - my, px - mx)) % 360
    UpdatePosition()
end

local function OnClick(_, mouseButton)
    if mouseButton == "RightButton" then
        if ns.ToggleLock then ns.ToggleLock() end
    elseif ns.ToggleOptions then
        ns.ToggleOptions()
    end
end

local function ShowTooltip(owner)
    if not GameTooltip or not owner then return end
    GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
    GameTooltip:SetText("Manabar")
    GameTooltip:AddLine(T("minimapTipLeft"), 1, 1, 1)
    GameTooltip:AddLine(T("minimapTipRight"), 1, 1, 1)
    GameTooltip:AddLine(T("minimapTipDrag"), 0.7, 0.7, 0.7)
    GameTooltip:Show()
end

local function HideTooltip(owner)
    if GameTooltip and GameTooltip:IsOwned(owner) then GameTooltip:Hide() end
end

function ns.UpdateMinimapButton()
    if not button then return end
    if ns.GetDB().minimapIcon then
        UpdatePosition()
        button:Show()
    else
        button:Hide()
    end
end

-- Called by Manabar.lua once the settings are loaded.
function ns.CreateMinimapButton()
    if button or not Minimap then return end
    button = CreateFrame("Button", "ManabarMinimapButton", Minimap)
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    if button.SetFixedFrameStrata then button:SetFixedFrameStrata(true) end
    button:SetFrameLevel(8)
    if button.SetFixedFrameLevel then button:SetFixedFrameLevel(true) end
    button:RegisterForClicks("AnyUp")
    button:RegisterForDrag("LeftButton")
    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local background = button:CreateTexture(nil, "BACKGROUND")
    background:SetSize(24, 24)
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    background:SetPoint("CENTER", button, "CENTER", 0, 0)

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetTexture(ICON)
    icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
    icon:SetPoint("CENTER", button, "CENTER", 0, 0)
    button.icon = icon

    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetSize(50, 50)
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)

    button:SetScript("OnClick", OnClick)
    button:SetScript("OnDragStart", function(self)
        HideTooltip(self)
        self:SetScript("OnUpdate", OnDragUpdate)
    end)
    button:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    button:SetScript("OnEnter", ShowTooltip)
    button:SetScript("OnLeave", HideTooltip)

    ns.UpdateMinimapButton()
end

-- Addon compartment (## AddonCompartmentFunc... in the TOC).
function Manabar_OnAddonCompartmentClick(_, mouseButton)
    OnClick(nil, mouseButton)
end

function Manabar_OnAddonCompartmentEnter(_, menuButton)
    ShowTooltip(menuButton)
end

function Manabar_OnAddonCompartmentLeave(_, menuButton)
    HideTooltip(menuButton)
end

-- For the offline tests.
function ns.GetMinimapButton()
    return button
end
