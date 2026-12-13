--[[ Client/Secrets.lua

  SECRET VALUES. Midnight's addon disarmament is live in Forever (docs/07):
  a unit read -- a GUID, a name, a classification, a creature type, a level,
  whether you are in an instance, an event's payload -- can come back as a
  SECRET value: displayable, but comparing one, doing arithmetic on it,
  concatenating it, testing it as a boolean or using it as a table KEY is a
  Lua error. It was first seen inside instances and assumed to stay there; it
  does not. A level-48 elite in the open world answered UnitCreatureType with
  a secret and Drops.Eligible threw on every kill (2,790 times in a session).
  So: ANY unit read, ANYWHERE, may be secret.

  Every such read goes through ns.Plain, which turns a secret into the
  fallback -- "the API said nothing" -- and never into an error or a wrong
  answer.

  This file loads FIRST in the Client layer (before anything that might want
  ns.Plain at load time), and it is WoW-API-free in the sense the harness
  needs: issecretvalue is looked up per call with rawget, so a client (or a
  test) without it reads everything as plain.

  ====================================== A MULTI-RETURN CALL IS NOT A FALLBACK

  The bug that actually shipped. `Plain(UnitCreatureType(unit))` looks like
  one argument, but UnitCreatureType returns TWO values -- the localised name
  and the numeric creatureTypeID -- and Lua passes both. When the name was
  secret, Plain returned its "fallback": the ID, which was secret as well.
  So, two rules:

    * Plain never returns a secret, not even one handed to it as the
      fallback (a secret fallback answers nil).
    * A call to an API with more than one return is truncated before it
      reaches Plain -- `Plain((UnitName(unit)))`, or with an explicit
      fallback -- so a plain SECOND value is never mistaken for the first.
      IsInInstance() is the dangerous one: a secret "are we inside" with a
      plain "party" behind it would read as true.

  tests/test_secretvalues.lua enforces both, statically and against the stub.
]]
local ADDON, ns = ...

local function isSecret(v)
  local probe = rawget(_G, "issecretvalue")
  return probe ~= nil and v ~= nil and probe(v) and true or false
end

--- `v`, or `fallback` when the API said nothing -- nil, or a secret.
function ns.Plain(v, fallback)
  if isSecret(fallback) then fallback = nil end
  if v == nil or isSecret(v) then return fallback end
  return v
end

--- Is `v` a secret? For the few places that must tell "secret" from "nil".
ns.IsSecret = isSecret
