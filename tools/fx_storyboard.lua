--[[ tools/fx_storyboard.lua -- a headless storyboard of one /fh fx scene (docs/55).

  You cannot watch the game from here, so this plays a reel scene exactly as
  the match would -- the real engine, the real Director, the real Board on the
  frame stub -- and records, at a handful of instants, where everything the
  stage drew actually is: every flipbook sheet (which frame, where, how big,
  its tint, blend and alpha), every flat sprite, the minions and heroes (posed,
  faded, greyed), the splats, the darkened table, the flash. Then
  tools/fx_storyboard.py composites those records from the REAL sheet frames
  over the real board art into tools/fx-storyboards/<scene>.png.

      luajit tools/fx_storyboard.lua <scene|card|name> [frames=8] [seat=1] [speed=1]
      luajit tools/fx_storyboard.lua --all-signatures     (every bespoke + one per school)
      python tools/fx_storyboard.py tools/fx-storyboards/<scene>.json   (Pillow python)

  Run from the project root.
]]
package.path = "./?.lua;./?/init.lua;" .. package.path
local H = require("tests.harness")
local ns = H.LoadEngine()
local Stub = require("tests.wowstub")
Stub.Install(_G)
Stub.resting = true
Stub.units = { player = { name = "Storyboard", class = "MAGE", isPlayer = true } }
assert(loadfile("ForeverHearthstone/Client/UI/Widgets.lua"))("ForeverHearthstone", ns)
assert(loadfile("ForeverHearthstone/Client/UI/Board.lua"))("ForeverHearthstone", ns)
local resolver = ns.Resolver.New({ printed = ns.PrintedCards, palette = {} })
local W, Hh = 1280, 720
local b = ns.Board.Create({ resolver = resolver, width = W, height = Hh, onIntent = function() end })

