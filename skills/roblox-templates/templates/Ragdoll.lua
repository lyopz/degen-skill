-- Ragdoll.lua — turn any R15/R6 character (player or NPC) into a physics ragdoll and back: on hit, on fling, on death.
-- version: 1
-- use: local Ragdoll = require(game.ReplicatedStorage.Ragdoll)
--   SERVER (Script):
--      Ragdoll.Set(character, true, { duration = 2.5, impulse = Vector3.new(0, 60, -80) })  -- knock down, get up after 2.5 s
--      Ragdoll.Set(character, false)                       -- stand up now
--      Ragdoll.IsRagdolled(character) --> bool
--      Ragdoll.EnableOnDeath()                             -- every player (and NPCs passed to Ragdoll.Prepare) ragdolls on death
--   CLIENT (one LocalScript in StarterPlayerScripts):
--      require(game.ReplicatedStorage.Ragdoll).StartClient()   -- REQUIRED for player characters (see "why" below)
--   options: duration (nil = stay down until Set(false)), impulse (Vector3, studs/s of velocity added to the torso),
--            spin (Vector3 angular velocity, rad/s), limits (override table, see LIMITS)
-- why the client part: a player's Humanoid state and body physics belong to that player's client (network owner),
--      so the server only flips the "Ragdolled" attribute + joints; the owner's client switches the Humanoid to
--      Physics and applies the impulse. NPCs (server-owned) are handled fully on the server.
-- rules: server decides who ragdolls (never a client remote saying "ragdoll that player"); rate-limit fling tools;
--      no gore (lyopz's games stay all-ages — "realistic" = good joint limits + impact sounds, not blood).
-- pairs with: ImpactFX (thud + dust when ragdoll parts hit things — bind the torso on the owner), VFX camera shake.
-- note: v1 logic written from the engine docs, not yet run in Studio — play-test R15 + R6, death, respawn, and a
--      fling off a slope before shipping. Ragdoll physics sandboxes were the hit format of Nov 2026 (roblox-design maps.md).
-- source: own code (Motor6D → BallSocketConstraint swap; Humanoid state Physics/GettingUp;
--      https://create.roblox.com/docs/reference/engine/classes/BallSocketConstraint ,
--      https://create.roblox.com/docs/reference/engine/enums/HumanoidStateType)
-- changelog: v1 2026-11-22 first version

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Ragdoll = {}

local ATTR = "Ragdolled"          -- bool on the character model (replicates)
local IMPULSE_ATTR = "RagdollImpulse" -- Vector3 for the owner's client
local SPIN_ATTR = "RagdollSpin"
local HIT_ATTR = "RagdollHit"     -- counter: bumps on every Set(true) so a second hit while down re-applies the push
local FOLDER = "RagdollJoints"

-- joint name → { upper cone angle, twist ± } in degrees. Tight neck/wrists, loose shoulders/hips = "realistic" floppiness.
local LIMITS = {
	Neck = { 35, 25 }, Waist = { 25, 15 },
	LeftShoulder = { 95, 70 }, RightShoulder = { 95, 70 }, ["Left Shoulder"] = { 95, 70 }, ["Right Shoulder"] = { 95, 70 },
	LeftElbow = { 70, 5 }, RightElbow = { 70, 5 }, LeftWrist = { 25, 10 }, RightWrist = { 25, 10 },
	LeftHip = { 70, 25 }, RightHip = { 70, 25 }, ["Left Hip"] = { 70, 25 }, ["Right Hip"] = { 70, 25 },
	LeftKnee = { 70, 5 }, RightKnee = { 70, 5 }, LeftAnkle = { 25, 10 }, RightAnkle = { 25, 10 },
}
local DEFAULT_LIMIT = { 45, 20 }
local ROOT_JOINTS = { Root = true, RootJoint = true } -- keep HumanoidRootPart glued to the torso so the camera follows

local timers = {} -- character → recovery token

local function humanoidOf(character)
	return character and character:FindFirstChildOfClass("Humanoid")
end

local function torsoOf(character)
	return character:FindFirstChild("UpperTorso") or character:FindFirstChild("Torso")
end

local function isPlayerCharacter(character)
	return Players:GetPlayerFromCharacter(character) ~= nil
end

-- One-time setup so death doesn't break joints and a missing neck doesn't kill.
function Ragdoll.Prepare(character)
	local hum = humanoidOf(character)
	if not hum then return end
	hum.BreakJointsOnDeath = false
	hum.RequiresNeck = false
end

local function buildJoints(character, limits)
	local folder = Instance.new("Folder")
	folder.Name = FOLDER
	for _, motor in character:GetDescendants() do
		if motor:IsA("Motor6D") and not ROOT_JOINTS[motor.Name] and motor.Part0 and motor.Part1 then
			local lim = (limits and limits[motor.Name]) or LIMITS[motor.Name] or DEFAULT_LIMIT
			local a0 = Instance.new("Attachment")
			a0.Name = "RD0_" .. motor.Name
			a0.CFrame = motor.C0
			a0.Parent = motor.Part0
			local a1 = Instance.new("Attachment")
			a1.Name = "RD1_" .. motor.Name
			a1.CFrame = motor.C1
			a1.Parent = motor.Part1
			local bs = Instance.new("BallSocketConstraint")
			bs.Name = motor.Name
			bs.Attachment0, bs.Attachment1 = a0, a1
			bs.LimitsEnabled = true
			bs.UpperAngle = lim[1]
			bs.TwistLimitsEnabled = true
			bs.TwistLowerAngle, bs.TwistUpperAngle = -lim[2], lim[2]
			bs.MaxFrictionTorque = 4 -- a little joint friction stops endless jitter on the ground
			bs.Parent = folder
			-- remember the attachments so cleanup finds them
			local ref0 = Instance.new("ObjectValue"); ref0.Name = "A"; ref0.Value = a0; ref0.Parent = bs
			local ref1 = Instance.new("ObjectValue"); ref1.Name = "A"; ref1.Value = a1; ref1.Parent = bs
			motor.Enabled = false
		end
	end
	folder.Parent = character
	-- limbs must collide while limp (the Humanoid turns limb collision off when standing)
	for _, part in character:GetChildren() do
		if part:IsA("BasePart") and part.Name ~= "HumanoidRootPart" then
			if part:GetAttribute("RD_Collide") == nil then part:SetAttribute("RD_Collide", part.CanCollide) end
			part.CanCollide = true
		end
	end
	local root = character:FindFirstChild("HumanoidRootPart")
	if root then root.CanCollide = false end
end

local function clearJoints(character)
	local folder = character:FindFirstChild(FOLDER)
	if folder then
		for _, bs in folder:GetChildren() do
			for _, ref in bs:GetChildren() do
				if ref:IsA("ObjectValue") and ref.Value then ref.Value:Destroy() end
			end
		end
		folder:Destroy()
	end
	for _, d in character:GetDescendants() do
		if d:IsA("Motor6D") then d.Enabled = true end
		if d:IsA("BasePart") and d:GetAttribute("RD_Collide") ~= nil then
			d.CanCollide = d:GetAttribute("RD_Collide")
			d:SetAttribute("RD_Collide", nil)
		end
	end
end

-- Runs on whoever owns the body: the player's client, or the server for NPCs.
local function applyPush(character)
	local torso = torsoOf(character)
	if not torso then return end
	local imp = character:GetAttribute(IMPULSE_ATTR)
	local spin = character:GetAttribute(SPIN_ATTR)
	if typeof(imp) == "Vector3" then torso.AssemblyLinearVelocity += imp end
	if typeof(spin) == "Vector3" then torso.AssemblyAngularVelocity += spin end
end

local function applyState(character, on)
	local hum = humanoidOf(character)
	if not hum then return end
	if on then
		hum:SetStateEnabled(Enum.HumanoidStateType.GettingUp, false)
		hum:ChangeState(Enum.HumanoidStateType.Physics)
	else
		hum:SetStateEnabled(Enum.HumanoidStateType.GettingUp, true)
		if hum.Health > 0 then hum:ChangeState(Enum.HumanoidStateType.GettingUp) end
	end
end

function Ragdoll.IsRagdolled(character): boolean
	return character ~= nil and character:GetAttribute(ATTR) == true
end

function Ragdoll.Set(character, on: boolean, opts)
	assert(RunService:IsServer(), "Ragdoll.Set is server-only (the server decides who ragdolls)")
	opts = opts or {}
	local hum = humanoidOf(character)
	if not hum or not character.Parent then return end
	if not on and hum.Health <= 0 then return end -- dead stays down

	local token = {}
	timers[character] = token

	if on and not Ragdoll.IsRagdolled(character) then
		Ragdoll.Prepare(character)
		buildJoints(character, opts.limits)
	elseif not on and Ragdoll.IsRagdolled(character) then
		clearJoints(character)
	end

	character:SetAttribute(IMPULSE_ATTR, on and opts.impulse or nil)
	character:SetAttribute(SPIN_ATTR, on and opts.spin or nil)
	character:SetAttribute(ATTR, on)
	if on then character:SetAttribute(HIT_ATTR, (character:GetAttribute(HIT_ATTR) or 0) + 1) end

	if not isPlayerCharacter(character) then
		local root = character:FindFirstChild("HumanoidRootPart")
		if root and root:CanSetNetworkOwnership() then root:SetNetworkOwner(nil) end
		applyState(character, on)
		if on then applyPush(character) end
	end

	if on and opts.duration then
		task.delay(opts.duration, function()
			if timers[character] == token and character.Parent then
				Ragdoll.Set(character, false)
			end
		end)
	end
end

-- Ragdoll every player on death (and any NPC you Prepare + watch yourself).
function Ragdoll.EnableOnDeath()
	assert(RunService:IsServer(), "Ragdoll.EnableOnDeath is server-only")
	local function onCharacter(character)
		Ragdoll.Prepare(character)
		local hum = character:WaitForChild("Humanoid", 10)
		if not hum then return end
		hum.Died:Once(function()
			Ragdoll.Set(character, true)
		end)
		character.Destroying:Once(function() timers[character] = nil end)
	end
	local function onPlayer(player)
		player.CharacterAdded:Connect(onCharacter)
		if player.Character then task.spawn(onCharacter, player.Character) end
	end
	Players.PlayerAdded:Connect(onPlayer)
	for _, p in Players:GetPlayers() do task.spawn(onPlayer, p) end
end

-- Client half: follow the server's attribute on MY character.
function Ragdoll.StartClient()
	assert(RunService:IsClient(), "Ragdoll.StartClient runs in a LocalScript")
	local player = Players.LocalPlayer
	local function onCharacter(character)
		local hum = character:WaitForChild("Humanoid", 10)
		if not hum then return end
		hum.BreakJointsOnDeath = false
		character:GetAttributeChangedSignal(ATTR):Connect(function()
			applyState(character, character:GetAttribute(ATTR) == true)
		end)
		character:GetAttributeChangedSignal(HIT_ATTR):Connect(function()
			if Ragdoll.IsRagdolled(character) then applyPush(character) end
		end)
		if Ragdoll.IsRagdolled(character) then applyState(character, true) end
	end
	player.CharacterAdded:Connect(onCharacter)
	if player.Character then task.spawn(onCharacter, player.Character) end
end

return Ragdoll
