--[[
    
    Esp MM2 | Event Hooking(Works on solara) | V 2.6

    Hooks: GetPlayerData, RoleSelect, ShowRoleSelect, ShowRoleSelectNew,
           RoundStart, Fade, PlayerDataChanged, UpdatePlayerData,
           RoundEndFade, GameOver

        

    By dasher

--]]

local ESPModule = {}
ESPModule.__index = ESPModule

--// SERVICES
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer

--// DEFAULT CONFIG
local DEFAULT_CONFIG = {
    UpdateInterval = 0.20,
    SyncInterval = 1.0,

    FillTransparency = 0.50,
    OutlineTransparency = 0.0,

    HighlightTag = "_WH",
    BillboardTag = "_WBB",
    BoxAdornmentTag = "_WBOX",

    InventoryFallback = true,
    GunESP = true,
    Outline = true,
    Box = false,
    Tracer = false,
    Inspector = true,
    SmartRound = true,
}

--// DEFAULT COLORS
local DEFAULT_COLORS = {
    innocent = Color3.fromRGB(0, 255, 80),
    murder   = Color3.fromRGB(255, 40, 40),
    sheriff  = Color3.fromRGB(40, 120, 255),
    hero     = Color3.fromRGB(255, 170, 0),
    dead     = Color3.fromRGB(130, 130, 130),
    gun      = Color3.fromRGB(255, 220, 0),
}

--// ATOMIC ROLE CACHE & STATE
local roleCache = {
    generation = 0,
    roles = {},          -- [playerName] = "Murderer" | "Sheriff" | "Hero" | "Innocent"
    inEvent = {},        -- [playerName] = true
    dead = {},           -- [playerName] = true
    sheriffName = nil,
    murdererName = nil,
    sheriffDead = false,
}

local trackedPlayers = {}
local trackedGunDrops = {}
local hookedRemotes = {}
local tracerLines = {}

local playerConnections = {}
local globalConnections = {}
local sheriffDeathConnection = nil
local renderConnection = nil

-- Inicia desactivado hasta que el usuario lo active
local espEnabled = false
local inventoryFallbackEnabled = DEFAULT_CONFIG.InventoryFallback
local roundActive = false
local roundEnded = true
local hasReceivedRoundData = false
local isInitialized = false

local getPlayerDataRemote = nil

--// ACTIVE VISUAL OPTIONS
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
local activeRoleFilter = nil

local hasDrawingLib = (type(Drawing) == "table" and type(Drawing.new) == "function")

-- Forward declarations
local updatePlayer
local checkAndTrackGunDrop
local watchSheriffDeath
local syncFromServerData
local resolveEffectiveRoleKey

--// HELPERS
local function disconnect(connection)
    if connection then
        pcall(function()
            connection:Disconnect()
        end)
    end
end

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

local function canonicalRoleName(roleName)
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

local function getTorsoPart(character)
    if not character then
        return nil
    end
    return character:FindFirstChild("UpperTorso")
        or character:FindFirstChild("Torso")
        or character:FindFirstChild("HumanoidRootPart")
        or character:FindFirstChild("Head")
end

--// CACHE & ROUND STATE
local function clearRoleCache(reason)
    roleCache.generation += 1
    table.clear(roleCache.roles)
    table.clear(roleCache.inEvent)
    table.clear(roleCache.dead)
    roleCache.sheriffName = nil
    roleCache.murdererName = nil
    roleCache.sheriffDead = false

    disconnect(sheriffDeathConnection)
    sheriffDeathConnection = nil

    if reason then
        print("[ESP] Cache cleared (" .. tostring(reason) .. ") | Gen:", roleCache.generation)
    end
end

local function markRoundEnded()
    roundActive = false
    roundEnded = true
    table.clear(roleCache.inEvent)
    table.clear(roleCache.dead)
    roleCache.sheriffDead = true

    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer then
            roleCache.dead[player.Name] = true
        end
    end
