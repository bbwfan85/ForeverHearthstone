--[[ Client/FX/Signature.lua

  WHAT THE CARDS PLAYERS REMEMBER LOOK LIKE (docs/55).

  Client/FX/SpellFX.lua gives every spell one of fifteen generic shapes in
  one of eight schools. That is the fallback. The cards a Hearthstone player
  remembers -- a Fireball's explosion, Flamestrike's wall of fire, Twisting
  Nether's vortex, Deathwing landing on a table it is about to wipe -- each
  get a RECIPE here instead: a short list of named building blocks, timed.

  Pure data and decisions, no WoW API, testable headless like the rest of
  Client/FX. The building blocks are implemented ONCE:

    * motion blocks (Choreography.MOTION: vortex, jostle, glide, boardDarken,
      flashScreen, pulseRow, shake, heroPulse) move the actors and the table
      on the timeline;
    * drawing blocks (Board:FXBlock: burst, projectile, drop, rain,
      wallSweep, chargeUp, rippleOut, heavyLand, motes, beam, fan, tether,
      crystals) spawn the sprite sheets (Client/FX/Flipbook.lua) and the old
      flat sprites on the board.

  A RECIPE (Signature.CARDS[cardId]):

    name, tier     the card, and "bespoke" or "variant" (docs/55's table)
    spell / play / power / trigger / deathrattle
                   the steps run on that beat: a spell's launch, a minion's
                   landing, a hero power, a trigger's pulse, a deathrattle
    hit            { kinds = {damage=true...}, steps } run on each of the
                   action's own per-target beats (Director:PlanEffects) --
                   every Arcane Missile, every Flamestrike victim, every knife
    beats          how those per-target beats are RE-TIMED (Signature.Shape):
                   a list of { kinds, start, stagger, order, claim, absorb }
    impact         a spell's aimed blow lands this long after its launch
    hitstop        ...and holds its target this long
    length         seconds after the anchor its own visuals take (budget)
    after          the action's OTHER beats (a deathrattle, its token) wait
                   until this long after the anchor (Twisting Nether)

  A STEP is { t = seconds after the anchor, b = block name, ...params }.
  Places a step names: "caster" (the acting hero), "target" (what it was
  aimed at, else the enemy hero), "self" (the minion landing / triggering /
  dying), "point" (a per-target beat's target), "source" (what dealt that
  beat's blow), "enemyHero", "ownHero", "centre"; rows "foe", "own", "all".

  WHAT HAPPENED IS READ, NEVER RE-DECIDED. A recipe draws where the plan says
  the blows landed: the per-target beats come from the engine's event log,
  the victims of a Twisting Nether or a Brawl are the minions the engine
  destroyed, a Fireball that was countered never launches (Cho.PlaySpell).
  Any visual randomness is the board's own generator (docs/18).
]]
local ADDON, ns = ...

local Sig = {}
ns.Signature = Sig

local Cho = ns.Choreography
local S = (Cho and Cho.SIGNATURE) or {}

-- ================================================================ colours

--[[ Tints a step may name, on top of SpellFX's eight schools. ]]
Sig.TINTS = {
  fel = { 0.45, 1, 0.3 }, gold = { 1, 0.82, 0.38 }, blood = { 1, 0.28, 0.2 },
  roar = { 1, 0.52, 0.2 }, ice = { 0.72, 0.92, 1 }, grey = { 0.66, 0.65, 0.66 },
  dark = { 0.42, 0.28, 0.55 }, mech = { 0.78, 0.72, 0.62 }, ember = { 1, 0.6, 0.25 },
  dream = { 0.55, 1, 0.75 }, sand = { 0.86, 0.76, 0.6 }, white = { 1, 1, 1 },
}
function Sig.Tint(name)
  if type(name) == "table" then return name end
  if not name then return nil end
  local c = ns.SpellFX and ns.SpellFX.COLOURS and ns.SpellFX.COLOURS[name]
  return c or Sig.TINTS[name]
end

-- ====================================================== THE GENERIC MAPPING

--[[ Where a generic spell's blow lands (Board:SpellEffect), by school --
     docs/54's table as implemented. `sheet` for a normal blow, `heavy` for
     a heavy or big one; `under` is a BLEND sheet drawn beneath an ADD one so
     it still reads on the light sand board; `size` multiplies the sheet's
     suggested size. ]]
Sig.IMPACT = {
  fire      = { sheet = "impact_fire", heavy = "explosion", heavySize = 1.15 },
  frost     = { sheet = "frost_shatter", size = 0.85 },
  arcane    = { sheet = "arcane_burst", under = "smoke_puff" },
  holy      = { sheet = "holy_burst", size = 0.5, under = "smoke_puff" },
  shadow    = { sheet = "shadow_burst" },
  nature    = { sheet = "impact_generic", heavy = "nature_bloom", under = "poison_puff" },
  lightning = { sheet = "lightning_strike", over = "impact_generic" },
  orb       = { sheet = "impact_generic", heavy = "impact_heavy", under = "smoke_puff" },
}

--[[ What each generic KIND adds where it lands (beside its school's impact):
     a slash, a heal rising, a buff glowing, a shield forming... ]]
Sig.KIND = {
  slash  = { sheet = "slash", cross = "slash_cross" },
  bloom  = { sheet = "heal_rise" },
  glow   = { sheet = "glow_loop" },
  swirl  = { arcane = { "arcane_burst", "smoke_puff" }, shadow = { "shadow_burst" },
             nature = { "nature_bloom", "smoke_puff" }, holy = { "holy_burst" } },
  shield = { sheet = "shield_form" },
  summon = { sheet = "smoke_puff", land = "dust_ring" },
  secret = { sheet = "secret_burst" },
  fan    = { sheet = "slash" },
  nova   = { frost = "freeze_form", holy = "heal_rise" },
  trail  = { sheet = "sparkle_trail", fire = "ember_rise" },
}

--[[ The board's own events (docs/54's second table, as implemented). ]]
Sig.EVENT = {
  land        = "dust_ring",       -- a minion slams down (scaled by its cost)
  death       = "smoke_puff",      -- a minion breaks away
  hit         = "impact_generic",  -- an attack lands...
  hitHeavy    = "impact_heavy",    -- ...a big one (>= HEAVY_HIT damage)
  shieldLost  = "shield_break",
  shieldGain  = "shield_form",
  freeze      = "freeze_form",
  heroDeath   = { "explosion", "impact_heavy" },
  dissolve    = "card_dissolve_edge",
  burn        = "card_dissolve_edge",
  deathrattle = "ember_rise",
  heal        = "heal_rise",
  buff        = "glow_loop",
  silence     = "arcane_burst",
  transform   = "smoke_puff",
  destroy     = { "smoke_puff", "impact_heavy" },
  armor       = "shield_form",
  weapon      = "impact_generic",
  immune      = "shield_form",
  secret      = "secret_burst",
  steal       = "shadow_burst",
  discard     = "impact_fire",
  enrage      = "fire_loop",
}
Sig.HEAVY_HIT = 5

--[[ Sheets nothing draws, by decision -- tools/package_release.py's PRUNE
     must list exactly these (tests/test_signature.lua checks both ways).
     card_dissolve is the dissolve as a MaskTexture: a mask cannot reach a
     card's font strings (its cost and stats would float on while the art
     burned away), and a mask left on a pooled widget would follow it into
     the next card. The burning edge alone is drawn over a fading card. ]]
Sig.UNUSED = { card_dissolve = true }

--[[ An existing sound to pair with a sheet where one fits (no new audio):
     Client/FX/Sounds.lua's keys. ]]
Sig.SOUND = {
  explosion = "fx_explosion", frost_shatter = "fx_shatter", shield_break = "fx_shatter",
  impact_heavy = "fx_heavy", shield_form = "fx_armor", holy_burst = "fx_holy",
  shadow_burst = "fx_shadow", nature_bloom = "fx_nature", arcane_burst = "fx_arcane",
  lightning_strike = "fx_arcane", poison_puff = "fx_nature", slash_cross = "fx_slash",
}

-- ================================================================ recipes

local function P(t, b, p) p = p or {}; p.t = t; p.b = b; return p end
local function merge(a, b) local o = {}; for k, v in pairs(a or {}) do o[k] = v end; for k, v in pairs(b or {}) do o[k] = v end; return o end

local BOLT, FAST, HEAVY = S.BOLT_TIME or 0.30, S.FAST_TIME or 0.19, S.HEAVY_TIME or 0.46
local DROP, LEAD = S.DROP_TIME or 0.24, S.HIT_LEAD or 0.20
local AREA0, AREA = S.AREA_START or 0.14, S.AREA_STEP or 0.08

-- a ball thrown from the caster at the target, landing `land`
local function bolt(school, dur, size, land, o)
  return P(0, "projectile", merge({ from = "caster", to = "target", school = school, dur = dur,
    size = size, arc = 0.35, land = land }, o))
end
-- the same from the beat's source at its point, `LEAD` before the number lands
local function shot(school, size, land, o)
  return P(-LEAD, "projectile", merge({ from = "source", to = "point", school = school, dur = LEAD,
    size = size, arc = 0.25, land = land }, o))
end
local function at(place, layers, o) return merge({ at = place, layers = layers }, o) end
local function L(sheet, size, o) return merge({ sheet = sheet, size = size }, o) end

local C = {}
Sig.CARDS = C

-- ------------------------------------------------------------------ Mage
C.CS2_029 = { name = "Fireball", tier = "bespoke", impact = BOLT, hitstop = S.HITSTOP_BIG, length = 1.0,
  spell = {
    P(0, "projectile", { from = "caster", to = "target", school = "fire", dur = BOLT, size = 1.25, arc = 0.3,
      trail = "ember", ride = "fire_loop", rideSize = 0.8,
      land = at("target", { L("explosion", 1.5), L("impact_heavy", 1.0, { tint = "fire" }) },
        { flash = 2.2, ring = 2.4, sparks = 30, shake = 5, sound = "fx_explosion" }) }),
  } }
C.EX1_279 = { name = "Pyroblast", tier = "bespoke", impact = (S.CHARGE_TIME or 0.62) + HEAVY,
  hitstop = S.HITSTOP_BIG, length = 2.2,
  spell = {
    P(0, "boardDarken", { level = 0.4, dur = 1.5 }),
    P(0, "chargeUp", { at = "caster", school = "fire", dur = S.CHARGE_TIME or 0.62, size = 1.6 }),
    P(S.CHARGE_TIME or 0.62, "projectile", { from = "caster", to = "target", school = "fire", dur = HEAVY,
      size = 2.1, arc = 0.5, trail = "ember", ride = "fire_loop", rideSize = 1.3, ease = 1.6,
      land = at("target", { L("explosion", 2.2), L("impact_heavy", 1.6, { tint = "fire" }),
                            L("dust_ring", 1.3, { under = true, tint = "grey" }) },
        { flash = 3.2, ring = 4, sparks = 40, shake = S.SHAKE_BIG or 9, sound = "fx_explosion" }) }),
    P((S.CHARGE_TIME or 0.62) + HEAVY, "flashScreen", { tint = "ember", peak = S.FLASH or 0.75, dur = 0.45 }),
  } }
C.CS2_032 = { name = "Flamestrike", tier = "bespoke", length = 1.2,
  spell = { P(0, "wallSweep", { rows = "foe", sheet = "fire_loop", start = AREA0, stagger = AREA + 0.02, size = 1.3, life = 0.55 }),
            P(0.02, "shake", { amount = 2.5 }) },
  beats = { { kinds = { damage = true }, start = AREA0 + 0.08, stagger = AREA + 0.02, order = "left" } },
  hit = { kinds = { damage = true }, steps = {
    P(0, "burst", at("point", { L("impact_fire", 1.4), L("ember_rise", 1, { life = 0.5 }) }, { sparks = 10 })) } } }
C.CS2_024 = { name = "Frostbolt", tier = "bespoke", impact = BOLT, length = 1.0,
  spell = { bolt("frost", BOLT, 1.0, at("target", { L("frost_shatter", 1.3), L("impact_generic", 0.9, { tint = "ice" }) },
    { flash = 1.4, sparks = 18, shake = 2, sound = "fx_shatter" }), { trail = "sparkle" }) } }
C.CS2_026 = { name = "Frost Nova", tier = "bespoke", length = 1.0,
  spell = { P(0, "rippleOut", { at = "caster", school = "frost", size = 7, dur = 0.5, sheet = "frost_shatter" }) },
  beats = { { kinds = { freeze = true }, claim = true, start = 0.10, stagger = 0.06, order = "near" } },
  hit = { kinds = { freeze = true }, steps = { P(0, "burst", at("point", { L("frost_shatter", 0.6, { secondary = true }) })) } } }
C.CS2_028 = { name = "Blizzard", tier = "bespoke", length = 1.15,
  spell = { P(0, "rain", { rows = "foe", school = "frost", streak = true, count = 3, stagger = AREA, dur = 0.24 }) },
  beats = { { kinds = { damage = true }, start = 0.26, stagger = AREA, order = "left" },
            { kinds = { freeze = true }, claim = true, start = 0.34, stagger = AREA, order = "left" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("frost_shatter", 1.25) }, { sound = "fx_shatter" })) } } }
C.EX1_277 = { name = "Arcane Missiles", tier = "bespoke", length = 0.9,
  spell = { P(0, "chargeUp", { at = "caster", school = "arcane", dur = 0.3, size = 0.9 }) },
  beats = { { kinds = { damage = true }, start = 0.30, stagger = S.MISSILE_STEP or 0.13, order = "seq" } },
  hit = { kinds = { damage = true }, steps = {
    shot("arcane", 0.55, at("point", { L("arcane_burst", 0.95) }, { sparks = 8, sound = "fx_arcane" }), { from = "caster", trail = "sparkle", arc = 0.6 }) } } }
C.CS2_022 = { name = "Polymorph", tier = "bespoke", impact = 0.5, length = 0.9,
  spell = { P(0, "motes", { from = "ring", to = "target", school = "arcane", n = 10, dur = 0.42 }),
            P(0.42, "burst", at("target", { L("arcane_burst", 1.1), L("smoke_puff", 0.9, { tint = "arcane" }) },
              { flash = 1.3, sound = "fx_arcane" })) } }
C.CS2_025 = { name = "Arcane Explosion", tier = "bespoke", length = 0.9,
  spell = { P(0, "rippleOut", { at = "caster", school = "arcane", size = 6, dur = 0.45, sheet = "arcane_burst" }) },
  beats = { { kinds = { damage = true }, start = 0.12, stagger = 0.05, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("arcane_burst", 0.8) }, { sparks = 8 })) } } }

