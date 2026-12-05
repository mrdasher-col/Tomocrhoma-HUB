
--[[
            BETA:

    Features:
    - Role cache
    - Role filters
    - Dynamic colors
    - Highlight + Billboard
    - Tracers
    - Persistent event connections
    - Round state
    - Destroy
    
]]

local ESP = {}

-- SERVICES
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer

-- CONFIG
local CONFIG = {
    UpdateInterval = 0.15,
    MaxDistance = 10000,

    HighlightTransparency = 0.5,
    OutlineTransparency = 0.2,

    BillboardOffset = Vector3.new(0, 2.5, 0),
    TracerThickness = 1.5,

    Enabled = true,
    TracersEnabled = false,
}

-- ROLES
local ROLES = {
    Innocent = {
        Enabled = true,
        Color = Color3.fromRGB(50, 205, 50),
    },

    Murderer = {
        Enabled = true,
        Color = Color3.fromRGB(220, 40, 40),
    },

    Sheriff = {
        Enabled = true,
        Color = Color3.fromRGB(40, 120, 255),
    },

    Hero = {
        Enabled = true,
        Color = Color3.fromRGB(255, 220, 0),
    },

    Gun = {
        Enabled = true,
        Color = Color3.fromRGB(255, 220, 0),
    },
}

-- STATE
local initialized = false
local running = false
local roundActive = true

local roleCache = {}
local playerObjects = {}
local connections = {}

local accumulator = 0

-- HELPERS
local function disconnectAll(list)
    for _, connection in ipairs(list) do
        if connection then
            connection:Disconnect()
        end
    end

    table.clear(list)
end

local function getCharacter(player)
    return player and player.Character
end

local function getRoot(player)
    local character = getCharacter(player)
    return character and character:FindFirstChild("HumanoidRootPart")
end

local function getRole(player)
    return roleCache[player.UserId] or "Innocent"
end

local function getColor(role)
    local config = ROLES[role]
    return config and config.Color or Color3.new(1, 1, 1)
end

local function getDistance(player)
    local localRoot = getRoot(LocalPlayer)
    local targetRoot = getRoot(player)

    if not localRoot or not targetRoot then
        return math.huge
    end

    return (localRoot.Position - targetRoot.Position).Magnitude
end

-- CACHE
function ESP:SetPlayerRole(player, role)
    if typeof(player) ~= "Instance"
        or not player:IsA("Player") then
        return false
    end

    if not ROLES[role] then
        return false
    end

    roleCache[player.UserId] = role

    return true
end

function ESP:GetPlayerRole(player)
    if typeof(player) == "string" then
        player = Players:FindFirstChild(player)
    end

    if not player then
        return nil
    end

    return getRole(player)
end

function ESP:ClearRole(player)
    if typeof(player) == "Instance" and player:IsA("Player") then
        roleCache[player.UserId] = nil
    end
end

function ESP:ClearCache()
    table.clear(roleCache)
end

-- ROLE FILTERS
function ESP:SetRoleEnabled(role, state)
    if not ROLES[role] then
        return false
    end

    ROLES[role].Enabled = state == true

    return true
end

function ESP:IsRoleEnabled(role)
    return ROLES[role] and ROLES[role].Enabled or false
end

-- COLORS
function ESP:SetRoleColor(role, color)
    if not ROLES[role] then
        return false
    end

    if typeof(color) ~= "Color3" then
        return false
    end

    ROLES[role].Color = color

    return true
end

function ESP:GetRoleColor(role)
    return ROLES[role] and ROLES[role].Color
end

-- GLOBAL TOGGLES
function ESP:SetEnabled(state)
    CONFIG.Enabled = state == true
end

function ESP:IsEnabled()
    return CONFIG.Enabled
end

function ESP:SetTracersEnabled(state)
    CONFIG.TracersEnabled = state == true
end

function ESP:SetMaxDistance(distance)
    if type(distance) == "number" and distance >= 0 then
        CONFIG.MaxDistance = distance
    end
end

-- ROUND
function ESP:SetRoundActive(state)
    roundActive = state == true

    if not roundActive then
        self:ClearCache()
    end
end

function ESP:IsRoundActive()
    return roundActive
end

-- VISUAL OBJECTS
local function createHighlight(character)
    local highlight = Instance.new("Highlight")
    highlight.Name = "_AdvancedRoleESP"
    highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    highlight.FillTransparency = CONFIG.HighlightTransparency
    highlight.OutlineTransparency = CONFIG.OutlineTransparency
    highlight.Parent = character

    return highlight
end

