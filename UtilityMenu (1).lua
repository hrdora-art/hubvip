--[[
    UtilityMenu.lua
    Client-only utility menu.

    PLACEMENT: StarterPlayer > StarterPlayerScripts  (as a LocalScript)

    This script never creates ServerScripts, RemoteEvents, RemoteFunctions
    or ModuleScripts. Everything below is client-side only. Auto Farm and
    Auto Loot DO NOT deal damage or collect items themselves — they expose
    attackTarget(target) and collectLoot(item) for you to wire into your
    game's real combat/loot systems (see comments near those functions).
]]

-- ===========================================================================
-- GUARD: prevent duplicate menus if this LocalScript ever runs more than once
-- ===========================================================================
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer

if LocalPlayer:GetAttribute("UtilityMenu_Active") then
    return
end
LocalPlayer:SetAttribute("UtilityMenu_Active", true)

-- ===========================================================================
-- SERVICES
-- ===========================================================================
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")

-- ===========================================================================
-- CONFIGURATION (edit these)
-- ===========================================================================
local Config = {
    ToggleKey = Enum.KeyCode.RightControl,

    WalkSpeedMin = 16,
    WalkSpeedMax = 200,
    WalkSpeedDefault = 16,

    JumpHeightMin = 7,
    JumpHeightMax = 100,
    JumpHeightDefault = 7.2,

    JumpPowerMin = 50,
    JumpPowerMax = 300,
    JumpPowerDefault = 50,

    FarmHoverHeight = 6,          -- studs above the enemy's HumanoidRootPart
    FarmRetargetThreshold = 3,    -- studs of drift before re-tweening to a moving target
    FarmAttackRange = 10,         -- only call attackTarget once within this many studs
    LootStoppingDistance = 4,     -- studs from the loot item to stop at

    TweenSpeed = 0.35,            -- seconds per movement tween
    TargetSearchInterval = 0.5,   -- seconds between target re-scans

    FallbackEnemyFolder = "Enemies", -- Workspace folder used if no FarmableEnemy tags exist

    LootTags = { "LootChest", "DevilFruit" }, -- add more tags here

    RaidBossFallbackFolder = "RaidBosses", -- Workspace folder used if no RaidBoss tags exist
    RaidHoverHeight = 10,
    RaidAttackRange = 12,
    RaidMissesBeforeServerHop = 10, -- consecutive "no boss found" scans before auto-hopping

    GachaCheckInterval = 1.0, -- seconds between performGacha() calls while Auto Gacha is on

    -- "Admin Panel" NPC: buys Raid Chip (Beli/Fragment), accepts quests, then
    -- later returns for materials/upgrade/equip. EDIT AdminPanelNPCName to the
    -- real NPC's instance name in your game — this is not knowable from here.
    AdminPanelNPCName = "Admin",
    AdminPanelInteractRange = 6,
    AdminPanelCurrency = "Beli", -- "Beli" or "Fragment"
    AdminPanelMaxBeliCost = 1000000, -- only relevant if your purchaseRaidChip() hook checks it
    AdminPanelQuestTimeout = 180, -- seconds to wait for isAdminPanelQuestComplete() before giving up

    PvPStickDistance = 4, -- studs to stay from the PvP target while attacking
    PvPCombo = {          -- looped attack sequence; map each Move name to your real combat system
        { Move = "Light1", Delay = 0.3 },
        { Move = "Light2", Delay = 0.3 },
        { Move = "Heavy",  Delay = 0.6 },
    },

    ESP = {
        ShowNames = true,
        ShowHealth = true,
        ShowDistance = true,
        OnlyOpposingTeam = false,
        UpdateInterval = 0.25,
        OutlineColor = Color3.fromRGB(255, 70, 70),
        HealthBarBackground = Color3.fromRGB(40, 40, 40),
        HealthBarFill = Color3.fromRGB(70, 220, 90),
        TextColor = Color3.fromRGB(255, 255, 255),
    },

    Theme = {
        Background = Color3.fromRGB(28, 28, 34),
        Panel = Color3.fromRGB(38, 38, 46),
        Accent = Color3.fromRGB(90, 140, 255),
        AccentOff = Color3.fromRGB(70, 70, 80),
        Text = Color3.fromRGB(235, 235, 240),
        SubText = Color3.fromRGB(165, 165, 175),
        Success = Color3.fromRGB(90, 200, 120),
        Error = Color3.fromRGB(230, 90, 90),
    },
}

-- ===========================================================================
-- CENTRAL STATE
-- ===========================================================================
local State = {
    Enabled = {           -- feature name -> bool
        FixLag = false,
        FullBright = false,
        SpeedWalk = false,
        HighJump = false,
        Noclip = false,
        AutoFarm = false,
        AutoLoot = false,
        AutoRaid = false,
        AutoPvP = false,
        AutoGacha = false,
        AdminPanel = false,
        ESP = false,
    },
    WalkSpeedValue = Config.WalkSpeedDefault,
    JumpValue = Config.JumpHeightDefault,
    SelectedEnemyType = nil,
    SelectedLootTypes = {}, -- set: name -> true
    SelectedPvPTarget = nil,
    SelectedRaidBoss = nil,

    GachaPriorityActive = false, -- when true, Farm/Loot/Raid/PvP pause in place (not stop) until Gacha is done
    RaidMissStreak = 0,

    NoclipRequesters = {},  -- set: reason -> true
    OriginalCollide = {},   -- BasePart -> bool (current character only)

    OriginalLighting = nil,
    OriginalFx = {},        -- Instance -> { property = value }
    FxConnections = {},     -- cleanup connections for Fix Lag descendant watching

    ActiveTween = {},       -- feature name -> Tween
    Loops = {},             -- feature name -> bool (loop run-flags)

    ESPObjects = {},        -- Player -> { highlight, billboard, conn... }

    SuppressHumanoidWatch = false,
    WalkSpeedWarnedOnce = false,
}

local Character = LocalPlayer.Character
local Humanoid = Character and Character:FindFirstChildOfClass("Humanoid")

-- Populated later (UI section) with { toggle = <toggle handle>, statusLabel = <TextLabel> }
-- per movement feature name ("AutoFarm" / "AutoLoot" / "AutoPvP"), so that code
-- which stops one of these features from elsewhere can correct its switch + label.
local MovementUI = {}

-- ===========================================================================
-- NOTIFICATIONS
-- ===========================================================================
local notifHolder -- assigned after UI is built
local notifCounter = 0

local function Notify(text, kind)
    if not notifHolder then return end
    notifCounter += 1
    local theme = Config.Theme
    local color = kind == "error" and theme.Error or (kind == "success" and theme.Success or theme.Accent)

    local label = Instance.new("TextLabel")
    label.Size = UDim2.new(1, 0, 0, 32)
    label.BackgroundColor3 = theme.Panel
    label.BorderSizePixel = 0
    label.TextColor3 = theme.Text
    label.Font = Enum.Font.GothamMedium
    label.TextSize = 13
    label.Text = "  " .. text
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.LayoutOrder = notifCounter
    label.Parent = notifHolder

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 6)
    corner.Parent = label

    local stripe = Instance.new("Frame")
    stripe.Size = UDim2.new(0, 3, 1, 0)
    stripe.BackgroundColor3 = color
    stripe.BorderSizePixel = 0
    stripe.Parent = label

    task.delay(3, function()
        if label and label.Parent then
            local tween = TweenService:Create(label, TweenInfo.new(0.3), { BackgroundTransparency = 1, TextTransparency = 1 })
            tween:Play()
            tween.Completed:Wait()
            label:Destroy()
        end
    end)
end

-- ===========================================================================
-- UI CONSTRUCTION
-- ===========================================================================
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "UtilityMenuGui"
ScreenGui.ResetOnSpawn = false
ScreenGui.IgnoreGuiInset = true
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
ScreenGui.Parent = PlayerGui

-- Notification holder (top-right stack)
notifHolder = Instance.new("Frame")
notifHolder.Name = "Notifications"
notifHolder.Size = UDim2.new(0, 260, 1, -20)
notifHolder.Position = UDim2.new(1, -270, 0, 10)
notifHolder.BackgroundTransparency = 1
notifHolder.Parent = ScreenGui

local notifLayout = Instance.new("UIListLayout")
notifLayout.Padding = UDim.new(0, 6)
notifLayout.SortOrder = Enum.SortOrder.LayoutOrder
notifLayout.Parent = notifHolder

-- Lightweight hover-brighten effect for buttons, used throughout the UI.
local function AddHoverEffect(button, normalColor, hoverColor)
    button.MouseEnter:Connect(function()
        TweenService:Create(button, TweenInfo.new(0.12), { BackgroundColor3 = hoverColor }):Play()
    end)
    button.MouseLeave:Connect(function()
        TweenService:Create(button, TweenInfo.new(0.12), { BackgroundColor3 = normalColor }):Play()
    end)
end

local function Lighten(color, amount)
    local h, s, v = color:ToHSV()
    return Color3.fromHSV(h, s, math.clamp(v + amount, 0, 1))
end

-- Floating toggle button (always visible, for mobile + collapsed state)
local ToggleButton = Instance.new("TextButton")
ToggleButton.Name = "ToggleButton"
ToggleButton.Size = UDim2.new(0, 46, 0, 46)
ToggleButton.Position = UDim2.new(0, 10, 0.5, -23)
ToggleButton.BackgroundColor3 = Config.Theme.Accent
ToggleButton.Text = "☰"
ToggleButton.TextColor3 = Color3.new(1, 1, 1)
ToggleButton.TextSize = 20
ToggleButton.Font = Enum.Font.GothamBold
ToggleButton.Parent = ScreenGui
Instance.new("UICorner", ToggleButton).CornerRadius = UDim.new(1, 0)
AddHoverEffect(ToggleButton, Config.Theme.Accent, Lighten(Config.Theme.Accent, 0.1))

