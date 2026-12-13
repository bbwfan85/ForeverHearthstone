--[[ Client/FX/Choreography.lua

  THE JUICE, AS DATA.

  Each function here builds a Timeline against a `stage` interface. The stage is
  whatever can actually draw -- Client/UI supplies the real one backed by frames
  and AnimationGroups; tests supply a mock that just records calls. So the FEEL
  of the game (ordering, overlap, timing, escalation) is designed and verified
  headless, and the WoW layer underneath stays dumb.

  THE STAGE INTERFACE (all methods optional -- missing ones are no-ops, so a
  partial UI implementation still runs the whole choreography):

    stage:Card(i)         -> handle with :Pos(x,y) :Scale(s) :Alpha(a)
                             :Rot(radians) :Flip() :Glow(r,g,b,a) :Burst(kind)
    stage:Board()         -> handle with :Shove(slot, amount)
    stage:Hero(side)      -> handle with :Shake(amount) :Flash(r,g,b,a)
    stage:Screen()        -> handle with :Shake(amount) :Vignette(a)
    stage:Sound(key, n)      play sound `key`; n = escalation step
    stage:Toast(kind, data)  transient corner notification
    stage:Particles(kind, x, y, n)

  TIMING PHILOSOPHY -- the numbers below are deliberate, not arbitrary:

    * Nothing important is faster than ~120ms. Below that the eye registers a
      jump, not a motion, and the game feels twitchy rather than weighty.
    * Everything overlaps. A sequence where each beat waits for the last reads as
      a slideshow. `With(lead, ...)` exists for exactly this.
    * Impact comes BEFORE the sound's peak, not after. A frame or two of visual
      lead makes a hit feel like it caused the sound.
    * Escalation is per-reveal, not per-pack. Rising pitch across five cards is
      the single cheapest trick for making a pack feel like an event.

  PEGGLE NOTE: the escalation the brief asks for depends on pitch-shifting, which
  WoW cannot do. So it is faked with an ORDERED LIST of distinct sounds in the
  manifest, indexed by reveal number. Absent entries are silent, and silence is a
  valid render -- same discipline as the icons.
]]
local ADDON, ns = ...
local Timeline = ns.Timeline

local Cho = {}
ns.Choreography = Cho

--[[ Null-object stage: every call is a no-op, so a choreography can run against a
     half-built UI without nil checks scattered through the timings.

     IMPORTANT: this must be null-safe at BOTH levels. Guarding only the stage's
     own methods is not enough -- a stage that implements `Toast` but returns a
     handle without `Shimmer` used to crash. (Found by running the real binding
     against the frame stub: PackDropToast and Rope both broke.) So a returned
     handle is wrapped too, and any method it lacks becomes a no-op that still
     returns the handle so calls can chain. ]]
--[[ ===================================================== THE FEEL (docs/53)

     Every number that decides how the match MOVES, in one place, so a note
     from playing it -- "the lunge is too slow", "too much shake" -- maps to one
     line here. Times are seconds at 1x (the opponent's actions run up to 1.4x
     and your own up to 2.5x: Main.PresentationSpeed); distances are pixels on
     a 720-high table and scale with the window (stage:PixelScale); shake is
     the table's jitter in pixels.

     The grammar, from how Hearthstone moves: ANTICIPATION (a lift, a draw
     back), a fast COMMITTED action (accelerating into the target), a hard
     IMPACT (hit-stop: everything freezes for a few frames), and a SETTLE (an
     overshoot that springs home). ]]
Cho.FEEL = {
  -- ---------------------------------------------------------- Attack
  ATTACK_LIFT_TIME     = 0.12,  -- anticipation: the attacker rises off the table
  ATTACK_LIFT_SCALE    = 1.12,  -- how big it grows as it lifts (1 = no lift)
  ATTACK_PULL_START    = 0.35,  -- the draw-back starts this far into the lift (0..1)
  ATTACK_PULLBACK      = 0.12,  -- how far it draws back, as a fraction of the distance
  ATTACK_PULLBACK_TIME = 0.10,  -- how long the draw-back takes
  ATTACK_LUNGE_TIME    = 0.11,  -- THE STRIKE. Shorter = snappier ("lunge too slow")
  ATTACK_LUNGE_EASE    = "cubicIn", -- accelerating; "quintIn" whips, "quadIn" glides
  ATTACK_REACH         = 0.74,  -- how far toward the target it gets (1 = on top of it)
  ATTACK_ARC           = 0.08,  -- sideways bow of the lunge, as a fraction of the distance
  ATTACK_RETURN_TIME   = 0.26,  -- the settle home after the blow
  ATTACK_RETURN_OVERSHOOT = 1.1, -- backOut overshoot of that settle (0 = none)
  ATTACK_COMMIT        = 0.72,  -- how far into the lunge (its time) an interrupting Secret catches it: ~22% of the way in

  -- ------------------------------------------- the blow (attacks and spells)
  HITSTOP_MIN          = 0.06,  -- freeze on contact for a 1-damage hit
  HITSTOP_PER_DAMAGE   = 0.005, -- ...plus this per point of damage above 1
  HITSTOP_MAX          = 0.10,  -- ...up to this
  HITSTOP_KILL         = 0.05,  -- a killing blow freezes this much longer
  SHAKE_FREE_DAMAGE    = 1,     -- a hit this small does not shake the table at all
  SHAKE_MIN            = 1.4,   -- table shake (px) just above that
  SHAKE_FULL_DAMAGE    = 8,     -- ...rising to SHAKE_MAX at this much damage
  SHAKE_MAX            = 6.5,
  SHAKE_KILL           = 1.5,   -- added for a killing blow
  KICK_PER_SHAKE       = 0.9,   -- directional kick: the table jolts ALONG the blow (px per px of shake)
  RECOIL_BASE          = 9,     -- px the defender is knocked back...
  RECOIL_PER_DAMAGE    = 1.6,   -- ...plus this per point of damage
  RECOIL_MAX           = 26,
  RECOIL_OUT_TIME      = 0.06,  -- knocked back (fast, decelerating)
  RECOIL_BACK_TIME     = 0.26,  -- springs home (with a small overshoot)
  STRUCK_FLASH         = 0.85,  -- white flash on whatever is hit (0 = none)

  -- ------------------------------------------------------------- deaths
  DEATH_DELAY          = 0.03,  -- after the hit-stop, before the death begins
  DEATH_FLASH_TIME     = 0.10,  -- the short flash and shudder before it breaks
  DEATH_SHUDDER        = 3,     -- px of that shudder
  DEATH_BREAK_TIME     = 0.34,  -- greys, drops, shrinks and fades
  DEATH_SHRINK         = 0.78,  -- the scale it breaks away at
  DEATH_DROP           = 16,    -- px it sinks into the table as it goes
  DEATH_SHAKE          = 2.5,   -- table shake as it breaks (heavy: twice)
  DEATH_DUST           = 1.15,  -- size of its dust puff, in minion widths

  -- ---------------------------------------------------- playing a minion
  PLAY_LIFT_TIME       = 0.10,  -- picked up out of the hand
  PLAY_LIFT_SCALE      = 1.15,
  PLAY_FLY_START       = 0.06,  -- the flight starts this far into the lift
  PLAY_FLY_TIME        = 0.24,  -- hand to above its slot
  PLAY_TILT            = 0.16,  -- radians it leans into its direction of travel
  PLAY_HOVER_SCALE     = 1.32,  -- how large it is held over the board before the slam
  PLAY_LEGENDARY_HOVER = 1.42,  -- a legendary is held higher (and lands harder)
  PLAY_HANG_TIME       = 0.04,  -- the beat it hangs over its slot
  PLAY_SLAM_TIME       = 0.08,  -- THE SLAM: the fast drop onto the table
  PLAY_SQUASH          = 0.10,  -- squash on landing (0.10 = 10% flatter, then overshoot)
  PLAY_LEGENDARY_SQUASH= 0.15,
  PLAY_SQUASH_TIME     = 0.14,  -- squash, stretch, settle
  PLAY_SHOVE_TIME      = 0.20,  -- the neighbours parting...
  PLAY_SHOVE_LEAD      = 0.06,  -- ...finished this long BEFORE it lands
  PLAY_THUMP_MIN       = 0.5,   -- table shake for a 1-drop: a tap
  PLAY_THUMP_PER_COST  = 0.6,   -- ...plus this per mana above 1
  PLAY_THUMP_MAX       = 5,
  PLAY_LEGENDARY_THUMP = 2,     -- added for a legendary
  PLAY_DUST_BASE       = 0.9,   -- landing dust ring, in minion widths...
  PLAY_DUST_PER_COST   = 0.09,  -- ...plus this per mana

  -- ----------------------------------------------------- casting a spell
  SPELL_RISE_TIME      = 0.14,  -- your card rises to the casting point
  SPELL_HOLD_TIME      = 0.06,  -- ...and is shown there this long
  SPELL_HELD_PAUSE     = 0.04,  -- the opponent's, already held up 1.3s, goes almost at once
  SPELL_FLICK_TIME     = 0.16,  -- it dissolves and flicks toward its target
  SPELL_FLICK_REACH    = 0.18,  -- how far toward the target it flicks (fraction)
  SPELL_LAUNCH_AT      = 0.25,  -- the effect leaves this far into the flick
  SPELL_AREA_DELAY     = 0.10,  -- an untargeted spell's numbers, after the launch
  SPELL_TRAVEL         = 0.31,  -- a targeted spell's numbers: its projectile's flight
  PROJECTILE_EASE      = 2,     -- projectiles accelerate: 1 = constant speed, 2 = ease-in
  TRAIL_EVERY          = 0.035, -- a projectile drops a fading copy of itself this often
  TRAIL_LIFE           = 0.14,  -- ...which fades over this long
  TRAIL_MAX            = 6,     -- ...at most this many per projectile
  AREA_STAGGER         = 0.06,  -- an area spell's hits ripple left to right this far apart

  -- ------------------------------------------- what is hit (Board:ShowHit)
  JOLT_PX              = 7,     -- a struck minion or hero is knocked this far...
  JOLT_PER_DAMAGE      = 1.0,   -- ...plus this per point of damage
  JOLT_MAX             = 18,
  JOLT_HOLD            = 0.06,  -- held there (the spell's hit-stop)...
  JOLT_BACK_TIME       = 0.24,  -- ...then springs home
  SPLAT_POP_TIME       = 0.16,  -- damage number pops in with an overshoot...
  SPLAT_POP_FROM       = 0.35,  -- ...from this scale
  SPLAT_OVERSHOOT      = 2.2,   -- backOut overshoot of that pop
  SPLAT_HOLD           = 0.85,  -- holds, readable...
  SPLAT_FADE           = 0.35,  -- ...then fades
  SPLAT_RISE           = 10,    -- px it drifts up over its life
  SPLAT_PER_DAMAGE     = 0.06,  -- a bigger hit, a bigger splat (scale per point above 1)
  SPLAT_MAX_GROW       = 0.55,
  SPLAT_SEPARATION     = 0.6,   -- simultaneous splats this close (in splat sizes) are pushed apart

  -- ------------------------------------------------- the table settling
  REFLOW_TIME          = 0.24,  -- minions sliding together after a death, the hand closing up
  POP_IN_TIME          = 0.22,  -- a summoned token popping in...
  POP_IN_FROM          = 0.55,  -- ...from this scale, with an overshoot
  STAT_PUNCH           = 0.35,  -- a changed attack/health number swells this much
  STAT_PUNCH_TIME      = 0.30,  -- ...and settles over this long (tint held to the end)
  BANNER_IN_TIME       = 0.28,  -- "YOUR TURN" sweeps in with an overshoot...
  BANNER_OUT_TIME      = 0.26,  -- ...and out
  BANNER_SWEEP         = 0.35,  -- ...across this fraction of the table's width
  CRYSTAL_STAGGER      = 0.045, -- mana crystals refill one after another
  CRYSTAL_POP_TIME     = 0.20,
  GLOW_BREATH_RATE     = 2.2,   -- playable cards' and ready minions' glow breathing (rad/s)
  GLOW_BREATH_DEPTH    = 0.28,  -- ...how deep (0 = steady)
  SPELL_DISSOLVE_TIME  = 0.34,  -- the cast card burns away from the bottom up (card_dissolve_edge)
  DISCARD_FLY          = 0.25,  -- a discarded card flies up from the hand it left...
  DISCARD_HOLD         = 0.45,  -- ...is held face up, readable...
  DISCARD_FADE         = 0.50,  -- ...and burns away
}

--[[ ============================================ SIGNATURE EFFECTS (docs/55)

     The timings the signature recipes (Client/FX/Signature.lua) are built
     from, beside FEEL so a note from playing -- "Pyroblast drags", "the
     Lightning Storm is a blur" -- maps to one line here. Seconds at 1x; the
     presentation's speed-up applies to all of them (they run on the
     timeline's clock and the board's fxSpeed). ]]
