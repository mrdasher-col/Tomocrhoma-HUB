--[[
    ESP MODULE | MM2 (Updated)
    Role ESP + Inventory Recovery + Round Detection + UI Adapter
]]

local ESPModule = {}
ESPModule.__index = ESPModule

--// SERVICES
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer

--// DEFAULT CONFIGURATION
local DEFAULT_CONFIG = {
    UpdateInterval = 0.5,
    TimerInterval = 0.5,

    FillTransparency = 0.50,
    OutlineTransparency = 0.5,

    HighlightTag = "_WH",
    BillboardTag = "_WBB",

    InventoryFallback = true,
    GunESP = true,
    Outline = true,
    Box = false,
    Tracer = false,
    Inspector = true,
    SmartRound = true,
}

--// DEFAULT COLORS (normalized keys: innocent, murder, sheriff, hero, dead, gun)
local DEFAULT_COLORS = {
    innocent = Color3.fromRGB(50, 205, 50),
    murder   = Color3.fromRGB(220, 40, 40),
    sheriff  = Color3.fromRGB(40, 120, 255),
    hero     = Color3.fromRGB(255, 255, 0),
    dead     = Color3.fromRGB(128, 128, 128),
    gun      = Color3.fromRGB(255, 255, 0),
}

--// STATE
local playerRoles = {}
local trackedPlayers = {}
local trackedGunDrops = {}

local playerConnections = {}
local globalConnections = {}

local sheriffPlayerName = nil
local sheriffDead = false

local lastTimerText = nil
local timerInitialized = false

local espEnabled = true
local inventoryFallbackEnabled = DEFAULT_CONFIG.InventoryFallback
local roundActive = true
local isInitialized = false
local fadeFallbackToken = 0

local sheriffDeathConnection = nil

-- Active visual settings (can be updated via instance methods or module methods)
local activeOptions = {
    Outline = DEFAULT_CONFIG.Outline,
    Box = DEFAULT_CONFIG.Box,
    Tracer = DEFAULT_CONFIG.Tracer,
    Inspector = DEFAULT_CONFIG.Inspector,
    SmartRound = DEFAULT_CONFIG.SmartRound,
    GunESP = DEFAULT_CONFIG.GunESP,
}

local activeColors = {
    innocent = DEFAULT_COLORS.innocent,
    murder   = DEFAULT_COLORS.murder,
    sheriff  = DEFAULT_COLORS.sheriff,
    hero     = DEFAULT_COLORS.hero,
    dead     = DEFAULT_COLORS.dead,
    gun      = DEFAULT_COLORS.gun,
}

local activeFillTransparency = DEFAULT_CONFIG.FillTransparency
local activeOutlineTransparency = DEFAULT_CONFIG.OutlineTransparency

-- nil means show all roles; table { [roleKey] = true } filters to selected roles
local activeRoleFilter = nil

-- Forward declarations
local updatePlayer
local checkAndTrackGunDrop

--// NORMALIZATION HELPERS
local function normalizeRoleKey(roleName)
    if not roleName then
        return "innocent"
    end

    local lower = tostring(roleName):lower()
    if lower == "murderer" or lower == "murder" then
        return "murder"
    elseif lower == "sheriff" then
        return "sheriff"
    elseif lower == "hero" then
        return "hero"
    elseif lower == "dead" then
        return "dead"
    elseif lower == "gun" then
        return "gun"
    end

    return "innocent"
end

local function formatDisplayRole(roleName)
    local key = normalizeRoleKey(roleName)
    if key == "murder" then
        return "Murderer"
    elseif key == "sheriff" then
        return "Sheriff"
    elseif key == "hero" then
        return "Hero"
    elseif key == "dead" then
        return "Dead"
    end
    return "Innocent"
end

--// CONNECTION HELPER
local function disconnect(connection)
    if connection then
        connection:Disconnect()
    end
end

--// FIND BILLBOARD PART
local function getBillboardPart(target)
    if not target then
        return nil
    end

    if target:IsA("BasePart") then
        return target
    end

    if target:IsA("Model") then
        return target.PrimaryPart
            or target:FindFirstChild("HumanoidRootPart")
            or target:FindFirstChild("Head")
            or target:FindFirstChildWhichIsA("BasePart")
    end

    return nil
end

