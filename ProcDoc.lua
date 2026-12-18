-- ProcDoc.lua
-- Pulsing proc alerts for World of Warcraft: Forever.

local ADDON_NAME = ...
local IMG = "Interface\\AddOns\\ProcDoc\\img\\"
local ICON = "Interface\\AddOns\\ProcDoc\\ProcDoc_Icon"   -- tools/make_icon.py

-- Forward declarations (assigned further down; referenced by earlier closures)
local Initialize, OpenOptions, RefreshOptions, ToggleOptions
local CheckProcs, CheckAllActionProcs, ExpireActionProc, SampleDuration

-- 1) SavedVariables initialization
--    Defaults for ProcDocDB.globalVars. `G` always points at the live settings
--    table (the defaults until ADDON_LOADED, then ProcDocDB.globalVars itself).
local DEFAULTS = {
    minAlpha            = 0.8,
    maxAlpha            = 1.0,
    minScale            = 0.9,
    maxScale            = 1.0,
    pulseSpeed          = 0.4,
    popEnabled          = true,
    popStrength         = 1.7,
    exitEnabled         = true,
    masterScale         = 1.0,
    timerTextAlpha      = 0.85,
    timerTextSize       = 26,
    timerFont           = "FRIZ",
    timerOutline        = "THICKOUTLINE",
    timerColor          = "gold",
    timerLowColor       = "red",
    timerLowThreshold   = 3,
    timerDecimals       = true,
    disableTimers       = false,
    fadeTimers          = false,   -- a line sweeps over the art as a proc's time runs out, dimming what it passes (instead of or as well as the number)
    fadeSweep           = "down",  -- that line: "down" (from the top, or side to side) or "middle" (from both ends, meeting in the middle as it runs out)
    isMuted             = false,
    defaultSound        = "alert1",
    soundChannel        = "Master",
    autoDetect          = true,
    hideBlizzardOverlay = false,
    cdmHideBuffs        = false,   -- keep its icons invisible (ProcDoc still reads them); the player's choice
    centerX             = 0,       -- moves every alert's centre point (multi-monitor setups)
    centerY             = 0,
    menuSide            = "LEFT",
    menuScale           = 1.0,
    minimapHide         = false,
    minimapAngle        = 220,
}

local G = {}
for k, v in pairs(DEFAULTS) do G[k] = v end

local playerClass
local PS_EMPTY = {}

local function ProcDoc_EnsureDB()
    if type(ProcDocDB) ~= "table" then ProcDocDB = {} end
    ProcDocDB.globalVars          = ProcDocDB.globalVars or {}
    ProcDocDB.procsEnabled        = ProcDocDB.procsEnabled or {}          -- legacy (pre-4.0), migrated
    ProcDocDB.actionProcDurations = ProcDocDB.actionProcDurations or {}   -- legacy (pre-4.0), migrated
    ProcDocDB.procSettings        = ProcDocDB.procSettings or {}          -- [class][procKey] = {...}
    ProcDocDB.detected            = ProcDocDB.detected or {}              -- [class][spellID] = {...}
    ProcDocDB.custom              = ProcDocDB.custom or {}                -- [class][procKey] = { name, spellID }
    ProcDocDB.learned             = ProcDocDB.learned or {}               -- [class][procKey] = { [spellID] = true }
    ProcDocDB.stackMax            = ProcDocDB.stackMax or {}              -- [class][procKey] = highest stacks seen
    ProcDocDB.durations           = ProcDocDB.durations or {}             -- [class][procKey] = the buff's full duration, last seen
    ProcDocDB.seen                = ProcDocDB.seen or {}                  -- [class][procKey] = true once the buff was read
    ProcDocDB.cdmTips             = ProcDocDB.cdmTips or {}               -- [class][procKey] = true once the Cooldown Manager tip was shown
    ProcDocDB.cdmOffTold          = ProcDocDB.cdmOffTold or {}            -- ["Name-Realm"] = true once told the Cooldown Manager is off
    ProcDocDB.cdmAutoOn           = ProcDocDB.cdmAutoOn or {}             -- ["Name-Realm"] = true once told ProcDoc switched it on there
    ProcDocDB.cdmSetup            = ProcDocDB.cdmSetup or {}              -- ["Name-Realm"] = what the Cooldown Manager setup did (CDM.Record)
    ProcDocDB.cdmKeys             = ProcDocDB.cdmKeys or {}               -- [class][cooldownID] = the key its settings are under (CDM.KeyFor)
    ProcDocDB.signalOK            = ProcDocDB.signalOK or {}              -- [class][procKey] = true once its `castSignal` was seen to follow its stacks
    ProcDocDB.rowSight            = ProcDocDB.rowSight or {}              -- [class][procKey] = can its Cooldown Manager row see its buff (Mirror.NoteSight)
end

local function ProcDoc_LoadGlobalsFromDB()
    ProcDoc_EnsureDB()
    local gv = ProcDocDB.globalVars
    if gv.maxSize and not gv.maxScale then gv.maxScale = gv.maxSize end
    gv.maxSize, gv.soundVolume, gv.alphaStep = nil, nil, nil
    -- 4.13: ProcDoc stopped hiding the Cooldown Manager on its own (it hid the
    -- player's own cooldowns too, and other addons' skins of it); hiding it is
    -- now something the player switches on
    if not gv.cdmShownByDefault then gv.cdmHideBuffs, gv.cdmShownByDefault = false, true end
    for k, v in pairs(DEFAULTS) do
        if gv[k] == nil then gv[k] = v end
    end
    G = gv
end

-- Per-proc settings live under the player's class so procs that share a name
-- across classes (Clearcasting) can be customised independently.
local function ClassSettings()
    ProcDoc_EnsureDB()
    local t = ProcDocDB.procSettings[playerClass]
    if not t then
        t = {}
        ProcDocDB.procSettings[playerClass] = t
    end
    return t
end

-- Read-only view of a proc's settings (never creates an entry)
local function PS(key)
    local all = ProcDocDB and ProcDocDB.procSettings
    local cls = all and playerClass and all[playerClass]
    return (cls and cls[key]) or PS_EMPTY
end

-- Writable settings for a proc (creates the entry on demand)
local function PSW(key)
    local t = ClassSettings()
    local s = t[key]
    if not s then
        s = {}
        t[key] = s
    end
    return s
end

local initFrame = CreateFrame("Frame", "ProcDocDBInitFrame", UIParent)
initFrame:RegisterEvent("ADDON_LOADED")
initFrame:RegisterEvent("PLAYER_LOGIN")
initFrame:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        ProcDoc_LoadGlobalsFromDB()
        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_LOGIN" then
        ProcDoc_LoadGlobalsFromDB()
        Initialize()
        self:UnregisterEvent("PLAYER_LOGIN")
    end
end)

-- Debug helper to print current DB values (in-game: /run ProcDoc_DumpDB())
function ProcDoc_DumpDB()
    if not ProcDocDB or not ProcDocDB.globalVars then
        DEFAULT_CHAT_FRAME:AddMessage("|cffff0000ProcDoc|r: DB not initialized yet.")
        return
    end
    DEFAULT_CHAT_FRAME:AddMessage("|cff00ff96ProcDoc DB Dump|r")
    local keys = {}
    for k in pairs(ProcDocDB.globalVars) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        DEFAULT_CHAT_FRAME:AddMessage("  " .. k .. " = " .. tostring(ProcDocDB.globalVars[k]))
    end
    local cls = playerClass and ProcDocDB.procSettings[playerClass]
    if cls then
        for key, s in pairs(cls) do
            local parts = {}
            for k, v in pairs(s) do parts[#parts + 1] = k .. "=" .. tostring(v) end
            DEFAULT_CHAT_FRAME:AddMessage("  [" .. key .. "] " .. table.concat(parts, " "))
        end
    end
end

-- 2) Main addon frame and client API compatibility
--    WoW Forever (TOC 16xxx) runs the modern engine: most legacy globals are gone
--    (UnitBuff, GetSpellInfo, GetSpellName...) and some values can be "secret"
--    in combat. Every client call that moved goes through a shim here.
local ProcDoc = CreateFrame("Frame", "ProcDocAlertFrame", UIParent)

local TOC        = select(4, GetBuildInfo()) or 0
local IS_FOREVER = TOC >= 16000 and TOC < 20000

local issecret = _G.issecretvalue or function() return false end
-- Secret values can't even be compared (== / ~= / truthiness raise errors),
-- so the secret check must come first, before any other use of the value.
local function Readable(v)
    if issecret(v) then return false end
    return v ~= nil
end

-- Returns v, or nil when it's secret
local function Clean(v)
    if issecret(v) then return nil end
    return v
end

local function SafeCall(fn, ...)
    if not fn then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if ok then return a, b, c, d end
    return nil
end

-- Returns true when the event was registered filtered to `unit`
local function SafeRegister(frame, event, unit)
    if unit and frame.RegisterUnitEvent then
        if pcall(frame.RegisterUnitEvent, frame, event, unit) then return true end
    end
    pcall(frame.RegisterEvent, frame, event)
    return false
end

local GetMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or _G.GetAddOnMetadata
-- The release packager replaces @project-version@ in the TOC with the tag
-- (e.g. "v4.2.0"); a copy that wasn't packaged shows as "dev".
local VERSION = (GetMeta and SafeCall(GetMeta, "ProcDoc", "Version")) or "dev"
if type(VERSION) ~= "string" or VERSION:find("@", 1, true) then VERSION = "dev" end
VERSION = (VERSION:gsub("^[vV]", ""))

local function GetSpellNameCompat(spell)
    if not Readable(spell) then return nil end
    if C_Spell and C_Spell.GetSpellName then
        local n = Clean(SafeCall(C_Spell.GetSpellName, spell))
        if n then return n end
    end
    if C_Spell and C_Spell.GetSpellInfo then
        local info = Clean(SafeCall(C_Spell.GetSpellInfo, spell))
        if type(info) == "table" then
            local n = Clean(info.name)
            if n then return n end
        end
    end
    if _G.GetSpellInfo then
        return Clean((SafeCall(_G.GetSpellInfo, spell)))
    end
end

local function GetSpellIconCompat(spell)
    if not Readable(spell) then return nil end
    if C_Spell and C_Spell.GetSpellTexture then
        local t = Clean(SafeCall(C_Spell.GetSpellTexture, spell))
        if t then return t end
    end
    if _G.GetSpellTexture then
        return Clean((SafeCall(_G.GetSpellTexture, spell)))
    end
end

-- True while the client locks aura data (WoW Forever / modern engine, in
-- combat). Touching auras by index then raises "Auras cannot be accessed
-- when secret while tainted", so callers must not scan.
local function AurasRestricted()
    if C_Secrets and C_Secrets.ShouldAurasBeSecret then
        local ok, restricted = pcall(C_Secrets.ShouldAurasBeSecret)
        if ok and Clean(restricted) then return true end
    end
    return false
end

-- Returns exists, name, icon, count, duration, expirationTime, spellId, auraInstanceID.
-- `exists` is separate so the scan keeps going past auras whose fields are secret.
-- Returns nil, true when the client refused access (restricted).
local function GetPlayerBuff(i, harmful)
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, harmful and "HARMFUL" or "HELPFUL")
        if not ok then return nil, true end
        if issecret(a) then return true end   -- exists, but nothing readable
        if not a then return nil end
        return true, a.name, a.icon, a.applications, a.duration, a.expirationTime, a.spellId, a.auraInstanceID
    end
    local list = harmful and _G.UnitDebuff or _G.UnitBuff
    if list then
        local name, icon, count, _, duration, expirationTime, _, _, _, spellId = list("player", i)
        if name == nil then return nil end
        return true, name, icon, count, duration, expirationTime, spellId
    end
end

local function IsSpellUsableCompat(spell)
    if C_Spell and C_Spell.IsSpellUsable then
        return SafeCall(C_Spell.IsSpellUsable, spell)
    end
    if _G.IsUsableSpell then
        return SafeCall(_G.IsUsableSpell, spell)
    end
end

-- start, duration, and whether a cooldown is running at all. In combat Forever
-- hides the first two, but its API notes list `isActive` (and `isOnGCD`) as never
-- secret: so even then ProcDoc can tell "on cooldown" from "ready".
local function GetSpellCooldownCompat(spell)
    if C_Spell and C_Spell.GetSpellCooldown then
        local cd = Clean(SafeCall(C_Spell.GetSpellCooldown, spell))
        if type(cd) == "table" then
            local active = Clean(cd.isActive)
            if type(active) ~= "boolean" then active = nil end         -- (not "cond and v or nil": v can be false)
            return cd.startTime, cd.duration, active
        end
        return nil
    end
    if _G.GetSpellCooldown then
        local start, duration = SafeCall(_G.GetSpellCooldown, spell)
        return start, duration
    end
end

local function SetCVarCompat(name, value)
    if C_CVar and C_CVar.SetCVar then
        return SafeCall(C_CVar.SetCVar, name, value)
    end
    return SafeCall(_G.SetCVar, name, value)
end

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff00ff96ProcDoc|r " .. msg)
end

-- Printable form of a value that may be secret
local function SV(v)
    if issecret(v) then return "<secret>" end
    return tostring(v)
end

-- Detection trace (/procdoc trace): lines go to a ring buffer saved in
-- ProcDocDB.trace, so a missed proc can be diagnosed from the SavedVariables
-- file after a /reload. Identical consecutive lines are collapsed.
local traceState = { last = nil, count = 0 }
local function Trace(fmt, ...)
    if not G.trace then return end
    local log = ProcDocDB and ProcDocDB.trace
    if not log then return end
    local ok, msg = pcall(string.format, fmt, ...)
    if not ok then msg = tostring(fmt) end
    if msg == traceState.last and #log > 0 then
        traceState.count = traceState.count + 1
        log[#log] = string.format("%.1f %s (x%d)", GetTime(), msg, traceState.count)
        return
    end
    traceState.last, traceState.count = msg, 1
    log[#log + 1] = string.format("%.1f %s", GetTime(), msg)
    if #log > 400 then table.remove(log, 1) end
    if G.traceEcho then Print("|cff999999" .. msg .. "|r") end
end

-- 3) Proc data tables
--
-- PROC_DATA    -- buff-based. Matched against the player's buffs by spell ID
--                 (`spellIDs`, locale independent) or by exact aura name
--                 (`buffName`). `minStacks` requires that many stacks.
-- ACTION_PROCS -- reaction abilities (usable only after a dodge/parry/block).
--                 `spellID` resolves the localized spell name; readiness comes
--                 from the spell's usability, so it does NOT need to be on an
--                 action bar (a bar slot is used when present). When Forever
--                 hides usability in combat, `reactOn` (UNIT_COMBAT unit ->
--                 actions) opens the window instead, and `cooldown` (seconds)
--                 stops false alerts right after a cast.
--
-- Forever hides the whole buff list from addons in combat (and gives addons
-- no combat log), so a buff proc that starts mid-fight can't be seen until
-- combat ends. Procs with a trigger the client does show in combat set
-- `predictOn` ("KILL": your killing blow on a non-trivial enemy;
-- "CRIT_TAKEN": you were crit) and `predictDuration`; they light up at the
-- trigger if the player
-- has the talent (`talent` name / `talentIDs`), and the first readable scan
-- after combat confirms or clears them.
--
-- Numbers come from Forever's own game data (build 1.60.1.70862): `spellIDs`
-- are the buff itself; `cdmIDs` are the spell the Cooldown Manager lists for
-- it (often the talent, e.g. Arcane Concentration for Clearcasting), so its
-- icon is matched in every client language; `baseDuration` is the buff's
-- length, for the countdown while the game hides it (until ProcDoc has seen
-- it for itself). A proc the Cooldown Manager doesn't offer can be read from
-- the spell it changes (`castSignal`, see Signal in section 9).
-- Your own casts change a proc too, and those ProcDoc does see in combat:
-- `consumedBy` spends it ("ANY" = any spell; `sparedBy` lists exceptions,
-- `keptDuring` another proc that shields it), `charges` is how many it holds,
-- and `gainedBy` = { spell = n } gives n charges and starts its time over
-- (not with `fixedTime`: that buff ends a set time after it first appeared).
--
-- These are the talent/ability reaction procs built into ProcDoc for WoW
-- Forever. Anything else Forever flags with a proc glow is caught at
-- runtime by "Auto-detect" (Blizzard's proc overlay events), and players can
-- track any other buff with "Add a proc" in the options (ProcDocDB.custom).
local PROC_DATA = {
    ["WARLOCK"] = {
        {
            buffName         = "Shadow Trance",   -- Nightfall
            spellIDs         = { 17941 },
            texture          = "Interface\\Icons\\Spell_Shadow_Twilight",
            alertTexturePath = IMG .. "ShadowStar.tga",
            alertStyle       = "SIDES",
            consumedBy       = { "Shadow Bolt" },
            talent           = "Nightfall",
            talentIDs        = { 18094 },        -- the Cooldown Manager lists the talent
            baseDuration     = 10,
        },
        {
            buffName         = "Decimation",      -- empowers Soul Fire
            spellIDs         = { 440873 },
            cdmIDs           = { 440870 },
            cdmBlind         = true,             -- (the game's data ties that row to the talent, not to this buff)
            baseDuration     = 10,
            alertTexturePath = IMG .. "DemonEmberBand.tga",
            alertStyle       = "TOP",              -- (a 10 sec window: Soul Fire doesn't use it up)
        },
    },
    ["MAGE"] = {
        {
            buffName         = "Clearcasting",    -- Arcane Concentration
            spellIDs         = { 12536 },
            cdmIDs           = { 11213 },
            baseDuration     = 15,
            texture          = "Interface\\Icons\\Spell_Shadow_ManaBurn",
            alertTexturePath = IMG .. "WhiteStarburst.tga",
            alertStyle       = "TOP",
            consumedBy       = "ANY",
            keptDuring       = { ["Arcane Missiles"] = "Missile Barrage" }, -- not spent while that's up (Forever launch)
        },
        {
            buffName         = "Missile Barrage", -- instant Arcane Missiles
            spellIDs         = { 400589 },
            cdmIDs           = { 400588 },
            baseDuration     = 15,
            alertTexturePath = IMG .. "PinkRuneArc.tga",
            alertStyle       = "SIDES",
            consumedBy       = { "Arcane Missiles" },
        },
        {
            buffName         = "Arcane Blast",    -- a stack with each cast, up to 4
            spellIDs         = { 400573 },
            cdmIDs           = { 400574 },
            baseDuration     = 18,
            fixedTime        = true,             -- (the game: all of them end 18 sec "from time of initial application")
            alertTexturePath = IMG .. "ArcaneSealStage3.tga",
            -- the art builds with the stacks: a seal each for 1-3, and at 4
            -- the rune arc closes over them
            stackImages      = { IMG .. "ArcaneSealStage1.tga", IMG .. "ArcaneSealStage2.tga",
                                 IMG .. "ArcaneSealStage3.tga" },
            capImage         = IMG .. "ArcaneRunes.tga",
            alertStyle       = "SIDES2",
            charges          = 4,
            dotSlots         = 4,
            gainedBy         = { ["Arcane Blast"] = 1 },   -- (the game hides the count in combat: your casts are counted)
            -- ...and each stack adds 100% to Arcane Blast's own mana cost, which a
            -- fight leaves readable: the real count, and the moment it's gone, however
            -- it ends (Signal). Used once seen to hold out of combat (`verify`).
            castSignal       = { spell = 400574, perStack = -1, maxStacks = 4, verify = true },
            noMirror         = true,             -- (its aura is flagged as a debuff: the game can't draw it, section 9b)
            selfDebuff       = true,             -- ...and the buff scan looks in your debuffs for it (CheckProcs)
        },
        {
            buffName         = "Fingers of Frost",
            spellIDs         = { 400670, 400669 },
            cdmIDs           = { 400647 },
            baseDuration     = 15,
            alertTexturePath = IMG .. "FrostShards.tga",
            alertStyle       = "SIDES",
            charges          = 2,
            sidesByStacks    = true,             -- 1 stack: left side, 2 stacks: both sides
            consumedBy       = "ANY",
        },
        {
            buffName         = "Heating Up",      -- builds toward Hot Streak
            spellIDs         = { 400625 },
            cdmIDs           = { 400624 },
            baseDuration     = 20,
            alertTexturePath = IMG .. "FireBand.tga",
            alertStyle       = "BOTTOM",
            dotSlots         = 3,                -- stack dots underneath
            gameStacks       = true,             -- (its stacks come from crits: drawn by the game in a fight, Mirror.OnlyGameKnows)
            consumedBy       = { "Pyroblast" },
        },
        {
            buffName         = "Wake of Fire",    -- next Fire Blast after a kill crits more
            spellIDs         = { 1312934 },      -- (not in the Cooldown Manager: lit by your killing blow)
            alertTexturePath = IMG .. "FireSwoosh.tga",
            alertStyle       = "LEFT",
            consumedBy       = { "Fire Blast" },
            talent           = "Wake of Fire",
            predictOn        = "KILL",           -- your killing blow on a non-trivial enemy
            predictDuration  = 30,
        },
    },
    ["DRUID"] = {
        {
            buffName         = "Clearcasting",    -- Omen of Clarity
            spellIDs         = { 16870 },
            cdmIDs           = { 16864 },
            baseDuration     = 15,
            texture          = "Interface\\Icons\\Spell_Shadow_ManaBurn",
            alertTexturePath = IMG .. "WhiteStarburst.tga",
            alertStyle       = "TOP",
            consumedBy       = "ANY",
            sparedBy         = { "Wrath" },      -- (the game: "not consumed by Wrath")
        },
        {
            buffName         = "Nature's Grace",  -- 3 sec of faster casting after a spell crit
            spellIDs         = { 16886 },
            cdmIDs           = { 16880 },
            baseDuration     = 3,
            texture          = "Interface\\Icons\\Spell_Nature_NaturesBlessing",
            alertTexturePath = IMG .. "GreenVines.tga",
            alertStyle       = "SIDES",
        },
        {
            buffName         = "Eclipse",         -- Wrath speeds up your next Starfires
            spellIDs         = { 408255 },
            cdmIDs           = { 408248 },
            baseDuration     = 15,
            alertTexturePath = IMG .. "StarfallCrescent.tga",
            alertStyle       = "LEFT",
            charges          = 4,
            dotSlots         = 4,                -- up to 4 charges, shown as dots
            consumedBy       = { "Starfire" },
            gainedBy         = { ["Wrath"] = 2 }, -- each Wrath: the next 2 Starfires (stores up to 4)
        },
    },
    ["SHAMAN"] = {
        {
            buffName         = "Clearcasting",    -- Elemental Focus
            spellIDs         = { 16246 },
            cdmIDs           = { 16164 },
            baseDuration     = 15,
            texture          = "Interface\\Icons\\Spell_Shadow_ManaBurn",
            alertTexturePath = IMG .. "ElementalArc.tga",     -- (the four elements)
            alertStyle       = "TOP",
            consumedBy       = "ANY",
        },
        {
            buffName         = "Flurry",
            spellIDs         = { 16257 },
            cdmIDs           = { 16256 },
            cdmBlind         = true,             -- (the game's data ties that row to the talent, not to this buff)
            baseDuration     = 15,
            texture          = "Interface\\Icons\\Ability_GhoulFrenzy",
            alertTexturePath = IMG .. "BlueLightningStreak.tga",
            alertStyle       = "SIDES2",
        },
        {
            buffName         = "Maelstrom Weapon", -- stacks toward a faster, cheaper Lightning Bolt
            spellIDs         = { 408505 },
            baseDuration     = 30,
            -- its Cooldown Manager icon (from Forever 1.60.1.71427) hides the
            -- count in combat, but each stack takes 20% off Lightning Bolt's
            -- mana cost and cast time, which stay readable
            castSignal       = { spell = 403, perStack = 0.2, maxStacks = 5 },
            alertTexturePath = IMG .. "LightningWings.tga",  -- (stack count unknown)
            -- the art builds with the stacks: lightning stage 1-4, then the wings at 5
            stackImages      = { IMG .. "LightningStage1.tga", IMG .. "LightningStage2.tga", IMG .. "LightningStage3.tga",
                                 IMG .. "LightningStage4.tga", IMG .. "LightningWings.tga" },
            alertStyle       = "BOTTOM",
            dotSlots         = 5,                -- stacks up to 5, shown as dots
            soundStacks      = 5,                -- its sound when the 5th stack lands (Pips.SoundAt)
            consumedBy       = { "Lightning Bolt" },
        },
    },
    ["HUNTER"] = {
        {
            buffName         = "Quick Shots",     -- Deadly Aspects (was Improved Aspect of the Hawk)
            spellIDs         = { 6150 },
            cdmIDs           = { 19552 },
            baseDuration     = 12,
            texture          = "Interface\\Icons\\Ability_Warrior_InnerRage",
            alertTexturePath = IMG .. "ArrowStage3.tga",
            alertStyle       = "SIDES",
        },
        {
            buffName         = "Rapid Killing",   -- next Shot after a kill hits harder
            spellIDs         = { 415407 },
            cdmIDs           = { 415405 },
            baseDuration     = 20,
            alertTexturePath = IMG .. "ArrowVolleyArc.tga",
            alertStyle       = "TOP",
            consumedBy       = { "Aimed Shot", "Arcane Shot", "Multi-Shot", "Concussive Shot",
                                 "Scatter Shot", "Sniper Shot", "Tranquilizing Shot" },
        },
    },
    ["WARRIOR"] = {
        {
            -- On Forever: a 30% chance after any damaging hit (not every crit), so
            -- there's no trigger to guess it from in combat
            buffName         = "Enrage",
            spellIDs         = { 12880 },
            cdmIDs           = { 12317 },
            baseDuration     = 12,
            texture          = "Interface\\Icons\\Spell_Shadow_UnholyFrenzy",
            alertTexturePath = IMG .. "BloodOrbs.tga",
            alertStyle       = "SIDES",
        },
    },
    ["PRIEST"] = {
        {
            key              = "Searing Light",   -- (its settings from before kept)
            buffName         = "Holy Purpose",    -- from Searing Light: your next Holy Nova costs no Mana
            spellIDs         = { 1284536 },
            cdmIDs           = { 1284536 },
            baseDuration     = 10,
            alertTexturePath = IMG .. "HolyFlameArc.tga",
            alertStyle       = "TOP",
            consumedBy       = { "Holy Nova" },
        },
    },
    ["PALADIN"] = {
        {
            buffName         = "Infusion of Light", -- faster next Holy Light
            spellIDs         = { 437063 },
            cdmIDs           = { 426065 },
            baseDuration     = 15,
            alertTexturePath = IMG .. "RadiantFeathers.tga",
            alertStyle       = "TOP",
            consumedBy       = { "Holy Light" },
        },
    },
    ["ROGUE"] = {
        {
            buffName         = "Remorseless",     -- Remorseless Attacks
            spellIDs         = { 14143 },
            texture          = "Interface\\Icons\\Ability_FeignDeath",
            alertTexturePath = IMG .. "SmallRedSlash.tga",
            alertStyle       = "SIDES",
            consumedBy       = { "Sinister Strike", "Backstab", "Hemorrhage", "Ambush", "Riposte", "Ghostly Strike", "Mutilate" },
            talent           = "Remorseless Attacks",
            talentIDs        = { 14144 },
            predictOn        = "KILL",           -- your killing blow on a non-trivial enemy
            predictDuration  = 20,
            baseDuration     = 20,
        },
        -- (Cutthroat was removed from Forever at launch)
    },
}

-- Revelation, the weapon enchant (players asked for it): when a non-periodic
-- spell doesn't crit, a chance that your next one has more crit, for 15 sec.
-- Any class that casts spells can have it. Its buff comes in one number per
-- strength, and no Cooldown Manager list has it, so in a fight the game draws
-- it (section 9b); adding it by hand rarely got the right number.
for _, cls in ipairs({ "MAGE", "WARLOCK", "PRIEST", "DRUID", "SHAMAN", "PALADIN" }) do
    local list = PROC_DATA[cls]
    list[#list + 1] = {
        buffName         = "Revelation",
        spellIDs         = { 1248808, 1323377, 1323392, 1323400, 1323410, 1323418, 1323419 },
        baseDuration     = 15,
        alertTexturePath = IMG .. "GoldenSunArc.tga",
        alertStyle       = "RIGHT",
        consumedBy       = "ANY",
    }
end

-- The spells named in `consumedBy`, `sparedBy` and `gainedBy`, by ID, so a
-- cast matches in every client language (the cast event gives the game's own
-- name for the spell).
local CONSUMER_IDS = {
    ["Shadow Bolt"] = 686, ["Soul Fire"] = 6353, ["Arcane Missiles"] = 5143, ["Fire Blast"] = 2136,
    ["Starfire"] = 2912, ["Wrath"] = 5176, ["Lightning Bolt"] = 403, ["Aimed Shot"] = 19434,
    ["Arcane Shot"] = 3044, ["Multi-Shot"] = 2643, ["Concussive Shot"] = 5116, ["Scatter Shot"] = 19503,
    ["Tranquilizing Shot"] = 19801, ["Holy Nova"] = 15237, ["Holy Light"] = 635, ["Sinister Strike"] = 1752,
    ["Backstab"] = 53, ["Hemorrhage"] = 16511, ["Ambush"] = 8676, ["Riposte"] = 14251,
    ["Ghostly Strike"] = 14278, ["Mutilate"] = 1329, ["Sniper Shot"] = 1310687, ["Pyroblast"] = 11366,
    ["Arcane Blast"] = 400574,
}

local ACTION_PROCS = {
    ["ROGUE"] = {
        {
            buffName         = "Riposte",         -- after a parry
            spellName        = "Riposte",
            spellID          = 14251,
            reactOn          = { player = { PARRY = true } },
            cooldown         = 6,
            alertTexturePath = IMG .. "FlamingDagger.tga",
            alertStyle       = "LEFT",
        },
    },
    ["WARRIOR"] = {
        {
            buffName         = "Overpower",       -- after the target dodges
            spellName        = "Overpower",
            spellID          = 7384,
            reactOn          = { target = { DODGE = true } },
            stanceSwap       = true,              -- can also alert in Berserker/Defensive Stance (the player's choice)
            windowBuff       = 1289681,           -- ...there also while Bloodthrill's buff says it's ready (talent 1289682)
            cooldown         = 5,
            alertTexturePath = IMG .. "GlowingEyes.tga",
            alertStyle       = "TOP",
        },
        {
            buffName         = "Revenge",         -- after a block/dodge/parry
            spellName        = "Revenge",
            spellID          = 6572,
            reactOn          = { player = { BLOCK = true, DODGE = true, PARRY = true } },
            cooldown         = 5,
            alertTexturePath = IMG .. "GoldenFlameCrescent.tga",
            alertStyle       = "RIGHT",
        },
    },
    ["HUNTER"] = {
        {
            buffName         = "Counterattack",   -- after a parry (Survival talent)
            spellName        = "Counterattack",
            spellID          = 19306,
            reactOn          = { player = { PARRY = true } },
            cooldown         = 5,
            alertTexturePath = IMG .. "GoldenCrosshair.tga",
            alertStyle       = "TOP2",
        },
        {
            buffName         = "Mongoose Bite",   -- after you dodge, or Expose Prey (10 sec)
            spellName        = "Mongoose Bite",
            spellID          = 1495,
            reactOn          = { player = { DODGE = true } },
            cooldown         = 5,
            alertTexturePath = IMG .. "DarkRedStreaks.tga",
            alertStyle       = "RIGHT",
        },
    },
}

-- Fixed windows (seconds) for action procs; the alert clears when the window
-- elapses even if the ability is still usable. Overridable per proc in the UI.
local ACTION_PROC_DEFAULT_DURATIONS = {
    ["Overpower"]     = 5,
    ["Riposte"]       = 5,
    ["Revenge"]       = 5,
    ["Counterattack"] = 5,
    ["Mongoose Bite"] = 10,
}

-- Every alert image in img/ with its native size, offered in the per-proc
-- image picker. Generated from the folder: keep it in sync with the files
-- (a listed file that is missing shows blank).
local IMAGE_LIST = {
    { "ArcaneRunes", 256, 128 },          { "ArcaneSealStage1", 128, 256 },
    { "ArcaneSealStage2", 128, 256 },     { "ArcaneSealStage3", 128, 256 },
    { "ArrowStage1", 128, 256 },          { "ArrowStage2", 128, 256 },
    { "ArrowStage3", 128, 256 },          { "ArrowVolleyArc", 256, 128 },
    { "AutumnVines", 128, 256 },          { "BlazingStormArc", 256, 128 },
    { "BloodOrbs", 128, 256 },            { "BlueLightningStreak", 128, 256 },
    { "BrightGoldBlade", 128, 256 },      { "CrescentMoon", 128, 128 },
    { "CrescentMoonGlow", 128, 256 },     { "CrimsonClaws", 128, 256 },
    { "CrimsonStreakArc", 64, 128 },      { "DarkRedStreaks", 128, 256 },
    { "DemonEmberBand", 256, 128 },       { "DemonFireArc", 256, 128 },
    { "DivineRays", 256, 128 },           { "ElementalArc", 128, 256 },
    { "EmberArc", 128, 256 },             { "EmberCrown", 256, 128 },
    { "FelCrescent", 128, 256 },          { "FelFlame", 128, 256 },
    { "FelFlameStreaks", 128, 256 },      { "FelOoze", 128, 256 },
    { "FelStormArc", 256, 128 },          { "FireBand", 256, 128 },
    { "FireBurst", 256, 128 },            { "FireSwoosh", 256, 128 },
    { "FlameStreaks", 128, 256 },         { "FlamingDagger", 128, 256 },
    { "FrostBand", 256, 128 },            { "FrostFireArc", 128, 256 },
    { "FrostShards", 128, 256 },          { "GlowingEyes", 256, 128 },
    { "GoldenArrows", 128, 256 },         { "GoldenBubbleStream", 128, 256 },
    { "GoldenCrosshair", 256, 128 },      { "GoldenFlameCrescent", 128, 256 },
    { "GoldenLightningArc", 128, 256 },   { "GoldenLightningStreak", 128, 256 },
    { "GoldenRunes", 256, 128 },          { "GoldenShield", 128, 256 },
    { "GoldenSunArc", 128, 256 },         { "GoldenSword", 128, 256 },
    { "GoldenWingedEmblem", 256, 128 },   { "GreenFelBand", 256, 128 },
    { "GreenGlowArch", 256, 128 },        { "GreenMist", 128, 256 },
    { "GreenVines", 128, 256 },           { "HolyFlameArc", 256, 128 },
    { "IceWallArc", 128, 256 },           { "IcyBlueArc", 128, 256 },
    { "Invisible", 128, 256 },            { "JadeMist", 128, 256 },
    { "JadeSwirlCrescent", 128, 256 },    { "LightningStage1", 256, 128 },
    { "LightningStage2", 256, 128 },      { "LightningStage3", 256, 128 },
    { "LightningStage4", 256, 128 },      { "LightningWings", 256, 128 },
    { "OrangeStreakArc", 128, 256 },      { "PaleGoldBlade", 128, 256 },
    { "PinkRuneArc", 128, 256 },          { "PurpleComet", 256, 128 },
    { "PurpleFlameBand", 256, 128 },      { "PurpleThornBand", 256, 128 },
    { "RadiantFeathers", 256, 128 },      { "RedBoltSlash", 256, 128 },
    { "RedFlameCrescent", 128, 256 },     { "RedShield", 128, 256 },
    { "RedSlash", 256, 128 },             { "RunePlate", 256, 128 },
    { "ShadowNova", 256, 128 },           { "ShadowStar", 128, 256 },
    { "ShadowWisps", 128, 256 },          { "SilverEmblem", 128, 128 },
    { "SilverWispArc", 128, 256 },        { "SmallRedSlash", 128, 256 },
    { "StarfallCrescent", 128, 256 },     { "StormArc", 256, 128 },
    { "StormStones", 256, 128 },          { "StormVortexArc", 256, 128 },
    { "SunOrb", 128, 128 },               { "TidalArc", 256, 128 },
    { "VenomDrip", 128, 256 },            { "VioletSwirls", 128, 256 },
    { "VoidCrescent", 128, 256 },         { "WhiteArch", 256, 128 },
    { "WhiteArcSoft", 128, 256 },         { "WhiteCrescent", 128, 256 },
    { "WhiteDoubleArch", 256, 128 },      { "WhiteDoubleCrescent", 128, 256 },
    { "WhiteFlareArc", 128, 256 },        { "WhiteRuneArc", 128, 256 },
    { "WhiteSparkArc", 128, 256 },        { "WhiteStarburst", 256, 128 },
}
local IMAGE_SIZE = {}
for _, e in ipairs(IMAGE_LIST) do
    e.path  = IMG .. e[1] .. ".tga"
    e.label = (e[1]:gsub("_", " "):gsub("(%l)(%u)", "%1 %2"))
    IMAGE_SIZE[e.path:lower()] = { e[2], e[3] }
end

local DEFAULT_ALERT_TEXTURE = IMG .. "GoldenWingedEmblem.tga"

local SOUNDS = {
    { value = "none",        label = "No sound" },
    { value = "alert1",      label = "ProcDoc chime",   file = IMG .. "SpellAlert.ogg" },
    { value = "alert2",      label = "ProcDoc chime 2", file = IMG .. "SpellAlert2.ogg" },
    { value = "raidwarning", label = "Raid warning",    kitName = "RAID_WARNING",          kit = 8959 },
    { value = "readycheck",  label = "Ready check",     kitName = "READY_CHECK",           kit = 8960 },
    { value = "alarm",       label = "Alarm clock",     kitName = "ALARM_CLOCK_WARNING_3", kit = 12889 },
    { value = "ping",        label = "Map ping",        kitName = "MAP_PING",              kit = 3175 },
}
local SOUND_BY_KEY = {}
for _, s in ipairs(SOUNDS) do SOUND_BY_KEY[s.value] = s end

local SOUND_CHANNELS = {
    { value = "Master",   label = "Master" },
    { value = "SFX",      label = "Effects" },
    { value = "Dialog",   label = "Dialog" },
    { value = "Ambience", label = "Ambience" },
}

-- 4) Alert frames and layout
--    Every proc owns one alert object (created lazily), made of 1-2 "pieces"
--    (a mirrored left/right pair when "Both sides" is on). A piece is a Frame
--    holding the pulsing texture, a draggable countdown and edit handles.
--
--    Position: each proc has a free position (px, py = centre of its first
--    piece, relative to the screen centre) that the player sets by dragging
--    the alert. With "Both sides" the second piece mirrors it at (-px, py).
--    Until moved, a proc sits where its data `alertStyle` preset puts it.
--
--    Edit mode (options window open, or unlocked) makes alerts take the
--    mouse: drag to move, Shift+wheel to resize, drag the countdown to move
--    it, Shift+wheel over the countdown to resize it, right-click to edit.
local HORIZONTAL_STYLES = { TOP = true, TOP2 = true, CENTER = true, BOTTOM = true, BOTTOM2 = true }

-- Where alerts start and how big (until the player moves or resizes one):
-- side alerts level with your character, close in, top ones just above it,
-- at 0.85x the image's real size. (Taken from a well-arranged Rogue.)
local LAYOUT = { scale = 0.85, topY = 100, top2 = 60, sideX = 60, sideY = -20, outerX = 85,
                 -- the spots ProcDoc used before; 4.0 layouts were nudges from them
                 old = { topY = 70, top2 = 50, sideX = 60, sideY = -80, outerX = 50 } }

-- Preset positions (for defaults and the snap buttons; `old` for migrating
-- 4.0 settings, so those alerts stay where the player had them)
local function StyleAnchors(style, old)
    local L = old and LAYOUT.old or LAYOUT
    local t, s, sideY = L.topY, L.sideX, L.sideY
    if style == "TOP" then
        return { { x = 0, y = t } }
    elseif style == "TOP2" then
        return { { x = 0, y = t + L.top2 } }
    elseif style == "CENTER" then
        return { { x = 0, y = 0 } }
    elseif style == "BOTTOM" then
        return { { x = 0, y = -190 } }
    elseif style == "BOTTOM2" then
        return { { x = 0, y = -240 } }
    elseif style == "SIDES2" then
        return { { x = -(s + 50), y = sideY, pair = -1 }, { x = s + 50, y = sideY, pair = 1, flip = true } }
    elseif style == "SIDES3" then
        return { { x = -(s + 100), y = sideY, pair = -1 }, { x = s + 100, y = sideY, pair = 1, flip = true } }
    elseif style == "LEFT" then
        return { { x = -(s + L.outerX), y = sideY } }
    elseif style == "RIGHT" then
        return { { x = s + L.outerX, y = sideY, flip = true } }
    elseif style == "LEFT_INNER" then
        return { { x = -s, y = sideY } }
    elseif style == "RIGHT_INNER" then
        return { { x = s, y = sideY, flip = true } }
    end
    -- SIDES (default)
    return { { x = -s, y = sideY, pair = -1 }, { x = s, y = sideY, pair = 1, flip = true } }
end

local alerts      = {}      -- procKey -> alert object
local unlockMode  = false
local optionsOpen = false   -- set by the options window (section 13)

local function EditMode()
    return unlockMode or optionsOpen
end

-- Class colors for chat messages / UI accent / "Class color" timer option
local CLASS_COLORS = {
    ["WARRIOR"] = "ffc79c6e", ["PALADIN"] = "fff58cba", ["HUNTER"]  = "ffabd473",
    ["ROGUE"]   = "fffff569", ["PRIEST"]  = "ffffffff", ["SHAMAN"]  = "ff0070de",
    ["MAGE"]    = "ff69ccf0", ["WARLOCK"] = "ff9482c9", ["DRUID"]   = "ffff7d0a",
}
local classColor = "ffffffff"
local accentR, accentG, accentB = 1, 0.82, 0

local function ComputeAccent()
    classColor = CLASS_COLORS[playerClass] or "ffffffff"
    local c = _G.RAID_CLASS_COLORS and _G.RAID_CLASS_COLORS[playerClass]
    if c then
        accentR, accentG, accentB = c.r, c.g, c.b
    else
        accentR = tonumber(classColor:sub(3, 4), 16) / 255
        accentG = tonumber(classColor:sub(5, 6), 16) / 255
        accentB = tonumber(classColor:sub(7, 8), 16) / 255
    end
end

local function IsProcEnabled(proc)
    if proc.auto and not G.autoDetect then return false end
    local e = PS(proc.key).enabled
    if proc.defaultOff then return e == true end   -- listed from the Cooldown Manager: off until ticked
    return e ~= false
end

-- Reminders: a buff set to "remind me when it's missing" (per-proc setting
-- remind = "missing") shows its alert while the buff is NOT there, in and out
-- of combat alike. Detection is unchanged: sources still mean "the buff is
-- there", only the alert flips. Grouped in one table to spare main-chunk locals.
local Remind = { quietUntil = math.huge }

function Remind.Is(proc)
    return not proc.isAction and PS(proc.key).remind == "missing"
end

-- Not while dead or a ghost, and not in the first seconds after zoning
function Remind.ConditionOK()
    if GetTime() < Remind.quietUntil then return false end
    local dead = SafeCall(UnitIsDeadOrGhost, "player")
    return not (Readable(dead) and dead)
end

-- In combat? Kept from the combat events (InCombatLockdown isn't true yet
-- while PLAYER_REGEN_DISABLED runs)
function Remind.InCombat()
    if Remind.inCombat == nil then
        Remind.inCombat = Clean(SafeCall(UnitAffectingCombat, "player")) == true
    end
    return Remind.inCombat
end

-- Whether an alert should be up: normally while any source says the proc is
-- on; for a reminder, while nothing says the buff is there
function Remind.WantLive(a)
    if not IsProcEnabled(a.proc) then return false end
    local ps = PS(a.proc.key)
    if ps.combatOnly and not Remind.InCombat() then return false end   -- "Only in combat"
    if ps.oocOnly and Remind.InCombat() then return false end          -- "Only out of combat"
    local any = next(a.sources) ~= nil
    if not Remind.Is(a.proc) then return any and not (Remind.Below and Remind.Below(a)) end
    return (not any) and Remind.ConditionOK()
end

local function ProcIcon(proc)
    local icon
    if proc.spellID then icon = GetSpellIconCompat(proc.spellID) end
    if not icon and proc.spellIDs then icon = GetSpellIconCompat(proc.spellIDs[1]) end
    if not icon then icon = GetSpellIconCompat(proc.spellName or proc.buffName) end
    if not icon then icon = proc.seenIcon or proc.texture end
    return icon
end

-- Resolves the texture for a proc: returns texture, width, height, isIcon
local function ResolveImage(proc)
    local img = PS(proc.key).image
    if proc.imagePreview then img = proc.imagePreview.value end   -- hovered in the image picker
    if img == "ICON" then
        local icon = ProcIcon(proc)
        if icon then return icon, 96, 96, true end
        img = nil
    elseif img == "BLIZZARD" then
        img = proc.blizzardArt
    end
    if img == nil then img = proc.alertTexturePath or proc.blizzardArt or DEFAULT_ALERT_TEXTURE end
    local size = type(img) == "string" and IMAGE_SIZE[img:lower()]
    if size then return img, size[1], size[2], false end
    return img, nil, nil, false
end

-- Sets tex coords for a clockwise rotation (0/90/180/270) followed by an
-- optional on-screen horizontal mirror. Returns the four corners it used
-- (upper left, lower left, upper right, lower right of what's on screen),
-- which the fade (Pips.DrawArt) cuts the picture from.
local function ApplyTexCoord(tex, flip, isIcon, rotation)
    local l, r, t, b = 0, 1, 0, 1
    if isIcon then l, r, t, b = 0.08, 0.92, 0.08, 0.92 end
    local UL, LL, UR, LR = { l, t }, { l, b }, { r, t }, { r, b }
    for _ = 1, math.floor(((rotation or 0) % 360) / 90) do
        UL, UR, LR, LL = LL, UL, UR, LR
    end
    if flip then
        UL, UR = UR, UL
        LL, LR = LR, LL
    end
    tex:SetTexCoord(UL[1], UL[2], LL[1], LL[2], UR[1], UR[2], LR[1], LR[2])
    return UL, LL, UR, LR
end

local ROTATION_OPTIONS = {
    { value = "auto", label = "Auto (face outward)" },
    { value = 0,      label = "None" },
    { value = 90,     label = "90° clockwise" },
    { value = 180,    label = "180°" },
    { value = 270,    label = "90° counter-clockwise" },
}

-- Where a proc sits: x, y of its first piece, whether it's a mirrored pair,
-- and its region ("SIDE" art faces left/right, "TB" art faces up/down),
-- which drives Auto rotation and mirroring.
local function ProcPlacement(proc)
    local s = PS(proc.key)
    local style = proc.alertStyle or "SIDES"
    local anchors = StyleAnchors(style)
    local base = anchors[1]
    local both = s.both
    if both == nil then both = (#anchors == 2) end
    local region = s.region or ((both or not HORIZONTAL_STYLES[style]) and "SIDE" or "TB")
    return s.px or base.x, s.py or base.y, both, region
end

-- Works out how one piece is drawn: rotation, mirror, and on-screen
-- width/height (swapped for 90/270). "Auto" turns art so its top faces away
-- from the screen centre -- a wide banner stands up on the sides, a tall arc
-- lies down on top, bottom art faces downward -- and side art on the right
-- half of the screen is mirrored so it faces outward.
local function PieceOrientation(region, x, y, w, h, s)
    local rot, extraFlip = s.rotation, false
    local autoFlip = (region == "SIDE") and x > 2
    if rot == nil then
        rot = 0
        local isBottom = (region ~= "SIDE") and y < -60
        if region == "SIDE" then
            if w > h then rot = 270 end
        elseif h > w then
            rot = isBottom and 270 or 90
        elseif w > h and isBottom then
            rot, extraFlip = 180, true      -- 180 + mirror = vertical flip
        end
    end
    local flip = (autoFlip ~= (s.flip and true or false)) ~= extraFlip
    if rot == 90 or rot == 270 then w, h = h, w end
    return rot, flip, w, h
end

-- Countdown styling ------------------------------------------------------
local FONT_CHOICES = {
    { value = "FRIZ",     label = "Friz Quadrata (default)", path = "Fonts\\FRIZQT__.TTF" },
    { value = "ARIALN",   label = "Arial Narrow",            path = "Fonts\\ARIALN.TTF" },
    { value = "SKURRI",   label = "Skurri",                  path = "Fonts\\skurri.ttf" },
    { value = "MORPHEUS", label = "Morpheus",                path = "Fonts\\MORPHEUS.TTF" },
}
local FONT_PATH = {}
for _, f in ipairs(FONT_CHOICES) do FONT_PATH[f.value] = f.path end

local OUTLINE_CHOICES = {
    { value = "THICKOUTLINE", label = "Thick outline" },
    { value = "OUTLINE",      label = "Thin outline" },
    { value = "NONE",         label = "No outline" },
}

local COLOR_CHOICES = {
    { value = "gold",   label = "Gold",        rgb = { 1, 0.92, 0.55 } },
    { value = "white",  label = "White",       rgb = { 1, 1, 1 } },
    { value = "yellow", label = "Yellow",      rgb = { 1, 0.85, 0 } },
    { value = "orange", label = "Orange",      rgb = { 1, 0.55, 0.1 } },
    { value = "red",    label = "Red",         rgb = { 1, 0.3, 0.25 } },
    { value = "green",  label = "Green",       rgb = { 0.35, 1, 0.35 } },
    { value = "blue",   label = "Blue",        rgb = { 0.4, 0.75, 1 } },
    { value = "purple", label = "Purple",      rgb = { 0.8, 0.5, 1 } },
    { value = "class",  label = "Class color" },
}
local COLOR_BY_KEY = {}
for _, c in ipairs(COLOR_CHOICES) do COLOR_BY_KEY[c.value] = c end

local function ColorRGB(key)
    if key == "class" then return accentR, accentG, accentB end
    local c = (COLOR_BY_KEY[key] or COLOR_BY_KEY.gold).rgb
    return c[1], c[2], c[3]
end

-- UI units per physical screen pixel for frames parented to UIParent.
-- Alert sizes are multiplied by this so 1.00x draws an image at its real
-- pixel size (WoW's UI units are larger than a pixel on most screens, which
-- used to stretch the art, e.g. 256px -> ~480px at 1440p).
local REF_PIXEL_FACTOR = 768 / 1080      -- 1080p at UI scale 1, for font sizing
local function PixelFactor()
    local _, physH = SafeCall(GetPhysicalScreenSize)
    physH = Clean(physH)
    local scale = UIParent:GetEffectiveScale()
    if type(physH) ~= "number" or physH <= 0 or not scale or scale <= 0 then return 1 end
    return 768 / (physH * scale)
end

-- Font path, size and outline for a proc's countdown. A per-proc size is
-- used as-is; otherwise the global size scales with the alert's on-screen
-- size (normalised so it looks the same at every resolution).
local function TimerFont(proc, scale)
    local s = PS(proc.key)
    local size = s.timerSize
    if not size then
        local f = (scale or 1) * PixelFactor() / REF_PIXEL_FACTOR
        size = math.floor((G.timerTextSize or 26) * math.min(math.max(f, 0.5), 1.6) + 0.5)
    end
    local outline = G.timerOutline or "THICKOUTLINE"
    if outline == "NONE" then outline = "" end
    return FONT_PATH[G.timerFont] or FONT_PATH.FRIZ, math.max(6, size), outline
end

local function RoundTo(v, step)
    return math.floor(v / step + 0.5) * step
end

-- Stack dots ---------------------------------------------------------------
-- Buff procs with stacks get a row of dots (filled = stacks you have, dim =
-- the rest up to "Number of dots" or the most seen). Grouped in one table to
-- spare main-chunk locals.
local Pips = { TEX = "Interface\\AddOns\\ProcDoc\\ProcDoc_Pip" }   -- tools/make_icon.py

-- A proc's own dot shape (pips/: tools/make_pips.py, and the elements
-- tools/make_element_pips.py, all white and tinted by Dot color; Round is the
-- original dot) and how its row of dots is laid out, both picked on its Stacks page
Pips.SHAPES = { { value = "round", label = "Round" }, { value = "ring", label = "Ring", file = "Ring" },
    { value = "diamond", label = "Diamond", file = "Diamond" }, { value = "square", label = "Square", file = "Square" },
    { value = "star", label = "Star", file = "Star" }, { value = "bar", label = "Bar", file = "Bar" },
    { value = "drop", label = "Drop", file = "Drop" },
    { value = "fire", label = "Fire", file = "Fire" }, { value = "frost", label = "Frost", file = "Frost" },
    { value = "lightning", label = "Lightning", file = "Lightning" }, { value = "arcane", label = "Arcane", file = "Arcane" },
    { value = "nature", label = "Nature", file = "Nature" }, { value = "shadow", label = "Shadow", file = "Shadow" },
    { value = "light", label = "Light", file = "Light" }, { value = "fel", label = "Fel", file = "Fel" },
    { value = "blood", label = "Blood", file = "Blood" }, { value = "poison", label = "Poison", file = "Poison" } }
Pips.LAYOUTS = { { value = "row", label = "In a row" }, { value = "column", label = "In a column (filling upward)" },
    { value = "curve", label = "Curved row (bowing toward the alert)" },
    { value = "vcurve", label = "Curved column (bowing toward the alert)" } }
function Pips.ShapeTex(value)
    for _, sh in ipairs(Pips.SHAPES) do
        if sh.value == value and sh.file then return "Interface\\AddOns\\ProcDoc\\pips\\" .. sh.file end
    end
    return Pips.TEX
end
function Pips.Tex(proc) return Pips.ShapeTex(PS(proc.key).pipShape) end

-- Where dot k of `slots` sits, from the middle of the group: in a row (the
-- original), a column filling upward, or either bent into a gentle curve whose
-- ends bow toward the alert (`bow`, from Pips.Bow: which way they bend)
function Pips.Offset(layout, k, slots, size, bow)
    local along = (k - (slots + 1) / 2) * size * 1.35
    if layout == "column" then return 0, along end
    if layout == "curve" or layout == "vcurve" then
        local r = math.max(slots, 3) * size * 1.35 * 0.85
        local t = along / r
        local bend = (bow or 1) * r * (1 - math.cos(t))
        if layout == "vcurve" then return bend, r * math.sin(t) end
        return r * math.sin(t), bend
    end
    return along, 0
end
-- The way a curve's ends bend, toward the alert. A curved row: up (1) when the
-- dots are below it, down (-1) above it. A curved column: left (-1) when the
-- dots are to the right of their piece (`side`: -1 for a pair's mirrored
-- piece), right (1) to its left; straight under it, toward the middle of the
-- screen (`px`: the piece's place), so a pair reads ( ).
function Pips.Bow(s, side, px)
    if s.pipLayout == "vcurve" then
        local dx = (s.pipX or 0) * (side or 1)
        if dx == 0 then dx = px or 0 end
        return (dx > 0) and -1 or 1
    end
    return ((s.pipY or -0.6) > 0) and -1 or 1
end

-- "Play the sound at (stacks)": a stacking buff's sound waits for this many
-- stacks instead of playing when its alert first shows (Maelstrom Weapon: 5).
-- nil: as soon as it shows. The player's pick, else the proc's own.
function Pips.SoundAt(proc)
    if proc.isAction or Remind.Is(proc) then return nil end
    local v = PS(proc.key).soundStacks
    if v == nil then v = proc.soundStacks end
    return (v and v > 1) and v or nil
end
-- Hold the sound back now? Only when a real stack count is known and short
-- of it (no count, or only charges ProcDoc counts itself: at once, as before).
function Pips.HoldSound(a)
    local at = Pips.SoundAt(a.proc)
    if not at then return false end
    local n, src = Pips.Count(a)
    return (src and n and n < at) and true or false
end

-- Buff alerts the game draws itself while it hides your buffs (section 9b).
-- Declared here: showing an alert first asks whether the game has it.
local Mirror = { sets = {}, touch = {}, dirty = true }
function Mirror.Owns(proc)
    local set = Mirror.sets[proc.key]
    return set ~= nil and set.on == true
end
-- `cdmBlind`: the Cooldown Manager lists the proc, but the game's own data
-- (CooldownSetLinkedSpell) ties that row to the talent and not to the buff
-- (Flurry, Decimation), so its icon can't be trusted to light with the buff.
-- When the game can draw the proc itself, that is used and the icon ignored.
function Mirror.Prefers(proc)
    return ((proc.cdmBlind or Mirror.RowBlind(proc)) and Mirror.Covers ~= nil and Mirror.Covers(proc)) and true or false
end
-- The same, found out rather than marked: the buff ProcDoc reads out of combat has
-- never been one its row lists (a player's Improved Stormstrike: the row is the
-- talent 1223031, the buff it gives is 1238931, so the icon never lit in a fight
-- and nothing showed until the fight ended). Blizzard's icon lights only for a
-- buff whose number is its row's spell, one of its overrides or linked spells
-- (what CDM.SpellIDs reads). Read once with a number the row lists, it can see
-- it, for good. Checked against the built-ins: exactly Flurry and Decimation (the
-- two marked by hand) have rows that can't see their buff.
function Mirror.RowBlind(proc)
    local all = ProcDocDB and ProcDocDB.rowSight and ProcDocDB.rowSight[playerClass]
    return (all and all[proc.key] == false) and true or false
end

function Pips.Enabled(proc)
    return not proc.isAction and not Remind.Is(proc) and PS(proc.key).stackDots ~= false
end

-- Stacks right now: the buff's own count when readable (or the Cooldown
-- Manager's), else the charges left by our own counting while buffs are hidden
Pips.SOURCES = { "signal", "aura", "cdm", "sim" }
function Pips.Count(a)
    for _, name in ipairs(Pips.SOURCES) do
        local src = a.sources[name]
        if src and src.stacks then return src.stacks, src end
    end
    local src = a.sources.aura or a.sources.cdm
    return src and src.charges, nil
end

-- ("Show the alert at (stacks)": Remind.Below, with the spell signals in section 9)

-- "One side per stack" (pairs): the second side shows only at 2+ stacks
function Pips.SidesByStacks(proc)
    local v = PS(proc.key).sidesByStacks
    if v == nil then v = proc.sidesByStacks end
    return v and not proc.isAction and true or false
end

-- Dot size: per-proc if set (the Stacks page's "Dot size", or Shift + wheel over
-- them), else it grows and shrinks with the alert, as far as the alert does
-- (it stopped at 1.6 x: a player's big alert had small dots)
function Pips.Size(proc, scale)
    local s = PS(proc.key)
    if s.pipSize then return s.pipSize end
    local f = (scale or 1) * PixelFactor() / REF_PIXEL_FACTOR
    return math.floor(11 * math.min(math.max(f, 0.6), 4) + 0.5)
end

-- Lays out `slots` dots with `filled` lit; the newest dot pops for 0.3s.
-- Shape and layout come from the proc (pf.tex, pf.layout, pf.bow: LayoutAlert).
function Pips.Draw(pf, filled, slots, r, g, b, sinceGain, alpha)
    local size = pf.size or 11
    local tex, layout, bow = pf.tex or Pips.TEX, pf.layout or "row", pf.bow or 1
    local w, h = 16, size + 6                       -- (the box the dots are dragged by)
    for k = 1, slots do
        local d = pf.dots[k]
        if not d then
            d = pf:CreateTexture(nil, "ARTWORK")
            pf.dots[k] = d
        end
        if d.shapeTex ~= tex then
            d:SetTexture(tex)
            d.shapeTex = tex
        end
        local ox, oy = Pips.Offset(layout, k, slots, size, bow)
        w, h = math.max(w, 2 * math.abs(ox) + size), math.max(h, 2 * math.abs(oy) + size + 6)
        d:ClearAllPoints()
        d:SetPoint("CENTER", pf, "CENTER", ox, oy)
        local sz = size
        if k == filled and sinceGain < 0.3 then sz = size * (1 + 0.8 * (1 - sinceGain / 0.3)) end
        d:SetSize(sz, sz)
        if k <= filled then
            d:SetVertexColor(r, g, b, alpha)
        else
            d:SetVertexColor(0.5, 0.5, 0.55, 0.35 * alpha)
        end
        d:Show()
    end
    pf:SetSize(w, h)
    for k = slots + 1, #pf.dots do pf.dots[k]:Hide() end
end


local LayoutAlert -- forward

-- Edit-mode hover help
local function ShowEditTip(owner, title, ...)
    GameTooltip:SetOwner(owner, "ANCHOR_CURSOR")
    GameTooltip:SetText(title, 1, 1, 1)
    for i = 1, select("#", ...) do
        GameTooltip:AddLine((select(i, ...)), 0.85, 0.85, 0.85)
    end
    GameTooltip:Show()
end

local function PieceTip(p)
    local s = PS(p.alert.proc.key)
    ShowEditTip(p, p.alert.proc.buffName,
        "Drag: move",
        string.format("Shift + mouse wheel: size (%.2fx)", s.scale or LAYOUT.scale),
        "Right-click: settings")
end

local function TimerTip(tf)
    local p = tf:GetParent()
    local _, size = TimerFont(p.alert.proc, (PS(p.alert.proc.key).scale or LAYOUT.scale) * (G.masterScale or 1))
    ShowEditTip(tf, "Countdown",
        "Drag: move it on the alert",
        string.format("Shift + mouse wheel: text size (%d)", size))
end

-- While a pair is dragged, keep its mirror in step
local function PieceDragUpdate(self)
    local a = self.alert
    if a.numPieces < 2 then return end
    local other = a.pieces[3 - self.index]
    local cx, cy = self:GetCenter()
    local ux, uy = ProcDoc:GetCenter()
    if not cx or not ux or not other then return end
    other:ClearAllPoints()
    other:SetPoint("CENTER", ProcDoc, "CENTER", -(cx - ux), cy - uy)
end

local function OnPieceDragStop(p)
    p:StopMovingOrSizing()
    p:SetScript("OnUpdate", nil)
    local a = p.alert
    local cx, cy = p:GetCenter()
    local ux, uy = ProcDoc:GetCenter()
    if not cx or not ux then return end
    local x, y = cx - ux, cy - uy
    if p.index == 2 then x = -x end
    if math.abs(x) < 8 then x = 0 end          -- snap to the centre lines
    if math.abs(y) < 8 then y = 0 end
    local s = PSW(a.proc.key)
    s.px, s.py = math.floor(x + 0.5), math.floor(y + 0.5)
    LayoutAlert(a)
    if RefreshOptions then RefreshOptions() end
end

local function OnTimerDragStop(tf)
    tf:StopMovingOrSizing()
    local p = tf:GetParent()
    local a = p.alert
    local tx, ty = tf:GetCenter()
    local cx, cy = p:GetCenter()
    if not tx or not cx or not p.baseW or p.baseW == 0 then return end
    local ox, oy = (tx - cx) / p.baseW, (ty - cy) / p.baseH
    if p.index == 2 then ox = -ox end
    if math.abs(ox) < 0.04 then ox = 0 end
    if math.abs(oy) < 0.04 then oy = 0 end
    local s = PSW(a.proc.key)
    s.timerX = (ox ~= 0) and RoundTo(ox, 0.01) or nil
    s.timerY = (oy ~= 0) and RoundTo(oy, 0.01) or nil
    LayoutAlert(a)
    if RefreshOptions then RefreshOptions() end
end

local function OnPieceWheel(p, delta)
    if not EditMode() or not (IsShiftKeyDown and IsShiftKeyDown()) then return end
    local s = PSW(p.alert.proc.key)
    local v = RoundTo(math.min(4, math.max(0.25, (s.scale or LAYOUT.scale) + delta * 0.05)), 0.01)
    s.scale = (math.abs(v - LAYOUT.scale) > 0.001) and v or nil
    LayoutAlert(p.alert)
    PieceTip(p)
    if RefreshOptions then RefreshOptions() end
end

local function OnTimerWheel(tf, delta)
    if not EditMode() or not (IsShiftKeyDown and IsShiftKeyDown()) then return end
    local p = tf:GetParent()
    local proc = p.alert.proc
    local _, size = TimerFont(proc, (PS(proc.key).scale or LAYOUT.scale) * (G.masterScale or 1))
    PSW(proc.key).timerSize = math.min(80, math.max(6, size + delta))
    LayoutAlert(p.alert)
    TimerTip(tf)
    if RefreshOptions then RefreshOptions() end
end

function Pips.Tip(pf)
    local p = pf:GetParent()
    local size = Pips.Size(p.alert.proc, (PS(p.alert.proc.key).scale or LAYOUT.scale) * (G.masterScale or 1))
    ShowEditTip(pf, "Stack dots", "Drag: move them on the alert",
        string.format("Shift + mouse wheel: size (%d)", size))
end

function Pips.OnDragStop(pf)
    pf:StopMovingOrSizing()
    local p = pf:GetParent()
    local tx, ty = pf:GetCenter()
    local cx, cy = p:GetCenter()
    if not tx or not cx or not p.baseW or p.baseW == 0 then return end
    local ox, oy = (tx - cx) / p.baseW, (ty - cy) / p.baseH
    if p.index == 2 then ox = -ox end
    if math.abs(ox) < 0.04 then ox = 0 end
    local s = PSW(p.alert.proc.key)
    s.pipX = (ox ~= 0) and RoundTo(ox, 0.01) or nil
    s.pipY = RoundTo(oy, 0.01)
    LayoutAlert(p.alert)
    if RefreshOptions then RefreshOptions() end
end

function Pips.OnWheel(pf, delta)
    if not EditMode() or not (IsShiftKeyDown and IsShiftKeyDown()) then return end
    local p = pf:GetParent()
    local proc = p.alert.proc
    local size = Pips.Size(proc, (PS(proc.key).scale or LAYOUT.scale) * (G.masterScale or 1))
    PSW(proc.key).pipSize = math.min(60, math.max(4, size + delta))
    LayoutAlert(p.alert)
    Pips.Tip(pf)
    if RefreshOptions then RefreshOptions() end
end

local function CreatePiece(a, index)
    local p = CreateFrame("Frame", nil, UIParent)
    p:SetFrameStrata("MEDIUM")
    p:SetMovable(true)
    p:SetClampedToScreen(true)
    p:EnableMouse(false)
    p:EnableMouseWheel(false)
    p:RegisterForDrag("LeftButton")
    p.alert, p.index = a, index

    p.bounds = p:CreateTexture(nil, "BACKGROUND")
    p.bounds:SetAllPoints()
    p.bounds:SetColorTexture(0.2, 0.7, 1, 0.12)
    p.bounds:Hide()

    p.tex = p:CreateTexture(nil, "ARTWORK")
    p.tex:SetPoint("CENTER")

    -- The fade (Pips.DrawArt) shares the art between two textures that meet at
    -- its line: `tex` has the part the line hasn't reached, `dim` the part it has
    p.dim = p:CreateTexture(nil, "ARTWORK")
    p.dim:Hide()
    p.dim2 = p:CreateTexture(nil, "ARTWORK")      -- (the other end's part, when the line closes to the middle)
    p.dim2:Hide()

    -- Additive copy of the art used for the pop-in flash
    p.flash = p:CreateTexture(nil, "OVERLAY")
    p.flash:SetPoint("CENTER")
    p.flash:SetBlendMode("ADD")
    p.flash:Hide()

    -- The countdown lives in its own small frame so it can be dragged
    local tf = CreateFrame("Frame", nil, p)
    tf:SetSize(40, 30)
    tf:SetFrameLevel(p:GetFrameLevel() + 5)
    tf:SetMovable(true)
    tf:SetClampedToScreen(true)
    tf:EnableMouse(false)
    tf:EnableMouseWheel(false)
    tf:RegisterForDrag("LeftButton")
    tf.bg = tf:CreateTexture(nil, "BACKGROUND")
    tf.bg:SetAllPoints()
    tf.bg:SetColorTexture(1, 0.85, 0.2, 0.14)
    tf.bg:Hide()
    p.timer = tf:CreateFontString(nil, "OVERLAY")
    p.timer:SetFont(FONT_PATH.FRIZ, G.timerTextSize or 26, "THICKOUTLINE")
    p.timer:SetPoint("CENTER")
    p.timerFrame = tf
    tf:Hide()

    -- Stack dots: another draggable child frame
    local pf = CreateFrame("Frame", nil, p)
    pf:SetSize(40, 14)
    pf:SetFrameLevel(p:GetFrameLevel() + 6)
    pf:SetMovable(true)
    pf:SetClampedToScreen(true)
    pf:EnableMouse(false)
    pf:EnableMouseWheel(false)
    pf:RegisterForDrag("LeftButton")
    pf.bg = pf:CreateTexture(nil, "BACKGROUND")
    pf.bg:SetAllPoints()
    pf.bg:SetColorTexture(0.4, 1, 0.5, 0.14)
    pf.bg:Hide()
    pf.dots = {}
    p.pipFrame = pf
    pf:Hide()
    pf:SetScript("OnDragStart", function(self) if EditMode() then self:StartMoving() end end)
    pf:SetScript("OnDragStop", Pips.OnDragStop)
    pf:SetScript("OnMouseWheel", Pips.OnWheel)
    pf:SetScript("OnEnter", function(self) if EditMode() then Pips.Tip(self) end end)
    pf:SetScript("OnLeave", function() GameTooltip:Hide() end)

    p.label = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    p.label:SetPoint("BOTTOM", p, "TOP", 0, 2)
    p.label:Hide()

    p:SetScript("OnDragStart", function(self)
        if not EditMode() then return end
        self:StartMoving()
        self:SetScript("OnUpdate", PieceDragUpdate)
    end)
    p:SetScript("OnDragStop", OnPieceDragStop)
    p:SetScript("OnMouseUp", function(self, button)
        if EditMode() and button == "RightButton" and OpenOptions then
            OpenOptions(self.alert.proc.key)
        end
    end)
    p:SetScript("OnMouseWheel", OnPieceWheel)
    p:SetScript("OnEnter", function(self) if EditMode() then PieceTip(self) end end)
    p:SetScript("OnLeave", function() GameTooltip:Hide() end)

    tf:SetScript("OnDragStart", function(self) if EditMode() then self:StartMoving() end end)
    tf:SetScript("OnDragStop", OnTimerDragStop)
    tf:SetScript("OnMouseWheel", OnTimerWheel)
    tf:SetScript("OnEnter", function(self) if EditMode() then TimerTip(self) end end)
    tf:SetScript("OnLeave", function() GameTooltip:Hide() end)

    p:Hide()
    a.pieces[index] = p
    return p
end

-- The full-stacks piece (`capImage`): one more image that joins the alert
-- when its stacks go past the last of its `stackImages` (Arcane Blast's rune
-- arc at 4, over its seals). It sits above the middle of the alert, a top
-- row higher, at the alert's own size, and comes and goes with the stacks
-- (section 5). It moves with the alert; dragged, it keeps its own distance
-- from it (capX, capY). Not with the player's own image: that's shown as it is.
function Pips.CapDragStop(c)
    c:StopMovingOrSizing()
    local cx, cy = c:GetCenter()
    local ux, uy = ProcDoc:GetCenter()
    if not cx or not ux then return end
    local dx, dy = math.floor(cx - ux - c.homeX + 0.5), math.floor(cy - uy - c.homeY + 0.5)
    if math.abs(dx) < 8 then dx = 0 end          -- snap back to its own spot
    if math.abs(dy) < 8 then dy = 0 end
    local s = PSW(c.alert.proc.key)
    s.capX, s.capY = (dx ~= 0) and dx or nil, (dy ~= 0) and dy or nil
    LayoutAlert(c.alert)
    if RefreshOptions then RefreshOptions() end
end

function Pips.CapLayout(a, s, x, y, both, pixelScale)
    local img = a.proc.capImage
    local c = a.cap
    if not img or s.image then
        if c then c:Hide() end
        a.capOn = nil
        return
    end
    if not c then
        c = CreateFrame("Frame", nil, UIParent)
        c:SetFrameStrata("MEDIUM")
        c:SetMovable(true)
        c:SetClampedToScreen(true)
        c:EnableMouse(false)
        c:RegisterForDrag("LeftButton")
        c.alert = a
        c.bounds = c:CreateTexture(nil, "BACKGROUND")
        c.bounds:SetAllPoints()
        c.bounds:SetColorTexture(0.2, 0.7, 1, 0.12)
        c.bounds:Hide()
        c.tex = c:CreateTexture(nil, "ARTWORK")
        c.tex:SetPoint("CENTER")
        c.flash = c:CreateTexture(nil, "OVERLAY")
        c.flash:SetPoint("CENTER")
        c.flash:SetBlendMode("ADD")
        c.flash:Hide()
        c:SetScript("OnDragStart", function(self) if EditMode() then self:StartMoving() end end)
        c:SetScript("OnDragStop", Pips.CapDragStop)
        c:SetScript("OnMouseUp", function(self, button)
            if EditMode() and button == "RightButton" and OpenOptions then
                OpenOptions(self.alert.proc.key)
            end
        end)
        c:SetScript("OnEnter", function(self)
            if EditMode() then
                ShowEditTip(self, self.alert.proc.buffName .. " at full stacks", "Drag: move", "Right-click: settings")
            end
        end)
        c:SetScript("OnLeave", function() GameTooltip:Hide() end)
        c:Hide()
        a.cap = c
    end
    local size = IMAGE_SIZE[img:lower()]
    c.baseW, c.baseH = (size and size[1] or 256) * pixelScale, (size and size[2] or 128) * pixelScale
    c:SetSize(c.baseW, c.baseH)
    c.homeX, c.homeY = both and 0 or x, y + LAYOUT.topY + LAYOUT.top2 - LAYOUT.sideY
    c:ClearAllPoints()
    c:SetPoint("CENTER", ProcDoc, "CENTER", c.homeX + (s.capX or 0), c.homeY + (s.capY or 0))
    c.tex:SetTexture(img)
    c.flash:SetTexture(img)
    c:EnableMouse(EditMode())
    c.bounds:SetShown(unlockMode)
end

-- Draws it: opacity and size like the alert's own pieces, and its flash
function Pips.CapDraw(c, alpha, size, flashA, flashSize)
    c.tex:SetAlpha(alpha)
    c.tex:SetSize(c.baseW * size, c.baseH * size)
    if flashA > 0.01 then
        c.flash:SetAlpha(flashA)
        c.flash:SetSize(c.baseW * flashSize, c.baseH * flashSize)
        c.flash:Show()
    else
        c.flash:Hide()
    end
    c:Show()
end

LayoutAlert = function(a)
    local proc = a.proc
    local s    = PS(proc.key)
    local x, y, both, region = ProcPlacement(proc)
    local img, w, h, isIcon = ResolveImage(proc)
    if not w then
        if region == "TB" then w, h = 256, 128 else w, h = 128, 256 end
    end
    local scale = (s.scale or LAYOUT.scale) * (G.masterScale or 1)
    local fontPath, fontSize, outline = TimerFont(proc, scale)
    local pixelScale = scale * PixelFactor()
    local pipSize = Pips.Size(proc, scale)
    local fontKey = fontPath .. fontSize .. outline
    local count = both and 2 or 1
    -- per-stack art (section 5) starts at the stacks it has: drawn first with its
    -- own art, Maelstrom Weapon's first stack showed the 5-stack wings for a frame
    local stackImgs, n = (not s.image) and proc.stackImages, a.live and Pips.Count(a)
    local first = (stackImgs and n) and stackImgs[math.max(1, math.min(#stackImgs, n))] or img

    for i = 1, count do
        local p = a.pieces[i] or CreatePiece(a, i)
        local px = (i == 2) and -x or x
        local rot, flip, dw, dh = PieceOrientation(region, px, y, w, h, s)
        p:ClearAllPoints()
        p:SetPoint("CENTER", ProcDoc, "CENTER", px, y)
        p.baseW, p.baseH = dw * pixelScale, dh * pixelScale
        p:SetSize(p.baseW, p.baseH)
        Pips.Unsplit(p)                           -- (a fade in progress starts over from the whole picture)
        p.tex:SetTexture(first)
        p.dim:SetTexture(first)
        p.dim2:SetTexture(first)
        p.uv = { ApplyTexCoord(p.tex, flip, isIcon, rot) }    -- (the corners the fade cuts the picture from)
        p.flash:SetTexture(first)
        ApplyTexCoord(p.flash, flip, isIcon, rot)
        a.baseImage, a.curImage = img, first      -- (per-stack art swaps from here; section 5)
        if p.fontKey ~= fontKey then
            p.timer:SetFont(fontPath, fontSize, outline)
            p.fontKey = fontKey
        end
        local tf = p.timerFrame
        tf:SetSize(math.max(28, fontSize * 2.6), math.max(18, fontSize * 1.5))
        tf:ClearAllPoints()
        tf:SetPoint("CENTER", p, "CENTER",
            (s.timerX or 0) * p.baseW * ((i == 2) and -1 or 1), (s.timerY or 0) * p.baseH)
        local pf = p.pipFrame
        pf.size = pipSize
        pf.tex, pf.layout, pf.bow = Pips.Tex(proc), s.pipLayout or "row", Pips.Bow(s, (i == 2) and -1 or 1, px)
        pf:ClearAllPoints()
        pf:SetPoint("CENTER", p, "CENTER",
            (s.pipX or 0) * p.baseW * ((i == 2) and -1 or 1), (s.pipY or -0.6) * p.baseH)
    end
    for i = count + 1, #a.pieces do
        a.pieces[i]:Hide()
    end
    a.numPieces = count
    a.lastFade = nil
    if proc.capImage or a.cap then Pips.CapLayout(a, s, x, y, both, pixelScale) end
    Mirror.touch[proc.key] = true                     -- (the game's copy follows: section 9b)
end

local function GetAlert(proc)
    local a = alerts[proc.key]
    if not a then
        a = { proc = proc, pieces = {}, sources = {}, phase = 0, numPieces = 0 }
        alerts[proc.key] = a
    end
    a.proc = proc
    return a
end

local function HideAlertNow(a)
    for _, p in ipairs(a.pieces) do
        p.exiting = nil
        p:Hide()
    end
    if a.cap then a.cap:Hide() end
    a.shown, a.exitStart, a.capOn = false, nil, nil
end

-- Shows or hides an alert. Hiding plays the quick shrink-away (section 5)
-- unless it's turned off; the alert counts as shown until that finishes, and
-- coming back mid-shrink simply cancels it.
local function RefreshAlert(a)
    -- (in combat the game may be drawing this one itself: section 9b)
    local want = a.test or (a.live and not Mirror.Owns(a.proc)) or (unlockMode and IsProcEnabled(a.proc))
    if want then
        if not a.shown then a.phase = 0 end
        a.exitStart = nil
        LayoutAlert(a)
        local edit = EditMode()
        for i = 1, a.numPieces do
            local p = a.pieces[i]
            p.exiting = nil
            p:EnableMouse(edit)
            p:EnableMouseWheel(edit)
            p.timerFrame:EnableMouse(edit)
            p.timerFrame:EnableMouseWheel(edit)
            p.timerFrame.bg:SetShown(unlockMode)
            p.pipFrame:EnableMouse(edit)
            p.pipFrame:EnableMouseWheel(edit)
            p.pipFrame.bg:SetShown(unlockMode)
            p.bounds:SetShown(unlockMode)
            p.label:SetText(a.proc.buffName)
            p.label:SetShown(unlockMode and i == 1)
            p:Show()
        end
        a.shown = true
    elseif a.shown and G.exitEnabled ~= false then
        if not a.exitStart then
            a.exitStart = GetTime()
            for i = 1, a.numPieces do
                local p = a.pieces[i]
                p.exiting = true
                p:EnableMouse(false)
                p:EnableMouseWheel(false)
                p.timerFrame:Hide()
                p.pipFrame:Hide()
                p.bounds:Hide()
                p.label:Hide()
            end
        end
    else
        HideAlertNow(a)
    end
end

local function RefreshAllAlerts()
    Mirror.dirty = true
    for _, a in pairs(alerts) do
        if a.shown or a.test or a.live then RefreshAlert(a) end
    end
end

--------------------------------------------
-- HELPER: Play proc sound
--------------------------------------------
local lastSoundTime = 0

local function PlaySoundKey(key)
    local def = SOUND_BY_KEY[key]
    if not def or key == "none" then return end
    local channel = G.soundChannel or "Master"
    if def.file then
        SafeCall(PlaySoundFile, def.file, channel)
    else
        local kit = (_G.SOUNDKIT and def.kitName and _G.SOUNDKIT[def.kitName]) or def.kit
        if kit then SafeCall(PlaySound, kit, channel) end
    end
end

local function ProcDoc_PlayAlertSound(proc)
    if G.isMuted then return end
    if Mirror.OwnsSound and Mirror.OwnsSound(proc) then return end   -- (the game plays this one: Mirror.SyncSounds)
    local now = GetTime()
    if now - lastSoundTime < 0.25 then return end
    local key = PS(proc.key).sound or G.defaultSound
    if key == "none" then return end
    lastSoundTime = now
    PlaySoundKey(key)
end

-- Recomputes whether an alert is up; going up pops it and plays its sound
function Remind.UpdateLive(a, why)
    local live = Remind.WantLive(a)
    if live and not a.live then
        a.phase = 0
        a.liveSince = GetTime()
        a.popStart = a.liveSince
        -- (one whose sound waits for its stacks plays it from the alert's frame update)
        a.soundDone = not Pips.HoldSound(a)
        if a.soundDone then ProcDoc_PlayAlertSound(a.proc) end
    end
    if live ~= a.live then
        a.live = live
        Trace("%s %s (via %s%s)", live and "SHOW" or "HIDE", a.proc.key, why,
            Remind.Is(a.proc) and ", reminder" or "")
        RefreshAlert(a)
    end
end

-- Combat started or ended: "Only in combat" and "Only out of combat" alerts show or hide (popping in
-- with their sound like any proc)
function Remind.CombatChanged()
    for _, a in pairs(alerts) do
        local ps = PS(a.proc.key)
        if ps.combatOnly or ps.oocOnly then Remind.UpdateLive(a, "combat") end
    end
end

-- Marks a detection source ("aura", "overlay", "action", "cdm", "sim") on/off
-- for a proc. `info` may carry exp (absolute expiration time) and dur for the
-- countdown.
local function SetLive(proc, source, info)
    local a = GetAlert(proc)
    a.sources[source] = info or nil
    if info and info.exp then
        a.expiration, a.duration = info.exp, info.dur
    end
    if next(a.sources) == nil then a.expiration, a.duration, a.goneAt = nil, nil, GetTime() end
    Remind.UpdateLive(a, source)
end

-- Re-evaluates enabled state for every alert (after toggles in the options)
local function ReevaluateAll()
    Mirror.dirty = true
    if (Remind.InCombat() or Mirror.hiddenOn) and Mirror.Combat then Mirror.Combat(true) end   -- (one just switched off goes now)
    for _, a in pairs(alerts) do
        a.live = Remind.WantLive(a)
        RefreshAlert(a)
    end
    if Remind.RefreshAll then Remind.RefreshAll() end
end

-- How a proc shows the time it has left: the number counting down (TimerEnabled)
-- and/or the fade, a line sweeping over the art (Pips.Fade, drawn by
-- Pips.DrawArt). Settings > Timers sets the default for both; a proc's own
-- "Show time left as" overrides it ("on" = the number, "fade", "both",
-- "off" = neither).
local function TimerEnabled(proc)
    if Remind.Is(proc) then return false end     -- nothing to count down
    local t = PS(proc.key).timer
    if t == "on" or t == "both" then return true end
    if t == "off" or t == "fade" then return false end
    return not G.disableTimers
end

function Pips.Fade(proc)
    if Remind.Is(proc) then return false end
    local t = PS(proc.key).timer
    if t == "fade" or t == "both" then return true end
    if t == "on" or t == "off" then return false end
    return G.fadeTimers == true
end

-- The fade. A hard line sweeps over the art as the time runs out, from the top
-- down (side to side when the art is wider than it is tall), and the part it has
-- passed shows at FADE_TO of the opacity the alert is set to. The art is drawn
-- in two textures that meet at the line: `dim` has the part passed, `tex` the
-- rest, and each shows its own part of the picture (cut from the corners that
-- ApplyTexCoord returned, so rotation and mirror need no special care).
-- `f` is how far the line has got, 0 to 1 (nil: no fade); W x H is the art's
-- size now, centred in its piece.
Pips.FADE_TO = 0.5

function Pips.Corner(uv, u, v)        -- u: left to right, v: top to bottom, both 0 to 1 over the art as it looks on screen
    local UL, LL, UR = uv[1], uv[2], uv[3]
    return UL[1] + u * (UR[1] - UL[1]) + v * (LL[1] - UL[1]),
           UL[2] + u * (UR[2] - UL[2]) + v * (LL[2] - UL[2])
end

function Pips.CutPart(tex, uv, u0, v0, u1, v1)
    local ax, ay = Pips.Corner(uv, u0, v0)
    local bx, by = Pips.Corner(uv, u0, v1)
    local cx, cy = Pips.Corner(uv, u1, v0)
    local dx, dy = Pips.Corner(uv, u1, v1)
    tex:SetTexCoord(ax, ay, bx, by, cx, cy, dx, dy)
end

-- Back to the whole picture in one texture
function Pips.Unsplit(p)
    if not p.split then return end
    p.split = nil
    p.dim:Hide()
    p.dim2:Hide()
    p.tex:ClearAllPoints()
    p.tex:SetPoint("CENTER")
    local uv = p.uv
    if uv then
        p.tex:SetTexCoord(uv[1][1], uv[1][2], uv[2][1], uv[2][2], uv[3][1], uv[3][2], uv[4][1], uv[4][2])
    end
end

function Pips.DrawArt(p, W, H, alpha, f)
    if not (f and p.uv) or f <= 0.002 or f >= 0.998 then
        Pips.Unsplit(p)                          -- (not started yet: the whole of it; run out: the whole of it, dimmed)
        p.tex:SetAlpha((f and f >= 0.998) and alpha * Pips.FADE_TO or alpha)
        p.tex:SetSize(W, H)
        return
    end
    p.split = true
    local dim, tex, uv = p.dim, p.tex, p.uv
    dim:ClearAllPoints()
    tex:ClearAllPoints()
    if G.fadeSweep == "middle" then
        -- from both ends to the middle: half the way from each, so the two lines
        -- meet in the middle as the time runs out (`dim` one end, `dim2` the other)
        local dim2, g = p.dim2, f / 2
        dim2:ClearAllPoints()
        tex:SetPoint("CENTER", p, "CENTER", 0, 0)
        if p.baseW > p.baseH then                -- wide: from the left and the right
            dim:SetPoint("LEFT", p, "CENTER", -W / 2, 0)
            dim2:SetPoint("RIGHT", p, "CENTER", W / 2, 0)
            dim:SetSize(W * g, H)
            dim2:SetSize(W * g, H)
            tex:SetSize(W * (1 - f), H)
            Pips.CutPart(dim, uv, 0, 0, g, 1)
            Pips.CutPart(dim2, uv, 1 - g, 0, 1, 1)
            Pips.CutPart(tex, uv, g, 0, 1 - g, 1)
        else                                     -- tall: from the top and the bottom
            dim:SetPoint("TOP", p, "CENTER", 0, H / 2)
            dim2:SetPoint("BOTTOM", p, "CENTER", 0, -H / 2)
            dim:SetSize(W, H * g)
            dim2:SetSize(W, H * g)
            tex:SetSize(W, H * (1 - f))
            Pips.CutPart(dim, uv, 0, 0, 1, g)
            Pips.CutPart(dim2, uv, 0, 1 - g, 1, 1)
            Pips.CutPart(tex, uv, 0, g, 1, 1 - g)
        end
        dim:SetAlpha(alpha * Pips.FADE_TO)
        dim2:SetAlpha(alpha * Pips.FADE_TO)
        tex:SetAlpha(alpha)
        dim:Show()
        dim2:Show()
        return
    end
    p.dim2:Hide()
    if p.baseW > p.baseH then                    -- wide: the line goes from left to right
        dim:SetPoint("LEFT", p, "CENTER", -W / 2, 0)
        tex:SetPoint("RIGHT", p, "CENTER", W / 2, 0)
        dim:SetSize(W * f, H)
        tex:SetSize(W * (1 - f), H)
        Pips.CutPart(dim, uv, 0, 0, f, 1)
        Pips.CutPart(tex, uv, f, 0, 1, 1)
    else                                         -- tall: from the top down
        dim:SetPoint("TOP", p, "CENTER", 0, H / 2)
        tex:SetPoint("BOTTOM", p, "CENTER", 0, -H / 2)
        dim:SetSize(W, H * f)
        tex:SetSize(W, H * (1 - f))
        Pips.CutPart(dim, uv, 0, 0, 1, f)
        Pips.CutPart(tex, uv, 0, f, 1, 1)
    end
    dim:SetAlpha(alpha * Pips.FADE_TO)
    tex:SetAlpha(alpha)
    dim:Show()
end

-- 5) OnUpdate pulse logic (frame-rate independent sine pulse + countdown text)
--    Previews and unlock mode show a looping sample countdown so the timer
--    can be styled and placed.
local PULSE_RATE = 8          -- radians per second per unit of pulseSpeed
local POP_TIME   = 0.5        -- seconds for the pop-in animation
local POP_FROM   = 0.45       -- pop-in starts at this fraction of full size
local POP_RISE   = 0.35       -- share of POP_TIME spent growing to the peak
local EXIT_TIME  = 0.18       -- seconds for the shrink-away (much quicker than the pop)
local EXIT_SWELL = 0.25       -- share of EXIT_TIME spent on a tiny swell first
local EXIT_PEAK  = 1.08       -- size at the top of that swell
local EXIT_TO    = 0.15       -- size it shrinks down to before disappearing

-- Pop-in at `t` (0 to 1 of POP_TIME): grows quickly to a peak past full size,
-- then eases back. Returns the size, the opacity, and the flash's opacity and
-- extra size.
function Pips.Pop(t, popPeak)
    local pop
    if t < POP_RISE then
        local x = 1 - t / POP_RISE
        pop = POP_FROM + (popPeak - POP_FROM) * (1 - x * x)
    else
        local x = (t - POP_RISE) / (1 - POP_RISE)
        pop = popPeak + (1 - popPeak) * (x * x * (3 - 2 * x))
    end
    return pop, math.min(1, t / 0.2), (1 - t) * (1 - t) * 0.9, 1 + 0.45 * t
end

-- Shrink-away: a tiny swell, then an accelerating shrink and fade, with a
-- short flash that shrinks along with it. Starts from the size and opacity
-- the alert had when the proc ended, so there's no jump.
local function AnimateExit(a, now)
    local t = (now - a.exitStart) / EXIT_TIME
    if t >= 1 then
        HideAlertNow(a)
        return
    end
    local size
    if t < EXIT_SWELL then
        local x = 1 - t / EXIT_SWELL
        size = 1 + (EXIT_PEAK - 1) * (1 - x * x)
    else
        local x = (t - EXIT_SWELL) / (1 - EXIT_SWELL)
        size = EXIT_PEAK + (EXIT_TO - EXIT_PEAK) * x * x
    end
    size = size * (a.lastSize or 1)
    local fade = (t < 0.3) and 1 or (1 - (t - 0.3) / 0.7)
    local alpha = (a.lastAlpha or 1) * fade
    local flashA = math.max(0, 1 - t / 0.6) * 0.7 * (PS(a.proc.key).alpha or 1)
    for i = 1, a.numPieces do
        local p = a.pieces[i]
        Pips.DrawArt(p, p.baseW * size, p.baseH * size, alpha, a.lastFade)    -- (the fade's line stays where it got to)
        if flashA > 0.01 then
            p.flash:SetAlpha(flashA)
            p.flash:SetSize(p.baseW * size * 1.1, p.baseH * size * 1.1)
            p.flash:Show()
        else
            p.flash:Hide()
        end
    end
    if a.capOn then Pips.CapDraw(a.cap, alpha, size, flashA, size * 1.1) end
end
local hasActionProcs = false
local actionPollElapsed = 0
local unlockStart = 0

local function OnUpdateHandler(self, elapsed)
    local now  = GetTime()
    local minA = G.minAlpha or 0.8
    local maxA = math.max(G.maxAlpha or 1, minA)
    local minS = G.minScale or 0.9
    local maxS = math.max(G.maxScale or 1, minS)
    local speed = G.pulseSpeed or 0.4
    local rate = (speed >= 0.05) and speed * PULSE_RATE or 0           -- (0: no pulse)
    local threshold = G.timerLowThreshold or 3
    local lowR, lowG, lowB = ColorRGB(G.timerLowColor or "red")
    local popOn   = G.popEnabled ~= false
    local popPeak = 1 + 0.15 * (G.popStrength or 1.7)   -- 1.7 -> ~25% overshoot

    for _, a in pairs(alerts) do
        -- Buff expired while aura data was locked (no scan to notice it).
        -- Checked for every alert: a reminder is hidden while its buff is up.
        local aura = a.sources.aura
        if aura and aura.exp and now >= aura.exp then
            SetLive(a.proc, "aura", nil)
        end
        if a.exitStart then
            AnimateExit(a, now)
        elseif a.shown then
            local s = PS(a.proc.key)
            a.phase = a.phase + elapsed * rate
            -- (pulse speed 0: no pulse, the alert held at its brightest and largest)
            local frac  = (rate > 0) and (1 - math.cos(a.phase)) * 0.5 or 1
            local alpha = (minA + (maxA - minA) * frac) * (s.alpha or 1)
            local pulse = minS + (maxS - minS) * frac

            local remaining, total
            if a.live and a.expiration then
                remaining = a.expiration - now
                total = a.duration or a.proc.lastDuration or a.proc.baseDuration
                if remaining < -0.5 then remaining = nil end   -- (re-procced mid-fight: time unknown)
            elseif a.test then
                local d = a.testDuration or 10
                remaining, total = d - ((now - (a.testStart or now)) % d), d
            elseif unlockMode then
                local d = SampleDuration(a.proc)
                remaining, total = d - ((now - unlockStart) % d), d
            end
            -- Fade: how far its line has got over the art (0 at the start, 1 when
            -- the time is out; see Pips.DrawArt). Nothing when its length isn't known.
            local wipe
            if remaining and total and total > 0 and Pips.Fade(a.proc) then
                wipe = 1 - math.min(math.max(remaining, 0), total) / total
            end
            local text, r, g, b
            if remaining and TimerEnabled(a.proc) then
                if remaining < 0 then remaining = 0 end
                if remaining < threshold then
                    r, g, b = lowR, lowG, lowB
                    if G.timerDecimals ~= false then
                        text = string.format("%.1f", remaining)
                    else
                        text = tostring(math.floor(remaining))
                    end
                else
                    r, g, b = ColorRGB(s.timerColor or G.timerColor or "gold")
                    text = tostring(math.floor(remaining))
                end
            end

            -- Pop-in: springs out from small past full size and settles, plus a
            -- bright additive flash of the same art that expands and fades
            local pop, popAlpha, flashA, flashGrow = 1, 1, 0, 1
            if a.popStart then
                local t = (now - a.popStart) / POP_TIME
                if t >= 1 or not popOn then
                    a.popStart = nil
                else
                    pop, popAlpha, flashA, flashGrow = Pips.Pop(t, popPeak)
                end
            end

            a.lastAlpha, a.lastSize, a.lastFade = alpha * popAlpha, pulse * pop, wipe

            -- Stacks: live count from the buff, or a counting sample in previews
            local stacks, slots
            local count, countSrc = Pips.Count(a)
            -- a sound that waits for its stacks (Pips.SoundAt): once each time they get there
            -- (a real stack count only, as Pips.HoldSound)
            local soundAt = a.live and countSrc and count and Pips.SoundAt(a.proc)
            if soundAt then
                if count < soundAt then
                    a.soundDone = nil
                elseif not a.soundDone then
                    a.soundDone = true
                    ProcDoc_PlayAlertSound(a.proc)
                end
            end
            if Pips.Enabled(a.proc) then
                if a.live then
                    stacks = countSrc and count
                    if stacks then
                        slots = s.maxStacks or a.proc.dotSlots or
                            math.max(stacks, (countSrc.slots or 0), a.proc.maxSeen or 0)
                    else
                        -- in combat the game hides the count: ProcDoc's own
                        -- count of a charge proc's charges (ConsumeBuffProcs)
                        local cdm = a.sources.cdm
                        local m = s.maxStacks or a.proc.dotSlots or a.proc.maxSeen or 0
                        if cdm and cdm.charges and a.proc.charges and m >= 2 then
                            stacks, slots = cdm.charges, m
                        end
                    end
                    -- a lone dot says nothing (a buff that doesn't stack reads as 1)
                    if slots and math.max(slots, stacks or 0) < 2 then stacks, slots = nil, nil end
                elseif a.test or unlockMode then
                    local m = s.maxStacks or a.proc.dotSlots or a.proc.maxSeen or 0
                    if m >= 2 then
                        slots = m
                        stacks = math.floor((now - (a.testStart or unlockStart)) * 1.25) % m + 1
                    end
                end
            end
            if stacks ~= a.lastStacks then
                if stacks and stacks > (a.lastStacks or 0) then a.stackGainAt = now end
                a.lastStacks = stacks
            end
            -- Per-stack art (`stackImages`, e.g. Maelstrom Weapon's lightning
            -- stages), unless the player picked their own image. All images in
            -- such a set share one size, so only the texture changes.
            local stackImgs = a.proc.stackImages
            if stackImgs and not s.image then
                -- (in combat, when the real count is hidden, ProcDoc's own count)
                local n = stacks or (a.live and count) or nil
                local want = n and stackImgs[math.max(1, math.min(#stackImgs, n))] or a.baseImage
                if want and want ~= a.curImage then
                    for i = 1, a.numPieces do
                        a.pieces[i].tex:SetTexture(want)
                        a.pieces[i].dim:SetTexture(want)
                        a.pieces[i].dim2:SetTexture(want)
                        a.pieces[i].flash:SetTexture(want)
                    end
                    a.curImage = want
                end
                -- Past the last of them, the full-stacks piece joins in
                -- (`capImage`: Arcane Blast's rune arc at 4), with a pop of
                -- its own when the stacks are real (a preview just counts).
                -- While the alerts are unlocked it's there to be placed.
                local cap = a.cap
                if cap and (unlockMode or (n and n > #stackImgs)) then
                    a.capOn = a.capOn or now
                    local cPop, cAlpha, cFlash, cGrow = 1, 1, 0, 1
                    local t = (now - a.capOn) / POP_TIME
                    if t < 1 and popOn and a.live then cPop, cAlpha, cFlash, cGrow = Pips.Pop(t, popPeak) end
                    Pips.CapDraw(cap, alpha * cAlpha, pulse * cPop, cFlash * (s.alpha or 1), cPop * cGrow)
                elseif cap and a.capOn then
                    a.capOn = nil
                    cap:Hide()
                end
            end
            local pr, pg, pb = ColorRGB(s.pipColor or "gold")
            -- one side per stack: a live pair below 2 stacks shows its first side only
            local oneSide = a.live and not a.test and not unlockMode and a.numPieces == 2
                and count and count < 2 and Pips.SidesByStacks(a.proc)
            for i = 1, a.numPieces do
                local p = a.pieces[i]
                local away = oneSide and i == 2
                Pips.DrawArt(p, p.baseW * pulse * pop, p.baseH * pulse * pop, away and 0 or alpha * popAlpha, (not away) and wipe or nil)
                if away then
                    p.flash:Hide()
                elseif flashA > 0.01 then
                    p.flash:SetAlpha(flashA * (s.alpha or 1))
                    p.flash:SetSize(p.baseW * pop * flashGrow, p.baseH * pop * flashGrow)
                    p.flash:Show()
                else
                    p.flash:Hide()
                end
                if stacks and slots and not away and not (i == 2 and s.pipOneSide) then
                    Pips.Draw(p.pipFrame, stacks, math.max(slots, stacks), pr, pg, pb,
                        now - (a.stackGainAt or 0), s.alpha or 1)
                    p.pipFrame:Show()
                else
                    p.pipFrame:Hide()
                end
                if text and not away and not (i == 2 and s.timerOneSide) then
                    p.timer:SetText(text)
                    p.timer:SetTextColor(r, g, b)
                    p.timer:SetAlpha(G.timerTextAlpha or 0.85)
                    p.timerFrame:Show()
                else
                    p.timerFrame:Hide()
                end
            end

            if a.test and a.testUntil and now >= a.testUntil then
                a.test, a.testUntil = false, nil
                RefreshAlert(a)
            end
            if a.live and a.sources.action and a.expiration and now >= a.expiration then
                ExpireActionProc(a.proc)
            end
        end
    end

    if hasActionProcs then
        actionPollElapsed = actionPollElapsed + elapsed
        if actionPollElapsed >= 0.1 then
            actionPollElapsed = 0
            CheckAllActionProcs()
        end
    end
end

ProcDoc:SetScript("OnUpdate", OnUpdateHandler)
ProcDoc:SetWidth(1)
ProcDoc:SetHeight(1)
-- The centre every alert is placed around (and pairs mirror around): the
-- screen centre, moved by Settings > Alerts > Centre point for setups that
-- shift it (a game spread over several monitors)
function ProcDoc:ApplyCenter()
    self:ClearAllPoints()
    self:SetPoint("CENTER", UIParent, "CENTER", G.centerX or 0, G.centerY or 0)
end
ProcDoc:ApplyCenter()

-- 6) Merge buff & action proc definitions for the player's class
--    Also restores procs auto-detected in earlier sessions and the player's
--    own custom procs, so they can be customised before they fire again.
local classProcs, buffProcs, actionProcs = {}, {}, {}
local procByKey, buffBySpellID, buffByName, actionByName = {}, {}, {}, {}

-- Helpers for what ProcDoc works out for itself while the game hides buffs
-- (killing-blow procs, talents, charges gained by your casts), in one table
-- to spare main-chunk locals (Lua 5.1 allows 200).
local Predict = {}

-- The built-in proc a spell number stands for in Blizzard's Cooldown Manager
-- (its `cdmIDs`, or its talent): e.g. Arcane Concentration is Clearcasting
function Predict.Entry(id)
    for _, p in ipairs(buffProcs) do
        if not p.custom and not p.cdm then
            for _, t in ipairs(p.cdmIDs or {}) do
                if t == id then return p end
            end
            for _, t in ipairs(p.talentIDs or {}) do
                if t == id then return p end
            end
        end
    end
end

-- The buff proc a buff on you is (`id`, `name`: nil when unreadable): by its
-- spell number, else its name. A group's entry (Hunter "Aspects") gives way
-- to one of its buffs the player added on its own by name, so Aspect of the
-- Cheetah's buff goes to Cheetah's alert. A group's own buff numbers and names
-- never take another's (RegisterProc), so this is the only place it matters.
function Predict.BuffProc(id, name)
    local proc = id ~= nil and buffBySpellID[id] or nil
    if (proc == nil or proc.group) and name ~= nil then proc = buffByName[name] or proc end
    return proc
end

-- Abilities of one class that share a cooldown: { seconds, spell numbers }.
-- Only what is certain is listed: the three shocks (Forever's data says one
-- 6 sec cooldown for all of them, and a player saw it). The data lists other
-- groups too (the traps, Revenge/Overpower...: dev/tests/make_shared_groups.py),
-- but a wrong entry would hide an alert that should show, so they wait until
-- they're confirmed in game. Without an entry the cooldown flag below still
-- catches a shared cooldown, a moment later.
Predict.SHARED = {
    { 6, 8042, 8050, 8056 },                   -- Shaman: Earth, Flame and Frost Shock
}
Predict.castAt, Predict.lastCast = {}, -1000      -- spell name -> when you last cast it; any cast
-- A cooldown with no cast of ours behind it has to read "active" this long (sec) before it counts: while a cast is
-- being sent the game says "active", "not", "active" at every poll though nothing has started, and the alert flashed
-- off and on (4 bursts in 49 minutes of a real Rogue's play). A shared cooldown the table above lacks is told by
-- the flag too, this much later.
Predict.FLAG_HOLD = 0.3

-- The group a spell (by its name in this game) belongs to: { seconds, names }
function Predict.GroupOf(name)
    if not Predict.byName then
        local byName, complete = {}, true
        for _, g in ipairs(Predict.SHARED) do
            local group = { sec = g[1], names = {} }
            for i = 2, #g do
                local n = GetSpellNameCompat(g[i])
                if n then group.names[#group.names + 1] = n; byName[n] = group else complete = false end
            end
        end
        if not complete then return name and byName[name] or nil end      -- (the game isn't ready: ask again next time)
        Predict.byName = byName
    end
    return name and Predict.byName[name] or nil
end

-- When a spell you didn't cast is still on a cooldown another of its group started
function Predict.SharedEnds(name, now)
    local g = Predict.GroupOf(name)
    if not g then return nil end
    local ends
    for _, other in ipairs(g.names) do
        local t = other ~= name and Predict.castAt[other]
        if t and now < t + g.sec then ends = math.max(ends or 0, t + g.sec) end
    end
    return ends, g.sec
end

local function RegisterProc(proc, isAction)
    proc.key = proc.key or proc.buffName
    proc.isAction = isAction or nil
    classProcs[#classProcs + 1] = proc
    procByKey[proc.key] = proc
    if isAction then
        proc.localName = (proc.spellID and GetSpellNameCompat(proc.spellID)) or proc.spellName
        actionProcs[#actionProcs + 1] = proc
        if proc.spellName then actionByName[proc.spellName] = proc end
        if proc.localName then actionByName[proc.localName] = proc end
    else
        buffProcs[#buffProcs + 1] = proc
        if not proc.auto then buffByName[proc.buffName] = proc end
        local learned = ProcDocDB.learned and ProcDocDB.learned[playerClass]
        proc.learnedIDs = learned and learned[proc.key] or nil
        local seen = ProcDocDB.stackMax and ProcDocDB.stackMax[playerClass]
        proc.maxSeen = seen and seen[proc.key] or proc.maxSeen
        local durs = ProcDocDB.durations and ProcDocDB.durations[playerClass]
        proc.lastDuration = proc.lastDuration or (durs and durs[proc.key]) or proc.baseDuration
        -- (a `fixedTime` one is never shorter than its length in the data: one kept
        -- before 4.22.1 can be what was left at a recast, see MakeAuraInfo)
        if proc.fixedTime and proc.baseDuration and (proc.lastDuration or 0) < proc.baseDuration then
            proc.lastDuration = proc.baseDuration
        end
        for id in pairs(proc.learnedIDs or {}) do
            if not buffBySpellID[id] then buffBySpellID[id] = proc end
            local n = not proc.auto and GetSpellNameCompat(id)
            if n and not buffByName[n] then buffByName[n] = proc end   -- (its name in this language)
        end
        -- spell names (English and this client's) -> true, or the charges gained
        local function NameSet(list, value)
            local set = {}
            for k, v in pairs(list) do
                local n = type(k) == "number" and v or k
                local val = value or v
                set[n] = val
                local id = CONSUMER_IDS[n]
                local loc = id and GetSpellNameCompat(id)
                if loc then set[loc] = val end
            end
            return set
        end
        proc.consumeSet = type(proc.consumedBy) == "table" and NameSet(proc.consumedBy, true) or nil
        proc.spareSet   = proc.sparedBy and NameSet(proc.sparedBy, true) or nil
        proc.gainSet    = proc.gainedBy and NameSet(proc.gainedBy) or nil
        Mirror.dirty = true
        for _, id in ipairs(proc.spellIDs or {}) do
            -- (a group's entry, Hunter "Aspects", leaves a buff of it the
            -- player added on its own to that one: CDM.Group)
            if not (proc.group and buffBySpellID[id]) then buffBySpellID[id] = proc end
            if not proc.auto then
                local n = GetSpellNameCompat(id)
                if n then
                    if not (proc.group and buffByName[n]) then buffByName[n] = proc end
                    proc.localBuffName = proc.localBuffName or n
                end
            end
        end
    end
end

local LOCATION_STYLES = {
    ["LEFT + RIGHT (FLIPPED)"] = "SIDES",
    ["TOP + BOTTOM (FLIPPED)"] = "TOP",
    ["LEFT"] = "LEFT", ["RIGHT"] = "RIGHT", ["TOP"] = "TOP", ["BOTTOM"] = "BOTTOM",
    ["LEFTOUTSIDE"] = "LEFT", ["RIGHTOUTSIDE"] = "RIGHT",
    ["TOPLEFT"] = "LEFT", ["TOPRIGHT"] = "RIGHT",
}

local function MakeDetectedProc(spellID, info)
    return {
        key         = "AUTO:" .. spellID,
        buffName    = info.name or ("Spell " .. spellID),
        spellID     = spellID,
        spellIDs    = { spellID },
        blizzardArt = info.art,
        alertStyle  = info.style or "TOP",
        auto        = true,
    }
end

-- A proc the player added: a buff, or an ability that lights up whenever it's
-- ready to use (kind "ability", like the built-in reaction abilities) or when
-- it comes off cooldown (kind "cooldown")
local function MakeCustomProc(key, info)
    if info.kind == "ability" or info.kind == "cooldown" then
        return {
            key              = key,
            buffName         = info.name,
            spellName        = info.name,
            spellID          = info.spellID,
            alertTexturePath = DEFAULT_ALERT_TEXTURE,
            alertStyle       = "TOP",
            custom           = true,
            cdOnly           = info.kind == "cooldown" or nil,
        }
    end
    return {
        key              = key,
        buffName         = info.name,
        spellID          = info.spellID,
        spellIDs         = info.spellID and { info.spellID } or nil,
        alertTexturePath = DEFAULT_ALERT_TEXTURE,
        alertStyle       = "TOP",
        custom           = true,
    }
end

local SyncCatalog  -- forward (section 9): lists the Cooldown Manager's spells

local function BuildClassProcs()
    wipe(classProcs); wipe(buffProcs); wipe(actionProcs)
    wipe(procByKey); wipe(buffBySpellID); wipe(buffByName); wipe(actionByName)
    for _, p in ipairs(PROC_DATA[playerClass] or {}) do RegisterProc(p, false) end
    for _, p in ipairs(ACTION_PROCS[playerClass] or {}) do RegisterProc(p, true) end
    local custom = ProcDocDB.custom[playerClass]
    if custom then
        local merged = {}
        for key, info in pairs(custom) do
            local builtin = not info.kind
                and ((info.spellID and (buffBySpellID[info.spellID] or Predict.Entry(info.spellID)))
                    or (info.name and buffByName[info.name]))
            if builtin and not builtin.custom and not builtin.auto then
                -- a buff the player added that's now built in: keep their look
                -- (not the spot for one-side-per-stack procs, which start as a
                -- pair, nor the spot and image where the art builds with the stacks)
                local all = ClassSettings()
                local s = all[key]
                if s and not all[builtin.key] then
                    if builtin.sidesByStacks or builtin.stackImages then s.px, s.py, s.both, s.region = nil, nil, nil, nil end
                    if builtin.stackImages then s.image, s.imageCustom = nil, nil end
                    all[builtin.key] = s
                end
                all[key] = nil
                local seen = ProcDocDB.stackMax[playerClass]
                if seen and seen[key] then
                    builtin.maxSeen = math.max(builtin.maxSeen or 0, seen[key])
                    seen[builtin.key], seen[key] = builtin.maxSeen, nil
                end
                custom[key] = nil
                merged[#merged + 1] = builtin.buffName
            elseif not procByKey[key] then
                RegisterProc(MakeCustomProc(key, info), info.kind ~= nil)
            end
        end
        if #merged > 0 then
            Print("now built in: |cffffd100" .. table.concat(merged, ", ") .. "|r (your settings for them carried over).")
        end
    end
    local detected = ProcDocDB.detected[playerClass]
    if detected then
        for spellID, info in pairs(detected) do
            if not buffBySpellID[spellID] then
                RegisterProc(MakeDetectedProc(spellID, info), false)
            end
        end
    end
    hasActionProcs = #actionProcs > 0
    if SyncCatalog then SyncCatalog() end
end

-- Track any buff as a proc: a spell ID (number or numeric text) or an exact
-- buff name. Returns the new proc, or nil and a message (and, when it's in
-- the list already, that proc: the options then switch it on and open it).
local function AddCustomProc(input)
    if type(input) == "string" then input = input:match("^%s*(.-)%s*$") end
    if input == nil or input == "" then return nil, "Type a buff name or spell ID first." end
    local id = tonumber(input)
    local name = id and GetSpellNameCompat(id) or (not id and input) or nil
    if not name then return nil, "No spell found with ID " .. tostring(input) .. "." end
    local entry = id and Predict.Entry(id)             -- (a built-in's talent or Cooldown Manager number)
    if entry then return nil, name .. " is already in your list, as " .. entry.buffName .. ".", entry end
    -- (a group's entry, Hunter "Aspects", doesn't count: each of its buffs can be added on its own)
    local function Mine(p) return (p and not p.group) and p or nil end
    local have = (id and Mine(buffBySpellID[id])) or Mine(buffByName[name]) or actionByName[name]
    if have then
        return nil, name .. " is already in your list.", have
    end
    local key = "CUSTOM:" .. (id and tostring(id) or name:lower())
    ProcDocDB.custom[playerClass] = ProcDocDB.custom[playerClass] or {}
    local info = { name = name, spellID = id }
    ProcDocDB.custom[playerClass][key] = info
    local proc = MakeCustomProc(key, info)
    RegisterProc(proc, false)
    if CheckProcs then CheckProcs() end
    return proc
end

-- Every buff read this session (name -> { id, t }), filled by CheckProcs.
-- The game hides buffs in combat, so the "Add a proc" picker and
-- /procdoc buffs fall back to these then.
local recentBuffs = {}

-- Untracked buffs the player has right now (or had recently, while the game
-- is hiding them), for the "Add a proc" picker
local function CurrentBuffOptions()
    local out, seen, locked = {}, {}, 0
    local function Offer(name, id, note)
        if seen[name] then return end
        seen[name] = true
        local function Tracked(p) return p and not p.group end    -- (a group's entry: Hunter "Aspects")
        if (id and Tracked(buffBySpellID[id])) or Tracked(buffByName[name]) then return end
        out[#out + 1] = { value = id or name,
            label = name .. (id and ("  |cff777777" .. id .. "|r") or "") .. (note or "") }
    end
    for i = 1, 255 do                                  -- (past 40: CheckProcs)
        local exists, name, _, _, _, _, spellId = GetPlayerBuff(i)
        if not exists and (name ~= true or i > 40) then break end
        if not exists or not Readable(name) then locked = locked + 1 end
        if exists and Readable(name) then Offer(name, Readable(spellId) and spellId or nil) end
    end
    if locked > 0 then
        local names = {}
        for name in pairs(recentBuffs) do names[#names + 1] = name end
        table.sort(names, function(x, y) return recentBuffs[x].t > recentBuffs[y].t end)
        for i = 1, math.min(#names, 25) do
            Offer(names[i], recentBuffs[names[i]].id, "  |cff777777(seen earlier)|r")
        end
    end
    if #out == 0 then
        out[1] = { value = "none", label = locked > 0 and "Buffs are hidden in combat: type a name or ID"
            or "No untracked buffs right now" }
    end
    return out
end

-- Removes a custom or auto-detected proc (built-in ones can only be disabled)
local function RemoveListedProc(proc)
    if proc.custom then
        if ProcDocDB.custom[playerClass] then ProcDocDB.custom[playerClass][proc.key] = nil end
    elseif proc.auto then
        if ProcDocDB.detected[playerClass] then ProcDocDB.detected[playerClass][proc.spellID] = nil end
    else
        return
    end
    ClassSettings()[proc.key] = nil
    local a = alerts[proc.key]
    if a then
        for _, p in ipairs(a.pieces) do p:Hide() end
        alerts[proc.key] = nil
    end
    BuildClassProcs()
    if CheckProcs then CheckProcs() end
end

-- Migrates older saved settings:
--   pre-4.0: procsEnabled / actionProcDurations tables
--   4.0 presets: style + x/y nudges  ->  free position (px, py) + both
local function MigrateLegacySettings()
    local legacyEnabled   = ProcDocDB.procsEnabled
    local legacyDurations = ProcDocDB.actionProcDurations
    for _, proc in ipairs(classProcs) do
        if legacyEnabled[proc.buffName] == false and PS(proc.key).enabled == nil then
            PSW(proc.key).enabled = false
        end
        local d = proc.spellName and legacyDurations[proc.spellName]
        if d and d > 0 and PS(proc.key).duration == nil then
            PSW(proc.key).duration = d
        end
    end
    for key, s in pairs(ClassSettings()) do
        if s.style or s.x or s.y then
            local proc = procByKey[key]
            local style = s.style or (proc and proc.alertStyle) or "SIDES"
            local anchors = StyleAnchors(style, true)                  -- the spots those nudges were from
            local anc = anchors[1]
            local nx, ny = s.x or 0, s.y or 0
            s.px = anc.pair and (anc.pair * (math.abs(anc.x) + nx)) or (anc.x + nx)
            s.py = anc.y + ny
            if s.style then s.both = (#anchors == 2) end
            s.style, s.x, s.y = nil, nil, nil
        end
    end
end

-- 7) Buff-based detection
--    One pass over the player's buffs; a proc matches by spell ID or name.
--    Secret (combat-restricted) fields are skipped. When the client locks a
--    buff, CheckHiddenProc asks for it directly where that's allowed and keeps
--    known expirations; Blizzard's Cooldown Manager and overlay events
--    (section 9) cover the rest. A full rescan runs when combat ends.
local function LookupPlayerAuraBySpellID(id)
    if not (C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID) then return nil end
    if C_Secrets and C_Secrets.ShouldSpellAuraBeSecret then
        local ok, secretAura = pcall(C_Secrets.ShouldSpellAuraBeSecret, id)
        if not ok or issecret(secretAura) or secretAura then return nil end
    end
    local ok, a = pcall(C_UnitAuras.GetPlayerAuraBySpellID, id)
    if not ok or issecret(a) then return nil end
    return true, a
end

--
--    Knowing when a proc is SPENT (so its alert disappears right away):
--      * unlocked: every UNIT_AURA rescans, so a consumed buff drops at once.
--      * locked: (a) the auraInstanceID of each proc buff is remembered and
--        UNIT_AURA's removedAuraInstanceIDs clears it the moment it's gone;
--        (b) casting one of the proc's `consumedBy` spells ("ANY" = any
--        spell) spends a charge; (c) Blizzard's overlay-hide event.
local procByInstance = {}    -- auraInstanceID -> procKey
local auraLocked     = false -- last scan couldn't read auras
local removalReadable = false -- saw a readable removed instance ID while locked

local function MakeAuraInfo(proc, count, duration, expirationTime, instanceID, now)
    local stacks = Readable(count) and count or 0
    local need = PS(proc.key).minStacks or proc.minStacks
    if need and need > 1 and Readable(count) and stacks < need then return nil end
    local info = {}
    if stacks > 0 then
        info.stacks = stacks
        if stacks > (proc.maxSeen or 0) then
            proc.maxSeen = stacks
            local byClass = ProcDocDB.stackMax[playerClass] or {}
            ProcDocDB.stackMax[playerClass] = byClass
            byClass[proc.key] = stacks
            Mirror.touch[proc.key] = true            -- (the game's copy gets a dot for each)
        end
    end
    if Readable(duration) and Readable(expirationTime) and duration > 0 and expirationTime > now then
        -- A `fixedTime` buff ends a set time after it first appeared (Arcane Blast:
        -- 18 sec), and once a cast has added a stack the game gives the time that
        -- was left at that cast as its length (players saw 15.4 sec, and 7). Kept,
        -- that ran its countdown out early, or at once: its length is the longest seen
        if proc.fixedTime and proc.lastDuration and duration < proc.lastDuration then
            duration = proc.lastDuration
        end
        info.exp, info.dur = expirationTime, duration
        -- kept for good: in combat the game hides it, and the countdown of a
        -- proc seen only through the Cooldown Manager starts from this
        proc.lastDuration = duration
        local byClass = ProcDocDB.durations[playerClass] or {}
        ProcDocDB.durations[playerClass] = byClass
        byClass[proc.key] = duration
    end
    if Readable(instanceID) then
        info.inst = instanceID
        procByInstance[instanceID] = proc.key
    end
    -- Charges left. Procs with `charges` (each cast spends one: Fingers of
    -- Frost, Eclipse) count their stacks when readable, and a buff showing no
    -- stack count is a single charge (Fingers of Frost with 1 talent point);
    -- the data's number is only for when it can't be read. The most seen is
    -- remembered for when the proc appears through the Cooldown Manager.
    -- Anything else is spent whole by one cast, stacks or not.
    if not proc.charges then
        info.charges = 1
    elseif Readable(count) then
        info.charges = math.max(stacks, 1)
        proc.chargesSeen = math.max(proc.chargesSeen or 0, info.charges)
    else
        info.charges = proc.charges
    end
    return info
end

local function ClearAuraSource(proc)
    local a = alerts[proc.key]
    local cur = a and a.sources.aura
    if cur and cur.inst then procByInstance[cur.inst] = nil end
    SetLive(proc, "aura", nil)
end

-- Remembers the real spell ID a proc's buff uses on this client (Forever's
-- IDs can differ from the ones in the tables above), so it can be looked up directly later
-- while the buff list is locked.
local function LearnProcID(proc, id)
    if not Readable(id) or type(id) ~= "number" then return end
    for _, known in ipairs(proc.spellIDs or {}) do
        if known == id then return end
    end
    if proc.learnedIDs and proc.learnedIDs[id] then return end
    local byClass = ProcDocDB.learned[playerClass] or {}
    ProcDocDB.learned[playerClass] = byClass
    byClass[proc.key] = byClass[proc.key] or {}
    byClass[proc.key][id] = true
    proc.learnedIDs = byClass[proc.key]
    if not buffBySpellID[id] then buffBySpellID[id] = proc end
    Mirror.dirty = true                               -- (the game's copy looks for this number too)
    Trace("learned spell ID %d for %s", id, proc.key)
end

-- The buff was really read: the player can get this proc (used when the
-- talent APIs can't answer; see Predict.HasTalent).
function Predict.MarkSeen(proc)
    proc.hasTalent = true
    if proc.everSeen then return end
    proc.everSeen = true
    local byClass = ProcDocDB.seen[playerClass] or {}
    ProcDocDB.seen[playerClass] = byClass
    byClass[proc.key] = true
end

-- A proc that wasn't among the readable buffs while some buffs were locked:
-- ask for it directly (spell IDs, learned IDs, then its name). A found buff
-- or an allowed "not there" answer is authoritative; otherwise keep what we
-- had until its known expiry (spending casts / overlay hides clear it sooner).
local function CheckHiddenProc(proc, now)
    local known, aura = false, nil
    for _, id in ipairs(proc.spellIDs or {}) do
        if aura then break end
        local ok, a = LookupPlayerAuraBySpellID(id)
        if ok then known = true; aura = a end
    end
    for id in pairs(proc.learnedIDs or {}) do
        if aura then break end
        local ok, a = LookupPlayerAuraBySpellID(id)
        if ok then known = true; aura = a end
    end
    if not aura and C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName then
        -- only a hit is trusted here: a nil could just mean "hidden"
        local ok, a = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", proc.localBuffName or proc.buffName, "HELPFUL")
        if ok and not issecret(a) and type(a) == "table" then aura = a end
    end
    local alert = alerts[proc.key]
    if aura then
        if alert then alert.pendingConsume = nil end
        local wasLive = alert and alert.live
        Predict.MarkSeen(proc)
        SetLive(proc, "aura", MakeAuraInfo(proc, aura.applications, aura.duration,
            aura.expirationTime, aura.auraInstanceID, now))
        if not wasLive then Trace("%s found by direct lookup while buffs are locked", proc.key) end
        return
    end
    if known then
        if alert then alert.pendingConsume = nil end   -- lookup allowed: it's not there
        ClearAuraSource(proc)
        return
    end
    local cur = alert and alert.sources.aura
    if cur then
        -- Try asking about the exact buff instance we saw earlier
        local gone, present = false, false
        if cur.inst and C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID then
            local ok, data = pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, "player", cur.inst)
            if ok and not issecret(data) then
                if data == nil then gone = true else present = true end
            end
        end
        if gone then
            ClearAuraSource(proc)
        elseif present then
            alert.pendingConsume = nil
        elseif not (cur.inst and removalReadable) and not (cur.exp and cur.exp > now)
            and not Remind.Is(proc) then
            -- (a reminder's buff counts as there until its known expiry, or
            -- for good if it has none, so no false "missing" mid-fight)
            SetLive(proc, "aura", nil)
        end
    end
end

-- Scans every buff slot. Forever locks some buffs in combat (reading one
-- raises an error, or its fields come back secret): those count as hidden
-- and the scan keeps going, so readable procs are still seen right away.
-- With nothing hidden the scan is authoritative; otherwise procs that
-- weren't seen go through CheckHiddenProc -- except procs already seen
-- readable under a partial lock, for which "not seen" means gone as long as
-- this scan could read something (i.e. it isn't a total lock).
CheckProcs = function()
    local now   = GetTime()
    local found = {}
    local seenInstances = {}
    local hidden, readable = 0, 0
    local other = {}   -- readable buffs that matched no proc (trace only)
    -- Every buff, not the first 40: a raid's world buffs, consumables and class
    -- buffs can pass that, and a proc landing after them went unseen. Past 40 a
    -- refused one ends it, as the old limit did (in a fight each would be an error).
    for i = 1, 255 do
        local exists, name, icon, count, duration, expirationTime, spellId, instanceID = GetPlayerBuff(i)
        if not exists then
            if name ~= true or i > 40 then break end     -- end of the list
            hidden = hidden + 1                -- this one is locked: keep looking
        elseif not Readable(name) and not Readable(spellId) then
            hidden = hidden + 1
        else
            readable = readable + 1
            if Readable(name) then
                local r = recentBuffs[name]
                if not r then r = {}; recentBuffs[name] = r end
                if Readable(spellId) then r.id = spellId end
                r.t = now
            end
            local proc = Predict.BuffProc(Readable(spellId) and spellId or nil, Readable(name) and name or nil)
            if not proc and G.trace then
                other[#other + 1] = string.format("%s#%s", Readable(name) and tostring(name) or "?",
                    Readable(spellId) and tostring(spellId) or "?")
            end
            if proc and not found[proc.key] then
                Predict.MarkSeen(proc)
                local info = MakeAuraInfo(proc, count, duration, expirationTime, instanceID, now)
                if info then
                    found[proc.key] = info
                    if info.inst then seenInstances[info.inst] = true end
                    if Readable(icon) then proc.seenIcon = icon end
                end
                LearnProcID(proc, spellId)
                if Mirror.NoteSight then Mirror.NoteSight(proc, spellId) end
            end
        end
    end
    -- A buff the game counts as a debuff on you (Arcane Blast: its aura is flagged
    -- that way in the game's data) is never in the helpful list: look in the
    -- harmful one, so its real stacks and time left are known out of combat, and
    -- a fight ending doesn't make it look gone while it's still on you.
    for _, proc in ipairs(buffProcs) do
        if proc.selfDebuff and not found[proc.key] and IsProcEnabled(proc) then
            for i = 1, 255 do
                local exists, name, icon, count, duration, expirationTime, spellId, instanceID = GetPlayerBuff(i, true)
                if not exists then break end
                if Readable(name) or Readable(spellId) then
                    local match
                    if Readable(spellId) then match = buffBySpellID[spellId] end
                    if not match and Readable(name) then match = buffByName[name] end
                    if match == proc then
                        Predict.MarkSeen(proc)
                        found[proc.key] = MakeAuraInfo(proc, count, duration, expirationTime, instanceID, now)
                        LearnProcID(proc, spellId)
                        readable = readable + 1
                        break
                    end
                end
            end
        end
    end
    -- an empty list isn't proof of anything while the game says buffs are secret
    auraLocked = hidden > 0 or (readable == 0 and AurasRestricted())
    if not auraLocked then
        for id in pairs(procByInstance) do
            if not seenInstances[id] then procByInstance[id] = nil end
        end
    end
    for _, proc in ipairs(buffProcs) do
        if found[proc.key] then
            if auraLocked then proc.seenWhileLocked = true end
            -- (it shows what your last cast gave: nothing left for Predict.GainUnseen)
            if proc.gainWant and (found[proc.key].charges or 0) >= proc.gainWant then proc.gainWant = nil end
            SetLive(proc, "aura", found[proc.key])
        elseif not auraLocked or (proc.seenWhileLocked and readable > 0) then
            -- readable scan (or a partial lock that has shown this proc
            -- before): not seen means gone. With nothing readable at all the
            -- whole list may be locked, so ask directly instead.
            ClearAuraSource(proc)
        else
            CheckHiddenProc(proc, now)
        end
    end
    if auraLocked then Predict.GainUnseen() end
    if G.trace then
        local names = {}
        for key in pairs(found) do names[#names + 1] = key end
        Trace("buff scan: %d readable, %d locked%s%s", readable, hidden,
            #names > 0 and (" - found " .. table.concat(names, ", ")) or "",
            #other > 0 and (" - other buffs: " .. table.concat(other, ", ")) or "")
    end
end

-- Incremental UNIT_AURA payload: catches removals/additions even while the
-- full buff list is locked
local function HandleAuraUpdate(updateInfo)
    local removed = Clean(updateInfo.removedAuraInstanceIDs)
    if type(removed) == "table" then
        for _, id in ipairs(removed) do
            if Readable(id) then
                if auraLocked then removalReadable = true end
                local key = procByInstance[id]
                if key then
                    procByInstance[id] = nil
                    local proc = procByKey[key]
                    if proc then SetLive(proc, "aura", nil) end
                end
            end
        end
    end
    local added = Clean(updateInfo.addedAuras)
    if type(added) == "table" then
        local now = GetTime()
        for _, aura in ipairs(added) do
            aura = Clean(aura)
            if type(aura) == "table" then
                local proc = Predict.BuffProc(Readable(aura.spellId) and aura.spellId or nil,
                    Readable(aura.name) and aura.name or nil)
                if proc then
                    Predict.MarkSeen(proc)
                    local info = MakeAuraInfo(proc, aura.applications, aura.duration,
                        aura.expirationTime, aura.auraInstanceID, now)
                    if info then SetLive(proc, "aura", info) end
                    LearnProcID(proc, aura.spellId)
                end
            end
        end
    end
end

-- Spending casts. A cast of one of a proc's `consumedBy` spells marks it
-- "pending"; the pending cast is then resolved against the best information
-- available: a readable scan is authoritative (the buff is either gone or
-- really still there), while a locked scan means the cast is trusted and a
-- charge is spent. Resolution runs right away and again shortly after the
-- cast (ResolvePendingConsumes(true)), because the cast event can arrive
-- just before combat locks the buff data -- e.g. opening on a new target
-- with Remorseless up.
local function ResolvePendingConsumes(final)
    local anyPending = false
    for _, proc in ipairs(buffProcs) do
        local a = alerts[proc.key]
        if a and a.pendingConsume then anyPending = true break end
    end
    if not anyPending then return end
    CheckProcs()
    for _, proc in ipairs(buffProcs) do
        local a = alerts[proc.key]
        if a and a.pendingConsume then
            local cur = a.sources.aura
            if not cur then
                a.pendingConsume = nil                     -- already gone
            elseif auraLocked and not proc.seenWhileLocked then
                if not (cur.inst and removalReadable) then
                    cur.charges = (cur.charges or 1) - a.pendingConsume
                    if cur.charges <= 0 then
                        ClearAuraSource(proc)
                    elseif proc.charges and cur.stacks then
                        cur.stacks = cur.charges             -- (the dots count down with them)
                    end
                end
                a.pendingConsume = nil
            elseif final then
                a.pendingConsume = nil                     -- readable: still there
            end
        end
    end
end

-- castName is nil when the cast's spell ID was secret: then only procs spent
-- by "ANY" spell can be matched. Returns true if something is pending.
local function ConsumeBuffProcs(castName)
    local now = GetTime()
    local pending = false
    -- `keptDuring`: this cast doesn't spend the proc while the other one is up
    -- (or went just now: it can be spent a moment before the cast event)
    local function Kept(proc)
        local other = castName and proc.keptDuring and proc.keptDuring[castName]
        local o = other and alerts[other]
        return o and (next(o.sources) ~= nil or (o.goneAt and now - o.goneAt < 0.5)) or false
    end
    for _, proc in ipairs(buffProcs) do
        local a = alerts[proc.key]
        local by = proc.consumedBy
        local spends = a and by
            and (castName == nil or castName ~= proc.buffName)
            and (now - (a.liveSince or 0)) > 0.25
            and (by == "ANY" or (castName and proc.consumeSet and proc.consumeSet[castName]))
            and not (castName and proc.spareSet and proc.spareSet[castName])
            and not Kept(proc)
        if spends and a.sources.aura then
            a.pendingConsume = (a.pendingConsume or 0) + 1
            pending = true
        end
        -- the Cooldown Manager's own count of charges, for the display (its
        -- icon says when the proc is gone)
        local c = a and a.sources.cdm
        if spends and c and c.charges and c.charges > 1 then
            c.charges = c.charges - 1
        end
    end
    if pending then ResolvePendingConsumes(false) end
    return pending
end

-- Your own cast gives or renews a proc while the game hides it:
--   * `gainedBy` (Eclipse: each Wrath gives 2 charges, up to its `charges`)
--   * a cast with the buff's own name renews it (Slice and Dice)
-- Its countdown starts over and the charges are added. A `fixedTime` proc
-- (Arcane Blast) only gains: its time runs from the first cast, so only a
-- cast after that time has run out starts it again. A proc that isn't up
-- (or a cast just before the fight) is remembered for when its Cooldown
-- Manager icon lights up.
function Predict.Gain(castName)
    if not castName then return end
    local hidden = auraLocked or Remind.InCombat()
    local now = GetTime()
    for _, proc in ipairs(buffProcs) do
        local gain = proc.gainSet and proc.gainSet[castName]
        local renew = gain or castName == proc.buffName or castName == proc.localBuffName
        if renew and not Remind.Is(proc) and IsProcEnabled(proc) then
            if gain then proc.lastGain = now end                 -- (Signal.Poll: its cost shows it a moment later)
            local a = alerts[proc.key]
            local any = false
            for _, name in ipairs(Predict.GAIN_SOURCES) do
                local src = hidden and a and a.sources[name]      -- (readable buffs speak for themselves)
                if src and not src.predicted then
                    any = true
                    local dur = proc.lastDuration or src.dur
                    if proc.fixedTime then
                        if dur and src.exp and now >= src.exp then
                            src.exp, src.dur, src.charges = now + dur, dur, 0
                        end
                    elseif dur then
                        src.exp, src.dur = now + dur, dur
                    end
                    if gain and proc.charges then
                        src.charges = math.min(proc.charges, (src.charges or 0) + gain)
                        if src.stacks then src.stacks = src.charges end
                        src.gainAt = now                -- (its icon still shows the old count a moment: CDM.Poll)
                    end
                    SetLive(proc, name, src)
                end
            end
            if any then
                Trace("%s %s by your %s", proc.key, gain and "gained charges" or "renewed", castName)
            elseif gain then
                -- Buffs still readable: the buff check sees what this cast gives.
                -- Unless the game hides them first (the cast that starts the
                -- fight): what it should see is kept for that (Predict.GainUnseen).
                if not hidden and proc.charges then
                    local cur = a and a.sources.aura
                    local base = (cur and not (proc.fixedTime and cur.exp and now >= cur.exp)) and (cur.charges or 0) or 0
                    proc.gainWant = math.min(proc.charges, base + gain)
                end
                proc.gainAt, proc.gainN = now, gain
                -- A `fixedTime` buff your own cast always gives (Arcane Blast)
                -- needs no one to see it: the cast says it's up, and for how
                -- long. Unless a Cooldown Manager icon is watching it.
                local dur = proc.lastDuration or proc.baseDuration
                if hidden and proc.fixedTime and dur and not (Predict.IsWatched and Predict.IsWatched(proc)) then
                    local n = math.min(proc.charges or gain, gain)
                    SetLive(proc, "aura", { exp = now + dur, dur = dur, charges = n, stacks = n })   -- (stacks: so its dots show too)
                    Trace("%s is up: your %s gives it (%d sec from this cast)", proc.key, castName, dur)
                end
            end
        end
    end
end
Predict.GAIN_SOURCES = { "aura", "cdm" }

-- The cast that starts a fight: it went out while your buffs could still be
-- read, but the game hid them before the buff check saw what it gave (Arcane
-- Blast's first stack lands as the fight starts: it showed nothing at 1 stack
-- and one short after). Counted now, as a cast in the fight is. Runs as the
-- buffs go hidden (the fight starting, or the first hidden buff check).
Predict.UNSEEN_FOR = 2
function Predict.GainUnseen()
    local now = GetTime()
    for _, proc in ipairs(buffProcs) do
        local want = proc.gainWant
        proc.gainWant = nil
        if want and proc.gainAt and now - proc.gainAt < Predict.UNSEEN_FOR and IsProcEnabled(proc) and not Remind.Is(proc) then
            local a = alerts[proc.key]
            local cur = a and a.sources.aura
            local dur = proc.lastDuration or proc.baseDuration
            -- (with nothing seen yet and an icon watching it, the icon lights with
            -- what this cast gave: CDM.Poll's gainN)
            if cur and not (proc.fixedTime and cur.exp and now >= cur.exp) then
                if (cur.charges or 0) < want then
                    cur.charges = want
                    if cur.stacks then cur.stacks = want end
                    if not proc.fixedTime and dur then cur.exp, cur.dur = proc.gainAt + dur, dur end
                    SetLive(proc, "aura", cur)
                    Trace("%s: your cast just before the fight gave it %d (the game hid it first)", proc.key, want)
                end
            elseif proc.fixedTime and dur and not (Predict.IsWatched and Predict.IsWatched(proc)) then
                SetLive(proc, "aura", { exp = proc.gainAt + dur, dur = dur, charges = want, stacks = want })
                Trace("%s is up: your cast just before the fight gave it %d (the game hid it first)", proc.key, want)
            end
        end
    end
end

-- Reminders: re-check every one (combat, death and zoning change whether
-- they should show). Also updates alerts switched back to normal procs.
function Remind.RefreshAll()
    for _, proc in ipairs(buffProcs) do
        if Remind.Is(proc) or alerts[proc.key] then
            Remind.UpdateLive(GetAlert(proc), "reminder check")
        end
    end
end

-- Your own recast of a reminder buff while buffs are hidden: count it as
-- back for as long as it lasted last time (the scan after combat corrects it).
-- In combat they're always hidden, even before the first scan says so (a
-- totem dropped the moment a fight starts), as for Predict.Gain.
function Remind.OnCast(castName)
    local proc = castName and buffByName[castName]
    if not (proc and (auraLocked or Remind.InCombat()) and Remind.Is(proc)) then return end
    local dur = proc.lastDuration or 600
    SetLive(proc, "aura", { exp = GetTime() + dur, dur = dur })
    Trace("%s recast while buffs are hidden: counted as back for %ds", proc.key, dur)
end

-- Predicted procs (`predictOn` in section 3). Forever hides every buff in
-- combat, so a proc whose trigger the client does show lights up at that
-- trigger for its known duration. Spending casts still clear it, and the
-- first readable scan after combat confirms it or clears it.
function Predict.HasTalent(proc)
    if proc.hasTalent ~= nil then return proc.hasTalent end
    local answer
    if proc.talentIDs and IsPlayerSpell then
        for _, id in ipairs(proc.talentIDs) do
            local ok, known = pcall(IsPlayerSpell, id)
            if ok and Readable(known) and known then answer = true break end
        end
    end
    if answer == nil and proc.talent and GetNumTalentTabs and GetNumTalents and GetTalentInfo then
        local names = { [proc.talent] = true }                  -- (and in the player's language)
        for _, id in ipairs(proc.talentIDs or {}) do
            local n = GetSpellNameCompat(id)
            if n then names[n] = true end
        end
        local okT, tabs = pcall(GetNumTalentTabs)
        tabs = okT and Readable(tabs) and tonumber(tabs) or 0
        for t = 1, tabs do
            local okN, n = pcall(GetNumTalents, t)
            n = okN and Readable(n) and tonumber(n) or 0
            for i = 1, n do
                local ok, name, _, _, _, rank = pcall(GetTalentInfo, t, i)
                if ok and Readable(name) and names[name] then
                    answer = Readable(rank) and type(rank) == "number" and rank > 0
                    break
                end
            end
            if answer ~= nil then break end
        end
    end
    if answer == nil then
        -- neither API could tell: trust having read the buff before
        local seen = ProcDocDB.seen[playerClass]
        answer = (seen and seen[proc.key]) and true or false
    end
    proc.hasTalent = answer
    Trace("%s talent check: %s", proc.key, answer and "yes" or "no")
    return answer
end

function Predict.ResetTalents()
    for _, proc in ipairs(buffProcs) do proc.hasTalent = nil end
end

-- The standard: when Blizzard's Cooldown Manager is watching a proc, it's the
-- only thing ProcDoc goes by in combat, so no guessing for that proc
-- (Predict.IsWatched is set by the Cooldown Manager code, section 9).
function Predict.Run(trigger, why)
    local list
    for _, proc in ipairs(buffProcs) do
        if proc.predictOn == trigger and IsProcEnabled(proc) and Predict.HasTalent(proc) then
            if Predict.IsWatched and Predict.IsWatched(proc) then
                Trace("%s: left to the Cooldown Manager (no guessing)", proc.key)
            else
                list = list or {}
                list[#list + 1] = proc
            end
        end
    end
    if not list then return end
    CheckProcs()                       -- buffs readable: that scan is the truth
    if not auraLocked then return end
    local now = GetTime()
    for _, proc in ipairs(list) do
        local dur = proc.predictDuration or 10
        SetLive(proc, "aura", { exp = now + dur, dur = dur, charges = proc.charges or 1, predicted = true })
        local a = alerts[proc.key]
        -- the killing blow's own cast can land just after the reward
        a.pendingConsume, a.liveSince = nil, now
        Trace("%s predicted from %s (buffs are hidden)", proc.key, why)
    end
end

-- "KILL" procs come from YOUR killing blow on an enemy that isn't trivial.
-- Addons get no combat log on Forever, so a killing blow is recognised as
-- two things landing together: an enemy dying (your target, a nameplate, or
-- an XP/honor reward) and a buff change on you (UNIT_AURA; which buff is
-- hidden in combat). A death with no buff change was someone else's kill or
-- a trivial enemy; a buff change with no death is just some other buff.
local kill = { WINDOW = 0.5, death = -1000, aura = -2000, fired = -1000, targetDead = true }

function kill.Try()
    if math.abs(kill.death - kill.aura) > kill.WINDOW then return end
    local why = kill.why
    kill.death, kill.aura, kill.fired = -1000, -2000, GetTime()
    Predict.Run("KILL", "your killing blow (" .. why .. " + a buff arrived)")
end

function kill.NoteDeath(why)
    local now = GetTime()
    if now - kill.fired < 1 then return end   -- more signals from the same kill
    kill.death, kill.why = now, why
    Trace("enemy died (%s)", why)
    kill.Try()
end

function kill.NoteAura()
    kill.aura = GetTime()
    kill.Try()
end

function kill.ReadXP()
    local xp = UnitXP and SafeCall(UnitXP, "player")
    if Readable(xp) and type(xp) == "number" then return xp end
end

-- Readable yes/no from a unit query, or nil when the game hides it
function kill.UnitFlag(fn, ...)
    if not fn then return nil end
    local v = SafeCall(fn, ...)
    if Readable(v) then return v and true or false end
end

function kill.IsDeadEnemy(unit)
    if kill.UnitFlag(UnitIsDead, unit) ~= true then return false end
    return kill.UnitFlag(UnitIsFriend, "player", unit) == false
end

-- Highest enemy level that's grey to a player of this level (the classic
-- rule; at 60 it's 9 levels below you). Grey kills never proc these.
function kill.GrayLevel(level)
    if level <= 5 then return 0 end
    if level <= 39 then return level - 5 - math.floor(level / 10) end
    if level <= 59 then return level - 1 - math.floor(level / 5) end
    return level - 9
end

function kill.IsGrey(unit)
    local trivial = kill.UnitFlag(UnitIsTrivial, unit)
    if trivial ~= nil then return trivial end
    local mob, me = SafeCall(UnitLevel, unit), SafeCall(UnitLevel, "player")
    if not (Readable(mob) and Readable(me)) or type(mob) ~= "number" or type(me) ~= "number" then return false end
    return mob >= 1 and mob <= kill.GrayLevel(me)      -- -1 = "??", never grey
end

-- Your target or a nameplate enemy just died: grey ones don't count
function kill.UnitDied(unit, why)
    if kill.IsGrey(unit) then
        Trace("enemy died (%s) but it was grey: no killing-blow proc", why)
        return
    end
    kill.NoteDeath(why)
end

-- XP and honor rewards only say an enemy died; they happen in groups
-- too when a party member lands the blow
function kill.OnEvent(event, unit)
    if event == "PLAYER_XP_UPDATE" then
        local xp = kill.ReadXP()
        local changed = xp and kill.xp and xp ~= kill.xp
        kill.xp = xp or kill.xp
        if changed then kill.NoteDeath("XP") end
    elseif event == "CHAT_MSG_COMBAT_XP_GAIN" then
        kill.NoteDeath("XP")
    elseif event == "CHAT_MSG_COMBAT_HONOR_GAIN" then
        kill.NoteDeath("honor")
    elseif event == "PLAYER_TARGET_CHANGED" or event == "PLAYER_ENTERING_WORLD" then
        -- a corpse you click on isn't a fresh death (hidden counts as dead)
        kill.targetDead = kill.UnitFlag(UnitIsDead, "target") ~= false
        if event == "PLAYER_ENTERING_WORLD" then kill.xp = kill.ReadXP() end
    elseif event == "UNIT_HEALTH" or event == "UNIT_FLAGS" then
        if not (Readable(unit) and unit == "target") then return end
        local dead = kill.UnitFlag(UnitIsDead, "target")
        if dead == nil then return end
        if dead and not kill.targetDead and kill.IsDeadEnemy("target") then kill.UnitDied("target", "your target") end
        kill.targetDead = dead
    elseif event == "NAME_PLATE_UNIT_REMOVED" then
        if Readable(unit) and type(unit) == "string" and kill.IsDeadEnemy(unit) then kill.UnitDied(unit, "a nameplate") end
    end
end

-- 8) Action-based detection (reaction abilities)
--    Ready = usable (action-bar slot if the spell is on a bar, else the spell
--    API) and not on a real cooldown (GCD ignored). A rising edge starts the
--    alert + window timer; after the window or a cast, the proc stays
--    suppressed until the ability stops being usable.
local actionState       = {}   -- procKey -> { active, suppressed }
local actionSlotByName  = {}   -- localized spell name -> action slot
local glowActive        = {}   -- localized spell name -> true (Blizzard button glow)

local function RebuildActionSlots()
    wipe(actionSlotByName)
    if not GetActionInfo then return end
    for slot = 1, 180 do
        local actionType, id = SafeCall(GetActionInfo, slot)
        if Readable(actionType) and actionType == "spell" and Readable(id) then
            local n = GetSpellNameCompat(id)
            if n and not actionSlotByName[n] then actionSlotByName[n] = slot end
        end
    end
end

-- How long a reaction alert stays up; nil = until the ability is used (or
-- stops being usable). A saved 0 means exactly that. (Cooldown alerts last
-- as long as the cooldown.)
local function GetActionProcDuration(proc)
    local d = PS(proc.key).duration
    if d == 0 then return nil end
    if d and d > 0 then return d end
    return ACTION_PROC_DEFAULT_DURATIONS[proc.spellName or ""]
end

local IconState  -- forward (section 9): what the ability's Cooldown Manager icon shows

-- Is the ability on a real cooldown (the global cooldown doesn't count)?
-- Returns true / false and how, or nil when nothing can tell; when on
-- cooldown, also when it ends and how long it is (for the countdown).
-- The game's cooldown first. When that's hidden in combat: our own count
-- from the last cast and how long its cooldown was when we could read it
-- (exact for a fixed cooldown like Kick's); only without a cast to count
-- from, the ability's icon on the Cooldown Manager (greyed while on
-- cooldown; no times, and right after a cast it can still say "ready" for a
-- moment, so it's the last resort).
-- A count can't know about a cooldown that's reset early (Improved
-- Stormstrike: a dodge or parry can reset Stormstrike), or one that another
-- spell started (the shocks share theirs). Two things can: whether a cooldown
-- is running at all (`isActive`, never secret, even in combat), and the
-- shared-cooldown table above. The flag has one trap: the global cooldown
-- makes EVERY spell say "active" for a moment after ANY cast. So:
--   * "active" counts as a cooldown only outside that moment (1.6 sec after any
--     cast); inside it, the count from your own cast decides, as it always did
--     (4.19 development once said "ready" there, and every ability cast during
--     another one's cooldown made its alert pop back up: never again)
--   * "not active" ends a cooldown we are counting only once the flag has been
--     seen right during one of this spell's cooldowns (so a flag that doesn't
--     work in combat changes nothing) and has stayed that way a moment
--   * "active" with no cast of ours behind it (our count says nothing is
--     running) counts only once it has stayed on for Predict.FLAG_HOLD: while
--     a cast is being sent the game flips the flag at every poll, with no
--     cooldown started, and the alert would flash off and on
local function SpellOnCooldown(proc, st, now)
    local start, duration, active = GetSpellCooldownCompat(proc.localName)
    if Readable(start) and Readable(duration) and start and duration then
        local left = (start > 0 and duration > 1.5) and (start + duration - now) or 0
        if left > 0.1 then
            proc.cdLength = duration
            return true, "cooldown", start + duration, duration
        end
        -- The game says it's ready: nothing is left to count. (A cooldown reset
        -- out of combat would otherwise count on, and hide the alert again the
        -- moment the next fight made the game's numbers secret.)
        if st.lastCast and now - st.lastCast > 0.5 then st.lastCast, st.iconOn = nil, nil end
        st.readyAt = now
        return false, "cooldown"
    end
    local sharedEnd, sharedLen = Predict.SharedEnds(proc.localName, now)
    if sharedEnd then return true, "shared cooldown", sharedEnd, sharedLen end
    -- how long its cooldown is: as last read, else the game's base number
    local len = proc.cdLength
    if not len then
        local base = Clean(SafeCall(_G.GetSpellBaseCooldown, proc.spellID or proc.localName))
        len = (type(base) == "number" and base > 1500) and base / 1000 or nil
    end
    local counted = (len and st.lastCast and now < st.lastCast + len) and true or false   -- our count: still running
    if active ~= nil then
        local gcd = (now - Predict.lastCast) < 1.6
        if active == true then
            st.offSince = nil
            if not gcd then
                -- A cooldown is really running. Not at its very end though (by our count, or the moment the game
                -- said it was ready): a flag a poll behind says "active" then, and the spell is in fact ready.
                local atEnd = (len and st.lastCast and math.abs(now - (st.lastCast + len)) <= 0.3)
                    or (st.readyAt and now - st.readyAt < 0.5 and not counted)
                if atEnd then
                    st.flagSince = nil
                elseif counted then
                    st.flagOn, st.flagWorks, st.flagSince = true, true, nil    -- (our count agrees: it's real, and the flag works here)
                else
                    -- no cast of ours behind it: only once it has stayed on for a moment (see Predict.FLAG_HOLD)
                    st.flagSince = st.flagSince or now
                    if now - st.flagSince >= Predict.FLAG_HOLD then st.flagOn = true end
                end
            end
            -- (in the global cooldown: a cooldown the flag showed before still counts; else the count decides)
            if st.flagOn and (not gcd or counted or not (len and st.lastCast)) then
                local ends = (st.lastCast and len) and (st.lastCast + len) or nil
                if ends and ends <= now then ends = nil end        -- (longer than we counted: no made-up end)
                return true, "cooldown flag", ends, ends and len or nil
            end
        else
            st.flagOn, st.flagSince = nil, nil
            st.offSince = st.offSince or now
            if not counted then return false, "cooldown flag" end
            if st.flagWorks and now - st.lastCast > 0.6 and now - st.offSince >= 0.3 then
                Trace("%s is back early: its cooldown was reset", proc.key)
                st.lastCast, st.iconOn = nil, nil                  -- (nothing left to count)
                return false, "cooldown flag"
            end
            -- (the count says it's still running, and the flag hasn't proved itself yet, or only just changed: the count stands)
        end
    end
    if len and st.lastCast then
        local ends = st.lastCast + len
        if now < ends then
            local _, _, icon = nil, nil, nil
            if IconState then _, _, icon = IconState(proc) end
            if icon == "on" then
                st.iconOn = true
            elseif icon == "off" and st.iconOn then
                st.lastCast, st.iconOn = nil, nil
                Trace("%s is back early: its cooldown was reset", proc.key)
                return false, "reset"
            end
            return true, "since cast", ends, len
        end
        return false, "since cast"
    end
    local icon = IconState and IconState(proc)
    if icon ~= nil then return icon, "cooldown icon" end
    return nil, "cooldown unknown"
end

-- Returns ready, how (a short note for the trace).
-- Abilities you cast (your own and the Cooldown Manager's, not the built-in
-- reactions) follow their Cooldown Manager icon, in and out of combat:
--   "available" (default for abilities without a cooldown): the alert shows
--     while the ability is off cooldown and usable. Being short of
--     energy/rage/mana for a moment still counts as available (otherwise
--     Kick would flash every time you spend energy).
--   "on cooldown" (`cdOnly`, default for abilities with one): the alert shows
--     while it's on cooldown, counting down until it's back (st.cdEnds and
--     st.cdLength feed the countdown).
-- Usability comes from the action bar slot or the spell API, then the
-- icon's tint; for the built-in reactions, if Forever hides those, the
-- dodge/parry/block we saw (UNIT_COMBAT, `reactOn`) within the reaction
-- window. Then not on cooldown (SpellOnCooldown).
local function IsActionProcReady(proc)
    local name = proc.localName
    if not name then return false, "unknown spell" end
    local st = actionState[proc.key] or {}
    local now = GetTime()
    local castable = proc.custom or proc.cdm
    if proc.cdOnly then
        local on, how, ends, len = SpellOnCooldown(proc, st, now)
        st.cdEnds, st.cdLength = on and ends or nil, on and len or nil
        if on then return true, "on cooldown (" .. how .. ")" end
        return false, on == nil and how or "off cooldown"
    end
    local usable, how, noPower
    local slot = actionSlotByName[name]
    if slot and IsUsableAction then
        local u, nm = SafeCall(IsUsableAction, slot)
        if issecret(u) then
            how = "bar:secret"
        elseif u ~= nil then
            usable, how, noPower = u and true or false, "bar", Clean(nm)
        end
    end
    if usable == nil then
        local u, np = IsSpellUsableCompat(name)
        if issecret(u) then
            how = (how and (how .. ", ") or "") .. "spell:secret"
        elseif u ~= nil then
            usable, how, noPower = u and true or false, "spell", Clean(np)
        end
    end
    if usable == nil and castable and IconState then
        local _, tint = IconState(proc)                     -- the icon's tint, readable in combat
        if tint then
            usable, how = tint ~= "unusable", (how and (how .. ", ") or "") .. "icon:" .. tint
        end
    end
    if usable == false and noPower == true and castable then
        usable, how = true, how .. ", short of power"
    end
    if glowActive[name] then usable, how = true, "glow" end
    -- `stanceSwap` (Overpower): the ability only works in one stance, so in any
    -- other the game says "not usable" even right after the dodge. A player
    -- who ticks "Also in other stances" gets the dodge window there too (switch
    -- stance and use it). It's a guess: the game only says the target dodged,
    -- not whose attack, so off by default, where "usable" is exact.
    if usable == false and proc.stanceSwap and PS(proc.key).anyStance and (st.reactUntil or 0) > now
        and (now - (st.lastCast or -1000)) >= (proc.cooldown or 0) then
        usable, how = true, how .. ", dodge window (any stance)"
    end
    -- ...and while a buff says it's ready (`windowBuff`: Bloodthrill, the talent that
    -- readies Overpower off your hits on a target with your Rend). That one is on
    -- you, so it's exact; in a fight its Cooldown Manager icon tells (Predict.BuffOn).
    if usable == false and proc.stanceSwap and proc.windowBuff and PS(proc.key).anyStance
        and Predict.BuffOn and Predict.BuffOn(proc.windowBuff) then
        usable, how = true, how .. ", " .. (GetSpellNameCompat(proc.windowBuff) or "its buff") .. " (any stance)"
    end
    if usable == nil then
        usable = (st.reactUntil or 0) > now and (now - (st.lastCast or -1000)) >= (proc.cooldown or 0)
        how = (how and (how .. ", ") or "") .. "react"
    end
    if not usable then return false, how end

    local onCooldown, cdHow = SpellOnCooldown(proc, st, now)
    if onCooldown then return false, how .. ", " .. cdHow end
    return true, how
end

local function CheckActionProc(proc)
    local st = actionState[proc.key]
    if not st then
        st = {}
        actionState[proc.key] = st
    end
    local ready, how = false, "disabled"
    if IsProcEnabled(proc) then ready, how = IsActionProcReady(proc) end
    if G.trace then
        local state = (ready and "ready" or "not ready") .. " (" .. tostring(how) .. ")"
        if st.lastState ~= state then
            -- (a moment short of energy and back, over and over, would fill the
            -- log: each such state is said the first time, then only real changes)
            local plain = state:gsub(", short of power", "")
            st.said = st.said or {}
            if plain ~= st.lastPlain or not st.said[state] then Trace("%s %s", proc.key, state) end
            st.lastState, st.lastPlain, st.said[state] = state, plain, true
        end
    end
    if ready then
        if not st.active and not st.suppressed then
            st.active = true
            local info
            if proc.cdOnly then
                info = { exp = st.cdEnds, dur = st.cdLength }        -- counts down to when it's back
            else
                local dur = GetActionProcDuration(proc)
                info = { exp = dur and (GetTime() + dur), dur = dur }
            end
            st.shownEnds = info.exp
            SetLive(proc, "action", info)
        elseif st.active and proc.cdOnly and math.abs((st.cdEnds or -1) - (st.shownEnds or -1)) > 0.05 then
            -- a better reading of when it's back (the game's own after combat): move the countdown
            st.shownEnds = st.cdEnds
            SetLive(proc, "action", { exp = st.cdEnds, dur = st.cdLength })
        end
    else
        st.suppressed = false
        if st.active then
            st.active = false
            SetLive(proc, "action", nil)
        end
    end
end

CheckAllActionProcs = function()
    for _, proc in ipairs(actionProcs) do
        CheckActionProc(proc)
    end
end

ExpireActionProc = function(proc)
    local st = actionState[proc.key]
    if st then
        st.active = false
        st.suppressed = true
    end
    SetLive(proc, "action", nil)
end

-- 9) Event frame for action-based procs, Blizzard proc overlays and login
local initialized = false
local debugOverlays = false

local function ProcForSpell(spellID)
    if not Readable(spellID) then return nil end
    local proc = buffBySpellID[spellID]
    if proc then return proc end
    local n = GetSpellNameCompat(spellID)
    if n then return buffByName[n] or actionByName[n], n end
    return nil
end

local function AddDetectedProc(spellID, art, location)
    local name = GetSpellNameCompat(spellID) or ("Spell " .. spellID)
    location = Clean(location)
    local style = (type(location) == "string" and LOCATION_STYLES[location:upper()]) or "TOP"
    local info = { name = name, art = Readable(art) and art or nil, style = style }
    ProcDocDB.detected[playerClass] = ProcDocDB.detected[playerClass] or {}
    ProcDocDB.detected[playerClass][spellID] = info
    local proc = MakeDetectedProc(spellID, info)
    RegisterProc(proc, false)
    Print("detected a new proc: |cffffd100" .. name .. "|r. Customise it in |cff00ffff/procdoc|r.")
    if RefreshOptions then RefreshOptions(true) end
    return proc
end

local function OnOverlayShow(spellID, art, location)
    Trace("Blizzard proc overlay SHOW %s", SV(spellID))
    if not Readable(spellID) then return end
    local proc, name = ProcForSpell(spellID)
    if debugOverlays then
        Print(string.format("overlay SHOW %s (%s) art=%s loc=%s", tostring(spellID),
            tostring(name or GetSpellNameCompat(spellID)), SV(art), SV(location)))
    end
    if proc then
        if Readable(art) and not proc.blizzardArt then proc.blizzardArt = art end
        if proc.isAction then
            glowActive[proc.localName or proc.spellName] = true
            CheckActionProc(proc)
        else
            SetLive(proc, "overlay", {})
        end
        return
    end
    if not G.autoDetect then return end
    SetLive(AddDetectedProc(spellID, art, location), "overlay", {})
end

local function OnOverlayHide(spellID)
    -- the client fires HIDE with no spell constantly; only log real ones
    if issecret(spellID) or spellID ~= nil then Trace("Blizzard proc overlay HIDE %s", SV(spellID)) end
    if issecret(spellID) then return end
    if spellID == nil then
        for _, proc in ipairs(buffProcs) do SetLive(proc, "overlay", nil) end
        return
    end
    local proc = ProcForSpell(spellID)
    if proc and not proc.isAction then
        -- While auras are locked, Blizzard hiding its overlay is our best
        -- signal the proc was spent: drop an aura state we can't verify.
        local a = alerts[proc.key]
        local cur = a and a.sources.aura
        if auraLocked and cur and not (cur.inst and removalReadable) then
            ClearAuraSource(proc)
        end
        SetLive(proc, "overlay", nil)
    end
end

local function OnGlow(spellID, on)
    Trace("action button glow %s %s", on and "ON" or "OFF", SV(spellID))
    if not Readable(spellID) then return end
    local n = GetSpellNameCompat(spellID)
    local proc = n and actionByName[n]
    if proc then
        glowActive[proc.localName or n] = on or nil
        CheckActionProc(proc)
    end
end

local function ApplyBlizzardOverlaySetting()
    if G.hideBlizzardOverlay then
        SetCVarCompat("displaySpellActivationOverlays", "0")
    end
end

-- Safety net for event handlers: the modern client can hand us "secret"
-- values we didn't anticipate, and touching one raises an error. Record it
-- (shown by /procdoc debug) and mention it once, instead of spamming errors.
ProcDoc_LastError = nil
local errorNoticeShown = false
local function GuardedHandler(fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then
            ProcDoc_LastError = tostring(err)
            if debugOverlays then
                Print("|cffff5555error:|r " .. ProcDoc_LastError)
            elseif not errorNoticeShown then
                errorNoticeShown = true
                Print("hit a value the game keeps hidden in combat and skipped it. Type |cff00ffff/procdoc debug|r to see details.")
            end
        end
    end
end

local actionFrame = CreateFrame("Frame", "ProcDocActionFrame", UIParent)
for _, ev in ipairs({
    "PLAYER_ENTERING_WORLD", "ACTIONBAR_SLOT_CHANGED", "ACTIONBAR_UPDATE_USABLE",
    "ACTIONBAR_UPDATE_COOLDOWN", "ACTIONBAR_PAGE_CHANGED", "UPDATE_BONUS_ACTIONBAR",
    "UPDATE_SHAPESHIFT_FORM", "SPELL_UPDATE_USABLE", "SPELLS_CHANGED",
    "UI_SCALE_CHANGED", "DISPLAY_SIZE_CHANGED",
    "PLAYER_TARGET_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
    "SPELL_ACTIVATION_OVERLAY_SHOW", "SPELL_ACTIVATION_OVERLAY_HIDE",
    "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW", "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE",
    "CHARACTER_POINTS_CHANGED", "PLAYER_TALENT_UPDATE",   -- talent checks (predicted procs)
}) do
    SafeRegister(actionFrame, ev)
end
local castEventPlayerOnly = SafeRegister(actionFrame, "UNIT_SPELLCAST_SUCCEEDED", "player")
-- Your dodges/parries/blocks (and the target's dodges): the fallback trigger
-- for reaction abilities when their usability is hidden in combat
if not pcall(actionFrame.RegisterUnitEvent, actionFrame, "UNIT_COMBAT", "player", "target") then
    SafeRegister(actionFrame, "UNIT_COMBAT")
end

actionFrame:SetScript("OnEvent", GuardedHandler(function(self, event, arg1, arg2, arg3)
    if not initialized then return end
    if event == "PLAYER_ENTERING_WORLD" or event == "SPELLS_CHANGED" or event == "ACTIONBAR_SLOT_CHANGED" then
        if event == "SPELLS_CHANGED" then
            for _, proc in ipairs(actionProcs) do
                proc.localName = (proc.spellID and GetSpellNameCompat(proc.spellID)) or proc.spellName
                if proc.localName then actionByName[proc.localName] = proc end
            end
            Predict.ResetTalents()
        end
        RebuildActionSlots()
        CheckAllActionProcs()
        CheckProcs()
    elseif event == "SPELL_ACTIVATION_OVERLAY_SHOW" then
        OnOverlayShow(arg1, arg2, arg3)
    elseif event == "SPELL_ACTIVATION_OVERLAY_HIDE" then
        OnOverlayHide(arg1)
    elseif event == "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW" then
        OnGlow(arg1, true)
    elseif event == "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE" then
        OnGlow(arg1, false)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        -- arg1=unit, arg2=castGUID, arg3=spellID (either may be secret)
        local isPlayer = (Readable(arg1) and arg1 == "player") or (issecret(arg1) and castEventPlayerOnly)
        if isPlayer then
            local castName = Readable(arg3) and GetSpellNameCompat(arg3) or nil
            Trace("cast %s", castName or "<secret spell>")
            Predict.lastCast = GetTime()
            if castName then Predict.castAt[castName] = Predict.lastCast end
            if ConsumeBuffProcs(castName) then
                C_Timer.After(0.3, GuardedHandler(function() ResolvePendingConsumes(true) end))
            end
            Predict.Gain(castName)
            Remind.OnCast(castName)
            local proc = castName and actionByName[castName]
            -- An "on cooldown" alert counts from a cast of the ability itself. A
            -- spell of the same name with neither a cooldown nor a global
            -- cooldown of its own is an effect of it, which the game reports as
            -- your cast too (Feral Charge's root lands a moment after the charge,
            -- as another "Feral Charge"), and it started the count over. Another
            -- rank, or a form's version on the global cooldown, still counts.
            if proc and proc.cdOnly and proc.spellID and arg3 ~= proc.spellID then
                local cd, gcd = SafeCall(_G.GetSpellBaseCooldown, arg3)
                cd, gcd = Clean(cd), Clean(gcd)
                if cd == 0 and gcd == 0 then
                    Trace("%s: spell %d has its name but no cooldown of its own: not its cast", proc.key, arg3)
                    proc = nil
                end
            end
            if proc then
                local st = actionState[proc.key] or {}
                actionState[proc.key] = st
                st.lastCast, st.reactUntil, st.iconOn = GetTime(), nil, nil
                if proc.cdOnly then
                    st.suppressed = false                    -- a cast starts the cooldown countdown
                elseif st.active then
                    ExpireActionProc(proc)
                end
            end
        end
        CheckAllActionProcs()
    elseif event == "UNIT_COMBAT" then
        -- arg1 = unit, arg2 = action ("PARRY", "DODGE", "BLOCK", "WOUND"...),
        -- arg3 = flag text (e.g. "BLOCK" on a partial block)
        if Readable(arg1) and Readable(arg2) then
            local flag = Readable(arg3) and arg3 or nil
            local now = GetTime()
            -- your target's dodge only counts against an enemy (a party member
            -- you target dodging something isn't an Overpower)
            local enemy = arg1 ~= "target" or Clean(SafeCall(UnitCanAttack, "player", "target")) == true
            for _, proc in ipairs(actionProcs) do
                local on = enemy and proc.reactOn and proc.reactOn[arg1]
                if on and (on[arg2] or (flag and on[flag])) then
                    local st = actionState[proc.key] or {}
                    actionState[proc.key] = st
                    st.reactUntil = now + (GetActionProcDuration(proc) or 5)
                    Trace("%s %s -> %s window open", arg1, flag and on[flag] and flag or arg2, proc.key)
                end
            end
            if arg1 == "player" and arg2 == "WOUND" and flag == "CRITICAL" then
                Predict.Run("CRIT_TAKEN", "a crit you took")
            end
            CheckAllActionProcs()
        end
    elseif event == "CHARACTER_POINTS_CHANGED" or event == "PLAYER_TALENT_UPDATE" then
        Predict.ResetTalents()
    elseif event == "PLAYER_REGEN_DISABLED" then
        Trace("entered combat")
        Remind.inCombat = true
        Predict.GainUnseen()                   -- (the cast that started it: what it gave, if the buff check never saw it)
        Mirror.Combat(true)                    -- buffs are hidden now: the game draws those it can
        for _, st in pairs(actionState) do st.flagOn, st.offSince, st.flagSince = nil, nil, nil end    -- (the cooldown flag is read afresh)
        Remind.CombatChanged()                 -- "Only in combat" alerts can show now
        CheckAllActionProcs()
    elseif event == "UI_SCALE_CHANGED" or event == "DISPLAY_SIZE_CHANGED" then
        RefreshAllAlerts()     -- real-pixel sizing depends on both
    elseif event == "PLAYER_REGEN_ENABLED" then
        -- Aura data unlocks after combat: resync everything
        Trace("left combat")
        Remind.inCombat = false
        for _, st in pairs(actionState) do st.flagOn, st.offSince, st.flagSince = nil, nil, nil end
        CheckProcs()
        -- buffs are readable again: ProcDoc's own alerts take over from the game's copies. Only now, after
        -- the re-read: before it, an alert whose buff was used up mid-fight came back for a moment on what
        -- ProcDoc last believed, and shrank away again (players saw procs "for a split second after the buff is gone").
        -- Unless the game still hides them (a battleground, the whole match): then its copies stay on (Mirror.Tick)
        Mirror.Combat(AurasRestricted())
        CheckAllActionProcs()
        -- (after the re-check, so an "Only out of combat" alert comes back only if its buff is really still there,
        -- not for a moment because of what ProcDoc last believed in the fight)
        Remind.CombatChanged()
    else
        CheckAllActionProcs()
    end
end))

-- Enemy deaths, for killing-blow procs (section 7)
do
local killFrame = CreateFrame("Frame", "ProcDocKillFrame", UIParent)
for _, ev in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_TARGET_CHANGED", "PLAYER_XP_UPDATE",
    "CHAT_MSG_COMBAT_XP_GAIN", "CHAT_MSG_COMBAT_HONOR_GAIN", "NAME_PLATE_UNIT_REMOVED" }) do
    SafeRegister(killFrame, ev)
end
SafeRegister(killFrame, "UNIT_HEALTH", "target")
SafeRegister(killFrame, "UNIT_FLAGS", "target")
killFrame:SetScript("OnEvent", GuardedHandler(function(self, event, unit)
    if initialized then kill.OnEvent(event, unit) end
end))
end

-- Blizzard's Cooldown Manager can see your buffs in combat, which addons
-- can't. When a proc is in its Tracked Buffs, ProcDoc follows the icon
-- Blizzard shows for it: while buffs are hidden, an active icon turns the
-- proc on (source "cdm") and an inactive one turns it off. Once buffs are
-- readable again the normal scan is the truth and the "cdm" source is
-- dropped. How an icon says "active" isn't documented for this client, so
-- CDM.Active tries several signals and `/procdoc cdm` shows what it finds.
local CDM = {
    VIEWERS  = { "BuffIconCooldownViewer", "BuffBarCooldownViewer" },                 -- read
    HIDE     = { "BuffIconCooldownViewer", "BuffBarCooldownViewer",
                 "EssentialCooldownViewer", "UtilityCooldownViewer" },               -- "Hide its icons"
    byID     = {},                           -- cooldownID -> proc, or false
    live     = {},                           -- procKey -> its "cdm" source while its icon is active
    sawAura  = setmetatable({}, { __mode = "k" }),  -- icon -> true once it had an aura
    goneSince = {},                          -- procKey -> when its icon started saying "not active"
    stackHow = {},                           -- procKey -> true once its stack source was traced
    actByID  = {},                           -- cooldownID -> reaction ability, or false
    actState = {},                           -- procKey -> last traced icon state
    origParent = {},                         -- viewer name -> its parent before "Hide its icons"
    mouseOff = setmetatable({}, { __mode = "k" }),  -- icons whose tooltips we switched off
    GONE_DELAY = 0.5,
    STACK_LAG = 1,                           -- how long after your cast its icon can still show the old count
    hooked   = setmetatable({}, { __mode = "k" }),  -- icon timers listened to (CDM.HookTimers)
    timerSet = {},                           -- procKey -> when its icon last started its timer over
    auraTimes = {},                          -- times (frames) a change to your buffs came in (UNIT_AURA)
    SURE     = { IsActive = true, isActive = true, ["aura gone"] = true },  -- trusted "not active" answers
    elapsed  = 0,
    wiped    = 0,
    wasLocked = false,
}

function CDM.Items()
    local out = {}
    for _, name in ipairs(CDM.VIEWERS) do
        local viewer = _G[name]
        if type(viewer) == "table" and type(viewer.GetChildren) == "function" then
            for _, f in ipairs({ viewer:GetChildren() }) do out[#out + 1] = f end
        end
    end
    return out
end

-- ProcDoc only ever reads the Cooldown Manager's icons: no hooks on them and
-- nothing taken from the auras behind them. Its own code works with values
-- Forever keeps from addons in combat (aura instance numbers, in tables only
-- untouched Blizzard code may use); 4.13 hooked the icons' update calls and
-- read their auras, and in-combat procs stopped showing.
function CDM.CooldownID(f)
    local id = Clean(f.cooldownID)
    if id == nil and type(f.GetCooldownID) == "function" then id = Clean(SafeCall(f.GetCooldownID, f)) end
    if type(id) == "number" then return id end
end

-- Every spell ID Blizzard ties to a Cooldown Manager entry, and where each
-- came from: "own" (the entry's spell), "linked" (its linked spells) or
-- "frame" (asked of the icon itself)
function CDM.SpellIDs(cooldownID, f)
    local ids, kinds = {}, {}
    local function Add(v, kind)
        v = Clean(v)
        if type(v) == "number" then
            ids[#ids + 1] = v
            kinds[v] = kinds[v] or kind
        end
    end
    local info = Clean(SafeCall(C_CooldownViewer and C_CooldownViewer.GetCooldownViewerCooldownInfo, cooldownID))
    if type(info) == "table" then
        Add(info.spellID, "own"); Add(info.overrideSpellID, "own"); Add(info.overrideTooltipSpellID, "own")
        local linked = Clean(info.linkedSpellIDs)
        if type(linked) == "table" then
            for _, v in ipairs(linked) do Add(v, "linked") end
        end
    end
    if f then
        for _, m in ipairs({ "GetSpellID", "GetBaseSpellID", "GetAuraSpellID" }) do
            if type(f[m]) == "function" then Add(SafeCall(f[m], f), "frame") end
        end
    end
    return ids, kinds
end

-- An entry that stands for several different buffs at once (Hunter
-- "Aspects", Druid Forms, Stances, Seals): its linked spells name two or more
-- buffs besides its own spell. Its icon lights for whichever is on, so it
-- can't say which: a group, never taken for one of its buffs. (One other
-- buff is a pair, not a group: a totem and its aura, Arcane Intellect and
-- Arcane Brilliance, a talent and the buff it gives.)
function CDM.Group(ids, kinds)
    local own, others, n = {}, {}, 0
    for _, id in ipairs(ids) do
        if kinds[id] == "own" then
            local name = GetSpellNameCompat(id)
            if name then own[name] = true end
        end
    end
    for _, id in ipairs(ids) do
        local name = kinds[id] == "linked" and GetSpellNameCompat(id)
        if name and not own[name] and not others[name] then
            others[name] = true
            n = n + 1
        end
    end
    return n >= 2
end

function CDM.ProcFor(cooldownID, f)
    if not cooldownID then return nil end
    local cached = CDM.byID[cooldownID]
    if cached ~= nil then return cached or nil end
    local ids, kinds = CDM.SpellIDs(cooldownID, f)
    local group = CDM.Group(ids, kinds)
    local proc
    for _, id in ipairs(ids) do
        -- a built-in's own entry first (its talent or Cooldown Manager number),
        -- so a proc the player added under that number can't take its icon
        proc = Predict.Entry(id) or buffBySpellID[id]
        if not proc then
            local n = GetSpellNameCompat(id)
            proc = n and (buffByName[n] or nil)
        end
        -- a group's icon (Hunter "Aspects") is its own entry's or a built-in's,
        -- never that of one of its buffs the player added on its own: in
        -- combat it would light for the others too (Cheetah's alert in Hawk)
        if proc and group and kinds[id] ~= "own" and not proc.group
            and (proc.custom or proc.cdm or proc.auto) then
            proc = nil
        end
        if proc then break end
    end
    if #ids > 0 then CDM.byID[cooldownID] = proc or false end
    return proc
end

-- A buff proc read out of combat (CheckProcs): can the Cooldown Manager icons
-- ProcDoc goes by for it (the ones Predict.IsWatched finds) see that buff? One
-- that lists the number read can; none that do, they can't (Mirror.RowBlind).
-- No icon for it: nothing to say.
function Mirror.NoteSight(proc, id)
    if proc.group or proc.cdmBlind or not Readable(id) or type(id) ~= "number" then return end
    local all = ProcDocDB.rowSight[playerClass] or {}
    ProcDocDB.rowSight[playerClass] = all
    if all[proc.key] == true then return end
    local icons, sees = false, false
    for _, f in ipairs(CDM.Items()) do
        local cid = CDM.CooldownID(f)
        if cid and CDM.ProcFor(cid, f) == proc then
            icons = true
            for _, v in ipairs((CDM.SpellIDs(cid, f))) do
                if v == id then sees = true end
            end
        end
    end
    if not icons or all[proc.key] == sees then return end
    all[proc.key] = sees
    if sees then
        Trace("%s: its Cooldown Manager icon can see its buff", proc.key)
    else
        Trace("%s: its Cooldown Manager icon can't see its buff (%d isn't in its row): the game draws it in a fight", proc.key, id)
    end
end

-- true / false, or nil when the icon gives nothing readable; plus how.
-- IsActive() is what Forever's icons answer in combat, so it's asked first.
function CDM.Active(f)
    if type(f.IsActive) == "function" then
        local v = SafeCall(f.IsActive, f)
        if Readable(v) and type(v) == "boolean" then return v, "IsActive" end
    end
    local v = f.isActive
    if Readable(v) and type(v) == "boolean" then return v, "isActive" end
    local shown = SafeCall(f.IsShown, f)
    if Readable(shown) and not shown then return false, "hidden" end
    local inst = f.auraInstanceID
    if issecret(inst) or inst ~= nil then           -- a hidden value still means "there is one"
        CDM.sawAura[f] = true
        return true, "aura"
    end
    if CDM.sawAura[f] then return false, "aura gone" end
    if Readable(shown) then return true, "shown" end
    return nil, "unknown"
end

-- The icon's stack count, when this client lets an addon read it (a field or
-- the count text; a blank count on an active icon means 1). In combat Forever
-- hides it: then ProcDoc counts charges itself (ConsumeBuffProcs).
function CDM.Stacks(f)
    for _, k in ipairs({ "applications", "auraApplications", "stacks" }) do
        local v = Clean(f[k])
        if type(v) == "number" then return v, k end
    end
    for _, k in ipairs({ "Applications", "Count", "ChargeCount" }) do
        local holder = f[k]
        if type(holder) == "table" then
            for _, fs in ipairs({ holder, holder.Applications, holder.Text, holder.Count }) do
                if type(fs) == "table" and type(fs.GetText) == "function" then
                    local t = Clean(SafeCall(fs.GetText, fs))
                    if type(t) == "string" then
                        local n = tonumber(t)
                        if n then return n, k end
                        if t == "" then return 1, k .. " (blank)" end
                    end
                end
            end
        end
    end
end

-- "Hide its icons" (Settings > Setup): all of Blizzard's Cooldown Manager rows
-- (Tracked Buffs, Essential and Utility Cooldowns) are moved into an
-- invisible holder frame. Blizzard's own opacity and fading are never
-- touched (the Tracked Buffs row fades itself with your buffs, and setting
-- its alpha left it stuck invisible), the rows keep updating so ProcDoc
-- still reads them, and showing them again is just moving them back. Done
-- out of combat only; their tooltips are switched off while hidden. Rows the
-- setup took out of Edit Mode's Hidden (CDM.keep) stay hidden this way too.
function CDM.Holder()
    if not CDM.holder then
        local h = CreateFrame("Frame", "ProcDocHiddenCooldownManager", UIParent)
        h:SetAllPoints(UIParent)          -- same size and scale, so nothing moves
        h:SetAlpha(0)
        h:Show()
        CDM.holder = h
    end
    return CDM.holder
end

function CDM.ApplyHide()
    if InCombatLockdown and InCombatLockdown() then return end
    -- shown again while Edit Mode is open, so they can be arranged
    local editing = EditModeManagerFrame
        and Clean(SafeCall(EditModeManagerFrame.IsShown, EditModeManagerFrame)) == true
    if not CDM.keep then CDM.keep = CDM.Record().keep end
    local keep = CDM.keep
    if not (G.cdmHideBuffs or next(keep)) and not CDM.holder then return end   -- never hid anything
    local holder = CDM.Holder()
    local hidden = {}
    for _, name in ipairs(CDM.HIDE) do
        local v = _G[name]
        if type(v) == "table" and type(v.SetParent) == "function" then
            local parent = SafeCall(v.GetParent, v)
            if (G.cdmHideBuffs or keep[name]) and not editing then
                hidden[name] = true
                if parent ~= holder then
                    CDM.origParent[name] = parent or UIParent
                    SafeCall(v.SetParent, v, holder)
                    Trace("Cooldown Manager: %s hidden", name)
                end
                if type(v.GetChildren) == "function" then
                    for _, f in ipairs({ v:GetChildren() }) do
                        if Clean(SafeCall(f.IsMouseMotionEnabled, f)) == true then
                            SafeCall(f.SetMouseMotionEnabled, f, false)
                            CDM.mouseOff[f] = name
                        end
                    end
                end
            elseif parent == holder then
                SafeCall(v.SetParent, v, CDM.origParent[name] or UIParent)
                Trace("Cooldown Manager: %s shown again", name)
            end
        end
    end
    for f, name in pairs(CDM.mouseOff) do
        if not hidden[name] then
            SafeCall(f.SetMouseMotionEnabled, f, true)
            CDM.mouseOff[f] = nil
        end
    end
end

-- Abilities on the Essential/Utility rows. Blizzard greys an ability's icon
-- while it's on cooldown and tints it when it's short of power or out of
-- range, even in combat; ability alerts read it (IconState) when the game
-- hides the ability's own state, and it's recorded (trace) and shown in
-- /procdoc cdm.
CDM.ACTION_VIEWERS = { "EssentialCooldownViewer", "UtilityCooldownViewer" }

function CDM.ActionFor(cooldownID, f)
    if not cooldownID then return nil end
    local cached = CDM.actByID[cooldownID]
    if cached ~= nil then return cached or nil end
    local ids, proc = CDM.SpellIDs(cooldownID, f), nil
    for _, id in ipairs(ids) do
        local n = GetSpellNameCompat(id)
        proc = n and actionByName[n] or nil
        if proc then break end
    end
    if #ids > 0 then CDM.actByID[cooldownID] = proc or false end
    return proc
end

-- What the icon shows, as readable bits: greyed out, glowing, active, tint
function CDM.ActionState(f)
    local function Bit(v) v = Clean(v); return v == nil and "?" or (v and "yes" or "no") end
    local icon = (type(f.Icon) == "table" and f.Icon) or (type(f.icon) == "table" and f.icon) or nil
    local desat = icon and SafeCall(icon.IsDesaturated, icon)
    local glow
    for _, k in ipairs({ "SpellActivationAlert", "OverlayGlow", "ProcGlow" }) do
        local gl = f[k]
        if type(gl) == "table" and type(gl.IsShown) == "function" then glow = SafeCall(gl.IsShown, gl) break end
    end
    local active = type(f.IsActive) == "function" and SafeCall(f.IsActive, f) or nil
    local r, g, b
    if icon and type(icon.GetVertexColor) == "function" then r, g, b = SafeCall(icon.GetVertexColor, icon) end
    local tint = (Readable(r) and Readable(g) and Readable(b)) and string.format("%.2f/%.2f/%.2f", r, g, b) or "?"
    return string.format("greyed=%s glow=%s active=%s tint=%s", Bit(desat), Bit(glow), Bit(active), tint)
end

-- The ability's icon on the Essential/Utility rows, as Blizzard draws it:
-- greyed while on cooldown, tinted when it can't be used right now (blue:
-- short of power, red: out of range, dim: not usable). Returns onCooldown
-- (true / false, or nil when Forever hides it, as it does in combat once the
-- cooldown changes) and the tint, "usable" / "power" / "range" / "unusable"
-- (readable in combat). Nothing when the ability has no icon there.
IconState = function(proc)
    for _, name in ipairs(CDM.ACTION_VIEWERS) do
        local v = _G[name]
        if type(v) == "table" and type(v.GetChildren) == "function" and Clean(SafeCall(v.IsShown, v)) then
            for _, f in ipairs({ v:GetChildren() }) do
                if CDM.ActionFor(CDM.CooldownID(f), f) == proc then
                    local icon = type(f.Icon) == "table" and f.Icon or nil
                    local on = Clean(f.isOnActualCooldown)
                    -- For spotting a reset (SpellOnCooldown): "on" only while the
                    -- icon's own clock is still running (once a cooldown has run
                    -- out it can go on saying "on cooldown" until its next
                    -- update), "off" when it says the ability is back
                    local state
                    if on == false then
                        state = "off"
                    elseif on == true and type(f.IsOnCooldown) == "function"
                        and Clean(SafeCall(f.IsOnCooldown, f)) == true then
                        state = "on"
                    end
                    if type(on) ~= "boolean" then
                        on = icon and Clean(SafeCall(icon.IsDesaturated, icon))
                        if type(on) ~= "boolean" then on = nil end
                    end
                    local tint
                    if icon and type(icon.GetVertexColor) == "function" then
                        local r, g, b = SafeCall(icon.GetVertexColor, icon)
                        r, g, b = Clean(r), Clean(g), Clean(b)
                        if type(r) == "number" and type(g) == "number" and type(b) == "number" then
                            tint = (r > 0.9 and g > 0.9 and b > 0.9 and "usable")
                                or (b > 0.9 and r < 0.7 and "power")
                                or (r > g + 0.3 and "range") or "unusable"
                        end
                    end
                    return on, tint, state
                end
            end
        end
    end
end

function CDM.WatchActions()
    for _, name in ipairs(CDM.ACTION_VIEWERS) do
        local v = _G[name]
        if type(v) == "table" and type(v.GetChildren) == "function" then
            for _, f in ipairs({ v:GetChildren() }) do
                local proc = CDM.ActionFor(CDM.CooldownID(f), f)
                if proc and IsProcEnabled(proc) then      -- (ticked ones only: the rest would fill the log)
                    local state = CDM.ActionState(f)
                    local plain = state:gsub(" tint=.*", "")     -- (its tint changes with every bit of energy spent)
                    if CDM.actState[proc.key] ~= plain then
                        CDM.actState[proc.key] = plain
                        Trace("%s icon on the Cooldown Manager: %s", proc.key, state)
                    end
                end
            end
        end
    end
end

-- Buffs hidden right now: the buff scan says so, or you're in combat (Forever
-- always hides them then; the scan alone could miss it)
function CDM.Hidden()
    return auraLocked or Remind.InCombat()
end

-- A buff refreshed mid-fight (Nightfall procs again while it's up) keeps its
-- icon lit, so nothing ProcDoc can read changes, and its countdown and fade ran
-- on from the first proc. But Blizzard's icon starts its own timer over then
-- (its Cooldown's SetCooldown, with numbers no addon can read): ProcDoc listens
-- for that call (hooksecurefunc: it changes nothing), and a restart in the same
-- frame as a change to your buffs starts the proc's countdown and fade over
-- (CDM.Poll). Other redraws (the row showing, a layout) come without one. Only
-- for procs that don't stack: there a change can be a charge spent.
function CDM.HookTimers()
    if type(hooksecurefunc) ~= "function" then return end
    for _, f in ipairs(CDM.Items()) do
        local cd = f.Cooldown
        if type(cd) == "table" and not CDM.hooked[cd] then
            CDM.hooked[cd] = true
            for _, m in ipairs({ "SetCooldown", "SetCooldownFromDurationObject" }) do
                if type(cd[m]) == "function" then pcall(hooksecurefunc, cd, m, function() CDM.TimerSet(f) end) end
            end
        end
    end
end
function CDM.TimerSet(f)
    local ok, proc = pcall(function() return CDM.ProcFor(CDM.CooldownID(f), f) end)
    if ok and proc then CDM.timerSet[proc.key] = GetTime() end
end
function CDM.Refreshes(proc)
    return not (proc.charges or proc.dotSlots or proc.stackImages or proc.gainedBy or (proc.maxSeen or 0) > 1)
end

function CDM.Poll()
    local now = GetTime()
    if now - (CDM.hookAt or 0) >= 1 then
        CDM.hookAt = now
        CDM.HookTimers()
        for t in pairs(CDM.auraTimes) do
            if now - t > 2 then CDM.auraTimes[t] = nil end
        end
    end
    CDM.ApplyHide()
    local hidden = CDM.Hidden()
    if G.trace and hidden then CDM.WatchActions() end
    if not hidden then
        if CDM.wasLocked then
            -- buffs readable again: say whether the icons were right, then let the scan rule
            for key in pairs(CDM.live) do
                local a = alerts[key]
                Trace("after combat: Cooldown Manager said %s was up; the buff check %s", key,
                    (a and a.sources.aura) and "agrees" or "does NOT find it")
                local proc = procByKey[key]
                if proc then SetLive(proc, "cdm", nil) end
            end
            wipe(CDM.live)
            wipe(CDM.goneSince)
        end
        CDM.wasLocked = false
        if now - CDM.wiped > 10 then wipe(CDM.byID); CDM.wiped = now end   -- pick up setting changes
        return
    end
    CDM.wasLocked = true
    local want, how, gone, stacks = {}, {}, {}, {}
    local function Read(f)
        local proc = CDM.ProcFor(CDM.CooldownID(f), f)
        if proc and IsProcEnabled(proc) and not Mirror.Prefers(proc) then
            local active, why = CDM.Active(f)
            if active then
                want[proc.key], how[proc.key] = proc, why
                local n, from = CDM.Stacks(f)
                if n then stacks[proc.key] = n end
                if not CDM.stackHow[proc.key] then
                    CDM.stackHow[proc.key] = true
                    Trace("%s stack count from the Cooldown Manager: %s", proc.key,
                        n and (n .. " via " .. from) or (from or "not readable"))
                end
            elseif active == false and CDM.SURE[why] then
                gone[proc.key] = gone[proc.key] or { proc = proc, why = why }
            end
        end
    end
    -- Each icon on its own: one that hits a value the game hides can't stop
    -- the others being read (4.13 lost every proc in combat that way)
    for _, f in ipairs(CDM.Items()) do
        local ok, err = pcall(Read, f)
        if not ok then
            ProcDoc_LastError = tostring(err)
            if not CDM.readFailed then
                CDM.readFailed = true
                Trace("Cooldown Manager icon skipped: %s", tostring(err))
            end
        end
    end
    for key, proc in pairs(want) do
        local info = CDM.live[key]
        if not info then
            -- how long it lasts, as last seen when the game showed it; never
            -- seen yet: no countdown (a made-up one would be wrong)
            local dur = proc.lastDuration or proc.predictDuration
            -- already up before the buffs were hidden: its real time left
            local a = alerts[key]
            local aura = a and a.sources.aura
            local exp = (aura and aura.exp and aura.exp > now) and aura.exp or (dur and now + dur)
            -- its charges: what the buff check last saw, else what your cast
            -- just gave (`gainedBy`), else full (as many as this player has had)
            local charges = (aura and aura.charges)
                or (proc.gainAt and now - proc.gainAt < 3 and proc.gainN)
                or proc.chargesSeen or proc.charges
            -- and its count when the icon shows one (lit first and counted a
            -- moment later, an alert set to show at more stacks popped up and
            -- shrank away at the first: Maelstrom Weapon, Forever 1.60.1.71427)
            info = { exp = exp, dur = dur, charges = charges, stacks = stacks[key] }
            CDM.live[key] = info
            SetLive(proc, "cdm", info)
            Trace("%s is up in the Cooldown Manager (%s)", key, how[key])
        end
        -- the icon's own count when the game shows it (a hidden one is nil:
        -- then the charges ProcDoc counts are shown); the alert reads this table.
        -- The icon redraws its count a moment after your cast, so a lower count
        -- just after ProcDoc counted a stack from that cast is the old one. (Arcane
        -- Blast showed a stack short: Blizzard writes a blank count at 1 stack,
        -- which can be read in a fight, and hides the count from 2.)
        -- refreshed mid-fight: its countdown and fade start over (CDM.HookTimers)
        local set = CDM.timerSet[key]
        if set and set ~= info.restartAt and CDM.auraTimes[set] and CDM.Refreshes(proc) then
            info.restartAt = set
            local dur = proc.lastDuration or proc.predictDuration or info.dur
            if dur then
                info.exp, info.dur = set + dur, dur
                SetLive(proc, "cdm", info)
                Trace("%s refreshed (its icon's timer started over): its countdown from %.0f sec", key, dur)
            end
        end
        local n = stacks[key]
        if n and info.gainAt and now - info.gainAt < CDM.STACK_LAG and n < (info.charges or 0) then n = nil end
        local was = info.stacks
        info.stacks = n
        if n and proc.charges then info.charges = n end
        if info.stacks and info.stacks > (proc.maxSeen or 0) then proc.maxSeen = info.stacks end
        if n ~= was and alerts[key] then Remind.UpdateLive(alerts[key], "cdm") end   -- ("Show the alert at": Remind.Below)
    end
    for key in pairs(CDM.live) do
        if not want[key] then
            CDM.live[key] = nil
            local proc = procByKey[key]
            if proc then SetLive(proc, "cdm", nil) end
            Trace("%s went away in the Cooldown Manager", key)
        end
    end
    -- A definite "not active" is the truth while buffs are hidden: drop our own
    -- guess too (expected expiry, killing-blow guess, recast), so a spent proc
    -- hides and a reminder shows the moment the buff is gone. It has to hold
    -- for GONE_DELAY first: the icon updates a moment after the buff does.
    for key in pairs(CDM.goneSince) do
        if not gone[key] or want[key] then CDM.goneSince[key] = nil end
    end
    for key, g in pairs(gone) do
        if not want[key] then
            CDM.goneSince[key] = CDM.goneSince[key] or now
            local a = alerts[key]
            if a and a.sources.aura and now - CDM.goneSince[key] >= CDM.GONE_DELAY then
                a.pendingConsume = nil
                ClearAuraSource(g.proc)
                Trace("%s is gone in the Cooldown Manager (%s)", key, g.why)
            end
        end
    end
end

-- Is Blizzard's Cooldown Manager switched on? nil when this client can't say
function CDM.Enabled()
    local get = (C_CVar and C_CVar.GetCVar) or _G.GetCVar
    local v = Clean(SafeCall(get, "cooldownViewerEnabled"))
    if v == nil then return nil end
    return v == "1" or v == 1 or v == true
end

-- ProcDoc's enabled buff procs that the Cooldown Manager offers to track;
-- second value is false when the game wouldn't say what it offers
function CDM.Offered()
    local api, cats = C_CooldownViewer, Enum and Enum.CooldownViewerCategory
    local out, seen, answered = {}, {}, false
    if api and api.GetCooldownViewerCategorySet and cats then
        for _, cat in ipairs({ cats.TrackedBuff, cats.TrackedBar }) do
            local ids = Clean(SafeCall(api.GetCooldownViewerCategorySet, cat, true))
            if type(ids) == "table" then
                answered = true
                for _, cid in ipairs(ids) do
                    local p = CDM.ProcFor(Clean(cid))
                    if p and not seen[p.key] and IsProcEnabled(p) then
                        seen[p.key] = true
                        out[#out + 1] = p
                    end
                end
            end
        end
    end
    return out, answered
end

-- ProcDoc sets Blizzard's Cooldown Manager up for itself, always (it's how
-- procs are seen in combat). At every login it's switched on if it's off.
-- Two more things keep a buff from it mid-fight: the buff isn't in Tracked
-- Buffs or Bars (Blizzard leaves some out by default), or its row is set to
-- Hidden in Edit Mode (a hidden row stops watching your buffs). ProcDoc fixes
-- both for every proc you have ticked, the way the game's own settings windows
-- do, at every logout or /reload: running Blizzard's settings code from an
-- addon taints its Cooldown Manager for the rest of the session (it then
-- refuses combat data), and nothing runs after a logout. The game loads the
-- changes clean next time. A row taken out of Hidden is kept out of sight by
-- ProcDoc instead.
CDM.BUFF_ROWS = { BuffIconCooldownViewer = "Tracked Buffs", BuffBarCooldownViewer = "Tracked Bars" }

function CDM.Who()
    return (Clean(SafeCall(UnitName, "player")) or "?") .. "-" .. (Clean(SafeCall(GetRealmName)) or "?")
end

-- This character's setup record: keep[row] = true for rows ProcDoc hides
-- because they were Hidden
function CDM.Record()
    local who = CDM.Who()
    local r = ProcDocDB.cdmSetup[who]
    if type(r) ~= "table" then r = {}; ProcDocDB.cdmSetup[who] = r end
    r.keep = r.keep or {}
    return r
end

-- Buff rows set to Hidden in Edit Mode
function CDM.HiddenRows()
    local hidden = Enum and Enum.CooldownViewerVisibleSetting and Enum.CooldownViewerVisibleSetting.Hidden
    local out = {}
    if hidden == nil then return out end
    for name in pairs(CDM.BUFF_ROWS) do
        local v = _G[name]
        if type(v) == "table" and Clean(v.visibleSetting) == hidden then out[#out + 1] = name end
    end
    table.sort(out)
    return out
end

-- Spells this character knows for ProcDoc's enabled buff procs, in the
-- Cooldown Manager's buff lists: { cid = cooldownID, proc = proc }. Second
-- value: every proc those lists have at all (key -> true), learned or not:
-- one that's listed but not wanted is a talent this character doesn't have.
function CDM.Wanted()
    local api, cats = C_CooldownViewer, Enum and Enum.CooldownViewerCategory
    local out, listed = {}, {}
    if not (api and api.GetCooldownViewerCategorySet and cats) then return out, listed end
    for _, cat in ipairs({ cats.TrackedBuff, cats.TrackedBar }) do
        local ids = Clean(SafeCall(api.GetCooldownViewerCategorySet, cat, true))
        for _, cid in ipairs(type(ids) == "table" and ids or {}) do
            cid = Clean(cid)
            local p = cid and CDM.ProcFor(cid)
            if p then listed[p.key] = true end
            -- (one the game draws because its icon can't be trusted needs no place in Tracked Buffs)
            local info = p and IsProcEnabled(p) and not Mirror.Prefers(p)
                and Clean(SafeCall(api.GetCooldownViewerCooldownInfo, cid))
            if type(info) == "table" and Clean(info.isKnown) then out[#out + 1] = { cid = cid, proc = p } end
        end
    end
    return out, listed
end

-- What's left to do on this character at the next logout or /reload (only
-- reads, safe any time): ticked buffs with no icon yet, and Hidden rows
function CDM.SetupPending()
    local shown, todo, seen = {}, {}, {}
    for _, f in ipairs(CDM.Items()) do
        local cid = CDM.CooldownID(f)
        if cid then shown[cid] = true end
    end
    for _, w in ipairs(CDM.Wanted()) do
        if not shown[w.cid] and not seen[w.proc.key] then
            seen[w.proc.key] = true
            todo[#todo + 1] = w.proc.buffName
        end
    end
    return todo, CDM.HiddenRows()
end

-- Is this ticked buff still waiting for that? The Cooldown Manager hides many
-- buffs by default (Ghostly Strike, Adrenaline Rush...): until the setup has
-- put one in Tracked Buffs, at a logout or /reload, there's no icon for it,
-- so ProcDoc sees it out of combat only. Looked up for the whole list at once
-- and kept for a second (the options draw every row).
function CDM.NeedsReload(proc)
    local now = GetTime()
    if not CDM.pendingAt or now - CDM.pendingAt > 1 or now < CDM.pendingAt then
        CDM.pendingAt, CDM.pendingNames = now, {}
        for _, name in ipairs((CDM.SetupPending())) do CDM.pendingNames[name] = true end
    end
    -- (one the game draws itself in combat is seen mid-fight already)
    return (not proc.isAction and IsProcEnabled(proc) and CDM.pendingNames[proc.buffName]
        and not Mirror.Covers(proc)) and true or false
end

-- Said when the player ticks or adds such a buff: it works out of combat at
-- once, and that's easy to take for "working"
function CDM.NoteTicked(proc)
    CDM.pendingAt = nil
    -- (the game's copy of it first: with one, it's seen mid-fight from now on. Section 9b)
    if Mirror.Sync and not Remind.InCombat() then
        Mirror.dirty = true
        Mirror.Sync()
    end
    if not CDM.NeedsReload(proc) then return end
    CDM.told = CDM.told or {}
    CDM.told[proc.buffName] = true
    Print("|cffffd100" .. proc.buffName .. "|r shows out of combat right away. To see it mid-fight too, type " ..
        "|cff00ffff/reload|r once: ProcDoc then adds it to the Tracked Buffs of Blizzard's Cooldown Manager, " ..
        "which is how it sees buffs in combat.")
end

-- Put ProcDoc's buffs that Blizzard left out into Tracked Buffs: the same
-- call as dragging one there in the Cooldown Manager's settings, then save
function CDM.TrackWanted()
    local cats = Enum and Enum.CooldownViewerCategory
    local settings = _G.CooldownViewerSettings
    local provider = type(settings) == "table" and type(settings.GetDataProvider) == "function"
        and SafeCall(settings.GetDataProvider, settings)
    local manager = type(provider) == "table" and SafeCall(provider.GetLayoutManager, provider)
    if not (cats and cats.HiddenPassive and type(manager) == "table") then return end
    local changed = false
    for _, w in ipairs(CDM.Wanted()) do
        local info = SafeCall(provider.GetCooldownInfoForID, provider, w.cid)
        if type(info) == "table" and info.category == cats.HiddenPassive then
            SafeCall(provider.SetCooldownToCategory, provider, w.cid, cats.TrackedBuff)
            changed = true
            Trace("setup: %s put in Tracked Buffs", w.proc.key)
        end
    end
    if changed then SafeCall(manager.SaveLayouts, manager) end
end

-- Set the buff rows' Visibility from Hidden to Always in the active Edit Mode
-- layout (ProcDoc keeps them out of sight instead)
function CDM.UnhideRows(r)
    local vis = Enum and Enum.CooldownViewerVisibleSetting
    local set = Enum and Enum.EditModeCooldownViewerSetting
    local rows = CDM.HiddenRows()
    if #rows == 0 then return end
    if not (vis and set and C_EditMode and C_EditMode.GetLayouts and C_EditMode.SaveLayouts) then return end
    local info = SafeCall(C_EditMode.GetLayouts)
    local all = type(EditModePresetLayoutManager) == "table"
        and SafeCall(EditModePresetLayoutManager.GetCopyOfPresetLayouts, EditModePresetLayoutManager)
    if type(info) ~= "table" or type(info.layouts) ~= "table" or type(info.activeLayout) ~= "number"
        or type(all) ~= "table" then return end
    -- the same list the game's Edit Mode keeps and saves: its preset layouts
    -- first, then the player's (activeLayout counts them all). Presets can't change.
    local presets = #all
    for _, l in ipairs(info.layouts) do all[#all + 1] = l end
    info.layouts = all
    local layout = info.activeLayout > presets and all[info.activeLayout]
    if type(layout) ~= "table" or type(layout.systems) ~= "table" then return end
    local changed = false
    for _, s in ipairs(layout.systems) do
        local name
        for _, row in ipairs(rows) do                -- each row frame carries its Edit Mode system and index
            local v = _G[row]
            if type(s) == "table" and s.system ~= nil and s.system == v.system and s.systemIndex == v.systemIndex then name = row end
        end
        if name and type(s.settings) == "table" then
            for _, st in ipairs(s.settings) do
                if st.setting == set.VisibleSetting and st.value == vis.Hidden then
                    st.value = vis.Always
                    if not r.showNext then r.keep[name] = true end      -- (/procdoc cdm show: the player wants to see it)
                    changed = true
                    Trace("setup: %s set from Hidden to Always (ProcDoc keeps it hidden)", name)
                end
            end
        end
    end
    if changed then SafeCall(C_EditMode.SaveLayouts, info) end
end

-- At logout or /reload
function CDM.Setup()
    if not (initialized and C_CooldownViewer) then return end
    local r = CDM.Record()
    CDM.TrackWanted()
    CDM.UnhideRows(r)
    r.showNext = nil
end

-- Can a buff row see your buffs? "hidden" (set to Hidden in Edit Mode: it
-- stops watching), "combat" (visible in combat only, which is when ProcDoc
-- reads it), "blocked" (not showing for some other reason), "ok"; nil when
-- the game has no such row.
function CDM.RowState(name)
    local v = _G[name]
    if type(v) ~= "table" then return nil end
    local vis = Enum and Enum.CooldownViewerVisibleSetting
    local setting = Clean(v.visibleSetting)
    if vis and setting ~= nil and setting == vis.Hidden then return "hidden" end
    if vis and setting ~= nil and setting == vis.InCombat then return "combat" end
    if Clean(SafeCall(v.IsShown, v)) == false then return "blocked" end
    return "ok"
end

-- Your ticked buff procs that nothing can see in combat: not in the Cooldown
-- Manager's lists at all, and no other signal (names, for the setup wizard)
function CDM.Unseen()
    local watched, out = {}, {}
    for _, f in ipairs(CDM.Items()) do
        local p = CDM.ProcFor(CDM.CooldownID(f), f)
        if p then watched[p.key] = true end
    end
    local _, listed = CDM.Wanted()
    for _, proc in ipairs(classProcs) do
        if IsProcEnabled(proc) and not proc.isAction and not watched[proc.key] and not listed[proc.key]
            and not proc.castSignal and not proc.predictOn and not Mirror.Covers(proc)
            and not (proc.fixedTime and proc.gainedBy) then
            out[#out + 1] = proc.buffName
        end
    end
    return out
end

-- /procdoc check: can the Cooldown Manager's buff rows see your buffs? Not one
-- that's set to Hidden in Edit Mode (ProcDoc changes that at the next logout
-- or /reload), nor one that isn't showing for any other reason, and not at
-- all while the game says the Cooldown Manager isn't available. Returns the
-- lines to print and how many of them are problems.
function CDM.RowNotes()
    local lines, bad = {}, 0
    local api = C_CooldownViewer
    if api and api.IsCooldownViewerAvailable then
        local ok, why = SafeCall(api.IsCooldownViewerAvailable)
        ok, why = Clean(ok), Clean(why)
        if ok == false then
            lines[1] = "|cffff5555the game says the Cooldown Manager isn't available on this character|r" ..
                ((type(why) == "string" and why ~= "") and (" (" .. why .. ")") or "") ..
                ": until it is, ProcDoc sees your buff procs only out of combat"
            return lines, 1
        end
    end
    for _, name in ipairs({ "BuffIconCooldownViewer", "BuffBarCooldownViewer" }) do
        local v, label, state = _G[name], CDM.BUFF_ROWS[name], CDM.RowState(name)
        if state == "hidden" then
            bad = bad + 1
            lines[#lines + 1] = "|cffff5555" .. label .. " is set to Hidden in Edit Mode|r, so it can't see your buffs: " ..
                "ProcDoc sets it to always visible at your next |cff00ffff/reload|r (and keeps it out of sight itself)"
        elseif state == "combat" then
            lines[#lines + 1] = label .. ": visible in combat (Edit Mode), which is when ProcDoc reads it"
        elseif state == "blocked" then
            bad = bad + 1
            lines[#lines + 1] = "|cffff5555" .. label .. " isn't showing|r although Edit Mode has it visible: " ..
                "something else is hiding it, and a hidden row can't see your buffs"
        elseif state then
            local mine = CDM.holder and SafeCall(v.GetParent, v) == CDM.holder
            lines[#lines + 1] = label .. ": visible in Edit Mode" .. (mine and " (ProcDoc keeps it out of sight)" or "")
        end
    end
    return lines, bad
end

-- Is one of the Cooldown Manager's buff icons watching this proc? (The
-- standard: then that icon is all ProcDoc goes by in combat; see Predict.Run.)
Predict.IsWatched = function(proc)
    if Mirror.Prefers(proc) then return false end     -- (an icon that can't be trusted doesn't count)
    for _, f in ipairs(CDM.Items()) do
        if CDM.ProcFor(CDM.CooldownID(f), f) == proc then return true end
    end
    return false
end

-- Is this buff on you? Asked directly when the game allows it, else told by a
-- Cooldown Manager icon that lights with it (Bloodthrill's, in a fight); nil
-- when nothing can tell. (Each row's buff numbers are kept: they never change.)
Predict.BuffOn = function(id)
    local ok, aura = LookupPlayerAuraBySpellID(id)
    if ok then return aura ~= nil end
    CDM.buffRow = CDM.buffRow or {}
    for _, f in ipairs(CDM.Items()) do
        local cid = CDM.CooldownID(f)
        local has = cid and CDM.buffRow[cid]
        if cid and not has then
            has = {}
            for _, sid in ipairs((CDM.SpellIDs(cid, f))) do has[sid] = true end
            if next(has) then CDM.buffRow[cid] = has end         -- (none yet: asked again next time)
        end
        if has and has[id] then
            local on = CDM.Active(f)
            if on ~= nil then return on end
        end
    end
    return nil
end

-- What a listed spell's alert follows unless the player picks otherwise:
--   "up"       a buff on you: lights up while you have it
--   "cooldown" an ability with a cooldown (Kick): shows while it's on
--              cooldown, counting down until it's back
--   "ready"    an ability without one (Rupture): lights up while it's
--              available (usable)
-- The Essential and Utility rows are abilities with cooldowns. A buff-list
-- spell that lands on your target (Rupture, Garrote, Sap...) is never a
-- buff you have, so it's an ability too, unless it's a passive talent effect
-- or one you can cast on a friend (Power Word: Shield, Renew: the game says
-- it isn't only on you, but it's a buff on you when you cast it on yourself).
function CDM.DefaultKind(cid, spellID, fromCooldownRow)
    local ability = fromCooldownRow
    if not ability then
        local info = Clean(SafeCall(C_CooldownViewer.GetCooldownViewerCooldownInfo, cid))
        local passive = Clean(SafeCall(C_Spell and C_Spell.IsSpellPassive, spellID))
        local friendly = Clean(SafeCall(C_Spell and C_Spell.IsSpellHelpful, spellID))
        ability = type(info) == "table" and Clean(info.selfAura) == false and passive ~= true and friendly ~= true
    end
    if not ability then return "up" end
    local base = Clean(SafeCall(_G.GetSpellBaseCooldown, spellID))
    if type(base) == "number" then return base > 1500 and "cooldown" or "ready" end
    return fromCooldownRow and "cooldown" or "ready"
end

-- Every spell in the class's Cooldown Manager lists, offered in ProcDoc's list
-- switched off (key "CDM:<spellID>"), each with a sensible default for what
-- its alert follows (CDM.DefaultKind; the player can change it on its page).
-- Spells ProcDoc already has (built in or added by the player) keep their own
-- entries. Only spells the character knows are listed.
function CDM.CatalogEntries()
    local api, cats = C_CooldownViewer, Enum and Enum.CooldownViewerCategory
    local out = {}
    if not (api and api.GetCooldownViewerCategorySet and cats) then return out end
    for _, spec in ipairs({ { cats.TrackedBuff, false }, { cats.TrackedBar, false },
                            { cats.Essential, true }, { cats.Utility, true } }) do
        local ids = spec[1] and Clean(SafeCall(api.GetCooldownViewerCategorySet, spec[1]))
        if type(ids) == "table" then
            for _, cid in ipairs(ids) do
                cid = Clean(cid)
                local spellIDs, kinds = {}, {}
                if cid then spellIDs, kinds = CDM.SpellIDs(cid) end
                local name = spellIDs[1] and GetSpellNameCompat(spellIDs[1])
                if name then
                    out[#out + 1] = { id = spellIDs[1], ids = spellIDs, name = name, cid = cid,
                                      kind = CDM.DefaultKind(cid, spellIDs[1], spec[2]), kinds = kinds,
                                      group = (not spec[2] and CDM.Group(spellIDs, kinds)) or nil }
                end
            end
        end
    end
    return out
end

-- The key a listed spell's settings are kept under: "CDM:" and the spell's
-- number when its Cooldown Manager row was first listed, kept from then on.
-- (The game gives the number of the rank you know: learning a new rank of
-- Battle Shout, Execute or Kick, or playing another character of the class at
-- another level, gave it a new key, and its settings looked reset.) The first
-- time, settings already split over several ranks are joined: what was set
-- under the newer key stays, and what only an older one had comes back.
-- `current`: every row's own number right now (never taken for another's).
function CDM.KeyFor(e, current)
    local keys = ProcDocDB.cdmKeys[playerClass] or {}
    ProcDocDB.cdmKeys[playerClass] = keys
    if keys[e.cid] then return keys[e.cid] end
    local key = "CDM:" .. e.id
    local all, owned, old = ClassSettings(), {}, {}
    for _, k in pairs(keys) do owned[k] = true end
    for k, s in pairs(all) do
        local n = type(k) == "string" and type(s) == "table" and tonumber(k:match("^CDM:(%d+)$"))
        if n and n ~= e.id and not current[n] and not owned[k] and GetSpellNameCompat(n) == e.name then
            old[#old + 1] = n
        end
    end
    table.sort(old, function(x, y) return x > y end)               -- (higher ranks first: set more recently)
    for _, n in ipairs(old) do
        local from = "CDM:" .. n
        local into = all[key] or {}
        for f, v in pairs(all[from]) do
            if into[f] == nil then into[f] = v end
        end
        all[key] = into
        for _, t in ipairs({ ProcDocDB.durations, ProcDocDB.seen, ProcDocDB.stackMax }) do
            local c = t[playerClass]
            if c and c[key] == nil then c[key] = c[from] end
        end
    end
    if #old > 0 then Trace("%s: its settings from %d other rank(s) joined", key, #old) end
    keys[e.cid] = key
    return key
end

SyncCatalog = function()
    if not initialized then return end
    local added = 0
    local entries, current = CDM.CatalogEntries(), {}
    for _, e in ipairs(entries) do current[e.id] = true end
    for _, e in ipairs(entries) do
        local taken = buffByName[e.name] or actionByName[e.name]
        for _, sid in ipairs(e.ids) do
            local p = buffBySpellID[sid]
            -- (a group's entry, Hunter "Aspects", isn't kept out by one of its
            -- buffs the player added on its own: Aspect of the Cheetah)
            if p and e.group and e.kinds[sid] ~= "own" and (p.custom or p.auto) then p = nil end
            -- (a built-in's talent or Cooldown Manager number: Nightfall is Shadow Trance)
            taken = taken or p or Predict.Entry(sid)
        end
        local key = not taken and CDM.KeyFor(e, current)
        if key and not procByKey[key] then
            local proc = { key = key, buffName = e.name, alertTexturePath = DEFAULT_ALERT_TEXTURE,
                           alertStyle = "TOP", cdm = true, defaultOff = true }
            local kind = PS(key).kind or e.kind                       -- the player's pick, else the default
            local ability = kind == "ready" or kind == "cooldown"
            if ability then
                proc.spellName, proc.spellID, proc.cdOnly = e.name, e.id, kind == "cooldown" or nil
            else
                proc.spellIDs, proc.group = e.ids, e.group
            end
            RegisterProc(proc, ability)
            added = added + 1
        end
    end
    if added > 0 then
        hasActionProcs = #actionProcs > 0
        wipe(CDM.byID); wipe(CDM.actByID)
        Trace("listed %d spell(s) from the Cooldown Manager", added)
        if RefreshOptions then RefreshOptions(true) end
    end
end

-- After login: Blizzard's Cooldown Manager is switched on if it's off (said
-- once per character; if the game won't, a tip says how), and once a session
-- ProcDoc says what it will finish at the next logout or /reload.
function CDM.Tip()
    if not C_CooldownViewer then return end
    local who = CDM.Who()
    if CDM.Enabled() == false then
        SetCVarCompat("cooldownViewerEnabled", "1")
        if CDM.Enabled() == false then
            if not ProcDocDB.cdmOffTold[who] then
                ProcDocDB.cdmOffTold[who] = true
                Print("tip: Blizzard's Cooldown Manager is off and ProcDoc couldn't turn it on. The game hides buffs " ..
                    "from addons in combat; with it on, ProcDoc catches your procs mid-fight. Turn it on in the " ..
                    "game's Options (search for Cooldown Manager).")
            end
            return
        end
        -- (said every time: it was switched off, most likely to get it off the screen)
        ProcDocDB.cdmAutoOn[who] = true
        Print("turned on Blizzard's Cooldown Manager: it's how ProcDoc catches your procs mid-fight. " ..
            (G.cdmHideBuffs and "Its icons stay hidden; you'll see ProcDoc's alerts." or
                "Don't want it on screen? Type |cff00ffff/procdoc cdm hide|r and it keeps working out of sight."))
        Trace("Cooldown Manager switched on")
        C_Timer.After(1, GuardedHandler(function() CDM.Tip() end))   -- then what to set up
        return
    end
    CDM.ready = true                                   -- (the game's lists are in: later changes can be told too)
    CDM.TellPending()
end

-- Says which of your buff procs still wait for the setup's /reload before
-- they show mid-fight (and a row that's Hidden in Edit Mode), once a session
-- for each: after login, and when a new talent or spell brings one in. (One
-- you tick or add is said at once: CDM.NoteTicked.)
function CDM.TellPending()
    local todo, rows = CDM.SetupPending()
    CDM.told = CDM.told or {}
    local new = {}
    for _, name in ipairs(todo) do
        local proc = buffByName[name]
        if not CDM.told[name] and not (proc and Mirror.Covers(proc)) then
            CDM.told[name] = true
            new[#new + 1] = name
        end
    end
    local rowsNew = #rows > 0 and not CDM.toldRows
    if #new == 0 and not rowsNew then return end
    if #rows > 0 then CDM.toldRows = true end
    Print("will finish setting up Blizzard's Cooldown Manager the next time you |cff00ffff/reload|r or log out, so " ..
        (#new > 0 and ("|cffffd100" .. table.concat(new, ", ") .. "|r") or "your procs") .. " light up mid-fight too. " ..
        "Until then " .. (#new == 1 and "it shows" or "they show") .. " out of combat only.")
end

-- /procdoc cdm on: switch the Cooldown Manager on, then point out what to track
function CDM.TurnOn()
    if CDM.Enabled() == true then
        Print("Blizzard's Cooldown Manager is already on.")
    else
        SetCVarCompat("cooldownViewerEnabled", "1")
        if CDM.Enabled() == false then
            Print("couldn't turn the Cooldown Manager on from here. Turn it on in the game's Options (search for Cooldown Manager).")
            return
        end
        Print("turned on Blizzard's Cooldown Manager.")
    end
    C_Timer.After(1, GuardedHandler(function() CDM.Tip() end))
end

-- /procdoc cdm hide | show: the same switch as "Hide its icons" in Settings >
-- Setup. Hidden, the Cooldown Manager keeps running out of sight (switching
-- it off, or setting it to Hidden in Edit Mode, would blind ProcDoc in combat).
function CDM.SetHidden(hide)
    G.cdmHideBuffs = hide
    if not hide then wipe(CDM.Record().keep) end                   -- show every row again
    if CDM.Enabled() == false then SetCVarCompat("cooldownViewerEnabled", "1") end
    CDM.ApplyHide()
    local later = (InCombatLockdown and InCombatLockdown()) and " (when this fight ends)" or ""
    if hide then
        Print("Blizzard's Cooldown Manager is now hidden" .. later .. ". It keeps running out of sight, so ProcDoc " ..
            "still catches your procs mid-fight. To see it again: |cff00ffff/procdoc cdm show|r")
    else
        Print("Blizzard's Cooldown Manager is shown again" .. later ..
            ". To hide it without switching it off: |cff00ffff/procdoc cdm hide|r")
    end
    -- a row set to Hidden in Edit Mode can't see buffs, and stays that way until the next logout or /reload
    local rows, names = CDM.HiddenRows(), {}
    for _, row in ipairs(rows) do names[#names + 1] = CDM.BUFF_ROWS[row] end
    CDM.Record().showNext = (#rows > 0 and not hide) or nil
    if #rows > 0 then
        Print("|cffffd100" .. table.concat(names, " and ") .. "|r " .. (#rows > 1 and "are" or "is") ..
            " set to Hidden in Edit Mode, and a hidden row can't see your buffs. Type |cff00ffff/reload|r: ProcDoc then sets " ..
            (#rows > 1 and "them" or "it") .. " to always visible" ..
            (hide and (" and keeps " .. (#rows > 1 and "them" or "it") .. " out of sight itself.") or "."))
    end
    if RefreshOptions then RefreshOptions() end
end

-- /procdoc cdm: what the Cooldown Manager is tracking and what ProcDoc reads from it
function CDM.Report()
    wipe(CDM.byID)
    local keysShown = false
    local on = CDM.Enabled()
    Print("Blizzard's Cooldown Manager: " .. ((on == true and "on") or
        (on == false and "|cffff5555off|r (type |cff00ffff/procdoc cdm on|r)") or "unknown"))
    -- each row: shown by the game?, its own opacity, hidden by ProcDoc?, Hidden in Edit Mode?
    local editHidden = {}
    for _, name in ipairs(CDM.HiddenRows()) do editHidden[name] = true end
    for _, name in ipairs(CDM.HIDE) do
        local v = _G[name]
        if type(v) == "table" then
            local shown, alpha = Clean(SafeCall(v.IsShown, v)), Clean(SafeCall(v.GetAlpha, v))
            local mine = CDM.holder and SafeCall(v.GetParent, v) == CDM.holder
            DEFAULT_CHAT_FRAME:AddMessage(string.format("  %s: %s, opacity %s%s%s", name,
                (shown == nil and "?") or (shown and "shown") or "hidden by the game",
                type(alpha) == "number" and string.format("%d%%", math.floor(alpha * 100 + 0.5)) or "?",
                mine and ", hidden by ProcDoc (Settings > Setup > Hide its icons)" or "",
                editHidden[name] and (", |cffff5555set to Hidden in Edit Mode|r (it can't see buffs; " ..
                    "ProcDoc fixes this when you log out or /reload)") or ""))
        end
    end
    for _, name in ipairs(CDM.VIEWERS) do
        local viewer = _G[name]
        if type(viewer) ~= "table" or type(viewer.GetChildren) ~= "function" then
            Print(name .. ": not found")
        else
            local kids = { viewer:GetChildren() }
            Print(string.format("%s: %d icon(s)", name, #kids))
            for _, f in ipairs(kids) do
                local cid = CDM.CooldownID(f)
                if cid then
                    local names = {}
                    for _, id in ipairs(CDM.SpellIDs(cid, f)) do
                        names[#names + 1] = (GetSpellNameCompat(id) or "?") .. " " .. id
                    end
                    local proc = CDM.ProcFor(cid, f)
                    local active, why = CDM.Active(f)
                    local state = (active == nil and "unknown") or (active and "active") or "inactive"
                    DEFAULT_CHAT_FRAME:AddMessage(string.format("  #%d %s -> %s, %s (%s)", cid,
                        #names > 0 and table.concat(names, ", ") or "no spell info",
                        proc and ("|cff00ff96" .. proc.buffName .. "|r") or "not in ProcDoc yet (add it in /procdoc for an alert or reminder)", state, why))
                    if not keysShown then
                        -- the icon's own fields, to see which ones say "active" on this client
                        keysShown = true
                        local keys = {}
                        for k in pairs(f) do
                            if type(k) == "string" and (k:lower():find("aura") or k:lower():find("active")
                                or k:lower():find("spell") or k:lower():find("cooldown")) then
                                keys[#keys + 1] = k
                            end
                        end
                        table.sort(keys)
                        Print("icon fields: " .. (#keys > 0 and table.concat(keys, ", ") or "none"))
                        Trace("Cooldown Manager icon fields: %s", table.concat(keys, ", "))
                    end
                end
            end
        end
    end
    -- reaction abilities on the cooldown rows, and what ProcDoc can read of them
    wipe(CDM.actByID)
    for _, name in ipairs(CDM.ACTION_VIEWERS) do
        local viewer = _G[name]
        if type(viewer) == "table" and type(viewer.GetChildren) == "function" then
            for _, f in ipairs({ viewer:GetChildren() }) do
                local proc = CDM.ActionFor(CDM.CooldownID(f), f)
                if proc then
                    local state = CDM.ActionState(f)
                    DEFAULT_CHAT_FRAME:AddMessage(string.format("  %s (%s): %s", proc.buffName, name, state))
                    Trace("%s icon on the Cooldown Manager: %s", proc.key, state)
                end
            end
        end
    end
    -- buff procs the Cooldown Manager doesn't offer at all: Forever hides buffs
    -- from addons mid-fight, so ProcDoc only sees these out of combat
    local offered, answered = CDM.Offered()
    if answered then
        local listed, missing = {}, {}
        for _, p in ipairs(offered) do listed[p.key] = true end
        for _, p in ipairs(buffProcs) do
            if IsProcEnabled(p) and not p.cdm and not listed[p.key] then missing[#missing + 1] = p.buffName end
        end
        if #missing > 0 then
            Print("Not in the Cooldown Manager's buff lists (ProcDoc only sees them out of combat): "
                .. table.concat(missing, ", "))
        else
            Print("Every buff proc you have on is in the Cooldown Manager's buff lists.")
        end
    end
end

-- Procs whose stacks the game hides in combat (Maelstrom Weapon: its Cooldown
-- Manager icon, from Forever 1.60.1.71427, hides the count from 2), read there
-- from the spell they change (`castSignal` = { spell, perStack, maxStacks }):
-- each stack takes `perStack` off its mana cost, and Forever leaves a spell's
-- cost and cast time readable in combat. The count is how far the cost is
-- below the spell's own; out of combat (the buff readable) ProcDoc learns
-- what the spell's own cost is, so talents and ranks are allowed for. A free
-- cast at full stacks is also instant, which tells it from a cast made free
-- by something else (Clearcasting). The proc's source is "signal"; a stack
-- more starts its countdown over, and none left means it's gone.
local Signal = { base = {}, live = {} }

-- Can this proc's stacks be read from its spell in a fight? (One with `verify`
-- only once its cost was seen to follow the stacks: Signal.Read.)
function Signal.Usable(proc)
    local sig = proc.castSignal
    if not sig then return false end
    if not sig.verify then return true end
    local seen = ProcDocDB.signalOK[playerClass]
    return (seen and seen[proc.key]) and true or false
end

-- "Show the alert at (stacks)": with fewer, its alert stays hidden. Out of
-- combat the buff check leaves such a buff out (MakeAuraInfo); in a fight the
-- count comes from elsewhere (Maelstrom Weapon's from Lightning Bolt) and
-- wasn't checked, so it showed from the first stack. A count nobody can read
-- shows the alert, as before, but not one whose stacks its spell gives: that
-- waits for its count. (Since Forever 1.60.1.71427 Maelstrom Weapon has a
-- Cooldown Manager icon, which lights it in a fight with its count hidden from
-- 2 stacks: with 3 left from the last pull, its alert showed the 5-stack wings
-- until Lightning Bolt was read.)
function Remind.Below(a)
    local need = PS(a.proc.key).minStacks or a.proc.minStacks
    if not (need and need > 1) then return false end
    local n = Pips.Count(a)
    if n == nil then return Signal.Usable(a.proc) end
    return n < need
end

-- How many stacks of it you have while your buffs can be read: its alert's
-- count, else the buff's own (one below "Show the alert at" has no alert to
-- count). nil: can't tell. (Taken from the alert alone, 3 stacks left from a
-- fight counted as none, so Lightning Bolt's cost and cast time with them were
-- taken for its own, and the next fight read a stack or two short.)
function Signal.Held(proc)
    local a = alerts[proc.key]
    local aura = a and a.sources.aura
    if aura then return aura.stacks or 1 end
    for _, id in ipairs(proc.spellIDs or {}) do
        local ok, buff = LookupPlayerAuraBySpellID(id)
        if not ok then return nil end
        if buff then
            local n = Clean(buff.applications)
            return (type(n) == "number" and n > 1) and n or 1
        end
    end
    return 0
end

function Signal.ManaCost(id)
    local costs = Clean(SafeCall(C_Spell and C_Spell.GetSpellPowerCost, id))
    if type(costs) ~= "table" then return nil end
    for _, c in ipairs(costs) do
        local kind = type(c) == "table" and Clean(c.type)
        if kind == 0 or (kind == nil and #costs == 1) then          -- (0 = mana)
            local v = type(c) == "table" and Clean(c.cost)
            if type(v) == "number" then return v end
        end
    end
end

-- Stacks from the spell right now, or nil when it can't tell; and whether
-- the spell's own cost is known for sure (measured out of combat)
function Signal.Read(proc, sig)
    sig.name = sig.name or GetSpellNameCompat(sig.spell)
    local info = sig.name and Clean(SafeCall(C_Spell and C_Spell.GetSpellInfo, sig.name))
    local id = type(info) == "table" and Clean(info.spellID)
    if not id then return nil end
    local cost, ct = Signal.ManaCost(id), Clean(info.castTime)
    if type(cost) ~= "number" or type(ct) ~= "number" then return nil end
    local b = Signal.base[id] or {}
    Signal.base[id] = b
    if not CDM.Hidden() then
        -- buffs readable: the stacks are known, so the spell's own cost is too
        -- (not from a free cast: Clearcasting would make its cost look like 0)
        local n = Signal.Held(proc)
        if n == nil then return nil end
        if n < sig.maxStacks and cost > 0 then
            b.cost, b.sure = cost / (1 - sig.perStack * n), true
            if n == 0 then b.ct = ct end
        end
        -- `verify` (Arcane Blast): read in a fight only once its cost has been
        -- seen to follow the stacks here, where both can be read (kept for good)
        if sig.verify and cost > 0 then
            if n == 0 then
                b.zero = cost
            elseif b.zero and math.abs(cost - b.zero * (1 - sig.perStack * n)) <= 0.03 * cost then
                local seen = ProcDocDB.signalOK[playerClass] or {}
                ProcDocDB.signalOK[playerClass] = seen
                if not seen[proc.key] then
                    seen[proc.key] = true
                    Trace("%s: its stacks can be read from %s's cost in a fight", proc.key, sig.name or "?")
                end
            end
        end
        return nil
    end
    if not (Signal.Usable(proc) and (b.sure or not sig.verify)) then return nil end
    if sig.perStack < 0 and cost == 0 then return nil end              -- (a cost that grows: free means something else)
    if not b.sure and (b.cost or 0) < cost then b.cost = cost end      -- (never calibrated: the most seen)
    if (b.ct or 0) < ct then b.ct = ct end
    if not b.cost or b.cost <= 0 then return nil end
    -- Each stack takes the same share off the cost and off the cast time; other
    -- things take it off only one (Eureka!, Clearcasting, Convection the cost;
    -- haste the cast time). From the cost alone a spent Maelstrom Weapon still
    -- read 1 under Eureka!, and a Clearcasting that made the bolt free kept the
    -- old count: the alert stayed up. So once the two have been seen to agree
    -- (the cast time follows the stacks: `ctFollows`), the lower count is used.
    local bct = b.ct or 0                                             -- (none seen yet: only instant casts so far)
    local byCost = (cost == 0) and sig.maxStacks or math.floor((1 - cost / b.cost) / sig.perStack + 0.5)
    local byTime = (bct > 0) and math.floor((1 - ct / bct) / sig.perStack + 0.5) or nil
    if byTime and byCost >= 1 and byTime == byCost then b.ctFollows = true end
    local n = byCost
    if b.ctFollows and byTime then
        n = math.min(byCost, byTime)
    elseif cost == 0 and not (ct == 0 and bct > 0) then
        return nil                                                    -- free for another reason
    end
    return math.max(0, math.min(sig.maxStacks, n)), b.sure
end

function Signal.Poll()
    local now = GetTime()
    for _, proc in ipairs(buffProcs) do
        local sig = proc.castSignal
        if sig and IsProcEnabled(proc) then
            local ok, n, sure = pcall(Signal.Read, proc, sig)
            local info = Signal.live[proc.key]
            if not CDM.Hidden() then
                if info then                                          -- the buff check rules again
                    Signal.live[proc.key] = nil
                    SetLive(proc, "signal", nil)
                end
            elseif ok and n and n > 0 then
                local dur = proc.lastDuration or proc.baseDuration
                if not info then
                    info = {}
                    Signal.live[proc.key] = info
                    -- already up before the fight: its real time left
                    local a = alerts[proc.key]
                    local aura = a and a.sources.aura
                    if aura and aura.exp and aura.exp > now then
                        info.exp, info.dur, info.stacks = aura.exp, aura.dur, n
                    end
                    Trace("%s: %d stack(s), read from %s", proc.key, n, sig.name or "?")
                end
                -- a stack more starts its countdown over. A `fixedTime` one (Arcane Blast)
                -- keeps its time from the first stack, unless there are fewer than
                -- before: that one ended and a new one began
                if proc.fixedTime then
                    if dur and (not info.exp or n < (info.stacks or 0)) then info.exp, info.dur = now + dur, dur end
                elseif n > (info.stacks or 0) and dur then
                    info.exp, info.dur = now + dur, dur
                end
                info.stacks = n
                SetLive(proc, "signal", info)
            elseif ok and n == 0 and proc.lastGain and now - proc.lastGain < CDM.STACK_LAG then
                -- (your cast that gives one went out a moment ago: the spell's cost
                -- shows it a moment later, so this is the cost from before it)
            elseif ok and n == 0 then
                -- none left. What the buff check saw before the fight is dropped
                -- too, but only when the spell's own cost is known for sure
                local a = alerts[proc.key]
                local aura = sure and a and a.sources.aura
                if info or aura then
                    Signal.live[proc.key] = nil
                    SetLive(proc, "signal", nil)
                    if aura then ClearAuraSource(proc) end                 -- spent mid-fight
                    Trace("%s: none left (%s back to its own cost)", proc.key, sig.name or "?")
                end
            end
        end
    end
end

-- /procdoc check: is everything ProcDoc relies on right in this game?
--  1) every spell number it uses, for every class (the game has every class's
--     spells, so any character can check them all): each must exist, and in
--     an English client carry the name ProcDoc expects
--  2) this character: Blizzard's Cooldown Manager on, ProcDoc setting it up,
--     its buff rows not Hidden, and how each of your procs is seen in combat
function CDM.Check()
    local english = ((GetLocale and Clean(SafeCall(GetLocale))) or "enUS"):sub(1, 2) == "en"
    local checked, counted, problems = 0, {}, {}
    local function Check(id, want, what)
        if not counted[id] then counted[id], checked = true, checked + 1 end
        local name = GetSpellNameCompat(id)
        if not name then
            problems[#problems + 1] = string.format("%s: spell %d isn't in this game", what, id)
        elseif want and english and name ~= want then
            problems[#problems + 1] = string.format("%s: spell %d is \"%s\", not \"%s\"", what, id, name, want)
        end
    end
    local function Class(cls) return cls:sub(1, 1) .. cls:sub(2):lower() end
    for cls, list in pairs(PROC_DATA) do
        for _, p in ipairs(list) do
            local what = Class(cls) .. " " .. p.buffName
            for _, id in ipairs(p.spellIDs or {}) do Check(id, p.buffName, what) end
            for _, id in ipairs(p.cdmIDs or {}) do Check(id, nil, what .. " (its Cooldown Manager entry)") end
            for _, id in ipairs(p.talentIDs or {}) do Check(id, p.talent, what .. " (its talent)") end
            if p.castSignal then Check(p.castSignal.spell, nil, what .. " (the spell it's read from)") end
        end
    end
    for cls, list in pairs(ACTION_PROCS) do
        for _, p in ipairs(list) do Check(p.spellID, p.spellName, Class(cls) .. " " .. p.buffName) end
    end
    for name, id in pairs(CONSUMER_IDS) do Check(id, name, "spender " .. name) end
    if #problems == 0 then
        Print(string.format("check: all %d spell numbers ProcDoc uses (every class) are in this game%s.",
            checked, english and ", with the names it expects" or ""))
    else
        Print(string.format("check: |cffff5555%d problem(s)|r in %d spell numbers:", #problems, checked))
        for _, line in ipairs(problems) do DEFAULT_CHAT_FRAME:AddMessage("  " .. line) end
    end

    -- this character
    local on = CDM.Enabled()
    Print("Blizzard's Cooldown Manager: " .. ((on == true and "on") or
        (on == false and "|cffff5555off|r (type |cff00ffff/procdoc cdm on|r)") or "can't tell"))
    local rowBad = 0
    if on ~= false then                                  -- (off: every row is hidden, and the line above says so)
        local rowLines
        rowLines, rowBad = CDM.RowNotes()
        for _, line in ipairs(rowLines) do DEFAULT_CHAT_FRAME:AddMessage("  " .. line) end
    end
    local watched, offered = {}, {}
    for _, f in ipairs(CDM.Items()) do
        local p = CDM.ProcFor(CDM.CooldownID(f), f)
        if p and not Mirror.Prefers(p) then watched[p.key] = true end
    end
    local wanted, listed = CDM.Wanted()
    for _, w in ipairs(wanted) do offered[w.proc.key] = true end
    local bad = 0
    Print("buff alerts drawn by the game in combat: " .. Mirror.Note())
    Print("your procs in combat:")
    for _, proc in ipairs(classProcs) do
        if IsProcEnabled(proc) then
            local how
            if proc.isAction then
                how = (proc.custom or proc.cdm) and "from its cooldown (your own ability)"
                    or "lights up when the game says you can use it"
            elseif watched[proc.key] and Mirror.Covers(proc) and Mirror.OnlyGameKnows(proc) then
                how = "drawn by the game itself (it knows your stacks), with its sound from its Cooldown Manager icon"
            elseif watched[proc.key] then
                how = "seen (its Cooldown Manager icon)"
            elseif proc.castSignal and Signal.Usable(proc) then
                how = "seen (read from " .. (GetSpellNameCompat(proc.castSignal.spell) or "its spell") .. ")"
            elseif Mirror.Covers(proc) and Mirror.OwnsSound(proc) then
                how = "drawn by the game itself, and its sound played by the game (nothing to set up)"
            elseif Mirror.Covers(proc) then
                how = "drawn by the game itself (nothing to set up" ..
                    (offered[proc.key] and "; its sound mid-fight too after your next /reload)" or ")")
            elseif proc.fixedTime and proc.gainedBy then
                how = "lit by your own casts"
            elseif offered[proc.key] then
                how = "|cffffd100in the Cooldown Manager's list, not tracked yet|r: "
                    .. "ProcDoc adds it at your next /reload"
                bad = bad + 1
            elseif listed[proc.key] then
                how = "not learned on this character (it shows mid-fight once you have it)"
            elseif proc.predictOn then
                how = "lit by your killing blow (the Cooldown Manager doesn't list it)"
            elseif Mirror.OwnsSound(proc) then
                how = "|cffff5555only out of combat|r on screen (the Cooldown Manager doesn't list it), "
                    .. "but the game plays its sound in a fight too"
                bad = bad + 1
            else
                how = "|cffff5555only out of combat|r (the Cooldown Manager doesn't list it)"
                bad = bad + 1
            end
            DEFAULT_CHAT_FRAME:AddMessage("  " .. proc.buffName .. ": " .. how)
        end
    end
    if bad == 0 and rowBad == 0 and #problems == 0 and on ~= false then Print("everything checks out.") end
end

-- 9b) Mirror: buff alerts drawn by the game itself, in combat
--
-- In combat Forever hides your buffs from addons. But it has a frame type of
-- its own for exactly this, the aura container (Blizzard_AuraContainer:
-- CreateFrame("AuraContainer", ..., "CustomAuraContainerTemplate")): an addon
-- adds an "aura slot" for a list of buff numbers and builds its own frames
-- inside the slot's button, and the GAME then shows that button while the buff
-- is on you, mid-fight included, with the buff's real time left and stacks.
-- The addon never learns when. No Cooldown Manager, no setup, no /reload.
--
-- So every ticked buff proc gets a copy of its alert in such a slot (the same
-- image, place, size and turn; ProcDoc's own pieces aren't moved). The copy is
-- switched on when a fight starts and off when it ends:
--   * out of combat ProcDoc reads your buffs and draws its own alert, as ever
--   * in combat the game draws the copy, and ProcDoc's own alert for that proc
--     steps aside (Mirror.Owns, asked in RefreshAlert), so there's never two
-- A proc ProcDoc can follow in combat by itself keeps its own alert there,
-- sound included: one with a Cooldown Manager icon watching it, and one read
-- from a spell (`castSignal`). Reminders and reaction abilities aren't buffs
-- being up, so they're never copied.
--
-- What the game allows, and so how a copy is built (its own code:
-- Blizzard_CustomAuraContainer.lua, Blizzard_CustomAuraButton.lua):
--   * the slot's frames can't be touched in a fight ("deny tainted access when
--     auras are secret"): everything is built and changed out of combat, and a
--     change made mid-fight waits for its end (Mirror.Tick). Only switching a
--     slot on or off is done at any time (a call on the container).
--   * a slot can't be removed again: one that's no longer needed stays off
--   * nothing of ProcDoc's runs when the game shows the copy. Its sound, when
--     no Cooldown Manager icon watches it, is one the game plays itself
--     (Mirror.SyncSounds); its pulse is a looping animation the game plays
--     while it shows (Mirror.Animate). No pop-in: in real fights the picture
--     went missing once a one-off animation had played.
--     The countdown is written by the game (SetDurationText) with
--     ProcDoc's font, place and colours
--   * stacks: a button can carry one bar the game shows from n stacks up
--     (SetApplicationBar). So a copy is a pile of "layers", one slot per
--     stack count that changes something: the lit dot for that count, the
--     next image of a `stackImages` set (drawn over the one before), the
--     second side of a one-side-per-stack pair, the `capImage`
--   * only buffs: the game won't match a debuff on yourself by its number, so
--     a proc whose aura is flagged as one (Arcane Blast: `noMirror`) can't be
--     copied. That one ProcDoc lights from your own casts (Predict.Gain).
-- Anything the game refuses is caught (pcall): the proc then simply keeps
-- ProcDoc's own alert, as before. /procdoc check says which is which, and
-- /procdoc mirror switches all of it off.

-- Blizzard's aura container, made once (false: this game has none, or it refused)
function Mirror.Box()
    if Mirror.box ~= nil then return Mirror.box or nil end
    Mirror.box = false
    local addons = _G.C_AddOns
    local load = (addons and addons.LoadAddOn) or _G.LoadAddOn
    if load then pcall(load, "Blizzard_AuraContainer") end
    local ok, c = pcall(CreateFrame, "AuraContainer", "ProcDocAuraContainer", UIParent, "CustomAuraContainerTemplate")
    if not ok or type(c) ~= "table" or type(c.AddAuraSlot) ~= "function" then
        Mirror.why = ok and "it has no aura slots" or tostring(c)
        Trace("mirror: no aura container (%s)", Mirror.why)
        return nil
    end
    pcall(c.SetAllPoints, c, UIParent)
    pcall(c.SetFrameStrata, c, "MEDIUM")
    pcall(c.SetUnit, c, "player")
    pcall(c.SetEnabled, c, true)
    Mirror.box = c
    Trace("mirror: the game's aura container is there")
    return c
end

-- The buff numbers to look for: the proc's own and those learned from scans
function Mirror.Ids(proc)
    local ids, list = {}, {}
    for _, id in ipairs(proc.spellIDs or {}) do ids[id] = true end
    for id in pairs(proc.learnedIDs or {}) do ids[id] = true end
    for id in pairs(ids) do list[#list + 1] = id end
    table.sort(list)
    return ids, table.concat(list, ",")
end

-- Should the game draw this proc in combat?
function Mirror.Wants(proc)
    return (not G.noMirror and not proc.isAction and not proc.noMirror and not proc.castSignal
        and IsProcEnabled(proc) and not Remind.Is(proc) and not PS(proc.key).oocOnly) and true or false
end

-- Procs whose stacks only the game knows mid-fight are drawn by it in every
-- fight, even with a Cooldown Manager icon watching them. In combat the game
-- hides the stack count (the icon's own count reads 1 at one stack and nothing
-- from two), and the game's copy follows the real stacks; the icon still gives
-- the sound when it lights up.
--   * A pair that shows one side per stack (Fingers of Frost): ProcDoc sees
--     your cast spend a charge, but nothing tells it when a new proc fills
--     them up again, so its own alert stayed on one side.
--   * `gameStacks` with its stack dots on (Heating Up): its stacks come from
--     crits, which ProcDoc can't see in a fight, so its dots were wrong.
--   * a buff you added (from the Cooldown Manager's list, or your own) that
--     has been seen with more than one stack, with its dots on, when nothing
--     ProcDoc reads in a fight counts them (Mirror.Uncounted). Vengeance: its
--     stacks come from crits too, and its dots stayed as they were until the
--     fight ended.
function Mirror.OnlyGameKnows(proc)
    if (proc.gameStacks or Mirror.Uncounted(proc)) and Pips.Enabled(proc) then return true end
    local _, _, both = ProcPlacement(proc)
    return (both and Pips.SidesByStacks(proc)) and true or false
end
function Mirror.Uncounted(proc)
    -- (the built-ins are each set up: charges ProcDoc counts, signals, gameStacks)
    if not (proc.cdm or proc.custom or proc.auto) then return false end
    return (proc.maxSeen or 0) > 1
end

-- Is there a working copy of it (so it's seen mid-fight with nothing to set up)?
function Mirror.Covers(proc)
    local set = Mirror.sets[proc.key]
    return (set ~= nil and set.ready == true and Mirror.Wants(proc)) and true or false
end

-- What a proc's copy is made of: a list of images, countdowns and dots, each
-- with the number of stacks it shows from (0: whenever the buff is up). The
-- same sums as LayoutAlert and the per-frame drawing (section 5).
function Mirror.Spec(proc)
    local s = PS(proc.key)
    local x, y, both, region = ProcPlacement(proc)
    local img, w, h, isIcon = ResolveImage(proc)
    if not w then
        if region == "TB" then w, h = 256, 128 else w, h = 128, 256 end
    end
    local scale = (s.scale or LAYOUT.scale) * (G.masterScale or 1)
    local pixelScale = scale * PixelFactor()
    local count = both and 2 or 1
    local need = s.minStacks or proc.minStacks
    local base = (need and need > 1) and need or 0
    local function From(k) return (k <= 1) and base or math.max(k, base) end
    local imgs = (not s.image) and proc.stackImages or nil
    local sides = count == 2 and Pips.SidesByStacks(proc)
    -- (as many dots as the player set, the proc's own, or the most it can have or was seen with)
    local dots = Pips.Enabled(proc) and (s.maxStacks or proc.dotSlots or math.max(proc.maxSeen or 0, proc.charges or 0)) or 0
    local alpha = s.alpha or 1
    local els = {}
    local function Add(kind, from, e)
        e.kind, e.from = kind, from
        els[#els + 1] = e
    end
    local fontPath, fontSize, outline = TimerFont(proc, scale)
    local tr, tg, tb = ColorRGB(s.timerColor or G.timerColor or "gold")
    local lr, lg, lb = ColorRGB(G.timerLowColor or "red")
    local pr, pg, pb = ColorRGB(s.pipColor or "gold")
    local pipSize = Pips.Size(proc, scale)
    for i = 1, count do
        local first = (sides and i == 2) and 2 or 1          -- the stack count this side first shows at
        local px = (i == 2) and -x or x
        local side = (i == 2) and -1 or 1
        local rot, flip, dw, dh = PieceOrientation(region, px, y, w, h, s)
        local bw, bh = dw * pixelScale, dh * pixelScale
        if imgs then
            for k = first, #imgs do
                Add("tex", From(k), { img = imgs[k], x = px, y = y, w = bw, h = bh, rot = rot, flip = flip, a = alpha })
            end
        else
            Add("tex", From(first), { img = img, x = px, y = y, w = bw, h = bh, rot = rot, flip = flip, icon = isIcon, a = alpha })
        end
        if TimerEnabled(proc) and not (i == 2 and s.timerOneSide) then
            Add("timer", From(first), { x = px + (s.timerX or 0) * bw * side, y = y + (s.timerY or 0) * bh,
                w = math.max(28, fontSize * 2.6), h = math.max(18, fontSize * 1.5),
                img = fontPath, size = fontSize, outline = outline, r = tr, g = tg, b = tb, a = G.timerTextAlpha or 0.85,
                lr = lr, lg = lg, lb = lb, low = G.timerLowThreshold or 3, decimals = G.timerDecimals ~= false })
        end
        if dots >= 2 and not (i == 2 and s.pipOneSide) then
            local cx, cy = px + (s.pipX or 0) * bw * side, y + (s.pipY or -0.6) * bh
            local layout, bow, tex = s.pipLayout or "row", Pips.Bow(s, side, px), Pips.Tex(proc)   -- (as Pips.Draw lays them out)
            for k = 1, dots do
                local ox, oy = Pips.Offset(layout, k, dots, pipSize, bow)
                local dx, dy = cx + ox, cy + oy
                Add("dot", From(first), { img = tex, x = dx, y = dy, w = pipSize, h = pipSize, r = 0.5, g = 0.5, b = 0.55, a = 0.35 * alpha })
                Add("dot", From(math.max(k, first)), { img = tex, x = dx, y = dy, w = pipSize, h = pipSize, r = pr, g = pg, b = pb, a = alpha, lit = true })
            end
        end
    end
    if imgs and proc.capImage then
        local size = IMAGE_SIZE[proc.capImage:lower()]
        Add("tex", From(#imgs + 1), { img = proc.capImage, x = (both and 0 or x) + (s.capX or 0),
            y = y + LAYOUT.topY + LAYOUT.top2 - LAYOUT.sideY + (s.capY or 0),
            w = (size and size[1] or 256) * pixelScale, h = (size and size[2] or 128) * pixelScale, rot = 0, flip = false, a = alpha })
    end
    -- its signature: the copy is only rebuilt when this changes
    local parts = {}
    for n, e in ipairs(els) do
        parts[n] = string.format("%s:%d:%s:%.1f:%.1f:%.1f:%.1f:%s:%s:%s:%.2f:%s:%s", e.kind, e.from, tostring(e.img),
            e.x, e.y, e.w, e.h, tostring(e.rot), tostring(e.flip), tostring(e.size), e.a,
            tostring(e.r) .. tostring(e.g) .. tostring(e.b) .. tostring(e.lit), tostring(e.low) .. tostring(e.decimals) .. tostring(e.outline))
    end
    return els, table.concat(parts, ";")
end

-- One layer of a copy: an aura slot whose button the game shows with the buff
-- and, from `from` stacks up, the bar inside it that carries the layer's parts
function Mirror.Layer(set, id, from, most)
    local layer = set.layers[id]
    if layer then return layer end
    local box = Mirror.Box()
    if not box then return nil end
    layer = { id = id, key = "ProcDoc:" .. set.proc.key .. ":" .. id, tex = {}, dots = {}, used = 0 }
    local ok, b = pcall(box.AddAuraSlot, box, layer.key, "HELPFUL", { candidateFilters = { includeSpellIDs = set.ids } })
    if ok and type(b) ~= "table" and box.GetAuraSlotFrame then ok, b = pcall(box.GetAuraSlotFrame, box, layer.key) end
    if not ok or type(b) ~= "table" then
        set.failed = "the game refused an aura slot: " .. tostring(b)
        return nil
    end
    set.layers[id] = layer
    layer.button, layer.root = b, b
    pcall(box.SetAuraSlotEnabled, box, layer.key, false)      -- (on in combat only: Mirror.Combat)
    b:EnableMouse(false)
    b:SetSize(1, 1)
    b:ClearAllPoints()
    b:SetPoint("CENTER", UIParent, "CENTER")
    if from > 0 then
        local bar = CreateFrame("StatusBar", nil, b)
        bar:SetAllPoints(b)
        local okBar, err = pcall(b.SetApplicationBar, b, bar, { minApplications = from, maxApplications = math.max(from + 1, most) })
        if not okBar then
            layer.dead = true                                 -- (shown from the first stack would be wrong: left out)
            bar:Hide()
            Trace("mirror: %s can't show from %d stacks (%s)", set.proc.key, from, tostring(err))
        end
        layer.root = bar
    end
    return layer
end

-- An image of the copy: its place and size on a frame of ProcDoc's own, the
-- art inside it. The frames inside are the ones 4.19.0 animated, kept as they
-- are; `beat` carries the pulse (Mirror.Animate), `pop` and `glow` (4.19.0's
-- pop-in and flash) are left still.
function Mirror.Tex(layer, e)
    layer.nTex = layer.nTex + 1
    local it = layer.tex[layer.nTex]
    if not it then
        it = CreateFrame("Frame", nil, layer.root)
        it.pop = CreateFrame("Frame", nil, it)
        it.pop:SetAllPoints(it)
        it.beat = CreateFrame("Frame", nil, it.pop)
        it.beat:SetAllPoints(it.pop)
        it.art = it.beat:CreateTexture(nil, "ARTWORK")
        it.art:SetAllPoints(it.beat)
        it.glow = CreateFrame("Frame", nil, it)
        it.glow:SetAllPoints(it)
        it.glow:SetAlpha(0)                                    -- (see-through: 4.19.0's flash, no longer played)
        it.flash = it.glow:CreateTexture(nil, "OVERLAY")
        it.flash:SetAllPoints(it.glow)
        it.flash:SetBlendMode("ADD")
        layer.tex[layer.nTex] = it
    end
    it:ClearAllPoints()
    it:SetPoint("CENTER", ProcDoc, "CENTER", e.x, e.y)
    it:SetSize(e.w, e.h)
    it.art:SetTexture(e.img)
    ApplyTexCoord(it.art, e.flip, e.icon, e.rot)
    it.art:SetAlpha(e.a)
    it.flash:SetTexture(e.img)
    ApplyTexCoord(it.flash, e.flip, e.icon, e.rot)
    it.flash:SetAlpha(e.a)                                      -- (the proc's own opacity, as on ProcDoc's flash)
    Mirror.Animate(layer, it)
    it:Show()
end

-- A copy's pulse (a player asked for the same as ProcDoc's own): opacity and
-- size between the faintest and brightest set, at the pulse speed set, as
-- OnUpdate does, as a looping animation the game plays while the copy shows
-- (AddAuraShownAnimation). It's on the picture's `beat` frame, never on the
-- picture (the game locks what it animates: its opacity, colour and texture
-- coordinates). No pop-in: in real fights (4.19.0, and again 2026-11-24 with
-- its sizes right) the picture went missing once a one-off animation had
-- played (its flash showed, then the copy was gone until the fight ended).
-- A setting changed makes a new one (Mirror.Build's signature has these); the
-- old one is taken back.
function Mirror.AnimSig()
    local minA = G.minAlpha or 0.8
    local maxA = math.max(G.maxAlpha or 1, minA)
    local minS = G.minScale or 0.9
    local maxS = math.max(G.maxScale or 1, minS)
    if (G.pulseSpeed or 0.4) < 0.05 or (maxA - minA <= 0.01 and maxS - minS <= 0.005) then
        -- no pulse (its speed "Off", or nothing between the two): held at the brightest
        -- and largest, as ProcDoc's own alert is. The copy is drawn at full opacity and
        -- size, so for those nothing is handed to the game.
        if maxA >= 0.995 and math.abs(maxS - 1) <= 0.005 then return "" end
        return string.format("held:%.2f:%.3f", maxA, maxS)
    end
    local half = math.pi / math.max(0.2, (G.pulseSpeed or 0.4) * PULSE_RATE)
    return string.format("%.2f:%.2f:%.3f:%.3f:%.3f", minA, maxA, minS, maxS, half)
end
function Mirror.Step(group, kind, from, to, duration)
    local a = group:CreateAnimation(kind)
    if kind == "Alpha" then
        a:SetFromAlpha(from)
        a:SetToAlpha(to)
    else
        local setFrom, setTo = a.SetScaleFrom or a.SetFromScale, a.SetScaleTo or a.SetToScale
        setFrom(a, from, from)
        setTo(a, to, to)
    end
    a:SetDuration(duration)
    a:SetSmoothing("IN_OUT")
    return a
end
function Mirror.Animate(layer, it)
    local b = layer.button
    if type(b.AddAuraShownAnimation) ~= "function" then return end
    local sig = Mirror.AnimSig()
    if it.animSig == sig then return end
    if it.beatAnim and type(b.RemoveAuraShownAnimation) == "function" then
        pcall(b.RemoveAuraShownAnimation, b, it.beatAnim)
    end
    it.beatAnim, it.animSig = nil, sig
    if sig == "" then return end
    local minA = G.minAlpha or 0.8
    local maxA = math.max(G.maxAlpha or 1, minA)
    local minS = G.minScale or 0.9
    local maxS = math.max(G.maxScale or 1, minS)
    if sig:sub(1, 5) == "held:" then minA, minS = maxA, maxS end      -- (no pulse: held there, Mirror.AnimSig)
    local half = math.pi / math.max(0.2, (G.pulseSpeed or 0.4) * PULSE_RATE)
    local g = it.beat:CreateAnimationGroup()
    local built = pcall(function()
        g:SetLooping("BOUNCE")
        Mirror.Step(g, "Alpha", minA, maxA, half)
        Mirror.Step(g, "Scale", minS, maxS, half)
    end)
    if built and pcall(b.AddAuraShownAnimation, b, g) then it.beatAnim = g end
end

function Mirror.Dot(layer, e)
    if not layer.dotFrame then
        layer.dotFrame = CreateFrame("Frame", nil, layer.root)
        layer.dotFrame:SetAllPoints(layer.root)
        layer.dotFrame:SetFrameLevel((layer.root:GetFrameLevel() or 1) + 6)
    end
    layer.nDots = layer.nDots + 1
    local d = layer.dots[layer.nDots]
    if not d then
        d = layer.dotFrame:CreateTexture(nil, e.lit and "OVERLAY" or "ARTWORK")
        layer.dots[layer.nDots] = d
    end
    d:SetTexture(e.img or Pips.TEX)                           -- (the proc's dot shape)
    d:SetDrawLayer(e.lit and "OVERLAY" or "ARTWORK")
    d:ClearAllPoints()
    d:SetPoint("CENTER", ProcDoc, "CENTER", e.x, e.y)
    d:SetSize(e.w, e.h)
    d:SetVertexColor(e.r, e.g, e.b, e.a)
    d:Show()
end

-- The countdown's rules for the game: whole seconds, tenths below the "low"
-- mark (when decimals are on), and the low colour from there down
function Mirror.TimeOptions(e)
    local opts = {}
    pcall(function()
        local f = _G.C_StringUtil.CreateNumericRuleFormatter()
        local down = Enum.NumericRuleFormatRounding.Down
        if e.decimals then
            f:SetBreakpoints({ { threshold = 0, step = 0.1, rounding = down, format = "%.1f" },
                               { threshold = e.low, step = 1, rounding = down, format = "%.0f" } })
        else
            f:SetBreakpoints({ { threshold = 0, step = 1, rounding = down, format = "%.0f" } })
        end
        opts.textFormatter = f
    end)
    pcall(function()
        local curve = _G.C_CurveUtil.CreateColorCurve()
        curve:SetType(Enum.LuaCurveType.Step)
        curve:AddPoint(0, _G.CreateColor(e.lr, e.lg, e.lb, e.a))
        curve:AddPoint(e.low, _G.CreateColor(e.r, e.g, e.b, e.a))
        opts.textColor = { curve = curve, property = Enum.DurationTextBindingProperty.RemainingDuration }
    end)
    return opts
end

-- The time left, written by the game. One per button, so a second countdown
-- (the other side of a pair) gets a layer of its own (Mirror.Apply).
function Mirror.Timer(layer, e)
    local t = layer.timer
    if not t then
        t = CreateFrame("Frame", nil, layer.root)
        t:SetFrameLevel((layer.root:GetFrameLevel() or 1) + 5)
        t.text = t:CreateFontString(nil, "OVERLAY")
        t.text:SetPoint("CENTER")
        layer.timer = t
    end
    t:ClearAllPoints()
    t:SetPoint("CENTER", ProcDoc, "CENTER", e.x, e.y)
    t:SetSize(e.w, e.h)
    local look = string.format("%s:%d:%s:%.2f%.2f%.2f%.2f", tostring(e.img), e.size, tostring(e.outline), e.r, e.g, e.b, e.a)
    if layer.look ~= look then
        layer.look = look
        if layer.bound then                                   -- (the game has this text now: it may refuse a change)
            pcall(t.text.SetFont, t.text, e.img, e.size, e.outline)
            pcall(t.text.SetTextColor, t.text, e.r, e.g, e.b, e.a)
        else
            t.text:SetFont(e.img, e.size, e.outline)
            t.text:SetTextColor(e.r, e.g, e.b, e.a)
        end
    end
    local rules = string.format("%.1f:%s:%.2f%.2f%.2f:%.2f%.2f%.2f:%.2f", e.low, tostring(e.decimals), e.r, e.g, e.b, e.lr, e.lg, e.lb, e.a)
    if layer.rules ~= rules then
        local b = layer.button
        local opts = Mirror.TimeOptions(e)
        local ok = type(b.SetDurationText) == "function" and pcall(b.SetDurationText, b, t.text, opts)
        if not ok and type(b.SetDurationText) == "function" then ok = pcall(b.SetDurationText, b, t.text) end
        layer.rules, layer.bound = rules, ok and true or false
    end
    t:SetShown(layer.bound)
    layer.hasTimer = true
end

-- Puts a proc's copy together from its parts
function Mirror.Apply(set, els)
    local most = 1
    for _, e in ipairs(els) do most = math.max(most, e.from) end
    for _, layer in pairs(set.layers) do
        layer.nTex, layer.nDots, layer.hasTimer, layer.used = 0, 0, false, 0
    end
    local timers, shows = {}, 0
    for _, e in ipairs(els) do
        local id = tostring(e.from)
        if e.kind == "timer" then
            timers[e.from] = (timers[e.from] or 0) + 1
            if timers[e.from] > 1 then id = id .. "t" .. timers[e.from] end
        end
        local layer = Mirror.Layer(set, id, e.from, most)
        if layer and layer.nTex == nil then layer.nTex, layer.nDots, layer.hasTimer = 0, 0, false end
        if layer and not layer.dead then
            layer.used = layer.used + 1
            local place = (e.kind == "tex" and Mirror.Tex) or (e.kind == "dot" and Mirror.Dot) or Mirror.Timer
            local ok, err = pcall(place, layer, e)
            if ok and e.kind == "tex" then
                shows = shows + 1
            elseif not ok then
                set.failed = tostring(err)                    -- (the rest still stands; said in the trace)
            end
        end
    end
    for _, layer in pairs(set.layers) do                      -- what an earlier look left over
        for n = (layer.nTex or 0) + 1, #layer.tex do layer.tex[n]:Hide() end
        for n = (layer.nDots or 0) + 1, #layer.dots do layer.dots[n]:Hide() end
        if layer.timer and not layer.hasTimer then layer.timer:Hide() end
    end
    return shows > 0
end

-- Builds or updates one proc's copy (out of combat only)
function Mirror.Build(set, ids, idSig)
    local box = Mirror.Box()
    if not box then return end
    local els, sig = Mirror.Spec(set.proc)
    sig = idSig .. "#" .. sig .. "#" .. Mirror.AnimSig()
    if set.sig == sig and set.ready then return end
    if set.idSig ~= idSig then
        for _, layer in pairs(set.layers) do
            pcall(box.SetAuraSlotCandidateFilters, box, layer.key, { includeSpellIDs = ids })
        end
        set.ids, set.idSig = ids, idSig
    end
    set.failed = nil
    set.ready = Mirror.Apply(set, els)
    set.sig = sig
    Trace("mirror: %s %s (buff %s)", set.proc.key,
        set.ready and "can be drawn by the game" or ("left to ProcDoc's own alert: " .. tostring(set.failed or "nothing to draw")), idSig)
end

-- Brings every copy up to date (out of combat only): the procs that changed,
-- or all of them. Not while the game hides your buffs (a battleground does out
-- of combat too): it refuses then, and a refused copy would be lost. Later.
function Mirror.Sync()
    if AurasRestricted() then return end
    local all = Mirror.dirty
    Mirror.dirty = false
    for _, proc in ipairs(buffProcs) do
        if all or Mirror.touch[proc.key] then
            local set = Mirror.sets[proc.key]
            local ids, idSig = Mirror.Ids(proc)
            if Mirror.Wants(proc) and idSig ~= "" and Mirror.Box() then
                if not set then
                    set = { proc = proc, layers = {}, ids = ids }
                    Mirror.sets[proc.key] = set
                end
                set.proc = proc
                local ok, err = pcall(Mirror.Build, set, ids, idSig)
                if not ok then
                    set.ready, set.failed = false, tostring(err)
                    Trace("mirror: %s left to ProcDoc's own alert (%s)", proc.key, set.failed)
                elseif set.failed and set.said ~= set.failed then
                    set.said = set.failed
                    Trace("mirror: part of %s was refused by the game (%s)", proc.key, set.failed)
                end
            elseif set then
                set.ready = false
            end
        end
    end
    wipe(Mirror.touch)
    for key, set in pairs(Mirror.sets) do                     -- procs that are gone (removed, or rebuilt as an ability)
        if procByKey[key] ~= set.proc then set.ready = false end
    end
end

-- Switches a copy's slots on or off. Returns whether the game took it.
function Mirror.Switch(set, on)
    local box = Mirror.box
    if not box then return false end
    local took = true
    for _, layer in pairs(set.layers) do
        local want = (on and layer.used > 0 and not layer.dead) and true or false
        if layer.on ~= want then
            local ok = pcall(box.SetAuraSlotEnabled, box, layer.key, want)
            if ok and box.IsAuraSlotEnabled then
                local okNow, now = pcall(box.IsAuraSlotEnabled, box, layer.key)
                if okNow and type(now) == "boolean" then ok = (now == want) end
            end
            if ok then
                layer.on = want
            else
                layer.on, took = nil, false
            end
        end
    end
    return took
end

-- A fight starts or ends, or the game hides your buffs out of combat too (a
-- battleground: Mirror.Tick). `hidden`: it hides them now. "Only in combat"
-- ones are drawn in a fight only.
function Mirror.Combat(hidden)
    if not Mirror.box then return end
    local fight = Remind.InCombat()
    for key, set in pairs(Mirror.sets) do
        -- (one with a Cooldown Manager icon is ProcDoc's own in combat, sound and all,
        -- unless only the game can tell its stacks: Mirror.OnlyGameKnows)
        local on = (hidden and set.ready and Mirror.Wants(set.proc) and (fight or not PS(set.proc.key).combatOnly)
            and (Mirror.OnlyGameKnows(set.proc) or not (Predict.IsWatched and Predict.IsWatched(set.proc)))) and true or false
        local took = Mirror.Switch(set, on)
        local was = set.on
        set.on = on and took
        if set.on ~= was then
            local a = alerts[key]
            if a then
                if set.on and a.shown and not a.test and not unlockMode then HideAlertNow(a) end   -- the game's copy takes over at once
                RefreshAlert(a)
            end
            if set.on then Trace("mirror: %s drawn by the game %s", key, fight and "this fight" or "while your buffs are hidden") end
        end
    end
end

-- Out of combat: copies follow what changed, and a slot the game wouldn't
-- switch off yet is asked again. But a battleground hides your buffs for the
-- whole match, between its fights too (the game's "PvP match" restrictions):
-- ProcDoc can't see them there, nor build anything, so the game's copies stay
-- on as in a fight (a player: "Holy Strength procs don't show up in
-- Battlegrounds"). `HIDDEN_FOR`: for that long first, so a moment's lock (a
-- loading screen) changes nothing.
Mirror.HIDDEN_FOR = 1
function Mirror.Tick()
    if Remind.InCombat() or (InCombatLockdown and InCombatLockdown()) then return end
    local now = GetTime()
    if now - (Mirror.last or 0) < 0.3 then return end
    Mirror.last = now
    if AurasRestricted() then
        Mirror.hiddenSince = Mirror.hiddenSince or now
        if not Mirror.hiddenOn and now - Mirror.hiddenSince >= Mirror.HIDDEN_FOR then
            Mirror.hiddenOn = true
            Trace("mirror: your buffs are hidden out of combat too (a battleground): the game draws them")
            Mirror.Combat(true)
        end
        return
    end
    Mirror.hiddenSince = nil
    local wasOn = Mirror.hiddenOn
    for _, set in pairs(Mirror.sets) do
        if set.on then wasOn = true end
    end
    if wasOn then
        -- your buffs can be seen again (the match is over): ProcDoc's own alerts
        -- take over, after a re-read of what's on you (as when a fight ends)
        Mirror.hiddenOn = nil
        CheckProcs()
        Mirror.Combat(false)
        Trace("mirror: your buffs can be seen again: ProcDoc's own alerts are back")
    end
    if Mirror.dirty or next(Mirror.touch) then Mirror.Sync() end
    if Mirror.soundsPending or now - (Mirror.soundsAt or 0) >= 2 then
        Mirror.soundsAt = now
        Mirror.SyncSounds()
    end
    if Mirror.box then
        for _, set in pairs(Mirror.sets) do
            for _, layer in pairs(set.layers) do
                if layer.on ~= false then
                    Mirror.Switch(set, false)
                    break
                end
            end
            set.on = false
        end
    end
end

-- Sounds the game plays itself (C_UnitAuras.AddAuraSound, in Forever's API). A
-- buff proc no Cooldown Manager icon watches had no sound in a fight: ProcDoc
-- can't see it there. The game can play a sound when a buff lands on you, fights
-- included, so ProcDoc gives it the proc's sound for those, and plays none of its
-- own for them (out of combat the game plays it too: one sound, not two). The
-- game never tells ProcDoc it played one (that would give away the buff), so this
-- is the sound only. Registered out of combat (the game refuses it in a fight),
-- kept in step every 2 sec and right after a fight. Left to ProcDoc: a sound that
-- waits for its stacks, "Show the alert at", "Only in/out of combat", a sound kit
-- rather than a file, and procs ProcDoc follows itself mid-fight.
Mirror.sounds = {}                        -- procKey -> { sig = what was registered, ids = the game's ids for it }
function Mirror.OwnsSound(proc)
    return Mirror.sounds[proc.key] ~= nil
end
-- The sound file and buff numbers the game should play for this proc, or nil
function Mirror.SoundFor(proc)
    if G.isMuted or proc.isAction or Remind.Is(proc) or not IsProcEnabled(proc) then return nil end
    if proc.castSignal or proc.predictOn or (proc.fixedTime and proc.gainedBy) then return nil end   -- (its own in a fight)
    local s = PS(proc.key)
    if s.combatOnly or s.oocOnly or (s.minStacks or proc.minStacks or 1) > 1 or Pips.SoundAt(proc) then return nil end
    if Predict.IsWatched and Predict.IsWatched(proc) then return nil end          -- (its icon tells ProcDoc: its own sound)
    local def = SOUND_BY_KEY[s.sound or G.defaultSound]
    if not (def and def.file) then return nil end                                  -- (the game plays files, not sound kits)
    local ids = Mirror.Ids(proc)
    local list = {}
    for id in pairs(ids) do list[#list + 1] = id end
    if #list == 0 then return nil end
    table.sort(list)
    return def.file, list
end
function Mirror.SyncSounds()
    local api, trig = C_UnitAuras, Enum and Enum.UnitAuraSoundTrigger
    if not (api and api.AddAuraSound and api.RemoveAuraSound and trig and trig.Added) then return end
    if Remind.InCombat() or (InCombatLockdown and InCombatLockdown()) then Mirror.soundsPending = true; return end
    Mirror.soundsPending = nil
    local channel, want = G.soundChannel or "Master", {}
    for _, proc in ipairs(buffProcs) do
        local file, list = Mirror.SoundFor(proc)
        if file then want[proc.key] = { file = file, list = list, sig = file .. "|" .. channel .. "|" .. table.concat(list, ",") } end
    end
    for key, reg in pairs(Mirror.sounds) do
        if not (want[key] and want[key].sig == reg.sig) then
            for _, id in ipairs(reg.ids) do pcall(api.RemoveAuraSound, id) end
            Mirror.sounds[key] = nil
            Trace("%s: its sound is ProcDoc's own again", key)
        end
    end
    for key, w in pairs(want) do
        if not Mirror.sounds[key] then
            local reg = { sig = w.sig, ids = {} }
            for _, spellID in ipairs(w.list) do
                local ok, id = pcall(api.AddAuraSound, trig.Added,
                    { unitToken = "player", spellID = spellID, soundFileName = w.file, outputChannel = channel })
                if ok and Readable(id) and id then reg.ids[#reg.ids + 1] = id end
            end
            if #reg.ids > 0 then
                Mirror.sounds[key] = reg
                Trace("%s: its sound is played by the game (%d buff number(s))", key, #reg.ids)
            elseif not Mirror.soundRefused then
                Mirror.soundRefused = true
                Trace("%s: the game wouldn't take its sound", key)
            end
        end
    end
end

-- /procdoc mirror: all of it off, or on again
function Mirror.Toggle()
    G.noMirror = (not G.noMirror) or nil
    Mirror.dirty = true
    if Remind.InCombat() or Mirror.hiddenOn then Mirror.Combat(true) end
    Print(G.noMirror and "the game no longer draws your buff alerts in combat: ProcDoc shows what it can see itself there " ..
        "(through Blizzard's Cooldown Manager). |cff00ffff/procdoc mirror|r switches it back on."
        or "the game draws your buff alerts in combat again, with nothing to set up.")
end

-- /procdoc check: how many procs the game will draw, or why none
function Mirror.Note()
    if G.noMirror then return "switched off (|cff00ffff/procdoc mirror|r switches it on)" end
    if Mirror.box == false then return "|cffffd100not in this game|r (" .. tostring(Mirror.why) .. ")" end
    local n = 0
    for _, proc in ipairs(buffProcs) do
        if Mirror.Covers(proc) then n = n + 1 end
    end
    return n .. (n == 1 and " buff proc" or " buff procs") .. ", with nothing to set up"
end

do
local cdmFrame = CreateFrame("Frame", "ProcDocCooldownManagerFrame", UIParent)
for _, ev in ipairs({ "PLAYER_ENTERING_WORLD", "SPELLS_CHANGED", "PLAYER_TALENT_UPDATE", "CHARACTER_POINTS_CHANGED",
                      "PLAYER_LOGOUT" }) do
    SafeRegister(cdmFrame, ev)
end
cdmFrame:SetScript("OnEvent", GuardedHandler(function(self, event)
    if event == "PLAYER_LOGOUT" then                              -- also fires on /reload
        CDM.Setup()
    elseif event == "PLAYER_ENTERING_WORLD" then
        C_Timer.After(3, GuardedHandler(function() SyncCatalog() end))
        C_Timer.After(5, GuardedHandler(function() if initialized then CDM.Tip() end end))
        -- (the setup wizard, the first time ProcDoc runs: section 13)
        C_Timer.After(6, GuardedHandler(function() if CDM.Wizard then CDM.Wizard.Auto() end end))
    elseif not CDM.syncPending then                               -- new spells or talents: list them
        CDM.syncPending = true
        C_Timer.After(1, GuardedHandler(function() CDM.syncPending = false; SyncCatalog() end))
        -- a talent just learned can bring in a buff the Cooldown Manager isn't showing yet
        C_Timer.After(3, GuardedHandler(function()
            CDM.pendingAt = nil
            if initialized and CDM.ready then CDM.TellPending() end
        end))
    end
end))
cdmFrame:SetScript("OnUpdate", GuardedHandler(function(self, dt)
    CDM.elapsed = CDM.elapsed + dt
    if CDM.elapsed < 0.1 or not initialized then return end
    CDM.elapsed = 0
    -- (the spell signals first: a Cooldown Manager icon that lights the alert
    -- finds its count there, not a moment later. Maelstrom Weapon's first stack
    -- in a fight showed the 5-stack wings for a frame)
    Signal.Poll()
    CDM.Poll()
    Mirror.Tick()
end))
end

-- Reminders re-check on death and coming back, and a few seconds after
-- zoning (buffs can read empty for a moment then)
do
local remindFrame = CreateFrame("Frame", "ProcDocReminderFrame", UIParent)
for _, ev in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_DEAD", "PLAYER_ALIVE", "PLAYER_UNGHOST" }) do
    SafeRegister(remindFrame, ev)
end
remindFrame:SetScript("OnEvent", GuardedHandler(function(self, event)
    if event == "PLAYER_ENTERING_WORLD" then
        Remind.quietUntil = GetTime() + 3
        C_Timer.After(3.1, GuardedHandler(function()
            if initialized then CheckProcs(); Remind.RefreshAll() end
        end))
        return
    end
    if initialized then Remind.RefreshAll() end
end))
end

-- 10) Aura change event (buff-based proc refresh)
--    While buffs are hidden the payload can't say which buff changed, but a
--    change that isn't purely a removal still marks "a buff arrived" for
--    killing-blow procs.
function kill.AuraChangeKind(updateInfo)
    if type(updateInfo) ~= "table" then return "hidden" end
    local full, added, updated = updateInfo.isFullUpdate, updateInfo.addedAuras, updateInfo.updatedAuraInstanceIDs
    if issecret(full) or issecret(added) or issecret(updated) then return "hidden" end
    if full == true then return "full" end
    if type(added) == "table" and #added > 0 then return "added" end
    if type(updated) == "table" and #updated > 0 then return "updated" end
    return nil                                    -- removals only
end

local auraFrame = CreateFrame("Frame", "ProcDocAuraFrame", UIParent)
SafeRegister(auraFrame, "UNIT_AURA", "player")
auraFrame:SetScript("OnEvent", GuardedHandler(function(self, event, unit, updateInfo)
    if not initialized or not Readable(unit) or unit ~= "player" then return end
    CDM.auraTimes[GetTime()] = true                        -- (a change to your buffs this frame: CDM.HookTimers)
    updateInfo = Clean(updateInfo)
    if type(updateInfo) == "table" then
        local full = Clean(updateInfo.isFullUpdate)
        if full ~= true then
            HandleAuraUpdate(updateInfo)
        end
    end
    CheckProcs()
    local kind = kill.AuraChangeKind(updateInfo)
    if kind and auraLocked then
        Trace("buff change while hidden (%s)", kind)
        kill.NoteAura()
    end
end))

-- 11) Test proc + unlock (arrange) mode
--    Previews stay up until hidden (or the options window closes) unless a
--    duration is given; they show a looping sample countdown.

-- Length of the sample countdown for a proc
SampleDuration = function(proc)
    if proc.isAction then return GetActionProcDuration(proc) or 5 end
    local d = proc.lastDuration
    if d and d >= 2 and d <= 60 then return d end
    return 10
end

local function TestProc(proc, seconds, silent)
    local a = GetAlert(proc)
    local now = GetTime()
    if not a.test then a.testStart = now end
    a.popStart = now
    a.test = true
    a.testDuration = SampleDuration(proc)
    a.testUntil = seconds and (now + seconds) or nil
    if not a.shown then a.phase = 0 end
    RefreshAlert(a)
    if not silent and not G.isMuted then
        PlaySoundKey(PS(proc.key).sound or G.defaultSound)
    end
end

local function StopTests()
    for _, a in pairs(alerts) do
        if a.test then
            a.test, a.testUntil = false, nil
            RefreshAlert(a)
        end
    end
end

local function TestAll(seconds)
    local first = true
    for _, proc in ipairs(classProcs) do
        if IsProcEnabled(proc) then
            TestProc(proc, seconds, not first)
            first = false
        end
    end
    if first then Print("no enabled procs to preview for this class.") end
end

local function AnyAlertShown()
    for _, a in pairs(alerts) do
        if a.shown then return true end
    end
    return false
end

-- Replays the pop-in on every visible alert (previewing the pop settings)
local function PopAll()
    local now = GetTime()
    for _, a in pairs(alerts) do
        if a.shown then a.popStart = now end
    end
end

-- Stack test (/procdoc stacktest [name], or "Test stacks" on a proc page):
-- feeds a pretend stacking buff through the real alert path -- the "show at
-- N stacks" threshold, the dots and their pops, the countdown and the
-- shrink-away -- so stack visuals can be checked without a stacking buff.
local stackTest
local STACK_TEST_STEPS = { 1, 2, 3, 4, 5, 4, 3, 0 }

local function RunStackTest(proc)
    if not proc or proc.isAction then return false end
    local run = { proc = proc, i = 0, t0 = GetTime() }
    if stackTest and stackTest.proc ~= proc then SetLive(stackTest.proc, "sim", nil) end
    stackTest = run
    local function step()
        if stackTest ~= run then return end                  -- a newer test took over
        run.i = run.i + 1
        local n = STACK_TEST_STEPS[run.i]
        if not n or n == 0 then
            SetLive(proc, "sim", nil)
            stackTest = nil
            return
        end
        local need = PS(proc.key).minStacks or proc.minStacks
        if need and need > 1 and n < need then
            SetLive(proc, "sim", nil)                         -- below the threshold: hidden
        else
            SetLive(proc, "sim", { stacks = n, slots = 5, exp = run.t0 + 9, dur = 9 })
        end
        C_Timer.After(0.9, step)
    end
    step()
    return true
end

-- Called by the options window when it opens/closes: alerts take the mouse
-- (drag / Shift+wheel) only while editing.
local function SetOptionsOpen(open)
    optionsOpen = open and true or false
    RefreshAllAlerts()
end

local unlockBar, centerGuide
local function SetUnlocked(on)
    unlockMode = on and true or false
    unlockStart = GetTime()
    for _, proc in ipairs(classProcs) do
        RefreshAlert(GetAlert(proc))
    end
    if unlockMode and not unlockBar then
        unlockBar = CreateFrame("Frame", "ProcDocUnlockBar", UIParent, "BackdropTemplate")
        unlockBar:SetSize(580, 46)
        unlockBar:SetPoint("TOP", UIParent, "TOP", 0, -90)
        unlockBar:SetFrameStrata("DIALOG")
        unlockBar:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",   -- the classic dialog look
                                edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                                tile = true, tileSize = 32, edgeSize = 32, insets = { left = 11, right = 12, top = 12, bottom = 11 } })
        local txt = unlockBar:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        txt:SetPoint("LEFT", 18, 0)
        txt:SetText("|cffffd100ProcDoc|r  Drag to move  ·  Shift + wheel to resize  ·  Right-click to edit")
        local lock = CreateFrame("Button", nil, unlockBar, "UIPanelButtonTemplate")
        lock:SetSize(70, 22)
        lock:SetPoint("RIGHT", -10, 0)
        lock:SetText("Lock")
        lock:SetScript("OnClick", function() SetUnlocked(false) end)

        -- Faint crosshair through the alerts' centre point to line them up
        -- (it follows Settings > Alerts > Centre point; the screen clips it)
        centerGuide = CreateFrame("Frame", nil, UIParent)
        centerGuide:SetAllPoints(UIParent)
        centerGuide:SetFrameStrata("LOW")
        local v = centerGuide:CreateTexture(nil, "ARTWORK")
        v:SetColorTexture(1, 1, 1, 0.18)
        v:SetSize(1, 6000)
        v:SetPoint("CENTER", ProcDoc, "CENTER")
        local h = centerGuide:CreateTexture(nil, "ARTWORK")
        h:SetColorTexture(1, 1, 1, 0.18)
        h:SetSize(10000, 1)
        h:SetPoint("CENTER", ProcDoc, "CENTER")
    end
    if unlockBar then
        unlockBar:SetShown(unlockMode)
        centerGuide:SetShown(unlockMode)
    end
    if RefreshOptions then RefreshOptions() end
end

-- Minimap button (part of 11: quick access to the options / arrange mode).
-- Self-contained (no LibDBIcon). Left-click: options. Right-click: arrange
-- mode. Drag: slide it around the minimap edge (angle in G.minimapAngle).
local MINIMAP_SHAPES = {     -- which quadrants are rounded, per GetMinimapShape()
    ["ROUND"]                 = { true,  true,  true,  true  },
    ["SQUARE"]                = { false, false, false, false },
    ["CORNER-TOPLEFT"]        = { false, false, false, true  },
    ["CORNER-TOPRIGHT"]       = { false, false, true,  false },
    ["CORNER-BOTTOMLEFT"]     = { false, true,  false, false },
    ["CORNER-BOTTOMRIGHT"]    = { true,  false, false, false },
    ["SIDE-LEFT"]             = { false, true,  false, true  },
    ["SIDE-RIGHT"]            = { true,  false, true,  false },
    ["SIDE-TOP"]              = { false, false, true,  true  },
    ["SIDE-BOTTOM"]           = { true,  true,  false, false },
    ["TRICORNER-TOPLEFT"]     = { false, true,  true,  true  },
    ["TRICORNER-TOPRIGHT"]    = { true,  false, true,  true  },
    ["TRICORNER-BOTTOMLEFT"]  = { true,  true,  false, true  },
    ["TRICORNER-BOTTOMRIGHT"] = { true,  true,  true,  false },
}
local minimapButton

local function UpdateMinimapButtonPosition()
    if not minimapButton or not Minimap then return end
    local angle = math.rad(G.minimapAngle or 220)
    local x, y = math.cos(angle), math.sin(angle)
    local quadrant = 1
    if x < 0 then quadrant = quadrant + 1 end
    if y > 0 then quadrant = quadrant + 2 end
    local shape = (GetMinimapShape and SafeCall(GetMinimapShape)) or "ROUND"
    local rounded = (MINIMAP_SHAPES[shape] or MINIMAP_SHAPES.ROUND)[quadrant]
    local w = (Minimap:GetWidth() / 2) + 5
    local h = (Minimap:GetHeight() / 2) + 5
    if rounded then
        x, y = x * w, y * h
    else
        local diagW = math.sqrt(2 * w * w) - 10
        local diagH = math.sqrt(2 * h * h) - 10
        x = math.max(-w, math.min(x * diagW, w))
        y = math.max(-h, math.min(y * diagH, h))
    end
    minimapButton:ClearAllPoints()
    minimapButton:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

local function MinimapButtonDragUpdate()
    local mx, my = Minimap:GetCenter()
    local px, py = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    if not mx or not px or not scale or scale == 0 then return end
    px, py = px / scale, py / scale
    G.minimapAngle = math.floor(math.deg(atan2(py - my, px - mx)) % 360 + 0.5)
    UpdateMinimapButtonPosition()
end

local function MinimapButtonTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("ProcDoc", 1, 1, 1)
    GameTooltip:AddLine("|cffffd100Left-click|r  Open / close options", 0.85, 0.85, 0.85)
    GameTooltip:AddLine("|cffffd100Right-click|r  " .. (unlockMode and "Done arranging alerts" or "Arrange alerts on screen"), 0.85, 0.85, 0.85)
    GameTooltip:AddLine("|cffffd100Drag|r  Move this button", 0.85, 0.85, 0.85)
    GameTooltip:Show()
end

local function CreateMinimapButton()
    if minimapButton or not Minimap then return end
    local b = CreateFrame("Button", "ProcDocMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("AnyUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(24, 24)
    bg:SetPoint("CENTER")

    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetTexture(ICON)
    b.icon:SetSize(18, 18)
    b.icon:SetPoint("CENTER")
    b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(50, 50)
    border:SetPoint("TOPLEFT")

    b:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            SetUnlocked(not unlockMode)
        elseif ToggleOptions then
            ToggleOptions()
        end
        if GameTooltip:GetOwner() == self then MinimapButtonTooltip(self) end
    end)
    b:SetScript("OnMouseDown", function(self) self.icon:SetTexCoord(0.14, 0.86, 0.14, 0.86) end)
    b:SetScript("OnMouseUp", function(self) self.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92) end)
    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", MinimapButtonDragUpdate)
        GameTooltip:Hide()
    end)
    b:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
        self.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end)
    b:SetScript("OnEnter", MinimapButtonTooltip)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)

    minimapButton = b
    UpdateMinimapButtonPosition()
end

local function SetMinimapButtonShown(show)
    G.minimapHide = not show
    if show then CreateMinimapButton() end
    if minimapButton then minimapButton:SetShown(show and true or false) end
end

-- Everything the options UI needs from the core, handed over in one table:
-- Lua 5.1 allows at most 60 upvalues per function, and BuildOptionsModule
-- would otherwise capture ~60. Only values that change at runtime (G,
-- unlockMode, accent colors, playerClass, ...) stay real upvalues.
local API = {
    GetAlert = GetAlert,
    RefreshAlert = RefreshAlert,
    TestProc = TestProc,
    AnyAlertShown = AnyAlertShown,
    RefreshAllAlerts = RefreshAllAlerts,
    TestAll = TestAll,
    SOUND_BY_KEY = SOUND_BY_KEY,
    SOUNDS = SOUNDS,
    ResolveImage = ResolveImage,
    PS = PS,
    ProcPlacement = ProcPlacement,
    PieceOrientation = PieceOrientation,
    ApplyTexCoord = ApplyTexCoord,
    IsProcEnabled = IsProcEnabled,
    PSW = PSW,
    alerts = alerts,
    ReevaluateAll = ReevaluateAll,
    ProcIcon = ProcIcon,
    classProcs = classProcs,
    Print = Print,
    AddCustomProc = AddCustomProc,
    CurrentBuffOptions = CurrentBuffOptions,
    ClassSettings = ClassSettings,
    SetUnlocked = SetUnlocked,
    SetMinimapButtonShown = SetMinimapButtonShown,
    RunStackTest = RunStackTest,
    StyleAnchors = StyleAnchors,
    ROTATION_OPTIONS = ROTATION_OPTIONS,
    PlaySoundKey = PlaySoundKey,
    TimerFont = TimerFont,
    COLOR_BY_KEY = COLOR_BY_KEY,
    COLOR_CHOICES = COLOR_CHOICES,
    GetActionProcDuration = GetActionProcDuration,
    RemoveListedProc = RemoveListedProc,
    FONT_CHOICES = FONT_CHOICES,
    OUTLINE_CHOICES = OUTLINE_CHOICES,
    SOUND_CHANNELS = SOUND_CHANNELS,
    SetCVarCompat = SetCVarCompat,
    ProcDoc_LoadGlobalsFromDB = ProcDoc_LoadGlobalsFromDB,
    IMG = IMG,
    ICON = ICON,
    DEFAULT_ALERT_TEXTURE = DEFAULT_ALERT_TEXTURE,
    IMAGE_LIST = IMAGE_LIST,
    IMAGE_SIZE = IMAGE_SIZE,
    procByKey = procByKey,
    SetOptionsOpen = SetOptionsOpen,
    StopTests = StopTests,
    PopAll = PopAll,
    VERSION = VERSION,
    IS_FOREVER = IS_FOREVER,
    Remind = Remind,
    CDM = CDM,
    -- Switches a proc the player added, or one listed from the Cooldown
    -- Manager, between a buff ("buff") and an ability that lights up when
    -- it's ready to use ("ready") or comes off cooldown ("cooldown"). It's
    -- rebuilt as a new proc, so its old alert is dropped.
    SetKind = function(key, kind)
        local info = ProcDocDB.custom[playerClass] and ProcDocDB.custom[playerClass][key]
        if info then
            info.kind = (kind == "ready" and "ability") or (kind == "cooldown" and "cooldown") or nil
        elseif procByKey[key] and procByKey[key].cdm then
            PSW(key).kind = kind
        else
            return
        end
        local a = alerts[key]
        if a then
            for _, p in ipairs(a.pieces) do p:Hide() end
            alerts[key] = nil
        end
        actionState[key] = nil
        BuildClassProcs()
        if CheckProcs then CheckProcs() end
        CheckAllActionProcs()
    end,
}

-- Sections 12-13 live inside BuildOptionsModule (run once, right below) so
-- their locals don't count toward Lua's 200-locals limit for the main chunk.
-- They export OpenOptions / RefreshOptions / ToggleOptions through the
-- forward-declared locals.
local function BuildOptionsModule()
    local SetMinimapButtonShown = API.SetMinimapButtonShown
    local ICON = API.ICON
    local RunStackTest = API.RunStackTest
    local PopAll = API.PopAll
    local GetAlert, RefreshAlert, TestProc, AnyAlertShown, RefreshAllAlerts, TestAll, SOUND_BY_KEY, SOUNDS =
        API.GetAlert, API.RefreshAlert, API.TestProc, API.AnyAlertShown, API.RefreshAllAlerts, API.TestAll, API.SOUND_BY_KEY, API.SOUNDS
    local ResolveImage, PS, ProcPlacement, PieceOrientation, ApplyTexCoord, IsProcEnabled, PSW, alerts =
        API.ResolveImage, API.PS, API.ProcPlacement, API.PieceOrientation, API.ApplyTexCoord, API.IsProcEnabled, API.PSW, API.alerts
    local ReevaluateAll, ProcIcon, classProcs, Print, AddCustomProc, CurrentBuffOptions, ClassSettings, SetUnlocked =
        API.ReevaluateAll, API.ProcIcon, API.classProcs, API.Print, API.AddCustomProc, API.CurrentBuffOptions, API.ClassSettings, API.SetUnlocked
    local StyleAnchors, ROTATION_OPTIONS, PlaySoundKey, TimerFont, COLOR_BY_KEY, COLOR_CHOICES, GetActionProcDuration, RemoveListedProc =
        API.StyleAnchors, API.ROTATION_OPTIONS, API.PlaySoundKey, API.TimerFont, API.COLOR_BY_KEY, API.COLOR_CHOICES, API.GetActionProcDuration, API.RemoveListedProc
    local FONT_CHOICES, OUTLINE_CHOICES, SOUND_CHANNELS, SetCVarCompat, ProcDoc_LoadGlobalsFromDB, IMG, DEFAULT_ALERT_TEXTURE, IMAGE_LIST =
        API.FONT_CHOICES, API.OUTLINE_CHOICES, API.SOUND_CHANNELS, API.SetCVarCompat, API.ProcDoc_LoadGlobalsFromDB, API.IMG, API.DEFAULT_ALERT_TEXTURE, API.IMAGE_LIST
    local IMAGE_SIZE, procByKey, SetOptionsOpen, StopTests, VERSION, IS_FOREVER, Remind, CDM =
        API.IMAGE_SIZE, API.procByKey, API.SetOptionsOpen, API.StopTests, API.VERSION, API.IS_FOREVER, API.Remind, API.CDM
    local SetKind = API.SetKind

-- 12) GUI widget helpers, in the classic look: Blizzard's classic art (the
--     gold-trimmed dialog border, red panel buttons, classic checkboxes,
--     sliders and tooltip borders), which ships with every client. Built by
--     hand rather than from Blizzard's templates, which differ between clients.
local ART = {
    PANEL  = { bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
               edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
               tile = true, tileSize = 32, edgeSize = 32, insets = { left = 11, right = 12, top = 12, bottom = 11 } },
    BOX    = { bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
               edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
               tile = true, tileSize = 16, edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 } },
    SLIDER = { bgFile = "Interface\\Buttons\\UI-SliderBar-Background",
               edgeFile = "Interface\\Buttons\\UI-SliderBar-Border",
               tile = true, tileSize = 8, edgeSize = 8, insets = { left = 3, right = 3, top = 6, bottom = 6 } },
    BUTTON = "Interface\\Buttons\\UI-Panel-Button-",           -- .. Up / Down / Highlight
    SLICES = { { 0, 0.09375 }, { 0.09375, 0.53125 }, { 0.53125, 0.625 } },   -- its left cap, middle, right cap
    ARROW  = "Interface\\Buttons\\UI-ScrollBar-ScrollDownButton-",   -- .. Up / Down / Highlight
    ROW_HL = "Interface\\QuestFrame\\UI-QuestTitleHighlight",
}
local BORDER_R, BORDER_G, BORDER_B = 0.6, 0.6, 0.6             -- the silver of a classic tooltip border

-- Does this client have a texture atlas? Some art (Forever's character
-- select screen) is only used, so only checked, at runtime. Cached.
local atlasSeen = {}
local function HasAtlas(name)
    if atlasSeen[name] == nil then
        atlasSeen[name] = (C_Texture and C_Texture.GetAtlasInfo and SafeCall(C_Texture.GetAtlasInfo, name)) ~= nil
    end
    return atlasSeen[name]
end

-- An atlas that keeps its corners and edges when stretched to another shape
local function SliceAtlas(tex, name, margin)
    tex:SetAtlas(name)
    if tex.SetTextureSliceMargins then
        tex:SetTextureSliceMargins(margin, margin, margin, margin)
        if tex.SetTextureSliceMode and Enum and Enum.UITextureSliceMode then
            tex:SetTextureSliceMode(Enum.UITextureSliceMode.Stretched)
        end
    end
end

-- A dark box with a classic tooltip border (menus, tiles, the preview)
local function Skin(frame, r, g, b, a)
    frame:SetBackdrop(ART.BOX)
    frame:SetBackdropColor(r or 0.06, g or 0.06, b or 0.06, a or 0.92)
    frame:SetBackdropBorderColor(BORDER_R, BORDER_G, BORDER_B, 1)
end

local function FS(parent, template, text)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlight")
    if text then fs:SetText(text) end
    return fs
end

local function AttachTooltip(frame, title, body)
    frame:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title, 1, 1, 1)
        if body then GameTooltip:AddLine(body, 0.85, 0.85, 0.85, true) end
        GameTooltip:Show()
    end)
    frame:HookScript("OnLeave", function() GameTooltip:Hide() end)
end

-- The classic red panel button: left cap, stretchy middle and right cap from
-- Blizzard's button art, gold text, a glow on hover, pressed art on click
local function CreateFlatButton(parent, text, width, height, onClick)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(width, height or 24)
    b.art = {}
    for i, u in ipairs(ART.SLICES) do
        local t = b:CreateTexture(nil, "BACKGROUND")
        t:SetTexture(ART.BUTTON .. "Up")
        t:SetTexCoord(u[1], u[2], 0, 0.6875)
        b.art[i] = t
    end
    local l, m, r = b.art[1], b.art[2], b.art[3]
    local cap = math.min(12, math.floor(width / 3))
    l:SetWidth(cap); l:SetPoint("TOPLEFT"); l:SetPoint("BOTTOMLEFT")
    r:SetWidth(cap); r:SetPoint("TOPRIGHT"); r:SetPoint("BOTTOMRIGHT")
    m:SetPoint("TOPLEFT", l, "TOPRIGHT"); m:SetPoint("BOTTOMRIGHT", r, "BOTTOMLEFT")
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetTexture(ART.BUTTON .. "Highlight")
    hl:SetTexCoord(0, 0.625, 0, 0.6875)
    hl:SetBlendMode("ADD")
    hl:SetAllPoints()
    b.text = FS(b, width >= 60 and "GameFontNormal" or "GameFontNormalSmall", text)
    b.text:SetPoint("CENTER", 0, 1)
    b:SetScript("OnMouseDown", function(self)
        for _, t in ipairs(self.art) do t:SetTexture(ART.BUTTON .. "Down") end
        self.text:SetPoint("CENTER", 1, -1)
    end)
    b:SetScript("OnMouseUp", function(self)
        for _, t in ipairs(self.art) do t:SetTexture(ART.BUTTON .. "Up") end
        self.text:SetPoint("CENTER", 0, 1)
    end)
    if onClick then b:SetScript("OnClick", onClick) end
    return b
end

-- A section title in classic gold, with a faint gold rule after it
local function CreateHeader(parent, text, width)
    local h = CreateFrame("Frame", nil, parent)
    h:SetSize(width or 250, 18)
    h.text = FS(h, "GameFontNormal", text)
    h.text:SetPoint("LEFT")
    local line = h:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(1, 0.82, 0, 0.22)
    line:SetHeight(1)
    line:SetPoint("LEFT", h.text, "RIGHT", 8, 0)
    line:SetPoint("RIGHT")
    return h
end

-- The classic checkbox
local function CreateCheck(parent, label, get, set, tip)
    local c = CreateFrame("CheckButton", nil, parent)
    c:SetSize(22, 22)
    c:SetNormalTexture("Interface\\Buttons\\UI-CheckBox-Up")
    c:SetPushedTexture("Interface\\Buttons\\UI-CheckBox-Down")
    c:SetHighlightTexture("Interface\\Buttons\\UI-CheckBox-Highlight", "ADD")
    c:SetCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check")
    if label then
        c.label = FS(c, "GameFontHighlight", label)
        c.label:SetPoint("LEFT", c, "RIGHT", 2, 1)
        local w = c.label:GetStringWidth()
        c:SetHitRectInsets(0, -((w and w > 0 and w or 150) + 4), 0, 0)
    end
    c:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
    c.Refresh = function(self) self:SetChecked(get() and true or false) end
    if tip then AttachTooltip(c, label or "", tip) end
    return c
end

-- The classic slider: the bevelled bar and its knob
local function CreateSlider(parent, label, minV, maxV, step, fmt, get, set, width)
    local h = CreateFrame("Frame", nil, parent)
    h:SetSize(width or 240, 38)
    h.label = FS(h, "GameFontHighlightSmall", label)
    h.label:SetPoint("TOPLEFT")
    h.value = FS(h, "GameFontNormalSmall")
    h.value:SetPoint("TOPRIGHT")

    local s = CreateFrame("Slider", nil, h, "BackdropTemplate")
    s:SetOrientation("HORIZONTAL")
    s:SetHeight(17)
    s:SetPoint("TOPLEFT", 0, -15)
    s:SetPoint("TOPRIGHT", 0, -15)
    s:EnableMouse(true)
    s:SetBackdrop(ART.SLIDER)

    local thumb = s:CreateTexture(nil, "OVERLAY")
    thumb:SetTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    thumb:SetSize(32, 32)
    s:SetThumbTexture(thumb)

    s:SetMinMaxValues(minV, maxV)
    s:SetValueStep(step)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
    s:SetScript("OnValueChanged", function(self, v)
        v = math.floor(v / step + 0.5) * step
        h.value:SetText(fmt(v))
        if not h.updating then set(v) end
    end)
    h.Refresh = function(self)
        self.updating = true
        local v = get() or minV
        s:SetValue(v)
        self.value:SetText(fmt(v))
        self.updating = false
    end
    h.slider = s
    return h
end

local menuFrame, menuCatcher
local menuButtons = {}

local function CloseMenu()
    if menuFrame then
        menuFrame:Hide()
        menuCatcher:Hide()
    end
end

local function OpenMenu(owner, options, current, onPick)
    if not menuFrame then
        menuCatcher = CreateFrame("Button", nil, UIParent)
        menuCatcher:SetAllPoints(UIParent)
        menuCatcher:SetFrameStrata("FULLSCREEN")
        menuCatcher:RegisterForClicks("AnyUp")
        menuCatcher:SetScript("OnClick", CloseMenu)
        menuFrame = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
        menuFrame:SetFrameStrata("FULLSCREEN_DIALOG")
        menuFrame:SetClampedToScreen(true)
        menuFrame:EnableMouse(true)
        Skin(menuFrame, 0.03, 0.03, 0.03, 0.95)                -- like Blizzard's classic dropdown lists
    end
    for i, opt in ipairs(options) do
        local b = menuButtons[i]
        if not b then
            b = CreateFrame("Button", nil, menuFrame)
            b:SetHeight(20)
            b.text = FS(b, "GameFontHighlightSmall")
            b.text:SetPoint("LEFT", 22, 0)
            local hl = b:CreateTexture(nil, "HIGHLIGHT")
            hl:SetTexture(ART.ROW_HL)
            hl:SetBlendMode("ADD")
            hl:SetAllPoints()
            b.mark = b:CreateTexture(nil, "OVERLAY")
            b.mark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
            b.mark:SetSize(18, 18)
            b.mark:SetPoint("LEFT", 2, 0)
            menuButtons[i] = b
        end
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", menuFrame, "TOPLEFT", 5, -5 - (i - 1) * 20)
        b:SetPoint("RIGHT", menuFrame, "RIGHT", -5, 0)
        b.text:SetText(opt.label)
        b.mark:SetShown(opt.value == current)
        b:SetScript("OnClick", function()
            CloseMenu()
            onPick(opt.value)
        end)
        b:Show()
    end
    for i = #options + 1, #menuButtons do menuButtons[i]:Hide() end
    menuFrame:SetSize(math.max(owner:GetWidth(), 150), #options * 20 + 10)
    menuFrame:ClearAllPoints()
    menuFrame:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -2)
    menuCatcher:Show()
    menuFrame:Show()
end

-- A classic dropdown: a dark box with the choice in white and the gold-rimmed
-- arrow button on the right; the box edge turns gold on hover
local function CreateDropdown(parent, width, getOptions, get, set)
    local d = CreateFrame("Button", nil, parent, "BackdropTemplate")
    d:SetSize(width, 22)
    Skin(d, 0.03, 0.03, 0.03, 0.9)
    d.text = FS(d, "GameFontHighlightSmall", "")
    d.text:SetPoint("LEFT", 9, 0)
    d.text:SetPoint("RIGHT", -26, 0)
    d.text:SetJustifyH("LEFT")
    d.text:SetWordWrap(false)
    local arrow = d:CreateTexture(nil, "OVERLAY")
    arrow:SetTexture(ART.ARROW .. "Up")
    arrow:SetSize(24, 24)
    arrow:SetPoint("RIGHT", 0, 0)
    local glow = d:CreateTexture(nil, "HIGHLIGHT")
    glow:SetTexture(ART.ARROW .. "Highlight")
    glow:SetBlendMode("ADD")
    glow:SetAllPoints(arrow)
    d:SetScript("OnMouseDown", function() arrow:SetTexture(ART.ARROW .. "Down") end)
    d:SetScript("OnMouseUp", function() arrow:SetTexture(ART.ARROW .. "Up") end)
    d:SetScript("OnEnter", function(self) self:SetBackdropBorderColor(1, 0.82, 0, 1) end)
    d:SetScript("OnLeave", function(self) self:SetBackdropBorderColor(BORDER_R, BORDER_G, BORDER_B, 1) end)
    d:SetScript("OnClick", function(self)
        if menuFrame and menuFrame:IsShown() then CloseMenu() return end
        OpenMenu(self, getOptions(), get(), function(v)
            set(v)
            self:Refresh()
        end)
    end)
    d.Refresh = function(self)
        local cur = get()
        for _, o in ipairs(getOptions()) do
            if o.value == cur then
                self.text:SetText(o.label)
                return
            end
        end
        self.text:SetText(tostring(cur or ""))
    end
    return d
end

-- Fits a texture of native size w x h into a box, preserving aspect ratio
local function FitTexture(tex, w, h, box)
    w, h = w or 256, h or 128
    local f = math.min(box / w, box / h)
    tex:SetSize(w * f, h * f)
end

-- 13) Options UI
--     A narrow, tall panel docked to the left or right screen edge so the
--     alerts in the middle of the screen stay visible while editing.
--     Tabs: "Procs" (list -> per-proc page) and "Settings". Every page is a
--     single scrolling column. Changes apply live and pop a short preview.
local optionsFrame
local listPage, procPage, generalPage, imagePicker
local tabProcs, tabGeneral, unlockButton, dockButton
local listRows, listHeaders = {}, {}
local currentView = "LIST"      -- LIST | PROC | GENERAL
local pageProc
local generalWidgets, procWidgets = {}, {}
local SelectView                -- forward

local PANEL_W = 364
local INSET   = 12              -- inside the classic dialog border
local PAD     = 14
local CHILD_W = PANEL_W - 2 * INSET - 14    -- scroll child width (room for the scrollbar)
local COL     = CHILD_W - 2 * PAD

local function PreviewAfterChange(proc)
    if proc then
        local a = GetAlert(proc)
        if a.test or a.live or unlockMode then
            RefreshAlert(a)
        else
            TestProc(proc, nil, true)
        end
    else
        if AnyAlertShown() then RefreshAllAlerts() else TestAll(nil) end
    end
end

-- Turns a proc on or off. Spells listed from the Cooldown Manager start off,
-- so for them "on" is what gets saved; for everything else, "off" is.
-- Turning one on also gives it the next place at the top of the list
-- (`order`), under the procs ticked before it.
local function SetProcEnabled(proc, v)
    if v and not IsProcEnabled(proc) then
        local last = 0
        for _, p in ipairs(classProcs) do last = math.max(last, PS(p.key).order or 0) end
        PSW(proc.key).order = last + 1
        if listPage then listPage.resort = true end
    end
    if proc.defaultOff then
        if v then PSW(proc.key).enabled = true else PSW(proc.key).enabled = nil end
    else
        if v then PSW(proc.key).enabled = nil else PSW(proc.key).enabled = false end
    end
    if v then CDM.NoteTicked(proc) end                -- (mid-fight only after a /reload? then say so)
end

local function ProcKindText(proc)
    if Remind.Is(proc) then return "Reminder: shows when " .. proc.buffName .. " is missing" end
    local spell = proc.localName or proc.spellName
    local when = proc.isAction and (proc.cdOnly and ("while " .. tostring(spell) .. " is on cooldown, counting down until it's back")
        or ("while " .. tostring(spell) .. " is available (off cooldown and usable)"))
    if CDM.NeedsReload(proc) then
        return "|cffffd100Out of combat only until your next /reload|r (ProcDoc then adds it to the Cooldown Manager's Tracked Buffs)"
    end
    if proc.cdm then
        return "From Blizzard's Cooldown Manager: lights up " .. (when or ("while you have " .. proc.buffName))
    end
    if proc.auto then return "Detected from Blizzard's proc overlay" end
    if proc.isAction and proc.custom then return "Your own ability: lights up " .. when end
    if proc.custom then return "Your own buff proc" .. (proc.spellID and (" (spell " .. proc.spellID .. ")") or "") end
    if proc.isAction then
        return "Reaction ability: lights up when " .. (proc.localName or proc.spellName) .. " becomes usable"
    end
    local t = "Buff proc"
    if proc.minStacks then t = t .. " (at " .. proc.minStacks .. " stacks)" end
    return t
end

-- One line about what a proc's alert does, for its card in the list. It
-- reads the same wherever the proc comes from (built in, the Cooldown
-- Manager, the game's proc glow, added by you): the list is one list.
local function ShortKind(proc)
    if Remind.Is(proc) then return "Reminder when it's missing" end
    if proc.isAction then
        if proc.cdOnly then return "Counts down its cooldown" end
        if proc.custom or proc.cdm then return "Lights up when available" end
        return "Reaction ability"
    end
    if CDM.NeedsReload(proc) then return "|cffffd100/reload to see it mid-fight too|r" end
    if proc.minStacks then return "Lights up at " .. proc.minStacks .. " stacks" end
    return "Lights up while you have the buff"
end

local function SoundOptions(withDefault)
    local out = {}
    if withDefault then
        local def = SOUND_BY_KEY[G.defaultSound]
        out[1] = { value = "default", label = "Default (" .. (def and def.label or "?") .. ")" }
    end
    for _, s in ipairs(SOUNDS) do out[#out + 1] = { value = s.value, label = s.label } end
    return out
end

local TIMER_OPTIONS = {
    { value = "default", label = "Use global setting" },
    { value = "on",      label = "The number counting down" },
    { value = "fade",    label = "The alert fading with a sweeping line" },
    { value = "both",    label = "The number and the sweeping line" },
    { value = "off",     label = "Neither" },
}

local function UpdatePreviewBox()
    if not procPage or not pageProc then return end
    local img, w, h, isIcon = ResolveImage(pageProc)
    local s = PS(pageProc.key)
    local x, y, _, region = ProcPlacement(pageProc)
    if not w then
        if region == "TB" then w, h = 256, 128 else w, h = 128, 256 end
    end
    local rot, flip, dw, dh = PieceOrientation(region, x, y, w, h, s)
    procPage.previewTex:SetTexture(img)
    FitTexture(procPage.previewTex, dw, dh, procPage.previewSize or 84)
    ApplyTexCoord(procPage.previewTex, flip, isIcon, rot)
end

-- Layout helpers ---------------------------------------------------------
-- A page that scrolls vertically, with a thin draggable scrollbar
local function CreateScrollPage(parent)
    local page = CreateFrame("Frame", nil, parent)
    page:SetAllPoints()
    local scroll = CreateFrame("ScrollFrame", nil, page)
    scroll:SetPoint("TOPLEFT", 0, 0)
    scroll:SetPoint("BOTTOMRIGHT", -12, 0)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(CHILD_W, 10)
    scroll:SetScrollChild(child)

    local bar = CreateFrame("Slider", nil, page)
    bar:SetOrientation("VERTICAL")
    local function Step(delta)
        local _, maxScroll = bar:GetMinMaxValues()
        local v = (bar:GetValue() or 0) - delta * 40
        if v < 0 then v = 0 elseif v > (maxScroll or 0) then v = maxScroll or 0 end
        bar:SetValue(v)
    end
    local thumb = bar:CreateTexture(nil, "OVERLAY")
    local arrows = {}
    if HasAtlas("minimal-scrollbar-track-top") then
        -- the slim scrollbar from Forever's character select screen: a thin
        -- track, a rounded thumb that lights up under the mouse, and step arrows
        bar:SetWidth(8)
        bar:SetPoint("TOPRIGHT", -5, -17)
        bar:SetPoint("BOTTOMRIGHT", -5, 17)
        local tTop, tBot, tMid = bar:CreateTexture(nil, "ARTWORK"), bar:CreateTexture(nil, "ARTWORK"), bar:CreateTexture(nil, "ARTWORK")
        tTop:SetAtlas("minimal-scrollbar-track-top", true); tTop:SetPoint("TOPLEFT")
        tBot:SetAtlas("minimal-scrollbar-track-bottom", true); tBot:SetPoint("BOTTOMLEFT")
        tMid:SetAtlas("!minimal-scrollbar-track-middle", true)
        tMid:SetPoint("TOPLEFT", tTop, "BOTTOMLEFT"); tMid:SetPoint("BOTTOMRIGHT", tBot, "TOPRIGHT")
        thumb:SetColorTexture(0, 0, 0, 0)                   -- the slider moves this; the art rides on it
        thumb:SetSize(8, 40)
        local hTop, hBot, hMid = bar:CreateTexture(nil, "OVERLAY", nil, 1), bar:CreateTexture(nil, "OVERLAY", nil, 1), bar:CreateTexture(nil, "OVERLAY", nil, 1)
        hTop:SetPoint("TOPLEFT", thumb, "TOPLEFT"); hBot:SetPoint("BOTTOMLEFT", thumb, "BOTTOMLEFT")
        hMid:SetPoint("TOPLEFT", hTop, "BOTTOMLEFT"); hMid:SetPoint("BOTTOMRIGHT", hBot, "TOPRIGHT")
        local function ThumbArt(state)                      -- "", "-over" or "-down"
            hTop:SetAtlas("minimal-scrollbar-small-thumb-top" .. state, true)
            hBot:SetAtlas("minimal-scrollbar-small-thumb-bottom" .. state, true)
            hMid:SetAtlas("minimal-scrollbar-small-thumb-middle" .. state)
        end
        ThumbArt("")
        bar:SetScript("OnEnter", function() ThumbArt("-over") end)
        bar:SetScript("OnLeave", function() ThumbArt("") end)
        bar:SetScript("OnMouseDown", function() ThumbArt("-down") end)
        bar:SetScript("OnMouseUp", function(self) ThumbArt(self:IsMouseOver() and "-over" or "") end)
        for i, spec in ipairs({ { "top", "BOTTOM", "TOP", 4, 1 }, { "bottom", "TOP", "BOTTOM", -4, -1 } }) do
            local b = CreateFrame("Button", nil, page)
            b:SetSize(17, 11)
            b:SetPoint(spec[2], bar, spec[3], 0, spec[4])
            b:SetNormalAtlas("minimal-scrollbar-arrow-" .. spec[1])
            b:SetPushedAtlas("minimal-scrollbar-arrow-" .. spec[1] .. "-down")
            b:SetHighlightAtlas("minimal-scrollbar-arrow-" .. spec[1] .. "-over", "BLEND")
            b:SetScript("OnClick", function() Step(spec[5]) end)
            arrows[i] = b
        end
        page.thumb = thumb
    else
        bar:SetWidth(12)
        bar:SetPoint("TOPRIGHT", -1, -4)
        bar:SetPoint("BOTTOMRIGHT", -1, 4)
        local track = bar:CreateTexture(nil, "BACKGROUND")
        track:SetAllPoints()
        track:SetColorTexture(0, 0, 0, 0.3)
        thumb:SetTexture("Interface\\Buttons\\UI-ScrollBar-Knob")      -- the classic scrollbar knob
        thumb:SetTexCoord(0.2, 0.8, 0.125, 0.875)
        thumb:SetSize(14, 24)
    end
    bar:SetThumbTexture(thumb)
    bar:SetMinMaxValues(0, 0)
    bar:SetValueStep(1)
    bar:SetValue(0)
    bar:SetScript("OnValueChanged", function(self, v)
        CloseMenu()                          -- an open dropdown list would be left floating as its box scrolls away
        scroll:SetVerticalScroll(v)
    end)

    local function Update()
        local view, total = scroll:GetHeight() or 0, child:GetHeight() or 0
        local maxScroll = math.max(0, total - view)
        bar:SetMinMaxValues(0, maxScroll)
        bar:SetShown(maxScroll > 0)
        for _, b in ipairs(arrows) do b:SetShown(maxScroll > 0) end
        if page.thumb and total > 0 then                    -- the slim thumb's length shows how much is in view
            local track = bar:GetHeight() or 0
            page.thumb:SetHeight(math.max(23, math.min(track, track * view / total)))
        end
        if (bar:GetValue() or 0) > maxScroll then bar:SetValue(maxScroll) end
    end
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta) Step(delta) end)
    scroll:SetScript("OnSizeChanged", Update)

    page.child, page.scroll, page.bar = child, scroll, bar
    page.SetContentHeight = function(self, h)
        child:SetHeight(h)
        Update()
    end
    page.ScrollToTop = function(self)
        bar:SetValue(0)
        scroll:SetVerticalScroll(0)
    end
    return page
end

-- Stacks widgets top-to-bottom in a scroll page's child
local function Stack(page, widgetList)
    local st = { y = -10 }
    function st:Add(widget, height, x, gap)
        widget:SetPoint("TOPLEFT", page.child, "TOPLEFT", x or PAD, self.y)
        if widgetList and widget.Refresh then widgetList[#widgetList + 1] = widget end
        self.y = self.y - height - (gap or 6)
        return widget
    end
    function st:Space(h) self.y = self.y - h end
    function st:Finish() page:SetContentHeight(-self.y + 12) end
    return st
end

local function Label(parent, text)
    return FS(parent, "GameFontHighlightSmall", text)
end

-- Procs tab: list -------------------------------------------------------
-- A row is a character card from Forever's character select screen (name in
-- gold, a line about what it does, its icon on the right like the faction
-- crest) where the client has that art; otherwise a plain row with a tag.
local CARD = "glues-characterselect-card-singles"
local function CreateListRow(parent)
    local row = CreateFrame("Button", nil, parent)
    local card = HasAtlas(CARD) and HasAtlas(CARD .. "-hover")
    row:SetSize(CHILD_W - 12, card and 54 or 28)
    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    row.bg = bg
    if card then
        SliceAtlas(bg, CARD, 20)
        -- the glowing card while the mouse is on it: drawn under the name and
        -- icon (the highlight layer sits on top of everything and hid them)
        row.hover = row:CreateTexture(nil, "BORDER")
        row.hover:SetAllPoints()
        SliceAtlas(row.hover, CARD .. "-hover", 20)
        row.hover:Hide()
        row.flash = row:CreateTexture(nil, "BORDER", nil, 1)    -- the same glow, on a card that just moved
        row.flash:SetAllPoints()
        SliceAtlas(row.flash, CARD .. "-hover", 20)
        row.flash:Hide()
    else
        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetTexture(ART.ROW_HL)                               -- the classic quest log highlight
        hl:SetBlendMode("ADD")
        bg:SetColorTexture(0, 0, 0, 0.25)
        row.flash = row:CreateTexture(nil, "BORDER")
        row.flash:SetAllPoints()
        row.flash:SetTexture(ART.ROW_HL)
        row.flash:SetBlendMode("ADD")
        row.flash:Hide()
    end

    row.check = CreateCheck(row, nil,
        function() return row.proc and IsProcEnabled(row.proc) end,
        function(v)
            if not row.proc then return end
            SetProcEnabled(row.proc, v)
            if not v then
                local a = alerts[row.proc.key]
                if a then a.test = false end
            end
            ReevaluateAll()
            row:Dim(v)
            -- a ticked proc slides up under the others; an unticked one
            -- stays put until the next tick
            if v and listPage and RefreshOptions then
                listPage.slide = row.proc
                RefreshOptions()
            end
        end)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.chevron = FS(row, "GameFontDisable", ">")
    row.tag = FS(row, "GameFontDisableSmall")
    row.name = FS(row, card and "GameFontNormalLarge" or "GameFontHighlight")
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)
    if card then
        row.check:SetPoint("LEFT", 12, 0)
        row.icon:SetSize(34, 34)
        row.icon:SetPoint("RIGHT", -32, 0)
        -- an arrow at the end of the card: click it to open its settings
        row.arrow = row:CreateTexture(nil, "ARTWORK")
        row.arrow:SetTexture("Interface\\ChatFrame\\ChatFrameExpandArrow")
        row.arrow:SetSize(14, 14)
        row.arrow:SetPoint("RIGHT", -12, 0)
        row.arrow:SetAlpha(0.6)
        row.name:SetPoint("TOPLEFT", 42, -10)
        row.name:SetPoint("RIGHT", row.icon, "LEFT", -10, 0)
        row.sub = FS(row, "GameFontHighlightSmall")
        row.sub:SetPoint("TOPLEFT", row.name, "BOTTOMLEFT", 0, -4)
        row.sub:SetPoint("RIGHT", row.icon, "LEFT", -10, 0)
        row.sub:SetJustifyH("LEFT")
        row.sub:SetWordWrap(false)
        row.chevron:Hide()
        row.tag:Hide()                                          -- (the line under the name says it)
        -- glows while the mouse is anywhere on the card, its checkbox too
        local function Hover()
            local on = row:IsMouseOver() and true or false
            row.hover:SetShown(on)
            row.arrow:SetAlpha(on and 1 or 0.6)
        end
        row:SetScript("OnEnter", Hover)
        row:SetScript("OnLeave", Hover)
        row.check:HookScript("OnEnter", Hover)
        row.check:HookScript("OnLeave", Hover)
    else
        row.check:SetPoint("LEFT", 8, 0)
        row.icon:SetSize(20, 20)
        row.icon:SetPoint("LEFT", row.check, "RIGHT", 8, 0)
        row.chevron:SetPoint("RIGHT", -10, 0)
        row.tag:SetPoint("RIGHT", row.chevron, "LEFT", -8, 0)
        row.name:SetPoint("LEFT", row.icon, "RIGHT", 8, 0)
        row.name:SetPoint("RIGHT", row.tag, "LEFT", -6, 0)
    end
    -- switched-off procs fade back
    row.Dim = function(self, enabled)
        self.name:SetAlpha(enabled and 1 or 0.45)
        if self.sub then self.sub:SetAlpha(enabled and 1 or 0.45) end
        self.icon:SetDesaturated(not enabled)
        if card then
            local v = enabled and 1 or 0.6
            self.bg:SetVertexColor(v, v, v)
        end
    end

    row:SetScript("OnClick", function(self) if self.proc then SelectView("PROC", self.proc.key) end end)
    row:HookScript("OnEnter", function(self)
        if not self.proc then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(self.proc.buffName, 1, 0.82, 0)
        GameTooltip:AddLine("Click to edit it: when it alerts, its look, where it shows, its timer and sound.", 0.9, 0.9, 0.9, true)
        GameTooltip:AddLine("Tick the box to turn it on or off.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    row:HookScript("OnLeave", function() GameTooltip:Hide() end)
    return row
end

local function BindListRow(row, proc)
    row.proc = proc
    row.name:SetText(proc.buffName)
    if row.sub then row.sub:SetText(ShortKind(proc)) end
    local icon = ProcIcon(proc)
    if icon then
        row.icon:SetTexture(icon)
        row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    else
        row.icon:SetTexture((ResolveImage(proc)))
        row.icon:SetTexCoord(0.2, 0.8, 0.2, 0.8)
    end
    row:Dim(IsProcEnabled(proc))
    local tag = "buff"
    if Remind.Is(proc) then
        tag = "missing"
    elseif proc.isAction then
        tag = proc.cdOnly and "cooldown" or ((proc.custom or proc.cdm) and "ready" or "react")
    end
    row.tag:SetText(tag)
    row.check:Refresh()
    row:Show()
end

-- A ticked proc slides from where it was up to its new place (the rows it
-- passes slide down to make room), glowing, and the list scrolls along when
-- that place is out of view: you see where it went. `before` holds where each
-- proc's row was.
local SLIDE_TIME, GLOW_TIME = 0.4, 1.4
local function SlideListRows(before, ticked)
    local page, start = listPage, GetTime()
    local moving, glow = {}, nil
    for _, row in ipairs(listRows) do
        local from = row:IsShown() and row.proc and before[row.proc]
        if from and math.abs(from - row.y) > 0.5 then
            row.fromY = from
            moving[#moving + 1] = row
        end
        if row:IsShown() and row.proc == ticked then glow = row end
    end
    if glow then
        glow.flash:SetAlpha(1)
        glow.flash:Show()
        glow:SetFrameLevel(glow.baseLevel + 5)                 -- over the rows it passes
    end
    -- keep its new place in view
    local fromScroll, toScroll = page.bar:GetValue() or 0, nil
    if glow then
        local view = page.scroll:GetHeight() or 0
        local _, maxScroll = page.bar:GetMinMaxValues()
        local top, bottom = -glow.y, -glow.y + (glow:GetHeight() or 0)
        if top < fromScroll then
            toScroll = top - 8
        elseif bottom > fromScroll + view then
            toScroll = bottom - view + 8
        end
        if toScroll then toScroll = math.max(0, math.min(maxScroll or 0, toScroll)) end
    end
    local function Step()
        local t = math.min(1, (GetTime() - start) / SLIDE_TIME)
        local e = 1 - (1 - t) ^ 3                              -- quick, then settling in
        for _, row in ipairs(moving) do
            row.curY = row.fromY + (row.y - row.fromY) * e
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 6, row.curY)
        end
        if toScroll then page.bar:SetValue(fromScroll + (toScroll - fromScroll) * e) end
        local g = GetTime() - start
        if glow then glow.flash:SetAlpha(math.max(0, math.min(1, (GLOW_TIME - g) / (GLOW_TIME - SLIDE_TIME)))) end
        if t >= 1 then
            for _, row in ipairs(moving) do row.curY = nil end
            moving = {}
        end
        if g >= GLOW_TIME then
            if glow then
                glow.flash:Hide()
                glow:SetFrameLevel(glow.baseLevel)
            end
            page.anim:SetScript("OnUpdate", nil)
        end
    end
    page.anim = page.anim or CreateFrame("Frame", nil, page)
    page.anim:SetScript("OnUpdate", Step)
    Step()                                                     -- (start from where they were)
end

local function RebuildProcList()
    if not listPage then return end
    local child = listPage.child
    -- where each proc's row is now (mid-slide included), then stop any slide
    local before, ticked = {}, listPage.slide
    listPage.slide = nil
    for _, row in ipairs(listRows) do
        if row:IsShown() and row.proc then before[row.proc] = row.curY or row.y end
        row.curY = nil
        if row.flash then row.flash:Hide() end
        if row.baseLevel then row:SetFrameLevel(row.baseLevel) end
    end
    if listPage.anim then listPage.anim:SetScript("OnUpdate", nil) end
    for _, row in ipairs(listRows) do row:Hide() end
    for _, h in ipairs(listHeaders) do h:Hide() end
    local y, rowIndex, headerIndex = -8, 0, 0

    local function Header(text)
        headerIndex = headerIndex + 1
        local h = listHeaders[headerIndex]
        if not h then
            h = FS(child, "GameFontNormalSmall")
            h:SetJustifyH("LEFT")
            h:SetWidth(COL)
            listHeaders[headerIndex] = h
        end
        h:ClearAllPoints()
        h:SetPoint("TOPLEFT", PAD, y - 6)
        h:SetText(text)
        h:Show()
        y = y - 24
    end
    local function Row(proc)
        rowIndex = rowIndex + 1
        local row = listRows[rowIndex]
        if not row then
            row = CreateListRow(child)
            row.baseLevel = row:GetFrameLevel()
            listRows[rowIndex] = row
        end
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 6, y)
        row.y = y
        BindListRow(row, proc)
        y = y - (row:GetHeight() or 28) - 3
    end

    local className = UnitClass("player") or playerClass or ""
    Header(string.upper(className) .. " PROCS")
    local hint = listPage.hint
    if not hint then
        hint = Label(child, "Tick a proc to turn it on. Click it to change how it\nalerts: its look, where it shows, its timer and sound.")
        hint:SetJustifyH("LEFT")
        listPage.hint = hint
    end
    hint:ClearAllPoints()
    hint:SetPoint("TOPLEFT", PAD, y + 2)
    y = y - 30
    -- One list: built in, from the Cooldown Manager, auto-detected and your
    -- own alike. Ticked procs on top in the order they were ticked, then the
    -- rest by name. The order holds while you work: unticking leaves a proc
    -- where it is until something else is ticked (or the next /reload).
    local order = listPage.order
    local resort = not order or listPage.resort
    if not resort then                                     -- a proc added or removed since?
        local present, n = {}, 0
        for _, proc in ipairs(classProcs) do present[proc] = true end
        for _, proc in ipairs(order) do
            if not present[proc] then resort = true break end
            n = n + 1
        end
        resort = resort or n ~= #classProcs
    end
    if resort then
        local index = {}
        order = {}
        for i, proc in ipairs(classProcs) do index[proc], order[i] = i, proc end
        table.sort(order, function(a, b)
            local onA, onB = IsProcEnabled(a), IsProcEnabled(b)
            if onA ~= onB then return onA end
            if onA then
                local oa, ob = PS(a.key).order or 0, PS(b.key).order or 0
                if oa ~= ob then return oa < ob end
            else
                local na, nb = a.buffName:lower(), b.buffName:lower()
                if na ~= nb then return na < nb end
            end
            return index[a] < index[b]
        end)
        listPage.order, listPage.resort = order, nil
    end
    for _, proc in ipairs(order) do Row(proc) end
    if ticked then SlideListRows(before, ticked) end
    if #order == 0 then Header("None yet. Auto-detect will add them.") end

    -- Add your own proc
    local add = listPage.addBox
    if not add then
        add = CreateFrame("Frame", nil, child)
        add:SetSize(COL, 112)
        CreateHeader(add, "Add a proc", COL):SetPoint("TOPLEFT")
        local tip = Label(add, "Track any buff or ability: type its exact name or\nspell ID, or pick a buff you have. On its page, pick\nwhen it alerts: shows up, goes missing, or ready to use.")
        tip:SetPoint("TOPLEFT", 0, -22)
        tip:SetJustifyH("LEFT")
        local function Added(proc, err, have)
            if not proc then
                -- in the list already (a buff the Cooldown Manager lists, say): switched on and
                -- opened, instead of a dead end
                if have and procByKey[have.key] == have then
                    local was = IsProcEnabled(have)
                    SetProcEnabled(have, true)
                    local ability = have.isAction and (have.custom or have.cdm)
                    Print(err .. ((not was and IsProcEnabled(have)) and " Switched it on." or "") .. (ability and (" It follows the spell itself: to follow "
                        .. "its buff instead, pick \"It shows up\" under Alert me when.") or ""))
                    ReevaluateAll()
                    SelectView("PROC", have.key)
                    PreviewAfterChange(have)
                else
                    Print(err)
                end
                return
            end
            Print("added |cffffd100" .. proc.buffName .. "|r. Drag it on screen to place it.")
            CDM.NoteTicked(proc)
            SelectView("PROC", proc.key)
            PreviewAfterChange(proc)
        end
        local edit = CreateFrame("EditBox", nil, add, "InputBoxTemplate")
        edit:SetSize(COL - 72, 22)
        edit:SetPoint("TOPLEFT", 6, -62)
        edit:SetAutoFocus(false)
        local function Submit()
            edit:ClearFocus()
            local proc, err, have = AddCustomProc(edit:GetText())
            if proc or have then edit:SetText("") end
            Added(proc, err, have)
        end
        edit:SetScript("OnEnterPressed", Submit)
        edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
        local addBtn = CreateFlatButton(add, "Add", 60, 22, Submit)
        addBtn:SetPoint("LEFT", edit, "RIGHT", 8, 0)
        local pick = CreateDropdown(add, COL, CurrentBuffOptions,
            function() return nil end,
            function(v)
                if v == nil or v == "none" then return end
                Added(AddCustomProc(v))
            end)
        pick:SetPoint("TOPLEFT", 0, -90)
        pick.Refresh = function(self) self.text:SetText("Pick from my current buffs...") end
        pick:Refresh()
        listPage.addBox = add
    end
    add:ClearAllPoints()
    add:SetPoint("TOPLEFT", child, "TOPLEFT", PAD, y - 8)
    y = y - 8 - add:GetHeight() - 12
    listPage:SetContentHeight(-y + 8)
end

-- Procs tab: detail page -------------------------------------------------
-- Previous / next go through the procs in the order the list shows them
local function StepProc(dir)
    local list = (listPage and listPage.order) or classProcs
    if #list == 0 then return end
    local idx = 1
    for i, p in ipairs(list) do
        if p == pageProc then idx = i break end
    end
    idx = ((idx - 1 + dir) % #list) + 1
    SelectView("PROC", list[idx].key)
end

local function CreateTab(parent, text, onClick)
    local b = CreateFlatButton(parent, text, 120, 24, onClick)
    b.SetActive = function(self, on)
        local v = on and 1 or 0.5
        for _, t in ipairs(self.art) do t:SetVertexColor(v, v, v) end
        self.text:SetFontObject(on and "GameFontNormal" or "GameFontDisable")
    end
    return b
end

-- A row of tabs over a set of scroll pages, one page shown at a time (a
-- proc's page and Settings both use it). `top` is how far down the parent
-- the tabs sit. Hidden tabs leave no gap: the rest share the row.
local function CreateSubPages(parent, names, top)
    local book = { pages = {}, tabs = {}, names = names }
    local bar = CreateFrame("Frame", nil, parent)
    bar:SetPoint("TOPLEFT", 4, -top)
    bar:SetPoint("TOPRIGHT", -4, -top)
    bar:SetHeight(24)
    local area = CreateFrame("Frame", nil, parent)
    area:SetPoint("TOPLEFT", 0, -(top + 30))
    area:SetPoint("BOTTOMRIGHT")
    for _, name in ipairs(names) do
        book.tabs[name] = CreateTab(bar, name, function() book:Show(name) end)
        local sub = CreateScrollPage(area)
        sub:Hide()
        book.pages[name] = sub
    end
    function book:Layout()
        local shown = {}
        for _, n in ipairs(self.names) do
            if self.tabs[n]:IsShown() then shown[#shown + 1] = n end
        end
        local gap = 4
        local w = ((PANEL_W - 2 * INSET - 8) - gap * (#shown - 1)) / #shown
        for i, n in ipairs(shown) do
            local t = self.tabs[n]
            t:SetSize(w, 24)
            t:ClearAllPoints()
            t:SetPoint("TOPLEFT", (i - 1) * (w + gap), 0)
        end
    end
    function book:Show(name)
        CloseMenu()
        self.current = name
        for _, n in ipairs(self.names) do
            self.pages[n]:SetShown(n == name)
            self.tabs[n]:SetActive(n == name)
        end
    end
    book:Layout()
    return book
end

-- A proc's page: a header that stays put while you scroll (back to the list,
-- previous / next, its image, name and what it does, on / off and Preview)
-- over five tabs:
--   Alert  - when it shows, how long, its sound; reset or remove it
--   Look   - its image, size, opacity, mirror and rotation
--   Place  - where on screen: drag, snap, both sides
--   Timer  - its countdown
--   Stacks - stack dots (buffs only)
-- The builders live in ProcUI to keep BuildProcPage under Lua 5.1's limits.
local PROC_PAGES = { "Alert", "Look", "Place", "Timer", "Stacks" }
local ProcUI = {}

function ProcUI.Changed()
    UpdatePreviewBox()
    PreviewAfterChange(pageProc)
end

function ProcUI.Refresh()
    for _, w in ipairs(procWidgets) do w:Refresh() end
end

function ProcUI.Slider(st, child, label, key, default, minV, maxV, step, fmt)
    return st:Add(CreateSlider(child, label, minV, maxV, step, fmt,
        function() return pageProc and PS(pageProc.key)[key] or default end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key)[key] = (v ~= default) and v or nil
            ProcUI.Changed()
        end, COL), 38)
end

function ProcUI.Header(page)
    local back = CreateFlatButton(page, "< All procs", 96, 22, function() SelectView("LIST") end)
    back:SetPoint("TOPLEFT", 4, -4)
    local nextB = CreateFlatButton(page, ">", 26, 22, function() StepProc(1) end)
    nextB:SetPoint("TOPRIGHT", -4, -4)
    AttachTooltip(nextB, "Next proc")
    local prevB = CreateFlatButton(page, "<", 26, 22, function() StepProc(-1) end)
    prevB:SetPoint("RIGHT", nextB, "LEFT", -4, 0)
    AttachTooltip(prevB, "Previous proc")

    local box = CreateFrame("Button", nil, page, "BackdropTemplate")
    box:SetSize(70, 70)
    box:SetPoint("TOPLEFT", 6, -34)
    Skin(box, 0.03, 0.03, 0.04, 1)
    page.previewTex = box:CreateTexture(nil, "ARTWORK")
    page.previewTex:SetPoint("CENTER")
    page.previewSize = 62
    box:SetScript("OnClick", function() imagePicker:Open() end)
    box:SetScript("OnEnter", function(self) self:SetBackdropBorderColor(accentR, accentG, accentB, 1) end)
    box:SetScript("OnLeave", function(self) self:SetBackdropBorderColor(BORDER_R, BORDER_G, BORDER_B, 1) end)
    AttachTooltip(box, "Change image", "Click to pick another image for this alert.")

    page.name = FS(page, "GameFontNormalLarge")
    page.name:SetPoint("TOPLEFT", box, "TOPRIGHT", 10, -1)
    page.name:SetPoint("RIGHT", page, "RIGHT", -6, 0)
    page.name:SetJustifyH("LEFT")
    page.name:SetWordWrap(false)
    page.kind = FS(page, "GameFontHighlightSmall")
    page.kind:SetPoint("TOPLEFT", page.name, "BOTTOMLEFT", 0, -3)
    page.kind:SetPoint("RIGHT", page, "RIGHT", -6, 0)
    page.kind:SetJustifyH("LEFT")
    if page.kind.SetMaxLines then page.kind:SetMaxLines(2) end
    local enable = CreateCheck(page, "Enabled",
        function() return pageProc and IsProcEnabled(pageProc) end,
        function(v)
            if not pageProc then return end
            SetProcEnabled(pageProc, v)
            ReevaluateAll()
        end)
    enable:SetPoint("BOTTOMLEFT", box, "BOTTOMRIGHT", 8, -2)
    procWidgets[#procWidgets + 1] = enable
    local preview = CreateFlatButton(page, "Preview", 80, 22, function()
        if pageProc then TestProc(pageProc, 8) end
    end)
    preview:SetPoint("BOTTOMRIGHT", page, "TOPRIGHT", -6, -104)     -- level with Enabled
    AttachTooltip(preview, "Preview", "Shows this alert on screen for 8 seconds.")
end

-- Alert: what it follows (the buff showing up, the buff missing, or, for
-- spells the player casts (their own procs and the Cooldown Manager's), the
-- ability being ready to use or on cooldown; built-in reaction abilities
-- have the one choice), how long an ability's alert stays up, and its sound
function ProcUI.Alert(page, st, child)
    local function Castable(p)
        if not (p.custom or p.cdm) then return false end
        local id = p.spellID or (p.spellIDs and p.spellIDs[1])
        return not (id and Clean(SafeCall(C_Spell and C_Spell.IsSpellPassive, id)) == true)
    end
    local function AlertOn(p)
        if p.isAction then return p.cdOnly and "cooldown" or "ready" end
        return PS(p.key).remind or "up"
    end
    st:Add(CreateHeader(child, "Alert me when", COL), 18)
    st:Add(CreateDropdown(child, COL, function()
            if pageProc and pageProc.isAction and not Castable(pageProc) then
                return { { value = "ready", label = "It's ready to use (a reaction ability)" } }
            end
            local out = { { value = "up", label = "It shows up (you have the buff)" },
                          { value = "missing", label = "It's missing (a reminder to put it back)" } }
            if pageProc and Castable(pageProc) then
                out[#out + 1] = { value = "ready", label = "It's available (ready to use)" }
                out[#out + 1] = { value = "cooldown", label = "It's on cooldown (counts down until it's back)" }
            end
            return out
        end,
        function() return pageProc and AlertOn(pageProc) or "up" end,
        function(v)
            if not pageProc or (pageProc.isAction and not Castable(pageProc)) then return end
            local key = pageProc.key
            if v == "missing" then PSW(key).remind = "missing" else PSW(key).remind = nil end
            local want = (v == "ready" or v == "cooldown") and v or "buff"
            local have = pageProc.isAction and AlertOn(pageProc) or "buff"
            if want ~= have then
                SetKind(key, want)                     -- rebuilt as a new proc
                SelectView("PROC", key)
                return
            end
            procPage.kind:SetText(ProcKindText(pageProc))
            ReevaluateAll()
        end), 22, nil, 10)

    -- how long it stays up (abilities), or a word on cooldown alerts; the
    -- rest of the page moves up when neither applies (BindProcPage)
    page.slotY = st.y
    page.durationSlider = st:Add(CreateSlider(child, "Show for (seconds; 0 = until you use it)", 0, 20, 0.5,
        function(v) return v < 0.25 and "until used" or string.format("%.1fs", v) end,
        function() return pageProc and GetActionProcDuration(pageProc) or 0 end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).duration = (v < 0.25) and 0 or v
        end, COL), 38)
    st.y = page.slotY
    page.cooldownNote = st:Add(Label(child,
        "A cooldown alert stays up as long as the cooldown,\ncounting down until it's back."), 26, nil, 8)
    page.cooldownNote:SetJustifyH("LEFT")

    local rest = CreateFrame("Frame", nil, child)
    rest:SetSize(CHILD_W, 10)
    local rs = Stack({ child = rest, SetContentHeight = function() end }, procWidgets)
    rs.y = -4
    rs:Add(CreateCheck(rest, "Only in combat",
        function() return pageProc and PS(pageProc.key).combatOnly end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).combatOnly = v or nil
            if v then PSW(pageProc.key).oocOnly = nil end            -- (one or the other)
            ReevaluateAll()
            ProcUI.Refresh()
        end, "Shows this alert only while you're in combat. Handy for a reminder you can't act on out of combat, like a missing Battle Shout. Turns off Only out of combat."), 16, nil, 10)
    rs:Add(CreateCheck(rest, "Only out of combat",
        function() return pageProc and PS(pageProc.key).oocOnly end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).oocOnly = v or nil
            if v then PSW(pageProc.key).combatOnly = nil end         -- (one or the other)
            ReevaluateAll()
            ProcUI.Refresh()
        end, "Shows this alert only while you're out of combat, and hides it the moment a fight starts. Handy for something you only want to see between fights, like a food buff. Turns off Only in combat."), 16, nil, 10)
    -- (Overpower) also in the other stances, on your target's dodge; BindProcPage
    -- shows it only where it applies and moves the rest up otherwise
    page.stanceY = rs.y
    page.stanceCheck = rs:Add(CreateCheck(rest, "Also in other stances",
        function() return pageProc and PS(pageProc.key).anyStance end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).anyStance = v or nil
            ReevaluateAll()
        end, "Also lights up in your other stances when your target dodges or Bloodthrill readies it, so you can switch to Battle Stance and use it. The game doesn't say whose attack was dodged, so in a group a dodge can also light it up for someone else's."), 16, nil, 10)

    -- the rest of the page sits under whichever switches are shown
    local tail = CreateFrame("Frame", nil, rest)
    tail:SetSize(CHILD_W, 10)
    rs = Stack({ child = tail, SetContentHeight = function() end }, procWidgets)
    rs.y = -4
    page.rest = rest
    rest = tail                                -- (what follows is built into the tail)
    rs:Add(CreateHeader(rest, "Sound", COL), 18)
    local soundDD = rs:Add(CreateDropdown(rest, COL - 30, function() return SoundOptions(true) end,
        function() return pageProc and PS(pageProc.key).sound or "default" end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).sound = (v ~= "default") and v or nil
            PlaySoundKey(v == "default" and G.defaultSound or v)
        end), 22, nil, 14)
    local play = CreateFlatButton(rest, ">", 24, 22, function()
        if pageProc then PlaySoundKey(PS(pageProc.key).sound or G.defaultSound) end
    end)
    play:SetPoint("LEFT", soundDD, "RIGHT", 6, 0)
    AttachTooltip(play, "Play sound")

    rs:Add(CreateHeader(rest, "This proc", COL), 18)
    local half = math.floor((COL - 6) / 2)
    local resetProc = rs:Add(CreateFlatButton(rest, "Reset to default", half, 24, function()
        if not pageProc then return end
        ClassSettings()[pageProc.key] = nil
        ReevaluateAll()
        ProcUI.Refresh()
        ProcUI.Changed()
    end), 24, nil, 10)
    AttachTooltip(resetProc, "Reset this proc", "Puts every setting for this proc back to ProcDoc's default.")
    page.removeButton = CreateFlatButton(rest, "Remove from list", half, 24, function()
        if not pageProc or not (pageProc.custom or pageProc.auto) then return end
        local name = pageProc.buffName
        RemoveListedProc(pageProc)
        pageProc = nil
        Print("removed " .. name .. " from your procs.")
        SelectView("LIST")
    end)
    page.removeButton:SetPoint("LEFT", resetProc, "RIGHT", 6, 0)
    AttachTooltip(page.removeButton, "Remove from list", "For procs you added or that were auto-detected.")
    page.tail, page.tailHeight = tail, -rs.y
end

-- Look: image, size, opacity, mirror and rotation
function ProcUI.Look(page, st, child)
    st:Add(CreateHeader(child, "Image", COL), 18)
    st:Add(CreateFlatButton(child, "Change image...", 130, 24, function() imagePicker:Open() end), 24, nil, 6)
    local tip = st:Add(Label(child, "Or click the picture at the top. Hover one in the\npicker to try it on the alert."), 26, nil, 10)
    tip:SetJustifyH("LEFT")
    st:Add(CreateHeader(child, "Size and opacity", COL), 18)
    ProcUI.Slider(st, child, "Size: 1.00x = real image size (or Shift + wheel)", "scale", LAYOUT.scale, 0.25, 4, 0.05,
        function(v) return string.format("%.2fx", v) end)
    ProcUI.Slider(st, child, "Opacity", "alpha", 1, 0.1, 1, 0.05,
        function(v) return string.format("%d%%", math.floor(v * 100 + 0.5)) end)
    st:Space(8)
    st:Add(CreateHeader(child, "Turn and flip", COL), 18)
    st:Add(CreateCheck(child, "Mirror image",
        function() return pageProc and PS(pageProc.key).flip end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).flip = v or nil
            ProcUI.Changed()
        end), 16, nil, 10)
    st:Add(Label(child, "Rotation"), 12, nil, 4)
    st:Add(CreateDropdown(child, COL, function() return ROTATION_OPTIONS end,
        function() return pageProc and PS(pageProc.key).rotation or "auto" end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).rotation = (v ~= "auto") and v or nil
            ProcUI.Changed()
        end), 22, nil, 14)
    st:Finish()
end

-- Place: where it shows on screen
function ProcUI.Place(page, st, child)
    st:Add(CreateHeader(child, "On screen", COL), 18)
    local how = st:Add(Label(child,
        "Drag the alert on screen to move it.\nShift + mouse wheel over it to resize.\nRight-click any alert to open its settings."), 38, nil, 10)
    how:SetJustifyH("LEFT")

    -- Snap buttons: jump to a standard spot (then drag to fine-tune).
    -- The spot also decides which way Auto rotation turns the art.
    local function Snap(where)
        if not pageProc then return end
        local ps = PSW(pageProc.key)
        local spot = StyleAnchors(where)[1]                     -- the same spots new alerts start at
        ps.px, ps.py, ps.both = spot.x, spot.y, where == "SIDES"
        ps.region = (where == "TOP" or where == "BOTTOM") and "TB" or "SIDE"
        ProcUI.Refresh()
        ProcUI.Changed()
    end
    st:Add(Label(child, "Snap to"), 12, nil, 4)
    local snapW = math.floor((COL - 16) / 5)
    local prevSnap
    for _, spec in ipairs({ { "TOP", "Top", "Above your character" }, { "BOTTOM", "Bottom", "Below your character" },
                            { "LEFT", "Left", "Left side" }, { "RIGHT", "Right", "Right side (mirrored to face outward)" },
                            { "SIDES", "Sides", "Both sides: a mirrored left + right pair" } }) do
        local b = CreateFlatButton(child, spec[2], snapW, 22, function() Snap(spec[1]) end)
        AttachTooltip(b, "Snap: " .. spec[2], spec[3])
        if prevSnap then b:SetPoint("LEFT", prevSnap, "RIGHT", 4, 0) else st:Add(b, 22, nil, 10) end
        prevSnap = b
    end
    st:Add(CreateCheck(child, "Both sides (mirrored left + right)",
        function() return pageProc and select(3, ProcPlacement(pageProc)) end,
        function(v)
            if not pageProc then return end
            local defaultBoth = #StyleAnchors(pageProc.alertStyle or "SIDES") == 2
            -- (not "cond and v or nil": that stores nil when v is false)
            if v == defaultBoth then PSW(pageProc.key).both = nil else PSW(pageProc.key).both = v end
            ProcUI.Changed()
        end, "Shows the alert as a mirrored pair, one on each side of the screen. Dragging either one moves both."), 16, nil, 14)
    local half = math.floor((COL - 6) / 2)
    page.arrangeButton = st:Add(CreateFlatButton(child, "Show all to arrange", half, 24, function()
        SetUnlocked(not unlockMode)
    end), 24, nil, 10)
    AttachTooltip(page.arrangeButton, "Show all alerts",
        "Shows every enabled alert (with a centre guide) so you can drag them into place together.")
    local resetPos = CreateFlatButton(child, "Reset position", half, 24, function()
        if not pageProc then return end
        local s = PSW(pageProc.key)
        s.px, s.py, s.both, s.region, s.capX, s.capY = nil, nil, nil, nil, nil, nil
        ProcUI.Refresh()
        ProcUI.Changed()
    end)
    resetPos:SetPoint("LEFT", page.arrangeButton, "RIGHT", 6, 0)
    st:Finish()
end

-- Timer: its countdown
function ProcUI.Timer(page, st, child)
    st:Add(CreateHeader(child, "Time left", COL), 18)
    local thow = st:Add(Label(child,
        "Drag the number on screen to move it.\nShift + mouse wheel over it to resize it."), 26, nil, 8)
    thow:SetJustifyH("LEFT")
    st:Add(Label(child, "Show time left as"), 12, nil, 4)
    st:Add(CreateDropdown(child, COL, function() return TIMER_OPTIONS end,
        function() return pageProc and PS(pageProc.key).timer or "default" end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).timer = (v ~= "default") and v or nil
            ProcUI.Changed()
        end), 22, nil, 10)
    st:Add(CreateSlider(child, "Text size", 6, 80, 1,
        function(v) return string.format("%d", math.floor(v + 0.5)) end,
        function()
            if not pageProc then return 26 end
            local _, size = TimerFont(pageProc, (PS(pageProc.key).scale or LAYOUT.scale) * (G.masterScale or 1))
            return size
        end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).timerSize = math.floor(v + 0.5)
            ProcUI.Changed()
        end, COL), 38)
    st:Add(Label(child, "Color"), 12, nil, 4)
    st:Add(CreateDropdown(child, COL, function()
            local def = COLOR_BY_KEY[G.timerColor] or COLOR_BY_KEY.gold
            local out = { { value = "default", label = "Default (" .. def.label .. ")" } }
            for _, c in ipairs(COLOR_CHOICES) do out[#out + 1] = { value = c.value, label = c.label } end
            return out
        end,
        function() return pageProc and PS(pageProc.key).timerColor or "default" end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).timerColor = (v ~= "default") and v or nil
            ProcUI.Changed()
        end), 22, nil, 10)
    st:Add(CreateCheck(child, "On one side only (for pairs)",
        function() return pageProc and PS(pageProc.key).timerOneSide end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).timerOneSide = v or nil
            ProcUI.Changed()
        end), 16, nil, 14)
    st:Add(CreateFlatButton(child, "Reset countdown", 130, 24, function()
        if not pageProc then return end
        local s = PSW(pageProc.key)
        s.timerX, s.timerY, s.timerSize, s.timerColor, s.timerOneSide = nil, nil, nil, nil, nil
        ProcUI.Refresh()
        ProcUI.Changed()
    end), 24, nil, 10)
    st:Finish()
end

-- Stacks: the dots for buffs that stack (hidden for abilities)
function ProcUI.Stacks(page, st, child)
    st:Add(CreateHeader(child, "Stacks", COL), 18)
    local show = st:Add(Label(child, "For buffs that stack. Dots show how many stacks you\nhave; drag them on screen, Shift + wheel to resize."), 26, nil, 8)
    show:SetJustifyH("LEFT")
    st:Add(CreateCheck(child, "Show stack dots",
        function() return pageProc and PS(pageProc.key).stackDots ~= false end,
        function(v)
            if not pageProc then return end
            if v then PSW(pageProc.key).stackDots = nil else PSW(pageProc.key).stackDots = false end
            ProcUI.Changed()
        end), 16, nil, 10)
    -- (their own size, apart from the picture's: a player asked; at the left end they follow the alert)
    st:Add(CreateSlider(child, "Dot size", 3, 60, 1,
        function(v) v = math.floor(v + 0.5); return v <= 3 and "with the alert" or (v .. " px") end,
        function() return pageProc and PS(pageProc.key).pipSize or 3 end,
        function(v)
            if not pageProc then return end
            v = math.floor(v + 0.5)
            PSW(pageProc.key).pipSize = (v > 3) and v or nil
            ProcUI.Changed()
        end, COL), 38)
    st:Add(CreateSlider(child, "Show the alert at (stacks)", 1, 20, 1,
        function(v) v = math.floor(v + 0.5); return v <= 1 and "any" or tostring(v) end,
        function() return pageProc and (PS(pageProc.key).minStacks or pageProc.minStacks) or 1 end,
        function(v)
            if not pageProc then return end
            v = math.floor(v + 0.5)
            PSW(pageProc.key).minStacks = (v > 1) and v or nil
            if CheckProcs then CheckProcs() end
        end, COL), 38)
    st:Add(CreateSlider(child, "Play the sound at (stacks)", 1, 20, 1,
        function(v) v = math.floor(v + 0.5); return v <= 1 and "when it shows" or tostring(v) end,
        function() return pageProc and (PS(pageProc.key).soundStacks or pageProc.soundStacks) or 1 end,
        function(v)
            if not pageProc then return end
            v = math.floor(v + 0.5)
            if v == (pageProc.soundStacks or 1) then PSW(pageProc.key).soundStacks = nil else PSW(pageProc.key).soundStacks = v end
        end, COL), 38)
    st:Add(CreateSlider(child, "Number of dots (0 = most stacks seen)", 0, 20, 1,
        function(v) v = math.floor(v + 0.5); return v == 0 and ("auto" .. ((pageProc and pageProc.maxSeen) and (" (" .. pageProc.maxSeen .. ")") or "")) or tostring(v) end,
        function() return pageProc and PS(pageProc.key).maxStacks or 0 end,
        function(v)
            if not pageProc then return end
            v = math.floor(v + 0.5)
            PSW(pageProc.key).maxStacks = (v > 0) and v or nil
            ProcUI.Changed()
        end, COL), 38)
    st:Add(Label(child, "Dot color"), 12, nil, 4)
    st:Add(CreateDropdown(child, COL, function()
            local out = {}
            for _, c in ipairs(COLOR_CHOICES) do out[#out + 1] = { value = c.value, label = c.label } end
            return out
        end,
        function() return pageProc and PS(pageProc.key).pipColor or "gold" end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).pipColor = (v ~= "gold") and v or nil
            ProcUI.Changed()
        end), 22, nil, 10)
    -- (each shape shown in the menu as it looks, in gold)
    st:Add(Label(child, "Dot shape"), 12, nil, 4)
    st:Add(CreateDropdown(child, COL, function()
            local out = {}
            for _, sh in ipairs(Pips.SHAPES) do
                local px = sh.file and 64 or 32
                out[#out + 1] = { value = sh.value, label = string.format("|T%s:14:14:0:0:%d:%d:0:%d:0:%d:255:210:60|t %s",
                    Pips.ShapeTex(sh.value), px, px, px, px, sh.label) }
            end
            return out
        end,
        function() return pageProc and PS(pageProc.key).pipShape or "round" end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).pipShape = (v ~= "round") and v or nil
            ProcUI.Changed()
        end), 22, nil, 10)
    st:Add(Label(child, "Dot layout"), 12, nil, 4)
    st:Add(CreateDropdown(child, COL, function()
            local out = {}
            for _, l in ipairs(Pips.LAYOUTS) do out[#out + 1] = { value = l.value, label = l.label } end
            return out
        end,
        function() return pageProc and PS(pageProc.key).pipLayout or "row" end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).pipLayout = (v ~= "row") and v or nil
            ProcUI.Changed()
        end), 22, nil, 10)
    st:Add(CreateCheck(child, "One side per stack (for pairs)",
        function()
            if not pageProc then return false end
            local v = PS(pageProc.key).sidesByStacks
            if v == nil then v = pageProc.sidesByStacks end
            return v and true or false
        end,
        function(v)
            if not pageProc then return end
            local default = pageProc.sidesByStacks and true or false
            if v == default then PSW(pageProc.key).sidesByStacks = nil else PSW(pageProc.key).sidesByStacks = v end
            ProcUI.Changed()
        end, "With Both sides on: the first side shows at 1 stack and the second joins at 2."), 16, nil, 10)
    st:Add(CreateCheck(child, "Dots on one side only (for pairs)",
        function() return pageProc and PS(pageProc.key).pipOneSide end,
        function(v)
            if not pageProc then return end
            PSW(pageProc.key).pipOneSide = v or nil
            ProcUI.Changed()
        end), 16, nil, 14)
    local testStacks = st:Add(CreateFlatButton(child, "Test stacks", 110, 24, function()
        if pageProc then RunStackTest(pageProc) end
    end), 24, nil, 10)
    AttachTooltip(testStacks, "Test stacks",
        "Plays a pretend stacking buff through this alert: 1, 2, 3, 4, 5 stacks, down to 3, then it ends.")
    local resetDots = CreateFlatButton(child, "Reset dots", 110, 24, function()
        if not pageProc then return end
        local ps = PSW(pageProc.key)
        ps.pipX, ps.pipY, ps.pipSize, ps.pipColor, ps.pipOneSide = nil, nil, nil, nil, nil
        ps.pipShape, ps.pipLayout = nil, nil
        ProcUI.Refresh()
        ProcUI.Changed()
    end)
    resetDots:SetPoint("LEFT", testStacks, "RIGHT", 6, 0)
    st:Finish()
end

local function BuildProcPage(parent)
    local page = CreateFrame("Frame", nil, parent)
    page:SetAllPoints()
    page:Hide()
    ProcUI.Header(page)
    local book = CreateSubPages(page, PROC_PAGES, 112)
    page.book = book
    for _, name in ipairs(PROC_PAGES) do
        local sub = book.pages[name]
        ProcUI[name](page, Stack(sub, procWidgets), sub.child)
    end
    book:Show("Alert")
    return page
end

-- Fills the page in for pageProc. The tab you were on stays open when you
-- go to another proc (Stacks falls back to Alert for an ability).
local function BindProcPage(changed)
    if not pageProc then return end
    local page, p, book = procPage, pageProc, procPage.book
    page.name:SetText(p.buffName)
    page.kind:SetText(ProcKindText(p))
    local isAction = p.isAction and true or false
    local timed = isAction and not p.cdOnly                    -- (a cooldown alert lasts the cooldown)
    page.durationSlider:SetShown(timed)
    page.cooldownNote:SetShown(isAction and not timed)
    local alert = book.pages.Alert
    local stance = p.stanceSwap and true or false             -- "Also in other stances" (Overpower)
    page.stanceCheck:SetShown(stance)
    local ty = page.stanceY - (stance and 26 or 0)
    page.tail:ClearAllPoints()
    page.tail:SetPoint("TOPLEFT", page.rest, "TOPLEFT", 0, ty)
    local y = page.slotY - (timed and 44 or (isAction and 34 or 0))
    page.rest:ClearAllPoints()
    page.rest:SetPoint("TOPLEFT", alert.child, "TOPLEFT", 0, y)
    alert:SetContentHeight(-y - ty + page.tailHeight + 12)
    page.removeButton:SetShown((p.custom or p.auto) and true or false)
    book.tabs.Stacks:SetShown(not isAction)                    -- stack dots are for buffs
    book:Layout()
    if isAction and book.current == "Stacks" then book:Show("Alert") end
    if changed then
        for _, n in ipairs(PROC_PAGES) do book.pages[n]:ScrollToTop() end
    end
    page.arrangeButton.text:SetText(unlockMode and "Done arranging" or "Show all to arrange")
    ProcUI.Refresh()
    UpdatePreviewBox()
end

-- Settings tab ------------------------------------------------------------
-- Four pages, picked from a row of tabs at the top: Alerts (size, placing and
-- how they move), Timers, Sound, and Setup (detection, Blizzard's Cooldown
-- Manager, this window, reset). Every control is in generalWidgets, so they
-- all refresh together.
local ApplyPanelGeometry -- forward

local SETTINGS_PAGES = { "Alerts", "Timers", "Sound", "Setup" }

local function BuildGeneralPage(parent)
    local page = CreateFrame("Frame", nil, parent)
    page:SetAllPoints()
    page:Hide()
    local book = CreateSubPages(page, SETTINGS_PAGES, 2)

    -- the page being filled in, and its stack
    local child, st
    local function Fill(name)
        local sub = book.pages[name]
        child, st = sub.child, Stack(sub, generalWidgets)
    end

    local function GSlider(label, key, minV, maxV, step, fmt, after, noPreview)
        return st:Add(CreateSlider(child, label, minV, maxV, step, fmt,
            function() return G[key] end,
            function(v)
                G[key] = v
                if after then after(v) end
                if not noPreview then PreviewAfterChange(nil) end
            end, COL), 38)
    end
    local pct  = function(v) return string.format("%d%%", math.floor(v * 100 + 0.5)) end
    local mult = function(v) return string.format("%.2fx", v) end
    local px   = function(v) return string.format("%d", math.floor(v + 0.5)) end

    local function GDropdown(label, key, choices, after)
        st:Add(Label(child, label), 12, nil, 4)
        return st:Add(CreateDropdown(child, COL, function() return choices end,
            function() return G[key] end,
            function(v)
                G[key] = v
                if after then after(v) end
                RefreshAllAlerts()
                PreviewAfterChange(nil)
            end), 22, nil, 10)
    end


    -- Alerts: how big, where, and how they move
    Fill("Alerts")
    st:Add(CreateHeader(child, "Size and placing", COL), 18)
    GSlider("Scale of every alert", "masterScale", 0.5, 2, 0.05, mult)
    local where = st:Add(Label(child,
        "Move and resize alerts right on screen: drag them, and\nShift + mouse wheel over one to resize it."), 26, nil, 8)
    where:SetJustifyH("LEFT")
    local arrange
    arrange = st:Add(CreateFlatButton(child, "Show all to arrange", 150, 24, function()
        SetUnlocked(not unlockMode)
        arrange.text:SetText(unlockMode and "Done arranging" or "Show all to arrange")
    end), 24, nil, 14)
    local centre = st:Add(Label(child,
        "Centre point: alerts are placed around it (pairs mirror\nacross it). Move it if your character isn't in the\nmiddle of the screen, e.g. a game over several monitors."), 38, nil, 8)
    centre:SetJustifyH("LEFT")
    GSlider("Centre point: left / right", "centerX", -2000, 2000, 5, px, function() ProcDoc:ApplyCenter() end)
    GSlider("Centre point: up / down", "centerY", -800, 800, 5, px, function() ProcDoc:ApplyCenter() end)

    st:Space(8)
    st:Add(CreateHeader(child, "Pulse", COL), 18)
    GSlider("Faintest opacity", "minAlpha", 0, 1, 0.05, pct,
        function(v) if G.maxAlpha < v then G.maxAlpha = v end end)
    GSlider("Brightest opacity", "maxAlpha", 0, 1, 0.05, pct,
        function(v) if G.minAlpha > v then G.minAlpha = v end end)
    GSlider("Smallest size", "minScale", 0.5, 2, 0.05, mult,
        function(v) if G.maxScale < v then G.maxScale = v end end)
    GSlider("Largest size", "maxScale", 0.5, 2, 0.05, mult,
        function(v) if G.minScale > v then G.minScale = v end end)
    GSlider("Pulse speed", "pulseSpeed", 0, 3, 0.1, function(v) return v < 0.05 and "Off" or string.format("%.1f", v) end)
    st:Space(8)
    st:Add(CreateHeader(child, "When a proc starts and ends", COL), 18)
    st:Add(CreateCheck(child, "Pop in when a proc starts",
        function() return G.popEnabled ~= false end,
        function(v)
            G.popEnabled = v
            if v then PreviewAfterChange(nil); PopAll() end
        end,
        "The alert springs out with a bright flash the moment a proc happens, then settles into its pulse."), 16, nil, 10)
    GSlider("Pop strength", "popStrength", 0, 4, 0.1, function(v) return string.format("%.1f", v) end,
        function() PopAll() end)
    st:Add(CreateCheck(child, "Shrink away when a proc ends",
        function() return G.exitEnabled ~= false end,
        function(v) G.exitEnabled = v end,
        "When a proc is used or runs out, the alert quickly shrinks away instead of just vanishing."), 16, nil, 10)
    st:Add(CreateFlatButton(child, "Replay animation", 150, 24, function() TestAll(0.9) end), 24, nil, 14)
    st:Finish()

    -- Timers: the countdown on every alert
    Fill("Timers")
    st:Add(CreateHeader(child, "Countdown timers", COL), 18)
    st:Add(CreateCheck(child, "Show countdown timers",
        function() return not G.disableTimers end,
        function(v) G.disableTimers = not v; PreviewAfterChange(nil) end,
        "Shows the seconds left on each proc. Individual procs can override this."), 16, nil, 10)
    st:Add(CreateCheck(child, "Fade alerts as their time runs out",
        function() return G.fadeTimers == true end,
        function(v) G.fadeTimers = v or false; PreviewAfterChange(nil) end,
        "A line sweeps over the alert as its time runs out, from the top down (side to side for a wide one), and what it has passed fades to half: a way to see the time without a number. " ..
        "Turn the countdown timers off above for the line alone, or keep both. Individual procs can override this. " ..
        "An alert the game draws itself in a fight (one ProcDoc can't read) can't do this: the game doesn't let ProcDoc change it."), 16, nil, 10)
    GDropdown("The fade's line", "fadeSweep", {
        { value = "down",   label = "From the top down" },
        { value = "middle", label = "From top and bottom to the middle" },
    })
    GDropdown("Font", "timerFont", FONT_CHOICES)
    GDropdown("Outline", "timerOutline", OUTLINE_CHOICES)
    GSlider("Text size (per proc: Shift + wheel over the number)", "timerTextSize", 8, 60, 1, px,
        function() RefreshAllAlerts() end)
    GSlider("Opacity", "timerTextAlpha", 0, 1, 0.05, pct)
    GDropdown("Color", "timerColor", COLOR_CHOICES)
    GDropdown("Color when time is running out", "timerLowColor", COLOR_CHOICES)
    GSlider("Running out below (seconds)", "timerLowThreshold", 0, 10, 0.5,
        function(v) return string.format("%.1fs", v) end)
    st:Add(CreateCheck(child, "Show tenths of a second when running out",
        function() return G.timerDecimals ~= false end,
        function(v) G.timerDecimals = v end), 16, nil, 14)

    st:Finish()

    -- Sound
    Fill("Sound")
    st:Add(CreateHeader(child, "Sound", COL), 18)
    st:Add(CreateCheck(child, "Mute all proc sounds",
        function() return G.isMuted end,
        function(v) G.isMuted = v end), 16, nil, 10)
    st:Add(Label(child, "Default sound"), 12, nil, 4)
    local soundDD = st:Add(CreateDropdown(child, COL - 30, function() return SoundOptions(false) end,
        function() return G.defaultSound end,
        function(v) G.defaultSound = v; PlaySoundKey(v) end), 22, nil, 10)
    local play = CreateFlatButton(child, ">", 24, 22, function() PlaySoundKey(G.defaultSound) end)
    play:SetPoint("LEFT", soundDD, "RIGHT", 6, 0)
    AttachTooltip(play, "Play sound")
    st:Add(Label(child, "Volume follows this game sound channel"), 12, nil, 4)
    st:Add(CreateDropdown(child, COL, function() return SOUND_CHANNELS end,
        function() return G.soundChannel end,
        function(v) G.soundChannel = v; PlaySoundKey(G.defaultSound) end), 22, nil, 14)

    st:Finish()

    -- Setup: what ProcDoc watches, Blizzard's Cooldown Manager, this window
    Fill("Setup")
    st:Add(CreateHeader(child, "Getting started", COL), 18)
    AttachTooltip(st:Add(CreateFlatButton(child, "Run the setup wizard", 170, 24, function() CDM.Wizard.Show(1) end), 24, nil, 14),
        "Setup wizard", "Walks you through ProcDoc again: what it needs to see your procs in combat, hiding Blizzard's Cooldown Manager, where your alerts are picked and arranged, and what to do when a proc doesn't show. Also: /procdoc setup")
    st:Add(CreateHeader(child, "Detection", COL), 18)
    st:Add(CreateCheck(child, "Auto-detect other procs",
        function() return G.autoDetect end,
        function(v) G.autoDetect = v; ReevaluateAll() end,
        "Also alerts on any proc the game flags with its built-in spell overlay, even if ProcDoc doesn't know it yet. New ones are added to the Procs list so you can customise them."), 16, nil, 10)
    st:Add(CreateCheck(child, "Hide Blizzard's own proc overlay",
        function() return G.hideBlizzardOverlay end,
        function(v)
            G.hideBlizzardOverlay = v
            SetCVarCompat("displaySpellActivationOverlays", v and "0" or "1")
        end,
        "Turns off the game's built-in proc art so only ProcDoc's alerts show."), 16, nil, 14)

    -- (hiding takes effect right away; the setup's changes are saved at logout or /reload)
    st:Add(CreateHeader(child, "Blizzard's Cooldown Manager", COL), 18)
    local how = st:Add(Label(child,
        "It can see your buffs in combat, so ProcDoc catches procs\nmid-fight through it. ProcDoc keeps it on and adds\nyour ticked procs to it at each /reload or logout."), 38, nil, 10)
    how:SetJustifyH("LEFT")
    st:Add(CreateCheck(child, "Hide its icons",
        function() return G.cdmHideBuffs end,
        function(v)
            G.cdmHideBuffs = v
            if not v then wipe(CDM.Record().keep) end                   -- show every row again
        end,
        "Makes all of Blizzard's Cooldown Manager icons invisible: Tracked Buffs, Essential Cooldowns and Utility Cooldowns. They show while Edit Mode is open, and keep working, so ProcDoc still reads them; you just see ProcDoc's alerts. Leave it off if you use the Cooldown Manager yourself, or an addon that restyles it. Also: /procdoc cdm hide and /procdoc cdm show"), 16, nil, 14)

    st:Add(CreateHeader(child, "Window & minimap", COL), 18)
    st:Add(CreateCheck(child, "Show minimap button",
        function() return not G.minimapHide end,
        function(v) SetMinimapButtonShown(v) end,
        "Left-click it for these options, right-click to arrange alerts, drag it around the minimap. Also: /procdoc minimap"), 16, nil, 10)
    local menuScale = GSlider("Window scale", "menuScale", 0.6, 1.3, 0.05, mult, nil, true)
    menuScale.slider:HookScript("OnMouseUp", function() ApplyPanelGeometry() end)
    st:Add(Label(child, "Drag the title bar to move this window; it remembers\nwhere you leave it. The dock button snaps it to an\nedge. Scale applies when you release the slider."), 38, nil, 14)

    st:Space(8)
    local reset
    reset = st:Add(CreateFlatButton(child, "Reset all settings", 150, 24, function()
        if not reset.armed then
            reset.armed = true
            reset.text:SetText("|cffff5555Click to confirm|r")
            C_Timer.After(3, function()
                reset.armed = false
                reset.text:SetText("Reset all settings")
            end)
            return
        end
        reset.armed = false
        reset.text:SetText("Reset all settings")
        wipe(ProcDocDB.globalVars)
        ProcDocDB.procSettings[playerClass] = nil
        ProcDoc_LoadGlobalsFromDB()
        ProcDoc:ApplyCenter()
        ReevaluateAll()
        RefreshAllAlerts()
        ApplyPanelGeometry()
        for _, w in ipairs(generalWidgets) do w:Refresh() end
        Print("all settings reset to defaults.")
    end), 24)
    st:Finish()

    book:Show("Alerts")
    return page
end

-- Image picker ----------------------------------------------------------
local function ParseCustomImage(text)
    text = (text or ""):match("^%s*(.-)%s*$")
    if text == "" then return nil end
    local n = tonumber(text)
    if n then return n end
    text = text:gsub("/", "\\")
    if not text:find("\\", 1, true) then text = IMG .. text end
    return text
end

local function BuildImagePicker(parent)
    local p = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    p:SetAllPoints()
    p:SetFrameLevel(parent:GetFrameLevel() + 20)
    Skin(p, 0.055, 0.055, 0.07, 0.99)
    p:EnableMouse(true)
    p:Hide()

    local back = CreateFlatButton(p, "< Back", 70, 22, function() p:Hide() end)
    back:SetPoint("TOPLEFT", PAD, -10)
    p.title = FS(p, "GameFontNormal")
    p.title:SetPoint("LEFT", back, "RIGHT", 10, 0)
    p.title:SetPoint("RIGHT", p, "RIGHT", -PAD, 0)
    p.title:SetJustifyH("LEFT")
    p.title:SetWordWrap(false)

    local area = CreateFrame("Frame", nil, p)
    area:SetPoint("TOPLEFT", 0, -40)
    area:SetPoint("BOTTOMRIGHT", 0, 84)
    local page = CreateScrollPage(area)
    local child = page.child

    local tiles = {}
    local TILE, STEP = 54, 58
    local perRow = math.floor((COL + 4) / STEP)
    local y, col = -4, 0
    local function Section(text)
        if col > 0 then y = y - STEP end
        col = 0
        local h = CreateHeader(child, text, COL)
        h:SetPoint("TOPLEFT", PAD, y)
        y = y - 24
    end
    -- Hovering a tile shows that image on the proc's alert on screen (popping
    -- a silent preview if it isn't up); leaving it, or closing, puts back
    -- the chosen one
    local function PreviewImage(value)
        if not pageProc then return end
        pageProc.imagePreview = { value = value }
        PreviewAfterChange(pageProc)
    end
    local function EndPreview()
        if pageProc and pageProc.imagePreview then
            pageProc.imagePreview = nil
            RefreshAlert(GetAlert(pageProc))
        end
    end
    p:SetScript("OnHide", EndPreview)
    local function Choose(value, custom)
        if not pageProc then return end
        pageProc.imagePreview = nil
        PSW(pageProc.key).image = value
        PSW(pageProc.key).imageCustom = custom or nil
        p:Hide()
        UpdatePreviewBox()
        if RefreshOptions then RefreshOptions() end
        PreviewAfterChange(pageProc)
    end
    local function MakeTile(label, texture, w, h, value, texCoord)
        local t = CreateFrame("Button", nil, child, "BackdropTemplate")
        t:SetSize(TILE, TILE)
        Skin(t, 0.1, 0.1, 0.12, 1)
        if col >= perRow then
            col = 0
            y = y - STEP
        end
        t:SetPoint("TOPLEFT", PAD + col * STEP, y)
        col = col + 1
        t.tex = t:CreateTexture(nil, "ARTWORK")
        t.tex:SetPoint("CENTER")
        t.tex:SetTexture(texture)
        if texCoord then t.tex:SetTexCoord(unpack(texCoord)) end
        FitTexture(t.tex, w, h, TILE - 6)
        t.value = value
        t:SetScript("OnClick", function() Choose(value) end)
        t:SetScript("OnEnter", function(self)
            self:SetBackdropBorderColor(accentR, accentG, accentB, 1)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(label, 1, 1, 1)
            GameTooltip:AddLine("Showing on your alert. Click to use it.", 0.85, 0.85, 0.85, true)
            GameTooltip:Show()
            PreviewImage(value)
        end)
        t:SetScript("OnLeave", function(self)
            if self.isSelected then
                self:SetBackdropBorderColor(accentR, accentG, accentB, 1)
            else
                self:SetBackdropBorderColor(BORDER_R, BORDER_G, BORDER_B, 1)
            end
            GameTooltip:Hide()
            EndPreview()
        end)
        tiles[#tiles + 1] = t
        return t
    end
    Section("For this proc")
    p.defaultTile = MakeTile("ProcDoc default for this proc", DEFAULT_ALERT_TEXTURE, 256, 128, nil)
    p.iconTile = MakeTile("Spell icon", "Interface\\Icons\\INV_Misc_QuestionMark", 64, 64, "ICON", { 0.08, 0.92, 0.08, 0.92 })
    p.blizzTile = MakeTile("Blizzard's proc art for this spell", "Interface\\Icons\\INV_Misc_QuestionMark", 128, 256, "BLIZZARD")
    -- No picture at all: a see-through image (img/Invisible.tga), so the stack dots and the
    -- countdown stay where they are (a player asked for the dots of Arcane Blast alone)
    p.noneTile = MakeTile("No image (only the stack dots and the countdown stay)", "Interface\\Buttons\\UI-GroupLoot-Pass-Up", 64, 64,
        IMG .. "Invisible.tga")
    Section("Alert art")
    for _, e in ipairs(IMAGE_LIST) do
        if e[1] ~= "Invisible" then MakeTile(e.label, e.path, e[2], e[3], e.path) end
    end
    page:SetContentHeight(-y + STEP + 8)

    local hint = FS(p, "GameFontHighlightSmall", "Custom image: a full path, outside ProcDoc (updates replace it), or a file ID")
    hint:SetPoint("BOTTOMLEFT", PAD, 46)
    hint:SetWidth(COL)
    hint:SetJustifyH("LEFT")
    local edit = CreateFrame("EditBox", nil, p, "InputBoxTemplate")
    edit:SetSize(COL - 76, 22)
    edit:SetPoint("BOTTOMLEFT", PAD + 6, 14)
    edit:SetAutoFocus(false)
    local use = CreateFlatButton(p, "Use", 60, 22, function()
        local v = ParseCustomImage(edit:GetText())
        if v then Choose(v, true) end
    end)
    use:SetPoint("LEFT", edit, "RIGHT", 8, 0)
    edit:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        local v = ParseCustomImage(self:GetText())
        if v then Choose(v, true) end
    end)
    edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

    p.Open = function(self)
        if not pageProc then return end
        self.title:SetText("Image for " .. pageProc.buffName)
        local icon = ProcIcon(pageProc)
        self.iconTile.tex:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
        self.blizzTile:SetShown(pageProc.blizzardArt ~= nil)
        if pageProc.blizzardArt then self.blizzTile.tex:SetTexture(pageProc.blizzardArt) end
        local defImg = pageProc.alertTexturePath or pageProc.blizzardArt or DEFAULT_ALERT_TEXTURE
        self.defaultTile.tex:SetTexture(defImg)
        local size = type(defImg) == "string" and IMAGE_SIZE[defImg:lower()]
        FitTexture(self.defaultTile.tex, size and size[1] or 128, size and size[2] or 256, TILE - 6)
        local cur = PS(pageProc.key).image
        for _, t in ipairs(tiles) do
            t.isSelected = (t.value == cur)
            if t.isSelected then
                t:SetBackdropBorderColor(accentR, accentG, accentB, 1)
            else
                t:SetBackdropBorderColor(BORDER_R, BORDER_G, BORDER_B, 1)
            end
        end
        edit:SetText((type(cur) == "string" and cur ~= "ICON" and cur ~= "BLIZZARD" and not IMAGE_SIZE[cur:lower()] and cur)
            or (type(cur) == "number" and tostring(cur)) or "")
        page:ScrollToTop()
        self:Show()
    end
    return p
end

-- Window ------------------------------------------------------------------
-- A tab: a red panel button, bright with gold text when it's the open one,
-- dimmed with grey text when it isn't
-- Is the window on the right half (saved spot) or docked right?
local function PanelOnRight()
    if G.menuX then return G.menuX > 0 end
    return G.menuSide == "RIGHT"
end

-- Size and place the window: about two-thirds of the screen tall, and either
-- where the player last dragged it (G.menuX/menuY = centre offset from the
-- screen centre in UIParent units, so it survives scale changes) or docked a
-- little in from the chosen edge.
ApplyPanelGeometry = function()
    if not optionsFrame then return end
    local f = optionsFrame
    local scale = G.menuScale or 1
    f:SetScale(scale)
    local h = math.max(400, math.min(620, (UIParent:GetHeight() or 768) * 0.68 / scale))
    f:SetHeight(h)
    f:ClearAllPoints()
    if G.menuX and G.menuY then
        f:SetPoint("CENTER", UIParent, "CENTER", G.menuX / scale, G.menuY / scale)
    else
        local side = (G.menuSide == "RIGHT") and "RIGHT" or "LEFT"
        local inset = math.floor((UIParent:GetWidth() or 1024) * 0.07)
        f:SetPoint(side, UIParent, side, (side == "LEFT" and inset or -inset) / scale, 0)
    end
    if dockButton then
        dockButton.text:SetText(PanelOnRight() and "<" or ">")
    end
end

local function SavePanelPosition(f)
    local cx, cy = f:GetCenter()
    local ux, uy = UIParent:GetCenter()
    if not cx or not ux then return end
    local k = (f:GetEffectiveScale() or 1) / (UIParent:GetEffectiveScale() or 1)
    G.menuX = math.floor(cx * k - ux + 0.5)
    G.menuY = math.floor(cy * k - uy + 0.5)
end

SelectView = function(view, key)
    if imagePicker then imagePicker:Hide() end
    CloseMenu()
    local changedProc = false
    if view == "PROC" then
        local proc = (key and procByKey[key]) or pageProc
        if proc then
            changedProc = (proc ~= pageProc) or currentView ~= "PROC"
            pageProc = proc
        else
            view = "LIST"
        end
    end
    currentView = view
    listPage:SetShown(view == "LIST")
    procPage:SetShown(view == "PROC")
    generalPage:SetShown(view == "GENERAL")
    tabProcs:SetActive(view ~= "GENERAL")
    tabGeneral:SetActive(view == "GENERAL")
    if view == "LIST" then
        RebuildProcList()
    elseif view == "PROC" then
        BindProcPage(changedProc)
    else
        for _, w in ipairs(generalWidgets) do w:Refresh() end
    end
end

-- The faint emblem behind the header: ProcDoc art that fits each class,
-- sized, turned (degrees clockwise) and placed to sit in the header strip:
-- { image, turn, width, height, x, y }
local CLASS_EMBLEMS = {
    WARRIOR = { "GoldenSword",         90, 170,  85, 40,   0 },   -- a warrior's blade
    PALADIN = { "GoldenWingedEmblem",   0, 220, 110, 30,  -4 },   -- wings around a holy sigil
    PRIEST  = { "DivineRays",           0, 200, 100, 34, -20 },   -- a sunrise of holy light
    MAGE    = { "ArcaneRunes",          0, 200, 100, 34, -24 },   -- an arcane rune circle
    WARLOCK = { "GlowingEyes",          0, 220, 110, 30,   0 },   -- demon eyes in the dark
    ROGUE   = { "FlamingDagger",      270, 220, 110, 30,   0 },   -- a rogue's dagger
    DRUID   = { "GreenVines",          90, 240, 120, 30,   0 },   -- living vines
    SHAMAN  = { "StormStones",          0, 230, 115, 30,   0 },   -- earth and lightning
    HUNTER  = { "GoldenCrosshair",      0, 120,  60, 40,   0 },   -- a hunter's aim
}

-- The window. In Forever: Blizzard's standard window (round portrait, metal
-- corners, title bar, inset content box, button bar, tabs along the bottom),
-- which Forever draws with its own classic-styled art, so ProcDoc looks like
-- the game's own windows. Where that template is missing: the classic gold
-- dialog with a title plate. Returns the window and whether it's the
-- standard one.
local function CreateWindow()
    local ok, f = pcall(CreateFrame, "Frame", "ProcDocOptionsFrame", UIParent, "ButtonFrameTemplate")
    if ok and f and type(f.NineSlice) == "table" then
        local title = type(f.TitleContainer) == "table" and f.TitleContainer.TitleText
        if f.SetTitle then f:SetTitle("ProcDoc") elseif title then title:SetText("ProcDoc") end
        local portrait = type(f.PortraitContainer) == "table" and f.PortraitContainer.portrait
        if portrait then portrait:SetTexture(ICON) end
        return f, true
    end
    f = CreateFrame("Frame", "ProcDocOptionsFrame", UIParent, "BackdropTemplate")
    f:SetBackdrop(ART.PANEL)                                   -- the classic gold-trimmed dialog
    local shade = f:CreateTexture(nil, "BACKGROUND", nil, 1)   -- a touch darker, so text reads over the game
    shade:SetColorTexture(0, 0, 0, 0.45)
    shade:SetPoint("TOPLEFT", 11, -12)
    shade:SetPoint("BOTTOMRIGHT", -12, 11)
    local plate = f:CreateTexture(nil, "ARTWORK")
    plate:SetTexture("Interface\\DialogFrame\\UI-DialogBox-Header")
    plate:SetSize(220, 56)
    plate:SetPoint("TOP", 0, 12)
    local plateText = FS(f, "GameFontNormal", "ProcDoc")
    plateText:SetPoint("TOP", plate, "TOP", 0, -14)
    return f, false
end

-- Blizzard's tab (along the bottom edge of the standard window), selected
-- the way the game's own windows do it; the red-button tab where it's missing
local function CreateStandardTab(parent, id, text, onClick)
    if not (PanelTemplates_SelectTab and PanelTemplates_DeselectTab) then return nil end
    local ok, b = pcall(CreateFrame, "Button", "ProcDocOptionsFrameTab" .. id, parent, "PanelTabButtonTemplate")
    if not (ok and b) then return nil end
    b:SetID(id)
    b:SetText(text)
    if PanelTemplates_TabResize then pcall(PanelTemplates_TabResize, b, 0) end
    b:SetScript("OnClick", function(self)
        if SOUNDKIT and SOUNDKIT.IG_CHARACTER_INFO_TAB then PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB) end
        onClick(self)
    end)
    b.SetActive = function(self, on)
        pcall(on and PanelTemplates_SelectTab or PanelTemplates_DeselectTab, self)
    end
    return b
end

local function BuildOptionsFrame()
    local f, standard = CreateWindow()
    optionsFrame = f
    -- the warm bronze leather of Forever's character select list behind
    -- everything (instead of the rock, the marble inset and the top streaks)
    if standard and HasAtlas("heavybronze-frame-background") and type(f.Bg) == "table" then
        f.Bg:SetAtlas("heavybronze-frame-background")
        if f.Bg.SetHorizTile then f.Bg:SetHorizTile(false); f.Bg:SetVertTile(false) end
        if type(f.TopTileStreaks) == "table" then f.TopTileStreaks:Hide() end
        if type(f.Inset) == "table" and type(f.Inset.Bg) == "table" then f.Inset.Bg:Hide() end
    end
    f:SetWidth(PANEL_W)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:Hide()
    table.insert(UISpecialFrames, "ProcDocOptionsFrame")
    -- opens with a quick fade-in
    local intro = f.CreateAnimationGroup and f:CreateAnimationGroup()
    if intro then
        local fade = intro:CreateAnimation("Alpha")
        fade:SetFromAlpha(0); fade:SetToAlpha(1); fade:SetDuration(0.15); fade:SetSmoothing("OUT")
    end
    f:SetScript("OnShow", function()
        SetOptionsOpen(true)
        if intro then intro:Play() end
    end)
    f:SetScript("OnHide", function()
        CloseMenu()
        StopTests()
        SetOptionsOpen(false)
    end)

    -- Header (drag it to move the window): your class and ProcDoc's version,
    -- over a faint emblem for your class
    local header = CreateFrame("Frame", nil, f)
    if standard then
        header:SetPoint("TOPLEFT", 60, -22)                   -- beside the portrait, under the title bar
        header:SetPoint("TOPRIGHT", -8, -22)
        header:SetHeight(36)
    else
        header:SetPoint("TOPLEFT", INSET, -INSET - 14)
        header:SetPoint("TOPRIGHT", -INSET, -INSET - 14)
        header:SetHeight(40)
    end
    header:EnableMouse(true)
    header:RegisterForDrag("LeftButton")
    header:SetScript("OnDragStart", function() f:StartMoving() end)
    header:SetScript("OnDragStop", function()
        f:StopMovingOrSizing()
        if f.SetUserPlaced then f:SetUserPlaced(false) end   -- we save it ourselves
        SavePanelPosition(f)
    end)
    if standard and type(f.TitleContainer) == "table" then     -- the title bar drags it too
        f.TitleContainer:EnableMouse(true)
        f.TitleContainer:RegisterForDrag("LeftButton")
        f.TitleContainer:SetScript("OnDragStart", header:GetScript("OnDragStart"))
        f.TitleContainer:SetScript("OnDragStop", header:GetScript("OnDragStop"))
    end
    if header.SetClipsChildren then header:SetClipsChildren(true) end
    local glowFrame = CreateFrame("Frame", nil, header)
    glowFrame:SetAllPoints()
    local spec = CLASS_EMBLEMS[playerClass] or CLASS_EMBLEMS.PALADIN
    local emblem = glowFrame:CreateTexture(nil, "BACKGROUND")
    emblem:SetTexture(IMG .. spec[1] .. ".tga")
    emblem:SetSize(spec[3], spec[4])
    emblem:SetPoint("CENTER", glowFrame, "CENTER", spec[5], spec[6])
    ApplyTexCoord(emblem, false, false, spec[2])
    emblem:SetBlendMode("ADD")
    emblem:SetAlpha(0.28)
    local textLeft = standard and 6 or 46
    if not standard then
        local logo = header:CreateTexture(nil, "ARTWORK")
        logo:SetSize(32, 32)
        logo:SetPoint("LEFT", 6, 0)
        logo:SetTexture(ICON)
        logo:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end
    local title = FS(header, "GameFontNormalLarge", "|c" .. classColor .. (UnitClass("player") or "") .. "|r")
    title:SetPoint("TOPLEFT", textLeft, -7)
    local sub = FS(header, "GameFontHighlightSmall",
        "|cffaaaaaa" .. (VERSION == "dev" and "dev build" or ("v" .. VERSION)) .. (IS_FOREVER and " · Forever" or "") .. "|r")
    sub:SetPoint("BOTTOMLEFT", textLeft, 0)
    local close = standard and type(f.CloseButton) == "table" and f.CloseButton
    if not close then
        local ok, b = pcall(CreateFrame, "Button", nil, header, "UIPanelCloseButton")
        close = ok and b or CreateFlatButton(header, "X", 24, 24)
        close:SetPoint("RIGHT", -4, 0)
        close:SetScript("OnClick", function() f:Hide() end)
    end
    dockButton = CreateFlatButton(header, ">", 24, 22, function()
        G.menuSide = PanelOnRight() and "LEFT" or "RIGHT"
        G.menuX, G.menuY = nil, nil
        ApplyPanelGeometry()
    end)
    if standard then dockButton:SetPoint("RIGHT", -2, 0) else dockButton:SetPoint("RIGHT", close, "LEFT", -4, 0) end
    AttachTooltip(dockButton, "Dock to the other side", "Snaps this window to the other edge of the screen. Drag the title bar to put it anywhere; it remembers the spot.")

    -- Tabs: Blizzard's own along the bottom edge of the standard window,
    -- otherwise red-button tabs under the header
    local function ProcsTab()
        SelectView(currentView == "PROC" and "LIST" or (currentView == "GENERAL" and (pageProc and "PROC" or "LIST") or "LIST"))
    end
    local function GeneralTab() SelectView("GENERAL") end
    tabProcs = standard and CreateStandardTab(f, 1, "Procs", ProcsTab)
    tabGeneral = tabProcs and CreateStandardTab(f, 2, "Settings", GeneralTab)
    local tabs
    if tabProcs and tabGeneral then
        tabProcs:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 12, 2)
        tabGeneral:SetPoint("TOPLEFT", tabProcs, "TOPRIGHT", 3, 0)
    else
        if tabProcs then tabProcs:Hide() end                    -- (only one of Blizzard's tabs came out)
        tabs = CreateFrame("Frame", nil, f)
        tabs:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 6, -2)
        tabs:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", -6, -2)
        tabs:SetHeight(26)
        tabProcs = CreateTab(tabs, "Procs", ProcsTab)
        tabProcs:SetPoint("TOPLEFT")
        tabProcs:SetPoint("BOTTOMRIGHT", tabs, "BOTTOM", -2, 0)
        tabGeneral = CreateTab(tabs, "Settings", GeneralTab)
        tabGeneral:SetPoint("TOPLEFT", tabs, "TOP", 2, 0)
        tabGeneral:SetPoint("BOTTOMRIGHT")
        local tabRule = f:CreateTexture(nil, "ARTWORK")
        tabRule:SetColorTexture(1, 0.82, 0, 0.25)
        tabRule:SetHeight(1)
        tabRule:SetPoint("TOPLEFT", tabs, "BOTTOMLEFT", -6, -5)
        tabRule:SetPoint("TOPRIGHT", tabs, "BOTTOMRIGHT", 6, -5)
    end

    -- Footer: the standard window's button bar, or a ruled strip
    local footer = CreateFrame("Frame", nil, f)
    if standard then
        footer:SetPoint("BOTTOMLEFT", 4, 3)
        footer:SetPoint("BOTTOMRIGHT", -6, 3)
        footer:SetHeight(22)
    else
        footer:SetPoint("BOTTOMLEFT", INSET, INSET)
        footer:SetPoint("BOTTOMRIGHT", -INSET, INSET)
        footer:SetHeight(38)
        local footRule = footer:CreateTexture(nil, "ARTWORK")
        footRule:SetColorTexture(1, 0.82, 0, 0.25)
        footRule:SetHeight(1)
        footRule:SetPoint("TOPLEFT")
        footRule:SetPoint("TOPRIGHT")
    end
    local fw = math.floor((PANEL_W - 2 * INSET - 20 - 12) / 3)
    local bh = standard and 22 or 26
    local testAll = CreateFlatButton(footer, "Preview all", fw, bh, function() TestAll(nil) end)
    testAll:SetPoint("LEFT", standard and 2 or 10, 0)
    local hideAll = CreateFlatButton(footer, "Hide", fw, bh, function() StopTests() end)
    hideAll:SetPoint("LEFT", testAll, "RIGHT", 6, 0)
    AttachTooltip(hideAll, "Hide previews")
    unlockButton = CreateFlatButton(footer, "Unlock", fw, bh, function() SetUnlocked(not unlockMode) end)
    unlockButton:SetPoint("LEFT", hideAll, "RIGHT", 6, 0)
    AttachTooltip(unlockButton, "Unlock alerts", "Shows every enabled alert so you can drag them into place. Right-click an alert to edit it.")

    -- Content (inside the standard window's inset box)
    local content = CreateFrame("Frame", nil, f)
    if standard then
        content:SetPoint("TOPLEFT", INSET, -64)
        content:SetPoint("BOTTOMRIGHT", -INSET, 30)
    else
        content:SetPoint("TOPLEFT", tabs, "BOTTOMLEFT", -6, -8)
        content:SetPoint("BOTTOMRIGHT", footer, "TOPRIGHT", 0, 2)
    end
    listPage    = CreateScrollPage(content)
    procPage    = BuildProcPage(content)
    generalPage = BuildGeneralPage(content)
    imagePicker = BuildImagePicker(content)

    ApplyPanelGeometry()
end

RefreshOptions = function(rebuildList)
    if not optionsFrame or not optionsFrame:IsShown() then return end
    if unlockButton then unlockButton.text:SetText(unlockMode and "Lock" or "Unlock") end
    if currentView == "LIST" then
        RebuildProcList()
    elseif currentView == "PROC" and pageProc then
        for _, w in ipairs(procWidgets) do w:Refresh() end
        UpdatePreviewBox()
    elseif currentView == "GENERAL" then
        for _, w in ipairs(generalWidgets) do w:Refresh() end
    end
end

-- The setup wizard --------------------------------------------------------
-- A small window that walks a new player through ProcDoc: what it does, the
-- one thing it needs (Blizzard's Cooldown Manager: where the setup stands
-- right now, and a Reload button when a /reload would finish it), whether to
-- keep that on screen, where alerts are picked and arranged, and what to do
-- when a proc doesn't show. It opens by itself the first time ProcDoc runs
-- (ProcDocDB.wizardSeen, account-wide); after that from Settings > Setup or
-- /procdoc setup. Reloading from it brings it back at the same step
-- (ProcDocDB.wizardStep).
--
-- In Forever it looks like a quest being offered: the game's own quest
-- window (Blizzard's standard frame with ProcDoc in the portrait, around the
-- quest parchment), each step's title in the quest heading font over the
-- quest log's divider, its text in ink, and the quest log's sounds. Where
-- that art is missing: the classic gold dialog, light text on dark.
local Wizard = { step = 1 }
CDM.Wizard = Wizard
Wizard.MARK = {
    ok   = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14:14|t ",
    wait = "|TInterface\\RaidFrame\\ReadyCheck-Waiting:14:14|t ",
    bad  = "|TInterface\\RaidFrame\\ReadyCheck-NotReady:14:14|t ",
}
-- Text colours: names, commands, good, bad, asides; then the ink itself
-- (nil: the font's own), for the parchment and for the dark dialog
Wizard.INK = {
    quest = { hl = "|cff7a2a00", cmd = "|cff0b3d91", good = "|cff1a6b1a", bad = "|cffa01010", dim = "|cff6b5a45",
              text = { 0.18, 0.12, 0.06 }, title = { 0.1, 0.05, 0 } },
    dark  = { hl = "|cffffd100", cmd = "|cff00ffff", good = "|cff40ff40", bad = "|cffff5555", dim = "|cff999999" },
}
Wizard.C = Wizard.INK.dark

-- One of the quest log's sounds, where the game has it
function Wizard.Sound(name)
    local kit = SOUNDKIT and SOUNDKIT[name]
    if kit then pcall(PlaySound, kit) end
end

-- Where the Cooldown Manager setup stands on this character: the lines to
-- show, whether a /reload would finish something, and whether it's off
function Wizard.Status()
    local M, C = Wizard.MARK, Wizard.C
    local lines = {}
    local on = CDM.Enabled()
    -- The game draws buff alerts in combat by itself (section 9b): then nothing
    -- needs setting up, and the Cooldown Manager only adds their sound there
    if Mirror.box and not G.noMirror then
        lines[1] = M.ok .. "The game draws your buff alerts in combat: nothing to set up."
        local pending, off = false, false
        if C_CooldownViewer and on == false then
            lines[2] = M.wait .. "For their sound mid-fight too, the Cooldown Manager has to be on."
            off = true
        elseif C_CooldownViewer and on then
            local todo, hidden = CDM.SetupPending()
            if #todo > 0 or #hidden > 0 then
                lines[2] = M.wait .. "For their sound mid-fight too, reload once" ..
                    (#todo > 0 and (": " .. C.hl .. table.concat(todo, ", ") .. "|r.") or ".")
                pending = true
            else
                lines[2] = M.ok .. "Their sound plays mid-fight too, through the Cooldown Manager."
            end
        end
        local unseen = CDM.Unseen()
        if #unseen > 0 then
            lines[#lines + 1] = M.bad .. C.hl .. table.concat(unseen, ", ") .. "|r can only be shown out of combat."
        else
            lines[#lines + 1] = C.good .. "All set.|r Your procs will show in the middle of a fight."
        end
        return lines, pending, off
    end
    if not C_CooldownViewer or on == nil then
        lines[1] = M.bad .. "This game has no Cooldown Manager, so buff procs only show out of combat."
        return lines, false, false
    end
    if not on then
        lines[1] = M.bad .. "The Cooldown Manager is " .. C.bad .. "off|r, so buff procs only show out of combat."
        return lines, false, true
    end
    lines[1] = M.ok .. "The Cooldown Manager is on."
    local todo, hidden = CDM.SetupPending()
    local blocked = {}
    for _, name in ipairs({ "BuffIconCooldownViewer", "BuffBarCooldownViewer" }) do
        if CDM.RowState(name) == "blocked" then blocked[#blocked + 1] = CDM.BUFF_ROWS[name] end
    end
    if #hidden > 0 then
        local names = {}
        for _, row in ipairs(hidden) do names[#names + 1] = CDM.BUFF_ROWS[row] end
        lines[#lines + 1] = M.wait .. table.concat(names, " and ") .. (#names > 1 and " are" or " is") ..
            " set to Hidden in Edit Mode, and a hidden row can't see your buffs."
    elseif #blocked > 0 then
        lines[#lines + 1] = M.bad .. table.concat(blocked, " and ") .. (#blocked > 1 and " aren't" or " isn't") ..
            " showing: another addon may be hiding " .. (#blocked > 1 and "them." or "it.")
    else
        lines[#lines + 1] = M.ok .. "Its Tracked Buffs row can see your buffs."
    end
    if #todo > 0 then
        lines[#lines + 1] = M.wait .. "Not tracked yet: " .. C.hl .. table.concat(todo, ", ") .. "|r."
    else
        lines[#lines + 1] = M.ok .. "Your procs are tracked."
    end
    local pending = #hidden > 0 or #todo > 0
    local unseen = CDM.Unseen()
    if pending then
        lines[#lines + 1] = "One thing left: reload, and ProcDoc finishes the setup for you."
    elseif #unseen > 0 then
        lines[#lines + 1] = "The Cooldown Manager doesn't list " .. C.hl .. table.concat(unseen, ", ") ..
            "|r, so " .. (#unseen > 1 and "those show" or "that shows") .. " out of combat only."
    elseif #blocked == 0 then
        lines[#lines + 1] = C.good .. "All set.|r Your procs will show in the middle of a fight."
    end
    return lines, pending, false
end

-- Reloads, and comes back to this step afterwards
function Wizard.Reload()
    ProcDocDB.wizardStep = Wizard.step
    local ui = _G.C_UI
    local reload = _G.ReloadUI or (ui and ui.Reload)
    if reload then reload() else Print("type |cff00ffff/reload|r to finish the setup.") end
end

-- Each step: its title, its text, status lines and up to two buttons
Wizard.STEPS = {
    function(C)                                  -- 1) what ProcDoc does
        local names = {}
        for _, proc in ipairs(classProcs) do
            if IsProcEnabled(proc) then names[#names + 1] = proc.buffName end
        end
        local first = {}
        for i = 1, math.min(#names, 8) do first[i] = names[i] end
        local list = table.concat(first, ", ") .. (#names > 8 and (" and " .. (#names - 8) .. " more") or "")
        return {
            title = "Welcome to ProcDoc",
            text = "ProcDoc puts a big alert around your character the moment something procs, so you never have to " ..
                "watch your buff bar for it.\n\n" ..
                (#names > 0 and ("It's already watching these for you: " .. C.hl .. list .. "|r.")
                    or "Nothing is switched on for your class yet: you pick what to watch in step 4.") ..
                "\n\nThis takes about a minute. You can run it again from " .. C.cmd .. "/procdoc|r > Settings > Setup.",
            buttons = #names > 0 and { { "Show me my alerts", function() TestAll(8) end } } or nil,
        }
    end,
    function()                                   -- 2) the Cooldown Manager
        local lines, pending, off = Wizard.Status()
        local buttons
        if off then
            buttons = { { "Turn it on", function() CDM.TurnOn() end } }
        elseif pending then
            buttons = { { "Reload now", Wizard.Reload } }
        end
        return {
            title = "Seeing procs in combat",
            text = (Mirror.box and not G.noMirror)
                and ("In combat the game hides your buffs from addons, so ProcDoc has the game itself draw your buff " ..
                    "alerts there. That works from your first fight, with nothing to set up.\n\nBlizzard's Cooldown " ..
                    "Manager adds one thing: with it, an alert also plays its sound mid-fight.")
                or ("In combat the game hides your buffs from addons. Blizzard's Cooldown Manager can still see them, " ..
                    "so ProcDoc reads your procs from it, and sets it up for you:"),
            lines = lines, buttons = buttons,
        }
    end,
    function(C)                                  -- 3) on screen or not
        return {
            title = "On screen, or out of sight?",
            text = "The Cooldown Manager puts its own rows of icons on your screen. ProcDoc only needs it running, " ..
                "not visible, so you can hide them.\n\nDon't switch it off, and don't set it to Hidden in Edit Mode: " ..
                ((Mirror.box and not G.noMirror) and "your alerts would still show in combat, but without their sound."
                    or "both stop your procs showing in combat."),
            lines = { "Right now its icons are " .. C.hl .. (G.cdmHideBuffs and "hidden" or "on screen") .. "|r.",
                      C.dim .. "Later: Settings > Setup, or /procdoc cdm hide and /procdoc cdm show.|r" },
            buttons = { { "Hide its icons", function() CDM.SetHidden(true) end },
                        { "Keep them on screen", function() CDM.SetHidden(false) end } },
        }
    end,
    function()                                   -- 4) picking and arranging alerts
        return {
            title = "Your alerts",
            text = "Your class procs are ticked already. Every other spell from your Cooldown Manager is in the same " ..
                "list: tick one and it gets an alert too.\n\nTo move an alert, drag it. To resize it, hold Shift and " ..
                "roll the mouse wheel over it. Right-click it for its own settings: image, sound, countdown.",
            buttons = { { "Open my proc list", function() OpenOptions(); SelectView("LIST") end },
                        { unlockMode and "Lock my alerts" or "Arrange my alerts", function() SetUnlocked(not unlockMode) end } },
        }
    end,
    function(C)                                  -- 5) when something doesn't show
        return {
            title = "If a proc doesn't show",
            text = "Type " .. C.cmd .. "/procdoc check|r. It tells you whether the Cooldown Manager is on, whether it can " ..
                "see your buffs, and how each of your procs is seen in combat. It's also what to paste when you report " ..
                "a problem.\n\n" .. C.cmd .. "/procdoc|r opens the options (so does a left-click on the minimap button).\n" ..
                C.cmd .. "/procdoc setup|r runs this again.",
            buttons = { { "Run the check now", function() CDM.Check() end } },
        }
    end,
}

function Wizard.Render()
    local f = Wizard.frame
    if not f then return end
    local spec = Wizard.STEPS[Wizard.step](Wizard.C)
    f.title:SetText(spec.title)
    f.body:SetText(spec.text)
    for i, line in ipairs(f.lines) do line:SetText(spec.lines and spec.lines[i] or "") end
    for i, b in ipairs(f.actions) do
        local def = spec.buttons and spec.buttons[i]
        b.onClick = def and def[2] or nil
        b.text:SetText(def and def[1] or "")
        b:SetShown(def ~= nil)
    end
    f.count:SetText(string.format("Step %d of %d", Wizard.step, #Wizard.STEPS))
    -- a dot per step along the bottom: gold up to this one, which is the big one
    for i, dot in ipairs(f.dots) do
        local size = (i == Wizard.step) and 12 or 8
        dot:SetSize(size, size)
        if i <= Wizard.step then dot:SetVertexColor(1, 0.82, 0, 1) else dot:SetVertexColor(0.5, 0.5, 0.5, 0.6) end
    end
    f.back:SetShown(Wizard.step > 1)
    f.next.text:SetText(Wizard.step < #Wizard.STEPS and "Next" or "Finish")
end

function Wizard.Go(step)
    if step > #Wizard.STEPS then
        Wizard.finished = true                                -- (its own sound, not the one for closing)
        Wizard.frame:Hide()
        Wizard.Sound("IG_QUEST_LIST_COMPLETE")
        return
    end
    Wizard.step = math.max(1, step)
    Wizard.Render()
    Wizard.Sound("IG_QUEST_LIST_SELECT")
    if Wizard.frame.turn then Wizard.frame.turn:Stop(); Wizard.frame.turn:Play() end   -- the new step fades in
end

-- The window: returns it, the frame its text sits on, and whether it's the
-- quest look
function Wizard.Window()
    if HasAtlas("QuestBG-Parchment") then
        local ok, f = pcall(CreateFrame, "Frame", "ProcDocSetupFrame", UIParent, "ButtonFrameTemplate")
        if ok and f then
            f:SetSize(372, 500)
            local title = type(f.TitleContainer) == "table" and f.TitleContainer.TitleText
            if f.SetTitle then f:SetTitle("ProcDoc Setup") elseif title then title:SetText("ProcDoc Setup") end
            local portrait = type(f.PortraitContainer) == "table" and f.PortraitContainer.portrait
            if portrait then portrait:SetTexture(ICON) end
            if type(f.TitleContainer) == "table" then           -- the title bar drags it too
                f.TitleContainer:EnableMouse(true)
                f.TitleContainer:RegisterForDrag("LeftButton")
                f.TitleContainer:SetScript("OnDragStart", function() f:StartMoving() end)
                f.TitleContainer:SetScript("OnDragStop", function() f:StopMovingOrSizing() end)
            end
            -- the parchment, where the quest window has it: just inside the inset
            local page = CreateFrame("Frame", nil, f)
            local inset = type(f.Inset) == "table" and f.Inset
            if inset then
                page:SetPoint("TOPLEFT", inset, "TOPLEFT", 3, -3)
                page:SetPoint("BOTTOMRIGHT", inset, "BOTTOMRIGHT", -3, 3)
                page:SetFrameLevel((inset:GetFrameLevel() or 1) + 1)       -- over the inset's own marble
                if type(inset.Bg) == "table" then inset.Bg:Hide() end
            else
                page:SetPoint("TOPLEFT", 7, -62)
                page:SetPoint("BOTTOMRIGHT", -9, 29)
            end
            local paper = page:CreateTexture(nil, "BACKGROUND")
            paper:SetAtlas("QuestBG-Parchment")
            paper:SetAllPoints()
            f.paper = paper
            return f, page, true
        end
    end
    local f = CreateFrame("Frame", "ProcDocSetupFrame", UIParent, "BackdropTemplate")
    f:SetSize(440, 350)
    f:SetBackdrop(ART.PANEL)                                   -- the classic gold-trimmed dialog
    local shade = f:CreateTexture(nil, "BACKGROUND", nil, 1)
    shade:SetColorTexture(0, 0, 0, 0.55)
    shade:SetPoint("TOPLEFT", 11, -12)
    shade:SetPoint("BOTTOMRIGHT", -12, 11)
    local plate = f:CreateTexture(nil, "ARTWORK")
    plate:SetTexture("Interface\\DialogFrame\\UI-DialogBox-Header")
    plate:SetSize(260, 56)
    plate:SetPoint("TOP", 0, 12)
    FS(f, "GameFontNormal", "ProcDoc Setup"):SetPoint("TOP", plate, "TOP", 0, -14)
    local ok, close = pcall(CreateFrame, "Button", nil, f, "UIPanelCloseButton")
    if ok and close then
        close:SetPoint("TOPRIGHT", -5, -5)
        close:SetScript("OnClick", function() f:Hide() end)
    end
    return f, f, false
end

-- A line of the wizard's text: in the quest look, the quest window's own
-- font where the game has it, in ink, with no shadow
function Wizard.Text(parent, fontObject, color)
    local fs = FS(parent, "GameFontHighlight")
    local font = fontObject and _G[fontObject]
    if type(font) == "table" and fs.SetFontObject then fs:SetFontObject(font) end
    if color then
        fs:SetTextColor(color[1], color[2], color[3])
        fs:SetShadowOffset(0, 0)
    end
    fs:SetJustifyH("LEFT")
    return fs
end

function Wizard.Build()
    local f, page, quest = Wizard.Window()
    Wizard.frame, Wizard.quest = f, quest
    Wizard.C = quest and Wizard.INK.quest or Wizard.INK.dark
    local C = Wizard.C
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    -- beside the game, on the side the options window isn't: the alerts stay in view
    local side = (G.menuSide == "RIGHT") and "LEFT" or "RIGHT"
    local inset = math.floor((UIParent:GetWidth() or 1024) * 0.05)
    f:SetPoint(side, UIParent, side, side == "LEFT" and inset or -inset, 40)
    f:Hide()
    table.insert(UISpecialFrames, "ProcDocSetupFrame")

    -- the step itself, on a frame of its own so a new step can fade in
    local content = CreateFrame("Frame", nil, page)
    content:SetAllPoints()
    local X, TOP, W = 26, -36, 388
    if quest then X, TOP, W = 18, -16, 320 end
    f.title = quest and Wizard.Text(content, "QuestTitleFont", C.title) or FS(content, "GameFontNormalLarge")
    f.title:SetPoint("TOPLEFT", X, TOP)
    f.title:SetWidth(W)
    f.title:SetJustifyH("LEFT")
    local rule = content:CreateTexture(nil, "ARTWORK")          -- the divider under a heading
    if quest then
        rule:SetTexture("Interface\\QuestFrame\\UI-HorizontalBreak")
        rule:SetSize(256, 16)
        rule:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", -4, -2)
    else
        rule:SetColorTexture(1, 0.82, 0, 0.3)
        rule:SetSize(W, 1)
        rule:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -6)
    end
    f.body = Wizard.Text(content, quest and "QuestFont" or nil, C.text)
    f.body:SetPoint("TOPLEFT", rule, "BOTTOMLEFT", quest and 4 or 0, quest and -4 or -9)
    f.body:SetWidth(W)
    f.body:SetSpacing(2)
    f.lines = {}
    local above = f.body
    for i = 1, 5 do
        local line = Wizard.Text(content, quest and "QuestFont" or nil, C.text)
        line:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, i == 1 and -12 or -6)
        line:SetWidth(W)
        f.lines[i], above = line, line
    end
    f.actions = {}
    local bw = math.floor((W - 8) / 2)
    for i = 1, 2 do
        local b = CreateFlatButton(content, "", bw, 24, function(self)
            if self.onClick then self.onClick() end
            Wizard.Render()
        end)
        b:SetPoint("BOTTOMLEFT", X + (i - 1) * (bw + 8), quest and 14 or 56)
        f.actions[i] = b
    end
    f.count = quest and Wizard.Text(content, "QuestFontNormalSmall", C.text) or FS(content, "GameFontDisableSmall")
    if quest then f.count:SetPoint("BOTTOMRIGHT", -14, 46) else f.count:SetPoint("TOPRIGHT", -30, -40) end

    -- along the bottom: Back, a dot per step, Next (the quest window's button bar)
    f.back = CreateFlatButton(f, "Back", 84, 22, function() Wizard.Go(Wizard.step - 1) end)
    f.back:SetPoint("BOTTOMLEFT", quest and 6 or 26, quest and 4 or 20)
    f.next = CreateFlatButton(f, "Next", 84, 22, function() Wizard.Go(Wizard.step + 1) end)
    f.next:SetPoint("BOTTOMRIGHT", quest and -6 or -26, quest and 4 or 20)
    f.dots = {}
    local n = #Wizard.STEPS
    local row = CreateFrame("Frame", nil, f)                    -- (a frame of their own: over the window's border art)
    row:SetSize(n * 18, 14)
    row:SetPoint("BOTTOM", f, "BOTTOM", 0, quest and 8 or 24)
    row:SetFrameLevel((f:GetFrameLevel() or 1) + 5)
    for i = 1, n do
        local dot = row:CreateTexture(nil, "OVERLAY")
        dot:SetTexture(Pips.TEX)
        dot:SetPoint("CENTER", row, "CENTER", (i - (n + 1) / 2) * 18, 0)
        f.dots[i] = dot
    end

    -- it fades in, and so does each new step
    local intro = f.CreateAnimationGroup and f:CreateAnimationGroup()
    if intro then
        local fade = intro:CreateAnimation("Alpha")
        fade:SetFromAlpha(0); fade:SetToAlpha(1); fade:SetDuration(0.25); fade:SetSmoothing("OUT")
    end
    local turn = content.CreateAnimationGroup and content:CreateAnimationGroup()
    if turn then
        local fade = turn:CreateAnimation("Alpha")
        fade:SetFromAlpha(0); fade:SetToAlpha(1); fade:SetDuration(0.2); fade:SetSmoothing("OUT")
        f.turn = turn
    end
    f:SetScript("OnShow", function()
        Wizard.finished = nil
        Wizard.Sound("IG_QUEST_LIST_OPEN")
        if intro then intro:Play() end
    end)
    f:SetScript("OnHide", function()
        if not Wizard.finished then Wizard.Sound("IG_QUEST_LIST_CLOSE") end
    end)
    -- (the status in step 2 changes while the game is still loading its lists)
    f:SetScript("OnUpdate", function(self, dt)
        self.since = (self.since or 0) + dt
        if self.since >= 1 then
            self.since = 0
            if self:IsShown() then Wizard.Render() end
        end
    end)
end

function Wizard.Show(step)
    if not initialized then return end
    if not Wizard.frame then Wizard.Build() end
    ProcDocDB.wizardSeen, ProcDocDB.wizardStep = true, nil
    Wizard.step = math.max(1, math.min(#Wizard.STEPS, tonumber(step) or 1))
    Wizard.Render()
    Wizard.frame:Show()
    Wizard.frame:Raise()
end

-- The first time ProcDoc runs, and after a reload the wizard asked for (not
-- in the middle of a fight)
function Wizard.Auto()
    if not initialized then return end
    if ProcDocDB.wizardSeen and not ProcDocDB.wizardStep then return end
    if InCombatLockdown and InCombatLockdown() then
        C_Timer.After(5, GuardedHandler(Wizard.Auto))
        return
    end
    Wizard.Show(ProcDocDB.wizardStep or 1)
end

OpenOptions = function(selectKey)
    if not initialized then return end
    if not optionsFrame then BuildOptionsFrame() end
    ApplyPanelGeometry()
    optionsFrame:Show()
    if selectKey == "GENERAL" then
        SelectView("GENERAL")
    elseif selectKey and procByKey[selectKey] then
        SelectView("PROC", selectKey)
    else
        SelectView(currentView)
    end
    RefreshOptions()
end

ToggleOptions = function()
    if optionsFrame and optionsFrame:IsShown() then
        optionsFrame:Hide()
    else
        OpenOptions()
    end
end

end -- sections 12-13
BuildOptionsModule()

-- Addon compartment (minimap addon menu) / TOC hook
function ProcDoc_OnAddonCompartmentClick()
    ToggleOptions()
end

-- 14) Slash command, Settings panel entry and initialization
local function PrintBuffs()
    Print("current buffs (name - spell ID - stacks):")
    local locked = 0
    for i = 1, 255 do                                  -- (past 40: CheckProcs)
        local exists, name, _, count, _, _, spellId = GetPlayerBuff(i)
        if not exists and (name ~= true or i > 40) then break end
        if not exists then
            locked = locked + 1
        else
            local n = Readable(name) and name or "<hidden>"
            local id = Readable(spellId) and tostring(spellId) or "?"
            local c = Readable(count) and tostring(count) or "?"
            local proc = Predict.BuffProc(Readable(spellId) and spellId or nil, Readable(name) and name or nil)
            DEFAULT_CHAT_FRAME:AddMessage(string.format("  %s - %s - %s%s", n, id, c, proc and "  |cff00ff96(tracked)|r" or ""))
        end
    end
    if locked > 0 then
        Print(locked .. " buff(s) are hidden by the game right now (it does this in combat).")
        local names = {}
        for name in pairs(recentBuffs) do names[#names + 1] = name end
        if #names > 0 then
            table.sort(names, function(x, y) return recentBuffs[x].t > recentBuffs[y].t end)
            Print("buffs seen earlier this session:")
            for i = 1, math.min(#names, 15) do
                local id = recentBuffs[names[i]].id
                DEFAULT_CHAT_FRAME:AddMessage(string.format("  %s - %s", names[i], id and tostring(id) or "?"))
            end
        end
    end
end

SLASH_PROCDOC1 = "/procdoc"
SLASH_PROCDOC2 = "/pd"
SlashCmdList["PROCDOC"] = function(msg)
    local cmd = (msg or ""):lower():match("^%s*(%S*)")
    if cmd == "unlock" or cmd == "move" then
        SetUnlocked(true)
    elseif cmd == "lock" then
        SetUnlocked(false)
    elseif cmd == "test" or cmd == "preview" then
        TestAll(30)
    elseif cmd == "hide" then
        StopTests()
    elseif cmd == "buffs" then
        PrintBuffs()
    elseif cmd == "cdm" then
        local sub = (msg or ""):lower():match("^%s*%S+%s+(%S+)")
        if sub == "on" then
            CDM.TurnOn()
        elseif sub == "hide" or sub == "show" then
            CDM.SetHidden(sub == "hide")
        else
            CDM.Report()
        end
    elseif cmd == "check" then
        CDM.Check()
    elseif cmd == "mirror" then
        Mirror.Toggle()
    elseif cmd == "setup" or cmd == "wizard" or cmd == "tutorial" then
        CDM.Wizard.Show(1)
    elseif cmd == "stacktest" then
        local want = (msg or ""):lower():match("^%s*%S+%s+(.-)%s*$")
        local pick
        for _, proc in ipairs(classProcs) do
            if not proc.isAction then
                if want and want ~= "" then
                    if proc.buffName:lower():find(want, 1, true) then pick = proc break end
                elseif not pick then
                    pick = proc
                end
            end
        end
        if pick and RunStackTest(pick) then
            Print("stack test on |cffffd100" .. pick.buffName .. "|r: 1 to 5 stacks, down to 3, then it ends.")
        elseif want and want ~= "" then
            Print("no buff proc named \"" .. want .. "\" in your list.")
        else
            Print("no buff procs to test yet. Add one in the options (Procs tab, Add a proc).")
        end
    elseif cmd == "trace" then
        local sub = (msg or ""):lower():match("^%s*%S+%s+(%S+)")
        if sub == "show" then
            local log = ProcDocDB.trace or {}
            Print("last trace lines:")
            for i = math.max(1, #log - 24), #log do DEFAULT_CHAT_FRAME:AddMessage("  " .. log[i]) end
        elseif sub == "echo" then
            G.traceEcho = not G.traceEcho
            Print("trace echo " .. (G.traceEcho and "on (lines also print in chat)." or "off."))
        elseif G.trace then
            G.trace = false
            Print("trace OFF. The log stays in your saved settings until you start a new one.")
        else
            ProcDocDB.trace = {}
            G.trace = true
            traceState.last = nil
            Trace("trace start: v%s, %s, TOC %s, C_Secrets=%s, BySpellName=%s, ByInstanceID=%s, UNIT_COMBAT hooked",
                VERSION, playerClass or "?", tostring(TOC), tostring(C_Secrets ~= nil),
                tostring(C_UnitAuras ~= nil and C_UnitAuras.GetAuraDataBySpellName ~= nil),
                tostring(C_UnitAuras ~= nil and C_UnitAuras.GetAuraDataByAuraInstanceID ~= nil))
            for _, proc in ipairs(classProcs) do
                local ids = {}
                for _, id in ipairs(proc.spellIDs or {}) do ids[#ids + 1] = tostring(id) end
                for id in pairs(proc.learnedIDs or {}) do ids[#ids + 1] = id .. "(learned)" end
                Trace("tracking %s [%s] ids: %s", proc.key, proc.isAction and "reaction" or "buff",
                    #ids > 0 and table.concat(ids, " ") or (proc.spellID and tostring(proc.spellID)) or "name only")
            end
            CheckProcs()
            CheckAllActionProcs()
            Print("trace ON. Play until a proc is missed, then type |cff00ffff/reload|r so the log is saved. "
                .. "|cff00ffff/procdoc trace show|r prints the latest lines, |cff00ffff/procdoc trace|r again stops it.")
        end
    elseif cmd == "debug" then
        debugOverlays = not debugOverlays
        Print("overlay debug " .. (debugOverlays and "on: Blizzard proc events will be printed." or "off."))
        if ProcDoc_LastError then Print("last skipped error: " .. ProcDoc_LastError) end
    elseif cmd == "minimap" then
        SetMinimapButtonShown(G.minimapHide)
        Print("minimap button " .. (G.minimapHide and "hidden." or "shown."))
    elseif cmd == "help" then
        Print("commands: |cff00ffff/procdoc|r (options), setup (the setup wizard), unlock, lock, test, hide, stacktest [name], minimap, buffs, cdm [hide | show], check, trace, debug")
    else
        ToggleOptions()
    end
end

local function RegisterSettingsPanel()
    local panel = CreateFrame("Frame")
    panel.name = "ProcDoc"
    local t = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    t:SetText("ProcDoc")
    t:SetPoint("TOPLEFT", 16, -16)
    local d = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    d:SetText("Pulsing proc alerts. All options live in ProcDoc's own window.")
    d:SetPoint("TOPLEFT", t, "BOTTOMLEFT", 0, -8)
    local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    b:SetSize(160, 26)
    b:SetPoint("TOPLEFT", d, "BOTTOMLEFT", 0, -14)
    b:SetText("Open ProcDoc")
    b:SetScript("OnClick", function()
        if _G.SettingsPanel and _G.SettingsPanel:IsShown() then HideUIPanel(_G.SettingsPanel) end
        if _G.InterfaceOptionsFrame and _G.InterfaceOptionsFrame:IsShown() then HideUIPanel(_G.InterfaceOptionsFrame) end
        OpenOptions()
    end)
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, "ProcDoc")
        Settings.RegisterAddOnCategory(category)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end
end

Initialize = function()
    local _, cls = UnitClass("player")
    playerClass = cls
    ComputeAccent()
    ProcDoc:ApplyCenter()                     -- the saved centre point
    BuildClassProcs()
    MigrateLegacySettings()
    -- Saved images that aren't in img\ any more (renamed or removed) fall back to
    -- the proc's default. Images typed into the picker's custom box are the
    -- player's own files (imageCustom) and are always kept.
    local imgPrefix = IMG:lower()
    for _, cls in pairs(ProcDocDB.procSettings) do
        for _, ps in pairs(cls) do
            if type(ps.image) == "string" and not ps.imageCustom then
                local img = ps.image:lower()
                if img:sub(1, #imgPrefix) == imgPrefix and not IMAGE_SIZE[img] then ps.image = nil end
            end
        end
    end
    -- Sizes used to be relative to UI units; 1.00x now means real pixel size.
    -- Convert sizes players already chose so their alerts look the same.
    if not G.sizeModel or G.sizeModel < 2 then
        local pf = PixelFactor()
        for _, cls in pairs(ProcDocDB.procSettings) do
            for _, ps in pairs(cls) do
                if ps.scale then ps.scale = RoundTo(math.min(4, math.max(0.25, ps.scale / pf)), 0.01) end
            end
        end
        G.sizeModel = 2
    end
    ApplyBlizzardOverlaySetting()
    pcall(RegisterSettingsPanel)
    if not G.minimapHide then pcall(CreateMinimapButton) end
    initialized = true
    RebuildActionSlots()
    CheckProcs()
    CheckAllActionProcs()
    DEFAULT_CHAT_FRAME:AddMessage("|cff00ff96ProcDoc|r loaded. Tracking " .. #classProcs .. (#classProcs == 1 and " proc" or " procs") .. " for |c" .. classColor ..
        (UnitClass("player") or "?") .. "|r. Type |cff00ffff/procdoc|r for options.")
end
