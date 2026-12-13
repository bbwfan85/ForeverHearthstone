--[[ Client/FX/Reel.lua

  THE MOTION REEL (docs/53): every kind of moment the match animates, one
  after another, on a practice table -- so the person tuning Choreography.FEEL
  can watch the whole vocabulary in a minute (`/fh fx`) or one moment again
  and again (`/fh fx kill`).

  Each scene is a SANDBOX game set up with exactly the board it needs, and one
  real action. The action runs through the real engine and the real Director
  (Main:Animated), so what plays is exactly what a match would play -- not a
  hand-written imitation of it that could drift. The sandbox has its own seed
  and is thrown away: no match, no collection, no RNG stream outside it is
  touched.

  Headless: no WoW API. Main plays the scenes (Main:FXReel).
]]
local ADDON, ns = ...

local Reel = {}
ns.FXReel = Reel

local FILLER = "CS2_231"   -- Wisp: a hand of something, doing nothing

local function newGame(class1, class2)
  local function deck()
    local d = {}
    for i = 1, 30 do d[i] = FILLER end
    return d
  end
  local g = ns.Game.New({ seed = 4242, firstPlayer = 1, players = {
    { class = class1 or "MAGE", deck = deck() },
    { class = class2 or "WARRIOR", deck = deck() } } })
  g:StartGame()
  g.bus:Drain()
  return g
end

