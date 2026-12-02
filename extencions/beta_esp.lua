local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer

local esp = {}
esp.__index = esp

local DEFAULT_COLORS = {
innocent = Color3.fromRGB(0, 255, 80),    -- Verde
murder   = Color3.fromRGB(255, 40, 40),    -- Rojo
sheriff  = Color3.fromRGB(40, 120, 255),  -- Azul
hero     = Color3.fromRGB(255, 170, 0),   -- Naranja / Dorado (Hero)
dead     = Color3.fromRGB(130, 130, 130), -- Muerto (gris)
gun      = Color3.fromRGB(255, 220, 0),   -- Gun (amarillo)
}

local ROLE_ALIASES = {
innocent = "innocent",
inocente = "innocent",
murder   = "murder",
murderer = "murder",
asesino  = "murder",
sheriff  = "sheriff",
sherrif  = "sheriff",
hero     = "hero",
heroe    = "hero",
dead     = "dead",
muerto   = "dead",
gun      = "gun",
}

local DEFAULT_ROLE_EVENTS = {
"Fade",
"RoundStart",
"RoleSelect",
"ShowRoleSelect",
"ShowRoleSelectNew",
"GameOver",
"UpdatePlayerData",
"PlayerDataChanged",
"RoundEnd",
"LobbyStart",
"MapLoaded",
}

local GUN_OBJECT_NAMES = {
GunDrop = true,
Gun = true,
Revolver = true,
Pistol = true,
}

local KNIFE_KEYWORDS = { "knife", "cuchillo", "blade", "dagger", "cleaver", "axe", "scythe" }
local GUN_KEYWORDS = { "gun", "gundrop", "revolver", "pistol", "sheriff", "raygun", "blaster" }

local FADE_TRUST_SECONDS = 20

local function normalizeRole(roleName)
if type(roleName) ~= "string" then
return nil
end
local lower = string.lower(roleName)
return ROLE_ALIASES[lower] or lower
end

local function containsKeyword(str, list)
if type(str) ~= "string" then
return false
end
local lower = string.lower(str)
for _, kw in ipairs(list) do
if string.find(lower, kw, 1, true) then
return true
end
end
return false
end

local function isGunToolOrDropName(name)
if type(name) ~= "string" then
return false
end
return GUN_OBJECT_NAMES[name] == true or containsKeyword(name, GUN_KEYWORDS)
end

local function isKnifeToolName(name)
if type(name) ~= "string" then
return false
end
return containsKeyword(name, KNIFE_KEYWORDS)
end

local function parseTimerNumbers(rawText)
if type(rawText) ~= "string" or rawText == "" then
return nil
end

local sum = 0
local foundAny = false

for numStr in string.gmatch(rawText, "%d+") do
	local n = tonumber(numStr)
	if n then
		sum += n
		foundAny = true
	end
end

return foundAny and sum or nil


end

local function isInsideWeaponDisplay(instance)
local current = instance
while current do
if type(current.Name) == "string" then
local lower = string.lower(current.Name)
if lower == "weapondisplay" or lower == "weapondisplays" or string.find(lower, "weapondisplay", 1, true) then
return true
end
end
current = current.Parent
end
return false
end

local function isPlayerCharacterDescendant(instance)
for _, player in ipairs(Players:GetPlayers()) do
if player.Character and instance:IsDescendantOf(player.Character) then
return true
end
end
return false
end

local function resolveGunAdornee(instance)
if not instance or not instance.Parent then
return nil
end
if isInsideWeaponDisplay(instance) then
return nil
end
if isPlayerCharacterDescendant(instance) then
return nil
end

if instance.Name == "GunDrop" or GUN_OBJECT_NAMES[instance.Name] or containsKeyword(instance.Name, GUN_KEYWORDS) then
	if instance:IsA("BasePart") or instance:IsA("Model") then
		return instance
	end
	if instance:IsA("Tool") then
		local handle = instance:FindFirstChild("Handle")
		if handle and handle:IsA("BasePart") then
			return handle
		end
		return instance
	end
end

if instance.Name == "Handle" and instance:IsA("BasePart") and instance.Parent and instance.Parent:IsA("Tool") then
	if isGunToolOrDropName(instance.Parent.Name) then
		return instance.Parent
	end
end

return nil


end

function esp.new(config)
config = config or {}

