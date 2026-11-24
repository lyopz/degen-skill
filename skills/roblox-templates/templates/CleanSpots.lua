-- CleanSpots.lua — server-owned "scrub the dirt" kit for cleaning sims: hold click/touch on a `Dirt`-tagged part,
--                  it fades as it is scrubbed, pays out when clean, respawns later. Core loop of Clean The Ballpit!,
--                  SQUISHY! Deep Clean ASMR, Clean the Moon (cleaning sims rising Nov 2026, roblox-design maps.md).
-- version: 1
-- use: ModuleScript in ReplicatedStorage. local CleanSpots = require(game.ReplicatedStorage.CleanSpots)
--   In Studio: tag each dirt part `Dirt` (CollectionService). Make it a thin non-colliding part (CanCollide off,
--   CanQuery ON, Anchored) sitting ~0.05 studs above the surface, with a Decal/SurfaceAppearance for the grime.
--   Optional attributes on the part:
--     HP       (number, default 5)   scrub hits to clean it (each hit removes `power`)
--     Reward   (number, default 1)   paid when clean, split between everyone who scrubbed it (finisher gets the remainder)
--     Respawn  (number, default 30)  seconds until it gets dirty again (0 = never)
--     Requires (number, default 0)   minimum tool power (better sponge/hose unlocks tougher grime)
--   SERVER (Script):
--     CleanSpots.StartServer({
--         reward   = function(player, amount, part) Data.Get(player).Coins += amount end, -- must not yield
--         getPower = function(player) return Data.Get(player).SpongePower or 1 end,      -- optional, nil = not loaded
--         reach = 14,            -- studs from HumanoidRootPart to the part's surface (server-checked)
--         scrubsPerSecond = 8,   -- accepted scrub hits per player per second (token bucket)
--         onCleaned = function(part, payouts) end,  -- optional: payouts = { [player] = amount }
--     })
--   CLIENT (one LocalScript in StarterPlayerScripts):
--     CleanSpots.StartClient({
--         onScrub   = function(part, hitPos) end,              -- optional: your own bubbles/squish sound (palette in here)
--         onCleaned = function(part, amount) end,              -- optional: "+amount" pop, ButtonFeel punch on the coin label
--         bubbleColor = Color3.fromRGB(235, 248, 255),         -- default bubbles if onScrub is not given
--         maxDistance = 40,                                    -- ray length from the camera
--     })
--   Either side: CleanSpots.Progress(container) --> cleaned, total, fraction  (for "Room 73% clean" bars; reads attributes)
--
-- Rules it follows (roblox-dev §2): the server owns HP, reward and respawn; the client only says "I scrubbed this part".
-- Server checks tag, distance to the part's box (not its centre, so big floor stains work), Requires, and rate. Rewards
-- go through your data layer callback; the module never touches DataStores. Fading is client-side
-- (LocalTransparencyModifier on the part + its Decals/Textures), driven by the replicated `DirtLeft` attribute.
-- note: written from the engine docs, not yet run in Studio — play-test mouse + touch, two players on one spot,
--       respawn, and a spot behind a wall (the server reach check is the guard there).
-- source: own code (CollectionService, Camera:ViewportPointToRay/ScreenPointToRay, BasePart.LocalTransparencyModifier)
-- changelog: v1 2026-11-24 first version

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")

local CleanSpots = {}

local TAG = "Dirt"
local LEFT_ATTR = "DirtLeft" -- 0..1, replicated: 1 = fully dirty, 0 = clean
local HP_ATTR = "DirtHP"     -- current HP (server writes)

local function remote(name)
	local folder = ReplicatedStorage:FindFirstChild("Remotes")
	if not folder then
		if RunService:IsClient() then
			folder = ReplicatedStorage:WaitForChild("Remotes")
		else
			folder = Instance.new("Folder")
			folder.Name = "Remotes"
			folder.Parent = ReplicatedStorage
		end
	end
	local r = folder:FindFirstChild(name)
	if not r then
		if RunService:IsClient() then
			return folder:WaitForChild(name)
		end
		r = Instance.new("RemoteEvent")
		r.Name = name
		r.Parent = folder
	end
	return r
end

local function attr(part, name, default)
	local v = part:GetAttribute(name)
	return typeof(v) == "number" and v or default
end

function CleanSpots.Progress(container)
	local cleaned, total = 0, 0
	for _, part in CollectionService:GetTagged(TAG) do
		if not container or part:IsDescendantOf(container) then
			total += 1
			if (part:GetAttribute(LEFT_ATTR) or 1) <= 0 then
				cleaned += 1
			end
		end
	end
	return cleaned, total, total > 0 and cleaned / total or 1
