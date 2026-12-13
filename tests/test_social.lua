--[[ tests/test_social.lua -- players nearby, the pop-up, and the guild ladder.

  The first half drives Client/Social.lua as plain data: the clock, positions
  and rolls are all passed in, so the beacon schedule, the channel fallback,
  who is announced and how the guild board sorts are tested exactly.

  The second half loads Client/UI/Social.lua against the strict WoW stub, so
  building the Social window and the pop-up proves every call they make exists
  on the Mainline surface, and the wire is the real one: lines go out through
  C_ChatInfo.SendAddonMessage and come in as CHAT_MSG_ADDON.

  WHAT IT CANNOT PROVE: that Forever carries an addon message on YELL or SAY
  outdoors. Nothing headless can -- which is why the code finds out for itself
  (Social:CheckEcho) and /fh nearby reports the answer.
]]
local H = require("tests.harness")
local Stub = require("tests.wowstub")

local function card(S, kind, guid, class, rank, x, y, legend)
  return S.Decode(S.Card(kind, { guid = guid, class = class, rank = rank, legend = legend },
                         x and { x = x, y = y, instance = 0 } or nil))
end

H.suite("social: a card survives the wire, and junk does not", function(ns, H)
  local S = ns.Social
  local raw = S.Card("B", { guid = "Player-1-0A", class = "MAGE", rank = 12 }, { x = -8913.4, y = 563.6, instance = 0 })
  H.ok(#raw < 80, "a beacon is a short line (" .. #raw .. " bytes)")
  local m = S.Decode(raw)
  H.eq(m.kind, "B"); H.eq(m.guid, "Player-1-0A"); H.eq(m.class, "MAGE"); H.eq(m.rank, 12)
  H.eq(m.x, -8913); H.eq(m.y, 564); H.eq(m.instance, 0)
  local legend = S.Decode(S.Card("A", { guid = "Player-1-0B", class = "DRUID", rank = 0, legend = 412 }))
  H.eq(legend.legend, 412); H.eq(legend.x, nil, "a card may carry no position")
  H.eq(S.Decode("B;1;Player-1-0A;DEATHKNIGHT;12;;1;2;0"), nil, "a class this game does not have")
  H.eq(S.Decode("B;1;Player-1-0A;MAGE;99;;1;2;0"), nil, "a rank off the ladder")
  H.eq(S.Decode("B;2;Player-1-0A;MAGE;12;;1;2;0"), nil, "a later version is not guessed at")
  H.eq(S.Decode("Z;1;x"), nil); H.eq(S.Decode(""), nil); H.eq(S.Decode(nil), nil)
  H.eq(S.Decode(("B;1;" .. ("x"):rep(300))), nil, "an overlong line")
  H.eq(S.Decode("B;1;bad guid!;MAGE;3;;1;2;0").guid, nil, "a malformed GUID is dropped, not kept")
  local g = S.Decode(S.GuildLine({ guid = "Player-1-0C", class = "ROGUE", rank = 5, stars = 3, wins = 10, losses = 4 }))
  H.eq(g.kind, "G"); H.eq(g.stars, 3); H.eq(g.wins, 10); H.eq(g.losses, 4)
  H.eq(S.Decode(S.Encode("R")).kind, "R")
end)

H.suite("social: nearby players are listed nearest first and forgotten when silent", function(ns, H)
  local S = ns.Social
  local s = S.New()
  local here = { x = 0, y = 0, instance = 0 }
  local far, isNew = s:Hear(10, "Far", card(S, "B", "G-FAR", "MAGE", 20, 60, 0), "beacon")
  H.ok(isNew)
  s:Hear(20, "Near", card(S, "B", "G-NEAR", "PRIEST", 8, 3, 4), "beacon")
  s:Hear(30, "Nofix", card(S, "B", "G-NOFIX", "ROGUE", 15), "beacon")
  local _, again = s:Hear(40, "Far", card(S, "B", "G-FAR", "MAGE", 19, 60, 0), "beacon")
  H.notOk(again, "hearing someone again is not meeting them again")
  H.eq(far.rank, 19, "but their card is the latest one")
  H.eq(s.count, 3)
  -- (Far beacons every 30 s, so Far is kept about two of those gaps: Social.KeepFor)
  H.eq(S.KeepFor(far), S.KEEP_MIN)
  local list = s:List(here)
  H.eq(list[1].name, "Near"); H.eq(list[2].name, "Far"); H.eq(list[3].name, "Nofix", "no fix sorts last")
  H.eq(list[1].distance, 5)
  H.ok(S.InDuelRange(list[1], here)); H.notOk(S.InDuelRange(list[2], here)); H.notOk(S.InDuelRange(list[3], here))
  H.eq(S.Distance(far, { x = 0, y = 0, instance = 1 }), nil, "another continent is no distance at all")
  H.eq(#s:List(here, function(name) return name == "Near" end), 2, "a blocked player is left out")
  H.eq(s:Expire(41 + S.KEEP_MIN), 1, "Far, who beacons often, goes after two missed beacons or so")
  H.eq(s.count, 2)
  H.eq(s:Expire(31 + S.EXPIRE), 2, "the two heard only once go after EXPIRE")
  H.eq(s.count, 0)
end)

H.suite("social: the beacon schedule is slow, and quicker only for travel and newcomers", function(ns, H)
  local S = ns.Social
  local s = S.New()
  local yes, no = { eligible = true }, { eligible = false }
  local at = function(x) return { x = x, y = 0, instance = 0 } end
  H.notOk(s:ShouldBeacon(0, at(0), no), "never while not eligible (hidden, in a duel, in an instance)")
  H.ok(s:ShouldBeacon(0, at(0), yes), "the first one goes at once")
  s:NoteBeacon(0, at(0), "sent", 0)
  H.eq(s.sent, 1)
  H.notOk(s:ShouldBeacon(S.BEACON_FLOOR - 1, at(500), yes), "never inside the floor, however far you rode")
  H.ok(s:ShouldBeacon(S.BEACON_FLOOR, at(S.MOVE_YARDS), yes), "40 yards on earns one")
  H.notOk(s:ShouldBeacon(S.BEACON_MOVING - 1, at(20), yes))
  H.ok(s:ShouldBeacon(S.BEACON_MOVING, at(20), yes), "travelling: every 45 seconds")
  H.notOk(s:ShouldBeacon(S.BEACON_STILL - 1, at(1), yes))
  H.ok(s:ShouldBeacon(S.BEACON_STILL, at(1), yes), "standing still: every 90")
  for i = 1, S.CROWD do s:Hear(1, "P" .. i, card(S, "B", "G-" .. i, "MAGE", 20, 5, 5), "beacon") end
  H.notOk(s:ShouldBeacon(S.BEACON_STILL, at(1), yes), "in a crowd the interval doubles")
  H.ok(s:ShouldBeacon(S.BEACON_STILL * 2, at(1), yes))
  -- a newcomer is answered within seconds, once
  local e = s:Hear(20, "New", card(S, "B", "G-NEW", "DRUID", 9, 1, 1), "beacon")
  H.ok(s:PlanReply(20, e, 1))
  H.notOk(s:PlanReply(25, e, 1), "one answer per player per minute")
  H.notOk(s:ShouldBeacon(20.5, at(1), yes)); H.ok(s:ShouldBeacon(21, at(1), yes))
  s:NoteBeacon(21, at(1), "sent", 0)
  H.notOk(s:ShouldBeacon(22, at(1), yes), "and the plan is spent")
  local other = s:Hear(22, "New2", card(S, "B", "G-NEW2", "DRUID", 9, 1, 1), "beacon")
  s:PlanReply(22, other, 0.5)
  H.notOk(s:ShouldBeacon(23, at(1), yes), "two newcomers a second apart do not get two beacons")
  H.ok(s:ShouldBeacon(26, at(1), yes))
end)

H.suite("social: a client that will not carry beacons is found out", function(ns, H)
  local S = ns.Social
  local here = { x = 0, y = 0, instance = 0 }
  -- refused outright: YELL, then SAY, then the zone channel, then nothing
  local s = S.New()
  H.eq(s:Channel(0), "YELL")
  s:NoteBeacon(0, here, "failed")
  H.eq(s:Channel(0), "SAY"); H.ok(s:ShouldBeacon(0, here, { eligible = true }), "the next one is tried at once")
  s:NoteBeacon(0, here, "failed")
  H.eq(s:Channel(0), "CHANNEL", "Forever: say and yell refused, so the zone channel")
  H.notOk(s:GlanceMode(), "which may yet work")
  s:NoteBeacon(0, here, "sent"); s:NoteEcho()
  H.eq(s.broadcast, "ok"); H.eq(s:Channel(100), "CHANNEL")
  -- ten minutes on the refused ones are tried again, fail again, and it is back on the channel
  H.eq(s:Channel(S.REPROBE), "YELL", "tried again later, in case the place mattered")
  s:NoteBeacon(S.REPROBE, here, "failed"); s:NoteBeacon(S.REPROBE, here, "failed")
  H.eq(s:Channel(S.REPROBE), "CHANNEL")
  -- and if that is refused too, nothing is left
  s:NoteBeacon(S.REPROBE, here, "failed")
  H.eq(s.broadcast, "refused"); H.eq(s:Channel(S.REPROBE + 1), nil); H.ok(s:GlanceMode())
  H.notOk(s:ShouldBeacon(S.REPROBE + 100, here, { eligible = true }))
  -- accepted but never heard back: two misses each, then the glance fallback
  s = S.New()
  local t = 0
  for _, expect in ipairs({ "SAY", "CHANNEL" }) do
    for _ = 1, S.ECHO_MISSES do
      s:NoteBeacon(t, here, "sent"); s:CheckEcho(t + S.ECHO_WAIT); t = t + 60
    end
    H.eq(s:Channel(t), expect); H.notOk(s:GlanceMode())
  end
  for _ = 1, S.ECHO_MISSES do
    s:NoteBeacon(t, here, "sent"); s:CheckEcho(t + S.ECHO_WAIT); t = t + 60
  end
  H.eq(s.broadcast, "silent"); H.ok(s:GlanceMode())
  H.eq(s:Channel(t), "YELL", "unheard everywhere: the first is kept")
  H.ok(s:ShouldBeacon(t + 200, here, { eligible = true }), "beacons continue: others may still hear them")
  s:NoteEcho()
  H.eq(s.broadcast, "ok"); H.notOk(s:GlanceMode(), "one line heard on it proves it")
  -- heard back in time: confirmed, and never doubted again
  s = S.New()
  s:NoteBeacon(0, here, "sent"); s:NoteEcho(); s:CheckEcho(10)
  H.eq(s.broadcast, "ok"); H.eq(s.misses, 0)
  -- throttled is not a verdict on the channel
  s = S.New()
  s:NoteBeacon(0, here, "throttled")
  H.eq(s:Channel(0), "YELL"); H.eq(s.sent, 0)
  -- the glance and knock limits
  s = S.New(); s.broadcast = "silent"
  H.ok(s:MayGlance(0, "G-1")); H.notOk(s:MayGlance(1, "G-2"), "one question every few seconds")
  H.ok(s:MayGlance(S.GLANCE_GAP, "G-2")); H.notOk(s:MayGlance(100, "G-1"), "and one per player per half hour")
  H.notOk(s:MayGlance(100, nil))
  H.ok(s:MayKnock(0, "k")); H.notOk(s:MayKnock(S.KNOCK_COOLDOWN - 1, "k")); H.ok(s:MayKnock(S.KNOCK_COOLDOWN, "k"))
end)

H.suite("social: the pop-up names the newest three, once each, and waits its turn", function(ns, H)
  local S = ns.Social
  local s = S.New()
  local here = { x = 0, y = 0, instance = 0 }
  local on = { enabled = true }
  H.eq(s:PopupDue(0, here, on), nil, "nobody near, nothing to say")
  s:Hear(1, "TooFar", card(S, "B", "G-FAR", "MAGE", 20, S.POPUP_TIERS[1] + 20, 0), "beacon")
  s:Hear(2, "Nofix", card(S, "B", "G-NF", "MAGE", 20), "beacon")
  H.eq(s:PopupDue(3, here, on), nil, "out of range, or no fix: listed under Social, not announced")
  s:Hear(4, "Ann", card(S, "B", "G-A", "MAGE", 20, 10, 0), "beacon")
  H.eq(s:PopupDue(5, here, { enabled = false }), nil, "switched off")
  H.eq(s:PopupDue(5, here, { enabled = true, busy = true }), nil, "busy: held back")
  local due = s:PopupDue(6, here, on)
  H.eq(#due.rows, 1, "and shown once free -- waiting did not lose her"); H.eq(due.rows[1].name, "Ann"); H.eq(due.more, 0)
  H.eq(s:PopupDue(6 + S.POPUP_GAP, here, on), nil, "nobody is announced twice")
  -- five arrive together: the newest three by name, and a count for the rest
  for i = 1, 5 do s:Hear(200 + i, "P" .. i, card(S, "B", "G-P" .. i, "PRIEST", 10, i, 0), "beacon") end
  H.eq(s:PopupDue(100, here, on), nil, "pop-ups keep their distance from each other")
  due = s:PopupDue(300, here, on)
  H.eq(#due.rows, S.POPUP_ROWS); H.eq(due.more, 2); H.eq(due.total, 5)
  H.eq(due.rows[1].name, "P5", "most recent first"); H.eq(due.rows[3].name, "P3")
  H.eq(s:PopupDue(300 + S.POPUP_GAP, here, on), nil, "the two not shown were announced with them")
  -- twenty minutes on, someone still here may be mentioned again
  s:Expire(300 + S.ANNOUNCE_COOLDOWN)
  s:Hear(300 + S.ANNOUNCE_COOLDOWN, "Ann", card(S, "B", "G-A", "MAGE", 20, 10, 0), "beacon")
  due = s:PopupDue(301 + S.ANNOUNCE_COOLDOWN, here, on)
  H.ok(due and due.rows[1].name == "Ann")
  -- someone you glanced at was on your screen: near by definition; a blocked one is never shown
  s:Expire(5000)
  s:Hear(5000, "Glanced", card(S, "A", "G-GL", "ROGUE", 3), "glance")
  s:Hear(5000, "Pest", card(S, "B", "G-PEST", "ROGUE", 3, 1, 1), "beacon")
  due = s:PopupDue(5001, here, { enabled = true, blocked = function(n) return n == "Pest" end })
  H.eq(#due.rows, 1); H.eq(due.rows[1].name, "Glanced")
end)

H.suite("social: the guild board is best first, one row per character, and forgets the long gone", function(ns, H)
  local S = ns.Social
  local store, day = {}, 86400
  local function say(name, guid, class, rank, stars, legend, wall, now)
    S.GuildMerge(store, name, { guid = guid, class = class, rank = rank, stars = stars, legend = legend, wins = 1, losses = 2 }, wall, now)
  end
  say("Bronze", "G-1", "MAGE", 22, 1, nil, 100 * day, 50)
  say("Five", "G-2", "ROGUE", 5, 2, nil, 100 * day, 50)
  say("FiveMore", "G-3", "DRUID", 5, 4, nil, 100 * day, nil)
  say("Legend900", "G-4", "PRIEST", 0, 0, 900, 100 * day, 50)
  say("Legend12", "G-5", "WARRIOR", 0, 0, 12, 100 * day, 50)
  local list = S.GuildList(store, 60, "G-2")
  local names = {}
  for i, r in ipairs(list) do names[i] = r.name end
  H.eq(table.concat(names, ","), "Legend12,Legend900,FiveMore,Five,Bronze")
  H.ok(list[4].me, "your own row is marked"); H.notOk(list[1].me)
  H.ok(list[1].online); H.notOk(list[3].online, "not heard this session: offline, at their last rank")
  H.notOk(S.GuildList(store, 60 + S.GUILD_ONLINE + 1, "G-2")[1].online, "online wears off")
  -- the same character under another form of its name replaces its old row
  say("Five-Realm", "G-2", "ROGUE", 4, 0, nil, 101 * day, 70)
  H.eq(store["Five"], nil); H.eq(#S.GuildList(store, 70), 5)
  -- pruning: stale rows go, "online" is never a saved fact, junk is dropped
  store["Junk"] = "not a table"
  store["Ancient"] = { class = "MAGE", rank = 20, seen = 1 * day }
  S.GuildPrune(store, 101 * day)
  H.eq(store["Junk"], nil); H.eq(store["Ancient"], nil); H.ok(store["Bronze"])
  H.eq(store["Bronze"].heard, nil)
  H.notOk(S.GuildList(store, 80)[1].online)
  store["Odd"] = { class = "NOTACLASS", rank = 3, seen = 101 * day }
  H.eq(#S.GuildList(store, 80), 5, "a row that is not a real card is not drawn")
end)

-- ============================================================ against the stub

local WOW_FILES = {
  "ForeverHearthstone/Client/Net/Transport.lua",
  "ForeverHearthstone/Client/Rewards.lua",
  "ForeverHearthstone/Client/UI/Widgets.lua",
  "ForeverHearthstone/Client/UI/Board.lua",
  "ForeverHearthstone/Client/UI/Collection.lua",
  "ForeverHearthstone/Client/UI/Social.lua",
  "ForeverHearthstone/Client/Main.lua",
}

local ME = "Player-1-000000AA"

local function withSocial(ns, fn, opts)
  opts = opts or {}
  Stub.Install(_G)
  Stub.resting = false
  Stub.units = { player = { name = "Tester", class = "MAGE", isPlayer = true, level = 60,
                            guid = ME, pos = { 0, 0, 0 } } }
  _G.ForeverHearthstoneDB = opts.db or {}
  _G.ForeverHearthstoneCharDB = { ladder = { rank = 12, stars = 2 } }
  _G.IsInGuild = function() return opts.guild ~= nil end
  _G.GetGuildInfo = function() return opts.guild end
  _G.IsInInstance = function() return false end
  for _, path in ipairs(WOW_FILES) do
    assert(loadfile(path))("ForeverHearthstone", ns)
  end
  ns.Main.collectionUI, ns.Main.collection, ns.Main.rewards = nil, nil, nil
  ns.Main.hub, ns.Main.settings, ns.Main.session, ns.Main.board = nil, nil, nil, nil
  ns.SocialUI.frame, ns.SocialUI.window, ns.SocialUI.popup = nil, nil, nil
  ns.SocialUI.pending, ns.SocialUI.status, ns.SocialUI.guildAsked, ns.SocialUI.guildSaid = nil, nil, nil, nil
  ns.SocialUI.answered, ns.SocialUI.guildReplyAt, ns.SocialUI.faulted = nil, nil, nil
  Stub.Fire("ADDON_LOADED", "ForeverHearthstone")
  Stub.Fire("PLAYER_LOGIN")
  local ok, err = pcall(fn, ns.Main, ns.SocialUI, ns)
  _G.IsInGuild, _G.GetGuildInfo, _G.IsInInstance = nil, nil, nil
  if not ok then error(err, 0) end
end

local function sent(prefix)
  local out = {}
  for _, c in ipairs(Stub.R.calls) do
    if c.what == "SendAddonMessage" and (not prefix or c.args[1] == prefix) then
      out[#out + 1] = { prefix = c.args[1], msg = c.args[2], channel = c.args[3], target = c.args[4] }
    end
  end
  return out
end

local function hear(ns, raw, channel, from)
  Stub.Fire("CHAT_MSG_ADDON", ns.Social.PREFIX, raw, channel, from)
end

local function theirCard(ns, kind, guid, class, rank, x, y)
  return ns.Social.Card(kind, { guid = guid, class = class, rank = rank }, x and { x = x, y = y, instance = 0 } or nil)
end

local function click(b) b:GetScript("OnClick")(b, "LeftButton") end

H.suite("social ui: login registers its own prefix and beacons on a range-limited channel", function(ns, H)
  withSocial(ns, function(Main, S)
    local registered = {}
    for _, c in ipairs(Stub.R.calls) do
      if c.what == "RegisterAddonMessagePrefix" then registered[c.args[1]] = true end
    end
    H.ok(registered.FHNEAR, "FHNEAR is registered"); H.ok(registered.FHDUEL, "beside the duel's own")
    H.eq(#sent("FHNEAR"), 0, "nothing is said the instant you log in")
    Stub.Advance(20)
    local lines = sent("FHNEAR")
    H.eq(#lines, 1, "one beacon once the world has settled")
    H.eq(lines[1].channel, "YELL"); H.eq(lines[1].target, nil, "to whoever is in earshot, not a name")
    local m = ns.Social.Decode(lines[1].msg)
    H.eq(m.kind, "B"); H.eq(m.guid, ME); H.eq(m.class, "MAGE"); H.eq(m.rank, 12); H.eq(m.x, 0)
    H.eq(#sent("FHDUEL"), 0, "and the duel's allowance is untouched")
    -- our own line coming back confirms the channel, and is not a player
    hear(ns, lines[1].msg, "YELL", "Tester")
    H.eq(S.state.broadcast, "ok"); H.eq(S:Count(), 0)
    Stub.Advance(60)
    H.ok(#sent("FHNEAR") <= 2, "standing still, the next is a minute and a half off")
    H.ok(S:Report():find("working", 1, true), "/fh nearby says so")
  end)
end)

H.suite("social ui: hidden, friends-only, in a duel or in combat means silent", function(ns, H)
  withSocial(ns, function(Main, S)
    S:SetVisible(false); Stub.Advance(120)
    H.eq(#sent("FHNEAR"), 0, "hidden players say nothing")
    S:SetVisible(true); Main:DuelPrivacy().policy = "friends"; Stub.Advance(120)
    H.eq(#sent("FHNEAR"), 0, "nor do those who only take challenges from friends")
    Main:DuelPrivacy().policy = "anyone"; Stub.units.player.inCombat = true; Stub.Advance(120)
    H.eq(#sent("FHNEAR"), 0, "nor anyone mid-fight")
    Stub.units.player.inCombat = nil; _G.IsInInstance = function() return true end; Stub.Advance(120)
    H.eq(#sent("FHNEAR"), 0, "nor from inside a dungeon")
    _G.IsInInstance = function() return false end; Stub.Advance(5)
    H.eq(#sent("FHNEAR"), 1)
  end)
end)

H.suite("social ui: a player riding up is listed, announced like a pack drop, and gone again", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    local before = #sent("FHNEAR")
    hear(ns, theirCard(ns, "B", "Player-1-BB", "PRIEST", 7, 30, 40), "YELL", "Anduin")
    H.eq(S:Count(), 1)
    Stub.Advance(3)
    H.eq(#sent("FHNEAR"), before + 1, "a newcomer is answered with a beacon, so they learn of us too")
    local p = S.popup
    H.ok(p and p.frame:IsShown(), "the pop-up is up")
    H.eq(p.title:GetText(), "A Hearthstone player is nearby")
    H.eq(p.rows[1].name:GetText(), "Anduin")
    H.ok(p.rows[1].sub:GetText():find("Priest", 1, true) and p.rows[1].sub:GetText():find("Rank 7", 1, true)
         and p.rows[1].sub:GetText():find("50 yd", 1, true), "class, rank and distance: " .. p.rows[1].sub:GetText())
    H.eq(p.rows[1].button.text:GetText(), "Knock", "50 yards off: an invitation, not a challenge")
    H.notOk(p.rows[2].button:IsShown())
    local played = false
    for _, snd in ipairs(Stub.R.sounds) do played = played or snd.id ~= nil or snd.file ~= nil end
    H.ok(played, "with a sound")
    -- the pointer on it holds it; off it, it leaves by itself
    p.frame.mouseOver = true; Stub.Advance(20)
    H.ok(p.frame:IsShown(), "held while the pointer is on it")
    p.frame.mouseOver = nil; Stub.Advance(9)
    H.notOk(p.frame:IsShown(), "then it times out like a drop toast")
    -- not announced again while they stay
    hear(ns, theirCard(ns, "B", "Player-1-BB", "PRIEST", 7, 30, 40), "YELL", "Anduin")
    Stub.Advance(200)
    H.notOk(p.frame:IsShown())
    -- and forgotten once they have ridden out of earshot
    Stub.Advance(ns.Social.EXPIRE)
    H.eq(S:Count(), 0)
  end)
end)

H.suite("social ui: the pop-up can be switched off, waits out a fight, and never names the blocked", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    S:SetPopup(false)
    hear(ns, theirCard(ns, "B", "Player-1-BB", "PRIEST", 7, 5, 5), "YELL", "Anduin")
    Stub.Advance(5)
    H.ok(not S.popup or not S.popup.frame:IsShown(), "off means off")
    H.eq(S:Count(), 1, "they are still listed under Social")
    S:SetPopup(true); Stub.units.player.inCombat = true
    hear(ns, theirCard(ns, "B", "Player-1-CC", "ROGUE", 3, 5, 5), "YELL", "Valeera")
    Stub.Advance(5)
    H.ok(not S.popup or not S.popup.frame:IsShown(), "not in the middle of a fight")
    Stub.units.player.inCombat = nil; Stub.Advance(2)
    H.ok(S.popup.frame:IsShown(), "but as soon as it is over")
    H.eq(S.popup.title:GetText(), "Hearthstone players nearby")
    Stub.Advance(10)
    Main:Block("Garrosh")
    hear(ns, theirCard(ns, "B", "Player-1-DD", "WARRIOR", 1, 5, 5), "YELL", "Garrosh")
    Stub.Advance(ns.Social.POPUP_GAP + 5)
    H.notOk(S.popup.frame:IsShown(), "a blocked player is not announced")
    H.eq(S:Count(), 2, "or even listed")
  end)
end)

H.suite("social ui: many arrive at once -- three rows and a count", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    for i = 1, 6 do
      Stub.Advance(0.1)
      hear(ns, theirCard(ns, "B", "Player-1-C" .. i, "MAGE", i, i, i), "YELL", "Mage" .. i)
    end
    Stub.Advance(1.5)
    local p = S.popup
    H.ok(p.frame:IsShown())
    H.eq(p.rows[1].name:GetText(), "Mage6", "the most recent first")
    H.ok(p.rows[3].button:IsShown())
    H.ok(p.more:IsShown()); H.ok(p.more:GetText():find("and 3 more", 1, true), p.more:GetText())
    H.eq(p.rows[1].button.text:GetText(), "Duel", "beside you: Duel")
    click(p.frame)
    H.ok(S.window:IsShown(), "clicking the panel opens Social"); H.notOk(p.frame:IsShown())
    H.eq(S.nearCol.rows[1].name:GetText(), "Mage1", "where they are listed nearest first")
    H.ok(S.nearCol.rows[6].button:IsShown()); H.notOk(S.nearCol.rows[7].button:IsShown())
  end)
end)

H.suite("social ui: Duel asks where they stand now, and challenges only someone beside you", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    hear(ns, theirCard(ns, "B", "Player-1-BB", "PRIEST", 7, 4, 3), "YELL", "Anduin")
    S:Show()
    local row = S.nearCol.rows[1]
    H.eq(row.button.text:GetText(), "Duel")
    click(row.button)
    local q = sent("FHNEAR"); q = q[#q]
    H.eq(q.channel, "WHISPER"); H.eq(q.target, "Anduin"); H.eq(ns.Social.Decode(q.msg).kind, "Q")
    H.eq(#sent("FHDUEL"), 0, "no challenge until they answer")
    -- they have walked off since their beacon
    hear(ns, theirCard(ns, "A", "Player-1-BB", "PRIEST", 7, 60, 0), "WHISPER", "Anduin")
    H.eq(#sent("FHDUEL"), 0)
    H.ok(S.nearCol.foot:GetText():find("60 yards away", 1, true), S.nearCol.foot:GetText())
    S:Refresh(true)
    H.eq(row.button.text:GetText(), "Knock", "and the button now says so")
    click(row.button)
    local k = sent("FHNEAR"); k = k[#k]
    H.eq(ns.Social.Decode(k.msg).kind, "K"); H.eq(k.target, "Anduin")
    local n = #sent("FHNEAR"); click(row.button)
    H.eq(#sent("FHNEAR"), n, "one knock per player per half minute")
    -- they come over
    hear(ns, theirCard(ns, "B", "Player-1-BB", "PRIEST", 7, 2, 2), "YELL", "Anduin")
    S:Refresh(true); click(row.button)
    hear(ns, theirCard(ns, "A", "Player-1-BB", "PRIEST", 7, 2, 2), "WHISPER", "Anduin")
    local duel = sent("FHDUEL")
    H.eq(#duel, 1, "now the ordinary challenge goes out")
    H.eq(duel[1].channel, "WHISPER"); H.eq(duel[1].target, "Anduin")
    H.ok(duel[1].msg:find(";HI;", 1, true), "a HELLO, the same one /fh duel sends")
    H.notOk(S.window:IsShown(), "and Social gets out of the way")
    H.eq(Main.vouched, nil, "the vouch does not outlive the click")
  end)
end)

H.suite("social ui: a Duel nobody answers says so, and a knock shows on their screen", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    hear(ns, theirCard(ns, "B", "Player-1-BB", "PRIEST", 7, 4, 3), "YELL", "Anduin")
    S:Show(); click(S.nearCol.rows[1].button)
    Stub.Advance(6)
    H.ok(S.nearCol.foot:GetText():find("No answer from Anduin", 1, true), S.nearCol.foot:GetText())
    H.eq(#sent("FHDUEL"), 0)
    S.window:Hide(); Stub.Advance(ns.Social.POPUP_GAP)
    -- a knock from someone we know of
    hear(ns, ns.Social.Encode("K", "Player-1-BB"), "WHISPER", "Anduin")
    H.ok(S.popup.frame:IsShown()); H.eq(S.popup.title:GetText(), "Anduin wants a game!")
    Stub.Advance(10)
    hear(ns, ns.Social.Encode("K", "Player-1-BB"), "WHISPER", "Anduin")
    H.notOk(S.popup.frame:IsShown(), "but not over and over")
    hear(ns, ns.Social.Encode("K", "Player-1-ZZ"), "WHISPER", "Stranger")
    H.notOk(S.popup.frame:IsShown(), "and never from someone who has shown no card")
  end)
end)

H.suite("social ui: questions are answered only by players willing to be challenged", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    local n = #sent("FHNEAR")
    hear(ns, theirCard(ns, "Q", "Player-1-BB", "PRIEST", 7, 4, 3), "WHISPER", "Anduin")
    local a = sent("FHNEAR")
    H.eq(#a, n + 1); H.eq(a[#a].target, "Anduin"); H.eq(ns.Social.Decode(a[#a].msg).kind, "A")
    H.eq(S:Count(), 1, "and the asker is someone we now know plays")
    hear(ns, theirCard(ns, "Q", "Player-1-BB", "PRIEST", 7, 4, 3), "WHISPER", "Anduin")
    H.eq(#sent("FHNEAR"), n + 1, "asked again at once: not answered again")
    Main:DuelPrivacy().policy = "nobody"
    hear(ns, theirCard(ns, "Q", "Player-1-CC", "ROGUE", 7, 4, 3), "WHISPER", "Valeera")
    H.eq(#sent("FHNEAR"), n + 1, "challenges off: where you stand is nobody's business")
    Main:DuelPrivacy().policy = "anyone"; S:SetVisible(false)
    hear(ns, theirCard(ns, "Q", "Player-1-DD", "ROGUE", 7, 4, 3), "WHISPER", "Edwin")
    H.eq(#sent("FHNEAR"), n + 1, "hidden: likewise")
    -- a beacon that arrives as a whisper, or a question shouted, is not what it claims
    S:SetVisible(true)
    local known = S:Count()
    hear(ns, theirCard(ns, "B", "Player-1-EE", "MAGE", 7, 4, 3), "WHISPER", "Jaina")
    hear(ns, theirCard(ns, "Q", "Player-1-FF", "MAGE", 7, 4, 3), "YELL", "Khadgar")
    H.eq(S:Count(), known)
    -- junk from the wire is dropped without a fault
    hear(ns, "B;1;;;;;;", "YELL", "Junk"); hear(ns, ("x"):rep(250), "YELL", "Junk")
    H.eq(S.faulted, nil); H.eq(S:Count(), known)
  end)
end)

H.suite("social ui: when beacons are not carried, the player you point at is asked instead", function(ns, H)
  withSocial(ns, function(Main, S)
    C_ChatInfo.SendAddonMessage = function(prefix, msg, channel, target)
      Stub.R.calls[#Stub.R.calls + 1] = { what = "SendAddonMessage", args = { prefix, msg, channel, target } }
      if channel == "YELL" or channel == "SAY" then return 4 end     -- InvalidChatType
      return 0
    end
    Stub.units.mouseover = { name = "Anduin", class = "PRIEST", isPlayer = true, guid = "Player-1-BB" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    H.eq(#sent("FHNEAR"), 0, "no questions while beacons may yet work")
    Stub.Advance(20)
    H.eq(S.state.broadcast, "refused")
    H.ok(S:Report():find("refused by this client", 1, true), S:Report())
    H.ok(S:Report():find("yell refused, say refused, channel refused", 1, true), S:Report())
    local n = #sent("FHNEAR")
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    local q = sent("FHNEAR")
    H.eq(#q, n + 1); H.eq(q[#q].channel, "WHISPER"); H.eq(q[#q].target, "Anduin")
    Stub.Fire("UPDATE_MOUSEOVER_UNIT"); Stub.Advance(10); Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    H.eq(#sent("FHNEAR"), n + 1, "asked once, not every time the pointer crosses them")
    Stub.units.mouseover = { name = "Wolf", isPlayer = false, guid = "Creature-1" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    Stub.units.mouseover = Stub.units.player
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    H.eq(#sent("FHNEAR"), n + 1, "never a creature, never yourself")
    -- their answer lists them and announces them
    hear(ns, theirCard(ns, "A", "Player-1-BB", "PRIEST", 7), "WHISPER", "Anduin")
    Stub.Advance(2)
    H.eq(S:Count(), 1); H.ok(S.popup.frame:IsShown())
    H.eq(S.popup.rows[1].button.text:GetText(), "Duel")
    H.ok(S.popup.rows[1].sub:GetText():find("nearby", 1, true))
  end)
end)

H.suite("social ui: the guild answers a roll-call, and the board keeps what it hears", function(ns, H)
  local db = {}
  withSocial(ns, function(Main, S)
    Stub.Advance(30)
    local lines = sent("FHNEAR")
    local asked, said
    for _, l in ipairs(lines) do
      if l.channel == "GUILD" then
        local m = ns.Social.Decode(l.msg)
        asked = asked or m.kind == "R"; said = said or (m.kind == "G" and m)
      end
    end
    H.ok(asked, "the guild is asked once at login"); H.ok(said, "and told our own rank")
    H.eq(said.rank, 12); H.eq(said.stars, 2); H.eq(said.class, "MAGE")
    -- guildmates report in
    hear(ns, ns.Social.GuildLine({ guid = "Player-1-G1", class = "WARLOCK", rank = 3, stars = 4, wins = 80, losses = 60 }), "GUILD", "Guldan-Realm")
    hear(ns, ns.Social.GuildLine({ guid = "Player-1-G2", class = "DRUID", rank = 0, legend = 77 }), "GUILD", "Malfurion-Realm")
    hear(ns, ns.Social.GuildLine({ guid = "Player-1-G3", class = "HUNTER", rank = 25 }), "WHISPER", "Imposter")
    H.eq(db.social.guilds["Tavern Regulars"]["Imposter"], nil, "a guild line that did not come on guild chat is ignored")
    S:Show()
    local g = S.guildCol
    H.ok(g.title:GetText():find("Tavern Regulars", 1, true))
    H.ok(g.rows[1].name:GetText():find("Malfurion", 1, true), "Legend leads: " .. tostring(g.rows[1].name:GetText()))
    H.eq(g.rows[1].right:GetText(), "Legend 77"); H.eq(g.rows[1].sub:GetText(), "Druid")
    H.ok(g.rows[2].name:GetText():find("Guldan", 1, true)); H.eq(g.rows[2].right:GetText(), "Rank 3")
    H.ok(g.rows[3].name:GetText():find("(you)", 1, true), "and you are on it: " .. tostring(g.rows[3].name:GetText()))
    H.eq(g.rows[3].right:GetText(), "Rank 12")
    H.notOk(g.rows[4].name:IsShown()); H.notOk(g.prev:IsShown(), "one page needs no arrows")
    -- someone else's roll-call is answered, a moment later, once
    Stub.Advance(60)
    local n = #sent("FHNEAR")
    hear(ns, ns.Social.Encode("R"), "GUILD", "Guldan-Realm")
    hear(ns, ns.Social.Encode("R"), "GUILD", "Malfurion-Realm")
    Stub.Advance(6)
    local after = sent("FHNEAR")
    local answers = 0
    for i = n + 1, #after do if after[i].channel == "GUILD" then answers = answers + 1 end end
    H.eq(answers, 1)
    -- a ladder game later, the guild hears the new rank without being asked
    Stub.Advance(40); n = #sent("FHNEAR")
    Main:Ladder().rank = 11; Stub.Advance(3)
    after = sent("FHNEAR")
    local told
    for i = n + 1, #after do
      local m = after[i].channel == "GUILD" and ns.Social.Decode(after[i].msg)
      if m and m.kind == "G" then told = m.rank end
    end
    H.eq(told, 11)
  end, { guild = "Tavern Regulars", db = db })
  -- next login: nobody has spoken yet, and they are still on the board, dimmed
  withSocial(ns, function(Main, S)
    S:Show()
    local g = S.guildCol
    H.ok(g.rows[1].name:GetText():find("Malfurion", 1, true), "kept across a logout")
    H.ok(g.rows[1].sub:GetText():find("offline", 1, true), g.rows[1].sub:GetText())
    H.ok(g.rows[1].name:GetAlpha() < 1, "and dimmed")
    H.eq(g.rows[3].name:GetAlpha(), 1, "your own row is not")
  end, { guild = "Tavern Regulars", db = db })
end)

H.suite("social ui: a long guild turns pages, and no guild says so", function(ns, H)
  local store = {}
  for i = 1, 19 do
    store[("Member%02d-Realm"):format(i)] = { guid = "Player-1-M" .. i, class = "MAGE", rank = i, stars = 0, seen = os.time() }
  end
  withSocial(ns, function(Main, S)
    S:Show()
    local g = S.guildCol
    H.ok(g.next:IsShown()); H.eq(g.foot:GetText(), "Page 1 of 3")
    H.ok(g.rows[1].name:GetText():find("Member01", 1, true)); H.eq(g.rows[1].place:GetText(), "1")
    click(g.next)
    H.eq(g.foot:GetText(), "Page 2 of 3"); H.eq(g.rows[1].place:GetText(), "9")
    click(g.next); click(g.next)
    H.eq(g.foot:GetText(), "Page 3 of 3")
    H.ok(g.rows[4].name:IsShown()); H.notOk(g.rows[5].name:IsShown(), "twenty rows: four on the last page")
  end, { guild = "Big Guild", db = { social = { guilds = { ["Big Guild"] = store } } } })
  withSocial(ns, function(Main, S)
    S:Show()
    H.ok(S.guildCol.empty:IsShown()); H.ok(S.guildCol.empty:GetText():find("not in a guild", 1, true))
    H.ok(S.nearCol.empty:IsShown()); H.ok(S.nearCol.empty:GetText():find("Nobody nearby", 1, true))
    for _, l in ipairs(sent("FHNEAR")) do H.ok(l.channel ~= "GUILD", "nothing is said to a guild you are not in") end
  end)
end)

H.suite("social ui: the menu, the settings and the slash commands all reach it", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    Main:ShowHub()
    local plaque = Main.hub.social
    H.ok(plaque and plaque:IsShown(), "the menu has a Social plaque")
    H.eq(plaque.text:GetText(), "Social")
    hear(ns, theirCard(ns, "B", "Player-1-BB", "PRIEST", 7, 300, 300), "YELL", "Anduin")
    Stub.Advance(1.2)
    H.eq(plaque.text:GetText(), "Social (1 nearby)", "which counts who is near")
    click(plaque)
    H.ok(S.window:IsShown())
    -- the two switches, on Social
    local d = S.window
    H.eq(d.popupToggle.text:GetText(), "Nearby pop-up: On")
    click(d.popupToggle)
    H.eq(d.popupToggle.text:GetText(), "Nearby pop-up: Off"); H.notOk(S:PopupEnabled())
    H.eq(ForeverHearthstoneDB.social.popup, false, "saved")
    click(d.visibleToggle)
    H.eq(d.visibleToggle.text:GetText(), "Visible to nearby players: Off")
    H.ok(S.nearCol.rows[1].name:IsShown(), "those already heard stay listed")
    d:Hide()
    -- and in Settings
    Main:Settings("general")
    local st = Main.settings
    H.eq(st.social[1].text:GetText(), "Nearby player pop-up: Off")
    click(st.social[1])
    H.eq(st.social[1].text:GetText(), "Nearby player pop-up: On"); H.ok(S:PopupEnabled())
    click(st.social[2]); H.ok(S:Visible())
    st:Hide()
    -- practice hides the plaque with the rest of the main menu
    Main.hub.botMode = true; Main.hub:Layout()
    H.notOk(plaque:IsShown())
    Main.hub.botMode = false; Main.hub:Layout()
    -- slash commands
    SlashCmdList.FOREVERHEARTHSTONE("nearby quiet"); H.notOk(S:PopupEnabled())
    SlashCmdList.FOREVERHEARTHSTONE("nearby off"); H.notOk(S:Visible())
    SlashCmdList.FOREVERHEARTHSTONE("nearby on"); H.ok(S:PopupEnabled() and S:Visible())
    local chat = #Stub.R.chat
    SlashCmdList.FOREVERHEARTHSTONE("nearby")
    H.ok(Stub.R.chat[chat + 1]:find("nearby: broadcast", 1, true), Stub.R.chat[chat + 1])
    SlashCmdList.FOREVERHEARTHSTONE("social"); H.ok(S.window:IsShown())
  end)
end)

H.suite("social ui: an older client's duel traffic is untouched by any of it", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    -- a 1.2.1 client never registered FHNEAR; what it does send still works
    Stub.units.target = { name = "Foe", class = "PRIEST", isPlayer = true, guid = "Player-1-FOE", pos = { 1, 1, 0 } }
    Stub.interactDistance = true
    H.ok(Main:Challenge(), "challenging a target is as it was")
    local duel = sent("FHDUEL")
    H.eq(#duel, 1); H.eq(duel[1].target, "Foe")
    -- and a duel line arriving on the duel prefix never reaches Social
    local known = S:Count()
    Stub.Fire("CHAT_MSG_ADDON", "FHDUEL", "B;1;Player-1-XX;MAGE;3;;1;1;0", "WHISPER", "Foe")
    H.eq(S:Count(), known); H.eq(S.faulted, nil)
    -- while a challenge is out, we stop announcing ourselves
    local n = #sent("FHNEAR")
    S.state.lastBeaconAt = nil; Stub.Advance(3)
    local after = sent("FHNEAR")
    for i = n + 1, #after do H.ok(after[i].channel ~= "YELL" and after[i].channel ~= "SAY", "no beacon mid-challenge") end
  end)
end)

H.suite("social ui: /fh nearby test previews both screens and sends nothing", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    local n = #sent()
    SlashCmdList.FOREVERHEARTHSTONE("nearby test")
    local p = S.popup
    H.ok(p.frame:IsShown(), "the pop-up, as it will look")
    H.ok(p.rows[3].button:IsShown()); H.ok(p.more:GetText():find("and 2 more", 1, true), p.more:GetText())
    click(p.frame)
    H.ok(S.guildCol.title:GetText():find("Preview", 1, true), "and a made-up guild for a character without one")
    H.eq(S.guildCol.rows[1].right:GetText(), "Legend 41")
    H.ok(S.guildCol.rows[3].sub:GetText():find("offline", 1, true))
    H.eq(S.nearCol.rows[1].button.text:GetText(), "Duel"); H.eq(S.nearCol.rows[2].button.text:GetText(), "Knock")
    click(S.nearCol.rows[1].button); click(S.nearCol.rows[2].button)
    H.ok(S.nearCol.foot:GetText():find("only a preview", 1, true), S.nearCol.foot:GetText())
    H.eq(#sent(), n, "nothing was sent to anyone")
    H.eq(next(ForeverHearthstoneDB.social.guilds), nil, "and nothing was saved")
  end)
end)

H.suite("social: players heard zone-wide are near only within range", function(ns, H)
  local S = ns.Social
  local s = S.New()
  local here = { x = 0, y = 0, instance = 0 }
  -- all seen on our layer: this suite is about range (the layer gate has its own)
  for _, g in ipairs({ "G-C", "G-F", "G-N" }) do s:Sighted(0, g) end
  s:Hear(1, "Close", card(S, "B", "G-C", "MAGE", 5, 100, 0), "zone")
  s:Hear(2, "AcrossTheZone", card(S, "B", "G-F", "MAGE", 5, S.LIST_RANGE + 500, 0), "zone")
  s:Hear(3, "NoFix", card(S, "B", "G-N", "MAGE", 5), "zone")
  s:Hear(4, "Earshot", card(S, "B", "G-E", "MAGE", 5), "beacon")
  local names = {}
  for i, e in ipairs(s:List(here)) do names[i] = e.name end
  H.eq(table.concat(names, ","), "Close,Earshot", "the zone channel is not a list of the whole zone")
  H.eq(s:CountNear(here), 2); H.eq(s.count, 4, "they are remembered, in case they ride closer")
  local due = s:PopupDue(5, here, { enabled = true })
  H.eq(due.total, 1, "100 yards is in the area: announced; across the zone is not")
  H.eq(due.rows[1].name, "Close")
  s:Hear(6, "AcrossTheZone", card(S, "B", "G-F", "MAGE", 5, 30, 0), "zone")
  H.eq(s:PopupDue(5 + S.POPUP_GAP, here, { enabled = true }).rows[1].name, "AcrossTheZone", "until they ride closer")
end)

H.suite("social: a player closing in is announced again at each nearer ring", function(ns, H)
  local S = ns.Social
  local s = S.New()
  local here = { x = 0, y = 0, instance = 0 }
  local on = { enabled = true }
  local T = S.POPUP_TIERS
  s:Sighted(0, "G-R")     -- seen once, so on our layer (the gate has its own suite)
  s:Hear(1, "Rider", card(S, "B", "G-R", "MAGE", 5, T[1] - 10, 0), "zone")
  local due = s:PopupDue(2, here, on)
  H.ok(due and due.rows[1].name == "Rider" and not due.closer, "first heard in the area")
  s:Hear(10, "Rider", card(S, "B", "G-R", "MAGE", 5, T[1] - 30, 0), "zone")
  H.eq(s:PopupDue(2 + S.CLOSER_GAP, here, on), nil, "still the same ring: nothing new to say")
  s:Hear(15, "Rider", card(S, "B", "G-R", "MAGE", 5, T[2] - 5, 0), "zone")
  H.eq(s:PopupDue(16, here, on), nil, "nearer, but not twice inside CLOSER_GAP")
  due = s:PopupDue(2 + S.CLOSER_GAP, here, on)
  H.ok(due and due.closer and due.rows[1].name == "Rider", "a nearer ring is said again, well before POPUP_GAP")
  s:Hear(30, "Rider", card(S, "B", "G-R", "MAGE", 5, T[3] - 5, 0), "zone")
  due = s:PopupDue(2 + 2 * S.CLOSER_GAP, here, on)
  H.ok(due and due.closer, "and again beside you")
  s:Hear(50, "Rider", card(S, "B", "G-R", "MAGE", 5, T[1] - 10, 0), "zone")
  s:Hear(80, "Rider", card(S, "B", "G-R", "MAGE", 5, 1, 0), "zone")
  H.eq(s:PopupDue(2 + 4 * S.CLOSER_GAP, here, on), nil, "riding away and back inside the cooldown is not news")
  -- a closer ring does not let a newcomer skip the long gap
  s:Hear(90, "New", card(S, "B", "G-N", "MAGE", 5, 5, 0), "beacon")
  H.eq(s:PopupDue(91, here, on), nil, "a newcomer waits out POPUP_GAP")
  due = s:PopupDue(2 + 2 * S.CLOSER_GAP + S.POPUP_GAP, here, on)
  H.ok(due and due.rows[1].name == "New" and not due.closer)
end)

H.suite("social: a party member is announced once, and is on your layer", function(ns, H)
  local S = ns.Social
  local s = S.New()
  s.layer = "111"
  local here = { x = 0, y = 0, instance = 0 }
  local on = { enabled = true }
  -- heard on the zone channel, beside you, with marks that share nothing
  local e = s:Hear(1, "Mate", card(S, "B", "G-M", "MAGE", 5, 3, 0), "zone")
  e.layer = "999"
  H.eq(S.Layer(e, s.layer), "unknown", "a stranger with those marks would be marked 'may be on another layer'")
  e.party = true
  H.eq(S.Layer(e, s.layer), "same", "a party member is not guessed at")
  local due = s:PopupDue(2, here, on)
  H.ok(due and due.rows[1].name == "Mate", "said once when they join, though their marks share nothing")
  for t = 1, 5 do
    H.eq(s:PopupDue(2 + t * (S.ANNOUNCE_COOLDOWN + S.POPUP_GAP), here, on), nil, "and never again")
    s:Expire(2 + t * (S.ANNOUNCE_COOLDOWN + S.POPUP_GAP))
    s:Hear(2 + t * (S.ANNOUNCE_COOLDOWN + S.POPUP_GAP), "Mate", card(S, "B", "G-M", "MAGE", 5, 3, 0), "zone")
    s.nearby["G-M"].party = true
  end
  -- someone already announced before they joined is not announced on joining
  local s2 = S.New()
  local f = s2:Hear(1, "Met", card(S, "B", "G-X", "MAGE", 5, 3, 0), "beacon")
  H.ok(s2:PopupDue(2, here, on), "met as a stranger")
  f.party = true
  H.eq(s2:PopupDue(2 + S.ANNOUNCE_COOLDOWN + 1, here, on), nil, "joining later is not a second announcement")
end)

--- A client like Forever: SAY and YELL refused, custom channels allowed.
local function foreverClient(joined)
  C_ChatInfo.SendAddonMessage = function(prefix, msg, channel, target)
    Stub.R.calls[#Stub.R.calls + 1] = { what = "SendAddonMessage", args = { prefix, msg, channel, target } }
    if channel == "YELL" or channel == "SAY" then return 4 end
    return 0
  end
  _G.C_Map = { GetBestMapForUnit = function() return Stub.zoneMap or 1429 end }
  _G.JoinTemporaryChannel = function(name) joined[name] = true; joined[#joined + 1] = name end
  _G.LeaveChannelByName = function(name) joined[name] = nil; joined[#joined + 1] = "-" .. name end
  _G.GetChannelName = function(name) return joined[name] and 5 or 0, name end
  _G.ChatFrame1 = {}
  _G.ChatFrame_RemoveChannel = function(frame, name) joined.hidden = name end
end
local function restoreClient()
  _G.C_Map, _G.JoinTemporaryChannel, _G.LeaveChannelByName, _G.GetChannelName = nil, nil, nil, nil
  _G.ChatFrame1, _G.ChatFrame_RemoveChannel, Stub.zoneMap = nil, nil, nil
end

H.suite("social ui: where say and yell are refused, the zone's own channel carries the beacons", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    foreverClient(joined)
    Stub.Advance(19)
    H.eq(#joined, 0, "not joined before the game's own channels are in")
    Stub.Advance(30)
    H.eq(joined[1], "FHN1429", "one channel for the zone you are in")
    H.eq(joined.hidden, "FHN1429", "taken off the chat windows, so it never prints")
    local line
    for _, l in ipairs(sent("FHNEAR")) do if l.channel == "CHANNEL" then line = l end end
    H.ok(line, "the beacon goes out on it"); H.eq(line.target, 5, "addressed by the channel's number")
    H.eq(ns.Social.Decode(line.msg).kind, "B")
    -- our own line coming back confirms it, and glancing stops
    hear(ns, line.msg, "CHANNEL", "Tester")
    H.eq(S.state.broadcast, "ok"); H.notOk(S.state:GlanceMode())
    H.ok(S:Report():find("working, zone channel FHN1429", 1, true), S:Report())
    -- two players in the zone, both seen once on our layer: one close, one a mile off
    S.state:Sighted(S:Now(), "Player-1-BB"); S.state:Sighted(S:Now(), "Player-1-CC")
    hear(ns, theirCard(ns, "B", "Player-1-BB", "PRIEST", 7, 30, 40), "CHANNEL", "Anduin")
    hear(ns, theirCard(ns, "B", "Player-1-CC", "ROGUE", 2, 1800, 0), "CHANNEL", "Valeera")
    H.eq(S:Count(), 1, "only the close one is nearby")
    Stub.Advance(2)
    H.ok(S.popup.frame:IsShown()); H.eq(S.popup.rows[1].name:GetText(), "Anduin")
    H.notOk(S.popup.rows[2].button:IsShown())
    -- riding into the next zone changes channel
    Stub.zoneMap = 1453; Stub.Advance(15)
    H.eq(joined["FHN1429"], nil, "the old zone's channel is left"); H.ok(joined["FHN1453"], "and the new one joined")
    -- hiding leaves it altogether
    S:SetVisible(false); Stub.Advance(3)
    H.eq(joined["FHN1453"], nil, "a hidden player is not in the channel at all")
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)

H.suite("social ui: with no broadcast at all, anyone you hear or group with is asked", function(ns, H)
  withSocial(ns, function(Main, S)
    C_ChatInfo.SendAddonMessage = function(prefix, msg, channel, target)
      Stub.R.calls[#Stub.R.calls + 1] = { what = "SendAddonMessage", args = { prefix, msg, channel, target } }
      if channel == "WHISPER" or channel == "GUILD" then return 0 end
      return 4
    end
    Stub.Fire("CHAT_MSG_SAY", "hello there", "Anduin-Realm", "", "", "", "", 0, 0, "", 0, 1, "Player-1-BB")
    H.eq(#sent("FHNEAR"), 0, "nobody is asked while a broadcast may yet work")
    Stub.Advance(60)
    H.eq(S.state.broadcast, "refused")
    local n = #sent("FHNEAR")
    Stub.Fire("CHAT_MSG_SAY", "hello there", "Anduin-Realm", "", "", "", "", 0, 0, "", 0, 1, "Player-1-BB")
    local q = sent("FHNEAR")
    H.eq(#q, n + 1, "someone who speaks within earshot is asked"); H.eq(q[#q].target, "Anduin-Realm")
    H.eq(ns.Social.Decode(q[#q].msg).kind, "Q")
    Stub.Fire("CHAT_MSG_SAY", "again", "Anduin-Realm", "", "", "", "", 0, 0, "", 0, 2, "Player-1-BB")
    Stub.Fire("CHAT_MSG_TEXT_EMOTE", "You wave.", "Tester", "", "", "", "", 0, 0, "", 0, 3, ME)
    H.eq(#sent("FHNEAR"), n + 1, "once each, and never yourself")
    Stub.Advance(5)
    Stub.Fire("CHAT_MSG_TEXT_EMOTE", "Valeera waves.", "Valeera", "", "", "", "", 0, 0, "", 0, 4, "Player-1-CC")
    H.eq(sent("FHNEAR")[n + 2].target, "Valeera", "an emote counts too")
    -- the party, without anyone pointing at anything
    _G.IsInGroup = function() return true end
    Stub.units.party1 = { name = "Jaina", class = "MAGE", isPlayer = true, guid = "Player-1-DD" }
    Stub.Advance(5)
    _G.IsInGroup = nil
    local last = sent("FHNEAR"); last = last[#last]
    H.eq(last.target, "Jaina"); H.eq(last.channel, "WHISPER")
  end)
end)

H.suite("social ui: a party member on the zone channel is marked, never '~', and popped once", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    foreverClient(joined)
    Stub.Advance(50)
    local line
    for _, l in ipairs(sent("FHNEAR")) do if l.channel == "CHANNEL" then line = l end end
    hear(ns, line.msg, "CHANNEL", "Tester")
    _G.IsInGroup = function() return true end
    Stub.units.party1 = { name = "Jaina", class = "MAGE", isPlayer = true, guid = "Player-1-DD" }
    S.state.layer = "111"
    local raw = ns.Social.Card("B", { guid = "Player-1-DD", class = "MAGE", rank = 7, layer = "999" },
                               { x = 3, y = 0, instance = 0 })
    hear(ns, raw, "CHANNEL", "Jaina")
    Stub.Advance(2)
    local e = S.state.nearby["Player-1-DD"]
    H.ok(e and e.party, "the group roster marks her")
    H.eq(ns.Social.Layer(e, S.state.layer), "same", "her layer marks are not second-guessed")
    H.ok(S.popup.frame:IsShown(), "said once")
    H.notOk(S.popup.rows[1].sub:GetText():find("~", 1, true), "with no '~'")
    S:HidePopup(true)
    for _ = 1, 4 do
      Stub.Advance(ns.Social.ANNOUNCE_COOLDOWN + 5)
      hear(ns, raw, "CHANNEL", "Jaina")
      Stub.Advance(2)
      H.notOk(S.popup.frame:IsShown(), "and not every twenty minutes after")
    end
    _G.IsInGroup = nil
  end)
  restoreClient()
  H.ok(ok, tostring(err))
end)

H.suite("social: an unconfirmed zone player is found, announced and knockable, not duelled untargeted; confirmations are short", function(ns, H)
  local S = ns.Social
  local here = { x = 0, y = 0, instance = 0 }
  local function zoneCard(guid, layer)
    return S.Decode(S.Card("B", { guid = guid, class = "MAGE", rank = 5, layer = layer }, { x = 10, y = 0, instance = 0 }))
  end
  H.eq(zoneCard("G-1", "4471").layer, "4471", "the layer rides in the card")
  H.eq(S.Decode("B;1;G-1;MAGE;5;;10;0;0;not a layer!").layer, nil, "junk is no layer")
  H.eq(S.Decode("B;1;G-1;MAGE;5;;10;0;0").layer, nil, "a beta.1 card has none")
  local s = S.New(); s.layer = "4471"
  s:Hear(1, "Same", zoneCard("G-S", "4471"), "zone")
  s:Hear(2, "Other", zoneCard("G-O", "9002"), "zone")
  s:Hear(3, "Untold", zoneCard("G-U", nil), "zone")
  s:Hear(4, "Earshot", zoneCard("G-E", "9002"), "beacon")
  -- the listed names, "?" after each one not confirmed on our layer
  local function names()
    local out = {}
    for i, e in ipairs(s:List(here)) do out[i] = e.name .. (e.unsure and "?" or "") end
    table.sort(out)
    return table.concat(out, ",")
  end
  -- the owner's call, 2026-12-13 (refined): finding never depends on the layer
  H.eq(names(), "Earshot,Other?,Same,Untold?", "everyone in range is listed; the unconfirmed are marked")
  H.eq(s:CountNear(here), 4, "and counted")
  local unsure, unreachable = s:CountUnconfirmed(here)
  H.eq(unsure, 2, "/fh nearby can say how many are unconfirmed"); H.eq(unreachable, 0)
  H.ok(s:Actionable(s.nearby["G-U"], "knock"), "a knock needs no layer: a whisper is not targeting")
  local ok, why = s:Actionable(s.nearby["G-U"], "duel")
  H.notOk(ok, "a duel on coordinates alone does"); H.eq(why, "layer")
  H.ok(s:Actionable(s.nearby["G-S"], "duel"))
  -- the pop-up announces them all: "someone nearby should exist" (the owner);
  -- its rows say which may be elsewhere (the glue reads Social:Unsure)
  local due = s:PopupDue(5, here, { enabled = true })
  H.eq(due.total, 4, "announced, whatever their layer")
  -- the moment one is confirmed: here, the client shows them as a unit
  s:Sighted(10, "G-U")
  H.eq(names(), "Earshot,Other?,Same,Untold", "seen as a unit: the mark goes")
  H.ok(s:Actionable(s.nearby["G-U"], "duel"))
  s:Hear(20, "Untold", zoneCard("G-U", nil), "zone")
  H.eq(names(), "Earshot,Other?,Same,Untold", "their next zone line does not undo it")
  -- everyone keeps talking on the channel (so nobody is forgotten meanwhile)
  local function relisten(t)
    s:Hear(t, "Same", zoneCard("G-S", "4471"), "zone"); s:Hear(t, "Other", zoneCard("G-O", "9002"), "zone")
    s:Hear(t, "Untold", zoneCard("G-U", nil), "zone"); s:Hear(t, "Earshot", zoneCard("G-E", "9002"), "beacon")
  end
  -- a confirmation lasts CONFIRM_KEEP (3 minutes) from its last evidence, then lapses:
  -- still listed, marked again -- never gone
  H.eq(S.CONFIRM_KEEP, 180, "about three minutes, not half an hour")
  relisten(100); s:Expire(10 + S.CONFIRM_KEEP)
  H.eq(names(), "Earshot,Other?,Same,Untold", "within CONFIRM_KEEP of the sighting")
  relisten(150); s:Expire(11 + S.CONFIRM_KEEP)
  H.eq(names(), "Earshot,Other?,Same,Untold?", "past it: back to 'may be on another layer', still listed")
  -- fresh evidence renews it: a second sighting carries it past the first one's end
  s:Sighted(200, "G-U"); relisten(300); s:Sighted(300, "G-U"); relisten(450)
  s:Expire(200 + S.CONFIRM_KEEP + 20)
  H.eq(names(), "Earshot,Other?,Same,Untold", "renewed by the later sighting")
  -- OUR layer may have moved (a group change, a new zone): every confirmation
  -- goes at once, party members excepted, and nobody leaves the list
  s.nearby["G-S"].party = true
  H.eq(s:LayerMayHaveChanged(470), 3, "Earshot, Same and Untold lose theirs")
  H.eq(names(), "Earshot?,Other?,Same,Untold?", "only the party member stays confirmed")
  relisten(475)
  H.eq(names(), "Earshot,Other?,Same,Untold?", "fresh evidence (earshot) counts again; the old sighting is gone")
  -- our own marks turn over completely: confirmations made under the old ones lapse
  s.nearby["G-S"].party = nil
  relisten(476)
  s.layer = "7007"
  s:Expire(477)
  H.eq(names(), "Earshot?,Other?,Same?,Untold?", "no mark in common with those we held when they were confirmed")
  -- a question they whispered us puts them on our layer too
  s:Hear(480, "Other", zoneCard("G-O", "9002"), "zone")
  H.ok(names():find("Other?", 1, true))
  s:HeardWhisper(480, "Other", "G-O", true)
  H.ok(names():find("Other,", 1, true), "they asked where we stand: confirmed")
  -- a sighting before their first line counts when it arrives
  s:Sighted(481, "G-NEW")
  s:Hear(482, "Newcomer", zoneCard("G-NEW", nil), "zone")
  H.ok(names():find("Newcomer,", 1, true), "seen first, heard later: confirmed")
  -- several marks each: one in common is enough
  s = S.New(); s.layer = "111.222.333"
  s:Hear(1, "Shares", zoneCard("G-1", "999.222"), "zone")
  s:Hear(2, "SharesNot", zoneCard("G-2", "999.888"), "zone")
  H.eq(S.Layer(s.nearby["G-1"], s.layer), "same"); H.eq(S.Layer(s.nearby["G-2"], s.layer), "unknown")
  H.eq(S.Decode(S.Card("B", { guid = "G", class = "MAGE", rank = 5, layer = "111.222.333" })).layer, "111.222.333")
  -- a client that cannot read its own layer confirms nobody by marks
  s = S.New()
  s:Hear(1, "Anyone", zoneCard("G-A", "4471"), "zone")
  H.eq(S.Layer(s.nearby["G-A"], s.layer), "unknown"); H.eq(s:CountNear(here), 1)
  H.eq((s:CountUnconfirmed(here)), 1)
end)

H.suite("social ui: the layer is read from creatures, sent, marks the unconfirmed, and decides who can be duelled untargeted", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    foreverClient(joined)
    Stub.Advance(50)
    H.ok(S:Report():find("Layer unknown", 1, true), S:Report())
    -- a player's pet says nothing; a creature does
    Stub.units.target = { name = "Imp", guid = "Creature-0-4170-0-9999-416-00001A2B3C", playerControlled = true }
    Stub.Fire("PLAYER_TARGET_CHANGED")
    H.eq(S.state.layer, nil, "a summoned pet may be from anywhere")
    Stub.units.mouseover = { name = "Wolf", guid = "Creature-0-4170-0-4471-299-00001A2B3C" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    H.eq(S.state.layer, "4471")
    H.ok(S:Report():find("Layer marks 4471", 1, true), S:Report())
    Stub.units.mouseover = { name = "Somebody", isPlayer = true, guid = "Player-1-0000FFFF" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    H.eq(S.state.layer, "4471", "a player's GUID is not a layer")
    S.state.lastBeaconAt = nil; Stub.Advance(2)
    local line
    for _, l in ipairs(sent("FHNEAR")) do if l.channel == "CHANNEL" then line = l end end
    H.eq(ns.Social.Decode(line.msg).layer, "4471", "and it goes out in the beacon")
    local function zone(guid, name, layer, x)
      hear(ns, ns.Social.Card("B", { guid = guid, class = "PRIEST", rank = 7, layer = layer }, { x = x, y = 0, instance = 0 }), "CHANNEL", name)
    end
    zone("Player-1-BB", "Anduin", "4471", 4)
    zone("Player-1-CC", "Valeera", "9002", 4)
    zone("Player-1-DD", "Jaina", nil, 4)
    -- the owner's call, 2026-12-13 (refined): found whatever the layer, marked in words
    H.eq(S:Count(), 3, "everyone in range is found, whatever their layer")
    H.ok(S:Report():find("3 players near (2 layer unconfirmed)", 1, true), S:Report())
    S:Show()
    local function row(name)
      for _, r in ipairs(S.nearCol.rows) do
        if r.name:IsShown() and r.name:GetText() == name then return r end
      end
    end
    H.ok(row("Jaina").sub:GetText():find("may be on another layer", 1, true), row("Jaina").sub:GetText())
    H.ok(row("Valeera").sub:GetText():find("may be on another layer", 1, true), "a different number is no confirmation")
    H.notOk(row("Anduin").sub:GetText():find("another layer", 1, true), "a mark in common is")
    for _, name in ipairs({ "Anduin", "Jaina", "Valeera" }) do
      H.notOk(row(name).sub:GetText():find("~", 1, true), "no cryptic '~' any more")
    end
    H.eq(row("Anduin").button.text:GetText(), "Duel", "beside you and confirmed: Duel")
    H.eq(row("Jaina").button.text:GetText(), "Knock", "beside you but unconfirmed: Knock -- coordinates match on every layer")
    H.ok(S.nearCol.foot:GetText():find("you can knock for them; to duel you need to be able to see them", 1, true),
         S.nearCol.foot:GetText())
    -- a second creature with another number: both are kept, and both are sent
    Stub.units.mouseover = { name = "Bear", guid = "Creature-0-4170-0-7007-822-00001A2B3C" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    H.eq(S.state.layer, "7007.4471", "the number changes from creature to creature; the last few are all ours")
    hear(ns, ns.Social.Card("B", { guid = "Player-1-EE", class = "DRUID", rank = 3, layer = "1.7007" }, { x = 9, y = 0, instance = 0 }), "CHANNEL", "Malfurion")
    H.eq(ns.Social.Layer(S.state.nearby["Player-1-EE"], S.state.layer), "same", "one in common confirms it")
    S.state:Forget("Player-1-EE"); S:Refresh(true)
    -- Jaina, unconfirmed and not on screen: a Duel (a stale pop-up, a direct
    -- call) does not start on coordinates alone -- no question, no challenge
    local jaina = S.state.nearby["Player-1-DD"]
    local n, duels = #sent("FHNEAR"), #sent("FHDUEL")
    H.notOk(S:Duel(jaina), "Duel without a unit is refused")
    H.ok(S.nearCol.foot:GetText():find(
      "Jaina may be on another layer - if you can see them, target them and press Duel; otherwise Knock and group up.", 1, true),
      S.nearCol.foot:GetText())
    H.eq(#sent("FHNEAR"), n, "no question went out"); H.eq(#sent("FHDUEL"), duels, "and no challenge")
    H.eq(S.pending, nil)
    -- but her row knocks, and the knock goes
    click(row("Jaina").button)
    local k = sent("FHNEAR")
    H.eq(#k, n + 1); H.eq(k[#k].target, "Jaina")
    H.eq(k[#k].msg, "K;1;" .. ME, "a plain knock: no layer flag")
    -- she comes into view (a nameplate): on our layer, and Duel at once
    Stub.units.nameplate3 = { name = "Jaina", class = "MAGE", isPlayer = true, guid = "Player-1-DD" }
    Stub.Advance(6)
    Stub.units.nameplate3 = nil
    S:Refresh(true)
    H.eq(row("Jaina").button.text:GetText(), "Duel", "seen once: Duel")
    H.notOk(row("Jaina").sub:GetText():find("another layer", 1, true), "and the mark is gone")
    H.ok(S:Report():find("3 players near (1 layer unconfirmed)", 1, true), S:Report())
    -- Anduin: the question goes out, and the answer beside us is a challenge
    H.ok(S:Duel(S.state.nearby["Player-1-BB"]))
    hear(ns, ns.Social.Card("A", { guid = "Player-1-BB", class = "PRIEST", rank = 7, layer = "4471" }, { x = 3, y = 0, instance = 0 }), "WHISPER", "Anduin")
    H.eq(#sent("FHDUEL"), 1); H.eq(sent("FHDUEL")[1].target, "Anduin")
    Main:Decline(); Main.session = nil
    -- an answer carrying other marks does not undo a confirmation: marks differ creature to creature
    H.ok(S:Duel(S.state.nearby["Player-1-BB"]))
    local duelLines = #sent("FHDUEL")
    hear(ns, ns.Social.Card("A", { guid = "Player-1-BB", class = "PRIEST", rank = 7, layer = "9002" }, { x = 3, y = 0, instance = 0 }), "WHISPER", "Anduin")
    H.eq(#sent("FHDUEL"), duelLines + 1)
    H.eq(ns.Social.Layer(S.state.nearby["Player-1-BB"], S.state.layer), "same")
    Main:Decline(); Main.session = nil
    -- Valeera, unconfirmed but targeted: the unit is the proof, and Duel goes through as ever
    Stub.units.target = { name = "Valeera", class = "PRIEST", isPlayer = true, guid = "Player-1-CC", pos = { 4, 0, 0 } }
    Stub.interactDistance = true
    local before = #sent("FHDUEL")
    H.ok(S:Duel(S.state.nearby["Player-1-CC"]), "a visible unit needs no layer guess")
    Stub.Advance(3)        -- the duel's own send throttle, after two challenges already
    local hello
    for i, l in ipairs(sent("FHDUEL")) do
      if i > before and l.target == "Valeera" and l.msg:find(";HI;", 1, true) then hello = true end
    end
    H.ok(hello, "the ordinary HELLO goes to her")
    H.eq(ns.Social.Layer(S.state.nearby["Player-1-CC"], S.state.layer), "same", "and seeing her confirmed her")
    Main:Decline(); Main.session = nil; Stub.units.target = nil
    -- riding into the next zone forgets the layer, and every confirmation with it
    local listed = S:Count()
    H.eq(ns.Social.Layer(S.state.nearby["Player-1-BB"], S.state.layer), "same")
    Stub.zoneMap = 1453; Stub.Advance(2)
    H.eq(S.state.layer, nil)
    H.eq(ns.Social.Layer(S.state.nearby["Player-1-BB"], S.state.layer), "unknown", "a new zone: Anduin is unconfirmed again")
    H.eq(S:Count(), listed, "but nobody leaves the list")
    Stub.units.mouseover = { name = "Somebody", isPlayer = true, guid = "Player-1-0000FFFF" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT"); H.eq(S.state.layer, nil, "a player under the pointer does not bring it back")
    Stub.units.mouseover = { name = "Boar", guid = "Creature-0-4170-0-5120-113-00001A2B3C" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT"); H.eq(S.state.layer, "5120")
    -- a roster event that changes nobody moves nobody
    S.state:Sighted(S:Now(), "Player-1-CC")
    Stub.Fire("GROUP_ROSTER_UPDATE")
    H.eq(S.state.layer, "5120"); H.eq(ns.Social.Layer(S.state.nearby["Player-1-CC"], S.state.layer), "same")
    -- joining a group may move us: our marks and every confirmation go, the party's excepted
    _G.IsInGroup = function() return true end
    Stub.units.party1 = { name = "Jaina", class = "MAGE", isPlayer = true, guid = "Player-1-DD" }
    Stub.Fire("GROUP_ROSTER_UPDATE")
    H.eq(S.state.layer, nil, "joining a group forgets our marks")
    H.eq(ns.Social.Layer(S.state.nearby["Player-1-CC"], S.state.layer), "unknown", "and Valeera's sighting")
    Stub.Advance(1)
    H.eq(ns.Social.Layer(S.state.nearby["Player-1-DD"], S.state.layer), "same", "Jaina, in the party, is on our layer by definition")
    H.eq(S:Count(), listed)
    _G.IsInGroup = nil; Stub.units.party1 = nil
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)

-- ============================================ addresses and bounces (2026-12-13)
--[[ The report: "Anytime I try Knock for another nearby player it says <name>
     doesn't exist". A zone-channel sender need not be a name a whisper
     reaches on Forever, so cards carry the sender's own name, every player has
     a list of addresses, a bounce moves on to the next, and a player none of
     them reaches is dropped -- with the bounces kept out of the chat window. ]]

H.suite("social: a card carries its sender's own name, checked like every other field", function(ns, H)
  local S = ns.Social
  local raw = S.Card("B", { guid = "Player-1-0A", class = "MAGE", rank = 12, layer = "4471.7007", name = "Jaina-Proudmoore" },
                     { x = 10, y = 20, instance = 0 })
  local m = S.Decode(raw, "Jaina Proudmoore")
  H.eq(m.name, "Jaina-Proudmoore"); H.eq(m.layer, "4471.7007", "the layer is where it always was")
  H.eq(select(2, raw:gsub(";", ";")), 11, "the name is an eleventh field, after the layer (the faction a twelfth)")
  -- what a client from before reads: the first ten fields, the same as ever
  local old = S.Decode(raw:match("^(.*);[^;]*;[^;]*$"))
  H.eq(old.guid, m.guid); H.eq(old.x, m.x); H.eq(old.layer, m.layer); H.eq(old.name, nil)
  H.eq(S.VERSION, 1, "no version bump: older clients read fixed positions and ignore the rest")
  -- a card from before has no name and still decodes
  local before = S.Decode("B;1;Player-1-0A;MAGE;12;;10;20;0;4471")
  H.ok(before and before.guid == "Player-1-0A"); H.eq(before.name, nil)
  H.ok(S.Decode("A;1;Player-1-0A;MAGE;12;;;;"), "an answer with no position, no layer and no name")
  -- untrusted: another first name, junk, overlong
  H.eq(S.Decode(raw, "Someone Else").name, nil, "a name that is not the sender's is dropped")
  H.eq(S.Decode(raw).name, "Jaina-Proudmoore", "with no sender to compare, only its form is checked")
  H.eq(S.Decode("B;1;G-1;MAGE;5;;1;2;0;;Bad|cffname", "Bad").name, nil, "no escape sequences")
  H.eq(S.Decode("B;1;G-1;MAGE;5;;1;2;0;;" .. ("x"):rep(49), "x").name, nil, "no longer than a name needs")
  H.eq(S.Decode("B;1;G-1;MAGE;5;;1;2;0;;   ", "x").name, nil, "blank is none")
  H.eq(S.Decode("B;1;G-1;MAGE;5;;1;2;0;;Name", "Name-Realm").name, "Name", "a realm on the sender is not another first name")
  local e = S.New():Hear(1, "Jaina Proudmore", { guid = "G", class = "MAGE", rank = 5, name = "Mallory-Evil" }, "zone")
  H.eq(e.cardName, nil, "Hear checks it again, whatever decoded it")
  -- a long card still fits what older clients accept
  local long = S.Card("Q", { guid = "Player-1234-0ABCDEF0", class = "WARLOCK", rank = 0, legend = 9999999,
                              layer = "1234567890.1234567890.1234567890.1234567890", name = ("n"):rep(48) },
                      { x = -9999999, y = -9999999, instance = 9999 })
  H.ok(#long <= 200, "under the 200-byte cap: " .. #long)
  -- a knock is just the GUID; a "sure" flag from an in-between build is tolerated and ignored
  H.eq(S.Decode("K;1;Player-1-0A").guid, "Player-1-0A")
  local flagged = S.Decode("K;1;Player-1-0A;1")
  H.ok(flagged and flagged.kind == "K" and flagged.guid == "Player-1-0A"); H.eq(flagged.sure, nil)
  -- H's flag rides after the GUID, where an older client would stop reading
  local h = S.Decode(S.Encode("H", "Player-1-0A", 0))
  H.eq(h.kind, "H"); H.eq(h.guid, "Player-1-0A"); H.notOk(h.shown)
  H.eq(S.Decode("Y;1;Player-1-0A;1"), nil, "a kind a client does not know is no message -- how an older one drops H")
end)

H.suite("social: the addresses to whisper are tried best first, without repeats", function(ns, H)
  local S = ns.Social
  local A = function(e) return table.concat(S.Addresses(e), " | ") end
  H.eq(A({ name = "Jaina Proudmore", cardName = "Jaina-Proudmoore", proven = "Jaina-Proven" }),
       "Jaina-Proven | Jaina-Proudmoore | Jaina Proudmore | Jaina-Proudmore", "proven, their card, the sender, the sender hyphenated")
  H.eq(A({ name = "Jaina Proudmore", cardName = "Jaina-Proudmore" }), "Jaina-Proudmore | Jaina Proudmore", "no address twice")
  H.eq(A({ name = "Jaina Proudmore", cardName = "JAINA-PROUDMORE", proven = "jaina-Proudmore" }), "jaina-Proudmore | Jaina Proudmore",
       "nor the same one in other capitals")
  H.eq(A({ name = "Name-Realm", cardName = "Name" }), "Name-Realm",
       "'Name' from a client whose line reads 'Name-Realm' adds nothing, and may be someone else here")
  H.eq(A({ name = "Plain" }), "Plain", "an old card: the sender alone")
  -- the server's spelling of a bounced name need not be ours
  H.ok(S.SameAddress("Jaina Proudmore", "jaina-Proudmore")); H.ok(S.SameAddress("Jaina", "Jaina-Proudmore"), "the first name alone")
  H.ok(S.SameAddress("Name-Realm", "Name"), "a realm added"); H.notOk(S.SameAddress("Jonathan", "Jaina-Proudmore"))
end)

H.suite("social: the 'no such player' line is read in the client's own language", function(ns, H)
  local S = ns.Social
  local en = S.NotFoundPattern("No player named '%s' is currently playing.")
  H.eq(S.NotFoundName("No player named 'Jaina Proud More' is currently playing.", en), "Jaina Proud More")
  H.eq(S.NotFoundName("No player named 'Jaina-Proudmore' is currently playing.", en), "Jaina-Proudmore")
  H.eq(S.NotFoundName("No player named 'X' is currently playing. Or is it?", en), nil, "the whole line, not a part")
  H.eq(S.NotFoundName("Jaina has come online.", en), nil)
  H.eq(S.NotFoundPattern(nil), en, "no global: the English text")
  H.eq(S.NotFoundPattern("nonsense without a slot"), en)
  local de = S.NotFoundPattern("Kein Spieler mit Namen '%s' ist derzeit online.")
  H.eq(S.NotFoundName("Kein Spieler mit Namen 'Jo-Hats' ist derzeit online.", de), "Jo-Hats")
  local magic = S.NotFoundPattern("[%s] (100%) not found?")
  H.eq(S.NotFoundName("[Who-Ever] (100%) not found?", magic), "Who-Ever", "magic characters are escaped")
  H.eq(S.NotFoundName("[Who-Ever] (100) not found?", magic), nil)
  local ordered = S.NotFoundPattern("'%1$s' n'est pas en ligne.")
  H.eq(S.NotFoundName("'Jean-Luc' n'est pas en ligne.", ordered), "Jean-Luc", "a numbered slot")
end)

H.suite("social: a bounced whisper moves to the next address; when none is left the player is unreachable", function(ns, H)
  local S = ns.Social
  local here = { x = 0, y = 0, instance = 0 }
  local s = S.New()
  local e = s:Hear(1, "Jaina Proudmore", { guid = "G-J", class = "ROGUE", rank = 9, x = 60, y = 0, instance = 0,
                                        name = "Jaina-Proudmoore" }, "beacon")
  -- first address bounces, the second lands
  local t = s:StartWhisper(10, { entry = e, payload = "K;1;me;1", purpose = "knock" })
  H.eq(t.name, "Jaina-Proudmoore")
  H.eq(s:WhisperNotFound(10.5, "Someone Else"), nil, "a bounce for a name we did not whisper is not ours")
  local how, same = s:WhisperNotFound(10.5, "Jaina-Proudmoore")
  H.eq(how, "retry"); H.ok(same == t); H.eq(t.name, "Jaina Proudmore"); H.eq(t.payload, "K;1;me;1")
  H.eq(s:SweepWhispers(12), nil, "still within the wait")
  local done = s:SweepWhispers(10.5 + S.WHISPER_WAIT + 0.1)
  H.ok(done and done[1] == t, "no bounce: taken for someone online")
  H.eq(s:WhisperNotFound(20, "Jaina Proudmore"), nil, "a bounce that late is no longer matched")
  H.eq(s:CountNear(here), 1); H.ok(s:Actionable(e, "knock")); H.ok(s:Actionable(e, "duel"))
  -- every address bounces
  t = s:StartWhisper(30, { entry = e, payload = "K;1;me;1", purpose = "knock" })
  H.eq(s:WhisperNotFound(30.2, "Jaina-Proudmoore"), "retry")
  H.eq(s:WhisperNotFound(30.4, "Jaina Proudmore"), "retry"); H.eq(t.name, "Jaina-Proudmore")
  how = s:WhisperNotFound(30.6, "Jaina-Proudmore")
  H.eq(how, "failed"); H.ok(t.failed)
  H.eq(#s:List(here), 0, "unreachable: off the list"); H.eq(s:CountNear(here), 0, "and the count")
  H.eq(s:PopupDue(31, here, { enabled = true }), nil, "and the pop-up")
  local ok, why = s:Actionable(e, "knock"); H.notOk(ok, "not even a knock"); H.eq(why, "unreachable")
  H.eq(select(2, s:CountUnconfirmed(here)), 1, "/fh nearby counts them")
  H.eq(s:WhisperNotFound(30.8, "Jaina-Proudmore"), nil, "nothing left to fail twice")
  -- heard again on the channel: still out
  s:Hear(40, "Jaina Proudmore", { guid = "G-J", class = "ROGUE", rank = 9, x = 60, y = 0, instance = 0 }, "beacon")
  H.eq(s:CountNear(here), 0, "a beacon does not undo it")
  -- a whisper from them does, and that address goes first from then on
  s:HeardWhisper(41, "Jaina-Real", "G-J")
  H.eq(s:CountNear(here), 1); H.eq(S.Addresses(e)[1], "Jaina-Real")
  -- so does seeing them, and so does time
  s:StartWhisper(50, { entry = e, payload = "Q", purpose = "ask", to = { "Nope" } })
  H.eq(s:WhisperNotFound(50, "Nope"), "failed"); H.eq(s:CountNear(here), 0)
  s:Sighted(51, "G-J"); H.eq(s:CountNear(here), 1, "seen as a unit")
  s:StartWhisper(60, { entry = e, payload = "Q", purpose = "ask", to = { "Nope" } })
  s:WhisperNotFound(60, "Nope")
  s:Hear(60 + S.UNREACHABLE_FOR, "Jaina Proudmore", { guid = "G-J", class = "ROGUE", rank = 9, x = 60, y = 0, instance = 0 }, "beacon")
  s:Expire(61 + S.UNREACHABLE_FOR)
  H.eq(s:CountNear(here), 1, "and after UNREACHABLE_FOR they may be tried again")
  -- two whispers to one address: one bounce moves only the older
  local a = s:StartWhisper(70, { key = "x", payload = "1", purpose = "ask", to = { "Dup", "Dup2" } })
  local b = s:StartWhisper(70, { key = "y", payload = "2", purpose = "ask", to = { "Dup", "Dup3" } })
  s:WhisperNotFound(70.1, "Dup"); H.eq(a.name, "Dup2"); H.eq(b.name, "Dup")
end)

H.suite("social: only our own fresh whispers' bounces are kept out of chat", function(ns, H)
  local S = ns.Social
  local s = S.New()
  s:StartWhisper(10, { key = "k", payload = "K", purpose = "knock", to = { "Jaina-Proudmore", "Jaina Proudmore" } })
  H.ok(s:Suppress(10.2, "Jaina-Proudmore"), "a bounce of ours")
  H.notOk(s:Suppress(10.2, "Somebody"), "never a name we did not whisper")
  s:WhisperNotFound(10.3, "Jaina-Proudmore")
  H.ok(s:Suppress(10.3, "Jaina-Proudmore"), "still hidden in the other chat windows after the handler moved on")
  H.ok(s:Suppress(10.3, "Jaina Proudmore"))
  s:NoteTyped(10.4, "Jaina Proudmore")
  H.notOk(s:Suppress(10.5, "Jaina Proudmore"), "the player typed a whisper to it: theirs to see")
  s:SweepWhispers(10.4 + S.WHISPER_WAIT + 1)
  H.notOk(s:Suppress(10.4 + S.WHISPER_WAIT + 1, "Jaina-Proudmore"), "and nothing is hidden for long")
end)

-- a zone of the Forever client with our layer read, and our own line heard back
local function foreverZone(ns, joined)
  foreverClient(joined)
  Stub.Advance(50)
  local line
  for _, l in ipairs(sent("FHNEAR")) do if l.channel == "CHANNEL" then line = l end end
  hear(ns, line.msg, "CHANNEL", "Tester")
  Stub.units.mouseover = { name = "Wolf", guid = "Creature-0-4170-0-4471-299-00001A2B3C" }
  Stub.Fire("UPDATE_MOUSEOVER_UNIT")
  Stub.units.mouseover = nil
  return line
end

local function zoneCard(ns, guid, x, name, layer)
  return ns.Social.Card("B", { guid = guid, class = "ROGUE", rank = 9, layer = layer or "4471", name = name },
                        { x = x, y = 0, instance = 0 })
end

local function bounceLine(name) return ("No player named '%s' is currently playing."):format(name) end

local function chatCount(text)
  local n = 0
  for _, l in ipairs(Stub.R.chat) do if tostring(l):find(text, 1, true) then n = n + 1 end end
  return n
end

H.suite("social ui: a knock tries the next address on a bounce, hides it, and says heard only when heard", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    Stub.units.player.last = "Bestfriend"
    local mine = foreverZone(ns, joined)
    H.eq(ns.Social.Decode(mine.msg).name, "Tester-Bestfriend", "our card carries the name a whisper reaches us by")
    hear(ns, zoneCard(ns, "Player-1-JJ", 60, "Jaina-Proudmoore"), "CHANNEL", "Jaina Proudmore")
    local e = S.state.nearby["Player-1-JJ"]
    H.eq(e.cardName, "Jaina-Proudmoore"); H.eq(S:Count(), 1)
    S:Show(); S:Refresh(true)
    local row = S.nearCol.rows[1]
    H.eq(row.button.text:GetText(), "Knock")
    local n = #sent("FHNEAR")
    click(row.button)
    local k = sent("FHNEAR")
    H.eq(#k, n + 1); H.eq(k[n + 1].target, "Jaina-Proudmoore", "first the name their own card carries")
    local m = ns.Social.Decode(k[n + 1].msg)
    H.eq(m.kind, "K")
    H.ok(S.nearCol.foot:GetText():find("Knocking for Jaina Proudmore", 1, true), S.nearCol.foot:GetText())
    -- the server bounces it: hidden from chat, and the next address is tried
    local line = bounceLine("Jaina-Proudmoore")
    H.notOk(Stub.ChatShows("CHAT_MSG_SYSTEM", line), "our bounce is kept out of the chat window")
    Stub.Fire("CHAT_MSG_SYSTEM", line)
    H.notOk(Stub.ChatShows("CHAT_MSG_SYSTEM", line), "in every window, whichever runs first")
    k = sent("FHNEAR")
    H.eq(#k, n + 2); H.eq(k[n + 2].target, "Jaina Proudmore", "then the sender as the line arrived"); H.eq(k[n + 2].msg, k[n + 1].msg)
    H.ok(Stub.ChatShows("CHAT_MSG_SYSTEM", bounceLine("Somebody Else")), "a bounce we did not cause is left alone")
    -- this one lands, and their client says so
    hear(ns, ns.Social.Encode("H", "Player-1-JJ", 1), "WHISPER", "Jaina Proudmore")
    H.ok(S.nearCol.foot:GetText():find("Jaina Proudmore heard your knock", 1, true), S.nearCol.foot:GetText())
    H.eq(e.proven, "Jaina Proudmore", "the address that answered is kept")
    H.eq(ns.Social.Addresses(e)[1], "Jaina Proudmore", "and is tried first from now on")
    Stub.Advance(8)
    H.ok(S.nearCol.foot:GetText():find("heard your knock", 1, true), "and nothing contradicts it later")
    -- an older client sends no "H": silence past the wait is "reached", not "heard"
    Stub.Advance(ns.Social.KNOCK_COOLDOWN)
    S:Refresh(true); click(row.button)
    k = sent("FHNEAR"); H.eq(k[#k].target, "Jaina Proudmore")
    Stub.Advance(ns.Social.WHISPER_WAIT + 2)
    H.ok(S.nearCol.foot:GetText():find("Your knock reached Jaina Proudmore", 1, true), S.nearCol.foot:GetText())
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)

H.suite("social ui: when every address bounces, the player is unreachable, said once, until they whisper", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    foreverZone(ns, joined)
    hear(ns, zoneCard(ns, "Player-1-GG", 60, "Ghost-Rider"), "CHANNEL", "Ghost Rider")
    H.eq(S:Count(), 1)
    local e = S.state.nearby["Player-1-GG"]
    local said = chatCount("can't be reached")
    H.ok(S:Act(e), "a knock goes out")
    Stub.Fire("CHAT_MSG_SYSTEM", bounceLine("Ghost-Rider"))
    local k = sent("FHNEAR"); H.eq(k[#k].target, "Ghost Rider")
    -- the player types a whisper to the same name: their bounce is theirs to see
    SendChatMessage("you there?", "WHISPER", nil, "Ghost Rider")
    H.ok(Stub.ChatShows("CHAT_MSG_SYSTEM", bounceLine("Ghost Rider")), "never hide a whisper the player typed")
    Stub.Fire("CHAT_MSG_SYSTEM", bounceLine("Ghost Rider"))
    H.eq(chatCount("can't be reached"), said + 1, "no address left: said plainly")
    H.ok(Stub.R.chat[#Stub.R.chat]:find("may have moved on or be on another layer", 1, true), Stub.R.chat[#Stub.R.chat])
    H.eq(chatCount("knocked for Ghost"), 0, "never 'you knocked'")
    H.eq(S:Count(), 0, "and they leave the list")
    H.ok(S:Report():find("1 unreachable", 1, true), S:Report())
    Stub.Advance(10)
    H.eq(chatCount("can't be reached"), said + 1, "once")
    H.eq(chatCount("knock reached"), 0, "and no 'reached' after it")
    -- still beaconing (so the entry is not simply forgotten as silent)
    for _ = 1, 3 do
      hear(ns, zoneCard(ns, "Player-1-GG", 30, "Ghost-Rider"), "CHANNEL", "Ghost Rider")
      Stub.Advance(ns.Social.POPUP_GAP / 2)
    end
    H.ok(S.state.nearby["Player-1-GG"] == e, "still known")
    H.eq(S:Count(), 0, "their next beacons do not bring them back")
    H.ok(not S.popup or not S.popup.frame:IsShown() or S.popup.rows[1].entry ~= e, "nor pop them up")
    H.notOk(S:Knock(e), "nor can they be knocked")
    -- they whisper us: reachable after all, at that address
    hear(ns, ns.Social.Card("Q", { guid = "Player-1-GG", class = "ROGUE", rank = 9 }, { x = 30, y = 0, instance = 0 }), "WHISPER", "Ghost-Rider-Real")
    H.eq(S:Count(), 1, "a whisper from them brings them back")
    H.eq(ns.Social.Addresses(e)[1], "Ghost-Rider-Real")
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)

H.suite("social ui: Duel's question resolves to 'can't be reached', and glances fail silently", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    foreverZone(ns, joined)
    hear(ns, zoneCard(ns, "Player-1-NN", 5, nil), "CHANNEL", "Nobody Here")
    local e = S.state.nearby["Player-1-NN"]
    S:Show(); S:Refresh(true)
    H.eq(S.nearCol.rows[1].button.text:GetText(), "Duel")
    click(S.nearCol.rows[1].button)
    H.ok(S.nearCol.foot:GetText():find("Looking for Nobody Here", 1, true), S.nearCol.foot:GetText())
    local q = sent("FHNEAR"); H.eq(q[#q].target, "Nobody Here"); H.eq(ns.Social.Decode(q[#q].msg).kind, "Q")
    Stub.Fire("CHAT_MSG_SYSTEM", bounceLine("Nobody Here"))
    q = sent("FHNEAR"); H.eq(q[#q].target, "Nobody-Here", "spaces made hyphens")
    Stub.Advance(3)     -- a slow bounce restarts the wait for an answer
    Stub.Fire("CHAT_MSG_SYSTEM", bounceLine("Nobody-Here"))
    H.ok(S.nearCol.foot:GetText():find("Nobody Here can't be reached from here", 1, true), S.nearCol.foot:GetText())
    H.eq(S.pending, nil, "the question is over")
    Stub.Advance(6)
    H.notOk(S.nearCol.foot:GetText():find("No answer", 1, true), "and does not hang on to say 'no answer' too")
    H.eq(#sent("FHDUEL"), 0)
    S.window:Hide()
  end)
  restoreClient()
  if not ok then error(err, 0) end
  -- the glance fallback: a mouse-over question that bounces leaves no trace in chat
  withSocial(ns, function(Main, S)
    C_ChatInfo.SendAddonMessage = function(prefix, msg, channel, target)
      Stub.R.calls[#Stub.R.calls + 1] = { what = "SendAddonMessage", args = { prefix, msg, channel, target } }
      if channel == "WHISPER" or channel == "GUILD" then return 0 end
      return 4
    end
    Stub.Advance(60)
    H.eq(S.state.broadcast, "refused")
    Stub.units.mouseover = { name = "Anduin", last = "Wrynn", class = "PRIEST", isPlayer = true, guid = "Player-1-BB" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    local q = sent("FHNEAR"); H.eq(q[#q].target, "Anduin-Wrynn", "first and last name, as /fh duel addresses a unit")
    local chat = #Stub.R.chat
    H.notOk(Stub.ChatShows("CHAT_MSG_SYSTEM", bounceLine("Anduin-Wrynn")))
    Stub.Fire("CHAT_MSG_SYSTEM", bounceLine("Anduin-Wrynn"))
    H.eq(#Stub.R.chat, chat, "nothing said about a question the player never asked")
    H.ok(S.state.unreachable["Player-1-BB"], "only marked")
  end)
end)

H.suite("social ui: a knock from someone whose layer is unconfirmed is shown, marked, and acknowledged", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    foreverZone(ns, joined)
    -- three zone players whose layer we cannot confirm: found, and announced
    -- ("someone nearby should exist", the owner), each row saying so
    hear(ns, zoneCard(ns, "Player-1-VV", 60, "Valeera-Sanguinar", "9002"), "CHANNEL", "Valeera Sanguinar")
    hear(ns, zoneCard(ns, "Player-1-OO", 5, nil, "9002"), "CHANNEL", "Oldclient")
    hear(ns, zoneCard(ns, "Player-1-TT", 60, nil, "9002"), "CHANNEL", "Thirdone")
    Stub.Advance(3)
    H.eq(S:Count(), 3, "all three are listed")
    H.ok(S.popup and S.popup.frame:IsShown(), "and the pop-up says someone is nearby")
    for i = 1, 3 do
      local r = S.popup.rows[i]
      H.eq(r.sub:GetText(), "may be on another layer")
      H.eq(r.button.text:GetText(), "Knock", "Knock, even for the one 5 yards off by coordinates")
      H.ok(r.whisper:IsShown(), "with Whisper beside it")
    end
    S:HidePopup(true)
    -- she knocks: they asked, so the player decides -- on screen, marked
    local n = #sent("FHNEAR")
    hear(ns, ns.Social.Encode("K", "Player-1-VV"), "WHISPER", "Valeera-Sanguinar")
    H.ok(S.popup and S.popup.frame:IsShown(), "the knock is on screen")
    H.eq(S.popup.title:GetText(), "Valeera Sanguinar wants a game!")
    H.eq(S.popup.rows[1].sub:GetText(), "may be on another layer")
    H.eq(S.popup.rows[1].button.text:GetText(), "Knock")
    local a = sent("FHNEAR"); H.eq(#a, n + 1)
    H.eq(a[n + 1].target, "Valeera-Sanguinar", "answered at the address the knock came from")
    local h = ns.Social.Decode(a[n + 1].msg); H.eq(h.kind, "H"); H.ok(h.shown)
    H.eq(ns.Social.Layer(S.state.nearby["Player-1-VV"], S.state.layer), "unknown", "a knock is no confirmation")
    S:HidePopup(true)
    -- a knock from an in-between build with a "sure" flag: the flag means nothing
    hear(ns, "K;1;Player-1-OO;1", "WHISPER", "Oldclient")
    H.ok(S.popup.frame:IsShown())
    H.eq(S.popup.rows[1].button.text:GetText(), "Knock", "beside us by coordinates, unconfirmed: still Knock")
    H.eq(ns.Social.Layer(S.state.nearby["Player-1-OO"], S.state.layer), "unknown")
    a = sent("FHNEAR")
    hear(ns, "K;1;Player-1-OO", "WHISPER", "Oldclient")
    H.eq(#sent("FHNEAR"), #a, "one ack per knocker per half minute")
    S:HidePopup(true)
    -- mid-fight: held, and the ack says so
    Stub.units.player.inCombat = true
    hear(ns, "K;1;Player-1-TT", "WHISPER", "Thirdone")
    Stub.units.player.inCombat = nil
    H.notOk(S.popup.frame:IsShown(), "not in the middle of a fight")
    a = sent("FHNEAR"); h = ns.Social.Decode(a[#a].msg)
    H.eq(h.kind, "H"); H.notOk(h.shown, "the ack says it was not shown")
    hear(ns, ns.Social.Encode("K", "Player-1-ZZ"), "WHISPER", "Stranger")
    H.eq(#sent("FHNEAR"), #a, "and no ack to someone who has shown no card")
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)

-- =========================================== the Whisper button (2026-12-13)
--[[ The owner: "have a knock or whisper, and whisper prefills something like
     'Hey! Want to duel in Hearthstone?'". The addon only opens the player's
     chat box; the player presses Enter, so it is their whisper. ]]

H.suite("social: the whisper line is addressed so /w cannot split the name", function(ns, H)
  local S = ns.Social
  H.eq(S.WHISPER_TEXT, "Hey! Want to duel in Hearthstone?")
  H.eq(S.WhisperLine({ name = "Jaina Proudmore", cardName = "Jaina-Proudmoore" }),
       "/w Jaina-Proudmoore Hey! Want to duel in Hearthstone?", "their card's First-Last")
  H.eq(select(2, S.WhisperLine({ name = "Jaina Proudmore", cardName = "Jaina-Proudmoore", proven = "Jaina-Real" })),
       "Jaina-Real", "an address that has whispered us comes first")
  H.eq(select(2, S.WhisperLine({ name = "Jaina Proudmore" })), "Jaina-Proudmore",
       "never a space: '/w Jaina Proudmore ...' would make 'Proudmore' the start of the message")
  H.eq(select(2, S.WhisperLine({ name = "Jaina Proudmore", proven = "Jaina Proudmore" })), "Jaina-Proudmore")
  H.eq(S.WhisperLine({}), nil, "no address, no line")
end)

H.suite("social ui: Whisper opens the player's chat box prefilled, sends nothing, and leaves its bounce in chat", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    foreverZone(ns, joined)
    hear(ns, zoneCard(ns, "Player-1-JJ", 60, "Jaina-Proudmoore"), "CHANNEL", "Jaina Proudmore")
    hear(ns, zoneCard(ns, "Player-1-CL", 5, "Close-By"), "CHANNEL", "Close By")
    S:Show(); S:Refresh(true)
    local rows = {}
    for _, r in ipairs(S.nearCol.rows) do if r.name:IsShown() then rows[r.name:GetText()] = r end end
    local jaina, close = rows["Jaina Proudmore"], rows["Close By"]
    H.eq(jaina.button.text:GetText(), "Knock"); H.ok(jaina.whisper:IsShown(), "Whisper beside Knock")
    H.eq(close.button.text:GetText(), "Duel"); H.notOk(close.whisper:IsShown(), "and not beside Duel")
    local function count(what) return Stub.Count(what) end
    local addon, chat = count("SendAddonMessage"), count("SendChatMessage")
    click(jaina.whisper)
    H.eq(Stub.chatOpened, "/w Jaina-Proudmoore Hey! Want to duel in Hearthstone?", "the chat box, prefilled")
    H.eq(count("SendAddonMessage"), addon, "the addon sends nothing")
    H.eq(count("SendChatMessage"), chat, "not even the whisper: the player presses Enter")
    -- the player presses Enter, after our own knock went to the same address
    Stub.Advance(ns.Social.WHISPER_WAIT + 1)
    click(jaina.button)
    local k = sent("FHNEAR"); H.eq(k[#k].target, "Jaina-Proudmoore")
    SendChatMessage(ns.Social.WHISPER_TEXT, "WHISPER", nil, "Jaina-Proudmoore")
    H.ok(Stub.ChatShows("CHAT_MSG_SYSTEM", bounceLine("Jaina-Proudmoore")),
         "the bounce of the player's own whisper is theirs to see, though we whispered there too")
    -- after an answer from another address, that one is used
    hear(ns, ns.Social.Card("Q", { guid = "Player-1-JJ", class = "ROGUE", rank = 9 }, { x = 60, y = 0, instance = 0 }),
         "WHISPER", "Jaina-Real")
    addon = count("SendAddonMessage")       -- (their question was answered)
    click(jaina.whisper)
    H.eq(Stub.chatOpened, "/w Jaina-Real Hey! Want to duel in Hearthstone?")
    -- a client with only SendTell: the box opens on them, and the text is put in it
    local told, inserted
    _G.ChatFrame_OpenChat = nil
    _G.ChatFrame_SendTell = function(name) told = name end
    _G.ChatEdit_GetActiveWindow = function() return { Insert = function(_, text) inserted = text end } end
    click(jaina.whisper)
    H.eq(told, "Jaina-Real"); H.eq(inserted, "Hey! Want to duel in Hearthstone?")
    -- a client with neither: the line, printed for them to type
    _G.ChatFrame_SendTell, _G.ChatEdit_GetActiveWindow = nil, nil
    local ok2, how = S:OpenWhisper(S.state.nearby["Player-1-JJ"])
    H.ok(ok2); H.eq(how, "print")
    H.ok(S.nearCol.foot:GetText():find("Whisper Jaina Real: /w Jaina-Real Hey! Want to duel in Hearthstone?", 1, true),
         S.nearCol.foot:GetText())
    H.eq(count("SendAddonMessage"), addon, "no Whisper path sent an addon line")
    H.eq(count("SendChatMessage"), chat + 1, "the one chat line is the one the player sent")
  end)
  _G.ChatFrame_SendTell, _G.ChatEdit_GetActiveWindow = nil, nil
  restoreClient()
  if not ok then error(err, 0) end
end)

H.suite("social ui: the pop-up offers Whisper beside Knock, and a preview whispers nobody", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    SlashCmdList.FOREVERHEARTHSTONE("nearby test")
    local p = S.popup
    H.ok(p.frame:IsShown())
    local sawDuel, sawKnock
    for _, r in ipairs(p.rows) do
      if r.button:IsShown() then
        local knock = r.button.text:GetText() == "Knock"
        H.eq(r.whisper:IsShown(), knock, "Whisper exactly where Knock is")
        sawDuel, sawKnock = sawDuel or not knock, sawKnock or knock
        if knock then
          Stub.chatOpened = nil
          click(r.whisper)
          H.eq(Stub.chatOpened, nil, "a made-up player is never whispered")
        end
      end
    end
    H.ok(sawKnock, "the pop-up's far players: Knock and Whisper")
    -- and in the list, a player beside you gets Duel alone
    click(p.frame)
    local first = S.nearCol.rows[1]
    H.eq(first.button.text:GetText(), "Duel"); H.notOk(first.whisper:IsShown())
    H.ok(S.nearCol.rows[2].whisper:IsShown(), "the next one, 35 yards off, Knock and Whisper")
    click(S.nearCol.rows[2].whisper)
    H.eq(Stub.chatOpened, nil)
    H.ok(S.nearCol.foot:GetText():find("only a preview", 1, true), S.nearCol.foot:GetText())
  end)
end)

-- ============================================ the single-player self-test (2026-12-13)

H.suite("social: the self-test sends a probe a second to each form of your name, and judges them", function(ns, H)
  local S = ns.Social
  local st = S.NewSelfTest(100, { first = "Tester", last = "Bestfriend", realm = "Realm", address = "Tester-Bestfriend" })
  H.eq(st:Next(100), nil, "first, a moment for our own beacon to come back")
  st:Echo(101, "Tester Bestfriend", "CHANNEL")
  local sent = {}
  for t = 101, 110 do
    local p = st:Next(t)
    if p then sent[#sent + 1] = p end
  end
  local addrs = {}
  for i, p in ipairs(sent) do addrs[i] = p.address .. "=" .. table.concat(p.labels, ",") end
  H.eq(table.concat(addrs, " "), "Tester-Bestfriend=a,c Tester Bestfriend=b,e Tester=d Zzfhselftest-Qq=bogus",
       "each address once, its forms merged, the name that cannot exist last")
  H.eq(sent[2].sentAt - sent[1].sentAt, 1, "a second apart")
  -- (a) arrives; (b) bounces; (d) says nothing; the bogus name bounces, hidden
  H.ok(st:Arrived(102, 1, "Tester-Bestfriend"))
  H.eq(st:Arrived(102, 1, "again"), nil, "once")
  H.ok(st:System(103, bounceLine("Tester Bestfriend"), "Tester Bestfriend", true))
  st:System(104, "You feel rested.", nil, false)
  H.ok(st:System(105, bounceLine("Zzfhselftest-Qq"), "Zzfhselftest-Qq", true))
  H.notOk(st:Done(105), "the first name alone still has its wait")
  H.ok(st:Done(104 + S.SELFTEST_PROBE_WAIT))
  local lines, verdict = st:Report({ date = "2026-12-13 20:00", channel = "zone channel FHN1429 (#5), broadcast ok",
    global = "No player named '%s' is currently playing.", apis = { "ChatFrame_OpenChat yes" }, filter = true, hook = true,
    layer = "4471", heard = 2, unsure = 1, unreachable = 0 })
  H.eq(verdict, "Channel sender 'Tester Bestfriend' is NOT whisperable; 'Tester-Bestfriend' is - Knock will use it.")
  local text = table.concat(lines, "\n")
  for _, want in ipairs({
    '1 Names: UnitName = "Tester", "Bestfriend"; realm "Realm"; faction (none); card address "Tester-Bestfriend".',
    'from sender "Tester Bestfriend".',
    '"Tester-Bestfriend" [a your card\'s name; c the sender with hyphens]: arrived, from sender "Tester-Bestfriend"',
    '"Tester Bestfriend" [b the channel sender as it arrived; e first and last with a space]: bounced: the server spelled it "Tester Bestfriend" (kept out of chat)',
    '"Tester" [d the first name alone]: nothing came back in 3s',
    'Name read: "Zzfhselftest-Qq"; exact spelling: yes; matched to what we sent: yes; kept out of chat: yes.',
    'Other system lines during the test: "You feel rested."',
    "Players heard: 2, layer unconfirmed: 1, unreachable: 0.",
  }) do H.ok(text:find(want, 1, true), want) end
  -- every form arriving, and no echo at all
  st = S.NewSelfTest(0, { first = "A", address = "A", echoSender = "A", echoChannel = "CHANNEL" })
  local p = st:Next(0); st:Arrived(0, p.id, "A")
  st:Next(1)
  H.eq(st:Verdict(), "Every form reached you - addressing is fine; the earlier failure was probably the other player being gone.")
  st = S.NewSelfTest(0, { first = "Tester", last = "Bestfriend", address = "Tester-Bestfriend" })
  H.eq(st:Next(S.SELFTEST_ECHO_WAIT).address, "Tester-Bestfriend", "no echo: the names we know of, after the wait")
  H.eq(st:Verdict("the zone channel is not joined yet"),
       "Could not test the channel: the zone channel is not joined yet. 'Tester-Bestfriend' (your card's name) did NOT reach you."
       .. " If the player you could not knock was the other faction, that is the likely cause.")
  H.ok(S.NewSelfTest(0, {}):Done(S.SELFTEST_LIMIT), "however it went, a report in the end")
  -- the probe kind: only our own client acts on it
  local m = S.Decode(S.Encode("T", "Player-1-0A", 3))
  H.eq(m.kind, "T"); H.eq(m.probe, 3)
end)

-- a Forever client whose own beacon came back on the zone channel as `sender`
local function selfTestClient(ns, joined, sender)
  foreverClient(joined)
  Stub.Advance(50)
  local line
  for _, l in ipairs(sent("FHNEAR")) do if l.channel == "CHANNEL" then line = l end end
  if sender then hear(ns, line.msg, "CHANNEL", sender) end
end

H.suite("social ui: /fh nearby selftest learns alone which forms of your name can be whispered", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    Stub.units.player.last = "Bestfriend"
    selfTestClient(ns, joined, "Tester Bestfriend")
    local realMark = S:Now()
    S.state.unreachable["Player-1-XX"] = realMark
    -- the server as this stub plays it: "First-Last" reaches us; the channel's
    -- spelling and the name that cannot exist bounce; the first name alone is silent
    local shownInChat = {}
    local pass = C_ChatInfo.SendAddonMessage
    C_ChatInfo.SendAddonMessage = function(prefix, msg, channel, target)
      local r = pass(prefix, msg, channel, target)
      if prefix == "FHNEAR" and channel == "WHISPER" then
        C_Timer.After(0.3, function()
          if target == "Tester-Bestfriend" then
            hear(ns, msg, "WHISPER", "Tester-Bestfriend")
          elseif target == "Tester Bestfriend" or target == ns.Social.SELFTEST_BOGUS then
            local text = bounceLine(target)
            shownInChat[target] = Stub.ChatShows("CHAT_MSG_SYSTEM", text)
            Stub.Fire("CHAT_MSG_SYSTEM", text)
          end
        end)
      end
      return r
    end
    local before, chat0 = #sent("FHNEAR"), #Stub.R.chat
    SlashCmdList.FOREVERHEARTHSTONE("nearby selftest")
    H.ok(S.selfTest, "running")
    Stub.Advance(15)
    H.eq(S.selfTest, nil, "and finished")
    -- nothing to anyone but ourselves and the bogus name
    local mine = { ["Tester-Bestfriend"] = 0, ["Tester Bestfriend"] = 0, ["Tester"] = 0, [ns.Social.SELFTEST_BOGUS] = 0 }
    local all = sent("FHNEAR")
    for i = before + 1, #all do
      local l = all[i]
      if l.channel == "WHISPER" then
        H.ok(mine[l.target] ~= nil, "whispered only our own forms: " .. tostring(l.target))
        if mine[l.target] then mine[l.target] = mine[l.target] + 1 end
        H.eq(ns.Social.Decode(l.msg).kind, "T")
      end
    end
    for addr, n in pairs(mine) do H.eq(n, 1, addr .. " once, never retried") end
    H.eq(shownInChat["Tester Bestfriend"], false, "our own probe's bounce is kept out of chat")
    H.eq(shownInChat[ns.Social.SELFTEST_BOGUS], false, "and the bogus name's")
    -- the report
    local text = table.concat(Stub.R.chat, "\n", chat0 + 1)
    for _, want in ipairs({
      'card address "Tester-Bestfriend"',
      'from sender "Tester Bestfriend" (heard before the test)',
      '; our own line came back ',
      'zone channel FHN1429 (#5), broadcast ok',
      '"Tester-Bestfriend" [a your card\'s name; c the sender with hyphens]: arrived, from sender "Tester-Bestfriend"',
      'bounced: the server spelled it "Tester Bestfriend" (kept out of chat)',
      '"Tester" [d the first name alone]: nothing came back in 3s',
      "4 Not-found: whispered \"Zzfhselftest-Qq\"; the server said \"No player named 'Zzfhselftest-Qq' is currently playing.\"",
      "kept out of chat: yes",
      "Chat filter registered: yes. Typed-whisper hook: yes.",
      "ChatFrame_OpenChat yes", "ChatFrameUtil.OpenChat no",
      "Verdict: Channel sender 'Tester Bestfriend' is NOT whisperable; 'Tester-Bestfriend' is - Knock will use it.",
      "saved - /reload or log out",
    }) do H.ok(text:find(want, 1, true), want) end
    -- saved for after logout: plain strings only
    local saved = ForeverHearthstoneDB.socialSelfTest
    H.ok(type(saved) == "table" and type(saved.at) == "number")
    H.eq(saved.verdict, "Channel sender 'Tester Bestfriend' is NOT whisperable; 'Tester-Bestfriend' is - Knock will use it.")
    H.ok(#saved.lines >= 8)
    for k, v in pairs(saved) do H.ok(type(v) == "string" or type(v) == "number" or k == "lines", "plain: " .. k) end
    for _, l in ipairs(saved.lines) do H.eq(type(l), "string") end
    -- real marks untouched, and nobody newly unreachable
    H.eq(S.state.unreachable["Player-1-XX"], realMark)
    local marks = 0
    for _ in pairs(S.state.unreachable) do marks = marks + 1 end
    H.eq(marks, 1, "the self-test marks nobody unreachable")
    H.eq(S.faulted, nil)
    if os.getenv("FH_PRINT_SELFTEST") then print(text) end
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)

H.suite("social ui: the self-test says plainly when the channel cannot be tested, and refuses a fight", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.Advance(20)
    -- in a fight: refused, nothing sent
    Stub.units.player.inCombat = true
    local n = #sent("FHNEAR")
    SlashCmdList.FOREVERHEARTHSTONE("nearby selftest")
    H.eq(S.selfTest, nil); H.ok(Stub.R.chat[#Stub.R.chat]:find("not in combat", 1, true))
    Stub.units.player.inCombat = nil
    -- our beacon never comes back (nobody carries it here): said so, and why
    local chat0 = #Stub.R.chat
    SlashCmdList.FOREVERHEARTHSTONE("nearby selftest")
    Stub.Advance(20)
    local text = table.concat(Stub.R.chat, "\n", chat0 + 1)
    H.ok(text:find("2 Channel: ", 1, true) and text:find(", broadcast ", 1, true), text)
    H.ok(text:find("our beacon went out 1.0s into the test and nothing came back in ", 1, true), text)
    H.ok(text:find("sent, never heard back - cannot tell whether this channel carries addon messages", 1, true),
         "the broadcast state says what it rests on: nothing")
    H.ok(text:find("Forever is silent on failed addon whispers", 1, true), "nothing came back for the bogus name either")
    H.ok(text:find("Verdict: Could not test the channel: our beacon went out and nothing came back in ", 1, true), text)
    H.ok(text:find("If the player you could not knock was the other faction, that is the likely cause.", 1, true), text)
    local all = sent("FHNEAR")
    for i = n + 1, #all do
      if all[i].channel == "WHISPER" then
        H.ok(all[i].target == "Tester" or all[i].target == ns.Social.SELFTEST_BOGUS, tostring(all[i].target))
      end
    end
  end)
end)

H.suite("social ui: the self-test brings the next beacon forward and reads its echo as it comes back", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    Stub.units.player.last = "Bestfriend"
    selfTestClient(ns, joined, nil)          -- on the zone channel, nothing heard back yet
    local n = #sent("FHNEAR")
    SlashCmdList.FOREVERHEARTHSTONE("nearby selftest")
    Stub.Advance(1.2)
    local beacon
    local all = sent("FHNEAR")
    for i = n + 1, #all do if all[i].channel == "CHANNEL" then beacon = all[i] end end
    H.ok(beacon, "the regular beacon, brought forward")
    hear(ns, beacon.msg, "CHANNEL", "Tester Bestfriend")
    local chat0 = #Stub.R.chat
    Stub.Advance(15)
    local text = table.concat(Stub.R.chat, "\n", chat0 + 1)
    H.ok(text:find('into the test (sent) and came back ', 1, true)
         and text:find(' later on CHANNEL, from sender "Tester Bestfriend".', 1, true), text)
    H.ok(text:find('"Tester Bestfriend" [b the channel sender as it arrived', 1, true), "and that spelling was probed")
    H.ok(text:find("Verdict: No form reached you", 1, true), "nothing answers in this stub: said so")
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)

-- ============================== the other faction, stale entries, the echo (2026-12-13)

H.suite("social: a card carries its faction; the other faction is never noticed, only counted", function(ns, H)
  local S = ns.Social
  local raw = S.Card("B", { guid = "G-1", class = "MAGE", rank = 5, name = "Varian-Wrynn", faction = "Alliance" },
                     { x = 10, y = 0, instance = 0 })
  H.ok(raw:sub(-2) == ";A", "a twelfth field, after the name: " .. raw)
  H.eq(S.Decode(raw).faction, "A"); H.eq(S.Decode(raw).name, "Varian-Wrynn", "the name is where it was")
  H.eq(S.Decode(S.Card("B", { guid = "G-1", class = "MAGE", rank = 5, faction = "H" })).faction, "H")
  H.eq(S.Decode(S.Card("B", { guid = "G-1", class = "MAGE", rank = 5, faction = "Neutral" })).faction, nil, "neutral: unknown")
  H.eq(S.Decode("B;1;G-1;MAGE;5;;10;0;0;;Varian-Wrynn;X").faction, nil, "junk: unknown")
  H.eq(S.Decode("B;1;G-1;MAGE;5;;10;0;0;;Varian-Wrynn").faction, nil, "a card from before: unknown")
  H.eq(S.Decode(raw:match("^(.*);[^;]*$")).name, "Varian-Wrynn", "a reader that stops before it loses nothing")
  local long = S.Card("Q", { guid = "Player-1234-0ABCDEF0", class = "WARLOCK", rank = 0, legend = 9999999,
                              layer = "1234567890.1234567890.1234567890.1234567890", name = ("n"):rep(48), faction = "H" },
                      { x = -9999999, y = -9999999, instance = 9999 })
  H.ok(#long <= 200, "still under the 200-byte cap: " .. #long)
  -- the rule (the owner, 2026-12-13): the other faction is not noticed
  local here = { x = 0, y = 0, instance = 0 }
  local s = S.New(); s.faction = "A"
  local function zone(guid, name, faction, t)
    return s:Hear(t or 1, name, { kind = "B", guid = guid, class = "MAGE", rank = 5, x = 10, y = 0, instance = 0, faction = faction }, "beacon")
  end
  H.ok(zone("G-A", "Ally", "A")); H.ok(zone("G-U", "Oldclient", nil))
  H.eq(zone("G-H", "Hordie", "H"), nil, "a Horde card is not taken in")
  H.eq(s.nearby["G-H"], nil, "nor stored"); H.eq(s.count, 2)
  local names = {}
  for i, e in ipairs(s:List(here)) do names[i] = e.name end
  table.sort(names)
  H.eq(table.concat(names, ","), "Ally,Oldclient", "unknown is not 'other': listed")
  H.eq(s:CountNear(here), 2)
  H.eq(select(3, s:CountUnconfirmed(here)), 1, "only a count, for /fh nearby")
  H.eq(s:PopupDue(2, here, { enabled = true }).total, 2, "never announced")
  -- heard before our own faction was known: dropped once it is
  local s2 = S.New()
  local early = s2:Hear(1, "Early", { kind = "B", guid = "G-E", class = "MAGE", rank = 5, x = 1, y = 0, instance = 0, faction = "H" }, "beacon")
  H.ok(early, "our faction unknown: nobody is 'other'")
  s2.faction = "A"
  H.notOk(s2:Actionable(early, "knock")); H.eq(#s2:List(here), 0)
  s2:Expire(2)
  H.eq(s2.nearby["G-E"], nil, "and forgotten at the next look"); H.eq(select(3, s2:CountUnconfirmed(here)), 1)
  s2:Expire(2 + S.EXPIRE + 1)
  H.eq(select(3, s2:CountUnconfirmed(here)), 0, "the count fades like anyone silent")
  H.eq(S.RACE_FACTION.Orc, "H"); H.eq(S.RACE_FACTION.Human, "A"); H.eq(S.RACE_FACTION.Pandaren, nil, "either faction: unknown")
end)

H.suite("social: a silent player is forgotten after about two of their own beacon gaps", function(ns, H)
  local S = ns.Social
  local function beaconsEvery(gap, n)
    local s = S.New()
    local e
    for i = 0, n - 1 do e = s:Hear(i * gap, "P", { kind = "B", guid = "G", class = "MAGE", rank = 5 }, "zone") end
    return s, e, (n - 1) * gap
  end
  -- the numbers: 45 s on the move, 90 s still, 180 s in a crowd (+ up to 8 s jitter)
  local _, moving = beaconsEvery(S.BEACON_MOVING, 3)
  H.eq(S.KeepFor(moving), S.KEEP_MIN, "a rider: 105 s, about two missed beacons (was a flat 200)")
  local _, still = beaconsEvery(S.BEACON_STILL, 3)
  H.eq(S.KeepFor(still), 2 * S.BEACON_STILL + 15, "standing: 195 s")
  local _, crowd = beaconsEvery(2 * S.BEACON_STILL + 8, 3)
  H.eq(S.KeepFor(crowd), S.EXPIRE, "a crowd's 188 s gap: capped at 200, one missed beacon, so they never flicker")
  local _, once = beaconsEvery(S.BEACON_MOVING, 1)
  H.eq(S.KeepFor(once), S.EXPIRE, "heard once: no schedule yet")
  H.ok(S.KEEP_MIN > S.BEACON_STILL + 8, "a rider who stops beacons again before being dropped")
  -- a rider who logs off goes about 105 s after their last beacon
  local s, _, last = beaconsEvery(S.BEACON_MOVING, 3)
  s:Expire(last + S.KEEP_MIN - 1); H.eq(s.count, 1)
  s:Expire(last + S.KEEP_MIN + 1); H.eq(s.count, 0, "gone, and no longer offered for Knock")
  -- a rider who stops: their next beacon (still) comes before they are dropped
  s, _, last = beaconsEvery(S.BEACON_MOVING, 3)
  s:Expire(last + S.BEACON_STILL + 8)
  H.eq(s.count, 1, "not dropped while they stand still")
  -- whispers are no schedule
  s = S.New()
  local e = s:Hear(0, "P", { kind = "B", guid = "G", class = "MAGE", rank = 5 }, "zone")
  s:Hear(5, "P", { kind = "Q", guid = "G", class = "MAGE", rank = 5 }, "zone")
  H.eq(e.gaps, nil, "a question five seconds after a beacon does not shorten their keep")
end)

H.suite("social: an echo counts only on the distribution in use, and says what it rests on", function(ns, H)
  local S = ns.Social
  local s = S.New()
  s:Channel(0); s:NoteBeacon(0, nil, "failed"); s:NoteBeacon(0, nil, "failed")
  H.eq(S.CHANNELS[s.channelIndex], "CHANNEL")
  H.notOk(s:NoteEcho("YELL", "own", 1), "a late line on a distribution we left proves nothing")
  H.eq(s.broadcast, "unknown")
  H.ok(s:NoteEcho("CHANNEL", "other", 2)); H.eq(s.broadcast, "ok"); H.eq(s.echoKind, "other")
  -- the self-test: an echo after the probes were planned is still the answer to line 2
  local st = S.NewSelfTest(0, { first = "Varian", last = "Wrynn", address = "Varian-Wrynn" })
  st:BeaconSent(1, "CHANNEL", "sent")
  H.ok(st:Next(S.SELFTEST_ECHO_WAIT), "planned without it")
  st:Echo(S.SELFTEST_ECHO_WAIT + 2, "Varian Wrynn", "CHANNEL")
  local found
  for _, p in ipairs(st.probes) do
    for _, l in ipairs(p.labels) do if l == "b" then found = p end end
  end
  H.ok(found and found.address == "Varian Wrynn", "its forms are probed late, not never")
  local lines = st:Report({ channel = "zone channel FHN1445 (#6), broadcast ok", now = 20 })
  H.ok(lines[3]:find("our beacon went out 1.0s into the test (sent) and came back 9.0s later on CHANNEL, from sender \"Varian Wrynn\" (after the probes were planned: its forms were probed late).", 1, true), lines[3])
  H.ok(lines[2]:find('faction (none)', 1, true))
  -- not sent, and why
  st = S.NewSelfTest(0, { first = "Varian" })
  lines = st:Report({ channel = "x", noEcho = "you are hidden from nearby players (/fh nearby on)", now = 9 })
  H.ok(lines[3]:find("our beacon was not sent: you are hidden from nearby players", 1, true), lines[3])
  st = S.NewSelfTest(0, { first = "Varian" }); st:BeaconSent(1, "CHANNEL", "throttled")
  H.ok(st:Report({ now = 9 })[3]:find("our beacon was not sent: the client answered throttled", 1, true))
end)

H.suite("social ui: the other faction is never noticed, asked or answered; /fh nearby counts them", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    Stub.units.player.faction = "Alliance"
    local mine = foreverZone(ns, joined)
    H.eq(ns.Social.Decode(mine.msg).faction, "A", "our card says Alliance")
    local function card(guid, faction)
      return ns.Social.Card("B", { guid = guid, class = "ROGUE", rank = 9, layer = "4471", faction = faction }, { x = 30, y = 0, instance = 0 })
    end
    hear(ns, card("Player-1-HH", "H"), "CHANNEL", "Garrosh Hellscream")
    hear(ns, card("Player-1-AA", "A"), "CHANNEL", "Varian Wrynn")
    hear(ns, card("Player-1-OO", nil), "CHANNEL", "Old Client")
    Stub.Advance(2)
    H.eq(S:Count(), 2, "Alliance and unknown listed")
    H.eq(S.state.nearby["Player-1-HH"], nil, "the Horde player is not even stored")
    H.ok(S:Report():find("1 other faction (left out)", 1, true), S:Report())
    for _, r in ipairs(S.popup.rows) do
      if r.name:IsShown() then H.ok(r.name:GetText() ~= "Garrosh Hellscream", "never on the pop-up") end
    end
    -- their question gets no answer, their knock no pop-up and no ack
    local n = #sent("FHNEAR")
    hear(ns, ns.Social.Card("Q", { guid = "Player-1-HH", class = "ROGUE", rank = 9, faction = "H" }), "WHISPER", "Garrosh Hellscream")
    hear(ns, ns.Social.Encode("K", "Player-1-HH"), "WHISPER", "Garrosh Hellscream")
    H.eq(#sent("FHNEAR"), n, "no answer, no ack")
    H.eq(S.state.nearby["Player-1-HH"], nil)
    -- never asked: a Horde unit under the pointer, or a Horde voice in /say
    S.state.broadcast = "refused"
    Stub.units.mouseover = { name = "Thrall", isPlayer = true, guid = "Player-1-TH", faction = "Horde" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    H.eq(#sent("FHNEAR"), n, "a Horde unit is not asked")
    Stub.units.mouseover = { name = "Neutralia", isPlayer = true, guid = "Player-1-NE", faction = "Neutral" }
    Stub.Fire("UPDATE_MOUSEOVER_UNIT")
    H.eq(#sent("FHNEAR"), n + 1, "'Neutral' is unknown, not other: asked")
    _G.GetPlayerInfoByGUID = function(guid) if guid == "Player-1-OR" then return "Warrior", "WARRIOR", "Orc", "Orc" end end
    Stub.Advance(5)
    Stub.Fire("CHAT_MSG_SAY", "lok'tar", "Grom", "", "", "", "", 0, 0, "", 0, 9, "Player-1-OR")
    _G.GetPlayerInfoByGUID = nil
    H.eq(#sent("FHNEAR"), n + 1, "an Orc heard in /say is not asked")
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)

H.suite("social ui: /fh nearby says what 'working' rests on, and the self-test says the beacon was not sent", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    foreverClient(joined)
    Stub.Advance(50)
    H.ok(S:Report():find("sent, never heard back - cannot tell whether this channel carries addon messages", 1, true), S:Report())
    hear(ns, ns.Social.Card("B", { guid = "Player-1-ZZ", class = "MAGE", rank = 3 }, { x = 1, y = 0, instance = 0 }), "CHANNEL", "Some One")
    H.ok(S:Report():find("another player's beacon heard 0s ago, our own line never came back", 1, true), S:Report())
    local line
    for _, l in ipairs(sent("FHNEAR")) do if l.channel == "CHANNEL" then line = l end end
    hear(ns, line.msg, "CHANNEL", "Tester")
    H.ok(S:Report():find("our own line came back 0s ago", 1, true), S:Report())
    -- hidden: the self-test's beacon is not sent, and line 2 says why
    S.echoSender = nil
    S:SetVisible(false)
    local chat0 = #Stub.R.chat
    SlashCmdList.FOREVERHEARTHSTONE("nearby selftest")
    Stub.Advance(20)
    local text = table.concat(Stub.R.chat, "\n", chat0 + 1)
    H.ok(text:find("our beacon was not sent: you are hidden from nearby players", 1, true), text)
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)

-- ================================== duels are between players of the same faction (2026-12-13)
--[[ The owner: "we shouldn't be noticing people cross faction or allowing
     cross faction duels". Every duel entry point goes through
     Main:FactionCheck, beside the proximity gate. ]]

local function duelHello(ns, name, guid, faction, role)
  local P = ns.Protocol
  return P.Encode(1, P.KIND.HELLO, P.VERSION, P.ADDON_VERSION, "PRIEST", name, 30, guid, 1, 0, 0, role or "c",
                  "", "", "", "", "", "", "", faction)
end
local function duelArrive(ns, raw, from)
  Stub.Fire("CHAT_MSG_ADDON", ns.Transport.PREFIX, raw, "WHISPER", from)
end
local function lastChat() return tostring(Stub.R.chat[#Stub.R.chat]) end

H.suite("duels: HELLO carries our faction, and a HELLO without it reads as unknown", function(ns, H)
  local Session, P = ns.Session, ns.Protocol
  local out = {}
  local s = Session.New({ name = "Varian", class = "MAGE", faction = "Alliance", send = function(raw) out[#out + 1] = raw end })
  s:Challenge("Foe")
  local m = P.Decode(out[1])
  H.eq(m.kind, P.KIND.HELLO); H.eq(m[18], "A", "field 18, after the Legend number")
  H.eq(Session.ReadFaction("A"), "A"); H.eq(Session.ReadFaction("Horde"), "H")
  H.eq(Session.ReadFaction("Neutral"), nil); H.eq(Session.ReadFaction(""), nil); H.eq(Session.ReadFaction(nil), nil)
  H.notOk(Session.OtherFaction("A", nil), "unknown blocks nothing"); H.ok(Session.OtherFaction("A", "H"))
  -- a session's own backstop: their answer says Horde -> called off, saying why
  local events = {}
  s.onEvent = function(ev, data) events[#events + 1] = { ev = ev, data = data } end
  s:Receive(duelHello(ns, "Foe", "Player-1-F", "H", "a"))
  H.eq(s.state, Session.STATE.ABORTED)
  H.ok(events[#events].ev == "ABORTED" and events[#events].data.detail:find("other faction", 1, true))
  -- an incoming one from the other faction ends in silence
  local t = Session.New({ name = "Varian", class = "MAGE", faction = "A", send = function(raw) out[#out + 1] = raw end })
  local before = #out
  t:Receive(duelHello(ns, "Foe", "Player-1-F", "H"))
  H.eq(t.state, Session.STATE.ABORTED); H.eq(#out, before, "nothing said back")
  -- no field at all: an ordinary challenge
  local u = Session.New({ name = "Varian", class = "MAGE", faction = "A" })
  u:Receive(P.Encode(1, P.KIND.HELLO, P.VERSION, P.ADDON_VERSION, "PRIEST", "Foe", 30, "Player-1-F", 1, 0, 0, "c"))
  H.eq(u.state, Session.STATE.INVITED)
end)

H.suite("duels: every way of challenging refuses the other faction, and allows the same or unknown", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.units.player.faction = "Alliance"
    Stub.interactDistance = true
    local function target(faction, name)
      Stub.units.target = { name = name or "Thrall", class = "SHAMAN", isPlayer = true, guid = "Player-1-T" .. (faction or "U"),
                            pos = { 1, 1, 0 }, faction = faction }
    end
    local function reset() if Main.session then Main:Decline() end; Main.session = nil; Stub.Advance(1) end
    -- /fh duel on a target
    target("Horde")
    local n = #sent("FHDUEL")
    H.notOk(Main:Challenge(), "a Horde target is refused")
    H.ok(lastChat():find("Thrall is on the other faction - duels are between players of the same faction.", 1, true), lastChat())
    Stub.Advance(1); H.eq(#sent("FHDUEL"), n, "nothing sent"); H.eq(Main.session, nil)
    target("Alliance"); H.ok(Main:Challenge(), "the same faction is challenged"); reset()
    target(nil); H.ok(Main:Challenge(), "unknown blocks nothing"); reset()
    target("Neutral"); H.ok(Main:Challenge(), "'Neutral' is unknown"); reset()
    -- /fh duel Name
    target("Horde", "Garrosh")
    n = #sent("FHDUEL")
    SlashCmdList.FOREVERHEARTHSTONE("duel Garrosh")
    Stub.Advance(1); H.eq(#sent("FHDUEL"), n); H.eq(Main.session, nil)
    H.ok(lastChat():find("other faction", 1, true), lastChat())
    -- the menu's Duel a Player and Social's Duel both go through Challenge
    target("Horde")
    Main:DuelFromMenu(); Stub.Advance(1); H.eq(#sent("FHDUEL"), n, "the menu's Duel a Player")
    -- a secret faction read is unknown: no error, no refusal
    local real = _G.UnitFactionGroup
    _G.UnitFactionGroup = function() return Stub.Secret(), Stub.Secret() end
    target("Horde")
    local ok, res = pcall(Main.Challenge, Main)
    _G.UnitFactionGroup = real
    H.ok(ok, tostring(res)); H.ok(res, "a secret read refuses nothing"); reset()
    -- the right-click menu has no entry for the other faction
    local made
    local root = { CreateButton = function(_, label) made = label end }
    target("Horde"); made = nil
    Stub.menuMods["MENU_UNIT_PLAYER"](nil, root, { name = "Thrall", unit = "target" })
    H.eq(made, nil, "no 'Challenge to Hearthstone' for a Horde unit")
    target("Alliance"); made = nil
    Stub.menuMods["MENU_UNIT_PLAYER"](nil, root, { name = "Thrall", unit = "target" })
    H.eq(made, "Challenge to Hearthstone")
    _G.GetPlayerInfoByGUID = function() return "Warrior", "WARRIOR", "Orc", "Orc" end
    made = nil
    Stub.menuMods["MENU_UNIT_PLAYER"](nil, root, { name = "Grom", guid = "Player-1-OR" })
    _G.GetPlayerInfoByGUID = nil
    H.eq(made, nil, "nor for a name in chat whose race is Horde")
    -- rejoin
    target("Horde", "Garrosh")
    Main:Rejoin("Garrosh")
    H.eq(Main.session, nil); H.ok(lastChat():find("other faction", 1, true), "rejoin refused")
    -- rematch: the peer their HELLO said was Horde
    Main.session = ns.Session.New({ name = "Tester", class = "MAGE", faction = "A" })
    Main.session.peer = { name = "Garrosh", faction = "H" }
    Main.mode = "duel"
    Main:Rematch()
    H.ok(lastChat():find("other faction", 1, true), "rematch refused")
    Main.session, Main.mode = nil, nil
    Stub.units.target = nil
  end)
end)

H.suite("duels: a challenge from the other faction arrives in silence, and Accept checks again", function(ns, H)
  withSocial(ns, function(Main, S)
    Stub.units.player.faction = "Alliance"
    Stub.Advance(1)
    local n, chat = #sent("FHDUEL"), #Stub.R.chat
    duelArrive(ns, duelHello(ns, "Garrosh", "Player-1-GH", "H"), "Garrosh")
    Stub.Advance(1)
    H.eq(Main.session, nil, "no session"); H.ok(not Main.duelPrompt or not Main.duelPrompt:IsShown(), "no pop-up")
    H.eq(#sent("FHDUEL"), n, "and no decline")
    -- claiming Alliance while the client shows a Horde unit by that name: the unit wins
    Stub.units.target = { name = "Garrosh", isPlayer = true, guid = "Player-1-GH", faction = "Horde", pos = { 1, 1, 0 } }
    duelArrive(ns, duelHello(ns, "Garrosh", "Player-1-GH", "A"), "Garrosh")
    H.eq(Main.session, nil, "either source saying 'different' refuses")
    Stub.units.target = nil
    -- the same faction, and an unknown one, are challenges as ever
    duelArrive(ns, duelHello(ns, "Varian", "Player-1-VA", "A"), "Varian")
    H.eq(Main.session and Main.session.state, ns.Session.STATE.INVITED)
    Main:Decline(); Main.session = nil; Stub.Advance(1)
    duelArrive(ns, ns.Protocol.Encode(1, ns.Protocol.KIND.HELLO, ns.Protocol.VERSION, ns.Protocol.ADDON_VERSION,
      "PRIEST", "Oldie", 30, "Player-1-OL", 1, 0, 0, "c"), "Oldie")
    H.eq(Main.session and Main.session.state, ns.Session.STATE.INVITED, "a HELLO without the field: unknown")
    -- Accept looks again: by now the client shows them, and they are Horde
    Stub.units.target = { name = "Oldie", isPlayer = true, guid = "Player-1-OL", faction = "Horde", pos = { 1, 1, 0 } }
    Stub.interactDistance = true
    H.notOk(Main:Accept(), "Accept refuses the other faction")
    H.ok(lastChat():find("Oldie is on the other faction", 1, true), lastChat())
    H.eq(Main.session.state, ns.Session.STATE.INVITED, "nothing was accepted")
    Main:Decline(); Main.session = nil; Stub.units.target = nil
    -- our challenge answered by a Horde HELLO: called off, saying why
    Stub.units.target = { name = "Foe", isPlayer = true, guid = "Player-1-FO", pos = { 1, 1, 0 } }
    H.ok(Main:Challenge())
    duelArrive(ns, duelHello(ns, "Foe", "Player-1-FO", "H", "a"), "Foe")
    H.eq(Main.session, nil)
    H.ok(lastChat():find("the duel could not start: Foe is on the other faction", 1, true), lastChat())
    Stub.units.target = nil
  end)
end)

-- =========================== the party: announced once a session, really once (2026-12-13)
--[[ The owner confirmed "once per session" for a party member. These pin that
     it stays once through everything that changed today: the shorter keep,
     the layer drops, joining and leaving the group. ]]

H.suite("social: a party member is announced once a session, whatever happens after", function(ns, H)
  local S = ns.Social
  local here = { x = 0, y = 0, instance = 0 }
  local on = { enabled = true }
  local function beacon(s, t, x) return s:Hear(t, "Mate", { kind = "B", guid = "G-M", class = "MAGE", rank = 5, x = x or 5, y = 0, instance = 0 }, "zone") end
  local s = S.New()
  local e = beacon(s, 0); e.party = true
  H.ok(s:PopupDue(1, here, on), "said once")
  local t = 1
  -- expires (KeepFor: 200 s heard once) and is heard again, over and over
  for _ = 1, 4 do
    t = t + S.EXPIRE + S.POPUP_GAP
    s:Expire(t)
    H.eq(s.nearby["G-M"], nil, "forgotten as silent")
    e = beacon(s, t); e.party = true
    H.eq(s:PopupDue(t + 1, here, on), nil, "re-heard after expiring: not again")
  end
  -- our layer may have moved (a group change, a new zone): no new announcement
  s:LayerMayHaveChanged(t + 2)
  H.eq(s:PopupDue(t + 2 + S.POPUP_GAP, here, on), nil)
  -- they leave the group, standing beside us: no "getting closer", no fresh pop
  t = t + 2 + S.POPUP_GAP
  H.eq(s:PopupDue(t, here, on), nil)            -- the last look while they are grouped
  local left = t
  e.party = nil
  for step = 1, 3 do H.eq(s:PopupDue(t + step * S.CLOSER_GAP, here, on), nil, "leaving the group is no news") end
  -- ...for the normal re-announce window, counted from when they left
  beacon(s, left + S.ANNOUNCE_COOLDOWN - 10)
  H.eq(s:PopupDue(left + S.ANNOUNCE_COOLDOWN - 10, here, on), nil, "inside the window")
  -- a stranger popped, who then joins: not popped again as a party member
  local s2 = S.New()
  local f = s2:Hear(0, "Met", { kind = "B", guid = "G-X", class = "MAGE", rank = 5, x = 50, y = 0, instance = 0 }, "zone")
  H.ok(s2:PopupDue(1, here, on), "met as a stranger, 50 yd off")
  f.party = true
  f.x = 3                                       -- and walks up to us while grouped
  for step = 1, 3 do H.eq(s2:PopupDue(1 + step * S.ANNOUNCE_COOLDOWN, here, on), nil, "never again as a party member") end
  f.party = nil
  H.eq(s2:PopupDue(2 + 3 * S.ANNOUNCE_COOLDOWN, here, on), nil, "nor on leaving, beside us")
  -- a stranger who expires and is heard again inside the cooldown, in the same ring
  local s3 = S.New()
  s3:Hear(0, "Rider", { kind = "B", guid = "G-R", class = "MAGE", rank = 5, x = 50, y = 0, instance = 0 }, "zone")
  H.ok(s3:PopupDue(1, here, on))
  s3:Expire(1 + S.EXPIRE + 1); H.eq(s3.count, 0)
  s3:Hear(S.EXPIRE + 10, "Rider", { kind = "B", guid = "G-R", class = "MAGE", rank = 5, x = 50, y = 0, instance = 0 }, "zone")
  H.eq(s3:PopupDue(S.EXPIRE + 11, here, on), nil, "re-heard inside the cooldown: not announced again")
  s3:Hear(S.ANNOUNCE_COOLDOWN + 2, "Rider", { kind = "B", guid = "G-R", class = "MAGE", rank = 5, x = 50, y = 0, instance = 0 }, "zone")
  H.ok(s3:PopupDue(S.ANNOUNCE_COOLDOWN + 2, here, on), "after it, as ever")
end)

H.suite("social ui: a Forever groupmate is recognised without their GUID, popped once, and their knock still shows", function(ns, H)
  local joined = {}
  local ok, err = pcall(withSocial, ns, function(Main, S)
    foreverZone(ns, joined)
    -- in the group already when first heard; the client will not give their GUID
    _G.IsInGroup = function() return true end
    Stub.units.party1 = { name = "Varian", last = "Wrynn", class = "MAGE", isPlayer = true }
    Stub.Fire("GROUP_ROSTER_UPDATE")
    hear(ns, zoneCard(ns, "Player-1-LW", 5, "Varian-Wrynn"), "CHANNEL", "Varian Wrynn")
    Stub.Advance(2)
    local e = S.state.nearby["Player-1-LW"]
    H.ok(e and e.party, "matched by first and last name ('Varian Wrynn' / 'Varian', 'Wrynn')")
    H.ok(S.popup and S.popup.frame:IsShown(), "said once")
    S:HidePopup(true)
    local shown = 0
    for _ = 1, 4 do
      Stub.Advance(ns.Social.EXPIRE + 30)                      -- expires...
      hear(ns, zoneCard(ns, "Player-1-LW", 5, "Varian-Wrynn"), "CHANNEL", "Varian Wrynn")   -- ...and is heard again
      Stub.Fire("GROUP_ROSTER_UPDATE")
      Stub.Advance(2)
      if S.popup.frame:IsShown() then shown = shown + 1; S:HidePopup(true) end
    end
    H.eq(shown, 0, "never again this session")
    -- their knock is explicit, and still shows
    Stub.Advance(ns.Social.KNOCK_COOLDOWN)
    hear(ns, ns.Social.Encode("K", "Player-1-LW"), "WHISPER", "Varian Wrynn")
    H.ok(S.popup.frame:IsShown()); H.eq(S.popup.title:GetText(), "Varian Wrynn wants a game!")
    S:HidePopup(true)
    -- they leave the group: no pop-up
    Stub.units.party1 = nil; _G.IsInGroup = nil
    Stub.Fire("GROUP_ROSTER_UPDATE")
    hear(ns, zoneCard(ns, "Player-1-LW", 5, "Varian-Wrynn"), "CHANNEL", "Varian Wrynn")
    Stub.Advance(ns.Social.POPUP_GAP + 5)
    H.notOk(S.popup.frame:IsShown(), "leaving the group is no news")
    -- a raid member likewise is recognised and not re-announced
    _G.IsInGroup = function() return true end
    _G.IsInRaid = function() return true end
    Stub.units.raid2 = { name = "Varian", last = "Wrynn", class = "MAGE", isPlayer = true }
    Stub.Fire("GROUP_ROSTER_UPDATE")
    hear(ns, zoneCard(ns, "Player-1-LW", 5, "Varian-Wrynn"), "CHANNEL", "Varian Wrynn")   -- still beaconing
    Stub.Advance(2)
    H.ok(S.state.nearby["Player-1-LW"].party, "a raid member is party too")
    H.notOk(S.popup.frame:IsShown())
    _G.IsInGroup, _G.IsInRaid, Stub.units.raid2 = nil, nil, nil
  end)
  restoreClient()
  if not ok then error(err, 0) end
end)
