# 48 - Social: players nearby and the guild ladder

Shipped in 1.3.0 (docs/52), after three test builds.

## What it is for

Until now you could only find out that someone had the addon by targeting them
and challenging blind. The owner's brief: a player running around the world
should simply notice that someone near them can be challenged, without anyone
stopping to set anything up, without nameplates (the owner plays with friendly
nameplates off), and without getting in the way of other UI addons. Plus a
guild leaderboard to give people a reason to look for games.

Ideas considered and turned down along the way: nameplate icons, an "open
table / looking for a game" mode you switch on, inns as meeting places, minimap
pins, and a compass card at the screen edge. The owner chose a pop-up in the
style of a pack drop and a Social screen.

## What the player sees

- **Social** (the plaque in the menu's bottom-left corner, or `/fh social`):
  - Left: **Guild Ladder** - class, name and rank of every guildmate who has
    reported one, best first, Legend on top. Offline members stay on the board,
    dimmed, at the rank they last reported.
  - Right: **Players Nearby** - rank, class and distance, nearest first, each
    with a button. **Duel** for someone beside you; **Knock** for someone
    further off, which raises a "wants a game" pop-up on their screen.
  - Two switches: the pop-up, and whether nearby players can see you. Both are
    also in Settings.
- **The pop-up**: when a player comes within 80 yards, a small panel slides in
  under where pack drops appear, naming up to the three most recent with a
  button each, then "and N more" (clicking the panel opens Social). It leaves by
  itself after about seven seconds; the clock stops while the pointer is on it.
  - One announcement per player per 20 minutes, and at least 2 minutes between
    pop-ups.
  - Held back, not lost, during combat, a match, a pending challenge or while
    the collection is open.
- `/fh nearby` reports what the client allows; `on | quiet | off` set the
  switches; `test` shows both screens with made-up players and sends nothing.

## How it works

Logic is in `Client/Social.lua` (no WoW API, fully tested headless); frames and
the wire are in `Client/UI/Social.lua`.

- **Its own prefix, `FHNEAR`.** Clients up to 1.2.1 never registered it and
  never see a byte, and it has its own throttle allowance, so nothing here can
  spend a message a duel needs. The duel protocol is unchanged (10).
- **Beacons** go out on a range-limited distribution, `YELL` and failing that
  `SAY`, so the server decides who is close enough to hear and nothing is
  announced realm-wide. A beacon is about 45 bytes: GUID, class, rank and a
  position rounded to the yard.
  - About every 45 s while travelling (sooner after 40 yards, never inside
    15 s), 90 s standing still, doubled once five players are known.
  - A new player's beacon is answered with one of ours a second or two later,
    so two riders passing learn of each other at once.
  - Nothing is sent while hidden, with challenges set to friends or nobody, in
    an instance, in combat, dead, AFK, on a flight path or in a duel.
  - A player is forgotten 200 s after their last beacon.
- **Duel without a target.** A beacon can be most of a minute old, so pressing
  Duel whispers the player a question and challenges only if their answer puts
  them within 14 yards. The challenge itself is the ordinary HELLO. A player who
  is a unit on your client (targeted, in your group) goes straight through the
  existing range check.
- **Guild.** A roll-call on the `GUILD` distribution at login and when Social
  opens; each member answers a few seconds later with class, rank, stars and
  duel record, and again when their rank changes. Kept in
  `ForeverHearthstoneDB.social.guilds`, pruned after 60 days.

## What Forever allows (tested 2026-11-27)

**Forever refuses addon messages on YELL and SAY outdoors**, as retail does
(`/fh nearby` reported "refused", last result "SAY: failed"). The code finds
this out for itself on every client and works down a list:

1. `YELL`, then `SAY`: range-limited by the server. Refused on Forever.
2. **The zone channel.** A chat channel of the addon's own, one per zone
   (`FHN<map id>`), joined for the session only, taken off every chat window so
   it prints nothing, and joined 20 seconds after login so General and Trade
   keep their numbers. Everyone in the zone with the addon hears each beacon;
   each client lists only players within 300 yards and announces those within
   80. Left when you hide yourself; swapped when you change zone.
   Verified on Forever 2026-11-27: the channel carries addon messages. Not yet
   checked: whether the channel stays out of sight in chat.
   **Layers.** The channel spans every layer of the zone. Each client reads
   the zone uid from creature GUIDs it is shown and sends its last few. On
   Forever that number is NOT one per layer: it changed three times in a few
   minutes in one zone (2026-11-27), so it is evidence only. Two players with
   a value in common are confirmed on the same layer; otherwise the player is
   listed with a `~`. Nobody is hidden on a mismatch (beta.2 did, wrongly),
   and Duel is NOT gated on it: the owner's call (2026-11-27), until the check
   has been tested between two players. So a duel across layers is possible
   for now. Not yet
   seen: whether two players standing together ever share a value.
   (Changed 2026-12-13: unconfirmed players are still listed, now marked
   "may be on another layer" instead of `~`. Duel without a unit waits for
   confirmation. See the last section.)
3. **Asking individuals**, when nothing above works: one quiet whisper to a
   player you mouse over or target, to your party, and to anyone whose /say,
   /yell or emote reaches your chat (they are in earshot by definition). Once
   per player per half hour, one question every 3 seconds at most. Only clients
   with the addon answer.

A distribution that is refused is retried every 10 minutes. `/fh nearby` prints
which one is in use and which were refused.

Also untested in a client: how the Social window looks. The tour has two new
scenes (`nearby-popup`, `social`) and `/fh nearby test` shows both without a
second player.

## Trust and privacy

- Ranks are self-reported. Anyone can edit their saved variables, so the guild
  board is a friendly one, not a verified one.
- Your position is shared only with addon users within earshot, and only while
  "Visible to nearby players" is on and challenges are open to anyone. Blocked
  and ignored players are neither listed nor announced, and are not answered.
- The position question is answered only for someone you would accept a
  challenge from.

## After the first party test (2026-11-27)

- A party member is announced once a session (when they join, or when first
  heard), never again, and not at all if they were announced before joining.
  The owner confirmed this on 2026-12-13 ("ok thats fine once per session").
  Two fixes made it truly once:
  - Leaving the group used to pop them straight away as "getting closer",
    because their ring had never been recorded. Their one announcement is now
    kept current while they are grouped (`Social:KeepPartyAnnounced`), so the
    normal re-announce window starts when they leave.
  - A Forever groupmate whose GUID cannot be read is now also matched by first
    plus last name ("First Last" against `UnitName` "First", "Last"). Before, they
    were treated as a stranger and announced again every 20 minutes.
- A party member is taken to be on your layer: the game groups a party on
  one layer, so no `~` is shown for them whatever their layer marks say.
- Strangers are announced in rings, farthest first (`POPUP_TIERS`: 200, 80,
  20 yards): once on entering the area, then "getting closer" on each nearer
  ring, at most every `CLOSER_GAP` (20 s). The 20-minute cooldown still
  applies to riding away and back.
- Card search matches tribe, type, class, rarity, set, keywords and tags as
  well as name and text; every word must match, plurals are forgiven
  ("pirates", "pirate battlecry", "divine shield"). The Owned view still
  hides cards you do not have.

## Knock "doesn't exist", and stopping when unsure (2026-12-13)

**The report**, from a real player: "Anytime I try Knock for another nearby
player it says <name> doesn't exist or something similar" - WoW's
"No player named '...' is currently playing." after the whisper Knock sends.
The owner: "our layer selection seems poorly implemented, maybe we should just
stop if we aren't sure it'll work."

**What was and was not verified.** Nothing here was seen in a client; nobody
at the desk can run two. Known: Knock whispered `entry.name`, which is the
sender string of the last line heard from that player, and Knock is only
offered beyond Duel range, so that line is nearly always the zone channel's.
The duel path addresses a unit's `UnitName` ("First-Last") or a sender that
whispered us, and those work. So the likely cause is that **the channel's
sender is not a whisperable address on Forever** (perhaps "First Last" with a
space). It may also be that the player was gone or elsewhere. The fix had to be
right either way. **The channel sender's exact form on Forever is still
unverified.**

**Addresses.** Every card (B, Q, A) now carries the sender's own name as their
client spells it: `UnitName("player")` as "First-Last" when it has two parts,
the plain name otherwise. It is an **eleventh field, after the layer**. Older
clients read fixed positions and ignore it, so `Social.VERSION` stays 1. It is
checked like any field: at most 48 bytes, no `;`, `|` or control characters,
and it must share its first name with the sender, or it is dropped. Each player
then has a list of addresses, tried in order with no repeats
(`Social.Addresses`):

1. one we have **received a whisper from** (Q, A, K or H), which is proven to work;
2. the name their card carries, skipped when it is only the front of the sender
   ("Name" against "Name-Realm": the sender says more, and "Name" alone could
   be someone else);
3. the sender as the line arrived;
4. the sender with its spaces turned into hyphens.

**Bounces.** The client's `ERR_CHAT_PLAYER_NOT_FOUND_S` (localised; English
when missing) is turned into a pattern with its magic characters escaped.
`CHAT_MSG_SYSTEM` lines that match are checked against the whispers this code
sent in the last 5 seconds (`WHISPER_WAIT`). The tracker in `Client/Social.lua`
is plain data and tested headless. A match moves that whisper to the next
address. With none left, the player is **unreachable**: off the list, the
count and the pop-up for 10 minutes, and back sooner if they whisper us or the
client shows them as a unit. A chat filter keeps those lines out of the chat
window, but only for an address we whispered seconds ago, and **never when the
player typed a whisper to it** (a hook on `SendChatMessage` notes those).

