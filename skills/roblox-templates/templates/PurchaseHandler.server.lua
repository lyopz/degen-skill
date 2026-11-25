-- PurchaseHandler.server.lua — safe developer product + game pass handling (Script in ServerScriptService).
-- version: 2
-- changelog: v2 2026-11-25 pass free trials (live Dec 2 2026): session perks vs owned-only keeps, trial-end revoke,
--            Pass_<id> attribute ("owned"/"trial") for UI. v1 2026-10-23 first version
-- Written for lyopz; rules from Roblox docs https://create.roblox.com/docs/production/monetization/passes
-- and https://devforum.roblox.com/t/introducing-pass-free-trials/4995943
--
-- Products: grant ONLY from the receipt handler, idempotent by PurchaseId, NotProcessedYet if the player
-- isn't here or saving fails (Roblox retries). One handler for the whole game.
-- Passes: from Dec 2 2026 players can TRY a pass for one session from the Roblox Shop. During a trial
-- UserOwnsGamePassAsync returns true and PromptGamePassPurchaseFinished fires with purchased = true,
-- so never save anything from a pass unless GetPassOwnershipAsync(...).Owned is true.
--   apply(player)        session perk (attribute, speed, VIP door) — runs for owners AND trials; never saves
--   remove(player)       undo apply — called when a trial ends mid-session (no engine event; polled)
--   keep(player, data)   one-time saved grant (pet, title) — ONLY when Owned, recorded in data.PassGrants
-- Consumables/currency/tradeable items: sell as developer products, not passes.
-- Gifting: check the recipient's Owned, not UserOwnsGamePassAsync (trial users look like owners).
-- Check access when it matters (door, shop) via player:GetAttribute("Pass_"..id) — don't cache in saves.
-- Fill PRODUCTS / PASSES, and connect Data.Get/Data.Save to your data module (ProfileStore recommended).

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

-- >>> plug in your data layer (must persist PurchaseIds + PassGrants with the player's data) <<<
local Data = {
	-- returns the player's live data table or nil if not loaded
	Get = function(player) return player:GetAttribute("DataLoaded") and _G.PlayerData and _G.PlayerData[player] end,
	-- persists immediately if your module supports it; return true on success
	Save = function(player) return true end,
}

local PRODUCTS = { -- [productId] = function(player, data) ... end
	-- [123456] = function(player, data) data.Coins += 1000 end,
}
local PASSES = { -- [gamePassId] = { apply = fn(player), remove = fn(player)?, keep = fn(player, data)? }
	-- [987654] = {
	-- 	apply = function(player) player:SetAttribute("VIP", true) end,
	-- 	remove = function(player) player:SetAttribute("VIP", nil) end,
	-- 	keep = function(player, data) data.Titles.VIP = true end, -- buyers only, once
	-- },
	-- (a plain function is treated as apply, v1 style)
}
local TRIAL_POLL = 60 -- seconds between trial-end checks

local function grantFromReceipt(receipt)
	local player = Players:GetPlayerByUserId(receipt.PlayerId)
	if not player then return Enum.ProductPurchaseDecision.NotProcessedYet end
	local data = Data.Get(player)
	if not data then return Enum.ProductPurchaseDecision.NotProcessedYet end
	data.Purchases = data.Purchases or {}
	if data.Purchases[receipt.PurchaseId] then return Enum.ProductPurchaseDecision.PurchaseGranted end
	local grant = PRODUCTS[receipt.ProductId]
	if not grant then warn("[Purchase] unknown product", receipt.ProductId); return Enum.ProductPurchaseDecision.NotProcessedYet end
	local ok, err = pcall(grant, player, data)
	if not ok then warn("[Purchase] grant failed", err); return Enum.ProductPurchaseDecision.NotProcessedYet end
	data.Purchases[receipt.PurchaseId] = os.time()
	if not Data.Save(player) then return Enum.ProductPurchaseDecision.NotProcessedYet end
	return Enum.ProductPurchaseDecision.PurchaseGranted
end
MarketplaceService.ProcessReceipt = grantFromReceipt

local function spec(passId)
	local s = PASSES[passId]
	if type(s) == "function" then return { apply = s } end
	return s
end

-- returns "owned", "trial" or nil; nil + false on a failed call (deny now, retry next check)
local function passState(player, passId)
	local ok, res = pcall(function() return MarketplaceService:GetPassOwnershipAsync(player, passId) end)
	if ok and type(res) == "table" then
		if res.Owned then return "owned", true end
		if res.Active then return "trial", true end
		return nil, true
	end
	-- older engine / API missing: fall back (can't tell trial from owned → treat as session only)
	local ok2, owns = pcall(MarketplaceService.UserOwnsGamePassAsync, MarketplaceService, player.UserId, passId)
	if not ok2 then return nil, false end
	return owns and "trial" or nil, true
end

local function keepOnce(player, passId, s)
	if not s.keep then return end
	local data = Data.Get(player)
	if not data then return end -- retried on next check
	data.PassGrants = data.PassGrants or {}
	if data.PassGrants[passId] then return end
	local ok, err = pcall(s.keep, player, data)
	if not ok then warn("[Purchase] pass keep failed", passId, err); return end
	data.PassGrants[passId] = os.time()
	Data.Save(player)
end

local function refresh(player, passId)
	local s = spec(passId)
	if not s or not player.Parent then return end
	local state, ok = passState(player, passId)
	if not ok then return end
	local attr = "Pass_" .. passId
	local before = player:GetAttribute(attr)
	if state and not before then
		task.spawn(s.apply, player)
	elseif not state and before then
		if s.remove then task.spawn(s.remove, player) end
	end
	player:SetAttribute(attr, state)
	if state == "owned" then keepOnce(player, passId, s) end
end

local function checkPasses(player)
	for passId in pairs(PASSES) do task.spawn(refresh, player, passId) end
end
Players.PlayerAdded:Connect(checkPasses)
for _, p in ipairs(Players:GetPlayers()) do task.spawn(checkPasses, p) end

MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, passId, purchased)
	if purchased and PASSES[passId] then refresh(player, passId) end -- trial or buy: re-read the real state
end)

-- trials end without an event: re-check only players on a trial
task.spawn(function()
	while true do
		task.wait(TRIAL_POLL)
		for _, player in ipairs(Players:GetPlayers()) do
			for passId in pairs(PASSES) do
				if player:GetAttribute("Pass_" .. passId) == "trial" then task.spawn(refresh, player, passId) end
			end
		end
	end
end)