-- --------------------------------------------------------------- Warlock
C.CS2_062 = { name = "Hellfire", tier = "bespoke", length = 1.25,
  spell = { P(0, "burst", at("caster", { L("explosion", 1.2), L("fire_loop", 1.5, { life = 0.6 }) }, { shake = 3, sound = "fx_explosion" })),
            P(0.08, "rippleOut", { at = "caster", school = "fire", size = 9, dur = 0.6 }),
            P(0.10, "wallSweep", { rows = "all", sheet = "fire_loop", start = 0.12, stagger = 0.04, size = 1.2, life = 0.45 }) },
  beats = { { kinds = { damage = true }, start = 0.16, stagger = 0.05, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("impact_fire", 1.0) }, { sparks = 8 })) } } }
C.EX1_312 = { name = "Twisting Nether", tier = "bespoke", length = 2.3, after = 2.2,
  spell = { P(0, "boardDarken", { level = S.DARKEN or 0.55, dur = 2.1 }),
            P(0.05, "chargeUp", { at = "centre", school = "shadow", dur = S.VORTEX_TIME or 0.95, size = 2.4, spin = true }),
            P(0.12, "vortex", { dur = S.VORTEX_TIME or 0.95 }),
            P(0.12 + (S.VORTEX_TIME or 0.95), "burst", at("centre", { L("shadow_burst", 2.2), L("impact_heavy", 1.6, { tint = "shadow" }) },
              { ring = 5, shake = 6, sound = "fx_shadow" })),
            P(0.20 + (S.VORTEX_TIME or 0.95), "flashScreen", { tint = "shadow", peak = 0.5, dur = 0.5 }) },
  beats = { { kinds = { destroy = true }, claim = true, absorb = true, start = 0.12 + (S.VORTEX_TIME or 0.95), stagger = 0, order = "seq" } } }
C.EX1_308 = { name = "Soulfire", tier = "variant", impact = FAST, length = 0.8,
  spell = { bolt("fire", FAST, 0.9, at("target", { L("impact_fire", 1.2), L("shadow_burst", 0.7, { secondary = true }) },
    { flash = 1.2, sparks = 16, shake = 2 }), { trail = "ember", arc = 0.15 }) } }
C.CS2_057 = { name = "Shadow Bolt", tier = "bespoke", impact = BOLT, length = 1.0,
  spell = { bolt("shadow", BOLT, 1.1, at("target", { L("shadow_burst", 1.1), L("impact_generic", 0.8, { tint = "shadow" }) },
    { flash = 1.2, sparks = 14, shake = 2.5, sound = "fx_shadow" }), { trail = "smoke" }) } }
--[[ Lord Jaraxxus (docs/55): he lands like a minion, a beat, then is pulled up
     into his hero's frame while fel shadow curls in round the old hero; the
     portrait, health (15), Blood Fury and INFERNO! swap in at the flash. ]]
C.EX1_323 = { name = "Lord Jaraxxus", tier = "bespoke", length = 1.25,
  play = { P(0.06, "burst", at("ownHero", { L("shadow_burst", 1.9), L("fire_loop", 1.5, { life = 0.75, delay = 0.25 }) },
             { sound = "fx_shadow", noShade = true })),
           P(0.12, "heroTakeover", { dur = 0.42 }),
           P(0.47, "burst", at("ownHero", { L("explosion", 1.3), L("impact_heavy", 1.3, { tint = "fel" }) },
             { ring = 3.2, sparks = 30, shake = 7, sound = "fx_explosion" })),
           P(0.48, "flashScreen", { tint = "fel", peak = 0.55, dur = 0.45 }),
           P(0.56, "heroPulse", { side = "own", tint = "fel", dur = 0.6 }) } }
C.EX1_310 = { name = "Doomguard", tier = "variant", length = 0.8,
  play = { P(0, "heavyLand", { size = 1.3, tint = "fel", extra = "shadow_burst" }) } }
C.EX1_313 = { name = "Pit Lord", tier = "variant", length = 0.8,
  play = { P(0, "heavyLand", { size = 1.2, tint = "fel", extra = "fire_loop" }) },
  beats = { { kinds = { damage = true }, start = 0.25, stagger = 0, order = "seq" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("impact_fire", 1.0) })) } } }

-- --------------------------------------------------------------- Paladin
C.CS2_093 = { name = "Consecration", tier = "bespoke", length = 1.1,
  spell = { P(0, "wallSweep", { rows = "foe", sheet = "heal_rise", tint = "holy", start = AREA0, stagger = AREA, size = 1.3, life = 0.6 }) },
  beats = { { kinds = { damage = true }, start = AREA0 + 0.06, stagger = AREA, order = "left" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("holy_burst", 0.55), L("smoke_puff", 0.6, { under = true, tint = "gold", alpha = 0.5 }) },
    { sparks = 8, sound = "fx_holy" })) } } }
C.CS2_094 = { name = "Hammer of Wrath", tier = "bespoke", impact = DROP + 0.05, length = 0.9,
  spell = { P(0.05, "drop", { at = "target", school = "holy", size = 1.2, dur = DROP,
    land = at("target", { L("holy_burst", 0.7), L("impact_heavy", 0.9, { tint = "holy" }), L("dust_ring", 0.8, { under = true }) },
      { shake = 4, sound = "fx_heavy" }) }) } }