--// CLEAR ESP
local function clearESP(target)
    if not target then
        return
    end

    local function clear(container)
        if not container then
            return
        end

        for _, obj in ipairs(container:GetChildren()) do
            if obj.Name == DEFAULT_CONFIG.HighlightTag
                or obj.Name == DEFAULT_CONFIG.BillboardTag then
                obj:Destroy()
            end
        end
    end

    clear(target)

    if target:IsA("Model") then
        clear(target:FindFirstChild("Head"))
    end
end

--// HIGHLIGHT
local function applyHighlight(target, color)
    if not target or not target.Parent then
        return
    end

    if not activeOptions.Outline then
        local existing = target:FindFirstChild(DEFAULT_CONFIG.HighlightTag)
        if existing then
            existing:Destroy()
        end
        return
    end

    local highlight = target:FindFirstChild(DEFAULT_CONFIG.HighlightTag)

    if highlight and highlight:IsA("Highlight") then
        highlight.Adornee = target
        highlight.FillColor = color
        highlight.OutlineColor = color
        highlight.FillTransparency = activeFillTransparency
        highlight.OutlineTransparency = activeOutlineTransparency
        return highlight
    end

    if highlight then
        highlight:Destroy()
    end

    highlight = Instance.new("Highlight")
    highlight.Name = DEFAULT_CONFIG.HighlightTag
    highlight.Adornee = target

    highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    highlight.FillColor = color
    highlight.OutlineColor = color

    highlight.FillTransparency = activeFillTransparency
    highlight.OutlineTransparency = activeOutlineTransparency

    highlight.Parent = target

    return highlight
end

--// BILLBOARD
local function applyBillboard(target, text, color)
    local part = getBillboardPart(target)

    if not part then
        return
    end

    local billboard = part:FindFirstChild(DEFAULT_CONFIG.BillboardTag)

    if billboard and billboard:IsA("BillboardGui") then
        local label = billboard:FindFirstChild("NameLabel")

        if label then
            label.Text = text
            label.TextColor3 = color
        end

        return billboard
    end

    if billboard then
        billboard:Destroy()
    end

    billboard = Instance.new("BillboardGui")
    billboard.Name = DEFAULT_CONFIG.BillboardTag
    billboard.Adornee = part
    billboard.AlwaysOnTop = true
    billboard.Size = UDim2.fromOffset(180, 26)
    billboard.StudsOffset = Vector3.new(0, 2, 0)
    billboard.Parent = part

    local label = Instance.new("TextLabel")
    label.Name = "NameLabel"
    label.Size = UDim2.fromScale(1, 1)
    label.BackgroundTransparency = 1

    label.Text = text
    label.Font = Enum.Font.GothamBold
    label.TextSize = 13
    label.TextColor3 = color
    label.TextStrokeTransparency = 1

    label.Parent = billboard

    return billboard
end

--// INVENTORY HELPERS
local function getInventoryItems(player)
    local items = {}

    local character = player.Character
    local backpack = player:FindFirstChildOfClass("Backpack")

    if character then
        for _, item in ipairs(character:GetChildren()) do
            table.insert(items, item)
        end
    end

    if backpack then
        for _, item in ipairs(backpack:GetChildren()) do
            table.insert(items, item)
        end
    end

    return items
end

local function getInventoryRole(player)
    for _, item in ipairs(getInventoryItems(player)) do
        if item:IsA("Tool") then
            local name = item.Name:lower()

            -- Knife detection
            if name:match("^knife") then
                return "Murderer"
            end

            -- Gun detection
            if name:match("^gun") then
                return "Gun"
            end
        end
    end

    return nil
end

local function checkPlayerInventoryForGun(player)
    return getInventoryRole(player) == "Gun"
end

local function isPlayerDead(player)
    local character = player.Character
    if not character then
        return false
    end

    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid and humanoid.Health <= 0 then
        return true
    end

    return false
end

--// SHERIFF DEATH
local function watchSheriffDeath(player)
    disconnect(sheriffDeathConnection)
    sheriffDeathConnection = nil

    if not player then
        return
    end

    local function connectCharacter(character)
        local humanoid = character:WaitForChild("Humanoid", 10)

        if not humanoid then
            return
        end

        disconnect(sheriffDeathConnection)

        sheriffDeathConnection = humanoid.Died:Connect(function()
            if sheriffPlayerName ~= player.Name then
                return
            end

            sheriffDead = true

            print("[ESP] Sheriff died.")

            for _, target in ipairs(Players:GetPlayers()) do
                task.spawn(function()
                    updatePlayer(target)
                end)
            end
        end)
    end

    if player.Character then
        task.spawn(connectCharacter, player.Character)
    end

    local connections = playerConnections[player]

    if connections then
        disconnect(connections.sheriffCharacter)
    end

    connections = connections or {}
    playerConnections[player] = connections

    connections.sheriffCharacter = player.CharacterAdded:Connect(function(character)
        if sheriffPlayerName == player.Name and not sheriffDead then
            task.spawn(connectCharacter, character)
        end
    end)
