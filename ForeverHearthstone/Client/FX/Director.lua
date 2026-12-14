--[[ Client/FX/Director.lua

  WHAT TO PLAY, AND WHEN.

  Client/FX/Choreography.lua knows how a minion lands, how a pack cracks and how
  the rope burns. Until now nothing decided WHICH of those to play during a
  match, so the whole library sat unused while real games happened in silence.
  This is that decision, and it is pure: no WoW API, no frames, no timers of its
  own -- it is handed actions and elapsed time and returns a plan.

  That means the feel of a turn is testable. "Playing a minion animates the
  minion that was played", "the rope starts fifteen seconds before the turn
  ends, once", "nothing animates on the opponent's private business" are all
  assertions in tests/test_director.lua rather than things you check by staring.

  ========================================================= DRIVEN BY ACTIONS

  The alternative was diffing snapshots: see a new minion, animate it. That is
  worse for a specific reason -- a minion can arrive on the board for half a
  dozen reasons (played, summoned by a deathrattle, copied, resurrected) and the
  diff cannot tell them apart, so it would play the "card from hand" animation
  for a Deathrattle token. Actions say what actually happened.

  ================================================================= THE ROPE

  The rope is the one piece of choreography that needs a CLOCK. Hearthstone
  gives 75 seconds a turn and shows the rope for the last 15; Nozdormu is
  already implemented in the engine (Game:TurnSeconds returns 15 for both
  players while he is out) and has been waiting for something to consume it.

  The timer runs on each client for ITS OWN player's turn. When it expires, that
  client ends its own turn -- which in a duel is an ordinary END_TURN action
  that crosses the wire like any other. Nobody times anybody else's turn, so
  there is nothing to disagree about.
]]
local ADDON, ns = ...

local Director = {}
Director.__index = Director
ns.Director = Director

function Director.New(opts)
  opts = opts or {}
  local d = setmetatable({}, Director)
  d.me      = opts.player or 1
  d.onPlay  = opts.onPlay or function() end      -- (sequenceName, opts)
  d.onExpire = opts.onExpire or function() end   -- the turn ran out
  --[[ Fired whenever the clock restarts. The rope is the only thing on screen
       driven by the clock rather than by the snapshot, so it is the only thing
       that has to be told the clock went back to the start. ]]
  d.onReset = opts.onReset or function() end
  d.turnStarted = nil       -- seconds elapsed in the current turn
  d.turn = nil
  d.ropeShown = false
  return d
end

-- ================================================================ actions

--[[ Decide what an action looks like. Returns a list of plans:

       { sequence = "PlayMinion", opts = { ... } }

     A list rather than one, because a single action can be two beats -- a
     Battlecry that kills something is the play and then the impact -- and
     because returning nothing is a perfectly good answer for an action with no
     visual of its own. ]]
--[[ ======================================================== HOW LONG THINGS SHOW

     THE OPPONENT'S CARD IS READ BEFORE IT RESOLVES. Hearthstone holds the
     enemy's played card face up and large at the side of the board for a
     second and a bit, and only then does the minion land or the spell go off.
     Here it used to rise and burn away in a third of a second, so a player
     watching the bot saw something happen without ever seeing what was
     played. A Secret stays face down (Board:BeginPlayAnimation), so there is
     nothing to read and it only needs to be seen arriving.

     A REVEALED SECRET IS SHOWN, THEN DOES ITS THING. When a Secret triggers
     both players see its card come up beside its owner's hero; its effect
     lands while the card is still there, and the action it interrupted carries
     on afterwards. REVEAL_EFFECT_AT is where in the reveal the effect lands. ]]
Director.FOE_CARD_HOLD    = 1.3
Director.FOE_SECRET_HOLD  = 0.5
Director.REVEAL_SECONDS   = 1.5
Director.REVEAL_EFFECT_AT = 1.05

--[[ Where a Secret can cut into each action's own sequence, in that sequence's
     own seconds (before any hold): SPLIT is the last moment before its blow
     lands -- the attacker has not lunged, the spell has not left -- and SETTLE
     is when the blow and whatever it killed have finished. A Secret that
     STOPS or CHANGES the action (PRE_ATTACK, SPELL_CAST, PRE_DAMAGE) goes in
     at SPLIT and pushes the rest of the action back; one that ANSWERS it
     (after a minion is played, after something died, after damage) waits
     until SETTLE. ]]
