--[[ tests/test_flipbook.lua -- the frame-by-frame effect sheets (docs/54).

  Client/FX/Flipbook.lua names every Art/fx-sheet-*.tga and how to play it.
  What breaks silently in game, and is checked here instead:

    * a sheet whose file is missing, or whose pixel size is not what the
      registry says (every frame would be cut from the wrong place), or not a
      power of two (WoW will not load it);
    * a registry path the release packager does not rewrite to its .png;
    * a clock that skips or repeats a frame, never ends a one-shot, or does not
      wrap a loop;
    * texture coordinates that reach into the neighbouring frame.
]]
local H = require("tests.harness")

local PREFIX = "Interface\\AddOns\\ForeverHearthstone\\"

local function header(path)
  local fh = io.open(path, "rb")
  if not fh then return nil end
  local h = fh:read(18)
  fh:close()
  if not h or #h < 18 then return nil end
  local b = { h:byte(1, 18) }
  return { imageType = b[3], width = b[13] + b[14] * 256, height = b[15] + b[16] * 256, bits = b[17] }
end

local function pow2(v)
  if v < 1 then return false end
  while v % 2 == 0 do v = v / 2 end
  return v == 1
end

local function names(ns)
  return ns.Flipbook.Names()
end

H.suite("flipbook: the module loads headless with a registry", function(ns, H)
  H.ok(ns.Flipbook, "ns.Flipbook exists")
  local n = #names(ns)
  H.ok(n >= 20, "the registry lists the sheets (" .. n .. ")")
  for _, want in ipairs({ "explosion", "impact_generic", "frost_shatter", "shield_break", "smoke_puff",
                          "dust_ring", "lightning_strike", "fire_loop", "card_dissolve" }) do
    H.ok(ns.Flipbook.SHEETS[want], want .. " is registered")
  end
end)

