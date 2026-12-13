# 55. Sprite sheets wired in, and signature card effects (passes 2b and 4)

Written 2026-12-13. Builds on docs/53 (motion grammar, `Choreography.FEEL`)
and docs/54 (the 26 sheets, `Client/FX/Flipbook.lua`). **Restart WoW fully**
once: 25 sheets are drawn for the first time (a `/reload` does not load new
art).

## Watch this first (`/fh fx ...`)

`/fh fx sig` plays every signature scene; `/fh fx schools` one per school;
`/fh fx <scene | card id | card name or its start>` one (`/fh fx pyro`,
`/fh fx twisting nether`, `/fh fx CS2_029`); `/fh fx list` groups them.

1. `pyroblast` -- charge-up at the hero, darkened table, huge ball, flash, max shake (1.9 s)
2. `twisting nether` -- darken, vortex, every victim spirals in, shadow burst (2.4 s)
3. `deathwing` -- darken, massive landing, shockwave ripple, then the hand burns (2.1 s)
4. `flamestrike` -- the wall of fire passes each minion as its number lands (1.2 s)
5. `brawl` -- scrum into a dust cloud, the engine's survivor glows gold (1.8 s)
6. `EX1_298_turn` -- Ragnaros' end-of-turn fireball (the turn is now held for it)
7. `doomsayer` -- omen glow, white flash, the board wiped (start of turn, held)
8. `fireball` -- big ball, large explosion, long hit-stop on a survivor (`edge_fireball_face`)
9. `mind control` -- grip, tether, the minion glides to your row
10. `knife juggler` (Unleash + Juggler) and `edge_juggler_storm` (14 beats, the cap)
11. `lightning storm`, `arcane missiles`, `holy nova`, `whirlwind`, `blizzard`
12. `schools` -- the generic mapping every spell without a recipe uses

## What is wired (pass 2b)

**The flipbook stage** (`Client/UI/Board.lua`, "flipbooks (docs/55)"):
`Board:SpawnFlip` / `TickFlips` / `ReleaseFlip` / `ClearFlips` -- pooled
textures on the spell layer; frame from `Flipbook.Frame(age x fxSpeed, rate)`,
texcoords from `Flipbook.Coords` (mirroring = swapped u), size from
`Flipbook.Size` (minion widths), ground anchoring from `Flipbook.Centre`;
blend from the registry (or forced BLEND for a shade); tint from the school.
One-shots release themselves when `Frame` returns nil; every hold and loop
carries a `life`; a sheet with an `owner` widget dies when a layout reissues it;
`EndPresentation` releases holds/loops, tethers and overlays; `ResetMatch` and
`ClearSprites` release everything. Nothing ticks while nothing is up.

**Cap:** `Board.MAX_FLIPS = 28`. Decoration (`secondary`: shades, trails,
second layers) is refused first; a primary takes a decoration's place; with no
decoration left a primary is refused, never forced (the flat sprite stands).

**Fallback:** a sheet missing from the registry spawns nothing; every
generic path keeps its flat sprite (`fx-<school>`) as the glow under the
sheet, so a build without a sheet still draws the old effect. Tested by
removing sheets from the registry.

**Light boards:** all three boards' playfields are light sand (mean luminance
~164). Every key ADD layer is **shaded**: the same frame drawn first in BLEND,
darkened from its tint (`Board.SHADE_DARK` 0.28, `SHADE_ALPHA` 0.5), 8% larger
-- a matching dark silhouette under the light. `Signature.IMPACT` also lists a
BLEND underlay per school where it helps.

### Mapping implemented (`Signature.IMPACT`, `.KIND`, `.EVENT`)

| School | Lands as | Heavy |
|---|---|---|
| fire | impact_fire | explosion |
| frost | frost_shatter | |
| arcane | arcane_burst (+ smoke underlay) | |
| holy | holy_burst small (+ smoke underlay) | |
| shadow | shadow_burst | |
| nature | impact_generic nature (+ poison_puff underlay) | nature_bloom |
| lightning | lightning_strike from above (+ impact_generic) | |
| orb | impact_generic (+ smoke underlay) | impact_heavy |

