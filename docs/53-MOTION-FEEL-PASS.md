# 53 — Motion feel pass (pass 1 of 3)

The verdict this answers: *"our animation suite is nothing like the real game."*
Pass 1 makes what already exists move like Hearthstone — **weight and timing only,
no new art**. Pass 2 (animated sprite sheets, `Client/FX/Flipbook.lua`) and pass 3
wire in new media on top of this.

The grammar every sequence now follows, from how Hearthstone moves:

1. **Anticipation** — a lift, a draw-back, a card held up.
2. **A fast, committed action** — accelerating *into* the target (ease-in), never a linear slide.
3. **A hard impact** — hit-stop: both sides freeze for a few frames, longer for a bigger blow.
4. **A settle** — an overshoot that springs home (back / spring easing).

## How to review it in game

* `/fh fx` — plays every scene below in turn on a throwaway practice table (~45 s).
* `/fh fx <name>` — one scene, again and again while tuning. `/fh fx list` names them, `/fh fx stop` stops.
* Scenes: `attack kill trade face enemy play1 play8 foeplay bolt face_spell aoe heal draw summon buff shield deathrattle secret`.

Each scene is a sandbox game with exactly the board it needs and **one real action**
played through the real engine, Director and `Main:Animated` — so it is exactly what a
match shows, not an imitation. It refuses to run over a match that is still being played.

## Tuning

