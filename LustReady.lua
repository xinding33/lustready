-- LustReady: plays a sound and flashes "LUST READY" the moment your
-- Bloodlust/Heroism lockout debuff falls off.
--
-- Midnight (12.x) restrictions: in combat, aura fields can be secret values.
-- We only ever test whether GetPlayerAuraBySpellID returned an aura for one of
-- the lockout IDs below (these IDs are readable mid-fight; EllesmereUI relies
-- on the same probe). We never read a field off the aura.

local LOCKOUT_DEBUFFS = {
    57723,  -- Exhaustion (Heroism)
    57724,  -- Sated (Bloodlust)
    80354,  -- Temporal Displacement (Time Warp)
    95809,  -- Insanity (Ancient Hysteria)
    160455, -- Fatigued (Netherwinds)
    264689, -- Fatigued (Primal Rage)
    390435, -- Exhaustion (Fury of the Aspects)
}

local LUST_SPELLS = {
    2825,   -- Bloodlust
    32182,  -- Heroism
    80353,  -- Time Warp
    390386, -- Fury of the Aspects
    272678, -- Primal Rage (hunter pet)
}

local CUSTOM_SOUND = "Interface\\AddOns\\LustReady\\lust.ogg"
local SOUND_NAMES = { "Raid Warning", "Ready Check", "Alarm Clock", "Custom (lust.ogg)", "Bell Ring" }
-- Bell Ring is the Cooldown Manager alert sound (Blizzard_CooldownViewer,
-- Enum.CooldownViewerSound.InstrumentsBellRing).
local BELL_RING_KIT = 316493
local NUM_SOUNDS = #SOUND_NAMES
local ALERT_TEXT = "LUST READY"
local ZONE_GUARD = 2      -- seconds to ignore "unlocked" readings after a loading screen
local TICK = 1            -- safety-net poll interval while a lockout is up
local GCD_MAX = 1.5       -- cooldowns this short are the global cooldown, not lust

local DEFAULTS = { enabled = true, sound = 1, showText = true, instanceOnly = false }

local db
local wasLocked = false    -- last confirmed lockout state
local pending = false      -- lockout ended, alert owed (waiting on the lust cooldown)
local needBaseline = true  -- next definite reading is a silent baseline (login / reload)
local zoneGuardUntil = 0
local ticker

local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v) == true
end

local function Print(msg)
    print("|cffff7d0aLustReady|r: " .. msg)
end

---------------------------------------------------------------------------
-- Detection
---------------------------------------------------------------------------

-- true if the game says this aura is hidden from addons right now, in which
-- case a nil from GetPlayerAuraBySpellID does not prove the debuff is gone.
local function AuraMayBeHidden(id)
    if not (C_Secrets and C_Secrets.ShouldSpellAuraBeSecret) then return false end
    local ok, secret = pcall(C_Secrets.ShouldSpellAuraBeSecret, id)
    if not ok then return false end
    if IsSecret(secret) then return true end
    return secret == true
end

-- Returns true (locked), false (not locked) or nil (cannot tell right now).
local function ReadLockState()
    if not (C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID) then return nil end
    local unsure = false
    for i = 1, #LOCKOUT_DEBUFFS do
        local id = LOCKOUT_DEBUFFS[i]
        local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, id)
        if not ok or IsSecret(aura) then
            unsure = true
        elseif aura ~= nil then
            return true
        elseif AuraMayBeHidden(id) then
            unsure = true
        end
    end
    if unsure then return nil end
    return false
end

local function SpellKnown(id)
    local SB = C_SpellBook
    if SB then
        if SB.IsSpellKnown then
            local ok, known = pcall(SB.IsSpellKnown, id)
            if ok and known == true then return true end
            if Enum and Enum.SpellBookSpellBank then
                ok, known = pcall(SB.IsSpellKnown, id, Enum.SpellBookSpellBank.Pet)
                if ok and known == true then return true end
            end
        end
        if SB.IsSpellInSpellBook and Enum and Enum.SpellBookSpellBank then
            local ok, known = pcall(SB.IsSpellInSpellBook, id, Enum.SpellBookSpellBank.Player, false)
            if ok and known == true then return true end
            ok, known = pcall(SB.IsSpellInSpellBook, id, Enum.SpellBookSpellBank.Pet, false)
            if ok and known == true then return true end
        end
    end
    if IsPlayerSpell then
        local ok, known = pcall(IsPlayerSpell, id)
        if ok and known == true then return true end
    end
    return false