Kinds: bolt trail -> sparkle_trail (embers for fire, smoke for shadow) and a
fire_loop riding fire bolts; missiles -> impact per missile; slash -> slash /
slash_cross (mirrored for the opponent); fan/sweep -> slash per target (fire:
impact_fire); rain -> school impact per column, explosion mid-board for heavy
fire; nova -> freeze_form (frost), holy_burst at caster (holy), school impact
elsewhere; bloom -> heal_rise; glow -> one glow_loop breath; swirl -> burst +
smoke_puff; shield -> shield_form (held 0.3 s); secret -> secret_burst on
arming; summon -> smoke_puff.

Board events: landing -> dust_ring scaled by cost; death -> smoke_puff under
the break-away; attack -> impact_generic / impact_heavy (>= 5) at the contact,
mirrored by direction (`stage:Strike`); Divine Shield lost -> shield_break,
gained -> shield_form; freeze -> freeze_form held 0.55 s; transform -> pop-in
out of a smoke puff; hero death -> explosion + impact_heavy; card burned ->
card_dissolve_edge; spell cast -> the card burns away under
card_dissolve_edge (`stage:Dissolve`, `FEEL.SPELL_DISSOLVE_TIME`); secret
revealed -> secret_burst at the gem in the class colour; AbilityBurst kinds per
`Signature.EVENT`.

**Sounds** (`Sounds.lua`, existing files only): fx_explosion / fx_heavy
(bigattack), fx_shatter (GlassShatter), fx_armor, fx_slash, fx_mech, fx_fuse,
fx_holy/shadow/nature/arcane (the school underlays); `Board:FXSound` plays a
key once per 70 ms.

**Prefetch:** not at login. The sheets are ~43 MB uncompressed in VRAM; the
match-start prefetch (docs/23, `Board:PrefetchArt`) is the right place, and
`Signature.SheetsFor(cardIds)` lists what a match's cards can draw (the
common events plus each deck's recipes/schools) -- see "skipped" below.

## Signature pass (pass 4)

`Client/FX/Signature.lua` (headless; .toc and harness after SpellFX): 115
recipes, 45 bespoke, the rest parameterised variants. Each is named
building blocks, timed from an anchor (a spell's launch, a landing, a
trigger, a deathrattle, a per-target beat).

**Blocks.** Drawn (`Board.FX_BLOCKS`): burst, projectile, drop, rain,
wallSweep, chargeUp, rippleOut, heavyLand, motes, beam, fan, tether,
crystals. Motion (`Choreography.MOTION`): boardDarken, flashScreen, vortex,
jostle, glide, pulseRow, shake, heroPulse. "multiStrike" is a per-target hit
on re-timed beats (Lightning Storm).

**What happened is read, never re-decided.** `Signature.Shape` (called by the
Director after PlanEffects/PlanTriggers, before PlanSecrets -- so a Secret's
gap still comes first) re-times the action's per-target beats where the
recipe draws them (left-to-right, nearest-first, or a fixed hash of the event
seq for Lightning Storm); claims source-less beats (a destroy, a summon, a
steal) for the recipe whose beat preceded them in the log; marks Twisting
Nether's deaths `absorbed` (the vortex is the death); passes `victims` (the
engine's) to the vortex and the brawl; holds the action's own numbers back
(`uptoSeq`) so a number lands with what draws it; and beats past `MAX_HITS`
are `merged` (number lands, flat flash only). Re-ordered beats present only
their own event (`onlySeq`; `PresentImpact` remembers presented seqs).
The Director now gives every per-target beat its `source` card and `from`
seat (the trigger that fired just before it: the Juggler that threw this
knife), steal beats their old seat, PlayMinion its card and battlecry target,
and a recipe'd trigger whose minion died of it (Doomsayer) still gets its beat.