C.CS2_092 = { name = "Blessing of Kings", tier = "bespoke", impact = 0.35, length = 0.9,
  spell = { P(0, "motes", { from = "caster", to = "target", school = "holy", n = 6, dur = 0.3 }),
            P(0.28, "burst", at("target", { L("glow_loop", 1.2, { tint = "gold", life = 0.55 }), L("holy_burst", 0.6) },
              { sound = "fx_holy" })) } }
C.EX1_384 = { name = "Avenging Wrath", tier = "variant", length = 1.3,
  spell = { P(0, "chargeUp", { at = "caster", school = "holy", dur = 0.3, size = 1.0 }) },
  beats = { { kinds = { damage = true }, start = 0.3, stagger = 0.10, order = "seq" } },
  hit = { kinds = { damage = true }, steps = { shot("holy", 0.5, at("point", { L("holy_burst", 0.35) }), { from = "caster", trail = "sparkle", arc = 0.7 }) } } }
C.EX1_354 = { name = "Lay on Hands", tier = "bespoke", impact = 0.35, length = 1.0,
  spell = { P(0, "drop", { at = "target", school = "holy", size = 1.4, dur = 0.3,
    land = at("target", { L("holy_burst", 1.0), L("heal_rise", 1.5) }, { flash = 2, sound = "fx_holy" }) }) } }
C.EX1_619 = { name = "Equality", tier = "variant", length = 0.9,
  spell = { P(0, "rippleOut", { at = "caster", school = "holy", size = 7, dur = 0.5 }) },
  beats = { { kinds = { buff = true }, claim = true, start = 0.12, stagger = 0.05, order = "near" } },
  hit = { kinds = { buff = true }, steps = { P(0, "burst", at("point", { L("holy_burst", 0.4) })) } } }
C.EX1_383 = { name = "Tirion Fordring", tier = "bespoke", length = 1.2,
  play = { P(0, "heavyLand", { size = 1.3, tint = "holy", extra = "holy_burst" }),
           P(0.12, "burst", at("self", { L("shield_form", 1.0, { life = 0.75 }) }, { sound = "fx_armor" })) } }

-- ---------------------------------------------------------------- Priest
C.CS1_112 = { name = "Holy Nova", tier = "bespoke", length = 1.0,
  spell = { P(0, "burst", at("caster", { L("holy_burst", 1.2) }, { sound = "fx_holy" })),
            P(0.04, "rippleOut", { at = "caster", school = "holy", size = 9, dur = 0.55 }) },
  beats = { { kinds = { damage = true, heal = true }, start = 0.14, stagger = 0.04, order = "near" } },
  hit = { kinds = { damage = true, heal = true }, steps = {
    P(0, "burst", { at = "point", heal = { L("heal_rise", 1.0) }, layers = { L("impact_generic", 0.8, { tint = "holy" }) } }) } } }
-- the steal beat (Director) glides the minion across on the end of a tether
C.CS1_113 = { name = "Mind Control", tier = "bespoke", impact = 0.3, length = 1.05,
  spell = { P(0, "chargeUp", { at = "caster", school = "shadow", dur = 0.3, size = 1.0 }),
            P(0.12, "motes", { from = "caster", to = "target", school = "shadow", n = 8, dur = 0.22 }),
            P(0.3, "burst", at("target", { L("shadow_burst", 1.0), L("glow_loop", 1.2, { tint = "shadow", life = 0.25 }) }, { sound = "fx_shadow" })) },
  beats = { { kinds = { steal = true }, claim = true, start = 0.32 + (S.GLIDE_TIME or 0.45), stagger = 0, order = "seq" } } }
C.EX1_622 = { name = "Shadow Word: Death", tier = "bespoke", impact = DROP + 0.1, length = 0.9,
  spell = { P(0.1, "drop", { at = "target", school = "shadow", size = 1.3, dur = DROP,
    land = at("target", { L("shadow_burst", 1.3), L("impact_heavy", 1.0, { tint = "shadow" }) }, { shake = 3.5, sound = "fx_shadow" }) }) } }
C.CS2_234 = { name = "Shadow Word: Pain", tier = "variant", impact = DROP + 0.1, length = 0.8,
  spell = { P(0.1, "drop", { at = "target", school = "shadow", size = 1.0, dur = DROP,
    land = at("target", { L("shadow_burst", 1.0) }, { shake = 2, sound = "fx_shadow" }) }) } }
C.CS1_130 = { name = "Holy Smite", tier = "variant", impact = BOLT, length = 0.8,
  spell = { bolt("holy", BOLT, 0.8, at("target", { L("holy_burst", 0.5), L("impact_generic", 0.7, { tint = "holy" }) }, { sparks = 12 }), { trail = "sparkle" }) } }
C.DS1_233 = { name = "Mind Blast", tier = "variant", impact = FAST + 0.05, length = 0.9,
  spell = { bolt("shadow", FAST + 0.05, 1.2, at("target", { L("shadow_burst", 1.3), L("impact_heavy", 1.0, { tint = "shadow" }) },
    { shake = 4, sound = "fx_shadow" }), { trail = "smoke", arc = 0.1 }) } }
C.EX1_621 = { name = "Circle of Healing", tier = "variant", length = 0.9,
  spell = { P(0, "rippleOut", { at = "centre", school = "holy", size = 8, dur = 0.5 }) },
  beats = { { kinds = { heal = true }, start = 0.12, stagger = 0.05, order = "left" } },
  hit = { kinds = { heal = true }, steps = { P(0, "burst", at("point", { L("heal_rise", 1.0) })) } } }

-- ----------------------------------------------------------------- Druid
C.CS2_012 = { name = "Swipe", tier = "bespoke", impact = 0.16, length = 0.9,
  spell = { P(0.02, "burst", at("target", { L("slash_cross", 2.0, { tint = "nature", mirror = "side" }), L("impact_heavy", 0.9, { tint = "nature" }) },
    { shake = 3, sound = "fx_slash" })) },
  beats = { { kinds = { damage = true }, start = 0.26, stagger = 0.05, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("slash", 1.4, { tint = "nature", mirror = "side" }) })) } } }
C.EX1_173 = { name = "Starfire", tier = "variant", impact = DROP + 0.1, length = 0.9,
  spell = { P(0.1, "drop", { at = "target", school = "arcane", size = 1.4, dur = DROP,
    land = at("target", { L("arcane_burst", 1.3), L("impact_heavy", 1.0, { tint = "arcane" }) }, { shake = 4, sound = "fx_arcane" }) }) } }
C.NEW1_007 = { name = "Starfall", tier = "variant", impact = DROP + 0.1, length = 1.1,
  spell = { P(0, "rain", { rows = "foe", school = "arcane", count = 2, stagger = AREA, dur = DROP }) },
  beats = { { kinds = { damage = true }, start = DROP + 0.02, stagger = AREA, order = "left" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("arcane_burst", 0.9) })) } } }
C.CS2_008 = { name = "Moonfire", tier = "variant", impact = FAST, length = 0.7,
  spell = { bolt("arcane", FAST, 0.6, at("target", { L("arcane_burst", 0.7) }, { sparks = 8 }), { trail = "sparkle", arc = 0.2 }) } }
C.EX1_154 = { name = "Wrath", tier = "variant", impact = BOLT, length = 0.8,
  spell = { bolt("nature", BOLT, 0.9, at("target", { L("nature_bloom", 0.8), L("impact_generic", 0.8, { tint = "nature" }) }, { sparks = 12 }), { trail = "sparkle" }) } }
C.CS2_011 = { name = "Savage Roar", tier = "bespoke", length = 0.9,
  spell = { P(0, "rippleOut", { at = "caster", school = "roar", size = 6, dur = 0.45, sheet = "dust_ring" }),
            P(0.06, "pulseRow", { side = "own", tint = "roar", dur = 0.5 }) } }
C.EX1_571 = { name = "Force of Nature", tier = "variant", length = 0.9,
  spell = { P(0, "chargeUp", { at = "caster", school = "nature", dur = 0.25, size = 0.9 }) },
  beats = { { kinds = { summon = true }, claim = true, start = 0.2, stagger = 0.11, order = "seq" } },
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("nature_bloom", 1.0), L("smoke_puff", 0.6, { tint = "nature", secondary = true }) })) } } }
C.EX1_169 = { name = "Innervate", tier = "variant", length = 0.7,
  spell = { P(0, "burst", at("caster", { L("nature_bloom", 1.1) })), P(0.15, "crystals", {}) } }

-- ---------------------------------------------------------------- Hunter
C.EX1_539 = { name = "Kill Command", tier = "variant", impact = FAST, length = 0.7,
  spell = { bolt("nature", FAST, 0.8, at("target", { L("slash_cross", 1.2, { tint = "nature", mirror = "side" }), L("impact_heavy", 0.8, { tint = "nature" }) },
    { shake = 2.5, sound = "fx_slash" }), { arc = 0.1 }) } }
C.DS1_183 = { name = "Multi-Shot", tier = "variant", length = 0.8,
  beats = { { kinds = { damage = true }, start = 0.22, stagger = 0.07, order = "seq" } },
  hit = { kinds = { damage = true }, steps = { shot("orb", 0.5, at("point", { L("impact_generic", 0.9) }), { from = "caster", streak = true, arc = 0.05 }) } } }
C.DS1_185 = { name = "Arcane Shot", tier = "variant", impact = FAST, length = 0.7,
  spell = { bolt("arcane", FAST, 0.6, at("target", { L("arcane_burst", 0.8) }), { streak = true, arc = 0.05, trail = "sparkle" }) } }