-- Main window
local Main = Instance.new("Frame")
Main.Name = "MainWindow"
Main.Size = UDim2.new(0, 320, 0, 430)
Main.Position = UDim2.new(0, 60, 0.5, -215)
Main.BackgroundColor3 = Config.Theme.Background
Main.BorderSizePixel = 0
Main.Visible = true
Main.Parent = ScreenGui
Instance.new("UICorner", Main).CornerRadius = UDim.new(0, 12)

local MainStroke = Instance.new("UIStroke")
MainStroke.Color = Config.Theme.Accent
MainStroke.Transparency = 0.7
MainStroke.Thickness = 1
MainStroke.Parent = Main

local TopBar = Instance.new("Frame")
TopBar.Name = "TopBar"
TopBar.Size = UDim2.new(1, 0, 0, 38)
TopBar.BackgroundColor3 = Config.Theme.Panel
TopBar.BorderSizePixel = 0
TopBar.Parent = Main
Instance.new("UICorner", TopBar).CornerRadius = UDim.new(0, 12)

local TopBarGradient = Instance.new("UIGradient")
TopBarGradient.Color = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Lighten(Config.Theme.Panel, 0.03)),
    ColorSequenceKeypoint.new(1, Config.Theme.Panel),
})
TopBarGradient.Rotation = 90
TopBarGradient.Parent = TopBar

-- Covers the bottom corners TopBar's own rounding would otherwise poke into the content area
local TopBarMask = Instance.new("Frame")
TopBarMask.BackgroundColor3 = Config.Theme.Panel
TopBarMask.BorderSizePixel = 0
TopBarMask.Size = UDim2.new(1, 0, 0, 12)
TopBarMask.Position = UDim2.new(0, 0, 1, -12)
TopBarMask.ZIndex = 0
TopBarMask.Parent = TopBar

local Title = Instance.new("TextLabel")
Title.BackgroundTransparency = 1
Title.Size = UDim2.new(1, -80, 1, 0)
Title.Position = UDim2.new(0, 12, 0, 0)
Title.Text = "🔧  Utility Menu"
Title.Font = Enum.Font.GothamBold
Title.TextSize = 14
Title.TextColor3 = Config.Theme.Text
Title.TextXAlignment = Enum.TextXAlignment.Left
Title.Parent = TopBar

local MinimizeButton = Instance.new("TextButton")
MinimizeButton.Size = UDim2.new(0, 28, 0, 28)
MinimizeButton.Position = UDim2.new(1, -68, 0, 5)
MinimizeButton.BackgroundColor3 = Config.Theme.AccentOff
MinimizeButton.Text = "—"
MinimizeButton.TextColor3 = Config.Theme.Text
MinimizeButton.Font = Enum.Font.GothamBold
MinimizeButton.Parent = TopBar
Instance.new("UICorner", MinimizeButton).CornerRadius = UDim.new(0, 7)
AddHoverEffect(MinimizeButton, Config.Theme.AccentOff, Lighten(Config.Theme.AccentOff, 0.1))

local CloseButton = Instance.new("TextButton")
CloseButton.Size = UDim2.new(0, 28, 0, 28)
CloseButton.Position = UDim2.new(1, -34, 0, 5)
CloseButton.BackgroundColor3 = Config.Theme.Error
CloseButton.Text = "✕"
CloseButton.TextColor3 = Color3.new(1, 1, 1)
CloseButton.Font = Enum.Font.GothamBold
CloseButton.Parent = TopBar
Instance.new("UICorner", CloseButton).CornerRadius = UDim.new(0, 7)
AddHoverEffect(CloseButton, Config.Theme.Error, Lighten(Config.Theme.Error, 0.1))

-- Collapses as a single unit when the menu is minimized
local ContentArea = Instance.new("Frame")
ContentArea.Name = "ContentArea"
ContentArea.Size = UDim2.new(1, -12, 1, -46)
ContentArea.Position = UDim2.new(0, 6, 0, 40)
ContentArea.BackgroundTransparency = 1
ContentArea.Parent = Main

-- Tab bar
local TabBar = Instance.new("Frame")
TabBar.Name = "TabBar"
TabBar.Size = UDim2.new(1, 0, 0, 30)
TabBar.BackgroundTransparency = 1
TabBar.Parent = ContentArea

local TabBarLayout = Instance.new("UIListLayout")
TabBarLayout.FillDirection = Enum.FillDirection.Horizontal
TabBarLayout.Padding = UDim.new(0, 4)
TabBarLayout.SortOrder = Enum.SortOrder.LayoutOrder
TabBarLayout.Parent = TabBar

-- Tab pages
local TabPages = Instance.new("Frame")
TabPages.Name = "TabPages"
TabPages.Size = UDim2.new(1, 0, 1, -34)
TabPages.Position = UDim2.new(0, 0, 0, 34)
TabPages.BackgroundTransparency = 1
TabPages.Parent = ContentArea

local function NewTabPage()
    local page = Instance.new("ScrollingFrame")
    page.Size = UDim2.new(1, 0, 1, 0)
    page.BackgroundTransparency = 1
    page.BorderSizePixel = 0
    page.ScrollBarThickness = 4
    page.CanvasSize = UDim2.new(0, 0, 0, 0)
    page.AutomaticCanvasSize = Enum.AutomaticSize.Y
    page.Visible = false
    page.Parent = TabPages

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 8)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = page

    return page
end

local VisualsTab = NewTabPage()
local MovementTab = NewTabPage()
local CombatTab = NewTabPage()
local ProgressTab = NewTabPage()

local tabDefs = {
    { name = "Visuals", icon = "🎨", page = VisualsTab },
    { name = "Move", icon = "🏃", page = MovementTab },
    { name = "Combat", icon = "⚔️", page = CombatTab },
    { name = "Progress", icon = "📈", page = ProgressTab },
}

local function ShowTab(selectedPage)
    for _, def in ipairs(tabDefs) do
        local isActive = def.page == selectedPage
        def.page.Visible = isActive
        def.button.BackgroundColor3 = isActive and Config.Theme.Accent or Config.Theme.Panel
        def.button.TextColor3 = isActive and Color3.new(1, 1, 1) or Config.Theme.SubText
    end
end

for i, def in ipairs(tabDefs) do
    local button = Instance.new("TextButton")
    button.Size = UDim2.new(1 / #tabDefs, -3, 1, 0)
    button.BackgroundColor3 = Config.Theme.Panel
    button.Text = def.icon .. " " .. def.name
    button.TextColor3 = Config.Theme.SubText
    button.Font = Enum.Font.GothamMedium
    button.TextSize = 11
    button.LayoutOrder = i
    button.Parent = TabBar
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 7)
    def.button = button

    button.MouseButton1Click:Connect(function()
        ShowTab(def.page)
    end)
end

ShowTab(VisualsTab)

-- ---------------------------------------------------------------------------
-- Draggable behaviour (TopBar drags Main; works for mouse + touch)
-- ---------------------------------------------------------------------------
local function MakeDraggable(handle, target)
    local dragging = false
    local dragStart, startPos

    handle.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = target.Position
            local conn
            conn = input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                    conn:Disconnect()
                end
            end)
        end
    end)

    handle.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            target.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end)
end

MakeDraggable(TopBar, Main)

-- ---------------------------------------------------------------------------
-- Show / hide / minimize / toggle-key wiring
-- ---------------------------------------------------------------------------
local menuCollapsed = false

local function SetMenuVisible(visible)
    Main.Visible = visible
end

ToggleButton.MouseButton1Click:Connect(function()
    SetMenuVisible(not Main.Visible)
end)

CloseButton.MouseButton1Click:Connect(function()
    SetMenuVisible(false)
end)

MinimizeButton.MouseButton1Click:Connect(function()
    menuCollapsed = not menuCollapsed
    ContentArea.Visible = not menuCollapsed
    Main.Size = menuCollapsed and UDim2.new(0, 320, 0, 38) or UDim2.new(0, 320, 0, 430)
end)

UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then return end
    if input.KeyCode == Config.ToggleKey then
        SetMenuVisible(not Main.Visible)
    end
end)

-- ---------------------------------------------------------------------------
-- Reusable UI widgets
-- ---------------------------------------------------------------------------
local function NewSection(parentPage, order)
    local frame = Instance.new("Frame")
    frame.BackgroundColor3 = Config.Theme.Panel
    frame.Size = UDim2.new(1, 0, 0, 0)
    frame.AutomaticSize = Enum.AutomaticSize.Y
    frame.LayoutOrder = order
    frame.Parent = parentPage
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 8)

    local accentStripe = Instance.new("Frame")
    accentStripe.BackgroundColor3 = Config.Theme.Accent
    accentStripe.BorderSizePixel = 0
    accentStripe.Size = UDim2.new(0, 3, 1, 0)
    accentStripe.ZIndex = 2
    accentStripe.Parent = frame
    local stripeCorner = Instance.new("UICorner")
    stripeCorner.CornerRadius = UDim.new(1, 0)
    stripeCorner.Parent = accentStripe

    local padding = Instance.new("UIPadding")
    padding.PaddingTop = UDim.new(0, 6)
    padding.PaddingBottom = UDim.new(0, 6)
    padding.PaddingLeft = UDim.new(0, 12)
    padding.PaddingRight = UDim.new(0, 8)
    padding.Parent = frame

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 6)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = frame

    return frame
end

local function NewLabel(parent, text, order, subText)
    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.new(1, 0, 0, 16)
    label.Font = Enum.Font.Gotham
    label.TextSize = 12
    label.TextColor3 = subText and Config.Theme.SubText or Config.Theme.Text
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Text = text
    label.LayoutOrder = order or 0
    label.Parent = parent
    return label
end

