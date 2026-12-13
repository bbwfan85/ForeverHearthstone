--[[ Client/Social.lua

  WHO ELSE IS PLAYING: the players near you, and your guild's ladder.

  Until this file the addon could only talk to one named player at a time (a
  whisper, Client/Net/Transport.lua), so nobody could tell that the stranger
  riding past had it installed. Two things fix that, and both live here as
  plain data with no WoW in them -- the clock, every position and every roll
  are passed in, so all of it runs headless (tests/test_social.lua). The frames
  and the wire are Client/UI/Social.lua.

  ============================================================== NEARBY

  Each client says a short line -- a "card": who I am, my class, my rank and
  roughly where I stand -- on a RANGE-LIMITED distribution (YELL, else SAY), so
  the server itself decides who is near enough to hear it and nothing is
  announced realm-wide. Its own prefix, FHNEAR: clients before this never
  registered it and never see a byte, and it has its own throttle allowance,
  so a beacon can never spend a message a duel needs.

    * One beacon about every 45s while travelling (sooner after 40 yards),
      90s standing still, slower in a crowd.
    * Hearing a NEW player is answered with one beacon a moment later, so two
      riders passing each other both learn of it inside a few seconds.
    * A player is forgotten 200s after they were last heard.

  WHETHER THE CLIENT ALLOWS IT IS NOT KNOWN IN ADVANCE (retail restricts
  SAY/YELL addon messages to instances; Forever is untested), so the code
  finds out for itself: a beacon that is refused, or that we never hear come
  back, moves YELL -> SAY -> "silent", and "silent" turns on the GLANCE
  fallback -- one quiet whisper ("Q") to a player you mouse over or target,
  answered ("A") only by clients that have this. /fh nearby says which.

  ============================================================== THE POP-UP

  Like a pack drop: when someone comes into the area (POPUP_TIERS), a small
  panel names them (the three most recent, then "and N more") with a button to
  duel, and says so again as they come into each nearer ring. Each player is
  announced afresh once per ANNOUNCE_COOLDOWN, pop-ups keep POPUP_GAP apart
  (CLOSER_GAP for "getting closer"), a party member is said once a session,
  and none appears while you are busy (combat, a match, opening packs) --
  those wait rather than being lost, unless the player has gone by then.

  ============================================================== THE GUILD

  A line on the GUILD distribution ("G": class, rank, stars, record) when asked
  ("R"), kept in saved variables so members who are offline still show at the
  rank they last reported. Self-reported: a friendly board, not a verified one.

  ============================================================== ADDRESSES

  A player's NAME AS A LINE ARRIVES FROM IT is not always a name a whisper can
  reach (2026-12-13: Knock on Forever answered "No player named ... is
  currently playing"). Forever characters have a first and a last name, and
  the sender of a zone-channel line has never been seen written down. So every
  card also carries the sender's own name as their client spells it, and each
  player has a short list of addresses, best first (Social.Addresses). A
  whisper that the server bounces is tried on the next one; when none is left
  the player is "unreachable" and leaves the list for a while. The tracker for
  that (StartWhisper / WhisperNotFound) is plain data here; the glue reads the
  system message and sends the lines.
]]
local ADDON, ns = ...

local Social = {}
ns.Social = Social

Social.PREFIX  = "FHNEAR"
Social.VERSION = 1

Social.BEACON_MOVING   = 45     -- seconds between beacons while travelling
Social.BEACON_STILL    = 90     -- ... while standing in one place
Social.BEACON_FLOOR    = 15     -- never sooner than this, however far you rode
Social.MOVE_YARDS      = 40     -- this far from the last beacon earns a new one
Social.STILL_YARDS     = 5
Social.CROWD           = 5      -- this many known players doubles the interval
Social.EXPIRE          = 200    -- forget a player this long after their last word
Social.GLANCE_EXPIRE   = 180    -- a glanced player sends no beacons to renew them
Social.REPLY_COOLDOWN  = 60     -- one answering beacon per new player per minute
Social.ECHO_WAIT       = 4      -- our own beacon comes back within this, or did not
Social.ECHO_MISSES     = 2      -- unheard beacons before trying the next channel
Social.REPROBE         = 600    -- a refused channel is tried again this often
--[[ YELL and SAY reach only players in earshot. CHANNEL is the addon's own
     chat channel for the zone you are in ("FHN<map>", joined only if the first
     two are refused -- as they are on Forever, 2026-11-27): everyone in the
     zone hears it, and each client keeps only those within LIST_RANGE. ]]
Social.CHANNELS        = { "YELL", "SAY", "CHANNEL" }
Social.LIST_RANGE      = 300    -- yards: "nearby", for players heard zone-wide

Social.POPUP_RANGE       = 80     -- yards: near enough to be worth saying
--[[ A player is announced again, sooner than the cooldown, each time they
     come into a nearer ring: "in the area", then "close", then "beside you".
     Farthest first. ]]
Social.POPUP_TIERS       = { 200, Social.POPUP_RANGE, 20 }
Social.POPUP_GAP         = 120    -- seconds between two pop-ups
Social.CLOSER_GAP        = 20     -- ... when all it says is "they came closer"
Social.ANNOUNCE_COOLDOWN = 1200   -- one announcement per player per 20 minutes
Social.POPUP_ROWS        = 3
Social.DUEL_RANGE        = 14     -- Transport's 11 yards and a little for a stale fix
Social.KNOCK_COOLDOWN    = 30
Social.GLANCE_COOLDOWN   = 1800   -- ask a given player once per half hour
Social.GLANCE_GAP        = 3      -- and at most one question every few seconds
Social.WHISPER_WAIT      = 5      -- a "no player named" this soon after our whisper is ours
Social.UNREACHABLE_FOR   = 600    -- every address bounced: off the list this long
--[[ How long one piece of evidence that a player is on our layer (seen as a
     unit, heard in earshot, asked us, a layer mark in common) counts for after
     it was last renewed. Short (the owner, 2026-12-13: "what if they change
     layers from grouping etc?"): fresh evidence renews it, a player we can see
     is renewed for as long as we see them, and every confirmation is dropped
     at once when OUR layer may have moved (Social:LayerMayHaveChanged). A
     lapsed player is not lost -- only "may be on another layer" again. ]]
Social.CONFIRM_KEEP      = 180

Social.GUILD_KEEP_DAYS   = 60
Social.GUILD_MAX         = 300
Social.GUILD_ONLINE      = 900    -- heard this recently: shown as online

--[[ "H" (heard: a knock arrived) is new on 2026-12-13. Older clients drop any
     kind they do not know in Decode (KINDS), so they never see it, and they
     never send one either -- a knock that gets no "H" may simply have gone to
     an older client. ]]
--[[ "T" (2026-12-13): the single-player self-test's probe, whispered only to
     our own name forms and to one name that cannot exist. Every client drops
     it unless it carries its own GUID: older ones reject the kind in Decode,
     current ones handle it only in the "our own line" branch. ]]
local KINDS = { B = true, Q = true, A = true, K = true, G = true, R = true, H = true, T = true }
Social.KIND = { BEACON = "B", QUERY = "Q", ANSWER = "A", KNOCK = "K", GUILD = "G", ROSTER = "R", HEARD = "H" }

-- ================================================================ the wire

local function int(v, lo, hi)
  local n = tonumber(v)
  if not n or n ~= n then return nil end
  n = math.floor(n + 0.5)
  if n < lo or n > hi then return nil end
  return n
end

local function knownClass(c)
  return type(c) == "string" and ns.HERO_ID_BY_CLASS ~= nil and ns.HERO_ID_BY_CLASS[c] ~= nil
end

local function cleanGuid(g)
  if type(g) ~= "string" or g == "" or #g > 48 or g:find("[^%w%-]") then return nil end
  return g
end

--- "B;1;<guid>;MAGE;12;;-8913;563;0" -- every field a number or a token.
function Social.Encode(kind, ...)
  local parts = { kind, tostring(Social.VERSION) }
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    parts[#parts + 1] = v == nil and "" or tostring(v)
  end
  return table.concat(parts, ";")
end

--[[ A character name as it may ride in a card: one line of text that cannot
     break the wire (";"), carry an escape sequence ("|") or a control
     character, and is no longer than a first and last name need. ]]
function Social.CleanName(n)
  if type(n) ~= "string" then return nil end
  n = n:match("^%s*(.-)%s*$")
  if n == "" or #n > 48 or n:find("[%c;|]") then return nil end
  return n
end

--- The first name: everything before the first space or hyphen.
local function firstName(n)
  return type(n) == "string" and (n:match("^[^%s%-]+") or ""):lower() or nil
end

--- Do two spellings of a name start with the same first name?
function Social.SameFirstName(a, b)
  local fa, fb = firstName(a), firstName(b)
  return fa ~= nil and fa ~= "" and fa == fb
end

--[[ A card: what B, Q and A all carry. `me` = { guid, class, rank, legend,
     layer, name }, `here` = { x, y, instance } or nil (no fix, or
     deliberately withheld). `me.name` is the sender's own name as their
     client spells it ("First-Last" on Forever): the LAST field, after the
     layer, because older clients read fixed positions and ignore whatever
     follows the tenth -- so it needed no version bump. `me.faction` ("A" or
     "H", 2026-12-13) follows the name the same way: a twelfth field older
     clients never read, and a card without it means "faction unknown". ]]
function Social.Card(kind, me, here)
  return Social.Encode(kind, me.guid or "", me.class or "", me.rank or 25, me.legend or "",
    here and math.floor(here.x + 0.5) or "", here and math.floor(here.y + 0.5) or "",
    here and here.instance or "", me.layer or "", Social.CleanName(me.name) or "",
    Social.FactionLetter(me.faction) or "")
end

--- "Alliance" / "Horde" (UnitFactionGroup) or "A" / "H" -> "A" / "H"; else nil.
function Social.FactionLetter(f)
  if f == "A" or f == "Alliance" then return "A" end
  if f == "H" or f == "Horde" then return "H" end
  return nil
end

function Social.GuildLine(me)
  return Social.Encode("G", me.guid or "", me.class or "", me.rank or 25, me.stars or 0,
    me.legend or "", me.wins or 0, me.losses or 0)
end

--[[ A line from another player's client, so nothing in it is trusted: unknown
     kinds, a future version, a class this game does not have or a rank off the
     ladder all read as "no message". `sender` (optional) is who the line came
     from: a card's name that does not share their first name is dropped, so a
     card cannot point our whispers at somebody else. ]]
function Social.Decode(raw, sender)
  if type(raw) ~= "string" or #raw > 200 then return nil end
  local f = {}
  for field in (raw .. ";"):gmatch("([^;]*);") do f[#f + 1] = field end
  local kind = f[1]
  if not KINDS[kind] then return nil end
  if tonumber(f[2]) ~= Social.VERSION then return nil end
  local m = { kind = kind }
  if kind == "R" then return m end
  m.guid = cleanGuid(f[3])
  --[[ A K stops at the GUID: anything after it (a "sure" flag from builds of
       2026-12-13 before the layer rules were relaxed, never released) is
       ignored. H's fourth field: "1" = the knock was put on the player's
       screen, "0" = held (busy, pop-up off). ]]
  if kind == "K" then return m end
  if kind == "H" then m.shown = f[4] == "1"; return m end
  if kind == "T" then m.probe = int(f[4], 1, 99); return m end
  if not knownClass(f[4]) then return nil end
  m.class = f[4]
  m.rank = int(f[5], 0, 25)
  if not m.rank then return nil end
  if kind == "G" then
    m.stars = int(f[6], 0, 5) or 0
    m.legend = m.rank == 0 and int(f[7], 1, 9999999) or nil
    m.wins = int(f[8], 0, 9999999) or 0
    m.losses = int(f[9], 0, 9999999) or 0
    return m
  end
  m.legend = m.rank == 0 and int(f[6], 1, 9999999) or nil
  local x, y, inst = int(f[7], -1e7, 1e7), int(f[8], -1e7, 1e7), int(f[9], -1e7, 1e7)
  if x and y and inst then m.x, m.y, m.instance = x, y, inst end
  -- which copy ("layer") of the zone they are on, when their client can tell
  if type(f[10]) == "string" and f[10] ~= "" and #f[10] <= 48 and not f[10]:find("[^%w%.]") then
    m.layer = f[10]
  end
  -- their own name (ADDRESSES); a card from before 2026-12-13 has none
  m.name = Social.CleanName(f[11])
  if m.name and sender ~= nil and not Social.SameFirstName(m.name, sender) then m.name = nil end
  -- their faction, "A" or "H"; anything else (or nothing: an older card) is unknown
  m.faction = (f[12] == "A" or f[12] == "H") and f[12] or nil
  return m
end

-- ================================================================== nearby

local function keyOf(sender, guid)
  return guid or ("name:" .. tostring(sender or ""):lower())
end
Social.KeyOf = keyOf

function Social.New()
  local s = setmetatable({}, { __index = Social })
  s.nearby = {}        -- key -> entry
  s.count = 0
  s.announced = {}     -- key -> when their pop-up was shown
  s.announcedTier = {} -- key -> the nearest POPUP_TIERS ring they were announced in
  s.partyAlerted = {}  -- key -> true: a party member, said once this session
  s.replied = {}       -- key -> when we last answered their arrival
  s.asked = {}         -- guid -> when we last glanced at them
  s.knocks = {}        -- key -> when they last knocked / we last knocked
  s.sighted = {}       -- guid -> when the client showed them to us as a unit
  s.unreachable = {}   -- key -> when every address we had for them bounced
  s.outgoing = {}      -- whispers waiting to be bounced or not (StartWhisper)
  s.attempts = {}      -- { name, at }: every address we whispered, for the chat filter
  s.typed = {}         -- { name, at }: whispers the player typed, never hidden
  s.otherFaction = {}  -- key -> when a card of the other faction was last heard (a count, nothing more)
  s.channelIndex = 1
  s.dead, s.deaf = {}, {}   -- distribution -> when it was found refused / unheard
  s.broadcast = "unknown"   -- unknown | ok | silent | refused
  s.misses = 0
  s.sent, s.heard = 0, 0
  return s
end

--- Yards between an entry and `here`, or nil when either has no fix.
function Social.Distance(entry, here)
  if not (entry and here and entry.x and here.x) then return nil end
  if entry.instance ~= here.instance then return nil end
  local dx, dy = entry.x - here.x, entry.y - here.y
  return math.sqrt(dx * dx + dy * dy)
end

--[[ A card arrived from `sender`. `via` is "beacon" (heard on the range-limited
     channel) or "glance" (a whispered question or its answer). Returns the
     entry and whether this player is new to us. ]]
function Social:Hear(now, sender, m, via)
  local key = keyOf(sender, m.guid)
  -- the other faction is not noticed: counted, and forgotten (OtherFaction)
  if m.faction and self.faction and m.faction ~= self.faction then
    self.otherFaction[key] = now
    self:Forget(key)
    return nil, false
  end
  local e = self.nearby[key]
  local isNew = e == nil
  if isNew then
    e = { key = key, firstHeard = now }
    self.nearby[key] = e
    self.count = self.count + 1
  end
  e.name, e.guid = sender, m.guid
  -- their own spelling, only if it is plausibly theirs (Decode checks it too)
  local own = Social.CleanName(m.name)
  if own and Social.SameFirstName(own, sender) then e.cardName = own end
  e.class, e.rank, e.legend = m.class, m.rank, m.legend
  e.x, e.y, e.instance = m.x, m.y, m.instance
  e.layer = m.layer
  e.faction = m.faction
  -- how often they beacon, as seen from here: the longest of their last few
  -- gaps (Social.KeepFor). Only beacons count; a whisper is no schedule.
  if m.kind == "B" then
    if e.beaconAt and now > e.beaconAt then
      e.gaps = e.gaps or {}
      table.insert(e.gaps, 1, now - e.beaconAt)
      while #e.gaps > 3 do table.remove(e.gaps) end
    end
    e.beaconAt = now
  end
  e.heardAt = now
  -- "beacon": in earshot. "zone": somewhere in this zone. "glance": you
  -- looked at them. The latest word on where they are is the one kept.
  e.via = via
  -- in earshot, looked at, or a layer mark in common: on our layer, and that
  -- outlives their next zone-channel line (Social.Layer) -- marks rotate, so
  -- a later card that shares none disproves nothing
  if via ~= "zone" or Social.MarksMeet(m.layer, self.layer) then self:Confirm(e, now) end
  local seen = m.guid and self.sighted[m.guid]
  if seen and now - seen <= Social.CONFIRM_KEEP and (e.confirmedAt or -math.huge) < seen then
    self:Confirm(e, seen)
  end
  self.heard = self.heard + 1
  return e, isNew
end

function Social:Forget(key)
  if self.nearby[key] then self.nearby[key] = nil; self.count = self.count - 1 end
end

--[[ Evidence that this player is on our layer, as of `at` (renews, never
     ages). The layer marks we held then are kept with it: once ours share
     none of them, our layer may have moved since, and it lapses (Expire). ]]
function Social:Confirm(e, at)
  if (e.confirmedAt or -math.huge) <= at then
    e.confirmedAt = at
    e.confirmedMarks = self.layer
  end
end

--[[ OUR layer may have changed -- we joined or left a group or its members
     changed, we changed zone or loaded a new world. Every confirmation goes
     at once (party members are kept by e.party: the game puts a group on one
     layer) and so do the sightings behind them; anyone still on screen is
     confirmed again by the next look. Nobody leaves the list: they are only
     "may be on another layer" until something says otherwise. Returns how
     many lost their confirmation. ]]
function Social:LayerMayHaveChanged(now)
  local n = 0
  for _, e in pairs(self.nearby) do
    if e.confirmedAt then n = n + 1 end
    e.confirmedAt, e.confirmedMarks = nil, nil
  end
  self.sighted = {}
  return n
end

--[[ HOW LONG A PLAYER IS KEPT WITHOUT A WORD (2026-12-13: "a player who
     logged off must stop being offered for Knock quickly"). Beacons go every
     45 s on the move (sooner after 40 yards, never inside 15 s), 90 s
     standing, twice that with CROWD players known, plus up to 8 s of jitter.
     A flat EXPIRE of 200 s kept a rider who logged off for four missed
     beacons. So: about two of THEIR gaps -- twice the longest of their last
     three, plus 15 s -- never less than KEEP_MIN (a rider who stops beacons
     next after 90 + 8 s, and must not blink out meanwhile), never more than
     EXPIRE (a crowd's 180 + 8 s, one missed beacon: any less and they would
     flicker). A player heard once has no schedule yet: EXPIRE. ]]
Social.KEEP_MIN = 105
function Social.KeepFor(e)
  local longest
  for _, g in ipairs(e.gaps or {}) do longest = math.max(longest or 0, g) end
  if not longest then return Social.EXPIRE end
  return math.max(Social.KEEP_MIN, math.min(Social.EXPIRE, 2 * longest + 15))
end

--- Drop everyone not heard from lately. Returns how many went.
function Social:Expire(now)
  local gone = 0
  for key, e in pairs(self.nearby) do
    local keep = e.via == "glance" and Social.GLANCE_EXPIRE or Social.KeepFor(e)
    if self:OtherFaction(e) then
      -- heard before our own faction was known: not noticed after all
      self.otherFaction[key] = e.heardAt
      self.nearby[key] = nil; self.count = self.count - 1; gone = gone + 1
    elseif now - e.heardAt > keep then
      self.nearby[key] = nil; self.count = self.count - 1; gone = gone + 1
    elseif e.confirmedAt and now - e.confirmedAt > Social.CONFIRM_KEEP then
      e.confirmedAt, e.confirmedMarks = nil, nil
    elseif e.confirmedAt and e.confirmedMarks and self.layer
           and not Social.MarksMeet(self.layer, e.confirmedMarks) then
      -- our marks turned over completely since: we may be on another copy now
      e.confirmedAt, e.confirmedMarks = nil, nil
    end
  end
  for guid, at in pairs(self.sighted) do
    if now - at > Social.CONFIRM_KEEP then self.sighted[guid] = nil end
  end
  for key, at in pairs(self.otherFaction) do
    if now - at > Social.EXPIRE then self.otherFaction[key] = nil end
  end
  for key, at in pairs(self.unreachable) do
    if now - at > Social.UNREACHABLE_FOR then self.unreachable[key] = nil end
  end
  -- the small memories too, so a long session does not grow them without end
  for _, t in ipairs({ self.announced, self.replied, self.asked, self.knocks }) do
    for key, at in pairs(t) do
      if now - at > Social.GLANCE_COOLDOWN + Social.ANNOUNCE_COOLDOWN then t[key] = nil end
    end
  end
  for key in pairs(self.announcedTier) do
    if not self.announced[key] then self.announcedTier[key] = nil end
  end
  return gone
end

--[[ LAYERS. A busy zone runs as several copies, and a chat channel spans all
     of them: a player at your exact coordinates may be on another copy, where
     you cannot see them.

     Each client reads "zone uids" off the creatures it is shown and sends its
     last few ("8717222.7962612"). They are EVIDENCE, NOT AN ID: on Forever the
     number differs from creature to creature in one place (seen 2026-11-27:
     three values in a few minutes, standing in one zone), so two players side
     by side can hold different ones. Hence:
       "same"     the two lists share a value -- both saw a creature of the same
                  copy of the zone -- or the player was heard in earshot or
                  looked at, which puts them on your layer by definition;
       "unknown"  anything else. Never "other": differing numbers prove nothing,
                  and hiding a player on them hid players standing together.
     Your PARTY is not guessed at: the game puts a group on one layer, so a
     party member (e.party, set by the glue from the group roster) is "same"
     whatever their marks say -- seen 2026-11-27, a party member standing
     beside the owner still showed "~".

     WHAT "unknown" STILL ALLOWS (the owner's call, 2026-12-13, refined the
     same day): FINDING a player never depends on the layer -- an unconfirmed
     one is listed and counted, marked "may be on another layer", and can be
     knocked for (a whisper is not targeting and crosses layers; a bounce is
     caught and said plainly), and is announced by the pop-up too ("someone
     nearby should exist", the owner) with the same words on its row. Only
     what needs them IN FRONT OF YOU waits for confirmation: Duel without a
     unit, since coordinates match on every layer. Confirmed means the party,
     earshot, the client showing them as a unit (Social:Sighted), a question
     they whispered us, or a mark in common; e.confirmedAt holds the latest of
     those for CONFIRM_KEEP, and Social:LayerMayHaveChanged drops them all. ]]
local function marksMeet(theirs, mine)
  if not (theirs and mine) then return false end
  for a in tostring(theirs):gmatch("[^%.]+") do
    for b in tostring(mine):gmatch("[^%.]+") do
      if a == b then return true end
    end
  end
  return false
end
Social.MarksMeet = marksMeet

function Social.Layer(e, mine)
  --[[ Earshot and glances confirm through e.confirmedAt too (Hear sets it),
       so that it lapses like any other evidence when our layer may move --
       not "same" forever because of how they were last heard. ]]
  if e.party or e.confirmedAt then return "same" end
  if marksMeet(e.layer, mine) then return "same" end
  return "unknown"
end

--[[ Is this player near, as opposed to merely in the same zone? The layer does
     not decide it: an unconfirmed one is near and listed, marked (e.unsure),
     because finding someone must not depend on it (2026-12-13). Layer never
     answers "other", so this is the range check for zone players. ]]
function Social.IsNear(e, here, mine)
  if e.via ~= "zone" then return true end        -- in earshot, or on your screen
  local d = Social.Distance(e, here)
  return d ~= nil and d <= Social.LIST_RANGE and Social.Layer(e, mine) ~= "other"
end

--- Not (yet) known to be on our layer: listed, knockable, not duelled untargeted.
function Social:Unsure(e)
  return Social.Layer(e, self.layer) ~= "same"
end

--- Listed at all: near, not blocked, and not found unreachable lately.
function Social:Listed(e, here, blocked)
  if self.unreachable[e.key] then return false end
  if self:OtherFaction(e) then return false end
  if blocked and blocked(e.name) then return false end
  return Social.IsNear(e, here, self.layer)
end

--[[ THE OTHER FACTION -- A RULE, not a guess (the owner, 2026-12-13: "we
     shouldn't be noticing people cross faction or allowing cross faction
     duels"). The zone channel carries both factions' lines; a player whose
     card says the other faction is never noticed: dropped as they are heard
     (Hear keeps only a count, for /fh nearby), never listed, announced,
     asked, answered, knocked or whispered, and never challenged
     (Main:FactionCheck does the duels). Unknown -- an older card, a neutral
     character, a secret read -- is not "other": the same honour-system
     default the proximity gate uses. ]]

--- Known to be the other faction (both factions known, and different)?
function Social:OtherFaction(e)
  return e.faction ~= nil and self.faction ~= nil and e.faction ~= self.faction
end

--[[ A character's race -> faction, for the one path that has a GUID and no
     unit (a /say heard: GetPlayerInfoByGUID gives the race). Races either
     faction can be (Pandaren, Dracthyr, Earthen...) are absent: unknown. ]]
Social.RACE_FACTION = {
  Human = "A", Dwarf = "A", NightElf = "A", Gnome = "A", Draenei = "A", Worgen = "A",
  VoidElf = "A", LightforgedDraenei = "A", DarkIronDwarf = "A", KulTiran = "A", Mechagnome = "A",
  Orc = "H", Scourge = "H", Tauren = "H", Troll = "H", BloodElf = "H", Goblin = "H",
  Nightborne = "H", HighmountainTauren = "H", MagharOrc = "H", ZandalariTroll = "H", Vulpera = "H",
}

--[[ Everyone near, nearest first; players with no fix after those with one,
     most recently met first. `blocked(name)` leaves a player out. ]]
function Social:List(here, blocked)
  local out = {}
  for _, e in pairs(self.nearby) do
    if self:Listed(e, here, blocked) then
      e.distance = Social.Distance(e, here)
      e.unsure = self:Unsure(e) or nil
      out[#out + 1] = e
    end
  end
  table.sort(out, function(a, b)
    if (a.distance ~= nil) ~= (b.distance ~= nil) then return a.distance ~= nil end
    if a.distance and a.distance ~= b.distance then return a.distance < b.distance end
    if a.firstHeard ~= b.firstHeard then return a.firstHeard > b.firstHeard end
    return tostring(a.name) < tostring(b.name)
  end)
  return out
end

--- How many players are near (the menu's count), without building the list.
function Social:CountNear(here, blocked)
  local n = 0
  for _, e in pairs(self.nearby) do
    if self:Listed(e, here, blocked) then n = n + 1 end
  end
  return n
end

--[[ Listed players whose layer is not confirmed, and players dropped as
     unreachable -- for /fh nearby, so a live test can watch a player move from
     "layer unconfirmed" to confirmed once one client sees the other. ]]
function Social:CountUnconfirmed(here, blocked)
  local unsure, unreachable, otherFaction = 0, 0, 0
  -- the other faction: only how many cards were heard lately, zone-wide
  for _ in pairs(self.otherFaction) do otherFaction = otherFaction + 1 end
  for _, e in pairs(self.nearby) do
    if not (blocked and blocked(e.name)) then
      if self.unreachable[e.key] then
        unreachable = unreachable + 1
      elseif Social.IsNear(e, here, self.layer) and self:Unsure(e) then
        unsure = unsure + 1
      end
    end
  end
  return unsure, unreachable, otherFaction
end

--[[ May this action go to this player? `what` is "knock" or "duel" (a Duel
     WITHOUT a unit). A knock needs only an address that has not all bounced;
     a duel on coordinates alone also needs them confirmed on our layer, since
     coordinates are the same on every layer. Returns false and "unreachable"
     or "layer" when not. ]]
function Social:Actionable(e, what)
  if self:OtherFaction(e) then return false, "faction" end
  if self.unreachable[e.key] then return false, "unreachable" end
  if what == "duel" and self:Unsure(e) then return false, "layer" end
  return true
end

--- The client showed us this player as a unit (target, mouse-over, nameplate):
--- they are on our layer, and reachable whatever their whispers did before.
function Social:Sighted(now, guid)
  if type(guid) ~= "string" then return nil end
  self.sighted[guid] = now
  self.unreachable[guid] = nil
  local e = self.nearby[guid]
  if e then self:Confirm(e, now) end
  return e
end

--[[ A whisper came from this player (Q, A, K or H): that sender is an
     address that reaches them -- proven, so it is tried first from now on --
     and they are reachable again. `confirms`: the line also puts them on our
     layer (a question: a current client asks only players it can duel). ]]
function Social:HeardWhisper(now, sender, guid, confirms)
  local key = keyOf(sender, guid)
  self.unreachable[key] = nil
  local e = self.nearby[key]
  if e and type(sender) == "string" and sender ~= "" then
    e.proven = sender
    if confirms then self:Confirm(e, now) end
  end
  return e
end

-- ============================================================== whispering

--[[ The addresses to whisper a player at, best first, no repeats:
       1. one we have RECEIVED a whisper from (proven);
       2. the name their own card carries ("First-Last" on Forever) -- unless
          it is just the front of the sender ("Name" against "Name-Realm"):
          the sender says more, and "Name" alone may be someone else here;
       3. the sender as the line arrived;
       4. the sender with its spaces turned into hyphens ("First Last" ->
          "First-Last", the form known to reach a Forever character). ]]
function Social.Addresses(e)
  local out, seen = {}, {}
  local function add(a)
    if type(a) ~= "string" or a == "" then return end
    local k = a:lower()
    if not seen[k] then seen[k] = true; out[#out + 1] = a end
  end
  add(e.proven)
  local raw, own = e.name, e.cardName
  if own and type(raw) == "string" and raw:lower():sub(1, #own + 1) == own:lower() .. "-" then own = nil end
  add(own)
  add(raw)
  if type(raw) == "string" then add((raw:gsub("%s+", "-"))) end
  return out
end

--[[ THE WHISPER BUTTON (the owner, 2026-12-13: "have a knock or whisper, and
     whisper prefills something like 'Hey! Want to duel in Hearthstone?'").
     The addon only fills in the player's chat box; the player presses Enter,
     so it is their own whisper -- and a bounce of it is theirs to see. ]]
Social.WHISPER_TEXT = "Hey! Want to duel in Hearthstone?"

--[[ The address to type after /w: the best of Social.Addresses that has no
     space in it, because "/w First Last text" would take "Last" as the start
     of the message. With none, the best one with its spaces made hyphens
     ("First-Last", the form known to reach a Forever character). ]]
function Social.WhisperAddress(e)
  local list = Social.Addresses(e)
  for _, a in ipairs(list) do
    if not a:find("%s") then return a end
  end
  return list[1] and (list[1]:gsub("%s+", "-")) or nil
end

--- The line the chat box is opened with: "/w First-Last Hey! Want to duel...".
function Social.WhisperLine(e, text)
  local to = Social.WhisperAddress(e)
  if not to then return nil end
  return ("/w %s %s"):format(to, text or Social.WHISPER_TEXT), to
end

local function squash(n) return (tostring(n or ""):lower():gsub("[%s%-]", "")) end

--[[ Does a name the server printed stand for an address we whispered? Its
     spelling of a name need not be ours, so: the same letters ignoring case,
     spaces and hyphens; or the first name alone; or ours with a realm added. ]]
function Social.SameAddress(printed, sent)
  if type(printed) ~= "string" or type(sent) ~= "string" or printed == "" or sent == "" then return false end
  if squash(printed) == squash(sent) then return true end
  local p, s = printed:lower(), sent:lower()
  if p == firstName(s) then return true end
  return p:sub(1, #s + 1) == s .. "-"
end

--[[ "No player named '%s' is currently playing." (ERR_CHAT_PLAYER_NOT_FOUND_S,
     localised) as a pattern that captures the name: every magic character
     escaped, then the escaped "%s" (or "%1$s") made the capture. The English
     text stands in when the client has no such global. ]]
Social.NOT_FOUND_EN = "No player named '%s' is currently playing."
function Social.NotFoundPattern(fmt)
  if type(fmt) ~= "string" or not (fmt:find("%s", 1, true) or fmt:find("%%%d%$s")) then
    fmt = Social.NOT_FOUND_EN
  end
  local p = fmt:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
  p = p:gsub("%%%%%d%%%$s", "(.+)")
  p = p:gsub("%%%%s", "(.+)")
  return "^" .. p .. "$"
end

function Social.NotFoundName(msg, pattern)
  if type(msg) ~= "string" or type(pattern) ~= "string" then return nil end
  return msg:match(pattern)
end

--[[ Whisper a player, keeping track of it. `w` = { entry | to, payload,
     purpose, key, label }: the addresses are the entry's (Social.Addresses)
     unless `to` lists them. Returns the tracker -- t.name is the address to
     send to now -- or nil when there is no address at all. The glue sends
     t.payload to t.name; a bounce comes back through WhisperNotFound. ]]
function Social:StartWhisper(now, w)
  local to = w.to or (w.entry and Social.Addresses(w.entry)) or {}
  if #to == 0 then return nil end
  local t = { key = w.key or (w.entry and w.entry.key), payload = w.payload, purpose = w.purpose or "ask",
              label = w.label or (w.entry and w.entry.name) or to[1], to = to, index = 0 }
  self.outgoing[#self.outgoing + 1] = t
  self:NextAddress(now, t)
  return t
end

--[[ On to the next address. Returns it, or nil when none is left -- the
     player is then marked unreachable and t.failed is set. ]]
function Social:NextAddress(now, t)
  t.index = t.index + 1
  local a = t.to[t.index]
  if not a then
    for i = #self.outgoing, 1, -1 do
      if self.outgoing[i] == t then table.remove(self.outgoing, i) end
    end
    t.failed, t.name = true, nil
    if t.key then self.unreachable[t.key] = now end
    return nil
  end
  t.name, t.at = a, now
  self.attempts[#self.attempts + 1] = { name = a, at = now }
  return a
end

--[[ The server said "no player named <printed>". If that is one of our
     whispers of the last WHISPER_WAIT seconds (the oldest, and an exact
     spelling before a loose one), move it on: returns "retry" and the tracker
     (send t.payload to t.name), or "failed" and the tracker. nil: not ours. ]]
function Social:WhisperNotFound(now, printed)
  for pass = 1, 2 do
    for _, t in ipairs(self.outgoing) do
      if now - t.at <= Social.WHISPER_WAIT then
        local match = pass == 1 and squash(printed) == squash(t.name) or pass == 2 and Social.SameAddress(printed, t.name)
        if match then
          return self:NextAddress(now, t) and "retry" or "failed", t
        end
      end
    end
  end
  return nil
end

--[[ Should a "no player named <printed>" line be kept out of the chat window?
     Only when it names an address THIS code whispered in the last few
     seconds, and never when the player typed a whisper to it themselves --
     their own failed whisper is theirs to see. Asked by the chat filter once
     per chat window, so it decides without consuming anything. ]]
function Social:Suppress(now, printed)
  for _, w in ipairs(self.typed) do
    if now - w.at <= Social.WHISPER_WAIT and Social.SameAddress(printed, w.name) then return false end
  end
  for _, w in ipairs(self.attempts) do
    if now - w.at <= Social.WHISPER_WAIT and Social.SameAddress(printed, w.name) then return true end
  end
  return false
end

--- The player typed a whisper to `name` (SendChatMessage).
function Social:NoteTyped(now, name)
  if type(name) == "string" and name ~= "" then self.typed[#self.typed + 1] = { name = name, at = now } end
end

--- Take back a whisper still waiting, e.g. a knock its "H" has answered.
function Social:TakeWhisper(key, purpose)
  for i, t in ipairs(self.outgoing) do
    if t.key == key and (not purpose or t.purpose == purpose) then
      table.remove(self.outgoing, i)
      return t
    end
  end
  return nil
end

--[[ Whispers that went WHISPER_WAIT without a bounce: the server took them
     for a player who is online. Returned (oldest first) for the glue to say
     so, and dropped, with the memories the chat filter reads. ]]
function Social:SweepWhispers(now)
  local done
  for i = #self.outgoing, 1, -1 do
    local t = self.outgoing[i]
    if now - t.at > Social.WHISPER_WAIT then
      table.remove(self.outgoing, i)
      done = done or {}
      table.insert(done, 1, t)
    end
  end
  for _, list in ipairs({ self.attempts, self.typed }) do
    for i = #list, 1, -1 do
      if now - list[i].at > Social.WHISPER_WAIT then table.remove(list, i) end
    end
  end
  return done
end

--- Can this player be challenged from here, as far as their card says?
function Social.InDuelRange(entry, here)
  local d = Social.Distance(entry, here)
  return d ~= nil and d <= Social.DUEL_RANGE
end

-- ================================================================== beacons

--[[ The distribution to say a beacon on, or nil while every one is refused.
     Tried in order; one the client REFUSES is "dead" and one that accepted
     the line but never brought it back is "deaf", each for REPROBE seconds.
     With nothing better left, a deaf one is still used (a client that delivers
     to others but not to the sender looks the same) and the state is "silent";
     with every one dead it is "refused". Either turns the glance fallback on. ]]
function Social:Channel(now)
  local fallback
  for i, ch in ipairs(Social.CHANNELS) do
    local dead, deaf = self.dead[ch], self.deaf[ch]
    if dead and now - dead >= Social.REPROBE then self.dead[ch] = nil; dead = nil end
    if deaf and now - deaf >= Social.REPROBE then self.deaf[ch] = nil; deaf = nil end
    if not dead then
      if not deaf then
        if self.channelIndex ~= i then
          self.channelIndex, self.misses, self.echoDue = i, 0, nil
          self.broadcast = "unknown"
        end
        return ch
      end
      fallback = fallback or i
    end
  end
  if fallback then
    self.channelIndex, self.broadcast = fallback, "silent"
    return Social.CHANNELS[fallback]
  end
  self.broadcast = "refused"
  return nil
end

--[[ Is it time? `ctx.eligible` is the glue's verdict on everything WoW knows
     (outdoors, alive, not in a duel, willing to be seen) -- a value, or a
     function asked only once the clock says a beacon is due, so the dozen API
     calls behind it run a few times a minute, not every tick. `here` may be nil. ]]
function Social:ShouldBeacon(now, here, ctx)
  if not ctx then return false end
  if not self:Due(now, here) then return false end
  local eligible = ctx.eligible
  if type(eligible) == "function" then eligible = eligible() end
  return eligible and true or false
end

function Social:Due(now, here)
  if not self:Channel(now) then return false end
  if not self.lastBeaconAt then return true end
  -- an answer to a newcomer, but never two beacons inside five seconds: a
  -- crowd arriving together is answered together
  if self.replyAt and now >= self.replyAt and now - self.lastBeaconAt >= 5 then return true end
  local elapsed = now - self.lastBeaconAt
  if elapsed < Social.BEACON_FLOOR then return false end
  local moved
  if here and self.lastBeaconPos and here.instance == self.lastBeaconPos.instance then
    local dx, dy = here.x - self.lastBeaconPos.x, here.y - self.lastBeaconPos.y
    moved = math.sqrt(dx * dx + dy * dy)
  end
  if moved and moved >= Social.MOVE_YARDS then return true end
  local interval = (moved and moved <= Social.STILL_YARDS) and Social.BEACON_STILL or Social.BEACON_MOVING
  if self.count >= Social.CROWD then interval = interval * 2 end
  return elapsed >= interval + (self.jitter or 0)
end

--[[ A beacon went out (or was refused). `outcome` is Transport.Outcome's word:
     "sent", "throttled" or "failed". `jitter` (seconds) spreads the next one so
     a crowd does not all speak on the same beat. ]]
function Social:NoteBeacon(now, here, outcome, jitter)
  self.replyAt = nil
  if outcome == "throttled" then
    self.lastBeaconAt = now      -- wait a full floor before asking again
    return
  end
  local ch = Social.CHANNELS[self.channelIndex]
  if outcome == "failed" then
    self.dead[ch] = now
    self.lastBeaconAt = nil      -- the next distribution is tried at once
    self:Channel(now)
    return
  end
  self.sent = self.sent + 1
  self.lastBeaconAt, self.lastBeaconPos, self.jitter = now, here, jitter or 0
  if self.broadcast ~= "ok" then self.echoDue = now + Social.ECHO_WAIT end
end

--[[ Anything heard on the beacon distribution -- ours coming back ("own"), or
     another player's beacon ("other") -- proves it carries. Only on the
     distribution in use: a late line on one we have left proves nothing about
     this one (2026-12-13). `kind` and `now` are kept for /fh nearby, which
     says what the "working" rests on. ]]
function Social:NoteEcho(channel, kind, now)
  local current = Social.CHANNELS[self.channelIndex]
  if channel and channel ~= current then return false end
  self.broadcast, self.misses, self.echoDue = "ok", 0, nil
  self.deaf[current] = nil
  if kind then self.echoKind, self.echoAt = kind, now end
  return true
end

--- Our beacon never came back. Twice running, and the distribution is deaf.
function Social:CheckEcho(now)
  if not self.echoDue or now < self.echoDue then return end
  self.echoDue = nil
  if self.broadcast == "ok" then return end
  self.misses = self.misses + 1
  if self.misses < Social.ECHO_MISSES then return end
  self.misses = 0
  local was = self.channelIndex
  self.deaf[Social.CHANNELS[was]] = now
  self:Channel(now)
  if self.channelIndex ~= was then self.lastBeaconAt = nil end
end

--- Mouse-over questions are only asked while beacons are not known to work.
function Social:GlanceMode()
  return self.broadcast == "silent" or self.broadcast == "refused"
end

--- A new player's beacon is answered with one of ours, shortly (`delay`).
function Social:PlanReply(now, entry, delay)
  local at = self.replied[entry.key]
  if at and now - at < Social.REPLY_COOLDOWN then return false end
  self.replied[entry.key] = now
  local when = now + (delay or 1)
  if not self.replyAt or when < self.replyAt then self.replyAt = when end
  return true
end

--- May we whisper a glance question to this player now?
function Social:MayGlance(now, guid)
  if not guid or not self:GlanceMode() then return false end
  if self.nearby[guid] then return false end
  if self.lastGlance and now - self.lastGlance < Social.GLANCE_GAP then return false end
  local at = self.asked[guid]
  if at and now - at < Social.GLANCE_COOLDOWN then return false end
  self.asked[guid], self.lastGlance = now, now
  return true
end

--- One knock per player per KNOCK_COOLDOWN, either way.
function Social:MayKnock(now, key)
  local at = self.knocks[key]
  if at and now - at < Social.KNOCK_COOLDOWN then return false end
  self.knocks[key] = now
  return true
end

-- ======================================================== the self-test

--[[ /fh nearby selftest (2026-12-13). The owner has no second account, and
     the three things nobody has seen -- how the zone channel spells a sender,
     whether "First-Last" can be whispered, and how Forever spells a name in
     "No player named ..." -- can mostly be learned by one client talking to
     itself, because a client receives its own addon lines.

       1. our own beacon comes back on the zone channel: its sender string is
          exactly what other clients see for us (Echo);
       2. one "T" probe is whispered to each form of our own name, a second
          apart, and each either arrives (with the sender a whisper carries),
          bounces (with the server's spelling), or neither (Arrived, System);
       3. one probe goes to a name that cannot exist, for the not-found line.

     Plain data, fed by the glue: the clock, the echo, arrivals and system
     lines. Nothing here sends anything; Next says what to send and when. ]]
--[[ Seconds to wait for our beacon to come back. 3 was too short on Forever
     (2026-12-13: the echo came, but after the test had stopped looking): the
     beacon leaves at the next tick, and a channel line is not instant. ]]
Social.SELFTEST_ECHO_WAIT  = 8
Social.SELFTEST_PROBE_WAIT = 3    -- seconds a probe has to arrive or bounce
Social.SELFTEST_GAP        = 0.9  -- probes about a second apart
Social.SELFTEST_LIMIT      = 30   -- however it went, a report by then
Social.SELFTEST_BOGUS      = "Zzfhselftest-Qq"
Social.SELFTEST_FORMS = {
  a = "your card's name", b = "the channel sender as it arrived", c = "the sender with hyphens",
  d = "the first name alone", e = "first and last with a space",
}

local SelfTest = {}
SelfTest.__index = SelfTest
Social.SelfTestMeta = SelfTest

--[[ `info` = { first, last, realm, address, echoSender, echoChannel } -- plain
     strings from the glue; an echo heard earlier this session saves waiting. ]]
function Social.NewSelfTest(now, info)
  local st = setmetatable({ startedAt = now, info = info or {}, other = {} }, SelfTest)
  if st.info.echoSender then
    st.echo = { sender = st.info.echoSender, channel = st.info.echoChannel, earlier = true,
                ago = st.info.echoAgo }
  end
  return st
end

--- The beacon the test brought forward went out (or was refused): `outcome`.
function SelfTest:BeaconSent(now, channel, outcome)
  if not self.beacon then self.beacon = { at = now, channel = channel, outcome = outcome } end
end

--[[ Our own beacon came back. Even after the probes were planned: it is still
     the answer to line 2, and its forms are probed late rather than never --
     the test used to drop such an echo, and then reported "did not come back"
     beside a broadcast that its very arrival had just marked "ok". ]]
function SelfTest:Echo(now, sender, channel)
  if self.echo or type(sender) ~= "string" then return end
  self.echo = { sender = sender, channel = channel, at = now, late = self.probes ~= nil }
  if self.probes then
    self:AddProbe("b", sender)
    self:AddProbe("c", (sender:gsub("%s+", "-")))
  end
end

--- One more address to probe, or one more label on an address already listed.
function SelfTest:AddProbe(label, addr)
  if type(addr) ~= "string" or addr == "" then return end
  for _, p in ipairs(self.probes) do
    if p.address:lower() == addr:lower() then p.labels[#p.labels + 1] = label; return end
  end
  self.probes[#self.probes + 1] = { id = #self.probes + 1, address = addr, labels = { label } }
end

--[[ The probes, once the echo is in or its wait is over: each form of our
     name, the same address only once (its labels merged), then the bogus
     name. ]]
function SelfTest:Plan(now)
  if self.probes then return end
  if not self.echo and now - self.startedAt < Social.SELFTEST_ECHO_WAIT then return end
  local info = self.info
  self.probes = {}
  self:AddProbe("a", info.address)
  local sender = self.echo and self.echo.sender
  self:AddProbe("b", sender)
  if sender then self:AddProbe("c", (sender:gsub("%s+", "-"))) end
  self:AddProbe("d", info.first)
  if info.first and type(info.last) == "string" and info.last ~= "" then self:AddProbe("e", info.first .. " " .. info.last) end
  self.probes[#self.probes + 1] = { id = #self.probes + 1, address = Social.SELFTEST_BOGUS, labels = { "bogus" }, bogus = true }
end

--- The probe to whisper now, or nil (one about every second).
function SelfTest:Next(now)
  self:Plan(now)
  if not self.probes then return nil end
  if self.lastSentAt and now - self.lastSentAt < Social.SELFTEST_GAP then return nil end
  for _, p in ipairs(self.probes) do
    if not p.sentAt then
      p.sentAt, self.lastSentAt = now, now
      return p
    end
  end
  return nil
end

--- The client would not send it at all.
function SelfTest:Refused(p)
  if p and not p.result then p.result = "refused" end
end

--- Probe `id` came back to us as a whisper from `sender`.
function SelfTest:Arrived(now, id, sender)
  local p = self.probes and self.probes[id]
  if p and p.sentAt and not p.result then
    p.result, p.sender = "arrived", sender
    return p
  end
end

--[[ A system line arrived while the test ran. `name` is what NotFoundName
     read from it (nil when it is no "no such player"), `hidden` whether the
     chat filter kept it out of the chat window. A bounce of one of our probes
     is matched to it (exact spelling first, then loosely); anything else is
     kept, a few of them, in case Forever words the bounce differently. ]]
function SelfTest:System(now, text, name, hidden)
  if name and self.probes then
    for pass = 1, 2 do
      for _, p in ipairs(self.probes) do
        if p.sentAt and not p.result and now - p.sentAt <= Social.SELFTEST_PROBE_WAIT + 1 then
          local match = pass == 1 and squash(name) == squash(p.address)
                        or pass == 2 and Social.SameAddress(name, p.address)
          if match then
            p.result, p.printed, p.text, p.hidden = "bounced", name, text, hidden and true or false
            return p
          end
        end
      end
    end
  end
  if #self.other < 4 and type(text) == "string" then self.other[#self.other + 1] = text:sub(1, 120) end
  return nil
end

--- Every probe sent, and each arrived, bounced or waited out?
function SelfTest:Done(now)
  if now - self.startedAt >= Social.SELFTEST_LIMIT then return true end
  if not self.probes then return false end
  for _, p in ipairs(self.probes) do
    if not p.sentAt then return false end
    if not p.result and now - p.sentAt < Social.SELFTEST_PROBE_WAIT then return false end
  end
  return true
end

local function probeFor(st, label)
  for _, p in ipairs(st.probes or {}) do
    for _, l in ipairs(p.labels) do if l == label then return p end end
  end
end

--[[ One line in plain words. `noEcho` is the glue's reason when our beacon
     never came back. ]]
function SelfTest:Verdict(noEcho)
  local a, b = probeFor(self, "a"), probeFor(self, "b")
  local reached, real = {}, 0
  for _, p in ipairs(self.probes or {}) do
    if not p.bogus then
      real = real + 1
      if p.result == "arrived" then reached[#reached + 1] = p end
    end
  end
  local cardLine = a and (a.result == "arrived" and (" '%s' (your card's name) does reach you."):format(a.address)
    or (" '%s' (your card's name) did NOT reach you."):format(a.address)) or ""
  if not self.echo then
    return ("Could not test the channel: %s.%s If the player you could not knock was the other faction, that is the likely cause.")
      :format(noEcho or "our beacon did not come back", cardLine)
  end
  if real > 0 and #reached == real then
    return "Every form reached you - addressing is fine; the earlier failure was probably the other player being gone."
  end
  if #reached == 0 then
    return "No form reached you - this client may not deliver whispers to yourself, so this test cannot judge addressing."
  end
  if b and b.result == "arrived" then
    return ("Channel sender '%s' is whisperable - Knock can use it as it arrives."):format(b.address)
  end
  -- the first that worked, in the order Knock tries them: the card, then the hyphenated sender
  local good = (a and a.result == "arrived" and a) or (probeFor(self, "c") and probeFor(self, "c").result == "arrived"
    and probeFor(self, "c")) or reached[1]
  return ("Channel sender '%s' is NOT whisperable; '%s' is - Knock will use it."):format(b and b.address or "?", good.address)
end

local function q(s) if s == nil then return "(none)" end return '"' .. tostring(s) .. '"' end
local function yesno(v) return v and "yes" or "no" end

--[[ The report, as lines of plain text, and the verdict. `ctx` (from the
     glue, plain strings and numbers): date, channel, noEcho, global, apis
     (list of "name yes|no"), filter, hook, layer, heard, unsure, unreachable. ]]
function SelfTest:Report(ctx)
  ctx = ctx or {}
  local info, L = self.info, {}
  L[#L + 1] = "Forever Hearthstone nearby self-test" .. (ctx.date and (", " .. ctx.date) or "")
  L[#L + 1] = ("1 Names: UnitName = %s, %s; realm %s; faction %s; card address %s.")
    :format(q(info.first), q(info.last), q(info.realm), q(info.faction), q(info.address))
  --[[ Line 2 says which case it was: an echo heard before the test; the
       test's beacon going out and coming back (or not) N seconds later; or
       the beacon never sent, and why. ]]
  local channel, echo, beacon = tostring(ctx.channel or "none"), self.echo, self.beacon
  local function into(t) return t - self.startedAt end
  if echo and echo.earlier then
    L[#L + 1] = ("2 Channel: %s; our own beacon came back%s on %s, from sender %s (heard before the test).")
      :format(channel, echo.ago and (" %ds before the test"):format(math.floor(echo.ago + 0.5)) or "",
              tostring(echo.channel or "?"), q(echo.sender))
  elseif echo then
    local sentPart = beacon and (" went out %.1fs into the test (%s) and"):format(into(beacon.at), tostring(beacon.outcome)) or ""
    local back = beacon and (" %.1fs later"):format(echo.at - beacon.at) or (" %.1fs into the test"):format(into(echo.at))
    L[#L + 1] = ("2 Channel: %s; our beacon%s came back%s on %s, from sender %s%s.")
      :format(channel, sentPart, back, tostring(echo.channel or "?"), q(echo.sender),
              echo.late and " (after the probes were planned: its forms were probed late)" or "")
  elseif beacon and beacon.outcome == "sent" then
    L[#L + 1] = ("2 Channel: %s; our beacon went out %.1fs into the test and nothing came back in %ds.")
      :format(channel, into(beacon.at), math.floor((ctx.now or beacon.at) - beacon.at + 0.5))
  elseif beacon then
    L[#L + 1] = ("2 Channel: %s; our beacon was not sent: the client answered %s.")
      :format(channel, tostring(beacon.outcome))
  else
    L[#L + 1] = ("2 Channel: %s; our beacon was not sent: %s.")
      :format(channel, tostring(ctx.noEcho or "it was not due"))
  end
  L[#L + 1] = "3 Whispers to yourself, one addon line each:"
  local bogus
  for _, p in ipairs(self.probes or {}) do
    if p.bogus then
      bogus = p
    else
      local forms = {}
      for i, l in ipairs(p.labels) do forms[i] = l .. " " .. (Social.SELFTEST_FORMS[l] or l) end
      local what
      if p.result == "arrived" then what = "arrived, from sender " .. q(p.sender)
      elseif p.result == "bounced" then
        what = ("bounced: the server spelled it %s%s"):format(q(p.printed), p.hidden and " (kept out of chat)" or "")
      elseif p.result == "refused" then what = "the client refused to send it"
      elseif p.sentAt then what = ("nothing came back in %ds"):format(Social.SELFTEST_PROBE_WAIT)
      else what = "not sent (the test ran out of time)" end
      L[#L + 1] = ("  %s [%s]: %s"):format(q(p.address), table.concat(forms, "; "), what)
    end
  end
  if not self.probes then L[#L + 1] = "  none sent: the test ran out of time" end
  if bogus and bogus.result == "bounced" then
    L[#L + 1] = ("4 Not-found: whispered %s; the server said %s. Global: %s. Name read: %s; exact spelling: %s; matched to what we sent: %s; kept out of chat: %s.")
      :format(q(bogus.address), q(bogus.text), q(ctx.global or "(missing)"), q(bogus.printed),
              yesno(bogus.printed == bogus.address), yesno(Social.SameAddress(bogus.printed, bogus.address)), yesno(bogus.hidden))
  elseif bogus and bogus.result == "arrived" then
    L[#L + 1] = ("4 Not-found: whispered %s, and it ARRIVED - something answers to that name."):format(q(bogus.address))
  elseif bogus and bogus.sentAt then
    L[#L + 1] = ("4 Not-found: whispered %s; nothing came back in %ds - Forever is silent on failed addon whispers, so the \"No player named\" line the player saw came from something else. Global: %s.")
      :format(q(bogus.address), Social.SELFTEST_PROBE_WAIT, q(ctx.global or "(missing)"))
  else
    L[#L + 1] = "4 Not-found: not tested (the test ran out of time)."
  end
  if #self.other > 0 then
    local o = {}
    for i, t in ipairs(self.other) do o[i] = q(t) end
    L[#L + 1] = "  Other system lines during the test: " .. table.concat(o, " | ")
  end
  L[#L + 1] = ("5 APIs: %s. Chat filter registered: %s. Typed-whisper hook: %s.")
    :format(table.concat(ctx.apis or {}, ", "), yesno(ctx.filter), yesno(ctx.hook))
  L[#L + 1] = ("  Layer marks: %s. Players heard: %d, layer unconfirmed: %d, unreachable: %d.")
    :format(tostring(ctx.layer or "none"), ctx.heard or 0, ctx.unsure or 0, ctx.unreachable or 0)
  local verdict = self:Verdict(ctx.noEcho)
  L[#L + 1] = "Verdict: " .. verdict
  return L, verdict
end

-- =================================================================== pop-up

--- The nearest POPUP_TIERS ring this player is in (1 = farthest), or nil.
function Social.PopupTier(e, here)
  local tiers = Social.POPUP_TIERS
  if e.via == "glance" then return #tiers end    -- you were looking at them
  local d = Social.Distance(e, here)
  if not d then return nil end
  local tier
  for i, r in ipairs(tiers) do if d <= r then tier = i end end
  return tier
end

--[[ Who should be announced now, if anyone. `ctx`:
       enabled  the player wants pop-ups
       busy     combat, a match or the pack room -- wait, do not lose them
       blocked  function(name) -> true to leave a player out
     Returns { rows = {up to POPUP_ROWS entries, most recent first}, more = N,
     total, closer } and marks those players announced, or nil.

       * a stranger: when they first come into a ring, then again each time
         they come into a nearer one (CLOSER_GAP apart, so a rider closing in
         is said twice or three times, not once a second), and afresh after
         ANNOUNCE_COOLDOWN;
       * a party member (e.party): once a session, at whatever distance, and
         never if they were already announced before they joined. Your group
         knows you play -- the pop-up only has to say so once. ]]
--[[ A party member's one announcement a session holds while they are in the
     group: kept fresh, ring included, so that LEAVING the group is no news
     (2026-12-13: their ring was never recorded, so the tick after they left
     the stranger rule read it as "getting closer" and popped them again).
     Their normal re-announce window starts when they leave. ]]
function Social:KeepPartyAnnounced(now, here)
  for key, e in pairs(self.nearby) do
    if e.party and self.partyAlerted[key] then
      self.announced[key] = now
      local tier = Social.PopupTier(e, here) or 0
      if tier > (self.announcedTier[key] or 0) then self.announcedTier[key] = tier end
    end
  end
end

function Social:PopupDue(now, here, ctx)
  self:KeepPartyAnnounced(now, here)
  ctx = ctx or {}
  if not ctx.enabled or ctx.busy then return nil end
  local since = self.lastPopup and now - self.lastPopup or math.huge
  if since < Social.CLOSER_GAP then return nil end
  local fresh, closer = {}, {}
  for key, e in pairs(self.nearby) do
    --[[ never someone we cannot reach; someone not confirmed on our layer IS
         announced ("someone nearby should exist", the owner, 2026-12-13) --
         the row says "may be on another layer" and its button is Knock ]]
    if not (ctx.blocked and ctx.blocked(e.name)) and not self.unreachable[key] and not self:OtherFaction(e) then
      local at = self.announced[key]
      local list
      if e.party then
        if not self.partyAlerted[key] and not at then list = fresh end
        if at then self.partyAlerted[key] = true end
      else
        local tier = Social.PopupTier(e, here)
        if tier then
          if not at or now - at >= Social.ANNOUNCE_COOLDOWN then list = fresh
          elseif tier > (self.announcedTier[key] or 0) then list = closer end
        end
        e.popupTier = tier
      end
      if list then
        e.distance = Social.Distance(e, here)
        list[#list + 1] = e
      end
    end
  end
  if since < Social.POPUP_GAP then fresh = {} end   -- newcomers wait their turn
  local onlyCloser = #fresh == 0
  for _, e in ipairs(closer) do fresh[#fresh + 1] = e end
  if #fresh == 0 then return nil end
  table.sort(fresh, function(a, b)
    if a.firstHeard ~= b.firstHeard then return a.firstHeard > b.firstHeard end
    return tostring(a.name) < tostring(b.name)
  end)
  local rows = {}
  for i, e in ipairs(fresh) do
    self.announced[e.key] = now
    if e.party then
      self.partyAlerted[e.key] = true
      self.announcedTier[e.key] = math.max(self.announcedTier[e.key] or 0, Social.PopupTier(e, here) or 0)
    else self.announcedTier[e.key] = e.popupTier end
    if i <= Social.POPUP_ROWS then rows[i] = e end
  end
  self.lastPopup = now
  return { rows = rows, more = math.max(0, #fresh - Social.POPUP_ROWS), total = #fresh,
           closer = onlyCloser or nil }
end

-- ==================================================================== guild

local function standing(rec)
  if rec.rank == 0 then return 1e6 - math.min(999999, rec.legend or 999999) end
  return ns.Ladder and ns.Ladder.Standing(rec.rank, rec.stars) or (25 - rec.rank)
end

--[[ Keep what a guildmate reported. `store` is the saved table for one guild
     (name -> record); `wall` is the calendar clock (time()), which is what
     survives a logout; `now` is this session's clock, for "online". ]]
function Social.GuildMerge(store, name, m, wall, now)
  if type(name) ~= "string" or name == "" then return nil end
  -- one row per character: a name that changed form (Forever's first and
  -- last names) must not leave the old row beside the new one
  if m.guid then
    for other, r in pairs(store) do
      if other ~= name and type(r) == "table" and r.guid == m.guid then store[other] = nil end
    end
  end
  local rec = store[name] or {}
  rec.guid = m.guid
  rec.class = m.class
  rec.rank, rec.stars, rec.legend = m.rank, m.stars or 0, m.legend
  rec.wins, rec.losses = m.wins or 0, m.losses or 0
  rec.seen = wall
  rec.heard = now
  store[name] = rec
  return rec
end

--- Forget members not heard from in GUILD_KEEP_DAYS, and the stalest past the cap.
function Social.GuildPrune(store, wall)
  local names = {}
  for name, rec in pairs(store) do
    if type(rec) ~= "table" or type(rec.seen) ~= "number"
       or wall - rec.seen > Social.GUILD_KEEP_DAYS * 86400 then
      store[name] = nil
    else
      rec.heard = nil            -- "online" is this session's, never a saved fact
      names[#names + 1] = name
    end
  end
  if #names > Social.GUILD_MAX then
    table.sort(names, function(a, b) return store[a].seen > store[b].seen end)
    for i = Social.GUILD_MAX + 1, #names do store[names[i]] = nil end
  end
end

--[[ The board: best first. Legend above everyone (a lower Legend number is
     better), then by rank and stars, then by name so the order never shuffles.
     Each row: { name, class, rank, stars, legend, wins, losses, online, me }. ]]
function Social.GuildList(store, now, myGuid)
  local out = {}
  for name, rec in pairs(store) do
    if type(rec) == "table" and knownClass(rec.class) and int(rec.rank, 0, 25) then
      out[#out + 1] = {
        name = name, class = rec.class, rank = rec.rank, stars = rec.stars or 0,
        legend = rec.legend, wins = rec.wins or 0, losses = rec.losses or 0,
        online = rec.heard ~= nil and now ~= nil and now - rec.heard <= Social.GUILD_ONLINE,
        me = myGuid ~= nil and rec.guid == myGuid,
      }
    end
  end
  table.sort(out, function(a, b)
    local sa, sb = standing(a), standing(b)
    if sa ~= sb then return sa > sb end
    return a.name < b.name
  end)
  return out
end

return Social
