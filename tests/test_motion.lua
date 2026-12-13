--[[ tests/test_motion.lua -- the motion-feel pass (docs/53).

  What can be proved headless about how the match MOVES: that every sequence
  has its beats in Hearthstone's order (anticipation, strike, hit-stop, recoil,
  settle), that the blow's weight scales with its damage, that the speed-up
  scales the hit-stop with everything else, that durations stay inside the
  pacing budget, and -- through the frame stub -- that every lock taken is let
  go and nothing an animation drew outlives it. Whether it LOOKS right is the
  reel's job (/fh fx).
]]
local H = require("tests.harness")
local Stub = require("tests.wowstub")

-- ------------------------------------------------------------- mock stage

--[[ Records every call with the timeline time it happened at, so a test can
     ask where an actor was at any moment. `aim` answers SpellAim. ]]
local function Mock(opts)
  opts = opts or {}
  local s = { calls = {}, t = 0, poses = {} }
  local function rec(what, ...) s.calls[#s.calls + 1] = { what = what, t = s.t, args = { ... } } end
  local handles = {}
  local function handle(tag)
    if handles[tag] then return handles[tag] end
    local h = { tag = tag }
    for _, name in ipairs({ "Pos", "Scale", "Alpha", "Rot", "Flip", "Glow", "Burst", "Shove", "Shake",
                            "Flash", "Vignette", "Desaturate", "Raise", "Puff", "Rays" }) do
      h[name] = function(_, ...) rec(tag .. ":" .. name, ...); return h end
    end
    h.Pose = function(_, x, y, sc, r, sy)
      rec(tag .. ":Pose", x, y, sc, r, sy)
      s.poses[tag] = s.poses[tag] or {}
      local list = s.poses[tag]
      list[#list + 1] = { t = s.t, x = x, y = y, s = sc, r = r, sy = sy }
      return h
    end
    handles[tag] = h
    return h
  end
  s.Card    = function(_, i) return handle("Card" .. tostring(i)) end
  s.Minion  = function(_, side, i) return handle(side .. tostring(i)) end
  s.Hero    = function(_, side) return handle("Hero" .. tostring(side)) end
  s.Board   = function() return handle("Board") end
  s.Screen  = function() return handle("Screen") end
  s.Sound   = function(_, key) rec("Sound", key) end
  s.Kick    = function(_, ux, uy, a) rec("Kick", ux, uy, a) end
  s.Impact  = function(_, upto, noJolt) rec("Impact", upto, noJolt) end
  s.Particles = function() end
  s.ActorSound = function() end
  if opts.delta ~= false then
    s.Delta = function() return 0, 200 end          -- straight up the table
  end
  if opts.aim then s.SpellAim = function() return opts.aim end end
  function s:Count(what)
    local n = 0
    for _, c in ipairs(self.calls) do if c.what == what then n = n + 1 end end
    return n
  end
  function s:Max(what, arg)
    local m = 0
    for _, c in ipairs(self.calls) do if c.what == what then m = math.max(m, c.args[arg or 1] or 0) end end
    return m
  end
  return s
end

-- Run a timeline in fixed steps, stamping the mock's clock.
local function run(tl, s, step)
  step = step or 1 / 120
  tl:Start()
  local guard = 0
  while tl.running and guard < 100000 do
    guard = guard + 1
    s.t = tl.t + step
    tl:Tick(step)
  end
  return tl
end

local function track(tl, label)
  for _, tr in ipairs(tl.tracks) do if tr.label == label then return tr end end
end

-- ================================================================= easing

H.suite("motion: the easing library has Hearthstone's curves", function(ns, H)
  local E = ns.Timeline.easing
  for _, name in ipairs({ "quartIn", "quartOut", "quintIn", "quintOut", "quintInOut",
                          "sineInOut", "expoOut", "backInOut", "springOut", "elasticOut" }) do
    H.ok(math.abs(E[name](0)) < 1e-6, name .. " starts at 0")
    H.ok(math.abs(E[name](1) - 1) < 1e-6, name .. " ends at 1")
  end
  -- a strike accelerates, a settle decelerates
  H.ok(E.quintIn(0.5) < 0.1 and E.cubicIn(0.5) < 0.2, "the in-curves start slow (a strike gathers speed)")
  H.ok(E.quintOut(0.5) > 0.9, "the out-curves arrive fast and ease in")
  local peak = 0
  for i = 0, 100 do peak = math.max(peak, E.springOut(i / 100)) end
  H.ok(peak > 1.02, "a spring overshoots before it settles (" .. peak .. ")")
  -- parameters bound once, at build time
  local soft, hard = ns.Timeline.Ease({ "backOut", 0.5 }), ns.Timeline.Ease({ "backOut", 3 })
  H.ok(hard(0.7) > soft(0.7), "{ 'backOut', s } binds its overshoot")
  H.eq(ns.Timeline.Ease({ "nonsense" })(0.3), 0.3, "an unknown name in a table is still linear")
end)

H.suite("motion: a post-step runs once a tick after every track, and survives a gap", function(ns, H)
  local tl = ns.Timeline.New("t")
  local order = {}
  tl:Over(0.5, 0.2, "linear", "late", function() order[#order + 1] = "track" end)
  tl:Post(function() order[#order + 1] = "post" end)
  tl:InsertGap(0.1, 0.5)
  tl:RunAll(0.1)
  H.eq(order[#order], "post", "the post-step runs after the tracks of the last tick")
  local tracks, posts = 0, 0
  for _, o in ipairs(order) do if o == "post" then posts = posts + 1 else tracks = tracks + 1 end end
  H.ok(posts >= 12, "it runs every tick, including after the gap (" .. posts .. ")")
  -- one that throws is dropped, the timeline carries on
  local tl2 = ns.Timeline.New("t2")
  local done = false
  tl2:At(0.2, "end", function() done = true end)
  tl2:Post(function() error("boom") end)
  _G.geterrorhandler = function() return function() end end
  tl2:RunAll(0.05)
  _G.geterrorhandler = nil
  H.ok(done, "a failing post-step does not stop the show")
end)

-- ================================================================= attack

H.suite("motion: an attack is anticipation, strike, hit-stop, recoil, settle -- in that order", function(ns, H)
  local s = Mock()
  local tl = run(ns.Choreography.Attack(s, { attackerSide = "self", attackerIndex = 1,
    defenderSide = "foe", defenderIndex = 1, damage = 4 }), s)
  local order = { "raise", "anticipation", "windup", "lunge", "impact", "hitstop", "recoil", "recoil_settle", "lower" }
  for i = 1, #order - 1 do
    H.ok(tl:FiredBefore(order[i], order[i + 1]), order[i] .. " before " .. order[i + 1])
  end
  H.ok(tl:FiredBefore("hitstop", "settle") and tl:FiredBefore("settle", "lower"), "the attacker settles after the hit-stop")
  local B = ns.Choreography.AttackBeats({ damage = 4 })
  H.ok(math.abs(track(tl, "hitstop").dur - B.hitstop) < 1e-9, "the hit-stop is the beats' hit-stop")
  H.ok(math.abs(track(tl, "settle").at - B.after) < 1e-9, "and the settle starts when it ends")
  -- the anticipation lifts it: the attacker grows before it moves forward
  local lifted = false
  for _, p in ipairs(s.poses.self1) do
    if p.t < B.lungeAt and p.s > 1.05 then lifted = true end
  end
  H.ok(lifted, "the attacker lifts (scales up) during the anticipation")
  -- and it draws back (away from the target, +y) before striking
  local back = 0
  for _, p in ipairs(s.poses.self1) do if p.t < B.lungeAt then back = math.min(back, p.y) end end
  H.ok(back < -5, "it draws back first (" .. back .. ")")
  H.eq(s:Count("self1:Raise"), 2, "raised over the table, then lowered")
  -- home exactly, at its true size
  local last = s.poses.self1[#s.poses.self1]
  H.ok(math.abs(last.x) < 1e-6 and math.abs(last.y) < 1e-6 and math.abs(last.s - 1) < 1e-6, "settles exactly home")
  local lastD = s.poses.foe1[#s.poses.foe1]
  H.ok(math.abs(lastD.x) < 1e-6 and math.abs(lastD.y) < 1e-6, "the defender springs exactly home")
end)

H.suite("motion: the lunge accelerates and bows; the hit-stop freezes both combatants", function(ns, H)
  local s = Mock()
  local tl = run(ns.Choreography.Attack(s, { attackerSide = "self", attackerIndex = 1,
    defenderSide = "foe", defenderIndex = 1, damage = 5 }), s, 1 / 240)
  local B = ns.Choreography.AttackBeats({ damage = 5 })
  local F = ns.Choreography.FEEL
  local mid = B.lungeAt + F.ATTACK_LUNGE_TIME / 2
  local yStart, yMid, yEnd, bowed
  for _, p in ipairs(s.poses.self1) do
    if p.t <= B.lungeAt + 1e-9 then yStart = p.y end
    if p.t <= mid then yMid = p.y end
    if p.t <= B.impact + 1e-9 then yEnd = p.y end
    if p.t > B.lungeAt and p.t < B.impact and math.abs(p.x) > 1 then bowed = true end
  end
  H.ok((yMid - yStart) < (yEnd - yMid), "covers less ground in the first half than the second: it accelerates")
  H.ok(bowed, "it travels along a slight arc, not a ruler line")
  -- during the hit-stop nothing moves
  local function frozen(tag)
    local first
    for _, p in ipairs(s.poses[tag] or {}) do
      if p.t > B.impact + 0.006 and p.t < B.after - 0.006 then
        first = first or p
        if math.abs(p.x - first.x) > 1e-6 or math.abs(p.y - first.y) > 1e-6 then return false end
      end
    end
    return true
  end
  H.ok(frozen("self1"), "the attacker is frozen in the hit-stop")
  H.ok(frozen("foe1"), "so is the defender")
  H.ok(s:Count("foe1:Glow") > 0, "what was hit flashes")
end)

H.suite("motion: the blow's weight scales with its damage", function(ns, H)
  local C = ns.Choreography
  H.ok(C.HitStop(1) >= 0.06 - 1e-9 and C.HitStop(1) <= 0.09, "a 1-damage hit-stop is 0.06-0.09s")
  H.ok(C.HitStop(8) > C.HitStop(1), "a big blow freezes longer")
  H.ok(C.HitStop(8, true) > C.HitStop(8), "a killing blow longer still")
  H.eq(C.ShakeFor(1), 0, "a 1-damage hit does not shake the table")
  H.ok(C.ShakeFor(2) > 0 and C.ShakeFor(8) > C.ShakeFor(4) and C.ShakeFor(4) > C.ShakeFor(2), "the shake rises with damage")
  H.eq(C.ShakeFor(12), C.ShakeFor(8), "and tops out at 8+")
  H.ok(C.RecoilFor(8) > C.RecoilFor(1), "a bigger blow knocks harder")
  local function shaken(dmg, lethal)
    local s = Mock()
    run(C.Attack(s, { attackerSide = "self", attackerIndex = 1, defenderSide = "foe", defenderIndex = 1,
      damage = dmg, lethal = lethal, defenderDied = lethal }), s)
    return s:Max("Screen:Shake"), s:Count("Kick"), s
  end
  local one, kicks1 = shaken(1)
  local eight, kicks8, s8 = shaken(8)
  H.eq(one, 0, "an attack for 1 leaves the table still"); H.eq(kicks1, 0, "and does not kick it")
  H.ok(eight >= C.FEEL.SHAKE_MAX - 1e-9, "an attack for 8 shakes it hard (" .. eight .. ")")
  H.eq(kicks8, 1, "and kicks it once")
  local kick = nil
  for _, c in ipairs(s8.calls) do if c.what == "Kick" then kick = c.args end end
  H.ok(kick and kick[2] > 0.99, "along the blow (up the table)")
  local kill = shaken(8, true)
  H.ok(kill > eight, "a killing blow shakes harder")
end)

H.suite("motion: the speed-up scales the hit-stop with everything else", function(ns, H)
  local function wall(speed)
    local s = Mock()
    local tl = ns.Choreography.Attack(s, { attackerSide = "self", attackerIndex = 1,
      defenderSide = "foe", defenderIndex = 1, damage = 6 })
    tl:Start()
    local clock, impactAt, recoilAt = 0, nil, nil
    local dt = 1 / 240
    while tl.running do
      clock = clock + dt
      tl:Tick(dt * speed)                         -- exactly as Main:RunTimeline drives it
      for _, l in ipairs(tl.fired) do
        if l == "impact" and not impactAt then impactAt = clock end
        if l == "recoil" and not recoilAt then recoilAt = clock end
      end
    end
    return recoilAt - impactAt
  end
  local one, fast = wall(1), wall(2.5)
  H.ok(math.abs(one / fast - 2.5) < 0.15, ("the hit-stop at 2.5x is 1/2.5 as long (%.3f vs %.3f)"):format(one, fast))
end)

H.suite("motion: deaths break -- flash, grey, sink, shrink, dust -- and never puff up", function(ns, H)
  local s = Mock()
  local tl = run(ns.Choreography.Attack(s, { attackerSide = "self", attackerIndex = 1,
    defenderSide = "foe", defenderIndex = 1, damage = 6, lethal = true, defenderDied = true,
    attackerDied = true }), s)
  for _, pair in ipairs({ { "death_burst", "death_flash" }, { "death_flash", "death_grey" },
                          { "death_grey", "death" }, { "death", "death_dust" },
                          { "death", "attacker_death" } }) do
    H.ok(tl:FiredBefore(pair[1], pair[2]), pair[1] .. " before " .. pair[2])
  end
  H.ok(tl:FiredBefore("hitstop", "death_burst"), "the death waits for the hit-stop")
  H.eq(s:Count("foe1:Desaturate"), 1, "it goes grey"); H.eq(s:Count("foe1:Puff"), 1, "in a puff of dust")
  local last = s.poses.foe1[#s.poses.foe1]
  H.ok(last.s < 0.9, "it shrinks away (" .. last.s .. ")")
  local B = ns.Choreography.AttackBeats({ damage = 6, lethal = true, defenderDied = true })
  local knocked = ns.Choreography.RecoilFor(6)
  H.ok(last.y < knocked, "and sinks from where the blow knocked it")
  for _, p in ipairs(s.poses.foe1) do
    if p.t > B.deathAt then H.ok(p.s <= 1 + 1e-9, "never swells as it dies"); break end
  end
  H.ok(tl.duration <= ns.Choreography.AttackBeats({ damage = 6, lethal = true, defenderDied = true,
    attackerDied = true }).done + 0.03, "the beats know how long it runs")
end)

H.suite("motion: a cancelled attack lifts, stands down and lowers -- no blow", function(ns, H)
  local s = Mock()
  local tl = run(ns.Choreography.Attack(s, { attackerSide = "self", attackerIndex = 1,
    defenderSide = "foe", defenderIndex = 1, cancelled = true, stopAt = 0.4 }), s)
  H.notOk(track(tl, "lunge"), "no lunge"); H.eq(s:Count("Impact"), 0, "no impact")
  H.eq(s:Count("self1:Raise"), 2, "raised and lowered")
  local last = s.poses.self1[#s.poses.self1]
  H.ok(math.abs(last.y) < 1e-6 and math.abs(last.s - 1) < 1e-6, "stands back down where it was")
end)

-- =========================================================== playing a minion

H.suite("motion: a minion is lifted, flown leaning, hung, slammed and squashed", function(ns, H)
  local s = Mock()
  local morph = {}
  s.MorphMinion = function(_, v, slot, mine, id, sx, sy) morph[#morph + 1] = { t = s.t, v = v, sx = sx, sy = sy } end
  s.PlayDestination = function() return { x = 300, y = 260 } end
  local tl = run(ns.Choreography.PlayMinion(s, { slot = 2, cost = 4 }), s)
  for _, pair in ipairs({ { "lift", "arc" }, { "arc", "board_shove" }, { "board_shove", "hang" },
                          { "hang", "land" }, { "land", "impact" }, { "impact", "squash" } }) do
    H.ok(tl:FiredBefore(pair[1], pair[2]), pair[1] .. " before " .. pair[2])
  end
  local B = ns.Choreography.PlayBeats()
  local shove = track(tl, "board_shove")
  H.ok(shove.at + shove.dur <= B.land + 1e-9, "the neighbours have parted BEFORE it lands")
  -- leans into its travel (to the right: clockwise, negative) mid-flight, upright on arrival
  local lean, upright = 0, nil
  for _, p in ipairs(s.poses.Card1) do
    lean = math.min(lean, p.r or 0)
    if p.t >= B.flyEnd then upright = p.r end
  end
  H.ok(lean < -0.05, "it leans into its direction of travel (" .. lean .. ")")
  H.ok(upright and math.abs(upright) < 1e-6, "and lands upright")
  -- large over the board, table-size on landing
  local big = 0
  for _, p in ipairs(s.poses.Card1) do if p.t < B.slam then big = math.max(big, p.s) end end
  H.ok(big >= ns.Choreography.FEEL.PLAY_HOVER_SCALE - 1e-6, "held large over the board before the slam")
  -- the squash flattens it, then it settles at exactly its true size
  local flat = 1
  for _, m in ipairs(morph) do if m.t > B.land and m.sy then flat = math.min(flat, m.sy) end end
  H.ok(flat < 0.97, "squashed on landing (" .. flat .. ")")
  local last = morph[#morph]
  H.ok(math.abs(last.sx - 1) < 1e-9 and math.abs(last.sy - 1) < 1e-9, "and settles at its true size")
end)

H.suite("motion: a 1-drop taps the table, an 8-drop thuds, a legendary thuds hardest", function(ns, H)
  local C = ns.Choreography
  local function thump(opts)
    local s = Mock()
    run(C.PlayMinion(s, opts), s)
    return s:Max("Screen:Shake")
  end
  local one, eight, legend = thump({ cost = 1 }), thump({ cost = 8 }), thump({ cost = 8, legendary = true })
  H.ok(one > 0 and one < 1, "a 1-drop is a tap (" .. one .. ")")
  H.ok(eight > 3 * one, "an 8-drop is a thud (" .. eight .. ")")
  H.ok(legend > eight, "a legendary lands harder still (" .. legend .. ")")
  local s = Mock()
  local cost, legendary
  s.LandingImpact = function(_, c, l) cost, legendary = c, l end
  run(C.PlayMinion(s, { cost = 8, legendary = true }), s)
  H.eq(cost, 8, "the landing's dust is told the cost"); H.eq(legendary, true, "and that it is legendary")
end)

-- ================================================================== spells

H.suite("motion: a spell rises, is shown, then dissolves TOWARD its target", function(ns, H)
  local s = Mock({ aim = { hx = -200, hy = 150, hs = 1.3, tx = 400, ty = 300 } })
  local fired
  s.SpellEffect = function() fired = s.t end
  local tl = run(ns.Choreography.PlaySpell(s, { targeted = true, mine = true }), s)
  local B = ns.Choreography.SpellBeats({})
  H.ok(tl:FiredBefore("rise", "burn"), "rises, then dissolves")
  local atCast
  for _, p in ipairs(s.poses.Card1) do if p.t <= B.flick + 1e-9 then atCast = p end end
  H.ok(math.abs(atCast.x - -200) < 1 and math.abs(atCast.y - 150) < 1, "rises to the casting point")
  local last = s.poses.Card1[#s.poses.Card1]
  H.ok(last.x > atCast.x and last.y > atCast.y, "and flicks toward its target as it goes")
  H.ok(last.s < atCast.s, "shrinking")
  H.ok(fired and fired > B.flick and fired < B.flick + ns.Choreography.FEEL.SPELL_FLICK_TIME,
    "the spell leaves while the card is still dissolving")
  H.ok(tl:FiredBefore("projectile", "damage"), "and its numbers land with the projectile")
end)

H.suite("motion: a spell that kills its target breaks it after the blow", function(ns, H)
  local s = Mock()
  local tl = run(ns.Choreography.PlaySpell(s, { targeted = true, targetSide = "foe", targetIndex = 2,
    targetDied = true }), s)
  H.ok(tl:FiredBefore("damage", "target_death_burst"), "struck first, then it breaks")
  H.eq(s:Count("foe2:Desaturate"), 1, "the minion that was hit is the one that breaks")
  local s2 = Mock()
  run(ns.Choreography.AbilityEffect(s2, { kind = "damage", side = "foe", index = 3, died = true, at = 0.5 }), s2)
  H.eq(s2:Count("foe3:Desaturate"), 1, "an area spell's victim breaks on its own beat")
end)

-- ============================================================== the budget

H.suite("motion: every sequence stays inside the pacing budget", function(ns, H)
  local C = ns.Choreography
  local COMFORT = 2.6   -- Main.FX_COMFORT: longer is sped up to fit
  local worst = {
    Attack = C.Attack(Mock(), { attackerSide = "self", attackerIndex = 1, defenderSide = "foe",
      defenderIndex = 1, damage = 12, lethal = true, defenderDied = true, attackerDied = true }),
    PlayMinion = C.PlayMinion(Mock(), { cost = 10, legendary = true, glow = { 1, 1, 1 }, battlecry = true }),
    PlaySpell = C.PlaySpell(Mock(), { targeted = true, targetDied = true, heavy = true }),
    HeroPower = C.HeroPower(Mock(), { targeted = true, targetDied = true }),
  }
  for name, tl in pairs(worst) do
    H.ok(tl.duration < 1.2, ("%s at its heaviest is %.2fs (under 1.2)"):format(name, tl.duration))
    H.ok(tl.duration < COMFORT, name .. " never needs the speed-up on its own")
  end
  -- the opponent's: their card is read first, and still nothing runs away
  local held = C.PlayMinion(Mock(), { hold = ns.Director.FOE_CARD_HOLD, cost = 8 })
  H.ok(held.duration < ns.Director.FOE_CARD_HOLD + 0.9, "their minion: the hold plus the play")
end)

-- ============================================================= the director

H.suite("motion: the director tells the choreography how hard each blow was", function(ns, H)
  local g = H.NewGame()
  H.SetActive(g, 1); H.Mana(g, 1, 10)
  local ogre = H.Put(g, 1, "CS2_200")
  local croc = H.Put(g, 2, "CS2_120")
  local action = { kind = "ATTACK", attackerId = ogre.instanceId, targetId = croc.instanceId }
  local before = ns.Director.Before(g, 1, action)
  H.ok(ns.Actions.Run(g, 1, action))
  local plan = ns.Director.New({ player = 1 }):Plan(g, 1, action, before)[1]
  H.eq(plan.opts.damage, 6, "the Ogre's blow was 6"); H.eq(plan.opts.counter, 2, "the Crocolisk's answer 2")

  local g2 = H.NewGame(); H.SetActive(g2, 1); H.Mana(g2, 1, 10)
  local hand = H.Hand(g2, 1, "EX1_298")
  local play = { kind = "PLAY_CARD", handIndex = hand, position = 1 }
  local b2 = ns.Director.Before(g2, 1, play)
  H.ok(ns.Actions.Run(g2, 1, play))
  local p2 = ns.Director.New({ player = 1 }):Plan(g2, 1, play, b2)[1]
  H.eq(p2.opts.cost, 8, "Ragnaros costs 8"); H.eq(p2.opts.legendary, true, "and lands as a legendary")

  local g3 = H.NewGame(); H.SetActive(g3, 1); H.Mana(g3, 1, 10)
  local yeti = H.Put(g3, 2, "CS2_182")
  local fb = { kind = "PLAY_CARD", handIndex = H.Hand(g3, 1, "CS2_029"), targetId = yeti.instanceId }
  local b3 = ns.Director.Before(g3, 1, fb)
  H.ok(ns.Actions.Run(g3, 1, fb))
  local p3 = ns.Director.New({ player = 1 }):Plan(g3, 1, fb, b3)[1]
  H.eq(p3.opts.damage, 6, "Fireball's blow"); H.eq(p3.opts.targetDied, true, "killed the Yeti")

  -- an area spell's victims break on their own beats
  local g4 = H.NewGame(); H.SetActive(g4, 1); H.Mana(g4, 1, 10)
  H.Put(g4, 2, "CS2_172"); H.Put(g4, 2, "CS2_200")
  local fs = { kind = "PLAY_CARD", handIndex = H.Hand(g4, 1, "CS2_032") }
  local b4 = ns.Director.Before(g4, 1, fs)
  H.ok(ns.Actions.Run(g4, 1, fs))
  local died, lived = 0, 0
  for _, p in ipairs(ns.Director.New({ player = 1 }):Plan(g4, 1, fs, b4)) do
    if p.sequence == "AbilityEffect" and p.opts.kind == "damage" then
      if p.opts.died then died = died + 1 else lived = lived + 1 end
    end
  end
  H.eq(died, 1, "the Raptor Flamestrike killed breaks"); H.eq(lived, 1, "the Ogre that lived does not")
end)

H.suite("motion: a deathrattle reads after the death, and a Secret's answer after the attack", function(ns, H)
  local g = H.NewGame(); H.SetActive(g, 1); H.Mana(g, 1, 10)
  local ogre = H.Put(g, 1, "CS2_200")
  local golem = H.Put(g, 2, "EX1_556")
  local action = { kind = "ATTACK", attackerId = ogre.instanceId, targetId = golem.instanceId }
  local before = ns.Director.Before(g, 1, action)
  H.ok(ns.Actions.Run(g, 1, action))
  local plans = ns.Director.New({ player = 1 }):Plan(g, 1, action, before)
  local B = ns.Choreography.AttackBeats(plans[1].opts)
  local rattle
  for _, p in ipairs(plans) do
    if p.sequence == "AbilityEffect" and p.opts.kind == "deathrattle" then rattle = p end
  end
  H.ok(rattle, "the Golem's deathrattle has a beat")
  H.ok(rattle and rattle.opts.at > B.broken, "after the Golem has visibly broken")
end)

-- ============================================================ the reel

H.suite("motion: every reel scene sets up and plays through the real engine", function(ns, H)
  local Reel = ns.FXReel
  H.ok(#Reel.SCENES >= 10, "the reel covers the vocabulary (" .. #Reel.SCENES .. " scenes)")
  local want = { attack = "Attack", kill = "Attack", trade = "Attack", face = "Attack", enemy = "Attack",
    play1 = "PlayMinion", play8 = "PlayMinion", foeplay = "PlayMinion", bolt = "PlaySpell",
    face_spell = "PlaySpell", aoe = "PlaySpell", heal = "HeroPower", draw = "PlaySpell",
    summon = "PlayMinion", buff = "PlaySpell", shield = "Attack", deathrattle = "Attack", secret = "Attack" }
  for _, scene in ipairs(Reel.SCENES) do
    local g, player, action = Reel.Build(scene)
    H.ok(g ~= nil, scene.name .. " builds")
    if g then
      local before = ns.Director.Before(g, player, action)
      local ok, why = ns.Actions.Run(g, player, action)
      H.ok(ok, scene.name .. " is a legal action (" .. tostring(why) .. ")")
      local plans = ns.Director.New({ player = 1 }):Plan(g, player, action, before)
      H.eq(plans[1] and plans[1].sequence, want[scene.name], scene.name .. " plays " .. tostring(want[scene.name]))
      H.noEngineErrors(g, scene.name)
      if scene.name == "secret" then
        local revealed = false
        for _, p in ipairs(plans) do if p.sequence == "SecretReveal" then revealed = true end end
        H.ok(revealed, "the Secret scene reveals its Secret")
      end
      if scene.name == "play8" then H.eq(plans[1].opts.legendary, true, "the 8-drop is a legendary") end
    end
  end
  H.ok(Reel.Find("KILL") ~= nil, "names are case-blind"); H.eq(Reel.Find("nope"), nil)
end)

-- ================================================ through the real board

local function withBoard(ns, fn)
  Stub.Install(_G)
  Stub.resting = true
  Stub.units = { player = { name = "Tester", class = "MAGE", isPlayer = true } }
  assert(loadfile("ForeverHearthstone/Client/UI/Widgets.lua"))("ForeverHearthstone", ns)
  assert(loadfile("ForeverHearthstone/Client/UI/Board.lua"))("ForeverHearthstone", ns)
  local resolver = ns.Resolver.New({ printed = ns.PrintedCards, palette = {} })
  local board = ns.Board.Create({ resolver = resolver, width = 1280, height = 720, onIntent = function() end })
  return fn(board)
end

local function snapshot(handIds, boardIds, foeIds, extra)
  local s = { hand = handIds or {}, board = boardIds or {}, foeBoard = foeIds or {},
              foeHandCount = 4, maxMana = 7 }
  for k, v in pairs(extra or {}) do s[k] = v end
  return s
end

-- Drive a timeline as Main does, and the board's own clock with it.
local function play(b, tl, extra)
  tl:Start()
  local t = 0
  while tl.running or t < tl.duration + (extra or 0) do
    tl:Tick(1 / 60); b:TickFX(1 / 60); t = t + 1 / 60
    if t > 10 then break end
  end
end

local function liveSprites(b)
  local n = 0
  for _, o in ipairs(b.sprites or {}) do if o.tex:IsShown() or o.age < 0 then n = n + 1 end end
  return n
end

H.suite("motion: every sequence lets go of the board and leaves nothing behind", function(ns, H)
  withBoard(ns, function(b)
    local C = ns.Choreography
    local base = snapshot({ "CS2_182", "CS2_029", "CS2_032" }, { "CS2_200", "CS2_172" }, { "CS2_120", "CS2_182", "CS2_231" },
      { eventSeq = 1, boardStats = { { instanceId = 1, atk = 6, health = 7 }, { instanceId = 2, atk = 3, health = 2 } },
        foeBoardStats = { { instanceId = 11, atk = 2, health = 3 }, { instanceId = 12, atk = 4, health = 5 },
                          { instanceId = 13, atk = 1, health = 1 } }, heroId = 90, foeHeroId = 91,
        hero = { health = 30 }, foeHero = { health = 30 } })
    local function round(name, build, flying)
      b:SetSnapshot(base)
      if flying then H.ok(b:BeginPlayAnimation(flying), name .. ": the card lifts") end
      b:BeginPresentation()
      local after = {}
      for k, v in pairs(base) do after[k] = v end
      after.eventSeq = 9
      after.presentationEvents = {
        { seq = 2, targetId = 11, amount = 6, healthAfter = -3 },
        { seq = 3, targetId = 12, amount = 4, healthAfter = 1 },
        { seq = 4, targetId = 1, amount = 2, healthAfter = 5 } }
      b:SetSnapshot(after)
      local tl = build(b:Stage())
      play(b, tl, 1.5)
      b:EndPresentation()
      for _ = 1, 120 do b:TickFX(1 / 60) end
      H.notOk(b.presentationLocked, name .. ": the board is unlocked")
      H.notOk(b.flying, name .. ": no card left in flight")
      H.notOk(b.flyingCard.frame:IsShown(), name .. ": the flying card is put away")
      H.eq(liveSprites(b), 0, name .. ": no sprite outlives it")
      for _, hit in ipairs(b.hitLabels) do H.notOk(hit.active, name .. ": every splat has gone") end
      for _, list in ipairs({ b.jolts or {}, b.pops or {}, b.punches or {} }) do
        for _, q in ipairs(list) do H.notOk(q.active, name .. ": nothing is still being knocked or popped") end
      end
      for _, row in ipairs({ b.myMinions, b.foeMinions }) do
        for _, w in ipairs(row) do
          H.eq(w.frame:GetScale() or 1, 1, name .. ": every minion at its true scale")
          H.notOk(w.desaturated, name .. ": none left grey")
          H.ok(w.frame:GetAlpha() > 0.5, name .. ": none left invisible")
          if w.baseLevel then H.eq(w.frame:GetFrameLevel(), w.baseLevel, name .. ": none left raised") end
          local r = w.rect
          local p = w.frame.points and w.frame.points[1]
          if p and r then H.ok(math.abs(p[5] - (r.y - (w.padY or 0))) < 1e-6, name .. ": every minion on its slot") end
        end
      end
    end
    round("attack (kill)", function(st) return C.Attack(st, { attackerSide = "self", attackerIndex = 1,
      defenderSide = "foe", defenderIndex = 1, damage = 6, lethal = true, defenderDied = true }) end)
    round("trade", function(st) return C.Attack(st, { attackerSide = "self", attackerIndex = 2,
      defenderSide = "foe", defenderIndex = 2, damage = 3, attackerDied = true }) end)
    round("hero swing", function(st) return C.Attack(st, { attackerSide = "self", attackerIsHero = true,
      defenderSide = "foe", defenderIsHero = true, damage = 3 }) end)
    round("play minion", function(st) return C.PlayMinion(st, { cardIndex = 1, slot = 2, mine = true,
      cost = 8, legendary = true }) end, 1)
    round("spell kill", function(st) return C.PlaySpell(st, { cardId = "CS2_029", targeted = true,
      targetSide = "foe", targetIndex = 1, targetDied = true, mine = true }) end, 2)
    round("area spell", function(st) return C.PlaySpell(st, { cardId = "CS2_032", mine = true }) end, 3)
    round("effect death", function(st) return C.AbilityEffect(st, { kind = "damage", side = "foe", index = 2,
      died = true, at = 0.3 }) end)
    round("secret reveal", function(st) return C.SecretReveal(st, { side = "foe", cardId = "EX1_610",
      duration = ns.Director.REVEAL_SECONDS }) end)
    H.notOk(b.revealCard and b.revealCard.frame:IsShown(), "the Secret's card is put away")
  end)
end)

H.suite("motion: a minion that dies mid-animation never leaves its pose on the next one", function(ns, H)
  withBoard(ns, function(b)
    local C = ns.Choreography
    b:SetSnapshot(snapshot({}, { "CS2_200" }, { "CS2_120", "CS2_182" }, { eventSeq = 1,
      foeBoardStats = { { instanceId = 11 }, { instanceId = 12 } } }))
    b:BeginPresentation()
    local tl = C.Attack(b:Stage(), { attackerSide = "self", attackerIndex = 1, defenderSide = "foe",
      defenderIndex = 1, damage = 6, lethal = true, defenderDied = true })
    tl:Start()
    local B = C.AttackBeats({ damage = 6, lethal = true, defenderDied = true })
    for _ = 1, math.floor((B.broken + 0.1) * 60) do tl:Tick(1 / 60); b:TickFX(1 / 60) end
    local dying = b.foeMinions[1]
    H.ok(dying.desaturated, "mid-death it is grey")
    -- the board redraws under it (the presentation is cut short)
    b:EndPresentation()
    b:SetSnapshot(snapshot({}, { "CS2_200" }, { "CS2_182" }, { eventSeq = 5, foeBoardStats = { { instanceId = 12 } } }))
    for _ = 1, 60 do tl:Tick(1 / 60); b:TickFX(1 / 60) end
    local reused = b.foeMinions[1]
    H.notOk(reused.desaturated, "the widget's next minion is not grey")
    H.ok(reused.frame:GetAlpha() > 0.5, "nor faded")
    H.eq(reused.frame:GetScale() or 1, 1, "nor shrunk")
    local slot = b.L.foeBoardSlots[1]
    H.ok(math.abs(reused.rect.x - slot.x) < 1e-6, "and it stands in its own slot")
  end)
end)

H.suite("motion: splats pop with an overshoot, grow with damage, never stack illegibly, and ripple", function(ns, H)
  withBoard(ns, function(b)
    b:SetSnapshot(snapshot({}, { "CS2_182", "CS2_182", "CS2_182" }, {}))
    local r = b.L.boardSlots[1]
    local small = b:ShowHit(r, 1)
    local big = b:ShowHit(r, 8)
    H.ok(big.size > small.size, "an 8 is a bigger splat than a 1")
    H.ok(math.abs(big.y - small.y) > small.size * 0.3, "two at once on one minion are pushed apart")
    -- the pop: small, then past full size, then full size
    local F = ns.Choreography.FEEL
    local scales = {}
    for _ = 1, math.floor((F.SPLAT_POP_TIME + 0.1) * 60) do b:TickFX(1 / 60); scales[#scales + 1] = small.frame:GetScale() end
    local peak = 0
    for _, s in ipairs(scales) do peak = math.max(peak, s) end
    H.ok(scales[1] < 0.9, "it starts small (" .. scales[1] .. ")")
    H.ok(peak > 1.02, "overshoots (" .. peak .. ")")
    H.ok(math.abs(scales[#scales] - 1) < 1e-6, "and holds at full size")
    for _ = 1, 120 do b:TickFX(1 / 60) end
    H.notOk(small.active, "then fades and is gone")
    -- an area's hits ripple left to right
    b:SetSnapshot(snapshot({}, { "CS2_182", "CS2_182", "CS2_182" }, {}, { eventSeq = 1,
      boardStats = { { instanceId = 1 }, { instanceId = 2 }, { instanceId = 3 } } }))
    b:BeginPresentation()
    b:SetSnapshot(snapshot({}, { "CS2_182", "CS2_182", "CS2_182" }, {}, { eventSeq = 4,
      boardStats = { { instanceId = 1 }, { instanceId = 2 }, { instanceId = 3 } },
      presentationEvents = { { seq = 2, targetId = 3, amount = 1, healthAfter = 4 },
        { seq = 3, targetId = 1, amount = 1, healthAfter = 4 }, { seq = 4, targetId = 2, amount = 1, healthAfter = 4 } } }))
    b:PresentImpact()
    local byX = {}
    for _, hit in ipairs(b.hitLabels) do if hit.active then byX[#byX + 1] = hit end end
    table.sort(byX, function(p, q) return p.x < q.x end)
    H.eq(#byX, 3, "three hits")
    H.ok(byX[1].age > byX[2].age and byX[2].age > byX[3].age, "the leftmost lands first, then the next")
    H.ok(math.abs((byX[1].age - byX[2].age) - F.AREA_STAGGER) < 1e-6, "a tight stagger apart")
    H.eq(b.myMinions[1].hp:GetText(), "4", "the leftmost number changes as its splat lands")
    H.ok(b.myMinions[3].hp:GetText() ~= "4", "the rightmost waits for its own")
    for _ = 1, 30 do b:TickFX(1 / 60) end
    H.eq(b.myMinions[3].hp:GetText(), "4", "and changes when it lands")
    b:EndPresentation()
  end)
end)

H.suite("motion: the board's own motion runs at the presentation's speed", function(ns, H)
  withBoard(ns, function(b)
    b:SetSnapshot(snapshot({}, { "CS2_182" }, {}))
    local r = b.L.boardSlots[1]
    b.fxSpeed = 2
    local hit = b:ShowHit(r, 3)
    b:TickFX(0.1)
    H.ok(math.abs(hit.age - 0.2) < 1e-6, "a splat ages twice as fast at 2x")
    local o = b:SpawnSprite({ school = "fire", x0 = 0, y0 = 0, x1 = 100, y1 = 0, dur = 0.4, s0 = 10, s1 = 10, ease = 2 })
    b:TickFX(0.1)
    H.ok(math.abs(o.age - 0.2) < 1e-6, "so does a projectile")
    -- eased: at half time it has covered a quarter of the way
    local p = o.tex.points and o.tex.points[1]
    H.ok(p and math.abs(p[4] - 25) < 1e-6, "and it accelerates: a quarter of the way at half its flight")
    b.fxSpeed = 1
    b:ClearSprites()
  end)
end)

H.suite("motion: a projectile's wake is short, pooled and capped", function(ns, H)
  withBoard(ns, function(b)
    b:SetSnapshot(snapshot({}, {}, {}))
    local F = ns.Choreography.FEEL
    b:SpawnSprite({ school = "fire", x0 = 0, y0 = 0, x1 = 600, y1 = 0, dur = 1, s0 = 40, s1 = 40, trail = true })
    local most = 0
    for _ = 1, 90 do
      b:TickFX(1 / 60)
      local ghosts = 0
      for _, o in ipairs(b.sprites) do if o.ghost then ghosts = ghosts + 1 end end
      most = math.max(most, ghosts)
    end
    H.ok(most > 0, "it leaves a wake"); H.ok(most <= F.TRAIL_MAX, "never more than TRAIL_MAX copies (" .. most .. ")")
    for _ = 1, 60 do b:TickFX(1 / 60) end
    H.eq(#b.sprites, 0, "and the wake fades with it")
    H.ok(#b.ghostPool > 0, "its copies go back to a pool")
    -- the cap: decoration is refused, a sprite that lands something never is
    for _ = 1, ns.Board.MAX_SPRITES do b:SpawnSprite({ school = "fire", x0 = 0, y0 = 0, x1 = 0, y1 = 0, dur = 1, s0 = 1, s1 = 1 }) end
    H.eq(b:SpawnSprite({ school = "fire", ghost = true, x0 = 0, y0 = 0, x1 = 0, y1 = 0, dur = 1, s0 = 1, s1 = 1 }), nil,
      "a wake copy over the cap is refused")
    H.ok(b:SpawnSprite({ school = "fire", x0 = 0, y0 = 0, x1 = 0, y1 = 0, dur = 1, s0 = 1, s1 = 1,
      onArrive = function() end }) ~= nil, "a sprite that lands something is not")
    b:ClearSprites()
  end)
end)

H.suite("motion: a token pops in, a changed number punches, a broken shield bursts", function(ns, H)
  withBoard(ns, function(b)
    b:SetSnapshot(snapshot({}, { "CS2_182" }, {}, { eventSeq = 1,
      boardStats = { { instanceId = 1, atk = 4, health = 5, divineShield = true } } }))
    b:SetSnapshot(snapshot({}, { "CS2_182", "EX1_506t" }, {}, { eventSeq = 3,
      boardStats = { { instanceId = 1, atk = 6, health = 3 }, { instanceId = 2, atk = 1, health = 1 } } }))
    local token = b.myMinions[2]
    local popping = false
    for _, p in ipairs(b.pops or {}) do if p.active and p.w == token then popping = true end end
    H.ok(popping, "the new token pops in")
    H.ok(token.frame:GetScale() < 1, "starting small")
    local punched = {}
    for _, p in ipairs(b.punches or {}) do if p.active then punched[p.n] = p.up end end
    H.eq(punched[b.myMinions[1].atk], true, "the attack that went up punches green")
    H.eq(punched[b.myMinions[1].hp], false, "the health that went down punches red")
    local rings = 0
    for _, o in ipairs(b.sprites or {}) do if o.shape == "ring" and o.school == "holy" then rings = rings + 1 end end
    H.ok(rings >= 1, "the Divine Shield bursts off it")
    for _ = 1, 60 do b:TickFX(1 / 60) end
    H.eq(token.frame:GetScale(), 1, "the token ends at its true size")
    for _, p in ipairs(b.punches) do H.notOk(p.active, "the punch settles") end
    local c = b.myMinions[1].atk.colour
    H.ok(c[1] < 0.5 and c[2] > 0.9, "the buffed attack keeps the green its stats give it")
    -- a resize animates nothing
    b.frame:SetSize(1300, 730); b:Relayout()
    for _, p in ipairs(b.pops) do H.notOk(p.active, "a resize pops nothing") end
  end)
end)

H.suite("motion: your turn sweeps in, and the mana refills crystal by crystal", function(ns, H)
  withBoard(ns, function(b)
    b:SetSnapshot(snapshot({}, {}, {}, { myTurn = false, maxMana = 5, mana = 0, eventSeq = 1 }))
    b:SetSnapshot(snapshot({}, {}, {}, { myTurn = true, maxMana = 5, mana = 5, eventSeq = 2 }))
    H.ok(b.banner:IsShown(), "YOUR TURN is up")
    local active, ages = 0, {}
    for _, p in ipairs(b.crystalPops or {}) do if p.active then active = active + 1; ages[#ages + 1] = p.age end end
    H.eq(active, 5, "the five full crystals refill")
    H.ok(ages[1] > ages[5], "one after another, left to right")
    Stub.Advance(0.05)
    local x0 = b.banner.points[1][4]
    H.ok(x0 < -1, "the banner sweeps in from the left (" .. x0 .. ")")
    Stub.Advance(0.6)
    H.ok(math.abs(b.banner.points[1][4]) < 2, "holds in the middle")
    for _, p in ipairs(b.crystalPops) do
      H.notOk(p.active, "every crystal has popped"); H.eq(p.f:GetScale(), 1, "at its true size")
    end
    Stub.Advance(0.85)
    H.ok(b.banner.points[1][4] > 1, "and sweeps out to the right")
  end)
end)

-- ============================================ /fh fx, through the real addon

local WOW_FILES = {
  "ForeverHearthstone/Client/Net/Transport.lua",
  "ForeverHearthstone/Client/Rewards.lua",
  "ForeverHearthstone/Client/UI/Widgets.lua",
  "ForeverHearthstone/Client/UI/Board.lua",
  "ForeverHearthstone/Client/Main.lua",
}

local function withAddon(ns, fn)
  _G.ForeverHearthstoneDB, _G.ForeverHearthstoneCharDB = {}, {}
  Stub.Install(_G)
  Stub.resting = true
  Stub.units = { player = { name = "Tester", class = "MAGE", isPlayer = true } }
  for _, path in ipairs(WOW_FILES) do assert(loadfile(path))("ForeverHearthstone", ns) end
  Stub.Fire("ADDON_LOADED", "ForeverHearthstone")
  Stub.Fire("PLAYER_LOGIN")
  ns.Main.session, ns.Main.mode = nil, nil
  return fn(ns.Main)
end

H.suite("motion: /fh fx plays every scene on a practice table and lets go of everything", function(ns, H)
  withAddon(ns, function(Main)
    local printed = {}
    local realPrint = Main.Print
    Main.Print = function(_, text) printed[#printed + 1] = tostring(text) end
    Main.guardErrorShown = nil
    SlashCmdList["FOREVERHEARTHSTONE"]("fx")
    local scenes = 0
    for _ = 1, 400 do
      Stub.Advance(0.25)
      if not Main.reelToken then break end
    end
    for _, line in ipairs(printed) do if line:match("^fx %d+/%d+") then scenes = scenes + 1 end end
    H.eq(scenes, #ns.FXReel.SCENES, "every scene was played")
    H.eq(Main.reelToken, nil, "and the reel ended")
    H.notOk(Main.guardErrorShown, "without an error being reported")
    local done = false
    for _, line in ipairs(printed) do if line:find("motion reel done", 1, true) then done = true end end
    H.ok(done, "it says so")
    Stub.Advance(2)
    H.notOk(Main.board.presentationLocked, "the board is unlocked")
    H.notOk(Main.board.flying, "no card is left in flight")
    H.eq(#(Main.board.sprites or {}), 0, "no sprite is left on the table")

    -- one scene by name, and a name that is not one
    printed = {}
    SlashCmdList["FOREVERHEARTHSTONE"]("fx kill")
    for _ = 1, 40 do Stub.Advance(0.25); if not Main.reelToken then break end end
    local one = 0
    for _, line in ipairs(printed) do if line:match("^fx 1/1") then one = one + 1 end end
    H.eq(one, 1, "/fh fx kill plays the one")
    printed = {}
    SlashCmdList["FOREVERHEARTHSTONE"]("fx nonsense")
    H.ok(printed[1] and printed[1]:find("no scene", 1, true), "an unknown name is refused")

    -- never over a match being played
    Main:StartPractice("MAGE", "WARRIOR")
    printed = {}
    SlashCmdList["FOREVERHEARTHSTONE"]("fx")
    H.ok(printed[1] and printed[1]:find("finish or concede", 1, true), "not during a practice match")
    H.eq(Main.mode, "practice", "the match is left alone")
    Main.Print = realPrint
  end)
end)