-- Toggle switch widget
local function NewToggle(parent, text, default, order, onChanged)
    local row = Instance.new("Frame")
    row.BackgroundTransparency = 1
    row.Size = UDim2.new(1, 0, 0, 24)
    row.LayoutOrder = order
    row.Parent = parent

    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.new(1, -46, 1, 0)
    label.Font = Enum.Font.Gotham
    label.TextSize = 13
    label.TextColor3 = Config.Theme.Text
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Text = text
    label.Parent = row

    local switch = Instance.new("TextButton")
    switch.Size = UDim2.new(0, 40, 0, 20)
    switch.Position = UDim2.new(1, -40, 0.5, -10)
    switch.BackgroundColor3 = default and Config.Theme.Accent or Config.Theme.AccentOff
    switch.Text = ""
    switch.Parent = row
    Instance.new("UICorner", switch).CornerRadius = UDim.new(1, 0)

    local knob = Instance.new("Frame")
    knob.Size = UDim2.new(0, 16, 0, 16)
    knob.Position = default and UDim2.new(1, -18, 0.5, -8) or UDim2.new(0, 2, 0.5, -8)
    knob.BackgroundColor3 = Color3.new(1, 1, 1)
    knob.Parent = switch
    Instance.new("UICorner", knob).CornerRadius = UDim.new(1, 0)

    local state = default
    switch.MouseButton1Click:Connect(function()
        state = not state
        switch.BackgroundColor3 = state and Config.Theme.Accent or Config.Theme.AccentOff
        knob:TweenPosition(state and UDim2.new(1, -18, 0.5, -8) or UDim2.new(0, 2, 0.5, -8), "Out", "Quad", 0.15, true)
        onChanged(state)
    end)

    return {
        Set = function(value)
            state = value
            switch.BackgroundColor3 = state and Config.Theme.Accent or Config.Theme.AccentOff
            knob.Position = state and UDim2.new(1, -18, 0.5, -8) or UDim2.new(0, 2, 0.5, -8)
        end,
        Get = function() return state end,
    }
end

-- Slider + numeric textbox pair, kept in sync
local function NewSliderWithInput(parent, text, min, max, default, order, onChanged)
    local container = Instance.new("Frame")
    container.BackgroundTransparency = 1
    container.Size = UDim2.new(1, 0, 0, 46)
    container.LayoutOrder = order
    container.Parent = parent

    NewLabel(container, text, 0)

    local sliderBar = Instance.new("Frame")
    sliderBar.Size = UDim2.new(1, -56, 0, 6)
    sliderBar.Position = UDim2.new(0, 0, 0, 24)
    sliderBar.BackgroundColor3 = Config.Theme.AccentOff
    sliderBar.Parent = container
    Instance.new("UICorner", sliderBar).CornerRadius = UDim.new(1, 0)

    local fill = Instance.new("Frame")
    fill.BackgroundColor3 = Config.Theme.Accent
    fill.Size = UDim2.new((default - min) / (max - min), 0, 1, 0)
    fill.Parent = sliderBar
    Instance.new("UICorner", fill).CornerRadius = UDim.new(1, 0)

    local input = Instance.new("TextBox")
    input.Size = UDim2.new(0, 48, 0, 22)
    input.Position = UDim2.new(1, -48, 0, 16)
    input.BackgroundColor3 = Config.Theme.AccentOff
    input.TextColor3 = Config.Theme.Text
    input.Font = Enum.Font.Gotham
    input.TextSize = 12
    input.Text = tostring(default)
    input.ClearTextOnFocus = false
    input.Parent = container
    Instance.new("UICorner", input).CornerRadius = UDim.new(0, 6)

    local value = default
    local function SetValue(v, fromInput)
        v = math.clamp(v, min, max)
        value = v
        fill.Size = UDim2.new((v - min) / (max - min), 0, 1, 0)
        if not fromInput then
            input.Text = string.format("%.1f", v)
        end
        onChanged(v)
    end

    local draggingSlider = false
    sliderBar.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            draggingSlider = true
        end
    end)
    UserInputService.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            draggingSlider = false
        end
    end)
    UserInputService.InputChanged:Connect(function(i)
        if draggingSlider and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local rel = math.clamp((i.Position.X - sliderBar.AbsolutePosition.X) / sliderBar.AbsoluteSize.X, 0, 1)
            SetValue(min + rel * (max - min))
        end
    end)

    input.FocusLost:Connect(function()
        local num = tonumber(input.Text)
        if num then
            SetValue(num, true)
        else
            input.Text = string.format("%.1f", value)
            Notify("Invalid number entered for " .. text, "error")
        end
    end)

    return {
        SetValue = SetValue,
        GetValue = function() return value end,
    }
end

-- Searchable dropdown. multi = true allows several selections.
local function NewDropdown(parent, text, order, multi, getItemsFn, onChange)
    local container = Instance.new("Frame")
    container.BackgroundTransparency = 1
    container.Size = UDim2.new(1, 0, 0, 0)
    container.AutomaticSize = Enum.AutomaticSize.Y
    container.LayoutOrder = order
    container.Parent = parent

    NewLabel(container, text, 0)

    local button = Instance.new("TextButton")
    button.Size = UDim2.new(1, 0, 0, 26)
    button.Position = UDim2.new(0, 0, 0, 18)
    button.BackgroundColor3 = Config.Theme.AccentOff
    button.Text = "Select..."
    button.TextColor3 = Config.Theme.Text
    button.Font = Enum.Font.Gotham
    button.TextSize = 12
    button.Parent = container
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 6)

    local panel = Instance.new("Frame")
    panel.Size = UDim2.new(1, 0, 0, 130)
    panel.Position = UDim2.new(0, 0, 0, 48)
    panel.BackgroundColor3 = Config.Theme.Background
    panel.Visible = false
    panel.Parent = container
    Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 6)

    local search = Instance.new("TextBox")
    search.Size = UDim2.new(1, -8, 0, 22)
    search.Position = UDim2.new(0, 4, 0, 4)
    search.BackgroundColor3 = Config.Theme.AccentOff
    search.PlaceholderText = "Search..."
    search.Text = ""
    search.TextColor3 = Config.Theme.Text
    search.Font = Enum.Font.Gotham
    search.TextSize = 12
    search.Parent = panel
    Instance.new("UICorner", search).CornerRadius = UDim.new(0, 6)

    local list = Instance.new("ScrollingFrame")
    list.Size = UDim2.new(1, -8, 1, -32)
    list.Position = UDim2.new(0, 4, 0, 30)
    list.BackgroundTransparency = 1
    list.BorderSizePixel = 0
    list.ScrollBarThickness = 4
    list.CanvasSize = UDim2.new(0, 0, 0, 0)
    list.AutomaticCanvasSize = Enum.AutomaticSize.Y
    list.Parent = panel

    local listLayout = Instance.new("UIListLayout")
    listLayout.Padding = UDim.new(0, 2)
    listLayout.Parent = list

    local selected = {} -- name -> true

    local function UpdateButtonText()
        local names = {}
        for name in pairs(selected) do table.insert(names, name) end
        if #names == 0 then
            button.Text = "Select..."
        else
            table.sort(names)
            button.Text = table.concat(names, ", ")
        end
    end

    local function RefreshList()
        for _, child in ipairs(list:GetChildren()) do
            if child:IsA("TextButton") then child:Destroy() end
        end
        local filterText = string.lower(search.Text)
        local items = getItemsFn()
        for _, itemName in ipairs(items) do
            if filterText == "" or string.find(string.lower(itemName), filterText, 1, true) then
                local item = Instance.new("TextButton")
                item.Size = UDim2.new(1, 0, 0, 22)
                item.BackgroundColor3 = selected[itemName] and Config.Theme.Accent or Config.Theme.Panel
                item.Text = itemName
                item.TextColor3 = Config.Theme.Text
                item.Font = Enum.Font.Gotham
                item.TextSize = 12
                item.Parent = list
                Instance.new("UICorner", item).CornerRadius = UDim.new(0, 4)

                item.MouseButton1Click:Connect(function()
                    if multi then
                        selected[itemName] = not selected[itemName] or nil
                        item.BackgroundColor3 = selected[itemName] and Config.Theme.Accent or Config.Theme.Panel
                    else
                        selected = { [itemName] = true }
                        panel.Visible = false
                    end
                    UpdateButtonText()
                    onChange(selected)
                end)
            end
        end
    end

    search:GetPropertyChangedSignal("Text"):Connect(RefreshList)

    button.MouseButton1Click:Connect(function()
        panel.Visible = not panel.Visible
        if panel.Visible then RefreshList() end
    end)

    return {
        GetSelected = function() return selected end,
    }
end

-- ===========================================================================
-- NOCLIP (shared, reference-counted — used by the manual toggle, Auto Farm,
-- and Auto Loot alike)
-- ===========================================================================
local function CaptureAndSetCollide(part, collideValue)
    if State.OriginalCollide[part] == nil then
        State.OriginalCollide[part] = part.CanCollide
    end
    part.CanCollide = collideValue
end

local function ApplyNoclipToCharacter(enabled)
    local character = LocalPlayer.Character
    if not character then return end

    for _, part in ipairs(character:GetDescendants()) do
        if part:IsA("BasePart") then
            if enabled then
                CaptureAndSetCollide(part, false)
            elseif State.OriginalCollide[part] ~= nil then
                part.CanCollide = State.OriginalCollide[part]
            end
        end
    end

    if not enabled then
        State.OriginalCollide = {}
    end

    if State.FxConnections.NoclipWatch then
        State.FxConnections.NoclipWatch:Disconnect()
        State.FxConnections.NoclipWatch = nil
    end

    if enabled then
        State.FxConnections.NoclipWatch = character.DescendantAdded:Connect(function(desc)
            if desc:IsA("BasePart") and next(State.NoclipRequesters) ~= nil then
                CaptureAndSetCollide(desc, false)
            end
        end)
    end
end

local function RequestNoclip(reason)
    State.NoclipRequesters[reason] = true
    ApplyNoclipToCharacter(true)
end

local function ReleaseNoclip(reason)
    State.NoclipRequesters[reason] = nil
    if next(State.NoclipRequesters) == nil then
        ApplyNoclipToCharacter(false)
    end
end

-- ===========================================================================
-- FEATURE 1: FIX LAG
-- ===========================================================================
local FX_CLASSES = {
    ParticleEmitter = true, Trail = true, Beam = true, Smoke = true,
    Fire = true, Sparkles = true, PointLight = true, SpotLight = true,
    SurfaceLight = true,
}

local LIGHTING_FX_CLASSES = {
    BloomEffect = true, BlurEffect = true, SunRaysEffect = true,
    ColorCorrectionEffect = true, DepthOfFieldEffect = true,
}