local function json(v)
  local t = type(v)
  if t == "string" then return '"' .. v:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n') .. '"' end
  if t == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "0" end
    return string.format("%.3f", v)
  end
  if t == "boolean" then return tostring(v) end
  if t ~= "table" then return "null" end
  local parts = {}
  if #v > 0 or next(v) == nil then
    for _, x in ipairs(v) do parts[#parts + 1] = json(x) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  for k, x in pairs(v) do parts[#parts + 1] = json(tostring(k)) .. ":" .. json(x) end
  return "{" .. table.concat(parts, ",") .. "}"
end

local function point(tex)
  local p = rawget(tex, "points") and rawget(tex, "points")[1]
  if not p then return nil end
  return p[4] or 0, p[5] or 0, p[1]
end

local function nameOf(w)
  local d = w and w.descriptor
  return d and d.name or ""
end

-- the widget as drawn: its rect, nudged by a knock-back, scaled by a pop
local function widgetBox(w)
  local f = w and w.frame
  if not (f and rawget(f, "shown") ~= false and w.rect) then return nil end
  local r = w.rect
  local s = rawget(f, "scale") or 1
  local x, y = r.x, r.y
  local px, py, anchor = point(f)
  if px and anchor == "BOTTOMLEFT" then x, y = px * s + (w.padX or 0), py * s + (w.padY or 0) end
  return { x = x, y = y, w = r.w * (s ~= 1 and 1 or 1), h = r.h, alpha = rawget(f, "alpha") or 1, level = rawget(f, "level"),
    grey = w.desaturated and true or false, name = nameOf(w),
    glow = (w.glow and rawget(w.glow, "shown") ~= false and rawget(w.glow, "colour")) or nil }
end

local function capture(t)
  local frame = { t = t, minions = {}, heroes = {}, cards = {}, flips = {}, sprites = {}, splats = {}, tethers = {} }
  for side, row in pairs({ self = b.myMinions or {}, foe = b.foeMinions or {} }) do
    for i, w in ipairs(row) do
      local box = widgetBox(w)
      if box then box.side, box.index = side, i; frame.minions[#frame.minions + 1] = box end
    end
  end
  for side, w in pairs({ self = b.hero, foe = b.foeHero }) do
    local box = widgetBox(w)
    if box then box.side = side; box.glow = w.glow and rawget(w.glow, "shown") ~= false and rawget(w.glow, "colour") or nil
      -- which hero, by its health (Jaraxxus swaps in at 15)
      box.name = (side == "self" and "you " or "them ") .. tostring(w.health and rawget(w.health, "text") or "")
      frame.heroes[#frame.heroes + 1] = box end
  end
  -- minions shown on their summon beat, before the board is redrawn
  for _, w in ipairs(b.previewPool or {}) do
    if w.previewing and rawget(w.frame, "shown") ~= false then
      local box = widgetBox(w)
      if box then box.name = "+" .. box.name; frame.minions[#frame.minions + 1] = box end
    end
  end
  local cardsUp = { b.flyingCard, b.summonPortrait, b.revealCard }
  for _, w in ipairs(b.burnPool or {}) do cardsUp[#cardsUp + 1] = w end
  for _, w in ipairs(cardsUp) do
    if w and w.frame and rawget(w.frame, "shown") ~= false and (rawget(w.frame, "alpha") or 1) > 0.02 then
      local box = widgetBox(w)
      if box then frame.cards[#frame.cards + 1] = box end
    end
  end
  for _, o in ipairs(b.flips or {}) do
    local tex = o.tex
    if tex and rawget(tex, "shown") ~= false and o.frame then
      local x, y = point(tex)
      local c = rawget(tex, "colour") or { 1, 1, 1, 1 }
      frame.flips[#frame.flips + 1] = { sheet = o.sheet, frame = o.frame, x = x, y = y, w = rawget(tex, "w"), h = rawget(tex, "h"),
        tint = { c[1], c[2], c[3] }, alpha = rawget(tex, "alpha") or 1, blend = rawget(tex, "blend") or "BLEND",
        mirror = o.mirror and true or false, under = o.under and true or false, top = o.top and true or false,
        secondary = o.secondary and true or false }
    end
  end
  for _, o in ipairs(b.sprites or {}) do
    local tex = o.tex
    if tex and rawget(tex, "shown") ~= false and o.age >= 0 then
      local x, y = point(tex)
      local c = rawget(tex, "colour") or { 1, 1, 1, 1 }
      frame.sprites[#frame.sprites + 1] = { tex = (rawget(tex, "texture") or ""):match("([%w%-_]+)%.tga$") or "fx-orb",
        x = x, y = y, w = rawget(tex, "w"), h = rawget(tex, "h"), tint = { c[1], c[2], c[3] },
        alpha = rawget(tex, "alpha") or 1, rot = rawget(tex, "rotation") or 0, ghost = o.ghost and true or false }
    end
  end
  for _, t2 in ipairs(b.tethers or {}) do
    local x, y = point(t2.core)
    frame.tethers[#frame.tethers + 1] = { x = x, y = y, w = rawget(t2.core, "w"), h = rawget(t2.core, "h"),
      rot = rawget(t2.core, "rotation") or 0, alpha = rawget(t2.core, "alpha") or 1, tint = rawget(t2.core, "colour") }
  end
  for _, s in ipairs(b.hitLabels or {}) do
    if s.active and s.shown then
      frame.splats[#frame.splats + 1] = { x = s.x, y = s.y, size = s.size, text = s.label and rawget(s.label, "text") or "",
        heal = (s.label and rawget(s.label, "text") or ""):sub(1, 1) == "+" }
    end
  end
  for kind, o in pairs(b.overlays or {}) do
    if rawget(o, "shown") ~= false then
      local c = rawget(o, "colour") or { 0, 0, 0, 1 }
      frame[kind] = { alpha = rawget(o, "alpha") or 0, tint = { c[1], c[2], c[3] } }
    end
  end
  frame.particles = #(b.particles and b.particles.live or {})
  return frame
end

--[[ One scene, played as Main:Animated plays it, sampled at `n` instants. ]]
local function storyboard(scene, n, seat, speed)
  local g, player, action = ns.FXReel.Build(scene)
  if not g then io.stderr:write("could not build " .. scene.name .. "\n"); return nil end
  b:ResetMatch()
  b:SetBoardArt(4242)
  local ctrl = ns.Controller.New({ game = g, player = seat, submit = function() return false end,
    onChange = function(snap) b:SetSnapshot(snap) end })
  ctrl:Changed()
  for _ = 1, 30 do b:TickFX(1 / 60) end
  local before = ns.Director.Before(g, player, action)
  local flying = false
  if action.kind == "PLAY_CARD" then
    flying = b:BeginPlayAnimation(action.handIndex, player ~= seat and before.playedCardId or nil)
  end
  local k = action.kind
  local presenting = k == "ATTACK" or k == "PLAY_CARD" or k == "HERO_POWER"
    or (k == "END_TURN" and ns.Signature.HoldsTurn(g))
  if presenting then b:BeginPresentation() end
  assert(ns.Actions.Run(g, player, action))
  ctrl:Changed()
  local plans = ns.Director.New({ player = seat }):Plan(g, player, action, before)
  local tls, longest = {}, 0
  ns.Director.Run(plans, b:Stage(), function(tl) tls[#tls + 1] = tl; longest = math.max(longest, tl.duration) end)
  b.fxSpeed = speed
  for _, tl in ipairs(tls) do tl.speed = speed; tl:Start() end
  local span = longest / speed + 0.35
  local times = {}
  for i = 1, n do times[i] = span * (i - 0.5) / n end
  local frames, t, dt, nexti = {}, 0, 1 / 120, 1
  local beats = {}
  for _, p in ipairs(plans) do
    beats[#beats + 1] = { sequence = p.sequence, kind = p.opts.kind, at = p.opts.at, card = p.opts.cardId }
  end
  while nexti <= n do
    for _, tl in ipairs(tls) do if tl.running then tl:Tick(dt * speed) end end
    b:TickFX(dt)
    t = t + dt
    if t >= times[nexti] then frames[#frames + 1] = capture(t); nexti = nexti + 1 end
  end
  b:EndPresentation()
  if flying and not presenting then b:EndPlayAnimation() end
  local printed = ns.PrintedCards[scene.card or ""]
  return { scene = scene.name, label = scene.label, card = printed and printed.name or scene.name,
    tier = scene.card and ns.Signature.CARDS[scene.card] and ns.Signature.CARDS[scene.card].tier or "generic",
    width = W, height = Hh, minionW = b:MinionW(), seat = seat, speed = speed, length = longest,
    board = b.boardArt, frames = frames, beats = beats }
end

local function write(sb)
  os.execute('mkdir "tools\\fx-storyboards" 2>nul')
  os.execute("mkdir -p tools/fx-storyboards 2>/dev/null")
  local path = "tools/fx-storyboards/" .. sb.scene .. (sb.seat ~= 1 and ("_seat" .. sb.seat) or "") .. ".json"
  local fh = assert(io.open(path, "w"))
  fh:write(json(sb)); fh:close()
  print(path, ("%.2fs"):format(sb.length))
end

local arg1 = arg[1] or "CS2_029"
local n, seat, speed = tonumber(arg[2]) or 8, tonumber(arg[3]) or 1, tonumber(arg[4]) or 1
if arg1 == "--all-signatures" or arg1 == "--all" then
  for _, s in ipairs(ns.FXReel.SIG_SCENES) do
    local r = s.card and ns.Signature.CARDS[s.card]
    if arg1 == "--all" or (r and r.tier == "bespoke" and s.name == s.card) or s.name:find("^edge_") then
      local sb = storyboard(s, n, seat, speed)
      if sb then write(sb) end
    end
  end
  for _, s in ipairs(ns.FXReel.SCHOOLS) do
    local sb = storyboard(s, n, seat, speed)
    if sb then write(sb) end
  end
else
  local scene = ns.FXReel.Find(arg1)
  if not scene then io.stderr:write("no scene " .. arg1 .. "\n"); os.exit(1) end
  local sb = storyboard(scene, n, seat, speed)
  if sb then write(sb) end
end