end

local function assignRoleFromEvent(playerName, role)
    local canonical = canonicalRoleName(role)

    if canonical == "Dead" then
        roleCache.inEvent[playerName] = nil
        roleCache.dead[playerName] = true
        roleCache.roles[playerName] = "Dead"
        if roleCache.sheriffName == playerName then
            roleCache.sheriffDead = true
        end
        return
    end

    roleCache.inEvent[playerName] = true
    roleCache.dead[playerName] = nil

    if canonical == "Murderer" then
        if roleCache.murdererName and roleCache.murdererName ~= playerName then
            if roleCache.roles[roleCache.murdererName] == "Murderer" then
                roleCache.roles[roleCache.murdererName] = "Innocent"
            end
        end
        roleCache.murdererName = playerName
    elseif canonical == "Sheriff" then
        if roleCache.sheriffName and roleCache.sheriffName ~= playerName then
            if roleCache.roles[roleCache.sheriffName] == "Sheriff" then
                roleCache.roles[roleCache.sheriffName] = "Innocent"
            end
        end
        roleCache.sheriffName = playerName
        roleCache.sheriffDead = false

        local sheriffPlayer = Players:FindFirstChild(playerName)
        if sheriffPlayer then
            watchSheriffDeath(sheriffPlayer)
        end
    elseif canonical == "Hero" then
        roleCache.sheriffDead = true
    end

    roleCache.roles[playerName] = canonical
end

--// STRICT EVENT PRESENCE RULE
resolveEffectiveRoleKey = function(player)
    if not player then
        return "dead"
    end

    if roundEnded or not hasReceivedRoundData then
        return "dead"
    end

    if roleCache.dead[player.Name] == true then
        return "dead"
    end

    if roleCache.inEvent[player.Name] ~= true then
        return "dead"
    end

    local cachedRole = roleCache.roles[player.Name]
    if not cachedRole or cachedRole == "Dead" then
        return "dead"
    end

    local key = normalizeRoleKey(cachedRole)

    if key == "hero" and not roleCache.sheriffDead then
        return "innocent"
    end

    return key
end

local function isRoleAllowedByFilter(roleKey)
    if not activeRoleFilter then
        return true
    end
    return activeRoleFilter[roleKey] == true
end

--// TRACER / LASER LINE (ALWAYS VISIBLE)
local function getOrCreateTracer(player)
    if not hasDrawingLib then
        return nil
    end
    if tracerLines[player] then
        return tracerLines[player]
    end

    local ok, line = pcall(function()
        local l = Drawing.new("Line")
        l.Visible = false
        l.Thickness = 1.75
        l.Transparency = 1
        return l
    end)

    if ok and line then
        tracerLines[player] = line
        return line
    end
    return nil
end

local function hideTracer(player)
    local line = tracerLines[player]
    if line then
        pcall(function()
            line.Visible = false
        end)
    end
end

local function destroyAllTracers()
    for player, line in pairs(tracerLines) do
        pcall(function()
            line.Visible = false
            line:Remove()
        end)
        tracerLines[player] = nil
    end
end

local function updateTracers()
    if not hasDrawingLib then
        return
    end

    local cam = Workspace.CurrentCamera
    if not cam then
        return
    end

    local vp = cam.ViewportSize
    local origin = Vector2.new(vp.X * 0.5, vp.Y)

    for _, player in ipairs(Players:GetPlayers()) do
        if player == LocalPlayer then
            hideTracer(player)
        else
            local roleKey = resolveEffectiveRoleKey(player)
            local shouldShow = espEnabled
                and activeOptions.Tracer
                and player.Character ~= nil
                and isRoleAllowedByFilter(roleKey)

            local torso = shouldShow and getTorsoPart(player.Character) or nil
            if torso then
                local screenPos = cam:WorldToViewportPoint(torso.Position)
                local targetX = screenPos.X
                local targetY = screenPos.Y

                if screenPos.Z < 0 then
                    targetX = vp.X - targetX
                    targetY = vp.Y
                end

                targetX = math.clamp(targetX, 0, vp.X)
                targetY = math.clamp(targetY, 0, vp.Y)

                local line = getOrCreateTracer(player)
                if line then
                    line.From = origin
                    line.To = Vector2.new(targetX, targetY)
                    line.Color = activeColors[roleKey] or activeColors.dead
                    line.Visible = true
                end
            else
                hideTracer(player)
            end
        end
    end