Cho.SIGNATURE = {
  BOLT_TIME    = 0.30,  -- a bolt's flight: Fireball, Frostbolt, Shadow Bolt
  FAST_TIME    = 0.19,  -- a flick: Moonfire, a thrown knife, an arrow
  HEAVY_TIME   = 0.46,  -- Pyroblast's huge, slow ball
  CHARGE_TIME  = 0.62,  -- Pyroblast's wind-up at the hero
  DROP_TIME    = 0.24,  -- something falling from above: Hammer of Wrath, Starfire
  AREA_START   = 0.14,  -- an area's first hit, after the cast
  AREA_STEP    = 0.08,  -- ...and each next target after it
  MISSILE_STEP = 0.13,  -- Arcane Missiles, Avenging Wrath, a Mad Bomber
  STRIKE_STEP  = 0.11,  -- Lightning Storm's strikes
  HIT_LEAD     = 0.20,  -- a per-target projectile leaves this long before its number lands
  MAX_HITS     = 10,    -- per-target hits drawn in full; the rest only flash (no slideshows)
  MAX_SPAN     = 1.05,  -- however many targets, an area's hits fit in this
  HITSTOP_BIG  = 0.14,  -- Fireball and Pyroblast hold what they hit this long
  DARKEN       = 0.55,  -- how dark the table goes (Deathwing, Twisting Nether, Pyroblast)
  FLASH        = 0.75,  -- a screen flash's peak
  VORTEX_TIME  = 0.95,  -- Twisting Nether's pull into the dark
  JOSTLE_TIME  = 0.80,  -- Brawl's scrum
  GLIDE_TIME   = 0.45,  -- a stolen minion crossing the table
  SHAKE_BIG    = 9,     -- Pyroblast, Deathwing: the most the table ever shakes
}

local function lerp(a, b, v) return a + (b - a) * v end

--- How long a blow of `damage` freezes the action on contact.
function Cho.HitStop(damage, lethal)
  local F = Cho.FEEL
  local t = F.HITSTOP_MIN + F.HITSTOP_PER_DAMAGE * math.max(0, (damage or 1) - 1)
  if t > F.HITSTOP_MAX then t = F.HITSTOP_MAX end
  if lethal then t = t + F.HITSTOP_KILL end
  return t
end

--- How hard a blow of `damage` shakes the table: nothing for a 1, strong for 8+.
function Cho.ShakeFor(damage, lethal)
  local F = Cho.FEEL
  local d, s = damage or 0, 0
  if d > F.SHAKE_FREE_DAMAGE then
    local k = math.min(1, (d - F.SHAKE_FREE_DAMAGE - 1) / math.max(1, F.SHAKE_FULL_DAMAGE - F.SHAKE_FREE_DAMAGE - 1))
    s = lerp(F.SHAKE_MIN, F.SHAKE_MAX, math.max(0, k))
  end
  if lethal then s = s + F.SHAKE_KILL end
  return s
end

--- How far a blow of `damage` knocks what it hits (px at 720).
function Cho.RecoilFor(damage)
  local F = Cho.FEEL
  return math.min(F.RECOIL_MAX, F.RECOIL_BASE + F.RECOIL_PER_DAMAGE * (damage or 1))
end

--- How hard a minion of `cost` lands: a 1-drop taps, an 8-drop thuds.
function Cho.ThumpFor(cost, legendary)
  local F = Cho.FEEL
  local s = math.min(F.PLAY_THUMP_MAX, F.PLAY_THUMP_MIN + F.PLAY_THUMP_PER_COST * math.max(0, (cost or 3) - 1))
  if legendary then s = s + F.PLAY_LEGENDARY_THUMP end
  return s
end

--[[ A landing squash: 1 at both ends, dips (the squash), rises past 0 (the
     stretch) and settles. Exactly 0 at v = 1, so the minion ends at its true
     size whatever SQUASH is. ]]
function Cho.Squash(v)
  if v <= 0 or v >= 1 then return 0 end
  return math.exp(-4 * v) * math.cos(2.4 * math.pi * v) * (1 - v)
end

