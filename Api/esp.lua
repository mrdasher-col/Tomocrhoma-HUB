

local ESPModule = {}
ESPModule.__index = ESPModule

--// SERVICES
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer

--// CONFIGURACIÓN POR DEFECTO
local DEFAULT_CONFIG = {
    UpdateInterval = 0.35,
    TimerInterval = 0.5,
    SyncInterval = 3.0,

    FillTransparency = 0.50,
    OutlineTransparency = 0.0,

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

--// COLORES POR DEFECTO
local DEFAULT_COLORS = {
    innocent = Color3.fromRGB(0, 255, 80),
    murder   = Color3.fromRGB(255, 40, 40),
    sheriff  = Color3.fromRGB(40, 120, 255),
    hero     = Color3.fromRGB(255, 170, 0),
    dead     = Color3.fromRGB(130, 130, 130),
    gun      = Color3.fromRGB(255, 220, 0),
}

--// CACHÉ Y ESTADO ATÓMICO
local roleCache = {
    generation = 0,
    roles = {},        -- [playerName] = "Murderer" | "Sheriff" | "Hero" | "Innocent"
    dead = {},         -- [playerName] = true
    sheriffName = nil,
    murdererName = nil,
    sheriffDead = false,
    lastSync = 0,
}

local trackedPlayers = {}
local trackedGunDrops = {}
local playerConnections = {}
local globalConnections = {}
local sheriffDeathConnection = nil

local lastTimerText = nil
local timerInitialized = false

local espEnabled = true
local inventoryFallbackEnabled = DEFAULT_CONFIG.InventoryFallback
local roundActive = true
local isInitialized = false
local fadeFallbackToken = 0

local gameplayFolder = nil
local getPlayerDataRemote = nil

--// OPCIONES Y VISUALES ACTIVOS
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
local activeRoleFilter = nil -- nil = mostrar todos

-- Forward declarations
local updatePlayer
local checkAndTrackGunDrop
local watchSheriffDeath
local syncFromServerData

--// UTILIDADES
local function disconnect(connection)
    if connection then
        connection:Disconnect()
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

--// GESTIÓN DE CACHÉ (EVITA SUPERPOSICIÓN DE ROLES)
local function clearRoleCache(reason)
    roleCache.generation += 1
    table.clear(roleCache.roles)
    table.clear(roleCache.dead)
    roleCache.sheriffName = nil
    roleCache.murdererName = nil
    roleCache.sheriffDead = false

    disconnect(sheriffDeathConnection)
    sheriffDeathConnection = nil

    if reason then
        print("[ESP] Caché de roles limpiada (" .. reason .. ") | Gen:", roleCache.generation)
    end
end

-- Garantiza que solo exista 1 Murderer y 1 Sheriff en caché
local function assignExclusiveRole(playerName, role)
    local canonical = canonicalRoleName(role)

    if canonical == "Murderer" then
        if roleCache.murdererName and roleCache.murdererName ~= playerName then
            roleCache.roles[roleCache.murdererName] = "Innocent"
        end
        roleCache.murdererName = playerName
    elseif canonical == "Sheriff" then
        if roleCache.sheriffName and roleCache.sheriffName ~= playerName then
            roleCache.roles[roleCache.sheriffName] = "Innocent"
        end
        roleCache.sheriffName = playerName
        roleCache.sheriffDead = false

        local sheriffPlayer = Players:FindFirstChild(playerName)
        if sheriffPlayer then
            watchSheriffDeath(sheriffPlayer)
        end
    end

    roleCache.roles[playerName] = canonical
end

--// PARTES Y LIMPIEZA DE ESP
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

--// HIGHLIGHT Y BILLBOARD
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

--// DETECCIÓN DE INVENTARIO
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
            if name:match("^knife") or item:FindFirstChild("KnifeScript") then
                return "Murderer"
            end
            if name:match("^gun") or item:FindFirstChild("GunScript") then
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
    if roleCache.dead[player.Name] then
        return true
    end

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

--// VIGILANCIA MUERTE DEL SHERIFF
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
            roleCache.dead[player.Name] = true
            print("[ESP] Sheriff eliminado:", player.Name)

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

--// RESOLUCIÓN DE ROL Y VISUALES
local function resolveEffectiveRoleKey(player)
    if activeOptions.SmartRound and not roundActive then
        return "dead"
    end

    if isPlayerDead(player) then
        return "dead"
    end

    local cachedRole = roleCache.roles[player.Name] or "Innocent"
    local key = normalizeRoleKey(cachedRole)

    if key == "hero" and not roleCache.sheriffDead then
        return "innocent"
    end

    if checkPlayerInventoryForGun(player) and roleCache.sheriffDead then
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

    local color = activeColors[roleKey] or activeColors.innocent
    local labelText = player.DisplayName .. " [" .. canonicalRoleName(roleKey) .. "]"

    applyHighlight(character, color)
    applyBillboard(head, labelText, color)
end

--// TRACKING DE GUNDROP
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

--// PARSEO DE DATOS DE MM2 (FULL SNAPSHOT vs DELTA)
local function applyPlayerDataTable(data, isFullSnapshot)
    if type(data) ~= "table" then
        return
    end

    -- Si es snapshot completo (GetPlayerData / RoleSelect / RoundStart), limpiamos primero
    if isFullSnapshot then
        clearRoleCache("Snapshot de ronda")
        roundActive = true
    end

    for playerName, playerData in pairs(data) do
        if type(playerData) == "table" then
            local nameStr = tostring(playerName)

            if playerData.Role then
                assignExclusiveRole(nameStr, playerData.Role)
            end

            if playerData.Dead == true or playerData.Killed == true then
                roleCache.dead[nameStr] = true
                if nameStr == roleCache.sheriffName then
                    roleCache.sheriffDead = true
                end
            elseif playerData.Dead == false and playerData.Killed == false then
                roleCache.dead[nameStr] = nil
            end
        end
    end

    roleCache.lastSync = os.clock()

    for _, player in ipairs(Players:GetPlayers()) do
        updatePlayer(player)
    end
end

-- Consulta directa a GetPlayerData:InvokeServer()
syncFromServerData = function(forceClear)
    if not getPlayerDataRemote then
        local remotes = ReplicatedStorage:FindFirstChild("Remotes")
        local gameplay = remotes and remotes:FindFirstChild("Gameplay")
        getPlayerDataRemote = (gameplay and gameplay:FindFirstChild("GetPlayerData"))
            or ReplicatedStorage:FindFirstChild("GetPlayerData", true)
    end

    if not getPlayerDataRemote or not getPlayerDataRemote:IsA("RemoteFunction") then
        return false
    end

    local ok, data = pcall(function()
        return getPlayerDataRemote:InvokeServer()
    end)

    if ok and type(data) == "table" then
        applyPlayerDataTable(data, forceClear ~= false)
        return true
    end

    return false
end

--// FALLBACK DE INVENTARIO
local function recoverUnknownRoles()
    if not inventoryFallbackEnabled then
        return
    end

    if activeOptions.SmartRound and not roundActive then
        return
    end

    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer and not isPlayerDead(player) then
            local invRole = getInventoryRole(player)

            if invRole == "Murderer" and roleCache.roles[player.Name] ~= "Murderer" then
                assignExclusiveRole(player.Name, "Murderer")
                print("[ESP] Murderer recuperado por inventario:", player.Name)
            elseif invRole == "Gun" then
                if roleCache.sheriffDead then
                    roleCache.roles[player.Name] = "Hero"
                elseif not roleCache.sheriffName then
                    assignExclusiveRole(player.Name, "Sheriff")
                    print("[ESP] Sheriff recuperado por inventario:", player.Name)
                end
            end
        end
    end
end

--// MONITOR DE TIMER DE RONDA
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
            clearRoleCache("Timer pausado / Fin de ronda")
            for _, player in ipairs(Players:GetPlayers()) do
                updatePlayer(player)
            end
        end
        return
    end

    lastTimerText = currentText

    if not roundActive then
        roundActive = true
        print("[ESP] Timer reanudado -> Sincronizando roles...")
        syncFromServerData(true)
    end
end

--// HOOK DE JUGADORES
local function hookPlayer(player)
    if player == LocalPlayer or playerConnections[player] then
        return
    end

    local connections = {}
    playerConnections[player] = connections

    connections.characterAdded = player.CharacterAdded:Connect(function(character)
        task.wait(0.2)
        trackedPlayers[player] = { character = character }
        updatePlayer(player)
    end)

    connections.characterRemoving = player.CharacterRemoving:Connect(function(character)
        clearESP(character)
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
end

--// API PÚBLICA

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
        syncFromServerData(true)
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
    return roleCache.roles[name] or "Innocent"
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

function ESPModule:ClearCache()
    clearRoleCache("Manual")
    refreshAllVisualsInternal()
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

--// CONSTRUCTOR PARA UI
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

--// INICIALIZACIÓN
function ESPModule:Init()
    if isInitialized then
        return
    end

    isInitialized = true

    -- GunDrops existentes y nuevos
    for _, obj in ipairs(Workspace:GetDescendants()) do
        checkAndTrackGunDrop(obj)
    end
    table.insert(globalConnections, Workspace.DescendantAdded:Connect(checkAndTrackGunDrop))

    -- Jugadores existentes y nuevos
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

        playerConnections[player] = nil
        trackedPlayers[player] = nil
        roleCache.roles[player.Name] = nil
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

    -- Hook de Remotes de MM2
    task.spawn(function()
        local remotes = ReplicatedStorage:WaitForChild("Remotes", 10)
        gameplayFolder = remotes and remotes:WaitForChild("Gameplay", 10)

        if not gameplayFolder then
            warn("[ESP] No se encontró Remotes.Gameplay")
            return
        end

        getPlayerDataRemote = gameplayFolder:FindFirstChild("GetPlayerData")
            or ReplicatedStorage:FindFirstChild("GetPlayerData", true)

        -- Eventos de inicio / limpieza de ronda
        local resetEvents = {
            Fade = true,
            RoundStart = true,
            RoleSelect = true,
            ShowRoleSelect = true,
            ShowRoleSelectNew = true,
            RoundEndFade = true,
            GameOver = true,
        }

        local allEvents = {
            "Fade",
            "RoundStart",
            "RoleSelect",
            "ShowRoleSelect",
            "ShowRoleSelectNew",
            "PlayerDataChanged",
            "RoundEndFade",
            "GameOver",
        }

        for _, eventName in ipairs(allEvents) do
            local remote = gameplayFolder:FindFirstChild(eventName)
            if remote and remote:IsA("RemoteEvent") then
                local conn = remote.OnClientEvent:Connect(function(...)
                    local args = { ... }

                    -- Si termina la ronda, purgamos la caché
                    if eventName == "GameOver" or eventName == "RoundEndFade" then
                        roundActive = false
                        clearRoleCache(eventName)
                        refreshAllVisualsInternal()
                        return
                    end

                    -- Si empieza nueva ronda o selección de rol, limpiamos caché previa
                    if resetEvents[eventName] then
                        roundActive = true
                        clearRoleCache(eventName)
                    end

                    -- Fallback de 14s tras Fade si algún rol no llegó por evento
                    if eventName == "Fade" and activeOptions.SmartRound and inventoryFallbackEnabled then
                        fadeFallbackToken += 1
                        local token = fadeFallbackToken
                        task.delay(14, function()
                            if token == fadeFallbackToken and isInitialized and espEnabled then
                                if not syncFromServerData(true) then
                                    recoverUnknownRoles()
                                end
                                refreshAllVisualsInternal()
                            end
                        end)
                    end

                    local parsedAnyTable = false
                    for _, value in ipairs(args) do
                        if type(value) == "table" then
                            applyPlayerDataTable(value, resetEvents[eventName] == true)
                            parsedAnyTable = true
                        end
                    end

                    -- Si el evento no trajo la tabla directamente, pedimos snapshot al servidor
                    if not parsedAnyTable and resetEvents[eventName] then
                        task.delay(0.25, function()
                            syncFromServerData(true)
                        end)
                    end
                end)

                table.insert(globalConnections, conn)
            end
        end

        -- Sincronización inicial al ejecutar el script
        syncFromServerData(true)
    end)

    -- Loop principal de renderizado ESP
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

    -- Loop de Timer + Sincronización de respaldo + Inventario
    task.spawn(function()
        while isInitialized do
            checkRoundTimer()

            if roundActive then
                if os.clock() - roleCache.lastSync >= DEFAULT_CONFIG.SyncInterval then
                    syncFromServerData(true)
                end
                recoverUnknownRoles()
            end

            task.wait(DEFAULT_CONFIG.TimerInterval)
        end
    end)

    print("[ESP] Módulo V2 inicializado correctamente.")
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
    clearRoleCache("Destroy")

    timerInitialized = false
    lastTimerText = nil

    print("[ESP] Módulo destruido.")
end

return ESPModule