end

--// VISUALS (HIGHLIGHT + BOX + BILLBOARD)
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
                or obj.Name == DEFAULT_CONFIG.BillboardTag
                or obj.Name == DEFAULT_CONFIG.BoxAdornmentTag then
                obj:Destroy()
            end
        end
    end

    clear(target)

    if target:IsA("Model") then
        clear(target:FindFirstChild("Head"))
    end
end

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

local function applyBoxESP(character, color)
    if not character or not character.Parent then
        return
    end

    local root = getTorsoPart(character)
    if not root or not activeOptions.Box then
        local existing = character:FindFirstChild(DEFAULT_CONFIG.BoxAdornmentTag)
        if existing then
            existing:Destroy()
        end
        return
    end

    local box = character:FindFirstChild(DEFAULT_CONFIG.BoxAdornmentTag)
    if not box or not box:IsA("BoxHandleAdornment") then
        if box then
            box:Destroy()
        end
        box = Instance.new("BoxHandleAdornment")
        box.Name = DEFAULT_CONFIG.BoxAdornmentTag
        box.Adornee = root
        box.AlwaysOnTop = true
        box.ZIndex = 5
        box.Size = Vector3.new(4, 5.5, 2.5)
        box.Parent = character
    end

    box.Adornee = root
    box.Color3 = color
    box.Transparency = math.clamp(activeFillTransparency, 0.15, 0.85)
end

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
    billboard.StudsOffset = Vector3.new(0, 2.2, 0)
    billboard.Parent = part

    local label = Instance.new("TextLabel")
    label.Name = "NameLabel"
    label.Size = UDim2.fromScale(1, 1)
    label.BackgroundTransparency = 1
    label.Text = text
    label.Font = Enum.Font.GothamBold
    label.TextSize = 13
    label.TextColor3 = color
    label.TextStrokeTransparency = 0.4
    label.Parent = billboard

    return billboard
end

--// SHERIFF DEATH WATCH
watchSheriffDeath = function(player)
    disconnect(sheriffDeathConnection)
    sheriffDeathConnection = nil

    if not player then
        return
    end

    local currentGen = roleCache.generation

    local function connectCharacter(character)
        local humanoid = character:WaitForChild("Humanoid", 10)
        if not humanoid or roleCache.generation ~= currentGen then
            return
        end

        disconnect(sheriffDeathConnection)

        sheriffDeathConnection = humanoid.Died:Connect(function()
            if roleCache.generation ~= currentGen or roleCache.sheriffName ~= player.Name then
                return
            end

            roleCache.sheriffDead = true
            roleCache.inEvent[player.Name] = nil
            roleCache.dead[player.Name] = true
            roleCache.roles[player.Name] = "Dead"

            for _, target in ipairs(Players:GetPlayers()) do
                task.spawn(updatePlayer, target)
            end
        end)
    end

    if player.Character then
        task.spawn(connectCharacter, player.Character)
    end

    local connections = playerConnections[player] or {}
    disconnect(connections.sheriffCharacter)
    playerConnections[player] = connections

    connections.sheriffCharacter = player.CharacterAdded:Connect(function(character)
        if roleCache.generation == currentGen and roleCache.sheriffName == player.Name and not roleCache.sheriffDead then
            task.spawn(connectCharacter, character)
        end
    end)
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
        hideTracer(player)
        return
    end

    local roleKey = resolveEffectiveRoleKey(player)
    if not isRoleAllowedByFilter(roleKey) then
        clearESP(character)
        hideTracer(player)
        return
    end

    local torso = getTorsoPart(character)
    local head = character:FindFirstChild("Head")
    if not torso or not head then
        return
    end

    local color = activeColors[roleKey] or activeColors.dead
    local labelText = player.DisplayName .. " [" .. canonicalRoleName(roleKey) .. "]"

    applyHighlight(character, color)
    applyBoxESP(character, color)
    applyBillboard(head, labelText, color)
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