**What the player is told.** Knock now says "Knocking for X..." and then one
of these:

- "X heard your knock.": their client answered with the new `H` line.
- "Your knock reached X.": there was no bounce and no `H`, so the server took
  it for someone online. This is what an older client gives.
- "X can't be reached from here - they may have moved on or be on another
  layer.": every address bounced. It is said once.

Duel's "Looking for X..." question ends the same way instead of hanging, and
does not also say "No answer". The questions and answers sent automatically
(glances, A, H) fail silently.

**The acknowledgement**, `H;1;<guid>;<1|0>`, is new: 1 means the knock went on
screen, 0 means it was held (busy, or the pop-up switched off). It is sent only
to a player who has shown us a card and whom we would duel, once per knocker
per 30 s. Older clients drop it, because `Decode` rejects kinds it does not
know, and they never send one. So no `H` does not prove the knock was lost.
`K` is unchanged on the wire: still only the GUID. A build from earlier that
day added a fourth "sure" flag; it was never released, and `Decode` ignores it.

### The layer: the owner's calls, as they were refined the same day

1. **First call (morning): "stop if we aren't sure it'll work."** Unconfirmed
   zone-channel players were hidden: not listed, counted, popped up or
   knockable. This replaced 2026-11-27's "nobody hidden, Duel not gated".
