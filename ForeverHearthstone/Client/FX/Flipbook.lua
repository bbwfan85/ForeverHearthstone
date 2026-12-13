--[[ Client/FX/Flipbook.lua

  FRAME-BY-FRAME EFFECTS.

  Every effect used to be one flat texture (Art/fx-fire.tga and friends)
  moved, scaled and faded by Lua -- a glow sliding about, never an explosion.
  These are sprite sheets instead: each Art/fx-sheet-<name>.tga holds an
  effect drawn frame by frame (a flash, a fireball, rolling smoke...), laid
  out in a uniform grid read left-to-right, top-to-bottom. Playing one is
  only a matter of showing the right cell at the right time, which is what
  this file decides.

  Pure data and arithmetic, no WoW API -- it loads headless under Lua 5.1 in
  the test harness like the rest of Client/FX. The drawing (a Texture,
  SetTexCoord each frame, SetBlendMode, SetVertexColor) belongs to whoever
  plays it. docs/54 lists every sheet and what it is for.

  A SHEET (Flipbook.SHEETS[name]):

    file           the texture path (TGA in the repo; the release packager
                   rewrites it to .png like every other texture)
    cols, rows     the grid; frameW x frameH pixels per cell
    frames         cells used, <= cols * rows (any after are empty)
    fps            designed playback rate
    loop           true: seamless, frame `frames` runs back into frame 1
    hold           true: a one-shot whose last frame is meant to stay up
                   (a shield that has formed, ice that has set)
    tintable       true: drawn white/grey, colour it with SetVertexColor
                   (`tint` is the colour it was designed around); false:
                   it carries its own colours, draw it white
    additive       true: SetBlendMode("ADD"); false: "BLEND"
    mask           true: a MaskTexture animation (alpha = what remains)
    anchor         "center": centred on the target; "ground": the bottom
                   centre of the frame sits on the target's base
    suggestedSize  width to draw it at, in minion widths (a minion's
                   on-board width, Layout's minionW); height follows the
                   frame's own aspect

  THE CLOCK. Frame(name, elapsed, speed) turns seconds since the effect
  started into a frame number; nil means draw nothing (not started yet, or a
  one-shot that has finished). TexCoords(name, frame) is the cell, inset by
  half a texel on every side so bilinear filtering never reaches into the
  neighbouring frame.
]]
local ADDON, ns = ...

local Flipbook = {}
ns.Flipbook = Flipbook

-- BEGIN GENERATED SHEETS (tools/build_fx_sheets.py -- do not edit by hand)
Flipbook.SHEETS = {
  arcane_burst = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-arcane_burst.tga", cols = 4, rows = 4, frames = 16, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.6, tint = { 0.8, 0.45, 1 } },
  card_dissolve = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-card_dissolve.tga", cols = 8, rows = 2, frames = 16, fps = 16, loop = false, frameW = 64, frameH = 128, tintable = false, additive = false, anchor = "center", suggestedSize = 1, mask = true },
  card_dissolve_edge = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-card_dissolve_edge.tga", cols = 8, rows = 2, frames = 16, fps = 16, loop = false, frameW = 128, frameH = 256, tintable = false, additive = false, anchor = "center", suggestedSize = 1 },
  dust_ring = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-dust_ring.tga", cols = 4, rows = 4, frames = 16, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = true, additive = false, anchor = "center", suggestedSize = 1.9, tint = { 0.86, 0.76, 0.6 } },
  ember_rise = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-ember_rise.tga", cols = 4, rows = 4, frames = 16, fps = 16, loop = true, frameW = 128, frameH = 128, tintable = false, additive = true, anchor = "ground", suggestedSize = 1.2 },
  explosion = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-explosion.tga", cols = 8, rows = 4, frames = 30, fps = 24, loop = false, frameW = 256, frameH = 256, tintable = false, additive = false, anchor = "center", suggestedSize = 2.4 },
  fire_loop = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-fire_loop.tga", cols = 8, rows = 4, frames = 24, fps = 24, loop = true, frameW = 128, frameH = 128, tintable = false, additive = true, anchor = "ground", suggestedSize = 1.2 },
  freeze_form = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-freeze_form.tga", cols = 4, rows = 4, frames = 16, fps = 20, loop = false, frameW = 128, frameH = 128, tintable = false, additive = false, anchor = "center", suggestedSize = 1, hold = true },
  frost_shatter = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-frost_shatter.tga", cols = 8, rows = 4, frames = 24, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = false, additive = false, anchor = "center", suggestedSize = 1.6 },
  glow_loop = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-glow_loop.tga", cols = 4, rows = 4, frames = 16, fps = 16, loop = true, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.4, tint = { 0.8, 0.45, 1 } },
  heal_rise = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-heal_rise.tga", cols = 4, rows = 4, frames = 16, fps = 18, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "ground", suggestedSize = 1.3, tint = { 1, 0.9, 0.5 } },
  holy_burst = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-holy_burst.tga", cols = 4, rows = 4, frames = 16, fps = 20, loop = false, frameW = 256, frameH = 256, tintable = true, additive = true, anchor = "center", suggestedSize = 2.6, tint = { 1, 0.9, 0.5 } },
  impact_fire = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-impact_fire.tga", cols = 4, rows = 4, frames = 16, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = false, additive = false, anchor = "center", suggestedSize = 1.3 },
  impact_generic = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-impact_generic.tga", cols = 4, rows = 4, frames = 14, fps = 30, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.3, tint = { 1, 0.95, 0.8 } },
  impact_heavy = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-impact_heavy.tga", cols = 4, rows = 4, frames = 16, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.8, tint = { 1, 0.95, 0.8 } },
  lightning_strike = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-lightning_strike.tga", cols = 8, rows = 2, frames = 16, fps = 24, loop = false, frameW = 128, frameH = 256, tintable = true, additive = true, anchor = "ground", suggestedSize = 1.2, tint = { 0.75, 0.85, 1 } },
  nature_bloom = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-nature_bloom.tga", cols = 4, rows = 4, frames = 16, fps = 18, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.6, tint = { 0.45, 0.95, 0.35 } },
  poison_puff = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-poison_puff.tga", cols = 4, rows = 4, frames = 16, fps = 20, loop = false, frameW = 128, frameH = 128, tintable = true, additive = false, anchor = "center", suggestedSize = 1.3, tint = { 0.55, 1, 0.35 } },
  secret_burst = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-secret_burst.tga", cols = 4, rows = 4, frames = 16, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.2, tint = { 0.8, 0.45, 1 } },
  shadow_burst = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-shadow_burst.tga", cols = 8, rows = 4, frames = 24, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = false, additive = false, anchor = "center", suggestedSize = 1.7 },
  shield_break = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-shield_break.tga", cols = 4, rows = 4, frames = 16, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.3, tint = { 1, 0.9, 0.5 } },
  shield_form = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-shield_form.tga", cols = 4, rows = 4, frames = 16, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.3, hold = true, tint = { 1, 0.9, 0.5 } },
  slash = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-slash.tga", cols = 4, rows = 4, frames = 14, fps = 30, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.5, tint = { 1, 0.95, 0.8 } },
  slash_cross = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-slash_cross.tga", cols = 4, rows = 4, frames = 16, fps = 30, loop = false, frameW = 128, frameH = 128, tintable = true, additive = true, anchor = "center", suggestedSize = 1.5, tint = { 1, 0.95, 0.8 } },
  smoke_puff = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-smoke_puff.tga", cols = 8, rows = 4, frames = 24, fps = 24, loop = false, frameW = 128, frameH = 128, tintable = true, additive = false, anchor = "center", suggestedSize = 1.5, tint = { 0.82, 0.8, 0.78 } },
  sparkle_trail = { file = "Interface\\AddOns\\ForeverHearthstone\\Art\\fx-sheet-sparkle_trail.tga", cols = 8, rows = 2, frames = 16, fps = 30, loop = false, frameW = 64, frameH = 64, tintable = true, additive = true, anchor = "center", suggestedSize = 0.35, tint = { 0.8, 0.45, 1 } },
}
-- END GENERATED SHEETS

local SHEETS = Flipbook.SHEETS
local floor = math.floor

-- A hair over the boundary so a time computed as exactly k/fps (which may
-- come out as k/fps - 1e-16) still lands on frame k + 1.
local EPS = 1e-6

--[[ Seconds one play takes at speed 1 (for a loop: one cycle). ]]
function Flipbook.Duration(name)
  local s = SHEETS[name]
  if not s then return nil end
  return s.frames / s.fps
end

--[[ The frame (1..frames) to show `elapsed` seconds after the effect began,
     played `speed` times as fast (default 1). nil when there is nothing to
     draw: before it starts, or after a one-shot ends -- unless the sheet
     holds its last frame, in which case that frame stays. A loop wraps. ]]
function Flipbook.Frame(name, elapsed, speed)
  local s = SHEETS[name]
  if not s or type(elapsed) ~= "number" then return nil end
  speed = speed or 1
  if speed < 0 then speed = 0 end
  local t = elapsed * speed
  if t < 0 then return nil end
  local f = floor(t * s.fps + EPS)
  if s.loop then return f % s.frames + 1 end
  if f >= s.frames then
    if s.hold then return s.frames end
    return nil
  end
  return f + 1
end

--[[ The cell of `frame`: column and row, counted from 0. ]]
function Flipbook.Cell(name, frame)
  local s = SHEETS[name]
  if not s or type(frame) ~= "number" or frame < 1 or frame > s.frames then return nil end
  frame = floor(frame)
  return (frame - 1) % s.cols, floor((frame - 1) / s.cols)
end

--[[ left, right, top, bottom for Texture:SetTexCoord, half a texel inside
     the cell on every side. ]]
function Flipbook.TexCoords(name, frame)
  local col, row = Flipbook.Cell(name, frame)
  if not col then return nil end
  local s = SHEETS[name]
  local W, H = s.cols * s.frameW, s.rows * s.frameH
  local x0, y0 = col * s.frameW, row * s.frameH
  return (x0 + 0.5) / W, (x0 + s.frameW - 0.5) / W,
         (y0 + 0.5) / H, (y0 + s.frameH - 0.5) / H
end

--[[ Width and height to draw `name` at for a minion `minionW` wide. ]]
function Flipbook.Size(name, minionW)
  local s = SHEETS[name]
  if not s then return nil end
  local w = (minionW or 1) * s.suggestedSize
  return w, w * s.frameH / s.frameW
end

--[[ Every sheet name, sorted. ]]
function Flipbook.Names()
  local t = {}
  for k in pairs(SHEETS) do t[#t + 1] = k end
  table.sort(t)
  return t
end

--[[ ======================================================== PLAYING ONE (docs/55)

     The arithmetic the board needs to draw a sheet, kept here so it stays
     headless and tested: the board only applies what these return. ]]

--[[ TexCoords, optionally MIRRORED (left and right swapped): the slash
     becomes the other diagonal, a fire loop or an explosion a different-
     looking instance. No rotation -- SetRotation would throw the cell's
     texcoords away (docs/54). ]]
function Flipbook.Coords(name, frame, mirror)
  local l, r, t, b = Flipbook.TexCoords(name, frame)
  if not l then return nil end
  if mirror then return r, l, t, b end
  return l, r, t, b
end

--[[ Where a "ground" sheet's foot is: the target's base sits this far up the
     frame (fraction of its height), docs/54. Everything else is "center". ]]
Flipbook.GROUND = { heal_rise = 0.15, fire_loop = 0.11, lightning_strike = 0.105, ember_rise = 0.12 }

--[[ The centre to draw a `h`-high frame of `name` at, for a target centred at
     (cx, cy) whose base is at `base` (its bottom edge). A centre-anchored
     sheet sits on the centre; a ground-anchored one stands on the base. ]]
function Flipbook.Centre(name, cx, cy, base, h)
  local s = SHEETS[name]
  if not s then return cx, cy end
  if s.anchor == "ground" and base then
    return cx, base + h * (0.5 - (Flipbook.GROUND[name] or 0.12))
  end
  return cx, cy
end

--[[ How long one play takes at `rate` (a loop: one cycle). ]]
function Flipbook.Length(name, rate)
  local d = Flipbook.Duration(name)
  if not d then return nil end
  return d / math.max(0.01, rate or 1)
end

--[[ The playback rate that fits one play of `name` into `seconds`. ]]
function Flipbook.RateFor(name, seconds)
  local d = Flipbook.Duration(name)
  if not d or not seconds or seconds <= 0 then return 1 end
  return d / seconds
end

return Flipbook
