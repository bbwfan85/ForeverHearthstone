--[[ tests/test_secretreveal.lua -- nothing that happens on the table is silent.

  THE BUG CLASS. "Secrets disappear, not doing any effect": every Secret
  triggered and did its job in the engine, and nothing on screen said so. The
  gem vanished on the next redraw, Counterspell's victim simply never went
  off, Ice Block's hero simply did not die. The same class covered the
  opponent's turn: a Hellfire, a Secret's damage, a weapon breaking, armour --
  numbers changed on their own, with no beat pointing at them.

  Two detectors, both generic:

  1. THE SECRET MATRIX. Every entry in ns.Scripts with a `secret` block --
     enumerated, never listed by hand -- is armed and set off by a recipe for
     its trigger event, from both seats ("my Secret" and "their Secret"). The
     plan must show the card being revealed, for both players, BEFORE the blow
     it interrupts lands and before any number its own effect caused, and must
     put it in the history. A new Secret whose trigger event has no recipe
     here fails: add the recipe, do not skip it.

  2. NO SILENT OUTCOME. A broad matrix of actions -- every collectible card
     played onto a busy table, attacks, every class's hero power, end of turn
     with triggers -- compares what a player can SEE before and after (hero
     health and armour, weapons, minions and their stats, hand and Secret
     counts, crystals, freezes) and requires every change to be covered by a
     plan beat that points at that entity or that side. The allowlist below
     is the only way out, and every entry says why.
]]
local H = require("tests.harness")

-- ------------------------------------------------------------------ helpers

local OWNER, ACTOR = 2, 1

--[[ A stage that records what was asked of it and when. Every method exists
     and returns nothing, so the choreography runs exactly as it does on the
     board, minus the frames. `tag` says which plan made the call. ]]