end

--// EFFECTIVE ROLE RESOLUTION
local function resolveEffectiveRoleKey(player)
    if activeOptions.SmartRound and not roundActive then
        return "dead"
    end

    if isPlayerDead(player) then
        return "dead"
    end

    local role = playerRoles[player.Name] or "Innocent"
    local key = normalizeRoleKey(role)

    if key == "hero" and not sheriffDead then
        return "innocent"
    end

    if checkPlayerInventoryForGun(player) and sheriffDead then
        return "hero"
    end

    return key
end

local function isRoleAllowedByFilter(roleKey)
    if not activeRoleFilter then
        return true
    end

    return activeRoleFilter[roleKey] == true
end

--// ROLE COLOR
local function getRoleColor(player)
    local roleKey = resolveEffectiveRoleKey(player)
    return activeColors[roleKey] or activeColors.innocent
end

--// ROLE TEXT
local function getRoleText(player)
    local roleKey = resolveEffectiveRoleKey(player)
    return " [" .. formatDisplayRole(roleKey) .. "]"
end

--// PLAYER UPDATE
updatePlayer = function(player)
    if not player or player == LocalPlayer then
        return
    end

    local character = player.Character

    if not character then
        return
    end

    if not espEnabled then
        clearESP(character)
        return
    end

    local roleKey = resolveEffectiveRoleKey(player)
    if not isRoleAllowedByFilter(roleKey) then
        clearESP(character)
        return
    end

    local root = character:FindFirstChild("HumanoidRootPart")
    local head = character:FindFirstChild("Head")

    if not root or not head then
        return
    end

    local color = getRoleColor(player)

    applyHighlight(character, color)

    applyBillboard(
        head,
        player.DisplayName .. getRoleText(player),
        color
    )
end

--// GUNDROP TRACKING
local function refreshGunDropVisual(obj)
    if not obj or not obj.Parent then
        return
    end

    if not espEnabled or not activeOptions.GunESP or not isRoleAllowedByFilter("gun") then
        clearESP(obj)
        return
    end

    local gunColor = activeColors.gun
    applyHighlight(obj, gunColor)
    applyBillboard(obj, "GunDrop", gunColor)
end

checkAndTrackGunDrop = function(obj)
    if not obj or not obj.Parent then
        return
    end

    if not obj.Name:lower():find("gundrop", 1, true) then
        return
    end

    if trackedGunDrops[obj] then
        refreshGunDropVisual(obj)
        return
    end

    trackedGunDrops[obj] = true
    refreshGunDropVisual(obj)

    local connection

    connection = obj.AncestryChanged:Connect(function(_, parent)
        if not parent then
            trackedGunDrops[obj] = nil
            disconnect(connection)
            clearESP(obj)
        end
    end)

    table.insert(globalConnections, connection)
end

--// PLAYER HOOK
local function hookPlayer(player)
    if player == LocalPlayer or playerConnections[player] then
        return
    end

    local connections = {}
    playerConnections[player] = connections

    connections.characterAdded = player.CharacterAdded:Connect(function(character)
        task.wait(0.2)

        trackedPlayers[player] = {
            character = character
        }

        updatePlayer(player)
    end)

    connections.characterRemoving = player.CharacterRemoving:Connect(function(character)
        clearESP(character)

        if trackedPlayers[player]
            and trackedPlayers[player].character == character then
            trackedPlayers[player] = nil
        end
    end)

    if player.Character then
        trackedPlayers[player] = {
            character = player.Character
        }

        task.spawn(updatePlayer, player)
    end
end

--// ROLE EVENT PARSER
local function parseRoleData(data)
    if type(data) ~= "table" then
        return
    end

    for playerName, playerData in pairs(data) do
        if type(playerData) == "table" and playerData.Role then
            local roleRaw = tostring(playerData.Role)

            local formattedRole =
                roleRaw:sub(1, 1):upper()
                .. roleRaw:sub(2):lower()

            playerRoles[tostring(playerName)] = formattedRole

            if formattedRole == "Sheriff" then
                sheriffPlayerName = tostring(playerName)
                sheriffDead = false

                local sheriff = Players:FindFirstChild(sheriffPlayerName)

                if sheriff then
                    watchSheriffDeath(sheriff)
                end
            end
        end
    end

    for _, player in ipairs(Players:GetPlayers()) do
        updatePlayer(player)
    end