2. **Refined: findable regardless of the layer.** The owner: "You should be
   able to find people even if they aren't on the same layer, but maybe that's
   why the issue is there since you can't target them on different layers or
   something?"
   - An unconfirmed player within 300 yards is listed and counted again.
     Instead of the old `~`, their row says **"may be on another layer"**.
     The footer explains: "you can knock for them; to duel you need to be
     able to see them."
   - **Knock** works for them. A whisper is not targeting. The address list
     and bounce detection keep a failed knock honest.
   - A **knock received** from an unconfirmed player is shown too, with the
     same note. They asked, so the receiver decides.
   - **Duel stays gated.** With no visible unit, an unconfirmed player is
     never challenged on coordinates alone, because coordinates match on
     every layer. The row's button is Knock even inside duel range. Pressing
     Duel anyway (a stale row, a direct call) says "X may be on another
     layer - if you can see them, target them and press Duel; otherwise Knock
     and group up." It sends no question and no challenge. Once the client
     shows them as a unit, they are confirmed and Duel works as before.
3. **Unprompted pop-ups come back for them.** The owner: "someone nearby
   should exist". `PopupDue` is no longer gated on the layer. The pop-up row
   carries the same note, and its button follows the row (Knock when
   unconfirmed, Duel when confirmed and in range).
