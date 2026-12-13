--[[ tests/test_secretvalues.lua -- no secret value reaches a comparison, a
  sum, a concatenation, a boolean test or a table key.

  THE BUG THIS EXISTS FOR. Forever answers unit reads with Midnight's SECRET
  values -- not only inside instances, as the code had assumed: a level-48
  elite in the open world answered UnitCreatureType with one, and
  Drops.Eligible's `WORTHLESS_TYPE[kill.creatureType]` threw on every kill,
  2,790 times in one session. The read WAS wrapped in ns.Plain. What slipped
  through was Lua's multiple returns: UnitCreatureType returns (name,
  creatureTypeID), so `Plain(UnitCreatureType(unit))` handed back the secret
  ID as its "fallback" (Client/Secrets.lua).

  test_rewards already had a secret kill. It passed, because the stub's
  UnitCreatureType returned one value where the real one returns two. So the
  class is "a secret gets past the read", and this file catches it twice:

    1. DYNAMICALLY. Stub.SecretMode makes every unit / instance / map read
       answer with secrets -- with the real number of return values -- and the
       real handlers are driven: kills, bosses, level-ups, challenges, the
       context menu, the away checks, the Social window's events and ticker.
       Each probe also runs with nothing secret, and secret mode may not add
       one error to what plain mode does. No secret may then be found
       anywhere in the addon's state, and secret data may never pay a reward.

    2. STATICALLY. Pure Lua cannot see a secret used as a boolean or a table
       key (the stub's secret is truthy and a fine key), so the Client
       sources are read: every call to an API that can answer secret must
       visibly pass through Plain / opt / isSecret, and a multi-return API
       must be truncated before Plain sees it. A NEW unwrapped UnitX() call
       fails the suite.
]]
local H = require("tests.harness")
local Stub = require("tests.wowstub")

local WOW_FILES = {
  "ForeverHearthstone/Client/Net/Transport.lua",
  "ForeverHearthstone/Client/Rewards.lua",
  "ForeverHearthstone/Client/UI/Widgets.lua",
  "ForeverHearthstone/Client/UI/Board.lua",
  "ForeverHearthstone/Client/UI/Collection.lua",
  "ForeverHearthstone/Client/UI/Social.lua",
  "ForeverHearthstone/Client/Main.lua",
}

local ME, FOE = "Player-1-000000AA", "Player-1-000000BB"
local MOB = "Creature-0-1-2-3-4-5-0000000A"

local function isSecret(v) return v ~= nil and Stub.secrets[v] == true end