end

-- The first lust spell this character knows, or nil.
local function KnownLustSpell()
    for i = 1, #LUST_SPELLS do
        if SpellKnown(LUST_SPELLS[i]) then return LUST_SPELLS[i] end
    end
    return nil
end

-- Seconds left on the lust spell's own cooldown. 0 when it is ready, when
-- only the GCD is running, or when the values are secret (check skipped).
local function LustCooldownRemaining(spellID)
    if not (C_Spell and C_Spell.GetSpellCooldown) then return 0 end
    local ok, info = pcall(C_Spell.GetSpellCooldown, spellID)
    if not ok or info == nil or IsSecret(info) then return 0 end
    local start, duration = info.startTime, info.duration
    if IsSecret(start) or IsSecret(duration) then return 0 end
    if type(start) ~= "number" or type(duration) ~= "number" then return 0 end
    if start <= 0 or duration <= GCD_MAX then return 0 end
    local remaining = start + duration - GetTime()
    return remaining > 0 and remaining or 0
end

---------------------------------------------------------------------------
-- Alert
---------------------------------------------------------------------------

local function PlayAlertSound()
    local choice = db and db.sound or 1
    if choice == 4 then
        local willPlay = PlaySoundFile(CUSTOM_SOUND, "Master")
        if willPlay then return end
        Print("lust.ogg not found in the LustReady folder, playing Raid Warning instead.")
        choice = 1
    end
    local kit
    if choice == 2 then
        kit = SOUNDKIT.READY_CHECK
    elseif choice == 3 then
        kit = SOUNDKIT.ALARM_CLOCK_WARNING_3 or 12889
    elseif choice == 5 then
        kit = BELL_RING_KIT
    else
        kit = SOUNDKIT.RAID_WARNING
    end
    local willPlay = PlaySound(kit, "Master")
    if not willPlay and kit ~= SOUNDKIT.RAID_WARNING then
        PlaySound(SOUNDKIT.RAID_WARNING, "Master")
    end
end

-- RaidWarningUtil.AddMessage is the 12.x API; RaidNotice_AddMessage only
-- exists while the loadDeprecationFallbacks CVar is on. pcall because the
-- shared raid-warning layout can trip over a secret line count when a real
-- raid warning is already on screen in combat; the sound has played by then.
local function ShowAlertText()
    if not (db and db.showText) then return end
    local color = ChatTypeInfo and ChatTypeInfo.RAID_WARNING
    local ok = false
    if RaidWarningUtil and RaidWarningUtil.AddMessage then
        ok = pcall(RaidWarningUtil.AddMessage, ALERT_TEXT, color)
    elseif RaidNotice_AddMessage and RaidWarningFrame then
        ok = pcall(RaidNotice_AddMessage, RaidWarningFrame, ALERT_TEXT, color)
    end
    if not ok then Print(ALERT_TEXT) end
end

local function FireAlert()
    PlayAlertSound()
    ShowAlertText()
end

-- Only called right after a fresh, confirmed "not locked" reading outside the
-- zone guard. Applies the filters, then alerts now, or leaves the alert
-- pending while the lust spell's own cooldown runs (the lockout can end early,
-- e.g. after a wipe). The ticker re-checks a pending alert every second, so a
-- cooldown that gets shortened or reset is picked up too.
local function TryAlert()
    if not db.enabled or (db.instanceOnly and not IsInInstance()) then
        pending = false
        return
    end
    local spell = KnownLustSpell()
    if not spell then pending = false; return end
    if LustCooldownRemaining(spell) > 0 then return end
    pending = false
    FireAlert()
end

---------------------------------------------------------------------------
-- State machine
---------------------------------------------------------------------------

local Evaluate

local function UpdateTicker(keepPolling)
    if keepPolling then
        if not ticker then ticker = C_Timer.NewTicker(TICK, function() Evaluate() end) end
    elseif ticker then
        ticker:Cancel(); ticker = nil
    end
end