end

------------------------------------------------------------------ server
function CleanSpots.StartServer(cfg)
	assert(RunService:IsServer(), "CleanSpots.StartServer runs on the server")
	assert(type(cfg) == "table" and type(cfg.reward) == "function", "CleanSpots: cfg.reward(player, amount, part) is required")
	local reach = cfg.reach or 14
	local rate = cfg.scrubsPerSecond or 8

	local scrubRemote = remote("CleanScrub")
	local hitRemote = remote("CleanHit")

	local spots = {}   -- [part] = { hp, maxHp, contrib = {[player]=hp}, gen }
	local buckets = {} -- [player] = { tokens, t }

	local function reset(part)
		local maxHp = math.max(attr(part, "HP", 5), 0.001)
		local s = spots[part]
		if s then
			s.hp, s.maxHp, s.contrib, s.gen = maxHp, maxHp, {}, s.gen + 1
		else
			spots[part] = { hp = maxHp, maxHp = maxHp, contrib = {}, gen = 0 }
		end
		part:SetAttribute(HP_ATTR, maxHp)
		part:SetAttribute(LEFT_ATTR, 1)
	end

	local function add(part)
		if part:IsA("BasePart") then
			reset(part)
		end
	end
	for _, p in CollectionService:GetTagged(TAG) do add(p) end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(add)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(function(p) spots[p] = nil end)

	local function allow(player)
		local now = os.clock()
		local b = buckets[player]
		if not b then
			b = { tokens = rate, t = now }
			buckets[player] = b
		end
		b.tokens = math.min(rate, b.tokens + (now - b.t) * rate)
		b.t = now
		if b.tokens < 1 then return false end
		b.tokens -= 1
		return true
	end

	-- distance from a point to the part's box (works for long floor stains)
	local function boxDistance(part, pos)
		local rel = part.CFrame:PointToObjectSpace(pos)
		local h = part.Size / 2
		local clamped = Vector3.new(math.clamp(rel.X, -h.X, h.X), math.clamp(rel.Y, -h.Y, h.Y), math.clamp(rel.Z, -h.Z, h.Z))
		return (rel - clamped).Magnitude
	end

	local function finish(part, s)
		local reward = attr(part, "Reward", 1)
		local payouts, paid = {}, 0
		local finisher = s.lastPlayer
		for player, done in s.contrib do
			if player.Parent == Players then
				local amount = math.floor(reward * math.min(done, s.maxHp) / s.maxHp)
				if amount > 0 then
					payouts[player] = amount
					paid += amount
				end
			end
		end
		if finisher and finisher.Parent == Players and reward - paid > 0 then
			payouts[finisher] = (payouts[finisher] or 0) + (reward - paid)
		end
		for player, amount in payouts do
			local ok, err = pcall(cfg.reward, player, amount, part)
			if not ok then warn("CleanSpots reward failed:", err) end
			hitRemote:FireClient(player, part, 0, amount)
		end
		if cfg.onCleaned then task.spawn(cfg.onCleaned, part, payouts) end

		local respawn = attr(part, "Respawn", 30)
		if respawn > 0 then
			local gen = s.gen
			task.delay(respawn, function()
				if spots[part] == s and s.gen == gen and part.Parent then
					reset(part)
				end
			end)
		end
	end

	scrubRemote.OnServerEvent:Connect(function(player, part)
		if typeof(part) ~= "Instance" or not part:IsA("BasePart") then return end
		local s = spots[part]
		if not s or s.hp <= 0 or not part:IsDescendantOf(workspace) then return end
		if not allow(player) then return end
		local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		if not root or boxDistance(part, root.Position) > reach then return end
		local power = 1
		if cfg.getPower then
			local ok, p = pcall(cfg.getPower, player)
			if not ok or type(p) ~= "number" then return end -- data not loaded yet
			power = p
		end
		if power < attr(part, "Requires", 0) then
			hitRemote:FireClient(player, part, s.hp / s.maxHp, nil, "locked")
			return
		end
		local done = math.min(power, s.hp)
		s.hp -= done
		s.contrib[player] = (s.contrib[player] or 0) + done
		s.lastPlayer = player
		local left = math.max(s.hp / s.maxHp, 0)
		part:SetAttribute(HP_ATTR, s.hp)
		part:SetAttribute(LEFT_ATTR, left)
		if s.hp <= 0 then
			finish(part, s)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		buckets[player] = nil
		for _, s in spots do s.contrib[player] = nil end
	end)