local function ProcessFixLagInstance(inst)
    if State.OriginalFx[inst] then return end -- already processed

    if FX_CLASSES[inst.ClassName] then
        State.OriginalFx[inst] = { Enabled = inst.Enabled }
        inst.Enabled = false
    elseif LIGHTING_FX_CLASSES[inst.ClassName] then
        State.OriginalFx[inst] = { Enabled = inst.Enabled }
        inst.Enabled = false
    elseif inst:IsA("BasePart") and inst.Material ~= Enum.Material.Plastic then
        -- Only touch parts that are purely decorative: not inside a Tool, not
        -- inside any Model (that covers NPCs, items, enemies, interactable
        -- gameplay objects — anything grouped under a Model is treated as
        -- "might matter" and left alone), and not part of any character.
        local isInsideToolOrModel = inst:FindFirstAncestorWhichIsA("Tool") ~= nil or inst:FindFirstAncestorOfClass("Model") ~= nil

        local isCharacterPart = false
        for _, player in ipairs(Players:GetPlayers()) do
            if player.Character and inst:IsDescendantOf(player.Character) then
                isCharacterPart = true
                break
            end
        end

        if not isInsideToolOrModel and not isCharacterPart then
            State.OriginalFx[inst] = { Material = inst.Material }
            inst.Material = Enum.Material.SmoothPlastic
        end
    end

    if State.OriginalFx[inst] then
        inst.Destroying:Connect(function()
            State.OriginalFx[inst] = nil
        end)
    end
end

local function EnableFixLag()
    for _, inst in ipairs(Workspace:GetDescendants()) do
        ProcessFixLagInstance(inst)
    end

    State.FxConnections.FixLagWatch = Workspace.DescendantAdded:Connect(ProcessFixLagInstance)

    if Lighting.FogEnd > 0 then
        State.OriginalFx[Lighting] = State.OriginalFx[Lighting] or {}
        State.OriginalFx[Lighting].FogEnd = Lighting.FogEnd
        State.OriginalFx[Lighting].FogStart = Lighting.FogStart
        Lighting.FogEnd = 1000000
        Lighting.FogStart = 0
    end

    -- Shadows (where supported client-side)
    State.OriginalFx[Lighting] = State.OriginalFx[Lighting] or {}
    State.OriginalFx[Lighting].GlobalShadows = Lighting.GlobalShadows
    Lighting.GlobalShadows = false

    Notify("Fix Lag enabled", "success")
end

local function DisableFixLag()
    if State.FxConnections.FixLagWatch then
        State.FxConnections.FixLagWatch:Disconnect()
        State.FxConnections.FixLagWatch = nil
    end

    for inst, original in pairs(State.OriginalFx) do
        if inst ~= Lighting and inst.Parent then
            for prop, value in pairs(original) do
                local ok = pcall(function() inst[prop] = value end)
                if not ok then
                    warn("[UtilityMenu] Could not restore " .. prop .. " on " .. inst:GetFullName())
                end
            end
        end
    end

    if State.OriginalFx[Lighting] then
        for prop, value in pairs(State.OriginalFx[Lighting]) do
            Lighting[prop] = value
        end
        State.OriginalFx[Lighting] = nil
    end

    State.OriginalFx = {}
    Notify("Fix Lag disabled", "success")
end

-- ===========================================================================
-- FEATURE 2: FULL BRIGHT
-- ===========================================================================
local function EnableFullBright()
    State.OriginalLighting = {
        Brightness = Lighting.Brightness,
        Ambient = Lighting.Ambient,
        OutdoorAmbient = Lighting.OutdoorAmbient,
        ExposureCompensation = Lighting.ExposureCompensation,
        GlobalShadows = Lighting.GlobalShadows,
    }

    Lighting.Brightness = 2
    Lighting.Ambient = Color3.fromRGB(150, 150, 150)
    Lighting.OutdoorAmbient = Color3.fromRGB(150, 150, 150)
    Lighting.ExposureCompensation = 0.5
    Lighting.GlobalShadows = false

    Notify("Full Bright enabled", "success")
end

local function DisableFullBright()
    if State.OriginalLighting then
        for prop, value in pairs(State.OriginalLighting) do
            Lighting[prop] = value
        end
        State.OriginalLighting = nil
    end
    Notify("Full Bright disabled", "success")
end

-- ===========================================================================
-- FEATURE 3 & 4: SPEED WALK / HIGH JUMP
-- ===========================================================================
local function GetHumanoid()
    local character = LocalPlayer.Character
    return character and character:FindFirstChildOfClass("Humanoid")
end

local function ApplyWalkSpeed()
    local humanoid = GetHumanoid()
    if not humanoid then return end
    State.SuppressHumanoidWatch = true
    humanoid.WalkSpeed = State.WalkSpeedValue
    task.defer(function() State.SuppressHumanoidWatch = false end)
end

local function ApplyJump()
    local humanoid = GetHumanoid()
    if not humanoid then return end
    State.SuppressHumanoidWatch = true -- shared debounce flag, same one ApplyWalkSpeed uses
    if humanoid.UseJumpPower then
        humanoid.JumpPower = State.JumpValue
    else
        humanoid.JumpHeight = State.JumpValue
    end
    task.defer(function() State.SuppressHumanoidWatch = false end)
end

local function WatchHumanoidOverrides(humanoid)
    State.FxConnections.WalkSpeedWatch = humanoid:GetPropertyChangedSignal("WalkSpeed"):Connect(function()
        if State.Enabled.SpeedWalk and not State.SuppressHumanoidWatch
            and math.abs(humanoid.WalkSpeed - State.WalkSpeedValue) > 0.01 then
            Notify("Server changed WalkSpeed to " .. tostring(humanoid.WalkSpeed), "error")
        end
    end)
end

-- ===========================================================================
-- FEATURE 7: NOCLIP (manual toggle wrapper)
-- ===========================================================================
local MANUAL_NOCLIP_REASON = "Manual"

local function EnableManualNoclip()
    RequestNoclip(MANUAL_NOCLIP_REASON)
    Notify("Noclip enabled", "success")
end

local function DisableManualNoclip()
    ReleaseNoclip(MANUAL_NOCLIP_REASON)
    Notify("Noclip disabled", "success")
end

-- ===========================================================================
-- SHARED: stop a movement feature (Auto Farm / Auto Loot / Auto PvP) and keep
-- its toggle switch + status label honest, whether it was stopped by another
-- feature taking over movement control or it stopped itself (e.g. no target
-- type selected). This is what keeps the UI from showing "running" on a
-- feature that silently died.
-- ===========================================================================
local function StopMovementFeature(featureName)
    if not State.Enabled[featureName] then return end
    State.Enabled[featureName] = false
    State.Loops[featureName] = false
    local ui = MovementUI[featureName]
    if ui then
        ui.statusLabel.Text = "Status: idle"
        ui.toggle.Set(false)
    end
end

-- Call at the top of each Farm/Loot/Raid/PvP loop iteration. While Auto Gacha
-- is running it blocks in place (does NOT stop the feature or touch its UI),
-- so the feature resumes exactly where it left off once Gacha finishes —
-- "gacha xong mới làm tiếp".
local function WaitWhileGachaPriority(loopFlagName)
    while State.GachaPriorityActive and State.Loops[loopFlagName] do
        task.wait(0.2)
    end
end

-- ===========================================================================
-- FEATURE 5: AUTO FARM
-- ===========================================================================
local AUTOFARM_NOCLIP_REASON = "AutoFarm"

-- Connect this to your game's real combat system.
-- Example: game.ReplicatedStorage.Remotes.Attack:FireServer(target)
local function attackTarget(target)
    warn("[UtilityMenu] attackTarget(" .. target.Name .. ") called — no combat system connected yet. " ..
        "Wire this function to your game's existing attack remote/module.")
end

local function GetEnemyModels()
    local tagged = CollectionService:GetTagged("FarmableEnemy")
    if #tagged > 0 then return tagged end

    local folder = Workspace:FindFirstChild(Config.FallbackEnemyFolder)
    local result = {}
    if folder then
        for _, child in ipairs(folder:GetChildren()) do
            if child:IsA("Model") then
                table.insert(result, child)
            end
        end
    end
    return result
end

local function GetEnemyTypeNames()
    local seen, names = {}, {}
    for _, model in ipairs(GetEnemyModels()) do
        if not seen[model.Name] then
            seen[model.Name] = true
            table.insert(names, model.Name)
        end
    end
    table.sort(names)
    return names
end

local function IsAlive(model)
    local humanoid = model:FindFirstChildOfClass("Humanoid")
    return humanoid ~= nil and humanoid.Health > 0
end

-- Generic nearest-living-model search, shared by Auto Farm and Auto Raid.
local function FindNearestOfType(getModelsFn, typeName)
    local character = LocalPlayer.Character
    local rootPart = character and character:FindFirstChild("HumanoidRootPart")
    if not rootPart then return nil end

    local nearest, nearestDist = nil, math.huge
    for _, model in ipairs(getModelsFn()) do
        if model.Name == typeName and IsAlive(model) then
            local modelRoot = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
            if modelRoot then
                local dist = (modelRoot.Position - rootPart.Position).Magnitude
                if dist < nearestDist then
                    nearest, nearestDist = model, dist
                end
            end
        end
    end
    return nearest
end

local function FindNearestEnemy(typeName)
    return FindNearestOfType(GetEnemyModels, typeName)
end

local function MoveToPosition(featureKey, targetCFrame)
    local character = LocalPlayer.Character
    local rootPart = character and character:FindFirstChild("HumanoidRootPart")
    if not rootPart then return end

    if State.ActiveTween[featureKey] then
        State.ActiveTween[featureKey]:Cancel()
    end

    local tween = TweenService:Create(rootPart, TweenInfo.new(Config.TweenSpeed, Enum.EasingStyle.Linear), { CFrame = targetCFrame })
    State.ActiveTween[featureKey] = tween
    tween:Play()
end

local lastFarmTargetPos = nil