C.EX1_537 = { name = "Explosive Shot", tier = "bespoke", impact = BOLT, length = 1.0,
  spell = { bolt("fire", BOLT, 0.8, at("target", { L("explosion", 1.15) }, { shake = 4, sound = "fx_explosion", ring = 2 }), { streak = true, arc = 0.05 }) },
  beats = { { kinds = { damage = true }, start = BOLT + 0.16, stagger = 0.05, order = "seq" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("impact_fire", 1.1) }, { sparks = 10 })) } } }
C.EX1_538 = { name = "Unleash the Hounds", tier = "variant", length = 0.6,
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("smoke_puff", 0.6, { tint = "nature" }), L("dust_ring", 0.6, { secondary = true }) })) } } }
C.EX1_617 = { name = "Deadly Shot", tier = "variant", length = 0.8,
  beats = { { kinds = { destroy = true }, claim = true, start = 0.22, stagger = 0, order = "seq" } },
  hit = { kinds = { destroy = true }, steps = { shot("orb", 0.5, at("point", { L("impact_heavy", 1.0) }, { shake = 3 }), { from = "caster", streak = true, arc = 0.05 }) } } }
C.EX1_610 = { name = "Explosive Trap", tier = "bespoke", length = 0.9,
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("explosion", 1.0), L("impact_fire", 0.9, { secondary = true }) },
    { shake = 3, sound = "fx_explosion" })) } } }
C.EX1_611 = { name = "Freezing Trap", tier = "variant", length = 0.6,
  hit = { kinds = { bounce = true }, steps = { P(0, "burst", at("point", { L("freeze_form", 1.0, { life = 0.3 }), L("frost_shatter", 0.9, { delay = 0.3 }) },
    { sound = "fx_shatter" })) } } }
C.EX1_554 = { name = "Snake Trap", tier = "variant", length = 0.6,
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("poison_puff", 0.8), L("smoke_puff", 0.5, { tint = "nature", secondary = true }) })) } } }

-- ----------------------------------------------------------------- Rogue
C.CS2_072 = { name = "Backstab", tier = "variant", impact = 0.12, length = 0.6,
  spell = { P(0, "burst", at("target", { L("slash", 1.3, { mirror = "side" }), L("impact_generic", 0.8) }, { shake = 1.5, sound = "fx_slash" })) } }
C.EX1_124 = { name = "Eviscerate", tier = "bespoke", impact = 0.18, length = 0.7,
  spell = { P(0, "burst", at("target", { L("slash_cross", 1.5, { mirror = "side" }), L("impact_heavy", 0.9, { delay = 0.12 }) }, { shake = 3.5, sound = "fx_slash" })) } }
C.CS2_076 = { name = "Assassinate", tier = "bespoke", impact = 0.18, length = 0.8,
  spell = { P(0, "burst", at("target", { L("slash", 1.5, { tint = "shadow", mirror = "side" }), L("shadow_burst", 1.2, { delay = 0.1 }) }, { shake = 3, sound = "fx_shadow" })) } }
C.EX1_129 = { name = "Fan of Knives", tier = "variant", length = 0.8,
  spell = { P(0, "fan", { school = "orb" }) },
  beats = { { kinds = { damage = true }, start = 0.22, stagger = 0.03, order = "left" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("slash", 0.8, { mirror = "side" }) })) } } }
C.CS2_233 = { name = "Blade Flurry", tier = "variant", length = 0.8,
  spell = { P(0, "burst", at("caster", { L("slash_cross", 1.3) }, { sound = "fx_slash" })) },
  beats = { { kinds = { damage = true }, start = 0.16, stagger = 0.05, order = "left" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("slash", 1.1, { mirror = "side" }) })) } } }
C.EX1_581 = { name = "Sap", tier = "variant", impact = 0.2, length = 0.7,
  spell = { P(0.1, "burst", at("target", { L("smoke_puff", 1.1, { tint = "grey" }) })) },
  beats = { { kinds = { bounce = true }, claim = true, start = 0.3, stagger = 0, order = "seq" } } }
C.NEW1_004 = { name = "Vanish", tier = "bespoke", length = 1.0,
  spell = { P(0, "burst", at("caster", { L("smoke_puff", 1.4, { tint = "dark" }) })) },
  beats = { { kinds = { bounce = true }, claim = true, start = 0.12, stagger = 0.05, order = "left" } },
  hit = { kinds = { bounce = true }, steps = { P(0, "burst", at("point", { L("smoke_puff", 1.1, { tint = "dark" }) })) } } }
C.CS2_077 = { name = "Sprint", tier = "variant", length = 0.7,
  spell = { P(0, "motes", { from = "deck", to = "caster", school = "orb", n = 8, dur = 0.5 }) } }

-- ---------------------------------------------------------------- Shaman
C.EX1_238 = { name = "Lightning Bolt", tier = "bespoke", impact = 0.12, length = 0.8,
  spell = { P(0, "beam", { from = "caster", to = "target", school = "lightning" }),
            P(0.0, "burst", at("target", { L("lightning_strike", 1.2), L("impact_generic", 0.9, { tint = "lightning", delay = 0.1 }) },
              { shake = 2.5, sound = "fx_arcane" })) } }
C.EX1_251 = { name = "Forked Lightning", tier = "variant", length = 0.8,
  beats = { { kinds = { damage = true }, start = 0.12, stagger = 0.09, order = "seq" } },
  hit = { kinds = { damage = true }, steps = { P(-0.1, "beam", { from = "caster", to = "point", school = "lightning" }),
    P(-0.1, "burst", at("point", { L("lightning_strike", 1.1) })) } } }
C.EX1_259 = { name = "Lightning Storm", tier = "bespoke", length = 1.2,
  spell = { P(0, "boardDarken", { level = 0.3, dur = 1.0 }) },
  beats = { { kinds = { damage = true }, start = 0.22, stagger = S.STRIKE_STEP or 0.11, order = "random" } },
  hit = { kinds = { damage = true }, steps = { P(-0.1, "burst", at("point", { L("lightning_strike", 1.2), L("impact_generic", 0.8, { tint = "lightning", delay = 0.1, secondary = true }) },
    { shake = 1.5, sound = "fx_arcane" })) } } }
C.EX1_241 = { name = "Lava Burst", tier = "variant", impact = BOLT + 0.04, length = 1.0,
  spell = { bolt("fire", BOLT + 0.04, 1.4, at("target", { L("explosion", 1.4), L("impact_heavy", 0.9, { tint = "fire" }) },
    { shake = 5, sound = "fx_explosion", ring = 2.4 }), { trail = "ember", ride = "fire_loop", rideSize = 0.9 }) } }
C.EX1_246 = { name = "Hex", tier = "bespoke", impact = 0.5, length = 0.9,
  spell = { P(0, "motes", { from = "ring", to = "target", school = "nature", n = 10, dur = 0.42 }),
            P(0.42, "burst", at("target", { L("nature_bloom", 1.1), L("smoke_puff", 0.9, { tint = "nature" }) }, { sound = "fx_nature" })) } }
C.CS2_046 = { name = "Bloodlust", tier = "bespoke", length = 0.9,
  spell = { P(0, "pulseRow", { side = "own", tint = "blood", dur = 0.6, sheet = "glow_loop" }) } }
C.EX1_248 = { name = "Feral Spirit", tier = "variant", length = 0.8,
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("smoke_puff", 0.7, { tint = "lightning" }), L("lightning_strike", 0.8, { secondary = true }) })) } } }
C.EX1_245 = { name = "Earth Shock", tier = "variant", impact = FAST, length = 0.7,
  spell = { bolt("nature", FAST, 0.8, at("target", { L("impact_heavy", 0.9, { tint = "nature" }), L("dust_ring", 0.8, { under = true }) }, { shake = 2 })) } }
C.CS2_049 = { name = "Totemic Call", tier = "variant", length = 0.5,
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("dust_ring", 0.7), L("smoke_puff", 0.5, { tint = "nature", secondary = true }) })) } } }

-- --------------------------------------------------------------- Warrior
C.CS2_108 = { name = "Execute", tier = "bespoke", impact = 0.16, length = 0.8,
  spell = { P(0, "burst", at("target", { L("slash_cross", 1.8, { mirror = "side" }), L("impact_heavy", 1.2, { delay = 0.1 }), L("dust_ring", 1.0, { under = true, delay = 0.1 }) },
    { shake = 5, sound = "fx_slash" })) } }
C.EX1_400 = { name = "Whirlwind", tier = "bespoke", length = 0.9,
  spell = { P(0, "rippleOut", { at = "caster", school = "orb", size = 7, dur = 0.5, spin = true }) },
  beats = { { kinds = { damage = true }, start = 0.1, stagger = 0.04, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("slash", 1.5, { mirror = "alt" }) }, { sparks = 6 })) } } }
C.EX1_407 = { name = "Brawl", tier = "bespoke", length = 1.6,
  spell = { P(0, "burst", at("centre", { L("dust_ring", 2.6), L("smoke_puff", 2.2, { tint = "sand", life = 0.8 }) }, { shake = 3 })),
            P(0.0, "jostle", { dur = S.JOSTLE_TIME or 0.8 }),
            P(0.35, "burst", at("centre", { L("impact_heavy", 1.4), L("smoke_puff", 1.8, { tint = "sand", secondary = true }) }, { shake = 4, sound = "fx_heavy" })) },
  beats = { { kinds = { destroy = true }, claim = true, start = (S.JOSTLE_TIME or 0.8) + 0.05, stagger = 0.06, order = "left" } },
  hit = { kinds = { destroy = true }, steps = { P(0, "burst", at("point", { L("smoke_puff", 0.9, { tint = "sand" }) })) } } }
C.EX1_410 = { name = "Shield Slam", tier = "variant", impact = BOLT, length = 0.8,
  spell = { bolt("orb", BOLT, 0.9, at("target", { L("impact_heavy", 1.1), L("shield_break", 0.9) }, { shake = 3.5, sound = "fx_heavy" }), { shape = "ring", arc = 0.15 }) } }