local function recorder(log, clock, tag)
  return setmetatable({}, { __index = function(_, method)
    return function(_, ...)
      log[#log + 1] = { method = method, tag = tag, t = clock.t, args = { ... } }
      return nil
    end
  end })
end

-- Play the plans the way Main:RunPlans does (all at once, speed 1), recording.
local function perform(ns, plans)
  local log, clock, running = {}, { t = 0 }, {}
  for _, plan in ipairs(plans) do
    ns.Director.Run({ plan }, recorder(log, clock, plan), function(tl)
      tl:Start(); running[#running + 1] = tl
    end)
  end
  local dt = 1 / 120
  for _ = 1, 120 * 30 do
    if #running == 0 then break end
    clock.t = clock.t + dt
    local alive = {}
    for _, tl in ipairs(running) do if tl:Tick(dt) then alive[#alive + 1] = tl end end
    running = alive
  end
  return log
end

local MAIN = { PlayMinion = true, PlaySpell = true, HeroPower = true, Attack = true }
local function mainOf(plans)
  for _, p in ipairs(plans) do if MAIN[p.sequence] then return p end end
end

-- Arm `ids` for OWNER by playing them from hand, as a player does.
local function armed(ns, H, ids)
  local g = H.NewGame()
  H.SetActive(g, OWNER); H.Mana(g, OWNER, 10)
  local guards = { H.Put(g, OWNER, "CS2_182"), H.Put(g, OWNER, "CS2_120") }   -- 4/5 and 2/3
  for _, id in ipairs(ids) do
    local hand = H.Hand(g, OWNER, id)
    local ok, why = ns.Actions.Run(g, OWNER, { kind = "PLAY_CARD", handIndex = hand })
    if not ok then error(("could not arm %s: %s"):format(id, tostring(why)), 2) end
  end
  local attacker = H.Put(g, ACTOR, "CS2_182")
  H.SetActive(g, ACTOR); H.Mana(g, ACTOR, 10)
  return g, { guards = guards, attacker = attacker }
end

local function spell(g, id, target)
  local hand = H.Hand(g, ACTOR, id)
  return { kind = "PLAY_CARD", handIndex = hand, targetId = target and target.instanceId }
end

--[[ HOW TO SET EACH TRIGGER OFF, by the event a Secret listens for. Several
     recipes per event, because a Secret's condition picks among them (Snake
     Trap wants a minion attacked, Vaporize a hero). Keyed by event, not by
     card: a new Secret on a known event is covered for free. ]]
local RECIPES = {
  PRE_ATTACK = {
    function(g, c) return { kind = "ATTACK", attackerId = c.attacker.instanceId, targetId = g.players[OWNER].hero.instanceId } end,
    function(g, c) return { kind = "ATTACK", attackerId = c.attacker.instanceId, targetId = c.guards[2].instanceId } end,
  },
  SPELL_CAST = {
    function(g, c) return spell(g, "CS2_029", c.guards[1]) end,                  -- Fireball a minion
    function(g) return spell(g, "CS2_029", g.players[OWNER].hero) end,
  },
  AFTER_MINION_PLAYED = {
    function(g) return { kind = "PLAY_CARD", handIndex = H.Hand(g, ACTOR, "CS2_182"), position = 1 } end,
  },
  MINION_DIED = {
    function(g, c) return spell(g, "CS2_076", c.guards[2]) end,                  -- Assassinate
  },
  DAMAGE_DEALT = {
    function(g) return spell(g, "CS2_029", g.players[OWNER].hero) end,
  },
  PRE_DAMAGE = {
    function(g) g.players[OWNER].hero.damage = 27; return spell(g, "CS2_029", g.players[OWNER].hero) end,
  },
}

local function secretIds(ns)
  local ids = {}
  for id, s in pairs(ns.Scripts) do
    if type(s) == "table" and s.secret then ids[#ids + 1] = id end
  end
  table.sort(ids)
  return ids
end

local function stillArmed(g, id)
  for _, s in ipairs(g.players[OWNER].secrets or {}) do if s.cardId == id then return true end end
  return false
end

local visible   -- below: what a player can see

local function revealedSeq(ns, g, since, id)
  for _, ev in ipairs(g.bus.log) do
    if ev.seq > since and ev.event == ns.EVENT.SECRET_REVEALED and ev.cardId == id then return ev.seq end
  end
end

-- Set `id` off. Returns game, action, before, reveal seq and what the table
-- looked like just before -- or nil when no recipe worked.
local function trigger(ns, id)
  local on = ns.Scripts[id].secret.on
  for _, recipe in ipairs(RECIPES[on] or {}) do
    local g, c = armed(ns, H, { id })
    local action = recipe(g, c)
    local before = ns.Director.Before(g, ACTOR, action)
    local seen = visible(g)
    local ok = ns.Actions.Run(g, ACTOR, action)
    local seq = ok and revealedSeq(ns, g, before.eventSeq, id)
    if seq and not stillArmed(g, id) then return g, action, before, seq, seen end
  end
end

-- ------------------------------------------------- what a player can see

visible = function(g)
  local s = {}
  for side = 1, 2 do
    local p = g.players[side]
    local w = p.weapon
    local v = { heroId = p.hero.instanceId, hp = p.hero:Health(), armor = p.hero.armor or 0,
      frozen = p.hero.frozen and true or false,
      weapon = w and (w.cardId .. ":" .. w:Health() .. ":" .. g:AttackValue(w)) or "-",
      hand = #p.hand, secrets = #(p.secrets or {}), maxMana = p.maxMana, minions = {} }
    for _, m in ipairs(p.board) do
      v.minions[m.instanceId] = { cardId = m.cardId, atk = g:AttackValue(m), hp = m:Health(),
        maxHp = m:MaxHealth(), frozen = m.frozen and true or false }
    end
    s[side] = v
  end
  return s
end

local function changes(a, b)
  local out = {}
  local function add(side, what, id) out[#out + 1] = { side = side, what = what, id = id } end
  for side = 1, 2 do
    local x, y = a[side], b[side]
    if x.hp ~= y.hp or x.armor ~= y.armor then add(side, "hero", x.heroId) end
    -- ALLOWED: thawing (true -> false) is the redraw's; only a NEW freeze needs a beat
    if y.frozen and not x.frozen then add(side, "freeze", x.heroId) end
    if x.weapon ~= y.weapon then add(side, "weapon") end
    if x.hand ~= y.hand then add(side, "hand") end
    if x.secrets ~= y.secrets then add(side, "secrets") end
    if x.maxMana ~= y.maxMana then add(side, "mana") end
    for id, m in pairs(x.minions) do
      local n = y.minions[id]
      if not n then add(side, "gone", id)
      else
        if n.cardId ~= m.cardId or n.atk ~= m.atk or n.hp ~= m.hp or n.maxHp ~= m.maxHp then add(side, "stats", id) end
        if n.frozen and not m.frozen then add(side, "freeze", id) end
      end
    end
    for id in pairs(y.minions) do
      if not x.minions[id] then add(side, "new", id) end
    end
  end
  return out
end

--[[ What the plans account for. A beat covers the entity it points at; a beat
     on a hero covers that whole side's hero-level state (its health, armour,
     weapon, crystals and hand -- the things drawn around the portrait); a
     revealed Secret covers its side's Secret count; the action's own beat
     covers what it was aimed at and the hand, crystals and Secrets of the
     player who made it. ]]
local function coverage(ns, g, plans, me, player, before, action)
  local ids, sides, secrets = {}, { {}, {} }, {}
  local function sideNum(s) return s == "self" and me or (3 - me) end
  for _, p in ipairs(plans) do
    local o = p.opts or {}
    if p.sequence == "AbilityEffect" then
      if o.instanceId then ids[o.instanceId] = true end
      if o.isHero and o.side then sides[sideNum(o.side)].all = true end
      --[[ A card's beat also covers the hand it came from or went to: a
           minion pulled out of a hand (Ancestor's Call) or sent back to one
           (Sap, Vanish) changes that hand's count, and the beat is where the
           eye already is. ]]
      for side = 1, 2 do
        if o.instanceId and before.handIds and before.handIds[side] and before.handIds[side][o.instanceId] then
          sides[side].hand = true
        end
        if o.kind == "bounce" then
          for _, c in ipairs(g.players[side].hand) do
            if c.instanceId == o.instanceId then sides[side].hand = true end
          end
        end
      end
    elseif p.sequence == "MinionTrigger" then
      local e = o.side and o.index and g.players[sideNum(o.side)].board[o.index]
      if e then ids[e.instanceId] = true end
    elseif p.sequence == "SecretReveal" then
      secrets[sideNum(o.side)] = true
    end
  end
  local main = mainOf(plans)
  if main then
    local aimed = { before.playedInstanceId or false, before.targetId or false,
                    before.attacker and before.attacker.instanceId or false,
                    before.defender and before.defender.instanceId or false }
    for _, id in ipairs(aimed) do
      if id then ids[id] = true end
    end
    -- a redirected attack hits someone else (Misdirection, Noble Sacrifice)
    for _, ev in ipairs(g.bus.log) do
      if ev.seq > before.eventSeq and ev.event == ns.EVENT.ATTACK_DECLARED and ev.defenderId then ids[ev.defenderId] = true end
    end
    local mine = sides[player]
    mine.hand, mine.secrets, mine.cost = true, true, true
    local printed = before.playedCardId and g:Printed(before.playedCardId)
    if (printed and printed.type == ns.CARDTYPE.WEAPON) or main.sequence == "HeroPower"
       or (before.attacker and before.attacker.instanceId == g.players[player].hero.instanceId) then
      mine.weapon = true
    end
    -- a hero power is aimed at its own hero when it has no target (armour, a dagger)
    if main.sequence == "HeroPower" and not before.targetId then mine.all = true end
  end
  -- ALLOWED: cards drawn are shown by the draw animation (Controller drawEvents)
  -- and cards burned by a full hand by the burn (burnEvents), not by a plan beat.
  local drew = {}
  for _, ev in ipairs(g.bus.log) do
    if ev.seq > before.eventSeq and (ev.event == ns.EVENT.CARD_DRAWN or ev.event == ns.EVENT.CARD_BURNED) then
      local who = ev.player
      if not who and ev.entityId then
        for side = 1, 2 do
          for _, c in ipairs(g.players[side].hand) do if c.instanceId == ev.entityId then who = side end end
        end
      end
      drew[who or 0] = true
    end
  end
  return function(c)
    local s = sides[c.side]
    if c.id and ids[c.id] then return true end
    if c.what == "secrets" then return secrets[c.side] or s.secrets end
    if c.what == "hand" then return s.all or s.hand or drew[c.side] or drew[0] end
    -- ALLOWED: the turn's own crystal refill is the turn changing hands
    if c.what == "mana" then return s.all or action.kind == "END_TURN" end
    if c.what == "weapon" then return s.all or s.weapon end
    if c.what == "hero" or (c.what == "freeze" and c.id == nil) then return s.all end
    if c.what == "freeze" and c.id then
      for side = 1, 2 do if g.players[side].hero.instanceId == c.id then return s.all end end
    end
    return false
  end
end

local function silent(ns, g, plans, me, player, before, action, a, b)
  local covered = coverage(ns, g, plans, me, player, before, action)
  local out = {}
  for _, c in ipairs(changes(a, b)) do
    if not covered(c) then out[#out + 1] = ("%s on side %d%s"):format(c.what, c.side, c.id and (" (#" .. c.id .. ")") or "") end
  end
  return out
end

-- =========================================================== 1. the Secrets

H.suite("secret reveal: every Secret is shown, before what it interrupts, for both players", function(ns, H)
  local ids = secretIds(ns)
  H.ok(#ids >= 17, "the Secret pool is enumerated from ns.Scripts")
  for _, id in ipairs(ids) do
    local on = ns.Scripts[id].secret.on
    H.ok(RECIPES[on] ~= nil, id .. ": a recipe exists for its trigger event " .. tostring(on))
    local g, action, before, seq, seen = trigger(ns, id)
    H.ok(g ~= nil, id .. ": some recipe sets it off")
    if g then
      H.noEngineErrors(g, id)
      for _, me in ipairs({ OWNER, ACTOR }) do
        local who = id .. (me == OWNER and " (my Secret)" or " (their Secret)")
        local plans = ns.Director.New({ player = me }):Plan(g, ACTOR, action, before)
        local reveal
        for _, p in ipairs(plans) do
          if p.sequence == "SecretReveal" and p.opts.cardId == id then reveal = p end
        end
        H.ok(reveal ~= nil, who .. ": a reveal beat shows the card")
        if reveal then
          H.eq(reveal.opts.side, me == OWNER and "self" or "foe", who .. ": beside its owner's hero")
          local owned = 0
          for _, p in ipairs(plans) do
            if p ~= reveal and p.opts and p.opts.secret == seq then owned = owned + 1 end
          end
          H.ok(owned > 0, who .. ": its effect has a beat of its own")
        end
        local entry
        for _, r in ipairs(plans.reveals or {}) do if r.cardId == id then entry = r end end
        H.ok(entry ~= nil, who .. ": it goes into the history")
        H.eq(entry and entry.mine, me == OWNER, who .. ": history knows whose it was")

        -- TIMING, measured by playing the plans
        local log = perform(ns, plans)
        local popAt
        for _, call in ipairs(log) do
          if call.method == "PopSecret" and call.args[2] == id then popAt = popAt or call.t end
        end
        H.ok(popAt ~= nil, who .. ": the gem pops and the card comes up")
        if popAt then
          local main = mainOf(plans)
          local interrupts = on == "PRE_ATTACK" or on == "SPELL_CAST" or on == "PRE_DAMAGE"
          for _, call in ipairs(log) do
            if call.method == "Impact" and call.t < popAt - 1e-6 then
              local upto = call.args[1]
              -- nothing the Secret caused may be shown before the Secret is
              H.ok(upto ~= nil and upto < seq, who .. (": a %s beat at %.2fs shows numbers before the reveal at %.2fs")
                :format(call.tag.sequence, call.t, popAt))
            end
            --[[ An interrupting Secret's effect (armour, a redirect, a summoned
                 Snake) lands while its card is up, and the blow lands after
                 that -- not merely after the card started to appear. ]]
            if interrupts and call.method == "Impact" and call.tag == main
               and call.t < popAt + ns.Director.REVEAL_EFFECT_AT - 1e-6 then
              H.ok(false, who .. (": the interrupted action's blow landed at %.2fs, before the Secret's effect at %.2fs")
                :format(call.t, popAt + ns.Director.REVEAL_EFFECT_AT))
            end
          end
        end
        local left = silent(ns, g, plans, me, ACTOR, before, action, seen, visible(g))
        H.eq(#left, 0, who .. ": silent outcome(s): " .. table.concat(left, ", "))
      end
    end
  end
end)

--[[ THE THREE PHASES (docs/55, the owner's first in-game notes: "Counterspell
     shows before the spell you cast does"). An interrupting Secret comes
     AFTER the action's opening -- the spell card shown (own at the casting
     point, theirs held up), the attacker committed to its lunge -- and
     BEFORE its resolution (the spell flies or fizzles, the blow lands, the
     attacker is destroyed or sent home); its effect lands between the two.
     An answering Secret comes after the action's blow has landed. Times are
     the moments each labelled cue fired, playing the plans. ]]
local function performLabels(ns, plans)
  local at, clock, running = {}, { t = 0 }, {}
  for _, plan in ipairs(plans) do
    ns.Director.Run({ plan }, recorder({}, clock, plan), function(tl)
      tl:Start(); running[#running + 1] = { tl = tl, plan = plan, seen = 0 }
    end)
  end
  local dt = 1 / 240
  for _ = 1, 240 * 30 do
    if #running == 0 then break end
    clock.t = clock.t + dt
    local alive = {}
    for _, r in ipairs(running) do
      local live = r.tl:Tick(dt)
      for i = r.seen + 1, #r.tl.fired do
        at[r.plan] = at[r.plan] or {}
        local lab = r.tl.fired[i]
        if not at[r.plan][lab] then at[r.plan][lab] = clock.t end
      end
      r.seen = #r.tl.fired
      if live then alive[#alive + 1] = r end
    end
    running = alive
  end
  return at
end

local OPENING = { PlaySpell = "shown", Attack = "committed" }
local RESOLVE = { PlaySpell = { "projectile", "fizzle" },
                  Attack = { "impact", "bounce", "attacker_death_burst", "stand_down" } }
local BLOW = { PlaySpell = { "damage", "effect" }, Attack = { "impact" }, PlayMinion = { "impact" },
               HeroPower = { "impact" } }

local function first(at, plan, labels)
  local best
  for _, l in ipairs(labels) do
    local t = at[plan] and at[plan][l]
    if t and (not best or t < best) then best = t end
  end
  return best
end

-- the three-phase check for one triggered Secret, from one seat; returns failures
local function SecretPhases(ns, plans, id, seq)
  local out = {}
  local on = ns.Scripts[id].secret.on
  local interrupts = on == "PRE_ATTACK" or on == "SPELL_CAST" or on == "PRE_DAMAGE"
  local at = performLabels(ns, plans)
  local main = mainOf(plans)
  local reveal, effect
  for _, p in ipairs(plans) do
    if p.sequence == "SecretReveal" and p.opts.cardId == id then reveal = p end
  end
  local rt = reveal and at[reveal] and at[reveal].secret_reveal
  for _, p in ipairs(plans) do
    if p ~= reveal and p.opts and p.opts.secret == seq and at[p] then
      local t = at[p].ability or at[p].power
      if t and (not effect or t < effect) then effect = t end
    end
  end
  if not (main and rt) then out[#out + 1] = "no reveal or no action"; return out end
  if interrupts and OPENING[main.sequence] then
    local open = at[main] and at[main][OPENING[main.sequence]]
    local resolve = first(at, main, RESOLVE[main.sequence])
    if not open or open > rt + 1e-6 then out[#out + 1] = ("opening %s at %s after the reveal at %.2f"):format(
      OPENING[main.sequence], tostring(open), rt) end
    if effect and effect < rt - 1e-6 then out[#out + 1] = ("effect %.2f before the reveal %.2f"):format(effect, rt) end
    if resolve and effect and resolve < effect - 1e-6 then out[#out + 1] = ("resolved %.2f before the effect %.2f"):format(resolve, effect) end
    if resolve and resolve < rt - 1e-6 then out[#out + 1] = ("resolved %.2f before the reveal %.2f"):format(resolve, rt) end
  elseif not interrupts then
    local blow = first(at, main, BLOW[main.sequence] or {})
    if blow and blow > rt + 1e-6 then out[#out + 1] = ("the action's blow %.2f after the answering reveal %.2f"):format(blow, rt) end
    if effect and effect < rt - 1e-6 then out[#out + 1] = ("effect %.2f before the reveal %.2f"):format(effect, rt) end
  end
  return out
end

H.suite("secret reveal: opening, then the reveal and its effect, then the resolution -- every Secret, both seats", function(ns, H)
  for _, id in ipairs(secretIds(ns)) do
    local g, action, before, seq = trigger(ns, id)
    if g then
      for _, me in ipairs({ OWNER, ACTOR }) do
        local who = id .. " " .. tostring(ns.PrintedCards[id].name) .. (me == OWNER and " (my Secret)" or " (their Secret)")
        local plans = ns.Director.New({ player = me }):Plan(g, ACTOR, action, before)
        local fails = SecretPhases(ns, plans, id, seq)
        H.eq(#fails, 0, who .. ": " .. table.concat(fails, "; "))
      end
    end
  end
end)

H.suite("secret reveal: several Secrets reveal one after another, in the order they resolved", function(ns, H)
  -- Snipe then Repentance, both on the minion being played (4/5: Snipe leaves it alive)
  local g = armed(ns, H, { "EX1_609", "EX1_379" })                 -- Snipe, Repentance
  local action = { kind = "PLAY_CARD", handIndex = H.Hand(g, ACTOR, "CS2_182"), position = 1 }
  local before = ns.Director.Before(g, ACTOR, action)
  H.ok(ns.Actions.Run(g, ACTOR, action))
  local plans = ns.Director.New({ player = ACTOR }):Plan(g, ACTOR, action, before)
  local order = {}
  for _, p in ipairs(plans) do
    if p.sequence == "SecretReveal" then order[#order + 1] = p end
  end
  H.eq(#order, 2, "both are revealed")
  table.sort(order, function(x, y) return x.opts.seq < y.opts.seq end)
  if #order == 2 then
    H.ok(order[2].opts.at >= order[1].opts.at + ns.Director.REVEAL_SECONDS - 1e-6,
      "the second waits for the first to have been read")
  end
  H.eq(#(plans.reveals or {}), 2, "and both go into the history")
end)

H.suite("secret reveal: a countered spell fizzles, a stopped attack never lands", function(ns, H)
  local g, action, before = trigger(ns, "EX1_287")                  -- Counterspell
  local plans = ns.Director.New({ player = ACTOR }):Plan(g, ACTOR, action, before)
  H.ok(mainOf(plans).opts.countered, "the spell is shown fizzling, not flying")
  g, action, before = trigger(ns, "EX1_611")                        -- Freezing Trap
  plans = ns.Director.New({ player = ACTOR }):Plan(g, ACTOR, action, before)
  local main = mainOf(plans)
  H.ok(main.opts.cancelled and main.opts.attackerBounced, "the attacker goes back to the hand")
  H.ok((main.opts.stopAt or 0) >= ns.Director.REVEAL_EFFECT_AT - 1e-6, "while the Secret's card is up")
  g, action, before = trigger(ns, "EX1_594")                        -- Vaporize
  main = mainOf(ns.Director.New({ player = OWNER }):Plan(g, ACTOR, action, before))
  H.ok(main.opts.cancelled and main.opts.attackerDied, "Vaporize destroys the attacker before it swings")
end)

-- ===================================================== rulings fixed with it

--[[ hearthstone.wiki.gg, GvG-era wording: a Secret whose effect would do
     nothing does not trigger -- it stays hidden. Each of these was consumed
     for nothing before (the gem vanished, nothing happened). ]]
H.suite("secret rulings: a Secret with nothing to do stays armed", function(ns, H)
  -- Duplicate with a full hand
  local g, c = armed(ns, H, { "FP1_018" })
  while #g.players[OWNER].hand < ns.RULES.HAND_LIMIT do H.Hand(g, OWNER, "CS2_182") end
  H.ok(ns.Actions.Run(g, ACTOR, spell(g, "CS2_076", c.guards[2])))
  H.ok(stillArmed(g, "FP1_018"), "Duplicate does not trigger with a full hand")
  H.noEngineErrors(g, "duplicate")

  --[[ Redemption with no room: the dying minion's Deathrattle refilled the
       board first. The Golem is in play BEFORE the Secret, so its Deathrattle
       resolves first (triggers go in the order things entered play). ]]
  g = H.NewGame()
  H.SetActive(g, OWNER); H.Mana(g, OWNER, 10)
  local golem = H.Put(g, OWNER, "EX1_556")                         -- Harvest Golem
  while #g.players[OWNER].board < ns.RULES.BOARD_SLOTS do H.Put(g, OWNER, "CS2_120") end
  H.ok(ns.Actions.Run(g, OWNER, { kind = "PLAY_CARD", handIndex = H.Hand(g, OWNER, "EX1_136") }))
  H.SetActive(g, ACTOR); H.Mana(g, ACTOR, 10)
  H.ok(ns.Actions.Run(g, ACTOR, spell(g, "CS2_076", golem)))
  H.eq(#g.players[OWNER].board, ns.RULES.BOARD_SLOTS, "the Damaged Golem took the slot")
  H.ok(stillArmed(g, "EX1_136"), "Redemption does not trigger with a full board")
  H.noEngineErrors(g, "redemption")

  -- Mirror Entity after Snipe killed the minion
  g = armed(ns, H, { "EX1_609", "EX1_294" })
  local before = #g.players[OWNER].board
  H.ok(ns.Actions.Run(g, ACTOR, { kind = "PLAY_CARD", handIndex = H.Hand(g, ACTOR, "CS2_120"), position = 1 }))
  H.notOk(stillArmed(g, "EX1_609"), "Snipe killed the River Crocolisk")
  H.ok(stillArmed(g, "EX1_294"), "Mirror Entity does not copy a minion that is already dead")
  H.eq(#g.players[OWNER].board, before, "and nothing was copied")
  H.noEngineErrors(g, "mirror entity")

  -- Snipe on a minion already mortally wounded: the condition itself
  g = H.NewGame()
  local m = H.Put(g, ACTOR, "CS2_120")
  local C = ns.Conditions.predicates
  H.ok(C.PayloadEntityAlive(g, { payload = { entity = m } }), "a live minion can be Sniped")
  m.damage = m:MaxHealth()
  H.notOk(C.PayloadEntityAlive(g, { payload = { entity = m } }), "a mortally wounded one cannot")

  -- Misdirection with nobody else to hit: a hero swinging at an empty table
  g = H.NewGame()
  H.SetActive(g, OWNER); H.Mana(g, OWNER, 10)
  H.ok(ns.Actions.Run(g, OWNER, { kind = "PLAY_CARD", handIndex = H.Hand(g, OWNER, "EX1_533") }))
  H.SetActive(g, ACTOR); H.Mana(g, ACTOR, 10)
  H.ok(ns.Actions.Run(g, ACTOR, { kind = "PLAY_CARD", handIndex = H.Hand(g, ACTOR, "CS2_106") }))   -- Fiery War Axe
  local hp = g.players[OWNER].hero:Health()
  H.ok(ns.Actions.Run(g, ACTOR, { kind = "ATTACK", attackerId = g.players[ACTOR].hero.instanceId,
    targetId = g.players[OWNER].hero.instanceId }))
  H.ok(stillArmed(g, "EX1_533"), "Misdirection does not trigger with no other character to hit")
  H.eq(g.players[OWNER].hero:Health(), hp - 3, "and the axe lands where it was swung")
  H.noEngineErrors(g, "misdirection")
end)

-- ======================================================= 2. no silent outcome

local function busyTable(ns, H)
  local g = H.NewGame()
  H.SetActive(g, ACTOR); H.Mana(g, ACTOR, 10)
  for _, side in ipairs({ ACTOR, OWNER }) do
    H.Put(g, side, "CS2_182"); H.Put(g, side, "CS2_120"); H.Put(g, side, "CS2_172")   -- 4/5, 2/3, 3/2
    g.players[side].hero.damage = 10
    g.players[side].maxMana = 6
  end
  H.Mana(g, ACTOR, 10)
  return g
end

-- The first legal target, preferring an enemy minion, then an enemy hero.
local function pickTarget(ns, g, card, mode)
  if not ns.Targeting.NeedsTarget(g, card, ACTOR, mode) then return nil end
  local legal = ns.Targeting.LegalTargets(g, card, ACTOR, mode)
  for _, e in ipairs(legal) do if e.controller == OWNER and e.printed.type == ns.CARDTYPE.MINION then return e end end
  for _, e in ipairs(legal) do if e.controller == OWNER then return e end end
  return legal[1]
end

local function check(ns, H, g, me, action, label, failures)
  local before = ns.Director.Before(g, ACTOR, action)
  local a = visible(g)
  local ok = ns.Actions.Run(g, ACTOR, action)
  if not ok then return false end
  local b = visible(g)
  local plans = ns.Director.New({ player = me }):Plan(g, ACTOR, action, before)
  local left = silent(ns, g, plans, me, ACTOR, before, action, a, b)
  if #left > 0 then failures[#failures + 1] = label .. ": " .. table.concat(left, ", ") end
  --[[ NOTHING IS EVER SHOWN AS A CARD THAT IS NOT ONE (docs/55: a Jaina card
       burned in the middle of the table). A discard carries the card that was
       discarded; a conjured card's beat carries that card, or nothing for
       theirs -- never a hero or hero power, never a hole. ]]
  local Cho = ns.Choreography
  for _, p in ipairs(plans) do
    local o = p.opts
    if p.sequence == "AbilityEffect" and o.kind == "discard" and not Cho.IsCardId(o.cardId) then
      failures[#failures + 1] = label .. ": a discard beat carries " .. tostring(o.cardId)
    elseif p.sequence == "AbilityEffect" and o.kind == "card" and o.cardId ~= false and not Cho.IsCardId(o.cardId) then
      failures[#failures + 1] = label .. ": a conjured-card beat carries " .. tostring(o.cardId)
    end
  end
  return true
end

H.suite("no silent outcome: every collectible card played onto a busy table", function(ns, H)
  local ids = {}
  for id, p in pairs(ns.PrintedCards) do
    if p.collectible and (p.type == "MINION" or p.type == "SPELL" or p.type == "WEAPON") then ids[#ids + 1] = id end
  end
  table.sort(ids)
  local failures, played = {}, 0
  for _, id in ipairs(ids) do
    for _, me in ipairs({ ACTOR, OWNER }) do
      local g = busyTable(ns, H)
      local hand, card = H.Hand(g, ACTOR, id)
      local mode = ns.Targeting.ModesOf(card) and 1 or nil
      local target = pickTarget(ns, g, card, mode)
      local action = { kind = "PLAY_CARD", handIndex = hand, position = 2, mode = mode,
                       targetId = target and target.instanceId }
      if check(ns, H, g, me, action, id .. (me == ACTOR and " (mine)" or " (theirs)"), failures) then
        played = played + 1
      end
    end
  end
  H.ok(played > 600, ("the matrix actually played cards (%d)"):format(played))
  H.eq(#failures, 0, "silent outcomes:\n      " .. table.concat(failures, "\n      "))
end)

H.suite("no silent outcome: attacks, hero powers and the end of a turn", function(ns, H)
  local failures = {}
  for _, me in ipairs({ ACTOR, OWNER }) do
    local tag = me == ACTOR and " (mine)" or " (theirs)"
    -- minion into minion, minion into hero, a hero with a weapon
    local g = busyTable(ns, H)
    local yeti = g.players[ACTOR].board[1]
    H.ok(check(ns, H, g, me, { kind = "ATTACK", attackerId = yeti.instanceId,
      targetId = g.players[OWNER].board[3].instanceId }, "minion trade" .. tag, failures))
    g = busyTable(ns, H)
    H.ok(check(ns, H, g, me, { kind = "ATTACK", attackerId = g.players[ACTOR].board[1].instanceId,
      targetId = g.players[OWNER].hero.instanceId }, "minion face" .. tag, failures))
    g = busyTable(ns, H)
    H.ok(ns.Actions.Run(g, ACTOR, { kind = "PLAY_CARD", handIndex = H.Hand(g, ACTOR, "CS2_106") }))
    H.ok(check(ns, H, g, me, { kind = "ATTACK", attackerId = g.players[ACTOR].hero.instanceId,
      targetId = g.players[OWNER].board[3].instanceId }, "hero swing" .. tag, failures))
    -- every class's hero power
    for _, class in ipairs({ "MAGE", "PRIEST", "WARRIOR", "ROGUE", "HUNTER", "PALADIN", "SHAMAN", "WARLOCK", "DRUID" }) do
      g = H.NewGame({ class1 = class })
      H.SetActive(g, ACTOR); H.Mana(g, ACTOR, 10)
      H.Put(g, ACTOR, "CS2_182"); H.Put(g, OWNER, "CS2_182")
      g.players[ACTOR].hero.damage = 5; g.players[OWNER].hero.damage = 5
      local power = g.players[ACTOR].heroPower
      local target = pickTarget(ns, g, power, nil)
      H.ok(check(ns, H, g, me, { kind = "HERO_POWER", targetId = target and target.instanceId },
        class .. " hero power" .. tag, failures), class .. " hero power is usable")
    end
    -- end of turn with end-of-turn and start-of-turn triggers on both sides
    g = busyTable(ns, H)
    H.Put(g, ACTOR, "EX1_298")                      -- Ragnaros: 8 to a random enemy
    H.Put(g, ACTOR, "EX1_597")                      -- Imp Master: 1 to itself, an Imp
    H.ok(check(ns, H, g, me, { kind = "END_TURN" }, "end of turn" .. tag, failures))
  end
  H.eq(#failures, 0, "silent outcomes:\n      " .. table.concat(failures, "\n      "))
end)

-- ============================================== the opponent's card is read

--[[ "Too fast, lack of animation": the opponent's played card is held up,
     face up and large, for FOE_CARD_HOLD before it resolves -- spells and
     minions alike -- and everything the card causes waits for it. Your own
     card is not held: you know what you played. A Secret is held only
     briefly, face down, as there is nothing to read. ]]
H.suite("opponent's card: held up to be read before it resolves, yours is not", function(ns, H)
  local D = ns.Director
  H.ok(D.FOE_CARD_HOLD >= 1.2 and D.FOE_CARD_HOLD <= 1.5, "held for 1.2-1.5s")
  H.ok(D.FOE_SECRET_HOLD < D.FOE_CARD_HOLD, "a face-down Secret only briefly")
  for _, case in ipairs({ { "CS2_182", "PlayMinion" }, { "CS2_025", "PlaySpell" }, { "EX1_130", "PlaySpell" } }) do
    local id, sequence = case[1], case[2]
    for _, me in ipairs({ OWNER, ACTOR }) do
      local g = busyTable(ns, H)
      local action = { kind = "PLAY_CARD", handIndex = H.Hand(g, ACTOR, id), position = 1 }
      local before = D.Before(g, ACTOR, action)
      H.ok(ns.Actions.Run(g, ACTOR, action))
      local plans = D.New({ player = me }):Plan(g, ACTOR, action, before)
      local main = mainOf(plans)
      H.eq(main and main.sequence, sequence, id)
      local want = me == ACTOR and 0 or (id == "EX1_130" and D.FOE_SECRET_HOLD or D.FOE_CARD_HOLD)
      H.eq(main and main.opts.hold or 0, want, id .. (me == ACTOR and ": yours is not held" or ": theirs is held"))
      -- the player's own setting (Settings > General) replaces the default:
      -- a chosen length, or 0 for "do not hold it up"; a Secret is never longer
      for _, chosen in ipairs({ 0, 0.3, 1.5 }) do
        local dir = D.New({ player = me }); dir.foeCardHold = chosen
        local m = mainOf(dir:Plan(g, ACTOR, action, before))
        local expect = me == ACTOR and 0 or (id == "EX1_130" and math.min(D.FOE_SECRET_HOLD, chosen) or chosen)
        H.eq(m and m.opts.hold or 0, expect, id .. ": held for the chosen " .. chosen)
      end
      -- the held time is real: the card's own sequence is longer by it, and its
      -- effects (Arcane Explosion's damage) wait for it
      local log = perform(ns, plans)
      local first
      for _, call in ipairs(log) do
        if call.method == "Impact" or call.method == "AbilityBurst" then first = first or call.t end
      end
      if first and want > 0 then
        H.ok(first >= want - 1e-6, ("%s: nothing lands while it is being read (%.2fs)"):format(id, first))
      end
    end
  end
end)