--// SERVER DATA SYNC & STRICT EVENT PARSER
local function applyPlayerDataTable(data, isFullRoundReset)
    if type(data) ~= "table" then
        return
    end

    if isFullRoundReset then
        clearRoleCache("Full round snapshot")
    end

    hasReceivedRoundData = true
    roundActive = true
    roundEnded = false

    for playerName, playerData in pairs(data) do
        if type(playerData) == "table" then
            local nameStr = tostring(playerName)
            local isDeadFlag = (playerData.Dead == true or playerData.Killed == true)

            if isDeadFlag then
                roleCache.inEvent[nameStr] = nil
                roleCache.dead[nameStr] = true
                roleCache.roles[nameStr] = "Dead"
                if nameStr == roleCache.sheriffName then
                    roleCache.sheriffDead = true
                end
            elseif playerData.Role then
                assignRoleFromEvent(nameStr, playerData.Role)
            else
                roleCache.inEvent[nameStr] = true
                roleCache.dead[nameStr] = nil
                if not roleCache.roles[nameStr] or roleCache.roles[nameStr] == "Dead" then
                    roleCache.roles[nameStr] = "Innocent"
                end
            end
        end
    end

    for _, player in ipairs(Players:GetPlayers()) do
        updatePlayer(player)
    end
end

syncFromServerData = function(forceClear)
    if not getPlayerDataRemote then
        local remotes = ReplicatedStorage:FindFirstChild("Remotes")
        local gameplay = remotes and remotes:FindFirstChild("Gameplay")
        local candidate = (gameplay and gameplay:FindFirstChild("GetPlayerData"))
            or ReplicatedStorage:FindFirstChild("GetPlayerData", true)

        if candidate and candidate:IsA("RemoteFunction") then
            getPlayerDataRemote = candidate
        end
    end

    if not getPlayerDataRemote then
        return false
    end

    local ok, data = pcall(function()
        return getPlayerDataRemote:InvokeServer()
    end)

    if ok and type(data) == "table" then
        applyPlayerDataTable(data, forceClear == true)
        return true
    end

    return false
end

--// PLAYER HOOK & VISUAL REFRESH
local function hookPlayer(player)
    if player == LocalPlayer or playerConnections[player] then
        return
    end

    local connections = {}
    playerConnections[player] = connections

    connections.characterAdded = player.CharacterAdded:Connect(function(character)
        trackedPlayers[player] = { character = character }
        task.delay(0.15, function()
            updatePlayer(player)
        end)
    end)

    connections.characterRemoving = player.CharacterRemoving:Connect(function(character)
        clearESP(character)
        hideTracer(player)
        if trackedPlayers[player] and trackedPlayers[player].character == character then
            trackedPlayers[player] = nil
        end
    end)

    if player.Character then
        trackedPlayers[player] = { character = player.Character }
        task.spawn(updatePlayer, player)
    end
end

local function refreshAllVisualsInternal()
    for _, player in ipairs(Players:GetPlayers()) do
        updatePlayer(player)
    end

    for drop in pairs(trackedGunDrops) do
        refreshGunDropVisual(drop)
    end

    if not activeOptions.Tracer or not espEnabled then
        destroyAllTracers()
    end
end

--// MM2 ROLE & ROUND EVENTS WHITELIST
local ROUND_START_EVENTS = {
    RoleSelect = true,
    ShowRoleSelect = true,
    ShowRoleSelectNew = true,
    RoundStart = true,
}