local function createBillboard(character)
    local head = character:FindFirstChild("Head")
        or character:FindFirstChild("HumanoidRootPart")

    if not head then
        return nil
    end

    local billboard = Instance.new("BillboardGui")
    billboard.Name = "_AdvancedRoleBillboard"
    billboard.Adornee = head
    billboard.Size = UDim2.fromOffset(180, 30)
    billboard.StudsOffset = CONFIG.BillboardOffset
    billboard.AlwaysOnTop = true
    billboard.Parent = head

    local label = Instance.new("TextLabel")
    label.Name = "RoleLabel"
    label.Size = UDim2.fromScale(1, 1)
    label.BackgroundTransparency = 1
    label.Font = Enum.Font.GothamBold
    label.TextSize = 13
    label.TextStrokeTransparency = 0.4
    label.Parent = billboard

    return billboard
end

local function removeVisuals(player)
    local objects = playerObjects[player]

    if not objects then
        return
    end

    if objects.Highlight then
        objects.Highlight:Destroy()
    end

    if objects.Billboard then
        objects.Billboard:Destroy()
    end

    playerObjects[player] = nil
end

local function updatePlayer(player)
    if player == LocalPlayer then
        return
    end

    local character = getCharacter(player)

    if not character then
        removeVisuals(player)
        return
    end

    local role = getRole(player)
    local roleConfig = ROLES[role]

    if not CONFIG.Enabled
        or not roundActive
        or not roleConfig
        or not roleConfig.Enabled
        or getDistance(player) > CONFIG.MaxDistance then

        removeVisuals(player)
        return
    end

    local color = roleConfig.Color
    local objects = playerObjects[player]

    if not objects or objects.Character ~= character then
        removeVisuals(player)

        objects = {
            Character = character,
            Highlight = createHighlight(character),
            Billboard = createBillboard(character),
        }

        playerObjects[player] = objects
    end

    if objects.Highlight then
        objects.Highlight.FillColor = color
        objects.Highlight.OutlineColor = color
    end

    if objects.Billboard then
        local label = objects.Billboard:FindFirstChild("RoleLabel")

        if label then
            label.Text = player.DisplayName .. " [" .. role .. "]"
            label.TextColor3 = color
        end
    end
end

-- TRACERS
-- This module intentionally leaves rendering of screen-space
-- lines to an authorized UI implementation.

function ESP:GetTracerTargets()
    local targets = {}

    if not CONFIG.Enabled
        or not CONFIG.TracersEnabled
        or not roundActive then
        return targets
    end

    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer then
            local role = getRole(player)
            local config = ROLES[role]
            local root = getRoot(player)

            if root
                and config
                and config.Enabled
                and getDistance(player) <= CONFIG.MaxDistance then

                table.insert(targets, {
                    Player = player,
                    Role = role,
                    Color = config.Color,
                    Position = root.Position,
                })
            end
        end
    end

    return targets
end

-- PLAYER CONNECTIONS
local function hookPlayer(player)
    if player == LocalPlayer or connections[player] then
        return
    end

    connections[player] = {}

    table.insert(connections[player],
        player.CharacterAdded:Connect(function()
            task.defer(updatePlayer, player)
        end)
    )

    table.insert(connections[player],
        player.CharacterRemoving:Connect(function()
            removeVisuals(player)
        end)
    )
end

local function unhookPlayer(player)
    if connections[player] then
        disconnectAll(connections[player])
        connections[player] = nil
    end

    removeVisuals(player)
    roleCache[player.UserId] = nil
end

-- UPDATE LOOP
local function updateAll()
    for _, player in ipairs(Players:GetPlayers()) do
        updatePlayer(player)
    end
end

-- INITIALIZATION
function ESP:Init()
    if initialized then
        return
    end

    initialized = true
    running = true

    for _, player in ipairs(Players:GetPlayers()) do
        hookPlayer(player)
    end

    table.insert(connections, Players.PlayerAdded:Connect(hookPlayer))

    table.insert(connections,
        Players.PlayerRemoving:Connect(unhookPlayer)
    )

    table.insert(connections,
        RunService.Heartbeat:Connect(function(deltaTime)
            if not running then
                return
            end

            accumulator += deltaTime

            if accumulator >= CONFIG.UpdateInterval then
                accumulator = 0
                updateAll()
            end
        end)
    )

    print("[Advanced ESP] Initialized")
end

-- CLEANUP
function ESP:Destroy()
    if not initialized then
        return
    end

    running = false
    initialized = false

    for player in pairs(playerObjects) do
        removeVisuals(player)
    end

    for key, list in pairs(connections) do
        if type(key) == "table" then
            disconnectAll(list)
        end
    end

    disconnectAll(connections)

    self:ClearCache()

    print("[Advanced ESP] Destroyed")
end

return ESP