local SPLIT  = { Attack = 0, PlaySpell = 0, HeroPower = 0, PlayMinion = 0.50 }
local SETTLE = { Attack = 0.66, PlaySpell = 0.50, HeroPower = 0.40, PlayMinion = 0.62 }
--[[ WHERE AN INTERRUPTING SECRET CUTS IN, by what it listens for (docs/55),
     in the action's own seconds (before any hold):
       SPELL_CAST   the card has risen and been shown (own: the casting point;
                    the opponent's: its showcase hold, which IS this phase)
       PRE_ATTACK   the attacker has lifted, drawn back and committed to the lunge
       PRE_DAMAGE   the blow is on its way: an attack just before contact; a
                    spell as it leaves (its projectile is the board's own and
                    cannot be paused in flight, so Ice Block's shell is up
                    before the ball arrives rather than as it lands)
     Anything else: before the action's blow, as before. ]]
function Director.InterruptPoint(main, on)
  local Cho = ns.Choreography
  local E = ns.EVENT
  if not (main and Cho) then return 0 end
  local s, o = main.sequence, main.opts or {}
  if s == "Attack" then
    local B = Cho.AttackBeats(o)
    if on == E.PRE_DAMAGE then return math.max(B.commit, B.impact - 0.01) end
    return B.commit
  elseif s == "PlaySpell" then
    local B = Cho.SpellBeats(o)
    if on == E.PRE_DAMAGE then return B.launch end
    return B.flick
  elseif s == "HeroPower" then
    return on == E.PRE_DAMAGE and 0.25 or 0
  elseif s == "PlayMinion" then
    if on == E.PRE_DAMAGE then return Cho.PlayBeats().settled end
    return SPLIT.PlayMinion
  end
  return SPLIT[s] or 0
end

--[[ The attack and the spell are timed by Choreography.FEEL now (docs/53), so
     where their blow has settled is ASKED of the choreography rather than
     copied here: tuning a lunge or a hit-stop cannot leave a Secret's answer
     landing on top of it. ]]
local function settleOf(main)
  local Cho = ns.Choreography
  -- a signature's own visuals (Signature.Shape) are part of the action too
  local sig = main and main.opts and main.opts.sigSettle or 0
  if main and main.sequence == "Attack" and Cho and Cho.AttackBeats then
    return Cho.AttackBeats(main.opts).done + 0.02
  elseif main and main.sequence == "PlaySpell" and Cho and Cho.SpellBeats then
    -- in its own seconds: the hold is added by the caller
    local o = {}
    for k, v in pairs(main.opts) do o[k] = v end
    o.hold = 0
    return math.max(SETTLE.PlaySpell, Cho.SpellBeats(o).damage + 0.07, sig)
  end
  return math.max(main and SETTLE[main.sequence] or 0, sig)
end

-- What a blow did: the damage dealt to `id` by this action's events.
local function damageTo(game, before, id, combat)
  local total = 0
  if not (id and before and before.eventSeq) then return nil end
  for _, ev in ipairs(game.bus.log) do
    if ev.seq > before.eventSeq and ev.event == ns.EVENT.DAMAGE_DEALT and ev.targetId == id
       and (combat == nil or (ev.isCombat and true or false) == combat) then
      total = total + (ev.amount or 0)
    end
  end
  return total > 0 and total or nil
end

local function interrupts(game, cardId)
  local script = cardId and game:ScriptFor(cardId)
  local on = script and script.secret and script.secret.on
  local E = ns.EVENT
  return on == E.PRE_ATTACK or on == E.SPELL_CAST or on == E.PRE_CARD_PLAYED or on == E.PRE_DAMAGE
end

-- The Secrets this action revealed, in the order they resolved.
local function revealsSince(game, seq)
  local out = {}
  for _, ev in ipairs(game.bus.log) do
    if ev.seq > (seq or 0) and ev.event == ns.EVENT.SECRET_REVEALED and ev.cardId then
      out[#out + 1] = ev
    end
  end
  return out
end

local function opsUse(game, cardId, opName)
  local script = cardId and game:ScriptFor(cardId)
  for _, op in ipairs(script and script.secret and script.secret.ops or {}) do
    if op.op == opName then return true end
  end
  return false
end

-- A minion's current seat, for a defender or target a Secret swapped in.
local function seatOf(game, me, e)
  if not e then return nil end
  local isHero = e.printed and e.printed.type == ns.CARDTYPE.HERO or false
  return { side = (e.controller == me) and "self" or "foe", isHero = isHero,
           index = (not isHero) and (e.boardIndex or e.lastBoardIndex) or nil,
           died = (not isHero) and e.zone ~= ns.ZONE.PLAY or false }
end

function Director:Plan(game, player, action, before)
  local plans = {}
  if not (game and action) then return plans end
  local kind = action.kind
  local reveals = before and revealsSince(game, before.eventSeq) or {}
  local main

  if kind == "PLAY_CARD" then
    --[[ The card is already gone from hand by the time this runs, so the card's
         identity comes from the SNAPSHOT TAKEN BEFORE the action. Reading it
         afterwards is how you end up animating whatever slid into that hand
         slot. ]]
    local cardId = before and before.playedCardId
    local printed = cardId and game:Printed(cardId)
    local type = printed and printed.type or "SPELL"
    local foe = player ~= self.me
    local hold = 0
    if foe then
      -- `self.foeCardHold`: the player's own setting (Main:PlanAction) --
      -- seconds, or 0 for "do not hold their card up at all"
      local shown = self.foeCardHold or Director.FOE_CARD_HOLD
      hold = (printed and game:IsSecret(printed)) and math.min(Director.FOE_SECRET_HOLD, shown) or shown
    end
    if type == "MINION" then
      local played = before and before.playedInstanceId and game:EntityById(before.playedInstanceId)
      --[[ A MINION THAT BECOMES THE HERO (Lord Jaraxxus): it lands, then is
           taken up into the hero's place (docs/55). Read from the outcome: the
           played minion is not on the table and its owner's hero is now a
           different card. ]]
      local becomesHero
      if not played and before and before.effectPositions then
        local hero = game.players[player].hero
        for _, pos in pairs(before.effectPositions) do
          if pos.isHero and pos.side == player and hero and hero.cardId ~= pos.cardId then becomesHero = true end
        end
      end
      plans[#plans + 1] = { sequence = "PlayMinion", opts = {
        cardIndex = action.handIndex or 1,
        slot = played and played.boardIndex or action.position or (#game.players[player].board),
        instanceId = before and before.playedInstanceId,
        mine = (player == self.me),
        hold = hold,
        -- how hard it lands: a 1-drop taps the table, an 8-drop thuds, and a
        -- legendary lands heaviest of all (Choreography.FEEL)
        cost = printed and printed.cost or nil,
        legendary = printed and printed.rarity == "LEGENDARY" or nil,
        -- which card (its signature landing, docs/55) and, for a battlecry
        -- aimed at something (Alexstrasza), at what
        cardId = cardId,
        becomesHero = becomesHero,
        targeted = action.targetId ~= nil or nil,
        targetSide = before and before.targetSide and (before.targetSide == self.me and "self" or "foe") or nil,
        targetIndex = before and before.targetIndex,
        targetIsHero = before and before.targetIsHero,
      } }
    else
      local opts = {
        cardId = cardId,
        cardIndex = action.handIndex or 1,
        targeted = action.targetId ~= nil,
        targetSide = before and before.targetSide == self.me and "self" or "foe",
        targetIndex = before and before.targetIndex,
        targetIsHero = before and before.targetIsHero,
        mine = (player == self.me),
        hold = hold,
      }
      --[[ WHAT A SECRET DID TO THE SPELL. Countered, it fizzles where it was
           shown and nothing flies; bent by Spellbender, it flies at the
           minion that was summoned to take it, not the one it was aimed at. ]]
      for _, r in ipairs(reveals) do
        local script = game:ScriptFor(r.cardId)
        local spec = script and script.secret
        if spec and spec.cancels and spec.on == ns.EVENT.SPELL_CAST then opts.countered = true end
        if opsUse(game, r.cardId, "RetargetSpell") then
          for _, ev in ipairs(game.bus.log) do
            if ev.secret == r.seq and ev.event == ns.EVENT.MINION_SUMMONED then
              local seat = seatOf(game, self.me, game:EntityById(ev.entityId))
              if seat then
                opts.targeted, opts.targetSide, opts.targetIndex, opts.targetIsHero = true, seat.side, seat.index, false
              end
            end
          end
        end
      end
      -- how hard the aimed blow was (the hit-stop and knock-back scale with it)
      opts.damage = before and damageTo(game, before, before.targetId) or nil
      opts.targetDied = self:TargetDied(game, before)
      plans[#plans + 1] = { sequence = "PlaySpell", opts = opts }
    end
    main = plans[#plans]

  elseif kind == "HERO_POWER" then
    local power = game.players[player].heroPower
    local hunter = power and power.cardId == "DS1h_292"
    local targetSide = before and before.targetSide
    if not targetSide and hunter then targetSide = game:Opponent(player) end
    plans[#plans + 1] = {sequence="HeroPower", opts={mine=player == self.me,
      cardId=power and power.cardId,
      targeted=targetSide ~= nil,
      targetSide=targetSide == self.me and "self" or "foe",
      targetIndex=before and before.targetIndex,
      targetIsHero=(before and before.targetIsHero) or (hunter and not action.targetId),
      targetDied=self:TargetDied(game, before)}}
    main = plans[#plans]
  elseif kind == "ATTACK" then
    --[[ The combatants come from the BEFORE-snapshot for the same reason the
         played card does, and it bites harder here: Game:EntityById searches
         the boards, so anything that died in this attack is already
         unfindable. Looking it up afterwards reports that nobody died, in
         exactly the case where something did. ]]
    local attacker = (before and before.attacker) or game:EntityById(action.attackerId)
    local defender = (before and before.defender) or game:EntityById(action.targetId)

    --[[ WHOSE SIDE OF THE TABLE. An index alone is ambiguous -- board slot 1
         exists on both boards -- and the sequence used to resolve every index
         against the local player's widgets. So an attack made by the practice
         opponent animated one of YOUR minions instead of theirs, and with an
         empty board it animated a card in your hand. From the outside that is
         indistinguishable from nothing happening, which is what an enemy swing
         looked like: the health number moved and nothing else did. ]]
    --[[ Taken from the BEFORE-snapshot, for the same reason the identities
         are: control can change during an attack, and an entity that has left
         play has no side at all. ]]
    local function sideOf(e, remembered)
      local owner = remembered or (e and e.controller)
      if not owner then return nil end
      return (owner == self.me) and "self" or "foe"
    end
    --[[ A hero has a handle of its own and no board index, so the defender
         being a hero has to be said explicitly -- `boardIndex` on a hero is nil
         and would otherwise fall back to slot 1, hitting a minion. ]]
    local heroHit = defender ~= nil and defender.printed
                    and defender.printed.type == ns.CARDTYPE.HERO or false

    local aSide = sideOf(attacker, before and before.attackerSide)
    local dSide = sideOf(defender, before and before.defenderSide)
    --[[ A SECRET CAN STOP THE ATTACK OR SEND IT ELSEWHERE. Whether the blow
         was struck at all, and at whom, is read from ATTACK_DECLARED -- raised
         only once every PRE_ATTACK Secret has had its say -- rather than
         assumed from what was clicked. Freezing Trap, Vaporize and an
         Explosive Trap that kills the attacker mean no lunge at all;
         Misdirection and Noble Sacrifice mean a lunge at someone else. ]]
    local declared
    if before and before.eventSeq then
      for _, ev in ipairs(game.bus.log) do
        if ev.seq > before.eventSeq and ev.event == ns.EVENT.ATTACK_DECLARED then declared = ev; break end
      end
    end
    local redirected
    if declared and declared.defenderId and defender and declared.defenderId ~= defender.instanceId then
      local other = game:EntityById(declared.defenderId)
      if not other then
        for side = 1, 2 do
          if game.players[side].hero.instanceId == declared.defenderId then other = game.players[side].hero end
        end
      end
      redirected = seatOf(game, self.me, other)
      if redirected then defender, heroHit = other, redirected.isHero end
    end
    plans[#plans + 1] = { sequence = "Attack", opts = {
      attackerSide  = aSide,
      attackerIsHero = attacker and attacker.printed.type == ns.CARDTYPE.HERO or false,
      attackerIndex = (before and before.attackerIndex)
                      or (attacker and attacker.boardIndex) or 1,
      defenderSide  = dSide,
      defenderIndex = (before and before.defenderIndex)
                      or (defender and defender.boardIndex) or 1,
      defenderIsHero = heroHit,
      --[[ The lunge goes UP the table when you swing and DOWN when they do,
           because the two boards are stacked. A sequence that always lunged
           one way had the opponent's minions attacking away from you. The real
           distance is asked of the stage, which is the only thing that knows
           where the two widgets actually are -- this is the fallback. ]]
      dy = (aSide == "foe") and -120 or 120,
      --[[ Whether the attacker died decides whether the sequence ends on an
           impact or on a death. Read AFTER the attack, which is the one thing
           that must not come from the before-snapshot. ]]
      -- (bounced to hand by Freezing Trap is gone, but did not die)
      attackerDied = attacker ~= nil and attacker.zone ~= ns.ZONE.PLAY and attacker.zone ~= ns.ZONE.HAND,
      defenderDied = defender ~= nil and defender.zone ~= ns.ZONE.PLAY,
      --[[ A killing blow gets the heavier sound and a bigger shake. ]]
      lethal = defender ~= nil and defender.zone ~= ns.ZONE.PLAY,
      mine = (player == self.me),
      -- stopped by a Secret before it landed (see above)
      cancelled = (before and before.eventSeq and not declared) and true or nil,
      attackerBounced = attacker ~= nil and attacker.zone == ns.ZONE.HAND or nil,
    } }
    main = plans[#plans]
    if redirected then
      -- where the swing was first aimed: it commits there, then turns (docs/55)
      local o = main.opts
      local wasHero = before and before.defender and before.defender.printed
        and before.defender.printed.type == ns.CARDTYPE.HERO or false
      o.firstSide, o.firstIndex, o.firstIsHero = o.defenderSide, o.defenderIndex, wasHero
      main.opts.defenderSide, main.opts.defenderIndex = redirected.side, redirected.index or 1
      main.opts.defenderIsHero, main.opts.defenderDied = redirected.isHero, redirected.died
      main.opts.lethal = redirected.died
      main.opts.redirected = true
    end
    if main.opts.cancelled then main.opts.defenderDied, main.opts.lethal = false, false end
    --[[ HOW HARD THE BLOW WAS: the hit-stop, the shake and the knock-back all
         scale with it (Choreography.FEEL). Combat damage only, read from the
         log -- an Explosive Trap's blast is its own beat. ]]
    main.opts.damage = damageTo(game, before, defender and defender.instanceId, true)
    main.opts.counter = damageTo(game, before, attacker and attacker.instanceId, true)

  elseif kind == "END_TURN" then
    --[[ A turn ending is not an animation, but it IS the clock: this is where
         the rope for the next turn is armed. ]]
    self:ResetTurn(game)
  end

  self:PlanTriggers(game, before, plans)
  self:PlanEffects(game, before, plans, main)
  --[[ SIGNATURE TIMING (Client/FX/Signature.lua, docs/55): a recipe'd card's
       per-target beats are placed where its recipe draws them -- before the
       Secrets, so a reveal's gap still comes first and pushes them back. ]]
  if ns.Signature and ns.Signature.Shape then
    ns.Signature.Shape(game, before, plans, main, self.me)
  end
  self:PlanSecrets(game, player, before, plans, main, reveals)
  return plans
end

--[[ Did the minion a spell or hero power was aimed at die of it? Then it
     breaks where it stood (Choreography's death beat) instead of simply
     being gone when the board redraws. A hero's death is HeroDeath's. ]]
function Director:TargetDied(game, before)
  local id = before and before.targetId
  if not id or before.targetIsHero then return nil end
  for _, ev in ipairs(game.bus.log) do
    if ev.seq > (before.eventSeq or 0) and ev.event == ns.EVENT.MINION_DIED and ev.entityId == id then
      return true
    end
  end
  return nil
end

-- Event cues also cover abilities whose source has already died. Freeze slots
-- before resolution so a death cannot redirect its effect to a neighbour.
--[[ Wherever an entity is now: board, hand, deck, graveyard or hero slot.
     Game:EntityById only searches the boards, and the question here is
     usually "where did it GO". ]]
local function locate(game, id)
  for side = 1, 2 do
    local p = game.players[side]
    if p.hero and p.hero.instanceId == id then return p.hero end
    for _, zone in ipairs({ p.board, p.hand, p.graveyard, p.deck }) do
      for _, e in ipairs(zone) do if e.instanceId == id then return e end end
    end
  end
  return nil
end

--[[ NOTHING THAT CHANGES ON THE TABLE HAPPENS SILENTLY.

     Every outcome a player can see -- a number moving, a minion arriving,
     leaving or changing, a weapon breaking, armour, a freeze -- gets a beat
     on the thing it happened to. Damage and healing used to be shown only
     when a MINION dealt them, so a Secret's damage, an Arcane Explosion's or a
     Hellfire's landed as numbers changing on their own. tests/
     test_secretreveal.lua plays every scripted card and fails on any visible
     change no beat accounts for.

     Beats read from the event log carry the event's `seq` (and `secret`, the
     reveal that caused it) so PlanSecrets can put them in the order they
     happened. Beats read off the board afterwards (a buff, a freeze, a bounce)
     have no place in the log and are put after any Secret instead. ]]
function Director:PlanEffects(game, before, plans, main)
  if not (before and before.eventSeq) then return end
  local positions = {}
  for id, pos in pairs(before.effectPositions or {}) do positions[id] = pos end
  for side = 1, 2 do
    for _, row in ipairs({game.players[side].board, game.players[side].graveyard}) do
      for _, e in ipairs(row) do
        if not positions[e.instanceId] then
          positions[e.instanceId] = {side=side, index=e.boardIndex or e.lastBoardIndex,
            cardId=e.cardId}
        end
      end
    end
  end
  --[[ What the action's own beat already shows: the target a spell or hero
       power was aimed at, and both combatants of an attack. ]]
  local shown = {}
  local aimed = before.targetId
  if before.attacker then shown[before.attacker.instanceId] = true end
  if before.defender then shown[before.defender.instanceId] = true end
  local ownSource = before.playedCardId or before.powerCardId
  local beat = 0
  --[[ A DEATHRATTLE READS AFTER THE DEATH. When an attack killed something,
       the beats that follow it (its deathrattle, what it summoned) wait until
       the minion has visibly broken (Choreography.AttackBeats), rather than
       firing while it is still being struck. ]]
  local base = 0.48
  local Cho = ns.Choreography
  if main and main.sequence == "Attack" and Cho and Cho.AttackBeats
     and (main.opts.defenderDied or main.opts.attackerDied) and not main.opts.cancelled then
    local b = Cho.AttackBeats(main.opts)
    base = math.max(base, b.broken + Cho.FEEL.DEATH_BREAK_TIME * 0.4)
  end
  --[[ WHO DEALT IT, AND FROM WHERE (presentation only, docs/55): the card
       that dealt a blow is in the log (`src`); the minion that did is the
       trigger that fired just before it (the Juggler that threw this knife),
       else the card played or the one with that id on the table; a spell's
       is its caster's hero. A signature hit draws its knife, its missile,
       its fireball from there. ]]
  local fired = game.bus and game.bus.fired or {}
  local caster = before.player and (before.player == self.me and "self" or "foe") or nil
  local function sourceOf(event)
    local src = event and event.src
    if not src then return nil end
    local id
    for i = (before.firedCount or 0) + 1, #fired do
      local f = fired[i]
      if f.cardId == src and (f.seq or 0) <= event.seq then id = f.instanceId end
    end
    if not id and before.playedCardId == src and before.playedInstanceId
       and positions[before.playedInstanceId] then id = before.playedInstanceId end
    if not id then
      for pid, pos in pairs(positions) do
        if pos.cardId == src and not pos.isHero and (not id or pid > id) then id = pid end
      end
    end
    local pos = id and positions[id]
    if pos then
      return { side = pos.side == self.me and "self" or "foe", index = pos.index, isHero = pos.isHero, instanceId = id }
    end
    if src == ownSource and caster then return { side = caster, isHero = true } end
    return nil
  end
  local function add(kind, id, pos, event, extra)
    local opts = {kind=kind, cardId=pos.cardId, instanceId=id,
      side=pos.side == self.me and "self" or "foe", index=pos.index,
      isHero=pos.isHero, at=base + math.min(beat, 12)*0.10,
      seq=event and event.seq, secret=event and event.secret,
      -- the numbers this beat may show: up to its own event, never a later one
      uptoSeq=event and event.seq,
      -- what dealt it (Signature.HitFor), from where, and whose action it was
      source=event and event.src, from=sourceOf(event), caster=caster}
    for k, v in pairs(extra or {}) do opts[k] = v end
    plans[#plans+1] = {sequence="AbilityEffect", opts=opts}
    beat = beat + 1
    if id then shown[id] = true end
  end
  local heroOf = {}
  for side = 1, 2 do
    local hero = game.players[side].hero
    heroOf[side] = hero and hero.instanceId
    if hero and not positions[hero.instanceId] then
      positions[hero.instanceId] = {side=side, isHero=true, cardId=hero.cardId}
    end
  end
  local died = {}
  for _, event in ipairs(game.bus.log) do
    if event.seq > before.eventSeq then
      local kind, id
      if event.event == ns.EVENT.DEATHRATTLE then kind, id = "deathrattle", event.entityId
      elseif event.event == ns.EVENT.SILENCED then kind, id = "silence", event.entityId
      elseif event.event == ns.EVENT.BATTLECRY_RESOLVED then kind, id = "battlecry", event.entityId
      elseif event.event == ns.EVENT.MINION_SUMMONED then
        -- The card played from hand already has its own landing animation.
        if event.entityId ~= before.playedInstanceId then kind, id = "summon", event.entityId end
      elseif event.event == ns.EVENT.DAMAGE_DEALT or event.event == ns.EVENT.HEALED then
        local source = event.src and game:Printed(event.src)
        if source and not event.isCombat then
          --[[ The blow the action was AIMED with is the action's own beat (the
               projectile and its impact); everything else -- a minion's
               ability, a Secret, a spell's splash or area -- gets one here. ]]
          local own = source.type ~= ns.CARDTYPE.MINION and not event.secret
            and event.src == ownSource and event.targetId == aimed
          if not own then
            kind, id = event.event == ns.EVENT.HEALED and "heal" or "damage", event.targetId
          end
        end
      elseif event.event == ns.EVENT.ARMOR_GAINED then kind, id = "armor", event.entityId
      elseif event.event == ns.EVENT.FATIGUE then kind, id = "fatigue", event.player and heroOf[event.player]
      elseif event.event == ns.EVENT.CARD_DISCARDED then
        -- the hand it left is the side it happened to; the card is shown burning
        kind, id = "discard", event.player and heroOf[event.player]
      elseif event.event == ns.EVENT.MINION_DIED and event.entityId then
        died[#died + 1] = event
      end
      local pos = id and positions[id]
      if kind == "battlecry" and pos then
        local script = game:ScriptFor(pos.cardId)
        if not (script and (script.battlecry or script.combo)) then kind = nil end
      end
      if kind and pos then
        --[[ A DISCARD SHOWS THE CARD THAT WAS DISCARDED (docs/55). The log's
             CARD_DISCARDED carries the card's entity, not its id, so the beat
             used to keep its POSITION's card -- the hero's -- and a Jaina card
             burned in the middle of the table. The card is read from where it
             went (the graveyard); `false`, never the hero, when it cannot be. ]]
        local extra
        if kind == "discard" then
          local gone = event.entityId and locate(game, event.entityId)
          local printed = gone and gone.printed
          local ok = printed and printed.type ~= ns.CARDTYPE.HERO and printed.type ~= "HERO_POWER"
          extra = { cardId = ok and gone.cardId or false, discardedId = event.entityId }
        end
        add(kind, id, pos, event, extra)
      end
    end
  end
  --[[ DESTROYED, NOT DAMAGED. Assassinate's target is the action's own beat
       and a minion killed by damage already has its hit; a minion simply
       destroyed by something else (Vaporize, Twisting Nether, a Deadly Shot)
       had nothing at all. ]]
  for _, event in ipairs(died) do
    local pos = positions[event.entityId]
    if pos and not shown[event.entityId] and event.entityId ~= aimed then
      add("destroy", event.entityId, pos, event, { died = true })
    end
  end
  --[[ A minion an area spell or an ability killed breaks on the beat that
       killed it (docs/53) -- the last blow it took, if it took several. The
       action's own combatants and aimed target break in the action's beat. ]]
  local lastBlow = {}
  for _, p in ipairs(plans) do
    local o = p.opts
    if p.sequence == "AbilityEffect" and o.kind == "damage" and o.instanceId then lastBlow[o.instanceId] = o end
  end
  local fighters = {}
  if before.attacker then fighters[before.attacker.instanceId] = true end
  if before.defender then fighters[before.defender.instanceId] = true end
  for _, event in ipairs(died) do
    local o = lastBlow[event.entityId]
    if o and not o.isHero and event.entityId ~= aimed and not fighters[event.entityId] then o.died = true end
  end

  -- ------------------------------------------- read off the board afterwards
  local afterwards = 0.55
  local function addLate(kind, id, pos, extra)
    local opts = {kind=kind, cardId=pos.cardId, instanceId=id, caster=caster,
      side=pos.side == self.me and "self" or "foe", index=pos.index, isHero=pos.isHero, at=afterwards}
    for k, v in pairs(extra or {}) do opts[k] = v end
    plans[#plans+1] = {sequence="AbilityEffect", opts=opts}
    if id then shown[id] = true end
  end
  for side = 1, 2 do
    for _, e in ipairs(game.players[side].board) do
      local old = before.effectPositions and before.effectPositions[e.instanceId]
      local kind = old and old.cardId ~= e.cardId and "transform"
        or old and old.atk and (old.atk ~= game:AttackValue(e) or old.maxHp ~= e:MaxHealth()) and "buff"
      if kind then
        plans[#plans+1] = {sequence="AbilityEffect",opts={kind=kind, instanceId=e.instanceId,
          cardId=e.cardId, side=side==self.me and "self" or "foe", index=old.index, at=afterwards}}
      end
      --[[ Mind Control, Shadow Madness, Sylvanas: it is now on the other side,
           and the beat is where it ends up, not where it was. ]]
      if old and not old.isHero and old.side ~= side then
        -- where it was, too: it glides across from there (Cho.MOTION.glide)
        addLate("steal", e.instanceId, {side=side, index=e.boardIndex, cardId=e.cardId},
          { fromSide = old.side == self.me and "self" or "foe", fromIndex = old.index })
      end
      if old and not old.isHero and e.frozen and not old.frozen then
        addLate("freeze", e.instanceId, {side=side, index=old.index, cardId=e.cardId})
      end
    end
  end
  for id, old in pairs(before.effectPositions or {}) do
    local e = locate(game, id)
    if old.isHero then
      if e and e.frozen and not old.frozen then addLate("freeze", id, old) end
    elseif e and (e.zone == ns.ZONE.HAND or e.zone == ns.ZONE.DECK) and not shown[id] then
      -- Sap, Freezing Trap, Youthful Brewmaster, Gang Up: it went back
      addLate("bounce", id, old)
    end
  end
  for side = 1, 2 do
    local p = game.players[side]
    local hero = p.hero
    local heroPos = hero and positions[hero.instanceId]
    local w = before.weapons and before.weapons[side]
    local now = p.weapon
    local swung = before.attacker and before.attacker.instanceId == (hero and hero.instanceId)
    local equipped = before.kind == "PLAY_CARD" and before.player == side
      and before.playedCardId and now and now.cardId == before.playedCardId
    if heroPos and not swung and not equipped then
      if (w and not now) or (now and not w) or (w and now and (w.cardId ~= now.cardId
         or w.durability ~= now:Health() or w.atk ~= game:AttackValue(now))) then
        addLate("weapon", hero.instanceId, heroPos)
      end
    end
    -- Wild Growth, Felguard, Arcane Golem, Mana Wraith's neighbours aside:
    -- a crystal gained or lost outside the turn's own refill
    if heroPos and before.kind ~= "END_TURN" and before.maxMana and before.maxMana[side] ~= p.maxMana then
      addLate("mana", hero.instanceId, heroPos)
    end
    --[[ A card that appeared in a hand without being drawn (Thoughtsteal,
         Duplicate, a Coin, a copy) -- draws have their own animation. ]]
    if heroPos and before.handIds and before.handIds[side] then
      local drawn = {}
      for _, ev in ipairs(game.bus.log) do
        if ev.seq > before.eventSeq and ev.event == ns.EVENT.CARD_DRAWN and ev.entityId then drawn[ev.entityId] = true end
      end
      for _, c in ipairs(p.hand) do
        if not before.handIds[side][c.instanceId] and not drawn[c.instanceId]
           and not (before.effectPositions and before.effectPositions[c.instanceId]) then
          -- the card that arrived, never the hero's (and nothing of theirs: it is private)
          addLate("card", hero.instanceId, heroPos, { cardId = side == self.me and c.cardId or false })
          break
        end
      end
    end
  end
end

--[[ TRIGGERED ABILITIES. Every minion whose trigger resolved during this
     action (Knife Juggler's knife, Ragnaros at the end of the turn, Flesheating
     Ghoul growing) gets a beat of its own: the minion pulses, and its trigger
     recording plays where Hearthstone has one. Staggered after the action's own
     beat, and capped, so a board of triggers reads as a ripple, not a blur. ]]
Director.MAX_TRIGGER_BEATS = 4
function Director:PlanTriggers(game, before, plans)
  local fired = game.bus and game.bus.fired
  if not (fired and before and before.firedCount) then return end
  local seen, beats = {}, 0
  for i = before.firedCount + 1, #fired do
    local f = fired[i]
    local e = game:EntityById(f.instanceId)
    local printed = e and e.printed
    if not seen[f.instanceId] and printed and printed.type == ns.CARDTYPE.MINION
       and e.zone == ns.ZONE.PLAY and beats < Director.MAX_TRIGGER_BEATS then
      seen[f.instanceId] = true
      plans[#plans + 1] = { sequence = "MinionTrigger", opts = {
        cardId = f.cardId,
        side = (e.controller == self.me) and "self" or "foe",
        index = e.boardIndex,
        instanceId = f.instanceId,
        at = 0.30 + 0.16 * beats,
        seq = f.seq,
      } }
      beats = beats + 1
    elseif not seen[f.instanceId] and not e and beats < Director.MAX_TRIGGER_BEATS
       and ns.Signature and ns.Signature.For(f.cardId, "trigger") then
      --[[ A SIGNATURE TRIGGER WHOSE MINION DID NOT SURVIVE IT (Doomsayer
           destroying itself with everything else) is still shown: from
           where it stood when the action began. ]]
      local pos = before.effectPositions and before.effectPositions[f.instanceId]
      if pos and not pos.isHero then
        seen[f.instanceId] = true
        plans[#plans + 1] = { sequence = "MinionTrigger", opts = {
          cardId = f.cardId, side = (pos.side == self.me) and "self" or "foe", index = pos.index,
          instanceId = f.instanceId, at = 0.30 + 0.16 * beats, seq = f.seq, gone = true,
        } }
        beats = beats + 1
      end
    end
  end
end

--[[ ====================================================== A SECRET IS REVEALED

     The player report was "Secrets disappear, not doing any effect", and the
     rules were never the problem: every Secret triggered and did its job in
     the engine. Nothing on screen said so. The gem vanished on the next
     redraw, Counterspell's victim simply never went off, Ice Block's hero
     simply did not die -- a Secret working looked exactly like a Secret
     failing.

     Now each one is a beat of its own, for both players, whoever's action set
     it off: the card comes up face up beside its owner's hero, its effect
     lands while it is still there, and then the action carries on.

     ORDER IS THE ENGINE'S. Secrets resolve INLINE, inside the event that
     triggered them (Engine/Bus.lua), so the reveal goes where that event was:
       * one that stops or changes the action goes in before the blow lands,
         and the rest of the action -- the lunge, the spell's flight and every
         beat after them -- is pushed back by the length of the reveal;
       * one that answers the action (after a minion is played, after
         something died or took damage) waits until the action has been shown.
     Several reveal one after another, in the order they resolved. Whatever a
     Secret's effect did (its damage, its summons, its buff) is tagged with
     the reveal in the event log, so it lands inside that reveal. ]]
function Director:PlanSecrets(game, player, before, plans, main, reveals)
  -- Everything else waits for the opponent's card to have been read.
  local lead = main and main.opts.hold or 0
  for _, p in ipairs(plans) do
    if p ~= main and p.opts and p.opts.at then p.opts.at = p.opts.at + lead end
  end
  plans.reveals = {}
  if not reveals or #reveals == 0 then return end

  local STEP, EFFECT = Director.REVEAL_SECONDS, Director.REVEAL_EFFECT_AT
  local split = (main and SPLIT[main.sequence] or 0) + lead
  local settle = settleOf(main) + lead
  local bySeq, list = {}, {}
  for _, r in ipairs(reveals) do
    local plan = { sequence = "SecretReveal", opts = {
      cardId = r.cardId, side = (r.player == self.me) and "self" or "foe",
      seq = r.seq, duration = STEP, at = 0, interrupt = interrupts(game, r.cardId),
      -- the owner's hero, which is where the card comes up and the gem pops
      isHero = true,
      instanceId = r.player and game.players[r.player].hero.instanceId or nil,
    } }
    list[#list + 1], bySeq[r.seq] = plan, plan
    -- a revealed Secret is public: the history shows the real card, either side
    plans.reveals[#plans.reveals + 1] = { cardId = r.cardId, player = r.player,
      mine = r.player == self.me, seq = r.seq }
  end
  local function owned(o) return o and o.secret and bySeq[o.secret] end
  local function placeOwned(plan)
    local j = 0
    for _, p in ipairs(plans) do
      local o = p.opts
      if o and o.secret == plan.opts.seq and p.sequence ~= "SecretReveal" then
        o.at = plan.opts.at + EFFECT + 0.10 * math.min(j, 8)
        j = j + 1
      end
    end
    plan.opts.effects = j
  end

  --[[ 1. Secrets that stop or change the action -- AFTER ITS OPENING has been
       shown (docs/55): a spell card is up and read before Counterspell flips
       (the opponent's 1.3s hold IS that phase), an attacker has lifted and
       committed to its lunge before Explosive Trap or Snake Trap answers, and
       the fatal blow is on its way when Ice Block catches it. The action
       holds there (its moving tracks freeze, Timeline:InsertGap) while the
       reveal and its effect play, and resolves afterwards. Each interrupt at
       its own trigger's point, in the order the engine resolved them. ]]
  local t, gap, gaps = split, 0, {}
  local stopped = main and main.sequence == "Attack" and main.opts.cancelled
  local lastT
  for _, plan in ipairs(list) do
    if plan.opts.interrupt then
      local script = game:ScriptFor(plan.opts.cardId)
      local on = script and script.secret and script.secret.on
      local own = Director.InterruptPoint(main, on) + lead
      local at = math.max(own + gap, t)
      plan.opts.at = at
      plan.opts.splitAt = own
      gaps[#gaps + 1] = { at = at, dur = STEP, from = own }
      t, gap, lastT = at + STEP, gap + STEP, at
    end
  end
  if gap > 0 then
    if main and not stopped then
      main.gaps = {}
      for _, g in ipairs(gaps) do main.gaps[#main.gaps + 1] = { at = g.at, dur = g.dur } end
    end
    -- everything else after an interruption point waits for it
    for _, p in ipairs(plans) do
      local o = p.opts
      if p ~= main and o and o.at and not owned(o) and p.sequence ~= "SecretReveal" then
        local shift = 0
        for _, g in ipairs(gaps) do if o.at >= g.from - 1e-9 then shift = shift + g.dur end end
        o.at = o.at + shift
      end
    end
    --[[ An attack that never lands ends where the Secret's effect does: the
         attacker is destroyed (Vaporize, Explosive Trap) or bounced (Freezing
         Trap) while the card is still up, rather than lunging afterwards. ]]
    if stopped then main.opts.stopAt = lastT + EFFECT end
  end
  for _, plan in ipairs(list) do if plan.opts.interrupt then placeOwned(plan) end end

  -- 2. Secrets that answer the action, once it -- and whatever happened
  --    before them -- has been shown.
  local cursor = math.max(t, settle + gap)
  local firstAnswer
  for _, plan in ipairs(list) do
    if not plan.opts.interrupt then
      firstAnswer = firstAnswer or plan.opts.seq
      local at = cursor
      for _, p in ipairs(plans) do
        local o = p.opts
        if p ~= main and o and o.at and o.seq and o.seq < plan.opts.seq and p.sequence ~= "SecretReveal" then
          at = math.max(at, o.at + 0.2)
        end
      end
      plan.opts.at = at
      for _, p in ipairs(plans) do
        local o = p.opts
        if p ~= main and o and o.at and o.seq and o.seq > plan.opts.seq and not owned(o)
           and p.sequence ~= "SecretReveal" then
          o.at = math.max(o.at, at + STEP)
        end
      end
      placeOwned(plan)
      cursor = at + STEP
    end
  end

  -- 3. Changes read off the board afterwards may be a Secret's doing (Avenge's
  --    buff, Freezing Trap's bounce, Duplicate's cards): after the last one.
  local lastEffect = 0
  for _, plan in ipairs(list) do lastEffect = math.max(lastEffect, plan.opts.at + EFFECT) end
  for _, p in ipairs(plans) do
    local o = p.opts
    if p ~= main and o and o.at and not o.seq and p.sequence ~= "SecretReveal" then
      o.at = math.max(o.at, lastEffect)
    end
  end

  -- 4. The action's own impact must not show numbers an answering Secret caused.
  if main and firstAnswer then main.opts.uptoSeq = firstAnswer - 1 end

  -- 5. A Secret whose effect leaves nothing else to point at (Ice Block's
  --    Immune, Counterspell) still lands on its owner's hero.
  for _, plan in ipairs(list) do
    if (plan.opts.effects or 0) == 0 then
      local hero = plan.opts.instanceId and locate(game, plan.opts.instanceId)
      local immune = hero and hero.Has and hero:Has(ns.KEYWORD and ns.KEYWORD.IMMUNE or "IMMUNE")
      plans[#plans + 1] = { sequence = "AbilityEffect", opts = {
        kind = immune and "immune" or "secret", cardId = plan.opts.cardId,
        instanceId = plan.opts.instanceId, side = plan.opts.side, isHero = true,
        at = plan.opts.at + EFFECT, secret = plan.opts.seq, seq = plan.opts.seq } }
      plan.opts.effects = 1
    end
  end
  for _, plan in ipairs(list) do plans[#plans + 1] = plan end
end

--[[ What has to be remembered BEFORE an action is applied, because applying it
     destroys the evidence. Small on purpose -- a full snapshot every action
     would be the most expensive thing in the client. ]]
local function historyStats(game, entity)
  if not entity then return nil end
  return { cardId=entity.cardId, instanceId=entity.instanceId,
    atk=game:AttackValue(entity), hp=entity:Health(), maxHp=entity:MaxHealth() }
end

function Director.Before(game, player, action)
  if not (game and action) then return nil end
  local before = Director.BeforeAction(game, player, action)
  --[[ Where the bus's list of resolved triggers stands, so the plan can show
       exactly the triggers THIS action set off -- including an END_TURN's,
       which is where end-of-turn and start-of-turn triggers fire. ]]
  before = before or { eventSeq = game.bus and game.bus.seq }
  before.firedCount = game.bus and game.bus.fired and #game.bus.fired or 0
  before.effectPositions = {}
  --[[ The rest of what can change on the table without an event saying so --
       a freeze, a weapon, a crystal, a card conjured into a hand -- so
       PlanEffects can see that it did. ]]
  before.kind, before.player = action.kind, player
  before.powerCardId = action.kind == "HERO_POWER" and game.players[player].heroPower
    and game.players[player].heroPower.cardId or nil
  before.weapons, before.maxMana, before.handIds = {}, {}, {}
  for side = 1, 2 do
    local p = game.players[side]
    before.effectPositions[p.hero.instanceId] = {side=side, isHero=true, cardId=p.hero.cardId,
      frozen=p.hero.frozen and true or false}
    for _, e in ipairs(p.board) do
      before.effectPositions[e.instanceId] = {side=side, index=e.boardIndex, cardId=e.cardId,
        atk=game:AttackValue(e), maxHp=e:MaxHealth(), frozen=e.frozen and true or false}
    end
    local w = p.weapon
    before.weapons[side] = w and { cardId = w.cardId, durability = w:Health(), atk = game:AttackValue(w) } or false
    before.maxMana[side] = p.maxMana
    local ids = {}
    for _, c in ipairs(p.hand) do ids[c.instanceId] = true end
    before.handIds[side] = ids
  end
  local played = action.kind == "PLAY_CARD" and game.players[player].hand[action.handIndex]
  before.playedInstanceId = played and played.instanceId
  local source = action.kind == "ATTACK" and game:EntityById(action.attackerId)
    or action.kind == "PLAY_CARD" and game.players[player].hand[action.handIndex]
  before.sourceStats = historyStats(game, source)
  before.targetStats = historyStats(game, action.targetId and game:EntityById(action.targetId))
  before.historyEntities = { sourceStats=source,
    targetStats=action.targetId and game:EntityById(action.targetId) }
  return before
end

function Director.BeforeAction(game, player, action)
  if action.kind == "PLAY_CARD" or action.kind == "HERO_POWER" then
    local card = game.players[player].hand[action.handIndex]
    local target = action.targetId and game:EntityById(action.targetId)
    if not target and action.kind == "HERO_POWER" and game.players[player].heroPower.cardId == "DS1h_292" then
      target = game.players[game:Opponent(player)].hero
    end
    return { eventSeq=game.bus.seq, playedCardId = card and card.cardId,
      targetCardId=target and target.cardId,
      targetId=target and target.instanceId,
      targetSide=target and target.controller, targetIndex=target and target.boardIndex,
      targetIsHero=target and target.printed.type == ns.CARDTYPE.HERO }
  elseif action.kind == "ATTACK" then
    --[[ THE POSITIONS ARE EVIDENCE TOO, and they are destroyed by the attack.

         This used to keep only the two entities and read `boardIndex` off them
         afterwards. But a minion that dies swinging has been taken off the
         board by then, so its boardIndex is nil -- and the plan fell back to
         slot 1. Every trade where the attacker died therefore animated the
         LEFTMOST minion instead, which from the outside looks exactly like that
         minion attacking a second time.

         Surviving minions are no better off: a death anywhere in the row
         reindexes everything to its right, so the indices read afterwards
         belong to whoever slid into those slots. ]]
    local attacker = game:EntityById(action.attackerId)
    local defender = game:EntityById(action.targetId)
    return {
      eventSeq=game.bus.seq,
      attacker = attacker, defender = defender,
      attackerIndex = attacker and attacker.boardIndex or nil,
      defenderIndex = defender and defender.boardIndex or nil,
      attackerSide  = attacker and attacker.controller or nil,
      defenderSide  = defender and defender.controller or nil,
    }
  end
  return nil
end

function Director.Outcomes(game, before)
  local outcomes = {}
  if not before then return outcomes end
  -- Plain values survive later damage, buffs, deaths and reuse of board slots.
  for _, key in ipairs({"sourceStats", "targetStats"}) do
    local old = before[key]
    outcomes[key] = old and historyStats(game, game:EntityById(old.instanceId)
      or before.historyEntities and before.historyEntities[key]) or nil
  end
  for _,e in ipairs(game.bus.log) do
    if e.seq > (before.eventSeq or game.bus.seq) and
      (e.event == ns.EVENT.DAMAGE_DEALT or e.event == ns.EVENT.HEALED) then
      outcomes[#outcomes+1] = {targetId=e.targetId, cardId=e.targetCardId,
        amount=e.amount, health=e.healthAfter, armor=e.armorAfter,
        heal=e.event == ns.EVENT.HEALED}
    end
  end
  return outcomes
end

-- ================================================================== the rope

--[[ Start the clock for a new turn. Called when the turn number changes, from
     either side, so it also covers a turn that ended because the opponent
     played rather than because we did. ]]
function Director:ResetTurn(game)
  self.turn = game and game.turn
  self.phase = game and game.phase
  self.elapsed = 0
  self.ropeShown = false
  --[[ Must be cleared with the rest of the clock. Leaving it set means the
       turn-expiry fires once in the whole match and every later turn runs
       forever -- which looks exactly like the timer not being wired at all. ]]
  self.expired = false
  --[[ AND THE ROPE HAS TO COME DOWN. It is driven by a running timeline, not by
       the snapshot, so nothing else ever told it the turn was over: it burned
       to the end, stayed on screen fully burnt, and sat there through the
       opponent's turn and into the next one. A deadline that is still showing
       after the deadline passed is worse than no deadline at all. ]]
  self.onReset()
end

-- Both players see the active turn's rope. Only the active player's client
-- owns expiry; the other side observes the resulting network action.
function Director:Tick(game, dt)
  local plans = {}
  if not game or game.over then return plans end
  --[[ A phase change resets the clock exactly as a turn change does. Without
       it the mulligan's elapsed time would be carried straight into turn one,
       which arrives already part-burnt. ]]
  if game.turn ~= self.turn or game.phase ~= self.phase then self:ResetTurn(game) end

  --[[ THE MULLIGAN HAS ITS OWN CLOCK, and it is deliberately NOT gated on
       whose turn it is.

       Both players mulligan at once, so `activePlayer` says nothing about it --
       the player going second was never the active player during the mulligan
       and so never had a clock running at all. And when the clock did run, it
       called onExpire with no argument, the caller sent END_TURN, and the
       controller refused it because a mulligan was outstanding. The rope burned
       all the way down and then nothing happened.

       `what` tells the caller which deadline passed, so the answer can be the
       right one: confirm the mulligan, not end a turn that has not started. ]]
  local mulliganing = game.AwaitingMulligan and game:AwaitingMulligan(self.me)
  if not mulliganing and game.AwaitingMulligan and game:AwaitingMulligan() then return plans end
  local total, what
  if mulliganing then
    total, what = ns.RULES.MULLIGAN_SECONDS, "mulligan"
  else
    total, what = game:TurnSeconds(), "turn"
  end

  self.elapsed = (self.elapsed or 0) + (dt or 0)
  local ropeAt = total - math.min(ns.RULES.ROPE_SECONDS, total)
  local remaining = total - self.elapsed

  if not self.ropeShown and self.elapsed >= ropeAt then
    self.ropeShown = true
    --[[ The rope's length is whatever is actually left, not a constant. With
         Nozdormu out the whole turn is 15 seconds, so the rope IS the turn --
         which is exactly the card's text, and the first time anything has
         consumed Game:TurnSeconds. ]]
    plans[#plans + 1] = { sequence = "Rope", opts = { seconds = math.max(0.1, remaining) } }
  end

  if remaining <= 0 and not self.expired then
    self.expired = true
    --[[ The client whose deadline it is answers it ITSELF. In a duel that is an
         ordinary action which crosses the wire like any other, so the two
         clients cannot disagree about whether the rope ran out. ]]
    if mulliganing or game.activePlayer == self.me then self.onExpire(what) end
  end
  return plans
end

function Director:TurnRemaining(game)
  if not game then return nil end
  if game.AwaitingMulligan and game:AwaitingMulligan(self.me) then
    return math.max(0, ns.RULES.MULLIGAN_SECONDS - (self.elapsed or 0))
  end
  return math.max(0, game:TurnSeconds() - (self.elapsed or 0))
end

--[[ Hand a plan list to the choreography library and the stage. Kept here so
     the caller is one line and the name-to-function mapping exists once --
     a plan naming a sequence that does not exist is then a single nil check
     rather than a crash in an OnUpdate. ]]
function Director.Run(plans, stage, run)
  for _, plan in ipairs(plans or {}) do
    local sequence = ns.Choreography[plan.sequence]
    if sequence then
      local tl = sequence(stage, plan.opts or {})
      -- a Secret cutting into the action (Director:PlanSecrets)
      for _, gap in ipairs(tl and plan.gaps or {}) do tl:InsertGap(gap.at, gap.dur) end
      if tl and run then run(tl) end
    end
  end
end

return Director