local ROUND_END_EVENTS = {
    GameOver = true,
    RoundEndFade = true,
}

local ROLE_SYNC_EVENTS = {
    Fade = true,
    PlayerDataChanged = true,
    UpdatePlayerData = true,
}

local function hookSingleRemote(remote)
    if not remote or hookedRemotes[remote] then
        return
    end

    if remote:IsA("RemoteEvent") then
        local eventName = remote.Name
        if not ROUND_START_EVENTS[eventName]
            and not ROUND_END_EVENTS[eventName]
            and not ROLE_SYNC_EVENTS[eventName] then
            return
        end

        hookedRemotes[remote] = true

        local conn = remote.OnClientEvent:Connect(function(...)
            local args = { ... }

            if ROUND_END_EVENTS[eventName] then
                markRoundEnded()
                refreshAllVisualsInternal()
                return
            end

            if ROUND_START_EVENTS[eventName] then
                clearRoleCache(eventName)
                hasReceivedRoundData = true
                roundActive = true
                roundEnded = false
            end

            local parsedAnyTable = false
            for _, value in ipairs(args) do
                if type(value) == "table" then
                    applyPlayerDataTable(value, ROUND_START_EVENTS[eventName] == true)
                    parsedAnyTable = true
                end
            end

            if not parsedAnyTable and (ROUND_START_EVENTS[eventName] or ROLE_SYNC_EVENTS[eventName]) then
                task.delay(0.15, function()
                    syncFromServerData(ROUND_START_EVENTS[eventName] == true)
                end)
            end
        end)

        table.insert(globalConnections, conn)
    elseif remote:IsA("RemoteFunction") and remote.Name == "GetPlayerData" then
        getPlayerDataRemote = remote
    end
end

--// PUBLIC API
function ESPModule:SetEnabled(state)
    espEnabled = state == true

    if not espEnabled then
        for _, player in ipairs(Players:GetPlayers()) do
            if player.Character then
                clearESP(player.Character)
            end
            hideTracer(player)
        end
        for drop in pairs(trackedGunDrops) do
            clearESP(drop)
        end
        destroyAllTracers()
    else
        syncFromServerData(false)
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
    local name = typeof(playerOrName) == "Instance" and playerOrName.Name or tostring(playerOrName)
    local player = Players:FindFirstChild(name)
    if player then
        return canonicalRoleName(resolveEffectiveRoleKey(player))
    end
    return "Dead"
end

function ESPModule:HasGun(player)
    if typeof(player) == "string" then
        player = Players:FindFirstChild(player)
    end
    if not player or not player:IsA("Player") then
        return false
    end
    local char = player.Character
    local bp = player:FindFirstChildOfClass("Backpack")
    for _, container in ipairs({ char, bp }) do
        if container then
            for _, item in ipairs(container:GetChildren()) do
                if item:IsA("Tool") and item.Name:lower():match("^gun") then
                    return true
                end
            end
        end
    end
    return false
end

function ESPModule:IsRoundActive()
    return roundActive and not roundEnded
end

function ESPModule:ClearCache()
    clearRoleCache("Manual")
    refreshAllVisualsInternal()
end