local self = setmetatable({}, esp)

self.RemotesFolder = config.RemotesFolder
	or ReplicatedStorage:WaitForChild("Remotes"):WaitForChild("Gameplay")
self.EventsToInspect = config.EventsToInspect or DEFAULT_ROLE_EVENTS

self.Colors = {
	innocent = DEFAULT_COLORS.innocent,
	murder   = DEFAULT_COLORS.murder,
	sheriff  = DEFAULT_COLORS.sheriff,
	hero     = DEFAULT_COLORS.hero,
	dead     = DEFAULT_COLORS.dead,
	gun      = DEFAULT_COLORS.gun,
}
if type(config.Colors) == "table" then
	self:SetColors(config.Colors)
end

local toggles = config.Options or {}
self.Options = {
	Outline    = toggles.Outline ~= false,
	Box        = toggles.Box == true,
	Tracer     = toggles.Tracer == true,
	Inspector  = toggles.Inspector ~= false,
	SmartRound = toggles.SmartRound ~= false,
	GunESP     = toggles.GunESP ~= false,
}

self.OutlineTransparency = config.OutlineTransparency or 0
self.FillTransparency = config.FillTransparency or 1
self.RoleFilter = nil

self.PlayerRoles = {}
self.Visuals = {}
self.GunVisuals = {}
self.PlayerConns = {}
self.EventConns = {}
self.HookedRemotes = {}
self.Running = false

self.RoundLoopThread = nil
self.FadeTrustThread = nil
self.LastFadeTime = 0
self.TrustingFade = false
self.InventoryFallbackActive = false
self.FadeSheriffName = nil

self.LastTimerValue = nil
self.StaleChecks = 0
self.LastDeadRefreshTime = 0
self.RoundActiveDetected = false

return self


end

function esp:SetColors(newColors)
if type(newColors) ~= "table" then
return
end

for roleKey, colorValue in pairs(newColors) do
	if typeof(colorValue) == "Color3" then
		local normalized = normalizeRole(roleKey) or string.lower(tostring(roleKey))
		self.Colors[normalized] = colorValue
	end
end

self:RefreshAllVisuals()


end

function esp:SetOption(optionName, enabled)
if self.Options[optionName] == nil then
warn("[esp] Opción desconocida: " .. tostring(optionName))
return
end
self.Options[optionName] = (enabled == true)
self:RefreshAllVisuals()
end

function esp:ToggleOption(optionName)
if self.Options[optionName] == nil then
return nil
end
self.Options[optionName] = not self.Options[optionName]
self:RefreshAllVisuals()
return self.Options[optionName]
end

function esp:IsRoleAllowed(roleKey)
if not roleKey then
return false
end
if type(self.RoleFilter) ~= "table" then
return true
end
return self.RoleFilter[string.lower(tostring(roleKey))] == true
end

function esp:role(target)
if target == nil or (type(target) == "string" and string.lower(target) == "all") then
local snapshot = {}
for playerName, roleKey in pairs(self.PlayerRoles) do
snapshot[playerName] = roleKey
end
return snapshot
end

local name = typeof(target) == "Instance" and target.Name or tostring(target)
return self.PlayerRoles[name]


end

