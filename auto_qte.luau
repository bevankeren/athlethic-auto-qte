--!nocheck
-- Auto-QTE for [UPD] Realistic Athletics (place 127100844198974)
-- Client-side timing automation for every timed event:
--   Track: 100 / 110 hurdles / 200 / 400, 4x100 relay
--   Field: Long jump, Triple jump, High jump, Javelin, Hammer, Shot put
--
-- How it works:
--   * Hooks ContextActionService binds (__namecall) and keeps each bound handler.
--   * Recovers the live event state table from the handler closure upvalues.
--   * Runs a Heartbeat loop mirroring each client's own devAuto() timing logic
--     and drives the game's OWN bound handlers (Enum.UserInputState.Begin/End),
--     so the game scores it exactly like real input.
--
-- Controls:  RightShift = toggle ON/OFF
-- API (executor console):
--   AutoQTE.Enable() / AutoQTE.Disable() / AutoQTE.Toggle() / AutoQTE.Status()

local g = getgenv()
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local LocalPlayer = Players.LocalPlayer
local RS = game:GetService("ReplicatedStorage")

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
AQ.event = nil
AQ.phase = nil
AQ.err = nil
AQ.errAt = 0
AQ.fired = 0
AQ.log = {}
AQ.logN = 0
g.__AutoQTE = AQ

local function log(msg)
  AQ.logN = AQ.logN + 1
  AQ.log[AQ.logN] = string.format("%.2f %s", os.clock(), tostring(msg))
  if AQ.logN > 300 then
    table.remove(AQ.log, 1)
    AQ.logN = AQ.logN - 1
  end
end

