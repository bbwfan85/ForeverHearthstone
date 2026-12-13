# 54. Effect sprite sheets (flipbooks)

Written 2026-12-13. **Art and player only -- nothing calls it yet.** New
textures: restart WoW fully once they are wired in (a /reload does not load
new art).

Every effect in the game is one flat texture (`Art/fx-fire.tga`,
`fx-ring.tga`...) moved, scaled and faded by Lua. That is why a Fireball lands
as an orange glow sliding about rather than an explosion. This pass adds
**frame-by-frame effects**: 26 sprite sheets drawn procedurally, frame by
frame, by `tools/build_fx_sheets.py`, and `Client/FX/Flipbook.lua`, the
WoW-free player that says which frame to show when.

All of it is original procedural output (numpy noise, signed-distance shapes,
particle simulation) -- nothing is taken from any game's VFX.

## The sheets

`Art/fx-sheet-<name>.tga`: 32-bit TGA, power-of-two sides, a uniform grid of
frames read left-to-right, top-to-bottom (unused trailing cells are empty).
Sizes are in **minion widths** (`Layout`'s `minionW`); `Flipbook.Size(name,
minionW)` does the sum. 42.7 MB of TGA in the repo; **6.7 MB as the PNGs the
release ships**.

| Sheet | Grid (sheet px) | Frames | Blend | Colour | Anchor | Size | TGA |
|---|---|---|---|---|---|---|---|
| `explosion` | 8x4 of 256x256 (2048x1024) | 30 @ 24 fps = 1.25s | BLEND | pre-coloured | center | 2.4 | 8.4 MB |
| `impact_fire` | 4x4 of 128x128 (512x512) | 16 @ 24 fps = 0.67s | BLEND | pre-coloured | center | 1.3 | 1.0 MB |
| `impact_generic` | 4x4 of 128x128 (512x512) | 14 @ 30 fps = 0.47s | ADD | tint (orb) | center | 1.3 | 1.0 MB |
| `impact_heavy` | 4x4 of 128x128 (512x512) | 16 @ 24 fps = 0.67s | ADD | tint (orb) | center | 1.8 | 1.0 MB |
| `frost_shatter` | 8x4 of 128x128 (1024x512) | 24 @ 24 fps = 1.00s | BLEND | pre-coloured | center | 1.6 | 2.1 MB |
| `freeze_form` | 4x4 of 128x128 (512x512) | 16 @ 20 fps = 0.80s, **hold** | BLEND | pre-coloured | center | 1.0 | 1.0 MB |
| `holy_burst` | 4x4 of 256x256 (1024x1024) | 16 @ 20 fps = 0.80s | ADD | tint (holy) | center | 2.6 | 4.2 MB |
| `heal_rise` | 4x4 of 128x128 (512x512) | 16 @ 18 fps = 0.89s | ADD | tint (holy) | ground | 1.3 | 1.0 MB |
| `shadow_burst` | 8x4 of 128x128 (1024x512) | 24 @ 24 fps = 1.00s | BLEND | pre-coloured | center | 1.7 | 2.1 MB |
| `arcane_burst` | 4x4 of 128x128 (512x512) | 16 @ 24 fps = 0.67s | ADD | tint (arcane) | center | 1.6 | 1.0 MB |
| `lightning_strike` | 8x2 of 128x**256** (1024x512) | 16 @ 24 fps = 0.67s | ADD | tint (lightning) | ground | 1.2 | 2.1 MB |
| `nature_bloom` | 4x4 of 128x128 (512x512) | 16 @ 18 fps = 0.89s | ADD | tint (nature) | center | 1.6 | 1.0 MB |
| `poison_puff` | 4x4 of 128x128 (512x512) | 16 @ 20 fps = 0.80s | BLEND | tint (acid green) | center | 1.3 | 1.0 MB |
| `smoke_puff` | 8x4 of 128x128 (1024x512) | 24 @ 24 fps = 1.00s | BLEND | tint (warm grey) | center | 1.5 | 2.1 MB |
| `dust_ring` | 4x4 of 128x128 (512x512) | 16 @ 24 fps = 0.67s | BLEND | tint (sand) | center | 1.9 | 1.0 MB |
| `slash` | 4x4 of 128x128 (512x512) | 14 @ 30 fps = 0.47s | ADD | tint (orb) | center | 1.5 | 1.0 MB |
| `slash_cross` | 4x4 of 128x128 (512x512) | 16 @ 30 fps = 0.53s | ADD | tint (orb) | center | 1.5 | 1.0 MB |
| `shield_break` | 4x4 of 128x128 (512x512) | 16 @ 24 fps = 0.67s | ADD | tint (holy) | center | 1.3 | 1.0 MB |
| `shield_form` | 4x4 of 128x128 (512x512) | 16 @ 24 fps = 0.67s, **hold** | ADD | tint (holy) | center | 1.3 | 1.0 MB |
| `fire_loop` | 8x4 of 128x128 (1024x512) | 24 @ 24 fps, **loop** | ADD | pre-coloured | ground | 1.2 | 2.1 MB |
| `glow_loop` | 4x4 of 128x128 (512x512) | 16 @ 16 fps, **loop** | ADD | tint (arcane) | center | 1.4 | 1.0 MB |
| `ember_rise` | 4x4 of 128x128 (512x512) | 16 @ 16 fps, **loop** | ADD | pre-coloured | ground | 1.2 | 1.0 MB |
| `sparkle_trail` | 8x2 of 64x64 (512x128) | 16 @ 30 fps = 0.53s | ADD | tint (arcane) | center | 0.35 | 0.3 MB |
| `card_dissolve` | 8x2 of 64x**128** (512x256) | 16 @ 16 fps = 1.00s | **MASK** | white | over the card | 1 card | 0.5 MB |
| `card_dissolve_edge` | 8x2 of 128x**256** (1024x512) | 16 @ 16 fps = 1.00s | BLEND | pre-coloured | over the card | 1 card | 2.1 MB |
| `secret_burst` | 4x4 of 128x128 (512x512) | 16 @ 24 fps = 0.67s | ADD | tint (arcane) | center | 1.2 | 1.0 MB |

What each one does, frame by frame:

- **explosion** -- a gathering white point (anticipation), a star-flash, a
  fireball of billowing puffs (white-yellow cores, orange-red folds) that
  cools from the outside in to dark rolling smoke and climbs; a shock ring;
  sparks on ballistic arcs with drag and gravity; the smoke goes wispy at its
  edges and is eaten inward until nothing is left. **impact_fire** is the
  same machine, smaller and quicker, less smoke.
- **impact_generic** -- a pinpoint flare and four-point star, speed-line
  shards racing out (long while fast, shortening as they slow), a crisp shock
  ring with a soft wake, sparks. **impact_heavy** adds a second slower ring
  and tumbling debris chips.
- **frost_shatter** -- a jagged cluster of two-faceted ice spikes erupts
  (overshoot, settle), creaks (cracks run up the spikes), flashes white and
  breaks into spinning shards (obliquely cut, so they read as shards not
  slices) in a puff of frost mist. **freeze_form** -- frost creeps over the
  minion's oval from its rim inward with a jagged crystalline front, ice
  spikes bristle unevenly round the edge, a gloss sweeps across; the inside
  stays translucent so the minion shows through; the last frame holds.
- **holy_burst** -- a point swells into a sun: long and short tapered rays
  bloom and turn slowly, a halo ring, glints twinkling along the rays; fades
  from the rim in. **heal_rise** -- a ring of light at the feet, motes
  spiralling up round a soft column with curved comet tails, twinkling as
  they pass in front.
- **shadow_burst** -- long smoky tendrils curl in from the edge (slow, then
  quickening), knot at the centre, a violet flash, then dark billows lit
  violet at their rims, spitting motes, thinning away.
- **arcane_burst** -- a rune circle with ticks and two counter-turning squares
  bloom out, eight sparkles flung along the compass, glitter.
- **lightning_strike** -- tall frames, the bolt strikes down from the top to
  a point 10% above the frame's bottom: a faint stepped leader (2 frames),
  then four strikes down one channel, **each with its own forks** (frames 3,
  5, 7, 10), flickering dim between, a ground flash and ring, sparks.
- **nature_bloom** -- petals unfurl at the centre and are thrown off, then
  shaded leaves (midrib, rim) swirl outward on a turning spiral, tumbling,
  with pollen.
- **smoke_puff** -- particle smoke: ~30 billows spawned in a quick burst,
  thrown out and slowing, swelling, drifting up, each thinning on its own
  clock. **poison_puff** -- the same, smaller, with bubbles that swell and
  pop. **dust_ring** -- a ring of dust billows racing out along the ground
  and slowing, grit skittering ahead.
- **slash** -- one fast curved blade arc (the arc's middle passes through the
  frame centre), a sharp leading edge and a crescent trail, sparks flung off.
  **slash_cross** -- a second stroke a beat later turned 90 degrees, an X,
  a flash where they cross.
- **shield_break** -- the bubble flashes and cracks; every hex facet splits in
  two and the shards fly out spinning and glinting; rim pieces, a ring.
  **shield_form** -- facets fly in and land, the rim closes, a flash, the
  bubble settles; the last frame holds.
- **fire_loop** -- flames licking up from the bottom of the frame (noise
  periodic in height and time: the last frame runs into the first).
  **glow_loop** -- a breathing ring with wisps flowing out through it.
  **ember_rise** -- embers drifting up, swaying, cooling, winking out.
- **sparkle_trail** -- one twinkle (pop, turn, dim, a second flicker, gone) to
  spawn every few px along a projectile's path.
- **card_dissolve** + **card_dissolve_edge** -- a card burning away from its
  bottom edge up along one noisy front. The mask is what remains of the
  card; the edge sheet is the burning rim (char band, white-hot line, flames
  licking up, embers) to draw over it. Both use the same burn front.
- **secret_burst** -- the "?" sigil in its rune ring glows up, cracks,
  flashes and shatters, pieces spinning out as the ring bursts.

## Where each should go

Today's drawing is in `Client/UI/Board.lua` (`Board:SpellEffect`, the
`stage` handles, `stage:AbilityBurst`, `Board:BurnCard`), cued by
`Client/FX/Choreography.lua` and `Director.lua`, chosen by
`Client/FX/SpellFX.lua`. Suggested mapping -- **layer** the sheet at the
moment the existing code fires its burst; keep the existing projectile motion.

### Spells (`SpellFX` kind x school, at the impact / on each target)

| Kind | fire | frost | arcane | holy | shadow | nature | lightning | orb (physical) |
|---|---|---|---|---|---|---|---|---|
| bolt | `explosion` if `heavy`/`big` (Fireball, Pyroblast, Lava Burst), else `impact_fire` (Fireblast, Soulfire) | `frost_shatter` (Frostbolt, Ice Lance) | `arcane_burst` (Moonfire, Arcane Shot) | `holy_burst` small, or `impact_generic` holy | `shadow_burst` (Shadow Bolt, Mind Blast) | `impact_generic` nature (Wrath, Kill Command) | -- | `impact_generic`; `impact_heavy` if heavy |
| missiles | `impact_fire` each | -- | `impact_generic` arcane each, `sparkle_trail` behind | `impact_generic` holy each | `impact_generic` shadow | -- | -- | `impact_generic` |
| beam | | | | | | | `lightning_strike` on each target (forks: one per target) | |
| fan / sweep | `impact_fire` | | | | `slash` shadow | `slash` nature (Swipe) | | `slash` per target (Cleave, Blade Flurry), `impact_generic` |
| slash | | | | | `slash` shadow | `slash` nature | | `slash`; `slash_cross` if `count` 2 (Eviscerate) or heavy; add `impact_heavy` when heavy |
| rain | `impact_fire` each, `explosion` once mid-board if heavy (Flamestrike) | `frost_shatter` each (Blizzard) | `arcane_burst` each (Starfall) | `holy_burst` mid-board (Consecration) | | `poison_puff` each (Poison Seeds) | `lightning_strike` each (Lightning Storm) | |
| nova | `impact_fire` each (Hellfire, Flare) | `freeze_form` on each frozen minion (Frost Nova) | `arcane_burst` each (Arcane Explosion) | `holy_burst` at the caster, `heal_rise` on friends healed (Holy Nova) | `shadow_burst` each (Twisting Nether) | `nature_bloom` | | `impact_generic` each (Whirlwind, Brawl) |
| bloom | | | | `heal_rise` holy | | `heal_rise` nature | | |
| glow | one cycle of `glow_loop` in the school's tint + a few `sparkle_trail` | | | | | | | |
| swirl | | | `arcane_burst` then `smoke_puff` (Polymorph) | | `shadow_burst` (Mind Control, Sap, Shadowstep) | `nature_bloom` then `smoke_puff` (Hex) | | |
| shield | `shield_form` in the school's tint (Power Word: Shield, Hand of Protection, Armor Up!, Shield Block) |
| secret | the existing sigil when set; `secret_burst` in `SECRET_SCHOOL`'s tint when a Secret is **revealed** |
| summon | `smoke_puff` tinted to the school, then `dust_ring` as each minion lands |

Projectile trails: spawn `sparkle_trail` (arcane, holy, frost tints) or keep
the existing ember particles for fire; `ember_rise` is for a burning state.

### Board events

| Event (today's code) | Sheet |
|---|---|
| Minion lands (`Particles "summon_dust"`, Choreography; `W.Burst "summon_dust"`, Board) | `dust_ring`, centred on the minion |
| Minion dies (Choreography's death beat, `minion_death` sound) | `smoke_puff` (default warm grey); tinted shadow for Twisting Nether-style deaths |
| Attack lands (`Particles "hit_spark"`) | `impact_generic`; `impact_heavy` for big hits (e.g. >= 5 damage) |
| Divine Shield lost (`st.divineShield` true -> false, Widgets' `w.shield`) | `shield_break` (holy tint), then hide `w.shield` |
| Divine Shield gained | `shield_form`, then show the static `inplay_minion_divine_shield` |
| Frozen (`Director` "freeze" beat, `st.frozen`) | `freeze_form` (holds its last frame); then the static `inplay_minion_frozen` overlay |
| Hero dies (`Board:ShatterHero`) | `explosion` + `impact_heavy` on the portrait |
| Card burned / overdraw (`Board:BurnCard`), a spell card consumed when cast | `card_dissolve` as the card's mask + `card_dissolve_edge` over it |
| `AbilityBurst` "deathrattle" / "discard" | `impact_fire` or `ember_rise` one cycle |
| `AbilityBurst` "heal" / "buff" | `heal_rise` / one `glow_loop` cycle |
| `AbilityBurst` "silence" / "transform" | `arcane_burst` (+ `smoke_puff` for transform) |
| `AbilityBurst` "destroy" | `smoke_puff` + `impact_heavy` |
| `AbilityBurst` "armor" / "weapon" | `impact_generic` |
| `AbilityBurst` "immune" | `shield_form` gold, not held |
| `AbilityBurst` "secret" | `secret_burst` |
| Enraged / on-fire states, a burning hero | `fire_loop` (+ `ember_rise`) for as long as it lasts |

## Playing one (for the next agent)

```lua
local FB = ns.Flipbook
local s = FB.SHEETS.explosion
tex:SetTexture(s.file)
tex:SetBlendMode(s.additive and "ADD" or "BLEND")
if s.tintable then tex:SetVertexColor(unpack(tint or s.tint)) else tex:SetVertexColor(1, 1, 1) end
local w, h = FB.Size("explosion", L.minionW)
tex:SetSize(w, h)
-- each OnUpdate:
local f = FB.Frame("explosion", now - started, speed)    -- nil: finished
if f then tex:SetTexCoord(FB.TexCoords("explosion", f)) else tex:Hide() --[[ back to the pool ]] end
```

- **Clock.** `Frame(name, elapsed, speed)` -> 1..frames; nil before the start
  and after a one-shot ends. `loop` sheets wrap; `hold` sheets (`freeze_form`,
  `shield_form`) stay on their last frame. `speed` 1.5 plays it 1.5x as fast
  (use it to fit an effect to a beat rather than re-timing the art).
  `Duration(name)` is one play at speed 1.
- **Texcoords** are inset half a texel, so neighbouring frames never bleed.
  Every frame also keeps a transparent 2 px border with a 6 px fade (except
  the card mask), so nothing is ever cut off at the cell edge.
- **Blend.** `additive` -> `"ADD"` (light: rgb x alpha is added); otherwise
  `"BLEND"` (smoke, ice, dust: matter that can darken). Transparent pixels
  carry the colour of their visible neighbours (bled), so bilinear filtering
  and scaling never draw a dark fringe.
- **Tint.** Tintable sheets are white or neutral grey; `SetVertexColor` with
  the school colour (`SpellFX.COLOURS[school]`) or the sheet's `tint`.
  Pre-coloured sheets (`explosion`, `impact_fire`, `frost_shatter`,
  `freeze_form`, `shadow_burst`, `fire_loop`, `ember_rise`,
  `card_dissolve_edge`) are drawn white. A tinted additive effect cannot be
  whiter than its tint; for a white-hot core, draw the same frame a second
  time at ~0.6x size with a pale tint (`lerp(tint, white, 0.7)`).
- **Size.** `suggestedSize` is the width in minion widths (`Flipbook.Size`);
  height follows the frame's aspect (lightning is 1:2). Scale freely -- the
  explosion at 2.4 minions is meant to overlap its neighbours.
- **Anchor.** `"center"`: the frame's centre on the target's centre.
  `"ground"`: the target's base sits **~12% of the frame's height above its
  bottom edge** (heal ring 15%, fire roots 11%, lightning's strike point
  10.5%): `SetPoint("BOTTOM", target, "BOTTOM", 0, -0.12 * h)`.
  `dust_ring` is top-down: centre it on the minion (the board is seen from
  above); squash it vertically (e.g. 1 : 0.8) if a ground-plane feel is
  wanted.
- **Variety.** Mirror by swapping left and right texcoords (`r, l, t, b`):
  the slash becomes the other diagonal, a fire loop or explosion becomes a
  different-looking instance. Avoid `SetRotation` together with custom
  texcoords; use the 8-argument `SetTexCoord` for 90-degree turns.
- **Lightning** strikes down onto its target from above the frame; for a
  hero-to-target bolt keep the existing `beam` streaks and add the strike at
  the target.
- **card_dissolve** is a mask animation: a MaskTexture on the card's art and
  frame textures, `SetTexture(s.file)`. If the client's MaskTexture does not
  take texcoords, size the mask to the whole sheet (`cols x cardW` by
  `rows x cardH`) and offset it each frame so the current cell lies on the
  card (`Flipbook.Cell` gives column and row; `SetPoint("TOPLEFT", card,
  "TOPLEFT", -col * cardW, row * cardH)`) -- only the part over the card
  matters. Draw `card_dissolve_edge` over the card's rect (BLEND, white) on
  the same clock; it is drawn at 2x the mask's resolution because it carries
  the detail. Both are stretched to the card's 0.7 aspect (their noise was
  generated in card space, so it is undistorted there).
- **Light boards.** The playfield is light sand; ADD effects wash toward white
  there (see the light-board half of each preview). For the important beats
  layer a BLEND sheet under the ADD one (an `impact_fire` under a holy burst,
  a `smoke_puff` under an `impact_heavy`) or draw the ADD sheet twice.
- **Layers.** Spell sheets belong on `Board.spellLayer` (`SPELL_LEVEL`, above
  the portraits); minion-state sheets (`fire_loop`, `freeze_form`,
  `shield_*`) on the minion widget's own OVERLAY layer.
- Pool the textures; one `SetTexCoord` per frame is the only per-frame cost.

## Regenerating

```
python tools/build_fx_sheets.py                 # every sheet (~1 min, parallel)
python tools/build_fx_sheets.py explosion slash # just these (names or prefixes)
python tools/build_fx_sheets.py --no-preview
```

Run it with the Pillow + numpy Python (memory: tooling quirks). Everything is
seeded from the sheet's name, so a rebuild is byte-identical. It writes the
TGAs, `tools/fx-sheets-preview/<name>.png` (every frame labelled, on a dark
board and on a light one) and `<name>.gif` (animated at its fps, at its
preview tints on the dark board plus one on the light board), and rewrites
the block between `BEGIN GENERATED SHEETS` / `END GENERATED SHEETS` in
`Client/FX/Flipbook.lua` from its `SPECS` table. It also prints warnings:
alpha at a cell border, a frame-to-frame jump much larger than the median
(the flash frames of explosions, impacts and shield_form are meant to jump),
a one-shot that does not fade out, and each loop's seam against its median
step (all three loops close at 0.95-1.07x).

How a frame is made: rendered at 2x as straight colour + alpha in frame
units, shapes as signed-distance fields with analytic anti-aliasing, smoke
as sphere-packed billows with a soft z-buffer and wrap lighting plus
domain-noise erosion, fire as periodic 3-D gradient noise through a
temperature ramp; then downsampled premultiplied with LANCZOS, border-faded,
colour-bled, and dithered by half an LSB before 8-bit rounding.

## Packaging

The release packager (`tools/package_release.py`) needs nothing new: the
sheets are not card art (lower-case `fx-` names), so they convert to PNG;
`Flipbook.lua` names them as full `Interface\\AddOns\\...\\Art\\*.tga`
strings, which `rewrite_lua` maps to the `.png` and `check()` verifies exist;
the `fx-*.png` family check covers them; nothing here is in `PRUNE`. Checked
by running the packager's own `convert`, `rewrite_lua`, path regex and
`luajit -bl` over the 26 sheets and `Flipbook.lua` in a scratch stage: all
26 paths rewritten and found, Lua parses, 6.7 MB of PNG.

## Files

- `tools/build_fx_sheets.py` -- the generator (and the registry's source)
- `Art/fx-sheet-*.tga` -- 26 sheets
- `Client/FX/Flipbook.lua` -- registry + `Frame`, `TexCoords`, `Cell`,
  `Duration`, `Size`, `Names`; in the .toc and `tests/harness.lua` after
  `FX\Timeline.lua`
- `tests/test_flipbook.lua` -- files exist at their grid's size, power-of-two,
  path form, the clock, speed, texcoords inside their cells
- `tools/fx-sheets-preview/` -- contact sheets and GIFs (development only;
  outside the addon folder)