function Evaluate()
    if not db then return end
    local locked = ReadLockState()

    if locked == nil then
        -- Cannot tell (aura hidden): keep the last state. Poll only if there
        -- is something to resolve; an unlocked character waits for UNIT_AURA.
        UpdateTicker(wasLocked or pending or needBaseline)
        return
    end

    if needBaseline then
        -- Silent baseline (login / reload): record the state, never alert.
        needBaseline = false
        wasLocked = locked
        pending = false
        UpdateTicker(locked)
        return
    end

    if locked then
        wasLocked = true
        pending = false
        UpdateTicker(true)
        return
    end

    -- Confirmed not locked.
    if (wasLocked or pending) and GetTime() < zoneGuardUntil then
        -- Aura list may still be settling after a loading screen.
        UpdateTicker(true)
        return
    end
    if wasLocked then
        wasLocked = false
        pending = true
    end
    if pending then TryAlert() end
    UpdateTicker(pending)
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterUnitEvent("UNIT_AURA", "player")

frame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        LustReadyDB = LustReadyDB or {}
        db = LustReadyDB
        for k, v in pairs(DEFAULTS) do
            if db[k] == nil then db[k] = v end
        end
        if type(db.sound) ~= "number" or db.sound < 1 or db.sound > NUM_SOUNDS then db.sound = 1 end
        needBaseline = true
        Evaluate()
    elseif event == "PLAYER_ENTERING_WORLD" then
        if not db then return end
        local isInitialLogin, isReloadingUi = ...
        if isInitialLogin or isReloadingUi then needBaseline = true end
        zoneGuardUntil = GetTime() + ZONE_GUARD
        Evaluate()
        C_Timer.After(ZONE_GUARD + 0.1, Evaluate)
    else -- UNIT_AURA (player only)
        Evaluate()
    end
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local function OnOff(v) return v and "on" or "off" end

local function PrintStatus()
    local locked = ReadLockState()
    local lockText = locked == nil and "unknown (aura hidden)" or (locked and "locked" or "not locked")
    local spell = KnownLustSpell()
    local spellText = "none (alerts suppressed)"
    if spell then
        spellText = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spell)) or tostring(spell)
        local rem = LustCooldownRemaining(spell)
        if rem > 0 then spellText = spellText .. string.format(" (on cooldown, %ds)", math.ceil(rem)) end
    end
    Print(string.format("addon %s, sound %d (%s), text %s, instance-only %s",
        OnOff(db.enabled), db.sound, SOUND_NAMES[db.sound], OnOff(db.showText), OnOff(db.instanceOnly)))
    Print("lockout: " .. lockText .. ", lust spell: " .. spellText
        .. (pending and ", alert waiting for lust cooldown" or ""))
end

local function PrintHelp()
    Print("/lready test | on | off | sound 1-" .. NUM_SOUNDS .. " | text on|off | instance on|off | status")
    Print("sounds: 1 Raid Warning, 2 Ready Check, 3 Alarm Clock, 4 Custom (lust.ogg), 5 Bell Ring")
end

SLASH_LUSTREADY1 = "/lustready"
SLASH_LUSTREADY2 = "/lready"
SlashCmdList.LUSTREADY = function(msg)
    if not db then return end
    local cmd, arg = strtrim(msg or ""):lower():match("^(%S*)%s*(.-)$")
    local bare = arg == ""
    if cmd == "test" and bare then
        FireAlert()
    elseif cmd == "on" and bare then
        db.enabled = true; Print("enabled")
    elseif cmd == "off" and bare then
        db.enabled = false; pending = false; Print("disabled")
    elseif cmd == "sound" then
        local n = tonumber(arg)
        if n and n >= 1 and n <= NUM_SOUNDS and n == math.floor(n) then
            db.sound = n
            Print("sound " .. n .. " (" .. SOUND_NAMES[n] .. ")")
            PlayAlertSound()
        else
            Print("usage: /lready sound 1-" .. NUM_SOUNDS)
        end
    elseif cmd == "text" and (arg == "on" or arg == "off") then
        db.showText = arg == "on"; Print("text " .. arg)
    elseif cmd == "instance" and (arg == "on" or arg == "off") then
        db.instanceOnly = arg == "on"; Print("instance-only " .. arg)
    elseif cmd == "status" and bare then
        PrintStatus()
    else
        PrintHelp()
    end
end