end

--// INVENTORY FALLBACK
local function recoverUnknownRoles()
    if not inventoryFallbackEnabled then
        return
    end

    if activeOptions.SmartRound and not roundActive then
        return
    end

    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer and not playerRoles[player.Name] then
            local inventoryRole = getInventoryRole(player)

            if inventoryRole == "Murderer" then
                playerRoles[player.Name] = "Murderer"

                print("[ESP] Murderer recovered:", player.Name)

            elseif inventoryRole == "Gun" then
                if sheriffDead then
                    playerRoles[player.Name] = "Hero"

                    print("[ESP] Hero recovered:", player.Name)

                elseif not sheriffPlayerName then
                    playerRoles[player.Name] = "Sheriff"
                    sheriffPlayerName = player.Name

                    watchSheriffDeath(player)

                    print("[ESP] Sheriff recovered:", player.Name)
                end
            end
        end
    end
end

--// TIMER
local function getTimerLabel()
    local timerPart = Workspace:FindFirstChild("RoundTimerPart")

    if not timerPart then
        return nil
    end

    local timer = timerPart:FindFirstChild("Timer", true)

    if timer and timer:IsA("TextLabel") then
        return timer
    end

    return nil
end

local function clearRoundRoles()
    table.clear(playerRoles)

    sheriffPlayerName = nil
    sheriffDead = false

    disconnect(sheriffDeathConnection)
    sheriffDeathConnection = nil

    print("[ESP] Round roles cleared.")
end

local function checkRoundTimer()
    if not activeOptions.SmartRound then
        roundActive = true
        return
    end

    local timerLabel = getTimerLabel()

    if not timerLabel then
        return
    end

    local currentText = timerLabel.Text

    if not timerInitialized then
        lastTimerText = currentText
        timerInitialized = true
        return
    end

    if currentText == lastTimerText then
        if roundActive then
            roundActive = false

            clearRoundRoles()

            print("[ESP] Timer paused.")

            for _, player in ipairs(Players:GetPlayers()) do
                updatePlayer(player)
            end
        end

        return
    end

    lastTimerText = currentText

    if not roundActive then
        print("[ESP] Timer resumed.")
    end

    roundActive = true
end

--// REFRESH VISUALS
local function refreshAllVisualsInternal()
    for _, player in ipairs(Players:GetPlayers()) do
        updatePlayer(player)
    end

    for drop in pairs(trackedGunDrops) do
        refreshGunDropVisual(drop)
    end
end

--// PUBLIC TOGGLES & API

function ESPModule:SetEnabled(state)
    espEnabled = state == true

    if not espEnabled then
        for _, player in ipairs(Players:GetPlayers()) do
            if player.Character then
                clearESP(player.Character)
            end
        end

        for drop in pairs(trackedGunDrops) do
            clearESP(drop)
        end
    else
        refreshAllVisualsInternal()
    end
end

function ESPModule:IsEnabled()
    return espEnabled
end

function ESPModule:SetInventoryFallback(state)
    inventoryFallbackEnabled = state == true
end

function ESPModule:IsInventoryFallbackEnabled()
    return inventoryFallbackEnabled
end

function ESPModule:GetPlayerRole(playerOrName)
    local name

    if typeof(playerOrName) == "Instance" then
        name = playerOrName.Name
    else
        name = tostring(playerOrName)
    end

    return playerRoles[name] or "Innocent"
end

function ESPModule:HasGun(player)
    if typeof(player) == "string" then
        player = Players:FindFirstChild(player)
    end

    if not player or not player:IsA("Player") then
        return false
    end

    return checkPlayerInventoryForGun(player)
end

function ESPModule:IsRoundActive()
    return roundActive
end

