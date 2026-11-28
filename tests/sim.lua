-- Offline simulation of the WoW API for LustReady. Run: lua tests/sim.lua
-- Not loaded by the game (not listed in the TOC).

local ADDON_FILE = arg and arg[1] or "LustReady.lua"

local function newWorld()
    local W = { now = 1000, timers = {}, auras = {}, hidden = {}, known = { [2825] = true },
                cd = nil, secretCd = false, inInstance = true, badKits = {}, sounds = {}, texts = {}, prints = {} }
    local env = setmetatable({}, { __index = _G })
    env._G = env
    env.print = function(m) W.prints[#W.prints + 1] = m end
    env.strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
    env.GetTime = function() return W.now end
    env.IsInInstance = function() return W.inInstance end
    env.SOUNDKIT = { RAID_WARNING = 8959, READY_CHECK = 8960, ALARM_CLOCK_WARNING_3 = 12889 }
    env.PlaySound = function(kit, ch) W.sounds[#W.sounds + 1] = kit; return not W.badKits[kit] end
    env.ChatTypeInfo = { RAID_WARNING = {} }
    env.RaidWarningFrame = {}
    env.RaidNotice_AddMessage = function(_, text) W.texts[#W.texts + 1] = "legacy:" .. text end
    env.RaidWarningUtil = { AddMessage = function(text) W.texts[#W.texts + 1] = text end }
    env.Enum = { SpellBookSpellBank = { Player = 0, Pet = 1 } }
    env.C_SpellBook = { IsSpellKnown = function(id, bank) return W.known[id] == true and (bank or 0) == 0 end }
    env.C_UnitAuras = { GetPlayerAuraBySpellID = function(id)
        if W.hidden[id] then return nil end
        if W.auras[id] then return { spellId = id } end
        return nil
    end }
    env.C_Secrets = { ShouldSpellAuraBeSecret = function(id) return W.hidden[id] == true end }
    env.C_Spell = {
        GetSpellName = function(id) return "Spell" .. id end,
        GetSpellCooldown = function(id)
            if W.secretCd then return { startTime = "SECRET", duration = "SECRET" } end
            if W.cd then return { startTime = W.cd.start, duration = W.cd.duration } end
            return { startTime = 0, duration = 0 }
        end,
    }
    env.issecretvalue = function(v) return v == "SECRET" end
    local function addTimer(delay, fn, rep)
        local t = { at = W.now + delay, fn = fn, rep = rep, cancelled = false }
        function t:Cancel() self.cancelled = true end
        W.timers[#W.timers + 1] = t
        return t
    end
    env.C_Timer = {
        After = function(d, fn) addTimer(d, fn) end,
        NewTimer = function(d, fn) return addTimer(d, fn) end,
        NewTicker = function(d, fn) return addTimer(d, fn, d) end,
    }
    env.SlashCmdList = {}
    env.CreateFrame = function()
        local f = { events = {} }
        function f:RegisterEvent(e) self.events[e] = true end
        function f:RegisterUnitEvent(e) self.events[e] = true end
        function f:SetScript(_, fn) self.handler = fn end
        W.frame = f
        return f
    end
    W.env = env

    function W.load()
        local chunk
        if setfenv then -- Lua 5.1 (the game's version) ignores loadfile's env argument
            chunk = assert(loadfile(ADDON_FILE)); setfenv(chunk, env)
        else
            chunk = assert(loadfile(ADDON_FILE, "t", env))
        end
        chunk("LustReady", {})
    end
    function W.fire(event, ...) W.frame.handler(W.frame, event, ...) end
    function W.advance(sec)
        local target = W.now + sec
        while true do
            local nextT
            for _, t in ipairs(W.timers) do
                if not t.cancelled and t.at <= target and (not nextT or t.at < nextT.at) then nextT = t end
            end
            if not nextT then break end
            W.now = nextT.at
            if nextT.rep then nextT.at = W.now + nextT.rep else nextT.cancelled = true end
            nextT.fn()
        end
        W.now = target
    end
    function W.activeTickers()
        local n = 0
        for _, t in ipairs(W.timers) do if t.rep and not t.cancelled then n = n + 1 end end
        return n
    end
    function W.slash(msg) env.SlashCmdList.LUSTREADY(msg) end
    function W.login() W.load(); W.fire("PLAYER_LOGIN"); W.fire("PLAYER_ENTERING_WORLD", true, false); W.advance(3) end
    return W
end

local results, failed = {}, 0
local function scenario(name, fn)
    local W = newWorld()
    local ok, err = pcall(fn, W)
    if not ok then failed = failed + 1 end
    results[#results + 1] = (ok and "PASS  " or "FAIL  ") .. name .. (ok and "" or ("\n      " .. tostring(err)))
end
local function eq(a, b, what) if a ~= b then error(what .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2) end end

scenario("1. lockout falls off -> one alert (sound + text)", function(W)
    W.login()
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    eq(W.activeTickers(), 1, "ticker while locked")
    W.advance(590)
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 1, "sounds"); eq(W.sounds[1], 316493, "bell ring default"); eq(W.texts[1], "LUST READY", "text")
    W.fire("UNIT_AURA", "player"); W.advance(10)
    eq(#W.sounds, 1, "only once"); eq(W.activeTickers(), 0, "ticker stops")
end)

scenario("2. locked at login -> no alert at login, alert when it ends", function(W)
    W.auras[57723] = true
    W.login()
    eq(#W.sounds, 0, "no login alert")
    W.auras[57723] = nil
    W.advance(1.5) -- missed UNIT_AURA: ticker catches it
    eq(#W.sounds, 1, "ticker safety net alert")
end)

scenario("3. not locked at login / reload -> never alerts", function(W)
    W.login(); W.fire("UNIT_AURA", "player"); W.advance(30)
    eq(#W.sounds, 0, "no alert"); eq(W.activeTickers(), 0, "no ticker")
end)

scenario("4. no lust spell known -> silent", function(W)
    W.known = {}
    W.login()
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 0, "silent")
end)

scenario("5. lockout cleared early (wipe) while lust on cooldown -> alert at cooldown end", function(W)
    W.login()
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.cd = { start = W.now, duration = 300 }
    W.advance(60)
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 0, "wait for cooldown")
    W.advance(239); eq(#W.sounds, 0, "still waiting")
    W.advance(2); eq(#W.sounds, 1, "alert after cooldown")
end)

scenario("6. secret cooldown values -> skip check, alert immediately", function(W)
    W.login()
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.secretCd = true
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 1, "immediate")
end)

scenario("7. aura hidden by secrets -> no false alert, alert once readable", function(W)
    W.login()
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.hidden[57724] = true; W.fire("UNIT_AURA", "player"); W.advance(5)
    eq(#W.sounds, 0, "no false alert while hidden")
    W.hidden[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 0, "still locked once readable")
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 1, "real alert")
end)

scenario("8. aura briefly missing during a loading screen -> no false alert", function(W)
    W.login()
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.auras[57724] = nil
    W.fire("PLAYER_ENTERING_WORLD"); W.fire("UNIT_AURA", "player")
    W.advance(0.5); W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.advance(5)
    eq(#W.sounds, 0, "no false alert")
end)

scenario("9. lockout ends during a loading screen -> alert after zone guard", function(W)
    W.login()
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.auras[57724] = nil; W.fire("PLAYER_ENTERING_WORLD")
    eq(#W.sounds, 0, "guarded")
    W.advance(3); eq(#W.sounds, 1, "alert after guard")
end)

scenario("10. instance-only filter and /lready off", function(W)
    W.login()
    W.slash("instance on"); W.inInstance = false
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 0, "outside instance silent")
    W.inInstance = true; W.slash("off")
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 0, "disabled silent")
end)

scenario("11. slash commands: sound, text, test, status, bad input", function(W)
    W.login()
    W.slash("sound 2"); eq(W.env.LustReadyDB.sound, 2, "sound saved"); eq(W.sounds[#W.sounds], 8960, "preview ready check")
    W.slash("sound 3"); eq(W.sounds[#W.sounds], 12889, "alarm clock")
    W.slash("sound 1"); eq(W.sounds[#W.sounds], 8959, "raid warning")
    W.slash("sound 4"); eq(W.sounds[#W.sounds], 316493, "bell ring")
    W.badKits[316493] = true; W.slash("test")
    eq(W.sounds[#W.sounds - 1], 316493, "tried bell ring"); eq(W.sounds[#W.sounds], 8959, "fallback raid warning")
    W.badKits = {}; W.texts = {}
    W.slash("sound 5"); eq(W.env.LustReadyDB.sound, 4, "bad sound rejected")
    W.slash("text off"); W.slash("test"); eq(#W.texts, 0, "text off")
    W.slash("text on"); W.slash("test"); eq(#W.texts, 1, "text on")
    W.slash("status"); W.slash(""); W.slash("  STATUS  ")
    W.slash("off now"); eq(W.env.LustReadyDB.enabled, true, "trailing input rejected")
    local n = #W.sounds; W.slash("test typo"); eq(#W.sounds, n, "test with junk rejected")
end)

scenario("12. Primal Rage known only via pet spellbook", function(W)
    W.known = {}
    W.env.C_SpellBook.IsSpellKnown = function(id, bank) return id == 272678 and bank == 1 end
    W.login()
    W.auras[264689] = true; W.fire("UNIT_AURA", "player")
    W.auras[264689] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 1, "hunter alert")
end)

scenario("13. pending cooldown + new hidden lockout -> no alert while locked", function(W)
    W.login()
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.cd = { start = W.now, duration = 300 }
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    W.advance(10)
    W.auras[57723] = true; W.hidden[57723] = true; W.fire("UNIT_AURA", "player")
    W.advance(400)
    eq(#W.sounds, 0, "no alert while hidden lockout is up")
    W.hidden[57723] = nil; W.fire("UNIT_AURA", "player"); W.advance(5)
    eq(#W.sounds, 0, "locked once readable")
    W.auras[57723] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 1, "alert when the new lockout ends")
end)

scenario("14. text uses RaidWarningUtil; legacy fallback; chat if neither", function(W)
    W.login(); W.slash("test"); eq(W.texts[1], "LUST READY", "modern API")
    W.env.RaidWarningUtil = nil; W.slash("test"); eq(W.texts[2], "legacy:LUST READY", "legacy API")
    W.env.RaidNotice_AddMessage = nil; W.slash("test"); eq(#W.texts, 2, "no frame API")
    eq(W.prints[#W.prints]:find("LUST READY", 1, true) ~= nil, true, "chat fallback")
end)

scenario("15. lockout clears during /reload -> silent baseline", function(W)
    W.auras[57724] = true
    W.load(); W.fire("PLAYER_LOGIN")
    W.auras[57724] = nil
    W.fire("PLAYER_ENTERING_WORLD", false, true); W.advance(5)
    eq(#W.sounds, 0, "no startup alert")
end)

scenario("16. cooldown reset while alert pending -> alert within a second", function(W)
    W.login()
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.cd = { start = W.now, duration = 300 }
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    W.advance(10); W.cd = nil
    W.advance(1.1); eq(#W.sounds, 1, "picked up reset")
    W.advance(10); eq(W.activeTickers(), 0, "ticker stops")
end)

scenario("17. raid-warning layout error -> sound still plays, no Lua error", function(W)
    W.login()
    W.env.RaidWarningUtil.AddMessage = function() error("attempt to compare a secret value") end
    W.auras[57724] = true; W.fire("UNIT_AURA", "player")
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 1, "sound")
    eq(W.prints[#W.prints]:find("LUST READY", 1, true) ~= nil, true, "chat fallback")
end)

scenario("18. unlocked + an aura id reports hidden -> no ticker", function(W)
    W.login()
    W.hidden[80354] = true; W.fire("UNIT_AURA", "player"); W.advance(60)
    eq(W.activeTickers(), 0, "no ticker"); eq(#W.sounds, 0, "silent")
end)

scenario("19. hidden at login, baseline resolves silently once readable", function(W)
    W.auras[57724] = true; W.hidden[57724] = true
    W.login(); eq(W.activeTickers(), 1, "polling for baseline")
    W.hidden[57724] = nil; W.advance(1.1)
    eq(#W.sounds, 0, "baseline silent")
    W.auras[57724] = nil; W.fire("UNIT_AURA", "player")
    eq(#W.sounds, 1, "alert at real end")
end)

scenario("20. saved settings from the 5-sound layout migrate", function(W)
    W.env.LustReadyDB = { sound = 5 }; W.login(); eq(W.env.LustReadyDB.sound, 4, "old bell ring -> 4")
    local W2 = newWorld(); W2.env.LustReadyDB = { sound = 4 }; W2.login(); eq(W2.env.LustReadyDB.sound, 4, "old custom -> default")
    local W3 = newWorld(); W3.env.LustReadyDB = { sound = 2 }; W3.login(); eq(W3.env.LustReadyDB.sound, 2, "kept")
    W3.slash("sound 4"); W3.load(); W3.fire("PLAYER_LOGIN"); eq(W3.env.LustReadyDB.sound, 4, "no re-migration")
end)

for _, r in ipairs(results) do print(r) end
print(string.format("%d/%d passed", #results - failed, #results))
os.exit(failed == 0 and 0 or 1)