**Turn triggers are held.** `Main:PresentsAction` holds the board for an
END_TURN while Ragnaros, Doomsayer, Baron Geddon, Ysera or Kel'Thuzad is on
the table (`Signature.HoldsTurn`), so their effects play on the board they
happened to. Everything else about ending a turn is unchanged; no pacing
constant changed.

### Tunables -- `Choreography.SIGNATURE` (beside FEEL)

`BOLT_TIME 0.30, FAST_TIME 0.19, HEAVY_TIME 0.46, CHARGE_TIME 0.62, DROP_TIME
0.24, AREA_START 0.14, AREA_STEP 0.08, MISSILE_STEP 0.13, STRIKE_STEP 0.11,
HIT_LEAD 0.20, MAX_HITS 10, MAX_SPAN 1.05, HITSTOP_BIG 0.14, DARKEN 0.55,
FLASH 0.75, VORTEX_TIME 0.95, JOSTLE_TIME 0.80, GLIDE_TIME 0.45, SHAKE_BIG 9`;
plus `FEEL.SPELL_DISSOLVE_TIME 0.34`. Sizes are in the recipes (multiples of
each sheet's suggested size).

### The table (longest timeline at 1x, own seat)

| Card | Recipe | 1x | Look for |
|---|---|---|---|
| Fireball | bolt, fire_loop riding, embers; explosion 1.5 + impact_heavy; hit-stop 0.14 | 1.15 | the explosion's smoke ball wider than the minion; the target held |
| Pyroblast | darken, chargeUp 0.62, ball 2.1 slow, explosion 2.2, flash, shake 9 | 1.93 | the wind-up at YOUR hero before anything leaves |
| Flamestrike | wallSweep fire_loop, beats left->right on the wall's rhythm | 1.19 | each number as the fire reaches it; empty board still swept |
| Frostbolt | frost bolt, frost_shatter 1.3, freeze_form | 0.55 | the ice setting after the shatter |
| Frost Nova | frost ring out, freeze beats nearest-first | 0.52 | freezes rippling outward |
| Blizzard | falling shards, shatter per hit, freezes staggered | 1.19 | shards before numbers |
| Arcane Missiles | chargeUp, one missile per real hit, 0.13 apart | 0.80 | missiles go where the numbers land |
| Polymorph | motes close in, arcane burst + smoke; sheep pops in | 0.74 | the pop-in at the relayout |
| Arcane Explosion | ring, bursts nearest-first | 0.51 | |
| Hellfire | eruption at caster, ring, wall over both rows, hits nearest-first | 1.18 | heroes hit too |
| Twisting Nether | darken 2.1, vortex, victims spiral in, shadow burst, flash; deathrattles after | 2.44 | no minion breaks at its slot; tokens arrive after |
| Shadow Bolt | smoking bolt, shadow_burst | 0.54 | |
| Lord Jaraxxus | fel flash, shake 7, shadow+explosion+fire at own hero, hero pulse | 1.42 | portrait swaps right after the burst |
| Consecration | holy wall (heal_rise columns), holy bursts left->right | 1.21 | |
| Hammer of Wrath | holy drop from the sky, heavy impact | 0.53 | |
| Blessing of Kings | motes, gold glow + holy burst, numbers punch | 0.59 | |
| Lay on Hands | holy drop, big heal_rise | 0.59 | |
| Tirion | heavy holy landing, shield forming | 0.56 | |
| Holy Nova | holy burst + ring; heals and hits nearest-first | 1.03 | friends heal before enemies are hit |
| Mind Control | grip, motes, burst; steal beat: tether + glide | 1.01 | the minion crosses on the tether, no jump back |
| Shadow Word: Death | shadow drop, heavy impact | 1.11 | |
| Swipe | claw X 2.0 on target, slashes ripple | 0.65 | |
| Savage Roar | roar ring, every friend swells red-orange in turn | 0.90 | |
| Explosive Shot | arrow, explosion, neighbours after | 1.28 | |
| Explosive Trap | explosion per enemy hit inside the reveal | 1.68 | after the card is shown |
| Eviscerate / Assassinate / Execute | slash_cross / slash + shadow / cross + heavy | 0.42-0.95 | mirrored for the opponent |
| Vanish | smoke at hero, smoke per returning minion | 0.61 | |
| Lightning Bolt | beam + strike from above | 0.36 | |
| Lightning Storm | darken 0.3, strikes in a fixed shuffled order | 1.32 | same order every time |
| Hex | motes, nature bloom + smoke; frog pops in | 0.74 | |
| Bloodlust | red pulse + glow along your row | 0.94 | |
| Whirlwind | spinning streak ring, slashes nearest-first | 0.87 | |
| Brawl | dust cloud, jostle, impact; survivor glows; victims break | 1.80 | survivor is the engine's |
| Armor Up! | shield_form on the hero, impact | 0.48 | |
| Ragnaros | heavy fire landing; turn: fireball from him, explosion | 0.56 / 1.15 | face when the board is empty |
| Deathwing | darken, heavy landing, shockwave ripple outward, discards after | 2.07 | empty hand: no burns |
| Alexstrasza | landing, dragon-fire to the hero | 0.56 | |
| Onyxia | landing, whelps pop nearest-first | 0.98 | |
| Sylvanas | deathrattle burst; steal: tether + glide | 0.87 | |
| Dr. Boom / Boom Bot | heavy mech landing, bots pop; bombs lobbed from where it died | 0.70 / 1.01 | |
| Knife Juggler | thrown blade from the Juggler per knife, slash impact | 1.18 | numbers land with knives |
| Doomsayer | omen glow, darken, white flash, shadow+holy per victim | 1.55 | plays before the turn redraws |

Variants (one or two blocks, timings from the table above): Soulfire,
Doomguard, Pit Lord, Avenging Wrath, Equality, Shadow Word: Pain, Holy Smite,
Mind Blast, Circle of Healing, Starfire, Starfall, Moonfire, Wrath, Force of
Nature, Innervate, Kill Command, Multi-Shot, Arcane Shot, Unleash the Hounds,
Deadly Shot, Freezing Trap, Snake Trap, Backstab, Fan of Knives, Blade Flurry,
Sap, Sprint, Forked Lightning, Lava Burst, Feral Spirit, Earth Shock, Totemic
Call, Shield Slam, Mortal Strike, Cleave, Charge, Shield Block, Grommash,
Ysera, Malygos, Nozdormu, Cairne, The Black Knight, Leeroy, Baron Geddon,
Antonidas, Kel'Thuzad, Loatheb, Sneed's, Abomination, Unstable Ghoul,
Explosive Sheep, Wild Pyromancer, Acolyte, Northshire Cleric, Imp-losion,
Lightbomb, Shadowflame, Shieldmaiden, Antique Healbot, Piloted Shredder, Mad
Bomber, Madder Bomber, Bomb Lobber, Flamecannon, Unstable Portal, Crackle,
Muster for Battle, Quartermaster, Goblin Blastmage.

Longest scenes: `edge_fireball_bent` 2.6 s (includes the 1.5 s reveal; never
sped), Twisting Nether 2.44, Deathwing 2.07. 75%+ of scenes are under 1.45 s.

## Storyboards

`luajit tools/fx_storyboard.lua <scene> [frames] [seat] [speed]` (or
`--all-signatures`, `--all`) records the stub stage at N instants;
`python tools/fx_storyboard.py <json>` / `--all` / `--overview out.png a.json
b.json ...` composites the real sheet frames over the board art into
`tools/fx-storyboards/<scene>.png` (git-ignored). Minions are labelled boxes;
the art is stretched, so positions are right relative to each other, not to
the painting.

## Skipped, and why

* **card_dissolve (the MaskTexture half).** A mask cannot reach a card's
  font strings (cost/stats would float on while the art burns), and a mask left
  on a pooled widget would follow it into the next card. The burning edge is
  drawn over a fading card instead. The sheet is pruned from the release
  (`PRUNE`, and its line dropped from the staged `Flipbook.lua`), and
  `Signature.UNUSED` says so; a test checks both lists agree.
* **Hold-while-frozen / burning-state loops (Enrage, buffed weapon).** No
  per-widget persistent state is drawn by the board today; a loop that must
  survive relayouts needs one. freeze_form holds 0.55 s and hands over to the
  static frozen overlay.
* **Sheet prefetch.** `Signature.SheetsFor` exists; wiring it into
  `PrefetchArt` would keep up to ~40 MB of sheets resident per match. Left
  for the owner to decide after seeing whether the first explosion of a
  match blinks.
* **Portrait swap mid-presentation (Jaraxxus).** The portrait is the
  snapshot's; it swaps at the presentation end, right after the burst.
* **Mechwarper hum, Mad Scientist arming** (no visible event to hang it on).
* Rotation: sheets are never rotated (texcoords); tethers/streaks rotate with
  `SetRotation` when the texture has it.

## Feature detection

MaskTexture: not used. `Texture:SetRotation`: guarded (`tex.SetRotation`) for
tethers, as the existing sprites already assume. No AnimationGroups. No Unit
API reads.

## Tests

`tests/test_signature.lua` (15 suites): table validity (cards, blocks, places,
sheets, tints); every block implemented once; every sheet drawn or pruned and
the packager agrees; the generic mapping per school + sound pairing; every
signature and school scene legal through the real engine with no engine
errors; time budget at both seats; edge cases (countered, Spellbender bent
after its reveal, empty board, empty table, face, the engine's Brawl survivor,
empty hand, Nether tokens after, fixed Lightning Storm order, dead Doomsayer's
omen, knives from the Juggler); every scene through the real board at both
seats leaving no sprite/sheet/tether/overlay/pose; darken/vortex/tether/flash/
survivor glow/long hit-stop actually happen; the cap under the worst chain;
fallback with sheets removed; cut-short and reset mid-effect; owner-bound
sheets die with their widget; drawing never calls `math.random`.
`tests/test_flipbook.lua` gains the new helpers.

## The owner's first in-game notes (2026-12-13, build 1.4.0-beta.2)

Each report, what caused it, and the fix. Re-watch: `/fh fx deathwing`,
`soulfire`, `doomguard`, `pit lord`, `twisting nether`, `jaraxxus`,
`edge_fireball_countered`, `edge_fireball_bent`, `snake trap`,
`freezing trap`, `explosive trap`, `edge_mirror_entity`, `unleash`,
`edge_unleash_1`, `edge_unleash_7`, `edge_unleash_room2`,
`edge_onyxia_crowded`, `doomsayer`, `archmage antonidas`.

**1. "Odd Jaina cards" (Deathwing, Soulfire, Doomguard...).** The engine's
`CARD_DISCARDED` log entry carries the discarded card's *entity*, not its id
(`Engine/Bus.lua` fills `cardId` only for burned cards and Secrets). The
discard beat (`Director:PlanEffects`) is positioned on the hero, so its
`cardId` stayed the hero's, and `stage:Discarded` burned a hero card -- a card
widget with Jaina's portrait and no text -- over the table. Real Warlock games
did the same. Fix: the discard beat reads the card from where it went (the
graveyard) and is `false`, never the hero, when it cannot; the "a card came
into the hand" beat carries that card (or nothing, for the opponent's private
card). Nothing is ever drawn as a card unless `Choreography.IsCardId` says it
is one (not a hero, hero power or enchantment); `Board:BurnCard` and
`PreviewToken` refuse anything else. A discard is now public and quick: the
real card rises from the hand it left, face up for both players, is held and
burns away on the presentation's clock (`FEEL.DISCARD_FLY/HOLD/FADE`), side by
side when several go at once, and the beat lasts until it has burned -- so
nothing is left up when the presentation ends. Deathwing's discards start
0.75 s after he lands. (I could not reproduce a card *staying* up headless --
the old burn did finish after 2.35 s -- but the hero card itself is gone, and
the detector below checks no card widget of any kind is left showing.)