function ESPModule:SetOption(optionName, value)
    if optionName == "SmartRound" then
        activeOptions.SmartRound = value == true
        if not activeOptions.SmartRound then
            roundActive = true
        end
    elseif optionName == "GunESP" then
        activeOptions.GunESP = value == true
    elseif optionName == "Outline" then
        activeOptions.Outline = value == true
    elseif optionName == "Box" then
        activeOptions.Box = value == true
    elseif optionName == "Tracer" then
        activeOptions.Tracer = value == true
    elseif optionName == "Inspector" then
        activeOptions.Inspector = value == true
    elseif optionName == "InventoryFallback" then
        inventoryFallbackEnabled = value == true
    end

    refreshAllVisualsInternal()
end

function ESPModule:SetColors(colorMap)
    if type(colorMap) ~= "table" then
        return
    end

    for key, color in pairs(colorMap) do
        if typeof(color) == "Color3" then
            local normKey = normalizeRoleKey(key)
            activeColors[normKey] = color
        end
    end

    refreshAllVisualsInternal()
end

function ESPModule:SetTransparency(fillTransparency, outlineTransparency)
    if type(fillTransparency) == "number" then
        activeFillTransparency = math.clamp(fillTransparency, 0, 1)
    end
    if type(outlineTransparency) == "number" then
        activeOutlineTransparency = math.clamp(outlineTransparency, 0, 1)
    end

    refreshAllVisualsInternal()
end

function ESPModule:SetRoleFilter(filterMapOrList)
    if type(filterMapOrList) ~= "table" then
        activeRoleFilter = nil
        refreshAllVisualsInternal()
        return
    end

    local nextFilter = {}
    local hasAny = false

    -- Support array list { "Innocent", "Murder", ... } or map { innocent = true, ... }
    if #filterMapOrList > 0 then
        for _, entry in ipairs(filterMapOrList) do
            nextFilter[normalizeRoleKey(entry)] = true
            hasAny = true
        end
    else
        for k, v in pairs(filterMapOrList) do
            if v == true then
                nextFilter[normalizeRoleKey(k)] = true
                hasAny = true
            end
        end
    end

    activeRoleFilter = hasAny and nextFilter or nil
    refreshAllVisualsInternal()
end

function ESPModule:RefreshAllVisuals()
    refreshAllVisualsInternal()
end

function ESPModule:Start()
    if not isInitialized then
        self:Init()
    end
    self:SetEnabled(true)
end

function ESPModule:Stop()
    self:SetEnabled(false)
end

--// CONSTRUCTOR (for UI integration)
function ESPModule.new(opts)
    opts = type(opts) == "table" and opts or {}

    if type(opts.Options) == "table" then
        for k, v in pairs(opts.Options) do
            if activeOptions[k] ~= nil then
                activeOptions[k] = v == true
            end
        end
    end

    if type(opts.OutlineTransparency) == "number" then
        activeOutlineTransparency = math.clamp(opts.OutlineTransparency, 0, 1)
    end

    if type(opts.FillTransparency) == "number" then
        activeFillTransparency = math.clamp(opts.FillTransparency, 0, 1)
    end

    local instance = setmetatable({
        RoleFilter = nil,
    }, ESPModule)

    -- Proxy property reads/writes to internal state
    return setmetatable({}, {
        __index = function(_, key)
            if key == "RoleFilter" then
                return activeRoleFilter
            elseif key == "OutlineTransparency" then
                return activeOutlineTransparency
            elseif key == "FillTransparency" then
                return activeFillTransparency
            end
            return instance[key] or ESPModule[key]
        end,
        __newindex = function(_, key, value)
            if key == "RoleFilter" then
                ESPModule:SetRoleFilter(value)
            elseif key == "OutlineTransparency" then
                activeOutlineTransparency = math.clamp(tonumber(value) or 0, 0, 1)
            elseif key == "FillTransparency" then
                activeFillTransparency = math.clamp(tonumber(value) or 0, 0, 1)
            else
                instance[key] = value
            end
        end,
    })
end