C.EX1_408 = { name = "Mortal Strike", tier = "variant", impact = 0.16, length = 0.7,
  spell = { P(0, "burst", at("target", { L("slash", 1.6, { mirror = "side", tint = "blood" }), L("impact_heavy", 1.0, { delay = 0.1 }) }, { shake = 4, sound = "fx_slash" })) } }
C.CS2_114 = { name = "Cleave", tier = "variant", length = 0.7,
  beats = { { kinds = { damage = true }, start = 0.14, stagger = 0.1, order = "left" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("slash", 1.6, { mirror = "alt" }) }, { shake = 1.5, sound = "fx_slash" })) } } }
C.CS2_103 = { name = "Charge", tier = "variant", impact = 0.2, length = 0.7,
  spell = { P(0, "burst", at("target", { L("glow_loop", 1.1, { tint = "roar", life = 0.4 }), L("dust_ring", 0.8, { delay = 0.15 }) })) } }
C.CS2_102 = { name = "Armor Up!", tier = "bespoke", length = 0.8,
  power = { P(0.05, "burst", at("caster", { L("shield_form", 1.6, { tint = "grey", life = 0.55 }), L("impact_generic", 1.0, { tint = "grey", delay = 0.25 }) },
    { sound = "fx_armor" })) } }
C.EX1_606 = { name = "Shield Block", tier = "variant", length = 0.8,
  spell = { P(0.05, "burst", at("caster", { L("shield_form", 1.6, { tint = "grey", life = 0.55 }), L("impact_generic", 1.0, { tint = "grey", delay = 0.25 }) },
    { sound = "fx_armor" })) } }
C.EX1_414 = { name = "Grommash Hellscream", tier = "variant", length = 1.0,
  play = { P(0, "heavyLand", { size = 1.3, tint = "blood", extra = "impact_heavy" }), P(0.1, "flashScreen", { tint = "blood", peak = 0.35, dur = 0.35 }) } }

-- ------------------------------------------------------ neutral legendaries
C.EX1_298 = { name = "Ragnaros the Firelord", tier = "bespoke", length = 1.2,
  play = { P(0, "heavyLand", { size = 1.5, tint = "fire", extra = "explosion" }),
           P(0.05, "burst", at("self", { L("fire_loop", 1.5, { life = 0.9 }), L("ember_rise", 1.4, { life = 0.9, secondary = true }) })) },
  trigger = { P(0, "burst", at("self", { L("fire_loop", 1.2, { life = 0.5 }) })) },
  beats = { { kinds = { damage = true }, start = 0.32, stagger = 0.2, order = "seq" } },
  hit = { kinds = { damage = true }, steps = {
    P(-0.3, "projectile", { from = "source", to = "point", school = "fire", dur = 0.3, size = 1.3, arc = 0.4, trail = "ember", ride = "fire_loop", rideSize = 0.8,
      land = at("point", { L("explosion", 1.4) }, { shake = 5, ring = 2.4, sound = "fx_explosion" }) }) } } }
C.NEW1_030 = { name = "Deathwing", tier = "bespoke", length = 2.2,
  play = { P(-0.25, "boardDarken", { level = S.DARKEN or 0.55, dur = 1.9 }),
           P(0, "heavyLand", { size = 1.8, tint = "shadow", extra = "explosion" }),
           P(0, "shake", { amount = S.SHAKE_BIG or 9 }),
           P(0.12, "rippleOut", { at = "self", school = "fire", size = 12, dur = 0.8, dust = true }) },
  beats = { { kinds = { destroy = true }, claim = true, start = 0.2, stagger = 0.07, order = "near" },
            { kinds = { discard = true }, claim = true, start = 0.75, stagger = 0.04, order = "seq" } },
  hit = { kinds = { destroy = true }, steps = { P(0, "burst", at("point", { L("impact_heavy", 1.0, { tint = "fire" }), L("impact_fire", 0.9, { secondary = true }) })) } } }
C.EX1_572 = { name = "Ysera", tier = "variant", length = 0.9,
  play = { P(0, "heavyLand", { size = 1.2, tint = "dream", extra = "nature_bloom" }) },
  trigger = { P(0, "burst", at("self", { L("glow_loop", 1.2, { tint = "dream", life = 0.5 }) })) } }
C.EX1_561 = { name = "Alexstrasza", tier = "bespoke", length = 1.3,
  play = { P(0, "heavyLand", { size = 1.3, tint = "fire" }),
           P(0.12, "projectile", { from = "self", to = "target", school = "fire", dur = 0.36, size = 1.5, arc = 0.3, trail = "ember", ride = "fire_loop", rideSize = 1,
             land = at("target", { L("fire_loop", 1.6, { life = 0.6 }), L("explosion", 0.9) }, { shake = 4, sound = "fx_explosion" }) }) } }
C.EX1_563 = { name = "Malygos", tier = "variant", length = 0.9,
  play = { P(0, "heavyLand", { size = 1.3, tint = "arcane", extra = "arcane_burst" }), P(0.1, "burst", at("self", { L("glow_loop", 1.4, { life = 0.6 }) })) } }
C.EX1_562 = { name = "Onyxia", tier = "bespoke", length = 1.3,
  play = { P(0, "heavyLand", { size = 1.4, tint = "fire", extra = "impact_fire" }) },
  beats = { { kinds = { summon = true }, claim = true, start = 0.18, stagger = 0.08, order = "seq" } },
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("smoke_puff", 0.6, { tint = "ember" }), L("impact_fire", 0.6, { secondary = true }) })) } } }
C.EX1_560 = { name = "Nozdormu", tier = "variant", length = 0.9,
  play = { P(0, "heavyLand", { size = 1.2, tint = "sand", extra = "dust_ring" }), P(0.1, "burst", at("self", { L("glow_loop", 1.4, { tint = "gold", life = 0.6 }) })) } }
C.EX1_016 = { name = "Sylvanas Windrunner", tier = "bespoke", length = 1.2,
  deathrattle = { P(0, "burst", at("self", { L("shadow_burst", 1.1) }, { sound = "fx_shadow" })) },
  beats = { { kinds = { steal = true }, claim = true, start = 0.15 + (S.GLIDE_TIME or 0.45), stagger = 0, order = "seq" } } }
C.EX1_110 = { name = "Cairne Bloodhoof", tier = "variant", length = 0.8,
  deathrattle = { P(0, "burst", at("self", { L("holy_burst", 0.6) })) },
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("dust_ring", 1.2), L("smoke_puff", 0.8, { tint = "sand", secondary = true }) }, { shake = 2 })) } } }
C.EX1_002 = { name = "The Black Knight", tier = "variant", length = 0.9,
  beats = { { kinds = { destroy = true }, claim = true, start = 0.15, stagger = 0, order = "seq" } },
  hit = { kinds = { destroy = true }, steps = { P(-0.15, "projectile", { from = "source", to = "point", school = "shadow", dur = 0.15, size = 0.8, streak = true, arc = 0.05,
    land = at("point", { L("slash_cross", 1.3, { tint = "shadow" }), L("shadow_burst", 1.0) }, { shake = 3, sound = "fx_slash" }) }) } } }
C.EX1_116 = { name = "Leeroy Jenkins", tier = "variant", length = 0.9,
  play = { P(0, "heavyLand", { size = 1.1, tint = "roar", extra = "dust_ring" }) },
  beats = { { kinds = { summon = true }, claim = true, start = 0.15, stagger = 0.1, order = "seq" } },
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("smoke_puff", 0.6, { tint = "ember" }) })) } } }
C.EX1_249 = { name = "Baron Geddon", tier = "variant", length = 1.0,
  trigger = { P(0, "rippleOut", { at = "self", school = "fire", size = 7, dur = 0.5 }) },
  beats = { { kinds = { damage = true }, start = 0.12, stagger = 0.04, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("impact_fire", 0.9) })) } } }
C.EX1_559 = { name = "Archmage Antonidas", tier = "variant", length = 0.7,
  trigger = { P(0, "burst", at("self", { L("ember_rise", 1.1, { life = 0.45 }) })), P(0.05, "motes", { from = "self", to = "caster", school = "fire", n = 6, dur = 0.4 }) } }
C.GVG_110 = { name = "Dr. Boom", tier = "bespoke", length = 1.0,
  play = { P(0, "heavyLand", { size = 1.3, tint = "mech", extra = "impact_heavy" }) },
  beats = { { kinds = { summon = true }, claim = true, start = 0.16, stagger = 0.12, order = "seq" } },
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("smoke_puff", 0.7, { tint = "mech" }), L("impact_generic", 0.7, { tint = "ember" }) }, { sound = "fx_mech" })) } } }
C.GVG_110t = { name = "Boom Bot", tier = "bespoke", length = 0.9,
  deathrattle = { P(0, "burst", at("self", { L("impact_fire", 0.7) }, { sound = "fx_fuse" })) },
  beats = { { kinds = { damage = true }, start = 0.35, stagger = 0.12, order = "seq" } },
  hit = { kinds = { damage = true }, steps = {
    P(-0.3, "projectile", { from = "source", to = "point", school = "orb", tint = "grey", dur = 0.3, size = 0.6, arc = 1.4, trail = "smoke",
      land = at("point", { L("explosion", 0.9) }, { shake = 3, sound = "fx_explosion" }) }) } } }
C.FP1_013 = { name = "Kel'Thuzad", tier = "variant", length = 0.9,
  trigger = { P(0, "burst", at("self", { L("glow_loop", 1.3, { tint = "frost", life = 0.5 }) })) },
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("shadow_burst", 0.9), L("freeze_form", 0.9, { life = 0.2, secondary = true }) })) } } }
C.FP1_030 = { name = "Loatheb", tier = "variant", length = 0.9,
  play = { P(0, "heavyLand", { size = 1.2, tint = "nature", extra = "poison_puff" }), P(0.1, "burst", at("enemyHero", { L("poison_puff", 1.4) }, { sound = "fx_nature" })) } }