--[[ Log in, with `secret` (Stub.SecretMode options) in force from BEFORE the
     files load: login itself reads the player's GUID, level and class. ]]
local function boot(ns, secret)
  _G.ForeverHearthstoneDB, _G.ForeverHearthstoneCharDB = {}, {}
  Stub.Install(_G)
  Stub.resting = false
  Stub.xp = 1000
  Stub.interactDistance = true
  Stub.units = {
    player = { name = "Tester", class = "MAGE", isPlayer = true, level = 52, guid = ME, pos = { 0, 0, 0 } },
    target = { name = "Foe", class = "PRIEST", isPlayer = true, level = 50, guid = FOE, pos = { 2, 2, 0 } },
  }
  _G.IsInGuild = function() return true end
  _G.GetGuildInfo = function() return "Guild" end
  _G.IsInInstance = function() return false, "none" end
  _G.IsInGroup = function() return false end
  if secret then Stub.SecretMode(true, secret) end
  for _, path in ipairs(WOW_FILES) do
    assert(loadfile(path))("ForeverHearthstone", ns)
  end
  local Main = ns.Main
  Main.collectionUI, Main.collection, Main.rewards = nil, nil, nil
  Main.hub, Main.settings, Main.session, Main.board, Main.mode = nil, nil, nil, nil, nil
  local S = ns.SocialUI
  if S then
    S.frame, S.window, S.popup = nil, nil, nil
    S.pending, S.status, S.guildAsked, S.guildSaid = nil, nil, nil, nil
    S.answered, S.guildReplyAt, S.faulted = nil, nil, nil
  end
  Stub.Fire("ADDON_LOADED", "ForeverHearthstone")
  Stub.Fire("PLAYER_LOGIN")
  -- an error a handler swallows is still printed, so the chat can be read for it
  ForeverHearthstoneDB.debugMessages = true
  return Main, S
end

local function unboot()
  Stub.SecretMode(false)
  _G.IsInGuild, _G.GetGuildInfo, _G.IsInInstance, _G.IsInGroup = nil, nil, nil, nil
end

--- A creature on the target: what Rewards classifies when it dies.
local mobs = 0
local function mob(level, classification, creatureType)
  mobs = mobs + 1   -- a fresh GUID each: one victim is only ever rolled once
  Stub.units.target = { name = "Gnoll", level = level or 48, classification = classification or "elite",
                        creatureType = creatureType or "Humanoid", guid = MOB .. mobs, isPlayer = false }
  return Stub.units.target.guid
end

local function earned(Main)
  if not Main.collection then return 0 end
  return Main.collection:TotalPacks() + select(1, Main.collection:Progress())
end

--- Every eligible kill pays, so "did it pay" is a yes or no.
local function certainDrops(ns)
  local saved = {}
  for k, v in pairs(ns.Drops.RATES) do saved[k] = v end
  for _, k in ipairs({ "normal", "elite", "boss", "rare" }) do ns.Drops.RATES[k] = 100 end
  return function() for k, v in pairs(saved) do ns.Drops.RATES[k] = v end end
end

--- Record every kill table Rewards hands the drop rules.
local function watchKills(ns)
  local seen, real = {}, ns.Drops.Roll
  ns.Drops.Roll = function(k, ...) seen[#seen + 1] = k; return real(k, ...) end
  return seen, function() ns.Drops.Roll = real end
end

--[[ Walk the addon's own state for a secret, as a key or a value. A secret
     that got past the read is a crash waiting for its first comparison, even
     where nothing has compared it yet. Frames are skipped: a secret handed to
     SetText is DISPLAYABLE, which is the one thing secrets are for. ]]
local function findSecrets(root, label)
  local found, seen = {}, {}
  local function walk(t, path, depth)
    if seen[t] or depth > 7 or #found >= 5 or t == _G then return end
    seen[t] = true
    if rawget(t, "__frameKind") or rawget(t, "__kind") then return end
    for k, v in next, t do
      local here = path .. "." .. tostring(k)
      if isSecret(k) then found[#found + 1] = path .. "[<secret key>]" end
      if isSecret(v) then found[#found + 1] = here end
      if type(v) == "table" and not isSecret(k) then walk(v, here, depth + 1) end
    end
  end
  if type(root) == "table" then walk(root, label, 0) end
  return found
end

-- ======================================================== ns.Plain itself

H.suite("secret values: ns.Plain loads first and never returns a secret", function(ns, H)
  Stub.Install(_G)
  H.eq(H.LOAD_ORDER[15], "ForeverHearthstone/Client/Secrets.lua",
       "Client/Secrets.lua is the first Client file, before anything that wants Plain")
  local s = Stub.Secret()
  H.eq(ns.Plain(s), nil, "a secret reads as nothing")
  H.eq(ns.Plain(s, "normal"), "normal", "or as the fallback")
  H.eq(ns.Plain(s, Stub.Secret()), nil, "and a SECRET fallback is no fallback: the shipped bug's shape")
  H.eq(ns.Plain(false, true), false, "a plain false is an answer, not silence")
  H.eq(ns.Plain(nil, 3), 3)
  H.eq(ns.Plain("Beast"), "Beast")
  H.ok(ns.IsSecret(s)); H.notOk(ns.IsSecret("x")); H.notOk(ns.IsSecret(nil))
  -- the real call shape: (name, id), both secret
  local function creatureType() return Stub.Secret(), Stub.Secret() end
  H.notOk(isSecret(ns.Plain(creatureType())), "two secret returns cannot smuggle the second one out")
end)

-- ============================================================ the report

H.suite("secret values: the reported kill -- an open-world elite with a secret creature type", function(ns, H)
  --[[ The BugGrabber entry, exactly: elite, mob 48, player 52, XP granted,
       creatureType a secret number. Twice: as Forever did it (both returns
       secret) and with a plain ID behind a secret name, which is the shape
       that a missing truncation turns into a wrong value instead of a crash. ]]
  for _, tail in ipairs({ false, true }) do
    local keep = {}
    for name in pairs(Stub.SECRET_APIS) do keep[name] = true end
    keep.UnitCreatureType = nil
    keep.C_Map = true
    local Main = boot(ns, { keep = keep, plainTail = tail })
    mob(48, "elite", "Beast")
    local restore = certainDrops(ns)
    local kills, unwatch = watchKills(ns)
    local before = earned(Main)
    local ok, err = pcall(function()
      Stub.Fire("PLAYER_TARGET_DIED")
      Stub.xp = Stub.xp + 50
      Stub.Fire("PLAYER_XP_UPDATE")
      Stub.Advance(1.0)
    end)
    unwatch(); restore()
    local what = tail and " (secret name, plain ID)" or " (both secret, as Forever)"
    H.ok(ok, "no error from the kill" .. what .. ": " .. tostring(err))
    H.eq(#kills, 1, "the kill reached the drop rules" .. what)
    local k = kills[1] or {}
    for field, v in pairs(k) do
      H.notOk(isSecret(v), "kill." .. tostring(field) .. " is never a secret" .. what)
    end
    H.eq(k.creatureType, nil, "an unreadable creature type is no creature type -- not its ID" .. what)
    H.eq(k.kind, "elite"); H.eq(k.mobLevel, 48); H.eq(k.playerLevel, 52)
    H.eq(earned(Main), before + 1, "and the elite still pays, once" .. what)
    unboot()
  end
end)

H.suite("secret values: the drop rules refuse a secret on their own", function(ns, H)
  --[[ Defence in depth: whatever Rewards misses, Drops.Eligible / Roll /
       RaceFor / Owed / AfterKill read nothing they cannot read. ]]
  Stub.Install(_G)
  local s = Stub.Secret
  local kill = { kind = "elite", classification = "elite", creatureType = s(), mobLevel = s(),
                 playerLevel = 52, grantsXP = true, summoned = false }
  local ok, err = pcall(function()
    H.ok(ns.Drops.Eligible(kill), "a secret creature type is no type: the elite is eligible")
    ns.Drops.Roll(kill)
    ns.Drops.Owed(kill, 0); ns.Drops.AfterKill(kill, 0, nil)
    H.eq(ns.Drops.RaceFor(s()), nil, "no race for a secret")
    H.eq(ns.Drops.RaceFor(7), nil, "nor for a creatureTypeID")
    H.eq(ns.Drops.RaceFor("Beast"), "BEAST")
    local all = { kind = s(), classification = s(), creatureType = s(), mobLevel = s(),
                  playerLevel = s(), grantsXP = s(), summoned = s(), guaranteed = s() }
    H.notOk(ns.Drops.Eligible(all), "a kill nothing can be read of is not eligible: no XP was seen")
    H.eq(ns.Drops.Roll(all), nil, "and pays nothing")
    H.eq(ns.Drops.AfterKill(all, 5, nil), 5, "nor moves the bad-luck floor")
  end)
  H.ok(ok, "no error: " .. tostring(err))
end)

-- ============================================================== probes

--[[ Every path that reads a unit, an instance or an event payload. `sv` makes
     a payload value secret in a secret run and leaves it plain otherwise. ]]
local PROBES = {
  { "kill: your target dies", function(Main, S, ns, sv)
      mob(48, "elite", "Beast")
      Stub.Fire("PLAYER_TARGET_DIED")
      Stub.xp = Stub.xp + 50; Stub.Fire("PLAYER_XP_UPDATE")
      Stub.Advance(1.0)
    end },
  { "kill: a party member's kill", function(Main, S, ns, sv)
      local guid = mob(30, "normal", "Beast")
      Stub.Fire("PARTY_KILL", sv(FOE), sv(guid))
      Stub.xp = Stub.xp + 50; Stub.Fire("PLAYER_XP_UPDATE")
      Stub.Advance(1.0)
    end },
  { "kill: a world boss inside", function(Main, S, ns, sv)
      mob(-1, "worldboss", "Dragonkin")
      Stub.Fire("PLAYER_TARGET_DIED")
      Stub.Advance(1.0)
    end },
  { "boss: ENCOUNTER_END", function(Main, S, ns, sv)
      Stub.Fire("ENCOUNTER_END", sv(1234), sv("Boss"), sv(1), sv(5), sv(1))
    end },
  -- pays in every mode, by design: ENCOUNTER_STATE_CHANGED carries nothing to
  -- read, and a direct Boss call is a boss already known to be down
  { "boss: ENCOUNTER_STATE_CHANGED and a direct Boss", function(Main, S, ns, sv)
      Main.rewards.hasEncounterEnd = false
      Stub.Fire("ENCOUNTER_STATE_CHANGED", sv(false))
      Main.rewards.hasEncounterEnd = true
      Main.rewards.lastBossAt = nil
      Main.rewards:Boss(sv(4321), sv(1), sv(40))
    end, true },
  { "level up", function(Main, S, ns, sv)
      Stub.Fire("PLAYER_LEVEL_UP", sv(53))
    end },
  { "identity: class, deck, vault salt", function(Main, S, ns, sv)
      Main:PlayerClass(); Main:CurrentDeck(); Main.VaultSalt()
    end },
  { "find the other player", function(Main, S, ns, sv)
      Main:FindPlayerUnit("Foe"); Main:FindPlayerUnit(nil, FOE); Main:NearEnough("Foe")
      Main:WorldPosition()
    end },
  { "challenge: your target", function(Main, S, ns, sv)
      Main.session = nil; Main:Challenge(); Main.session = nil
    end },
  { "challenge: by name", function(Main, S, ns, sv)
      Main.session = nil; Main:Challenge("Foe", nil, FOE); Main.session = nil
    end },
  { "challenge: the menu's Duel button", function(Main, S, ns, sv)
      Main.session = nil; Main:DuelFromMenu(); Main.session = nil
    end },
  { "challenge: the right-click menu", function(Main, S, ns, sv)
      local root = { CreateButton = function(_, label, fn) fn() end }
      for _, fn in pairs(Stub.menuMods or {}) do
        Main.session = nil
        fn(nil, root, { name = sv("Foe"), unit = sv("target"), guid = sv(FOE), server = sv("Realm") })
        Main.session = nil
        fn(nil, root, { name = "Foe", server = "" })
      end
      Main.session = nil
    end },
  { "challenge: one arrives", function(Main, S, ns, sv)
      Main.session = nil
      Main:EnsureTransport()
      local hello = ns.Protocol.Encode(1, ns.Protocol.KIND.HELLO, ns.Protocol.VERSION,
        ns.Protocol.ADDON_VERSION, "PRIEST", "Foe", 30, FOE, 1, 0, 0, "c")
      Stub.Fire("CHAT_MSG_ADDON", sv(ns.Transport.PREFIX), sv(hello), sv("WHISPER"), sv("Foe"))
      Stub.Fire("CHAT_MSG_ADDON", ns.Transport.PREFIX, hello, "WHISPER", "Foe")
      Main.session = nil
    end },
  { "duel: away and table checks", function(Main, S, ns, sv)
      Main.session = Main:NewSession("Foe")
      Main.session.peer.guid = FOE
      Main:WhyAway(); Main:BesideOpponent(); Main:TableTick(2)
      Main:IsFriendly("Foe", sv(FOE)); Main:IsFriendly("Foe", FOE)
      Stub.Fire("UNIT_LEVEL", sv("player"))
      Main.session = nil
    end },
  { "practice: the board's profiles and the pause", function(Main, S, ns, sv)
      Main:StartPractice("MAGE", "WARRIOR")
      Main:RefreshProfiles(); Main:PracticePaused(); Main:ClockHalted()
      Stub.Fire("PLAYER_TARGET_CHANGED"); Stub.Fire("UNIT_LEVEL", sv("player"))
    end },
  { "social: events", function(Main, S, ns, sv)
      Stub.units.mouseover = { name = "Anduin", class = "PRIEST", isPlayer = true, guid = "Player-1-000000CC" }
      Stub.Fire("UPDATE_MOUSEOVER_UNIT"); Stub.Fire("PLAYER_TARGET_CHANGED")
      Stub.Fire("NAME_PLATE_UNIT_ADDED", sv("nameplate1"))
      Stub.Fire("CHAT_MSG_SAY", sv("hello"), sv("Anduin-Realm"), "", "", "", "", 0, 0, "", 0, 1, sv("Player-1-000000CC"))
      local card = ns.Social.Card("B", { guid = "Player-1-000000CC", class = "PRIEST", rank = 7 },
                                  { x = 3, y = 4, instance = 0 })
      Stub.Fire("CHAT_MSG_ADDON", sv(ns.Social.PREFIX), sv(card), sv("YELL"), sv("Anduin"))
      Stub.Fire("CHAT_MSG_ADDON", ns.Social.PREFIX, card, "YELL", "Anduin")
      Stub.Fire("GROUP_ROSTER_UPDATE")
    end },
  { "social: the ticker and its reads", function(Main, S, ns, sv)
      S:Me(); S:Eligible(); S:ZoneKey(); S:GuildName(); S:KeepSelf()
      S:Glance("target"); S:MarkParty(); S:Busy(); S:Ask("Foe", FOE)
      S:Tick()
      Stub.Advance(30)
    end },
}

--[[ Run every probe, each in its own pcall, after one login. Returns the
     probe outcomes, the chat, what was earned, and any secret left in state. ]]
local function runProbes(ns, secret)
  local Main, S = boot(ns, secret)
  local restore = certainDrops(ns)
  local sv = secret and function() return Stub.Secret() end or function(v) return v end
  local out = { errors = {}, earned = {} }
  local kills, unwatch = watchKills(ns)
  for _, p in ipairs(PROBES) do
    local before = earned(Main)
    local ok, err = pcall(p[2], Main, S, ns, sv)
    out.errors[p[1]] = (not ok) and tostring(err) or nil
    out.earned[p[1]] = earned(Main) - before
  end
  unwatch(); restore()
  out.chat = table.concat(Stub.R.chat, "\n")
  out.leaks = {}
  -- what the drop rules were handed: the place the shipped secret ended up
  for i, k in ipairs(kills) do
    for _, where in ipairs(findSecrets(k, "kill#" .. i)) do out.leaks[#out.leaks + 1] = where end
  end
  for label, root in pairs({ Main = Main, SocialUI = S, DB = ForeverHearthstoneDB,
                             CharDB = ForeverHearthstoneCharDB }) do
    for _, where in ipairs(findSecrets(root, label)) do out.leaks[#out.leaks + 1] = where end
  end
  unboot()
  return out
end

local MODES = {
  { "every read secret", {} },
  { "every read but UnitExists secret", { keep = { UnitExists = true } } },
  { "secret first values with plain tails", { keep = { UnitExists = true }, plainTail = true } },
}

H.suite("secret values: every handler survives secret reads, pays nothing for them, and keeps none", function(ns, H)
  local plain = runProbes(ns, nil)
  -- the probes really reach the reward code: in plain mode they pay
  H.ok((plain.earned["kill: your target dies"] or 0) > 0, "plain mode: a kill pays (the probe reaches Resolve)")
  H.ok((plain.earned["boss: ENCOUNTER_END"] or 0) > 0, "plain mode: a boss pays")
  for _, mode in ipairs(MODES) do
    local name, opts = mode[1], mode[2]
    local got = runProbes(ns, opts)
    for _, p in ipairs(PROBES) do
      local e = got.errors[p[1]]
      --[[ The difference is what counts: an error plain mode has too belongs
           to whatever is mid-edit, not to secrets. ]]
      if e and not plain.errors[p[1]] then
        H.ok(false, ("%s / %s: secret reads made it fail: %s"):format(name, p[1], e))
      end
      if not p[3] then
        H.eq(got.earned[p[1]] or 0, 0, ("%s / %s: secret data pays nothing"):format(name, p[1]))
      end
    end
    --[[ Errors a handler swallows (Social's pcalls, Transport's onFault) are
         printed with debug messages on: the stub's "attempt to use a secret
         value", or Lua's own "attempt to compare number with userdata". ]]
    for line in (got.chat .. "\n"):gmatch("([^\n]*)\n") do
      if line:find("attempt to", 1, true) and (line:find("secret", 1, true) or line:find("userdata", 1, true)) then
        H.ok(false, ("%s: a handler swallowed a secret error: %s"):format(name, line))
      end
    end
    for _, where in ipairs(got.leaks) do
      H.ok(false, ("%s: a secret got past the read, into %s"):format(name, where))
    end
  end
end)

-- ======================================================== static check

--[[ APIs whose answer can be secret. Unit* is matched by shape, so a NEW
     UnitAnything() is covered without anyone remembering to list it. ]]
local SECRET_API = {
  IsInInstance = true, CheckInteractDistance = true, GetPlayerInfoByGUID = true,
  GetNormalizedRealmName = true, GetRealmName = true, GetUnitSpeed = true,
  IsInGroup = true, IsInRaid = true, IsInGuild = true, GetGuildInfo = true,
  GetInstanceInfo = true, GetZoneText = true, GetSubZoneText = true, GetRealZoneText = true,
  ["C_Map.GetBestMapForUnit"] = true, ["C_Map.GetPlayerMapPosition"] = true,
}
--[[ More than one return value: `Plain(F(...))` would take the SECOND as its
     fallback. They must be truncated -- Plain((F(...))) -- or given a
     fallback of their own. ]]
local MULTI_RETURN = {
  UnitName = true, UnitFullName = true, UnitClass = true, UnitRace = true,
  UnitCreatureType = true, UnitFactionGroup = true, UnitPosition = true,
  UnitDistanceSquared = true, IsInInstance = true, GetPlayerInfoByGUID = true,
  GetUnitSpeed = true, GetGuildInfo = true, GetInstanceInfo = true,
}
local function secretCapable(name)
  return SECRET_API[name] or (name:match("^Unit%u") ~= nil)
end

--[[ Lines that read a secret-capable API another way, each with why it is
     safe. Matched by content, not line number, so edits elsewhere cannot
     shift them onto the wrong line. Keep this SHORT: a new entry needs a
     reason a reviewer would accept. ]]
local ALLOW = {
  { "Client/Main.lua", 'try(rawget(_G, "',
    "Main:IsFriendly's try() reads every answer through ns.Plain" },
}

local WRAP_BEFORE = { "[Pp]lain%(%s*%(?%s*$", "[Ii]sSecret%(%s*$", "issecretvalue%(%s*$" }

local function plainedSoon(code, i, names)
  for _, name in ipairs(names) do
    local found, n = false, name:gsub("%.", "%%.")
    for j = i, math.min(#code, i + 4) do
      local l = code[j]
      if l:find("[Pp]lain%(%s*" .. n .. "%s*[,%)]") or l:find("[Ii]sSecret%(%s*" .. n .. "%s*%)") then
        found = true; break
      end
    end
    if not found then return false, n end
  end
  return true
end

--- The names an assignment ending at `before` assigns, or nil if it is not one.
local function assigned(before)
  if before:find("[=~<>]=%s*$") then return nil end
  local lhs = before:match("([%w_%s,%.]+)=%s*$")
  if not lhs then return nil end
  local names = {}
  for seg in (lhs .. ","):gmatch("([^,]*),") do
    local n = seg:match("([%w_%.]+)%s*$")
    if n and n ~= "_" then names[#names + 1] = n end
  end
  return #names > 0 and names or nil
end

--[[ Scan one file's lines; returns { "line: why" }. The rules:
     * F(...) directly inside Plain( / plain( / opt-style isSecret( -- fine;
       for a multi-return F only as Plain((F(...))) or with a fallback.
     * `a, b = F(...)` -- fine if every name is plained within four lines.
     * `ok, a = pcall(F, ...)` -- the same, for every name but `ok`.
     * `local f = rawget(_G, "F")` makes `f` an alias of F for 15 lines.
     * opt("F", ...) (Client/UI/Social.lua) plains by construction. ]]
local function scan(lines, file)
  local code, inBlock = {}, false
  for i, raw in ipairs(lines) do
    local l = raw:gsub("\r$", "")
    if inBlock then
      local e = l:find("]]", 1, true)
      if e then l = l:sub(e + 2); inBlock = false else l = "" end
    end
    while true do
      local s = l:find("--[[", 1, true)
      if not s then break end
      local e = l:find("]]", s + 4, true)
      if e then l = l:sub(1, s - 1) .. l:sub(e + 2)
      else l = l:sub(1, s - 1); inBlock = true; break end
    end
    local c = l:find("--", 1, true)
    if c then l = l:sub(1, c - 1) end
    code[i] = l
  end

  local bad, aliases = {}, {}
  local function flag(i, why)
    for _, a in ipairs(ALLOW) do
      if file:find(a[1], 1, true) and code[i]:find(a[2], 1, true) then return end
    end
    bad[#bad + 1] = ("%s:%d: %s   [%s]"):format(file, i, why, (code[i]:gsub("^%s+", "")))
  end
  for i, l in ipairs(code) do
    for alias, api in l:gmatch("local%s+([%w_]+)%s*=%s*rawget%(%s*_G%s*,%s*[\"']([%w_]+)[\"']%s*%)") do
      if secretCapable(api) then aliases[alias] = { api = api, untilLine = i + 15 } end
    end
    local function apiOf(name)
      if secretCapable(name) then return name end
      local a = aliases[name]
      if a and i <= a.untilLine then return a.api end
    end
    -- direct calls
    for pos, name, open in l:gmatch("()([%a_][%w_%.]*)%s*()%(") do
      local prev = pos > 1 and l:sub(pos - 1, pos - 1) or ""
      local api = (prev ~= ":" and prev ~= "." and not name:find(":", 1, true)) and apiOf(name) or nil
      if api and not l:sub(1, pos - 1):find("function%s+[%w_%.:]*$") then
        local before = l:sub(1, pos - 1)
        local wrapped = false
        for _, w in ipairs(WRAP_BEFORE) do if before:find(w) then wrapped = true end end
        if wrapped then
          if MULTI_RETURN[api] and before:find("[Pp]lain%(%s*$") then
            local args = l:match("^%b()", open)
            local after = args and l:sub(open + #args) or ""
            if after:find("^%s*%)") then
              flag(i, api .. " returns more than one value: Plain((" .. api .. "(...))) or give a fallback")
            end
          end
        else
          local names = assigned(before)
          local ok, which = false, nil
          if names then ok, which = plainedSoon(code, i, names) end
          if not ok then
            flag(i, api .. "(...) is used without ns.Plain" .. (which and (" (" .. which .. " is never plained)") or ""))
          end
        end
      end
    end
    -- pcall(F, ...) and pcall(rawget(_G, "F"), ...)
    for name in l:gmatch("pcall%(%s*([%a_][%w_%.]*)%s*[,%)]") do
      local api = apiOf(name)
      if api then
        local s = l:find("pcall%(%s*" .. name:gsub("%.", "%%.")) or 1
        local names = assigned(l:sub(1, s - 1)) or {}
        table.remove(names, 1)
        local ok, which = plainedSoon(code, i, names)
        if #names == 0 or not ok then flag(i, "pcall(" .. api .. ") result " .. tostring(which or "") .. " is never plained") end
      end
    end
    for api in l:gmatch("pcall%(%s*rawget%(%s*_G%s*,%s*[\"']([%w_]+)[\"']") do
      if secretCapable(api) then
        local s = l:find("pcall%(%s*rawget")
        local names = assigned(l:sub(1, s - 1)) or {}
        table.remove(names, 1)
        local ok, which = plainedSoon(code, i, names)
        if #names == 0 or not ok then flag(i, "pcall(" .. api .. ") result " .. tostring(which or "") .. " is never plained") end
      end
    end
    -- any other rawget of one: passed somewhere this scan cannot follow
    for api in l:gmatch("rawget%(%s*_G%s*,%s*[\"']([%w_]+)[\"']%s*%)") do
      if secretCapable(api) and not l:find("local%s+[%w_]+%s*=%s*rawget%(%s*_G%s*,%s*[\"']" .. api)
         and not l:find("pcall%(%s*rawget%(%s*_G%s*,%s*[\"']" .. api) then
        flag(i, "rawget(_G, \"" .. api .. "\") is used where this scan cannot see it plained")
      end
    end
  end
  return bad
end

local function clientFiles()
  local fh = assert(io.open("ForeverHearthstone/ForeverHearthstone.toc", "r"))
  local out = {}
  for line in fh:lines() do
    line = line:gsub("\r$", "")
    if line:match("^Client\\.*%.lua$") and line ~= "Client\\Secrets.lua" then
      out[#out + 1] = "ForeverHearthstone/" .. line:gsub("\\", "/")
    end
  end
  fh:close()
  return out
end

local function readLines(path)
  local fh = assert(io.open(path, "r"))
  local lines = {}
  for line in fh:lines() do lines[#lines + 1] = line end
  fh:close()
  return lines
end

H.suite("secret values: the scanner catches the shapes that shipped, and passes the safe ones", function(ns, H)
  local function flags(src) return #scan({ src }, "probe.lua") end
  -- the shipped bug, and its relatives
  H.eq(flags("local t = UnitCreatureType and Plain(UnitCreatureType(unit)) or nil"), 1,
       "a multi-return API passed whole to Plain")
  H.eq(flags("local inside = IsInInstance and ns.Plain(IsInInstance()) and true"), 1, "IsInInstance's 'raid' tail")
  H.eq(flags("if UnitIsPlayer(unit) then return end"), 1, "a read tested as a boolean")
  H.eq(flags("local w = WORTHLESS[UnitCreatureType(unit)]"), 1, "a read used as a table key")
  H.eq(flags("local lvl = UnitLevel('player') + 1"), 1, "a read in a sum")
  H.eq(flags("local x = UnitSomethingNew(unit)"), 1, "a Unit API nobody has heard of yet")
  H.eq(flags("local ok, v = pcall(CheckInteractDistance, unit, 4)"), 1, "a pcall result never plained")
  H.eq(flags('local ok, n = pcall(rawget(_G, "GetPlayerInfoByGUID"), guid)'), 1, "the same, by rawget")
  H.eq(#scan({ 'local afk = rawget(_G, "UnitIsAFK")', 'return afk and afk("player")' }, "p.lua"), 1,
       "a rawget alias called bare")
  H.eq(flags('helper(rawget(_G, "UnitInParty"), name)'), 1, "a rawget handed somewhere unseen")
  -- what is fine
  H.eq(flags("local t = Plain((UnitCreatureType(unit)))"), 0, "truncated")
  H.eq(flags("local n = ns.Plain(UnitName(unit), 'x')"), 0, "or given a fallback")
  H.eq(flags("local g = UnitGUID and ns.Plain(UnitGUID('player')) or nil"), 0, "a single return, wrapped")
  H.eq(#scan({ "local n, realm = UnitName(unit)", "n, realm = ns.Plain(n), ns.Plain(realm)" }, "p.lua"), 0,
       "assigned, then plained on the next line")
  H.eq(#scan({ "local ok, v = pcall(C_Map.GetBestMapForUnit, 'player')", "if ok then id = ns.Plain(v) end" }, "p.lua"), 0)
  H.eq(#scan({ 'local afk = rawget(_G, "UnitIsAFK")', 'return afk and ns.Plain(afk("player"))' }, "p.lua"), 0)
  H.eq(flags('if opt("UnitIsAFK", "player") then return end'), 0, "opt() plains")
  H.eq(flags("-- UnitName(unit) in a comment"), 0, "comments are not code")
  H.eq(flags("function Rewards:UnitForGUID(guid)"), 0, "the addon's own methods are not API reads")
end)

H.suite("secret values: every secret-capable read in Client/ visibly goes through Plain", function(ns, H)
  local files = clientFiles()
  H.ok(#files > 20, "the .toc lists the Client files (" .. #files .. ")")
  local bad = {}
  for _, path in ipairs(files) do
    for _, b in ipairs(scan(readLines(path), path:gsub("^ForeverHearthstone/", ""))) do bad[#bad + 1] = b end
  end
  H.eq(#bad, 0, "unwrapped secret-capable reads:\n        " .. table.concat(bad, "\n        "))
end)
