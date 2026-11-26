---
name: roblox-templates
description: lyopz's library of reusable Roblox Studio templates (ModuleScripts, scripts, UI kits, systems) and how they reach his Roblox Studio — every template is packed into the "Degen Templates" Studio plugin and a "Roblox Templates" folder on his PC each time the Degen Skills app opens. Use when adding a reusable Roblox script/system/kit, when the daily Roblox refresh finds an important template, or when lyopz asks for a template or "save this to my Roblox Studio".
---

<!-- from: lyopz (own). -->

# Roblox Templates

## What's here
`templates/` — one `.lua` file per template:
- `Name.lua` → ModuleScript (goes to ReplicatedStorage), `Name.server.lua` → Script (ServerScriptService), `Name.client.lua` → LocalScript (StarterPlayerScripts).
- Current: `VFX` (fireball, flaming legs, aura, explosion, camera shake), `Motion` (spin, bob, pet follow, waddle, collect pop), `ButtonFeel` (button hover/press/bounce/sounds, panel open/close, deny shake), `PetFX` (v2 2026-11-07: auto quality from device + FPS, no SavedQualityLevel; pet/reward effects: hatch in front of camera, rarity auras, level up, coin fountain, light pillar, trail, `Play` for plugin-built effects, distance culling; see `roblox-vfx`), `ImpactFX` (physics hits → thud + dust + callback scaled by impact speed; Collision Summaries API, Touched fallback; `BindTagged` for tagged props), `ConfirmToken` (server: preview → one-use token → non-yielding idempotent commit for fuse/craft/upgrade machines), `DevContentGuard` (Script: strips everything tagged DevOnly — test labs, preview stands — on live servers, keeps it in Studio), `PortalFX` (portal swirl/glow effects), `PortalVortex` (client: layered animated vortex for a portal opening — 3 spiral layers, zoom rings, pulsing core, wisps, motes, rim, lights; Locked/Unlock spin-up, phone quality + distance culling; palette passed in), `PetMoves` (client: procedural attack moves for rig-less/anchored pets — Tackle, Slam, Spin, Beam, Shoot, Swoop, Combo, Hurt — with hit-stop, VFX cues and pop scale; timings in `roblox-art-style/references/pet-movement.md`), `EventClock` (shared server+client schedule for timed live events — one-off windows and repeating ones like "train every 30 min" / Blood Moon 2x — with `IsLive` for server rewards, optional `grace` claim window + `CanClaim` (v2), OnStart/OnEnd callbacks and tag-bound countdown labels/billboards; Studio `EventClockOffset` attribute to fast-forward), `FXRunner` (self-cleaning effect clock: 5-stage timeline, timers/steppers, impact hook with fallback, pausable via Workspace attr FXFreeze for screenshots, watchdog so no leftover folders), `StatTrainer` (server: `TrainStation`-tagged treadmills/pull-up bars/weights grow a stat per rep — Speed, Throw Power, Strength — with `Requires` gates for bigger stations, server distance check, optional rate-capped tap boost, multiplier hook for rebirths; v1, not yet run in Studio), `LiveBoost` ("admin abuse" live boosts: an admin starts x3 Luck / x2 Coins for N minutes via `/boost` chat command or `LiveBoost.Start`, it goes live in every server via MessagingService + MemoryStore, `Get` for server rewards, countdown banner `BindLabel`; v1, not yet run in Studio), `FaceCameraDisc` (client: keeps a flat ring/disc effect readable from any camera angle - picks the widest of a set of tilts 4x a second, side tilt capped at 60 deg so the low edge never crosses the face, eases over ~1 s, `Snap` after camera cuts; from Build-A-Pet r41 Genesis aura), `Ragdoll` (R15/R6 ragdoll: server `Set(char, true, {duration, impulse, spin})` swaps Motor6Ds for limited BallSocketConstraints, get-up after `duration`, `EnableOnDeath`; client `StartClient()` required — the owner's client switches the Humanoid to Physics and applies the push; NPCs fully server-side; v1 2026-11-22, not yet run in Studio), `CleanSpots` (cleaning-sim kit: hold click/touch to scrub `Dirt`-tagged parts — server owns HP/reach/rate/`Requires` tool power, reward split between scrubbers, respawn timer; client fades via `DirtLeft` + bubbles; `Progress(container)` for "73% clean" bars; v1 2026-11-24, not yet run in Studio), `PurchaseHandler` (Script: idempotent developer-product receipts + game passes; v2 2026-11-25 handles pass free trials — `apply`/`remove` session perks, `keep` saved only for real owners, trial-end polling, `Pass_<id>` = "owned"/"trial" attribute for UI; not yet run in Studio), `SeasonPass` (limited-time event pass on top of `EventClock`: XP → tiers, free + premium tracks, premium/+1-tier sold as developer products via `PurchaseHandler`, server-checked claims (marked before grant, rolled back on failure), claimable through the event's grace window, saved per season id; client `Progress`/`CanClaim`/`ClaimAll`; v1 2026-11-26, not yet run in Studio), `SafeTeleport` (server: TeleportAsync with retries/backoff, per-player busy lock, TeleportInitFailed handling + `onFailed` hook, reserved party servers (failed retries rejoin the same one), `GetArrivalData` that only trusts this experience; v1 2026-11-06, not yet run in Studio).
- `RemoteGuard` notes (2026-11-03): specs have no plain-table type (a table spec means an Instance check) → pass optional settings as flat optional args, never a settings table; names are global, so a `Guard.OnInvoke` reusing an existing RemoteEvent's name throws in Init.
- Ocean kit (use all three together): `Waves` (shared Gerstner wave math), `OceanMesh` (animated EditableMesh ocean with depth colors, whitecaps, shore foam), `OceanClient` (runs the ocean, floats `FloatOnWaves`-tagged ships, sways `Sway`-tagged trees). Needs EditableMesh enabled in Game Settings > Security; falls back to terrain water.