function ESPModule:SetOption(optionName, value)
    if optionName == "SmartRound" then
        activeOptions.SmartRound = value == true
    elseif optionName == "GunESP" then
        activeOptions.GunESP = value == true
    elseif optionName == "Outline" then
        activeOptions.Outline = value == true
    elseif optionName == "Box" then
        activeOptions.Box = value == true
    elseif optionName == "Tracer" then
        activeOptions.Tracer = value == true
        if not activeOptions.Tracer then
            destroyAllTracers()
        end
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
            activeColors[normalizeRoleKey(key)] = color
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

    return setmetatable({}, {
        __index = function(_, key)
            if key == "RoleFilter" then
                return activeRoleFilter
            elseif key == "OutlineTransparency" then
                return activeOutlineTransparency
            elseif key == "FillTransparency" then
                return activeFillTransparency
            end
            return ESPModule[key]
        end,
        __newindex = function(_, key, value)
            if key == "RoleFilter" then
                ESPModule:SetRoleFilter(value)
            elseif key == "OutlineTransparency" then
                activeOutlineTransparency = math.clamp(tonumber(value) or 0, 0, 1)
            elseif key == "FillTransparency" then
                activeFillTransparency = math.clamp(tonumber(value) or 0, 0, 1)
            else
                ESPModule[key] = value
            end
        end,
    })
end

function ESPModule:Init()
    if isInitialized then
        return
    end

    isInitialized = true
    espEnabled = false

    for _, obj in ipairs(Workspace:GetDescendants()) do
        checkAndTrackGunDrop(obj)
    end
    table.insert(globalConnections, Workspace.DescendantAdded:Connect(checkAndTrackGunDrop))

    for _, player in ipairs(Players:GetPlayers()) do
        hookPlayer(player)
    end
    table.insert(globalConnections, Players.PlayerAdded:Connect(hookPlayer))

    table.insert(globalConnections, Players.PlayerRemoving:Connect(function(player)
        local connections = playerConnections[player]
        if connections then
            for _, connection in pairs(connections) do
                disconnect(connection)
            end
        end

        if trackedPlayers[player] then
            clearESP(trackedPlayers[player].character)
        end
        hideTracer(player)
        if tracerLines[player] then
            pcall(function()
                tracerLines[player]:Remove()
            end)
            tracerLines[player] = nil
        end

        playerConnections[player] = nil
        trackedPlayers[player] = nil
        roleCache.roles[player.Name] = nil
        roleCache.inEvent[player.Name] = nil
        roleCache.dead[player.Name] = nil

        if roleCache.sheriffName == player.Name then
            roleCache.sheriffName = nil
            roleCache.sheriffDead = true
            disconnect(sheriffDeathConnection)
            sheriffDeathConnection = nil
        end
        if roleCache.murdererName == player.Name then
            roleCache.murdererName = nil
        end
    end))

    task.spawn(function()
        local remotes = ReplicatedStorage:WaitForChild("Remotes", 10)
        local gameplay = remotes and remotes:WaitForChild("Gameplay", 10)

        local function scanContainer(container)
            if not container then
                return
            end
            for _, desc in ipairs(container:GetDescendants()) do
                hookSingleRemote(desc)
            end
            table.insert(globalConnections, container.DescendantAdded:Connect(hookSingleRemote))
        end

        scanContainer(gameplay or remotes or ReplicatedStorage)
        syncFromServerData(true)
    end)

    renderConnection = RunService.RenderStepped:Connect(function()
        if not isInitialized then
            return
        end
        if espEnabled and activeOptions.Tracer then
            updateTracers()
        else
            for _, player in ipairs(Players:GetPlayers()) do
                hideTracer(player)
            end
        end
    end)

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

    task.spawn(function()
        while isInitialized do
            if espEnabled and not roundEnded then
                syncFromServerData(false)
            end
            task.wait(DEFAULT_CONFIG.SyncInterval)
        end
    end)

    print("[ESP] Module V2.6 initialized (Full MM2 Role Hooks).")
end

--// FUNCIONES APARTE: OBTENER USERNAME REAL (player.Name) DE MURDER Y SHERIFF (INCLUYE HERO)

local function isAliveInCurrentRound(player)
    if not player or not player.Parent then
        return false
    end
    if roundEnded or not hasReceivedRoundData then
        return false
    end
    if roleCache.dead[player.Name] == true then
        return false
    end
    if roleCache.inEvent[player.Name] ~= true then
        return false
    end
    return true
end