**2. Lord Jaraxxus "doesn't take your portrait nicely".** The engine plays him
as a minion and removes him quietly as he becomes the hero; the presentation
just played a minion landing and swapped the portrait at the redraw. Now: the
Director marks the play `becomesHero` (read from the outcome: the minion is not
on the table and its owner's hero is a different card); neighbours part for
him (`PlayDestination`/`Shove` with a gap), he lands, then `heroTakeover`
lifts the landed card into the hero frame while fel shadow curls round the old
hero; at the peak of the explosion and fel flash `Board:SwapHero` puts up the
new portrait (Health 15), INFERNO! and Blood Fury from the resolved snapshot,
each popping. Both seats. No minion is left on the board.

**3. Secrets out of order (Counterspell before the spell; Snake Trap).**
`Director:PlanSecrets` put every interrupting reveal at the very start of the
action (`SPLIT` = 0 for attacks and spells), before the spell card had risen or
the attacker had moved. Now `Director.InterruptPoint(main, event)` puts each
one after the action's opening: SPELL_CAST after the card is up and read (the
opponent's 1.3 s hold *is* that phase), PRE_ATTACK once the attacker has lifted
and committed ~22% into its lunge (`FEEL.ATTACK_COMMIT`), PRE_DAMAGE just
before contact (a spell: as it leaves -- its projectile is the board's own and
cannot pause mid-flight, so Ice Block's shell forms before the ball arrives).
`Timeline:InsertGap` now HOLDS a track that is already moving, so the attacker
freezes mid-lunge while the card is shown, and resumes afterwards; several
interrupts stack in resolution order; a cancelled attack (Freezing Trap,
Vaporize) commits, holds, then is iced and sent home / destroyed; a redirected
one (Misdirection, Noble Sacrifice) commits toward its first target and swings
to the new one. Answering Secrets (Mirror Entity, Snipe, Repentance, Redemption,
Duplicate, Avenge, Eye for an Eye) were already after the action and its
deaths; the matrix now proves it.

**4. Summon clouds don't match what spawns.** The generic `summon` kind drew
`count` clouds (a fixed number per card, at guessed seats past the end of the
row), separate from the minions, which all appeared at once when the board was
redrawn. Now the cast draws only a call at the caster; every summoned minion
appears on its own beat (one per `MINION_SUMMONED`, in engine order), at its
final seat in the board the action leaves, popping out of its own puff
(`stage:Summoned` -> `Board:PreviewToken`), after the minions already there
slide apart once to make room; the redraw does not pop it again. A full board
summons nothing and shows nothing. Onyxia's whelps no longer re-order by
distance (`Signature.Validate` now rejects any recipe that re-orders summons).

**5. The same classes, across every recipe.** Found and fixed: trigger and
deathrattle steps resolved "caster" and "deck" to *your* side even for the
opponent's minion (Antonidas, Acolyte, Northshire, Doomsayer's omen):
`Choreography.OwnedBy` gives them their owner's side. Unleash + Knife Juggler
numbers before the knives were fixed in pass 4 (`uptoSeq`).

### Tests added

`tests/test_signature.lua`: a Secret's gap holds a moving track (and the real
attacker during a reveal); no card widget shows a hero and none is left
standing (every reel scene, both seats, through the board); every summon is
one minion at its final seat (Unleash vs 1, 3, 7 enemies, room for 2, a full
board, Onyxia with 5 down, plus every reel scene); Jaraxxus rises and the
portrait swaps mid-effect (both seats); triggers draw on their own side.
`tests/test_secretreveal.lua`: the three-phase order for every Secret in
`ns.Scripts`, both seats (opening < reveal < effect < resolution, or blow <
reveal for answers); the no-silent-outcome matrix rejects a discard or
conjured-card beat carrying a hero, a hero power or nothing. Mutation-checked:
`InterruptPoint` returning 0 (20 failures), the old non-holding gap (caught),
the hero card id on discards (19 + 1 failures), no summon previews (274),
re-ordered summons (Validate), `OwnedBy` disabled (3).