C.GVG_114 = { name = "Sneed's Old Shredder", tier = "variant", length = 0.8,
  deathrattle = { P(0, "burst", at("self", { L("impact_heavy", 1.0, { tint = "mech" }), L("smoke_puff", 0.9, { tint = "mech" }) }, { shake = 3, sound = "fx_mech" })) },
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("dust_ring", 1.0), L("smoke_puff", 0.7, { tint = "mech", secondary = true }) })) } } }

-- -------------------------------------------------- neutral icons & triggers
C.NEW1_019 = { name = "Knife Juggler", tier = "bespoke", length = 0.6,
  hit = { kinds = { damage = true }, steps = {
    P(-0.16, "projectile", { from = "source", to = "point", school = "orb", dur = 0.16, size = 0.5, streak = true, arc = 0.1, spin = true,
      land = at("point", { L("slash", 0.9, { mirror = "alt" }), L("impact_generic", 0.6, { secondary = true }) }, { sparks = 6 }) }) } } }
C.EX1_097 = { name = "Abomination", tier = "variant", length = 1.0,
  deathrattle = { P(0, "burst", at("self", { L("poison_puff", 1.6), L("impact_heavy", 1.0, { tint = "nature", secondary = true }) }, { shake = 3, sound = "fx_nature" })) },
  beats = { { kinds = { damage = true }, start = 0.15, stagger = 0.04, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("poison_puff", 0.8) })) } } }
C.FP1_024 = { name = "Unstable Ghoul", tier = "variant", length = 0.9,
  deathrattle = { P(0, "burst", at("self", { L("poison_puff", 1.3) }, { shake = 2 })) },
  beats = { { kinds = { damage = true }, start = 0.12, stagger = 0.04, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("poison_puff", 0.7) })) } } }
C.GVG_076 = { name = "Explosive Sheep", tier = "variant", length = 0.9,
  deathrattle = { P(0, "burst", at("self", { L("explosion", 1.3) }, { shake = 4, sound = "fx_explosion" })) },
  beats = { { kinds = { damage = true }, start = 0.14, stagger = 0.04, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("impact_fire", 0.9) })) } } }
C.NEW1_021 = { name = "Doomsayer", tier = "bespoke", length = 1.3,
  trigger = { P(0, "burst", at("self", { L("glow_loop", 1.5, { tint = "shadow", life = 0.55 }), L("shadow_burst", 1.0, { delay = 0.35 }) }, { sound = "fx_shadow" })),
              P(0.05, "boardDarken", { level = 0.4, dur = 1.0 }),
              P(0.55, "flashScreen", { tint = "white", peak = S.FLASH or 0.75, dur = 0.45 }),
              P(0.55, "shake", { amount = 6 }) },
  beats = { { kinds = { destroy = true }, claim = true, start = 0.6, stagger = 0.03, order = "near" } },
  hit = { kinds = { destroy = true }, steps = { P(0, "burst", at("point", { L("holy_burst", 0.45), L("shadow_burst", 0.9, { secondary = true }) })) } } }
C.NEW1_020 = { name = "Wild Pyromancer", tier = "variant", length = 0.8,
  trigger = { P(0, "rippleOut", { at = "self", school = "fire", size = 6, dur = 0.4 }) },
  beats = { { kinds = { damage = true }, start = 0.12, stagger = 0.04, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("impact_fire", 0.8) })) } } }
C.EX1_007 = { name = "Acolyte of Pain", tier = "variant", length = 0.6,
  trigger = { P(0, "motes", { from = "deck", to = "self", school = "holy", n = 4, dur = 0.35 }) } }
C.CS2_235 = { name = "Northshire Cleric", tier = "variant", length = 0.6,
  trigger = { P(0, "burst", at("self", { L("heal_rise", 0.8) })), P(0.05, "motes", { from = "deck", to = "self", school = "holy", n = 5, dur = 0.35 }) } }
C.GVG_045 = { name = "Imp-losion", tier = "variant", impact = BOLT, length = 1.0,
  spell = { bolt("fire", BOLT, 1.1, at("target", { L("explosion", 1.25), L("shadow_burst", 0.8, { secondary = true }) }, { shake = 4, sound = "fx_explosion" }), { trail = "ember" }) },
  beats = { { kinds = { summon = true }, claim = true, start = BOLT + 0.18, stagger = 0.08, order = "seq" } },
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("smoke_puff", 0.6, { tint = "fel" }), L("impact_fire", 0.5, { secondary = true }) })) } } }
C.GVG_008 = { name = "Lightbomb", tier = "variant", length = 1.0,
  spell = { P(0, "burst", at("centre", { L("holy_burst", 1.6) }, { sound = "fx_holy" })), P(0.05, "flashScreen", { tint = "holy", peak = 0.45, dur = 0.4 }) },
  beats = { { kinds = { damage = true }, start = 0.2, stagger = 0.04, order = "near" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("holy_burst", 0.45), L("impact_generic", 0.7, { tint = "holy", secondary = true }) })) } } }
C.EX1_303 = { name = "Shadowflame", tier = "variant", impact = 0.12, length = 1.0,
  spell = { P(0.05, "burst", at("target", { L("shadow_burst", 1.2) }, { sound = "fx_shadow" })),
            P(0.15, "wallSweep", { rows = "foe", sheet = "shadow_burst", start = 0.1, stagger = AREA, size = 1.0 }) },
  beats = { { kinds = { damage = true }, start = 0.3, stagger = AREA, order = "left" } },
  hit = { kinds = { damage = true }, steps = { P(0, "burst", at("point", { L("impact_fire", 0.8), L("shadow_burst", 0.7, { secondary = true }) })) } } }
C.GVG_053 = { name = "Shieldmaiden", tier = "variant", length = 0.8,
  hit = { kinds = { armor = true }, steps = { P(0, "burst", at("point", { L("shield_form", 1.6, { tint = "grey", life = 0.5 }) }, { sound = "fx_armor" })) } } }
C.GVG_069 = { name = "Antique Healbot", tier = "variant", length = 0.8,
  hit = { kinds = { heal = true }, steps = { P(-0.2, "motes", { from = "source", to = "point", school = "holy", n = 6, dur = 0.2 }),
    P(0, "burst", at("point", { L("heal_rise", 1.5) }, { sound = "fx_holy" })) } } }
C.GVG_096 = { name = "Piloted Shredder", tier = "variant", length = 0.7,
  deathrattle = { P(0, "burst", at("self", { L("impact_generic", 1.0, { tint = "mech" }), L("smoke_puff", 0.9, { tint = "mech" }) }, { sound = "fx_mech" })) } }
C.EX1_082 = { name = "Mad Bomber", tier = "variant", length = 0.9,
  hit = { kinds = { damage = true }, steps = {
    P(-0.22, "projectile", { from = "source", to = "point", school = "orb", tint = "grey", dur = 0.22, size = 0.45, arc = 1.1, trail = "smoke",
      land = at("point", { L("impact_fire", 0.8) }, { shake = 1.5 }) }) } } }
C.GVG_090 = merge(C.EX1_082, { name = "Madder Bomber" })
C.GVG_099 = { name = "Bomb Lobber", tier = "variant", length = 0.9,
  hit = { kinds = { damage = true }, steps = {
    P(-0.3, "projectile", { from = "source", to = "point", school = "orb", tint = "grey", dur = 0.3, size = 0.6, arc = 1.5, trail = "smoke",
      land = at("point", { L("explosion", 0.95) }, { shake = 3, sound = "fx_explosion" }) }) } } }
C.GVG_001 = { name = "Flamecannon", tier = "variant", length = 0.9,
  beats = { { kinds = { damage = true }, start = 0.3, stagger = 0, order = "seq" } },
  hit = { kinds = { damage = true }, steps = { shot("fire", 1.2, at("point", { L("explosion", 1.25) }, { shake = 4, sound = "fx_explosion" }), { from = "caster", trail = "ember", ride = "fire_loop", rideSize = 0.8 }) } } }
C.GVG_003 = { name = "Unstable Portal", tier = "variant", length = 0.9,
  spell = { P(0, "burst", at("caster", { L("glow_loop", 1.6, { tint = "arcane", life = 0.5, grow = 1.3 }), L("arcane_burst", 1.2, { delay = 0.4 }) }, { sound = "fx_arcane" })),
            P(0.45, "motes", { from = "caster", to = "deck", school = "arcane", n = 5, dur = 0.35 }) } }
C.GVG_038 = { name = "Crackle", tier = "variant", impact = 0.12, length = 0.8,
  spell = { P(0, "beam", { from = "caster", to = "target", school = "lightning" }),
            P(0, "burst", at("target", { L("lightning_strike", 1.3), L("impact_heavy", 0.9, { tint = "lightning", delay = 0.1 }) }, { shake = 3, sound = "fx_arcane" })) } }
C.GVG_061 = { name = "Muster for Battle", tier = "variant", length = 0.9,
  beats = { { kinds = { summon = true }, claim = true, start = 0.15, stagger = 0.1, order = "seq" } },
  hit = { kinds = { summon = true }, steps = { P(0, "burst", at("point", { L("holy_burst", 0.4), L("dust_ring", 0.7, { secondary = true }) })) } } }
C.GVG_060 = { name = "Quartermaster", tier = "variant", length = 0.8,
  beats = { { kinds = { buff = true }, claim = true, start = 0.2, stagger = 0.06, order = "left" } },
  hit = { kinds = { buff = true }, steps = { P(0, "burst", at("point", { L("glow_loop", 1.0, { tint = "gold", life = 0.35 }) })) } } }
C.GVG_004 = { name = "Goblin Blastmage", tier = "variant", length = 0.9,
  hit = { kinds = { damage = true }, steps = { shot("fire", 0.45, at("point", { L("impact_fire", 0.8) }), { trail = "ember", arc = 0.5 }) } } }
-- every card in the table carries its own id (Validate, the reel)
for id, r in pairs(C) do r.id = id end

