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
	dead     = Color3.fromRGB(130, 130, 130), -- Muerto (gris)
}

local ROLE_ALIASES = {
	innocent = "innocent",
	inocente = "innocent",
	murder   = "murder",
	murderer = "murder",
	asesino  = "murder",
	sheriff  = "sheriff",
	sherrif  = "sheriff",
	dead     = "dead",
	muerto   = "dead",
}

local DEFAULT_ROLE_EVENTS = {
	"Fade",
	"RoundStart",
	"RoleSelect",
	"ShowRoleSelect",
	"ShowRoleSelectNew",
	"GameOver",
}

local function normalizeRole(roleName)
	if type(roleName) ~= "string" then
		return nil
	end
	local lower = string.lower(roleName)
	return ROLE_ALIASES[lower] or lower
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
		dead     = DEFAULT_COLORS.dead,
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
	}

	self.OutlineTransparency = config.OutlineTransparency or 0
	self.FillTransparency = config.FillTransparency or 1

	self.PlayerRoles = {}
	self.Visuals = {}
	self.CharacterConns = {}
	self.EventConns = {}
	self.Running = false
	self.RoundLoopThread = nil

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

function esp:UpdatePlayerVisuals(player)
	if not player or player == LocalPlayer then
		return
	end

	local char = player.Character
	local roleKey = self.PlayerRoles[player.Name]
	local color = roleKey and self.Colors[roleKey] or nil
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
end

function esp:SetPlayerRole(playerName, roleName)
	local normalized = normalizeRole(roleName)
	if normalized then
		self.PlayerRoles[playerName] = normalized
	else
		self.PlayerRoles[playerName] = nil
	end

	local targetPlayer = Players:FindFirstChild(playerName)
	if targetPlayer then
		self:UpdatePlayerVisuals(targetPlayer)
	end
end

function esp:RefreshDeadRoles(force)
	local now = os.clock()
	if not force and (now - self.LastDeadRefreshTime) < 5 then
		return
	end

	self.LastDeadRefreshTime = now
	self.RoundActiveDetected = false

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

function esp:ExtractRolesFromTable(tbl)
	if type(tbl) ~= "table" then
		return
	end

	for key, val in pairs(tbl) do
		if type(key) == "string" and type(val) == "table" and val.Role ~= nil then
			local isDead = (val.Dead == true) or (val.Killed == true)
			self:SetPlayerRole(key, isDead and "dead" or val.Role)
		elseif type(val) == "table" and type(val.Player) == "string" and val.Role ~= nil then
			local isDead = (val.Dead == true) or (val.Killed == true)
			self:SetPlayerRole(val.Player, isDead and "dead" or val.Role)
		end
	end
end

function esp:LogEvent(eventName, ...)
	local totalArgs = select("#", ...)
	local args = table.pack(...)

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

		if type(value) == "table" then
			self:ExtractRolesFromTable(value)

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
				self:SetPlayerRole(LocalPlayer.Name, value)
			end
			if self.Options.Inspector then
				print("     Valor directo:", tostring(value))
			end
		end
	end

	if eventName == "RoundStart" then
		self.RoundActiveDetected = true
		self.StaleChecks = 0
	elseif eventName == "GameOver" then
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
						self.RoundActiveDetected = true
					else
						self.StaleChecks += 1

						local hasActiveRoles = next(self.PlayerRoles) ~= nil
						if self.StaleChecks >= 2 and (self.RoundActiveDetected or hasActiveRoles) then
							self:RefreshDeadRoles(false)
						end
					end
				end
			else
				if self.RoundActiveDetected then
					self.StaleChecks += 1
					if self.StaleChecks >= 2 then
						self:RefreshDeadRoles(false)
					end
				end
			end
		end
	end)
end

function esp:HookPlayer(player)
	if player == LocalPlayer then
		return
	end

	if self.CharacterConns[player] then
		self.CharacterConns[player]:Disconnect()
	end

	self.CharacterConns[player] = player.CharacterAdded:Connect(function()
		task.wait(0.1)
		self:UpdatePlayerVisuals(player)
	end)

	if player.Character then
		self:UpdatePlayerVisuals(player)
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
		if self.CharacterConns[player] then
			self.CharacterConns[player]:Disconnect()
			self.CharacterConns[player] = nil
		end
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

	for _, eventName in ipairs(self.EventsToInspect) do
		local remoteEvent = self.RemotesFolder:FindFirstChild(eventName)
		if remoteEvent and remoteEvent:IsA("RemoteEvent") then
			local conn = remoteEvent.OnClientEvent:Connect(function(...)
				self:LogEvent(eventName, ...)
			end)
			table.insert(self.EventConns, conn)
			if self.Options.Inspector then
				print(" > Escuchando: " .. eventName)
			end
		elseif self.Options.Inspector then
			warn(" > RemoteEvent no encontrado: " .. tostring(eventName))
		end
	end

	self:StartSmartRoundMonitor()
end

function esp:Stop()
	self.Running = false

	if self.RoundLoopThread then
		task.cancel(self.RoundLoopThread)
		self.RoundLoopThread = nil
	end

	for _, conn in ipairs(self.EventConns) do
		conn:Disconnect()
	end
	table.clear(self.EventConns)

	for _, conn in pairs(self.CharacterConns) do
		conn:Disconnect()
	end
	table.clear(self.CharacterConns)

	for player in pairs(self.Visuals) do
		self:DestroyPlayerVisuals(player)
	end

	table.clear(self.PlayerRoles)
	print("--- [esp] Detenido ---")
end

return esp