H.suite("flipbook: every sheet file exists at the size its grid says", function(ns, H)
  for _, name in ipairs(names(ns)) do
    local s = ns.Flipbook.SHEETS[name]
    -- the form the release packager rewrites (TGA -> PNG) and then checks
    H.ok(s.file:sub(1, #PREFIX) == PREFIX and s.file:match("\\Art\\fx%-sheet%-[%w_]+%.tga$"),
         name .. ": file is a full Interface\\AddOns\\...\\Art\\fx-sheet-*.tga path")
    local rel = "ForeverHearthstone/" .. s.file:sub(#PREFIX + 1):gsub("\\", "/")
    local h = header(rel)
    H.ok(h, name .. ": " .. rel .. " exists and has a TGA header")
    if h then
      H.eq(h.imageType, 2, name .. ": uncompressed true-colour TGA")
      H.eq(h.bits, 32, name .. ": 32-bit (has alpha)")
      H.eq(h.width, s.cols * s.frameW, name .. ": width = cols * frameW")
      H.eq(h.height, s.rows * s.frameH, name .. ": height = rows * frameH")
      H.ok(pow2(h.width) and pow2(h.height), name .. ": power-of-two sides (" .. h.width .. "x" .. h.height .. ")")
    end
    H.ok(s.frames >= 1 and s.frames <= s.cols * s.rows, name .. ": frames fit the grid")
    H.ok(s.fps > 0, name .. ": positive fps")
    H.ok(s.anchor == "center" or s.anchor == "ground", name .. ": anchor is center or ground")
    H.ok(type(s.suggestedSize) == "number" and s.suggestedSize > 0, name .. ": a suggested size")
    H.eq(type(s.loop), "boolean", name .. ": loop is a boolean")
    H.eq(type(s.additive), "boolean", name .. ": additive is a boolean")
    if s.tintable then
      H.ok(type(s.tint) == "table" and #s.tint == 3, name .. ": a tintable sheet names its design tint")
    end
    H.ok(not (s.loop and s.hold), name .. ": not both a loop and a held one-shot")
  end
end)

H.suite("flipbook: Frame walks 1..frames at the sheet's fps", function(ns, H)
  local F = ns.Flipbook
  for _, name in ipairs(names(ns)) do
    local s = F.SHEETS[name]
    local dt = 1 / s.fps
    local walked = true
    for k = 1, s.frames do
      -- the start, the middle and the end of frame k's slot
      if F.Frame(name, (k - 1) * dt) ~= k or F.Frame(name, (k - 0.5) * dt) ~= k
         or F.Frame(name, (k - 0.001) * dt) ~= k then
        walked = false
      end
    end
    H.ok(walked, name .. ": every frame shows for exactly 1/fps")
    H.eq(F.Duration(name), s.frames / s.fps, name .. ": Duration = frames / fps")
    local after = F.Frame(name, F.Duration(name) + 0.5 * dt)
    if s.loop then
      H.eq(after, 1, name .. ": a loop wraps back to frame 1")
      H.eq(F.Frame(name, 3 * F.Duration(name) + 2.5 * dt), 3, name .. ": and keeps wrapping")
    elseif s.hold then
      H.eq(after, s.frames, name .. ": a held one-shot stays on its last frame")
      H.eq(F.Frame(name, 100), s.frames, name .. ": however long it is up")
    else
      H.eq(after, nil, name .. ": a one-shot returns nil once it has finished")
      H.eq(F.Frame(name, 100), nil, name .. ": and stays finished")
    end
    H.eq(F.Frame(name, -0.01), nil, name .. ": nothing before it starts")
  end
  H.eq(F.Frame("no_such_sheet", 0), nil, "an unknown sheet has no frame")
  H.eq(F.Duration("no_such_sheet"), nil, "or duration")
end)

H.suite("flipbook: the speed multiplier scales time", function(ns, H)
  local F = ns.Flipbook
  for _, name in ipairs(names(ns)) do
    local d = F.Duration(name)
    local same = true
    for _, t in ipairs({ 0, 0.013, 0.1, 0.37, d * 0.3, d * 0.45 }) do
      if F.Frame(name, t, 2) ~= F.Frame(name, 2 * t) then same = false end
      if F.Frame(name, t, 0.5) ~= F.Frame(name, 0.5 * t) then same = false end
    end
    H.ok(same, name .. ": Frame(t, k) == Frame(k * t)")
    H.eq(F.Frame(name, 5, 0), 1, name .. ": speed 0 holds the first frame")
    H.eq(F.Frame(name, 0.2, 1), F.Frame(name, 0.2), name .. ": speed defaults to 1")
  end
end)

H.suite("flipbook: TexCoords stay inside their cell, half a texel in", function(ns, H)
  local F = ns.Flipbook
  for _, name in ipairs(names(ns)) do
    local s = F.SHEETS[name]
    local W, Hh = s.cols * s.frameW, s.rows * s.frameH
    local ok, prevRight = true, nil
    for k = 1, s.frames do
      local l, r, t, b = F.TexCoords(name, k)
      local col, row = (k - 1) % s.cols, math.floor((k - 1) / s.cols)
      local eps = 1e-9
      if not (l and l > 0 and r < 1 and t > 0 and b < 1 and l < r and t < b) then ok = false end
      -- inside the cell, by half a texel on each side
      if math.abs(l - (col * s.frameW + 0.5) / W) > eps or math.abs(r - ((col + 1) * s.frameW - 0.5) / W) > eps
         or math.abs(t - (row * s.frameH + 0.5) / Hh) > eps or math.abs(b - ((row + 1) * s.frameH - 0.5) / Hh) > eps then
        ok = false
      end
      if l < col / s.cols or r > (col + 1) / s.cols or t < row / s.rows or b > (row + 1) / s.rows then ok = false end
      if prevRight and col > 0 and l <= prevRight then ok = false end
      prevRight = r
    end
    H.ok(ok, name .. ": every frame's texcoords are inside (0,1) and inside its own cell")
    H.eq(F.TexCoords(name, 0), nil, name .. ": no frame 0")
    H.eq(F.TexCoords(name, s.frames + 1), nil, name .. ": no frame past the last")
    local c, r = F.Cell(name, s.frames)
    H.eq(c, (s.frames - 1) % s.cols, name .. ": Cell column of the last frame")
    H.eq(r, math.floor((s.frames - 1) / s.cols), name .. ": Cell row of the last frame")
  end
end)

H.suite("flipbook: Size follows suggestedSize and the frame's aspect", function(ns, H)
  local F = ns.Flipbook
  local w, h = F.Size("explosion", 100)
  H.eq(w, 100 * F.SHEETS.explosion.suggestedSize, "explosion width in minion widths")
  H.eq(h, w, "a square frame draws square")
  local lw, lh = F.Size("lightning_strike", 100)
  H.eq(lh, lw * 2, "the lightning frame is twice as tall as it is wide")
end)

H.suite("flipbook: the helpers the board applies -- mirror, ground, rate (docs/55)", function(ns, H)
  local FB = ns.Flipbook
  local l, r, t, b = FB.TexCoords("slash", 3)
  local ml, mr, mt, mb = FB.Coords("slash", 3, true)
  H.eq(ml, r, "mirrored: left is the cell's right"); H.eq(mr, l, "and right its left")
  H.eq(mt, t, "top unchanged"); H.eq(mb, b, "bottom unchanged")
  H.eq(select(1, FB.Coords("slash", 3, false)), l, "unmirrored is TexCoords")
  H.eq(FB.Coords("nope", 1), nil, "an unknown sheet has no coords")
  -- ground: the target's base sits that fraction up the frame
  local cx, cy = FB.Centre("heal_rise", 100, 200, 150, 100)
  H.eq(cx, 100, "x unchanged"); H.ok(math.abs(cy - (150 + 100 * (0.5 - 0.15))) < 1e-9, "heal_rise stands on the base")
  local _, cy2 = FB.Centre("explosion", 100, 200, 150, 100)
  H.eq(cy2, 200, "a centre sheet sits on the centre")
  H.ok(math.abs(FB.Length("explosion", 2) - FB.Duration("explosion") / 2) < 1e-9, "twice the rate, half the length")
  H.ok(math.abs(FB.Length("slash", FB.RateFor("slash", 0.2)) - 0.2) < 1e-9, "RateFor fits a play into a beat")
end)