local function AutoFarmLoop()
    State.Loops.AutoFarm = true
    RequestNoclip(AUTOFARM_NOCLIP_REASON)

    while State.Loops.AutoFarm do
        WaitWhileGachaPriority("AutoFarm")
        if not State.Loops.AutoFarm then break end

        local typeName = State.SelectedEnemyType
        if not typeName then
            Notify("Select an enemy type to start Auto Farm", "error")
            break
        end

        local target = FindNearestEnemy(typeName)
        if not target then
            Notify("Waiting for enemy to spawn", "error")
            lastFarmTargetPos = nil
        else
            local enemyRoot = target:FindFirstChild("HumanoidRootPart") or target.PrimaryPart
            local character = LocalPlayer.Character
            local rootPart = character and character:FindFirstChild("HumanoidRootPart")

            if enemyRoot and rootPart then
                local desiredPos = enemyRoot.Position + Vector3.new(0, Config.FarmHoverHeight, 0)

                if not lastFarmTargetPos or (desiredPos - lastFarmTargetPos).Magnitude > Config.FarmRetargetThreshold then
                    local lookCFrame = CFrame.new(desiredPos, Vector3.new(enemyRoot.Position.X, desiredPos.Y, enemyRoot.Position.Z))
                    MoveToPosition("AutoFarm", lookCFrame)
                    lastFarmTargetPos = desiredPos
                end

                -- Only attack once actually in range, not from however far the
                -- tween still has left to travel.
                if (rootPart.Position - enemyRoot.Position).Magnitude <= Config.FarmAttackRange then
                    attackTarget(target)
                end
            end
        end

        task.wait(Config.TargetSearchInterval)
    end

    if State.ActiveTween.AutoFarm then
        State.ActiveTween.AutoFarm:Cancel()
        State.ActiveTween.AutoFarm = nil
    end
    ReleaseNoclip(AUTOFARM_NOCLIP_REASON)
    lastFarmTargetPos = nil
    StopMovementFeature("AutoFarm") -- in case the loop ended itself (no enemy type selected)
end

local function EnableAutoFarm()
    StopMovementFeature("AdminPanel")
    StopMovementFeature("AutoLoot")
    StopMovementFeature("AutoPvP")
    StopMovementFeature("AutoRaid")
    task.spawn(AutoFarmLoop)
end

local function DisableAutoFarm()
    State.Loops.AutoFarm = false
end

-- ===========================================================================
-- FEATURE 6: AUTO LOOT
-- ===========================================================================
local AUTOLOOT_NOCLIP_REASON = "AutoLoot"

-- Connect this to your game's real loot/collection system. Roblox gives no
-- official client API to simulate a ProximityPrompt press or a ClickDetector
-- click (the engine requires real input for those) — only the game's own
-- RemoteEvent/ModuleScript can legitimately grant the item.
local function collectLoot(item)
    warn("[UtilityMenu] collectLoot(" .. item.Name .. ") called — no loot system connected yet. " ..
        "Wire this to your game's existing pickup remote/module.")
end

local function GetLootItems()
    local items = {}
    for _, tag in ipairs(Config.LootTags) do
        for _, inst in ipairs(CollectionService:GetTagged(tag)) do
            if inst:IsDescendantOf(Workspace) then
                table.insert(items, inst)
            end
        end
    end
    return items
end

local function GetLootTypeNames()
    return Config.LootTags
end

local function GetItemPosition(item)
    if item:IsA("BasePart") then
        return item.Position
    elseif item:IsA("Model") then
        if item.PrimaryPart then
            return item.PrimaryPart.Position
        end
        local part = item:FindFirstChildWhichIsA("BasePart")
        if part then return part.Position end
    end
    return nil
end

local function FindNearestLoot()
    local character = LocalPlayer.Character
    local rootPart = character and character:FindFirstChild("HumanoidRootPart")
    if not rootPart then return nil end

    local nearest, nearestDist = nil, math.huge
    for _, item in ipairs(GetLootItems()) do
        local matchesSelection = false
        for tagName in pairs(State.SelectedLootTypes) do
            if CollectionService:HasTag(item, tagName) then
                matchesSelection = true
                break
            end
        end
        if matchesSelection then
            local pos = GetItemPosition(item)
            if pos then
                local dist = (pos - rootPart.Position).Magnitude
                if dist < nearestDist then
                    nearest, nearestDist = item, dist
                end
            end
        end
    end
    return nearest
end

local function AutoLootLoop()
    State.Loops.AutoLoot = true
    RequestNoclip(AUTOLOOT_NOCLIP_REASON)

    while State.Loops.AutoLoot do
        WaitWhileGachaPriority("AutoLoot")
        if not State.Loops.AutoLoot then break end

        if next(State.SelectedLootTypes) == nil then
            Notify("Select at least one loot type to start Auto Loot", "error")
            break
        end

        local item = FindNearestLoot()
        if not item then
            Notify("Waiting for loot to spawn", "error")
        else
            local pos = GetItemPosition(item)
            local character = LocalPlayer.Character
            local rootPart = character and character:FindFirstChild("HumanoidRootPart")

            if pos and rootPart then
                local direction = (rootPart.Position - pos)
                local flatDir = Vector3.new(direction.X, 0, direction.Z)
                local offset = flatDir.Magnitude > 0.01 and flatDir.Unit * Config.LootStoppingDistance or Vector3.new(0, 0, Config.LootStoppingDistance)
                local desiredPos = pos + offset
                local lookCFrame = CFrame.new(desiredPos, pos)
                MoveToPosition("AutoLoot", lookCFrame)

                if (rootPart.Position - pos).Magnitude <= Config.LootStoppingDistance + 1 then
                    collectLoot(item)
                end
            end
        end

        task.wait(Config.TargetSearchInterval)
    end

    if State.ActiveTween.AutoLoot then
        State.ActiveTween.AutoLoot:Cancel()
        State.ActiveTween.AutoLoot = nil
    end
    ReleaseNoclip(AUTOLOOT_NOCLIP_REASON)
    StopMovementFeature("AutoLoot") -- in case the loop ended itself (no loot type selected)
end

local function EnableAutoLoot()
    StopMovementFeature("AdminPanel")
    StopMovementFeature("AutoFarm")
    StopMovementFeature("AutoPvP")
    StopMovementFeature("AutoRaid")
    task.spawn(AutoLootLoop)
end

local function DisableAutoLoot()
    State.Loops.AutoLoot = false
end

-- ===========================================================================
-- FEATURE 9: AUTO PVP
-- Selects another player, walks/sticks to them, and loops a configurable
-- combo. Like attackTarget/collectLoot, the actual hit/damage is NOT
-- fabricated here — performComboAttack() is a placeholder you wire into your
-- game's real combat remote/module. This only handles movement + facing +
-- calling your hook in sequence.
-- ===========================================================================
local AUTOPVP_NOCLIP_REASON = "AutoPvP"

-- Connect this to your game's real combat system. moveName comes from
-- Config.PvPCombo so you can map each step to a different attack/remote.
local function performComboAttack(target, moveName)
    warn("[UtilityMenu] performComboAttack(" .. target.Name .. ", \"" .. moveName .. "\") called — " ..
        "no PvP combat system connected yet. Wire this to your game's existing attack remote/module.")
end

local function GetOtherPlayerNames()
    local names = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer then
            table.insert(names, player.Name)
        end
    end
    table.sort(names)
    return names
end

local function FindPvPTarget(playerName)
    local player = Players:FindFirstChild(playerName)
    if not player then return nil end
    local character = player.Character
    if not character then return nil end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if not humanoid or humanoid.Health <= 0 then return nil end
    local rootPart = character:FindFirstChild("HumanoidRootPart")
    if not rootPart then return nil end
    return player, rootPart
end

