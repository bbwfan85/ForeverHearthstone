--[[ tests/test_signature.lua -- the sprite-sheet wiring and the signature
  card effects (docs/55).

  What can be proved headless: the recipe table names only real cards, real
  blocks, real places and real sheets; every sheet ships or is pruned on
  purpose; every signature scene is a legal action through the real engine
  and Director, stays inside its time budget at both seats' speeds, draws
  through the real board (frame stub) and lets go of everything it took --
  every sheet, hold, loop, tether, darkened table and flash; the edge cases
  read what the engine did (countered, empty board, the face, the survivor
  the engine kept, a Secret's gap first); a chain never exceeds the flipbook
  cap; and with a sheet missing from the registry the flat sprite stands.
  Whether it LOOKS right is the reel's job (/fh fx sig) and the storyboards'
  (tools/fx_storyboard.lua).
]]
local H = require("tests.harness")
local Stub = require("tests.wowstub")

-- ============================================================ the table

H.suite("signature: every recipe names a real card, real blocks, places and sheets", function(ns, H)
  local Sig = ns.Signature
  H.ok(Sig, "Client/FX/Signature.lua is loaded")
  local problems = Sig.Validate(Sig.Blocks())
  for _, p in ipairs(problems) do H.ok(false, p) end
  H.eq(#problems, 0, "no problems in the table")
  local n, bespoke = 0, 0
  for id, r in pairs(Sig.CARDS) do
    n = n + 1
    if r.tier == "bespoke" then bespoke = bespoke + 1 end
    local printed = ns.PrintedCards[id]
    H.ok(printed and (printed.collectible or id == "GVG_110t" or printed.type == "HERO_POWER"),
      id .. " is collectible (or a hero power, or Dr. Boom's token)")
    H.eq(r.id, id, id .. " knows its own id")
  end
  H.ok(n >= 60, "at least 60 cards have a recipe (" .. n .. ")")
  H.ok(bespoke >= 25, "at least 25 are bespoke (" .. bespoke .. ")")
  -- the top of the brief, bespoke
  for _, id in ipairs({ "CS2_029", "EX1_279", "CS2_032", "CS2_024", "CS2_028", "EX1_277", "CS2_022", "CS2_062",
                        "EX1_312", "CS2_057", "EX1_323", "CS2_093", "CS1_112", "CS1_113", "CS2_012", "EX1_259",
                        "CS2_108", "EX1_400", "EX1_407", "EX1_298", "NEW1_030", "NEW1_021", "GVG_110", "EX1_016",
                        "NEW1_019" }) do
    H.eq(Sig.CARDS[id] and Sig.CARDS[id].tier, "bespoke", tostring(ns.PrintedCards[id].name) .. " is bespoke")
  end
end)

H.suite("signature: every block a recipe can name is implemented, once", function(ns, H)
  local Sig, Cho = ns.Signature, ns.Choreography
  for name in pairs(Sig.MOTION_BLOCKS) do
    H.eq(type(Cho.MOTION[name]), "function", "Choreography.MOTION." .. name)
    H.notOk(Sig.DRAW_BLOCKS[name], name .. " is not drawn as well as moved")
  end
  Stub.Install(_G)
  assert(loadfile("ForeverHearthstone/Client/UI/Widgets.lua"))("ForeverHearthstone", ns)
  assert(loadfile("ForeverHearthstone/Client/UI/Board.lua"))("ForeverHearthstone", ns)
  for name in pairs(Sig.DRAW_BLOCKS) do
    H.eq(type(ns.Board.FX_BLOCKS[name]), "function", "Board.FX_BLOCKS." .. name)
  end
end)

local function readPrune()
  local fh = io.open("tools/package_release.py", "r")
  if not fh then return nil end
  local text = fh:read("*a"); fh:close()
  local block = text:match("PRUNE = (%b{})") or ""
  local out = {}
  for name in block:gmatch('"fx%-sheet%-([%w_]+)%.tga"') do out[name] = true end
  return out, text
end

H.suite("signature: every sheet is drawn, or pruned from the release on purpose", function(ns, H)
  local Sig, FB = ns.Signature, ns.Flipbook
  local used = Sig.GenericSheets()
  for _, r in pairs(Sig.CARDS) do for name in pairs(Sig.SheetsOf(r)) do used[name] = true end end
  local prune, text = readPrune()
  H.ok(prune, "tools/package_release.py is readable")
  for _, name in ipairs(FB.Names()) do
    if Sig.UNUSED[name] then
      H.notOk(used[name], name .. " is marked unused and nothing draws it")
      H.ok(prune and prune[name], name .. " is pruned from the release (no dead weight)")
    else
      H.ok(used[name], name .. " is drawn by something")
      H.notOk(prune and prune[name], name .. " ships (the release does not prune a drawn sheet)")
    end
  end
  for name in pairs(prune or {}) do H.ok(Sig.UNUSED[name], "the release prunes only unused sheets: " .. name) end
  -- a pruned sheet's registry line is dropped from the staged Flipbook.lua too,
  -- so check() never finds the Lua naming a pruned file
  H.ok(text and text:find("Flipbook.lua", 1, true), "the packager drops pruned sheets from the staged registry")
  -- the board names each sheet by registry name only: no stray fx-sheet path in Lua
  for _, path in ipairs({ "ForeverHearthstone/Client/UI/Board.lua", "ForeverHearthstone/Client/FX/Signature.lua" }) do
    local fh = io.open(path, "r"); local src = fh:read("*a"); fh:close()
    H.notOk(src:find("fx%-sheet%-"), path .. " draws sheets through the registry, never by a written path")
  end
end)

H.suite("signature: the generic mapping covers every school and points at real sheets", function(ns, H)
  local Sig, FB = ns.Signature, ns.Flipbook
  for school in pairs(ns.SpellFX.COLOURS) do
    local imp = Sig.IMPACT[school]
    H.ok(imp and FB.SHEETS[imp.sheet], school .. " lands as a sheet")
    if imp and imp.heavy then H.ok(FB.SHEETS[imp.heavy], school .. "'s heavy sheet exists") end
    if imp and imp.under then H.notOk(FB.SHEETS[imp.under].additive, school .. "'s underlay is BLEND (reads on sand)") end
  end
  for key, v in pairs(Sig.SOUND) do
    H.ok(FB.SHEETS[key], "a sound is paired with a real sheet: " .. key)
    H.ok(ns.Sounds.KEYS[v], v .. " is a real sound key")
    H.ok(ns.Sounds.For(v) ~= nil, v .. " resolves to an existing file")
  end
end)

-- ==================================================== scenes, headless

local function sceneList(ns)
  local out = {}
  for _, s in ipairs(ns.FXReel.SIG_SCENES) do out[#out + 1] = s end
  for _, s in ipairs(ns.FXReel.SCHOOLS) do out[#out + 1] = s end
  return out
end

-- a stage that records everything and draws nothing (Choreography's own mock)
local function NullStage()
  local s = {}
  local h = setmetatable({}, { __index = function(t) return function() return t end end })
  for _, m in ipairs({ "Card", "Minion", "Hero", "Board", "Screen", "SecretCard" }) do s[m] = function() return h end end
  s.Block = function() end
  s.RowCount = function() return 3 end
  s.CentreDelta = function() return 10, 10 end
  s.GlideDelta = function() return 10, 100 end
  return s
end

local function plansFor(ns, scene, seat)
  local g, player, action = ns.FXReel.Build(scene)
  if not g then return nil end
  local before = ns.Director.Before(g, player, action)
  local ok, why = ns.Actions.Run(g, player, action)
  if not ok then return nil, why, g end
  local plans = ns.Director.New({ player = seat or 1 }):Plan(g, player, action, before)
  return plans, nil, g, player, action
end

H.suite("signature: every scene is a legal action through the real engine and Director", function(ns, H)
  local scenes = sceneList(ns)
  H.ok(#scenes >= 70, #scenes .. " scenes")
  local seen = {}
  for _, scene in ipairs(scenes) do
    local plans, why, g = plansFor(ns, scene, 1)
    H.ok(plans ~= nil, scene.name .. " builds and is legal (" .. tostring(why) .. ")")
    if g then H.noEngineErrors(g, scene.name) end
    if scene.card then seen[scene.card] = true end
  end
  for id in pairs(ns.Signature.CARDS) do
    if id ~= "GVG_090" or true then H.ok(seen[id], "a scene shows " .. ns.PrintedCards[id].name) end
  end
  -- names, ids and card names all find a scene
  local R = ns.FXReel
  H.ok(R.Find("CS2_029") and R.Find("cs2_029") and R.Find("fireball") and R.Find("Twisting Nether"), "/fh fx <card>")
  H.eq(R.Find("twisting nether").card, "EX1_312", "by a card's name")
  H.ok(R.Find("pyro") ~= nil, "or the start of it")
  H.ok(#R.List() >= 3, "/fh fx list groups them")
end)

--[[ THE BUDGET. Every scene's longest timeline at 1x, without the opponent's
     showcase hold: the biggest (Pyroblast, Deathwing, Twisting Nether) about
     2.0-2.6s, most under 1.4s; and nothing the opponent does runs past the
     pacing (FOE_FX_MAX_SPEED never needed beyond its cap). ]]
H.suite("signature: every scene stays inside its time budget, at both seats", function(ns, H)
  local Cho = ns.Choreography
  local under, total = 0, 0
  local worst, worstName = 0, ""
  for _, scene in ipairs(ns.FXReel.SIG_SCENES) do
    for seat = 1, 2 do
      local plans = plansFor(ns, scene, seat)
      if plans then
        local longest, revealing, lead = 0, false, 0
        for _, p in ipairs(plans) do
          if p.sequence == "SecretReveal" then revealing = true end
          if (p.opts.hold or 0) > lead then lead = p.opts.hold end
        end
        for _, p in ipairs(plans) do
          local tl = Cho[p.sequence] and Cho[p.sequence](NullStage(), p.opts)
          if tl then
            for _, gap in ipairs(p.gaps or {}) do tl:InsertGap(gap.at, gap.dur) end
            -- (the opponent's card held up to be read is the hold's, not the recipe's)
            local d = tl.duration - lead
            -- (a revealed Secret's 1.5s is the reveal's, not the recipe's)
            if revealing then d = d - ns.Director.REVEAL_SECONDS end
            if p.sequence ~= "SecretReveal" then longest = math.max(longest, d) end
          end
        end
        if seat == 1 then
          total = total + 1
          if longest <= 1.45 then under = under + 1 end
          if longest > worst then worst, worstName = longest, scene.name end
        end
        H.ok(longest <= 2.7, ("%s (seat %d) runs %.2fs at 1x (<= 2.7)"):format(scene.name, seat, longest))
      end
    end
  end
  H.ok(under / math.max(1, total) >= 0.6, ("most scenes run under 1.45s (%d of %d); the longest is %s at %.2fs")
    :format(under, total, worstName, worst))
end)

H.suite("signature: a recipe reads what happened -- the plan's shape for the edge cases", function(ns, H)
  local R = ns.FXReel
  local function plansOf(name, seat) return plansFor(ns, R.Find(name), seat or 1) end
  local function find(plans, seq, pred)
    local out = {}
    for _, p in ipairs(plans or {}) do if p.sequence == seq and (not pred or pred(p.opts)) then out[#out + 1] = p end end
    return out
  end
  -- countered: no recipe runs, the card fizzles
  local p = plansOf("edge_fireball_countered")
  local main = find(p, "PlaySpell")[1]
  H.ok(main and main.opts.countered, "the countered Fireball fizzles")
  H.eq(main and main.opts.sig, nil, "and its signature never runs")
  local reveal = find(p, "SecretReveal")[1]
  H.ok(reveal, "Counterspell is revealed first")
  -- Spellbender: the reveal's gap comes first, then the ball at the new target
  local pb = plansOf("edge_fireball_bent")
  local bent = find(pb, "PlaySpell")[1]
  local rb = find(pb, "SecretReveal")[1]
  H.ok(bent and rb and bent.gaps and bent.gaps[1], "the Spellbender reveal cuts into the cast")
  H.ok(bent and bent.opts.targeted and bent.opts.sig == "CS2_029", "and the Fireball still flies, at the bender")
  -- Flamestrike on an empty board: no beats, the wall still sweeps (no error)
  local pe = plansOf("edge_flamestrike_empty")
  H.eq(#find(pe, "AbilityEffect", function(o) return o.kind == "damage" end), 0, "an empty board has nobody to hit")
  H.eq(find(pe, "PlaySpell")[1].opts.sig, "CS2_032", "and the wall is still drawn")
  -- Flamestrike: the hits land left to right, on the wall's rhythm
  local pf = plansOf("CS2_032")
  local hits = find(pf, "AbilityEffect", function(o) return o.kind == "damage" end)
  table.sort(hits, function(a, b) return a.opts.at < b.opts.at end)
  H.ok(#hits == 4, "four victims")
  for i = 2, #hits do H.ok(hits[i].opts.index > hits[i - 1].opts.index, "left to right") end
  H.ok(find(pf, "PlaySpell")[1].opts.uptoSeq ~= nil, "the cast shows none of their numbers early")
  -- Twisting Nether: the vortex takes exactly the engine's victims; the
  -- Harvest Golem's token arrives after the vortex
  local pn = plansOf("EX1_312")
  local nether = find(pn, "PlaySpell")[1]
  local destroyed = find(pn, "AbilityEffect", function(o) return o.kind == "destroy" end)
  local rattled = find(pn, "AbilityEffect", function(o) return o.kind == "deathrattle" end)
  H.eq(#nether.opts.victims, #destroyed + #rattled,
    "the vortex pulls in exactly who the engine destroyed (the Golem, whose beat is its deathrattle, too)")
  for _, d in ipairs(destroyed) do H.ok(d.opts.absorbed, "their deaths are the vortex's") end
  local token = find(pn, "AbilityEffect", function(o) return o.kind == "summon" or o.kind == "deathrattle" end)
  H.ok(#token >= 1, "the Golem's deathrattle has its beats")
  for _, t in ipairs(token) do H.ok(t.opts.at >= ns.Choreography.SpellBeats(nether.opts).launch + 2.0,
    "and they wait for the vortex to finish (" .. t.opts.kind .. ")") end
  local pne = plansOf("edge_nether_empty")
  H.eq(#find(pne, "PlaySpell")[1].opts.victims, 0, "an empty table: nothing pulled in")
  -- Brawl: the survivor is the engine's
  for _, name in ipairs({ "EX1_407", "edge_brawl_two" }) do
    local plans, _, g = plansOf(name)
    local alive = #g.players[1].board + #g.players[2].board
    H.eq(alive, 1, name .. ": the engine kept one")
    local brawl = find(plans, "PlaySpell")[1]
    local survivors = 0
    for _, e in ipairs(g.players[1].board) do survivors = survivors + 1 end
    for _, e in ipairs(g.players[2].board) do survivors = survivors + 1 end
    H.eq(#brawl.opts.victims + survivors,
      #find(plans, "AbilityEffect", function(o) return o.kind == "destroy" end) + 1, name .. ": everyone else is a victim")
  end
  -- Deathwing with an empty hand on an empty table: no discards, no victims, no error
  local pd = plansOf("edge_deathwing_empty")
  H.eq(#find(pd, "AbilityEffect", function(o) return o.kind == "discard" end), 0, "no hand, nothing burns")
  -- ...and with a hand: the discards wait for the shockwave
  local pw = plansOf("NEW1_030")
  local discards = find(pw, "AbilityEffect", function(o) return o.kind == "discard" end)
  local wiped = find(pw, "AbilityEffect", function(o) return o.kind == "destroy" end)
  H.ok(#discards >= 1 and #wiped >= 1, "Deathwing wipes and discards")
  local lastWipe = 0
  for _, w in ipairs(wiped) do lastWipe = math.max(lastWipe, w.opts.at) end
  for _, d in ipairs(discards) do H.ok(d.opts.at > lastWipe, "the hand burns after the shockwave") end
  -- Ragnaros with nothing but the face: his fireball goes to the hero
  local pr = plansOf("edge_ragnaros_face")
  local shot = find(pr, "AbilityEffect", function(o) return o.kind == "damage" and o.source == "EX1_298" end)[1]
  H.ok(shot and shot.opts.isHero, "Ragnaros hits the face")
  H.ok(shot and shot.opts.from and shot.opts.from.index, "from where he stands")
  -- Lightning Storm's order is shuffled, but fixed: the same every time
  local a1 = plansOf("EX1_259")
  local a2 = plansOf("EX1_259")
  local function order(plans)
    local list = find(plans, "AbilityEffect", function(o) return o.kind == "damage" end)
    table.sort(list, function(x, y) return x.opts.at < y.opts.at end)
    local s = {}
    for _, x in ipairs(list) do s[#s + 1] = x.opts.index end
    return table.concat(s, ",")
  end
  H.eq(order(a1), order(a2), "Lightning Storm strikes in the same order every time")
  for _, x in ipairs(find(a1, "AbilityEffect", function(o) return o.kind == "damage" end)) do
    H.ok(x.opts.onlySeq == x.opts.seq, "each strike shows only its own number")
  end
  -- the Doomsayer that destroyed itself still has its beat, from where it stood
  local pdoom = plansOf("NEW1_021")
  local omen = find(pdoom, "MinionTrigger", function(o) return o.cardId == "NEW1_021" end)[1]
  H.ok(omen and omen.opts.gone, "the Doomsayer's omen plays although it died of it")
  -- Knife Juggler: each knife from the Juggler that threw it
  local pj = plansOf("NEW1_019")
  local knives = find(pj, "AbilityEffect", function(o) return o.kind == "damage" and o.source == "NEW1_019" end)
  H.ok(#knives >= 1, "the knives are beats of their own")
  for _, k in ipairs(knives) do H.ok(k.opts.from and k.opts.from.side == "self", "thrown from our Juggler") end
end)

-- ======================================== through the real board (stub)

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

local function liveSprites(b)
  local n = 0
  for _, o in ipairs(b.sprites or {}) do if o.tex:IsShown() or o.age < 0 then n = n + 1 end end
  return n
end

--[[ Play one scene as Main:Animated does -- lift the card, lock the board,
     apply, plan, run every timeline at the presentation's speed on the
     board's own clock -- from `seat`'s side of the table. Returns what it saw. ]]
local function present(ns, b, scene, seat, hook)
  local g, player, action = ns.FXReel.Build(scene)
  if not g then return nil end
  b:ResetMatch()
  local ctrl = ns.Controller.New({ game = g, player = seat, submit = function() return false end,
    onChange = function(snap) b:SetSnapshot(snap) end })
  ctrl:Changed()
  local before = ns.Director.Before(g, player, action)
  local flying = false
  if action.kind == "PLAY_CARD" then
    flying = b:BeginPlayAnimation(action.handIndex, player ~= seat and before.playedCardId or nil)
  end
  local k = action.kind
  local presenting = k == "ATTACK" or k == "PLAY_CARD" or k == "HERO_POWER"
    or (k == "END_TURN" and ns.Signature.HoldsTurn(g))
  if presenting then b:BeginPresentation() end
  local ok = ns.Actions.Run(g, player, action)
  ctrl:Changed()
  if not ok then return nil end
  local plans = ns.Director.New({ player = seat }):Plan(g, player, action, before)
  local stage = b:Stage()
  local tls, longest, revealing = {}, 0, false
  for _, p in ipairs(plans) do if p.sequence == "SecretReveal" then revealing = true end end
  ns.Director.Run(plans, stage, function(tl) tls[#tls + 1] = tl; longest = math.max(longest, tl.duration) end)
  local foe = player ~= seat
  local speed = math.min(foe and 1.4 or 2.5, math.max(1, longest / 2.6))
  if revealing then speed = math.min(1, speed) end
  b.fxSpeed = speed
  for _, tl in ipairs(tls) do tl.speed = speed; tl:Start() end
  local seen = { maxFlips = 0, flipsSpawned = 0, tethers = 0, dark = 0, flash = 0 }
  local t, dt = 0, 1 / 60
  local spawn = b.SpawnFlip
  b.SpawnFlip = function(self, o) local f = spawn(self, o); if f then seen.flipsSpawned = seen.flipsSpawned + 1 end; return f end
  while t < longest / speed + 0.1 do
    for _, tl in ipairs(tls) do if tl.running then tl:Tick(dt * speed) end end
    b:TickFX(dt)
    seen.maxFlips = math.max(seen.maxFlips, b:LiveFlips())
    seen.tethers = math.max(seen.tethers, #(b.tethers or {}))
    for kind, o in pairs(b.overlays or {}) do if o:IsShown() then seen[kind] = math.max(seen[kind], o:GetAlpha()) end end
    if hook then hook(t, b) end
    t = t + dt
  end
  b.SpawnFlip = nil
  b:EndPresentation()
  if flying and not presenting then b:EndPlayAnimation() end
  for _ = 1, 150 do b:TickFX(dt) end
  seen.plans, seen.longest, seen.speed = plans, longest, speed
  return seen
end

local function clean(H, b, name)
  H.notOk(b.presentationLocked, name .. ": the board is unlocked")
  H.notOk(b.flying, name .. ": no card in flight")
  H.eq(liveSprites(b), 0, name .. ": no sprite outlives it")
  H.eq(b:LiveFlips(), 0, name .. ": no sheet outlives it")
  for _, t in ipairs(b.flipPool or {}) do H.notOk(t:IsShown(), name .. ": every pooled sheet is hidden") end
  H.eq(#(b.tethers or {}), 0, name .. ": no tether outlives it")
  for kind, o in pairs(b.overlays or {}) do H.notOk(o:IsShown(), name .. ": the " .. kind .. " overlay is gone") end
  for _, row in ipairs({ b.myMinions or {}, b.foeMinions or {} }) do
    for _, w in ipairs(row) do
      H.eq(w.frame:GetScale() or 1, 1, name .. ": every minion at its true scale")
      H.notOk(w.desaturated, name .. ": none left grey")
      H.ok(w.frame:GetAlpha() > 0.5, name .. ": none left invisible")
      local r = w.rect
      local p = w.frame.points and w.frame.points[1]
      if p and r then H.ok(math.abs(p[5] - (r.y - (w.padY or 0))) < 1e-6, name .. ": every minion on its slot") end
    end
  end
end

H.suite("signature: every scene draws through the real board and lets go of everything, at both seats", function(ns, H)
  withBoard(ns, function(b)
    local drew = 0
    for _, scene in ipairs(sceneList(ns)) do
      for seat = 1, 2 do
        local seen = present(ns, b, scene, seat)
        H.ok(seen ~= nil, scene.name .. " (seat " .. seat .. ") presents")
        if seen then
          if seen.flipsSpawned > 0 then drew = drew + 1 end
          H.ok(seen.maxFlips <= ns.Board.MAX_FLIPS, scene.name .. ": never more than MAX_FLIPS sheets at once")
          clean(H, b, scene.name .. " (seat " .. seat .. ")")
        end
      end
    end
    H.ok(drew >= #sceneList(ns), "every scene drew sheets (" .. drew .. ")")
  end)
end)

H.suite("signature: the bespoke moments happen -- a darkened table, a vortex, a tether, a flash", function(ns, H)
  withBoard(ns, function(b)
    local R = ns.FXReel
    local nether = present(ns, b, R.Find("EX1_312"), 1)
    H.ok(nether.dark > 0.3, "Twisting Nether darkens the table (" .. nether.dark .. ")")
    H.ok(nether.flash > 0.2, "and flashes as the vortex closes")
    local pyro = present(ns, b, R.Find("EX1_279"), 1)
    H.ok(pyro.dark > 0.2 and pyro.flash > 0.5, "Pyroblast darkens, then flashes")
    local mc = present(ns, b, R.Find("CS1_113"), 1)
    H.ok(mc.tethers >= 1, "Mind Control's minion crosses on a tether")
    -- the vortex: the victims shrink toward the middle, and are gone
    local smallest = 1
    present(ns, b, R.Find("EX1_312"), 1, function(t, board)
      for _, row in ipairs({ board.myMinions or {}, board.foeMinions or {} }) do
        local slotW = board.L.boardSlots[1] and board.L.boardSlots[1].w or board.L.foeBoardSlots[1].w
        for _, w in ipairs(row) do
          -- (a pose writes the widget's rect: the card layout keeps what it drew)
          if w.rect then smallest = math.min(smallest, w.rect.w / slotW) end
        end
      end
    end)
    H.ok(smallest < 0.5, "the vortex pulls its victims in, shrinking them (to " .. smallest .. ")")
    -- Brawl's survivor glows
    local glowed = false
    present(ns, b, R.Find("EX1_407"), 1, function(t, board)
      for _, row in ipairs({ board.myMinions or {}, board.foeMinions or {} }) do
        for _, w in ipairs(row) do
          local c = w.glow and w.glow.colour
          if w.glow:IsShown() and c and c[1] == 1 and math.abs(c[2] - 0.85) < 1e-6 then glowed = true end
        end
      end
    end)
    H.ok(glowed, "Brawl's survivor stands, glowing gold")
    -- the long hit-stop: Fireball holds what it hits longer than a bolt does
    local held = 0
    present(ns, b, R.Find("edge_fireball_face"), 1, function(t, board)
      held = math.max(held, board.nextJoltHold or 0)
      for _, j in ipairs(board.jolts or {}) do if j.active and j.hold then held = math.max(held, j.hold) end end
    end)
    H.ok(held > ns.Choreography.FEEL.JOLT_HOLD, "Fireball's hit-stop is long (" .. tostring(held) .. ")")
  end)
end)

H.suite("signature: a worst-case chain never exceeds the flipbook cap, dropping decoration first", function(ns, H)
  withBoard(ns, function(b)
    local seen = present(ns, b, ns.FXReel.Find("edge_juggler_storm"), 1)
    H.ok(seen.flipsSpawned > 10, "the chain draws (" .. seen.flipsSpawned .. " sheets)")
    H.ok(seen.maxFlips <= ns.Board.MAX_FLIPS, "never more than the cap at once (" .. seen.maxFlips .. ")")
    clean(H, b, "the chain")
    -- the cap itself: secondary refused, a primary displaces a secondary
    b:ResetMatch()
    b:SetSnapshot({ hand = {}, board = {}, foeBoard = {}, foeHandCount = 0, maxMana = 1 })
    for i = 1, ns.Board.MAX_FLIPS do
      b:Sheet("smoke_puff", 100, 100, { secondary = i % 2 == 0 })
    end
    H.eq(b:LiveFlips(), ns.Board.MAX_FLIPS, "full")
    H.eq(b:Sheet("smoke_puff", 1, 1, { secondary = true }), nil, "decoration over the cap is refused")
    H.ok(b:Sheet("explosion", 1, 1, {}) ~= nil, "an impact over the cap takes a decoration's place")
    H.eq(b:LiveFlips(), ns.Board.MAX_FLIPS, "still at the cap")
    for i = 1, ns.Board.MAX_FLIPS do if b.flips[i] then b.flips[i].secondary = nil end end
    H.eq(b:Sheet("explosion", 1, 1, {}), nil, "with no decoration left to drop, it is refused, not forced")
    b:ResetMatch()
    H.eq(b:LiveFlips(), 0, "and a reset clears them all")
  end)
end)

H.suite("signature: with a sheet missing from the build, the flat sprite stands", function(ns, H)
  withBoard(ns, function(b)
    local FB = ns.Flipbook
    local saved = {}
    for _, name in ipairs({ "explosion", "impact_heavy", "fire_loop", "ember_rise", "impact_fire" }) do
      saved[name] = FB.SHEETS[name]; FB.SHEETS[name] = nil
    end
    local sprites = 0
    local seen = present(ns, b, ns.FXReel.Find("CS2_029"), 1, function()
      sprites = math.max(sprites, liveSprites(b))
    end)
    for name, s in pairs(saved) do FB.SHEETS[name] = s end
    H.ok(seen ~= nil, "Fireball still plays")
    H.ok(sprites > 0, "the flat fireball and its flash are drawn")
    clean(H, b, "without the sheets")
    -- and the generic path the same way
    saved = FB.SHEETS.shadow_burst; FB.SHEETS.shadow_burst = nil
    local s2 = present(ns, b, ns.FXReel.Find("school_shadow"), 1)
    FB.SHEETS.shadow_burst = saved
    H.ok(s2 ~= nil, "a generic shadow bolt plays without its sheet")
  end)
end)

H.suite("signature: a mid-effect redraw or a reset leaves no hold, tether, vortex or darkness behind", function(ns, H)
  withBoard(ns, function(b)
    local R = ns.FXReel
    for _, name in ipairs({ "EX1_312", "CS1_113", "EX1_279", "NEW1_030", "CS2_026", "EX1_407" }) do
      local scene = R.Find(name)
      local cut = false
      present(ns, b, scene, 1, function(t, board)
        if not cut and t > 0.6 then
          cut = true
          board:EndPresentation()     -- the board redraws under the effect
        end
      end)
      clean(H, b, name .. " cut short")
      -- and a reset in the middle
      local reset = false
      present(ns, b, scene, 1, function(t, board)
        if not reset and t > 0.5 then reset = true; board:ResetMatch() end
      end)
      H.eq(b:LiveFlips(), 0, name .. ": a reset mid-effect clears every sheet")
      for kind, o in pairs(b.overlays or {}) do H.notOk(o:IsShown(), name .. ": the " .. kind .. " is gone after a reset") end
    end
  end)
end)

H.suite("signature: a sheet bound to a minion dies with its widget", function(ns, H)
  withBoard(ns, function(b)
    b:SetSnapshot({ hand = {}, board = { "CS2_182" }, foeBoard = {}, foeHandCount = 0, maxMana = 1, eventSeq = 1,
      boardStats = { { instanceId = 1, atk = 4, health = 5 } } })
    local w = b.myMinions[1]
    local r = w.rect
    local f = b:Sheet("freeze_form", r.x, r.y, { owner = w, life = 5 })
    H.ok(f ~= nil, "a hold on a minion")
    b:TickFX(1 / 60)
    H.eq(b:LiveFlips(), 1, "alive while the minion is")
    b:SetSnapshot({ hand = {}, board = { "CS2_182" }, foeBoard = {}, foeHandCount = 0, maxMana = 1, eventSeq = 2,
      boardStats = { { instanceId = 1, atk = 4, health = 5 } } })
    b:TickFX(1 / 60)
    H.eq(b:LiveFlips(), 0, "gone the moment a layout reissues the widget")
    -- a loop with no owner still ends by its own life
    b:Sheet("fire_loop", 10, 10, { life = 0.2, fadeOut = 0.1 })
    for _ = 1, 30 do b:TickFX(1 / 60) end
    H.eq(b:LiveFlips(), 0, "a loop ends by its own life")
  end)
end)

H.suite("signature: drawing never consumes the engine's random numbers", function(ns, H)
  withBoard(ns, function(b)
    local real = math.random
    local calls = 0
    math.random = function(...) calls = calls + 1; return real(...) end
    for _, name in ipairs({ "EX1_259", "CS2_028", "EX1_407", "EX1_312", "CS2_032" }) do
      local g, player, action = ns.FXReel.Build(ns.FXReel.Find(name))
      -- (building and applying the action may roll the ENGINE's dice; the drawing must not)
      b:ResetMatch()
      local before = calls
      local stage = b:Stage()
      b:SetSnapshot({ hand = {}, board = { "CS2_182" }, foeBoard = { "CS2_182", "CS2_200" }, foeHandCount = 0, maxMana = 1 })
      local sig = ns.Signature.CARDS[ns.FXReel.Find(name).card]
      for _, on in ipairs({ "spell", "play", "trigger" }) do
        for _, step in ipairs(sig[on] or {}) do
          if ns.Signature.DRAW_BLOCKS[step.b] then b:FXBlock(step.b, step, { mine = true }, {}) end
        end
      end
      for _ = 1, 60 do b:TickFX(1 / 60) end
      H.eq(calls - before, 0, name .. ": its drawing calls math.random zero times")
    end
    math.random = real
  end)
end)

-- ============================================ the owner's first notes (docs/55)

H.suite("signature: a Secret's gap holds a moving track -- the attacker frozen mid-lunge", function(ns, H)
  local T = ns.Timeline
  local tl = T.New("t")
  local seen = {}
  tl:Over(0, 1, "linear", "move", function(v) seen[#seen + 1] = v end)
  tl:At(0.8, "late", function() end)
  tl:InsertGap(0.5, 1)
  H.ok(math.abs(tl.duration - 2) < 1e-9, "the track ends a gap later")
  tl:Start()
  local at = {}
  for i = 1, 200 do tl:Tick(0.01); at[i] = seen[#seen] end
  H.ok(math.abs(at[60] - 0.5) < 0.02 and math.abs(at[140] - 0.5) < 0.02, "held at the gap's start, through the gap")
  H.ok(at[170] > 0.65, "and finishes after it")
  -- the real attack: committed, then held for the reveal, then the blow
  local poses = {}
  local stage = { Minion = function(_, side, i)
    local h = {}
    function h.Pose(_, x, y) if side == "self" then poses[#poses + 1] = { x = x, y = y } end; return h end
    return h end, Delta = function() return 0, 300 end }
  local C = ns.Choreography
  local B = C.AttackBeats({ damage = 3 })
  local atk = C.Attack(stage, { attackerSide = "self", attackerIndex = 1, defenderSide = "foe", defenderIndex = 1, damage = 3 })
  atk:InsertGap(B.commit, 1.5)
  atk:Start()
  local trace = {}
  for i = 1, math.floor((B.commit + 1.7) * 120) do atk:Tick(1 / 120); trace[i] = poses[#poses] and poses[#poses].y end
  local a, b = trace[math.floor((B.commit + 0.2) * 120)], trace[math.floor((B.commit + 1.3) * 120)]
  H.ok(a and b and math.abs(a - b) < 1e-6, "the attacker holds still while the Secret is shown")
  H.ok(a and a > 0, "having already started toward its target (" .. tostring(a) .. ")")
end)

H.suite("signature: no card widget shows a hero, and none is left standing", function(ns, H)
  local Cho = ns.Choreography
  local R = ns.FXReel
  local all = {}
  for _, group in ipairs({ R.SCENES, R.SCHOOLS, R.SIG_SCENES }) do for _, s in ipairs(group) do all[#all + 1] = s end end
  -- every beat that can put a card up carries a real card
  for _, scene in ipairs(all) do
    for seat = 1, 2 do
      local plans = plansFor(ns, scene, seat)
      for _, p in ipairs(plans or {}) do
        local o = p.opts
        if p.sequence == "AbilityEffect" and o.kind == "discard" then
          H.ok(Cho.IsCardId(o.cardId), scene.name .. ": a discard shows the card discarded (" .. tostring(o.cardId) .. ")")
        elseif p.sequence == "AbilityEffect" and o.kind == "card" then
          H.ok(o.cardId == false or Cho.IsCardId(o.cardId), scene.name .. ": a conjured card's beat carries " .. tostring(o.cardId))
        elseif p.sequence == "SecretReveal" then
          H.ok(Cho.IsCardId(o.cardId), scene.name .. ": a revealed Secret is a card")
        end
      end
    end
  end
  -- through the real board: every transient card widget is put away
  withBoard(ns, function(b)
    local function cardsUp(where)
      local up = {}
      local function check(w, what)
        if w and w.frame and w.frame:IsShown() and (w.frame:GetAlpha() or 1) > 0.02 then
          local d = w.descriptor
          up[#up + 1] = what .. ":" .. tostring(d and d.name) .. ":" .. tostring(d and d.type)
        end
      end
      for _, w in ipairs(b.burnPool or {}) do check(w, "burn") end
      for _, w in ipairs(b.previewPool or {}) do check(w, "preview") end
      check(b.revealCard, "secret card"); check(b.flyingCard, "flying card"); check(b.summonPortrait, "landing")
      return up
    end
    local heroes = 0
    for _, scene in ipairs(all) do
      for seat = 1, 2 do
        local endOfPlan
        present(ns, b, scene, seat, function(t, board)
          for _, w in ipairs(board.burnPool or {}) do
            local d = w.descriptor
            if w.frame:IsShown() and d and (d.type == "HERO" or d.type == "HERO_POWER") then heroes = heroes + 1 end
          end
        end)
        local left = cardsUp()
        H.eq(#left, 0, scene.name .. " (seat " .. seat .. "): no card left up: " .. table.concat(left, ", "))
      end
    end
    H.eq(heroes, 0, "no hero was ever drawn as a card")
    -- a discard's card is gone when its beat ends (no lingering past the plan)
    local seen = present(ns, b, R.Find("NEW1_030"), 1, function(t, board)
      board.maxDiscards = math.max(board.maxDiscards or 0, #(board.burns or {}))
    end)
    H.ok((b.maxDiscards or 0) >= 1, "Deathwing's discards are shown")
    local burning = 0
    for _, bn in ipairs(b.burns or {}) do if bn.w.burning then burning = burning + 1 end end
    H.eq(burning, 0, "and every one has burned away by the plan's end")
  end)
end)

--[[ ONE PUFF, ONE MINION, ITS SEAT (docs/55: "the green cloud on summons
     doesn't match the amount that spawns"). For every scene that summons:
     the minions shown appearing are exactly the minions the engine
     summoned, each at its final seat; none when the board was full. ]]
local function summonScene(ns, own, foes, class, card, extra)
  return { name = "summon_" .. card .. "_" .. #own .. "v" .. #foes, card = card,
    build = function()
      local g = ns.Game.New({ seed = 4242, firstPlayer = 1, players = {
        { class = class, deck = (function() local d = {} for i = 1, 30 do d[i] = "CS2_231" end return d end)() },
        { class = "WARRIOR", deck = (function() local d = {} for i = 1, 30 do d[i] = "CS2_231" end return d end)() } } })
      g:StartGame(); g.bus:Drain()
      local function put(player, id)
        local e = ns.Entity.New(g:Printed(id), player, g.ids)
        e.zone = ns.ZONE.PLAY; e.summonedTurn = -1
        g:AttachScript(e); g.bus:StampPlayOrder(e)
        g.players[player].board[#g.players[player].board + 1] = e
        g:Reindex(player); g:RecalcAuras()
      end
      for _, id in ipairs(own) do put(1, id) end
      for _, id in ipairs(foes) do put(2, id) end
      g.activePlayer = 1
      local p = g.players[1]; p.maxMana, p.mana = 10, 10
      local e = g:AddToHand(1, card)
      local hi
      for i, c in ipairs(p.hand) do if c == e then hi = i end end
      return g, 1, { kind = "PLAY_CARD", handIndex = hi, position = #own + 1 }
    end }
end

H.suite("signature: every summon is one puff and one minion, at its final seat", function(ns, H)
  local R = ns.FXReel
  local Y = "CS2_182"
  local scenes = {
    summonScene(ns, {}, { Y }, "HUNTER", "EX1_538"),
    summonScene(ns, {}, { Y, Y, Y }, "HUNTER", "EX1_538"),
    summonScene(ns, {}, { Y, Y, Y, Y, Y, Y, Y }, "HUNTER", "EX1_538"),
    summonScene(ns, { Y, Y, Y, Y, Y }, { Y, Y, Y, Y, Y, Y, Y }, "HUNTER", "EX1_538"),     -- room for 2
    summonScene(ns, { Y, Y, Y, Y, Y, Y, Y }, { Y, Y, Y }, "HUNTER", "EX1_538"),           -- full: none
    summonScene(ns, { Y, Y, Y, Y, Y }, {}, "MAGE", "EX1_562"),                             -- Onyxia: 1 whelp
  }
  for _, s in ipairs(R.SIG_SCENES) do scenes[#scenes + 1] = s end
  for _, s in ipairs(R.SCENES) do scenes[#scenes + 1] = s end
  withBoard(ns, function(b)
    for _, scene in ipairs(scenes) do
      for seat = 1, 2 do
        local g, player, action = scene.build()
        if g then
          local before = ns.Director.Before(g, player, action)
          local trial = ns.Game and g
          -- what the engine summoned, read once the action has run (a throwaway copy)
          local shown, seats = {}, {}
          local realPreview = b.PreviewToken
          b.PreviewToken = function(self, cardId, stats, r, id)
            local out = realPreview(self, cardId, stats, r, id)
            -- counted only when a minion really is up, drawn as that card
            for _, w in ipairs(self.previewPool or {}) do
              if w.previewing and w.frame:IsShown() and w.rect and w.rect.x == r.x and w.rect.y == r.y
                 and w.descriptor and w.descriptor.cardId == cardId then
                shown[#shown + 1] = id; seats[id] = w.rect; break
              end
            end
            return out
          end
          local seen = present(ns, b, { name = scene.name, build = function() return g, player, action end }, seat)
          b.PreviewToken = realPreview
          if seen then
            -- the minions that arrived and are still standing
            local arrived = {}
            for _, ev in ipairs(g.bus.log) do
              if ev.seq > before.eventSeq and ev.event == ns.EVENT.MINION_SUMMONED and ev.entityId
                 and ev.entityId ~= before.playedInstanceId then
                for side = 1, 2 do
                  for i, e in ipairs(g.players[side].board) do if e.instanceId == ev.entityId then arrived[#arrived + 1] = { id = e.instanceId, side = side, index = i } end end
                end
              end
            end
            local who = scene.name .. " (seat " .. seat .. ")"
            H.eq(#shown, #arrived, who .. ": one minion shown per minion summoned (" .. #arrived .. ")")
            -- in summon order, each at the seat it ends up in
            for k, a in ipairs(arrived) do
              H.eq(shown[k], a.id, who .. ": shown in the order summoned (" .. k .. ")")
              -- where the real minion stands once the board is redrawn
              local want
              for _, row in ipairs({ b.myMinions or {}, b.foeMinions or {} }) do
                for _, w in ipairs(row) do if w.boardIdentity == a.id then want = w.rect end end
              end
              local r = seats[a.id]
              H.ok(r and want and math.abs(r.x - want.x) < 1e-6 and math.abs(r.y - want.y) < 1e-6,
                who .. ": at its final seat")
            end
          end
        end
      end
    end
  end)
end)

H.suite("signature: Lord Jaraxxus lands, rises into the hero's frame, and the portrait swaps under the burst", function(ns, H)
  withBoard(ns, function(b)
    for seat = 1, 2 do
      local who = seat == 1 and "yours" or "theirs"
      local swapAt, endAt, rose
      local seen = present(ns, b, ns.FXReel.Find("EX1_323"), seat, function(t, board)
        local heroW = seat == 1 and board.hero or board.foeHero
        -- his 15 Health is up while the effect is still playing
        if not swapAt and heroW.health and heroW.health:GetText() == "15" then swapAt = t end
        local w, land, hr = board.summonPortrait, board.playLanding, heroW.rect
        if w and w.frame:IsShown() and w.rect and land and hr then
          local function cy(r) return r.y + r.h / 2 end
          if math.abs(cy(w.rect) - cy(hr)) < math.abs(cy(land) - cy(hr)) * 0.5 then rose = true end
        end
        endAt = t
      end)
      H.ok(seen ~= nil, who .. ": plays")
      local plan
      for _, p in ipairs(seen.plans) do if p.sequence == "PlayMinion" then plan = p end end
      H.ok(plan and plan.opts.becomesHero, who .. ": the Director knows he becomes the hero")
      H.ok(rose, who .. ": the landed minion is taken up toward the portrait")
      H.ok(swapAt and swapAt < endAt - 0.1, who .. ": the portrait swaps during the effect (" .. tostring(swapAt) .. "), not at the redraw")
      for _, row in ipairs({ b.myMinions or {}, b.foeMinions or {} }) do
        for _, w in ipairs(row) do
          H.ok(not (w.descriptor and w.descriptor.cardId == "EX1_323"), who .. ": no Jaraxxus is left on the board")
        end
      end
      H.notOk(b.summonPortrait and b.summonPortrait.frame:IsShown(), who .. ": the landing card is put away")
    end
  end)
end)

H.suite("signature: a trigger or deathrattle draws on its OWN side -- the opponent's Antonidas, Acolyte, Doomsayer", function(ns, H)
  withBoard(ns, function(b)
    b:SetSnapshot({ hand = {}, board = { "CS2_182" }, foeBoard = { "EX1_559" }, foeHandCount = 3, maxMana = 1 })
    local Cho = ns.Choreography
    local theirs = Cho.OwnedBy({ side = "foe", index = 1 })
    local mine = Cho.OwnedBy({ side = "self", index = 1 })
    H.ok(b:FXRect("caster", {}, theirs, {}) == b.L.foeHero, "their minion's caster is their hero")
    H.ok(b:FXRect("deck", {}, theirs, {}) == b.L.foeDeck, "their minion's deck is their deck")
    H.ok(b:FXRect("caster", {}, mine, {}) == b.L.hero, "yours is yours")
    -- and every trigger and deathrattle step in the table goes through it
    local stage = b:Stage()
    local seen = {}
    local realBlock = stage.Block
    stage.Block = function(self, name, p, opts, ctx)
      if p.from == "caster" or p.to == "caster" or p.from == "deck" or p.to == "deck" or p.at == "caster" then
        seen[#seen + 1] = opts.caster
      end
      return realBlock(self, name, p, opts, ctx)
    end
    for id, r in pairs(ns.Signature.CARDS) do
      if r.trigger then
        local tl = Cho.MinionTrigger(stage, { cardId = id, side = "foe", index = 1, at = 0 })
        tl:RunAll(1 / 30)
      end
    end
    H.ok(#seen > 0, "some trigger steps name the caster or the deck")
    for _, c in ipairs(seen) do H.eq(c, "foe", "an opponent's trigger resolves on their side") end
  end)
end)

--[[ EVERY CARD ITS OWN LEVEL (docs/55, the owner's "discard draw height
     levels": four discarded cards side by side at one frame level, each one's
     name and numbers drawn over its neighbour's frame). A card is one frame;
     two cards that overlap must not share a level, or the client sorts their
     layers together. Checked on the frame stub, which now gives a new frame
     its parent's level + 1 and moves children with their parent, as the
     client does: the whole range of levels a card occupies (its frame and
     every child frame it shows) lies strictly above or below another's. ]]
local function levelRange(frame)
  local lo, hi = frame:GetFrameLevel(), frame:GetFrameLevel()
  local function walk(f)
    for _, c in ipairs(rawget(f, "children") or {}) do
      if rawget(c, "shown") ~= false then
        local l = rawget(c, "level") or 0
        lo, hi = math.min(lo, l), math.max(hi, l)
        walk(c)
      end
    end
  end
  walk(frame)
  return lo, hi
end
local function overlaps(a, b)
  return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end
-- every problem with how the cards up right now are stacked
local function stacking(b)
  local out = {}
  local cards = {}
  local function add(w, what)
    if w and w.frame and w.frame:IsShown() and (w.frame:GetAlpha() or 1) > 0.02 and w.rect then
      local lo, hi = levelRange(w.frame)
      cards[#cards + 1] = { w = w, what = what, lo = lo, hi = hi }
    end
  end
  for i, w in ipairs(b.handWidgets or {}) do add(w, "hand " .. i) end
  for i, w in ipairs(b.myMinions or {}) do add(w, "minion " .. i) end
  for i, w in ipairs(b.foeMinions or {}) do add(w, "their minion " .. i) end
  for i, w in ipairs(b.burnPool or {}) do add(w, "burning " .. i) end
  for i, w in ipairs(b.previewPool or {}) do add(w, "summoned " .. i) end
  for i, w in ipairs(b.mulliganPool and b.mulliganPool.used or {}) do add(w, "mulligan " .. i) end
  add(b.flyingCard, "flying"); add(b.summonPortrait, "landing"); add(b.revealCard, "secret")
  for i = 1, #cards do
    for j = i + 1, #cards do
      local p, q = cards[i], cards[j]
      local sameStack = p.what:match("^%a+") == q.what:match("^%a+")
      if (sameStack or overlaps(p.w.rect, q.w.rect)) and not (p.hi < q.lo or q.hi < p.lo) then
        out[#out + 1] = ("%s [%d-%d] and %s [%d-%d] share levels"):format(p.what, p.lo, p.hi, q.what, q.lo, q.hi)
      end
    end
  end
  --[[ A ROW OF CARDS FANS LIKE A HAND: in the discard row and the mulligan,
       the further right a card stands, the higher it is -- every card shows
       its left edge and gem, the last one whole (the owner's beta.5 note). ]]
  local rows = { discard_self = {}, discard_foe = {}, mulligan = {} }
  for _, bn in ipairs(b.burns or {}) do
    if bn.row and bn.w.burning and bn.w.frame:IsShown() and bn.w.rect then
      local list = rows[bn.mine and "discard_self" or "discard_foe"]
      list[#list + 1] = bn.w
    end
  end
  for _, w in ipairs(b.mulliganPool and b.mulliganPool.used or {}) do
    if w.frame:IsShown() and w.rect then rows.mulligan[#rows.mulligan + 1] = w end
  end
  for name, list in pairs(rows) do
    table.sort(list, function(p, q) return p.rect.x < q.rect.x end)
    for i = 1, #list - 1 do
      local _, phi = levelRange(list[i].frame)
      local qlo = levelRange(list[i + 1].frame)
      if not (phi < qlo) then
        out[#out + 1] = ("%s row: card %d (x %.0f, level %d) is not under card %d (x %.0f, level %d)"):format(
          name, i, list[i].rect.x, phi, i + 1, list[i + 1].rect.x, qlo)
      end
    end
  end
  -- the hand in order, left to right, the hovered card above them all
  local hand = b.handWidgets or {}
  for i = 1, #hand - 1 do
    local p, q = hand[i], hand[i + 1]
    if p.frame:IsShown() and q.frame:IsShown() and b.hoverIndex ~= i and b.hoverIndex ~= i + 1 then
      local _, phi = levelRange(p.frame)
      local qlo = levelRange(q.frame)
      if not (phi < qlo) then out[#out + 1] = ("hand %d is not under hand %d"):format(i, i + 1) end
    end
  end
  return out
end

H.suite("signature: every card has a level of its own -- no two cards' layers interleave", function(ns, H)
  withBoard(ns, function(b)
    local R = ns.FXReel
    local all = {}
    for _, group in ipairs({ R.SCENES, R.SCHOOLS, R.SIG_SCENES }) do for _, s in ipairs(group) do all[#all + 1] = s end end
    -- a fixed shuffle of every scene at both seats, on ONE board, as the reel reuses it
    local runs = {}
    for k, scene in ipairs(all) do
      runs[#runs + 1] = { scene = scene, seat = 1, key = (k * 2654435761) % 1000003 }
      runs[#runs + 1] = { scene = scene, seat = 2, key = (k * 40503 + 17) % 1000003 }
    end
    table.sort(runs, function(x, y) return x.key < y.key end)
    local bad, samples = {}, 0
    for _, run in ipairs(runs) do
      local tick = 0
      present(ns, b, run.scene, run.seat, function(t, board)
        tick = tick + 1
        if tick % 6 == 0 then
          samples = samples + 1
          for _, p in ipairs(stacking(board)) do
            if #bad < 12 then bad[#bad + 1] = run.scene.name .. " (seat " .. run.seat .. ") " .. ("%.2f"):format(t) .. ": " .. p end
          end
        end
      end)
      for _, p in ipairs(stacking(b)) do
        if #bad < 12 then bad[#bad + 1] = run.scene.name .. " (seat " .. run.seat .. ") after: " .. p end
      end
      -- a widget re-acquired by the layout starts from its own place in the stack
      for i, w in ipairs(b.handWidgets or {}) do
        local want = b.hoverIndex == i and ns.Board.LEVELS.HOVERED or ns.Board.LEVELS.HAND + i
        if w.frame:GetFrameLevel() ~= want and #bad < 12 then bad[#bad + 1] = run.scene.name .. ": hand " .. i .. " re-acquired at " .. w.frame:GetFrameLevel() end
      end
      for side, row in pairs({ self = b.myMinions or {}, foe = b.foeMinions or {} }) do
        for i, w in ipairs(row) do
          local want = (side == "foe" and ns.Board.LEVELS.FOE_BOARD or ns.Board.LEVELS.BOARD) + i
          if w.frame:GetFrameLevel() ~= want and #bad < 12 then bad[#bad + 1] = run.scene.name .. ": minion " .. i .. " re-acquired at " .. w.frame:GetFrameLevel() end
        end
      end
    end
    H.ok(samples > 500, "sampled the stacking " .. samples .. " times")
    H.eq(#bad, 0, "interleaving cards:\n      " .. table.concat(bad, "\n      "))
    -- the events one by one: a burned card beside another, a drag, a hover
    b:ResetMatch()
    b:SetSnapshot({ hand = { "CS2_029", "CS2_231", "CS2_231", "CS2_024" }, board = {}, foeBoard = {}, foeHandCount = 3, maxMana = 10,
      handStats = { { instanceId = 1 }, { instanceId = 2 }, { instanceId = 3 }, { instanceId = 4 } } })
    b:BurnCard("CS2_029", true, 0); b:BurnCard("CS2_024", true, 0)
    b:Discard("CS2_231", true, 2); b:Discard("CS2_231", true, 3)
    for _ = 1, 40 do b:TickFX(1 / 60) end
    H.eq(#stacking(b), 0, "burning and discarded cards: " .. table.concat(stacking(b), "; "))
    local heights = {}
    for _, bn in ipairs(b.burns) do if bn.discard then heights[#heights + 1] = bn.to.y end end
    H.ok(#heights == 2 and heights[1] == heights[2], "several discards stand at one height")
    --[[ Deathwing's six, discarded in a shuffled order: the row is the hand's
         order left to right, at one height, and fans -- leftmost lowest. ]]
    b:ResetMatch()
    local ids = { "CS2_024", "CS2_231", "CS2_231", "CS2_231", "CS2_029", "CS2_231" }
    local stats = {}
    for i = 1, 6 do stats[i] = { instanceId = 100 + i } end
    b:SetSnapshot({ hand = ids, board = {}, foeBoard = {}, foeHandCount = 6, maxMana = 10, handStats = stats })
    for _, k in ipairs({ 4, 1, 6, 2, 5, 3 }) do b:Discard(ids[k], true, 100 + k); b:TickFX(1 / 60) end
    b:Discard("CS2_029", false); b:Discard("CS2_024", false); b:Discard("CS2_231", false)
    for _ = 1, 30 do b:TickFX(1 / 60) end
    H.eq(#stacking(b), 0, "the shuffled discard row: " .. table.concat(stacking(b), "; "))
    local byKey = {}
    for _, bn in ipairs(b.burns) do if bn.row and bn.mine then byKey[#byKey + 1] = bn end end
    table.sort(byKey, function(p, q) return p.key < q.key end)
    H.eq(#byKey, 6, "all six are in the row")
    for i = 2, #byKey do
      H.ok(byKey[i].to.x > byKey[i - 1].to.x, "in the order of the hand slots they left (" .. i .. ")")
      H.eq(byKey[i].to.y, byKey[1].to.y, "at one height (" .. i .. ")")
      H.ok(byKey[i].to.x - byKey[i - 1].to.x >= byKey[i].to.w * ns.Board.DISCARD_SHOW - 1e-6,
        "overlapping no more than leaves its gem and name showing (" .. i .. ")")
    end
    local field = b.L.field
    H.ok(byKey[1].to.x >= field.x - 1e-6 and byKey[6].to.x + byKey[6].to.w <= field.x + field.w + 1e-6,
      "and the row stays on the table")
    b:SetHover(2); H.eq(#stacking(b), 0, "a hovered card: " .. table.concat(stacking(b), "; "))
    b:SetHover(nil)
    local w = b.handWidgets[3]
    w.frame:SetFrameLevel(200)                 -- what a drag does to it
    b:EndDrag(w)
    H.eq(w.frame:GetFrameLevel(), ns.Board.LEVELS.HAND + 3, "a card let go of goes back to its own place in the stack")
  end)
end)
