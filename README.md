# LustReady

A small World of Warcraft (Midnight retail) addon that plays a sound and flashes **LUST READY** the moment your Bloodlust/Heroism lockout debuff falls off. It fires when you can press lust again, not when the spell's 5-minute cooldown ends.

## Install

Copy `LustReady.toc` and `LustReady.lua` into `World of Warcraft/_retail_/Interface/AddOns/LustReady/`, then `/reload` or restart the game.

## Commands

`/lustready` or `/lready`:

| Command | Effect |
| --- | --- |
| `test` | Play the alert now |
| `on` / `off` | Enable or disable alerts |
| `sound 1-5` | 1 Raid Warning (default), 2 Ready Check, 3 Alarm Clock, 4 custom `lust.ogg`, 5 Bell Ring (the Cooldown Manager sound) |
| `text on\|off` | Show or hide the on-screen LUST READY text |
| `instance on\|off` | Only alert inside instances |
| `status` | Print settings, lockout state and lust spell |

For sound 4, drop a `lust.ogg` into the addon folder. If it's missing, Raid Warning plays instead.

## How it works

- Watches the lockout debuffs 57723, 57724, 80354, 95809, 160455, 264689 and 390435 with `C_UnitAuras.GetPlayerAuraBySpellID`. It only checks whether an aura comes back and never reads its fields, which can be secret values in combat.
- If the game reports a lockout aura as hidden (`C_Secrets.ShouldSpellAuraBeSecret`), a missing aura counts as "unknown", not "ended", so there's no false alert.
- Listens to `UNIT_AURA` for the player only, plus `PLAYER_LOGIN` and `PLAYER_ENTERING_WORLD`. A 1-second ticker runs only while a lockout is up or an alert is waiting on the lust cooldown, in case an aura event is missed.
- Takes a silent baseline at login and alerts once per lockout, on the change from locked to not locked. It ignores "not locked" readings for 2 seconds after a loading screen.
- Stays silent on characters that don't know Bloodlust, Heroism, Time Warp, Fury of the Aspects or Primal Rage.
- If the lockout ends early (for example after a wipe) while your lust spell is still on cooldown, it waits for the cooldown. When the cooldown values are secret, it skips that check.

## Tests

`lua tests/sim.lua` runs the addon against a mock of the game API (19 scenarios; works on Lua 5.1 and 5.5). It hasn't been verified in the live client yet.