Every number is in **one table at the top of `Client/FX/Choreography.lua`: `Choreography.FEEL`**,
each with a comment. Times are seconds at 1× (the opponent's actions run up to 1.4×, yours
up to 2.5× — the hit-stop and the board's own projectiles/splats scale with it); distances
are pixels on a 720-high table (scaled to the window); shake is the table's jitter in pixels.

| Your note | Change |
|---|---|
| "lunge too slow" | `ATTACK_LUNGE_TIME` down (0.11) or `ATTACK_LUNGE_EASE = "quintIn"` |
| "too much shake" | `SHAKE_MAX` (6.5), `SHAKE_MIN` (1.4), `DEATH_SHAKE` (2.5), `PLAY_THUMP_PER_COST` (0.6) |
| "hits feel floaty" | `HITSTOP_MIN` / `HITSTOP_PER_DAMAGE` / `HITSTOP_KILL` up |
| "the slam is weak" | `PLAY_HOVER_SCALE` (1.32) up, `PLAY_SLAM_TIME` (0.08) down, `PLAY_SQUASH` (0.10) up |
| "deaths too slow" | `DEATH_BREAK_TIME` (0.34), `DEATH_FLASH_TIME` (0.10) |
| "numbers pop too much" | `SPLAT_OVERSHOOT` (2.2), `SPLAT_POP_FROM` (0.35) |
| "AoE too staggered" | `AREA_STAGGER` (0.06) |
| "glow breathing distracting" | `GLOW_BREATH_DEPTH` (0.28) → 0 |

## What changed, per sequence

| Sequence | What changed | Constants that tune it | What to look for in game |
|---|---|---|---|
| **Attack** (`Cho.Attack`) | Attacker is raised above the table and lifts (scales to 1.12) for 0.12 s, draws back 12 % of the distance, then lunges **accelerating** (cubic-in) along a slight sideways bow. On contact: **hit-stop** (both frozen, the defender flashes white), table shake **scaled to damage** (none for 1, full at 8+) plus a directional **kick along the blow**. The defender is knocked back away from the blow and **springs home**; the attacker settles home with a small overshoot and is lowered. Impact at 0.25 s (was 0.21). | `ATTACK_LIFT_*`, `ATTACK_PULL*`, `ATTACK_LUNGE_TIME/EASE`, `ATTACK_REACH`, `ATTACK_ARC`, `ATTACK_RETURN_*`, `HITSTOP_*`, `SHAKE_*`, `KICK_PER_SHAKE`, `RECOIL_*`, `STRUCK_FLASH` | `/fh fx attack`, `enemy`. The lift before the lunge; the freeze on contact (a 6-damage Ogre should *stop* for a beat); the defender jolting away and bouncing back; 1-damage pokes leaving the table still. |
| **Hero / weapon attacks** | Same grammar (the hero portrait lifts, lunges, freezes, settles). | as Attack | `/fh fx face` |
| **Killing blow** | Hit-stop +0.05 s, extra shake, heavier sound. The victim stays knocked back and breaks there. | `HITSTOP_KILL`, `SHAKE_KILL` | `/fh fx kill` |
| **Deaths** (`deathBeat`, used by attacks, spells, hero powers, area effects, "destroy") | Not a fade and no longer a puff-up: a short white flash with a shudder, then it **goes grey**, sinks into the table, shrinks to 78 % and fades, with a puff of table dust (`fx-dust`) and the existing shards. Spells, hero powers and area effects that kill now break their victims too (they used to simply vanish at the redraw). Neighbours slide together with an eased (cubic-out) reflow once the action ends. A deathrattle's beat waits until the minion has visibly broken. | `DEATH_*`, `REFLOW_TIME` | `/fh fx kill`, `trade`, `bolt`, `aoe`, `deathrattle` |
| **Damage / heal numbers** (`Board:ShowHit`) | Pop in from 35 % with a back-out overshoot, hold ~0.85 s, fade; drift up 10 px. Bigger hits are bigger splats (+6 %/point, max +55 %). Splats landing on each other are pushed apart (stacked upward). The health number changes *when its splat lands*. | `SPLAT_*` | Every hit. Two numbers on one minion stay readable. |
| **Playing a minion** (`Cho.PlayMinion`) | Lifted out of the hand, flies leaning **into its direction of travel** (cubic in-out), growing to 1.32× over the board; neighbours finish parting *before* it lands; hangs a beat, then **slams** (accelerating 0.08 s drop) while turning into the minion, lands with a **squash-and-stretch**, a dust ring and a table thump **scaled by mana cost** (a 1-drop taps, an 8-drop thuds). Legendaries are held higher, squash harder, thump harder and throw a gold shock ring. | `PLAY_*` | `/fh fx play1` vs `play8`; `foeplay` (the opponent's card is still held up 1.3 s first). |
| **Casting a spell** (`Cho.PlaySpell`) | Your card rises to the casting point at the left of the table and is shown there for a beat (the opponent's showcase hold is unchanged); then it **dissolves toward its target** — a flick that shrinks and burns gold — and the effect leaves partway through. Projectiles **accelerate** (ease-in) and leave a short wake of fading copies of themselves (pooled, ≤ 6 each). What is hit is knocked back, **held for a hit-stop**, and springs home. A countered spell greys and shudders as it fizzles. | `SPELL_*`, `PROJECTILE_EASE`, `TRAIL_*`, `JOLT_*` | `/fh fx bolt`, `face_spell` |
| **Area spells** | Each target's flash and number **ripple left to right** with a tight stagger instead of landing all at once; victims break on their own beat. | `AREA_STAGGER` | `/fh fx aoe` |
| **Draws** (`Board:AnimateDraw`) | The card arcs out of the deck (cubic in-out), face down, and **turns face up** 40 % of the way; the opponent's arcs the other way. Fatigue knocks the hero back as well as speaking. | (draw time unchanged) | `/fh fx draw` |
| **Summons / tokens** | A minion that was not on the table **pops in** from 55 % with an overshoot out of a dust puff (never the one that just landed). | `POP_IN_*` | `/fh fx summon`, `deathrattle` |
| **Buffs / damaged stats** | A changed attack or health number **punches** (swells and settles), tinted green when it went up and red when it went down; a buff also shimmers upward. | `STAT_PUNCH*` | `/fh fx buff`, any hit that leaves a minion alive |
| **Divine Shield / Taunt / Freeze / Silence** | Shield break: a gold ring bursting off the minion. Gaining Taunt: a small swell. Freeze and Silence: a ring of frost / arcane **closing in** on the minion, then a flash. | — | `/fh fx shield`, `face_spell` (freeze) |
| **Turn change** | "YOUR TURN" **sweeps in** from the left with an overshoot, holds, sweeps out right as it fades. Your full mana crystals **refill one after another** with a pop. | `BANNER_*`, `CRYSTAL_*` | Start of each of your turns |
| **Idle** | Playable cards' and ready minions' glows breathe (deeper than before). | `GLOW_BREATH_*` | Your turn, hands off |
| **Secret reveal** | Unchanged motion (it already had an overshoot); the action around it uses the new beats, and the Director now *asks* the choreography where an attack's blow has settled, so a Secret's answer can never land on top of a retuned lunge. | — | `/fh fx secret` |

## Under the hood

* **Easing** (`Client/FX/Timeline.lua`): added `quartIn/Out`, `quintIn/Out/InOut`, `sineInOut`,
  `expoOut`, `backInOut`, `springOut`; `Timeline.Ease({ "backOut", 1.2 })` binds parameters once at
  build time. Every match tween was audited: none of the match sequences moves linearly any more
  (the only `linear` tracks left are clocks: the rope, the hit-stop's freeze, rotation sweeps).
* **One write per actor per frame**: `Timeline:Post(fn)` runs after every track each tick; the
  choreographies' `rig` gathers every track's offset/scale/turn and hands them to the new handle
  method `Pose(x, y, scale, rot, scaleY)` once — a card's layout is expensive, and three writes a
  frame used to be three layouts. A post-step is not a track, so a Secret's `InsertGap` cannot leave
  it behind. Wrapped handles cache their method closures (they used to allocate one per call).
* **The clock**: everything is driven by the timeline's clock. The board's own motion (projectiles,
  their wakes, splats, knock-backs, pop-ins) runs at the presentation's speed (`Board.fxSpeed`, set by
  `Main:RunPlans`), so a sped-up Fireball still lands on the beat its numbers do and hit-stop scales
  with the multiplier. Pacing constants (`AI_STEP_*`, `FX_COMFORT`, `FX_MAX_SPEED`,
  `FOE_FX_MAX_SPEED`) are untouched.
* **Robustness**: every pose is bound to the widget's generation (a layout reissuing a widget turns
  every later write into a no-op); each layout puts every board minion back to scale 1, full colour
  and its own frame level, and stops any knock-back, pop-in or punch on it. A countered spell's grey
  is cleared on the next play. Locks are taken and released only through the existing paths
  (`Main:Animated`, `PresentRemote`), the reel included.
* **Performance**: no per-frame tables in the new hot paths (scratch rects, in-place tween list,
  pooled wake sprites and jolt/pop/punch records), a 96-sprite cap that only ever refuses decoration,
  stat punches re-lay digits only when the swell moves a visible step.
* **Layering**: the attacker is raised above the minions and hero portraits (just under the spell
  layer, so its own impact sparks land on top); wakes draw under their projectile; glows, flashes and
  sprites are additive as before; spell effects stay above the portraits (the docs/18 fix).
* **Determinism**: nothing touches the engine's RNG or state; the reel's sandboxes have their own seed.

## Not done in this pass, and why

* **Hover lift easing** — tried, reverted: an existing, deliberate contract says the hover must never
  lag the pointer (`tests/test_presentation.lua`, "hovering does not tear the hand down").
* **Targeting arrow with a springy head** — the arrow is drawn by `W.ApplyArrow` every frame from the
  pointer; a spring needs a velocity model there. Left for pass 2 with the flipbook work.
* **Stealth fade** — Stealth already has its own state art; a fade-in/out needs a per-widget alpha
  animation that fights `SetLiveStats`' alpha. Left as is.
* **The weapon portrait swinging** — a frame cannot rotate in this API, and the hero's lunge carries
  the swing; a weapon flourish wants a sprite sheet (pass 2).

## Tests

`tests/test_motion.lua` (24 suites): the easing library; the post-step; an attack's beats in order
(anticipation → strike → hit-stop → recoil → settle); the lunge accelerating and bowing; both
combatants frozen in the hit-stop; hit-stop/shake/recoil scaling with damage and kills; the speed
multiplier scaling the hit-stop; deaths breaking (flash → grey → sink → dust, never swelling); a
cancelled attack; the minion's lift → lean → hang → slam → squash and the cost-scaled thump; the spell
flick; spell/area deaths; the pacing budget; the Director's damage/cost/legendary/target-died plans and
deathrattle timing; every reel scene being a legal action through the real engine; and, through the
frame stub, that every sequence unlocks the board and leaves no sprite, splat, knock-back, grey,
scale or raised frame level behind — including a minion that dies while the board redraws under it —
plus splats, ripples, wakes, pop-ins, punches, shield breaks, the banner sweep, the crystal refill
and `/fh fx` itself.

Changed: `tests/test_ui.lua` — two tests pinned the old impact time (0.21 s) and the old landing
length; they now read `Choreography.AttackBeats().impact` and `PlayBeats().settled`.