--// INITIALIZATION
function ESPModule:Init()
    if isInitialized then
        return
    end

    isInitialized = true

    -- Existing GunDrops
    for _, obj in ipairs(Workspace:GetDescendants()) do
        checkAndTrackGunDrop(obj)
    end

    -- New GunDrops
    table.insert(globalConnections,
        Workspace.DescendantAdded:Connect(checkAndTrackGunDrop)
    )

    -- Existing players
    for _, player in ipairs(Players:GetPlayers()) do
        hookPlayer(player)
    end

    -- New players
    table.insert(globalConnections,
        Players.PlayerAdded:Connect(hookPlayer)
    )

    -- Player removal
    table.insert(globalConnections,
        Players.PlayerRemoving:Connect(function(player)
            local connections = playerConnections[player]

            if connections then
                for _, connection in pairs(connections) do
                    disconnect(connection)
                end
            end

            if trackedPlayers[player] then
                clearESP(trackedPlayers[player].character)
            end

            playerConnections[player] = nil
            trackedPlayers[player] = nil
            playerRoles[player.Name] = nil

            if sheriffPlayerName == player.Name then
                sheriffPlayerName = nil
                sheriffDead = false
                disconnect(sheriffDeathConnection)
                sheriffDeathConnection = nil
            end
        end)
    )

    -- Gameplay remotes
    task.spawn(function()
        local remotes = ReplicatedStorage:WaitForChild("Remotes", 10)

        if not remotes then
            warn("[ESP] Remotes not found.")
            return
        end

        local gameplay = remotes:WaitForChild("Gameplay", 10)

        if not gameplay then
            warn("[ESP] Gameplay folder not found.")
            return
        end

        local events = {
            "Fade",
            "RoundStart",
            "RoleSelect",
            "ShowRoleSelect",
            "ShowRoleSelectNew",
            "PlayerDataChanged",
            "GameOver"
        }

        for _, eventName in ipairs(events) do
            local remote = gameplay:FindFirstChild(eventName)

            if remote and remote:IsA("RemoteEvent") then
                local connection = remote.OnClientEvent:Connect(function(...)
                    if eventName == "Fade" and activeOptions.SmartRound and inventoryFallbackEnabled then
                        fadeFallbackToken += 1
                        local currentToken = fadeFallbackToken
                        task.delay(14, function()
                            if currentToken == fadeFallbackToken and isInitialized and espEnabled then
                                recoverUnknownRoles()
                                refreshAllVisualsInternal()
                            end
                        end)
                    end

                    for _, value in ipairs({...}) do
                        if type(value) == "table" then
                            parseRoleData(value)
                        end
                    end
                end)

                table.insert(globalConnections, connection)
            end
        end
    end)

    -- Main update loop
    task.spawn(function()
        while isInitialized do
            if espEnabled then
                for _, player in ipairs(Players:GetPlayers()) do
                    updatePlayer(player)
                end
            end

            task.wait(DEFAULT_CONFIG.UpdateInterval)
        end
    end)

    -- Timer + inventory loop
    task.spawn(function()
        while isInitialized do
            checkRoundTimer()

            if roundActive then
                recoverUnknownRoles()
            end

            task.wait(DEFAULT_CONFIG.TimerInterval)
        end
    end)

    print("[ESP] Module initialized.")
end

--// DESTROY
function ESPModule:Destroy()
    if not isInitialized then
        return
    end

    isInitialized = false
    fadeFallbackToken += 1

    for _, player in ipairs(Players:GetPlayers()) do
        if player.Character then
            clearESP(player.Character)
        end
    end

    for drop in pairs(trackedGunDrops) do
        clearESP(drop)
    end

    for _, connections in pairs(playerConnections) do
        for _, connection in pairs(connections) do
            disconnect(connection)
        end
    end

    for _, connection in ipairs(globalConnections) do
        disconnect(connection)
    end

    disconnect(sheriffDeathConnection)

    table.clear(playerConnections)
    table.clear(globalConnections)
    table.clear(trackedPlayers)
    table.clear(trackedGunDrops)
    table.clear(playerRoles)

    sheriffPlayerName = nil
    sheriffDead = false
    timerInitialized = false
    lastTimerText = nil

    print("[ESP] Module destroyed.")
end

print([[

_______   ________  ________     
|\  ___ \ |\   ____\|\   __  \    
\ \   __/|\ \  \___|\ \  \|\  \   
 \ \  \_|/_\ \_____  \ \   ____\  
  \ \  \_|\ \|____|\  \ \  \___|  
   \ \_______\ _______\ \__\      
    \|_______|\________|\|__|     
     _____ ______   _____ ______     _______     
    |\   _ \  _   \|\   _ \  _   \  /  ___  \    
    \ \  \\\__\ \  \ \  \\\__\ \  \/__/|_/  /|   
     \ \  \\|__| \  \ \  \\|__| \  \__|//  / /   
      \ \  \    \ \  \ \  \    \ \  \  /  /_/__  
       \ \__\    \ \__\ \__\    \ \__\|\________\
        \|__|     \|__| \|__|     \|__| \|_______|  -By dasher                                                              
]])



return ESPModule