local function get_murder()
    -- 1. Si hay un Murderer registrado en caché y sigue vivo/presente en la ronda actual
    if roleCache.murdererName then
        local murderPlayer = Players:FindFirstChild(roleCache.murdererName)
        if murderPlayer and isAliveInCurrentRound(murderPlayer) then
            return murderPlayer.Name
        end
    end

    -- 2. Respaldo: buscar en roleCache.roles o en el inventario (Knife)
    for _, player in ipairs(Players:GetPlayers()) do
        if isAliveInCurrentRound(player) then
            local cachedRole = roleCache.roles[player.Name]
            if cachedRole == "Murderer" then
                return player.Name
            end

            local char = player.Character
            local bp = player:FindFirstChildOfClass("Backpack")
            for _, container in ipairs({ char, bp }) do
                if container then
                    for _, item in ipairs(container:GetChildren()) do
                        if item:IsA("Tool") and (item.Name:lower():match("^knife") or item:FindFirstChild("KnifeScript")) then
                            return player.Name
                        end
                    end
                end
            end
        end
    end

    return nil
end


--- GET murder/sherif(and hero)

local function get_sherif()
    local heroUsername = nil

    for _, player in ipairs(Players:GetPlayers()) do
        if isAliveInCurrentRound(player) then
            local cachedRole = roleCache.roles[player.Name]
            if cachedRole == "Hero" then
                heroUsername = player.Name
                break
            end

            if roleCache.sheriffDead then
                local char = player.Character
                local bp = player:FindFirstChildOfClass("Backpack")
                for _, container in ipairs({ char, bp }) do
                    if container then
                        for _, item in ipairs(container:GetChildren()) do
                            if item:IsA("Tool") and (item.Name:lower():match("^gun") or item:FindFirstChild("GunScript")) then
                                heroUsername = player.Name
                                break
                            end
                        end
                    end
                end
                if heroUsername then
                    break
                end
            end
        end
    end

    -- GET username
    if roleCache.sheriffName and not roleCache.sheriffDead then
        local sheriffPlayer = Players:FindFirstChild(roleCache.sheriffName)
        if sheriffPlayer and isAliveInCurrentRound(sheriffPlayer) then
            return sheriffPlayer.Name
        end
    end


    if heroUsername then
        return heroUsername
    end


    if not roleCache.sheriffDead then
        for _, player in ipairs(Players:GetPlayers()) do
            if isAliveInCurrentRound(player) then
                local char = player.Character
                local bp = player:FindFirstChildOfClass("Backpack")
                for _, container in ipairs({ char, bp }) do
                    if container then
                        for _, item in ipairs(container:GetChildren()) do
                            if item:IsA("Tool") and (item.Name:lower():match("^gun") or item:FindFirstChild("GunScript")) then
                                return player.Name
                            end
                        end
                    end
                end
            end
        end
    end

    return nil
end

function ESPModule:Destroy()
    if not isInitialized then
        return
    end

    isInitialized = false
    espEnabled = false
    disconnect(renderConnection)
    renderConnection = nil
    destroyAllTracers()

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
    table.clear(hookedRemotes)
    table.clear(playerConnections)
    table.clear(globalConnections)
    table.clear(trackedPlayers)
    table.clear(trackedGunDrops)
    clearRoleCache("Destroy")

    roundEnded = true
    roundActive = false
    hasReceivedRoundData = false

    print("[ESP] Module destroyed.")
end

print([[
    
    ______                 
   / ____/________         
  / __/ / ___/ __ \        
 / /___(__  ) /_/ /        
/_____/____/ .___/         
         _/_/_____  ______ 
        /  |/  /  |/  /__ \
       / /|_/ / /|_/ /__/ /
      / /  / / /  / // __/ 
     /_/  /_/_/  /_//____/ --By Dasher
                                 
]])

print("[ESP] Hello! ESP Module V2.6 loaded. Tanks for the support 4 the script.")
print("[ESP] Maded By Dasher.")


return ESPModule