local function AutoPvPLoop()
    State.Loops.AutoPvP = true
    RequestNoclip(AUTOPVP_NOCLIP_REASON)
    local comboIndex = 1

    while State.Loops.AutoPvP do
        WaitWhileGachaPriority("AutoPvP")
        if not State.Loops.AutoPvP then break end

        local targetName = State.SelectedPvPTarget
        if not targetName then
            Notify("Select a player to start Auto PvP", "error")
            break
        end

        local player, targetRoot = FindPvPTarget(targetName)
        local myCharacter = LocalPlayer.Character
        local myRoot = myCharacter and myCharacter:FindFirstChild("HumanoidRootPart")

        if not player or not targetRoot then
            Notify("Waiting for target to be available", "error")
            comboIndex = 1
        elseif myRoot then
            local direction = myRoot.Position - targetRoot.Position
            local flatDir = Vector3.new(direction.X, 0, direction.Z)
            local offset = flatDir.Magnitude > 0.01 and flatDir.Unit * Config.PvPStickDistance or Vector3.new(0, 0, Config.PvPStickDistance)
            local desiredPos = targetRoot.Position + offset
            local lookCFrame = CFrame.new(desiredPos, Vector3.new(targetRoot.Position.X, desiredPos.Y, targetRoot.Position.Z))
            MoveToPosition("AutoPvP", lookCFrame)

            if (myRoot.Position - targetRoot.Position).Magnitude <= Config.PvPStickDistance + 2 then
                local step = Config.PvPCombo[comboIndex]
                performComboAttack(player, step.Move)
                task.wait(step.Delay)
                comboIndex = (comboIndex % #Config.PvPCombo) + 1
            end
        end

        task.wait(Config.TargetSearchInterval)
    end

    if State.ActiveTween.AutoPvP then
        State.ActiveTween.AutoPvP:Cancel()
        State.ActiveTween.AutoPvP = nil
    end
    ReleaseNoclip(AUTOPVP_NOCLIP_REASON)
    StopMovementFeature("AutoPvP") -- in case the loop ended itself (no target player selected)
end

local function EnableAutoPvP()
    StopMovementFeature("AdminPanel")
    StopMovementFeature("AutoFarm")
    StopMovementFeature("AutoLoot")
    StopMovementFeature("AutoRaid")
    task.spawn(AutoPvPLoop)
end

local function DisableAutoPvP()
    State.Loops.AutoPvP = false
end

-- ===========================================================================
-- SERVER HOP
-- Official API only: TeleportService:Teleport with no specific instance just
-- queues normal matchmaking into the same place, which in practice lands on a
-- different running server. No external server-list scraping, nothing aimed
-- at dodging staff — just "give me a different server".
-- ===========================================================================
local TeleportService = game:GetService("TeleportService")

local function ServerHop()
    Notify("Hopping to a new server...", "success")
    local ok, err = pcall(function()
        TeleportService:Teleport(game.PlaceId, LocalPlayer)
    end)
    if not ok then
        warn("[UtilityMenu] Server hop failed: " .. tostring(err))
        Notify("Server hop failed, see output", "error")
    end
end

-- ===========================================================================
-- FEATURE 10: AUTO RAID
-- Same movement/attack pattern as Auto Farm, pointed at boss-tier targets.
-- Reuses the same attackTarget(target) hook as Auto Farm — one combat hook
-- for all PvE targets keeps it simple to wire into your real combat system.
-- ===========================================================================
local AUTORAID_NOCLIP_REASON = "AutoRaid"

local function GetRaidBossModels()
    local tagged = CollectionService:GetTagged("RaidBoss")
    if #tagged > 0 then return tagged end

    local folder = Workspace:FindFirstChild(Config.RaidBossFallbackFolder)
    local result = {}
    if folder then
        for _, child in ipairs(folder:GetChildren()) do
            if child:IsA("Model") then
                table.insert(result, child)
            end
        end
    end
    return result
end

local function GetRaidBossNames()
    local seen, names = {}, {}
    for _, model in ipairs(GetRaidBossModels()) do
        if not seen[model.Name] then
            seen[model.Name] = true
            table.insert(names, model.Name)
        end
    end
    table.sort(names)
    return names
end

local lastRaidTargetPos = nil

local function AutoRaidLoop()
    State.Loops.AutoRaid = true
    RequestNoclip(AUTORAID_NOCLIP_REASON)
    State.RaidMissStreak = 0

    while State.Loops.AutoRaid do
        WaitWhileGachaPriority("AutoRaid")
        if not State.Loops.AutoRaid then break end

        local typeName = State.SelectedRaidBoss
        if not typeName then
            Notify("Select a raid boss to start Auto Raid", "error")
            break
        end

        local target = FindNearestOfType(GetRaidBossModels, typeName)
        if not target then
            Notify("Waiting for raid boss to spawn", "error")
            lastRaidTargetPos = nil
            State.RaidMissStreak += 1
            if State.RaidMissStreak >= Config.RaidMissesBeforeServerHop then
                State.RaidMissStreak = 0
                ServerHop()
            end
        else
            State.RaidMissStreak = 0
            local bossRoot = target:FindFirstChild("HumanoidRootPart") or target.PrimaryPart
            local character = LocalPlayer.Character
            local rootPart = character and character:FindFirstChild("HumanoidRootPart")

            if bossRoot and rootPart then
                local desiredPos = bossRoot.Position + Vector3.new(0, Config.RaidHoverHeight, 0)

                if not lastRaidTargetPos or (desiredPos - lastRaidTargetPos).Magnitude > Config.FarmRetargetThreshold then
                    local lookCFrame = CFrame.new(desiredPos, Vector3.new(bossRoot.Position.X, desiredPos.Y, bossRoot.Position.Z))
                    MoveToPosition("AutoRaid", lookCFrame)
                    lastRaidTargetPos = desiredPos
                end

                if (rootPart.Position - bossRoot.Position).Magnitude <= Config.RaidAttackRange then
                    attackTarget(target)
                end
            end
        end

        task.wait(Config.TargetSearchInterval)
    end

    if State.ActiveTween.AutoRaid then
        State.ActiveTween.AutoRaid:Cancel()
        State.ActiveTween.AutoRaid = nil
    end
    ReleaseNoclip(AUTORAID_NOCLIP_REASON)
    lastRaidTargetPos = nil
    StopMovementFeature("AutoRaid") -- in case the loop ended itself (no boss type selected)
end

local function EnableAutoRaid()
    StopMovementFeature("AdminPanel")
    StopMovementFeature("AutoFarm")
    StopMovementFeature("AutoLoot")
    StopMovementFeature("AutoPvP")
    task.spawn(AutoRaidLoop)
end

local function DisableAutoRaid()
    State.Loops.AutoRaid = false
end

-- ===========================================================================
-- FEATURE 11: AUTO GACHA
-- "ưu tiên gacha xong mới làm tiếp": while this runs, Farm/Loot/Raid/PvP pause
-- in place via State.GachaPriorityActive rather than stopping — they resume
-- automatically the moment Gacha is switched off.
-- ===========================================================================

-- Connect this to your game's real gacha/summon system. There is no official
-- client API to simulate pressing another script's GUI button, so this can't
-- drive your existing gacha UI by itself — wire it to the actual summon
-- remote/module instead.
local function performGacha()
    warn("[UtilityMenu] performGacha() called — no gacha system connected yet. " ..
        "Wire this to your game's real summon remote/module.")
end

local function AutoGachaLoop()
    State.Loops.AutoGacha = true
    State.GachaPriorityActive = true

    while State.Loops.AutoGacha do
        performGacha()
        task.wait(Config.GachaCheckInterval)
    end

    State.GachaPriorityActive = false
    StopMovementFeature("AutoGacha")
end

local function EnableAutoGacha()
    task.spawn(AutoGachaLoop)
end

local function DisableAutoGacha()
    State.Loops.AutoGacha = false
end

-- ===========================================================================
-- FEATURE 12: FRUIT / RACE AWAKENING
-- One-shot action, not a loop: this client script has no legitimate way to
-- read which materials/quest-steps your server considers "ready to awaken"
-- without you telling me where that data lives, so this just calls your hook
-- with whatever name you type in. Wire it to your real awaken remote/module.
-- ===========================================================================
local function performFruitAwaken(fruitName)
    warn("[UtilityMenu] performFruitAwaken(\"" .. tostring(fruitName) .. "\") called — " ..
        "wire this to your game's real fruit-awaken remote/module.")
end

local function performRaceAwaken(raceName)
    warn("[UtilityMenu] performRaceAwaken(\"" .. tostring(raceName) .. "\") called — " ..
        "wire this to your game's real race-awaken remote/module.")
end

-- ===========================================================================
-- FEATURE 13: ADMIN PANEL NPC WORKFLOW
-- Talk to the Admin Panel NPC: buy Raid Chip (Beli/Fragment), accept quests,
-- run Auto Raid for the quest, then come back for materials/upgrade/equip.
-- Every game-specific step below is a hook — none of them fabricate a remote.
-- ===========================================================================
local ADMINPANEL_NOCLIP_REASON = "AdminPanel"

-- Connect to your game's real NPC-purchase remote/module.
local function purchaseRaidChip(currency, maxBeliCost)
    warn("[UtilityMenu] purchaseRaidChip(\"" .. tostring(currency) .. "\", maxBeliCost=" .. tostring(maxBeliCost) .. ") called — " ..
        "wire this to your game's real Admin Panel purchase remote/module.")
end

-- Connect to your game's real quest-accept remote/module.
local function acceptAllQuests()
    warn("[UtilityMenu] acceptAllQuests() called — wire this to your game's real quest-accept remote/module.")
end

-- Connect to your game's real quest-reward remote/module.
local function claimQuestRewards()
    warn("[UtilityMenu] claimQuestRewards() called — wire this to your game's real quest-reward remote/module.")
end

local function upgradeEquipment()
    warn("[UtilityMenu] upgradeEquipment() called — wire this to your game's real upgrade remote/module.")
end

local function equipGear()
    warn("[UtilityMenu] equipGear() called — wire this to your game's real equip remote/module.")
end

-- This script has no legitimate way to read your server's quest-progress
-- state. Wire this to return true once the quest is actually done (e.g. by
-- reading a leaderstat/attribute your game exposes); until you do, Admin
-- Panel falls back to Config.AdminPanelQuestTimeout as a blind timer, NOT a
-- real completion check.
local function isAdminPanelQuestComplete()
    return false
end

local function GetAdminPanelNPC()
    local tagged = CollectionService:GetTagged("AdminPanelNPC")
    if #tagged > 0 then return tagged[1] end
    return Workspace:FindFirstChild(Config.AdminPanelNPCName, true)
end

-- Starts Auto Raid's loop directly (bypassing EnableAutoRaid's mutual-
-- exclusion calls, since Admin Panel is deliberately driving it) and keeps
-- the Raid toggle/status label honest while it does.
local function StartAutoRaidForAdminPanel()
    if State.Enabled.AutoRaid then return end
    State.Enabled.AutoRaid = true
    local ui = MovementUI.AutoRaid
    if ui then
        ui.statusLabel.Text = "Status: running"
        ui.toggle.Set(true)
    end
    task.spawn(AutoRaidLoop)
end

-- Walks to npcRoot (approaching from the character's current side, facing
-- the NPC on arrival — same pattern as Auto Loot/PvP) and blocks until in
-- interact range or the loop is told to stop. Returns false if it had to
-- give up (character/NPC gone).
local function WalkToAdminPanelNPC(npcRoot)
    local character = LocalPlayer.Character
    local rootPart = character and character:FindFirstChild("HumanoidRootPart")
    if not rootPart or not npcRoot.Parent then return false end

    -- NPCs are stationary, so tween to it once instead of recomputing/
    -- restarting the tween every poll tick (that caused visible stutter).
    local direction = rootPart.Position - npcRoot.Position
    local flatDir = Vector3.new(direction.X, 0, direction.Z)
    local offset = flatDir.Magnitude > 0.01 and flatDir.Unit * Config.AdminPanelInteractRange or Vector3.new(0, 0, Config.AdminPanelInteractRange)
    local desiredPos = npcRoot.Position + offset
    MoveToPosition("AdminPanel", CFrame.new(desiredPos, npcRoot.Position))

    while State.Loops.AdminPanel do
        local char = LocalPlayer.Character
        local root = char and char:FindFirstChild("HumanoidRootPart")
        if not root or not npcRoot.Parent then return false end
        if (root.Position - npcRoot.Position).Magnitude <= Config.AdminPanelInteractRange + 2 then
            return true
        end
        task.wait(0.2)
    end
    return false