No template fits? Look in the Creator Store next (`roblox-store-models`): insert, scan, clean, restyle. A cleaned store system lyopz likes can become a template here (keep `source: Creator Store <id> by <creator>` in the header).

## How templates reach his Roblox Studio
1. Add/update the `.lua` in `templates/`, keep a header comment with usage.
2. Run `python skills/roblox-templates/make_rbxmx.py` → rebuilds `templates/rbxmx/*.rbxmx` (one model file per template) and `DegenTemplates.rbxmx` (Studio plugin with all templates inside).
3. Commit + push. When lyopz opens the Degen Skills app, `assets/app/launch.ps1` pulls and copies:
   - `DegenTemplates.rbxmx` → `%LOCALAPPDATA%\Roblox\Plugins\` (Studio loads it as a local plugin: **Plugins tab → Degen Templates → Templates** opens a list; click one to insert it — into the selected object, or its default service).
   - every `.rbxmx` → `Documents\Roblox Templates\` (also usable via right-click → Insert from File).
4. Restart Studio (or reload plugins) to see new templates.

## Templates are examples, and they improve
Templates are **starting points**: copy one into the game, adapt it, and make it better. When lyopz says he likes an improved version (only then), save it back:

| Situation | What to do |
|---|---|
| Same job, just better (bug fix, cleaner, faster, nicer feel), works the same way for existing games | **Overwrite** `templates/<Name>.lua`, bump `-- version: N` in the header, add a `-- changelog:` line, and keep the old file as `templates/archive/<Name>@v<old>.lua` |
| Different behavior, look or options (e.g. a punchier button style, a pet follow that orbits) | **Save as a variant**: `templates/<Name>-<variant>.lua` (e.g. `ButtonFeel-squishy.lua`), with its own header saying when to use it vs the original |
| Only makes sense for one game | Keep it in that game's folder, not in templates; add a lesson if something general was learned |
| Not sure | Ask lyopz in one line: "overwrite <Name> or save as <Name>-<variant>?" |
After saving: run `make_rbxmx.py`, add a line to `roblox-dev/lessons.md` ("improved <Name>: …"), commit + push. `archive/` is not packed into the Studio plugin.

Header every template keeps at the top:
```lua
-- <Name>.lua — one-line what it does
-- version: 1
-- use: <how to require/use it>
-- changelog: v1 2026-10-23 first version
```

## Rules for adding a template
- Only reusable, tested, general things (systems, kits, effects, UI pieces) — not one game's content.
- Must follow `roblox-design` (UI sizes, feel), `roblox-art-style` (palette is passed in, not hard-coded), and `roblox-scripter` rules (server authority, pcall on DataStores/Marketplace).
- Templates sourced from the web: only if the license allows reuse (MIT/CC0/Roblox-created); keep the source link and license in the header. Never copy paid/closed assets.
- Scripts/LocalScripts are stored **disabled** inside the plugin so they never run in Studio's plugin context; inserted copies keep the class and must be enabled by the user where needed.
