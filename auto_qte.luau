--!nocheck
-- Auto-QTE for [UPD] Realistic Athletics (place 127100844198974)
-- Client-side timing automation for every timed event:
--   Track: 100 / 110 hurdles / 200 / 400, 4x100 relay
--   Field: Long jump, Triple jump, High jump, Javelin, Hammer, Shot put
--
-- How it works:
--   * Hooks ContextActionService binds (__namecall) and keeps each bound handler.
--   * Recovers the live event state table from the bound handler closure upvalues.
--   * Runs a Heartbeat loop aligned with each event's actual client scoring formulas
--     (verified on PlaceVersion 1260) and drives the game's own bound handlers
--     (Enum.UserInputState.Begin / End).
--
-- Controls:  RightShift = toggle ON/OFF
-- API (executor console):
--   AutoQTE.Enable() / AutoQTE.Disable() / AutoQTE.Toggle()
--   AutoQTE.Status() / AutoQTE.SetPrecisionWait(bool)

local g = getgenv()
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ContextActionService = game:GetService("ContextActionService")
local RS = game:GetService("ReplicatedStorage")
local LocalPlayer = Players.LocalPlayer

-- Tear down a previous load of this script (re-exec safe).
pcall(function()
  if g.__AutoQTE_conn then
    g.__AutoQTE_conn:Disconnect()
    g.__AutoQTE_conn = nil
  end
  if g.__AutoQTE_inputConn then
    g.__AutoQTE_inputConn:Disconnect()
    g.__AutoQTE_inputConn = nil
  end
  local pg = LocalPlayer:FindFirstChild("PlayerGui")
  local old = pg and pg:FindFirstChild("AutoQTE_UI")
  if old then old:Destroy() end
end)

local AQ = g.__AutoQTE or {}
AQ.enabled = (AQ.enabled ~= false)
if AQ.precisionWait == nil then
  AQ.precisionWait = true
end
AQ.event = nil
AQ.phase = nil
AQ.err = nil
AQ.errAt = 0
AQ.fired = 0
AQ.log = {}
AQ.logN = 0
g.__AutoQTE = AQ
g.AutoQTE = AQ

local function log(msg)
  AQ.logN = AQ.logN + 1
  AQ.log[AQ.logN] = string.format("%.2f %s", os.clock(), tostring(msg))
  if AQ.logN > 300 then
    table.remove(AQ.log, 1)
    AQ.logN = AQ.logN - 1
  end
end

local function isNum(v)
  return type(v) == "number" and v == v
end

-- ============================================================================
-- Bind capture hook (shared across script reloads)
-- ============================================================================
local hasCheckCaller = type(checkcaller) == "function"
local orig = g.__qte_orig_namecall
if not orig then
  g.__qte_binds = g.__qte_binds or {}
  g.__qte_log = g.__qte_log or {}
  orig = hookmetamethod(game, "__namecall", function(self, ...)
    if self == ContextActionService and (not hasCheckCaller or not checkcaller()) then
      local method = getnamecallmethod()
      if method == "BindActionAtPriority" or method == "BindAction" then
        local actionName, handler = ...
        if type(actionName) == "string" and type(handler) == "function" then
          local prio = nil
          if method == "BindActionAtPriority" then
            prio = select(4, ...)
          end
          g.__qte_binds[actionName] = {
            handler = handler,
            method = method,
            priority = prio,
            boundAt = os.clock(),
          }
          table.insert(g.__qte_log, actionName)
          if #g.__qte_log > 200 then table.remove(g.__qte_log, 1) end
        end
      elseif method == "UnbindAction" then
        local actionName = ...
        if type(actionName) == "string" and g.__qte_binds[actionName] then
          g.__qte_binds[actionName] = nil
        end
      end
    end
    return orig(self, ...)
  end)
  g.__qte_orig_namecall = orig
end
g.__qte_binds = g.__qte_binds or {}

-- ============================================================================
-- Game modules (live values, with verified PlaceVersion 1260 fallbacks)
-- ============================================================================
local SprintFolder = RS:FindFirstChild("Sprint")
local function req(name)
  if not SprintFolder then return nil end
  local m = SprintFolder:FindFirstChild(name)
  if not m then return nil end
  local ok, res = pcall(require, m)
  if ok and type(res) == "table" then return res end
  return nil
end

local Config = req("Config") or {}
local LongJump = req("LongJump") or { M = 3.5, LineZ = -189.65, LandLead = 0.14, SlowMo = 0.4, FlightSlow = 0.55 }
local TripleJump = req("TripleJump") or { M = 3.5, LineZ = -223, LandLead = 0.14, SlowMo = 0.4, FlightSlow = 0.55, Early = 0.35 }
local HighJump = req("HighJump") or {
  M = 3.5, PlantD = 55.637829290802, PlantSlow = 0.45, Flight = 0.95,
  ArchAt = 0.5, FlightSlow = 0.42,
}
local Javelin = req("Javelin") or {
  M = 3.5, LineZ = -330, Flat = 12, Steep = 48, Ideal = 36, Sweep = 0.4, SlowMo = 0.4,
}
if type(Javelin.Sweep) ~= "number" or Javelin.Sweep <= 0 then
  Javelin.Sweep = 0.4