4. **A Whisper button.** The owner: "have a knock or whisper, and whisper
   prefills something like 'Hey! Want to duel in Hearthstone?'"
   - It appears beside every Knock, on the list rows and on the pop-up.
   - It opens the player's own chat box on
     `/w <address> Hey! Want to duel in Hearthstone?` (`Social.WHISPER_TEXT`).
     The addon sends nothing: the player presses Enter.
   - The address is the best of `Social.Addresses` that has no space (a
     proven address first, then the card's First-Last). If every address has
     a space, it is hyphenated. "/w First Last text" would split the name
     from the message.
   - It opens through `ChatFrameUtil.OpenChat` / `ChatFrame_OpenChat` with
     the whole line. Otherwise it uses `ChatFrameUtil.SendTell` /
     `ChatFrame_SendTell`, then puts the text in the active box. With neither,
     it prints "Whisper X: /w <address> ..." in the status line.
   - It is the player's own whisper, so a bounce of it is never hidden. The
     `SendChatMessage` hook notes it, and opening the box notes the address
     too.
   - **Layout:**
     - The list's action button is 74 px, with an 80 px Whisper beside it.
       The name and its line keep about 194 px, so the unconfirmed line drops
       the rank (the medal shows it): "60 yd - may be on another layer".
     - The pop-up grew from 336 to 380 px wide for its two buttons. Its line
       for an unconfirmed player is the note alone.
5. **Confirmation is short, and dropped when our layer may move.** The owner:
   "what if they change layers from grouping etc?"
   - `CONFIRM_KEEP` is now 180 s, not 30 minutes. Any fresh evidence renews
     it: a sighting, earshot, a shared mark, or a question they whispered us.
     Earshot and glances now go through the same timer instead of counting
     as "same" forever.
   - A player the client can see is renewed by the look every 5 s, for as
     long as they are seen. After that, the 180 s applies.
   - `Social:LayerMayHaveChanged` drops every confirmation and sighting at
     once. Party members keep theirs, because a group is on one layer. It
     runs:
     - on `GROUP_ROSTER_UPDATE` when the group's members actually changed
       (joined, left, or someone came or went), not on every roster event;
     - on `PLAYER_ENTERING_WORLD` and `ZONE_CHANGED_NEW_AREA`;
     - on any zone change seen by the ticker.
     A confirmation also lapses when our own layer marks share none with
     those we held when it was made.
   - A lapsed player never disappears. They go back to "may be on another
     layer": listed, with Knock and Whisper, and Duel needs sight.

**The confirmation sources**, for reference:

- the party;
- earshot;
- the client showing them as a unit (target, focus, mouse-over or a
  nameplate);
- a question they whispered us;
- a layer mark in common.

A later card that shares no mark does not undo a confirmation, because marks
change from creature to creature.

**"No player named" is most likely an address problem, not a layer one.**
Whispers are not bound to a layer on other clients: they reach a player
anywhere on the realm. So the bounce in the report most likely came from
whispering a sender form Forever does not accept, which is what the address
list fixes. This is still unverified on Forever.

### Single-player self-test: `/fh nearby selftest`

The owner has no second account. A client receives its own addon lines, so one
client talking to itself can answer most of what was unknown.

- **How it runs.** It takes about ten seconds and is refused in a duel, a
  pending challenge, or combat. It whispers only forms of your own name, plus
  one name that cannot exist (`Zzfhselftest-Qq`). The probe is a new kind, `T`:
  older clients drop it, and current ones act on it only when it carries their
  own GUID. The probes go through the tracked-whisper path with no player key,
  so nothing is retried, nobody is marked unreachable, and their bounces are
  kept out of chat.
- **Where the report goes.** It is printed to chat. It is also saved to
  `ForeverHearthstoneDB.socialSelfTest` (`at`, `verdict` and `lines`, plain
  strings only; each run replaces the last). `/reload` or logging out writes it
  to disk.
- **The first-name probe is not strictly private.** If Forever routes a bare
  first name to another character with that first name, the probe reaches
  their client, which drops it unread.

What each line of the report means:

1. **Names**: what `UnitName("player")` returns (first and last on Forever),
   the realm, and the "First-Last" address our cards now carry.
2. **Channel**: the channel in use. The key value is **the sender string our
   own beacon came back with**. That is exactly how every other client sees
   us, and exactly what Knock used to whisper. If an echo was heard earlier
   this session, it is used. Otherwise the next regular beacon is brought
   forward (the same beacon, sent sooner). If no echo comes back, the line
   gives the reason this client can see: hidden, broadcast refused, zone
   channel not joined yet, not allowed to beacon right now, or simply no echo
   in time.
3. **Whispers to yourself**: one probe, a second apart, to each form:
   - (a) the card's First-Last;
   - (b) the channel sender as it arrived;
   - (c) that sender with hyphens;
   - (d) the first name alone;
   - (e) "First Last" with a space.

   Forms that are the same address are sent once, with their labels merged.
   Each probe either *arrived* (with the sender string a whisper carries),
   *bounced* (with the server's own spelling of the name), or nothing came
   back.
4. **Not-found**: the exact system line for the impossible name, the client's
   `ERR_CHAT_PLAYER_NOT_FOUND_S`, the name the pattern read from it, whether
   that is the exact spelling we sent and whether it matches what we sent, and
   whether the chat filter hid it. **If nothing comes back at all**, Forever is
   silent on failed addon whispers, and the "No player named" line the player
   saw came from something else. Other system lines seen during the test are
   listed too, in case Forever words the bounce differently.
5. **APIs**: which chat-open, filter and hook functions this client has;
   whether the filter and the typed-whisper hook were installed; our layer
   marks; and how many players are heard, layer-unconfirmed and unreachable.

The **Verdict** is one plain line. For example:

- "Channel sender 'X' is NOT whisperable; 'First-Last' is - Knock will use it."
- "Every form reached you - addressing is fine; the earlier failure was probably
  the other player being gone."
- "Could not test the channel: <reason>."

What it **cannot** prove:

- that two players standing together share a layer mark;
- that another player's client shows the knock pop-up;
- that the `H` acknowledgement comes back from another player;
- that a whisper reaching yourself means it reaches someone else by the same
  form (very likely, but not seen).

The two-player checks below still cover those.

**What a live two-player test should look for** (two clients, same zone, both
on this build, `/fh nearby` on both):

- Before either sees the other, each should report `1 player near (1 layer
  unconfirmed)`. That shows the channel carries the line. The row should say
  "may be on another layer", with Knock and Whisper.
- After one targets or mouses over the other, that side should report `(0 layer
  unconfirmed)`, and the row's button should become Duel when within range.
- Knock from 20-80 yards. Watch whether "Knocking for X..." becomes "X heard
  your knock." and whether any "No player named" line reaches the chat window.
  If you see "can't be reached" while you can both see each other, then no
  address works, and the sender format needs looking at. A debug print of
  `Social.Addresses(entry)` would show which forms were tried.
- Press Whisper. The chat box should open on "/w First-Last Hey! Want to duel
  in Hearthstone?". Press Enter, and check that it arrives.
- Join a party with the other player. Neither should lose the other from the
  list.
- `N unreachable` in the report means every address bounced for someone.
- Still unknown:
  - the channel sender's form;
  - whether Forever prints the bounced name exactly as it was whispered (the
    matcher also accepts the first name alone, or an added realm);
  - which chat-open function Forever has;
  - whether two players standing together share a layer mark.

### Verified on Forever (2026-12-13): the first self-test

The owner ran `/fh nearby selftest` on 1.4.0-beta.4.

**What it established:**

- `GetNormalizedRealmName()` is empty.
- `UnitName("player")` gives first and last name, as two values.
- **A whisper's sender arrives as "First Last", with a space.**
- **Both "First-Last" and "First Last" can be whispered.** The first name
  alone cannot.
- The server **rewrites a hyphen to a space** in its not-found line
  ("No player named 'Zzfhselftest Qq' ..."). The loose matcher already
  handles that: it matched, and the line was kept out of chat.
- A client receives its own whispers.
- Every chat API the addon reaches for exists: `ChatFrameUtil.OpenChat` and
  `SendTell`, both filter forms, `C_ChatInfo.SendChatMessage`, and
  `hooksecurefunc`.

So whisper senders were never the problem. The old code, whispering a sender
that had whispered us, would have worked.

**The original "No player named <name>" has three candidate causes:**

1. the zone channel's sender form is not whisperable (the self-test's channel
   line is the check: still unseen);
2. **a player of the other faction heard on the zone channel**: on WoW a
   cross-faction whisper answers exactly "No player named ...", and nothing
   in the nearby path checked faction except Glance;
3. a stale entry for someone who had logged off.

All three are now handled:

1. Addresses are tried in order, with bounce detection.
2. The faction rule (below) covers the other faction.
3. A shorter keep (below) covers stale entries.

**Why the self-test saw no echo while reporting "broadcast ok".** The root
cause was in `Client/Social.lua`, in `SelfTest:Echo`.

- The old `SelfTest:Echo` ignored any echo that arrived after the probes
  were planned.
- It waited 3 s from the start of the test. The brought-forward beacon only
  leaves at the next tick, and a channel line is not instant.
- The broadcast state was read at the end, and a late echo had set it to
  "ok" in the meantime. So line 2 said "did not come back" beside a broadcast
  that its own arrival had just confirmed.
- "ok" itself was honest. `NoteEcho` is called only for our own line coming
  back, or for another player's beacon, never for a send result. On beta.2,
  "4 sent, 0 heard, broadcast working" shows that our own CHANNEL line did
  come back.

Fixed:

- The test waits up to 8 s, and accepts a late echo, probing its forms
  late.
- The last echo's sender, channel and time are kept all session.
- Line 2 now says which case it was:
  - heard before the test (and how long before);
  - the test's beacon went out at T and came back N s later, or nothing
    came back in N s;
  - the beacon was not sent, and why.
- `NoteEcho` now counts only on the distribution in use.
- `/fh nearby` says what "working" rests on: "our own line came back Ns
  ago", "another player's beacon heard Ns ago, our own line never came back",
  or "sent, never heard back - cannot tell whether this channel carries addon
  messages".

### The other faction: a rule (2026-12-13)

The owner: "we shouldn't be noticing people cross faction or allowing cross
faction duels if we are allowing that currently."

**On the wire.**

- Every card carries the sender's faction, "A" or "H", as a twelfth trailing
  field after the name. Older clients never read it.
- A card without it, a "Neutral" character, or a secret read means
  **unknown**, and unknown is never treated as "other".
- HELLO carries ours too, as trailing field 18 on both the challenge and the
  answer. Protocol 11 has never shipped without it, and a HELLO lacking it
  still decodes as unknown.

**Nearby.** A known other-faction card is dropped as it is heard. Only a count
is kept, which `/fh nearby` reports as "N other faction (left out)". They are
never:

- listed, announced or knocked;
- given the Whisper button;
- asked: Glance checks the unit, and a /say voice is checked by its GUID's
  race;
- answered: their Q gets no A, and their K gets no pop-up and no H.

The guild ladder is untouched, since a guild is one faction.

**Duels.** `Main:FactionCheck` sits beside the proximity gate, and the code
sites below were each read and tested:

- `Main:Challenge`, which covers `/fh duel` on a target, `/fh duel Name`, the
  menu's Duel a Player, the right-click entry, and Social's Duel and its
  answered question;
- `Main:Accept`, `Main:Rematch`, `Main:Rejoin` and `Main:OnRejoinOffer`;
- the menu builder, which offers no entry for an other-faction unit (or for a
  chat name whose race is the other faction);
- every incoming HELLO in `EnsureTransport`'s `onMessage`. A stranger's
  challenge, or a rematch's new HELLO, from the other faction is dropped in
  silence: no pop-up and no decline;
- Session's HELLO handler as a backstop. It ends an incoming challenge in
  silence, and calls off ours if their answer, or a crossing challenge, says
  the other faction ("X is on the other faction - duels are between players
  of the same faction.").

The sources are the unit when the client shows one (`UnitFactionGroup`,
through `ns.Plain`), and their own claim. Either one saying "different"
refuses.

### Stale entries (2026-12-13)

Beacons go out:

- every 45 s while moving (sooner after 40 yards, never inside 15 s);
- every 90 s standing still;
- twice those with five or more players known;
- plus up to 8 s of jitter.

A flat 200 s keep held a rider who had logged off for about four missed
beacons. Now a player is kept for **twice the longest of their last three
beacon gaps, plus 15 s**, never less than 105 s and never more than 200 s:

| Player | Kept for | About |
|---|---|---|
| a rider | 105 s | two missed beacons |
| standing | 195 s | two missed beacons |
| in a crowd | 200 s | one missed beacon (any less and they would flicker) |
| heard only once | 200 s | |

Only beacons set the schedule; a whisper does not. A knock to someone who
has logged off still bounces, and they are dropped as unreachable.

### What a live two-player test should look for now

Two clients, same zone, same faction, both on this build, with
`/fh nearby selftest` run once on each:

- **Line 2 of the self-test** shows the zone channel's spelling of you (the
  root question). Line 3 says whether that spelling can be whispered.
- `/fh nearby`:
  - before either sees the other: "1 player near (1 layer unconfirmed)";
  - after one targets the other: "(0 layer unconfirmed)".
- Knock should end in "X heard your knock." with no "No player named" line
  in chat.
- With a player of the **other** faction in the same zone, `/fh nearby` should
  say "1 other faction (left out)". They must not appear anywhere: not in the
  list, not on the pop-up, not in the right-click menu's challenge entry.
  A challenge from them must not pop up.
- Still unknown: whether two players standing together share a layer mark,
  and the zone channel's sender form (until line 2 shows it).