end

local function AdminPanelLoop()
    State.Loops.AdminPanel = true
    RequestNoclip(ADMINPANEL_NOCLIP_REASON)

    while State.Loops.AdminPanel do
        WaitWhileGachaPriority("AdminPanel")
        if not State.Loops.AdminPanel then break end

        local npc = GetAdminPanelNPC()
        local npcRoot = npc and (npc:FindFirstChild("HumanoidRootPart") or npc.PrimaryPart or npc:FindFirstChildWhichIsA("BasePart"))

        if not npcRoot then
            Notify("Admin Panel NPC not found (check Config.AdminPanelNPCName)", "error")
            task.wait(Config.TargetSearchInterval)
        else
            if WalkToAdminPanelNPC(npcRoot) then
                purchaseRaidChip(Config.AdminPanelCurrency, Config.AdminPanelMaxBeliCost)
                acceptAllQuests()
            end
            if not State.Loops.AdminPanel then break end

            -- Run Auto Raid for the quest, bounded by a hook (if you wire
            -- it) or Config.AdminPanelQuestTimeout as a fallback timer.
            if State.SelectedRaidBoss then
                StartAutoRaidForAdminPanel()
                local waited = 0
                while State.Loops.AdminPanel and not isAdminPanelQuestComplete() and waited < Config.AdminPanelQuestTimeout do
                    task.wait(1)
                    if not State.GachaPriorityActive then
                        waited += 1
                    end
                end
                State.Loops.AutoRaid = false -- signal AutoRaidLoop to stop; it cleans up and syncs its own UI
            else
                Notify("Pick a Raid Boss too, so Admin Panel can run Auto Raid for the quest", "error")
            end
            if not State.Loops.AdminPanel then break end

            -- Return to the NPC for materials/upgrade/equip
            if WalkToAdminPanelNPC(npcRoot) then
                claimQuestRewards()
                upgradeEquipment()
                equipGear()
            end
        end

        task.wait(Config.TargetSearchInterval)
    end

    if State.ActiveTween.AdminPanel then
        State.ActiveTween.AdminPanel:Cancel()
        State.ActiveTween.AdminPanel = nil
    end
    State.Loops.AutoRaid = false -- make sure Admin Panel never leaves Raid running behind it
    ReleaseNoclip(ADMINPANEL_NOCLIP_REASON)
    StopMovementFeature("AdminPanel")
end

local function EnableAdminPanel()
    StopMovementFeature("AutoFarm")
    StopMovementFeature("AutoLoot")
    StopMovementFeature("AutoPvP")
    StopMovementFeature("AutoRaid")
    task.spawn(AdminPanelLoop)
end

local function DisableAdminPanel()
    State.Loops.AdminPanel = false
    State.Loops.AutoRaid = false
end

-- ===========================================================================
-- FEATURE 8: PLAYER ESP
-- ===========================================================================
local function CreateESPForPlayer(player)
    if player == LocalPlayer or State.ESPObjects[player] then return end

    local entry = { highlight = nil, billboard = nil, conns = {} }
    State.ESPObjects[player] = entry

    local function Attach(character)
        if not character then return end

        local highlight = Instance.new("Highlight")
        highlight.FillTransparency = 1
        highlight.OutlineColor = Config.ESP.OutlineColor
        highlight.OutlineTransparency = 0
        highlight.Parent = character
        entry.highlight = highlight

        local head = character:WaitForChild("Head", 5)
        if not head then return end

        local billboard = Instance.new("BillboardGui")
        billboard.Size = UDim2.new(0, 140, 0, 50)
        billboard.StudsOffset = Vector3.new(0, 1, 0)
        billboard.AlwaysOnTop = true
        billboard.Parent = head

        local nameLabel = Instance.new("TextLabel")
        nameLabel.BackgroundTransparency = 1
        nameLabel.Size = UDim2.new(1, 0, 0, 16)
        nameLabel.Font = Enum.Font.GothamBold
        nameLabel.TextSize = 12
        nameLabel.TextColor3 = Config.ESP.TextColor
        nameLabel.Text = player.Name
        nameLabel.Visible = Config.ESP.ShowNames
        nameLabel.Parent = billboard

        local infoLabel = Instance.new("TextLabel")
        infoLabel.BackgroundTransparency = 1
        infoLabel.Size = UDim2.new(1, 0, 0, 14)
        infoLabel.Position = UDim2.new(0, 0, 0, 16)
        infoLabel.Font = Enum.Font.Gotham
        infoLabel.TextSize = 11
        infoLabel.TextColor3 = Config.ESP.TextColor
        infoLabel.Parent = billboard

        local barBg = Instance.new("Frame")
        barBg.Size = UDim2.new(1, 0, 0, 6)
        barBg.Position = UDim2.new(0, 0, 0, 32)
        barBg.BackgroundColor3 = Config.ESP.HealthBarBackground
        barBg.BorderSizePixel = 0
        barBg.Visible = Config.ESP.ShowHealth
        barBg.Parent = billboard

        local barFill = Instance.new("Frame")
        barFill.Size = UDim2.new(1, 0, 1, 0)
        barFill.BackgroundColor3 = Config.ESP.HealthBarFill
        barFill.BorderSizePixel = 0
        barFill.Parent = barBg

        entry.billboard = billboard
        entry.nameLabel = nameLabel
        entry.infoLabel = infoLabel
        entry.barFill = barFill
    end

    if player.Character then Attach(player.Character) end
    entry.conns.characterAdded = player.CharacterAdded:Connect(Attach)
end

local function RemoveESPForPlayer(player)
    local entry = State.ESPObjects[player]
    if not entry then return end
    for _, conn in pairs(entry.conns) do conn:Disconnect() end
    if entry.highlight then entry.highlight:Destroy() end
    if entry.billboard then entry.billboard:Destroy() end
    State.ESPObjects[player] = nil
end

local function ShouldShowESP(player)
    if player == LocalPlayer then return false end
    if Config.ESP.OnlyOpposingTeam and LocalPlayer.Team and player.Team then
        return player.Team ~= LocalPlayer.Team
    end
    return true
end

-- Re-applies ShouldShowESP() to every current player. Needed because toggling
-- "Opposing Team Only" while ESP is already running doesn't retroactively
-- touch players whose ESP was created under the old filter.
local function RefreshESPFilter()
    if not State.Enabled.ESP then return end
    for _, player in ipairs(Players:GetPlayers()) do
        local shouldShow = ShouldShowESP(player)
        local hasESP = State.ESPObjects[player] ~= nil
        if shouldShow and not hasESP then
            CreateESPForPlayer(player)
        elseif not shouldShow and hasESP then
            RemoveESPForPlayer(player)
        end
    end
end

local function RefreshESPUpdate()
    for player, entry in pairs(State.ESPObjects) do
        if entry.infoLabel and player.Character then
            local humanoid = player.Character:FindFirstChildOfClass("Humanoid")
            local rootPart = player.Character:FindFirstChild("HumanoidRootPart")
            local myRoot = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")

            local parts = {}
            if Config.ESP.ShowDistance and rootPart and myRoot then
                local dist = math.floor((rootPart.Position - myRoot.Position).Magnitude)
                table.insert(parts, dist .. " studs")
            end
            if Config.ESP.ShowHealth and humanoid then
                table.insert(parts, math.floor(humanoid.Health) .. "/" .. math.floor(humanoid.MaxHealth) .. " HP")
                entry.barFill.Size = UDim2.new(math.clamp(humanoid.Health / humanoid.MaxHealth, 0, 1), 0, 1, 0)
            end
            entry.infoLabel.Text = table.concat(parts, " | ")
        end
    end
end

local function EnableESP()
    for _, player in ipairs(Players:GetPlayers()) do
        if ShouldShowESP(player) then
            CreateESPForPlayer(player)
        end
    end

    State.FxConnections.ESPAdded = Players.PlayerAdded:Connect(function(player)
        if ShouldShowESP(player) then CreateESPForPlayer(player) end
    end)
    State.FxConnections.ESPRemoving = Players.PlayerRemoving:Connect(RemoveESPForPlayer)

    State.Loops.ESP = true
    task.spawn(function()
        while State.Loops.ESP do
            RefreshESPUpdate()
            task.wait(Config.ESP.UpdateInterval)
        end
    end)

    Notify("Player ESP enabled", "success")
end

local function DisableESP()
    State.Loops.ESP = false

    if State.FxConnections.ESPAdded then
        State.FxConnections.ESPAdded:Disconnect()
        State.FxConnections.ESPAdded = nil
    end
    if State.FxConnections.ESPRemoving then
        State.FxConnections.ESPRemoving:Disconnect()
        State.FxConnections.ESPRemoving = nil
    end

    for player in pairs(State.ESPObjects) do
        RemoveESPForPlayer(player)
    end

    Notify("Player ESP disabled", "success")
end

-- ===========================================================================
-- CHARACTER (RE)SPAWN HANDLING
-- ===========================================================================
local function OnCharacterAdded(character)
    Character = character
    Humanoid = character:WaitForChild("Humanoid")

    State.OriginalCollide = {} -- fresh character, fresh baseline

    if State.Enabled.SpeedWalk then
        ApplyWalkSpeed()
    end
    if State.Enabled.HighJump then
        ApplyJump()
    end
    if next(State.NoclipRequesters) ~= nil then
        ApplyNoclipToCharacter(true)
    end

    WatchHumanoidOverrides(Humanoid)
end

LocalPlayer.CharacterAdded:Connect(OnCharacterAdded)
if Character then
    OnCharacterAdded(Character)
end

-- ===========================================================================
-- WIRE UP UI TO FEATURES
-- ===========================================================================
local order = 0
local function nextOrder() order += 1; return order end

-- Fix Lag
local fixLagSection = NewSection(VisualsTab, nextOrder())
NewToggle(fixLagSection, "Fix Lag", false, 1, function(value)
    State.Enabled.FixLag = value
    if value then EnableFixLag() else DisableFixLag() end
end)