end
if type(Javelin.angleAt) ~= "function" then
  Javelin.angleAt = function(t)
    local x = t / Javelin.Sweep
    if x < 0 then x = 0 elseif x > 1 then x = 1 end
    return Javelin.Flat + (Javelin.Steep - Javelin.Flat) * x
  end
end

local Hammer = req("Hammer") or { Key = "HT", Beats = 12 }
local Shot = req("Shot") or { Key = "SP", Falls = 6 }
local Relay = req("Relay") or {
  Legs = 4, Leg = 100, ZoneBack = 20, ZoneAhead = 10, PassAt = 1,
  Reach = 1.2, RingLead = 0.9, Pace = 100,
}
local Hurdles = req("Hurdles") or { Count = 10, First = 13.72, Spacing = 9.14 }

if type(Shot.Falls) ~= "number" then Shot.Falls = 6 end
if type(Relay.Legs) ~= "number" then Relay.Legs = 4 end
if type(Hurdles.Count) ~= "number" then Hurdles.Count = 10 end

-- Hammer.side(n): odd -> 2 (Right), even -> 1 (Left). Verified live & in Hammer.luau:132.
local function hSide(n)
  if type(Hammer.side) == "function" then
    local ok, r = pcall(Hammer.side, n)
    if ok and r ~= nil then return r end
  end
  return (n % 2 == 1) and 2 or 1
end

-- Shot.side(n): odd -> 1 (Foot1), even -> 2 (Foot2). Verified live & in Shot.luau:51.
local function sSide(n)
  if type(Shot.side) == "function" then
    local ok, r = pcall(Shot.side, n)
    if ok and r ~= nil then return r end
  end
  return (n % 2 == 1) and 1 or 2
end

local function interval(v, vmax)
  if type(Config.interval) == "function" then
    local ok, r = pcall(Config.interval, v, vmax)
    if ok and isNum(r) then return r end
  end
  vmax = isNum(vmax) and vmax > 0 and vmax or 13.25
  local x = v / vmax
  if x < 0 then x = 0 elseif x > 1 then x = 1 end
  return 0.3 + (0.215 - 0.3) * x
end

local SlowClock
do
  local ok, mod = pcall(function()
    local ath = RS:FindFirstChild("Athlete")
    local sc = ath and ath:FindFirstChild("SlowClock")
    if not sc then return nil end
    return require(sc)
  end)
  if ok and type(mod) == "table" and type(mod.now) == "function" then
    SlowClock = mod
  end
end
if not SlowClock then
  SlowClock = { scale = 1, now = function() return os.clock() end }
end

local function slowNow()
  local ok, r = pcall(SlowClock.now)
  if ok and isNum(r) then return r end
  return os.clock()
end

local function slowScale()
  local sc = SlowClock.scale
  if isNum(sc) then return sc end
  return 1
end

-- Bounded sub-frame precision wait for symmetric/exact deadlines.
-- Never waits if precisionWait is off, clock is paused, or target is further than maxWait.
local function waitUntilSlow(target, maxWait)
  if not AQ.precisionWait then return slowNow() end
  local cur = slowNow()
  local rem = target - cur
  if rem <= 0 then return cur end
  local sc = slowScale()
  if sc <= 0 then return cur end
  local wallNeed = rem / sc
  if wallNeed > maxWait then return cur end
  local guard = os.clock() + wallNeed + 0.001
  while true do
    cur = slowNow()
    if cur >= target then return cur end
    if slowScale() <= 0 or os.clock() >= guard then return cur end
  end
end

-- Relaying module lives under PlayerScripts.RaceClient.Relaying
local Relaying
do
  local ok, mod = pcall(function()
    local ps = LocalPlayer:FindFirstChild("PlayerScripts")
    local rc = ps and ps:FindFirstChild("RaceClient")
    local child = rc and rc:FindFirstChild("Relaying")
    if not child then return nil end
    return require(child)
  end)
  if ok and type(mod) == "table" then Relaying = mod end
end

-- ============================================================================
-- Timing state (rolling frame dt for accurate frame centering & foul margins)
-- ============================================================================
local avgDt = 1 / 60
local MAX_PRECISION_WAIT = 0.014

-- ============================================================================
-- Input firing: drive the game's own bound handlers
-- ============================================================================
local BEGIN = Enum.UserInputState.Begin
local END = Enum.UserInputState.End

local function fire(actionName, stateName)
  local data = g.__qte_binds[actionName]
  if not data or type(data.handler) ~= "function" then
    AQ.err = "no bind: " .. tostring(actionName)
    AQ.errAt = os.clock()
    return false
  end
  local ok, err = pcall(data.handler, actionName, stateName or BEGIN, nil)
  if not ok then
    AQ.err = tostring(actionName) .. ": " .. tostring(err)
    AQ.errAt = os.clock()
    return false
  end
  AQ.fired = AQ.fired + 1
  return true
end

-- ============================================================================
-- State discovery: dig state table out of handler closure upvalues
-- ============================================================================
local function looksLikeState(t)
  if type(t) ~= "table" then return false end
  if type(rawget(t, "phase")) ~= "string" then return false end
  return rawget(t, "root") ~= nil
    or rawget(t, "rootCF") ~= nil
    or rawget(t, "standY") ~= nil
    or rawget(t, "spin") ~= nil
    or rawget(t, "put") ~= nil
    or rawget(t, "gunAt") ~= nil
    or rawget(t, "frontRem") ~= nil
