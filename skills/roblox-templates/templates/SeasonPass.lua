-- SeasonPass.lua — limited-time event pass (Harvest Pass / Winter Pass): XP → tiers, a free track for everyone and a
--                  premium track bought with a developer product, claimable until the event's grace window ends.
-- version: 1
-- use: ModuleScript in ReplicatedStorage next to EventClock. Same config on server and client (shared Config module).
--   local EventClock = require(RS.EventClock); local SeasonPass = require(RS.SeasonPass)
--   local clock = EventClock.new({ { id = "Winter26", start = "2026-12-12T15:00:00Z", duration = 14 * 86400, grace = 2 * 86400 } })
--   local pass = SeasonPass.new({
--       id = "Winter26", clock = clock,          -- eventId defaults to id; progress is saved per id (new id = new season)
--       xpPerTier = 100,                          -- or function(tier) return 80 + tier * 20 end
--       tiers = {                                 -- reward tables are yours; they're handed to `grant` as-is
--           { free = { kind = "Coins", amount = 250 }, premium = { kind = "Pet", id = "SnowFox" } },
--           { free = { kind = "Egg", id = "Frost" },   premium = { kind = "Boost", id = "Luck2x", minutes = 30 } },
--       },
--       premiumProduct = 0,                       -- developer product id (premium is per season, so not a game pass)
--       skipProduct = 0,                          -- optional: "+1 tier" product
--   })
--   SERVER: pass:StartServer({
--       getData = function(player) return Data.Get(player) end,              -- live table or nil; must not yield
--       grant = function(player, reward, track, tier, data) ... return true end, -- must not yield; false = not given
--       save = function(player) Data.SaveSoon(player) end,                  -- optional
--       xpMultiplier = function(player) return player:GetAttribute("Pass_123") and 1.5 or 1 end, -- optional
--   })
--   pass:AddXP(player, 10)   -- from quests/kills/playtime, server only; ignored unless the event is live
--   PurchaseHandler PRODUCTS: [premiumId] = function(p, data) pass:GrantPremium(p, data) end,
--                             [skipId]    = function(p, data) pass:SkipTier(p, data) end,
--   CLIENT: pass:StartClient(); pass:OnChanged(function(state) redraw(state) end)
--           pass:Progress() -> tier, xpIntoTier, xpForTier, fraction   (fraction for the bar; 1 at max tier)
--           pass:CanClaim(tier, "free"|"premium") -> bool (draw the CLAIM button); pass:Claim(tier, track) -> ok, why
--           pass:ClaimAll() ; pass:PromptPremium() / pass:PromptSkip() (do nothing outside the live window)
--   state = { xp, tier, premium, free = {[tier]=true}, prem = {[tier]=true}, phase = "upcoming"|"live"|"claim"|"ended" }
-- Design (roblox-shops / game-feel): show all tiers on one scroll row, locked premium rewards visible with a lock +
--   price; pulse claimable cards (ButtonFeel); countdown via clock:BindLabel; free track must feel worth playing alone.
-- Saved shape: data.Seasons[id] = { xp, premium, free = {["3"]=true}, prem = {...} } (string keys → DataStore-safe).
-- Rules: server decides everything (tier from saved XP, premium flag, window); claims are marked before granting and
--   rolled back if grant fails; a premium/skip receipt is always honoured (they paid) — hide the buy buttons when the
--   phase isn't "live". Sell premium per season as a product; never as a game pass (passes are permanent).
-- Source: written for lyopz (daily refresh 2026-11-26: Kick a Lucky Block's 14-day Harvest Pass with free + premium
--   tracks, https://allthings.how/roblox-kick-for-lucky-block-thanksgiving-update/). Not yet run in Studio.
-- changelog: v1 2026-11-26 first version

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local MarketplaceService = game:GetService("MarketplaceService")

local SeasonPass = {}
SeasonPass.__index = SeasonPass

local CLAIM_COOLDOWN = 0.15

function SeasonPass.new(cfg)
	assert(type(cfg) == "table" and type(cfg.id) == "string", "SeasonPass: needs an id")
	assert(cfg.clock, "SeasonPass: needs an EventClock (clock = EventClock.new{...})")
	assert(type(cfg.tiers) == "table" and #cfg.tiers > 0, "SeasonPass: needs tiers")
	local self = setmetatable({
		id = cfg.id, clock = cfg.clock, eventId = cfg.eventId or cfg.id, tiers = cfg.tiers,
		premiumProduct = cfg.premiumProduct, skipProduct = cfg.skipProduct,
		_need = { [0] = 0 }, _changed = Instance.new("BindableEvent"), State = nil,
	}, SeasonPass)
	local per = cfg.xpPerTier or 100
	for t = 1, #cfg.tiers do -- cumulative XP needed to reach tier t
		local step = type(per) == "function" and per(t) or per
		assert(type(step) == "number" and step > 0, "SeasonPass: xpPerTier must be > 0")
		self._need[t] = self._need[t - 1] + step
	end
	return self
end

function SeasonPass:TierOf(xp)
	local t = 0
	while t < #self.tiers and xp >= self._need[t + 1] do
		t += 1
	end
	return t
end

function SeasonPass:Phase()
	return (self.clock:State(self.eventId))
end

local function blank()
	return { xp = 0, premium = false, free = {}, prem = {} }
end

local function folderName(id)
	return "SeasonPass_" .. id
end

------------------------------------------------------------------ server

function SeasonPass:_rec(player, data)
	data = data or self._hooks.getData(player)
	if not data then return nil end
	data.Seasons = data.Seasons or {}
	local rec = data.Seasons[self.id]
	if not rec then
		rec = blank()
		data.Seasons[self.id] = rec
	end
	return rec, data
end

function SeasonPass:_snapshot(rec)
	local s = { xp = rec.xp, tier = self:TierOf(rec.xp), premium = rec.premium, free = {}, prem = {}, phase = self:Phase() }
	for k in pairs(rec.free) do s.free[k] = true end -- string keys: sparse number keys don't survive remotes
	for k in pairs(rec.prem) do s.prem[k] = true end
	return s
end

function SeasonPass:Sync(player, data)
	local rec = self:_rec(player, data)
	if not rec then return end
	local snap = self:_snapshot(rec)
	player:SetAttribute("SeasonTier_" .. self.id, snap.tier)
	self._sync:FireClient(player, snap)
end

function SeasonPass:_save(player)
	if self._hooks.save then
		task.spawn(self._hooks.save, player)
	end
end

function SeasonPass:AddXP(player, amount)
	assert(RunService:IsServer(), "SeasonPass:AddXP is server-only")
	if type(amount) ~= "number" or amount ~= amount or amount <= 0 or amount == math.huge then return nil end
	if not self.clock:IsLive(self.eventId) then return nil end
	local rec = self:_rec(player)
	if not rec then return nil end
	local mult = self._hooks.xpMultiplier and self._hooks.xpMultiplier(player) or 1
	local before = self:TierOf(rec.xp)
	rec.xp = math.min(rec.xp + math.floor(amount * mult), self._need[#self.tiers])
	local after = self:TierOf(rec.xp)
	self:Sync(player)
	if after > before then self:_save(player) end
	return after, after > before
end

function SeasonPass:GrantPremium(player, data) -- call from the receipt handler (it passes the loaded data)
	local rec = assert(self:_rec(player, data), "SeasonPass: data not loaded")
	rec.premium = true
	self:Sync(player, data)
end

function SeasonPass:SkipTier(player, data)
	local rec = assert(self:_rec(player, data), "SeasonPass: data not loaded")
	local t = self:TierOf(rec.xp)
	rec.xp = self._need[math.min(t + 1, #self.tiers)]
	self:Sync(player, data)
end

function SeasonPass:_claim(player, tier, track)
	if type(tier) ~= "number" or tier % 1 ~= 0 or tier < 1 or tier > #self.tiers then return false, "bad tier" end
	if track ~= "free" and track ~= "premium" then return false, "bad track" end
	if not self.clock:CanClaim(self.eventId) then return false, "season over" end
	local rec, data = self:_rec(player)
	if not rec then return false, "loading" end
	if self:TierOf(rec.xp) < tier then return false, "locked" end
	if track == "premium" and not rec.premium then return false, "premium" end
	local reward = self.tiers[tier][track]
	if not reward then return false, "empty" end
	local book = track == "free" and rec.free or rec.prem
	local key = tostring(tier)
	if book[key] then return false, "claimed" end
	book[key] = true -- mark first so a double-click can't grant twice
	local ok, given = pcall(self._hooks.grant, player, reward, track, tier, data)
	if not ok or given == false then
		book[key] = nil
		if not ok then warn("[SeasonPass] grant failed", given) end
		return false, "failed"
	end
	return true
end

function SeasonPass:ClaimAllServer(player)
	local n = 0
	for t = 1, #self.tiers do
		for _, track in ipairs({ "free", "premium" }) do
			if self:_claim(player, t, track) then n += 1 end
		end
	end
	return n
end

function SeasonPass:StartServer(hooks)
	assert(RunService:IsServer(), "SeasonPass:StartServer on the client")
	assert(type(hooks) == "table" and type(hooks.getData) == "function" and type(hooks.grant) == "function",
		"SeasonPass: StartServer needs getData + grant")
	self._hooks = hooks
	local folder = Instance.new("Folder")
	folder.Name = folderName(self.id)
	self._sync = Instance.new("RemoteEvent")
	self._sync.Name = "Sync"
	self._sync.Parent = folder
	local claim = Instance.new("RemoteFunction")
	claim.Name = "Claim"
	claim.Parent = folder
	folder.Parent = ReplicatedStorage

	local last = {}
	claim.OnServerInvoke = function(player, tier, track)
		local now = os.clock()
		if last[player] and now - last[player] < CLAIM_COOLDOWN then return false, "slow down" end
		last[player] = now
		local ok, why
		if tier == "all" then
			ok = self:ClaimAllServer(player) > 0
			if not ok then why = "nothing to claim" end
		elseif tier == "sync" then
			ok = true
		else
			ok, why = self:_claim(player, tier, track)
		end
		self:Sync(player)
		if ok and tier ~= "sync" then self:_save(player) end
		return ok, why
	end

	local function join(player) -- push state once the player's data has loaded
		for _ = 1, 120 do
			if not player.Parent then return end
			if hooks.getData(player) then
				self:Sync(player)
				return
			end
			task.wait(0.5)
		end
	end
	Players.PlayerAdded:Connect(join)
	for _, p in ipairs(Players:GetPlayers()) do task.spawn(join, p) end
	Players.PlayerRemoving:Connect(function(p) last[p] = nil end)
	-- re-sync everyone when the phase flips (live → claim → ended) so buttons update
	self.clock:OnStart(self.eventId, function() for _, p in ipairs(Players:GetPlayers()) do self:Sync(p) end end)
	self.clock:OnEnd(self.eventId, function() for _, p in ipairs(Players:GetPlayers()) do self:Sync(p) end end)
	return self
end

------------------------------------------------------------------ client

function SeasonPass:StartClient()
	assert(RunService:IsClient(), "SeasonPass:StartClient on the server")
	local folder = ReplicatedStorage:WaitForChild(folderName(self.id))
	self._claimRF = folder:WaitForChild("Claim")
	folder:WaitForChild("Sync").OnClientEvent:Connect(function(state)
		local free, prem = {}, {}
		for k in pairs(state.free) do free[tonumber(k)] = true end
		for k in pairs(state.prem) do prem[tonumber(k)] = true end
		state.free, state.prem = free, prem
		self.State = state
		self._changed:Fire(state)
	end)
	task.spawn(function() self._claimRF:InvokeServer("sync") end)
	return self
end

function SeasonPass:OnChanged(fn)
	if self.State then task.spawn(fn, self.State) end
	return self._changed.Event:Connect(fn)
end

function SeasonPass:Progress()
	local s = self.State
	if not s then return 0, 0, self._need[1], 0 end
	local t = s.tier
	if t >= #self.tiers then return t, 0, 0, 1 end
	local into, need = s.xp - self._need[t], self._need[t + 1] - self._need[t]
	return t, into, need, into / need
end

function SeasonPass:CanClaim(tier, track)
	local s = self.State
	if not s or tier > s.tier or (s.phase ~= "live" and s.phase ~= "claim") then return false end
	if not self.tiers[tier] or not self.tiers[tier][track] then return false end
	if track == "premium" then return s.premium and not s.prem[tier] end
	return not s.free[tier]
end

function SeasonPass:Claim(tier, track)
	return self._claimRF:InvokeServer(tier, track)
end

function SeasonPass:ClaimAll()
	return self._claimRF:InvokeServer("all")
end

local function prompt(self, product)
	if not product or product == 0 or not self.clock:IsLive(self.eventId) then return false end
	MarketplaceService:PromptProductPurchase(Players.LocalPlayer, product)
	return true
end

function SeasonPass:PromptPremium()
	if self.State and self.State.premium then return false end
	return prompt(self, self.premiumProduct)
end

function SeasonPass:PromptSkip()
	return prompt(self, self.skipProduct)
end

return SeasonPass