-- Full Bright
local fullBrightSection = NewSection(VisualsTab, nextOrder())
NewToggle(fullBrightSection, "Full Bright", false, 1, function(value)
    State.Enabled.FullBright = value
    if value then EnableFullBright() else DisableFullBright() end
end)

-- Speed Walk
local speedSection = NewSection(MovementTab, nextOrder())
local speedToggle = NewToggle(speedSection, "Speed Walk", false, 1, function(value)
    State.Enabled.SpeedWalk = value
    if value then
        ApplyWalkSpeed()
    else
        State.WalkSpeedValue = Config.WalkSpeedDefault
        ApplyWalkSpeed()
    end
end)
NewSliderWithInput(speedSection, "Walk Speed", Config.WalkSpeedMin, Config.WalkSpeedMax, Config.WalkSpeedDefault, 2, function(v)
    State.WalkSpeedValue = v
    if State.Enabled.SpeedWalk then ApplyWalkSpeed() end
end)

-- High Jump
local jumpSection = NewSection(MovementTab, nextOrder())
local jumpMax = (Humanoid and Humanoid.UseJumpPower) and Config.JumpPowerMax or Config.JumpHeightMax
local jumpMin = (Humanoid and Humanoid.UseJumpPower) and Config.JumpPowerMin or Config.JumpHeightMin
local jumpDefault = (Humanoid and Humanoid.UseJumpPower) and Config.JumpPowerDefault or Config.JumpHeightDefault
State.JumpValue = jumpDefault

NewToggle(jumpSection, "High Jump", false, 1, function(value)
    State.Enabled.HighJump = value
    if value then
        ApplyJump()
    else
        local humanoid = GetHumanoid()
        if humanoid then
            if humanoid.UseJumpPower then
                humanoid.JumpPower = Config.JumpPowerDefault
            else
                humanoid.JumpHeight = Config.JumpHeightDefault
            end
        end
    end
end)
NewSliderWithInput(jumpSection, "Jump Value", jumpMin, jumpMax, jumpDefault, 2, function(v)
    State.JumpValue = v
    if State.Enabled.HighJump then ApplyJump() end
end)

-- Noclip
local noclipSection = NewSection(MovementTab, nextOrder())
NewToggle(noclipSection, "Noclip", false, 1, function(value)
    State.Enabled.Noclip = value
    if value then EnableManualNoclip() else DisableManualNoclip() end
end)

-- Auto Farm
local farmSection = NewSection(CombatTab, nextOrder())
local farmStatusLabel = NewLabel(farmSection, "Status: idle", 1, true)
NewDropdown(farmSection, "Enemy Type", 2, false, GetEnemyTypeNames, function(selected)
    local name = next(selected)
    State.SelectedEnemyType = name
end)
local farmToggle = NewToggle(farmSection, "Auto Farm", false, 3, function(value)
    State.Enabled.AutoFarm = value
    if value then
        farmStatusLabel.Text = "Status: running"
        EnableAutoFarm()
    else
        farmStatusLabel.Text = "Status: idle"
        DisableAutoFarm()
    end
end)
MovementUI.AutoFarm = { toggle = farmToggle, statusLabel = farmStatusLabel }

-- Auto Loot
local lootSection = NewSection(CombatTab, nextOrder())
local lootStatusLabel = NewLabel(lootSection, "Status: idle", 1, true)
NewDropdown(lootSection, "Loot Types", 2, true, GetLootTypeNames, function(selected)
    State.SelectedLootTypes = selected
end)
local lootToggle = NewToggle(lootSection, "Auto Loot", false, 3, function(value)
    State.Enabled.AutoLoot = value
    if value then
        lootStatusLabel.Text = "Status: running"
        EnableAutoLoot()
    else
        lootStatusLabel.Text = "Status: idle"
        DisableAutoLoot()
    end
end)
MovementUI.AutoLoot = { toggle = lootToggle, statusLabel = lootStatusLabel }

-- Auto PvP
local pvpSection = NewSection(CombatTab, nextOrder())
local pvpStatusLabel = NewLabel(pvpSection, "Status: idle", 1, true)
NewDropdown(pvpSection, "Target Player", 2, false, GetOtherPlayerNames, function(selected)
    local name = next(selected)
    State.SelectedPvPTarget = name
end)
local pvpToggle = NewToggle(pvpSection, "Auto PvP", false, 3, function(value)
    State.Enabled.AutoPvP = value
    if value then
        pvpStatusLabel.Text = "Status: running"
        EnableAutoPvP()
    else
        pvpStatusLabel.Text = "Status: idle"
        DisableAutoPvP()
    end
end)
MovementUI.AutoPvP = { toggle = pvpToggle, statusLabel = pvpStatusLabel }

-- Auto Raid
local raidSection = NewSection(CombatTab, nextOrder())
local raidStatusLabel = NewLabel(raidSection, "Status: idle", 1, true)
NewDropdown(raidSection, "Raid Boss", 2, false, GetRaidBossNames, function(selected)
    local name = next(selected)
    State.SelectedRaidBoss = name
end)
local raidToggle = NewToggle(raidSection, "Auto Raid", false, 3, function(value)
    State.Enabled.AutoRaid = value
    if value then
        raidStatusLabel.Text = "Status: running"
        EnableAutoRaid()
    else
        raidStatusLabel.Text = "Status: idle"
        DisableAutoRaid()
    end
end)
MovementUI.AutoRaid = { toggle = raidToggle, statusLabel = raidStatusLabel }

-- Auto Gacha
local gachaSection = NewSection(ProgressTab, nextOrder())
local gachaStatusLabel = NewLabel(gachaSection, "Status: idle", 1, true)
local gachaToggle = NewToggle(gachaSection, "Auto Gacha", false, 2, function(value)
    State.Enabled.AutoGacha = value
    if value then
        gachaStatusLabel.Text = "Status: running (other tasks paused)"
        EnableAutoGacha()
    else
        gachaStatusLabel.Text = "Status: idle"
        DisableAutoGacha()
    end
end)
MovementUI.AutoGacha = { toggle = gachaToggle, statusLabel = gachaStatusLabel }

-- Fruit / Race Awakening (one-shot, not a loop)
local function NewTextBoxWithButton(parent, order, placeholder, buttonText, onSubmit)
    local row = Instance.new("Frame")
    row.BackgroundTransparency = 1
    row.Size = UDim2.new(1, 0, 0, 24)
    row.LayoutOrder = order
    row.Parent = parent

    local box = Instance.new("TextBox")
    box.Size = UDim2.new(1, -66, 1, 0)
    box.BackgroundColor3 = Config.Theme.AccentOff
    box.PlaceholderText = placeholder
    box.Text = ""
    box.TextColor3 = Config.Theme.Text
    box.Font = Enum.Font.Gotham
    box.TextSize = 12
    box.Parent = row
    Instance.new("UICorner", box).CornerRadius = UDim.new(0, 6)

    local button = Instance.new("TextButton")
    button.Size = UDim2.new(0, 60, 1, 0)
    button.Position = UDim2.new(1, -60, 0, 0)
    button.BackgroundColor3 = Config.Theme.Accent
    button.Text = buttonText
    button.TextColor3 = Color3.new(1, 1, 1)
    button.Font = Enum.Font.GothamBold
    button.TextSize = 11
    button.Parent = row
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 6)

    button.MouseButton1Click:Connect(function()
        if box.Text == "" then
            Notify("Type a name first", "error")
            return
        end
        onSubmit(box.Text)
    end)
end

local awakenSection = NewSection(ProgressTab, nextOrder())
NewLabel(awakenSection, "Awakening", 1)
NewTextBoxWithButton(awakenSection, 2, "Fruit name", "Awaken", function(name)
    performFruitAwaken(name)
    Notify("Awaken requested for " .. name, "success")
end)
NewTextBoxWithButton(awakenSection, 3, "Race name", "Awaken", function(name)
    performRaceAwaken(name)
    Notify("Awaken requested for " .. name, "success")
end)

-- Admin Panel (NPC: buy raid chip, accept quests, run Raid, return for rewards)
local adminSection = NewSection(ProgressTab, nextOrder())
local adminStatusLabel = NewLabel(adminSection, "Status: idle", 1, true)
NewDropdown(adminSection, "Chip Currency", 2, false, function() return { "Beli", "Fragment" } end, function(selected)
    Config.AdminPanelCurrency = next(selected) or Config.AdminPanelCurrency
end)
local adminToggle = NewToggle(adminSection, "Admin Panel", false, 3, function(value)
    State.Enabled.AdminPanel = value
    if value then
        adminStatusLabel.Text = "Status: running"
        EnableAdminPanel()
    else
        adminStatusLabel.Text = "Status: idle"
        DisableAdminPanel()
    end
end)
MovementUI.AdminPanel = { toggle = adminToggle, statusLabel = adminStatusLabel }

-- Server Hop (manual button; Auto Raid also triggers this automatically
-- after Config.RaidMissesBeforeServerHop consecutive empty scans)
local hopSection = NewSection(ProgressTab, nextOrder())
local hopButton = Instance.new("TextButton")
hopButton.Size = UDim2.new(1, 0, 0, 26)
hopButton.BackgroundColor3 = Config.Theme.Accent
hopButton.Text = "Server Hop"
hopButton.TextColor3 = Color3.new(1, 1, 1)
hopButton.Font = Enum.Font.GothamBold
hopButton.TextSize = 13
hopButton.Parent = hopSection
Instance.new("UICorner", hopButton).CornerRadius = UDim.new(0, 6)
hopButton.MouseButton1Click:Connect(ServerHop)

-- Player ESP
local espSection = NewSection(VisualsTab, nextOrder())
NewToggle(espSection, "Player ESP", false, 1, function(value)
    State.Enabled.ESP = value
    if value then EnableESP() else DisableESP() end
end)
NewToggle(espSection, "Opposing Team Only", Config.ESP.OnlyOpposingTeam, 2, function(value)
    Config.ESP.OnlyOpposingTeam = value
    RefreshESPFilter()
end)