-- ============================================================================
-- Bind capture hook (shared across script reloads)
-- ============================================================================
local orig = g.__qte_orig_namecall
if not orig then
  g.__qte_binds = g.__qte_binds or {}
  g.__qte_log = g.__qte_log or {}
  orig = hookmetamethod(game, "__namecall", function(self, ...)
    local method = getnamecallmethod()
    if method == "BindActionAtPriority" or method == "BindAction" then
      local actionName, handler = ...
      if type(actionName) == "string" and type(handler) == "function" then
        g.__qte_binds[actionName] = {
          handler = handler,
          method = method,
          priority = select(3, ...),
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
    return orig(self, ...)
  end)
  g.__qte_orig_namecall = orig
end
g.__qte_binds = g.__qte_binds or {}

-- ============================================================================
-- Game modules (live values, with hardcoded fallbacks)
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
local LongJump = req("LongJump") or { M = 3.5, LineZ = -189.65, LandLead = 0.14 }
local TripleJump = req("TripleJump") or { M = 3.5, LineZ = -223, LandLead = 0.14 }
local HighJump = req("HighJump") or {
  M = 3.5, PlantD = 55.637829290802, PlantSlow = 0.45, Flight = 0.95,
  ArchAt = 0.5, FlightSlow = 0.42,
}
local Javelin = req("Javelin") or {
  M = 3.5, LineZ = -330, Flat = 12, Steep = 48, Ideal = 36,
}
local Hammer = req("Hammer") or { Key = "HT", Beats = 12 }
local Shot = req("Shot") or { Key = "SP", Falls = 6 }
local Relay = req("Relay") or {
  Legs = 4, Leg = 100, ZoneBack = 20, ZoneAhead = 10, PassAt = 1,
  Reach = 1.2, RingLead = 0.9, Pace = 100,
  perfect = function(t) return math.max(t.perfect * 1.2, 0.016) end,
  flawless = function(t) return math.max(0.01, 0.4 * t.perfect) end,
}
local Hurdles = req("Hurdles") or { Count = 10, First = 13.72, Spacing = 9.14 }

if type(Shot.Falls) ~= "number" then Shot.Falls = 6 end
if type(Relay.Legs) ~= "number" then Relay.Legs = 4 end
if type(Hurdles.Count) ~= "number" then Hurdles.Count = 10 end

local function hSide(n)
  if type(Hammer.side) == "function" then
    local ok, r = pcall(Hammer.side, n)
    if ok and r ~= nil then return r end
  end
  return (n % 2 == 1) and 1 or 2
end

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
    if ok and type(r) == "number" then return r end
  end
  vmax = vmax or 13.25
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
  SlowClock = { now = function() return os.clock() end }
end
local function slowNow()
  local ok, r = pcall(SlowClock.now)
  if ok and type(r) == "number" then return r end
  return os.clock()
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
      for _, v in ipairs(ups) do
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

local function eventBound(kind)
  local def = EVENTS[kind]
  for _, a in ipairs(def.actions) do
    local d = g.__qte_binds[a]
    if d and type(d.handler) == "function" then return true end
  end
  return false
end

local function activeKind()
  for _, kind in ipairs(KIND_ORDER) do
    if eventBound(kind) then return kind end
  end
  return nil
end

local function discoverState(kind)
  local def = EVENTS[kind]
  for _, a in ipairs(def.actions) do
    local d = g.__qte_binds[a]
    if d and type(d.handler) == "function" then
      local s = scanClosure(d.handler, def.accept)
      if s then return s, a end
    end
  end
  return nil
end

-- ============================================================================
-- Per-event auto timing (mirrors each client's devAuto with live inputs)
-- ============================================================================

-- ---- Long jump -------------------------------------------------------------
local function autoJump(s, now)
  local ph = s.phase
  if ph == "ready" then
    if 0.4 < now - s.since then
      fire("JumpLeft") -- step(1)
    end
    return
  end
  if ph == "run" then
    if interval(s.v, s.tune.vmax) <= now - s.lastStep then
      -- step(3 - lastFoot): lastFoot 1 -> step(2) right, 2 -> step(1) left
      if s.lastFoot == 1 then fire("JumpRight") else fire("JumpLeft") end
    end
    return
  end
  if ph == "zone" then
    local v1
    if s.n ~= 1 then
      if s.n ~= 3 then
        v1 = 0.12
      else
        v1 = 0.12 -- DevJumpFoul attribute is studio-only
      end
    else
      v1 = 0.3
    end
    local gap = (LongJump.LineZ - (s.root.Z + 0.4704301075268817 * s.standY)) / LongJump.M
    if gap <= v1 then
      fire("JumpPress")
    end
    return
  end
  if ph == "flight" and not s.pressed and s.n ~= 1 then
    local el = s.clock - s.sinceGame
    if s.flightT - LongJump.LandLead <= el then
      fire("JumpPress")
    end
  end
end

-- ---- Triple jump -----------------------------------------------------------
local function autoTriple(s, now)
  local ph = s.phase
  if ph == "ready" then
    if 0.4 < now - s.since then
      fire("TripleLeft") -- step(1)
    end
  elseif ph == "run" then
    if interval(s.v, s.tune.vmax) <= now - s.lastStep then
      if s.lastFoot == 1 then fire("TripleRight") else fire("TripleLeft") end
    end
  elseif ph == "zone" then
    local v2
    if s.n ~= 1 then
      v2 = 0.12 -- DevJumpFoul attribute is studio-only
    else
      v2 = 0.3
    end
    local gap = (TripleJump.LineZ - (s.root.Z + 0.4704301075268817 * s.standY)) / TripleJump.M
    if gap <= v2 then
      fire("TriplePress")
    end
  elseif ph == "flight" and not s.pressed and s.n ~= 1 then
    local el = s.clock - s.sinceGame
    if s.flightT - TripleJump.LandLead <= el then
      fire("TriplePress")
    end
  end

  -- Phase-jump windows (hop / step / take-off dial), active in every phase.
  local win = s.win
  local errs = s.err
  if type(win) == "table" then
    for j = 1, 2 do
      local w = win[j]
      if w and (not errs or errs[j] == nil) then
        local off = 0
        if s.n == 2 then
          off = (j ~= 1) and 0.1 or -0.1
        end
        local clock = s.clock
        if type(clock) == "number" and type(w.at) == "number" and type(w.closes) == "number" then
          if w.at + off <= clock and clock <= w.closes then
            fire("TriplePress")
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
  if ph == "ready" then
    if 0.6 < now - math.max(s.since, s.pickAt or 0) then
      fire("HighLeft") -- step(1)
    end
    return
  end
  if ph == "run" and not s.zone then
    if interval(s.v, s.tune.vmax) <= now - s.lastStep then
      if s.lastFoot == 1 then fire("HighRight") else fire("HighLeft") end
    end
    return
  end
  if ph == "run" then
    local v1 = -((HighJump.PlantD - s.d) / (math.max(s.v, 1) * HighJump.M)) / HighJump.PlantSlow
    if 0 <= v1 then
      fire("HighJump")
    end
    return
  end
  if ph == "flight" then
    if not s.arch then
      local v1 = (s.clock - s.sinceGame) / HighJump.Flight
      if HighJump.ArchAt <= v1 then
        -- one press per attempt: guard against a frame where press() is rejected
        local key = s.sinceGame
        if ARCH_GUARD.key ~= key then
          ARCH_GUARD.key = key
          fire("HighJump")
        end
      end
    end
  end
end

-- ---- Javelin ---------------------------------------------------------------
local function autoJav(s, now)
  local ph = s.phase
  if ph == "ready" then
    if 0.4 < now - s.since then
      fire("JavLeft") -- step(1)
    end
    return
  end
  if ph == "run" then
    if interval(s.v, s.tune.vmax) <= now - s.lastStep then
      if s.lastFoot == 1 then fire("JavRight") else fire("JavLeft") end
    end
    return
  end
  if ph == "zone" then
    local M = Javelin.M
    local u173 = (Javelin.Ideal - Javelin.Flat) / (Javelin.Steep - Javelin.Flat)
    local gap = (Javelin.LineZ - (s.root.Z + s.v * M * 0.05 + 0.6551724137931035 * s.standY)) / M
    local v2 = s.v * u173
    local extra = (s.n ~= 1) and 0.1 or 0.9
    if gap <= v2 + extra then
      fire("JavPress", BEGIN) -- press() -> startHold
    end
    return
  end
  if ph == "hold" then
    local ang = Javelin.angleAt(s.clock - s.sinceGame)
    local need = Javelin.Ideal - ((s.n ~= 1) and 0 or 6)
    if need <= ang and s.phase == "hold" then
      fire("JavPress", END) -- release()
    end
  end
end

-- ---- Hammer throw ----------------------------------------------------------
local function autoHam(s, now)
  local ph = s.phase
  local m = s.lastG or 0
  if ph == "ready" then
    if 0.4 < now - s.since then
      fire("HamRight") -- beat(2)
    end
    return
  end
  if ph == "spin" then
    local spin = s.spin
    local v1, v2 = spin:lead(s.T)
    if v1 and v2 and v2 <= ((s.n ~= 1) and 0 or 0.05) + m then
      if hSide(v1) == 1 then fire("HamLeft") else fire("HamRight") end
    end
    return
  end
  if ph == "let" then
    local spin = s.spin
    local off = spin:off(s.T)
    local dt = s.devTail or 0
    if s.n == 1 and dt < 3 and -130 + 35 * dt <= off then
      s.devTail = dt + 1
      if dt ~= 2 then
        if hSide(2 - dt) == 1 then fire("HamLeft") else fire("HamRight") end
      else
        fire("HamPress")
      end
    end
    if ((s.n ~= 1) and 0 or 7) - m * spin.w * 180 <= off then
      fire("HamPress")
    end
  end
end

-- ---- Shot put --------------------------------------------------------------
local function autoShot(s, now)
  local ph = s.phase
  local m = s.lastG or 0
  if ph == "ready" then
    if 0.6 < now - s.since then
      fire("ShotPress") -- u997(): start turn
    end
    return
  end
  if ph ~= "turn" then return end
  local put = s.put
  local v3 = (s.n ~= 1) and 0 or -0.06
  local closed = s.closed
  for i = 1, Shot.Falls do
    if not put.down[i] and not closed[i] and put:startOf(i) + v3 - m / 2 <= s.T then
      local side = sSide(i)
      local action = (side == 1) and "ShotFoot1" or "ShotFoot2"
      fire(action, BEGIN)
      -- devAuto clears state.down[side] right away (handler End does the same)
      fire(action, END)
      return
    end
  end
  if not put.openAt then return end
  if put.ideal + ((s.n ~= 1) and 0 or 0.1) - m / 2 <= s.T then
    fire("ShotPress") -- strike
  end
end

-- ---- Track / hurdles / relay ----------------------------------------------
local function ringTime(relay, s)
  if type(Relaying) == "table" and type(Relaying.ring) == "function" then
    local ok, a, _ = pcall(Relaying.ring, relay, s)
    if ok then return a end
  end
  if type(relay) ~= "table" then return nil end
  if (Relay.Legs or 4) <= relay.leg then return nil end
  local ex = relay.ex and relay.ex[relay.leg]
  if not ex or not ex.goD or ex.goAt then return nil end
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
    local v1 = (give.passAt and math.max(give.passAt, give.min)) or math.max(now + give.toPass, give.min)
    return v1 - now
  end
  return nil
end

local function isGiving(relay)
  if type(Relaying) == "table" and type(Relaying.giving) == "function" then
    local ok, r = pcall(Relaying.giving, relay)
    if ok then return r == true end
  end
  if type(relay) ~= "table" then return false end
  if relay.give and not relay.give.done then return true end
  local legs = Relay.Legs or 4
  if relay.squad ~= nil and relay.leg >= 1 and relay.leg < legs then
    if relay.mine and relay.mine[relay.leg] == true and (not relay.auto or relay.auto[relay.leg] ~= true) then
      return true
    end
  end
  return false
end

local function autoRace(s, now)
  -- Start: queue right on gunAt (the game then launches the start on the gun).
  if not s.gun then
    if s.phase == "set" and not s.queued and type(s.gunAt) == "number" then
      local lead = s.gunAt - now
      if lead < 0.02 then
        local guard = os.clock() + 0.05
        while slowNow() < s.gunAt and os.clock() < guard do end
        fire("SprintLeft") -- step(1) -> queued
      end
    end
    return
  end
  if s.over or s.finishedAt then return end

  -- Rhythm
  if s.started then
    local gap = interval(s.v, s.tune.vmax) + (s.jitter or 0)
    if gap <= now - s.lastStep then
      if s.lastFoot ~= 1 then fire("SprintLeft") else fire("SprintRight") end
    end
  elseif 0.02 <= now - s.gun then
    fire("SprintLeft") -- late start fallback
  end
  if not s.started then return end

  local relay = s.relay

  -- Relay: outgoing pass (give) and incoming go
  if type(relay) == "table" then
    if isGiving(relay) then
      local r = giveRingTime(relay, now)
      if r ~= nil and r <= 0 then
        fire("SprintLean")
      end
    elseif relay.leg and relay.leg < (Relay.Legs or 4) then
      local m = ringTime(relay, s)
      if m ~= nil and m <= 0 then
        fire("SprintLean")
      end
    end
  end

  -- Hurdles: clear each hurdle inside its window
  local h = s.hurdles and s.hurdles.me
  if type(h) == "table" and h.i and h.i <= (Hurdles.Count or 10) and h.state == "run" and h.ideal then
    if h.aimLead and h.ideal <= now then
      fire("SprintLean")
    end
  end

  -- Finish dip
  if not s.leaned and type(s.frontRem) == "number" and s.frontRem < 2 then
    if not relay or not (relay.leg < (Relay.Legs or 4)) then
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
-- Main loop
-- ============================================================================
local cacheKind, cacheState = nil, nil

local sb = Instance.new("ScreenGui")
local lbl
pcall(function()
  sb.Name = "AutoQTE_UI"
  sb.ResetOnSpawn = false
  sb.IgnoreGuiInset = true
  lbl = Instance.new("TextLabel")
  lbl.AnchorPoint = Vector2.new(1, 0)
  lbl.Position = UDim2.new(1, -10, 0, 10)
  lbl.Size = UDim2.fromOffset(230, 24)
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
    lbl.Text = string.format("Auto-QTE %s (%s)", KIND_LABEL[AQ.event] or AQ.event, tostring(AQ.phase or "-"))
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
AQ.Status = function()
  return {
    enabled = AQ.enabled,
    event = AQ.event,
    phase = AQ.phase,
    fired = AQ.fired,
    err = AQ.err,
    cached = cacheState ~= nil,
  }
end

g.__AutoQTE_inputConn = UserInputService.InputBegan:Connect(function(input, processed)
  if processed then return end
  if input.KeyCode == Enum.KeyCode.RightShift then
    AQ.Toggle()
  end
end)

g.__AutoQTE_conn = RunService.Heartbeat:Connect(function()
  if not AQ.enabled then
    refreshLabel()
    return
  end
  local kind = activeKind()
  if not kind then
    AQ.event = nil
    AQ.phase = nil
    cacheKind, cacheState = nil, nil
    refreshLabel()
    return
  end
  if kind ~= cacheKind or not cacheState then
    cacheKind, cacheState = kind, nil
    local s, via = discoverState(kind)
    if s then
      cacheState = s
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
    cacheKind, cacheState = nil, nil
    return
  end
  AQ.event = kind
  AQ.phase = s.phase
  if s.phase ~= "podium" and s.phase ~= "measure" and s.phase ~= "done" then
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
return string.format(
  "Auto-QTE loaded. enabled=%s binds=%d",
  tostring(AQ.enabled),
  (function() local n = 0 for _ in pairs(g.__qte_binds) do n += 1 end return n end)()
)