--[[ THE TURN'S END IS SHOWN BEFORE THE NEXT TURN BEGINS. Most of a turn's
     ending has nothing to show, and is not held: the board redraws at once.
     These triggers fire at a turn's end or start and have something worth
     watching -- Ragnaros's fireball, the Doomsayer's wipe -- so while one of
     them is on the table, ending a turn is presented like any other action
     (Main:PresentsAction): the board waits for it, then the turn changes. ]]
for _, id in ipairs({ "EX1_298", "NEW1_021", "EX1_249", "EX1_572", "FP1_013" }) do C[id].turn = true end
function Sig.HoldsTurn(game)
  for side = 1, 2 do
    for _, e in ipairs(game and game.players and game.players[side] and game.players[side].board or {}) do
      local r = C[e.cardId]
      if r and r.turn then return true end
    end
  end
  return false
end

--[[ The drawing blocks Board:FXBlock implements (tests check it does), and
     the motion blocks Choreography.MOTION implements. ]]
Sig.DRAW_BLOCKS = { burst = true, projectile = true, drop = true, rain = true, wallSweep = true,
  chargeUp = true, rippleOut = true, heavyLand = true, motes = true, beam = true, fan = true,
  tether = true, crystals = true }
Sig.MOTION_BLOCKS = { vortex = true, jostle = true, glide = true, boardDarken = true, heroTakeover = true,
  -- (glide is the steal beat's: Mind Control, Sylvanas and Shadow Madness all use it)
  flashScreen = true, pulseRow = true, shake = true, heroPulse = true }
function Sig.Blocks()
  local all = {}
  for k in pairs(Sig.DRAW_BLOCKS) do all[k] = true end
  for k in pairs(Sig.MOTION_BLOCKS) do all[k] = true end
  return all
end

-- ================================================================ lookups

local ANCHORS = { spell = true, play = true, power = true, trigger = true, deathrattle = true }

--[[ The recipe for `cardId` if it has steps for `on` ("spell", "play",
     "power", "trigger", "deathrattle"), or any recipe when `on` is nil. ]]
function Sig.For(cardId, on)
  local r = cardId and C[cardId]
  if not r then return nil end
  if on == nil or r[on] then return r end
  return nil
end

--[[ The steps a per-target beat draws (Cho.AbilityEffect): the recipe that
     owns the beat (Signature.Shape set `sig`) or the card that dealt it
     (`source`), if that recipe has a hit for this kind. ]]
function Sig.HitFor(opts)
  if not opts then return nil end
  for _, id in ipairs({ opts.sig or false, opts.source or false }) do
    local r = id and C[id]
    if r and r.hit and r.hit.kinds[opts.kind] then return r.hit.steps, r end
  end
  return nil
end

--[[ How long, after its anchor, a recipe's own visuals run: its declared
     length or its last step, whichever is later. ]]
function Sig.Length(r, on)
  if not r then return 0 end
  local last = 0
  for _, s in ipairs(r[on or ""] or {}) do
    last = math.max(last, (s.t or 0) + (s.dur or 0) + ((s.land and 0.3) or 0))
  end
  return math.max(r.length or 0, last)
end

--[[ Every sheet a recipe can name (its steps, its landings, its layers). ]]
local function sheetsOfStep(s, out)
  if s.sheet then out[s.sheet] = true end
  if s.ride then out[s.ride] = true end
  if s.extra then out[s.extra] = true end
  for _, l in ipairs(s.layers or {}) do out[l.sheet] = true end
  for _, l in ipairs(s.heal or {}) do out[l.sheet] = true end
  if s.land then sheetsOfStep(s.land, out) end
  return out
end
function Sig.SheetsOf(r)
  local out = {}
  for on in pairs(ANCHORS) do for _, s in ipairs(r[on] or {}) do sheetsOfStep(s, out) end end
  for _, s in ipairs(r.hit and r.hit.steps or {}) do sheetsOfStep(s, out) end
  return out
end

--[[ The sheets the generic mapping and the board's events draw. ]]
function Sig.GenericSheets()
  local out = {}
  local function add(v)
    if type(v) == "string" then out[v] = true
    elseif type(v) == "table" then for _, x in pairs(v) do add(x) end end
  end
  add(Sig.IMPACT); add(Sig.KIND); add(Sig.EVENT)
  -- the step blocks' own sheets (Board:FXBlock)
  add({ "sparkle_trail", "ember_rise", "smoke_puff", "dust_ring", "impact_heavy", "glow_loop", "fire_loop" })
  return out
end

--[[ The sheets a match with these cards can draw: what Board:PrefetchArt
     loads up front, so the first Fireball of a match is not a blank frame
     while its texture loads (docs/23). The generic events always; each
     card's recipe or school beside them. ]]
Sig.COMMON_SHEETS = { "dust_ring", "smoke_puff", "impact_generic", "impact_heavy", "sparkle_trail", "shield_break", "slash" }
function Sig.SheetsFor(cardIds)
  local want, list = {}, {}
  local function add(name)
    if name and not want[name] and ns.Flipbook and ns.Flipbook.SHEETS[name] then want[name] = true; list[#list + 1] = name end
  end
  for _, n in ipairs(Sig.COMMON_SHEETS) do add(n) end
  for _, id in ipairs(cardIds or {}) do
    local r = C[id]
    if r then for name in pairs(Sig.SheetsOf(r)) do add(name) end end
    local spec = ns.SpellFX and ns.PrintedCards and ns.PrintedCards[id] and ns.PrintedCards[id].type == "SPELL"
      and ns.SpellFX.For(id, true)
    local imp = spec and Sig.IMPACT[spec.school or "arcane"]
    if imp then add(imp.sheet); if spec.heavy then add(imp.heavy) end end
  end
  return list
end

-- ======================================================= SHAPING THE PLAN

--[[ RE-TIMING THE ACTION'S PER-TARGET BEATS (called by Director:Plan, after
     PlanEffects and PlanTriggers and BEFORE PlanSecrets, so a Secret's gap
     still comes first and pushes everything after it). Reads only the plan.

     For the action's own recipe (a spell, a played minion, a hero power) and
     for each recipe'd trigger or deathrattle in the plan, its beats are
     placed where the recipe draws them: Flamestrike's victims as its wall
     reaches them, Lightning Storm's in a deterministic shuffle, Deathwing's
     victims as his shockwave rolls outward. A beat may be CLAIMED by a
     recipe (a destroy, a summon, a steal has no source in the log) when it
     belongs to that recipe's beat in the log; `absorb` lets the recipe show
     the death itself (Twisting Nether's vortex). Beats past MAX_HITS are
     `merged`: their numbers still land, they only flash. ]]
local function seatX(o, counts)
  if o.isHero or not o.index then return 0 end
  local n = counts[o.side] or o.index
  return o.index - (n + 1) / 2
end
local function seatY(o)
  local y = o.side == "foe" and 1 or -1
  if o.isHero then y = y * 2 end
  return y
end

-- a fixed shuffle of a beat's place, from the engine's event seq (deterministic)
local function hash(n)
  local h = (n or 0) * 2654435761 % 4294967296
  h = (h * 1103515245 + 12345) % 2147483648
  return h
end

local function order(list, how, origin, counts)
  if how == "seq" or not how then
    table.sort(list, function(a, b) return (a.opts.seq or 0) < (b.opts.seq or 0) end)
  elseif how == "left" then
    table.sort(list, function(a, b)
      local ax, bx = seatX(a.opts, counts), seatX(b.opts, counts)
      if ax ~= bx then return ax < bx end
      return (a.opts.seq or 0) < (b.opts.seq or 0)
    end)
  elseif how == "near" then
    local ox, oy = origin and seatX(origin, counts) or 0, origin and seatY(origin) or -2
    local function d(o) local dx, dy = seatX(o, counts) - ox, (seatY(o) - oy) * 1.2; return dx * dx + dy * dy end
    table.sort(list, function(a, b)
      local da, db = d(a.opts), d(b.opts)
      if math.abs(da - db) > 1e-9 then return da < db end
      return (a.opts.seq or 0) < (b.opts.seq or 0)
    end)
  elseif how == "random" then
    table.sort(list, function(a, b)
      local ha, hb = hash(a.opts.seq), hash(b.opts.seq)
      if ha ~= hb then return ha < hb end
      return (a.opts.seq or 0) < (b.opts.seq or 0)
    end)
  end
  return list
end

local function shapeFor(r, cardId, anchor, plans, main, origin, owner, counts)
  local own = {}
  for _, p in ipairs(plans) do
    local o = p.opts
    if p.sequence == "AbilityEffect" and o and not o.secret and not o.shaped then
      local mine = o.source == cardId
      if not mine and o.owner == owner then mine = true end
      if mine then own[#own + 1] = p end
    end
  end
  local S2 = S
  local first
  for _, g in ipairs(r.beats or {}) do
    local list = {}
    for _, p in ipairs(own) do
      local o = p.opts
      if g.kinds[o.kind] and (o.source == cardId or g.claim) then list[#list + 1] = p end
    end
    order(list, g.order, origin, counts)
    local n = #list
    local step = g.stagger or 0
    if n > 1 and step * (n - 1) > (S2.MAX_SPAN or 1.05) then step = (S2.MAX_SPAN or 1.05) / (n - 1) end
    for i, p in ipairs(list) do
      local o = p.opts
      o.at = anchor + (g.start or 0) + (i - 1) * step
      o.sig, o.shaped = cardId, true
      if g.absorb and o.kind == "destroy" then o.absorbed = true end
      if i > (S2.MAX_HITS or 10) then o.merged = true end
      -- out of the engine's order: present only its own number
      if g.order and g.order ~= "seq" and o.seq then o.onlySeq = o.seq end
      if o.seq and (not first or o.seq < first) then first = o.seq end
    end
  end
  -- beats the recipe draws a hit on without retiming them
  if r.hit then
    for _, p in ipairs(own) do
      local o = p.opts
      if r.hit.kinds[o.kind] and not o.sig then o.sig = cardId end
    end
  end
  -- the action's numbers wait for the beats that show them
  if main and first then
    local up = first - 1
    if not main.opts.uptoSeq or main.opts.uptoSeq > up then main.opts.uptoSeq = up end
  end
  -- everything else the action caused waits for the recipe to finish
  if r.after then
    for _, p in ipairs(plans) do
      local o = p.opts
      if p ~= main and o and o.at and not o.secret and not o.shaped and (p.sequence == "AbilityEffect") then
        o.at = math.max(o.at, anchor + r.after)
      end
    end
  end
  return own
end

function Sig.Shape(game, before, plans, main, me)
  if not plans then return end
  local Ch = ns.Choreography
  -- how many minions each side had, for "left" and "near"
  local counts = { self = 0, foe = 0 }
  for _, pos in pairs(before and before.effectPositions or {}) do
    if not pos.isHero and pos.side then
      local side = (pos.side == me) and "self" or "foe"
      counts[side] = counts[side] + 1
    end
  end
  -- 1. the claims: a beat with no source belongs to the deathrattle or the
  --    trigger it followed in the log, else to the action's own card
  local mainCard = main and main.opts and main.opts.cardId
  local byseq = {}
  for _, p in ipairs(plans) do
    if (p.sequence == "AbilityEffect" or p.sequence == "MinionTrigger") and p.opts and p.opts.seq then byseq[#byseq + 1] = p end
  end
  table.sort(byseq, function(a, b) return a.opts.seq < b.opts.seq end)
  local current
  for _, p in ipairs(byseq) do
    local o = p.opts
    if p.sequence == "MinionTrigger" and C[o.cardId] then current = p
    elseif p.sequence == "AbilityEffect" and o.kind == "deathrattle" and C[o.cardId] then current = p
    elseif p.sequence == "AbilityEffect" and not o.secret and not o.source then
      o.owner = current or (mainCard and main) or nil
    end
  end
  for _, p in ipairs(plans) do
    local o = p.opts
    if p.sequence == "AbilityEffect" and o and not o.secret and not o.source and not o.seq then
      o.owner = mainCard and main or nil      -- read off the board afterwards: the action's own
    end
  end
  -- 2. the action's own recipe
  if main and main.opts then
    local o = main.opts
    local r, anchor, on
    if main.sequence == "PlaySpell" and not o.countered then
      r = Sig.For(o.cardId, "spell"); on = "spell"
      if r and Ch and Ch.SpellBeats then anchor = Ch.SpellBeats(o).launch end
    elseif main.sequence == "PlayMinion" then
      r = Sig.For(o.cardId, "play"); on = "play"
      if r and Ch and Ch.PlayBeats then anchor = Ch.PlayBeats().land end
    elseif main.sequence == "HeroPower" then
      r = Sig.For(o.cardId, "power"); on = "power"; anchor = 0
    end
    -- a recipe with only hits (Multi-Shot, Unleash) still owns its beats
    if not r and o.cardId and C[o.cardId] and main.sequence ~= "Attack" then
      r, on = C[o.cardId], "spell"
      anchor = (main.sequence == "PlaySpell" and Ch and Ch.SpellBeats and Ch.SpellBeats(o).launch)
        or (main.sequence == "PlayMinion" and Ch and Ch.PlayBeats and Ch.PlayBeats().land) or 0
    end
    if r and anchor and not (main.sequence == "PlaySpell" and o.countered) then
      -- (the opponent's `hold` is added by PlanSecrets: own seconds here)
      local origin = { side = o.mine == false and "foe" or "self", isHero = true }
      if main.sequence == "PlayMinion" then origin = { side = o.mine == false and "foe" or "self", index = o.slot } end
      local own = shapeFor(r, o.cardId, anchor, plans, main, origin, main, counts)
      o.sig = o.cardId
      o.sigSettle = anchor + Sig.Length(r, on)
      -- what the recipe reads: the victims it pulls in, where a stolen minion goes
      local victims = {}
      local claimsDestroy = false
      for _, g in ipairs(r.beats or {}) do if g.kinds.destroy then claimsDestroy = true end end
      for _, p in ipairs(own) do
        if p.opts.kind == "destroy" then victims[#victims + 1] = { side = p.opts.side, index = p.opts.index } end
        if p.opts.kind == "steal" and p.opts.fromSide then
          o.glide = { fromSide = p.opts.fromSide, fromIndex = p.opts.fromIndex, toSide = p.opts.side, toIndex = p.opts.index }
        end
      end
      --[[ A minion with a deathrattle that died of it has no destroy beat
           (its deathrattle's beat is its own), but it is a victim all the
           same: Twisting Nether pulls it in, Brawl does not crown it. ]]
      if claimsDestroy then
        for _, p in ipairs(plans) do
          local q = p.opts
          if p.sequence == "AbilityEffect" and q and q.kind == "deathrattle" and not q.secret and q.side and q.index then
            local dup = false
            for _, v in ipairs(victims) do if v.side == q.side and v.index == q.index then dup = true end end
            if not dup then victims[#victims + 1] = { side = q.side, index = q.index } end
          end
        end
      end
      o.victims = victims
    end
  end
  -- 3. each recipe'd trigger and deathrattle, anchored on its own beat
  for _, p in ipairs(plans) do
    local o = p.opts
    if p.sequence == "MinionTrigger" and o and Sig.For(o.cardId) then
      shapeFor(C[o.cardId], o.cardId, o.at or 0.3, plans, nil, { side = o.side, index = o.index }, p, counts)
      o.sig = o.cardId
    elseif p.sequence == "AbilityEffect" and o and o.kind == "deathrattle" and Sig.For(o.cardId) then
      shapeFor(C[o.cardId], o.cardId, o.at or 0.48, plans, nil, { side = o.side, index = o.index }, p, counts)
      o.sig = o.cardId
    end
  end
  --[[ 4. A NUMBER LANDS WITH WHAT DRAWS IT. A beat a signature draws (a
       knife the Juggler throws, a bomb a Boom Bot lobs) shows its own
       number when it hits; the action's own impact must not show it first
       -- an Unleash the Hounds used to show every knife's damage as the
       spell was cast, before a single knife had left. ]]
  if main and main.opts then
    local first
    for _, p in ipairs(plans) do
      local o = p.opts
      if p.sequence == "AbilityEffect" and o and o.seq and not o.secret and not o.merged
         and (o.sig or (o.source and C[o.source] and C[o.source].hit and C[o.source].hit.kinds[o.kind])) then
        if not first or o.seq < first then first = o.seq end
      end
    end
    if first and (not main.opts.uptoSeq or main.opts.uptoSeq > first - 1) then main.opts.uptoSeq = first - 1 end
  end
end

-- ============================================================== checking

--[[ Every problem with the table (tests/test_signature.lua): a card that is
     not in the pool, a block or a place or a sheet that does not exist, a
     beat kind the Director never plans. ]]
Sig.KINDS = { damage = true, heal = true, destroy = true, summon = true, steal = true, freeze = true,
  buff = true, bounce = true, transform = true, card = true, discard = true, armor = true,
  silence = true, battlecry = true, deathrattle = true, weapon = true, mana = true, fatigue = true }
Sig.PLACES = { caster = true, target = true, self = true, point = true, source = true, enemyHero = true,
  ownHero = true, centre = true, deck = true, ring = true }

function Sig.Validate(blocks)
  local problems = {}
  local function bad(id, msg) problems[#problems + 1] = tostring(id) .. ": " .. msg end
  local FB = ns.Flipbook
  local function checkStep(id, s, where)
    if type(s.t) ~= "number" then bad(id, where .. " step without a time") end
    if blocks and not blocks[s.b] then bad(id, where .. " names an unknown block '" .. tostring(s.b) .. "'") end
    for _, k in ipairs({ "at", "from", "to" }) do
      if s[k] and not Sig.PLACES[s[k]] then bad(id, where .. " names an unknown place '" .. tostring(s[k]) .. "'") end
    end
    for name in pairs(sheetsOfStep(s, {})) do
      if not (FB and FB.SHEETS[name]) then bad(id, where .. " names a missing sheet '" .. tostring(name) .. "'") end
      if Sig.UNUSED[name] then bad(id, where .. " draws '" .. name .. "', which the release prunes") end
    end
    for _, k in ipairs({ "school", "tint" }) do
      if s[k] and type(s[k]) == "string" and not Sig.Tint(s[k]) then bad(id, where .. " names an unknown tint '" .. s[k] .. "'") end
    end
    for _, l in ipairs(s.layers or {}) do
      if l.tint and type(l.tint) == "string" and not Sig.Tint(l.tint) then bad(id, where .. " layer tint '" .. l.tint .. "'") end
    end
    if s.land then checkStep(id, merge(s.land, { t = 0, b = "burst" }), where .. " landing") end
  end
  for id, r in pairs(C) do
    local printed = ns.PrintedCards and ns.PrintedCards[id]
    if not printed then bad(id, "is not in the card pool") end
    if r.tier ~= "bespoke" and r.tier ~= "variant" then bad(id, "has no tier") end
    local any = r.hit ~= nil
    for on in pairs(ANCHORS) do
      for i, s in ipairs(r[on] or {}) do any = true; checkStep(id, s, on .. "[" .. i .. "]") end
    end
    for i, s in ipairs(r.hit and r.hit.steps or {}) do checkStep(id, s, "hit[" .. i .. "]") end
    for k in pairs(r.hit and r.hit.kinds or {}) do if not Sig.KINDS[k] then bad(id, "hit kind '" .. k .. "'") end end
    for _, g in ipairs(r.beats or {}) do
      for k in pairs(g.kinds or {}) do if not Sig.KINDS[k] then bad(id, "beat kind '" .. k .. "'") end end
      -- minions appear in the order the engine summoned them (docs/55)
      if g.kinds.summon and g.order and g.order ~= "seq" then bad(id, "re-orders summons (" .. g.order .. ")") end
    end
    if not any then bad(id, "draws nothing") end
  end
  return problems
end

return Sig
