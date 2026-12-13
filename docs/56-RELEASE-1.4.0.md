# Forever Hearthstone 1.4.0

Matches you can follow: animations with weight, Secrets that visibly trigger,
and an opponent who takes their time. Plus a fix for a flood of Lua errors,
craftable Naxxramas cards, and a Knock that tells you the truth.

**Both players need 1.4.0 to duel each other.** See "Duelling other versions".

## Fixes

- **The Lua error on kills is gone.** Killing a creature could raise
  `Drops.lua:69: attempted to index a table that cannot be indexed with secret
  keys`, sometimes thousands of times in a session. The game can now hide a
  creature's details from addons anywhere in the world, not only in dungeons,
  and one of those reads slipped past the guard. That read is fixed, and so
  are about forty others of the same kind across kills, bosses, level-ups,
  challenges and the Social menu. A hidden value now counts as "unknown"
  rather than breaking.
- **Secrets no longer look like they do nothing.** They always worked, but
  nothing on screen showed one going off: the "?" simply vanished. See
  "Animations" below.

## Animations

- **Secrets are revealed.** When a Secret triggers, both players see its card
  turn face up beside its owner's hero, with a sound, and then its effect. It
  appears where it does in Hearthstone: after your spell card is shown and
  before it fizzles (Counterspell), as an attacker commits and before the blow
  lands (Explosive Trap, Freezing Trap, Snake Trap, Misdirection), after a
  minion lands (Mirror Entity, Snipe, Repentance), after a death (Redemption,
  Duplicate, Avenge). The reveal is also written to the history bar.
- **The opponent's turn is slower and readable.** The practice opponent pauses
  about a second between actions instead of half, and before its first move
  and before ending its turn. The card your opponent plays is held up, face
  up, for a little over a second. Long chains of opponent actions speed up far
  less than they used to (at most 1.4 times, was 2.5 times). Your own actions
  keep their speed.
- **Motion has weight.** Attackers lift, pull back and lunge; both freeze for
  an instant on contact, longer for big hits and kills; the table shakes in
  proportion. Minions slam down with a thump scaled to their cost. Damage
  numbers pop. Minions that die break apart rather than fade, including those
  killed by spells. Drawn cards arc and flip, tokens pop in, changed stats
  flash green or red.
- **New effects.** Twenty-five animated effects replace the flat ones:
  explosions, frost shattering, lightning from above, holy light, shadow,
  slashes, shields forming and breaking, dust and smoke.
- **Signature cards.** 115 cards have a presentation of their own. Among them:
  Pyroblast, Flamestrike, Twisting Nether, Brawl, Mind Control, Lord Jaraxxus
  (who now rises into your hero frame), Ragnaros's end-of-turn fireball,
  Deathwing, Doomsayer, Dr. Boom, Sylvanas, Knife Juggler.
- **Things that used to happen silently now show:** damage and healing from
  spells and Secrets, destroy effects, armor, fatigue, discards (the discarded
  card is shown burning), Freeze, returning to hand, Mind Control, weapon and
  mana changes.
- `/fh fx` plays a reel of the animations on a practice board, `/fh fx sig`
  the signature cards, and `/fh fx <card name>` one of them.

## Social

- **Knock tells you what happened.** It says "Knocking for X...", then
  "X heard your knock." when their addon answers. If they cannot be reached it
  says so, once, instead of the game's "No player named..." line.
- **Whisper.** Beside Knock, a Whisper button opens your chat box with
  "Hey! Want to duel in Hearthstone?" ready to send to that player. Nothing is
  sent until you press Enter.
- **Same faction only.** Players of the other faction are no longer shown
  under Players Nearby, and cannot be knocked, whispered or duelled, on any
  path: `/fh duel`, the right-click menu, Social, rematches and incoming
  challenges.
- **Layers.** A player whose layer of the zone is not confirmed is still
  listed, marked "may be on another layer", and can be knocked or whispered.
  Duel needs you to be able to see them. The old `~` mark is gone. A layer is
  confirmed for about three minutes at a time and forgotten when you join or
  leave a group or change zone.
- **Players who log off** leave the list after about two missed
  announcements, rather than a fixed 200 seconds.
- `/fh nearby` reports more: how many players are unconfirmed, unreachable or
  left out as the other faction, and what "working" is based on.
  `/fh nearby selftest` checks detection and whispering with one player.

## Collection

- **Naxxramas cards can be crafted** and disenchanted at the usual prices:
  40 / 100 / 400 / 1600 dust to craft, 5 / 20 / 100 / 400 back. Bad luck with
  packs no longer keeps a card out of your deck. Cards granted by levelling
  still cannot be disenchanted.
- A spare Naxxramas card from a pack now gives its rarity's dust; it used to
  give 5 whatever it was.

## Card fixes

Five Secrets were being used up when they could not do anything. They now
stay in play, as in Hearthstone:

- Duplicate, when your hand is full.
- Redemption, when your board is full.
- Mirror Entity and Snipe, when the minion played is already dying.
- Misdirection, when there is no other character to send the attack to.

## Duelling other versions

**Both players need 1.4.0.** The Secret fixes above change how matches
resolve, so 1.4.0 will not start a duel with an older version; the older
player is told to update. Players on older versions still appear under
Players Nearby and on the Guild Ladder.

## Installation

Replace the old ForeverHearthstone addon folder with the folder from
ForeverHearthstone-1.4.0.zip, then restart WoW completely (the new effects are
new files, so `/reload` is not enough). Your rank, collection and decks carry
over unchanged.

## Validation

All 1,527 automated suites pass. New this release: a check that every unit
read in the addon tolerates hidden values, a check that every Secret is
visibly revealed in the right order from both seats, a check that no action
changes the board without something on screen showing it, and a check that
overlapping cards never share a draw level. The rules engine agrees with the
Fireplace reference on all 622 comparison scenarios (27 known differences in
Fireplace itself). Network protocol 11.

Checked in the Forever client: the kill error, practice matches, the animation
reel, crafting, and `/fh nearby selftest`. Not yet checked between two players:
the Knock pop-up and its "heard your knock" reply, and layer confirmation.