end

local function scanClosure(root, accept)
  local queue = { root }
  local seen = { [root] = true }
  local head = 1
  while head <= #queue and head <= 500 do
    local fn = queue[head]
    head = head + 1
    local ok, ups = pcall(getupvalues, fn)
    if ok and type(ups) == "table" then
      for _, v in pairs(ups) do
        local tv = type(v)
        if tv == "table" then
          if looksLikeState(v) and (not accept or accept(v)) then
            return v
          end
          local n = 0
          for _, fv in pairs(v) do
            n = n + 1
            if n > 120 then break end
            if type(fv) == "function" and not seen[fv] then
              seen[fv] = true
              queue[#queue + 1] = fv
            end
          end
        elseif tv == "function" then
          if not seen[v] then
            seen[v] = true
            queue[#queue + 1] = v
          end
        end
      end
    end
  end
  return nil
end

local EVENTS = {
  race = {
    actions = { "SprintLeft", "SprintRight", "SprintLean" },
    accept = function(t)
      return rawget(t, "frontRem") ~= nil or rawget(t, "gunAt") ~= nil or rawget(t, "event") ~= nil
    end,
  },
  jump = {
    actions = { "JumpLeft", "JumpRight", "JumpPress" },
    accept = function(t) return rawget(t, "root") ~= nil and rawget(t, "standY") ~= nil end,
  },
  triple = {
    actions = { "TripleLeft", "TripleRight", "TriplePress" },
    accept = function(t) return rawget(t, "root") ~= nil and rawget(t, "standY") ~= nil end,
  },
  high = {
    actions = { "HighLeft", "HighRight", "HighJump" },
    accept = function(t) return rawget(t, "standY") ~= nil and rawget(t, "zone") ~= nil and rawget(t, "d") ~= nil end,
  },
  jav = {
    actions = { "JavLeft", "JavRight", "JavPress" },
    accept = function(t) return rawget(t, "root") ~= nil and rawget(t, "standY") ~= nil end,
  },
  ham = {
    actions = { "HamLeft", "HamRight", "HamPress" },
    accept = function(t) return rawget(t, "spin") ~= nil and rawget(t, "T") ~= nil end,
  },
  shot = {
    actions = { "ShotFoot1", "ShotFoot2", "ShotPress" },
    accept = function(t) return rawget(t, "put") ~= nil and rawget(t, "T") ~= nil end,
  },
}
local KIND_ORDER = { "race", "jump", "triple", "high", "jav", "ham", "shot" }

local function firstBoundHandler(kind)
  local def = EVENTS[kind]
  for _, a in ipairs(def.actions) do
    local d = g.__qte_binds[a]
    if d and type(d.handler) == "function" then
      return d.handler, a
    end
  end
  return nil, nil
end

local function activeKind()
  for _, kind in ipairs(KIND_ORDER) do
    local h = firstBoundHandler(kind)
    if h then return kind, h end
  end
  return nil, nil
end

local function discoverState(kind)
  local def = EVENTS[kind]
  for _, a in ipairs(def.actions) do
    local d = g.__qte_binds[a]
    if d and type(d.handler) == "function" then
      local s = scanClosure(d.handler, def.accept)
      if s then return s, a, d.handler end
    end
  end
  return nil, nil, nil
end

-- ============================================================================
-- Per-event auto timing (exact live formulas, zero demo handicaps)
-- ============================================================================

-- ---- Long jump -------------------------------------------------------------
local LJ_ZONE = { prevGap = nil, dGap = nil }

local function autoJump(s, now)
  local ph = s.phase
  local vmax = s.tune and s.tune.vmax
  if ph ~= "zone" then
    LJ_ZONE.prevGap, LJ_ZONE.dGap = nil, nil
  end
  if ph == "ready" then
    if isNum(s.since) and now - s.since > 0.35 then
      fire("JumpLeft")
    end
    return
  end
  if ph == "run" then
    if not (isNum(s.v) and isNum(s.lastStep)) then return end
    local target = s.lastStep + interval(s.v, vmax)
    local lead = avgDt * 0.55
    if now >= target - lead then
      if target - now > 0 then waitUntilSlow(target, MAX_PRECISION_WAIT) end
      if s.lastFoot == 1 then fire("JumpRight") else fire("JumpLeft") end
    end
    return
  end
  if ph == "zone" then
    if not (s.root and isNum(s.standY) and isNum(s.v)) then return end
    local M = LongJump.M or 3.5
    local gap = (LongJump.LineZ - (s.root.Z + 0.4704301075268817 * s.standY)) / M
    if isNum(LJ_ZONE.prevGap) and gap < LJ_ZONE.prevGap then
      local measured = LJ_ZONE.prevGap - gap
      if measured > 0.002 and measured < 0.25 then
        LJ_ZONE.dGap = isNum(LJ_ZONE.dGap) and (LJ_ZONE.dGap + (measured - LJ_ZONE.dGap) * 0.45) or measured
      end
    end
    LJ_ZONE.prevGap = gap
    local scale = isNum(s.scale) and s.scale or (LongJump.SlowMo or 0.4)
    local stepM = isNum(LJ_ZONE.dGap) and LJ_ZONE.dGap or (math.max(s.v, 0) * avgDt * scale)
    local threshold = math.clamp(stepM * 1.04 + 0.003, 0.008, 0.14)
    if gap <= threshold then
      LJ_ZONE.prevGap, LJ_ZONE.dGap = nil, nil
      fire("JumpPress")
    end
    return
  end
  if ph == "flight" and not s.pressed then
    if not (isNum(s.clock) and isNum(s.sinceGame) and isNum(s.flightT)) then return end
    local scale = isNum(s.scale) and s.scale or (LongJump.FlightSlow or 0.55)
    local target = s.flightT - (LongJump.LandLead or 0.14)
    local el = s.clock - s.sinceGame
    if el >= target - avgDt * scale * 0.5 then
      fire("JumpPress")
    end
  end
end

-- ---- Triple jump -----------------------------------------------------------
local TJ_ZONE = { prevGap = nil, dGap = nil }

local function autoTriple(s, now)
  local ph = s.phase
  local vmax = s.tune and s.tune.vmax
  if ph ~= "zone" then
    TJ_ZONE.prevGap, TJ_ZONE.dGap = nil, nil
  end
  if ph == "ready" then
    if isNum(s.since) and now - s.since > 0.35 then
      fire("TripleLeft")
    end
  elseif ph == "run" then
    if isNum(s.v) and isNum(s.lastStep) then
      local target = s.lastStep + interval(s.v, vmax)
      local lead = avgDt * 0.55
      if now >= target - lead then
        if target - now > 0 then waitUntilSlow(target, MAX_PRECISION_WAIT) end
        if s.lastFoot == 1 then fire("TripleRight") else fire("TripleLeft") end
      end
    end
  elseif ph == "zone" then
    if s.root and isNum(s.standY) and isNum(s.v) then
      local M = TripleJump.M or 3.5
      local gap = (TripleJump.LineZ - (s.root.Z + 0.4704301075268817 * s.standY)) / M
      if isNum(TJ_ZONE.prevGap) and gap < TJ_ZONE.prevGap then
        local measured = TJ_ZONE.prevGap - gap
        if measured > 0.002 and measured < 0.25 then
          TJ_ZONE.dGap = isNum(TJ_ZONE.dGap) and (TJ_ZONE.dGap + (measured - TJ_ZONE.dGap) * 0.45) or measured
        end
      end
      TJ_ZONE.prevGap = gap
      local scale = isNum(s.scale) and s.scale or (TripleJump.SlowMo or 0.4)
      local stepM = isNum(TJ_ZONE.dGap) and TJ_ZONE.dGap or (math.max(s.v, 0) * avgDt * scale)
      local threshold = math.clamp(stepM * 1.04 + 0.003, 0.008, 0.14)
      if gap <= threshold then
        TJ_ZONE.prevGap, TJ_ZONE.dGap = nil, nil
        fire("TriplePress")
      end
    end
  elseif ph == "flight" and not s.pressed then
    if isNum(s.clock) and isNum(s.sinceGame) and isNum(s.flightT) then
      local el = s.clock - s.sinceGame
      local minEarly = (TripleJump.Early or 0.35) * s.flightT
      local target = s.flightT - (TripleJump.LandLead or 0.14)
      local scale = isNum(s.scale) and s.scale or (TripleJump.FlightSlow or 0.55)
      if el >= minEarly and el >= target - avgDt * scale * 0.5 then
        fire("TriplePress")
      end
    end
  end

  -- Hop / step contact windows (exact win[j].opens .. win[j].closes, centered on win[j].at).
  local win = s.win
  local errs = s.err
  local clock = s.clock
  if type(win) == "table" and isNum(clock) then
    local scale = isNum(s.scale) and s.scale or (TripleJump.SlowMo or 0.4)
    local halfStep = avgDt * scale * 0.5
    for j = 1, 2 do
      local w = win[j]
      if type(w) == "table" and (not errs or errs[j] == nil) then
        if isNum(w.at) and isNum(w.closes) then
          local opens = isNum(w.opens) and w.opens or (w.at - 0.5)
          if clock >= opens and clock <= w.closes and clock >= w.at - halfStep then
            fire("TriplePress")
            break
          end
        end
      end
    end
  end
end

-- ---- High jump -------------------------------------------------------------
local ARCH_GUARD = { key = nil }

local function autoHigh(s, now)
  local ph = s.phase
  local vmax = s.tune and s.tune.vmax
  if ph == "ready" then
    if isNum(s.since) and now - math.max(s.since, isNum(s.pickAt) and s.pickAt or 0) > 0.5 then
      fire("HighLeft")
    end
    return
  end
  if ph == "run" and not s.zone then
    if not (isNum(s.v) and isNum(s.lastStep)) then return end
    local target = s.lastStep + interval(s.v, vmax)
    local lead = avgDt * 0.55
    if now >= target - lead then
      if target - now > 0 then waitUntilSlow(target, MAX_PRECISION_WAIT) end
      if s.lastFoot == 1 then fire("HighRight") else fire("HighLeft") end
    end
    return
  end
  if ph == "run" then
    if not (isNum(s.d) and isNum(s.v)) then return end
    local M = HighJump.M or 3.5
    local pSlow = HighJump.PlantSlow or 0.45
    local scale = isNum(s.scale) and s.scale or pSlow
    local plantErr = -((HighJump.PlantD - s.d) / (math.max(s.v, 1) * M)) / pSlow
    -- plantErr advances by dt * (scale / PlantSlow) per frame; center at 0.
    local halfStep = avgDt * scale / pSlow * 0.5
    if plantErr >= -halfStep then
      fire("HighJump")
    end
    return
  end
  if ph == "flight" and not s.arch and not s.touched then
    if not (isNum(s.clock) and isNum(s.sinceGame)) then return end
    local flight = HighJump.Flight or 0.95
    local fSlow = HighJump.FlightSlow or 0.42
    local scale = isNum(s.scale) and s.scale or fSlow
    local n = (s.clock - s.sinceGame) / flight
    local archErr = (n - (HighJump.ArchAt or 0.5)) * flight / fSlow
    local halfStep = avgDt * scale / fSlow * 0.5
    if archErr >= -halfStep then
      local key = tostring(s.n) .. ":" .. tostring(s.sinceGame)
      if ARCH_GUARD.key ~= key then
        ARCH_GUARD.key = key
        fire("HighJump")
      end
    end
  end
end

-- ---- Javelin ---------------------------------------------------------------
local function autoJav(s, now)
  local ph = s.phase
  local vmax = s.tune and s.tune.vmax
  if ph == "ready" then
    if isNum(s.since) and now - s.since > 0.35 then
      fire("JavLeft")
    end
    return
  end
  if ph == "run" then
    if not (isNum(s.v) and isNum(s.lastStep)) then return end
    local target = s.lastStep + interval(s.v, vmax)
    local lead = avgDt * 0.55
    if now >= target - lead then
      if target - now > 0 then waitUntilSlow(target, MAX_PRECISION_WAIT) end
      if s.lastFoot == 1 then fire("JavRight") else fire("JavLeft") end
    end
    return
  end
  if ph == "zone" then
    if not (s.root and isNum(s.standY) and isNum(s.v)) then return end
    local M = Javelin.M or 3.5
    local sweep = Javelin.Sweep or 0.4
    local ideal = Javelin.Ideal or 36
    local flat = Javelin.Flat or 12
    local steep = Javelin.Steep or 48
    -- Exact match to JavelinClient.luau:35 (includes * Javelin.Sweep).
    local sweepTime = (ideal - flat) / (steep - flat) * sweep
    local gap = (Javelin.LineZ - (s.root.Z + s.v * M * 0.05 + 0.6551724137931035 * s.standY)) / M
    local scale = isNum(s.scale) and s.scale or (Javelin.SlowMo or 0.4)
    local stepM = math.max(s.v, 0) * avgDt * scale
    local threshold = s.v * sweepTime + math.clamp(stepM * 1.2 + 0.01, 0.02, 0.16)
    if gap <= threshold then
      fire("JavPress", BEGIN)
    end
    return
  end
  if ph == "hold" then
    if not (isNum(s.clock) and isNum(s.sinceGame)) then return end
    local sweep = Javelin.Sweep or 0.4
    local flat = Javelin.Flat or 12
    local steep = Javelin.Steep or 48
    local ideal = Javelin.Ideal or 36
    local scale = isNum(s.scale) and s.scale or (Javelin.SlowMo or 0.4)
    local el = s.clock - s.sinceGame
    local ang = Javelin.angleAt(el)
    local degPerGameSec = (steep - flat) / sweep
    local halfAngStep = degPerGameSec * avgDt * scale * 0.5
    local releaseNow = ang >= ideal - halfAngStep
    -- Foul safety net: if toeGap is about to cross 0 while near ideal, release early.
    if not releaseNow and s.root and isNum(s.standY) and isNum(s.v) then
      local M = Javelin.M or 3.5
      local gap = (Javelin.LineZ - (s.root.Z + s.v * M * 0.05 + 0.6551724137931035 * s.standY)) / M
      local stepM = math.max(s.v, 0) * avgDt * scale
      if gap <= math.clamp(stepM * 1.15 + 0.006, 0.012, 0.10) and ang >= ideal - 4 then
        releaseNow = true
      end
    end
    if releaseNow and s.phase == "hold" then
      fire("JavPress", END)
    end
  end
end

-- ---- Hammer throw ----------------------------------------------------------
local HAM_BEAT_GUARD = { key = nil }

local function hamNow(s)
  if isNum(s.T) and isNum(s.frameNow) and isNum(s.scale) then
    return s.T + (slowNow() - s.frameNow) * s.scale
  end
  return s.T
end

local function autoHam(s, now)
  local ph = s.phase
  if ph == "ready" then
    if isNum(s.since) and now - s.since > 0.35 then
      HAM_BEAT_GUARD.key = nil
      fire("HamRight")
    end
    return
  end
  local spin = s.spin
  if type(spin) ~= "table" or not isNum(s.T) then return end
  local effScale = (isNum(s.scale) and s.scale > 0) and s.scale or 1
  if ph == "spin" then
    if type(spin.lead) ~= "function" then return end
    local tNow = hamNow(s)
    local beatId, leadT = spin:lead(tNow)
    if not (beatId and isNum(leadT)) then return end
    local key = tostring(s.n) .. ":" .. tostring(beatId)
    if HAM_BEAT_GUARD.key == key then return end
    local wallRem = leadT / effScale
    if wallRem <= avgDt * 0.55 then
      if leadT > 0 and isNum(s.frameNow) then
        local targetSlow = s.frameNow + ((tNow + leadT) - s.T) / effScale
        waitUntilSlow(targetSlow, MAX_PRECISION_WAIT)
      end
      HAM_BEAT_GUARD.key = key
      if hSide(beatId) == 1 then fire("HamLeft") else fire("HamRight") end
    end
    return
  end
  if ph == "let" then
    if type(spin.off) ~= "function" then return end
    local tNow = hamNow(s)
    local off = spin:off(tNow)
    if not isNum(off) then return end
    local w = isNum(spin.w) and spin.w > 0 and spin.w or 1
    local degPerGameSec = w * 360
    local leadT = (-off) / degPerGameSec
    local wallRem = leadT / effScale
    if wallRem <= avgDt * 0.55 then
      if leadT > 0 and isNum(s.frameNow) then
        local targetSlow = s.frameNow + ((tNow + leadT) - s.T) / effScale
        waitUntilSlow(targetSlow, MAX_PRECISION_WAIT)
      end
      fire("HamPress")
    end
  end
end

-- ---- Shot put --------------------------------------------------------------
local SHOT_FOOT_GUARD = { key = nil }

local function shotNow(s)
  if isNum(s.T) and isNum(s.frameNow) and isNum(s.scale) then
    return s.T + (slowNow() - s.frameNow) * s.scale
  end
  return s.T
end

local function autoShot(s, now)
  local ph = s.phase
  if ph == "ready" then
    if isNum(s.since) and now - s.since > 0.5 then
      SHOT_FOOT_GUARD.key = nil
      fire("ShotPress")
    end
    return
  end
  if ph ~= "turn" then return end
  local put = s.put
  if type(put) ~= "table" or not isNum(s.T) then return end
  local effScale = (isNum(s.scale) and s.scale > 0) and s.scale or 1
  local tNow = shotNow(s)
  -- Foot beats are only accepted while put.openAt is nil (Shot.luau:198).
  if not put.openAt and type(put.down) == "table" and type(put.startOf) == "function" then
    local closed = type(s.closed) == "table" and s.closed or nil
    for i = 1, Shot.Falls do
      if not put.down[i] and not (closed and closed[i]) then
        local ok, startT = pcall(put.startOf, put, i)
        if ok and isNum(startT) then
          local leadT = startT - tNow
          local wallRem = leadT / effScale
          if wallRem <= avgDt * 0.55 then
            local key = tostring(s.n) .. ":" .. tostring(i)
            if SHOT_FOOT_GUARD.key ~= key then
              if leadT > 0 and isNum(s.frameNow) then
                local targetSlow = s.frameNow + (startT - s.T) / effScale
                waitUntilSlow(targetSlow, MAX_PRECISION_WAIT)
              end
              SHOT_FOOT_GUARD.key = key
              local action = (sSide(i) == 1) and "ShotFoot1" or "ShotFoot2"
              fire(action, BEGIN)
              fire(action, END)
            end
          end
        end
        return
      end
    end
    return
  end
  if not (put.openAt and isNum(put.ideal)) then return end
  local leadT = put.ideal - tNow
  local wallRem = leadT / effScale
  if wallRem <= avgDt * 0.55 then
    if leadT > 0 and isNum(s.frameNow) then
      local targetSlow = s.frameNow + (put.ideal - s.T) / effScale
      waitUntilSlow(targetSlow, MAX_PRECISION_WAIT)
    end
    fire("ShotPress")
  end
end

-- ---- Track / hurdles / relay ----------------------------------------------
local HURDLE_GUARD = { key = nil }
local RELAY_GO_GUARD = { key = nil }
local RELAY_GIVE_GUARD = { key = nil }

local function ringTime(relay, s)
  if type(Relaying) == "table" and type(Relaying.ring) == "function" then
    local ok, a = pcall(Relaying.ring, relay, s)
    if ok then return a end
  end
  if type(relay) ~= "table" or not isNum(relay.leg) then return nil end
  if (Relay.Legs or 4) <= relay.leg then return nil end
  local ex = relay.ex and relay.ex[relay.leg]
  if not ex or not isNum(ex.goD) or ex.goAt then return nil end
  if relay.squad and relay.mine and not relay.mine[relay.leg + 1] then return nil end
  local m = (ex.goD - s.d) / math.max(s.v, 1)
  if (Relay.RingLead or 0.9) < m then return nil end
  return m
end

local function giveRingTime(relay, now)
  if type(Relaying) == "table" and type(Relaying.giveRing) == "function" then
    local ok, a = pcall(Relaying.giveRing, relay, now)
    if ok then return a end
  end
  local give = type(relay) == "table" and relay.give
  if give and not give.done then
    local minT = isNum(give.min) and give.min or now
    local v1 = isNum(give.passAt) and math.max(give.passAt, minT)
      or (isNum(give.toPass) and math.max(now + give.toPass, minT) or minT)
    return v1 - now
  end
  return nil
end

local function isGiving(relay)
  if type(Relaying) == "table" and type(Relaying.giving) == "function" then
    local ok, r = pcall(Relaying.giving, relay)
    if ok then return r == true end
  end
  if type(relay) ~= "table" or not isNum(relay.leg) then return false end
  if relay.give and not relay.give.done then return true end
  local legs = Relay.Legs or 4
  if relay.squad ~= nil and relay.leg >= 1 and relay.leg < legs then
    if relay.mine and relay.mine[relay.leg] == true and (not relay.auto or relay.auto[relay.leg] ~= true) then
      return true
    end
  end
  return false
end

local function isRelayAuto(relay, s)
  if type(relay) ~= "table" then return false end
  if type(Relaying) == "table" and type(Relaying.auto) == "function" then
    local ok, r = pcall(Relaying.auto, relay, s)
    if ok then return r == true end
  end
  return false
end

local function autoRace(s, now)
  -- Start: strictly NEVER fire before slowNow() >= s.gunAt (prevents 0.35s early penalty).
  if not s.gun then
    if s.phase == "set" and not s.queued and not s.early and isNum(s.gunAt) then
      local rem = s.gunAt - now
      if rem <= 0 then
        HURDLE_GUARD.key = nil
        RELAY_GO_GUARD.key = nil
        RELAY_GIVE_GUARD.key = nil
        fire("SprintLeft")
      elseif rem <= avgDt * 0.6 and AQ.precisionWait and slowScale() > 0 then
        local cur = waitUntilSlow(s.gunAt, MAX_PRECISION_WAIT)
        if cur >= s.gunAt and not s.queued and not s.early then
          HURDLE_GUARD.key = nil
          RELAY_GO_GUARD.key = nil
          RELAY_GIVE_GUARD.key = nil
          fire("SprintLeft")
        end
      end
    end
    return
  end
  if s.over or s.finishedAt then return end

  local relay = type(s.relay) == "table" and s.relay or nil
  local relayRemote = relay and relay.remote == true
  if relayRemote then return end

  -- Stride rhythm (zero jitter; skip auto-stride modes where step() ignores inputs).
  local skipStep = (s.hurdles ~= nil and s.started and not s.unpressed)
    or (relay ~= nil and s.started and not s.unpressed and isRelayAuto(relay, s))

  if not s.started or s.unpressed then
    if not s.early or (now - s.gun) >= (Config.EarlyHold or 0.35) then
      if (now - s.gun) >= 0 then
        fire("SprintLeft")
      end
    end
  elseif not skipStep and isNum(s.v) and isNum(s.lastStep) then
    local vmax = s.tune and s.tune.vmax
    local target = s.lastStep + interval(s.v, vmax)
    local lead = avgDt * 0.55
    if now >= target - lead then
      if target - now > 0 then waitUntilSlow(target, MAX_PRECISION_WAIT) end
      if s.lastFoot ~= 1 then fire("SprintLeft") else fire("SprintRight") end
    end
  end
  if not s.started then return end

  -- Relay: outgoing pass (give) and incoming go
  if relay then
    local legs = Relay.Legs or 4
    if isGiving(relay) then
      local r = giveRingTime(relay, slowNow())
      if isNum(r) and r <= avgDt * 0.55 then
        local k = relay.give and relay.give.k or relay.leg
        local key = tostring(s.gun) .. ":" .. tostring(k)
        if RELAY_GIVE_GUARD.key ~= key then
          if r > 0 then waitUntilSlow(slowNow() + r, MAX_PRECISION_WAIT) end
          RELAY_GIVE_GUARD.key = key
          fire("SprintLean")
        end
      end
    elseif isNum(relay.leg) and relay.leg < legs then
      local m = ringTime(relay, s)
      if isNum(m) and m <= avgDt * 0.55 then
        local key = tostring(s.gun) .. ":" .. tostring(relay.leg)
        if RELAY_GO_GUARD.key ~= key then
          if m > 0 then waitUntilSlow(slowNow() + m, MAX_PRECISION_WAIT) end
          RELAY_GO_GUARD.key = key
          fire("SprintLean")
        end
      end
    end
  end

  -- Hurdles: clear each hurdle inside the Flawless window (±8 ms).
  local h = s.hurdles and s.hurdles.me
  if type(h) == "table" and isNum(h.i) and h.i <= (Hurdles.Count or 10)
    and h.state == "run" and isNum(h.ideal) and h.aimLead
  then
    local rem = h.ideal - slowNow()
    if rem <= avgDt * 0.55 then
      local key = tostring(s.gun) .. ":" .. tostring(h.i)
      if HURDLE_GUARD.key ~= key then
        if rem > 0 then waitUntilSlow(h.ideal, MAX_PRECISION_WAIT) end
        HURDLE_GUARD.key = key
        fire("SprintLean")
      end
    end
  end

  -- Finish dip
  if not s.leaned and isNum(s.frontRem) and s.frontRem < (Config.LeanZone or 3) - 0.5 then
    local relayActive = relay ~= nil and isNum(relay.leg) and relay.leg < (Relay.Legs or 4)
    if not relayActive then
      fire("SprintLean")
    end
  end
end

local AUTO_FN = {
  race = autoRace,
  jump = autoJump,
  triple = autoTriple,
  high = autoHigh,
  jav = autoJav,
  ham = autoHam,
  shot = autoShot,
}

local KIND_LABEL = {
  race = "Track", jump = "Long jump", triple = "Triple jump", high = "High jump",
  jav = "Javelin", ham = "Hammer", shot = "Shot put",
}

-- ============================================================================
-- Main loop + HUD + API
-- ============================================================================
local cacheKind, cacheState, cacheHandler = nil, nil, nil

local sb = Instance.new("ScreenGui")
local lbl
pcall(function()
  sb.Name = "AutoQTE_UI"
  sb.ResetOnSpawn = false
  sb.IgnoreGuiInset = true
  lbl = Instance.new("TextLabel")
  lbl.AnchorPoint = Vector2.new(1, 0)
  lbl.Position = UDim2.new(1, -10, 0, 10)
  lbl.Size = UDim2.fromOffset(250, 24)
  lbl.BackgroundColor3 = Color3.fromRGB(12, 14, 18)
  lbl.BackgroundTransparency = 0.25
  lbl.TextColor3 = Color3.fromRGB(120, 255, 160)
  lbl.Font = Enum.Font.GothamBold
  lbl.TextSize = 13
  lbl.Text = "Auto-QTE ON [RShift]"
  lbl.Parent = sb
  sb.Parent = LocalPlayer:WaitForChild("PlayerGui")
end)

local function refreshLabel()
  if not lbl then return end
  if not AQ.enabled then
    lbl.TextColor3 = Color3.fromRGB(180, 180, 180)
    lbl.Text = "Auto-QTE OFF [RShift]"
  elseif AQ.event then
    lbl.TextColor3 = Color3.fromRGB(120, 255, 160)
    lbl.Text = string.format("Auto-QTE %s (%s) [%d]", KIND_LABEL[AQ.event] or AQ.event, tostring(AQ.phase or "-"), AQ.fired)
  else
    lbl.TextColor3 = Color3.fromRGB(120, 255, 160)
    lbl.Text = "Auto-QTE ON [RShift]"
  end
end

AQ.Enable = function()
  AQ.enabled = true
  refreshLabel()
end
AQ.Disable = function()
  AQ.enabled = false
  refreshLabel()
end
AQ.Toggle = function()
  AQ.enabled = not AQ.enabled
  refreshLabel()
end
AQ.SetPrecisionWait = function(on)
  AQ.precisionWait = (on == true)
  return AQ.precisionWait
end
AQ.Status = function()
  local bindCount = 0
  for _ in pairs(g.__qte_binds) do bindCount = bindCount + 1 end
  return {
    enabled = AQ.enabled,
    precisionWait = AQ.precisionWait,
    event = AQ.event,
    phase = AQ.phase,
    fired = AQ.fired,
    err = AQ.err,
    binds = bindCount,
    avgDtMs = math.floor(avgDt * 10000 + 0.5) / 10,
    cached = cacheState ~= nil,
  }
end

g.__AutoQTE_inputConn = UserInputService.InputBegan:Connect(function(input, processed)
  if processed then return end
  if input.KeyCode == Enum.KeyCode.RightShift then
    AQ.Toggle()
  end
end)

g.__AutoQTE_conn = RunService.Heartbeat:Connect(function(dt)
  if isNum(dt) then
    local clamped = math.clamp(dt, 0.001, 0.05)
    avgDt = avgDt + (clamped - avgDt) * 0.15
  end
  if not AQ.enabled then
    refreshLabel()
    return
  end
  local kind, handler = activeKind()
  if not kind then
    AQ.event = nil
    AQ.phase = nil
    cacheKind, cacheState, cacheHandler = nil, nil, nil
    refreshLabel()
    return
  end
  -- Re-discover state whenever kind changes, cache is empty, or bound handler closure changed.
  if kind ~= cacheKind or not cacheState or handler ~= cacheHandler then
    cacheKind, cacheState, cacheHandler = kind, nil, nil
    local s, via, foundHandler = discoverState(kind)
    if s then
      cacheState = s
      cacheHandler = foundHandler
      log("state ready " .. kind .. " via " .. tostring(via))
    else
      AQ.event = kind
      AQ.phase = nil
      refreshLabel()
      return
    end
  end
  local s = cacheState
  if type(s) ~= "table" or type(s.phase) ~= "string" then
    cacheKind, cacheState, cacheHandler = nil, nil, nil
    return
  end
  if s.hrp ~= nil and typeof(s.hrp) == "Instance" and s.hrp.Parent == nil then
    cacheKind, cacheState, cacheHandler = nil, nil, nil
    return
  end
  AQ.event = kind
  AQ.phase = s.phase
  if s.phase ~= "podium" and s.phase ~= "measure" and s.phase ~= "done" and s.phase ~= "wait" and s.phase ~= "intro" then
    local ok, err = pcall(AUTO_FN[kind], s, slowNow())
    if not ok then
      if os.clock() - (AQ.errAt or 0) > 1 then
        log("ERR " .. kind .. ": " .. tostring(err))
      end
      AQ.err = tostring(err)
      AQ.errAt = os.clock()
    end
  end
  refreshLabel()
end)

log("loaded enabled=" .. tostring(AQ.enabled))
local bindCount = 0
for _ in pairs(g.__qte_binds) do bindCount = bindCount + 1 end
return string.format(
  "Auto-QTE loaded. enabled=%s precisionWait=%s binds=%d",
  tostring(AQ.enabled),
  tostring(AQ.precisionWait),
  bindCount
)