-- A minion straight onto a board, ready to attack (the test fixtures' Put).
local function put(g, player, cardId)
  local p = g.players[player]
  local e = ns.Entity.New(g:Printed(cardId), player, g.ids)
  e.zone = ns.ZONE.PLAY
  e.summonedTurn = -1
  g:AttachScript(e)
  g.bus:StampPlayOrder(e)
  p.board[#p.board + 1] = e
  g:Reindex(player)
  g:RecalcAuras()
  return e
end

local function hand(g, player, cardId)
  local e = g:AddToHand(player, cardId)
  for i, c in ipairs(g.players[player].hand) do
    if c == e then return i, e end
  end
end

-- `player`'s turn, with mana to do anything.
local function ready(g, player)
  g.activePlayer = player
  local p = g.players[player]
  p.maxMana, p.mana, p.lockedMana = 10, 10, 0
  p.cardsPlayedThisTurn, p.heroPowerUsedThisTurn = 0, false
  for _, e in ipairs(p.board) do e.attacksThisTurn = 0 end
  p.hero.attacksThisTurn = 0
end

local function attack(a, d) return { kind = "ATTACK", attackerId = a.instanceId, targetId = d.instanceId } end
local function play(g, player, cardId, target, position)
  local i = hand(g, player, cardId)
  return { kind = "PLAY_CARD", handIndex = i, targetId = target and target.instanceId, position = position }
end

--[[ THE SCENES, in the order the reel plays them: what a player sees most
     first. `build` returns the game, the acting player and the action. ]]
Reel.SCENES = {
  { name = "attack", label = "Attack: Yeti (4/5) into Sen'jin (3/5) -- both survive",
    build = function()
      local g = newGame()
      local a = put(g, 1, "CS2_182"); put(g, 1, "CS2_231")
      put(g, 2, "CS2_120"); local d = put(g, 2, "CS2_179"); put(g, 2, "CS2_172")
      ready(g, 1)
      return g, 1, attack(a, d)
    end },
  { name = "kill", label = "Kill: Boulderfist Ogre (6) kills a Crocolisk -- its neighbours close up",
    build = function()
      local g = newGame()
      local a = put(g, 1, "CS2_200")
      put(g, 2, "CS2_172"); local d = put(g, 2, "CS2_120"); put(g, 2, "CS2_182")
      ready(g, 1)
      return g, 1, attack(a, d)
    end },
  { name = "trade", label = "Trade: Raptor (3/2) and Crocolisk (2/3) both die",
    build = function()
      local g = newGame()
      put(g, 1, "CS2_182"); local a = put(g, 1, "CS2_172")
      local d = put(g, 2, "CS2_120"); put(g, 2, "CS2_231")
      ready(g, 1)
      return g, 1, attack(a, d)
    end },
  { name = "face", label = "Weapon swing: a Warrior's Fiery War Axe to the face",
    build = function()
      local g = newGame("WARRIOR", "MAGE")
      g:EquipWeapon(1, "CS2_106")
      g.bus:Drain()
      ready(g, 1)
      return g, 1, attack(g.players[1].hero, g.players[2].hero)
    end },
  { name = "enemy", label = "Enemy attack: their Ogre swings at your Yeti (the opponent's grammar)",
    build = function()
      local g = newGame()
      local d = put(g, 1, "CS2_182"); put(g, 1, "CS2_172")
      local a = put(g, 2, "CS2_200")
      ready(g, 2)
      return g, 2, attack(a, d)
    end },
  { name = "play1", label = "Play a 1-drop: Murloc Raider taps the table",
    build = function()
      local g = newGame()
      put(g, 1, "CS2_182"); put(g, 1, "CS2_120")
      ready(g, 1)
      return g, 1, play(g, 1, "CS2_168", nil, 2)
    end },
  { name = "play8", label = "Play an 8-drop legendary: Ragnaros slams down",
    build = function()
      local g = newGame()
      put(g, 1, "CS2_182"); put(g, 1, "CS2_120")
      ready(g, 1)
      return g, 1, play(g, 1, "EX1_298", nil, 2)
    end },
  { name = "foeplay", label = "Enemy plays a minion: held up to be read, then lands",
    build = function()
      local g = newGame()
      put(g, 2, "CS2_120")
      ready(g, 2)
      return g, 2, play(g, 2, "CS2_200", nil, 1)
    end },
  { name = "bolt", label = "Spell: Fireball kills a Yeti (projectile, hit-stop, break)",
    build = function()
      local g = newGame()
      put(g, 2, "CS2_120"); local t = put(g, 2, "CS2_182")
      ready(g, 1)
      return g, 1, play(g, 1, "CS2_029", t)
    end },
  { name = "face_spell", label = "Spell to the face: Frostbolt (knock-back, freeze)",
    build = function()
      local g = newGame()
      ready(g, 1)
      return g, 1, play(g, 1, "CS2_024", g.players[2].hero)
    end },
  { name = "aoe", label = "Area: Flamestrike ripples left to right, killing some",
    build = function()
      local g = newGame()
      put(g, 2, "CS2_172"); put(g, 2, "CS2_182"); put(g, 2, "CS2_120"); put(g, 2, "CS2_200")
      ready(g, 1)
      return g, 1, play(g, 1, "CS2_032")
    end },
  { name = "heal", label = "Heal: Lesser Heal on a wounded hero (the green splat)",
    build = function()
      local g = newGame("PRIEST", "MAGE")
      g.players[1].hero.damage = 12
      ready(g, 1)
      return g, 1, { kind = "HERO_POWER", targetId = g.players[1].hero.instanceId }
    end },
  { name = "draw", label = "Draw: Arcane Intellect -- two cards arc in from the deck",
    build = function()
      local g = newGame()
      ready(g, 1)
      return g, 1, play(g, 1, "CS2_023")
    end },
  { name = "summon", label = "Summon: Murloc Tidehunter and its token pops in",
    build = function()
      local g = newGame()
      put(g, 1, "CS2_182")
      ready(g, 1)
      return g, 1, play(g, 1, "EX1_506", nil, 2)
    end },
  { name = "buff", label = "Buff: Blessing of Kings -- the numbers punch green",
    build = function()
      local g = newGame("PALADIN", "MAGE")
      local t = put(g, 1, "CS2_172")
      ready(g, 1)
      return g, 1, play(g, 1, "CS2_092", t)
    end },
  { name = "shield", label = "Divine Shield breaks: Raptor into Argent Squire",
    build = function()
      local g = newGame()
      local a = put(g, 1, "CS2_172")
      local d = put(g, 2, "EX1_008")
      ready(g, 1)
      return g, 1, attack(a, d)
    end },
  { name = "deathrattle", label = "Deathrattle: Harvest Golem breaks, then its token arrives",
    build = function()
      local g = newGame()
      local a = put(g, 1, "CS2_200")
      put(g, 2, "CS2_120"); local d = put(g, 2, "EX1_556")
      ready(g, 1)
      return g, 1, attack(a, d)
    end },
  { name = "secret", label = "Secret revealed: Explosive Trap answers an attack",
    build = function()
      local g = newGame("MAGE", "HUNTER")
      ready(g, 2)
      local ok = ns.Actions.Run(g, 2, play(g, 2, "EX1_610"))
      if not ok then return nil end
      local a = put(g, 1, "CS2_182"); put(g, 1, "CS2_172")
      ready(g, 1)
      return g, 1, attack(a, g.players[2].hero)
    end },
}

-- ====================================================== SCHOOLS (docs/55)

--[[ ONE SCENE PER SCHOOL'S IMPACT: a spell of that school with no signature
     of its own, so what plays is the GENERIC mapping (Signature.IMPACT) --
     `/fh fx schools`. ]]
local function cast(class, cardId, prefer, extra)
  return function()
    local g = newGame(class, "WARRIOR")
    put(g, 2, "CS2_120"); local t = put(g, 2, "CS2_182"); put(g, 2, "CS2_172")
    put(g, 1, "CS2_168")
    ready(g, 1)
    if extra then extra(g) end
    local target = prefer == "hero" and g.players[2].hero or t
    return g, 1, play(g, 1, cardId, target)
  end
end
Reel.SCHOOLS = {
  { name = "school_fire", label = "Fire: Demonfire -- impact_fire over the flat flash", build = cast("WARLOCK", "EX1_596") },
  { name = "school_frost", label = "Frost: Ice Lance -- frost_shatter, then the freeze sets", build = cast("MAGE", "CS2_031") },
  { name = "school_arcane", label = "Arcane: Arcane Shot -- arcane_burst", build = cast("HUNTER", "DS1_185") },
  { name = "school_holy", label = "Holy: Holy Fire -- holy_burst (shaded for the light table)", build = cast("PRIEST", "EX1_624") },
  { name = "school_shadow", label = "Shadow: Mortal Coil -- shadow_burst", build = cast("WARLOCK", "EX1_302") },
  { name = "school_nature", label = "Nature: Naturalize -- nature_bloom, a puff", build = cast("DRUID", "EX1_161") },
  { name = "school_lightning", label = "Lightning: Lightning Bolt -- a strike from above", build = cast("SHAMAN", "EX1_238") },
  { name = "school_orb", label = "Physical: Shiv -- impact_generic", build = cast("ROGUE", "EX1_278") },
  { name = "school_heavy", label = "Heavy physical: Cobra Shot -- impact_heavy", build = cast("HUNTER", "GVG_073") },
}

-- ================================================== SIGNATURES (docs/55)

--[[ A SCENE PER SIGNATURE RECIPE (Client/FX/Signature.lua), in the order
     worth watching. Most are built generically -- a table of minions, the
     card played through the real engine at a target the engine's own
     targeting rules call legal -- and the ones that need a setup (a turn to
     end, a minion to kill, a Secret to spring) say so. Several have an
     EDGE scene beside them: the outcome that differs from the usual. ]]
local FOES = { "CS2_120", "CS2_182", "CS2_172", "CS2_200" }   -- 2/3, 4/5, 3/2, 6/7
local FRIENDS = { "CS2_168", "CS2_182" }                       -- 2/1, 4/5

local function classOf(id)
  local p = ns.PrintedCards[id]
  local c = p and p.class
  if not c or c == "NEUTRAL" or c == "DREAM" then return "MAGE" end
  return c
end

local function lay(g, o)
  for _, id in ipairs(o.foes or FOES) do put(g, 2, id) end
  for _, id in ipairs(o.friends or FRIENDS) do put(g, 1, id) end
end

-- the engine's legal targets, the recipe's preference first
local function pick(legal, prefer)
  local function want(e)
    local hero = e.printed.type == ns.CARDTYPE.HERO
    if prefer == "foeHero" then return hero and e.controller == 2 end
    if prefer == "ownMinion" then return not hero and e.controller == 1 end
    if prefer == "ownHero" then return hero and e.controller == 1 end
    return not hero and e.controller == 2
  end
  local best
  for _, e in ipairs(legal) do
    if want(e) then
      best = best or e
      -- the second enemy minion (the Yeti) where there is one: a mid-board target
      if prefer == nil and e.boardIndex == 2 then best = e end
    end
  end
  return best or legal[1]
end

-- play `id` from hand (a spell, or a minion at `position`), aimed as the rules allow
local function playIt(g, id, o)
  local i, card = hand(g, 1, id)
  local target
  local T = ns.Targeting
  if T and T.WantsTarget(g, card, 1, o.mode) then
    target = pick(T.LegalTargets(g, card, 1, o.mode), o.prefer)
  end
  return { kind = "PLAY_CARD", handIndex = i, targetId = target and target.instanceId,
           position = o.position or 2, mode = o.mode }
end

local function scene(id, o)
  o = o or {}
  return function()
    local g = newGame(o.class or classOf(id), o.foeClass or "WARRIOR")
    if not o.bare then lay(g, o) end
    ready(g, 1)
    if o.setup then
      local stop = o.setup(g)
      if stop == false then return nil end
      ready(g, 1)
    end
    if o.action then return g, 1, o.action(g) end
    return g, 1, playIt(g, id, o)
  end
end

-- a minion of player 2's killed by player 1's big attacker (its deathrattle)
local function deathrattle(id, o)
  o = o or {}
  return function()
    local g = newGame("MAGE", "WARRIOR")
    put(g, 2, "CS2_120"); local victim = put(g, 2, id); put(g, 2, "CS2_182")
    put(g, 1, "CS2_168"); local giant = put(g, 1, "EX1_105"); put(g, 1, "CS2_182")
    if o.setup then o.setup(g) end
    ready(g, 1)
    return g, 1, attack(giant, victim)
  end
end

-- player 1 ends the turn with `id` on the table (a turn's-end trigger)
local function turnEnd(id, o)
  o = o or {}
  return function()
    local g = newGame("MAGE", "WARRIOR")
    if not o.bare then lay(g, o) end
    put(g, o.side or 1, id)
    ready(g, 1)
    if o.setup then o.setup(g); ready(g, 1) end
    return g, 1, { kind = "END_TURN" }
  end
end

-- player 2 arms a Secret; player 1 then does `act`
local function secret(id, act, class)
  return function()
    local g = newGame("MAGE", class or "HUNTER")
    ready(g, 2)
    local ok = ns.Actions.Run(g, 2, play(g, 2, id))
    if not ok then return nil end
    return act(g)
  end
end

Reel.SIG_SCENES = {
  -- the twenty-five that must be bespoke, roughly in the order to watch them
  { card = "CS2_029", label = "Fireball: big fast fireball, heavy explosion, long hit-stop", build = scene("CS2_029") },
  { card = "EX1_279", label = "Pyroblast: charge-up at the hero, huge ball, flash, the most shake", build = scene("EX1_279") },
  { card = "CS2_032", label = "Flamestrike: a wall of fire sweeps their board left to right", build = scene("CS2_032") },
  { card = "EX1_312", label = "Twisting Nether: the table darkens, every minion is pulled into the vortex",
    build = scene("EX1_312", { foes = { "CS2_120", "EX1_556", "CS2_200" } }) },
  { card = "EX1_407", label = "Brawl: everyone into the dust cloud; the engine's survivor stands", build = scene("EX1_407", { class = "WARRIOR" }) },
  { card = "NEW1_030", label = "Deathwing: the table darkens, he lands, the shockwave wipes the board",
    build = scene("NEW1_030", { setup = function(g) hand(g, 1, "CS2_029"); hand(g, 1, "CS2_024") end }) },
  { card = "EX1_298", label = "Ragnaros the Firelord: a fiery, heavy landing", build = scene("EX1_298") },
  { name = "EX1_298_turn", card = "EX1_298", label = "Ragnaros at the end of the turn: a fireball from him, an explosion",
    build = turnEnd("EX1_298") },
  { card = "NEW1_021", label = "Doomsayer: an ominous glow, then a flash wipes the board",
    build = turnEnd("NEW1_021", { side = 2 }) },
  { card = "GVG_110", label = "Dr. Boom: a heavy landing and two Boom Bots", build = scene("GVG_110") },
  { card = "GVG_110t", label = "Boom Bot: its bomb lobbed from where it died, an explosion", build = deathrattle("GVG_110t") },
  { card = "EX1_016", label = "Sylvanas Windrunner: her deathrattle steals a minion across the table on a tether",
    build = deathrattle("EX1_016") },
  { card = "NEW1_019", label = "Knife Juggler: a thrown blade from the Juggler for every hound (capped, merged)",
    build = scene("EX1_538", { class = "HUNTER", friends = { "NEW1_019" } }) },
  { card = "CS2_024", label = "Frostbolt: a frost bolt, a shatter, the freeze sets", build = scene("CS2_024") },
  { card = "CS2_028", label = "Blizzard: ice shards rain in a stagger, each freezes", build = scene("CS2_028") },
  { card = "CS2_026", label = "Frost Nova: a frost ring out from the hero, each minion freezes in turn", build = scene("CS2_026") },
  { card = "EX1_277", label = "Arcane Missiles: three staggered missiles, each its own burst", build = scene("EX1_277") },
  { card = "CS2_022", label = "Polymorph: motes close in, a puff -- and the Sheep pops in", build = scene("CS2_022") },
  { card = "CS2_062", label = "Hellfire: fire erupts over the whole table, heroes too", build = scene("CS2_062") },
  { card = "CS2_057", label = "Shadow Bolt: a smoking shadow bolt, a shadow burst", build = scene("CS2_057") },
  { card = "EX1_323", label = "Lord Jaraxxus: a fel flash, a shake, his hero takes over", build = scene("EX1_323") },
  { card = "CS2_093", label = "Consecration: golden light blooms across their board", build = scene("CS2_093") },
  { card = "CS1_112", label = "Holy Nova: a ring of light -- their side hit, yours healed",
    build = scene("CS1_112", { setup = function(g) g.players[1].hero.damage = 8; g.players[1].board[2].damage = 3 end }) },
  { card = "CS1_113", label = "Mind Control: a dark grip, the minion glides across on a tether", build = scene("CS1_113") },
  { card = "CS2_012", label = "Swipe: one big claw on the target, smaller ones ripple out", build = scene("CS2_012") },
  { card = "EX1_259", label = "Lightning Storm: strikes in a random-looking (fixed) order", build = scene("EX1_259") },
  { card = "CS2_108", label = "Execute: a heavy cross-cut on a damaged minion",
    build = scene("CS2_108", { setup = function(g) g.players[2].board[2].damage = 1 end }) },
  { card = "EX1_400", label = "Whirlwind: a spinning slash ring over the whole table", build = scene("EX1_400") },
  { card = "CS2_011", label = "Savage Roar: a roar ring, every friendly minion punches red-orange", build = scene("CS2_011") },
  -- the rest
  { card = "CS2_025", label = "Arcane Explosion", build = scene("CS2_025") },
  { card = "EX1_308", label = "Soulfire", build = scene("EX1_308") },
  { card = "EX1_310", label = "Doomguard: a heavy fel landing", build = scene("EX1_310") },
  { card = "EX1_313", label = "Pit Lord", build = scene("EX1_313") },
  { card = "CS2_094", label = "Hammer of Wrath: falling out of the sky", build = scene("CS2_094") },
  { card = "CS2_092", label = "Blessing of Kings: gold shimmer, the numbers punch", build = scene("CS2_092", { prefer = "ownMinion" }) },
  { card = "EX1_384", label = "Avenging Wrath: eight holy missiles", build = scene("EX1_384") },
  { card = "EX1_354", label = "Lay on Hands", build = scene("EX1_354", { prefer = "ownHero",
      setup = function(g) g.players[1].hero.damage = 14 end }) },
  { card = "EX1_619", label = "Equality", build = scene("EX1_619") },
  { card = "EX1_383", label = "Tirion Fordring: a legendary landing, his shield forming", build = scene("EX1_383") },
  { card = "EX1_622", label = "Shadow Word: Death", build = scene("EX1_622", { foes = { "CS2_120", "CS2_200" } }) },
  { card = "CS2_234", label = "Shadow Word: Pain", build = scene("CS2_234") },
  { card = "CS1_130", label = "Holy Smite", build = scene("CS1_130") },
  { card = "DS1_233", label = "Mind Blast", build = scene("DS1_233") },
  { card = "EX1_621", label = "Circle of Healing", build = scene("EX1_621",
      { setup = function(g) g.players[1].board[2].damage = 3; g.players[2].board[2].damage = 2 end }) },
  { card = "EX1_173", label = "Starfire", build = scene("EX1_173") },
  { card = "NEW1_007", label = "Starfall (2 to all their minions)", build = scene("NEW1_007", { mode = 2 }) },
  { card = "CS2_008", label = "Moonfire", build = scene("CS2_008") },
  { card = "EX1_154", label = "Wrath", build = scene("EX1_154", { mode = 1 }) },
  { card = "EX1_571", label = "Force of Nature: treants bloom in", build = scene("EX1_571", { friends = {} }) },
  { card = "EX1_169", label = "Innervate: the crystals pop", build = scene("EX1_169") },
  { card = "EX1_539", label = "Kill Command", build = scene("EX1_539") },
  { card = "DS1_183", label = "Multi-Shot: two arrows", build = scene("DS1_183") },
  { card = "DS1_185", label = "Arcane Shot", build = scene("DS1_185") },
  { card = "EX1_537", label = "Explosive Shot: the blast, then its neighbours", build = scene("EX1_537") },
  { card = "EX1_538", label = "Unleash the Hounds: hounds pop in a rapid stagger", build = scene("EX1_538", { friends = {} }) },
  { card = "EX1_617", label = "Deadly Shot", build = scene("EX1_617") },
  { card = "EX1_610", label = "Explosive Trap: the trap bursts over their side",
    build = secret("EX1_610", function(g)
      local a = put(g, 1, "CS2_182"); put(g, 1, "CS2_172"); ready(g, 1)
      return g, 1, attack(a, g.players[2].hero) end) },
  { card = "EX1_611", label = "Freezing Trap: ice, then the attacker goes back to the hand",
    build = secret("EX1_611", function(g)
      local a = put(g, 1, "CS2_182"); ready(g, 1)
      return g, 1, attack(a, g.players[2].hero) end) },
  { card = "EX1_554", label = "Snake Trap: snakes pop in",
    build = secret("EX1_554", function(g)
      local d = put(g, 2, "CS2_120"); local a = put(g, 1, "CS2_182"); ready(g, 1)
      return g, 1, attack(a, d) end) },
  { card = "CS2_072", label = "Backstab", build = scene("CS2_072") },
  { card = "EX1_124", label = "Eviscerate: a cross slash", build = scene("EX1_124") },
  { card = "CS2_076", label = "Assassinate: a slash, a dark burst", build = scene("CS2_076") },
  { card = "EX1_129", label = "Fan of Knives", build = scene("EX1_129") },
  { card = "CS2_233", label = "Blade Flurry", build = scene("CS2_233", { setup = function(g) g:EquipWeapon(1, "CS2_080"); g.bus:Drain() end }) },
  { card = "EX1_581", label = "Sap", build = scene("EX1_581") },
  { card = "NEW1_004", label = "Vanish: smoke on every minion as they go home", build = scene("NEW1_004") },
  { card = "CS2_077", label = "Sprint", build = scene("CS2_077") },
  { card = "EX1_238", label = "Lightning Bolt", build = scene("EX1_238") },
  { card = "EX1_251", label = "Forked Lightning", build = scene("EX1_251") },
  { card = "EX1_241", label = "Lava Burst", build = scene("EX1_241") },
  { card = "EX1_246", label = "Hex: the Frog pops in", build = scene("EX1_246") },
  { card = "CS2_046", label = "Bloodlust: a red pulse runs along your minions", build = scene("CS2_046") },
  { card = "EX1_248", label = "Feral Spirit", build = scene("EX1_248", { friends = {} }) },
  { card = "EX1_245", label = "Earth Shock", build = scene("EX1_245") },
  { card = "CS2_049", label = "Totemic Call: a totem pops from the hero power",
    build = scene("CS2_049", { class = "SHAMAN", friends = {}, action = function() return { kind = "HERO_POWER" } end }) },
  { card = "EX1_410", label = "Shield Slam", build = scene("EX1_410", { setup = function(g) g.players[1].hero.armor = 6 end }) },
  { card = "EX1_408", label = "Mortal Strike", build = scene("EX1_408") },
  { card = "CS2_114", label = "Cleave: two targets", build = scene("CS2_114") },
  { card = "CS2_103", label = "Charge", build = scene("CS2_103", { prefer = "ownMinion" }) },
  { card = "CS2_102", label = "Armor Up!: a shield forms on the hero",
    build = scene("CS2_102", { class = "WARRIOR", action = function() return { kind = "HERO_POWER" } end }) },
  { card = "EX1_606", label = "Shield Block", build = scene("EX1_606") },
  { card = "EX1_414", label = "Grommash Hellscream", build = scene("EX1_414") },
  { card = "EX1_572", label = "Ysera", build = scene("EX1_572") },
  { card = "EX1_561", label = "Alexstrasza: dragon-fire on a hero", build = scene("EX1_561", { prefer = "foeHero" }) },
  { card = "EX1_563", label = "Malygos", build = scene("EX1_563") },
  { card = "EX1_562", label = "Onyxia: whelps fill the board in a ripple", build = scene("EX1_562", { friends = { "CS2_168" } }) },
  { card = "EX1_560", label = "Nozdormu", build = scene("EX1_560") },
  { card = "EX1_110", label = "Cairne Bloodhoof: Baine arrives", build = deathrattle("EX1_110") },
  { card = "EX1_002", label = "The Black Knight: a dark blade for their Taunt",
    build = scene("EX1_002", { foes = { "CS2_120", "CS2_179", "CS2_182" } }) },
  { card = "EX1_116", label = "Leeroy Jenkins: whelps on their side", build = scene("EX1_116") },
  { card = "EX1_249", label = "Baron Geddon: a ring of fire at the turn's end", build = turnEnd("EX1_249") },
  { card = "EX1_559", label = "Archmage Antonidas: a Fireball for the hand",
    build = scene("CS2_024", { friends = { "EX1_559" } }) },
  { card = "FP1_013", label = "Kel'Thuzad: the dead rise at the turn's end",
    build = turnEnd("FP1_013", { setup = function(g)
      local a = g.players[1].board[2]; local d = g.players[2].board[3]
      ns.Actions.Run(g, 1, attack(a, d)) end }) },
  { card = "FP1_030", label = "Loatheb", build = scene("FP1_030") },
  { card = "GVG_114", label = "Sneed's Old Shredder", build = deathrattle("GVG_114") },
  { card = "EX1_097", label = "Abomination: a poison blast over the table", build = deathrattle("EX1_097") },
  { card = "FP1_024", label = "Unstable Ghoul", build = deathrattle("FP1_024") },
  { card = "GVG_076", label = "Explosive Sheep", build = deathrattle("GVG_076") },
  { card = "NEW1_020", label = "Wild Pyromancer: a ring of fire after a spell",
    build = scene("CS2_023", { friends = { "NEW1_020", "CS2_182" } }) },
  { card = "EX1_007", label = "Acolyte of Pain: hit, and a card is drawn",
    build = scene("EX1_007", { action = function(g)
      local acolyte = put(g, 2, "EX1_007"); return attack(g.players[1].board[1], acolyte) end }) },
  { card = "CS2_235", label = "Northshire Cleric: a heal, and a card drawn",
    build = scene("CS2_235", { class = "PRIEST", friends = { "CS2_235", "CS2_182" },
      action = function(g) local y = g.players[1].board[2]; y.damage = 2
        return { kind = "HERO_POWER", targetId = y.instanceId } end }) },
  { card = "GVG_045", label = "Imp-losion: the blast, then the imps", build = scene("GVG_045", { friends = {} }) },
  { card = "GVG_008", label = "Lightbomb", build = scene("GVG_008") },
  { card = "EX1_303", label = "Shadowflame", build = scene("EX1_303", { prefer = "ownMinion" }) },
  { card = "GVG_053", label = "Shieldmaiden", build = scene("GVG_053") },
  { card = "GVG_069", label = "Antique Healbot", build = scene("GVG_069", { setup = function(g) g.players[1].hero.damage = 12 end }) },
  { card = "GVG_096", label = "Piloted Shredder: pop-out", build = deathrattle("GVG_096") },
  { card = "EX1_082", label = "Mad Bomber: three bombs lobbed", build = scene("EX1_082") },
  { card = "GVG_090", label = "Madder Bomber: six bombs (merged past the cap)", build = scene("GVG_090") },
  { card = "GVG_099", label = "Bomb Lobber", build = scene("GVG_099") },
  { card = "GVG_001", label = "Flamecannon", build = scene("GVG_001") },
  { card = "GVG_003", label = "Unstable Portal: a portal, a card", build = scene("GVG_003") },
  { card = "GVG_038", label = "Crackle", build = scene("GVG_038") },
  { card = "GVG_061", label = "Muster for Battle", build = scene("GVG_061", { friends = {} }) },
  { card = "GVG_060", label = "Quartermaster: the recruits glow",
    build = scene("GVG_060", { friends = { "CS2_101t", "CS2_101t" } }) },
  { card = "GVG_004", label = "Goblin Blastmage: bolts split among them",
    build = scene("GVG_004", { friends = { "GVG_006" } }) },
  -- edges: the outcome that differs from the usual
  { name = "edge_fireball_countered", card = "CS2_029", label = "EDGE: Fireball countered -- it fizzles, nothing flies",
    build = secret("EX1_287", function(g)
      local t = put(g, 2, "CS2_182"); ready(g, 1)
      return g, 1, play(g, 1, "CS2_029", t) end, "MAGE") },
  { name = "edge_fireball_bent", card = "CS2_029", label = "EDGE: Fireball into Spellbender -- the reveal first, then the ball at the bender",
    build = secret("tt_010", function(g)
      local t = put(g, 2, "CS2_182"); put(g, 1, "CS2_168"); ready(g, 1)
      return g, 1, play(g, 1, "CS2_029", t) end, "MAGE") },
  { name = "edge_fireball_face", card = "CS2_029", label = "EDGE: Fireball to the face",
    build = scene("CS2_029", { prefer = "foeHero", foes = {} }) },
  { name = "edge_flamestrike_empty", card = "CS2_032", label = "EDGE: Flamestrike on an empty board -- the wall still sweeps",
    build = scene("CS2_032", { foes = {} }) },
  { name = "edge_nether_empty", card = "EX1_312", label = "EDGE: Twisting Nether on an empty table",
    build = scene("EX1_312", { bare = true }) },
  { name = "edge_ragnaros_face", card = "EX1_298", label = "EDGE: Ragnaros with nothing to hit but the face",
    build = turnEnd("EX1_298", { foes = {}, friends = {} }) },
  { name = "edge_deathwing_empty", card = "NEW1_030", label = "EDGE: Deathwing on an empty table with an empty hand",
    build = scene("NEW1_030", { bare = true, setup = function(g) g.players[1].hand = {} end }) },
  { name = "edge_brawl_two", card = "EX1_407", label = "EDGE: Brawl with two minions -- whichever the engine keeps",
    build = scene("EX1_407", { class = "WARRIOR", foes = { "CS2_120" }, friends = { "CS2_168" } }) },
  -- one puff, one minion, at its final seat -- however many fit (docs/55)
  { name = "edge_unleash_1", card = "EX1_538", label = "EDGE: Unleash the Hounds against one minion -- one hound",
    build = scene("EX1_538", { class = "HUNTER", friends = {}, foes = { "CS2_182" } }) },
  { name = "edge_unleash_7", card = "EX1_538", label = "EDGE: Unleash the Hounds against seven -- seven hounds, each from its own puff",
    build = scene("EX1_538", { class = "HUNTER", friends = {},
      foes = { "CS2_120", "CS2_182", "CS2_172", "CS2_200", "CS2_120", "CS2_182", "CS2_172" } }) },
  { name = "edge_unleash_room2", card = "EX1_538", label = "EDGE: Unleash with room for two -- two hounds, no more",
    build = scene("EX1_538", { class = "HUNTER", friends = { "CS2_168", "CS2_168", "CS2_168", "CS2_168", "CS2_168" },
      foes = { "CS2_120", "CS2_182", "CS2_172", "CS2_200", "CS2_120", "CS2_182", "CS2_172" } }) },
  { name = "edge_onyxia_crowded", card = "EX1_562", label = "EDGE: Onyxia with five minions down -- one whelp",
    build = scene("EX1_562", { friends = { "CS2_168", "CS2_168", "CS2_168", "CS2_168", "CS2_168" } }) },
  { name = "edge_mirror_entity", card = "EX1_294", label = "EDGE: Mirror Entity answers a minion -- it lands, THEN the copy pops in",
    build = secret("EX1_294", function(g)
      ready(g, 1); return g, 1, play(g, 1, "CS2_182", nil, 1) end, "MAGE") },
  { name = "edge_juggler_storm", card = "NEW1_019", label = "EDGE: the chain -- two Jugglers and seven hounds (the cap holds)",
    build = scene("EX1_538", { class = "HUNTER", friends = { "NEW1_019", "NEW1_019" },
      foes = { "CS2_120", "CS2_182", "CS2_172", "CS2_200", "CS2_120", "CS2_182", "CS2_172" } }) },
}
for _, s in ipairs(Reel.SIG_SCENES) do
  s.name = s.name or s.card
  s.signature = true
end

-- ================================================================ lookup

local GROUPS = { { "motion", Reel.SCENES }, { "schools", Reel.SCHOOLS }, { "signatures", Reel.SIG_SCENES } }

local function plain(s) return (s or ""):lower():gsub("[^%w]", "") end

--[[ A scene by its name, by a card id (any case) or by a card's name, whole
     or the start of it: `/fh fx kill`, `/fh fx CS2_029`, `/fh fx fireball`,
     `/fh fx twisting`. ]]
function Reel.Find(name)
  if not name or name == "" then return nil end
  local low = name:lower()
  for _, g in ipairs(GROUPS) do
    for _, s in ipairs(g[2]) do if s.name:lower() == low then return s end end
  end
  local key = plain(name)
  if key == "" then return nil end
  local prefix
  for _, s in ipairs(Reel.SIG_SCENES) do
    local printed = ns.PrintedCards and ns.PrintedCards[s.card]
    local cardName = plain(printed and printed.name)
    if cardName == key then return s end
    if not prefix and cardName:sub(1, #key) == key then prefix = s end
  end
  return prefix
end

function Reel.Names(group)
  local out = {}
  for _, g in ipairs(GROUPS) do
    if not group or g[1] == group then
      for _, s in ipairs(g[2]) do out[#out + 1] = s.name end
    end
  end
  return table.concat(out, " ")
end

--[[ `/fh fx list`: the scenes in their groups, a signature by card name. ]]
function Reel.List()
  local lines = {}
  lines[#lines + 1] = "motion: " .. Reel.Names("motion")
  lines[#lines + 1] = "schools (/fh fx schools): " .. Reel.Names("schools")
  local names = {}
  for _, s in ipairs(Reel.SIG_SCENES) do
    local printed = ns.PrintedCards and ns.PrintedCards[s.card]
    if s.name == s.card then names[#names + 1] = printed and printed.name or s.card end
  end
  lines[#lines + 1] = "signatures (/fh fx sig, or /fh fx <card>): " .. table.concat(names, ", ")
  local edges = {}
  for _, s in ipairs(Reel.SIG_SCENES) do if s.name:find("^edge_") then edges[#edges + 1] = s.name end end
  lines[#lines + 1] = "edges: " .. table.concat(edges, " ")
  return lines
end

function Reel.Group(name)
  for _, g in ipairs(GROUPS) do if g[1] == name then return g[2] end end
  return nil
end

--- Build a scene: game, acting player, action -- or nil when it cannot be set.
function Reel.Build(scene)
  if type(scene) == "string" then scene = Reel.Find(scene) end
  if not scene then return nil end
  local ok, g, player, action = pcall(scene.build)
  if not ok or not g then return nil end
  return g, player, action
end

return Reel