end

------------------------------------------------------------------ client
function CleanSpots.StartClient(cfg)
	assert(RunService:IsClient(), "CleanSpots.StartClient runs on the client")
	cfg = cfg or {}
	local UserInputService = game:GetService("UserInputService")
	local TweenService = game:GetService("TweenService")
	local player = Players.LocalPlayer
	local scrubRemote = remote("CleanScrub")
	local hitRemote = remote("CleanHit")
	local interval = 1 / (cfg.scrubsPerSecond or 8)
	local maxDistance = cfg.maxDistance or 40

	-- fade: drive LocalTransparencyModifier from DirtLeft (part + its decals/textures)
	local fades = {}
	local function apply(part)
		local left = part:GetAttribute(LEFT_ATTR) or 1
		local target = 1 - left
		local tween = fades[part]
		if tween then tween:Cancel() end
		local value = Instance.new("NumberValue")
		value.Value = part.LocalTransparencyModifier
		local function set(v)
			part.LocalTransparencyModifier = v
			for _, d in part:GetChildren() do
				if d:IsA("Decal") then d.LocalTransparencyModifier = v end -- Texture inherits from Decal
			end
		end
		value.Changed:Connect(set)
		tween = TweenService:Create(value, TweenInfo.new(left <= 0 and 0.35 or 0.12, Enum.EasingStyle.Quad), { Value = target })
		fades[part] = tween
		tween.Completed:Once(function() value:Destroy() end)
		tween:Play()
	end
	local function watch(part)
		if not part:IsA("BasePart") then return end
		part:GetAttributeChangedSignal(LEFT_ATTR):Connect(function() apply(part) end)
		apply(part)
	end
	for _, p in CollectionService:GetTagged(TAG) do watch(p) end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(watch)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(function(p) fades[p] = nil end)

	-- default bubbles (one pooled emitter, moved to the hit point)
	local bubbles
	local function defaultScrub(_, hitPos)
		if not bubbles then
			local att = Instance.new("Attachment")
			att.Name = "CleanSpotsBubbles"
			att.Parent = workspace.Terrain
			local e = Instance.new("ParticleEmitter")
			e.Enabled = false
			e.Color = ColorSequence.new(cfg.bubbleColor or Color3.fromRGB(235, 248, 255))
			e.LightEmission = 0.3
			e.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.15), NumberSequenceKeypoint.new(1, 0.45) })
			e.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.1), NumberSequenceKeypoint.new(1, 1) })
			e.Lifetime = NumberRange.new(0.35, 0.6)
			e.Speed = NumberRange.new(2, 5)
			e.SpreadAngle = Vector2.new(60, 60)
			e.Acceleration = Vector3.new(0, 4, 0)
			e.Parent = att
			bubbles = e
		end
		bubbles.Parent.WorldPosition = hitPos
		bubbles:Emit(4)
	end
	local onScrub = cfg.onScrub or defaultScrub

	hitRemote.OnClientEvent:Connect(function(part, _left, amount, reason)
		if amount and cfg.onCleaned then cfg.onCleaned(part, amount) end
		if reason == "locked" and cfg.onLocked then cfg.onLocked(part) end
	end)

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude

	local holding, touchPos = false, nil
	local function rayNow()
		local cam = workspace.CurrentCamera
		if touchPos then
			return cam:ScreenPointToRay(touchPos.X, touchPos.Y) -- touch positions exclude the top-bar inset
		end
		local m = UserInputService:GetMouseLocation()      -- mouse location is viewport space
		return cam:ViewportPointToRay(m.X, m.Y)
	end

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			holding, touchPos = true, nil
		elseif input.UserInputType == Enum.UserInputType.Touch then
			holding, touchPos = true, input.Position
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch and holding then touchPos = input.Position end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			holding, touchPos = false, nil
		end
	end)

	task.spawn(function()
		while true do
			task.wait(interval)
			if holding then
				params.FilterDescendantsInstances = { player.Character }
				local ray = rayNow()
				local hit = workspace:Raycast(ray.Origin, ray.Direction * maxDistance, params)
				local part = hit and hit.Instance
				if part and CollectionService:HasTag(part, TAG) and (part:GetAttribute(LEFT_ATTR) or 1) > 0 then
					scrubRemote:FireServer(part)
					onScrub(part, hit.Position)
				end
			end
		end
	end)
end

return CleanSpots