--[[ WHEN AN ATTACK'S BEATS FALL, in its own seconds. The choreography is
     built from these and the Director places a Secret's answer and a
     deathrattle's beat from them, so the two can never disagree. ]]
function Cho.AttackBeats(opts)
  local F = Cho.FEEL
  opts = opts or {}
  local pullAt = F.ATTACK_LIFT_TIME * F.ATTACK_PULL_START
  local lungeAt = math.max(F.ATTACK_LIFT_TIME, pullAt + F.ATTACK_PULLBACK_TIME)
  local impact = lungeAt + F.ATTACK_LUNGE_TIME
  local kill = opts.lethal or (opts.defenderDied and not opts.cancelled) or false
  local stop = Cho.HitStop(opts.damage or 3, kill and true or false)
  local after = impact + stop
  local deathAt = after + F.DEATH_DELAY
  local done = after + math.max(F.ATTACK_RETURN_TIME, F.RECOIL_OUT_TIME + F.RECOIL_BACK_TIME)
  local length = F.DEATH_FLASH_TIME + F.DEATH_BREAK_TIME
  if opts.defenderDied and not opts.defenderIsHero then done = math.max(done, deathAt + length) end
  -- the attacker, when it dies too, breaks a moment after its victim
  if opts.attackerDied and not opts.attackerIsHero then done = math.max(done, deathAt + 0.06 + length) end
  return { pullAt = pullAt, lungeAt = lungeAt, impact = impact, hitstop = stop, after = after,
           commit = lungeAt + F.ATTACK_LUNGE_TIME * F.ATTACK_COMMIT,
           deathAt = deathAt, broken = deathAt + F.DEATH_FLASH_TIME, done = done }
end

--- When a spell's beats fall, in its own seconds (before any showcase hold).
function Cho.SpellBeats(opts)
  local F = Cho.FEEL
  opts = opts or {}
  local held = (opts.hold or 0) > 0
  local rise = held and 0 or F.SPELL_RISE_TIME
  local flick = rise + (held and F.SPELL_HELD_PAUSE or F.SPELL_HOLD_TIME)
  local launch = flick + F.SPELL_FLICK_TIME * F.SPELL_LAUNCH_AT
  --[[ A signature spell (Client/FX/Signature.lua) lands its aimed blow when
       its recipe says -- Pyroblast's charge-up and slow ball take longer
       than a bolt -- and its own visuals run until `settle`. ]]
  local Sig = ns.Signature
  local sig = (not opts.countered) and Sig and Sig.For(opts.cardId, "spell") or nil
  local damage = launch + (sig and sig.impact or F.SPELL_TRAVEL)
  local settle = sig and (launch + Sig.Length(sig, "spell")) or damage
  return { rise = rise, flick = flick, launch = launch, effect = launch + F.SPELL_AREA_DELAY,
           damage = damage, hitstop = sig and sig.hitstop or nil, settle = settle,
           done = math.max(flick + F.SPELL_FLICK_TIME, damage) + 0.05 }
end

--- When a played minion's beats fall, in its own seconds (before any hold).
function Cho.PlayBeats()
  local F = Cho.FEEL
  local flyEnd = F.PLAY_FLY_START + F.PLAY_FLY_TIME
  local slam = flyEnd + F.PLAY_HANG_TIME
  local land = slam + F.PLAY_SLAM_TIME
  return { flyEnd = flyEnd, slam = slam, land = land, settled = land + F.PLAY_SQUASH_TIME }
end

local NULLH = setmetatable({}, { __index = function() return function() end end })

--[[ May this id be shown AS A CARD (a discard, a card held up)? A real
     card in the pool that is not a hero or a hero power -- never nil, never
     the hero a beat happens to be positioned on (docs/55). ]]
--[[ A trigger's or a deathrattle's steps belong to the side the minion is on:
     its "caster" is its owner's hero, its "deck" its owner's deck. ]]
function Cho.OwnedBy(opts)
  return setmetatable({ caster = opts.side, mine = opts.side ~= "foe" }, { __index = opts })
end

function Cho.IsCardId(id)
  if type(id) ~= "string" then return false end
  local p = ns.PrintedCards and ns.PrintedCards[id]
  if not p then return false end
  return p.type ~= "HERO" and p.type ~= "HERO_POWER" and p.type ~= "ENCHANTMENT"
end

--[[ A wrapped handle's methods are made ONCE and kept on the proxy: the
     choreography calls them every frame, and a fresh closure per call was a
     table allocated per method per frame.

     `Pose(x, y, scale, rot, scaleY)` is the one-call-per-frame write the
     choreographies use (see rig, below). A stage that only has Pos / Scale /
     Rot -- a mock, or an older stage -- gets it made out of those. ]]
local function wrapHandle(h)
  if not h then return NULLH end
  return setmetatable({}, {
    __index = function(proxy, k)
      local fn = h[k]
      local m
      if type(fn) == "function" then
        m = function(_, ...) return fn(h, ...) end
      elseif k == "Pose" and (h.Pos or h.Scale or h.Rot) then
        m = function(selfProxy, x, y, s, r)
          if h.Pos then h:Pos(x, y) end
          if s and h.Scale then h:Scale(s) end
          if r and h.Rot then h:Rot(r) end
          return selfProxy
        end
      else
        -- missing method: no-op that keeps the chain alive
        m = function(selfProxy) return selfProxy end
      end
      rawset(proxy, k, m)
      return m
    end,
  })
end

--[[ AN ACTOR'S POSE, written by several tracks and handed to the stage once
     per frame (Timeline:Post). `x, y` is where the motion has it (a lunge, a
     recoil), `dx, dy` is laid on top (a death's sink, a shudder), `s` is the
     motion's scale and `k` a death's shrink on top of that. ]]
local function rig(tl, h)
  local st = { x = 0, y = 0, dx = 0, dy = 0, s = 1, k = 1, r = 0, sy = 1, dirty = false }
  tl:Post(function()
    if st.dirty then
      st.dirty = false
      h:Pose(st.x + st.dx, st.y + st.dy, st.s * st.k, st.r, st.sy)
    end
  end)
  return st
end

-- defined below, used by the plays above them (a spell's target breaking)
local actor, deathBeat

local function H(stage, method, ...)
  if not stage or not stage[method] then return NULLH end
  return wrapHandle(stage[method](stage, ...))
end
local function call(stage, method, ...)
  if stage and stage[method] then stage[method](stage, ...) end
end

--[[ ======================================== SIGNATURE STEPS (docs/55)

     A recipe (Client/FX/Signature.lua) is a list of timed steps. A MOTION
     block moves the actors or the table on this timeline (below); every
     other block is drawn by the stage (Board:FXBlock) at its moment -- so
     the whole recipe runs on the timeline's clock and the presentation's
     speed-up applies to all of it. `anchor` is the beat the steps are timed
     from (a spell's launch, a landing, a trigger, a per-target beat); `ctx`
     carries what the stage cannot work out itself (a per-target beat's
     captured point and source). ]]
Cho.MOTION = {}

function Cho.RunSteps(tl, stage, steps, anchor, opts, ctx, tag)
  for i, s in ipairs(steps or {}) do
    local at = math.max(0, (anchor or 0) + (s.t or 0))
    local label = (tag or "sig") .. "_" .. i .. "_" .. tostring(s.b)
    local m = Cho.MOTION[s.b]
    if m then m(tl, stage, at, s, opts or {}, label, ctx)
    else tl:At(at, label, function() call(stage, "Block", s.b, s, opts or {}, ctx) end) end
  end
end

-- A screen-wide overlay rising to `peak`, holding, and gone by the end.
local function overlayTrack(tl, stage, at, dur, kind, peak, tint, label, inT, outT)
  dur = math.max(0.05, dur or 1)
  inT, outT = inT or math.min(0.25, dur * 0.3), outT or math.min(0.4, dur * 0.4)
  tl:Over(at, dur, "linear", label, function(v)
    local t = v * dur
    local a = 1
    if t < inT then a = t / inT elseif t > dur - outT then a = math.max(0, (dur - t) / outT) end
    if v >= 1 then a = 0 end
    call(stage, "Overlay", kind, peak * a, tint)
  end)
end

-- BOARD DARKEN: the table (and what is on it) dims; the effect stays bright.
function Cho.MOTION.boardDarken(tl, stage, at, s, opts, label)
  overlayTrack(tl, stage, at, s.dur or 1.2, "dark", s.level or Cho.SIGNATURE.DARKEN, nil, label)
end
-- FLASH SCREEN: a flash of light over everything, fast in, slower out.
function Cho.MOTION.flashScreen(tl, stage, at, s, opts, label)
  overlayTrack(tl, stage, at, s.dur or 0.4, "flash", s.peak or Cho.SIGNATURE.FLASH, s.tint, label, 0.05, (s.dur or 0.4) * 0.8)
end
function Cho.MOTION.shake(tl, stage, at, s, opts, label)
  tl:At(at, label, function() H(stage, "Screen"):Shake(s.amount or 3) end)
end
-- A hero's portrait swells and glows (Lord Jaraxxus taking over).
function Cho.MOTION.heroPulse(tl, stage, at, s, opts, label)
  local own = s.side ~= "enemy"
  local side = ((opts.mine == false) == own) and "foe" or "self"
  local hero = H(stage, "Hero", side)
  local c = ns.Signature and ns.Signature.Tint(s.tint) or { 1, 0.85, 0.4 }
  tl:Over(at, s.dur or 0.8, "quadOut", label, function(v)
    local k = math.sin(math.pi * v)
    hero:Flash(c[1], c[2], c[3], 0.9 * k)
    if v >= 1 then hero:Flash(c[1], c[2], c[3], 0) end
  end)
end
--[[ PULSE A ROW: every minion on one side swells and glows in turn (Savage
     Roar's red-orange, Bloodlust's blood red), and the stage may lay a sheet
     on each. The minions are counted on the board as it stands. ]]
function Cho.MOTION.pulseRow(tl, stage, at, s, opts, label)
  local own = s.side ~= "foe"
  local side = ((opts.mine == false) == own) and "foe" or "self"
  local n = stage and stage.RowCount and stage:RowCount(side) or 0
  local c = ns.Signature and ns.Signature.Tint(s.tint) or { 1, 0.5, 0.2 }
  local dur = s.dur or 0.5
  for i = 1, n do
    local who = actor(stage, side, i, false)
    local st = rig(tl, who)
    local start = at + 0.05 * (i - 1)
    tl:Over(start, dur, "quadOut", label .. "_" .. i, function(v)
      local k = math.sin(math.pi * v)
      st.s = 1 + 0.14 * k; st.dirty = true
      who:Glow(c[1], c[2], c[3], 0.95 * k)
      if v >= 1 then st.s = 1; who:Glow(c[1], c[2], c[3], 0) end
    end)
    if s.sheet then
      tl:At(start, label .. "_sheet_" .. i, function()
        call(stage, "Block", "burst", { at = "slot", side = side, index = i,
          layers = { { sheet = s.sheet, size = 1.0, tint = s.tint, life = dur * 0.8 } } }, opts)
      end)
    end
  end
end
--[[ THE VORTEX (Twisting Nether): every minion the engine destroyed is
     pulled to the middle of the table, spinning, shrinking and fading into
     the dark -- `opts.victims`, read from the plan, never re-decided. Their
     death beats are `absorbed`: the vortex IS their death. ]]
function Cho.MOTION.vortex(tl, stage, at, s, opts, label)
  local dur = s.dur or Cho.SIGNATURE.VORTEX_TIME
  for i, v in ipairs(opts.victims or {}) do
    local who = actor(stage, v.side, v.index, false)
    local st = rig(tl, who)
    local dx, dy = 0, 0
    if stage and stage.CentreDelta then dx, dy = stage:CentreDelta(v.side, v.index) end
    dx, dy = dx or 0, dy or 0
    local lag = 0.04 * ((i - 1) % 4)
    tl:At(at + lag, label .. "_grey_" .. i, function() who:Desaturate(true) end)
    tl:Over(at + lag, dur - lag, "quadIn", label .. "_" .. i, function(p)
      -- a spiral in: the angle turns as the radius closes
      local r = 1 - p
      local a = p * 2.4
      local cx, cy = dx * (1 - r * math.cos(a)), dy * (1 - r * math.cos(a)) + r * math.sin(a) * 30
      st.x, st.y = cx, cy
      st.s = math.max(0.05, 1 - 0.9 * p)
      st.dirty = true
      who:Alpha(p < 0.6 and 1 or math.max(0, 1 - (p - 0.6) / 0.4))
      who:Glow(0.55, 0.2, 0.85, 0.8 * math.sin(math.pi * p))
    end)
  end
end
--[[ THE BRAWL: every minion on the table lurches toward the middle into one
     dust cloud and back, shoving and shaking; then the engine's victims
     break (their own death beats) and the one it kept stands, glowing. ]]
function Cho.MOTION.jostle(tl, stage, at, s, opts, label)
  local dur = s.dur or Cho.SIGNATURE.JOSTLE_TIME
  local dead = {}
  for _, v in ipairs(opts.victims or {}) do dead[v.side .. ":" .. v.index] = true end
  for _, side in ipairs({ "self", "foe" }) do
    local n = stage and stage.RowCount and stage:RowCount(side) or 0
    for i = 1, n do
      local who = actor(stage, side, i, false)
      local st = rig(tl, who)
      local dx, dy = 0, 0
      if stage and stage.CentreDelta then dx, dy = stage:CentreDelta(side, i) end
      dx, dy = dx or 0, dy or 0
      local phase = i * 1.7 + (side == "foe" and 0.9 or 0)
      tl:Over(at, dur, "linear", label .. "_" .. side .. i, function(v)
        local k = math.sin(math.pi * v)
        local j = math.sin(v * 46 + phase) * 7 * k
        st.x, st.y = dx * 0.32 * k + j, dy * 0.32 * k + math.cos(v * 39 + phase) * 5 * k
        st.r = 0.12 * math.sin(v * 31 + phase) * k
        st.dirty = true
        if v >= 1 then st.x, st.y, st.r = 0, 0, 0 end
      end)
      if not dead[side .. ":" .. i] and #(opts.victims or {}) > 0 then
        -- the survivor: the engine kept it, and it shows
        tl:Over(at + dur, 0.5, "quadOut", label .. "_kept_" .. side .. i, function(v)
          local k = math.sin(math.pi * v)
          st.s = 1 + 0.12 * k; st.dirty = true
          who:Glow(1, 0.85, 0.35, 0.95 * k)
          if v >= 1 then st.s = 1; who:Glow(1, 0.85, 0.35, 0) end
        end)
      end
    end
  end
end
--[[ A MINION BECOMES THE HERO (Lord Jaraxxus, docs/55): having landed, it
     is pulled up off the table into its hero's frame -- shrinking to the
     portrait's size and fading into the fire -- and at the peak of the burst
     (`swap`, after `dur`) the hero's portrait, health, weapon and power are
     swapped for the new ones under it, and pop. The board redraw at the end
     of the presentation then finds them already there. ]]
function Cho.MOTION.heroTakeover(tl, stage, at, s, opts, label)
  local dur = s.dur or 0.42
  tl:Over(at, dur, "cubicIn", label, function(v) call(stage, "Ascend", v, opts) end)
  tl:At(at + dur, label .. "_swap", function()
    call(stage, "Ascend", 1, opts, true)
    call(stage, "SwapHero", opts.mine == false and "foe" or "self")
  end)
end

--[[ A STOLEN MINION CROSSES THE TABLE (Mind Control, Sylvanas, Shadow
     Madness): from where it stood to the slot it now has, lifted as it goes,
     at the end of a tether from whoever took it. `opts.fromSide/fromIndex`
     is where it was, `side/index` where it is now (Director:PlanEffects). ]]
function Cho.MOTION.glide(tl, stage, at, s, opts, label)
  if not (opts.fromSide and opts.fromIndex) then return end
  local who = actor(stage, opts.fromSide, opts.fromIndex, false, opts.instanceId)
  local st = rig(tl, who)
  local dx, dy
  if stage and stage.GlideDelta then dx, dy = stage:GlideDelta(opts.fromSide, opts.fromIndex, opts.side, opts.index) end
  if not dx then return end
  local dur = s.dur or Cho.SIGNATURE.GLIDE_TIME
  tl:At(at, label .. "_raise", function() who:Raise(true) end)
  tl:Over(at, dur, "cubicInOut", label, function(v)
    st.x, st.y = dx * v, dy * v
    st.s = 1 + 0.12 * math.sin(math.pi * v); st.dirty = true
    who:Glow(0.6, 0.3, 0.9, 0.8 * math.sin(math.pi * v))
  end)
  tl:At(at + dur, label .. "_settle", function()
    who:Raise(false)
    call(stage, "Settle", opts.fromSide, opts.fromIndex, opts.side, opts.index, opts.instanceId)
  end)
end

-- ============================================================ playing a card

--[[ THE OPPONENT'S CARD, HELD UP TO BE READ.

     Hearthstone shows the card the enemy just played face up and large at the
     side of the board before anything happens, so you know what hit you. The
     card used to rise and burn away in a third of a second -- something
     happened, and there was no reading what. `opts.hold` (Director.
     FOE_CARD_HOLD) is how long it stays up; the play itself starts after it.

     showcaseOf says where the card will sit (an offset from where it starts,
     and a scale) so the play's own tracks can start from there; holdUp is
     called AFTER those tracks are written, pushes them back by the hold and
     puts the move into the showcase in front of them. ]]
local function showcaseOf(stage, opts)
  if (opts.hold or 0) <= 0 then return 0, 0, 1 end
  local s = stage and stage.Showcase and stage:Showcase(opts.mine) or nil
  return s and s.x or 0, s and s.y or 0, s and s.scale or 1
end
local function holdUp(tl, stage, card, opts, sx, sy, sc)
  local hold = opts.hold or 0
  if hold <= 0 then return end
  tl:InsertGap(0, hold)
  tl:Over(0, 0.24, "cubicOut", "showcase", function(v)
    card:Alpha(1)
    card:Pos(sx * v, sy * v)
    card:Scale(1 + (sc - 1) * v)
  end)
  tl:At(0.02, "showcase_sound", function() call(stage, "Sound", "card_deal") end)
end

--[[ Play a minion from hand to a board slot.

     Beats: lift -> arc -> board makes room -> land (overshoot) -> impact ->
     glow. The board shove STARTS BEFORE the card lands, which is what sells the
     minion pushing its neighbours apart rather than teleporting between them. ]]
function Cho.PlayMinion(stage, opts)
  local card  = H(stage, "Card", opts.cardIndex or 1)
  local board = H(stage, "Board")
  local slot  = opts.slot or 1
  local from  = opts.from or { x = 0, y = -200 }
  local to    = opts.to   or { x = 0, y = 0 }
  if stage and stage.PlayDestination then
    -- (a minion that becomes the hero lands in a gap made for it: docs/55)
    local destination = stage:PlayDestination(slot, opts.mine, opts.becomesHero)
    if destination then from = { x = 0, y = 0 }; to = destination end
  end
  -- held up to be read first (the opponent's card): the arc starts from there
  local sx, sy, sc = showcaseOf(stage, opts)
  local held = (opts.hold or 0) > 0
  if held then from = { x = from.x + sx, y = from.y + sy } end

  local tl = Timeline.New("PlayMinion")
  local F = Cho.FEEL
  local B = Cho.PlayBeats()
  local C = rig(tl, card)
  local legendary = opts.legendary or opts.rarity == "LEGENDARY"
  local heavy = opts.heavy or legendary or (opts.cost or 0) >= 7
  local cost = opts.cost or (opts.heavy and 8 or nil)
  local hover = legendary and F.PLAY_LEGENDARY_HOVER or F.PLAY_HOVER_SCALE
  local squash = legendary and F.PLAY_LEGENDARY_SQUASH or F.PLAY_SQUASH
  local morph = stage and stage.MorphMinion
  C.x, C.y = from.x, from.y

  -- 1. ANTICIPATION: picked up out of the hand and growing as it travels,
  --    so it is LARGE over the board -- it is about to come down. A card
  --    already held up large shrinks to its in-flight size instead.
  if held then
    C.s = sc
    tl:Over(0, B.flyEnd, "cubicInOut", "lift", function(v)
      C.s = sc + (hover - sc) * v; C.dirty = true
      card:Alpha(1)
    end)
  else
    tl:Over(0, F.PLAY_LIFT_TIME, "cubicOut", "lift", function(v)
      C.s = lerp(1, F.PLAY_LIFT_SCALE, v); C.dirty = true
      card:Alpha(1)
    end)
    tl:Over(F.PLAY_LIFT_TIME, B.flyEnd - F.PLAY_LIFT_TIME, "sineInOut", "grow", function(v)
      C.s = lerp(F.PLAY_LIFT_SCALE, hover, v); C.dirty = true
    end)
  end

  -- 2. THE FLIGHT: out of the hand fast, easing in over the slot, leaning
  --    into its direction of travel (the lean is greatest mid-flight and
  --    gone by the time it arrives). A straight lerp is the single most
  --    common reason card games feel cheap.
  local lean = opts.tilt or F.PLAY_TILT
  local dir = (to.x - from.x) >= 0 and -1 or 1     -- WoW turns positive = anticlockwise
  if math.abs(to.x - from.x) < 1 then dir = 0 end
  tl:Over(F.PLAY_FLY_START, F.PLAY_FLY_TIME, "cubicInOut", "arc", function(v)
    C.x, C.y = lerp(from.x, to.x, v), lerp(from.y, to.y, v); C.dirty = true
  end)
  tl:Over(F.PLAY_FLY_START, F.PLAY_FLY_TIME, "linear", "arc_rot", function(v)
    C.r = dir * lean * math.sin(math.pi * v); C.dirty = true
  end)

  -- 3. neighbours make room, finished BEFORE it lands: the minion lands in a
  --    gap, it does not shove its way into one.
  local shoveAt = math.max(0, B.land - F.PLAY_SHOVE_LEAD - F.PLAY_SHOVE_TIME)
  tl:Over(shoveAt, F.PLAY_SHOVE_TIME, "cubicOut", "board_shove", function(v)
    board:Shove(slot, v, opts.mine, opts.becomesHero)
  end)

  -- 4. it hangs over its slot for a beat (rising a hair)...
  tl:Over(B.flyEnd, F.PLAY_HANG_TIME, "sineInOut", "hang", function(v)
    C.s = hover * (1 + 0.03 * math.sin(math.pi * v)); C.dirty = true
  end)

  -- 5. ...and SLAMS down: a fast, accelerating drop to table size, turning
  --    from the card into the minion as it falls.
  tl:Over(B.slam, F.PLAY_SLAM_TIME, "cubicIn", "land", function(v)
    local s = lerp(hover, 1, v)
    C.s, C.r = s, 0; C.dirty = true
    if morph then stage:MorphMinion(v, slot, opts.mine, opts.instanceId, s, s) end
  end)

  -- 6. IMPACT: dust ring and a table thump scaled by its cost -- a 1-drop
  --    taps, an 8-drop thuds -- a frame BEFORE the sound.
  tl:At(B.land, "impact", function()
    if stage and stage.LandingImpact then stage:LandingImpact(cost, legendary)
    else call(stage, "Particles", "summon_dust", to.x, to.y, 12) end
    -- only the numbers up to `uptoSeq`: a Snipe's damage waits for the Snipe
    call(stage,"Impact", opts.uptoSeq)
    H(stage, "Screen"):Shake(Cho.ThumpFor(cost, legendary))
  end)
  tl:At(B.land + 0.02, "impact_sound", function()
    call(stage, "Sound", heavy and "summon_heavy" or "summon")
  end)
  -- the squash: flattened by the landing, a stretch back, settled
  tl:Over(B.land, F.PLAY_SQUASH_TIME, "linear", "squash", function(v)
    local q = Cho.Squash(v) * squash
    if morph then stage:MorphMinion(1, slot, opts.mine, opts.instanceId, 1 + q * 0.6, 1 - q) end
  end)

  -- 7. keyword glow, if the minion arrives with something worth announcing
  if opts.glow then
    tl:Over(B.land + 0.02, 0.30, "quadOut", "glow", function(v)
      local c = opts.glow
      card:Glow(c[1], c[2], c[3], v * (c[4] or 0.8))
    end)
  end

  -- 8. battlecry gets its own beat AFTER the landing, so cause reads before
  --    effect. A battlecry that fires during the arc looks like a bug.
  if opts.battlecry then
    tl:At(B.land + 0.10, "battlecry", function() call(stage, "Sound", "battlecry") end)
  end

  -- 9. a signature landing (Ragnaros's fire, Deathwing's darkness): docs/55
  local sig = ns.Signature and ns.Signature.For(opts.cardId, "play")
  if sig then Cho.RunSteps(tl, stage, sig.play, B.land, opts, nil, "sig") end

  holdUp(tl, stage, card, opts, sx, sy, sc)
  return tl
end

--- Cast a spell: card rises, burns away, effect lands on the target.
function Cho.HeroPower(stage, opts)
  local tl = Timeline.New("HeroPower")
  local sig = ns.Signature and ns.Signature.For(opts.cardId, "power")
  if sig and stage and stage.Block then Cho.RunSteps(tl, stage, sig.power, 0, opts, nil, "sig") end
  tl:At(0, "power", function()
    if stage and stage.PowerSound then stage:PowerSound(opts.mine) else call(stage,"Sound","spell_cast") end
    -- The power's own effect (Fireblast's flame, Lesser Heal's bloom) when the
    -- stage can draw one; otherwise the generic bolt.
    if sig and stage and stage.Block then
      -- its signature (Armor Up!'s shield) is drawn by the steps above
    elseif stage and stage.SpellEffect then
      local o = {}; for k, v in pairs(opts) do o[k] = v end; o.power = true
      stage:SpellEffect(o)
    else
      call(stage, "Projectile", opts.mine, opts.targetSide, opts.targetIndex, opts.targetIsHero, opts.targeted, true)
    end
  end)
  tl:At(0.32,"impact",function() call(stage,"Impact", opts.uptoSeq) end)
  if opts.targeted and opts.targetDied and not opts.targetIsHero then
    local F = Cho.FEEL
    deathBeat(tl, stage, actor(stage, opts.targetSide or "foe", opts.targetIndex or 1, false),
      0.32 + F.JOLT_HOLD + F.DEATH_DELAY, "target_death", false)
  end
  return tl
end

--[[ CASTING A SPELL. Your card rises to the casting point beside the table and
     is shown there for a beat; the opponent's has already been held up to be
     read. Then it DISSOLVES TOWARD ITS TARGET -- a flick of the card, shrinking
     and burning gold as it goes -- and the spell's own effect (Client/FX/
     SpellFX.lua) leaves partway through, so cause and effect overlap.

     stage:SpellAim(opts) -> { hx, hy, hs, tx, ty }: the casting point as an
     offset from the card and a scale, and the target as an offset from the
     casting point. A stage that cannot say gets a plain rise and burn. ]]
function Cho.PlaySpell(stage, opts)
  local card = H(stage, "Card", opts.cardIndex or 1)
  local tl = Timeline.New("PlaySpell")
  local F = Cho.FEEL
  local B = Cho.SpellBeats(opts)
  local sx, sy, sc = showcaseOf(stage, opts)
  local held = (opts.hold or 0) > 0
  local aim = stage and stage.SpellAim and stage:SpellAim(opts) or nil
  -- where it is cast from: the casting point, or (held up already) where it is
  local hx, hy, hs = sx, sy + (opts.mine == false and -60 or 60) / sc, sc + 0.25
  if aim and not held then hx, hy, hs = aim.hx, aim.hy, aim.hs end
  if held then hx, hy, hs = sx, sy, sc end
  local tx, ty = aim and aim.tx or 0, aim and aim.ty or 0
  local C = rig(tl, card)
  C.x, C.y, C.s = sx, sy, sc
  -- the OPENING is over: the card is up and has been read (an interrupting
  -- Secret -- Counterspell, Spellbender -- cuts in here, Director.InterruptPoint)
  tl:At(math.max(0, B.flick - 0.001), "shown", function() end)

  tl:Over(0, math.max(0.04, B.rise), "cubicOut", "rise", function(v)
    C.x, C.y = lerp(sx, hx, v), lerp(sy, hy, v)
    -- a held card swells a touch as it goes off; a rising one grows to size
    C.s = held and sc * (1 + 0.05 * math.sin(math.pi * v)) or lerp(sc, hs, v)
    C.dirty = true
    card:Alpha(1)
  end)
  --[[ COUNTERED: the card that was shown fizzles where it is -- greys,
       shrinks and breaks -- and nothing leaves it. Counterspell's own card is
       up beside its hero by then (Cho.SecretReveal), so cause reads before
       effect. ]]
  if opts.countered then
    tl:At(B.flick, "fizzle", function()
      card:Burst("shatter")
      card:Desaturate(true)
      call(stage, "Sound", "minion_death")
    end)
    tl:Over(B.flick, 0.36, "quadIn", "fizzle_out", function(v)
      card:Alpha(1 - v)
      C.k = 1 - 0.4 * v; C.dx = math.sin(v * math.pi * 7) * 3 * (1 - v); C.dirty = true
      card:Glow(0.55, 0.55, 0.65, 0.8 * (1 - v))
    end)
    holdUp(tl, stage, card, opts, sx, sy, sc)
    return tl
  end
  -- it dissolves TOWARD its target, accelerating, burning gold as it goes
  --[[ ...and, where the stage can draw it, BURNS AWAY from the bottom up
       (card_dissolve_edge, docs/55): the card fades under its burning edge
       over SPELL_DISSOLVE_TIME instead of simply going transparent. ]]
  local burning = stage and stage.Dissolve ~= nil
  local fadeT = burning and F.SPELL_DISSOLVE_TIME or F.SPELL_FLICK_TIME
  if burning then tl:At(B.flick, "dissolve", function() stage:Dissolve(opts.mine, fadeT) end) end
  tl:Over(B.flick, F.SPELL_FLICK_TIME, "quadIn", "burn", function(v)
    C.x, C.y = hx + tx * F.SPELL_FLICK_REACH * v, hy + ty * F.SPELL_FLICK_REACH * v
    C.k = 1 - 0.45 * v; C.dirty = true
    if not burning then card:Alpha(1 - v) end
    card:Glow(1, 0.85, 0.35, 0.6 + 0.4 * math.sin(math.pi * math.min(1, v * 1.5)))
  end)
  if burning then
    tl:Over(B.flick, fadeT, "quadIn", "burn_away", function(v) card:Alpha(1 - v) end)
  end
  -- Each spell's own effect (Client/FX/SpellFX.lua) where the stage draws
  -- them; a stage without SpellEffect keeps the generic bolt and puff. A
  -- spell with a SIGNATURE (Client/FX/Signature.lua) runs its recipe instead.
  local drawn = stage and stage.SpellEffect ~= nil
  local sig = ns.Signature and ns.Signature.For(opts.cardId, "spell")
  if sig and not (stage and stage.Block) then sig = nil end
  tl:At(B.launch, "projectile", function()
    if sig then return end
    if drawn then stage:SpellEffect(opts)
    elseif opts.targeted then
      call(stage, "Projectile", opts.mine, opts.targetSide, opts.targetIndex, opts.targetIsHero, true)
    end
  end)
  if sig then Cho.RunSteps(tl, stage, sig.spell, B.launch, opts, nil, "sig") end
  tl:At(B.launch + 0.08, "cast_sound", function() call(stage, "Sound", "spell_cast") end)
  -- the effect lands while the card is still dissolving: overlap, not sequence
  tl:At(B.effect, "effect", function()
    if not opts.targeted then
      call(stage,"Impact", opts.uptoSeq)
      if not drawn then call(stage, "Particles", opts.effect or "arcane", opts.tx or 0, opts.ty or 0, 20) end
    end
    if opts.heavy then H(stage, "Screen"):Shake(2) end
  end)
  -- a targeted spell's numbers land with its projectile (the board knocks
  -- whatever was hit back and holds it there for the hit-stop: ShowHit)
  -- (a signature's heavy blow -- Fireball, Pyroblast -- holds it longer)
  local hold = (sig and B.hitstop) or F.JOLT_HOLD
  if opts.targeted then tl:At(B.damage,"damage",function()
    if sig and B.hitstop then call(stage, "HoldNextJolt", B.hitstop) end
    call(stage,"Impact", opts.uptoSeq)
  end) end
  --[[ A minion the spell killed breaks where it stands once the blow has
       landed and held (docs/53) -- not simply gone at the next redraw. ]]
  if opts.targeted and opts.targetDied and not opts.targetIsHero then
    deathBeat(tl, stage, actor(stage, opts.targetSide or "foe", opts.targetIndex or 1, false),
      B.damage + hold + F.DEATH_DELAY, "target_death", sig and sig.impact and sig.impact > 0.4 or false)
  end
  if opts.heavy then
    tl:Over(B.effect, 0.24, "quadOut", "vignette", function(v)
      H(stage, "Screen"):Vignette(0.35 * (1 - v))
    end)
  end
  holdUp(tl, stage, card, opts, sx, sy, sc)
  return tl
end

--[[ WHO A BEAT IS ABOUT.

     `stage:Card(i)` indexes the HAND. A minion needs a side as well as an
     index, because "board minion 1" is a different widget depending on whose
     board it is -- and the attack sequence used Card() for both, so an enemy
     attack animated one of YOUR minions, or, with an empty board, one of your
     hand cards. Heroes have their own handle and no index at all. ]]
function actor(stage, side, index, isHero, instanceId)
  if isHero then return H(stage, "Hero", side or "foe") end
  -- `instanceId`, when known: the stage refuses a widget that is now
  -- someone else (a board already redrawn under an end-of-turn beat)
  if side then return H(stage, "Minion", side, index or 1, instanceId) end
  return H(stage, "Card", index or 1)
end

--[[ A THING DYING.

     Hearthstone does not fade a dead minion out, it breaks it: the portrait
     bursts, the board shakes, and the pieces are gone before you have finished
     reading them. A fade reads as a rendering glitch -- something disappearing
     for no reason -- which is exactly what a minion quietly vanishing at 30%
     alpha looked like.

     Added to `tl` at `at` so a death can overlap the recoil it caused rather
     than queueing behind it.

     THE BEATS (docs/53): a short white flash and shudder where it was struck;
     then it goes GREY, sinks into the table, shrinks and fades -- breaking
     away in a puff of dust -- while its shards fly. `st` is the actor's rig,
     so the death lays its sink and shrink on top of whatever the blow was
     doing to it (a minion knocked back breaks where it was knocked to). ]]
function deathBeat(tl, stage, who, at, label, heavy, st)
  local F = Cho.FEEL
  local u = stage and stage.PixelScale and stage:PixelScale() or 1
  st = st or rig(tl, who)
  local breakAt = at + F.DEATH_FLASH_TIME
  tl:At(at, label .. "_burst", function()
    who:Burst("shatter")
    call(stage, "Particles", "shatter", 0, 0, heavy and 26 or 16)
    H(stage, "Screen"):Shake(heavy and F.DEATH_SHAKE * 2 or F.DEATH_SHAKE)
  end)
  tl:Over(at, F.DEATH_FLASH_TIME, "quadOut", label .. "_flash", function(v)
    who:Glow(1, 0.95, 0.85, 0.9 * (1 - v))
    st.dx = math.sin(v * math.pi * 6) * F.DEATH_SHUDDER * u * (1 - v); st.dirty = true
  end)
  tl:At(at + F.DEATH_FLASH_TIME * 0.5, label .. "_grey", function() who:Desaturate(true) end)
  tl:Over(breakAt, F.DEATH_BREAK_TIME, "quadIn", label, function(v)
    st.k = lerp(1, F.DEATH_SHRINK, v)
    st.dy = -F.DEATH_DROP * u * v
    st.dirty = true
    who:Alpha(1 - v)
  end)
  tl:At(breakAt + F.DEATH_BREAK_TIME * 0.3, label .. "_dust", function()
    who:Puff(F.DEATH_DUST * (heavy and 1.3 or 1))
  end)
  tl:At(at + 0.04, label .. "_sound", function()
    call(stage, "Sound", "minion_death")
  end)
end

--[[ A MINION'S TRIGGER FIRED. It swells and glows gold for a moment and
     plays its trigger recording (stage:TriggerSound), so a Knife Juggler's
     knife or Ragnaros's shot visibly comes FROM that minion. `at` staggers
     several triggers after the action that set them off. ]]
function Cho.AbilityEffect(stage, opts)
  -- Capture coordinates now, before Impact redraws and reuses board widgets.
  local point = stage and stage.EffectPoint and stage:EffectPoint(opts)
  local tl = Timeline.New("AbilityEffect")
  local at = opts.at or 0.48
  --[[ A SIGNATURE HIT (docs/55): the card that dealt this beat (or the
       recipe that owns it, Signature.Shape) draws it -- a missile from the
       caster, a knife from the Juggler, a fireball from Ragnaros -- in place
       of the generic burst. Past MAX_HITS a beat is `merged`: its number
       still lands, it only flashes. ]]
  local Sig = ns.Signature
  local hits = not opts.merged and stage and stage.Block and Sig and Sig.HitFor(opts) or nil
  if hits then
    local from = opts.from and stage.EffectPoint and stage:EffectPoint(opts.from) or nil
    Cho.RunSteps(tl, stage, hits, at, opts,
      { point = point, from = from, isHero = opts.isHero, side = opts.side, heal = opts.kind == "heal" }, "hit")
  end
  local rattle = opts.kind == "deathrattle" and stage and stage.Block and Sig and Sig.For(opts.cardId, "deathrattle")
  if rattle then Cho.RunSteps(tl, stage, rattle.deathrattle, at, Cho.OwnedBy(opts), { point = point }, "rattle") end
  -- a minion taken across the table glides to its new seat
  if opts.kind == "steal" and opts.fromSide then
    local glideAt = math.max(0, at - Cho.SIGNATURE.GLIDE_TIME)
    Cho.MOTION.glide(tl, stage, glideAt, {}, opts, "steal_glide")
    if stage and stage.Block then
      tl:At(glideAt, "steal_tether", function()
        call(stage, "Block", "tether", { from = "taker", to = "point", school = "shadow",
          toSide = opts.fromSide, toIndex = opts.fromIndex, dur = Cho.SIGNATURE.GLIDE_TIME + 0.2 },
          opts, { point = point, from = opts.from and stage.EffectPoint and stage:EffectPoint(opts.from) or nil })
      end)
    end
  end
  tl:At(at, "ability", function()
    if point and not opts.absorbed and not hits then call(stage, "AbilityBurst", point, opts.kind, opts) end
    if opts.kind == "deathrattle" then
      call(stage, "Sound", "minion_death")
      call(stage, "TriggerSound", opts.cardId)
    elseif opts.kind == "battlecry" then call(stage, "Sound", "battlecry")
    -- the cheap beats (Director:PlanEffects): an existing sound where one fits
    elseif opts.kind == "destroy" then call(stage, "Sound", "minion_death")
    elseif opts.kind == "bounce" or opts.kind == "discard" or opts.kind == "card" then
      call(stage, "Sound", "card_deal")
    end
    --[[ a discarded card is shown -- the card itself, face up for both
         players -- leaving its hand and burning; a hero or a hero power is
         never drawn as a card (docs/55) ]]
    if opts.kind == "discard" and Cho.IsCardId(opts.cardId) then call(stage, "Discarded", opts.side, opts.cardId, opts.discardedId) end
    --[[ a minion summoned by this beat appears HERE, at its final seat, out
         of its own puff -- one per minion the engine summoned (docs/55) ]]
    if opts.kind == "summon" then call(stage, "Summoned", opts) end
    -- `onlySeq`: a beat re-timed out of the engine's order shows only its own number
    call(stage, "Impact", opts.uptoSeq, nil, opts.onlySeq)
  end)
  -- the discarded card's flight, hold and burn are part of the beat: the
  -- presentation holds until it has burned away, and nothing is left up
  if opts.kind == "discard" and Cho.IsCardId(opts.cardId) then
    local F = Cho.FEEL
    tl:At(at + F.DISCARD_FLY + F.DISCARD_HOLD + F.DISCARD_FADE + 0.02, "discard_done", function() end)
  end
  --[[ What this beat killed (an area spell's victim, a Vaporized minion)
       breaks on it, after its number has landed and held (docs/53) --
       unless a signature shows the death itself (Twisting Nether's vortex). ]]
  if opts.died and not opts.isHero and opts.side and not opts.absorbed then
    local F = Cho.FEEL
    local at = (opts.at or 0.48) + (opts.kind == "destroy" and 0 or F.JOLT_HOLD) + F.DEATH_DELAY
    deathBeat(tl, stage, actor(stage, opts.side, opts.index or 1, false, opts.instanceId), at, "effect_death", false)
  end
  return tl
end

--[[ A SECRET IS REVEALED (Director:PlanSecrets).

     The gem above its owner's hero pops, the Secret's card comes up face up
     and large beside that hero for both players, and it stays long enough to
     be read -- its effect lands at Director.REVEAL_EFFECT_AT while it is still
     there -- then it fades. `at` places it in the action; the card handle is
     taken WHEN the reveal starts, not when the timeline is built, so two
     Secrets revealed in one action each get the card while it is theirs. ]]
function Cho.SecretReveal(stage, opts)
  local tl = Timeline.New("SecretReveal")
  local at = opts.at or 0
  local dur = opts.duration or 1.5
  local card = NULLH
  tl:At(at, "secret_reveal", function()
    call(stage, "PopSecret", opts.side, opts.cardId)
    card = H(stage, "SecretCard", opts.side, opts.cardId)
    call(stage, "Sound", "secret_reveal")
    H(stage, "Screen"):Shake(1.5)
  end)
  tl:Over(at, 0.28, "backOut", "reveal_grow", function(v)
    card:Scale(0.3 + 0.7 * v)
    card:Alpha(math.min(1, v * 2.5))
  end)
  tl:Over(at, 0.6, "quadOut", "reveal_flash", function(v)
    card:Glow(0.8, 0.45, 1, 0.95 * (1 - v))
  end)
  tl:Over(at + dur - 0.32, 0.32, "quadIn", "reveal_fade", function(v)
    card:Alpha(1 - v)
    card:Scale(1 - 0.08 * v)
  end)
  tl:At(at + dur, "reveal_done", function() call(stage, "EndSecretCard", opts.side, opts.cardId) end)
  return tl
end

function Cho.MinionTrigger(stage, opts)
  local who = actor(stage, opts.side or "self", opts.index or 1, false, opts.instanceId)
  local at = opts.at or 0.3
  local tl = Timeline.New("MinionTrigger")
  -- a signature trigger (Doomsayer's omen, Geddon's ring of fire): docs/55
  local sig = stage and stage.Block and ns.Signature and ns.Signature.For(opts.cardId, "trigger")
  if sig then
    -- "self" is the triggering minion, wherever it stands (or stood)
    local here = stage.EffectPoint and stage:EffectPoint(opts) or nil
    -- its "caster" and "deck" are its OWNER's, whichever side that is (docs/55)
    Cho.RunSteps(tl, stage, sig.trigger, at, Cho.OwnedBy(opts), { self = here }, "sig")
  end
  tl:At(at, "trigger", function()
    call(stage, "TriggerSound", opts.cardId)
    who:Burst("hit_spark")
  end)
  tl:Over(at, 0.32, "quadOut", "pulse", function(v)
    local swell = math.sin(math.pi * v)
    who:Scale(1 + 0.12 * swell)
    who:Glow(1, 0.82, 0.3, 0.9 * swell)
  end)
  return tl
end

--[[ A HERO IS DESTROYED.

     Hearthstone does not fade the losing hero: the portrait cracks, glows from
     inside while the cracks spread, then bursts into pieces with a heavy
     boom -- and only then does Victory or Defeat appear. Played by the board
     for ANY cause of death (a swing, Fireball, fatigue), which is why it is
     not part of Attack. ~1.4s; the board holds the result banner until it ends.

     stage:Hero(side) -> handle with :Crack(amount 0..1) :Shatter() :Flash() ]]
function Cho.HeroDeath(stage, opts)
  local side = opts and opts.side or "foe"
  local hero = H(stage, "Hero", side)
  local tl = Timeline.New("HeroDeath")
  tl:At(0, "crack", function()
    hero:Crack(0.3)
    call(stage, "Sound", "hero_crack")
    H(stage, "Screen"):Shake(2)
  end)
  tl:At(0.08, "voice", function() call(stage, "ActorSound", "death", side, nil, true) end)
  tl:Over(0.05, 0.85, "quadIn", "cracking", function(v)
    hero:Crack(0.3 + 0.7 * v)
    hero:Flash(1, 0.75, 0.3, 0.2 + 0.6 * v)
    if v > 0.5 then H(stage, "Screen"):Shake(1 + 3 * v) end
  end)
  tl:At(0.9, "shatter", function()
    hero:Shatter()
    hero:Flash(1, 0.8, 0.4, 0)
    call(stage, "Sound", "hero_shatter")
    call(stage, "Sound", "big_hit")
    hero:Burst("shatter")
    H(stage, "Screen"):Shake(9)
  end)
  tl:Over(0.9, 0.5, "quadOut", "flash", function(v)
    H(stage, "Screen"):Vignette(0.4 * (1 - v))
  end)
  return tl
end

--[[ Attack: wind up, lunge, impact, recoil -- and then whatever died.

     opts:
       attackerSide/attackerIndex   "self" or "foe", plus the board slot
       defenderSide/defenderIndex   same for what is being hit
       defenderIsHero               a hero has a handle and no index
       attackerDied / defenderDied  drive the death beats

     The sides are the whole point. Without them every attack in the game --
     including every one the practice opponent made -- animated a widget on
     YOUR side of the table, which is why an enemy swing looked like nothing at
     all happening while your health silently dropped. ]]
function Cho.Attack(stage, opts)
  local a = actor(stage, opts.attackerSide, opts.attackerIndex, opts.attackerIsHero)
  local d = actor(stage, opts.defenderSide, opts.defenderIndex, opts.defenderIsHero)
  local tl = Timeline.New("Attack")
  tl:At(0,"attack_voice",function()
    call(stage,"ActorSound","attack",opts.attackerSide,opts.attackerIndex,opts.attackerIsHero)
  end)
  --[[ THE LUNGE GOES AT THE THING IT IS HITTING.

       This used to be a fixed offset straight up or down, so a minion attacking
       across the board lunged at empty table and one going face stopped short
       of the hero. The stage is asked for the real distance -- it is the only
       thing that knows where the widgets are -- and the fixed offset stays as
       the fallback for a stage that cannot answer, which is what the mock in
       tests/test_fx.lua is.

       It travels most of the way rather than all of it: an attacker that lands
       exactly on its target covers the thing it is meant to be hitting, and the
       hit reads better as a meeting than as an overlap. ]]
  local dx, dy = opts.dx or 0, opts.dy or 120
  local full = false
  if stage and stage.Delta then
    local rdx, rdy = stage:Delta(opts.attackerSide, opts.attackerIndex,
                                 opts.defenderSide, opts.defenderIndex,
                                 opts.defenderIsHero, opts.attackerIsHero)
    if rdx then dx, dy, full = rdx, rdy, true end
  end
  local F = Cho.FEEL
  local B = Cho.AttackBeats(opts)
  local u = stage and stage.PixelScale and stage:PixelScale() or 1
  -- `dx, dy` is the whole way to the target; the fixed fallback already
  -- stops short of it, as the real distance times the reach does
  local reach = full and F.ATTACK_REACH or 1
  local len = math.max(1, math.sqrt(dx * dx + dy * dy))
  local ux, uy = dx / len, dy / len             -- the direction of the blow
  local bow = (dx >= 0 and 1 or -1) * F.ATTACK_ARC * len
  local nx, ny = -uy * bow, ux * bow            -- the lunge's sideways bow
  local A = rig(tl, a)
  local D = rig(tl, d)
  local lift = F.ATTACK_LIFT_SCALE

  --[[ 1. ANTICIPATION: the attacker rises off the table (it grows, and is
       drawn above everything it will pass over)... ]]
  tl:At(0, "raise", function() a:Raise(true) end)
  -- committed to the swing: a PRE_ATTACK Secret catches it here (docs/55)
  tl:At(math.max(0, B.commit - 0.001), "committed", function() end)
  tl:Over(0, F.ATTACK_LIFT_TIME, "cubicOut", "anticipation", function(v)
    A.s = lerp(1, lift, v); A.dirty = true
  end)
  -- ...and draws back away from its target
  tl:Over(B.pullAt, F.ATTACK_PULLBACK_TIME, "quadOut", "windup", function(v)
    A.x, A.y = -dx * reach * F.ATTACK_PULLBACK * v, -dy * reach * F.ATTACK_PULLBACK * v
    A.dirty = true
  end)
  --[[ STOPPED BY A SECRET. The attacker wound up and never swung: it waits,
       drawn back, while the Secret is shown, then is destroyed (Vaporize, an
       Explosive Trap that killed it) or sent back to the hand (Freezing Trap)
       as the Secret's effect lands at `stopAt`. ]]
  if opts.cancelled then
    local stopAt = opts.stopAt or 0.3
    --[[ IT COMMITS FIRST (docs/55): the lunge starts toward its target and
         is caught part-way, held there while the Secret is shown -- not
         stopped before it ever moved. ]]
    local E = Timeline.easing
    local lungeEase = E and E[F.ATTACK_LUNGE_EASE] or function(v) return v end
    local from0 = -F.ATTACK_PULLBACK * reach
    local commitP = lerp(from0, reach, lungeEase(F.ATTACK_COMMIT))
    local cb = math.sin(math.pi * F.ATTACK_COMMIT)
    local px, py = dx * commitP + nx * cb, dy * commitP + ny * cb
    if stopAt > B.lungeAt then
      tl:Over(B.lungeAt, math.max(0.01, math.min(B.commit, stopAt) - B.lungeAt), "linear", "commit", function(v)
        local p = lerp(from0, reach, lungeEase(F.ATTACK_COMMIT * v))
        local b = math.sin(math.pi * F.ATTACK_COMMIT * v)
        A.x, A.y = dx * p + nx * b, dy * p + ny * b; A.dirty = true
      end)
    else
      px, py = -dx * reach * F.ATTACK_PULLBACK, -dy * reach * F.ATTACK_PULLBACK
    end
    if opts.attackerDied and not opts.attackerIsHero then
      tl:At(stopAt + 0.04, "attacker_voice", function()
        call(stage, "ActorSound", "death", opts.attackerSide, opts.attackerIndex, opts.attackerIsHero)
      end)
      deathBeat(tl, stage, a, stopAt, "attacker_death", false, A)
    elseif opts.attackerBounced then
      tl:At(stopAt, "bounce", function()
        a:Burst("impact"); call(stage, "Sound", "card_deal")
        -- Freezing Trap: it is caught in ice, which shatters as it goes home
        call(stage, "Block", "burst", { at = "slot", side = opts.attackerSide, index = opts.attackerIndex,
          dx = px / math.max(1, (stage.MinionWidth and stage:MinionWidth()) or 116), dy = py / math.max(1, (stage.MinionWidth and stage:MinionWidth()) or 116),
          layers = { { sheet = "freeze_form", size = 1.05, life = 0.12, rate = 2 }, { sheet = "frost_shatter", size = 1.1, delay = 0.2 } },
          sound = "fx_shatter", noShade = true }, opts)
      end)
      tl:Over(stopAt, 0.3, "quadIn", "bounce_out", function(v)
        A.x, A.y = px * (1 - v), py * (1 - v) - 60 * u * v * (opts.attackerSide == "foe" and -1 or 1)
        A.s = lerp(lift, 0.5, v); A.dirty = true
        a:Alpha(1 - v)
      end)
    else
      tl:Over(stopAt, 0.16, "quadOut", "stand_down", function(v)
        A.x, A.y, A.s = px * (1 - v), py * (1 - v), lerp(lift, 1, v); A.dirty = true
      end)
    end
    tl:At(stopAt + 0.32, "lower", function() a:Raise(false) end)
    return tl
  end

  --[[ 2. THE STRIKE: fast and accelerating, along a slight arc, leaning in. ]]
  local from = -F.ATTACK_PULLBACK * reach
  --[[ REDIRECTED (Misdirection, Noble Sacrifice): it commits toward the
       target it chose, then -- after the Secret -- swings to the new one. ]]
  local odx, ody
  if opts.firstSide and stage and stage.Delta then
    odx, ody = stage:Delta(opts.attackerSide, opts.attackerIndex, opts.firstSide, opts.firstIndex,
                           opts.firstIsHero, opts.attackerIsHero)
  end
  local c = F.ATTACK_COMMIT
  tl:Over(B.lungeAt, F.ATTACK_LUNGE_TIME, F.ATTACK_LUNGE_EASE, "lunge", function(v, raw)
    local p = lerp(from, reach, v)
    local b = math.sin(math.pi * v)
    local ex, ey = dx, dy
    if odx then
      local k = math.max(0, math.min(1, ((raw or v) - c) / (1 - c)))
      k = k * k * (3 - 2 * k)
      ex, ey = lerp(odx, dx, k), lerp(ody, dy, k)
    end
    A.x, A.y = ex * p + nx * b, ey * p + ny * b
    A.s = lerp(lift, lift * 0.96, v); A.dirty = true
  end)

  --[[ 3. IMPACT, then HIT-STOP: both freeze for a few frames -- longer for a
       bigger blow, longest for a killing one -- while what was hit flashes.
       The table shakes in proportion (not at all for 1 damage) and kicks
       along the blow. ]]
  local shake = Cho.ShakeFor(opts.damage or 3, opts.lethal)
  tl:At(B.impact, "impact", function()
    -- the attack recoils both combatants itself: no generic jolt on top
    call(stage,"Impact", opts.uptoSeq, true)
    call(stage, "Particles", "hit_spark", opts.tx or 0, opts.ty or 0, 10)
    if shake > 0 then
      H(stage, "Screen"):Shake(shake)
      call(stage, "Kick", ux, uy, shake * F.KICK_PER_SHAKE)
    end
    call(stage, "Sound", opts.lethal and "hit_lethal" or "hit")
    --[[ The DEFENDER flinches. A hit where only the attacker moves reads as the
         attacker having a seizure next to an indifferent target. ]]
    d:Burst("impact")
    -- the blow itself, drawn where it lands (impact_generic, or heavy): docs/55
    call(stage, "Strike", opts.defenderSide, opts.defenderIndex, opts.defenderIsHero, opts.damage or 3, ux, uy)
  end)
  tl:Over(B.impact, B.hitstop, "linear", "hitstop", function(v)
    if F.STRUCK_FLASH > 0 then d:Glow(1, 1, 1, F.STRUCK_FLASH * (1 - 0.5 * v)) end
  end)

  --[[ 4. RECOIL: what was hit is knocked away from the blow and springs back
       (a dying minion stays knocked back and breaks there)... ]]
  local knock = Cho.RecoilFor(opts.damage or 3) * u
  local dies = opts.defenderDied and not opts.defenderIsHero
  tl:Over(B.after, F.RECOIL_OUT_TIME, "quintOut", "recoil", function(v)
    D.x, D.y = ux * knock * v, uy * knock * v; D.dirty = true
    if v >= 1 then d:Glow(1, 1, 1, 0) end
  end)
  if not dies then
    tl:Over(B.after + F.RECOIL_OUT_TIME, F.RECOIL_BACK_TIME, { "springOut", 2.2, 6 }, "recoil_settle", function(v)
      D.x, D.y = ux * knock * (1 - v), uy * knock * (1 - v); D.dirty = true
    end)
  end
  --[[ 5. ...and the attacker SETTLES home, with a small overshoot. ]]
  tl:Over(B.after, F.ATTACK_RETURN_TIME, { "backOut", F.ATTACK_RETURN_OVERSHOOT }, "settle", function(v)
    A.x, A.y = dx * reach * (1 - v), dy * reach * (1 - v)
    A.s = lerp(lift * 0.96, 1, math.min(1, v)); A.dirty = true
  end)
  tl:At(B.after + F.ATTACK_RETURN_TIME, "lower", function() a:Raise(false) end)

  --[[ Deaths follow the hit-stop. The defender goes first even when both
       die, because the defender dying is the consequence of the hit and the
       attacker dying is the consequence of the trade. ]]
  -- A hero's death is its own sequence (HeroDeath, run by the board whatever
  -- killed it), so a lethal swing at the face ends on the impact.
  if dies then
    tl:At(B.deathAt + 0.04,"defender_voice",function() call(stage,"ActorSound","death",opts.defenderSide,opts.defenderIndex,opts.defenderIsHero) end)
    deathBeat(tl, stage, d, B.deathAt, "death", opts.defenderIsHero, D)
  end
  if opts.attackerDied and not opts.attackerIsHero then
    tl:At(B.deathAt + 0.10,"attacker_voice",function() call(stage,"ActorSound","death",opts.attackerSide,opts.attackerIndex,opts.attackerIsHero) end)
    deathBeat(tl, stage, a, B.deathAt + 0.06, "attacker_death", false, A)
  end
  return tl
end

-- ================================================== pack drop on a mob kill

--[[ THE ON-KILL PACK DROP.

     This one has a hard constraint the rest do not: it fires in the OPEN WORLD,
     while the player is fighting. It must be noticeable and then get out of the
     way. It must never take focus, never play over combat sounds loudly, and
     never cover the action bar or nameplates.

     So: a corner toast, a short flourish, ~2.5s total, no screen shake, no
     vignette, no click required. The pack is banked silently; opening it is a
     separate deliberate act at the player's choosing, which is what makes the
     opening a moment rather than an interruption. ]]
function Cho.PackDropToast(stage, opts)
  local tl = Timeline.New("PackDropToast")
  local t = H(stage, "Toast", "pack", opts)

  -- slide in from the edge with an overshoot: reads as "arrived", not "appeared"
  tl:Over(0, 0.28, "backOut", "slide_in", function(v)
    t:Pos(0, (1 - v) * 180)
    t:Alpha(v)
  end)
  tl:At(0.10, "drop_sound", function()
    -- deliberately a soft chime, not a fanfare: this fires mid-combat
    call(stage, "Sound", "pack_drop")
  end)
  -- a single sparkle pass over the pack icon
  tl:Over(0.28, 0.45, "quadInOut", "shimmer", function(v)
    t:Shimmer(v)
  end)
  -- the banked-pack counter ticks up, so the reward is legible at a glance
  tl:At(0.34, "counter", function() t:Count(opts.total or 1) end)

  -- hold long enough to be read mid-fight, then leave without being asked
  tl:Over(3.00, 0.45, "quadIn", "slide_out", function(v)
    t:Pos(0, v * 180)
    t:Alpha(1 - v)
  end)
  return tl
end

--[[ A set-trigger drop (kill yetis -> Yeti card) is louder than a pack, because
     it is rarer and tied to what the player just did. Still no screen shake. ]]
function Cho.SetCardDropToast(stage, opts)
  local tl = Timeline.New("SetCardDropToast")
  local t = H(stage, "Toast", "setcard", opts)
  tl:Over(0, 0.30, "backOut", "slide_in", function(v)
    t:Pos(0, (1 - v) * 180); t:Alpha(v)
  end)
  tl:At(0.12, "drop_sound", function() call(stage, "Sound", "setcard_drop") end)
  tl:At(0.32, "card_flourish", function()
    call(stage, "Particles", "card_motes", 0, 0, 10)
  end)
  if opts.golden then
    tl:At(0.40, "golden_flourish", function()
      call(stage, "Particles", "golden_sparkle", 0, 0, 18)
      call(stage, "Sound", "golden_drop")
    end)
  end
  tl:Over(3.60, 0.45, "quadIn", "slide_out", function(v)
    t:Pos(0, v * 180); t:Alpha(1 - v)
  end)
  return tl
end

-- ============================================================= pack opening

--[[ PACK OPENING -- the deliberate moment.

     Structure, matching Hearthstone's shape:
       1. the pack sits centre, breathing, waiting for a click
       2. crack: burst, and five cards fan out FACE DOWN
       3. the player flips them, individually or all at once
       4. each flip escalates the audio one step
       5. rarity drives the reveal burst; legendary gets the full payoff

     The anticipation is the important bit of feel, and in Hearthstone it is
     the PLAYER's: a face-down card glows in its rarity's colour (with its
     rarity's sound) while the pointer is over it, and never on its own. This
     used to pulse the best card three times as the pack landed, which read
     as a card flashing by itself. The hover glow lives with the screen
     (CollectionUI:LayoutPack); the pack's `tellIndex` is still where it
     points. ]]
function Cho.PackCrack(stage, opts)
  local tl = Timeline.New("PackCrack")
  local pack = H(stage, "Card", 0)          -- index 0 is the pack itself
  local n = opts.count or 5

  -- wind up: the pack pulls in slightly before bursting outward
  tl:Over(0, 0.14, "quadIn", "squash", function(v)
    pack:Scale(1 - 0.12 * v)
  end)
  tl:At(0.14, "crack", function()
    call(stage, "Sound", "pack_crack")
    call(stage, "Particles", "pack_burst", 0, 0, 40)
    H(stage, "Screen"):Shake(5)
  end)
  tl:Over(0.14, 0.18, "quadOut", "pack_vanish", function(v)
    pack:Scale(0.88 + 0.6 * v)
    pack:Alpha(1 - v)
  end)

  -- five cards fan out, staggered so they read as five objects not one blur
  for i = 1, n do
    local delay = 0.16 + (i - 1) * 0.055
    local spread = (i - (n + 1) / 2)
    tl:Over(delay, 0.34, "backOut", "deal_" .. i, function(v)
      local c = H(stage, "Card", i)
      c:Pos(spread * 130 * v, -10 * v)
      c:Rot(spread * 0.07 * v)
      c:Scale(0.6 + 0.4 * v)
      c:Alpha(v)
    end)
    tl:At(delay + 0.02, "deal_sound_" .. i, function()
      call(stage, "Sound", "card_deal", i)
    end)
  end

  return tl
end

--[[ One card flipping over. `step` is the reveal index 1..5 and drives the audio
     escalation; `rarity` drives the payoff. ]]
function Cho.CardReveal(stage, opts)
  local tl = Timeline.New("CardReveal")
  local c = H(stage, "Card", opts.cardIndex or 1)
  local rarity = opts.rarity or "COMMON"
  local step = opts.step or 1

  -- the flip: squash to zero width, swap the face, expand back
  tl:Over(0, 0.11, "quadIn", "flip_out", function(v) c:Scale(1 - v, 1) end)
  tl:At(0.11, "swap_face", function() c:Flip() end)
  tl:Over(0.11, 0.15, "backOut", "flip_in", function(v) c:Scale(v, 1) end)

  -- escalating pitch, faked as an ordered sound list indexed by reveal number
  tl:At(0.12, "reveal_sound", function() call(stage, "Sound", "card_reveal", step) end)

  local BURST = {
    FREE      = nil,
    COMMON    = nil,
    RARE      = { kind = "burst_blue",   shake = 2, hold = 0.35 },
    EPIC      = { kind = "burst_purple", shake = 4, hold = 0.50 },
    LEGENDARY = { kind = "burst_gold",   shake = 8, hold = 0.90 },
  }
  local b = BURST[rarity]
  if b then
    tl:At(0.24, "burst", function()
      call(stage, "Particles", b.kind, 0, 0, rarity == "LEGENDARY" and 60 or 25)
      H(stage, "Screen"):Shake(b.shake)
      -- a golden card has its own stinger (below) INSTEAD of the plain one
      if not opts.golden then call(stage, "Sound", "rarity_" .. string.lower(rarity)) end
    end)
    local g = (rarity == "LEGENDARY") and { 1, 0.75, 0.2 }
           or (rarity == "EPIC")      and { 0.7, 0.3, 1 }
           or { 0.3, 0.6, 1 }
    -- the card's own light flares and fades as it turns
    tl:Over(0.24, b.hold + 0.3, "quadOut", "rarity_glow", function(v)
      c:Glow(g[1], g[2], g[3], (1 - v) * 0.95)
    end)
    -- epic and legendary throw rays of light out from behind it
    if rarity ~= "RARE" then
      tl:Over(0.2, b.hold + 0.7, "linear", "rarity_rays", function(v)
        c:Rays(g[1], g[2], g[3], v, rarity == "LEGENDARY" and 1.35 or 1)
      end)
    end
  end

  -- LEGENDARY gets the full treatment: vignette, sustained shake, a beat of
  -- silence before the sound. The pause is what makes it land.
  if rarity == "LEGENDARY" then
    tl:Over(0.24, 0.70, "quadOut", "legendary_vignette", function(v)
      H(stage, "Screen"):Vignette(0.5 * (1 - v))
    end)
    if not opts.golden then
      tl:At(0.30, "legendary_fanfare", function() call(stage, "Sound", "legendary") end)
    end
  end

  -- golden cards animate regardless of rarity: they are the drop-only chase
  if opts.golden then
    tl:Over(0.24, 1.10, "linear", "golden_shine", function(v)
      c:Glow(1, 0.9, 0.4, (math.sin(v * math.pi * 4) * 0.5 + 0.5) * 0.7)
    end)
    -- Hearthstone's golden stinger is one per rarity.
    tl:At(0.26, "golden_sound", function()
      call(stage, "Sound", "golden_" .. string.lower(rarity))
    end)
  end
  return tl
end

-- ================================================================ crafting

function Cho.Craft(stage, opts)
  local tl = Timeline.New("Craft")
  local c = H(stage, "Card", opts.cardIndex or 1)
  tl:Over(0, 0.35, "quadInOut", "dust_gather", function(v)
    call(stage, "Particles", "dust_inflow", 0, 0, math.floor(30 * v))
    c:Glow(0.45, 0.8, 1, v * 0.9)
  end)
  tl:At(0.35, "forge", function()
    call(stage, "Sound", "craft")
    H(stage, "Screen"):Shake(3)
  end)
  tl:Over(0.35, 0.30, "backOut", "materialise", function(v) c:Scale(0.5 + 0.5 * v) end)
  tl:Over(0.45, 0.40, "quadOut", "settle", function(v) c:Glow(0.45, 0.8, 1, (1 - v) * 0.9) end)
  return tl
end

function Cho.Disenchant(stage, opts)
  local tl = Timeline.New("Disenchant")
  local c = H(stage, "Card", opts.cardIndex or 1)
  tl:Over(0, 0.22, "quadIn", "crack", function(v) c:Scale(1 - 0.1 * v) end)
  tl:At(0.22, "shatter", function()
    call(stage, "Particles", "shatter", 0, 0, 35)
    call(stage, "Sound", "disenchant")
  end)
  tl:Over(0.22, 0.30, "quadOut", "dissolve", function(v) c:Alpha(1 - v) end)
  tl:Over(0.30, 0.40, "quadOut", "dust_out", function(v)
    call(stage, "Particles", "dust_outflow", 0, 0, math.floor(25 * (1 - v)))
  end)
  return tl
end

-- ================================================================= the rope

--[[ Turn timer. The rope is a burn, not a bar -- it exists to raise pressure.
     Escalation is in three stages so the player feels the deadline arriving
     rather than reading a number. ]]
function Cho.Rope(stage, opts)
  local tl = Timeline.New("Rope")
  local dur = opts.seconds or ns.RULES.ROPE_SECONDS
  local rope = H(stage, "Toast", "rope", opts)
  tl:At(0, "rope_appear", function() call(stage, "Sound", "rope_start") end)
  tl:Over(0, dur, "linear", "burn", function(v)
    rope:Burn(v)
    if v > 0.66 then rope:Urgency(3)
    elseif v > 0.33 then rope:Urgency(2)
    else rope:Urgency(1) end
  end)
  tl:At(dur, "rope_end", function() call(stage, "Sound", "rope_end") end)
  return tl
end

return Cho