function esp:GetLocalFeetAttachment()
local char = LocalPlayer and LocalPlayer.Character
local root = char and (char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Torso") or char:FindFirstChild("UpperTorso"))
if not root then
return nil
end

local feetAtt = root:FindFirstChild("espFeetAttachment")
if not feetAtt then
	feetAtt = Instance.new("Attachment")
	feetAtt.Name = "espFeetAttachment"
	feetAtt.Parent = root
end

local hipHeight = 3
local hum = char:FindFirstChildOfClass("Humanoid")
if hum and hum.HipHeight > 0 then
	hipHeight = hum.HipHeight + (root.Size.Y * 0.5)
end

feetAtt.Position = Vector3.new(0, -hipHeight, 0)
return feetAtt


end

function esp:EnsurePlayerVisualEntry(player)
if self.Visuals[player] then
return self.Visuals[player]
end

local highlight = Instance.new("Highlight")
highlight.Name = "espRoleOutlineHighlight"
highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
highlight.Enabled = false

local box = Instance.new("SelectionBox")
box.Name = "espRoleBodyBox"
box.LineThickness = 0.04
box.SurfaceTransparency = 0.85
box.Visible = false

local att0 = Instance.new("Attachment")
att0.Name = "espRoleTorsoAttachment"

local beam = Instance.new("Beam")
beam.Name = "espRoleTracerBeam"
beam.Width0 = 0.08
beam.Width1 = 0.08
beam.FaceCamera = true
beam.Attachment0 = att0
beam.Enabled = false

local entry = {
	Highlight = highlight,
	Box = box,
	TorsoAttachment = att0,
	Beam = beam,
}

self.Visuals[player] = entry
return entry


end

function esp:DestroyPlayerVisuals(player)
local entry = self.Visuals[player]
if not entry then
return
end

if entry.Highlight then entry.Highlight:Destroy() end
if entry.Box then entry.Box:Destroy() end
if entry.TorsoAttachment then entry.TorsoAttachment:Destroy() end
if entry.Beam then entry.Beam:Destroy() end

self.Visuals[player] = nil


end

function esp:EnsureGunVisualEntry(adornee)
if self.GunVisuals[adornee] then
return self.GunVisuals[adornee]
end

local highlight = Instance.new("Highlight")
highlight.Name = "espGunOutlineHighlight"
highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
highlight.Enabled = false

self.GunVisuals[adornee] = { Highlight = highlight }
return self.GunVisuals[adornee]


end

function esp:DestroyGunVisual(adornee)
local entry = self.GunVisuals[adornee]
if not entry then
return
end
if entry.Highlight then
entry.Highlight:Destroy()
end
self.GunVisuals[adornee] = nil
end

function esp:UpdateGunVisual(adornee)
local entry = self.GunVisuals[adornee]
if not entry then
return
end

local gunColor = self.Colors.gun or DEFAULT_COLORS.gun
local shouldShow = self.Running
	and self.Options.GunESP
	and self:IsRoleAllowed("gun")
	and adornee
	and adornee.Parent ~= nil
	and not isInsideWeaponDisplay(adornee)
	and not isPlayerCharacterDescendant(adornee)

if shouldShow then
	entry.Highlight.Adornee = adornee
	entry.Highlight.Parent = adornee
	entry.Highlight.OutlineColor = gunColor
	entry.Highlight.FillColor = gunColor
	entry.Highlight.OutlineTransparency = self.OutlineTransparency
	entry.Highlight.FillTransparency = self.FillTransparency
	entry.Highlight.Enabled = true
else
	entry.Highlight.Enabled = false
	entry.Highlight.Adornee = nil
end


end

function esp:ScanAndTrackGun(instance)
local adornee = resolveGunAdornee(instance)
if not adornee then
return
end
self:EnsureGunVisualEntry(adornee)
self:UpdateGunVisual(adornee)
end

function esp:RefreshAllGunVisuals()
for adornee in pairs(self.GunVisuals) do
if not adornee or not adornee.Parent or isInsideWeaponDisplay(adornee) or isPlayerCharacterDescendant(adornee) then
self:DestroyGunVisual(adornee)
else
self:UpdateGunVisual(adornee)
end
end

if self.Running and self.Options.GunESP and self:IsRoleAllowed("gun") then
	for _, desc in ipairs(Workspace:GetDescendants()) do
		self:ScanAndTrackGun(desc)
	end
end


end

function esp:UpdatePlayerVisuals(player)
if not player or player == LocalPlayer then
return
end

local char = player.Character
local roleKey = self.PlayerRoles[player.Name]
local allowed = self.Running and self:IsRoleAllowed(roleKey)
local color = (allowed and roleKey and self.Colors[roleKey]) or nil
local entry = self:EnsurePlayerVisualEntry(player)

local rootOrTorso = char and (
	char:FindFirstChild("UpperTorso")
	or char:FindFirstChild("Torso")
	or char:FindFirstChild("HumanoidRootPart")
)

if char and color and self.Options.Outline then
	entry.Highlight.Adornee = char
	entry.Highlight.Parent = char
	entry.Highlight.OutlineColor = color
	entry.Highlight.FillColor = color
	entry.Highlight.OutlineTransparency = self.OutlineTransparency
	entry.Highlight.FillTransparency = self.FillTransparency
	entry.Highlight.Enabled = true
else
	entry.Highlight.Enabled = false
	entry.Highlight.Adornee = nil
end

if char and color and self.Options.Box then
	entry.Box.Adornee = char
	entry.Box.Parent = char
	entry.Box.Color3 = color
	entry.Box.SurfaceColor3 = color
	entry.Box.Visible = true
else
	entry.Box.Visible = false
	entry.Box.Adornee = nil
end

local localFeetAtt = self.Options.Tracer and self:GetLocalFeetAttachment() or nil
if rootOrTorso and color and self.Options.Tracer and localFeetAtt then
	entry.TorsoAttachment.Parent = rootOrTorso
	entry.TorsoAttachment.Position = Vector3.zero
	entry.Beam.Parent = rootOrTorso
	entry.Beam.Attachment0 = entry.TorsoAttachment
	entry.Beam.Attachment1 = localFeetAtt
	entry.Beam.Color = ColorSequence.new(color)
	entry.Beam.Enabled = true
else
	entry.Beam.Enabled = false
	entry.Beam.Attachment1 = nil
end


end

function esp:RefreshAllVisuals()
for _, player in ipairs(Players:GetPlayers()) do
if player ~= LocalPlayer then
self:UpdatePlayerVisuals(player)
end
end
self:RefreshAllGunVisuals()
end

function esp:SetPlayerRole(playerName, roleName, fromFade)
if type(playerName) ~= "string" or playerName == "" then
return
end

local normalized = normalizeRole(roleName)
local currentRole = self.PlayerRoles[playerName]

if not fromFade and self.TrustingFade and normalized == "innocent" and currentRole and currentRole ~= "dead" then
	return
end

self.PlayerRoles[playerName] = normalized

local targetPlayer = Players:FindFirstChild(playerName)
if targetPlayer then
	self:UpdatePlayerVisuals(targetPlayer)
end


end

function esp:AssignGunHolderRole(playerName)
if not playerName or playerName == "" then
return
end

if self.FadeSheriffName and self.FadeSheriffName ~= "" and playerName ~= self.FadeSheriffName then
	self:SetPlayerRole(playerName, "hero", false)
else
	if not self.FadeSheriffName then
		self.FadeSheriffName = playerName
	end
	if self.PlayerRoles[playerName] ~= "hero" then
		self:SetPlayerRole(playerName, "sheriff", false)
	end
end


end

function esp:InspectPlayerInventory(player, allowDefaultInnocent)
if not player or player == LocalPlayer then
return
end

local hum = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
if hum and hum.Health <= 0 then
	self:SetPlayerRole(player.Name, "dead", false)
	return
end

local foundGun = false
local foundKnife = false

local function checkContainer(container)
	if not container then
		return
	end
	for _, item in ipairs(container:GetChildren()) do
		if item:IsA("Tool") then
			if isGunToolOrDropName(item.Name) then
				foundGun = true
			elseif isKnifeToolName(item.Name) then
				foundKnife = true
			end
		end
	end
end

checkContainer(player:FindFirstChildOfClass("Backpack"))
checkContainer(player.Character)

if foundGun then
	self:AssignGunHolderRole(player.Name)
elseif foundKnife then
	self:SetPlayerRole(player.Name, "murder", false)
elseif allowDefaultInnocent and not self.TrustingFade and self.RoundActiveDetected and not self.PlayerRoles[player.Name] then
	self:SetPlayerRole(player.Name, "innocent", false)
end


end

function esp:RunInventoryFallbackPass(allowDefaultInnocent)
for _, player in ipairs(Players:GetPlayers()) do
if player ~= LocalPlayer then
self:InspectPlayerInventory(player, allowDefaultInnocent)
end
end
end

function esp:StartFadeTrustAndInventoryCycle()
if self.FadeTrustThread then
task.cancel(self.FadeTrustThread)
self.FadeTrustThread = nil
end

self.LastFadeTime = os.clock()
self.TrustingFade = true
self.InventoryFallbackActive = false

self.FadeTrustThread = task.spawn(function()
	task.wait(FADE_TRUST_SECONDS)
	if not self.Running then
		return
	end

	self.TrustingFade = false
	self.RoundActiveDetected = true
	self.InventoryFallbackActive = true

	if self.Options.Inspector then
		print(string.format("[esp] Pasaron %ds de Fade -> Confiando en inventario", FADE_TRUST_SECONDS))
	end

	while self.Running and self.InventoryFallbackActive do
		self:RunInventoryFallbackPass(true)
		task.wait(0.6)
	end
end)


end

function esp:RefreshDeadRoles(force)
local now = os.clock()
if not force and (now - self.LastDeadRefreshTime) < 5 then
return
end

self.LastDeadRefreshTime = now
self.RoundActiveDetected = false
self.TrustingFade = false
self.InventoryFallbackActive = false

for _, player in ipairs(Players:GetPlayers()) do
	if player ~= LocalPlayer then
		self.PlayerRoles[player.Name] = "dead"
		self:UpdatePlayerVisuals(player)
	end
end


end

function esp:ClearRoles()
table.clear(self.PlayerRoles)
for player in pairs(self.Visuals) do
self:UpdatePlayerVisuals(player)
end
end

function esp:ExtractFadeSheriffFromValue(val)
if type(val) == "string" then
local p = Players:FindFirstChild(val)
if p then
self.FadeSheriffName = p.Name
self:SetPlayerRole(p.Name, "sheriff", true)
end
elseif typeof(val) == "Instance" and val:IsA("Player") then
self.FadeSheriffName = val.Name
self:SetPlayerRole(val.Name, "sheriff", true)
elseif type(val) == "table" then
for k, v in pairs(val) do
if type(k) == "string" and string.find(string.lower(k), "sheriff", 1, true) then
if type(v) == "string" then
self.FadeSheriffName = v
self:SetPlayerRole(v, "sheriff", true)
elseif typeof(v) == "Instance" and v:IsA("Player") then
self.FadeSheriffName = v.Name
self:SetPlayerRole(v.Name, "sheriff", true)
end
elseif type(v) == "table" and v.Role and string.lower(tostring(v.Role)) == "sheriff" then
local pName = (type(k) == "string" and k) or (type(v.Player) == "string" and v.Player)
if pName then
self.FadeSheriffName = pName
self:SetPlayerRole(pName, "sheriff", true)
end
end
end
end
end

function esp:ExtractRolesFromTable(tbl, eventName)
if type(tbl) ~= "table" then
return
end

local isFade = (eventName == "Fade")

for key, val in pairs(tbl) do
	if type(key) == "string" and type(val) == "table" and val.Role ~= nil then
		local isDead = (val.Dead == true) or (val.Killed == true)
		local role = isDead and "dead" or val.Role
		if isFade and normalizeRole(role) == "sheriff" then
			self.FadeSheriffName = key
		end
		self:SetPlayerRole(key, role, isFade)
	elseif type(val) == "table" and type(val.Player) == "string" and val.Role ~= nil then
		local isDead = (val.Dead == true) or (val.Killed == true)
		local role = isDead and "dead" or val.Role
		if isFade and normalizeRole(role) == "sheriff" then
			self.FadeSheriffName = val.Player
		end
		self:SetPlayerRole(val.Player, role, isFade)
	elseif type(key) == "string" and type(val) == "string" and Players:FindFirstChild(key) then
		if isFade and normalizeRole(val) == "sheriff" then
			self.FadeSheriffName = key
		end
		self:SetPlayerRole(key, val, isFade)
	end
end


end

function esp:LogEvent(eventName, ...)
local totalArgs = select("#", ...)
local args = table.pack(...)

if eventName == "Fade" then
	self.FadeSheriffName = nil
	self:StartFadeTrustAndInventoryCycle()
end

if self.Options.Inspector then
	print("\n========================================")
	print("[EVENTO DETECTADO]: " .. eventName)
	print("Total de argumentos recibidos:", totalArgs)
end

for index = 1, totalArgs do
	local value = args[index]

	if self.Options.Inspector then
		print(string.format("  -> Arg [%d] | Tipo: %s", index, type(value)))
	end

	if eventName == "Fade" then
		self:ExtractFadeSheriffFromValue(value)
	end

	if type(value) == "table" then
		self:ExtractRolesFromTable(value, eventName)

		if self.Options.Inspector then
			print("     --- Contenido de la Tabla (Arg " .. index .. ") ---")
			for k, v in pairs(value) do
				print(string.format("     [%s] = %s (%s)", tostring(k), tostring(v), type(v)))
				if type(v) == "table" then
					for subK, subV in pairs(v) do
						print(string.format("         -> [%s] = %s (%s)", tostring(subK), tostring(subV), type(subV)))
					end
				end
			end
			print("     -------------------------------------------")
		end
	else
		if eventName == "RoleSelect" and index == 1 and type(value) == "string" and LocalPlayer then
			self:SetPlayerRole(LocalPlayer.Name, value, false)
		end
		if self.Options.Inspector then
			print("     Valor directo:", tostring(value))
		end
	end
end

if eventName == "RoundStart" or eventName == "MapLoaded" then
	self.RoundActiveDetected = true
	self.StaleChecks = 0
	if not self.TrustingFade then
		self.InventoryFallbackActive = true
		self:RunInventoryFallbackPass(true)
	end
elseif eventName == "GameOver" or eventName == "RoundEnd" or eventName == "LobbyStart" then
	self:RefreshDeadRoles(false)
end

if self.Options.Inspector then
	print("========================================\n")
end


end

function esp:StartSmartRoundMonitor()
if self.RoundLoopThread then
task.cancel(self.RoundLoopThread)
end

self.RoundLoopThread = task.spawn(function()
	while self.Running do
		task.wait(2)
		if not self.Running or not self.Options.SmartRound then
			continue
		end

		if self.TrustingFade then
			continue
		end

		local part = Workspace:FindFirstChild("RoundTimerPart")
		local surfaceGui = part and part:FindFirstChild("SurfaceGui")
		local timerLabel = surfaceGui and surfaceGui:FindFirstChild("Timer")

		if timerLabel and timerLabel:IsA("TextLabel") then
			local currentVal = parseTimerNumbers(timerLabel.Text)

			if currentVal ~= nil then
				if self.LastTimerValue == nil then
					self.LastTimerValue = currentVal
					self.StaleChecks = 0
				elseif currentVal ~= self.LastTimerValue then
					self.LastTimerValue = currentVal
					self.StaleChecks = 0
					if not self.RoundActiveDetected then
						self.RoundActiveDetected = true
						self.InventoryFallbackActive = true
						self:RunInventoryFallbackPass(true)
					end
				else
					self.StaleChecks += 1
					local hasActiveRoles = next(self.PlayerRoles) ~= nil
					if self.StaleChecks >= 4 and (self.RoundActiveDetected or hasActiveRoles) then
						self:RefreshDeadRoles(false)
					end
				end
			end
		end
	end
end)


end

function esp:HookRemoteEvent(remoteEvent)
if not remoteEvent or not remoteEvent:IsA("RemoteEvent") then
return
end
if self.HookedRemotes[remoteEvent] then
return
end

self.HookedRemotes[remoteEvent] = true
local eventName = remoteEvent.Name
local conn = remoteEvent.OnClientEvent:Connect(function(...)
	self:LogEvent(eventName, ...)
end)
table.insert(self.EventConns, conn)

if self.Options.Inspector then
	print(" > Escuchando RemoteEvent: " .. eventName)
end


end

function esp:HookPlayerContainer(player, container)
if not container then
return
end

local addedConn = container.ChildAdded:Connect(function(child)
	if self.Running and child:IsA("Tool") then
		self:InspectPlayerInventory(player, false)
	end
end)

local removedConn = container.ChildRemoved:Connect(function(child)
	if self.Running and child:IsA("Tool") then
		self:InspectPlayerInventory(player, false)
	end
end)

table.insert(self.PlayerConns[player], addedConn)
table.insert(self.PlayerConns[player], removedConn)


end

function esp:HookCharacter(player, char)
if not char then
return
end

self:HookPlayerContainer(player, char)

local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
if hum and hum:IsA("Humanoid") then
	table.insert(self.PlayerConns[player], hum.Died:Connect(function()
		if self.Running then
			self:SetPlayerRole(player.Name, "dead", false)
		end
	end))
end

self:InspectPlayerInventory(player, false)
self:UpdatePlayerVisuals(player)


end

function esp:UnhookPlayer(player)
local conns = self.PlayerConns[player]
if conns then
for _, conn in ipairs(conns) do
conn:Disconnect()
end
self.PlayerConns[player] = nil
end
end

function esp:HookPlayer(player)
if player == LocalPlayer then
return
end

self:UnhookPlayer(player)
self.PlayerConns[player] = {}

local backpack = player:FindFirstChildOfClass("Backpack")
if backpack then
	self:HookPlayerContainer(player, backpack)
end

table.insert(self.PlayerConns[player], player.ChildAdded:Connect(function(child)
	if self.Running and child:IsA("Backpack") then
		self:HookPlayerContainer(player, child)
	end
end))

table.insert(self.PlayerConns[player], player.CharacterAdded:Connect(function(char)
	task.wait(0.1)
	if self.Running then
		self:HookCharacter(player, char)
	end
end))

if player.Character then
	self:HookCharacter(player, player.Character)
end


end

function esp:Start()
if self.Running then
return
end
self.Running = true

print("--- [esp] Iniciado ---")

for _, player in ipairs(Players:GetPlayers()) do
	self:HookPlayer(player)
end

table.insert(self.EventConns, Players.PlayerAdded:Connect(function(player)
	self:HookPlayer(player)
end))

table.insert(self.EventConns, Players.PlayerRemoving:Connect(function(player)
	self:UnhookPlayer(player)
	self:DestroyPlayerVisuals(player)
	self.PlayerRoles[player.Name] = nil
end))

if LocalPlayer then
	table.insert(self.EventConns, LocalPlayer.CharacterAdded:Connect(function()
		task.wait(0.15)
		if self.Options.Tracer then
			self:RefreshAllVisuals()
		end
	end))
end

table.insert(self.EventConns, Workspace.DescendantAdded:Connect(function(desc)
	if self.Running and self.Options.GunESP then
		self:ScanAndTrackGun(desc)
	end
end))

table.insert(self.EventConns, Workspace.DescendantRemoving:Connect(function(desc)
	if self.GunVisuals[desc] then
		self:DestroyGunVisual(desc)
	elseif desc.Parent and self.GunVisuals[desc.Parent] then
		self:DestroyGunVisual(desc.Parent)
	end
end))

local wantedSet = {}
for _, eventName in ipairs(self.EventsToInspect) do
	wantedSet[eventName] = true
	local remoteEvent = self.RemotesFolder:FindFirstChild(eventName)
	if remoteEvent and remoteEvent:IsA("RemoteEvent") then
		self:HookRemoteEvent(remoteEvent)
	elseif self.Options.Inspector then
		warn(" > RemoteEvent no encontrado: " .. tostring(eventName))
	end
end

table.insert(self.EventConns, self.RemotesFolder.ChildAdded:Connect(function(child)
	if self.Running and child:IsA("RemoteEvent") and wantedSet[child.Name] then
		self:HookRemoteEvent(child)
	end
end))

self:RefreshAllGunVisuals()
self:StartSmartRoundMonitor()


end

function esp:Stop()
self.Running = false
self.TrustingFade = false
self.InventoryFallbackActive = false

if self.RoundLoopThread then
	task.cancel(self.RoundLoopThread)
	self.RoundLoopThread = nil
end

if self.FadeTrustThread then
	task.cancel(self.FadeTrustThread)
	self.FadeTrustThread = nil
end

for _, conn in ipairs(self.EventConns) do
	conn:Disconnect()
end
table.clear(self.EventConns)
table.clear(self.HookedRemotes)

for player in pairs(self.PlayerConns) do
	self:UnhookPlayer(player)
end

for player in pairs(self.Visuals) do
	self:DestroyPlayerVisuals(player)
end

for adornee in pairs(self.GunVisuals) do
	self:DestroyGunVisual(adornee)
end

table.clear(self.PlayerRoles)
self.FadeSheriffName = nil
print("--- [esp] Detenido ---")


end

return esp

--[[
## 1. Roles y Objetivos Soportados

| Clave | Descripción | Color por defecto |
| :--- | :--- | :--- |
| `innocent` | Jugador inocente activo en la ronda | Verde `RGB(0, 255, 80)` |
| `murder` | Asesino (portador del cuchillo) | Rojo `RGB(255, 40, 40)` |
| `sheriff` | Sheriff inicial reportado por `Fade` o primer portador del arma | Azul `RGB(40, 120, 255)` |
| `hero` | Jugador distinto al Sheriff de `Fade` que recoge o porta la `Gun` | Naranja/Dorado `RGB(255, 170, 0)` |
| `dead` | Jugador eliminado o fuera de ronda | Gris `RGB(130, 130, 130)` |
| `gun` | Arma caída en el mapa (`GunDrop` / `Tool`) | Amarillo `RGB(255, 220, 0)` |

---

## 2. Lógica de Detección y Ciclo de Confianza

### A. Eventos Remotos Escuchados
El módulo se conecta a `ReplicatedStorage.Remotes.Gameplay` (o la carpeta indicada en `RemotesFolder`) y escucha:
* **Eventos principales:** `Fade`, `RoundStart`, `RoleSelect`, `ShowRoleSelect`, `ShowRoleSelectNew`, `GameOver`.
* **Eventos auxiliares:** `UpdatePlayerData`, `PlayerDataChanged`, `RoundEnd`, `LobbyStart`, `MapLoaded`.
* También engancha automáticamente cualquier `RemoteEvent` nuevo de esa lista que se cree dinámicamente (`ChildAdded`).

### B. Regla de Confianza: `Fade` (20s) -> Inventario
1. **Fase 1 — Confianza en `Fade` (0s a 20s):**
   * Al dispararse `Fade`, se extraen los roles y se guarda el nombre del Sheriff inicial (`FadeSheriffName`).
   * Durante los primeros **20 segundos**, el módulo protege los roles asignados por `Fade` para evitar que se pierdan antes de que comience la acción o que el monitor de temporizador los reinicie prematuramente.
2. **Fase 2 — Respaldo por Inventario (después de 20s):**
   * Transcurridos los 20 segundos (o al confirmarse `RoundStart` / cambio en `RoundTimerPart`), se activa el escaneo continuo cada `0.6s` más listeners instantáneos (`ChildAdded` / `ChildRemoved`) en `Backpack` y `Character`.
   * Si un jugador tiene una `Tool` de cuchillo, se asigna `murder`.
   * Si un jugador tiene una `Tool` de arma (`Gun`), se asigna `sheriff` o `hero`.

### C. Detección de `Hero`
* Si el evento `Fade` indicó un Sheriff (`FadeSheriffName`) y más adelante **otro jugador diferente** obtiene o recoge la `Gun`, el módulo lo clasifica automáticamente como **`hero`**.

### D. Detección de `GunDrop` y Exclusión de `WeaponDisplays`
* Busca en `Workspace` instancias llamadas `GunDrop` (o herramientas de arma sueltas en el mapa) y les aplica un `Highlight`.
* **Filtro de exclusión:** Cualquier instancia ubicada dentro de `WeaponDisplay` o `WeaponDisplays` (por ejemplo `Workspace.WeaponDisplays.GunDisplay`) es ignorada y nunca se marca como arma válida.

---

## 3. API y Métodos Públicos

### Inicialización
```lua
local espInstance = ESPModule.new({
	Options = {
		Outline    = true,
		Box        = false,
		Tracer     = false,
		Inspector  = true,
		SmartRound = true,
		GunESP     = true,
	},
	OutlineTransparency = 0,
	FillTransparency = 1,
})


Métodos Principales

espInstance:Start() — Inicia listeners de jugadores, eventos remotos, detección de GunDrop y monitor de ronda.

espInstance:Stop() — Detiene todos los hilos, desconecta eventos y destruye todos los objetos visuales (Highlight, SelectionBox, Beam).

espInstance:SetOption(optionName, enabled) — Activa o desactiva una opción (Outline, Box, Tracer, Inspector, SmartRound, GunESP) y refresca los visuales.

espInstance:ToggleOption(optionName) — Invierte el estado booleano de una opción.

espInstance:SetColors(colorTable) — Actualiza colores por clave (innocent, murder, sheriff, hero, dead, gun).

espInstance:RefreshAllVisuals() — Fuerza el redibujado de todos los jugadores y armas en el mapa según RoleFilter.

espInstance:role(target) — Devuelve el rol actual de un jugador (por nombre o instancia Player), o una tabla con todos los roles si se pasa nil o "all".

Propiedades Configurables en Tiempo Real

espInstance.RoleFilter — Tabla diccionario en minúsculas con los objetivos permitidos (ej. { murder = true, sheriff = true, hero = true, gun = true }). Si es nil, se muestran todos.

espInstance.OutlineTransparency — Transparencia del borde del Highlight (0 a 1).

espInstance.FillTransparency — Transparencia del relleno del Highlight (0 a 1).

--]]