### "The discard draw height levels aren't right" (build 1.4.0-beta.4)

The screenshot's four overlapping cards (Frostbolt, Wisp, Wisp, Fireball --
"FrWisplt", a Wisp's cost gem over the Frostbolt's corner) were the
**discarded cards**, not the hand: since the first fix they stand side by side
overlapping like a hand, and `Board:BurnCard` gave every burning card the same
frame level (420). A card is one frame whose pieces are draw layers; the client
sorts the regions of frames at the same strata and level together by layer, so
each card's text and numbers landed over its neighbour's frame. The same class
was latent elsewhere: board minions never got a level at all (all at their
parent's + 1, so the vortex, the Brawl scrum and a glide overlapped them at one
level), mulligan cards all sat at 300, and a dragged card kept level 200 after
a cancelled drag until the next layout.

Fix, at the invariant: every card that can overlap another has a level of its
own from one function per stack -- `Board:StackHand` (HAND_LEVEL + index, the
hovered card on top; layout, hover and the end of every drag), `Board:
StackMinion` (each row by index; the attacker's raise returns to it),
`BURN_LEVEL + n` for each burning or discarded card, `PREVIEW_LEVEL + n` for a
minion shown on its summon beat, `MULLIGAN_LEVEL + index` (`Board.LEVELS`).
A discard now leaves its own slot in your hand (found by identity; the
opponent's leaves the middle of theirs), and the cards discarded together
stand in one row at one height, centred over the hand, above it; the hand
closes up when it is next laid out.

The frame stub now gives a new frame its parent's level + 1 and moves children
with their parent, as the client does. Detector (`tests/test_signature.lua`,
"every card has a level of its own"): every reel scene at both seats, in a
fixed shuffled order on one board, sampled every few frames and after each --
no two cards that overlap (and no two in the same stack) share any part of
their level range, the hand is in order left to right with the hovered card on
top, and a widget re-acquired by the layout starts from its own place; plus
burns, discards, a hover and a released drag one by one. Mutation-checked:
all burns at one level (fails), `StackMinion` removed (fails), `StackHand`
removed (fails). Re-watch `/fh fx deathwing`, `soulfire`, `doomguard`,
`twisting nether`, `brawl`, `mind control`.

### "Should probably be left most to the right" (build 1.4.0-beta.5)

The discard row's cards were intact but stacked out of order: cards 2, 4, 6 on
top of 1, 3, 5. Cause: each discarded card took its level from the order it
was discarded (`BURN_LEVEL + burnSeq`) while its place came from alternating
out from the middle (0, +1, -1, +2...) -- two different orders. Fix:
`Board:LayoutDiscardRow` lays the whole row out each time a card joins it, in a
stable order (your cards by the hand slot each left; theirs in the order they
went), and gives each card its level from its INDEX IN THE ROW -- leftmost
lowest, rightmost on top, like a fanned hand (`DISCARD_LEVEL`, a block per
side). The row spreads across the table before it overlaps; when it must,
each card keeps `DISCARD_SHOW` (46%) of its width showing -- its cost gem and
the start of its name -- and a long row shrinks its cards to no less than
`DISCARD_MIN_SCALE`; one centred row at one height, kept on the table.
Detector: in the discard rows and the mulligan, level must rise strictly with x;
Deathwing's six discarded in a shuffled order must come out in hand order, at
one height, overlapping no more than that, on the table. Mutation: levels by
discard sequence again -> fails. Re-watch `/fh fx deathwing`, `doomguard`,
`soulfire`.
